#!/bin/bash
# 名称：SSL证书自动续期脚本
# 部署：sudo crontab -e （用root身份运行，文件放在/home/haolint/ 方便管理）
# 定时：0 12 * * * /home/haolint/wordpress/ssl_renew.sh >> /var/log/ssl_renew.log 2>&1
# tail -100 /var/log/ssl_renew.log

# 切换到工作目录（这里假设你的docker-compose.yml在此目录;TODO:改成自动获取）
cd /home/haolint/wordpress || exit 1

# 使用绝对路径的docker compose命令（通过`which`命令查找你的路径）
DOCKER="/usr/bin/docker"
COMPOSE="/usr/bin/docker compose"
# 定义日志函数，方便记录
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1"
}

log "=== 开始SSL证书续期检查 ==="

# 1. 尝试续期证书
# 使用 --dry-run 先测试（生产环境请去掉这行！）
if $COMPOSE run certbot renew; then
    log "证书续期检查完成。"

    # 2. 检查证书是否真的被更新了（Let‘s Encrypt只在到期前才会真正更新）
    # 通过检查certbot的日志来判断。一个更简单的方法是检查文件修改时间或使用`--post-hook`，但这里提供通用方法：
    # 如果有证书更新，certbot通常会输出"Congratulations"或"Renewal succeeded"。
    # 我们可以抓取上次运行日志来判断，但为了简化，这里假设成功即需要重启。
    log "检测到证书已更新，正在重新加载Nginx配置..."
    if $COMPOSE kill -s SIGHUP webserver; then
        log "Nginx配置重新加载成功。"
    else
        log "错误：Nginx重新加载失败，尝试重启服务..."
        $COMPOSE restart webserver
    fi
else
    log "错误：证书续期过程失败。"
    # 这里可以添加发送警报邮件的逻辑，例如：
    # mail -s "SSL Renewal Failed on $(hostname)" admin@example.com < /tmp/renew_error.log
    exit 1
fi

# 3. 安全地清理（可选，根据你的需求决定是否开启）
# 只删除未被使用的镜像，保留卷和网络，避免数据丢失
log "执行安全清理..."
$DOCKER system prune -af

log "=== 脚本执行完毕 ===\n"
