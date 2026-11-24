<?php

declare(strict_types=1);

namespace OpenRateLimitRegistry;

final class RateLimitRegistry
{
    public const VERSION = '3.0.0';

    /** @var array<string, array<string, mixed>>|null */
    private static ?array $registry = null;

    private function __construct()
    {
    }

    /**
     * @return list<string>
     */
    public static function listProviders(): array
    {
        $ids = array_map('strval', array_keys(self::loadRegistry()));
        sort($ids, SORT_STRING);
        return $ids;
    }

    /**
     * @return array<string, mixed>|null
     */
    public static function getProvider(string $id): ?array
    {
        $reg = self::loadRegistry();
        $key = strtolower($id);
        return $reg[$key] ?? null;
    }

    /**
     * @param array<string, mixed> $headers
     */
    public static function detectProvider(array $headers): ?string
    {
        $norm = self::normalizeHeaders($headers);
        foreach (self::loadRegistry() as $pid => $spec) {
            foreach (($spec['detect_headers'] ?? []) as $hint) {
                if (array_key_exists(strtolower((string) $hint), $norm)) {
                    return (string) $pid;
                }
            }
        }
        return null;
    }

    /**
     * @return array{status: int, headers: array<string, string>}
     */
    public static function parseHttpHeadersText(string $rawText): array
    {
        $status = 200;
        $headers = [];
        $lines = preg_split('/\r?\n/', $rawText) ?: [];
        foreach ($lines as $line) {
            $trimmed = trim($line);
            if ($trimmed === '') {
                if ($headers !== []) {
                    break;
                }
                continue;
            }
            if (preg_match('/^HTTP\/\d(?:\.\d)?\s+(\d{3})\b/i', $trimmed, $m) === 1) {
                $status = (int) $m[1];
                continue;
            }
            $idx = strpos($trimmed, ':');
            if ($idx !== false && $idx > 0) {
                $key = strtolower(trim(substr($trimmed, 0, $idx)));
                $val = trim(substr($trimmed, $idx + 1));
                $headers[$key] = $val;
            }
        }
        return ['status' => $status, 'headers' => $headers];
    }

    public static function computeBackoffMs(
        int $attempt,
        int $baseMs = 1000,
        int $maxMs = 60000,
        string $jitter = 'full',
        ?callable $rng = null,
    ): int {
        $exp = min(62, max(0, $attempt));
        $cap = (float) min($maxMs, $baseMs * (2 ** $exp));
        if ($jitter === 'none') {
            return (int) round($cap);
        }
        $randVal = $rng !== null ? (float) $rng() : (mt_rand() / (mt_getrandmax() + 1.0));
        if ($jitter === 'equal') {
            return (int) round(($cap / 2.0) + ($randVal * ($cap / 2.0)));
        }
        return (int) round($randVal * $cap);
    }

