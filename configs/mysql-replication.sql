-- MySQL GTID 主从搭建 SQL（在主库 192.168.8.106 上执行第一段，从库执行第二段）
-- 主从的 my.cnf 分别见 configs/my.cnf-master、configs/my.cnf-slave

-- 1. 主库建复制账号（主库执行）
CREATE USER 'repl'@'192.168.8.%' IDENTIFIED BY 'Repl_123456';
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'192.168.8.%';
FLUSH PRIVILEGES;

-- 2. 从库指向主库，GTID 自动定位（从库执行）
CHANGE MASTER TO
    MASTER_HOST='192.168.8.106',
    MASTER_USER='repl',
    MASTER_PASSWORD='Repl_123456',
    MASTER_AUTO_POSITION=1;
START SLAVE;          -- MySQL 8.0.22+ 也可以用 START REPLICA

-- 3. 验证（从库执行，两个都要是 Yes）
SHOW SLAVE STATUS\G

-- 4. 给 MyCat / mysqld_exporter 用的监控账号（主库执行，会自动同步到从库）
CREATE USER 'mysql_monitor'@'192.168.8.%' IDENTIFIED BY '123';
GRANT REPLICATION CLIENT, PROCESS ON *.* TO 'mysql_monitor'@'192.168.8.%';
FLUSH PRIVILEGES;
