#include "open_ratelimit_registry/ratelimit.hpp"

#include <cstdlib>
#include <iostream>
#include <sstream>
#include <string>

namespace {

using namespace open_ratelimit_registry;

void require_true(bool cond, const std::string& msg) {
    if (!cond) {
        std::cerr << "FAIL: " << msg << "\n";
        std::exit(1);
    }
}

void require_opt_eq(
    const std::optional<std::int64_t>& actual,
    const std::optional<std::int64_t>& expected,
    const std::string& msg
) {
    if (actual != expected) {
        std::cerr << "FAIL: " << msg << " (actual=";
        if (actual.has_value()) std::cerr << *actual;
        else std::cerr << "null";
        std::cerr << ", expected=";
        if (expected.has_value()) std::cerr << *expected;
        else std::cerr << "null";
        std::cerr << ")\n";
        std::exit(1);
    }
}

std::string json_escape(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 2);
    out.push_back('"');
    for (char c : s) {
        if (c == '"') out += "\\\"";
        else if (c == '\\') out += "\\\\";
        else if (c == '\n') out += "\\n";
        else if (c == '\r') out += "\\r";
        else if (c == '\t') out += "\\t";
        else out.push_back(c);
    }
    out.push_back('"');
    return out;
}

std::string json_opt_int(const std::optional<std::int64_t>& val) {
    return val.has_value() ? std::to_string(*val) : std::string("null");
}

