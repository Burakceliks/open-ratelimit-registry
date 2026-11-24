# frozen_string_literal: true

require "json"
require_relative "../lib/open_ratelimit_registry"

mode = ARGV[0] || "--test"
registry_path = File.expand_path("../data/registry.json", __dir__)
providers = JSON.parse(File.read(registry_path, encoding: "UTF-8")).fetch("providers")

if mode == "--parity"
  now_ms = ARGV[1] ? ARGV[1].to_i : 1_795_443_500_000
  out = {}
  providers.each do |pid, spec|
    out[pid] = (spec["examples"] || []).map do |ex|
      res = OpenRateLimitRegistry.parse_rate_limit(
        pid,
        ex["headers"] || {},
        status: ex["status"] || 200,
        now_ms: now_ms
      )
      {
        "isLimited" => res.is_limited,
        "limit" => res.limit,
        "remaining" => res.remaining,
        "retryAfterMs" => res.retry_after_ms,
        "resetAfterMs" => res.reset_after_ms
      }
    end
  end
  puts JSON.generate(out)
  exit 0
end

failures = 0

assert_eq = lambda do |actual, expected, message|
  unless actual.eql?(expected)
    failures += 1
    $stderr.puts "FAIL: #{message}\n  expected: #{expected.inspect}\n  actual:   #{actual.inspect}"
  end
end

assert_true = lambda do |cond, message|
  unless cond
    failures += 1
    $stderr.puts "FAIL: #{message}"
  end
end

# 1. Validate all 30 providers and every example in data/registry.json
provider_list = OpenRateLimitRegistry.list_providers
assert_true.call(provider_list.length >= 30, "Expected at least 30 registered providers")
assert_true.call(!OpenRateLimitRegistry.get_provider("github").nil?, "Expected github provider spec")
assert_eq.call(OpenRateLimitRegistry.get_provider("unknown-nonexistent"), nil, "Unknown provider returns nil")

example_count = 0
providers.each do |pid, spec|
  (spec["examples"] || []).each_with_index do |ex, idx|
    example_count += 1
    label = "#{pid}[#{idx}]: #{ex['description']}"
    res = OpenRateLimitRegistry.parse_rate_limit(
      pid,
      ex["headers"] || {},
      status: ex["status"] || 200,
      now_ms: 1_795_443_500_000
    )
    exp = ex["expected"]
    assert_eq.call(res.is_limited, exp["is_limited"], "#{label} (is_limited)")
    assert_eq.call(res.limit, exp["limit"], "#{label} (limit)")
    assert_eq.call(res.remaining, exp["remaining"], "#{label} (remaining)")
    assert_eq.call(res.retry_after_ms, exp["retry_after_ms"], "#{label} (retry_after_ms)")
  end
end

# 2. RFC 9110 HTTP-date Retry-After
http_date_res = OpenRateLimitRegistry.parse_rate_limit(
  "slack",
  { "Retry-After" => "Mon, 23 Nov 2026 14:00:10 GMT" },
  status: 429,
  now_ms: 1_795_442_400_000
)
assert_eq.call(http_date_res.is_limited, true, "RFC 9110 HTTP-date Retry-After is_limited")
assert_eq.call(http_date_res.retry_after_ms, 10_000, "RFC 9110 HTTP-date Retry-After 10000ms")

# 3. Edge cases: Infinity/NaN, GitHub 403 non-limited vs limited, unknown provider fallback
gh_forbidden = OpenRateLimitRegistry.parse_rate_limit(
  "github",
  { "x-ratelimit-limit" => "5000", "x-ratelimit-remaining" => "100" },
  status: 403,
  now_ms: 1_795_443_500_000
)
assert_eq.call(gh_forbidden.is_limited, false, "GitHub 403 with remaining > 0 and no retry-after is not rate-limited")

nan_res = OpenRateLimitRegistry.parse_rate_limit(
  "github",
  { "x-ratelimit-limit" => "Infinity", "x-ratelimit-remaining" => "NaN", "retry-after" => "Infinity" },
  status: 200,
  now_ms: 1_795_443_500_000
)
assert_eq.call(nan_res.limit, nil, "Infinity header value returns nil")
assert_eq.call(nan_res.remaining, nil, "NaN header value returns nil")

unknown_429 = OpenRateLimitRegistry.parse_rate_limit("custom-unknown", {}, status: 429, now_ms: 1_795_443_500_000)
assert_eq.call(unknown_429.is_limited, true, "Unknown provider 429 is_limited")
assert_eq.call(unknown_429.retry_after_ms, 5000, "Unknown provider 429 defaults to 5000ms")

# 4. RateLimitTracker proactive delay and compute_backoff_ms
now = 1_795_443_500_000
tracker = OpenRateLimitRegistry::RateLimitTracker.new(clock_ms: -> { now })
tracker.update(
  "github",
  {
    "x-ratelimit-limit" => "5000",
    "x-ratelimit-remaining" => "0",
    "x-ratelimit-reset" => "1795443520"
  },
  status: 200
)
assert_eq.call(tracker.get_delay_ms("github", min_remaining: 1), 20_000, "Tracker initial proactive delay")
now += 5000
assert_eq.call(tracker.get_delay_ms("github", min_remaining: 1), 15_000, "Tracker elapsed proactive delay")
snap = tracker.snapshot
assert_true.call(snap.key?("github"), "Tracker snapshot includes github")
tracker.clear("github")
assert_eq.call(tracker.get_delay_ms("github", min_remaining: 1), 0, "Tracker delay after clear")

assert_eq.call(
  OpenRateLimitRegistry.compute_backoff_ms(2, base_ms: 1000, max_ms: 10_000, jitter: "none"),
  4000,
  "compute_backoff_ms none jitter"
)
assert_eq.call(
  OpenRateLimitRegistry.compute_backoff_ms(2, base_ms: 1000, max_ms: 10_000, jitter: "equal", rng: -> { 0.5 }),
  3000,
  "compute_backoff_ms equal jitter"
)
assert_eq.call(
  OpenRateLimitRegistry.compute_backoff_ms(2, base_ms: 1000, max_ms: 10_000, jitter: "full", rng: -> { 0.25 }),
  1000,
  "compute_backoff_ms full jitter"
)

# 5. parse_http_headers_text + detect_provider
raw_curl = "HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n{}"
status, headers = OpenRateLimitRegistry.parse_http_headers_text(raw_curl)
assert_eq.call(status, 429, "parse_http_headers_text status")
assert_eq.call(OpenRateLimitRegistry.detect_provider(headers), "anthropic", "detect_provider anthropic")
auto_res = OpenRateLimitRegistry.parse_rate_limit(nil, headers, status: status, now_ms: 1_795_443_500_000)
assert_eq.call(auto_res.is_limited, true, "Auto-detected anthropic is_limited")
assert_eq.call(auto_res.retry_after_ms, 12_000, "Auto-detected anthropic retry_after_ms")

if failures > 0
  $stderr.puts "Ruby SDK tests failed with #{failures} error(s)."
  exit 1
end

puts "Ruby SDK tests passed (#{provider_list.length} providers, #{example_count} registry examples + unit assertions)."
exit 0
