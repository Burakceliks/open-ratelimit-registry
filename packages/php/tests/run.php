<?php

declare(strict_types=1);

$vendorAutoload = dirname(__DIR__) . '/vendor/autoload.php';
if (is_file($vendorAutoload)) {
    require_once $vendorAutoload;
} else {
    require_once dirname(__DIR__) . '/autoload.php';
}

use OpenRateLimitRegistry\RateLimitRegistry;
use OpenRateLimitRegistry\RateLimitTracker;

$mode = $argv[1] ?? '--test';
$registryPath = dirname(__DIR__) . '/resources/registry.json';
$registryData = json_decode((string) file_get_contents($registryPath), true, 512, JSON_THROW_ON_ERROR);
$providers = $registryData['providers'];

if ($mode === '--parity') {
    $nowMs = isset($argv[2]) ? (int) $argv[2] : 1795443500000;
    $out = [];
    foreach ($providers as $pid => $spec) {
        $items = [];
        foreach (($spec['examples'] ?? []) as $ex) {
            $res = RateLimitRegistry::parseRateLimit(
                (string) $pid,
                $ex['headers'] ?? [],
                (int) ($ex['status'] ?? 200),
                $nowMs,
            );
            $items[] = [
                'isLimited' => $res->isLimited,
                'limit' => $res->limit,
                'remaining' => $res->remaining,
                'retryAfterMs' => $res->retryAfterMs,
                'resetAfterMs' => $res->resetAfterMs,
            ];
        }
        $out[(string) $pid] = $items;
    }
    echo json_encode($out, JSON_THROW_ON_ERROR) . "\n";
    exit(0);
}

$failures = 0;

$assertEq = static function (mixed $actual, mixed $expected, string $message) use (&$failures): void {
    if ($actual !== $expected) {
        $failures++;
        fwrite(
            STDERR,
            sprintf(
                "FAIL: %s\n  expected: %s\n  actual:   %s\n",
                $message,
                var_export($expected, true),
                var_export($actual, true),
            ),
        );
    }
};

$assertTrue = static function (bool $cond, string $message) use (&$failures): void {
    if (!$cond) {
        $failures++;
        fwrite(STDERR, "FAIL: {$message}\n");
    }
};

// 1. Validate all 30 providers and every example in resources/registry.json
$providerList = RateLimitRegistry::listProviders();
$assertTrue(count($providerList) >= 30, 'Expected at least 30 registered providers');
$assertTrue(RateLimitRegistry::getProvider('github') !== null, 'Expected github provider spec');
$assertEq(RateLimitRegistry::getProvider('unknown-nonexistent'), null, 'Unknown provider returns null');

$exampleCount = 0;
foreach ($providers as $pid => $spec) {
    foreach (($spec['examples'] ?? []) as $idx => $ex) {
        $exampleCount++;
        $label = sprintf('%s[%d]: %s', $pid, $idx, (string) ($ex['description'] ?? ''));
        $res = RateLimitRegistry::parseRateLimit(
            (string) $pid,
            $ex['headers'] ?? [],
            (int) ($ex['status'] ?? 200),
            1795443500000,
        );
        $exp = $ex['expected'];
        $assertEq($res->isLimited, (bool) $exp['is_limited'], "{$label} (isLimited)");
        $assertEq($res->limit, $exp['limit'] ?? null, "{$label} (limit)");
        $assertEq($res->remaining, $exp['remaining'] ?? null, "{$label} (remaining)");
        $assertEq($res->retryAfterMs, $exp['retry_after_ms'] ?? null, "{$label} (retryAfterMs)");
    }
}

// 2. RFC 9110 HTTP-date Retry-After
$httpDateRes = RateLimitRegistry::parseRateLimit(
    'slack',
    ['Retry-After' => 'Mon, 23 Nov 2026 14:00:10 GMT'],
    429,
    1795442400000,
);
$assertEq($httpDateRes->isLimited, true, 'RFC 9110 HTTP-date Retry-After isLimited');
$assertEq($httpDateRes->retryAfterMs, 10000, 'RFC 9110 HTTP-date Retry-After 10000ms');

// 3. Edge cases: Infinity/NaN, GitHub 403 non-limited vs limited, unknown provider fallback
$ghForbidden = RateLimitRegistry::parseRateLimit(
    'github',
    ['x-ratelimit-limit' => '5000', 'x-ratelimit-remaining' => '100'],
    403,
    1795443500000,
);
$assertEq($ghForbidden->isLimited, false, 'GitHub 403 with remaining > 0 and no retry-after is not rate-limited');

$nanRes = RateLimitRegistry::parseRateLimit(
    'github',
    ['x-ratelimit-limit' => 'Infinity', 'x-ratelimit-remaining' => 'NaN', 'retry-after' => 'Infinity'],
    200,
    1795443500000,
);
$assertEq($nanRes->limit, null, 'Infinity header value returns null');
$assertEq($nanRes->remaining, null, 'NaN header value returns null');

$unknown429 = RateLimitRegistry::parseRateLimit('custom-unknown', [], 429, 1795443500000);
$assertEq($unknown429->isLimited, true, 'Unknown provider 429 isLimited');
$assertEq($unknown429->retryAfterMs, 5000, 'Unknown provider 429 defaults to 5000ms');

// 4. RateLimitTracker proactive delay and computeBackoffMs
$now = 1795443500000;
$tracker = new RateLimitTracker(static function () use (&$now): int {
    return $now;
});
$tracker->update(
    'github',
    [
        'x-ratelimit-limit' => '5000',
        'x-ratelimit-remaining' => '0',
        'x-ratelimit-reset' => '1795443520',
    ],
    200,
);
$assertEq($tracker->getDelayMs('github', 1), 20000, 'Tracker initial proactive delay');
$now += 5000;
$assertEq($tracker->getDelayMs('github', 1), 15000, 'Tracker elapsed proactive delay');
$snap = $tracker->snapshot();
$assertTrue(isset($snap['github']), 'Tracker snapshot includes github');
$tracker->clear('github');
$assertEq($tracker->getDelayMs('github', 1), 0, 'Tracker delay after clear');

$assertEq(RateLimitRegistry::computeBackoffMs(2, 1000, 10000, 'none'), 4000, 'computeBackoffMs none jitter');
$assertEq(
    RateLimitRegistry::computeBackoffMs(2, 1000, 10000, 'equal', static fn (): float => 0.5),
    3000,
    'computeBackoffMs equal jitter',
);
$assertEq(
    RateLimitRegistry::computeBackoffMs(2, 1000, 10000, 'full', static fn (): float => 0.25),
    1000,
    'computeBackoffMs full jitter',
);

// 5. parseHttpHeadersText + detectProvider
$rawCurl = "HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n{}";
$parsed = RateLimitRegistry::parseHttpHeadersText($rawCurl);
$assertEq($parsed['status'], 429, 'parseHttpHeadersText status');
$assertEq(RateLimitRegistry::detectProvider($parsed['headers']), 'anthropic', 'detectProvider anthropic');
$autoRes = RateLimitRegistry::parseRateLimit(null, $parsed['headers'], $parsed['status'], 1795443500000);
$assertEq($autoRes->isLimited, true, 'Auto-detected anthropic isLimited');
$assertEq($autoRes->retryAfterMs, 12000, 'Auto-detected anthropic retryAfterMs');

if ($failures > 0) {
    fwrite(STDERR, "PHP SDK tests failed with {$failures} error(s).\n");
    exit(1);
}

echo sprintf(
    "PHP SDK tests passed (%d providers, %d registry examples + unit assertions).\n",
    count($providerList),
    $exampleCount,
);
exit(0);
