#!/usr/bin/env bash
#
# deploy.sh —— 从零重建一台 WordPress 服务器
#
# 初始状态：ubuntu 系统（22.04 以上）；root/sudo 执行脚本
# 结束状态：curl http 返回 200，(有证书) curl https 返回 200
#
# 分层（详见 doc/design/从零重建-设计讨论.md 第二节）：
#   1. 体检     只读探测，随便跑，零风险  (update:更完善的体检在get_status.sh，deploy中只保留必要的)
#   2. 装机器   装 docker、建目录   ← 本次只实现这一层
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
#   reload，证书问题解决

# test data
load_testdata(){
    # export DOMAIN="your_domain.com"
    # export EMAIL="your@email.com"
    export MYSQL_ROOT_PASSWORD="your_root_password"
    export MYSQL_USER="your_wordpress_database_user"
    export MYSQL_PASSWORD="your_wordpress_database_password"
}

# "[等级]" "信息"
log() {
    local level="$1"
    shift || true
    printf '[%s] %s\n' "$level" "$*"
}

check_root() {
    if [[ "$EUID" -ne 0 ]]; then
        log "error" "需要 root 权限（用 sudo bash scripts/deploy.sh）"
        return 1
    fi
    log "ok" "root 权限"
    return 0
}


check_os() {
    if [[ ! -r /etc/os-release ]]; then
        log "error" "读不到 /etc/os-release，无法确认系统"
        return 1
    fi
    # shellcheck disable=SC1091
    . /etc/os-release

    if [[ "${ID:-}" != "ubuntu" ]]; then
        log "error" "当前是 ${PRETTY_NAME:-未知系统}；本脚本只在 Ubuntu 上测过"
        return 1
    fi

    # 只看大版本：22.04 / 24.04 都放行，低于 22 的不放行
    local major="${VERSION_ID:-0}"
    major="${major%%.*}"
    if (( major < 22 )); then
        log "error" "Ubuntu ${VERSION_ID} 低于 22.04，没测过"
        return 1
    fi

    log "ok" "${PRETTY_NAME}"
    return 0
}

check_disk() {
    local avail_kb need_gb=5
    avail_kb="$(df -Pk / | awk 'NR==2 {print $4}')"

    if (( avail_kb < need_gb * 1024 * 1024 )); then
        log "error" "根分区只剩 $(( avail_kb / 1024 / 1024 )) GB，建议至少 ${need_gb} GB"
        return 1
    fi

    log "ok" "磁盘可用 $(( avail_kb / 1024 / 1024 )) GB"
    return 0
}

check_domain_email() {
    # (sudo) DOMAIN=your_domain.com EMAIL=you@example.com bash scripts/test.sh
    if [[ -n "${DOMAIN:-}" && -z "${EMAIL:-}" ]]; then
        log "error" "设置了 DOMAIN 就必须同时设置 EMAIL"
        return 1
    fi
    log "ok" "您的域名是${DOMAIN:-}，邮箱是${EMAIL:-}，请留意消息"
    return 0
}

check_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        log warn "没装 docker"
        return 1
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


# TODO_test:要绑域名
check_domain_dns() {
    # 无域名模式，跳过
    if [[ -z "${DOMAIN:-}" ]]; then
        return 0
    fi

    local resolved
    resolved="$(getent hosts "$DOMAIN" 2>/dev/null | awk '{print $1; exit}')"
    if [[ -z "$resolved" ]]; then
        log "error" "$DOMAIN 解析不出 IP —— 先去 DNS 加一条 A 记录指向本机"
        return 1
    fi

    # 查本机公网 IP（用第三方回显服务，可替换）
    local public_ip
    public_ip="$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
    if [[ -z "$public_ip" ]]; then
        log "warn" "$DOMAIN → ${resolved}（本机公网 IP 没查到，跳过比对）"
        return 0
    fi
    if [[ "$resolved" != "$public_ip" ]]; then
        log "error" "$DOMAIN 解析到 ${resolved}，本机公网 IP 是 ${public_ip} —— 对不上"
        return 1
    fi

    log "ok" "$DOMAIN → ${public_ip}"
    return 0
}

# 检查用户准备的环境条件
require_prerequisites() {
    local failed=0
    check_root         || failed=$((failed + 1))
    check_os           || failed=$((failed + 1))
    check_disk         || failed=$((failed + 1))
    # check_domain_email || failed=$((failed + 1))
    # check_domain_dns   || failed=$((failed + 1))
    # check_network # haolint:vultr的服务器，应该不会有网络问题
    if (( failed > 0 )); then
        log "info" "体检发现 ${failed} 个阻塞问题，请处理后重试"
        return 1
    fi
    log "ok" "体检通过"
    return 0
}

