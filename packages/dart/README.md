# Open RateLimit Registry — Dart & Flutter SDK

Zero-dependency, pure-Dart HTTP rate-limit header parser, provider auto-detector, and proactive `RateLimitTracker` for 30+ API specifications (compatible with Dart VM, Flutter, Web, and Wasm).

## Quick Start

```dart
import 'package:open_ratelimit_registry/open_ratelimit_registry.dart';

void main() {
  final result = parseRateLimit(
    'anthropic',
    {
      'retry-after': '12',
      'anthropic-ratelimit-requests-limit': '1000',
      'anthropic-ratelimit-requests-remaining': '0',
    },
    status: 429,
  );

  print(result.isLimited);    // true
  print(result.retryAfterMs); // 12000

  final tracker = RateLimitTracker();
  tracker.update('github', responseHeaders, status: 200);
  final delayMs = tracker.getDelayMs('github', minRemaining: 1);
}
```

## Verify & Parity CLI

```bash
dart run bin/runner.dart --test
dart run bin/runner.dart --parity
```

Full documentation and provider catalog: https://github.com/Burakceliks/open-ratelimit-registry
