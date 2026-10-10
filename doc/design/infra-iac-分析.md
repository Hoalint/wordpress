# infra-iac 仓库评估

> **被评估仓库**：https://github.com/grayzone-eng/infra-iac （本地克隆在 `.doc/infra-iac/`）
> **评估基准**：`wordpress/TODO.md` 中列出的 5 层设计目标（数据层 / 配置层 / 运行层 / 恢复层 / 文档层）+ 无障碍执行
> **日期**：2026-10-02
> **方法**：通读全部 9 个文件（约 47KB）；其中 2 项断言做了本地实测（见文末「验证方式」）

---

## 结论摘要

> **它的价值在「清单」，不在「实现」。**

- 文档结构和服务覆盖面比我们的 TODO 想得还全，**当检查表用很值**；
- 但主路径（`git clone` → `setup.sh`）**跑不通**，备份/恢复脚本本身有必然失败的 bug，**当代码抄会踩坑**；
- 它自己也没实现「监控 + 告警」和「异地备份 DB」，这两项正是我们 TODO 里的重点。

**一句话**：把它当作一份"部署项目该有哪些东西"的目录，而不是一份可运行的参考实现。

---

## 仓库概况

| 项          | 内容                                                                                          |
| ---------- | ------------------------------------------------------------------------------------------- |
| 定位         | 面向**成人行业**（规避 VPS BAN 风险）的 headless WordPress 基础设施                                          |
| 技术栈        | Nginx + WordPress(headless) + PostgreSQL(+PG4WP) + Redis(计划) + Certbot + Next.js(外部)        |
| 规模         | 9 个文件，`docker-compose.yml` + 3 个脚本 + nginx conf + init.sql + README + .env.example          |
| Git        | **仅 1 个 commit**（`initial commit`）                                                          |
| 目标         | RTO 30 分钟 / RPO 24 小时                                                                       |
| 声明目标 vs 实际 | README 引用的 3 个"关联仓库"（`../headless-wp`、`../media-pipeline`、`../shift-api`）**均不存在** → 文档比实现完整 |

**架构**（原文 ASCII 图）：Internet → Nginx(反代/SSL 终止) → WordPress(PHP-FPM) → PostgreSQL；前端 Next.js 部署在 Vercel 走 REST API；媒体走 Bunny.net CDN。

---

## 逐条对照我们的设计目标

### 1. 配置层：基础设施即代码 / 可重建 —— ✅ 有可取之处

| 它的做法                                                            | 位置                                      | 对我们的价值                                                             |
| --------------------------------------------------------------- | --------------------------------------- | ------------------------------------------------------------------ |
| `.env.example` 模板 + 启动时校验必需变量（`required_vars` 循环 + `${!var:-}`） | `scripts/setup.sh:47-52`、`.env.example` | ⭐ **直接可用**。我们的 `.env` 被 gitignore，但没有 `.env.example`，"从零重建"要凭记忆填变量 |
| cron 写成 `/etc/cron.d/infra-iac` 独立文件，由 `setup.sh` 生成            | `scripts/setup.sh:161-176`              | ⭐⭐ 比手工 `crontab -e` 好：声明式、可版本化、重建时自动恢复。我们目前还是手工步骤                  |
| README 第一屏写死 `RTO: 30分 / RPO: 24時間`                             | `README.md:15-18`                       | 符合"RTO 明确"的要求，把它变成文档首屏而非散落各处                                       |
| 从零重建的命令块（4 行）                                                   | `README.md:81-86`                       | 重建路径写进 README，而不是只存在于脑子里                                           |

**反面教材**：nginx 配置写死 `YOUR_DOMAIN.com`（`nginx/default.conf:22,39,42-43`），而 `.env` 里是 `your-domain.com`（`.env.example:8`，**连字符 vs 下划线**），且**没有任何 envsubst / 模板渲染步骤**。
→ 启示：如果我们在 nginx.conf 里用占位符，**必须选定一种渲染机制**（envsubst 或手工改死二选一），不能两处各写一套。

### 2. 数据层：自动备份 + 异地 + 可验证 —— ⚠️ 部分可取，关键目标未实现

**可取**

