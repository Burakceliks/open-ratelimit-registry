pub mod registry_data;

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

pub use registry_data::VERSION;
use registry_data::{ProviderSpec, PROVIDERS};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RateLimitBucketState {
    pub name: String,
    pub unit: String,
    pub limit: Option<i64>,
    pub remaining: Option<i64>,
    pub used: Option<i64>,
    pub reset_after_ms: Option<i64>,
    pub reset_at: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RateLimitResult {
    pub provider: Option<String>,
    pub is_limited: bool,
    pub limit: Option<i64>,
    pub remaining: Option<i64>,
    pub reset_after_ms: Option<i64>,
    pub reset_at: Option<String>,
    pub retry_after_ms: Option<i64>,
    pub strategy: String,
    pub buckets: HashMap<String, RateLimitBucketState>,
}

pub fn list_providers() -> Vec<&'static str> {
    let mut ids: Vec<&'static str> = PROVIDERS.iter().map(|p| p.id).collect();
    ids.sort_unstable();
    ids
}

pub fn get_provider(id: &str) -> Option<&'static ProviderSpec> {
    let lower = id.to_ascii_lowercase();
    PROVIDERS.iter().find(|p| p.id == lower)
}

fn normalize_headers(headers: &HashMap<String, String>) -> HashMap<String, String> {
    let mut out = HashMap::with_capacity(headers.len());
    for (k, v) in headers {
        out.insert(k.to_ascii_lowercase(), v.trim().to_string());
    }
    out
}

fn parse_int_safe(val: Option<&str>) -> Option<i64> {
    let s = val?.trim();
    if s.is_empty() {
        return None;
    }
    if let Ok(n) = s.parse::<i64>() {
        return Some(n);
    }
    let f = s.parse::<f64>().ok()?;
    if !f.is_finite() {
        return None;
    }
    Some(f.trunc() as i64)
}

fn parse_duration_ms(val: &str) -> Option<i64> {
    let bytes = val.as_bytes();
    let len = bytes.len();
    let mut i = 0;
    let mut total = 0.0_f64;
    let mut matched = false;

    while i < len {
        if !bytes[i].is_ascii_digit() {
            i += 1;
            continue;
        }
        let num_start = i;
        let mut j = i;
        while j < len && bytes[j].is_ascii_digit() {
            j += 1;
        }
        if j < len && bytes[j] == b'.' && j + 1 < len && bytes[j + 1].is_ascii_digit() {
            j += 1;
            while j < len && bytes[j].is_ascii_digit() {
                j += 1;
            }
        }
        let num_end = j;
        if num_end >= len {
            break;
        }

        let (mult, unit_len) = if num_end + 2 <= len
            && bytes[num_end].eq_ignore_ascii_case(&b'm')
            && bytes[num_end + 1].eq_ignore_ascii_case(&b's')
        {
            (Some(1.0_f64), 2)
        } else {
            match bytes[num_end].to_ascii_lowercase() {
                b's' => (Some(1000.0_f64), 1),
                b'm' => (Some(60_000.0_f64), 1),
                b'h' => (Some(3_600_000.0_f64), 1),
                b'd' => (Some(86_400_000.0_f64), 1),
                _ => (None, 0),
            }
        };

        if let Some(multiplier) = mult {
            if let Ok(amt) = val[num_start..num_end].parse::<f64>() {
                if amt.is_finite() {
                    matched = true;
                    total += amt * multiplier;
                }
            }
            i = num_end + unit_len;
        } else {
            i += 1;
        }
    }

    if matched {
        Some(total.round() as i64)
    } else {
        None
    }
}

/// Howard Hinnant's `days_from_civil` algorithm: returns days since 1970-01-01 UTC.
fn days_from_civil(y: i64, m: u32, d: u32) -> i64 {
    let y = y - if m <= 2 { 1 } else { 0 };
    let era = (if y >= 0 { y } else { y - 399 }) / 400;
    let yoe = (y - era * 400) as u64; // [0, 399]
    let m = m as u64;
    let d = d as u64;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1; // [0, 365]
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy; // [0, 146096]
    era * 146097 + (doe as i64) - 719468
}

