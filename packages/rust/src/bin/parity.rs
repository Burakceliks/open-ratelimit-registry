use std::collections::HashMap;
use std::env;

use open_ratelimit_registry::parse_rate_limit;
use open_ratelimit_registry::registry_data::PROVIDERS;

fn opt_i64(val: Option<i64>) -> String {
    match val {
        Some(v) => v.to_string(),
        None => "null".to_string(),
    }
}

fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn main() {
    let now_ms: i64 = env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(1795443500000);

    let mut parts = Vec::with_capacity(PROVIDERS.len());
    for spec in PROVIDERS {
        let mut ex_parts = Vec::with_capacity(spec.examples.len());
        for ex in spec.examples {
            let mut headers = HashMap::with_capacity(ex.headers.len());
            for (k, v) in ex.headers {
                headers.insert((*k).to_string(), (*v).to_string());
            }
            let res = parse_rate_limit(Some(spec.id), &headers, ex.status, now_ms);
            ex_parts.push(format!(
                "{{\"isLimited\":{},\"limit\":{},\"remaining\":{},\"retryAfterMs\":{},\"resetAfterMs\":{}}}",
                if res.is_limited { "true" } else { "false" },
                opt_i64(res.limit),
                opt_i64(res.remaining),
                opt_i64(res.retry_after_ms),
                opt_i64(res.reset_after_ms)
            ));
        }
        parts.push(format!("{}:[{}]", json_escape(spec.id), ex_parts.join(",")));
    }
    println!("{{{}}}", parts.join(","));
}