- **子命令式 CLI**：`./scripts/backup.sh db|media|all|verify`、`./scripts/restore.sh list|db|runbook|help`。人只需记 4 个动词，接口设计值得照抄。
- **保留策略声明式**：`BACKUP_KEEP_DAYS: 7 / BACKUP_KEEP_WEEKS: 4 / BACKUP_KEEP_MONTHS: 3`（`docker-compose.yml:145-147`）。
- **`verify` 作为独立子命令**的理念。
- **破坏性操作二次确认**要求输入完整 `yes`（而非 `y`）（`scripts/restore.sh:71-75`）。

**未实现我们最在意的「异地」**

- DB 备份落在宿主机 `./backups/postgres`（`docker-compose.yml:150`），异地只覆盖媒体文件（Bunny.net）。
- `pgbackup` 容器挂在 `internal: true` 的网络上（`docker-compose.yml:167`）—— **它根本没有出网能力**。
- 注释写着"挂载到宿主机再同步到外部存储"，但**仓库里没有任何脚本做这件事**。

→ 这正是 TODO 里那句「VPS 挂了，备份也跟着挂」。**启示：异地这一步必须显式实现并验证，别信"先落本地再同步"的注释。**

**「可验证」是打折的**：`verify_backup()` 只做 `gzip -t`（`scripts/backup.sh:149`）—— 验证的是压缩包没坏，**不是能导回去**。
→ 真正的可验证应该是：恢复到一个临时库/临时容器，确认能起来。

### 3. 运行层：自动更新 + 监控 + 告警 —— ✅ 有两条立刻能抄

**⭐⭐ 最划算：日志轮转**（每个服务都配了）

```yaml
logging:
  driver: "json-file"
  options:
    max-size: "10m"
    max-file: "3"
```

我们的生产容器**日志目前是无限增长**的。改动成本极低、收益立刻。

**⭐ 第二条：healthcheck + 就绪依赖**

```yaml
healthcheck:
  test: ["CMD-SHELL", "pg_isready -U ${POSTGRES_USER} -d ${POSTGRES_DB}"]
  interval: 10s
  timeout: 5s
  retries: 5
```

配合 `depends_on: {postgres: {condition: service_healthy}}`（`docker-compose.yml:120-124, 87-89`）。
我们的 compose 只有 `depends_on` —— 那只保证启动**顺序**，不保证 DB **就绪**；WordPress 起得比 MySQL 快时就是经典首启失败。

**Nginx 加固（对我们那个真实生产站直接适用，尽管它是为 headless 设计的）**

| 它的配置 | 位置 | 我们的现状 | 建议 |
|---|---|---|---|
| `location = /xmlrpc.php { deny all; return 403; }` | `nginx/default.conf:71-74` | 暴露 | ⭐ 直接抄。xmlrpc 是 WordPress 暴力破解/反射放大头号入口 |
| `location ~* /uploads/.*\.php$ { deny all; }` | `nginx/default.conf:146-149` | 暴露 | ⭐⭐ 直接抄。上传目录执行 PHP = WebShell 上传的经典利用链 |
| `limit_req_zone $binary_remote_addr zone=wp_login:10m rate=5r/m;` + `wp-login.php` 限速 | `nginx/default.conf:14, 88-100` | 无限速 | ⭐ 抄 `limit_req` 部分（IP 白名单那套对我不适用，除非有固定 IP） |
| `location ~ /\. { deny all; }`、`location ~ wp-config\.php { deny all; }` | `nginx/default.conf:77-85` | 未封 | 可抄 |
| HSTS 已启用 `max-age=63072000`、`Referrer-Policy: strict-origin-when-cross-origin` | `nginx/default.conf:55-59` | 我的是 CSP + X-Frame-Options，HSTS 注释掉 | 可对比斟酌 |
| `server_tokens off` | — | 未设 | 可抄 |

**缺口**：它自己**也没有** HTTP / 磁盘 / 内存监控，告警只有一个 `mail` 命令兜底且只出现在 `backup.sh` 里。我们 TODO 里的"监控 + 告警"它同样没做。

### 4. 恢复层：文档 + 演练 —— ⭐⭐ 有一个真正的好点子

**`./scripts/restore.sh runbook`**