/// Howard Hinnant's `civil_from_days` algorithm: converts days since 1970-01-01 UTC to (year, month, day).
fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719468;
    let era = (if z >= 0 { z } else { z - 146096 }) / 146097;
    let doe = (z - era * 146097) as u64; // [0, 146096]
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365; // [0, 399]
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100); // [0, 365]
    let mp = (5 * doy + 2) / 153; // [0, 11]
    let d = doy - (153 * mp + 2) / 5 + 1; // [1, 31]
    let m = if mp < 10 { mp + 3 } else { mp - 9 }; // [1, 12]
    let y = y + if m <= 2 { 1 } else { 0 };
    (y, m as u32, d as u32)
}

fn is_leap_year(y: i64) -> bool {
    (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0)
}

fn days_in_month(y: i64, m: u32) -> u32 {
    match m {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 => {
            if is_leap_year(y) {
                29
            } else {
                28
            }
        }
        _ => 0,
    }
}

fn format_iso8601_utc(epoch_ms: i64) -> String {
    let days = epoch_ms.div_euclid(86_400_000);
    let rem_ms = epoch_ms.rem_euclid(86_400_000) as u64;
    let (year, month, day) = civil_from_days(days);
    let total_secs = rem_ms / 1000;
    let millis = rem_ms % 1000;
    let hour = total_secs / 3600;
    let minute = (total_secs % 3600) / 60;
    let second = total_secs % 60;
    if millis == 0 {
        format!(
            "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}Z",
            year, month, day, hour, minute, second
        )
    } else {
        format!(
            "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z",
            year, month, day, hour, minute, second, millis
        )
    }
}

fn parse_hms(s: &str) -> Option<(u32, u32, u32)> {
    if s.len() != 8 || !s.is_ascii() {
        return None;
    }
    let b = s.as_bytes();
    if b[2] != b':' || b[5] != b':' {
        return None;
    }
    let hour: u32 = s[0..2].parse().ok()?;
    let minute: u32 = s[3..5].parse().ok()?;
    let second: u32 = s[6..8].parse().ok()?;
    if hour > 23 || minute > 59 || second > 60 {
        return None;
    }
    Some((hour, minute, second))
}

fn parse_month_abbrev(s: &str) -> Option<u32> {
    if s.len() != 3 || !s.is_ascii() {
        return None;
    }
    match &s.to_ascii_lowercase()[..] {
        "jan" => Some(1),
        "feb" => Some(2),
        "mar" => Some(3),
        "apr" => Some(4),
        "may" => Some(5),
        "jun" => Some(6),
        "jul" => Some(7),
        "aug" => Some(8),
        "sep" => Some(9),
        "oct" => Some(10),
        "nov" => Some(11),
        "dec" => Some(12),
        _ => None,
    }
}

fn is_valid_weekday(s: &str) -> bool {
    matches!(
        s.to_ascii_lowercase().as_str(),
        "mon"
            | "tue"
            | "wed"
            | "thu"
            | "fri"
            | "sat"
            | "sun"
            | "monday"
            | "tuesday"
            | "wednesday"
            | "thursday"
            | "friday"
            | "saturday"
            | "sunday"
    )
}

fn parse_tz_token(tz: &str) -> Option<i64> {
    if tz.eq_ignore_ascii_case("GMT")
        || tz.eq_ignore_ascii_case("UTC")
        || tz.eq_ignore_ascii_case("UT")
        || tz.eq_ignore_ascii_case("Z")
    {
        return Some(0);
    }
    if tz.len() >= 5 && (tz.starts_with('+') || tz.starts_with('-')) {
        let sign = if tz.starts_with('+') { 1_i64 } else { -1_i64 };
        let rest = &tz[1..];
        let (hh_s, mm_s) = if rest.len() == 5 && rest.as_bytes()[2] == b':' {
            (&rest[0..2], &rest[3..5])
        } else if rest.len() == 4 {
            (&rest[0..2], &rest[2..4])
        } else {
            return None;
        };
        let hh: u32 = hh_s.parse().ok()?;
        let mm: u32 = mm_s.parse().ok()?;
        if hh <= 23 && mm <= 59 {
            return Some(sign * ((hh as i64) * 3600 + (mm as i64) * 60));
        }
    }
    None
}

