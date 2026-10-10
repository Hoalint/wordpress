```
nginx.conf 的 443 块硬引用证书文件。全新机器上文件不存在 → nginx 拒绝启动 → 80 端口跟着没了 → ACME
  验证无法应答 → 证书签不出来。教程的"两套配置"就是绕这个：先用一套只有 80 的配置把 nginx
  起起来拿证书，再换成完整配置。

  但这个死锁只在"用 nginx 提供验证文件"（webroot）时才存在。 换掉这个前提，两套配置就不需要了。
```

**自签名占位证书**

  让 nginx 永远有证书可加载——首次放一对自签名证书当占位：

  1. deploy.sh 生成自签名证书，写到 nginx 读取的路径（比如 /etc/nginx/ssl/$DOMAIN.crt）
  2. docker compose up -d —— nginx 正常启动，加载的是占位证书
  3. certbot webroot 签发真证书到 /etc/letsencrypt/live/
  4. 用 certbot 的 --deploy-hook 把真证书拷到 nginx 读取的路径，reload

  - ✅ 一套 nginx 配置、一套 compose
  - ✅ 签发和续期全程 webroot，没有 authenticator 覆盖的未知数，续期最稳
  - ✅ 占位证书放在 nginx 的路径、不在 certbot 的路径，所以 certbot 不会撞见它——绕开了"certbot
    能否覆盖已存在目录"这个不确定行为
  - ⚠️  多一个 /etc/nginx/ssl/ 卷；多一行"拷贝 + reload"（ssl_renew.sh 本来就已经在 reload
    了，加一步拷贝）
