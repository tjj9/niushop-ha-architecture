# NiuShop 电商高可用项目：从零到一搭建手册

这份手册回答一个问题：**从一台空虚拟机开始，怎么把整个项目完整做出来**。每一步的配置文件都在 `configs/` 目录里，内容就是实际操作时用的，直接复制即可。

建议节奏：不要一天做完。每个阶段做完就拍快照、做验证，出问题能回退，面试讲的时候也记得住。

## 阶段总览

| 阶段 | 做什么 | 涉及机器 | 预计耗时 |
|---|---|---|---|
| 0 | 环境准备 | 12 台虚拟机 | 0.5 天 |
| 1 | 单机跑通 NiuShop | web01 | 0.5 天 |
| 2 | 负载均衡：两台 Web + Nginx LB | web01/02、lb01 | 0.5 天 |
| 3 | 双机热备：Keepalived | lb01/lb02 | 0.5 天 |
| 4 | 数据层：MySQL 主从 + MyCat2 | mysql01/02、mycat | 1 天 |
| 5 | 缓存层：Redis 主从 + 哨兵 + Session 共享 | redis01/02/03、web | 1 天 |
| 6 | 日志层：Fluentd + MongoDB | web、mongodb | 0.5 天 |
| 7 | 监控层：Prometheus + Grafana | monitor + 全部 | 0.5 天 |
| 8 | 全链路故障演练 | 全部 | 0.5 天 |
| 9 | 扩展加分项（可选） | 按需 | 不限 |

机器 IP 规划见 [deploy.md](deploy.md) 的机器规划表。

---

## 阶段 0：环境准备

**目标**：12 台干净的 CentOS 虚拟机，网络互通，时间同步。

1. VMware 里装一台 CentOS（最小安装即可），装好拍快照，然后用链接克隆复制出 12 台，改主机名和 IP
2. 所有机器：`/etc/hosts` 写全 12 台（内容见 deploy.md 阶段 0）
3. 所有机器：`yum install -y chrony && systemctl enable --now chronyd`，`timedatectl status` 确认同步
4. 内存分配建议：mysql01/02 给 2G，mycat 给 2G（JDK 吃内存），其余 1G 即可。宿主机内存不够的话，监控和 mongodb 可以和别的机器混部

**验证**：任意一台 `ping` 其余 11 台都通。

**坑**：克隆出来的机器网卡可能是 `ens33` 但 MAC 变了，记得清 `/etc/sysconfig/network-scripts/ifcfg-ens33` 里的 UUID，或重建连接。

## 阶段 1：单机跑通 NiuShop

**目标**：web01 上一台机器跑通 LNMP + NiuShop，浏览器能打开商城。

1. web01 装 LNMP：宝塔面板最快（Nginx + PHP + MySQL 一键装），或手动编译
2. 部署 NiuShop 源码到 `/www/wwwroot/www.shop.com/niushop/`，建库导入，按向导装完
3. Windows 的 hosts 加 `192.168.8.104 www.shop.com`，浏览器访问 `http://www.shop.com` 能正常注册、下单
4. 写个 `demo.php`（`<?php phpinfo();`）确认 PHP 正常

**验证**：能注册账号、能下单，说明 LNMP + 数据库全通。

**为什么要先做这步**：后面所有架构改造，都是在这台"能用的单机"上逐步拆出来的。出问题时你永远知道业务本身没坏，坏的是架构层。

## 阶段 2：负载均衡

**目标**：web02 复制一份，lb01 做 Nginx 负载均衡，请求在两台 Web 之间分流。

1. web02 照阶段 1 再搭一台（或克隆 web01 改 IP），两台都跑 NiuShop
2. lb01 源码编译 Nginx 1.26.2，**必须打 `nginx_upstream_check_module` 补丁**（编译命令见 deploy.md 阶段 1）
3. 配置用 `configs/nginx_lb.conf`：upstream 指向两台 Web，`check interval=3000 rise=2 fall=3` 主动健康检查
4. Windows hosts 把 `www.shop.com` 指到 lb01 的 IP

**验证**：两台 Web 的访问日志都有流量；`systemctl stop nginx` 停掉 web02，页面照常访问，恢复后自动加回。