/// Parses RFC 9110 HTTP-date strings (IMF-fixdate / RFC 1123, RFC 850, and ANSI C asctime) to UTC epoch ms.
fn parse_http_date_ms(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if !s.is_ascii() {
        return None;
    }
    let parts: Vec<&str> = s.split_ascii_whitespace().collect();

    let (year, month, day, hour, minute, second, offset_secs) = if parts.len() == 6
        && parts[0].ends_with(',')
    {
        // IMF-fixdate / RFC 1123: "Mon, 23 Nov 2026 14:00:10 GMT"
        let wk = &parts[0][..parts[0].len() - 1];
        if !is_valid_weekday(wk) || parts[3].len() != 4 {
            return None;
        }
        let d: u32 = parts[1].parse().ok()?;
        let m = parse_month_abbrev(parts[2])?;
        let y: i64 = parts[3].parse().ok()?;
        let (hh, mm, ss) = parse_hms(parts[4])?;
        let off = parse_tz_token(parts[5])?;
        (y, m, d, hh, mm, ss, off)
    } else if parts.len() == 4 && parts[0].ends_with(',') && parts[1].contains('-') {
        // RFC 850: "Monday, 23-Nov-26 14:00:10 GMT"
        let wk = &parts[0][..parts[0].len() - 1];
        if !is_valid_weekday(wk) {
            return None;
        }
        let dmy: Vec<&str> = parts[1].split('-').collect();
        if dmy.len() != 3 {
            return None;
        }
        let d: u32 = dmy[0].parse().ok()?;
        let m = parse_month_abbrev(dmy[1])?;
        let yy: i64 = dmy[2].parse().ok()?;
        let y = if dmy[2].len() == 2 {
            if yy <= 68 {
                2000 + yy
            } else {
                1900 + yy
            }
        } else if dmy[2].len() == 4 {
            yy
        } else {
            return None;
        };
        let (hh, mm, ss) = parse_hms(parts[2])?;
        let off = parse_tz_token(parts[3])?;
        (y, m, d, hh, mm, ss, off)
    } else if parts.len() == 5 && !parts[0].ends_with(',') {
        // ANSI C asctime: "Mon Nov 23 14:00:10 2026"
        if !is_valid_weekday(parts[0]) || parts[4].len() != 4 {
            return None;
        }
        let m = parse_month_abbrev(parts[1])?;
        let d: u32 = parts[2].parse().ok()?;
        let (hh, mm, ss) = parse_hms(parts[3])?;
        let y: i64 = parts[4].parse().ok()?;
        (y, m, d, hh, mm, ss, 0_i64)
    } else {
        return None;
    };

    if day < 1 || day > days_in_month(year, month) {
        return None;
    }
    let days = days_from_civil(year, month, day);
    let utc_secs = days * 86_400
        + (hour as i64) * 3600
        + (minute as i64) * 60
        + (second.min(59) as i64)
        - offset_secs;
    Some(utc_secs * 1000)
}

/// Parses ISO-8601 / RFC 3339 timestamps (supporting `Z`, fractional seconds, and `+/-HH:MM` offsets) to UTC epoch ms.
fn parse_rfc3339_ms(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if s.len() < 19 || !s.is_ascii() {
        return None;
    }
    let b = s.as_bytes();
    if b[4] != b'-' || b[7] != b'-' || !matches!(b[10], b'T' | b't' | b' ') {
        return None;
    }
    let year: i64 = s[0..4].parse().ok()?;
    let month: u32 = s[5..7].parse().ok()?;
    let day: u32 = s[8..10].parse().ok()?;
    if !(1..=12).contains(&month) || day < 1 || day > days_in_month(year, month) {
        return None;
    }
    let (hour, minute, second) = parse_hms(&s[11..19])?;

    let mut rest = &s[19..];
    let mut frac_ms = 0_i64;
    if let Some(after_dot) = rest.strip_prefix('.') {
        let digits_len = after_dot.bytes().take_while(|c| c.is_ascii_digit()).count();
        if digits_len == 0 {
            return None;
        }
        let mut scale = 100_i64;
        for &d_byte in after_dot.as_bytes().iter().take(digits_len.min(3)) {
            frac_ms += ((d_byte - b'0') as i64) * scale;
            scale /= 10;
        }
        rest = &after_dot[digits_len..];
    }

    let offset_secs = if rest.is_empty() {
        0_i64
    } else {
        parse_tz_token(rest)?
    };

    let days = days_from_civil(year, month, day);
    let utc_secs = days * 86_400
        + (hour as i64) * 3600
        + (minute as i64) * 60
        + (second.min(59) as i64)
        - offset_secs;
    Some(utc_secs * 1000 + frac_ms)
}

