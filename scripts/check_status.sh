#!/usr/bin/env bash

# TODO：给出一个简单的检查报告，告诉用户哪里有问题,为了避免对使用者脆弱的心智造成负担，如果有问题，运行完成后自动把日志放进用户的剪贴板？

# ---------------------------------------------------------------------------
# SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# PROJECT_DIR="$(dirname "$SCRIPT_DIR")"   # deploy.sh 在 scripts/ 下，项目根在上一层
# ---------------------------------------------------------------------------
# 体检层
#   只读探测：不改系统，随便跑，零风险。
#   每个 check_* 只做一件事，用返回值说话：
#     return 0  没问题（只是想提示一下时，用 log warn 说明）
#     return 1  阻塞，现在就得解决
#   体检是"收集问题"，不是"撞到第一个问题就退出"——所以下面用
#   `cmd || failed=$((failed + 1))`，而不是让 set -e 直接干掉脚本。
# ---------------------------------------------------------------------------

check_root() {
    if [[ "$EUID" -ne 0 ]]; then
        log error "需要 root 权限（用 sudo bash scripts/deploy.sh）"
        return 1
    fi
    log ok "root 权限"
    return 0
}

check_os() {
    if [[ ! -r /etc/os-release ]]; then
        log error "读不到 /etc/os-release，无法确认系统"
        return 1
    fi
    # shellcheck disable=SC1091
    . /etc/os-release

    if [[ "${ID:-}" != "ubuntu" ]]; then
        log error "当前是 ${PRETTY_NAME:-未知系统}；本脚本只在 Ubuntu 上测过"
        return 1
    fi

    # 只看大版本：22.04 / 24.04 都放行，低于 22 的不放行
    local major="${VERSION_ID:-0}"
    major="${major%%.*}"
    if (( major < 22 )); then
        log error "Ubuntu ${VERSION_ID} 低于 22.04，没测过"
        return 1
    fi

    log ok "${PRETTY_NAME}"
    return 0
}

check_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        # 全新的机器上没装 docker 是正常的，下一层会装，所以只提示不阻塞
        log warn "没装 docker（装机器那一层会处理）"
        return 0
    fi
    if ! docker compose version >/dev/null 2>&1; then
        log error "docker 装了，但 docker compose 不能用（缺 compose 插件）"
        return 1
    fi
    if ! docker info >/dev/null 2>&1; then
        log error "docker 守护进程没在跑"
        return 1
    fi

    local ver
    ver="$(docker compose version --short 2>/dev/null || true)"
    log ok "docker compose ${ver:-就绪}"
    return 0
}

# 端口：80 / 443 必须能用。
#   注意"重复运行"：栈已经在跑时，这两个端口是被我们自己的 webserver 占着的，
#   那是正常现象，不算冲突。所以要分清"被谁占"。
check_port() {
    local port="$1" owner
    owner="$(docker ps --filter "publish=${port}" --format '{{.Names}}' 2>/dev/null | head -n1)"

    if [[ "$owner" == "webserver" ]]; then
        log ok "端口 ${port}：本项目 webserver 在用（重复运行，正常）"
        return 0
    fi
    if [[ -n "$owner" ]]; then
        log error "端口 ${port} 被容器「${owner}」占用，不是本项目的"
        return 1
    fi
    if [[ -n "$(ss -ltnH "sport = :${port}" 2>/dev/null)" ]]; then
        log error "端口 ${port} 被宿主机上的进程占用"
        return 1
    fi

    log ok "端口 ${port}：空闲"
    return 0
}

check_disk() {
    local avail_kb need_gb=5
    avail_kb="$(df -Pk / | awk 'NR==2 {print $4}')"

    if (( avail_kb < need_gb * 1024 * 1024 )); then
        log error "根分区只剩 $(( avail_kb / 1024 / 1024 )) GB，建议至少 ${need_gb} GB"
        return 1
    fi

    log ok "磁盘可用 $(( avail_kb / 1024 / 1024 )) GB"
    return 0
}

