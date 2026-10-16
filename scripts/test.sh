#!/usr/bin/env bash
# test.sh -- 测试各种想法和脚本，没问题了再拼接进deploy.sh
# 环境：docker pull ubuntu:24.04，用完记得销毁资源


main() {
    # shellcheck source=deploy.sh
    source "$SCRIPT_DIR/deploy.sh"
    install_docker
    return 1
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    main "$@"
fi
