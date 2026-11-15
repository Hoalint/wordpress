#!/usr/bin/env bash
# test.sh -- 测试各种想法和脚本，没问题了再拼接进deploy.sh
# 环境：docker pull ubuntu:24.04，用完记得销毁资源
# docker run -it --rm --name ubuntu-test -v /d/CODES/wordpress:/root/wordpress ubuntu:24.04 "/bin/bash"
# TODO: 但是这样还找不到脚本，得手动运行： bash ~/wordpress/scripts/test.sh #later


# 测试各种想法和脚本，没问题了再拼接进deploy.sh
main() {
    source "$SCRIPT_DIR/deploy.sh"
    generate_configs
    # docker compose up -d db wordpress webserver
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
    main "$@"
fi