    /**
     * @param array<string, mixed> $headers
     */
    public static function parseRateLimit(
        ?string $provider,
        array $headers,
        int $status = 200,
        ?int $nowMs = null,
    ): RateLimitResult {
        $norm = self::normalizeHeaders($headers);
        $now = $nowMs ?? (int) round(microtime(true) * 1000.0);
        $pid = ($provider !== null && $provider !== '') ? strtolower($provider) : self::detectProvider($norm);
        $reg = self::loadRegistry();
        $spec = ($pid !== null && isset($reg[$pid])) ? $reg[$pid] : null;

        if ($spec === null) {
            $retryMs = self::parseRetryAfterMs($norm['retry-after'] ?? null, $now);
            $isLimited = ($status === 429);
            return new RateLimitResult(
                provider: $pid,
                isLimited: $isLimited,
                limit: null,
                remaining: null,
                resetAfterMs: null,
                resetAt: null,
                retryAfterMs: $isLimited ? ($retryMs !== null ? $retryMs : 5000) : null,
                strategy: 'exponential_backoff_jitter',
                buckets: [],
            );
        }

        $buckets = [];
        $primaryLimit = null;
        $primaryRemaining = null;
        $primaryResetMs = null;
        $primaryResetAt = null;

        foreach (($spec['buckets'] ?? []) as $b) {
            $bName = (string) $b['name'];
            $bUnit = (string) $b['unit'];
            $fmt = (string) $b['format'];
            $state = new RateLimitBucketState(name: $bName, unit: $bUnit);

            if ($fmt === 'triplet') {
                $limitHeader = strtolower((string) ($b['limit_header'] ?? ''));
                $remHeader = strtolower((string) ($b['remaining_header'] ?? ''));
                $resetHeader = strtolower((string) ($b['reset_header'] ?? ''));
                $resetFormat = (string) ($b['reset_format'] ?? 'none');

                $state->limit = $limitHeader !== '' ? self::parseIntSafe($norm[$limitHeader] ?? null) : null;
                $state->remaining = $remHeader !== '' ? self::parseIntSafe($norm[$remHeader] ?? null) : null;
                if ($state->limit !== null && $state->remaining !== null) {
                    $state->used = max(0, $state->limit - $state->remaining);
                }
                [$resetAfterMs, $resetAt] = self::parseReset(
                    $resetHeader !== '' ? ($norm[$resetHeader] ?? null) : null,
                    $resetFormat,
                    $now,
                );
                $state->resetAfterMs = $resetAfterMs;
                $state->resetAt = $resetAt;
            } elseif ($fmt === 'ratio') {
                $ratioHeader = strtolower((string) ($b['ratio_header'] ?? ''));
                $rawRatio = $ratioHeader !== '' ? ($norm[$ratioHeader] ?? '') : '';
                if (str_contains($rawRatio, '/')) {
                    [$usedS, $limitS] = explode('/', $rawRatio, 2);
                    $used = self::parseIntSafe($usedS);
                    $limit = self::parseIntSafe($limitS);
                    if ($used !== null && $limit !== null) {
                        $state->used = $used;
                        $state->limit = $limit;
                        $state->remaining = max(0, $limit - $used);
                    }
                }
            } elseif ($fmt === 'ietf_structured') {
                $structHeader = strtolower((string) ($b['structured_header'] ?? ''));
                $policyHeader = strtolower((string) ($b['policy_header'] ?? ''));
                $rlRaw = $structHeader !== '' ? ($norm[$structHeader] ?? '') : '';
                $polRaw = $policyHeader !== '' ? ($norm[$policyHeader] ?? '') : '';

                if (preg_match('/\br=(\d+)/', $rlRaw, $rMatch) === 1) {
                    $state->remaining = self::parseIntSafe($rMatch[1]);
                }
                if (preg_match('/\bq=(\d+)/', $polRaw, $qMatch) === 1) {
                    $state->limit = self::parseIntSafe($qMatch[1]);
                }
                if ($state->limit !== null && $state->remaining !== null) {
                    $state->used = max(0, $state->limit - $state->remaining);
                }
                if (preg_match('/\bt=(\d+)/', $rlRaw, $tMatch) === 1) {
                    [$resetAfterMs, $resetAt] = self::parseReset($tMatch[1], 'delta_seconds', $now);
                    $state->resetAfterMs = $resetAfterMs;
                    $state->resetAt = $resetAt;
                }
            }

            if ($state->limit !== null || $state->remaining !== null || $state->resetAfterMs !== null) {
                $buckets[$bName] = $state;
                if ($primaryLimit === null && $state->limit !== null) {
                    $primaryLimit = $state->limit;
                }
                if ($primaryRemaining === null && $state->remaining !== null) {
                    $primaryRemaining = $state->remaining;
                }
                if ($primaryResetMs === null && $state->resetAfterMs !== null) {
                    $primaryResetMs = $state->resetAfterMs;
                    $primaryResetAt = $state->resetAt;
                }
            }
        }

        $retryCfg = $spec['retry'];
        $retryHeader = strtolower((string) ($retryCfg['retry_after_header'] ?? 'retry-after'));
        $retryAfterMs = $retryHeader !== '' ? self::parseRetryAfterMs($norm[$retryHeader] ?? null, $now) : null;

        $statusCodes = array_map('intval', $retryCfg['status_codes'] ?? []);
        $isLimited = in_array($status, $statusCodes, true);
        if ($pid === 'github' && $status === 403) {
            $isLimited = ($primaryRemaining === 0) || ($retryAfterMs !== null);
        }

        $strategy = (string) ($retryCfg['strategy'] ?? 'exponential_backoff_jitter');
        if ($isLimited && $retryAfterMs === null) {
            if ($strategy === 'wait_until_reset' && $primaryResetMs !== null) {
                $retryAfterMs = $primaryResetMs;
            } else {
                $retryAfterMs = isset($retryCfg['default_backoff_ms']) ? (int) $retryCfg['default_backoff_ms'] : 1000;
            }
        }

        return new RateLimitResult(
            provider: $pid,
            isLimited: $isLimited,
            limit: $primaryLimit,
            remaining: $primaryRemaining,
            resetAfterMs: $primaryResetMs,
            resetAt: $primaryResetAt,
            retryAfterMs: $isLimited ? $retryAfterMs : null,
            strategy: $strategy,
            buckets: $buckets,
        );
    }

    /**
     * @return array<string, array<string, mixed>>
     */
    private static function loadRegistry(): array
    {
        if (self::$registry !== null) {
            return self::$registry;
        }
        $path = dirname(__DIR__) . '/resources/registry.json';
        $contents = file_get_contents($path);
        if ($contents === false) {
            throw new \RuntimeException("Failed to read rate-limit registry at {$path}");
        }
        /** @var array{providers: array<string, array<string, mixed>>} $decoded */
        $decoded = json_decode($contents, true, 512, JSON_THROW_ON_ERROR);
        self::$registry = $decoded['providers'];
        return self::$registry;
    }

    /**
     * @param array<string, mixed> $headers
     * @return array<string, string>
     */
    private static function normalizeHeaders(array $headers): array
    {
        $out = [];
        foreach ($headers as $key => $val) {
            if ($val === null) {
                continue;
            }
            if (is_array($val)) {
                $strVal = implode(', ', array_map('strval', $val));
            } else {
                $strVal = (string) $val;
            }
            $out[strtolower((string) $key)] = trim($strVal);
        }
        return $out;
    }

