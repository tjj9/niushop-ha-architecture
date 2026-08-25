# niushop-ha-architecture

NiuShop 开源电商系统的高可用改造。原来它是单机部署，服务器一挂整站就访问不了。这个仓库记录了把它改成集群的完整过程：接入层双机热备、数据库读写分离、Redis 哨兵缓存、日志集中采集、Prometheus 监控。所有配置文件都是实际搭起来跑通过的，不是模板。

改造跑在 VMware 私有环境的 12 台 CentOS 虚拟机上。业务代码是 NiuShop 原生的，没改，这个仓库只放架构相关的配置、脚本和文档。

## 架构图

![架构图](docs/architecture.svg)

机器规划和每一步的详细命令见 [docs/deploy.md](docs/deploy.md)。

## 各层做了什么

### 接入层（lb01 / lb02）

Keepalived + Nginx 双机热备，非抢占模式（两台 state 都是 BACKUP + nopreempt，靠 priority 选主）。两台 Nginx 之间飘一个 VIP（192.168.8.200），nginx 进程挂掉时 `check_nginx.sh` 直接停本机 keepalived，VIP 秒级漂到对端。Nginx 源码编译 1.26.2 时打了 `nginx_upstream_check_module` 补丁，用 `check interval=3000 rise=2 fall=3` 做主动健康检查，异常 Web 节点自动踢出 upstream。日志里记 `$http_x_forwarded_for`，排查问题能拿到真实客户端 IP。

配置见 `configs/keepalived.conf`、`configs/keepalived-backup.conf`、`configs/check_nginx.sh`、`configs/nginx_lb.conf`。

### 数据层（mysql01 / mysql02 / mycat）

MySQL 8 主从，GTID 复制（`MASTER_AUTO_POSITION=1`），Binlog ROW 格式，从库 `read_only=1`。MyCat2 做统一入口（8066 业务端口 / 9066 管理端口），`createCluster` 配 BALANCE_ALL，写走主库读走从从库，NiuShop 的 `database.php` 只改了一行数据库地址。

配置见 `configs/my.cnf-master`、`configs/my.cnf-slave`、`configs/mysql-replication.sql`、`configs/mycat-prototypeDs.json`、`configs/mycat-cluster.sql`。

### 日志层（web01 / web02 + mongodb）

Fluentd（td-agent）实时采集 Nginx access log，`@type nginx` 插件直接解析成结构化字段，写进 MongoDB 的 `logs.nginx_access`。buffer 调过参：2 个 flush 线程、1 秒间隔、512k chunk、停机时 flush。另有 `scripts/mongodb_backup.sh`，每天 mongodump 打包保留 7 天。

配置见 `configs/fluentd.conf`、`configs/mongodb.conf`。

### 监控层（monitor）

Prometheus + Grafana。node_exporter（9100）铺到所有机器，mysqld_exporter（9104）采 MySQL，nginx_exporter（9113）配 nginx 的 stub_status 采 QPS / 连接数。Grafana 主机面板用的模板 12708。

配置见 `configs/prometheus.yml`、`configs/exporters.my.cnf`。

### 缓存层（redis01 / redis02 / redis03）

Redis 7.4.0 一主两从 + 三个 Sentinel 哨兵（26379 端口，quorum=2）。主库挂掉后至少两个哨兵确认，自动把某个从库切成主库，老主库恢复后降级为从库，不抢回主的位置。持久化开了 AOF（everysec，最多丢 1 秒写入），RDB 保持默认。

Web 层做了两件事：PHP 装 redis 扩展，NiuShop 的 `config/cache.php` 默认缓存驱动从 file 改成 redis，`config/session.php` 的 session 也存进 Redis——这样 web01/web02 之间 session 共享，负载均衡不用再靠 ip_hash 固定用户。另有一个扩展实验：OpenResty + Lua + Redis 实现访问频率限制的简易 WAF（1 秒超 100 次拉黑 10 分钟）。

配置见 `configs/redis-master.conf`、`configs/redis-slave.conf`、`configs/sentinel.conf`、`configs/niushop-cache.php`、`configs/niushop-session.php`、`configs/waf-access_limit.lua`。

## 踩坑记录

这一节是觉得最有价值的部分，都是实际遇到的问题。

### Keepalived 双主（脑裂）

备节点收不到 VRRP 报文时会把 VIP 也绑上，两台都是 MASTER。在两台机器上 `tcpdump -i ens33 vrrp` 抓包确认报文确实没到，最后发现是防火墙没放行 VRRP 协议（协议号 112）。用 rich rule 放行后恢复：

```bash
firewall-cmd --add-rich-rule='rule protocol value="112" accept' --permanent
firewall-cmd --reload
```

### Mycat 和从库的 read-only

一开始从库没设 read_only，测试读写分离时误连过从库写数据，主从直接不一致了，重建复制关系才恢复。所以从库的 `read_only=1` 现在是必设项，MyCat 的数据源也明确区分了读写角色。

### Fluentd 高并发下丢日志

默认 buffer 单线程、chunk 小，高峰期 MongoDB 写入跟不上，日志丢了一段。把 flush 线程调到 2、间隔 1 秒、chunk 512k，加上 `flush_at_shutdown`，之后没再丢。

### Redis 哨兵连不上主库

哨兵模式下 `protected-mode` 必须关（默认只允许 127.0.0.1 访问，哨兵之间和主从之间都通不了）。另外密码要在三处保持一致：主库 `requirepass`、从库 `masterauth`、哨兵的 `sentinel auth-pass`，有一处不一致就是复制建立不起来或哨兵一直报主库下线。还有 `vm.overcommit_memory=1` 不设的话，低内存环境 RDB 后台保存会失败。

## 目录结构

```
├── README.md
├── configs/
│   ├── keepalived.conf          # 双机热备 - 主（priority 100）
│   ├── keepalived-backup.conf   # 双机热备 - 备（priority 90）
│   ├── check_nginx.sh           # nginx 存活检测脚本
│   ├── nginx_lb.conf            # 负载均衡 + 主动健康检查
│   ├── my.cnf-master            # MySQL 主库（GTID）
│   ├── my.cnf-slave             # MySQL 从库（GTID + read-only）
│   ├── mysql-replication.sql    # 复制账号 + CHANGE MASTER
│   ├── mycat-prototypeDs.json   # MyCat2 原型数据源
│   ├── mycat-cluster.sql        # MyCat2 数据源 + 集群（注释语法）
│   ├── redis-master.conf        # Redis 主节点（AOF 持久化）
│   ├── redis-slave.conf         # Redis 从节点（replicaof 主节点）
│   ├── sentinel.conf            # 哨兵配置（quorum=2）
│   ├── niushop-cache.php        # NiuShop 缓存改走 Redis
│   ├── niushop-session.php      # Session 入 Redis（跨 Web 共享）
│   ├── waf-access_limit.lua     # OpenResty+Lua 访问限流（扩展）
│   ├── fluentd.conf             # 日志采集（tail -> mongo）
│   ├── mongodb.conf             # MongoDB（WiredTiger + 认证）
│   ├── prometheus.yml           # 抓取配置（9100/9104/9113）
│   └── exporters.my.cnf         # mysqld_exporter 认证
├── scripts/
│   └── mongodb_backup.sh        # 每日 mongodump 备份（保留 7 天）
└── docs/
    ├── architecture.svg         # 架构图
    └── deploy.md                # 完整部署文档
```
