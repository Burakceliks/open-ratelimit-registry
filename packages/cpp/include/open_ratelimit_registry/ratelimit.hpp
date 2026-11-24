#ifndef OPEN_RATELIMIT_REGISTRY_RATELIMIT_HPP
#define OPEN_RATELIMIT_REGISTRY_RATELIMIT_HPP

#include "registry_data.hpp"

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <initializer_list>
#include <map>
#include <optional>
#include <random>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace open_ratelimit_registry {

struct RateLimitBucketState {
    std::string name;
    std::string unit;
    std::optional<std::int64_t> limit;
    std::optional<std::int64_t> remaining;
    std::optional<std::int64_t> used;
    std::optional<std::int64_t> reset_after_ms;
    std::optional<std::string> reset_at;
};

struct RateLimitResult {
    std::optional<std::string> provider;
    bool is_limited = false;
    std::optional<std::int64_t> limit;
    std::optional<std::int64_t> remaining;
    std::optional<std::int64_t> reset_after_ms;
    std::optional<std::string> reset_at;
    std::optional<std::int64_t> retry_after_ms;
    std::string strategy = "exponential_backoff_jitter";
    std::map<std::string, RateLimitBucketState> buckets;
};

struct ParsedHttpHeaders {
    int status = 200;
    std::unordered_map<std::string, std::string> headers;
};

struct BackoffOptions {
    std::int64_t base_ms = 1000;
    std::int64_t max_ms = 60000;
    std::string jitter = "full";
    std::function<double()> rng = nullptr;
};

class OptionalStringArg {
public:
    OptionalStringArg() = default;
    OptionalStringArg(std::nullopt_t) : value_(std::nullopt) {}
    OptionalStringArg(std::nullptr_t) : value_(std::nullopt) {}
    OptionalStringArg(const char* s) {
        if (s != nullptr && *s != '\0') {
            value_ = std::string(s);
        }
    }
    OptionalStringArg(const std::string& s) {
        if (!s.empty()) {
            value_ = s;
        }
    }
    OptionalStringArg(std::string&& s) {
        if (!s.empty()) {
            value_ = std::move(s);
        }
    }
    OptionalStringArg(const std::optional<std::string>& opt) {
        if (opt.has_value() && !opt->empty()) {
            value_ = *opt;
        }
    }

    const std::optional<std::string>& value() const noexcept { return value_; }

private:
    std::optional<std::string> value_;
};

