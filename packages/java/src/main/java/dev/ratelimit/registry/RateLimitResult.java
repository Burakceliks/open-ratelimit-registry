package dev.ratelimit.registry;

import java.util.Collections;
import java.util.Map;

public record RateLimitResult(
    String provider,
    boolean isLimited,
    Long limit,
    Long remaining,
    Long resetAfterMs,
    String resetAt,
    Long retryAfterMs,
    String strategy,
    Map<String, BucketState> buckets
) {
    public RateLimitResult {
        buckets = buckets == null ? Map.of() : Collections.unmodifiableMap(buckets);
    }
}
