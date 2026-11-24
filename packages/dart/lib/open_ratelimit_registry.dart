import 'dart:convert';
import 'dart:math' as math;

import 'src/registry_data.dart';

export 'src/registry_data.dart' show registryVersion;

const String version = registryVersion;

final math.Random _defaultRandom = math.Random();

final RegExp _durationRe = RegExp(r'(\d+(?:\.\d+)?)(ms|s|m|h|d)', caseSensitive: false);
final RegExp _httpStatusRe = RegExp(r'^HTTP/\d(?:\.\d)?\s+(\d{3})\b', caseSensitive: false);
final RegExp _ietfRRe = RegExp(r'\br=(\d+)');
final RegExp _ietfTRe = RegExp(r'\bt=(\d+)');
final RegExp _ietfQRe = RegExp(r'\bq=(\d+)');

final RegExp _rfc1123DateRe = RegExp(
  r'^(?:[A-Za-z]{3,9},\s+)?(\d{1,2})[\s-]+([A-Za-z]{3})[\s-]+(\d{2,4})\s+(\d{2}):(\d{2}):(\d{2})\s+(GMT|UTC|([+-])(\d{2}):?(\d{2}))$',
  caseSensitive: false,
);
final RegExp _asctimeDateRe = RegExp(
  r'^[A-Za-z]{3}\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{2}):(\d{2}):(\d{2})\s+(\d{4})$',
  caseSensitive: false,
);

const Map<String, int> _months = {
  'jan': 1,
  'feb': 2,
  'mar': 3,
  'apr': 4,
  'may': 5,
  'jun': 6,
  'jul': 7,
  'aug': 8,
  'sep': 9,
  'oct': 10,
  'nov': 11,
  'dec': 12,
};

final Map<String, Map<String, dynamic>> _registry = _loadRegistry();

Map<String, Map<String, dynamic>> _loadRegistry() {
  final decoded = jsonDecode(registryJson) as Map<String, dynamic>;
  final rawProviders = decoded['providers'] as Map<String, dynamic>;
  return {
    for (final entry in rawProviders.entries)
      entry.key: Map<String, dynamic>.from(entry.value as Map),
  };
}

class RateLimitBucketState {
  final String name;
  final String unit;
  final int? limit;
  final int? remaining;
  final int? used;
  final int? resetAfterMs;
  final String? resetAt;

  const RateLimitBucketState({
    required this.name,
    required this.unit,
    this.limit,
    this.remaining,
    this.used,
    this.resetAfterMs,
    this.resetAt,
  });

  Map<String, Object?> toJson() => {
        'name': name,
        'unit': unit,
        'limit': limit,
        'remaining': remaining,
        'used': used,
        'resetAfterMs': resetAfterMs,
        'resetAt': resetAt,
      };
}

class RateLimitResult {
  final String? provider;
  final bool isLimited;
  final int? limit;
  final int? remaining;
  final int? resetAfterMs;
  final String? resetAt;
  final int? retryAfterMs;
  final String strategy;
  final Map<String, RateLimitBucketState> buckets;

  const RateLimitResult({
    required this.provider,
    required this.isLimited,
    this.limit,
    this.remaining,
    this.resetAfterMs,
    this.resetAt,
    this.retryAfterMs,
    this.strategy = 'exponential_backoff_jitter',
    this.buckets = const {},
  });

  Map<String, Object?> toJson() => {
        'provider': provider,
        'isLimited': isLimited,
        'limit': limit,
        'remaining': remaining,
        'resetAfterMs': resetAfterMs,
        'resetAt': resetAt,
        'retryAfterMs': retryAfterMs,
        'strategy': strategy,
        'buckets': {
          for (final entry in buckets.entries) entry.key: entry.value.toJson(),
        },
      };
}

List<String> listProviders() => _registry.keys.toList()..sort();

Map<String, dynamic>? getProvider(String id) => _registry[id.toLowerCase()];

Map<String, String> _normalizeHeaders(Map<String, Object?> headers) {
  final out = <String, String>{};
  for (final entry in headers.entries) {
    final val = entry.value;
    if (val != null) {
      out[entry.key.toLowerCase()] = val.toString().trim();
    }
  }
  return out;
}

int? _parseIntSafe(String? val) {
  if (val == null) return null;
  final trimmed = val.trim();
  if (trimmed.isEmpty) return null;
  final n = double.tryParse(trimmed);
  if (n == null || !n.isFinite) return null;
  return n.truncate();
}

