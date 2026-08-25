# 部署文档

按顺序从 0 到 7 复现整套架构。每一步的配置文件都在 `configs/` 里，内容就是实际操作时用的。想按"从零到一"的节奏完整走一遍（含单机跑通 NiuShop、时间安排），看 [from-zero-to-one.md](from-zero-to-one.md)。

## 机器规划

| 主机名 | IP | 角色 |
|---|---|---|
| lb01 | 192.168.8.100 | Nginx LB + Keepalived（主） |
| lb02 | 192.168.8.101 | Nginx LB + Keepalived（备） |
| web01 | 192.168.8.104 | Nginx + PHP + NiuShop + Fluentd |
| web02 | 192.168.8.105 | Nginx + PHP + NiuShop + Fluentd |
| mysql01 | 192.168.8.106 | MySQL 8 主库 |
| mysql02 | 192.168.8.107 | MySQL 8 从库 |
| mycat | 192.168.8.108 | MyCat2（JDK8） |
| redis01 | 192.168.8.109 | Redis 主节点 + Sentinel |
| redis02 | 192.168.8.110 | Redis 从节点 + Sentinel |
| redis03 | 192.168.8.111 | Redis 从节点 + Sentinel |
| mongodb | 192.168.8.112 | MongoDB 日志库 |
| monitor | 192.168.8.113 | Prometheus + Grafana |
| - | 192.168.8.200 | VIP（Keepalived 漂移地址） |

说明：实验是在不同章节分批做的，笔记里出现过 192.168.8.x 和 192.168.88.x 两个网段、部分 IP 被复用。这里统一整理成一张表，配置内容本身没改。

## 0. 基础环境（所有机器）

```bash
# /etc/hosts 统一写一份，后面配置文件里都用主机名或固定 IP
cat >> /etc/hosts << 'EOF'
192.168.8.100 lb01
192.168.8.101 lb02
192.168.8.104 web01
192.168.8.105 web02
192.168.8.106 mysql01
192.168.8.107 mysql02
192.168.8.108 mycat
192.168.8.109 redis01
192.168.8.110 redis02
192.168.8.111 redis03
192.168.8.112 mongodb
192.168.8.113 monitor
EOF

# 时间同步（主从复制、监控时间序列都对时间敏感）
yum install -y chrony && systemctl enable --now chronyd
timedatectl status   # 确认 NTP synchronized: yes
```

## 1. 接入层：Keepalived + Nginx 双机热备（lb01 / lb02）

```bash
# Nginx 源码编译，打第三方健康检查模块补丁（不然没有 check 指令）
yum install -y gcc pcre-devel openssl-devel zlib-devel
tar xf nginx-1.26.2.tar.gz && cd nginx-1.26.2
patch -p1 < /root/nginx_upstream_check_module-master/check_1.20.1+.patch
./configure --prefix=/usr/local/nginx \
    --add-module=/root/nginx_upstream_check_module-master
make && make install

# Keepalived
yum install -y keepalived
cp configs/keepalived.conf /etc/keepalived/keepalived.conf          # lb01
cp configs/keepalived-backup.conf /etc/keepalived/keepalived.conf   # lb02
cp configs/check_nginx.sh /etc/keepalived/ && chmod +x /etc/keepalived/check_nginx.sh

# 防火墙放行 VRRP（协议号 112）——不放行必脑裂
firewall-cmd --add-rich-rule='rule protocol value="112" accept' --permanent
firewall-cmd --reload

systemctl enable --now keepalived
ip addr show ens33        # lb01 上能看到 192.168.8.200 就是成了
```

Nginx 负载均衡配置见 `configs/nginx_lb.conf`，放进 `/usr/local/nginx/conf/nginx.conf` 的 http 段。

**验证高可用**：lb01 上 `systemctl stop nginx`，3 秒内在 lb02 上 `ip addr` 应能看到 VIP 漂过来；浏览器访问 VIP 页面不中断。注意主备的 auth_pass、virtual_router_id 必须一致，interface 按实际网卡名（这里是 ens33）。

## 2. 数据层：MySQL GTID 主从（mysql01 / mysql02）

```bash
cp configs/my.cnf-master /etc/my.cnf   # mysql01（server-id=10）
cp configs/my.cnf-slave  /etc/my.cnf   # mysql02（server-id=20、read_only=1）
systemctl restart mysqld
```

然后按 `configs/mysql-replication.sql` 执行：主库建 repl 账号，从库 `CHANGE MASTER TO ... MASTER_AUTO_POSITION=1`，`SHOW SLAVE STATUS\G` 确认 IO/SQL 线程都是 Yes。

## 3. 数据层：MyCat2 读写分离（mycat）

```bash
# MyCat2 依赖 JDK8
yum install -y java-1.8.0-openjdk-devel

# 解压 mycat2 到 /usr/local/mycat2，改原型数据源
cp configs/mycat-prototypeDs.json \
   /usr/local/mycat2/datasources/prototypeDs.datasource.json

# 启动后连管理端口 9066 执行建源和建集群（注释语法）
mysql -uroot -p123456 -h192.168.8.108 -P9066 < configs/mycat-cluster.sql
```

