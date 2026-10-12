#!/usr/bin/env bash
#
# deploy.sh —— 从零重建一台 WordPress 服务器
#
# 初始状态：ubuntu 系统（22.04 以上）；root/sudo 执行脚本
# 结束状态：curl http 返回 200，(有证书) curl https 返回 200
#
# 分层（详见 doc/design/从零重建-设计讨论.md 第二节）：
#   1. 体检     只读探测，随便跑，零风险        ← 本次只实现这一层
#   2. 装机器   装 docker、建目录
#   3. 生成配置 .env → nginx.conf / docker-compose.yml
#   4. 起服务   docker compose up -d（无域名模式停在这一步）
#   5. 签证书   certbot webroot 签发 + --deploy-hook 拷贝
#   6. 验收     curl 断言
#
# 流水式行动记录（原始笔记，仅供参考）：
#   操作：设置环境变量 / 环境变量渲染路径
#   操作：生成自签名证书，写到 nginx 读取的路径（比如 /etc/nginx/ssl/$DOMAIN.crt）
#   docker compose up -d      # nginx 正常启动，加载的是占位证书
#                             # *如果之前没有拿到域名就停在这一步
#   操作：certbot webroot 签发真证书到 /etc/letsencrypt/live/
#   操作：用 certbot 的 --deploy-hook 把真证书拷到 nginx 读取的路径
#   reload，证书问题解决。



# ---------------------------------------------------------------------------
# 路径：自动定位，不写死。换机器、换用户都不用改。
#   BASH_SOURCE[0] 是这个脚本自己的路径；cd 过去再 pwd 就得到它的绝对目录
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"   # deploy.sh 在 scripts/ 下，项目根在上一层

# ---------------------------------------------------------------------------
# 日志
# ---------------------------------------------------------------------------
log_info()  { echo "[信息] $*"; }
log_ok()    { echo "[ OK ] $*"; }
log_warn()  { echo "[警告] $*"; }
log_error() { echo "[错误] $*"; }

# ---------------------------------------------------------------------------
# 读取 .env
#   set -a：让 source 进来的变量自动 export，子进程（docker compose）才看得见
#   提醒：.env 会覆盖外部同名变量；想用命令行覆盖 .env 的话，这里要另想办法
# ---------------------------------------------------------------------------
load_env() {
    local env_file="$PROJECT_DIR/.env"
    if [[ -r "$env_file" ]]; then
        set -a
        # shellcheck disable=SC1090
        . "$env_file"
        set +a
        log_ok "已加载 $env_file"
    else
        log_warn "没找到 $env_file（可以从 .env-example 复制一份）"
    fi
}

# ===========================================================================
# 体检层
#
#   只读探测：不改系统，随便跑，零风险。
#
#   每个 check_* 只做一件事，用返回值说话：
#     return 0  没问题（只是想提示一下时，用 log_warn 说明）
#     return 1  阻塞，现在就得解决
#
#   体检是"收集问题"，不是"撞到第一个问题就退出"——所以下面用
#   `cmd || failed=$((failed + 1))`，而不是让 set -e 直接干掉脚本。
# ===========================================================================

check_root() {
    if [[ "$EUID" -ne 0 ]]; then
        log_error "需要 root 权限（用 sudo bash scripts/deploy.sh）"
        return 1
    fi
    log_ok "root 权限"
    return 0
}

check_os() {
    if [[ ! -r /etc/os-release ]]; then
        log_error "读不到 /etc/os-release，无法确认系统"
        return 1
    fi
    # shellcheck disable=SC1091
    . /etc/os-release

    if [[ "${ID:-}" != "ubuntu" ]]; then
        log_error "当前是 ${PRETTY_NAME:-未知系统}；本脚本只在 Ubuntu 上测过"
        return 1
    fi

    # 只看大版本：22.04 / 24.04 都放行，低于 22 的不放行
    local major="${VERSION_ID:-0}"
    major="${major%%.*}"
    if (( major < 22 )); then
        log_error "Ubuntu ${VERSION_ID} 低于 22.04，没测过"
        return 1
    fi

    log_ok "${PRETTY_NAME}"
    return 0
}

