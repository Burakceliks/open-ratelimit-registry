<?php

declare(strict_types=1);

namespace OpenRateLimitRegistry;

final class RateLimitTracker
{
    /** @var \Closure(): int */
    private \Closure $clockMs;

    /** @var array<string, array{recordedMs: int, result: RateLimitResult}> */
    private array $state = [];

    public function __construct(?callable $clockMs = null)
    {
        $this->clockMs = $clockMs !== null
            ? \Closure::fromCallable($clockMs)
            : static fn (): int => (int) round(microtime(true) * 1000.0);
    }

    /**
     * @param array<string, mixed> $headers
     */
    public function update(
        ?string $provider,
        array $headers,
        int $status = 200,
        ?string $key = null,
    ): RateLimitResult {
        $now = (int) ($this->clockMs)();
        $result = RateLimitRegistry::parseRateLimit($provider, $headers, $status, $now);
        $slot = ($key !== null && $key !== '')
            ? $key
            : (($result->provider !== null && $result->provider !== '') ? $result->provider : 'default');
        $this->state[$slot] = ['recordedMs' => $now, 'result' => $result];
        return $result;
    }

    public function getDelayMs(string $key, int $minRemaining = 1): int
    {
        if (!isset($this->state[$key])) {
            return 0;
        }
        $entry = $this->state[$key];
        $elapsed = max(0, (int) ($this->clockMs)() - $entry['recordedMs']);
        $result = $entry['result'];
        if ($result->isLimited && $result->retryAfterMs !== null) {
            return max(0, $result->retryAfterMs - $elapsed);
        }
        if ($result->remaining !== null && $result->remaining < $minRemaining && $result->resetAfterMs !== null) {
            return max(0, $result->resetAfterMs - $elapsed);
        }
        return 0;
    }

    public function clear(?string $key = null): void
    {
        if ($key === null) {
            $this->state = [];
        } else {
            unset($this->state[$key]);
        }
    }

    /**
     * @return array<string, array<string, mixed>>
     */
    public function snapshot(): array
    {
        $out = [];
        foreach ($this->state as $key => $entry) {
            $out[$key] = $entry['result']->toArray();
        }
        return $out;
    }
}