fn parse_retry_after_ms(raw: Option<&str>, now_ms: i64) -> Option<i64> {
    let s = raw?.trim();
    if s.is_empty() {
        return None;
    }
    if let Ok(num) = s.parse::<f64>() {
        if num.is_finite() {
            let ms = (num * 1000.0).round() as i64;
            return Some(ms.max(0));
        }
    }
    let target_ms = parse_http_date_ms(s)?;
    Some((target_ms - now_ms).max(0))
}

fn parse_reset(raw: Option<&str>, format: &str, now_ms: i64) -> (Option<i64>, Option<String>) {
    let s = match raw {
        Some(v) if !v.trim().is_empty() => v.trim(),
        _ => return (None, None),
    };
    if format.is_empty() || format == "none" {
        return (None, None);
    }

    match format {
        "epoch_milliseconds" => {
            let ms = match parse_int_safe(Some(s)) {
                Some(v) => v,
                None => return (None, None),
            };
            (Some((ms - now_ms).max(0)), Some(format_iso8601_utc(ms)))
        }
        "epoch_seconds" => {
            let sec = match parse_int_safe(Some(s)) {
                Some(v) => v,
                None => return (None, None),
            };
            let target_ms = sec * 1000;
            (
                Some((target_ms - now_ms).max(0)),
                Some(format_iso8601_utc(target_ms)),
            )
        }
        "delta_seconds" => {
            let sec = match parse_int_safe(Some(s)) {
                Some(v) => v,
                None => return (None, None),
            };
            let ms = (sec * 1000).max(0);
            (Some(ms), Some(format_iso8601_utc(now_ms + ms)))
        }
        "rfc3339" => {
            let target_ms = match parse_rfc3339_ms(s) {
                Some(v) => v,
                None => return (None, None),
            };
            (
                Some((target_ms - now_ms).max(0)),
                Some(format_iso8601_utc(target_ms)),
            )
        }
        "duration_string" => {
            let ms = match parse_duration_ms(s) {
                Some(v) => v,
                None => return (None, None),
            };
            (Some(ms), Some(format_iso8601_utc(now_ms + ms)))
        }
        _ => (None, None),
    }
}

fn is_ascii_word_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

fn extract_ietf_param<'a>(raw: &'a str, key: &str) -> Option<&'a str> {
    let bytes = raw.as_bytes();
    let kbytes = key.as_bytes();
    let klen = kbytes.len();
    if klen == 0 || bytes.len() < klen + 2 {
        return None;
    }

    let mut pos = 0;
    while pos + klen + 1 < bytes.len() {
        let at_boundary = pos == 0 || !is_ascii_word_byte(bytes[pos - 1]);
        if at_boundary && &bytes[pos..pos + klen] == kbytes && bytes[pos + klen] == b'=' {
            let val_start = pos + klen + 1;
            let mut val_end = val_start;
            while val_end < bytes.len() && bytes[val_end].is_ascii_digit() {
                val_end += 1;
            }
            if val_end > val_start {
                return Some(&raw[val_start..val_end]);
            }
        }
        pos += 1;
    }
    None
}

fn detect_provider_norm(norm: &HashMap<String, String>) -> Option<&'static str> {
    // PROVIDERS is sorted by id in registry_data.rs.
    for spec in PROVIDERS {
        for &hint in spec.detect_headers {
            if norm.contains_key(&hint.to_ascii_lowercase()) {
                return Some(spec.id);
            }
        }
    }
    None
}

pub fn detect_provider(headers: &HashMap<String, String>) -> Option<&'static str> {
    let norm = normalize_headers(headers);
    detect_provider_norm(&norm)
}