把故障恢复 checklist **内嵌进脚本**，每步带时间预算（`[ ] Step 1 (0〜5分)`），与脚本同仓库同版本，**永远不会脱节**（`scripts/restore.sh:101-146`）。

→ 这比"一份 RECOVERY.md"的纯 markdown 方案更好：**markdown 会被遗忘，`runbook` 子命令不会**。建议采纳这个形式。

**但它同时是最好的反例**：README 标称 RTO 30 分钟，而 `restore.sh db` 本身**跑不通**（见下节 #4）。
→ **「有文档」是纸面的，「演练过」才是真的。** 这恰好证明 TODO 里"演练至少一次"不能省。

### 5. 文档层：未来的你能看懂 —— ✅ 整体结构值得借鉴

README 骨架：概要 → ASCII 架构图 → **技术选型理由（表格）** → 安全设计 → 目录构成 → 设置步骤 → 备份恢复。

两个特别建议学的写法：

1. **攻击面清单**（`README.md:94-108`）—— 一屏说清安全边界：

   ```
   外部に公開するエンドポイント:
     ✓ /wp-json/          — REST API（レートリミット付き）
     ✓ /.well-known/      — Let's Encrypt認証
   制限するエンドポイント:
     ⚠ /wp-admin/         — 管理者IPのみ
   完全ブロック:
     ✗ /xmlrpc.php        — 403
     ✗ /uploads/*.php     — 403（シェルアップロード攻撃対策）
     ✗ /.env              — 403
   ```

2. **ASCII 架构图**（`README.md:24-49`）—— 能进 Git、能在终端看、不像图片会丢。

3. **技术选型理由表**（为什么 PostgreSQL 而非 MySQL、为什么加 Redis）—— 把"当时怎么想的"留下来。

### 6. 无障碍执行：人只需要输命令 —— ✅ 模板可直接复用

`scripts/setup.sh` 的脚手架写得很规范，可整体借用：

- 颜色分级日志：`log_info / log_success / log_warn / log_error`（含自动 exit 1）
- `set -euo pipefail`
- root 校验（`$EUID -ne 0`）
- OS 校验（读 `/etc/os-release`，非 Ubuntu/Debian 仅告警）
- 幂等检测（`command -v docker` 已装则跳过）
- 依赖等待（起容器后 `sleep 30` + 健康检查）
- 交互确认（`read -p ... [y/N]`）
- 结束时打印"下一步"和日志查看命令（`setup.sh:190-199`）

---

## 可直接采纳的清单（按性价比排序）

| 优先级 | 项 | 来源位置 | 落到哪 |
|---|---|---|---|
| 1 | 容器日志轮转 `max-size/max-file` | `docker-compose.yml` 各服务 | 我们的 `docker-compose.yml` |
| 2 | nginx 封禁 `/xmlrpc.php`、`/uploads/*.php` | `nginx/default.conf:71-74, 146-149` | 我们的 `nginx-conf/nginx.conf` |
| 3 | `wp-login.php` 限速（`limit_req`） | `nginx/default.conf:14, 88-100` | 同上 |
| 4 | DB `healthcheck` + `condition: service_healthy` | `docker-compose.yml:120-124, 87-89` | 我们的 `docker-compose.yml` |
| 5 | `.env.example` + 变量校验 | `.env.example`、`setup.sh:47-52` | 我们仓库根 |
| 6 | cron 用 `/etc/cron.d/` 声明式文件 | `setup.sh:161-176` | 替代手工 `crontab -e` |
| 7 | `runbook` 作为脚本子命令 | `restore.sh:101-146` | 替代纯 RECOVERY.md |
| 8 | 破坏性操作需输入完整 `yes` | `restore.sh:71-75` | 我们的恢复脚本 |
| 9 | README 的"攻击面清单" + ASCII 架构图写法 | `README.md:24-49, 94-108` | `wordpress/Readme.md` |
| 10 | 连字符/占位符渲染机制统一 | 反面教材 | 我们的 nginx 配置 |

---

## 已知缺陷 —— 参考它的脚本时必须避开