namespace detail {

inline bool is_ascii_space(char c) noexcept {
    return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

inline bool is_ascii_digit(char c) noexcept {
    return c >= '0' && c <= '9';
}

inline bool is_ascii_word(char c) noexcept {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
}

inline char to_ascii_lower_char(char c) noexcept {
    return (c >= 'A' && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
}

inline std::string to_ascii_lower(const std::string& s) {
    std::string out;
    out.reserve(s.size());
    for (char c : s) {
        out.push_back(to_ascii_lower_char(c));
    }
    return out;
}

inline std::string trim_ascii(const std::string& s) {
    std::size_t start = 0;
    while (start < s.size() && is_ascii_space(s[start])) {
        ++start;
    }
    std::size_t end = s.size();
    while (end > start && is_ascii_space(s[end - 1])) {
        --end;
    }
    return s.substr(start, end - start);
}

inline std::int64_t current_epoch_ms() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count();
}

inline double default_random_unit() {
    thread_local std::mt19937_64 gen{std::random_device{}()};
    std::uniform_real_distribution<double> dist(0.0, 1.0);
    return dist(gen);
}

inline std::optional<double> parse_finite_double(const std::string& raw) {
    const std::string s = trim_ascii(raw);
    if (s.empty()) {
        return std::nullopt;
    }
    // Reject hex floats ("0x...") to match JS Number() / Python float()
    if (s.size() >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) {
        return std::nullopt;
    }
    if (s.size() >= 3 && (s[0] == '+' || s[0] == '-') && s[1] == '0' && (s[2] == 'x' || s[2] == 'X')) {
        return std::nullopt;
    }
    char* endptr = nullptr;
    const double val = std::strtod(s.c_str(), &endptr);
    if (endptr != s.c_str() + s.size() || !std::isfinite(val)) {
        return std::nullopt;
    }
    return val;
}

inline std::optional<std::int64_t> parse_int_safe(const std::string& raw) {
    const std::string s = trim_ascii(raw);
    if (s.empty()) {
        return std::nullopt;
    }
    // Fast exact integer path when purely [+-]?[0-9]+
    std::size_t idx = (s[0] == '+' || s[0] == '-') ? 1 : 0;
    bool all_digits = idx < s.size();
    for (std::size_t i = idx; i < s.size(); ++i) {
        if (!is_ascii_digit(s[i])) {
            all_digits = false;
            break;
        }
    }
    if (all_digits) {
        char* endptr = nullptr;
        errno = 0;
        const long long v = std::strtoll(s.c_str(), &endptr, 10);
        if (errno == 0 && endptr == s.c_str() + s.size()) {
            return static_cast<std::int64_t>(v);
        }
    }
    const auto d = parse_finite_double(s);
    if (!d.has_value()) {
        return std::nullopt;
    }
    if (*d < -9223372036854775808.0 || *d >= 9223372036854775808.0) {
        return std::nullopt;
    }
    return static_cast<std::int64_t>(*d);
}

inline std::optional<std::int64_t> parse_duration_ms(const std::string& val) {
    double total = 0.0;
    bool matched = false;
    const std::size_t n = val.size();
    std::size_t i = 0;
    while (i < n) {
        if (!is_ascii_digit(val[i])) {
            ++i;
            continue;
        }
        const std::size_t num_start = i;
        while (i < n && is_ascii_digit(val[i])) {
            ++i;
        }
        if (i + 1 < n && val[i] == '.' && is_ascii_digit(val[i + 1])) {
            ++i;
            while (i < n && is_ascii_digit(val[i])) {
                ++i;
            }
        }
        const std::string num_str = val.substr(num_start, i - num_start);
        if (i < n) {
            const char c0 = to_ascii_lower_char(val[i]);
            if (c0 == 'm' && i + 1 < n && to_ascii_lower_char(val[i + 1]) == 's') {
                const double amt = std::strtod(num_str.c_str(), nullptr);
                total += amt;
                matched = true;
                i += 2;
                continue;
            }
            if (c0 == 's' || c0 == 'm' || c0 == 'h' || c0 == 'd') {
                const double amt = std::strtod(num_str.c_str(), nullptr);
                if (c0 == 's') total += amt * 1000.0;
                else if (c0 == 'm') total += amt * 60000.0;
                else if (c0 == 'h') total += amt * 3600000.0;
                else if (c0 == 'd') total += amt * 86400000.0;
                matched = true;
                ++i;
                continue;
            }
        }
    }
    if (!matched) {
        return std::nullopt;
    }
    return static_cast<std::int64_t>(std::floor(total + 0.5));
}

inline bool is_leap_year(std::int64_t y) noexcept {
    return (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0);
}

inline int days_in_month(std::int64_t y, int m) noexcept {
    static constexpr int kDays[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (m < 1 || m > 12) return 0;
    if (m == 2 && is_leap_year(y)) return 29;
    return kDays[m - 1];
}

// Howard Hinnant's civil-to-days algorithm (pure UTC, zero locale/timezone dependence)
inline std::int64_t days_from_civil(std::int64_t y, int m, int d) noexcept {
    y -= (m <= 2) ? 1 : 0;
    const std::int64_t era = (y >= 0 ? y : y - 399) / 400;
    const std::int64_t yoe = y - era * 400;
    const std::int64_t doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
    const std::int64_t doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + doe - 719468;
}

struct CivilDate {
    std::int64_t year;
    int month;
    int day;
};

inline CivilDate civil_from_days(std::int64_t z) noexcept {
    z += 719468;
    const std::int64_t era = (z >= 0 ? z : z - 146096) / 146097;
    const std::int64_t doe = z - era * 146097;
    const std::int64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    std::int64_t y = yoe + era * 400;
    const std::int64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    const std::int64_t mp = (5 * doy + 2) / 153;
    const int d = static_cast<int>(doy - (153 * mp + 2) / 5 + 1);
    const int m = static_cast<int>(mp + (mp < 10 ? 3 : -9));
    y += (m <= 2) ? 1 : 0;
    return CivilDate{y, m, d};
}

inline std::string format_iso8601_utc(std::int64_t epoch_ms) {
    const std::int64_t days = (epoch_ms >= 0) ? (epoch_ms / 86400000LL) : ((epoch_ms - 86399999LL) / 86400000LL);
    std::int64_t rem = epoch_ms - days * 86400000LL;
    const int hour = static_cast<int>(rem / 3600000LL);
    rem %= 3600000LL;
    const int min = static_cast<int>(rem / 60000LL);
    rem %= 60000LL;
    const int sec = static_cast<int>(rem / 1000LL);
    const int ms = static_cast<int>(rem % 1000LL);

    const CivilDate cd = civil_from_days(days);
    char buf[64];
    if (ms == 0) {
        std::snprintf(
            buf,
            sizeof(buf),
            "%04lld-%02d-%02dT%02d:%02d:%02dZ",
            static_cast<long long>(cd.year),
            cd.month,
            cd.day,
            hour,
            min,
            sec
        );
    } else {
        std::snprintf(
            buf,
            sizeof(buf),
            "%04lld-%02d-%02dT%02d:%02d:%02d.%03dZ",
            static_cast<long long>(cd.year),
            cd.month,
            cd.day,
            hour,
            min,
            sec,
            ms
        );
    }
    return std::string(buf);
}

inline bool parse_fixed_digits(const std::string& s, std::size_t pos, std::size_t count, int& out) noexcept {
    if (pos + count > s.size()) return false;
    int val = 0;
    for (std::size_t i = 0; i < count; ++i) {
        const char c = s[pos + i];
        if (!is_ascii_digit(c)) return false;
        val = val * 10 + (c - '0');
    }
    out = val;
    return true;
}

inline std::optional<std::int64_t> parse_rfc3339_ms(const std::string& raw) {
    const std::string s = trim_ascii(raw);
    if (s.size() < 20) return std::nullopt;

    int year = 0;
    int month = 0;
    int day = 0;
    int hour = 0;
    int minute = 0;
    int second = 0;
    if (!parse_fixed_digits(s, 0, 4, year)) return std::nullopt;
    if (s[4] != '-') return std::nullopt;
    if (!parse_fixed_digits(s, 5, 2, month)) return std::nullopt;
    if (s[7] != '-') return std::nullopt;
    if (!parse_fixed_digits(s, 8, 2, day)) return std::nullopt;
    const char sep = s[10];
    if (sep != 'T' && sep != 't' && sep != ' ') return std::nullopt;
    if (!parse_fixed_digits(s, 11, 2, hour)) return std::nullopt;
    if (s[13] != ':') return std::nullopt;
    if (!parse_fixed_digits(s, 14, 2, minute)) return std::nullopt;
    if (s[16] != ':') return std::nullopt;
    if (!parse_fixed_digits(s, 17, 2, second)) return std::nullopt;

    if (month < 1 || month > 12) return std::nullopt;
    if (day < 1 || day > days_in_month(year, month)) return std::nullopt;
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 60) {
        return std::nullopt;
    }

    std::size_t pos = 19;
    std::int64_t frac_ms = 0;
    if (pos < s.size() && s[pos] == '.') {
        ++pos;
        if (pos >= s.size() || !is_ascii_digit(s[pos])) return std::nullopt;
        int digits_seen = 0;
        while (pos < s.size() && is_ascii_digit(s[pos])) {
            if (digits_seen < 3) {
                frac_ms = frac_ms * 10 + (s[pos] - '0');
                ++digits_seen;
            }
            ++pos;
        }
        while (digits_seen < 3) {
            frac_ms *= 10;
            ++digits_seen;
        }
    }

    if (pos >= s.size()) return std::nullopt;
    std::int64_t tz_offset_ms = 0;
    if (s[pos] == 'Z' || s[pos] == 'z') {
        ++pos;
        if (pos != s.size()) return std::nullopt;
    } else if (s[pos] == '+' || s[pos] == '-') {
        const std::int64_t sign = (s[pos] == '+') ? 1 : -1;
        ++pos;
        int tzh = 0;
        int tzm = 0;
        if (!parse_fixed_digits(s, pos, 2, tzh)) return std::nullopt;
        pos += 2;
        if (pos < s.size() && s[pos] == ':') ++pos;
        if (!parse_fixed_digits(s, pos, 2, tzm)) return std::nullopt;
        pos += 2;
        if (pos != s.size() || tzh > 23 || tzm > 59) return std::nullopt;
        tz_offset_ms = sign * (static_cast<std::int64_t>(tzh) * 3600000LL + static_cast<std::int64_t>(tzm) * 60000LL);
    } else {
        return std::nullopt;
    }

    const std::int64_t days = days_from_civil(year, month, day);
    return days * 86400000LL
         + static_cast<std::int64_t>(hour) * 3600000LL
         + static_cast<std::int64_t>(minute) * 60000LL
         + static_cast<std::int64_t>(second) * 1000LL
         + frac_ms
         - tz_offset_ms;
}

inline int parse_month_abbrev(const std::string& mon_lower) noexcept {
    if (mon_lower == "jan") return 1;
    if (mon_lower == "feb") return 2;
    if (mon_lower == "mar") return 3;
    if (mon_lower == "apr") return 4;
    if (mon_lower == "may") return 5;
    if (mon_lower == "jun") return 6;
    if (mon_lower == "jul") return 7;
    if (mon_lower == "aug") return 8;
    if (mon_lower == "sep") return 9;
    if (mon_lower == "oct") return 10;
    if (mon_lower == "nov") return 11;
    if (mon_lower == "dec") return 12;
    return 0;
}

// Parses RFC 9110 / RFC 1123 HTTP-date: e.g. "Mon, 23 Nov 2026 14:00:10 GMT"
inline std::optional<std::int64_t> parse_http_date_ms(const std::string& raw) {
    const std::string s = trim_ascii(raw);
    if (s.empty()) return std::nullopt;

    std::size_t pos = 0;
    const std::size_t comma = s.find(',');
    if (comma != std::string::npos) {
        pos = comma + 1;
        while (pos < s.size() && is_ascii_space(s[pos])) ++pos;
    }

    // Day (1 or 2 digits)
    if (pos >= s.size() || !is_ascii_digit(s[pos])) return std::nullopt;
    int day = 0;
    int day_digits = 0;
    while (pos < s.size() && is_ascii_digit(s[pos]) && day_digits < 2) {
        day = day * 10 + (s[pos] - '0');
        ++pos;
        ++day_digits;
    }
    if (pos >= s.size() || (s[pos] != ' ' && s[pos] != '-')) return std::nullopt;
    while (pos < s.size() && (s[pos] == ' ' || s[pos] == '-')) ++pos;

    // Month (3 letters)
    if (pos + 3 > s.size()) return std::nullopt;
    const int month = parse_month_abbrev(to_ascii_lower(s.substr(pos, 3)));
    if (month == 0) return std::nullopt;
    pos += 3;
    if (pos >= s.size() || (s[pos] != ' ' && s[pos] != '-')) return std::nullopt;
    while (pos < s.size() && (s[pos] == ' ' || s[pos] == '-')) ++pos;

    // Year (4 digits, or 2 digits RFC 850)
    if (pos >= s.size() || !is_ascii_digit(s[pos])) return std::nullopt;
    int year = 0;
    int year_digits = 0;
    while (pos < s.size() && is_ascii_digit(s[pos]) && year_digits < 4) {
        year = year * 10 + (s[pos] - '0');
        ++pos;
        ++year_digits;
    }
    if (year_digits == 2) {
        year += (year < 70) ? 2000 : 1900;
    } else if (year_digits != 4) {
        return std::nullopt;
    }

    while (pos < s.size() && is_ascii_space(s[pos])) ++pos;

    int hour = 0;
    int minute = 0;
    int second = 0;
    if (!parse_fixed_digits(s, pos, 2, hour)) return std::nullopt;
    pos += 2;
    if (pos >= s.size() || s[pos] != ':') return std::nullopt;
    ++pos;
    if (!parse_fixed_digits(s, pos, 2, minute)) return std::nullopt;
    pos += 2;
    if (pos >= s.size() || s[pos] != ':') return std::nullopt;
    ++pos;
    if (!parse_fixed_digits(s, pos, 2, second)) return std::nullopt;
    pos += 2;

    if (day < 1 || day > days_in_month(year, month)) return std::nullopt;
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 60) {
        return std::nullopt;
    }

    while (pos < s.size() && is_ascii_space(s[pos])) ++pos;
    std::int64_t tz_offset_ms = 0;
    if (pos < s.size()) {
        const std::string tz = to_ascii_lower(s.substr(pos));
        if (tz == "gmt" || tz == "utc" || tz == "z" || tz == "+0000" || tz == "-0000" || tz == "+00:00") {
            tz_offset_ms = 0;
        } else if ((tz[0] == '+' || tz[0] == '-') && (tz.size() == 5 || (tz.size() == 6 && tz[3] == ':'))) {
            const std::int64_t sign = (tz[0] == '+') ? 1 : -1;
            int tzh = 0;
            int tzm = 0;
            const std::size_t mpos = (tz.size() == 6) ? 4 : 3;
            if (!parse_fixed_digits(tz, 1, 2, tzh) || !parse_fixed_digits(tz, mpos, 2, tzm)) {
                return std::nullopt;
            }
            if (tzh > 23 || tzm > 59) return std::nullopt;
            tz_offset_ms = sign * (static_cast<std::int64_t>(tzh) * 3600000LL + static_cast<std::int64_t>(tzm) * 60000LL);
        } else {
            return std::nullopt;
        }
    }

    const std::int64_t days = days_from_civil(year, month, day);
    return days * 86400000LL
         + static_cast<std::int64_t>(hour) * 3600000LL
         + static_cast<std::int64_t>(minute) * 60000LL
         + static_cast<std::int64_t>(second) * 1000LL
         - tz_offset_ms;
}

inline std::optional<std::int64_t> parse_any_date_ms(const std::string& raw) {
    if (auto http_ms = parse_http_date_ms(raw)) return http_ms;
    if (auto iso_ms = parse_rfc3339_ms(raw)) return iso_ms;
    return std::nullopt;
}

inline std::optional<std::int64_t> parse_retry_after_ms(const std::string* raw, std::int64_t now_ms) {
    if (raw == nullptr || raw->empty()) {
        return std::nullopt;
    }
    if (const auto num = parse_finite_double(*raw)) {
        const auto rounded = static_cast<std::int64_t>(std::floor(*num * 1000.0 + 0.5));
        return std::max<std::int64_t>(0, rounded);
    }
    if (const auto date_ms = parse_any_date_ms(*raw)) {
        return std::max<std::int64_t>(0, *date_ms - now_ms);
    }
    return std::nullopt;
}

inline std::pair<std::optional<std::int64_t>, std::optional<std::string>> parse_reset(
    const std::string* raw,
    const std::string& format,
    std::int64_t now_ms
) {
    if (raw == nullptr || raw->empty() || format == "none") {
        return {std::nullopt, std::nullopt};
    }
    if (format == "epoch_milliseconds") {
        const auto ms = parse_int_safe(*raw);
        if (!ms.has_value()) return {std::nullopt, std::nullopt};
        return {std::max<std::int64_t>(0, *ms - now_ms), format_iso8601_utc(*ms)};
    }
    if (format == "epoch_seconds") {
        const auto sec = parse_int_safe(*raw);
        if (!sec.has_value()) return {std::nullopt, std::nullopt};
        const std::int64_t target_ms = *sec * 1000LL;
        return {std::max<std::int64_t>(0, target_ms - now_ms), format_iso8601_utc(target_ms)};
    }
    if (format == "delta_seconds") {
        const auto sec = parse_int_safe(*raw);
        if (!sec.has_value()) return {std::nullopt, std::nullopt};
        const std::int64_t ms = std::max<std::int64_t>(0, *sec * 1000LL);
        return {ms, format_iso8601_utc(now_ms + ms)};
    }
    if (format == "rfc3339") {
        const auto t = parse_rfc3339_ms(*raw);
        if (!t.has_value()) return {std::nullopt, std::nullopt};
        return {std::max<std::int64_t>(0, *t - now_ms), format_iso8601_utc(*t)};
    }
    if (format == "duration_string") {
        const auto ms = parse_duration_ms(*raw);
        if (!ms.has_value()) return {std::nullopt, std::nullopt};
        return {*ms, format_iso8601_utc(now_ms + *ms)};
    }
    return {std::nullopt, std::nullopt};
}

inline std::optional<std::string> extract_ietf_uint_param(const std::string& raw, char key) {
    const std::size_t n = raw.size();
    for (std::size_t i = 0; i + 2 <= n; ++i) {
        if (raw[i] == key && raw[i + 1] == '=' && (i == 0 || !is_ascii_word(raw[i - 1]))) {
            std::size_t j = i + 2;
            while (j < n && is_ascii_digit(raw[j])) {
                ++j;
            }
            if (j > i + 2) {
                return raw.substr(i + 2, j - (i + 2));
            }
        }
    }
    return std::nullopt;
}

template <typename HeaderContainer>
inline std::unordered_map<std::string, std::string> normalize_headers(const HeaderContainer& headers) {
    std::unordered_map<std::string, std::string> out;
    for (const auto& kv : headers) {
        out[to_ascii_lower(kv.first)] = trim_ascii(kv.second);
    }
    return out;
}

inline const std::string* find_header(
    const std::unordered_map<std::string, std::string>& norm,
    const std::string& header_name
) {
    if (header_name.empty()) return nullptr;
    const auto it = norm.find(to_ascii_lower(header_name));
    return (it != norm.end()) ? &it->second : nullptr;
}

inline const std::unordered_map<std::string, const ProviderSpec*>& provider_index() {
    static const auto kIndex = []() {
        std::unordered_map<std::string, const ProviderSpec*> idx;
        for (const auto& p : builtin_providers()) {
            idx.emplace(to_ascii_lower(p.id), &p);
        }
        return idx;
    }();
    return kIndex;
}

inline std::optional<std::string> detect_provider_normalized(
    const std::unordered_map<std::string, std::string>& norm
) {
    for (const auto& spec : builtin_providers()) {
        for (const auto& hint : spec.detect_headers) {
            if (norm.find(to_ascii_lower(hint)) != norm.end()) {
                return spec.id;
            }
        }
    }
    return std::nullopt;
}

inline std::optional<int> match_http_status_line(const std::string& trimmed) {
    // Matches ^HTTP/\d(?:\.\d)?\s+(\d{3})\b case-insensitive
    if (trimmed.size() < 9) return std::nullopt;
    if (to_ascii_lower_char(trimmed[0]) != 'h' ||
        to_ascii_lower_char(trimmed[1]) != 't' ||
        to_ascii_lower_char(trimmed[2]) != 't' ||
        to_ascii_lower_char(trimmed[3]) != 'p' ||
        trimmed[4] != '/' ||
        !is_ascii_digit(trimmed[5])) {
        return std::nullopt;
    }
    std::size_t pos = 6;
    if (pos + 1 < trimmed.size() && trimmed[pos] == '.' && is_ascii_digit(trimmed[pos + 1])) {
        pos += 2;
    }
    if (pos >= trimmed.size() || !is_ascii_space(trimmed[pos])) {
        return std::nullopt;
    }
    while (pos < trimmed.size() && is_ascii_space(trimmed[pos])) {
        ++pos;
    }
    int code = 0;
    if (!parse_fixed_digits(trimmed, pos, 3, code)) {
        return std::nullopt;
    }
    if (pos + 3 < trimmed.size() && is_ascii_word(trimmed[pos + 3])) {
        return std::nullopt;
    }
    return code;
}

inline RateLimitResult parse_rate_limit_normalized(
    const std::optional<std::string>& provider,
    const std::unordered_map<std::string, std::string>& norm,
    int status,
    std::int64_t now_ms
) {
    const std::optional<std::string> pid = provider.has_value()
        ? std::optional<std::string>(to_ascii_lower(*provider))
        : detect_provider_normalized(norm);

    const ProviderSpec* spec = nullptr;
    if (pid.has_value()) {
        const auto& idx = provider_index();
        const auto it = idx.find(*pid);
        if (it != idx.end()) {
            spec = it->second;
        }
    }

    if (spec == nullptr) {
        const auto retry_ms = parse_retry_after_ms(find_header(norm, "retry-after"), now_ms);
        const bool is_limited = (status == 429);
        RateLimitResult res;
        res.provider = pid;
        res.is_limited = is_limited;
        if (is_limited) {
            res.retry_after_ms = retry_ms.has_value() ? *retry_ms : std::int64_t{5000};
        }
        res.strategy = "exponential_backoff_jitter";
        return res;
    }

    std::map<std::string, RateLimitBucketState> parsed_buckets;
    std::optional<std::int64_t> primary_limit;
    std::optional<std::int64_t> primary_remaining;
    std::optional<std::int64_t> primary_reset_ms;
    std::optional<std::string> primary_reset_at;

    for (const auto& b : spec->buckets) {
        RateLimitBucketState state;
        state.name = b.name;
        state.unit = b.unit;

        if (b.format == "triplet") {
            if (const auto* lh = find_header(norm, b.limit_header)) {
                state.limit = parse_int_safe(*lh);
            }
            if (const auto* rh = find_header(norm, b.remaining_header)) {
                state.remaining = parse_int_safe(*rh);
            }
            if (state.limit.has_value() && state.remaining.has_value()) {
                state.used = std::max<std::int64_t>(0, *state.limit - *state.remaining);
            }
            const auto [reset_ms, reset_at] = parse_reset(
                find_header(norm, b.reset_header),
                b.reset_format.empty() ? "none" : b.reset_format,
                now_ms
            );
            state.reset_after_ms = reset_ms;
            state.reset_at = reset_at;
        } else if (b.format == "ratio") {
            if (const auto* rath = find_header(norm, b.ratio_header)) {
                const std::size_t slash = rath->find('/');
                if (slash != std::string::npos) {
                    const auto used = parse_int_safe(rath->substr(0, slash));
                    const auto limit = parse_int_safe(rath->substr(slash + 1));
                    if (used.has_value() && limit.has_value()) {
                        state.used = *used;
                        state.limit = *limit;
                        state.remaining = std::max<std::int64_t>(0, *limit - *used);
                    }
                }
            }
        } else if (b.format == "ietf_structured") {
            const std::string empty_str;
            const auto* sh = find_header(norm, b.structured_header);
            const auto* ph = find_header(norm, b.policy_header);
            const std::string& rl_raw = (sh != nullptr) ? *sh : empty_str;
            const std::string& pol_raw = (ph != nullptr) ? *ph : empty_str;

            if (const auto r_str = extract_ietf_uint_param(rl_raw, 'r')) {
                state.remaining = parse_int_safe(*r_str);
            }
            if (const auto q_str = extract_ietf_uint_param(pol_raw, 'q')) {
                state.limit = parse_int_safe(*q_str);
            }
            if (state.limit.has_value() && state.remaining.has_value()) {
                state.used = std::max<std::int64_t>(0, *state.limit - *state.remaining);
            }
            if (const auto t_str = extract_ietf_uint_param(rl_raw, 't')) {
                const auto [reset_ms, reset_at] = parse_reset(&(*t_str), "delta_seconds", now_ms);
                state.reset_after_ms = reset_ms;
                state.reset_at = reset_at;
            }
        }

        if (state.limit.has_value() || state.remaining.has_value() || state.reset_after_ms.has_value()) {
            if (!primary_limit.has_value() && state.limit.has_value()) {
                primary_limit = state.limit;
            }
            if (!primary_remaining.has_value() && state.remaining.has_value()) {
                primary_remaining = state.remaining;
            }
            if (!primary_reset_ms.has_value() && state.reset_after_ms.has_value()) {
                primary_reset_ms = state.reset_after_ms;
                primary_reset_at = state.reset_at;
            }
            parsed_buckets[b.name] = std::move(state);
        }
    }

    const auto& retry_cfg = spec->retry;
    const std::string retry_header = retry_cfg.retry_after_header.empty()
        ? "retry-after"
        : to_ascii_lower(retry_cfg.retry_after_header);
    std::optional<std::int64_t> retry_after_ms = parse_retry_after_ms(find_header(norm, retry_header), now_ms);

    bool is_limited = std::find(
        retry_cfg.status_codes.begin(),
        retry_cfg.status_codes.end(),
        status
    ) != retry_cfg.status_codes.end();

    if (pid.has_value() && *pid == "github" && status == 403) {
        const bool rem_zero = primary_remaining.has_value() && (*primary_remaining == 0);
        is_limited = rem_zero || retry_after_ms.has_value();
    }

    if (is_limited && !retry_after_ms.has_value()) {
        if (retry_cfg.strategy == "wait_until_reset" && primary_reset_ms.has_value()) {
            retry_after_ms = primary_reset_ms;
        } else {
            retry_after_ms = retry_cfg.default_backoff_ms;
        }
    }

    RateLimitResult res;
    res.provider = pid;
    res.is_limited = is_limited;
    res.limit = primary_limit;
    res.remaining = primary_remaining;
    res.reset_after_ms = primary_reset_ms;
    res.reset_at = primary_reset_at;
    res.retry_after_ms = is_limited ? retry_after_ms : std::nullopt;
    res.strategy = retry_cfg.strategy;
    res.buckets = std::move(parsed_buckets);
    return res;
}

}  // namespace detail