int run_tests() {
    const auto providers = list_providers();
    require_true(providers.size() >= 30, "expected at least 30 builtin providers");
    require_true(get_provider("GITHUB") != nullptr, "case-insensitive get_provider failed");
    require_true(get_provider("nonexistent-provider") == nullptr, "unknown get_provider should return nullptr");

    constexpr std::int64_t kParityNowMs = 1795443500000LL;
    std::size_t checked_examples = 0;

    for (const auto& spec : builtin_providers()) {
        for (const auto& ex : spec.examples) {
            const RateLimitResult res = parse_rate_limit(spec.id, ex.headers, ex.status, kParityNowMs);
            const std::string ctx = spec.id + ": " + ex.description;
            require_true(res.is_limited == ex.expected_is_limited, ctx + " (is_limited)");
            require_opt_eq(res.limit, ex.expected_limit, ctx + " (limit)");
            require_opt_eq(res.remaining, ex.expected_remaining, ctx + " (remaining)");
            require_opt_eq(res.retry_after_ms, ex.expected_retry_after_ms, ctx + " (retry_after_ms)");
            ++checked_examples;
        }
    }

    // RFC 9110 HTTP-date Retry-After: "Mon, 23 Nov 2026 14:00:10 GMT" vs 2026-11-23T14:00:00Z (1795442400000) == 10000
    {
        constexpr std::int64_t now_ms = 1795442400000LL;
        const auto res = parse_rate_limit(
            "slack",
            {{"Retry-After", "Mon, 23 Nov 2026 14:00:10 GMT"}},
            429,
            now_ms
        );
        require_true(res.is_limited, "slack HTTP-date 429 should be limited");
        require_opt_eq(res.retry_after_ms, std::int64_t{10000}, "slack HTTP-date retry_after_ms");
    }

    // Multi-part duration strings & RFC3339 timezone offsets & GitHub 403 non-limited rule
    {
        const auto openai_res = parse_rate_limit(
            "openai",
            {
                {"x-ratelimit-limit-requests", "500"},
                {"x-ratelimit-remaining-requests", "0"},
                {"x-ratelimit-reset-requests", "2m59.56s"},
            },
            429,
            1795442400000LL
        );
        require_true(openai_res.is_limited, "openai 429 limited");
        require_opt_eq(openai_res.reset_after_ms, std::int64_t{179560}, "openai compound duration reset_after_ms");
        require_opt_eq(openai_res.retry_after_ms, std::int64_t{179560}, "openai wait_until_reset retry_after_ms");

        const auto claude_tz = parse_rate_limit(
            "anthropic",
            {
                {"anthropic-ratelimit-requests-limit", "100"},
                {"anthropic-ratelimit-requests-remaining", "99"},
                {"anthropic-ratelimit-requests-reset", "2026-11-23T17:00:15+03:00"},
            },
            200,
            1795442400000LL
        );
        require_opt_eq(claude_tz.reset_after_ms, std::int64_t{15000}, "RFC3339 +03:00 offset reset_after_ms");
        require_true(
            claude_tz.reset_at.has_value() && *claude_tz.reset_at == "2026-11-23T14:00:15Z",
            "RFC3339 UTC normalization"
        );

        const auto gh_403 = parse_rate_limit(
            "github",
            {{"x-ratelimit-limit", "5000"}, {"x-ratelimit-remaining", "100"}},
            403,
            kParityNowMs
        );
        require_true(!gh_403.is_limited, "GitHub 403 with remaining > 0 and no retry-after is not rate-limited");

        const auto unk_429 = parse_rate_limit("unknown-service", {}, 429, kParityNowMs);
        require_true(unk_429.is_limited, "unknown 429 is limited");
        require_opt_eq(unk_429.retry_after_ms, std::int64_t{5000}, "unknown 429 default 5000ms");
    }

    // RateLimitTracker & compute_backoff_ms
    {
        std::int64_t now = 1795443500000LL;
        RateLimitTracker tracker([&now]() { return now; });
        tracker.update(
            "github",
            {
                {"x-ratelimit-limit", "5000"},
                {"x-ratelimit-remaining", "0"},
                {"x-ratelimit-reset", "1795443520"},
            },
            200
        );
        require_true(tracker.get_delay_ms("github", 1) == 20000, "tracker proactive delay 20000ms");
        now += 5000;
        require_true(tracker.get_delay_ms("github", 1) == 15000, "tracker proactive delay after 5s == 15000ms");
        require_true(tracker.snapshot().count("github") == 1, "tracker snapshot contains github");
        tracker.clear("github");
        require_true(tracker.get_delay_ms("github", 1) == 0, "tracker cleared delay == 0");

        require_true(compute_backoff_ms(2, 1000, 10000, "none") == 4000, "compute_backoff_ms none jitter");
        require_true(
            compute_backoff_ms(2, BackoffOptions{1000, 10000, "equal", []() { return 0.5; }}) == 3000,
            "compute_backoff_ms equal jitter"
        );
    }

    // parse_http_headers_text + detect_provider
    {
        const std::string raw =
            "HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n{}";
        const auto parsed = parse_http_headers_text(raw);
        require_true(parsed.status == 429, "parse_http_headers_text status == 429");
        const auto detected = detect_provider(parsed.headers);
        require_true(detected.has_value() && *detected == "anthropic", "detect_provider == anthropic");
        const auto res = parse_rate_limit(nullptr, parsed.headers, parsed.status, kParityNowMs);
        require_true(res.is_limited, "auto-detected anthropic 429 limited");
        require_opt_eq(res.retry_after_ms, std::int64_t{12000}, "auto-detected anthropic retry_after_ms == 12000");
    }

    std::cout << "C++17 SDK tests passed (" << builtin_providers().size() << " providers, "
              << checked_examples << " examples).\n";
    return 0;
}

int run_parity(std::int64_t now_ms) {
    std::ostringstream out;
    out << "{";
    bool first_provider = true;
    for (const auto& spec : builtin_providers()) {
        if (!first_provider) out << ",";
        first_provider = false;
        out << json_escape(spec.id) << ":[";
        bool first_ex = true;
        for (const auto& ex : spec.examples) {
            if (!first_ex) out << ",";
            first_ex = false;
            const RateLimitResult r = parse_rate_limit(spec.id, ex.headers, ex.status, now_ms);
            out << "{"
                << "\"isLimited\":" << (r.is_limited ? "true" : "false") << ","
                << "\"limit\":" << json_opt_int(r.limit) << ","
                << "\"remaining\":" << json_opt_int(r.remaining) << ","
                << "\"retryAfterMs\":" << json_opt_int(r.retry_after_ms) << ","
                << "\"resetAfterMs\":" << json_opt_int(r.reset_after_ms)
                << "}";
        }
        out << "]";
    }
    out << "}";
    std::cout << out.str() << "\n";
    return 0;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc >= 2 && std::string(argv[1]) == "--parity") {
        const std::int64_t now_ms = (argc >= 3) ? std::strtoll(argv[2], nullptr, 10) : 1795443500000LL;
        return run_parity(now_ms);
    }
    return run_tests();
}
