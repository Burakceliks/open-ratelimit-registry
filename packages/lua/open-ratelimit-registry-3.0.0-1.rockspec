package = "open-ratelimit-registry"
version = "3.0.0-1"
source = {
  url = "git+https://github.com/open-ratelimit-registry/open-ratelimit-registry.git",
  tag = "v3.0.0",
}
description = {
  summary = "Zero-dependency HTTP rate-limit header parser, provider detector, and backoff tracker across 30+ APIs",
  detailed = [[
Standardized HTTP rate-limit header parser, provider auto-detection, RFC 9110 Retry-After HTTP-date/seconds parser,
exponential backoff with jitter, and proactive RateLimitTracker for Lua 5.1+, LuaJIT, OpenResty, Kong, and Nginx.
]],
  homepage = "https://github.com/open-ratelimit-registry/open-ratelimit-registry",
  license = "MIT",
}
dependencies = {
  "lua >= 5.1",
}
build = {
  type = "builtin",
  modules = {
    ["open_ratelimit_registry"] = "open_ratelimit_registry/init.lua",
    ["open_ratelimit_registry.registry_data"] = "open_ratelimit_registry/registry_data.lua",
  },
}