inline std::vector<std::string> list_providers() {
    std::vector<std::string> ids;
    ids.reserve(builtin_providers().size());
    for (const auto& p : builtin_providers()) {
        ids.push_back(p.id);
    }
    std::sort(ids.begin(), ids.end());
    return ids;
}

inline const ProviderSpec* get_provider(const std::string& provider_id) {
    const auto& idx = detail::provider_index();
    const auto it = idx.find(detail::to_ascii_lower(provider_id));
    return (it != idx.end()) ? it->second : nullptr;
}

template <typename HeaderContainer>
inline std::optional<std::string> detect_provider(const HeaderContainer& headers) {
    return detail::detect_provider_normalized(detail::normalize_headers(headers));
}

inline std::optional<std::string> detect_provider(
    std::initializer_list<std::pair<std::string, std::string>> headers
) {
    return detail::detect_provider_normalized(detail::normalize_headers(headers));
}

inline ParsedHttpHeaders parse_http_headers_text(const std::string& raw_text) {
    ParsedHttpHeaders out;
    std::size_t pos = 0;
    const std::size_t n = raw_text.size();
    while (pos <= n) {
        std::size_t eol = raw_text.find('\n', pos);
        std::string line = (eol == std::string::npos)
            ? raw_text.substr(pos)
            : raw_text.substr(pos, eol - pos);
        if (!line.empty() && line.back() == '\r') {
            line.pop_back();
        }
        const std::string trimmed = detail::trim_ascii(line);
        if (trimmed.empty()) {
            if (!out.headers.empty()) {
                break;
            }
        } else if (const auto code = detail::match_http_status_line(trimmed)) {
            out.status = *code;
        } else {
            const std::size_t colon = trimmed.find(':');
            if (colon != std::string::npos && colon > 0) {
                const std::string k = detail::to_ascii_lower(detail::trim_ascii(trimmed.substr(0, colon)));
                const std::string v = detail::trim_ascii(trimmed.substr(colon + 1));
                out.headers[k] = v;
            }
        }
        if (eol == std::string::npos) {
            break;
        }
        pos = eol + 1;
    }
    return out;
}

