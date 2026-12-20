 **当前进度**（详细讨论见 `doc/design/从零重建-设计讨论.md`）

| 阶段                  | 状态            |
| ------------------- | ------------- |
| 分析参考实现              | ✅ 完成          |
| 设计框架（分层 / 状态机 / 体检） | ✅ 完成          |
| 证书自举方案              | ⬜ 没定          |
| 无域名模式               | ✅ 完成          |
| 环境变量渲染              | ⬜ 未决：两种形态怎么产出 |
| `scripts/deploy.sh` | 🚧 进行中        |
| `restore.sh`        | ⬜ 未开始         |
| 备份 / 监控 / 验收        | ⬜ 未开始         |

- [ ] 传github
	- [x] 清理 @tmp.md 
	- [x] 忽略文档，清理个人痕迹@\*ignore
		- [ ] 先push一次看看效果
	- [ ] 写文字版部署教程 @README.md @ doc/deploy-for-users.md
- [ ] test.sh
	- [ ] 现有的启动命令找不到脚本，得手动运行： bash ~/scripts/test.sh #later
- [ ] 改进文档管理 #later
- [ ] deploy.sh
	`不管用户有没有域名，都要起一个可访问的站`
	`12.14 haolint:无域名模式跑起来了，我真厉害喵`
	- [x] 完成最小实现-无域名模式
	   - [X] 测试 @install_docker()
		- [x] 渲染nginx模板
		- [x] 启动-排除certbot
	- [ ] 证书自举：两阶段切换
	- [ ] 无域名模式-杂项
		- [ ] [[deploy-for-users]] 里提醒风险：纯 HTTP、不适合正式站、换域名要迁移数据

	- [ ] 仓库名称确认后改占位符，然后删掉无关的部分整理进README [[deploy-for-users#步骤 2：运行脚本]]


- [ ] check_status.sh # 检查状态全集
	- [ ] “判断”和“报告”解耦 #later
	- [ ] 明确错误信息 #later
	- [ ] 功能：帮助不懂命令行的用户迅速了解情况 #later

- [ ] restore.sh（尚未创建）
	- [ ] 负责「无域名 → 有域名」的迁移  `haolint:真要做吗？`
	- [ ] 更新 wp_options 的 siteurl / home
	- [ ] 必要时 search-replace 文章里的绝对地址

- [ ] ssl_renew.sh
	bug:路径写死 `cd /home/haolint/wordpress`
	- [ ] 改成自动获取脚本所在目录

- [ ] **设计目标/完成度清单**：无障碍执行，不需要花任何`精力`管理。
    `“企业级”的核心不是复杂，而是可恢复、可观测、可复制。`
    - [ ] 数据层：自动备份 + 异地 + 可验证
	    - [ ] 每日自动备份：数据库 + wp-content（上传、插件、主题）
	    - [ ] 异地存储：不能只放在同一台 VPS 上。VPS 挂了，备份也跟着挂
    - [ ] 配置层：基础设施即代码
	    - [x] docker-compose.yml、Nginx 配置、.env、脚本全部在 Git 里。
	    - [ ] **服务器可以随时从零重建：git clone + docker compose up -d + 恢复备份** @deploy.sh
			- [ ] 从ubuntu系统开始重建
			- [ ] later: terrafrom实现自动申请服务器
    - [ ] 运行层：自动更新 + 监控 + 告警
	    - [ ] 证书自动续期；容器自动重启（restart: unless-stopped）
	    - [ ] 基础监控：磁盘、内存、HTTP 状态；告警：出问题时主动通知你，而不是等你自己发现
    - [ ] 恢复层：有文档、有演练
	    - [ ] 一份 RECOVERY.md：从零恢复到可用的步骤
	    - [ ] 演练至少一次
	    - [ ] 恢复时间目标（RTO）明确：比如 1 小时内
    - [ ] 文档层：未来的你能看懂
	    - [ ] 架构图（哪怕手画）
	    - [ ] 每个服务的用途
	    - [ ] 密钥和凭证放哪
	    - [ ] 常见故障处理


