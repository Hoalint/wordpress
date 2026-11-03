#!/usr/bin/env bash
# test.sh -- 测试各种想法和脚本，没问题了再拼接进deploy.sh
# 环境：docker pull ubuntu:24.04，用完记得销毁资源
# docker run -it --rm --name ubuntu-test -v /d/CODES/wordpress:/root ubuntu:24.04 "/bin/bash"
# TBD: 但是这样还找不到脚本，得手动运行： bash ~/scripts/test.sh # haolint:以后处理

render_template() {
    local src="$1" dst="$2" tmp
    # 临时文件放在目标同目录 → 下面的 mv 是原子替换，不会跨文件系统
    tmp="$(mktemp "${dst}.XXXXXX")" || return 1
    if ! envsubst '${DOMAIN}' < "$src" > "$tmp"; then
        rm -f "$tmp"
        log "error" "渲染失败：$src"
        return 1
    fi
    chmod 0644 "$tmp"
    mv -f "$tmp" "$dst"
}

generate_configs() {
    local mode

    # 先校验，再决定形态
    if [[ -n "${DOMAIN:-}" && -z "${EMAIL:-}" ]]; then
        log "error" "设置了 DOMAIN 就必须同时设置 EMAIL"
        return 1
    fi
    mode="no-domain"
    [[ -n "${DOMAIN:-}" ]] && mode="domain"

    if ! command -v envsubst >/dev/null 2>&1; then
        log "error" "缺 envsubst（apt-get install -y gettext-base）"
        return 1
        log "error" "缺 envsubst（apt-get install -y gettext-base）"
        return 1
    fi

    render_template "$TEMPLATE_DIR/nginx.conf.$mode" "$NGINX_DIR/nginx.conf" || return 1

    # 兜底：模板里变量名写错了会剩下 ${...}，趁早发现
    if grep -qF '${' "$NGINX_DIR/nginx.conf"; then
        log "error" "nginx.conf 里还有未替换的占位符，检查模板变量名"
        return 1
    fi

    log "ok" "已生成 nginx.conf（$mode 形态）"
}

# 测试各种想法和脚本，没问题了再拼接进deploy.sh
main() {
    # source "$SCRIPT_DIR/deploy.sh"

    return 1
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
    TEMPLATE_DIR="$PROJECT_DIR/templates"
    NGINX_DIR="$PROJECT_DIR/nginx-conf"
    main "$@"
fi
