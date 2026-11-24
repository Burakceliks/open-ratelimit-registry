package dev.ratelimit.registry;

public record BucketState(
    String name,
    String unit,
    Long limit,
    Long remaining,
    Long used,
    Long resetAfterMs,
    String resetAt
) {}