int? _parseDurationMs(String val) {
  var total = 0.0;
  var matched = false;
  for (final m in _durationRe.allMatches(val)) {
    matched = true;
    final amt = double.parse(m.group(1)!);
    final unit = m.group(2)!.toLowerCase();
    if (unit == 'ms') {
      total += amt;
    } else if (unit == 's') {
      total += amt * 1000.0;
    } else if (unit == 'm') {
      total += amt * 60000.0;
    } else if (unit == 'h') {
      total += amt * 3600000.0;
    } else if (unit == 'd') {
      total += amt * 86400000.0;
    }
  }
  return matched ? total.round() : null;
}

int? _parseHttpDateMs(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  final m1 = _rfc1123DateRe.firstMatch(trimmed);
  if (m1 != null) {
    final day = int.parse(m1.group(1)!);
    final month = _months[m1.group(2)!.toLowerCase()];
    if (month == null) return null;
    var year = int.parse(m1.group(3)!);
    if (year < 100) {
      year += year >= 70 ? 1900 : 2000;
    }
    final hour = int.parse(m1.group(4)!);
    final minute = int.parse(m1.group(5)!);
    final second = int.parse(m1.group(6)!);
    if (hour > 23 || minute > 59 || second > 60) return null;

    final dt = DateTime.utc(year, month, day, hour, minute, second);
    if (dt.year != year || dt.month != month || dt.day != day) return null;

    var epochMs = dt.millisecondsSinceEpoch;
    final sign = m1.group(8);
    if (sign != null) {
      final tzHours = int.parse(m1.group(9)!);
      final tzMins = int.parse(m1.group(10)!);
      final offsetMs = ((tzHours * 60) + tzMins) * 60000;
      epochMs += sign == '+' ? -offsetMs : offsetMs;
    }
    return epochMs;
  }

  final m2 = _asctimeDateRe.firstMatch(trimmed);
  if (m2 != null) {
    final month = _months[m2.group(1)!.toLowerCase()];
    if (month == null) return null;
    final day = int.parse(m2.group(2)!);
    final hour = int.parse(m2.group(3)!);
    final minute = int.parse(m2.group(4)!);
    final second = int.parse(m2.group(5)!);
    final year = int.parse(m2.group(6)!);
    if (hour > 23 || minute > 59 || second > 60) return null;

    final dt = DateTime.utc(year, month, day, hour, minute, second);
    if (dt.year != year || dt.month != month || dt.day != day) return null;
    return dt.millisecondsSinceEpoch;
  }

  if (trimmed.contains('-') || trimmed.contains('T')) {
    final iso = DateTime.tryParse(trimmed);
    if (iso != null) {
      return iso.toUtc().millisecondsSinceEpoch;
    }
  }
  return null;
}

int? _parseRetryAfterMs(String? raw, int nowMs) {
  if (raw == null || raw.isEmpty) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final numVal = double.tryParse(trimmed);
  if (numVal != null && numVal.isFinite) {
    return math.max(0, (numVal * 1000.0).round());
  }
  final parsedDateMs = _parseHttpDateMs(trimmed);
  if (parsedDateMs != null) {
    return math.max(0, parsedDateMs - nowMs);
  }
  return null;
}

String _isoUtcFromEpochMs(int epochMs) =>
    DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true).toIso8601String();

({int? resetAfterMs, String? resetAt}) _parseReset(String? raw, String format, int nowMs) {
  if (raw == null || raw.isEmpty || format == 'none') {
    return (resetAfterMs: null, resetAt: null);
  }
  if (format == 'epoch_milliseconds') {
    final ms = _parseIntSafe(raw);
    if (ms == null) return (resetAfterMs: null, resetAt: null);
    return (
      resetAfterMs: math.max(0, ms - nowMs),
      resetAt: _isoUtcFromEpochMs(ms),
    );
  }
  if (format == 'epoch_seconds') {
    final sec = _parseIntSafe(raw);
    if (sec == null) return (resetAfterMs: null, resetAt: null);
    final targetMs = sec * 1000;
    return (
      resetAfterMs: math.max(0, targetMs - nowMs),
      resetAt: _isoUtcFromEpochMs(targetMs),
    );
  }
  if (format == 'delta_seconds') {
    final sec = _parseIntSafe(raw);
    if (sec == null) return (resetAfterMs: null, resetAt: null);
    final ms = math.max(0, sec * 1000);
    return (
      resetAfterMs: ms,
      resetAt: _isoUtcFromEpochMs(nowMs + ms),
    );
  }
  if (format == 'rfc3339') {
    try {
      final dt = DateTime.parse(raw.trim()).toUtc();
      final t = dt.millisecondsSinceEpoch;
      return (
        resetAfterMs: math.max(0, t - nowMs),
        resetAt: dt.toIso8601String(),
      );
    } on FormatException {
      return (resetAfterMs: null, resetAt: null);
    }
  }
  if (format == 'duration_string') {
    final ms = _parseDurationMs(raw);
    if (ms == null) return (resetAfterMs: null, resetAt: null);
    return (
      resetAfterMs: ms,
      resetAt: _isoUtcFromEpochMs(nowMs + ms),
    );
  }
  return (resetAfterMs: null, resetAt: null);
}