| # | 位置 | 问题 | 后果 |
|---|---|---|---|
| 1 | `docker-compose.yml:59` + `setup.sh:137, 166` | certbot 的 entrypoint 是 `/bin/sh -c 'trap exit TERM; while :; do certbot renew; sleep 12h & wait $!; done;'`，**不接收参数**。而调用方式是 `docker compose run --rm certbot certonly ...` —— `docker compose run` **保留 entrypoint**，`certonly` 等成为 `sh -c` 的位置参数被丢弃 | 命令**永久挂起**在续期循环里，**永远签不出证书**；cron 里的续期同样从不执行。修复：加 `--entrypoint certbot` |
| 2 | `nginx/default.conf:38, 42-43` + `setup.sh:117` | 先 `up -d nginx`，但 443 块引用尚不存在的证书文件；nginx 遇 `ssl_certificate` 文件缺失会 `[emerg] cannot load certificate` **拒绝启动** | 80 端口也无人监听 → ACME challenge 无法应答 → **证书也签不了**（鸡生蛋死循环） |
| 3 | `scripts/backup.sh:124, 126` | `((uploaded++))` / `((skipped++))` 配合 `set -e`：变量为 0 时后自增返回旧值 0，退出码为 1 | **实测确认**：处理第一个文件即整个脚本退出，**媒体备份必然失败**。应写 `uploaded=$((uploaded+1))` |
| 4 | `scripts/restore.sh:80-84` | psql 默认连到 `${POSTGRES_DB}`，然后执行 `DROP DATABASE ${POSTGRES_DB}` | PostgreSQL 拒绝删除"当前打开的数据库"，**恢复必然失败**。需加 `-d postgres` |
| 5 | `docker-compose.yml:86, 31` | 引用 `./wordpress/wp-config-extra.php` 与 `./nginx/snippets`，**两个路径在仓库里都不存在** | Docker 会把它们当目录创建后挂载；`git clone` 后起不来 |
| 6 | `scripts/setup.sh:94` | `ufw allow from 172.16.0.0/12` 想限制 Docker 内部网络 | Docker 自行插入 iptables 规则**绕开 ufw**，这条无实际约束力。真要限制得用 `DOCKER-USER` 链 |
| 7 | `docker-compose.yml:50-59` + `setup.sh:166` | certbot 容器自带 12 小时续期循环，cron 里又跑一次 | 冗余（certbot 有锁，不致命，但说明设计没收敛） |
| 8 | `scripts/backup.sh:137-156` | `verify` 只做 `gzip -t` | 「可验证」名不副实 |
| 9 | `wordpress:6.5-php8.2-fpm-alpine` + PostgreSQL | 需要 PG4WP 插件才能让 WordPress 跑在 PostgreSQL 上，但 compose 里没有安装/启用它的任何步骤 | 架构声明与实际不符 |

---

## 建议怎么用它

**抄**：日志轮转、healthcheck、nginx 加固（xmlrpc / uploads / 限速）、声明式 cron、`runbook` 子命令、破坏性操作确认、`.env.example` + 变量校验、备份保留策略、README 攻击面清单写法。

**别抄**：headless / Next.js 分离架构、PG4WP（把 WordPress 硬塞进 PostgreSQL，脆弱且它自己都没配好）、Bunny.net + 成人行业 VPS 选型（与博客站无关）、**它的脚本实现**（上表 9 个坑）。

**顺带提醒**：`infra-iac/.git` 是那个仓库的完整克隆。外层仓库目前是 `?? .doc/` 未追踪，若执行 `git add .doc/`，内层 `.git` 会让 Git 按 gitlink（子模块语义）处理而非普通目录。要么删掉 `infra-iac/.git`，要么在外层 `.gitignore` 排除。

---

## 验证方式

| 论断 | 验证手段 |
|---|---|
| `set -e` 下 `((x++))` 首次即退出 | **本地实测**（bash，变量从 0 起，循环未打印任何一轮即退出，退出码 1）；对照组 `x=$((x+1))` 正常跑完 |
| `sh -c 'script' arg0 arg1` 丢弃多余参数 | **本地实测**（确认 `certonly` 成为 `$0`，脚本体不引用则参数不可达） |
| 其余各项 | 静态阅读 + 配置语义推理（本地无 Docker 环境，未做端到端验证） |

> 若日后要引用本文件的结论，请注意上表区分：只有前两项是实测，其余是静态分析。
