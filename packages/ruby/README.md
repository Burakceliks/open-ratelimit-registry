# Open RateLimit Registry (Ruby SDK)

Zero-dependency Ruby 3.0+ parser and proactive `RateLimitTracker` for 30+ HTTP API rate-limit header specifications.

## Installation

```bash
gem install open_ratelimit_registry
```

Or in your `Gemfile`:

```ruby
gem "open_ratelimit_registry", "~> 3.0"
```

## Usage

```ruby
require "open_ratelimit_registry"

# Parse rate-limit headers for a known or auto-detected provider
result = OpenRateLimitRegistry.parse_rate_limit(
  nil, # auto-detects "anthropic", "github", "openai", etc.
  {
    "anthropic-ratelimit-requests-limit" => "1000",
    "anthropic-ratelimit-requests-remaining" => "0",
    "retry-after" => "12"
  },
  status: 429
)

if result.is_limited
  # Sleep (result.retry_after_ms / 1000.0) seconds before retrying
end

# Proactive rate-limit tracking across requests
tracker = OpenRateLimitRegistry::RateLimitTracker.new
tracker.update("github", response_headers, status: status_code)
delay_ms = tracker.get_delay_ms("github", min_remaining: 1)

# Parse raw `curl -si` HTTP response header text
status, headers = OpenRateLimitRegistry.parse_http_headers_text(raw_http_text)
```

## Running Tests

```bash
ruby test/run_tests.rb --test
```

Full documentation and provider catalog: https://github.com/Burakceliks/open-ratelimit-registry
