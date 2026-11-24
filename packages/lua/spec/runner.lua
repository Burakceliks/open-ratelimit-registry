local orlr = require("open_ratelimit_registry")
local registry_data = require("open_ratelimit_registry.registry_data")

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    io.stderr:write(string.format(
      "FAIL: %s (actual=%s, expected=%s)\n",
      tostring(msg),
      tostring(actual),
      tostring(expected)
    ))
    os.exit(1)
  end
end

local function json_escape(s)
  local escaped = tostring(s)
    :gsub("\\", "\\\\")
    :gsub('"', '\\"')
    :gsub("\n", "\\n")
    :gsub("\r", "\\r")
    :gsub("\t", "\\t")
  return '"' .. escaped .. '"'
end

local function json_opt_int(val)
  if val == nil then
    return "null"
  end
  return string.format("%d", val)
end

local function run_tests()
  local providers = orlr.list_providers()
  assert(#providers >= 30, "expected at least 30 registered providers")
  assert(orlr.get_provider("GITHUB") ~= nil, "case-insensitive get_provider failed")
  assert_eq(orlr.get_provider("nonexistent-provider"), nil, "unknown provider should return nil")

  local parity_now_ms = 1795443500000
  local checked = 0

  for _, pid in ipairs(registry_data.order) do
    local spec = registry_data.providers[pid]
    for idx, ex in ipairs(spec.examples) do
      local res = orlr.parse_rate_limit(pid, ex.headers, ex.status, parity_now_ms)
      local ctx = string.format("%s[%d]: %s", pid, idx, ex.description)
      assert_eq(res.is_limited, ex.expected.is_limited, ctx .. " (is_limited)")
      assert_eq(res.limit, ex.expected.limit, ctx .. " (limit)")
      assert_eq(res.remaining, ex.expected.remaining, ctx .. " (remaining)")
      assert_eq(res.retry_after_ms, ex.expected.retry_after_ms, ctx .. " (retry_after_ms)")
      checked = checked + 1
    end
  end

  -- RFC 9110 HTTP-date Retry-After: "Mon, 23 Nov 2026 14:00:10 GMT" vs 2026-11-23T14:00:00Z (1795442400000) == 10000
  do
    local now_ms = 1795442400000
    local res = orlr.parse_rate_limit(
      "slack",
      { ["Retry-After"] = "Mon, 23 Nov 2026 14:00:10 GMT" },
      429,
      now_ms
    )
    assert_eq(res.is_limited, true, "slack HTTP-date 429 is_limited")
    assert_eq(res.retry_after_ms, 10000, "slack HTTP-date retry_after_ms")
  end

  -- Compound duration strings, RFC 3339 timezone offset, GitHub 403 rule, unknown provider 429
  do
    local openai_res = orlr.parse_rate_limit(
      "openai",
      {
        ["x-ratelimit-limit-requests"] = "500",
        ["x-ratelimit-remaining-requests"] = "0",
        ["x-ratelimit-reset-requests"] = "2m59.56s",
      },
      429,
      1795442400000
    )
    assert_eq(openai_res.is_limited, true, "openai 429 is_limited")
    assert_eq(openai_res.reset_after_ms, 179560, "openai compound duration reset_after_ms")
    assert_eq(openai_res.retry_after_ms, 179560, "openai wait_until_reset retry_after_ms")

    local claude_tz = orlr.parse_rate_limit(
      "anthropic",
      {
        ["anthropic-ratelimit-requests-limit"] = "100",
        ["anthropic-ratelimit-requests-remaining"] = "99",
        ["anthropic-ratelimit-requests-reset"] = "2026-11-23T17:00:15+03:00",
      },
      200,
      1795442400000
    )
    assert_eq(claude_tz.reset_after_ms, 15000, "RFC3339 +03:00 offset reset_after_ms")
    assert_eq(claude_tz.reset_at, "2026-11-23T14:00:15Z", "RFC3339 UTC normalization")

    local gh_403 = orlr.parse_rate_limit(
      "github",
      { ["x-ratelimit-limit"] = "5000", ["x-ratelimit-remaining"] = "100" },
      403,
      parity_now_ms
    )
    assert_eq(gh_403.is_limited, false, "GitHub 403 non-exhausted is not limited")

    local unk_429 = orlr.parse_rate_limit("unknown-service", {}, 429, parity_now_ms)
    assert_eq(unk_429.is_limited, true, "unknown 429 limited")
    assert_eq(unk_429.retry_after_ms, 5000, "unknown 429 default 5000ms")
  end

  -- RateLimitTracker & compute_backoff_ms
  do
    local now = 1795443500000
    local tracker = orlr.RateLimitTracker.new(function() return now end)
    tracker:update("github", {
      ["x-ratelimit-limit"] = "5000",
      ["x-ratelimit-remaining"] = "0",
      ["x-ratelimit-reset"] = "1795443520",
    }, 200)
    assert_eq(tracker:get_delay_ms("github", 1), 20000, "tracker delay 20000ms")
    now = now + 5000
    assert_eq(tracker:get_delay_ms("github", 1), 15000, "tracker delay after 5s == 15000ms")
    assert(tracker:snapshot()["github"] ~= nil, "tracker snapshot has github")
    tracker:clear("github")
    assert_eq(tracker:get_delay_ms("github", 1), 0, "tracker cleared delay == 0")

    assert_eq(orlr.compute_backoff_ms(2, 1000, 10000, "none"), 4000, "compute_backoff_ms positional")
    assert_eq(
      orlr.compute_backoff_ms(2, { base_ms = 1000, max_ms = 10000, jitter = "equal", rng = function() return 0.5 end }),
      3000,
      "compute_backoff_ms options table"
    )
  end

  -- parse_http_headers_text + detect_provider
  do
    local raw = "HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n{}"
    local status, headers = orlr.parse_http_headers_text(raw)
    assert_eq(status, 429, "parse_http_headers_text status")
    assert_eq(orlr.detect_provider(headers), "anthropic", "detect_provider anthropic")
    local res = orlr.parse_rate_limit(nil, headers, status, parity_now_ms)
    assert_eq(res.is_limited, true, "auto-detected anthropic is_limited")
    assert_eq(res.retry_after_ms, 12000, "auto-detected anthropic retry_after_ms")
  end

  io.write(string.format("Lua SDK tests passed (%d providers, %d examples).\n", #providers, checked))
end

local function run_parity(now_ms)
  local parts = {}
  for _, pid in ipairs(registry_data.order) do
    local spec = registry_data.providers[pid]
    local ex_parts = {}
    for i, ex in ipairs(spec.examples) do
      local r = orlr.parse_rate_limit(pid, ex.headers, ex.status, now_ms)
      ex_parts[i] = string.format(
        '{"isLimited":%s,"limit":%s,"remaining":%s,"retryAfterMs":%s,"resetAfterMs":%s}',
        r.is_limited and "true" or "false",
        json_opt_int(r.limit),
        json_opt_int(r.remaining),
        json_opt_int(r.retry_after_ms),
        json_opt_int(r.reset_after_ms)
      )
    end
    parts[#parts + 1] = json_escape(pid) .. ":[" .. table.concat(ex_parts, ",") .. "]"
  end
  io.write("{" .. table.concat(parts, ",") .. "}\n")
end

local mode = arg and arg[1] or "--test"
if mode == "--parity" then
  local now_ms = (arg and arg[2] and tonumber(arg[2])) or 1795443500000
  run_parity(now_ms)
else
  run_tests()
end
