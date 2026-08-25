<?php
// +----------------------------------------------------------------------
// | 会话设置
// +----------------------------------------------------------------------
// Session 从本地文件改存 Redis，实现 web01/web02 之间的 session 共享
// （没有这一步之前，负载均衡只能用 ip_hash 把同一用户固定到同一台 Web，
//  有了 session 共享，轮询/加权轮询随便用）
// 部署路径：/www/wwwroot/www.shop.com/niushop/config/session.php
// 参考：https://doc.thinkphp.cn/v6_1/Session.html

return [
    // session name
    'name'           => 'PHPSESSID',
    // SESSION_ID的提交变量,解决flash上传跨域
    'var_session_id' => '',
    // 驱动方式 支持file cache
    'type'           => 'cache',
    // 存储连接标识 当type使用cache的时候有效（走上面 cache.php 里的 redis store）
    'store'          => 'redis',
    // 过期时间
    'expire'         => 1440*1000,
    // 前缀
    'prefix'         => 'think',
];
