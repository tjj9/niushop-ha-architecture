#!/bin/bash
# nginx 存活检测脚本（Keepalived vrrp_script 调用）
# 逻辑：nginx 进程不在了，就直接停掉本机 keepalived，让 VIP 漂到对端。
# 部署：cp check_nginx.sh /etc/keepalived/ && chmod +x /etc/keepalived/check_nginx.sh

if ! pgrep -x nginx &>/dev/null; then
    systemctl stop keepalived
    exit 1
fi
exit 0
