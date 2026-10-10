## 一、`envsubst` 是什么

`envsubst` 是 GNU gettext 包里的一个小工具，功能极简：**读取文本，把里面的 `$VAR` 或 `${VAR}` 替换成当前环境变量的值，输出结果。**

它本身不关心你用它做什么，但在运维脚本里，它最常见的用途是**配置模板渲染**。

### 一个最小例子

模板文件 `nginx.conf.template`：

```nginx
server {
    listen 80;
    server_name ${DOMAIN};
    root /var/www/${SITE_NAME};
}
```

执行：

```bash
export DOMAIN=example.com
export SITE_NAME=mysite
envsubst < nginx.conf.template > /etc/nginx/conf.d/site.conf
```

输出：

```nginx
server {
    listen 80;
    server_name example.com;
    root /var/www/mysite;
}
```

### 为什么脚本里常用它

- **不引入额外依赖**：`envsubst` 通常随 `gettext` 预装，Ubuntu/Debian 上 `apt install gettext` 即可。
- **模板和值分离**：模板文件可以进 Git，值通过环境变量注入，避免把密码、域名硬编码进仓库。
- **适合幂等脚本**：每次运行都从模板重新生成配置，结果一致。

### 常见搭配方式

```bash
# 只替换指定变量，避免误替换其他 $ 符号
envsubst '${DOMAIN} ${SITE_NAME}' < template > output

# 配合 here-doc
envsubst <<EOF
server_name ${DOMAIN};
EOF
```

注意：如果不指定变量列表，`envsubst` 会把所有 `$VAR` 都替换掉，包括 Nginx 配置里可能存在的 `$host`、`$remote_addr` 等运行时变量。**这是一个常见坑。**

## 二、哪些数据应该进环境变量

核心判断标准：**这个值是否随部署环境变化，且不应该硬编码进代码或仓库。**

### 适合放环境变量的

| 类型     | 例子                             | 原因         |
| ------ | ------------------------------ | ---------- |
| 环境标识   | `ENV=production`、`DEBUG=false` | 不同环境值不同    |
| 连接信息   | `DB_HOST`、`REDIS_URL`          | 不同环境指向不同服务 |
| 密钥凭证   | `API_KEY`、`DB_PASSWORD`        | 不能进 Git    |
| 可调参数   | `WORKER_COUNT`、`LOG_LEVEL`     | 部署时可能需要调整  |
| 域名/URL | `DOMAIN`、`BASE_URL`            | 不同环境不同     |
| 路径     | `DATA_DIR`、`LOG_DIR`           | 可能因系统而异    |

### 不适合放环境变量的

| 类型 | 例子 | 原因 |
|---|---|---|
| 固定常量 | `MAX_RETRY=3`（代码逻辑决定） | 放代码里更清晰 |
| 结构化配置 | 整个 JSON/YAML 配置 | 环境变量不适合嵌套结构 |
| 敏感但需版本控制 | 证书文件内容 | 应放密钥管理服务 |
| 频繁变化的值 | 请求级 token | 不是部署级配置 |
| 大量配置项 | 50+ 个变量 | 应改用配置文件 |

### 一个实用原则

> **环境变量管“部署差异”，配置文件管“应用逻辑”，密钥管理服务管“敏感凭证”。**

三者边界：

- `DOMAIN=example.com` → 环境变量
- `max_connections: 100` → 配置文件
- `DB_PASSWORD` → 密钥管理（Vault、AWS Secrets Manager），运行时注入环境变量

### 不要做的事

- **不要把 `.env` 文件提交到 Git**。用 `.env.example` 做模板。
- **不要把所有配置都塞进环境变量**。12-Factor App 提倡环境变量，但它也说过“有时用配置文件更合适”。
- **不要用环境变量传复杂结构**。`CONFIG='{"a":{"b":1}}'` 这种是反模式。

## 三、脚本如何与 env 互动

### 1. 读取环境变量

```bash
#!/usr/bin/env bash
set -euo pipefail

# 带默认值
DOMAIN="${DOMAIN:-example.com}"
PORT="${PORT:-8080}"

# 必填检查
: "${DB_PASSWORD:?DB_PASSWORD is required}"
```

`${VAR:-default}` 和 `${VAR:?message}` 是脚本里最常用的两个写法。

### 2. 设置环境变量

```bash
# 当前 shell 有效
export DOMAIN=example.com

# 只对单条命令有效
DOMAIN=example.com envsubst < template > output

# 从文件加载
set -a
source .env
set +a
```

`set -a` 让 `source` 进来的变量自动 `export`，`set +a` 恢复。

### 3. 传递给孩子进程

```bash
# 子进程继承
export DOMAIN
bash deploy.sh

# 只传特定变量
DOMAIN=example.com bash deploy.sh
```

关键点：**只有 `export` 过的变量才会被子进程继承。** 普通赋值 `DOMAIN=x` 不会。

### 4. 在 Ansible 里

Ansible 有自己的一套变量体系，但可以通过 `environment` 关键字传给远程命令：

```yaml
- name: 渲染 Nginx 配置
  template:
    src: nginx.conf.j2
    dest: /etc/nginx/conf.d/site.conf
  # 或者用 shell + envsubst
- name: 用 envsubst 渲染
  shell: envsubst < /tmp/nginx.template > /etc/nginx/conf.d/site.conf
  environment:
    DOMAIN: "{{ domain }}"
    SITE_NAME: "{{ site_name }}"
```

注意 Ansible 的 `template` 模块本身就是 Jinja2 渲染，通常不需要 `envsubst`。`envsubst` 更适合纯 Bash 脚本场景。

### 5. 安全注意

```bash
# 错误：密码出现在 ps 输出里
DB_PASSWORD=secret bash deploy.sh

# 更好：从文件或密钥服务读取
DB_PASSWORD="$(cat /run/secrets/db_password)" bash deploy.sh
```

环境变量不是绝对安全的——同机器上有权限的用户可以通过 `/proc/<pid>/environ` 读到。真正敏感的值应该用密钥管理服务，运行时短暂注入。

## 四、回到你的脚本场景

你的部署脚本可能这样用：

```bash
#!/usr/bin/env bash
set -euo pipefail

# 1. 读取配置
DOMAIN="${DOMAIN:-}"
EMAIL="${EMAIL:-}"
SITE_NAME="${SITE_NAME:-wordpress}"

# 2. 校验
if [[ -z "$DOMAIN" ]]; then
    echo "未指定域名，使用 HTTP 模式"
    SSL_ENABLED=false
else
    SSL_ENABLED=true
fi

# 3. 渲染模板
export DOMAIN SITE_NAME
envsubst '${DOMAIN} ${SITE_NAME}' < templates/nginx.conf.template > /etc/nginx/conf.d/site.conf

# 4. 验证
nginx -t
systemctl reload nginx
```

对应的用户文档只需要写：

> 运行 `DOMAIN=example.com EMAIL=you@example.com bash deploy.sh`  
> 不指定域名则自动进入 HTTP 模式。

这样模板、脚本、文档三者的边界就清楚了：**模板管结构，环境变量管差异，脚本管流程，文档管操作。**