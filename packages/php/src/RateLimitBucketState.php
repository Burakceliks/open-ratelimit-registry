<?php

declare(strict_types=1);

namespace OpenRateLimitRegistry;

final class RateLimitBucketState implements \JsonSerializable
{
    public function __construct(
        public string $name,
        public string $unit,
        public ?int $limit = null,
        public ?int $remaining = null,
        public ?int $used = null,
        public ?int $resetAfterMs = null,
        public ?string $resetAt = null,
    ) {
    }

    /**
     * @return array<string, string|int|null>
     */
    public function toArray(): array
    {
        return [
            'name' => $this->name,
            'unit' => $this->unit,
            'limit' => $this->limit,
            'remaining' => $this->remaining,
            'used' => $this->used,
            'resetAfterMs' => $this->resetAfterMs,
            'resetAt' => $this->resetAt,
        ];
    }

    /**
     * @return array<string, string|int|null>
     */
    public function jsonSerialize(): array
    {
        return $this->toArray();
    }
}
