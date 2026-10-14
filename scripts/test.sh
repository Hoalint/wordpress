#!/usr/bin/env bash
# test.sh -- 测试各种想法和脚本，没问题了再拼接进deploy.sh
#
# 用法：
#   bash scripts/test.sh state      # 只读：打印进入状态的判断依据，随便跑
#   sudo bash scripts/test.sh install   # 只跑装机器层（会改机器）

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# deploy.sh 末尾有 BASH_SOURCE 守卫，所以 source 进来只加载函数、不触发 main，
# 这样每一层都能单独驱动 —— 这正是"分层"能落地测试的开关。
# 注意：set -euo pipefail 只写在 main() 里，source 进来时严格模式是关的，
# 所以下面的测试入口要自己开一遍，否则测的不是真实条件。
# shellcheck source=deploy.sh
source "$SCRIPT_DIR/deploy.sh"

show_state() {
    # 只读探测。把每个状态判断的依据都打出来，方便对着看。
    echo "docker_state    = $(docker_state)"
    echo "apt_state_ok    = $(apt_state_ok && echo yes || echo no)"
    echo "network_up      = $(network_up && echo yes || echo no)"
    echo "provision_state = $(provision_state)"

    if command -v docker >/dev/null 2>&1; then
        echo "docker_version  = $(docker --version 2>/dev/null)"
        echo "compose_version = $(docker compose version --short 2>/dev/null || echo '（不可用）')"
    fi

    # 加 sudo 才有意义：非 root 跑 docker info 会因权限被拒，
    # 于是明明装好了也会被判成 daemon-down。
    if [[ "$EUID" -ne 0 ]]; then
        echo
        echo "提示：当前不是 root，docker 相关的判断可能不准（docker info 会被权限拒）"
    fi
}

main() {
    set -euo pipefail

    case "${1:-state}" in
        state)   show_state ;;
        install) install_docker ;;
        *)
            echo "用法：$0 {state|install}" >&2
            exit 2
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    main "$@"
fi
