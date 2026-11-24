# open-ratelimit-registry (Lua / OpenResty / Kong SDK)

Zero-dependency HTTP rate-limit header parser, provider auto-detector, RFC 9110 `Retry-After` HTTP-date parser, and proactive `RateLimitTracker` for Lua 5.1–5.4, LuaJIT, OpenResty, Kong, and Nginx.

## Installation

### LuaRocks

```bash
luarocks install open-ratelimit-registry
```

### Direct `LUA_PATH` / OpenResty `lua_package_path`

```nginx
http {
    lua_package_path "/path/to/packages/lua/?.lua;/path/to/packages/lua/?/init.lua;;";
}
```

## Usage

```lua
local orlr = require("open_ratelimit_registry")

-- Parse upstream response headers (e.g. from ngx.resp.get_headers() or lua-resty-http)
local res = orlr.parse_rate_limit(nil, {
  ["anthropic-ratelimit-requests-limit"] = "1000",
  ["anthropic-ratelimit-requests-remaining"] = "0",
  ["retry-after"] = "12",
}, 429)

if res.is_limited then
  -- Wait or schedule retry using res.retry_after_ms
  print("Limited by " .. tostring(res.provider) .. ", retry in " .. res.retry_after_ms .. " ms")
end

-- Proactive worker-local rate-limit tracking (uses ngx.now() automatically in OpenResty/Kong)
local tracker = orlr.RateLimitTracker.new()
tracker:update("github", {
  ["x-ratelimit-limit"] = "5000",
  ["x-ratelimit-remaining"] = "0",
  ["x-ratelimit-reset"] = "1795443600",
}, 200)

local delay_ms = tracker:get_delay_ms("github", 1)
```

## Running Tests

```bash
LUA_PATH="packages/lua/?.lua;packages/lua/?/init.lua;;" lua5.4 packages/lua/spec/runner.lua --test
```