inline std::int64_t compute_backoff_ms(
    int attempt,
    std::int64_t base_ms = 1000,
    std::int64_t max_ms = 60000,
    const std::string& jitter = "full",
    std::function<double()> rng = nullptr
) {
    const double exp_factor = std::pow(2.0, static_cast<double>(std::max(0, attempt)));
    const double cap = std::min(static_cast<double>(max_ms), static_cast<double>(base_ms) * exp_factor);
    if (jitter == "none") {
        return static_cast<std::int64_t>(std::floor(cap + 0.5));
    }
    const double r = rng ? rng() : detail::default_random_unit();
    if (jitter == "equal") {
        return static_cast<std::int64_t>(std::floor((cap / 2.0) + (r * (cap / 2.0)) + 0.5));
    }
    return static_cast<std::int64_t>(std::floor((r * cap) + 0.5));
}

inline std::int64_t compute_backoff_ms(int attempt, const BackoffOptions& opts) {
    return compute_backoff_ms(attempt, opts.base_ms, opts.max_ms, opts.jitter, opts.rng);
}

template <typename HeaderContainer>
inline RateLimitResult parse_rate_limit(
    OptionalStringArg provider,
    const HeaderContainer& headers,
    int status = 200,
    std::optional<std::int64_t> now_ms = std::nullopt
) {
    const std::int64_t effective_now = now_ms.has_value() ? *now_ms : detail::current_epoch_ms();
    return detail::parse_rate_limit_normalized(
        provider.value(),
        detail::normalize_headers(headers),
        status,
        effective_now
    );
}

