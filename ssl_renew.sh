#!/bin/bash
# 这个脚本会在每天的12AM执行

COMPOSE=(docker compose --no-ansi)
DOCKER="/usr/bin/docker"

# cd /root/wordpress/
# "${COMPOSE[@]}" run certbot renew && "${COMPOSE[@]}" kill -s SIGHUP webserver
# $DOCKER system prune -af
