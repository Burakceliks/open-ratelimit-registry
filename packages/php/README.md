# Open RateLimit Registry (PHP SDK)

Zero-dependency PHP 8.1+ parser and proactive `RateLimitTracker` for 30+ HTTP API rate-limit header specifications.

## Installation

```bash
composer require burakceliks/open-ratelimit-registry
```

## Usage

```php
<?php

declare(strict_types=1);

use OpenRateLimitRegistry\RateLimitRegistry;
use OpenRateLimitRegistry\RateLimitTracker;

// Parse rate-limit headers for a known or auto-detected provider
$result = RateLimitRegistry::parseRateLimit(
    provider: null, // auto-detects "anthropic", "github", "openai", etc.
    headers: [
        'anthropic-ratelimit-requests-limit' => '1000',
        'anthropic-ratelimit-requests-remaining' => '0',
        'retry-after' => '12',
    ],
    status: 429,
);

if ($result->isLimited) {
    // Sleep $result->retryAfterMs milliseconds before retrying
}

// Proactive rate-limit tracking across requests
$tracker = new RateLimitTracker();
$tracker->update('github', $responseHeaders, $statusCode);
$delayMs = $tracker->getDelayMs('github', minRemaining: 1);

// Parse raw `curl -si` HTTP response header text
['status' => $status, 'headers' => $headers] = RateLimitRegistry::parseHttpHeadersText($rawHttpText);
```

## Running Tests

```bash
php tests/run.php --test
```

Full documentation and provider catalog: https://github.com/Burakceliks/open-ratelimit-registry