inline RateLimitResult parse_rate_limit(
    OptionalStringArg provider,
    std::initializer_list<std::pair<std::string, std::string>> headers,
    int status = 200,
    std::optional<std::int64_t> now_ms = std::nullopt
) {
    const std::int64_t effective_now = now_ms.has_value() ? *now_ms : detail::current_epoch_ms();
    return detail::parse_rate_limit_normalized(
        provider.value(),
        detail::normalize_headers(headers),
        status,
        effective_now
    );
}

class RateLimitTracker {
public:
    explicit RateLimitTracker(std::function<std::int64_t()> clock_ms = nullptr)
        : clock_ms_(clock_ms ? std::move(clock_ms) : std::function<std::int64_t()>(detail::current_epoch_ms)) {}

    template <typename HeaderContainer>
    RateLimitResult update(
        OptionalStringArg provider,
        const HeaderContainer& headers,
        int status = 200,
        OptionalStringArg key = std::nullopt
    ) {
        const std::int64_t now = clock_ms_();
        RateLimitResult result = parse_rate_limit(provider, headers, status, now);
        const std::string slot = key.value().has_value()
            ? *key.value()
            : (result.provider.has_value() ? *result.provider : std::string("default"));
        state_[slot] = Entry{now, result};
        return result;
    }