fn parse_http_status_line(trimmed: &str) -> Option<u16> {
    if !trimmed.is_ascii() || trimmed.len() < 9 || !trimmed[..5].eq_ignore_ascii_case("HTTP/") {
        return None;
    }
    let b = trimmed.as_bytes();
    if !b[5].is_ascii_digit() {
        return None;
    }
    let mut pos = 6;
    if b.get(6) == Some(&b'.') {
        if !b.get(7).copied().unwrap_or(0).is_ascii_digit() {
            return None;
        }
        pos = 8;
    }
    if pos >= b.len() || !b[pos].is_ascii_whitespace() {
        return None;
    }
    while pos < b.len() && b[pos].is_ascii_whitespace() {
        pos += 1;
    }
    if pos + 3 > b.len()
        || !b[pos].is_ascii_digit()
        || !b[pos + 1].is_ascii_digit()
        || !b[pos + 2].is_ascii_digit()
    {
        return None;
    }
    if pos + 3 < b.len() && is_ascii_word_byte(b[pos + 3]) {
        return None;
    }
    trimmed[pos..pos + 3].parse::<u16>().ok()
}

pub fn parse_http_headers_text(raw: &str) -> (u16, HashMap<String, String>) {
    let mut status: u16 = 200;
    let mut headers: HashMap<String, String> = HashMap::new();

    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            if !headers.is_empty() {
                break;
            }
            continue;
        }
        if let Some(code) = parse_http_status_line(trimmed) {
            status = code;
            continue;
        }
        if let Some(idx) = trimmed.find(':') {
            if idx > 0 {
                let k = trimmed[..idx].trim().to_ascii_lowercase();
                let v = trimmed[idx + 1..].trim().to_string();
                headers.insert(k, v);
            }
        }
    }

    (status, headers)
}

fn default_random_f64() -> f64 {
    static COUNTER: AtomicU64 = AtomicU64::new(0x9e37_79b9_7f4a_7c15);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(0);
    let mut z = COUNTER.fetch_add(0x9e37_79b9_7f4a_7c15, Ordering::Relaxed) ^ nanos;
    z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    z ^= z >> 31;
    ((z >> 11) as f64) * (1.0 / ((1_u64 << 53) as f64))
}

pub fn compute_backoff_ms(
    attempt: u32,
    base_ms: i64,
    max_ms: i64,
    jitter: &str,
    rng: Option<fn() -> f64>,
) -> i64 {
    let base = if base_ms <= 0 { 1000.0 } else { base_ms as f64 };
    let max_v = if max_ms <= 0 { 60_000.0 } else { max_ms as f64 };
    let cap = max_v.min(base * 2.0_f64.powi(attempt.min(62) as i32));
    let r = rng.unwrap_or(default_random_f64);

    match jitter {
        "none" => cap.round() as i64,
        "equal" => (cap / 2.0 + r() * (cap / 2.0)).round() as i64,
        _ => (r() * cap).round() as i64,
    }
}

fn lookup_header<'a>(norm: &'a HashMap<String, String>, header_name: &str) -> Option<&'a str> {
    if header_name.is_empty() {
        return None;
    }
    norm.get(&header_name.to_ascii_lowercase()).map(|s| s.as_str())
}