check_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        # 全新的机器上没装 docker 是正常的，下一层会装，所以只提示不阻塞
        log_warn "没装 docker（装机器那一层会处理）"
        return 0
    fi
    if ! docker compose version >/dev/null 2>&1; then
        log_error "docker 装了，但 docker compose 不能用（缺 compose 插件）"
        return 1
    fi
    if ! docker info >/dev/null 2>&1; then
        log_error "docker 守护进程没在跑"
        return 1
    fi

    local ver
    ver="$(docker compose version --short 2>/dev/null || true)"
    log_ok "docker compose ${ver:-就绪}"
    return 0
}

# 端口：80 / 443 必须能用。
#   注意"重复运行"：栈已经在跑时，这两个端口是被我们自己的 webserver 占着的，
#   那是正常现象，不算冲突。所以要分清"被谁占"。
check_port() {
    local port="$1" owner
    owner="$(docker ps --filter "publish=${port}" --format '{{.Names}}' 2>/dev/null | head -n1)"

    if [[ "$owner" == "webserver" ]]; then
        log_ok "端口 ${port}：本项目 webserver 在用（重复运行，正常）"
        return 0
    fi
    if [[ -n "$owner" ]]; then
        log_error "端口 ${port} 被容器「${owner}」占用，不是本项目的"
        return 1
    fi
    if [[ -n "$(ss -ltnH "sport = :${port}" 2>/dev/null)" ]]; then
        log_error "端口 ${port} 被宿主机上的进程占用"
        return 1
    fi

    log_ok "端口 ${port}：空闲"
    return 0
}

check_disk() {
    local avail_kb need_gb=5
    avail_kb="$(df -Pk / | awk 'NR==2 {print $4}')"

    if (( avail_kb < need_gb * 1024 * 1024 )); then
        log_error "根分区只剩 $(( avail_kb / 1024 / 1024 )) GB，建议至少 ${need_gb} GB"
        return 1
    fi

    log_ok "磁盘可用 $(( avail_kb / 1024 / 1024 )) GB"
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
        log_error "缺少必需的环境变量：${missing[*]}（参考 .env-example）"
        return 1
    fi
    log_ok "数据库相关的环境变量齐全"

    # DOMAIN 可选：不填就是"无域名模式"（纯 HTTP）
    if [[ -z "${DOMAIN:-}" ]]; then
        log_warn "没指定 DOMAIN —— 无域名模式：网站能开，但只有 HTTP，没有 HTTPS"
        return 0
    fi
    # 但只要填了 DOMAIN，就必须有 EMAIL（签发证书要邮箱）
    if [[ -z "${EMAIL:-}" ]]; then
        log_error "指定了 DOMAIN 却没给 EMAIL（签发证书需要邮箱）"
        return 1
    fi

    log_ok "域名模式：${DOMAIN}"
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
        log_error "$DOMAIN 解析不出 IP —— 先去 DNS 加一条 A 记录指向本机"
        return 1
    fi

    # 查本机公网 IP（用第三方回显服务，可替换）
    local public_ip
    public_ip="$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
    if [[ -z "$public_ip" ]]; then
        log_warn "$DOMAIN → ${resolved}（本机公网 IP 没查到，跳过比对）"
        return 0
    fi
    if [[ "$resolved" != "$public_ip" ]]; then
        log_error "$DOMAIN 解析到 ${resolved}，本机公网 IP 是 ${public_ip} —— 对不上"
        return 1
    fi

    log_ok "$DOMAIN → ${public_ip}"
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
        log_error "体检发现 ${failed} 个阻塞问题"
        return 1
    fi

    log_ok "体检通过"
    return 0
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
main() {
    set -euo pipefail # 严格模式
    log_info "=== 体检开始 ==="
    load_env

    if ! layer_health_check; then
        log_error "先把上面的阻塞问题解决掉再重跑（这个脚本可以反复跑）"
        exit 1
    fi

    log_info "=== 体检通过 ==="
    log_info "下一步（装机器 / 生成配置 / 起服务）还没实现"
}

# 被直接执行时才跑 main；被 source 进来时只加载函数，方便单独测某一层
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