最后把 NiuShop 的 `database.php` 里数据库地址改成 `192.168.8.108:8066`（原先是直连 MySQL），业务代码一行不用改。

**验证读写分离**：连 8066 执行 `explain select ...` 看 SQL 路由到哪个节点；或在从库 `show processlist` 观察到读请求。

## 4. 缓存层：Redis 主从 + 哨兵（redis01 / redis02 / redis03）

```bash
# 三台都装 Redis 7.4.0（源码编译）
wget https://download.redis.io/releases/redis-7.4.0.tar.gz
tar -zxvf redis-7.4.0.tar.gz && cd redis-7.4.0
make && make PREFIX=/usr/local/redis install
mkdir -p /usr/local/redis/conf && cp redis.conf sentinel.conf /usr/local/redis/conf/

# 内核参数（三台都要，不设低内存环境后台保存会失败）
echo 'vm.overcommit_memory = 1' >> /etc/sysctl.conf && sysctl -p

# 按角色放配置
cp configs/redis-master.conf /usr/local/redis/conf/redis.conf   # redis01
cp configs/redis-slave.conf  /usr/local/redis/conf/redis.conf   # redis02 / redis03
cp configs/sentinel.conf /usr/local/redis/conf/                 # 三台都放

# 启动（配好 systemd 单元后用 systemctl）
systemctl start redis
/usr/local/redis/bin/redis-sentinel /usr/local/redis/conf/sentinel.conf
```

验证主从：`redis-cli -a 123` 里 `info replication`，主库 `connected_slaves:2`，从库 `master_link_status:up`。

**验证哨兵故障转移**：关掉 redis01 的 redis，看哨兵日志 `+switch-master mymaster 192.168.8.109 6379 192.168.8.111 6379`，从库自动上位；redis01 恢复后变从库。

Web 层接入（web01 / web02）：PHP 装 redis 扩展（宝塔软件商店，或 phpize 编译 redis-5.3.7 后 `extension=redis.so`），然后：

```bash
cp configs/niushop-cache.php   /www/wwwroot/www.shop.com/niushop/config/cache.php
cp configs/niushop-session.php /www/wwwroot/www.shop.com/niushop/config/session.php
systemctl restart php-fpm
```

这样缓存和 session 都进 Redis，两台 Web 之间 session 共享，负载均衡不再依赖 ip_hash。

扩展实验（可选）：OpenResty + Lua + Redis 的访问限流 WAF，见 `configs/waf-access_limit.lua`。

## 5. 日志层：Fluentd + MongoDB（web01/web02 + mongodb）

```bash
# MongoDB 端：装好后先关认证启动，建管理员，再开 authorization 重启
# 配置见 configs/mongodb.conf
use admin
db.createUser({user:"admin", pwd:"123456", roles:[{role:"root", db:"admin"}]})

# Web 端：装 td-agent 并装 mongo 输出插件
cp configs/fluentd.conf /etc/td-agent/td-agent.conf
systemctl restart td-agent
```

**验证**：`curl http://www.shop.com` 几次，然后 `mongo -u admin -p` 进去 `db.logs.nginx_access.count()` 看数字在涨。

日志备份：`scripts/mongodb_backup.sh` 放 crontab，每天 2 点 mongodump 打包，保留 7 天。

## 6. 监控层：Prometheus + Grafana（monitor 及各节点）

```bash
# 所有被监控机器：node_exporter（9100）
tar xf node_exporter-1.8.1.linux-amd64.tar.gz -C /usr/local/
nohup /usr/local/node_exporter-1.8.1.linux-amd64/node_exporter &

# mysql01：mysqld_exporter（9104），认证文件见 configs/exporters.my.cnf
cp configs/exporters.my.cnf /usr/local/mysqld_exporter/.my.cnf
nohup /usr/local/mysqld_exporter/mysqld_exporter \
    --config.my-cnf=/usr/local/mysqld_exporter/.my.cnf &

# web01：nginx_exporter（9113），前提是 web 节点 nginx 开了 /stub_status
nohup /usr/local/nginx-exporter/nginx-prometheus-exporter \
    --nginx.scrape-uri=http://192.168.8.104/stub_status &

# monitor：Prometheus + Grafana
cp configs/prometheus.yml /usr/local/prometheus/prometheus.yml
systemctl restart prometheus
```

Grafana：数据源指向 `http://192.168.8.113:9090`，主机监控面板导入模板 **12708**，MySQL / Nginx 面板用对应 exporter 的社区模板。

## 7. 整体验收清单

- [ ] `ip addr` VIP 只在 lb01 上；停 lb01 的 nginx，VIP 漂到 lb02，页面持续可访问
- [ ] 停掉 web02 的 nginx，upstream_check 自动剔除，请求全走 web01
- [ ] `SHOW SLAVE STATUS\G` 两个 Yes；在 8066 写入数据，主从两边都有
- [ ] 关 redis01，哨兵自动切主；redis01 回来后是从库；登录状态不丢（session 在 Redis）
- [ ] MongoDB 里 nginx_access 文档数随访问增长
- [ ] Grafana 能看到所有节点的 CPU / 内存 / MySQL / Nginx 指标