pub fn parse_rate_limit(
    provider: Option<&str>,
    headers: &HashMap<String, String>,
    status: u16,
    now_ms: i64,
) -> RateLimitResult {
    let norm = normalize_headers(headers);
    let pid: Option<String> = match provider {
        Some(p) if !p.is_empty() => Some(p.to_ascii_lowercase()),
        _ => detect_provider_norm(&norm).map(|s| s.to_string()),
    };

    let spec = pid.as_deref().and_then(get_provider);
    let Some(spec) = spec else {
        let retry_ms = parse_retry_after_ms(norm.get("retry-after").map(|s| s.as_str()), now_ms);
        let is_limited = status == 429;
        return RateLimitResult {
            provider: pid,
            is_limited,
            limit: None,
            remaining: None,
            reset_after_ms: None,
            reset_at: None,
            retry_after_ms: if is_limited {
                Some(retry_ms.unwrap_or(5000))
            } else {
                None
            },
            strategy: "exponential_backoff_jitter".to_string(),
            buckets: HashMap::new(),
        };
    };

    let mut buckets: HashMap<String, RateLimitBucketState> = HashMap::new();
    let mut primary_limit: Option<i64> = None;
    let mut primary_remaining: Option<i64> = None;
    let mut primary_reset_ms: Option<i64> = None;
    let mut primary_reset_at: Option<String> = None;

    for b in spec.buckets {
        let mut state = RateLimitBucketState {
            name: b.name.to_string(),
            unit: b.unit.to_string(),
            limit: None,
            remaining: None,
            used: None,
            reset_after_ms: None,
            reset_at: None,
        };

        match b.format {
            "triplet" => {
                state.limit = parse_int_safe(lookup_header(&norm, b.limit_header));
                state.remaining = parse_int_safe(lookup_header(&norm, b.remaining_header));
                if let (Some(lim), Some(rem)) = (state.limit, state.remaining) {
                    state.used = Some((lim - rem).max(0));
                }
                let reset_fmt = if b.reset_format.is_empty() {
                    "none"
                } else {
                    b.reset_format
                };
                let (reset_ms, reset_at) =
                    parse_reset(lookup_header(&norm, b.reset_header), reset_fmt, now_ms);
                state.reset_after_ms = reset_ms;
                state.reset_at = reset_at;
            }
            "ratio" => {
                if let Some(raw_ratio) = lookup_header(&norm, b.ratio_header) {
                    if let Some((u_s, l_s)) = raw_ratio.split_once('/') {
                        if let (Some(used), Some(limit)) =
                            (parse_int_safe(Some(u_s)), parse_int_safe(Some(l_s)))
                        {
                            state.used = Some(used);
                            state.limit = Some(limit);
                            state.remaining = Some((limit - used).max(0));
                        }
                    }
                }
            }
            "ietf_structured" => {
                let rl_raw = lookup_header(&norm, b.structured_header).unwrap_or("");
                let pol_raw = lookup_header(&norm, b.policy_header).unwrap_or("");
                state.remaining = parse_int_safe(extract_ietf_param(rl_raw, "r"));
                state.limit = parse_int_safe(extract_ietf_param(pol_raw, "q"));
                if let (Some(lim), Some(rem)) = (state.limit, state.remaining) {
                    state.used = Some((lim - rem).max(0));
                }
                if let Some(t_val) = extract_ietf_param(rl_raw, "t") {
                    let (reset_ms, reset_at) = parse_reset(Some(t_val), "delta_seconds", now_ms);
                    state.reset_after_ms = reset_ms;
                    state.reset_at = reset_at;
                }
            }
            _ => {}
        }

        if state.limit.is_some() || state.remaining.is_some() || state.reset_after_ms.is_some() {
            if primary_limit.is_none() && state.limit.is_some() {
                primary_limit = state.limit;
            }
            if primary_remaining.is_none() && state.remaining.is_some() {
                primary_remaining = state.remaining;
            }
            if primary_reset_ms.is_none() && state.reset_after_ms.is_some() {
                primary_reset_ms = state.reset_after_ms;
                primary_reset_at = state.reset_at.clone();
            }
            buckets.insert(b.name.to_string(), state);
        }
    }

    let retry_cfg = &spec.retry;
    let retry_header = if retry_cfg.retry_after_header.is_empty() {
        "retry-after".to_string()
    } else {
        retry_cfg.retry_after_header.to_ascii_lowercase()
    };
    let mut retry_after_ms = parse_retry_after_ms(norm.get(&retry_header).map(|s| s.as_str()), now_ms);

    let mut is_limited = retry_cfg.status_codes.contains(&status);
    if pid.as_deref() == Some("github") && status == 403 {
        is_limited = primary_remaining == Some(0) || retry_after_ms.is_some();
    }

    if is_limited && retry_after_ms.is_none() {
        retry_after_ms = if retry_cfg.strategy == "wait_until_reset" && primary_reset_ms.is_some() {
            primary_reset_ms
        } else {
            Some(retry_cfg.default_backoff_ms)
        };
    }

    RateLimitResult {
        provider: pid,
        is_limited,
        limit: primary_limit,
        remaining: primary_remaining,
        reset_after_ms: primary_reset_ms,
        reset_at: primary_reset_at,
        retry_after_ms: if is_limited { retry_after_ms } else { None },
        strategy: retry_cfg.strategy.to_string(),
        buckets,
    }
}

fn system_clock_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub struct RateLimitTracker {
    clock_ms: Box<dyn Fn() -> i64>,
    state: HashMap<String, (i64, RateLimitResult)>,
}

impl Default for RateLimitTracker {
    fn default() -> Self {
        Self::new()
    }
}

impl RateLimitTracker {
    pub fn new() -> Self {
        Self {
            clock_ms: Box::new(system_clock_ms),
            state: HashMap::new(),
        }
    }

