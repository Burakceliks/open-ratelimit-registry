# Open RateLimit Registry (Java SDK)

Zero-dependency Java 17+ rate-limit header parser, provider auto-detector, and proactive `RateLimitTracker` covering 30+ HTTP APIs.

## Quick Start

```java
import dev.ratelimit.registry.RateLimitRegistry;
import dev.ratelimit.registry.RateLimitResult;
import dev.ratelimit.registry.RateLimitTracker;
import java.util.Map;

Map<String, String> headers = Map.of(
    "anthropic-ratelimit-requests-limit", "1000",
    "anthropic-ratelimit-requests-remaining", "0",
    "retry-after", "12"
);

// Auto-detect provider (null) or specify an explicit ID ("anthropic")
RateLimitResult result = RateLimitRegistry.parseRateLimit(null, headers, 429);
// result.provider().equals("anthropic"), result.isLimited() == true, result.retryAfterMs() == 12000L

// Proactive quota tracking
RateLimitTracker tracker = new RateLimitTracker();
tracker.update("github", responseHeaders, 200);
long waitMs = tracker.getDelayMs("github", 1L);
```

## Compile & Test (Zero External Dependencies)

```bash
javac --release 17 -d build \
  src/main/java/dev/ratelimit/registry/*.java \
  src/test/java/dev/ratelimit/registry/ParityAndTestRunner.java

java -cp build dev.ratelimit.registry.ParityAndTestRunner --test
java -cp build dev.ratelimit.registry.ParityAndTestRunner --parity 1795443500000
```

Full documentation and provider catalog: https://github.com/Burakceliks/open-ratelimit-registry
