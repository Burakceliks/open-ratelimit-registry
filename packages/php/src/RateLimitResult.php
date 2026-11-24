<?php

declare(strict_types=1);

namespace OpenRateLimitRegistry;

final class RateLimitResult implements \JsonSerializable
{
    /**
     * @param array<string, RateLimitBucketState> $buckets
     */
    public function __construct(
        public ?string $provider,
        public bool $isLimited,
        public ?int $limit = null,
        public ?int $remaining = null,
        public ?int $resetAfterMs = null,
        public ?string $resetAt = null,
        public ?int $retryAfterMs = null,
        public string $strategy = 'exponential_backoff_jitter',
        public array $buckets = [],
    ) {
    }

    /**
     * @return array<string, mixed>
     */
    public function toArray(): array
    {
        $bucketsOut = [];
        foreach ($this->buckets as $key => $bucket) {
            $bucketsOut[$key] = $bucket->toArray();
        }

        return [
            'provider' => $this->provider,
            'isLimited' => $this->isLimited,
            'limit' => $this->limit,
            'remaining' => $this->remaining,
            'resetAfterMs' => $this->resetAfterMs,
            'resetAt' => $this->resetAt,
            'retryAfterMs' => $this->retryAfterMs,
            'strategy' => $this->strategy,
            'buckets' => $bucketsOut,
        ];
    }

    /**
     * @return array<string, mixed>
     */
    public function jsonSerialize(): array
    {
        return $this->toArray();
    }
}