check_env() {
    # 必填：数据库相关，docker compose 要用
    local missing=() var
    for var in MYSQL_ROOT_PASSWORD MYSQL_USER MYSQL_PASSWORD; do
        # ${!var:-} 是"间接取值"：先把 var 展开成变量名，再取那个变量的值
        if [[ -z "${!var:-}" ]]; then
            missing+=("$var")
        fi
    done
    if (( ${#missing[@]} > 0 )); then
        log error "缺少必需的环境变量：${missing[*]}（参考 .env-example）"
        return 1
    fi
    log ok "数据库相关的环境变量齐全"

    # DOMAIN 可选：不填就是"无域名模式"（纯 HTTP）
    if [[ -z "${DOMAIN:-}" ]]; then
        log warn "没指定 DOMAIN —— 无域名模式：网站能开，但只有 HTTP，没有 HTTPS"
        return 0
    fi
    # 但只要填了 DOMAIN，就必须有 EMAIL（签发证书要邮箱）
    if [[ -z "${EMAIL:-}" ]]; then
        log error "指定了 DOMAIN 却没给 EMAIL（签发证书需要邮箱）"
        return 1
    fi

    log ok "域名模式：${DOMAIN}"
    return 0
}

# 域名解析（仅域名模式）—— 证书签不出来的头号原因就是这里
check_domain_dns() {
    # 无域名模式，跳过
    if [[ -z "${DOMAIN:-}" ]]; then
        return 0
    fi

    local resolved
    resolved="$(getent hosts "$DOMAIN" 2>/dev/null | awk '{print $1; exit}')"
    if [[ -z "$resolved" ]]; then
        log error "$DOMAIN 解析不出 IP —— 先去 DNS 加一条 A 记录指向本机"
        return 1
    fi

    # 查本机公网 IP（用第三方回显服务，可替换）
    local public_ip
    public_ip="$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
    if [[ -z "$public_ip" ]]; then
        log warn "$DOMAIN → ${resolved}（本机公网 IP 没查到，跳过比对）"
        return 0
    fi
    if [[ "$resolved" != "$public_ip" ]]; then
        log error "$DOMAIN 解析到 ${resolved}，本机公网 IP 是 ${public_ip} —— 对不上"
        return 1
    fi

    log ok "$DOMAIN → ${public_ip}"
    return 0
}

layer_health_check() {
    local failed=0

    check_root       || failed=$((failed + 1))
    check_os         || failed=$((failed + 1))
    check_docker     || failed=$((failed + 1))
    check_port 80    || failed=$((failed + 1))
    check_port 443   || failed=$((failed + 1))
    check_disk       || failed=$((failed + 1))
    check_env        || failed=$((failed + 1))
    check_domain_dns || failed=$((failed + 1))

    if (( failed > 0 )); then
        log error "体检发现 ${failed} 个阻塞问题"
        return 1
    fi

    log ok "体检通过"
    return 0
}

check_docker_compose() {
    if ! docker compose version >/dev/null 2>&1; then
        log "error" "docker compose 还不能用"
        return 1
    fi
    log "ok" "docker compose 能用了"
    return 0
}

check_docker_daemon() {
    if ! docker info >/dev/null 2>&1; then
        log "error" "docker 守护进程没在跑"
        return 1
    fi
    log "ok" "docker 守护进程已就绪"
    return 0
}

check_systemd(){
    if [[ ! -d /run/systemd/system ]]; then
        log "error" "这个环境没有 systemd（WSL1？容器？）"
        log "info" "WSL 请用 WSL2，在 /etc/wsl.conf 里加 systemd=true 后 wsl --shutdown 重启"
        return 1
    fi
    log "ok" "systemd 已就绪"
    return 0
}

main() {
    return 1
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail # 严格模式
    main "$@"
fi