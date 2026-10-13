
```bash
# 开启 Bash 的“严格模式”：出错就停、未定义变量报错、管道错误也报错。
main() {
	set -euo pipefail # 库脚本顶层不要随便写它，写在main里
}
```

