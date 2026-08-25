-- Nginx + Lua + Redis 实现访问频率限制 WAF（扩展加分项）
-- 部署：OpenResty（nginx+lua），脚本放 /usr/local/lua/access_limit.lua
-- OpenResty 安装：
--   dnf -y install pcre-devel zlib-devel openssl-devel
--   tar -zxf openresty-1.25.3.2.tar.gz && cd openresty-1.25.3.2
--   ./configure && make && make install
-- nginx.conf 的 server 里加：
--   location / {
--       index index.html index.htm;
--       access_by_lua_file /usr/local/lua/access_limit.lua;
--   }
-- 原理：1 秒内同一 IP 超过 100 次请求 => 拉黑 10 分钟（403）

local function close_redis(red)
    if not red then
        return
    end
    -- 释放连接（连接池实现）
    local pool_max_idle_time = 10000 --毫秒
    local pool_size = 100 --连接池大小
    local ok, err = red:set_keepalive(pool_max_idle_time, pool_size)

    if not ok then
        ngx_log(ngx_ERR, "set redis keepalive error : ", err)
    end
end

local redis = require "resty.redis"
local red = redis:new()
red:set_timeout(1000)
local ip = "192.168.8.109" -- redis ip
local port = 6379 -- redis port
local ok, err = red:connect(ip, port)
red:auth("123") -- redis 密码，和 requirepass 一致
if not ok then
    return close_redis(red)
end

-- 取真实客户端 IP（LB 传过来的）
local clientIP = ngx.req.get_headers()["X-Real-IP"]
if clientIP == nil then
    clientIP = ngx.req.get_headers()["x_forwarded_for"]
end
if clientIP == nil then
    clientIP = ngx.var.remote_addr
end

local incrKey = "user:"..clientIP..":freq"
local blockKey = "user:"..clientIP..":block"

-- 已在黑名单 => 直接 403
local is_block, err = red:get(blockKey)
if tonumber(is_block) == 1 then
    ngx.exit(ngx.HTTP_FORBIDDEN)
    return close_redis(red)
end

-- 计数：第一个请求设置 1 秒过期
res, err = red:incr(incrKey)
if res == 1 then
    res, err = red:expire(incrKey, 1)
end

-- 1 秒内超限 => 拉黑 600 秒（测试环境可把 100 调成 3 或 5 方便验证）
if res > 100 then
    res, err = red:set(blockKey, 1)
    res, err = red:expire(blockKey, 600)
end

close_redis(red)
