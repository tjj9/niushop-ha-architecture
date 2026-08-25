#!/bin/bash
# MongoDB 每日逻辑备份（mongodump 打包，保留 7 天）
# 部署：放 /root/mongodb_backup.sh，chmod +x，crontab 加一行：
#   0 2 * * * /root/mongodb_backup.sh

BACKUP_DIR=/data/mongodb_backup
DATE=$(date +%F)

mkdir -p $BACKUP_DIR/$DATE

mongodump -h 192.168.8.112 -u admin -p '123456' \
    --authenticationDatabase admin \
    -o $BACKUP_DIR/$DATE

tar -czf $BACKUP_DIR/mongodb_${DATE}.tar.gz -C $BACKUP_DIR $DATE
rm -rf $BACKUP_DIR/$DATE

# 只保留最近 7 天
find $BACKUP_DIR -name "mongodb_*.tar.gz" -mtime +7 -delete

echo "[$(date '+%F %T')] backup done: $BACKUP_DIR/mongodb_${DATE}.tar.gz"