**坑**：日志里全是 lb01 的 IP 拿不到真实客户端 IP——所以配置里加了 `X-Real-IP`/`X-Forwarded-For` 传递和 `$http_x_forwarded_for` 日志字段，这一步就要做，不然后面 Fluentd 采集的日志全废。

**此刻观察**：登录后刷新，session 丢了（两台 Web 各存各的）——这是阶段 5 要解决的问题，先记住这个现象。

## 阶段 3：双机热备

**目标**：lb02 复制 lb01，Keepalived 让两台 LB 之间飘一个 VIP，一台挂了另一台顶上。

1. lb02 克隆 lb01，改 IP
2. 两台分别放 `configs/keepalived.conf`（priority 100）和 `configs/keepalived-backup.conf`（priority 90）
3. `configs/check_nginx.sh` 放 `/etc/keepalived/` 并 `chmod +x`——nginx 进程死了就停本机 keepalived，VIP 漂走
4. 防火墙放行 VRRP：`firewall-cmd --add-rich-rule='rule protocol value="112" accept' --permanent && firewall-cmd --reload`
5. Windows hosts 把 `www.shop.com` 指到 VIP `192.168.8.200`

**验证**：lb01 上 `ip addr` 能看到 VIP；`systemctl stop nginx`，3 秒内 VIP 出现在 lb02，页面不中断；lb01 恢复后**不**抢回 VIP（非抢占模式 nopreempt）。

**坑（必踩，面试素材）**：不放行 VRRP 会脑裂——两台都认为自己是主，都绑 VIP。排查方法 `tcpdump -i ens33 vrrp` 抓包看报文有没有到。

## 阶段 4：数据层

**目标**：MySQL 一主一从 GTID 复制，MyCat2 做读写分离统一入口，NiuShop 数据库地址改指 MyCat。

1. mysql01/02 装 MySQL 8，分别放 `configs/my.cnf-master`（server-id=10）和 `configs/my.cnf-slave`（server-id=20、read_only=1）
2. 按 `configs/mysql-replication.sql`：主库建 repl 账号，从库 `CHANGE MASTER TO ... MASTER_AUTO_POSITION=1`，`SHOW SLAVE STATUS\G` 两个 Yes
3. mycat 装 JDK8 + MyCat2，放 `configs/mycat-prototypeDs.json`，连 9066 端口执行 `configs/mycat-cluster.sql`（createDataSource × 2 + createCluster，BALANCE_ALL）
4. NiuShop 的 `database.php` 数据库地址改成 `192.168.8.108:8066`
5. 把原来 web01/02 本地的 NiuShop 数据库迁到 mysql01（导出再导入），两台 Web 共用这套库

**验证**：页面上架一个新商品，两台 Web 都能看到；连 8066 执行 `explain select ...` 看读 SQL 路由到从库；在从库 `show processlist` 能看到来自 MyCat 的连接。

**坑**：从库不设 `read_only` 的话，误连从库写数据会造成主从不一致——重建复制才恢复，所以 read_only 必设。

## 阶段 5：缓存层

**目标**：Redis 一主两从 + 三哨兵，NiuShop 的缓存和 session 都进 Redis，解决阶段 2 观察到的"登录态丢失"问题。

1. redis01/02/03 源码编译 Redis 7.4.0，设 `vm.overcommit_memory=1`
2. 配置：redis01 用 `configs/redis-master.conf`，redis02/03 用 `configs/redis-slave.conf`（就多一行 `replicaof 192.168.8.109 6379`）
3. 三台都放 `configs/sentinel.conf` 并启动 `redis-sentinel`（26379，quorum=2）
4. web01/02 的 PHP 装 redis 扩展（宝塔软件商店一键装；手动的话 phpize 编译 redis-5.3.7，`php.ini` 加 `extension=redis.so`）
5. `configs/niushop-cache.php` 和 `configs/niushop-session.php` 覆盖 NiuShop 的 config 目录，`systemctl restart php-fpm`

**验证（这条最重要）**：登录账号，不断刷新页面，请求在两台 Web 间轮询切换（看日志），**登录态不丢**——session 共享成功。然后关掉 redis01，看哨兵日志 `+switch-master`，某个从库上位；redis01 回来后自动变从库。

**坑**：`protected-mode` 必须关，否则哨兵和节点之间互相连不上；`requirepass`、`masterauth`、`sentinel auth-pass` 三处密码必须一致。