String? _detectProviderNormalized(Map<String, String> norm) {
  for (final entry in _registry.entries) {
    final detectHeaders = (entry.value['detect_headers'] as List<dynamic>?) ?? const [];
    for (final hint in detectHeaders) {
      if (norm.containsKey(hint.toString().toLowerCase())) {
        return entry.key;
      }
    }
  }
  return null;
}

String? detectProvider(Map<String, Object?> headers) {
  return _detectProviderNormalized(_normalizeHeaders(headers));
}

({int status, Map<String, String> headers}) parseHttpHeadersText(String rawText) {
  var status = 200;
  final headers = <String, String>{};
  for (final line in rawText.split(RegExp(r'\r?\n'))) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) {
      if (headers.isNotEmpty) break;
      continue;
    }
    final statusMatch = _httpStatusRe.firstMatch(trimmed);
    if (statusMatch != null) {
      status = int.parse(statusMatch.group(1)!);
      continue;
    }
    final idx = trimmed.indexOf(':');
    if (idx > 0) {
      headers[trimmed.substring(0, idx).trim().toLowerCase()] =
          trimmed.substring(idx + 1).trim();
    }
  }
  return (status: status, headers: headers);
}

int computeBackoffMs(
  int attempt, {
  int baseMs = 1000,
  int maxMs = 60000,
  String jitter = 'full',
  double Function()? rng,
}) {
  final randomFn = rng ?? _defaultRandom.nextDouble;
  final cap = math.min(
    maxMs.toDouble(),
    baseMs.toDouble() * math.pow(2.0, math.max(0, attempt)).toDouble(),
  );
  if (jitter == 'none') return cap.round();
  if (jitter == 'equal') return (cap / 2.0 + randomFn() * (cap / 2.0)).round();
  return (randomFn() * cap).round();
}

