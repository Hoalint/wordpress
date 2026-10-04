- [X] 分析：要把部署网站的过程自动化，先看看其它人是怎么写的
    - [X] https://github.com/grayzone-eng/infra-iac
    - [X] 原教程&部署文档： https://www.digitalocean.com/community/tutorials/how-to-install-wordpress-with-docker-compose







- [ ] 设计目标：无障碍执行，不需要花任何`精力`管理。
    `“企业级”的核心不是复杂，而是可恢复、可观测、可复制。`
    - [ ] 数据层：自动备份 + 异地 + 可验证
        `每日自动备份：数据库 + wp-content（上传、插件、主题）; 异地存储：不能只放在同一台 VPS 上。VPS 挂了，备份也跟着挂`
    - [ ] 配置层：基础设施即代码
        `docker-compose.yml、Nginx 配置、.env、脚本全部在 Git 里。服务器可以随时从零重建：git clone + docker compose up -d + 恢复备份`
    - [ ] 运行层：自动更新 + 监控 + 告警
        `证书自动续期；容器自动重启（restart: unless-stopped）；基础监控：磁盘、内存、HTTP 状态；告警：出问题时主动通知你，而不是等你自己发现`
    - [ ] 恢复层：有文档、有演练
        `一份 RECOVERY.md：从零恢复到可用的步骤；演练至少一次；恢复时间目标（RTO）明确：比如 1 小时内`
    - [ ] 文档层：未来的你能看懂
        `架构图（哪怕手画）;每个服务的用途;密钥和凭证放哪;常见故障处理`
        
检查依赖，配置nginx，环境变量，证书，
    - [ ] 无障碍执行：人只需要输命令 
        - [ ] 

