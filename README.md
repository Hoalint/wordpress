# WordPress 一键部署

用 Docker Compose 在 Ubuntu 服务器上部署一个 WordPress 网站。跟着下面的步骤，从买服务器到打开网站大约 15 分钟。

> **当前状态**：测试版，仅支持**无域名模式**（用服务器 IP 访问，纯 HTTP）。

## 能做什么 / 不能做什么

| ✅ 能 | ❌ 不能 |
| --- | --- |
| 自动安装 Docker 和 Docker Compose | HTTPS（SSL 证书） |
| 生成 Nginx 配置并启动 WordPress | 自动备份 |
| 浏览器用 `http://服务器IP` 直接访问 | 绑定域名 |

## 准备工作

- 一台 Ubuntu 服务器（推荐 24.04），有公网 IP
- 能用 SSH 登录服务器（root 账号或 sudo）
- 云服务商的安全组 / 防火墙放行 **80 端口**

## 第一步：购买服务器

下面以 [Vultr](https://www.vultr.com) 为例，其它云厂商操作类似。

### 1. 注册账号

注册并邮件激活账号，充值后即可购买服务器（支持支付宝）。

Vultr 按小时计费。例如 $5/月的服务器，每小时约 $0.007，费用会自动从账户余额中扣除。余额可以在 **Billing** 页面查看。

> 如果实测速度不理想，可以直接删除（destroy）服务器，换个地区重新开一台。新服务器就是新 IP，IP 被墙时也可以用这个办法：**先开新服务器，再删旧的**，保证 IP 会变。

### 2. 选择服务器

点击页面左下角的 **Quick Deploy**，然后点击 **Instances**。

![Quick Deploy](assets/vultr-01-quick-deploy.png)

![Instances](assets/vultr-02-instances.png)

服务器类型选择 **Shared CPU**，再选择服务器位置。不同位置速度不同，推荐**洛杉矶**（延迟较低且比较稳定）。

![选择服务器位置](assets/vultr-03-location.png)

选择套餐。不同地区的最低价不同（纽约等地有 $3.5/月的）。**本脚本只在 $5/月套餐上测试过**，更便宜的套餐不保证能部署成功。

> $2.50/月的套餐没有 IPv4 地址，不要选。

![选择套餐](assets/vultr-04-plan.png)

![套餐列表](assets/vultr-05-plan-list.png)

关闭 **Automatic Backups**（默认开启，$1/月）：点击 **Disable**，勾选 "I understand the risk"，再点击 **Disable Auto Backups**。然后点击 **Configure**。

![关闭自动备份](assets/vultr-06-backup.png)

选择操作系统：点击系统名称，选择 **Ubuntu 24.04 LTS x64**。

![选择系统](assets/vultr-07-os.png)

最后点击 **Deploy**，等待 3～5 分钟部署完成。

![点击 Deploy](assets/vultr-08-deploy.png)

### 3. 记下 IP 和 root 密码

购买完成后，记下服务器的 IP 和 root 密码，连接服务器时需要用到。

在 **Products → Compute** 中进入服务器列表，点击服务器右侧的三个点，选择 **Server Details**，即可看到并复制 IP 和系统密码。

![IP 和密码](assets/vultr-09-password.png)

![Products → Compute](assets/vultr-10-products.png)

![Server Details](assets/vultr-11-server-details.png)

## 第二步：连接服务器

在 Windows 上按 `Win + R`，输入 `cmd` 打开终端（macOS / Linux 直接打开终端），然后输入：

```bash
ssh root@你的服务器IP
```

例如 `ssh root@43.45.43.21`。按提示输入 root 密码——**输入密码时屏幕上不会显示任何字符**，输完直接回车即可。

连接成功后会出现类似下图的提示符：

![SSH 登录成功](assets/ssh-login.png)

## 第三步：运行部署脚本

登录成功后，复制粘贴下面的命令：

```bash
git clone https://github.com/Hoalint/wordpress.git
cd wordpress
bash scripts/deploy.sh
```

这个过程会下载并安装 Docker，可能需要几分钟，期间不要关闭终端。

> 脚本可以重复运行。如果中途失败，修复问题后重新执行 `bash scripts/deploy.sh` 即可。

<!-- TODO: 部署成功示例截图 -->

## 第四步：打开网站

脚本运行结束后，在浏览器地址栏输入：

```
http://你的服务器IP
```

第一次访问会进入 WordPress 安装向导：选择语言 → 填写站点名称、管理员账号和密码 → 完成安装。

## 注意事项

- 无域名模式**只能通过 HTTP 访问**，浏览器会提示"不安全"，这是正常的。
- 当前是测试版，数据库使用的是默认密码，**请不要用于正式站点**。
- 运行脚本会安装 Docker 并修改系统配置。
- 如果出现 `[error]`，把完整的终端输出发给开发者排查。
- 与后续证书功能相关的提醒：Certbot 创建时会强制更新证书，不要频繁重启 Docker；Certbot 需要 80 端口畅通。

## 常见问题

**Q：SSH 输入密码时没有反应？**
A：正常，密码不会显示。输入完直接回车。

**Q：浏览器打不开网站？**
A：先确认云服务商的安全组 / 防火墙已放行 80 端口；地址要写 `http://`，不是 `https://`。

**Q：脚本报错了怎么办？**
A：把完整输出复制下来，通常能看出卡在哪一步。修复后重新运行 `bash scripts/deploy.sh`。
