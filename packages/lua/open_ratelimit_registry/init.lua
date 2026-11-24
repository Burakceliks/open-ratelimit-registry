local REGISTRY_DATA = require("open_ratelimit_registry.registry_data")

local M = {}

M.VERSION = REGISTRY_DATA.version

local PROVIDERS = REGISTRY_DATA.providers
local PROVIDER_ORDER = REGISTRY_DATA.order

local MONTHS = {
  jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6,
  jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12,
}

local DAYS_IN_MONTH = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

local function trim_ascii(s)
  return (tostring(s):match("^[ \t\r\n]*(.-)[ \t\r\n]*$"))
end

local function to_int(n)
  if n == nil then
    return nil
  end
  if math.tointeger then
    local iv = math.tointeger(n)
    if iv ~= nil then
      return iv
    end
  end
  local ip = math.modf(n)
  if math.tointeger then
    return math.tointeger(ip) or ip
  end
  return ip
end

local function round_int(n)
  return to_int(math.floor(n + 0.5))
end

local function is_leap_year(y)
  return (y % 4 == 0 and y % 100 ~= 0) or (y % 400 == 0)
end

local function max_days_in_month(y, m)
  if m < 1 or m > 12 then
    return 0
  end
  if m == 2 and is_leap_year(y) then
    return 29
  end
  return DAYS_IN_MONTH[m]
end

-- Howard Hinnant's civil-to-days formula (pure UTC, zero local-timezone quirks)
local function days_from_civil(y, m, d)
  local yr = y - (m <= 2 and 1 or 0)
  local era = math.floor(yr / 400)
  local yoe = yr - era * 400
  local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return to_int(era * 146097 + doe - 719468)
end

local function civil_from_days(z)
  z = z + 719468
  local era = math.floor(z / 146097)
  local doe = z - era * 146097
  local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
  local y = yoe + era * 400
  local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
  local mp = math.floor((5 * doy + 2) / 153)
  local d = doy - math.floor((153 * mp + 2) / 5) + 1
  local m = mp + (mp < 10 and 3 or -9)
  y = y + (m <= 2 and 1 or 0)
  return to_int(y), to_int(m), to_int(d)
end

local function format_iso8601_utc(epoch_ms)
  local days = math.floor(epoch_ms / 86400000)
  local rem = epoch_ms - days * 86400000
  local hour = math.floor(rem / 3600000)
  rem = rem - hour * 3600000
  local min = math.floor(rem / 60000)
  rem = rem - min * 60000
  local sec = math.floor(rem / 1000)
  local ms = rem - sec * 1000

  local y, m, d = civil_from_days(days)
  if ms == 0 then
    return string.format("%04d-%02d-%02dT%02d:%02d:%02dZ", y, m, d, to_int(hour), to_int(min), to_int(sec))
  end
  return string.format("%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", y, m, d, to_int(hour), to_int(min), to_int(sec), to_int(ms))
end

local function default_clock_ms()
  if type(_G.ngx) == "table" and type(_G.ngx.now) == "function" then
    return round_int(_G.ngx.now() * 1000)
  end
  local t = os.date("!*t")
  local days = days_from_civil(t.year, t.month, t.day)
  return to_int(days * 86400000 + t.hour * 3600000 + t.min * 60000 + t.sec * 1000)
end

local function normalize_headers(headers)
  local out = {}
  if type(headers) ~= "table" then
    return out
  end
  for k, v in pairs(headers) do
    if v ~= nil then
      out[tostring(k):lower()] = trim_ascii(v)
    end
  end
  return out
end

local function parse_finite_number(val)
  if val == nil then
    return nil
  end
  local s = trim_ascii(val)
  if s == "" then
    return nil
  end
  if s:match("^[%+%-]?0[xX]") then
    return nil
  end
  local n = tonumber(s)
  if n == nil or n ~= n or n == math.huge or n == -math.huge then
    return nil
  end
  return n
end

local function parse_int_safe(val)
  local n = parse_finite_number(val)
  if n == nil then
    return nil
  end
  return to_int(n)
end