    RateLimitResult update(
        OptionalStringArg provider,
        std::initializer_list<std::pair<std::string, std::string>> headers,
        int status = 200,
        OptionalStringArg key = std::nullopt
    ) {
        const std::int64_t now = clock_ms_();
        RateLimitResult result = parse_rate_limit(provider, headers, status, now);
        const std::string slot = key.value().has_value()
            ? *key.value()
            : (result.provider.has_value() ? *result.provider : std::string("default"));
        state_[slot] = Entry{now, result};
        return result;
    }

    std::int64_t get_delay_ms(const std::string& key, std::int64_t min_remaining = 1) const {
        const auto it = state_.find(key);
        if (it == state_.end()) {
            return 0;
        }
        const std::int64_t elapsed = std::max<std::int64_t>(0, clock_ms_() - it->second.recorded_ms);
        const RateLimitResult& res = it->second.result;
        if (res.is_limited && res.retry_after_ms.has_value()) {
            return std::max<std::int64_t>(0, *res.retry_after_ms - elapsed);
        }
        if (res.remaining.has_value() && *res.remaining < min_remaining && res.reset_after_ms.has_value()) {
            return std::max<std::int64_t>(0, *res.reset_after_ms - elapsed);
        }
        return 0;
    }

    void clear(OptionalStringArg key = std::nullopt) {
        if (!key.value().has_value()) {
            state_.clear();
        } else {
            state_.erase(*key.value());
        }
    }

    std::map<std::string, RateLimitResult> snapshot() const {
        std::map<std::string, RateLimitResult> out;
        for (const auto& kv : state_) {
            out.emplace(kv.first, kv.second.result);
        }
        return out;
    }

private:
    struct Entry {
        std::int64_t recorded_ms = 0;
        RateLimitResult result;
    };

    std::function<std::int64_t()> clock_ms_;
    std::unordered_map<std::string, Entry> state_;
};

}  // namespace open_ratelimit_registry

#endif  // OPEN_RATELIMIT_REGISTRY_RATELIMIT_HPP
