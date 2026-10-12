#!/usr/bin/env bash

# test.sh -- 测试各种想法和脚本




main() {
    set -euo pipefail 
    echo "you are `whoami`"

}


if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi