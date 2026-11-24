# Open RateLimit Registry — Go SDK

Zero-dependency Go parser, proactive `RateLimitTracker`, and backoff utilities for 30+ HTTP API rate-limit header specifications.

## Installation

```bash
go get github.com/Burakceliks/open-ratelimit-registry/packages/go
```

## Usage

```go
package main

import (
	"fmt"
	"time"

	ratelimit "github.com/Burakceliks/open-ratelimit-registry/packages/go"
)

func main() {
	headers := map[string]string{
		"anthropic-ratelimit-requests-limit":     "1000",
		"anthropic-ratelimit-requests-remaining": "0",
		"retry-after":                            "12",
	}
	res := ratelimit.ParseRateLimit("", headers, 429, time.Now().UTC().UnixMilli())
	fmt.Println(res.Provider, res.IsLimited, *res.RetryAfterMs)

	tracker := ratelimit.NewRateLimitTracker(nil)
	tracker.Update("github", map[string]string{
		"x-ratelimit-limit":     "5000",
		"x-ratelimit-remaining": "0",
		"x-ratelimit-reset":     "1795443600",
	}, 200, "")
	fmt.Println("Proactive delay (ms):", tracker.GetDelayMs("github", 1))
}
```

Full documentation and provider catalog: https://github.com/Burakceliks/open-ratelimit-registry