# TODO_test：拉docker守护进程，得在云主机测
ensure_docker_daemon() {
    if [[ ! -d /run/systemd/system ]]; then
        # /run/systemd/system 存在 = systemd 是 PID 1，这是判断"能不能用 systemctl"
        # 的标准做法。
        log "warn" "这个环境没有 systemd（WSL1？容器？），没法 enable/start docker"
        log "info" "WSL 请用 WSL2，在 /etc/wsl.conf 里加 systemd=true 后 wsl --shutdown 重启"
        # 最后挣扎一下 SysV 兼容入口；失败也不算错，交给下面的轮询去判定。
        # 不在这里 `nohup dockerd &` 硬拉：那会让 docker 脱离 systemd 管辖，
        # 重启即失效，还留下没人管的进程。
        service docker start >/dev/null 2>&1 || true
    else
        # enable（开机自启）+ now（现在就起），一条命令两个语义，本身幂等
        systemctl enable --now docker
    fi

    # 轮询等守护进程就绪。为什么不能起完就往下走：containerd 要先起、
    # dockerd 要建 unix socket，这些都是异步的。
    local i
    for (( i = 0; i < 30; i++ )); do
        if docker info >/dev/null 2>&1; then
            log "ok" "docker 守护进程已就绪"
            return 0
        fi
        sleep 1
    done

    log "error" "等了 30 秒 docker 守护进程还没起来（用 systemctl status docker 看原因）"
    return 1
}

# https://docs.docker.com/engine/install/ubuntu/#install-using-the-repository
install_docker() {
    # Add Docker's official GPG key:
    apt update ;
    # ls -l /etc/localtime
    printf 'Etc\nUTC\n' | apt-get install -y tzdata ;
    apt install -y ca-certificates curl ;
    # 天然幂等
    install -m 0755 -d /etc/apt/keyrings ;
    # 总是会覆盖公钥文件，也算是一种幂等
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc ;
    chmod a+r /etc/apt/keyrings/docker.asc ;
    # Add the repository to Apt sources:
    install -m 0755 -d /etc/apt/sources.list.d
    # 总是会覆盖文件，视同幂等
    tee /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF
    apt update
    apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin ;
    apt update ;
}

# 使用envsubst渲染模板，原子替换
render_template() {
    local src="$1" dst="$2" vars="${3-}" tmp

    if ! command -v envsubst >/dev/null 2>&1; then
        log "error" "缺少依赖gettext-base"
    fi

    # 默认只替换 DOMAIN，保持向后兼容
    if [[ -z "$vars" ]]; then
        vars='${DOMAIN}'
    fi
    # 临时文件放在目标同目录 → 下面的 mv 是原子替换，不会跨文件系统
    tmp="$(mktemp "${dst}.XXXXXX")" || return 1
    if ! envsubst "$vars" < "$src" > "$tmp"; then
        rm -f "$tmp"
        log "error" "渲染失败：$src"
        return 1
    fi
    chmod 0644 "$tmp"

    # 兜底：模板里变量名写错了会剩下 ${...}，趁早发现
    if grep -qF '${' "$dst"; then
        log "error" "${dst}里还有未替换的占位符，检查模板变量名"
        return 1
    fi
    mv -f "$tmp" "$dst"
}

# 从模板生成配置，每次都替换
generate_configs() {
    local mode="${1:-no-domain}"
    local TEMPLATE_DIR="$PROJECT_DIR/templates"
    local NGINX_DIR="$PROJECT_DIR/nginx-conf"

    # 处理 nginx.conf
    render_template "$TEMPLATE_DIR/nginx.conf.$mode" "$NGINX_DIR/nginx.conf" '${DOMAIN}'|| return 1

    # 处理 .env
    if [[ -e "$PROJECT_DIR/.env" ]]; then
        log "ok" ".env已存在，保留不动"
        log "info" "ps:如果想在无域名和有域名之间转换，请创建新实例，自己处理数据迁移"
        return 0
    else
        render_template "$TEMPLATE_DIR/.env-template" "$PROJECT_DIR/.env" '${DOMAIN} ${EMAIL} ${MYSQL_ROOT_PASSWORD} ${MYSQL_USER} ${MYSQL_PASSWORD}'|| return 1
        # TODO_test:不太清楚怎么设置环境变量的权限
        install -m 0600 "$PROJECT_DIR/.env"
        log "warn" "已从模板创建 .env，请确认内容"
    fi
}


# 装机器
provision_layer() {
    check_docker || install_docker
    ensure_docker_daemon
    apt-get install -y gettext-base

}



main() {
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
    load_testdata
    require_prerequisites
    provision_layer
    local mode="no-domain"
    if [[ -z "${DOMAIN:-}" ]]; then
        mode="no-domain"
        generate_configs $mode
        # docker 会无视ufw，目前不用管防火墙
        docker compose up -d db wordpress webserver
    else
        mode="domain"
        # check_domain_dns
        check_domain_email
        # generate_configs $mode
        # docker compose up -d db wordpress webserver certbot
    fi

}

# 被直接执行时才跑 main；被 source 进来时只加载函数，方便单独测某一层
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    main "$@"
fi
