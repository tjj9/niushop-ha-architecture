<?php
// NiuShop 缓存改走 Redis
// 部署路径：/www/wwwroot/www.shop.com/niushop/config/cache.php
// 前提：web01/web02 的 PHP 装好 redis 扩展（宝塔软件商店直接装，或 phpize 源码编译 redis-5.3.7）

return [
    // 默认缓存驱动：file => redis
    'default' => Env::get('cache.driver', 'redis'),

    // 缓存连接方式配置
    'stores'  => [
        'file' => [
            // 驱动方式
            'type'       => 'File',
            // 缓存保存目录
            'path'       => '',
            // 缓存前缀
            'prefix'     => '',
            // 缓存有效期 0表示永久缓存
            'expire'     => 0,
            // 缓存标签前缀
            'tag_prefix' => 'tag:',
            // 序列化机制 例如 ['serialize', 'unserialize']
            'serialize'  => [],
        ],
        // redis缓存
        'redis'   =>  [
            // 驱动方式
            'type'   => 'redis',
            // 服务器地址：指向 Redis 主节点
            // 注意：密码要和 redis.conf 里 requirepass 保持一致
            // （笔记里项目实验的密码是 123456，哨兵实验是 123，整合时统一成一个，两边同步改）
            'host'       => '192.168.8.109',
            // redis密码
            'password'   => '123',
            // 缓存有效期 0表示永久缓存，这里 7 天
            'expire'     => 604800,
        ],
        // 更多的缓存连接
    ],
];
