# Open RateLimit Registry (.NET SDK)

Zero-dependency C# / .NET 8+ rate-limit header parser, provider auto-detector, and proactive `RateLimitTracker` covering 30+ HTTP APIs.

## Quick Start

```csharp
using OpenRateLimitRegistry;

var headers = new Dictionary<string, string>
{
    ["anthropic-ratelimit-requests-limit"] = "1000",
    ["anthropic-ratelimit-requests-remaining"] = "0",
    ["retry-after"] = "12"
};

// Auto-detect provider (`provider: null`) or specify an explicit ID (`"anthropic"`)
RateLimitResult result = RateLimitParser.ParseRateLimit(null, headers, status: 429);
// result.Provider == "anthropic", result.IsLimited == true, result.RetryAfterMs == 12000

// Proactive tracking before quota hits 0
var tracker = new RateLimitTracker();
tracker.Update("github", responseHeaders, status: 200);
long waitMs = tracker.GetDelayMs("github", minRemaining: 1);
```

## CLI & Verification

```bash
dotnet run --project OpenRateLimitRegistry.Cli -- --test
dotnet run --project OpenRateLimitRegistry.Cli -- --parity 1795443500000
```

Full documentation and provider catalog: https://github.com/Burakceliks/open-ratelimit-registry