## 阶段 6：日志层

**目标**：Nginx 访问日志实时进 MongoDB，不用再上机器 grep。

1. mongodb 机器放 `configs/mongodb.conf`：先关认证启动建 admin 用户，再开 authorization 重启
2. web01/02 装 td-agent（Fluentd）+ mongo 输出插件，放 `configs/fluentd.conf`
3. `scripts/mongodb_backup.sh` 放 crontab 每日 2 点备份

**验证**：`curl` 几次网站，`mongo` 里 `db.logs.nginx_access.count()` 数字在涨；用查询验证字段是结构化的（能按 `code`、`path` 聚合统计）。

**坑**：默认 buffer 单线程、chunk 小，高峰期丢日志。调参：`flush_thread_count 2`、`flush_interval 1s`、`chunk_limit_size 512k`、`flush_at_shutdown true`。

## 阶段 7：监控层

**目标**：所有机器和核心服务的指标都进 Grafana。

1. 全部机器跑 node_exporter（9100）
2. mysql01 跑 mysqld_exporter（9104），认证文件 `configs/exporters.my.cnf`（账号权限只要 REPLICATION CLIENT + PROCESS）
3. web01/02 的 Nginx 开 `/stub_status`，跑 nginx_exporter（9113）
4. monitor 装 Prometheus（配置 `configs/prometheus.yml`）+ Grafana
5. Grafana 数据源指 Prometheus，主机面板导入模板 12708，MySQL/Redis/Nginx 用对应社区模板

**验证**：Grafana 上能看到 12 台机器的 CPU/内存；压一下页面（`ab` 或循环 curl），Nginx QPS 曲线有波动。

## 阶段 8：全链路故障演练

**目标**：证明每一层真的高可用，不是"配完就算完"。逐个模拟故障，记录恢复时间：

| 故障注入 | 预期现象 | 恢复方式 |
|---|---|---|
| 停 lb01 的 nginx | VIP 漂到 lb02，页面持续可访问 | 起 nginx，VIP 不回漂（非抢占） |
| 停 web02 的 nginx | upstream_check 剔除，请求全走 web01 | 起后自动加回 |
| 停 mysql01 | 写入报错（异步复制不做切换），读不受影响 | 起后复制自动追平 |
| 停 redis01 | 哨兵切主，登录态不丢 | 起后变从库 |
| 停 td-agent | 日志停止入库，重启后从 pos_file 断点续传 | 起即可 |
| 停 mysqld_exporter | Grafana 该面板断线，其他正常 | 起即可 |

每一条演练结果截图或记笔记——**这就是面试时"你真的做过吗"的答案弹药**。

## 阶段 9：扩展加分项（可选）

- **WAF**：OpenResty + Lua + Redis 访问限流（1 秒超 100 次拉黑 10 分钟），脚本 `configs/waf-access_limit.lua`，测试时可把阈值调成 3-5
- **Redis 集群**：3 主 3 从（7001-7006 端口），`redis-cli --cluster create ... --cluster-replicas 1`，体会和哨兵的区别（集群是多主分片 + 槽位 16384，哨兵是主从切换）——面试常问两者区别，做过才答得实
- **LVS**：四层负载均衡（NAT/DR 模式、ipvsadm），放在 Nginx LB 前面，理解四层和七层的差别

## 复盘：做完之后写什么

每个阶段写一小节笔记（可以直接补充到本仓库的 README 踩坑记录里）：

1. 这层解决什么问题（不用这层会发生什么）
2. 关键配置是哪几行，为什么
3. 我踩了什么坑，怎么定位的（tcpdump / 日志 / 抓包）
4. 演练结果和恢复时间

这套东西配合仓库里的配置文件，就是你面试项目环节的全部弹药。

## 两周时间安排（参考）

- 第 1 周：阶段 0-4（环境、单机、负载均衡、热备、数据层）
- 第 2 周前半：阶段 5-7（缓存、日志、监控）
- 第 2 周后半：阶段 8 演练 + 写复盘 + 整理 GitHub 提交

每做完一个阶段 commit 一次到 GitHub，提交信息写清楚做了什么（如 `feat: keepalived 双机热备，非抢占模式`），历史本身就是你学习路径的证据。