local function parse_duration_ms(val)
  if val == nil then
    return nil
  end
  local s = tostring(val):lower()
  local len = #s
  local i = 1
  local total = 0.0
  local matched = false

  while i <= len do
    local b = s:byte(i)
    if b < 48 or b > 57 then
      i = i + 1
    else
      local num_start = i
      while i <= len do
        local d = s:byte(i)
        if d < 48 or d > 57 then
          break
        end
        i = i + 1
      end
      if i + 1 <= len and s:byte(i) == 46 then
        local dnext = s:byte(i + 1)
        if dnext >= 48 and dnext <= 57 then
          i = i + 1
          while i <= len do
            local d = s:byte(i)
            if d < 48 or d > 57 then
              break
            end
            i = i + 1
          end
        end
      end
      local amt = tonumber(s:sub(num_start, i - 1))
      if amt ~= nil and i <= len then
        if i + 1 <= len and s:sub(i, i + 1) == "ms" then
          total = total + amt
          matched = true
          i = i + 2
        else
          local u = s:sub(i, i)
          if u == "s" then
            total = total + amt * 1000
            matched = true
            i = i + 1
          elseif u == "m" then
            total = total + amt * 60000
            matched = true
            i = i + 1
          elseif u == "h" then
            total = total + amt * 3600000
            matched = true
            i = i + 1
          elseif u == "d" then
            total = total + amt * 86400000
            matched = true
            i = i + 1
          end
        end
      end
    end
  end

  if not matched then
    return nil
  end
  return round_int(total)
end

local function parse_rfc3339_ms(raw)
  if raw == nil then
    return nil
  end
  local s = trim_ascii(raw)
  local ys, mos, ds, hs, mis, ss, rest = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[Tt ](%d%d):(%d%d):(%d%d)(.+)$")
  if not ys then
    return nil
  end
  local year = tonumber(ys)
  local month = tonumber(mos)
  local day = tonumber(ds)
  local hour = tonumber(hs)
  local minute = tonumber(mis)
  local second = tonumber(ss)

  if month < 1 or month > 12 or day < 1 or day > max_days_in_month(year, month) then
    return nil
  end
  if hour > 23 or minute > 59 or second > 60 then
    return nil
  end

  local frac_ms = 0
  if rest:sub(1, 1) == "." then
    local digits, after_frac = rest:match("^%.(%d+)(.*)$")
    if not digits then
      return nil
    end
    local d3 = (digits .. "000"):sub(1, 3)
    frac_ms = tonumber(d3) or 0
    rest = after_frac
  end

  local tz_offset_ms = 0
  if rest == "Z" or rest == "z" then
    tz_offset_ms = 0
  else
    local sign_ch, tzh_s, tzm_s = rest:match("^([%+%-])(%d%d):?(%d%d)$")
    if not sign_ch then
      return nil
    end
    local tzh = tonumber(tzh_s)
    local tzm = tonumber(tzm_s)
    if tzh > 23 or tzm > 59 then
      return nil
    end
    local sign = (sign_ch == "+") and 1 or -1
    tz_offset_ms = sign * (tzh * 3600000 + tzm * 60000)
  end

  local days = days_from_civil(year, month, day)
  return to_int(days * 86400000 + hour * 3600000 + minute * 60000 + second * 1000 + frac_ms - tz_offset_ms)
end

local function parse_http_date_ms(raw)
  if raw == nil then
    return nil
  end
  local s = trim_ascii(raw)
  local after_comma = s:match("^[^,]+,[ \t]*(.+)$")
  if after_comma then
    s = after_comma
  end

  local ds, mon_s, ys, hs, mis, ss, tz_raw =
    s:match("^(%d%d?)[ %-]+([A-Za-z][A-Za-z][A-Za-z])[ %-]+(%d%d%d?%d?)[ \t]+(%d%d):(%d%d):(%d%d)[ \t]*(.*)$")
  if not ds then
    return nil
  end

  local day = tonumber(ds)
  local month = MONTHS[mon_s:lower()]
  if not month then
    return nil
  end
  local year = tonumber(ys)
  if #ys == 2 then
    year = year + (year < 70 and 2000 or 1900)
  elseif #ys ~= 4 then
    return nil
  end

  local hour = tonumber(hs)
  local minute = tonumber(mis)
  local second = tonumber(ss)

  if day < 1 or day > max_days_in_month(year, month) then
    return nil
  end
  if hour > 23 or minute > 59 or second > 60 then
    return nil
  end

  local tz_offset_ms = 0
  if tz_raw ~= "" then
    local tzl = tz_raw:lower()
    if tzl == "gmt" or tzl == "utc" or tzl == "z" or tzl == "+0000" or tzl == "-0000" or tzl == "+00:00" then
      tz_offset_ms = 0
    else
      local sign_ch, tzh_s, tzm_s = tzl:match("^([%+%-])(%d%d):?(%d%d)$")
      if not sign_ch then
        return nil
      end
      local tzh = tonumber(tzh_s)
      local tzm = tonumber(tzm_s)
      if tzh > 23 or tzm > 59 then
        return nil
      end
      local sign = (sign_ch == "+") and 1 or -1
      tz_offset_ms = sign * (tzh * 3600000 + tzm * 60000)
    end
  end

  local days = days_from_civil(year, month, day)
  return to_int(days * 86400000 + hour * 3600000 + minute * 60000 + second * 1000 - tz_offset_ms)
