```
- 写“做什么”和“看到什么”，不写“为什么这么实现”。
- 每一步必须有**可验证的结果**。比如“运行 `bash deploy.sh`，看到 `[OK] WordPress installed` 表示成功”。
- 错误处理只写**最常见的 3-5 个**，每个给一条诊断命令，不给完整排障树。
```

## 前置条件 / 用户需要准备的东西
	 *获得它们的方法写在其它地方*
- 一台 ubuntu 22.04 服务器
- 一个域名并绑定到该服务器 （可选）
- 本地能ssh连接
- root权限、路径
## 步骤 1：连接服务器

命令：`ssh root@{your_IP}` ，按提示输入密码
期望结果： 看到 root@... 提示符
失败：检查 IP、端口、防火墙

## 步骤 2：运行脚本 

**TBD** 

命令：`git clone __ && cd __ && sudo DOMAIN=example.com EMAIL=you@example.com bash deploy.sh`  
	没有域名时 ：`git clone __ && cd __ && EMAIL=you@example.com bash deploy.sh`
	
期望结果：脚本提示成功，类似“网站已成功部署！下一步：浏览器导航栏输入您的域名或IP即可进入初始化页面！”。
失败：获得脚本输出的错误提示，可供ai分析。ps：失败不影响脚本重复运行
	eg:输出”请使用root或sudo 运行“ 提示权限不足，以root权限重试命令或运行`sudo deploy.sh`

## 步骤 3：验证网站完成安装

命令：如果之前没输入域名可在导航栏访问 `http://your_IP` ，输入过域名可访问 `https://your_domain`
期望结果：看到 WordPress 安装页
如果失败：查看云服务商的防火墙或安全组配置，检查 80 或443 端口是否放行

# 常见问题




