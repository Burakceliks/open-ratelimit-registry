import 'dart:convert';
import 'dart:io';

import '../lib/open_ratelimit_registry.dart';

void _assertEq(Object? actual, Object? expected, String message) {
  if (actual != expected) {
    stderr.writeln('ASSERTION FAILED: $message (expected=$expected, actual=$actual)');
    exit(1);
  }
}

void _runTests() {
  final providers = listProviders();
  _assertEq(providers.length >= 30, true, 'Expected at least 30 providers');

  const nowMs = 1795443500000;
  var checkedExamples = 0;

  for (final pid in providers) {
    final spec = getProvider(pid)!;
    final examples = (spec['examples'] as List<dynamic>?) ?? const [];
    for (var idx = 0; idx < examples.length; idx++) {
      final ex = examples[idx] as Map<String, dynamic>;
      final headers = (ex['headers'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
      final status = (ex['status'] as num).toInt();
      final exp = ex['expected'] as Map<String, dynamic>;

      final res = parseRateLimit(pid, headers, status: status, nowMs: nowMs);
      _assertEq(res.isLimited, exp['is_limited'] as bool, '$pid[$idx] isLimited');
      _assertEq(res.limit, (exp['limit'] as num?)?.toInt(), '$pid[$idx] limit');
      _assertEq(res.remaining, (exp['remaining'] as num?)?.toInt(), '$pid[$idx] remaining');
      _assertEq(
        res.retryAfterMs,
        (exp['retry_after_ms'] as num?)?.toInt(),
        '$pid[$idx] retryAfterMs',
      );
      checkedExamples++;
    }
  }

  // Missing, unrelated and malformed headers must not invent a limit.
  void assertEmpty(RateLimitResult res, String label) {
    _assertEq(res.isLimited, false, '$label isLimited');
    _assertEq(res.buckets.isEmpty, true, '$label buckets');
    _assertEq(res.limit, null, '$label limit');
    _assertEq(res.remaining, null, '$label remaining');
    _assertEq(res.resetAfterMs, null, '$label resetAfterMs');
    _assertEq(res.resetAt, null, '$label resetAt');
    _assertEq(res.retryAfterMs, null, '$label retryAfterMs');
  }

  for (final provider in [null, 'github']) {
    for (final headers in [<String, Object?>{}, {'Content-Type': 'application/json'}]) {
      final res = parseRateLimit(provider, headers, status: 200, nowMs: nowMs);
      _assertEq(res.provider, provider, 'Missing/unrelated headers provider');
      assertEmpty(res, 'Missing/unrelated headers');
    }
  }
  for (final value in ['not-a-number', 'NaN', 'Infinity', '-Infinity']) {
    assertEmpty(parseRateLimit('github', {
      'x-ratelimit-limit': value,
      'x-ratelimit-remaining': value,
      'x-ratelimit-reset': value,
    }, status: 200, nowMs: nowMs), 'Malformed numeric headers: $value');
    final limited = parseRateLimit('github', {'retry-after': value}, status: 429, nowMs: nowMs);
    _assertEq(limited.isLimited, true, 'Malformed Retry-After isLimited');
    _assertEq(limited.retryAfterMs, 60000, 'Malformed Retry-After fallback');
  }

  // RFC 9110 HTTP-date Retry-After: 2026-11-23T14:00:10Z = 1795442410000
  final httpDateRes = parseRateLimit(
    'slack',
    {'Retry-After': 'Mon, 23 Nov 2026 14:00:10 GMT'},
    status: 429,
    nowMs: 1795442400000,
  );
  _assertEq(httpDateRes.isLimited, true, 'HTTP-date Retry-After isLimited');
  _assertEq(httpDateRes.retryAfterMs, 10000, 'HTTP-date Retry-After retryAfterMs');

  // GitHub 403 non-rate-limit check
  final ghForbidden = parseRateLimit(
    'github',
    {'x-ratelimit-limit': '5000', 'x-ratelimit-remaining': '4999'},
    status: 403,
    nowMs: nowMs,
  );
  _assertEq(ghForbidden.isLimited, false, 'GitHub 403 permission error isLimited');
  _assertEq(ghForbidden.retryAfterMs, null, 'GitHub 403 permission error retryAfterMs');

  // Proactive RateLimitTracker & computeBackoffMs
  var clock = 1795443500000;
  final tracker = RateLimitTracker(clockMs: () => clock);
  tracker.update(
    'github',
    {
      'x-ratelimit-limit': '5000',
      'x-ratelimit-remaining': '0',
      'x-ratelimit-reset': '1795443520',
    },
    status: 200,
  );
  _assertEq(tracker.getDelayMs('github', minRemaining: 1), 20000, 'Tracker initial delay');
  clock += 5000;
  _assertEq(tracker.getDelayMs('github', minRemaining: 1), 15000, 'Tracker elapsed delay');
  tracker.clear('github');
  _assertEq(tracker.getDelayMs('github', minRemaining: 1), 0, 'Tracker cleared delay');

  _assertEq(
    computeBackoffMs(2, baseMs: 1000, maxMs: 10000, jitter: 'none'),
    4000,
    'computeBackoffMs none jitter',
  );
  _assertEq(
    computeBackoffMs(2, baseMs: 1000, maxMs: 10000, jitter: 'equal', rng: () => 0.5),
    3000,
    'computeBackoffMs equal jitter',
  );
  _assertEq(
    computeBackoffMs(2, baseMs: 1000, maxMs: 10000, jitter: 'full', rng: () => 0.25),
    1000,
    'computeBackoffMs full jitter',
  );

  // Raw curl HTTP headers parsing + auto-detection
  const rawCurl =
      'HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n{}';
  final parsed = parseHttpHeadersText(rawCurl);
  _assertEq(parsed.status, 429, 'parseHttpHeadersText status');
  _assertEq(detectProvider(parsed.headers), 'anthropic', 'detectProvider anthropic');
  final detectedRes = parseRateLimit(null, parsed.headers, status: parsed.status, nowMs: nowMs);
  _assertEq(detectedRes.isLimited, true, 'detected anthropic isLimited');
  _assertEq(detectedRes.retryAfterMs, 12000, 'detected anthropic retryAfterMs');

  stdout.writeln('Dart SDK tests passed (${providers.length} providers, $checkedExamples examples).');
}

void _runParity(int nowMs) {
  final out = <String, List<Map<String, Object?>>>{};
  for (final pid in listProviders()) {
    final spec = getProvider(pid)!;
    final examples = (spec['examples'] as List<dynamic>?) ?? const [];
    final results = <Map<String, Object?>>[];
    for (final rawEx in examples) {
      final ex = rawEx as Map<String, dynamic>;
      final headers = (ex['headers'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
      final status = (ex['status'] as num).toInt();
      final res = parseRateLimit(pid, headers, status: status, nowMs: nowMs);
      results.add({
        'isLimited': res.isLimited,
        'limit': res.limit,
        'remaining': res.remaining,
        'retryAfterMs': res.retryAfterMs,
        'resetAfterMs': res.resetAfterMs,
      });
    }
    out[pid] = results;
  }
  stdout.writeln(jsonEncode(out));
}

void main(List<String> args) {
  final mode = args.isNotEmpty ? args[0] : '';
  if (mode == '--test') {
    _runTests();
  } else if (mode == '--parity') {
    final nowMs = args.length > 1 ? (int.tryParse(args[1]) ?? 1795443500000) : 1795443500000;
    _runParity(nowMs);
  } else {
    stderr.writeln('Usage: dart run bin/runner.dart [--test | --parity [nowMs]]');
    exit(1);
  }
}