end

local function parse_retry_after_ms(raw, now_ms)
  if raw == nil or raw == "" then
    return nil
  end
  local num = parse_finite_number(raw)
  if num ~= nil then
    local ms = round_int(num * 1000)
    return ms > 0 and ms or 0
  end
  local target_ms = parse_http_date_ms(raw) or parse_rfc3339_ms(raw)
  if target_ms ~= nil then
    local diff = to_int(target_ms - now_ms)
    return diff > 0 and diff or 0
  end
  return nil
end

local function parse_reset(raw, fmt, now_ms)
  if raw == nil or raw == "" or fmt == "none" or fmt == nil then
    return nil, nil
  end
  if fmt == "epoch_milliseconds" then
    local ms = parse_int_safe(raw)
    if ms == nil then
      return nil, nil
    end
    local diff = to_int(ms - now_ms)
    return (diff > 0 and diff or 0), format_iso8601_utc(ms)
  end
  if fmt == "epoch_seconds" then
    local sec = parse_int_safe(raw)
    if sec == nil then
      return nil, nil
    end
    local target_ms = to_int(sec * 1000)
    local diff = to_int(target_ms - now_ms)
    return (diff > 0 and diff or 0), format_iso8601_utc(target_ms)
  end
  if fmt == "delta_seconds" then
    local sec = parse_int_safe(raw)
    if sec == nil then
      return nil, nil
    end
    local ms = sec > 0 and to_int(sec * 1000) or 0
    return ms, format_iso8601_utc(to_int(now_ms + ms))
  end
  if fmt == "rfc3339" then
    local t = parse_rfc3339_ms(raw)
    if t == nil then
      return nil, nil
    end
    local diff = to_int(t - now_ms)
    return (diff > 0 and diff or 0), format_iso8601_utc(t)
  end
  if fmt == "duration_string" then
    local ms = parse_duration_ms(raw)
    if ms == nil then
      return nil, nil
    end
    return ms, format_iso8601_utc(to_int(now_ms + ms))
  end
  return nil, nil
end

function M.list_providers()
  local out = {}
  for i, pid in ipairs(PROVIDER_ORDER) do
    out[i] = pid
  end
  return out
end

function M.get_provider(provider_id)
  if provider_id == nil then
    return nil
  end
  return PROVIDERS[tostring(provider_id):lower()]
end

local function detect_provider_normalized(norm)
  for _, pid in ipairs(PROVIDER_ORDER) do
    local spec = PROVIDERS[pid]
    if spec and spec.detect_headers then
      for _, hint in ipairs(spec.detect_headers) do
        if norm[hint:lower()] ~= nil then
          return pid
        end
      end
    end
  end
  return nil
end

function M.detect_provider(headers)
  return detect_provider_normalized(normalize_headers(headers))
end

function M.parse_http_headers_text(raw_text)
  local status = 200
  local headers = {}
  local has_headers = false
  local text = tostring(raw_text or "")

  for line in (text .. "\n"):gmatch("(.-)\n") do
    if line:sub(-1) == "\r" then
      line = line:sub(1, -2)
    end
    local trimmed = trim_ascii(line)
    if trimmed == "" then
      if has_headers then
        break
      end
    else
      local lower_line = trimmed:lower()
      local code_str, next_ch = lower_line:match("^http/%d%.?%d?[ \t]+(%d%d%d)(.?)")
      if code_str and (next_ch == "" or not next_ch:match("^[%w_]")) then
        status = to_int(tonumber(code_str))
      else
        local colon = trimmed:find(":", 1, true)
        if colon and colon > 1 then
          local k = trim_ascii(trimmed:sub(1, colon - 1)):lower()
          local v = trim_ascii(trimmed:sub(colon + 1))
          headers[k] = v
          has_headers = true
        end
      end
    end
  end

  return status, headers
