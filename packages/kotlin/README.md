# Open RateLimit Registry — Kotlin SDK

Zero-dependency Kotlin JVM parser, provider auto-detector, and proactive `RateLimitTracker` for 30+ HTTP API rate-limit header specifications.

## Quick Start

```kotlin
import dev.ratelimit.registry.RateLimitRegistry
import dev.ratelimit.registry.RateLimitTracker

val result = RateLimitRegistry.parseRateLimit(
    provider = "anthropic",
    headers = mapOf(
        "retry-after" to "12",
        "anthropic-ratelimit-requests-limit" to "1000",
        "anthropic-ratelimit-requests-remaining" to "0",
    ),
    status = 429,
)

println(result.isLimited)    // true
println(result.retryAfterMs) // 12000

val tracker = RateLimitTracker()
tracker.update("github", responseHeaders, status = 200)
val delayMs = tracker.getDelayMs("github", minRemaining = 1)
```

## Build & Verify (Zero External Dependencies)

```bash
kotlinc src/main/kotlin/dev/ratelimit/registry/*.kt -include-runtime -d build/ratelimit-kt.jar
java -jar build/ratelimit-kt.jar --test
java -jar build/ratelimit-kt.jar --parity
```

Full documentation and provider catalog: https://github.com/Burakceliks/open-ratelimit-registry