RateLimitResult parseRateLimit(
  String? provider,
  Map<String, Object?> headers, {
  int status = 200,
  int? nowMs,
}) {
  final norm = _normalizeHeaders(headers);
  final now = nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
  final pid = (provider != null && provider.isNotEmpty)
      ? provider.toLowerCase()
      : _detectProviderNormalized(norm);
  final spec = pid != null ? _registry[pid] : null;

  if (spec == null) {
    final retryMs = _parseRetryAfterMs(norm['retry-after'], now);
    final isLimited = status == 429;
    return RateLimitResult(
      provider: pid,
      isLimited: isLimited,
      retryAfterMs: isLimited ? (retryMs ?? 5000) : null,
      strategy: 'exponential_backoff_jitter',
      buckets: const {},
    );
  }

  final buckets = <String, RateLimitBucketState>{};
  int? primaryLimit;
  int? primaryRemaining;
  int? primaryResetMs;
  String? primaryResetAt;

  final specBuckets = (spec['buckets'] as List<dynamic>?) ?? const [];
  for (final rawBucket in specBuckets) {
    final b = rawBucket as Map<String, dynamic>;
    final name = b['name'] as String;
    final unit = b['unit'] as String;
    final format = b['format'] as String;

    int? limit;
    int? remaining;
    int? used;
    int? resetAfterMs;
    String? resetAt;

    if (format == 'triplet') {
      final limitHeader = (b['limit_header'] as String? ?? '').toLowerCase();
      final remainingHeader = (b['remaining_header'] as String? ?? '').toLowerCase();
      final resetHeader = (b['reset_header'] as String? ?? '').toLowerCase();
      final resetFormat = (b['reset_format'] as String?) ?? 'none';

      limit = limitHeader.isNotEmpty ? _parseIntSafe(norm[limitHeader]) : null;
      remaining = remainingHeader.isNotEmpty ? _parseIntSafe(norm[remainingHeader]) : null;
      if (limit != null && remaining != null) {
        used = math.max(0, limit - remaining);
      }
      final resetRaw = resetHeader.isNotEmpty ? norm[resetHeader] : null;
      final parsedReset = _parseReset(resetRaw, resetFormat, now);
      resetAfterMs = parsedReset.resetAfterMs;
      resetAt = parsedReset.resetAt;
    } else if (format == 'ratio') {
      final ratioHeader = (b['ratio_header'] as String? ?? '').toLowerCase();
      final raw = ratioHeader.isNotEmpty ? (norm[ratioHeader] ?? '') : '';
      final slashIdx = raw.indexOf('/');
      if (slashIdx >= 0) {
        final u = _parseIntSafe(raw.substring(0, slashIdx));
        final l = _parseIntSafe(raw.substring(slashIdx + 1));
        if (u != null && l != null) {
          used = u;
          limit = l;
          remaining = math.max(0, l - u);
        }
      }
    } else if (format == 'ietf_structured') {
      final structuredHeader = (b['structured_header'] as String? ?? '').toLowerCase();
      final policyHeader = (b['policy_header'] as String? ?? '').toLowerCase();
      final rlRaw = structuredHeader.isNotEmpty ? (norm[structuredHeader] ?? '') : '';
      final polRaw = policyHeader.isNotEmpty ? (norm[policyHeader] ?? '') : '';

      final rMatch = _ietfRRe.firstMatch(rlRaw);
      final tMatch = _ietfTRe.firstMatch(rlRaw);
      final qMatch = _ietfQRe.firstMatch(polRaw);

      remaining = rMatch != null ? int.tryParse(rMatch.group(1)!) : null;
      limit = qMatch != null ? int.tryParse(qMatch.group(1)!) : null;
      if (limit != null && remaining != null) {
        used = math.max(0, limit - remaining);
      }
      if (tMatch != null) {
        final parsedReset = _parseReset(tMatch.group(1)!, 'delta_seconds', now);
        resetAfterMs = parsedReset.resetAfterMs;
        resetAt = parsedReset.resetAt;
      }
    }

    if (limit != null || remaining != null || resetAfterMs != null) {
      buckets[name] = RateLimitBucketState(
        name: name,
        unit: unit,
        limit: limit,
        remaining: remaining,
        used: used,
        resetAfterMs: resetAfterMs,
        resetAt: resetAt,
      );
      if (primaryLimit == null && limit != null) primaryLimit = limit;
      if (primaryRemaining == null && remaining != null) primaryRemaining = remaining;
      if (primaryResetMs == null && resetAfterMs != null) {
        primaryResetMs = resetAfterMs;
        primaryResetAt = resetAt;
      }
    }
  }

  final retryCfg = spec['retry'] as Map<String, dynamic>;
  final retryHeader = ((retryCfg['retry_after_header'] as String?) ?? 'retry-after').toLowerCase();
  var retryAfterMs = _parseRetryAfterMs(norm[retryHeader], now);

  final statusCodes = ((retryCfg['status_codes'] as List<dynamic>?) ?? const [])
      .map((e) => (e as num).toInt())
      .toList();
  var isLimited = statusCodes.contains(status);
  if (pid == 'github' && status == 403) {
    isLimited = (primaryRemaining == 0) || (retryAfterMs != null);
  }

  final strategy = retryCfg['strategy'] as String;
  if (isLimited && retryAfterMs == null) {
    if (strategy == 'wait_until_reset' && primaryResetMs != null) {
      retryAfterMs = primaryResetMs;
    } else {
      retryAfterMs = (retryCfg['default_backoff_ms'] as num?)?.toInt() ?? 1000;
    }
  }

  return RateLimitResult(
    provider: pid,
    isLimited: isLimited,
    limit: primaryLimit,
    remaining: primaryRemaining,
    resetAfterMs: primaryResetMs,
    resetAt: primaryResetAt,
    retryAfterMs: isLimited ? retryAfterMs : null,
    strategy: strategy,
    buckets: buckets,
  );
}

class _TrackerEntry {
  final int recordedMs;
  final RateLimitResult result;

  const _TrackerEntry(this.recordedMs, this.result);
}

class RateLimitTracker {
  final int Function() _clockMs;
  final Map<String, _TrackerEntry> _state = {};

  RateLimitTracker({int Function()? clockMs})
      : _clockMs = clockMs ?? (() => DateTime.now().toUtc().millisecondsSinceEpoch);

  RateLimitResult update(
    String? provider,
    Map<String, Object?> headers, {
    int status = 200,
    String? key,
  }) {
    final now = _clockMs();
    final result = parseRateLimit(provider, headers, status: status, nowMs: now);
    final slot = (key != null && key.isNotEmpty) ? key : (result.provider ?? 'default');
    _state[slot] = _TrackerEntry(now, result);
    return result;
  }

  int getDelayMs(String key, {int minRemaining = 1}) {
    final entry = _state[key];
    if (entry == null) return 0;
    final elapsed = math.max(0, _clockMs() - entry.recordedMs);
    final result = entry.result;
    if (result.isLimited && result.retryAfterMs != null) {
      return math.max(0, result.retryAfterMs! - elapsed);
    }
    if (result.remaining != null &&
        result.remaining! < minRemaining &&
        result.resetAfterMs != null) {
      return math.max(0, result.resetAfterMs! - elapsed);
    }
    return 0;
  }

  void clear([String? key]) {
    if (key == null) {
      _state.clear();
    } else {
      _state.remove(key);
    }
  }

  Map<String, RateLimitResult> snapshot() => {
        for (final entry in _state.entries) entry.key: entry.value.result,
      };
}