end

function M.compute_backoff_ms(attempt, base_ms_or_opts, max_ms, jitter, rng)
  local base_ms = 1000
  local eff_max_ms = 60000
  local eff_jitter = "full"
  local eff_rng = math.random

  if type(base_ms_or_opts) == "table" then
    local opts = base_ms_or_opts
    base_ms = opts.base_ms or opts.baseMs or 1000
    eff_max_ms = opts.max_ms or opts.maxMs or 60000
    eff_jitter = opts.jitter or "full"
    eff_rng = opts.rng or math.random
  else
    if base_ms_or_opts ~= nil then base_ms = base_ms_or_opts end
    if max_ms ~= nil then eff_max_ms = max_ms end
    if jitter ~= nil then eff_jitter = jitter end
    if rng ~= nil then eff_rng = rng end
  end

  local exp = attempt > 0 and attempt or 0
  local cap = math.min(eff_max_ms, base_ms * (2 ^ exp))
  if eff_jitter == "none" then
    return round_int(cap)
  end
  if eff_jitter == "equal" then
    return round_int((cap / 2.0) + (eff_rng() * (cap / 2.0)))
  end
  return round_int(eff_rng() * cap)
end

function M.parse_rate_limit(provider, headers, status, now_ms)
  local norm = normalize_headers(headers)
  local eff_status = (status ~= nil) and to_int(status) or 200
  local now = (now_ms ~= nil) and to_int(now_ms) or default_clock_ms()

  local pid = nil
  if provider ~= nil and tostring(provider) ~= "" then
    pid = tostring(provider):lower()
  else
    pid = detect_provider_normalized(norm)
  end

  local spec = pid and PROVIDERS[pid] or nil
  if not spec then
    local retry_ms = parse_retry_after_ms(norm["retry-after"], now)
    local is_limited = (eff_status == 429)
    local eff_retry = nil
    if is_limited then
      eff_retry = (retry_ms ~= nil) and retry_ms or 5000
    end
    return {
      provider = pid,
      is_limited = is_limited,
      limit = nil,
      remaining = nil,
      reset_after_ms = nil,
      reset_at = nil,
      retry_after_ms = eff_retry,
      strategy = "exponential_backoff_jitter",
      buckets = {},
    }
  end

  local buckets = {}
  local primary_limit = nil
  local primary_remaining = nil
  local primary_reset_ms = nil
  local primary_reset_at = nil

  for _, b in ipairs(spec.buckets or {}) do
    local state = {
      name = b.name,
      unit = b.unit,
      limit = nil,
      remaining = nil,
      used = nil,
      reset_after_ms = nil,
      reset_at = nil,
    }

    if b.format == "triplet" then
      local lh = (b.limit_header or ""):lower()
      local rh = (b.remaining_header or ""):lower()
      local rsh = (b.reset_header or ""):lower()
      state.limit = (lh ~= "") and parse_int_safe(norm[lh]) or nil
      state.remaining = (rh ~= "") and parse_int_safe(norm[rh]) or nil
      if state.limit ~= nil and state.remaining ~= nil then
        local diff = to_int(state.limit - state.remaining)
        state.used = diff > 0 and diff or 0
      end
      local reset_raw = (rsh ~= "") and norm[rsh] or nil
      state.reset_after_ms, state.reset_at = parse_reset(reset_raw, b.reset_format or "none", now)

    elseif b.format == "ratio" then
      local rath = (b.ratio_header or ""):lower()
      local raw = (rath ~= "" and norm[rath]) or ""
      local slash = raw:find("/", 1, true)
      if slash then
        local used = parse_int_safe(raw:sub(1, slash - 1))
        local limit = parse_int_safe(raw:sub(slash + 1))
        if used ~= nil and limit ~= nil then
          state.used = used
          state.limit = limit
          local rem = to_int(limit - used)
          state.remaining = rem > 0 and rem or 0
        end
      end

    elseif b.format == "ietf_structured" then
      local sh = (b.structured_header or ""):lower()
      local ph = (b.policy_header or ""):lower()
      local rl_raw = ";" .. ((sh ~= "" and norm[sh]) or "")
      local pol_raw = ";" .. ((ph ~= "" and norm[ph]) or "")
      local r_str = rl_raw:match("[^%w_]r=(%d+)")
      local t_str = rl_raw:match("[^%w_]t=(%d+)")
      local q_str = pol_raw:match("[^%w_]q=(%d+)")
      state.remaining = r_str and parse_int_safe(r_str) or nil
      state.limit = q_str and parse_int_safe(q_str) or nil
      if state.limit ~= nil and state.remaining ~= nil then
        local diff = to_int(state.limit - state.remaining)
        state.used = diff > 0 and diff or 0
      end
      if t_str then
        state.reset_after_ms, state.reset_at = parse_reset(t_str, "delta_seconds", now)
      end
    end

    if state.limit ~= nil or state.remaining ~= nil or state.reset_after_ms ~= nil then
      buckets[b.name] = state
      if primary_limit == nil and state.limit ~= nil then
        primary_limit = state.limit
      end
      if primary_remaining == nil and state.remaining ~= nil then
        primary_remaining = state.remaining
      end
      if primary_reset_ms == nil and state.reset_after_ms ~= nil then
        primary_reset_ms = state.reset_after_ms
        primary_reset_at = state.reset_at
      end
    end
  end

  local retry_cfg = spec.retry
  local retry_header = (retry_cfg.retry_after_header or "retry-after"):lower()
  local retry_after_ms = parse_retry_after_ms(norm[retry_header], now)

  local is_limited = false
  for _, code in ipairs(retry_cfg.status_codes or {}) do
    if code == eff_status then
      is_limited = true
      break
    end
  end

  if pid == "github" and eff_status == 403 then
    is_limited = (primary_remaining == 0) or (retry_after_ms ~= nil)
  end

  if is_limited and retry_after_ms == nil then
    if retry_cfg.strategy == "wait_until_reset" and primary_reset_ms ~= nil then
      retry_after_ms = primary_reset_ms
    else
      retry_after_ms = to_int(retry_cfg.default_backoff_ms or 1000)
    end
  end

  return {
    provider = pid,
    is_limited = is_limited,
    limit = primary_limit,
    remaining = primary_remaining,
    reset_after_ms = primary_reset_ms,
    reset_at = primary_reset_at,
    retry_after_ms = is_limited and retry_after_ms or nil,
    strategy = retry_cfg.strategy,
    buckets = buckets,
  }
