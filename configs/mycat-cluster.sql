-- MyCat2 读写分离配置 SQL（注释语法）
-- 执行方式：连 MyCat 的管理端口 9066 执行
--   mysql -uroot -p123456 -P9066 -h192.168.8.108
-- 前提：JDK8 环境已装好，MyCat2 已解压到 /usr/local/mycat2，
--       datasources/prototypeDs.datasource.json 已改成上面的模板（configs/mycat-prototypeDs.json）

-- 1. 注册主库数据源（写）
/*! mycat:createDataSource{
  "name":"rw_master",
  "url":"jdbc:mysql://192.168.8.106:3306/niushop?serverTimezone=Asia/Shanghai&useUnicode=true&characterEncoding=UTF-8",
  "user":"root",
  "password":"123456",
  "type":"JDBC",
  "dbType":"mysql",
  "instanceType":"READ-WRITE"
} */;

-- 2. 注册从库数据源（读）
/*! mycat:createDataSource{
  "name":"rw_slave",
  "url":"jdbc:mysql://192.168.8.107:3306/niushop?serverTimezone=Asia/Shanghai&useUnicode=true&characterEncoding=UTF-8",
  "user":"root",
  "password":"123456",
  "type":"JDBC",
  "dbType":"mysql",
  "instanceType":"READ-WRITE"
} */;

-- 3. 建集群：主写从读，BALANCE_ALL 表示读请求在主从之间分担
/*! mycat:createCluster{
  "name":"niushop_cluster",
  "masters":["rw_master"],
  "replicas":["rw_slave"],
  "loadType":"BALANCE_ALL"
} */;

-- 4. 业务侧切换：NiuShop 的 database.php 里把数据库地址改成 MyCat 入口
--    'hostname' => '192.168.8.108', 'hostport' => '8066',
--    之后代码里不用改一行 SQL，读写自动分流。

-- 验证（连 9066）：
--   reload @@config_all;
--   explain select * from niushop.goods;   -- 看 dataNode 落在哪个节点