    private static function parseIntSafe(string|int|float|null $val): ?int
    {
        if ($val === null) {
            return null;
        }
        if (is_int($val)) {
            return $val;
        }
        if (is_float($val)) {
            return is_finite($val) ? (int) $val : null;
        }
        $trimmed = trim($val);
        if ($trimmed === '' || !is_numeric($trimmed)) {
            return null;
        }
        $num = (float) $trimmed;
        if (!is_finite($num)) {
            return null;
        }
        return (int) $num;
    }

    private static function parseDurationMs(?string $val): ?int
    {
        if ($val === null || $val === '') {
            return null;
        }
        $count = preg_match_all('/(\d+(?:\.\d+)?)(ms|s|m|h|d)/i', $val, $matches, PREG_SET_ORDER);
        if ($count === false || $count === 0) {
            return null;
        }
        $total = 0.0;
        foreach ($matches as $m) {
            $amt = (float) $m[1];
            $unit = strtolower($m[2]);
            if ($unit === 'ms') {
                $total += $amt;
            } elseif ($unit === 's') {
                $total += $amt * 1000.0;
            } elseif ($unit === 'm') {
                $total += $amt * 60000.0;
            } elseif ($unit === 'h') {
                $total += $amt * 3600000.0;
            } elseif ($unit === 'd') {
                $total += $amt * 86400000.0;
            }
        }
        return (int) round($total);
    }

    private static function parseRetryAfterMs(?string $raw, int $nowMs): ?int
    {
        if ($raw === null) {
            return null;
        }
        $trimmed = trim($raw);
        if ($trimmed === '') {
            return null;
        }
        if (is_numeric($trimmed)) {
            $num = (float) $trimmed;
            if (is_finite($num)) {
                return max(0, (int) round($num * 1000.0));
            }
            return null;
        }

        $utc = new \DateTimeZone('UTC');
        foreach ([\DateTimeInterface::RFC7231, \DateTimeInterface::RFC2822, \DateTimeInterface::RFC850] as $fmt) {
            $dt = \DateTimeImmutable::createFromFormat($fmt, $trimmed, $utc);
            if ($dt !== false) {
                $targetMs = (int) round((float) $dt->format('U.u') * 1000.0);
                return max(0, $targetMs - $nowMs);
            }
        }

        if (preg_match('/\b\d{4}\b/', $trimmed) === 1) {
            $ts = strtotime($trimmed);
            if ($ts !== false) {
                return max(0, $ts * 1000 - $nowMs);
            }
        }

        return null;
    }

    /**
     * @return array{0: ?int, 1: ?string}
     */
    private static function parseReset(?string $raw, string $format, int $nowMs): array
    {
        if ($raw === null || $raw === '' || $format === 'none') {
            return [null, null];
        }
        if ($format === 'epoch_milliseconds') {
            $ms = self::parseIntSafe($raw);
            if ($ms === null) {
                return [null, null];
            }
            return [max(0, $ms - $nowMs), self::formatIsoUtcFromMs($ms)];
        }
        if ($format === 'epoch_seconds') {
            $sec = self::parseIntSafe($raw);
            if ($sec === null) {
                return [null, null];
            }
            $targetMs = $sec * 1000;
            return [max(0, $targetMs - $nowMs), self::formatIsoUtcFromMs($targetMs)];
        }
        if ($format === 'delta_seconds') {
            $sec = self::parseIntSafe($raw);
            if ($sec === null) {
                return [null, null];
            }
            $ms = max(0, $sec * 1000);
            return [$ms, self::formatIsoUtcFromMs($nowMs + $ms)];
        }
        if ($format === 'rfc3339') {
            if (preg_match('/\d{4}/', $raw) !== 1) {
                return [null, null];
            }
            try {
                $dt = new \DateTimeImmutable($raw, new \DateTimeZone('UTC'));
                $targetMs = (int) round((float) $dt->format('U.u') * 1000.0);
                return [max(0, $targetMs - $nowMs), self::formatIsoUtcFromMs($targetMs)];
            } catch (\Throwable) {
                return [null, null];
            }
        }
        if ($format === 'duration_string') {
            $ms = self::parseDurationMs($raw);
            if ($ms === null) {
                return [null, null];
            }
            return [$ms, self::formatIsoUtcFromMs($nowMs + $ms)];
        }
        return [null, null];
    }

    private static function formatIsoUtcFromMs(int $ms): string
    {
        $sec = intdiv($ms, 1000);
        $remMs = $ms % 1000;
        if ($remMs < 0) {
            $sec -= 1;
            $remMs += 1000;
        }
        $dt = (new \DateTimeImmutable('@' . $sec))->setTimezone(new \DateTimeZone('UTC'));
        return sprintf('%s.%03dZ', $dt->format('Y-m-d\TH:i:s'), $remMs);
    }
}