end

local RateLimitTracker = {}
RateLimitTracker.__index = RateLimitTracker

function RateLimitTracker.new(clock_ms)
  local self = setmetatable({}, RateLimitTracker)
  self._clock_ms = clock_ms or default_clock_ms
  self._state = {}
  return self
end

function RateLimitTracker:update(provider, headers, status, key)
  local now = to_int(self._clock_ms())
  local result = M.parse_rate_limit(provider, headers, status or 200, now)
  local slot = (key ~= nil and key ~= "" and tostring(key)) or result.provider or "default"
  self._state[slot] = { recorded_ms = now, result = result }
  return result
end

function RateLimitTracker:get_delay_ms(key, min_remaining)
  local entry = self._state[key]
  if not entry then
    return 0
  end
  local eff_min = 1
  if type(min_remaining) == "table" then
    eff_min = min_remaining.min_remaining or min_remaining.minRemaining or 1
  elseif min_remaining ~= nil then
    eff_min = min_remaining
  end

  local elapsed = to_int(self._clock_ms() - entry.recorded_ms)
  if elapsed < 0 then
    elapsed = 0
  end

  local res = entry.result
  if res.is_limited and res.retry_after_ms ~= nil then
    local d = to_int(res.retry_after_ms - elapsed)
    return d > 0 and d or 0
  end
  if res.remaining ~= nil and res.remaining < eff_min and res.reset_after_ms ~= nil then
    local d = to_int(res.reset_after_ms - elapsed)
    return d > 0 and d or 0
  end
  return 0
end

function RateLimitTracker:clear(key)
  if key == nil then
    self._state = {}
  else
    self._state[key] = nil
  end
end

function RateLimitTracker:snapshot()
  local out = {}
  for k, v in pairs(self._state) do
    out[k] = v.result
  end
  return out
end

M.RateLimitTracker = RateLimitTracker

return M