    pub fn with_clock<F: Fn() -> i64 + 'static>(clock_ms: F) -> Self {
        Self {
            clock_ms: Box::new(clock_ms),
            state: HashMap::new(),
        }
    }

    pub fn update(
        &mut self,
        provider: Option<&str>,
        headers: &HashMap<String, String>,
        status: u16,
        key: Option<&str>,
    ) -> RateLimitResult {
        let now = (self.clock_ms)();
        let result = parse_rate_limit(provider, headers, status, now);
        let slot = match key {
            Some(k) if !k.is_empty() => k.to_string(),
            _ => result
                .provider
                .clone()
                .unwrap_or_else(|| "default".to_string()),
        };
        self.state.insert(slot, (now, result.clone()));
        result
    }

    pub fn get_delay_ms(&self, key: &str, min_remaining: i64) -> i64 {
        let Some((recorded_ms, result)) = self.state.get(key) else {
            return 0;
        };
        let elapsed = ((self.clock_ms)() - *recorded_ms).max(0);
        if result.is_limited {
            if let Some(retry_ms) = result.retry_after_ms {
                return (retry_ms - elapsed).max(0);
            }
        }
        if let (Some(rem), Some(reset_ms)) = (result.remaining, result.reset_after_ms) {
            if rem < min_remaining {
                return (reset_ms - elapsed).max(0);
            }
        }
        0
    }

    pub fn clear(&mut self, key: Option<&str>) {
        match key {
            None => self.state.clear(),
            Some(k) => {
                self.state.remove(k);
            }
        }
    }

    pub fn snapshot(&self) -> HashMap<String, RateLimitResult> {
        self.state
            .iter()
            .map(|(k, (_, v))| (k.clone(), v.clone()))
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;
    use std::rc::Rc;

    #[test]
    fn validates_all_30_provider_examples() {
        assert_eq!(VERSION, "3.0.0");
        assert!(list_providers().len() >= 30);
        let now_ms = 1_795_443_500_000_i64;

        for spec in PROVIDERS {
            assert!(get_provider(spec.id).is_some());
            for ex in spec.examples {
                let mut hdrs = HashMap::with_capacity(ex.headers.len());
                for &(k, v) in ex.headers {
                    hdrs.insert(k.to_string(), v.to_string());
                }
                let res = parse_rate_limit(Some(spec.id), &hdrs, ex.status, now_ms);
                assert_eq!(
                    res.is_limited, ex.expected_is_limited,
                    "{} ({}): is_limited mismatch",
                    spec.id, ex.description
                );
                assert_eq!(
                    res.limit, ex.expected_limit,
                    "{} ({}): limit mismatch",
                    spec.id, ex.description
                );
                assert_eq!(
                    res.remaining, ex.expected_remaining,
                    "{} ({}): remaining mismatch",
                    spec.id, ex.description
                );
                assert_eq!(
                    res.retry_after_ms, ex.expected_retry_after_ms,
                    "{} ({}): retry_after_ms mismatch",
                    spec.id, ex.description
                );
            }
        }
    }

    #[test]
    fn parses_rfc9110_http_date_retry_after() {
        let now_ms = parse_rfc3339_ms("2026-11-23T14:00:00Z").unwrap();
        assert_eq!(now_ms, 1_795_442_400_000);
        assert_eq!(
            parse_http_date_ms("Mon, 23 Nov 2026 14:00:10 GMT"),
            Some(1_795_442_410_000)
        );

        for date_hdr in [
            "Mon, 23 Nov 2026 14:00:10 GMT",
            "Monday, 23-Nov-26 14:00:10 GMT",
            "Mon Nov 23 14:00:10 2026",
        ] {
            let mut hdrs = HashMap::new();
            hdrs.insert("Retry-After".to_string(), date_hdr.to_string());
            let res = parse_rate_limit(Some("slack"), &hdrs, 429, now_ms);
            assert!(res.is_limited);
            assert_eq!(res.retry_after_ms, Some(10_000));
        }
    }

    #[test]
    fn parses_rfc3339_offsets_durations_and_ietf_word_boundaries() {
        let now_ms = 1_795_442_400_000_i64; // 2026-11-23T14:00:00Z

        // 2m59.56s -> 120_000 + 59_560 = 179_560 ms
        assert_eq!(parse_duration_ms("2m59.56s"), Some(179_560));

        let mut openai_hdrs = HashMap::new();
        openai_hdrs.insert("x-ratelimit-limit-requests".to_string(), "500".to_string());
        openai_hdrs.insert(
            "x-ratelimit-remaining-requests".to_string(),
            "499".to_string(),
        );
        openai_hdrs.insert(
            "x-ratelimit-reset-requests".to_string(),
            "2m59.56s".to_string(),
        );
        let openai_res = parse_rate_limit(Some("openai"), &openai_hdrs, 200, now_ms);
        assert_eq!(openai_res.reset_after_ms, Some(179_560));
        assert_eq!(
            openai_res.reset_at.as_deref(),
            Some("2026-11-23T14:02:59.560Z")
        );

        // RFC 3339 with +02:00 and -05:00 offsets
        let mut anth_hdrs = HashMap::new();
        anth_hdrs.insert(
            "anthropic-ratelimit-requests-limit".to_string(),
            "1000".to_string(),
        );
        anth_hdrs.insert(
            "anthropic-ratelimit-requests-remaining".to_string(),
            "990".to_string(),
        );
        anth_hdrs.insert(
            "anthropic-ratelimit-requests-reset".to_string(),
            "2026-11-23T16:00:25+02:00".to_string(),
        );
        let anth_res = parse_rate_limit(Some("anthropic"), &anth_hdrs, 200, now_ms);
        assert_eq!(anth_res.reset_after_ms, Some(25_000));
        assert_eq!(anth_res.reset_at.as_deref(), Some("2026-11-23T14:00:25Z"));
        assert_eq!(
            parse_rfc3339_ms("2026-11-23T09:00:00.25-05:00"),
            Some(1_795_442_400_250)
        );

        // IETF structured headers with word-boundary trap (`other=99` ends in `r=99`)
        let mut ietf_hdrs = HashMap::new();
        ietf_hdrs.insert(
            "RateLimit-Policy".to_string(),
            "\"default\";other=99;q=100;w=60".to_string(),
        );
        ietf_hdrs.insert(
            "RateLimit".to_string(),
            "\"default\";other=99;r=42;t=18".to_string(),
        );
        let ietf_res = parse_rate_limit(Some("ietf-ratelimit"), &ietf_hdrs, 200, now_ms);
        assert_eq!(ietf_res.limit, Some(100));
        assert_eq!(ietf_res.remaining, Some(42));
        assert_eq!(ietf_res.reset_after_ms, Some(18_000));
    }

    #[test]
    fn tracker_and_backoff_work_proactively() {
        let now = Rc::new(Cell::new(1_795_443_500_000_i64));
        let now_clone = Rc::clone(&now);
        let mut tracker = RateLimitTracker::with_clock(move || now_clone.get());

        let mut hdrs = HashMap::new();
        hdrs.insert("x-ratelimit-limit".to_string(), "5000".to_string());
        hdrs.insert("x-ratelimit-remaining".to_string(), "0".to_string());
        hdrs.insert("x-ratelimit-reset".to_string(), "1795443520".to_string());

        tracker.update(Some("github"), &hdrs, 200, None);
        assert_eq!(tracker.get_delay_ms("github", 1), 20_000);

        now.set(now.get() + 5_000);
        assert_eq!(tracker.get_delay_ms("github", 1), 15_000);
        assert_eq!(tracker.snapshot().len(), 1);

        tracker.clear(Some("github"));
        assert_eq!(tracker.get_delay_ms("github", 1), 0);

        assert_eq!(compute_backoff_ms(2, 1000, 10_000, "none", None), 4000);
        assert_eq!(
            compute_backoff_ms(2, 1000, 10_000, "equal", Some(|| 0.5)),
            3000
        );
        assert_eq!(
            compute_backoff_ms(2, 1000, 10_000, "full", Some(|| 0.25)),
            1000
        );
    }

    #[test]
    fn parses_raw_curl_headers_and_autodetects_provider() {
        let raw =
            "HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n{}";
        let (status, headers) = parse_http_headers_text(raw);
        assert_eq!(status, 429);
        assert_eq!(detect_provider(&headers), Some("anthropic"));

        let res = parse_rate_limit(None, &headers, status, 1_795_443_500_000);
        assert!(res.is_limited);
        assert_eq!(res.retry_after_ms, Some(12_000));
    }
}
