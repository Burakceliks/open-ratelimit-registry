# Open RateLimit Registry — Rust SDK

Zero-dependency Rust parser, proactive `RateLimitTracker`, and backoff utilities for 30+ HTTP API rate-limit header specifications.

## Installation

```toml
[dependencies]
open-ratelimit-registry = "3.0.0"
```

## Usage

```rust
use std::collections::HashMap;
use open_ratelimit_registry::{parse_rate_limit, RateLimitTracker};

fn main() {
    let mut headers = HashMap::new();
    headers.insert("anthropic-ratelimit-requests-limit".into(), "1000".into());
    headers.insert("anthropic-ratelimit-requests-remaining".into(), "0".into());
    headers.insert("retry-after".into(), "12".into());

    let res = parse_rate_limit(None, &headers, 429, 1_795_443_500_000);
    println!("{:?} limited={} retry={:?}", res.provider, res.is_limited, res.retry_after_ms);

    let mut tracker = RateLimitTracker::new();
    tracker.update(Some("anthropic"), &headers, 429, None);
    println!("Delay (ms): {}", tracker.get_delay_ms("anthropic", 1));
}
```

Full documentation and provider catalog: https://github.com/Burakceliks/open-ratelimit-registry
