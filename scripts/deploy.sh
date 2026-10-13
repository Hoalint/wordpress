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

log() {
    # "[等级]" "信息"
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

check_email() {
    if [[ -z "${EMAIL:-}" ]]; then
        log "error" "请准备邮箱"
        return 1
    fi
    log "ok" "您的邮箱是$DOMAIN，请留意消息"
    return 0
}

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

check_prerequisites() {
    local failed=0
    check_root       || failed=$((failed + 1))
    check_os         || failed=$((failed + 1))
    check_disk       || failed=$((failed + 1))
    check_email      || failed=$((failed + 1))
    check_domain_dns || failed=$((failed + 1))

    if (( failed > 0 )); then
        log "info" "体检发现 ${failed} 个阻塞问题，请处理后重试"
        return 1
    fi
    log "ok" "体检通过"
    return 0
}


# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
main() {
    set -euo pipefail 
    check_prerequisites

}

# 被直接执行时才跑 main；被 source 进来时只加载函数，方便单独测某一层
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
