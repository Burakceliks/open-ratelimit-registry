package dev.ratelimit.registry;

import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ThreadLocalRandom;
import java.util.function.DoubleSupplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public final class RateLimitRegistry {
    public static final String VERSION = RegistryData.VERSION;

    private static final Pattern DURATION_PATTERN =
        Pattern.compile("(\\d+(?:\\.\\d+)?)(ms|s|m|h|d)", Pattern.CASE_INSENSITIVE);
    private static final Pattern IETF_REMAINING_PATTERN = Pattern.compile("\\br=(\\d+)");
    private static final Pattern IETF_RESET_PATTERN = Pattern.compile("\\bt=(\\d+)");
    private static final Pattern IETF_QUOTA_PATTERN = Pattern.compile("\\bq=(\\d+)");
    private static final Pattern HTTP_STATUS_PATTERN =
        Pattern.compile("^HTTP/\\d(?:\\.\\d)?\\s+(\\d{3})\\b", Pattern.CASE_INSENSITIVE);

    private static final Map<String, RegistryData.ProviderSpec> BY_ID;
    private static final List<String> SORTED_IDS;

    static {
        List<RegistryData.ProviderSpec> sorted = new ArrayList<>(RegistryData.PROVIDERS);
        sorted.sort((a, b) -> a.id().compareTo(b.id()));
        Map<String, RegistryData.ProviderSpec> map = new LinkedHashMap<>();
        List<String> ids = new ArrayList<>(sorted.size());
        for (RegistryData.ProviderSpec spec : sorted) {
            String key = spec.id().toLowerCase(Locale.ROOT);
            map.put(key, spec);
            ids.add(key);
        }
        BY_ID = Collections.unmodifiableMap(map);
        SORTED_IDS = Collections.unmodifiableList(ids);
    }

    private RateLimitRegistry() {}

    public static List<String> listProviders() {
        return SORTED_IDS;
    }

    public static RegistryData.ProviderSpec getProvider(String id) {
        if (id == null || id.isEmpty()) {
            return null;
        }
        return BY_ID.get(id.toLowerCase(Locale.ROOT));
    }

    public static String detectProvider(Map<String, String> headers) {
        Map<String, String> norm = normalizeHeaders(headers);
        for (String pid : SORTED_IDS) {
            RegistryData.ProviderSpec spec = BY_ID.get(pid);
            for (String hint : spec.detectHeaders()) {
                if (norm.containsKey(hint.toLowerCase(Locale.ROOT))) {
                    return pid;
                }
            }
        }
        return null;
    }

    public static ParsedHttpHeaders parseHttpHeadersText(String rawText) {
        int status = 200;
        Map<String, String> headers = new LinkedHashMap<>();
        if (rawText == null || rawText.isEmpty()) {
            return new ParsedHttpHeaders(status, headers);
        }

        String[] lines = rawText.split("\\r?\\n", -1);
        for (String line : lines) {
            String trimmed = line.trim();
            if (trimmed.isEmpty()) {
                if (!headers.isEmpty()) {
                    break;
                }
                continue;
            }
            Matcher statusMatcher = HTTP_STATUS_PATTERN.matcher(trimmed);
            if (statusMatcher.find()) {
                status = Integer.parseInt(statusMatcher.group(1));
                continue;
            }
            int idx = trimmed.indexOf(':');
            if (idx > 0) {
                String k = trimmed.substring(0, idx).trim().toLowerCase(Locale.ROOT);
                String v = trimmed.substring(idx + 1).trim();
                headers.put(k, v);
            }
        }
        return new ParsedHttpHeaders(status, headers);
    }

    public static long computeBackoffMs(int attempt) {
        return computeBackoffMs(attempt, 1000L, 60_000L, "full", null);
    }

    public static long computeBackoffMs(int attempt, long baseMs, long maxMs, String jitter) {
        return computeBackoffMs(attempt, baseMs, maxMs, jitter, null);
    }

    public static long computeBackoffMs(
        int attempt,
        long baseMs,
        long maxMs,
        String jitter,
        DoubleSupplier rng
    ) {
        DoubleSupplier random = rng != null ? rng : () -> ThreadLocalRandom.current().nextDouble();
        double cap = Math.min((double) maxMs, baseMs * Math.pow(2.0, Math.max(0, attempt)));
        if ("none".equals(jitter)) {
            return Math.round(cap);
        }
        if ("equal".equals(jitter)) {
            return Math.round((cap / 2.0) + (random.getAsDouble() * (cap / 2.0)));
        }
        return Math.round(random.getAsDouble() * cap);
    }

    public static RateLimitResult parseRateLimit(String provider, Map<String, String> headers) {
        return parseRateLimit(provider, headers, 200, System.currentTimeMillis());
    }

    public static RateLimitResult parseRateLimit(String provider, Map<String, String> headers, int status) {
        return parseRateLimit(provider, headers, status, System.currentTimeMillis());
    }

    public static RateLimitResult parseRateLimit(
        String provider,
        Map<String, String> headers,
        int status,
        long nowMs
    ) {
        Map<String, String> norm = normalizeHeaders(headers);
        String pid = (provider != null && !provider.isEmpty())
            ? provider.toLowerCase(Locale.ROOT)
            : detectProvider(norm);
        RegistryData.ProviderSpec spec = pid != null ? BY_ID.get(pid) : null;

        if (spec == null) {
            Long retryMs = parseRetryAfterMs(norm.get("retry-after"), nowMs);
            boolean isLimited = status == 429;
            return new RateLimitResult(
                pid,
                isLimited,
                null,
                null,
                null,
                null,
                isLimited ? (retryMs != null ? retryMs : 5000L) : null,
                "exponential_backoff_jitter",
                Map.of()
            );
        }

        Map<String, BucketState> buckets = new LinkedHashMap<>();
        Long primaryLimit = null;
        Long primaryRemaining = null;
        Long primaryResetMs = null;
        String primaryResetAt = null;

        for (RegistryData.BucketSpec b : spec.buckets()) {
            Long limit = null;
            Long remaining = null;
            Long used = null;
            Long resetAfterMs = null;
            String resetAt = null;

            String fmt = b.format();
            if ("triplet".equals(fmt)) {
                limit = parseIntSafe(getNorm(norm, b.limitHeader()));
                remaining = parseIntSafe(getNorm(norm, b.remainingHeader()));
                if (limit != null && remaining != null) {
                    used = Math.max(0L, limit - remaining);
                }
                ResetParsed rp = parseReset(
                    getNorm(norm, b.resetHeader()),
                    (b.resetFormat() == null || b.resetFormat().isEmpty()) ? "none" : b.resetFormat(),
                    nowMs
                );
                resetAfterMs = rp.resetAfterMs();
                resetAt = rp.resetAt();
            } else if ("ratio".equals(fmt)) {
                String raw = getNorm(norm, b.ratioHeader());
                if (raw != null) {
                    int slash = raw.indexOf('/');
                    if (slash >= 0) {
                        Long u = parseIntSafe(raw.substring(0, slash));
                        Long l = parseIntSafe(raw.substring(slash + 1));
                        if (u != null && l != null) {
                            used = u;
                            limit = l;
                            remaining = Math.max(0L, l - u);
                        }
                    }
                }
            } else if ("ietf_structured".equals(fmt)) {
                String rlRaw = getNorm(norm, b.structuredHeader());
                String polRaw = getNorm(norm, b.policyHeader());
                rlRaw = rlRaw != null ? rlRaw : "";
                polRaw = polRaw != null ? polRaw : "";

                Matcher rMatch = IETF_REMAINING_PATTERN.matcher(rlRaw);
                Matcher tMatch = IETF_RESET_PATTERN.matcher(rlRaw);
                Matcher qMatch = IETF_QUOTA_PATTERN.matcher(polRaw);

                remaining = rMatch.find() ? parseIntSafe(rMatch.group(1)) : null;
                limit = qMatch.find() ? parseIntSafe(qMatch.group(1)) : null;
                if (limit != null && remaining != null) {
                    used = Math.max(0L, limit - remaining);
                }
                if (tMatch.find()) {
                    ResetParsed rp = parseReset(tMatch.group(1), "delta_seconds", nowMs);
                    resetAfterMs = rp.resetAfterMs();
                    resetAt = rp.resetAt();
                }
            }

            if (limit != null || remaining != null || resetAfterMs != null) {
                BucketState state = new BucketState(
                    b.name(),
                    b.unit(),
                    limit,
                    remaining,
                    used,
                    resetAfterMs,
                    resetAt
                );
                buckets.put(b.name(), state);
                if (primaryLimit == null && limit != null) {
                    primaryLimit = limit;
                }
                if (primaryRemaining == null && remaining != null) {
                    primaryRemaining = remaining;
                }
                if (primaryResetMs == null && resetAfterMs != null) {
                    primaryResetMs = resetAfterMs;
                    primaryResetAt = resetAt;
                }
            }
        }

        RegistryData.RetrySpec retryCfg = spec.retry();
        String retryHeader = (retryCfg.retryAfterHeader() == null || retryCfg.retryAfterHeader().isEmpty())
            ? "retry-after"
            : retryCfg.retryAfterHeader().toLowerCase(Locale.ROOT);
        Long retryAfterMs = parseRetryAfterMs(norm.get(retryHeader), nowMs);

        boolean isLimited = retryCfg.statusCodes().contains(status);
        if ("github".equals(pid) && status == 403) {
            isLimited = (primaryRemaining != null && primaryRemaining == 0L) || (retryAfterMs != null);
        }

        if (isLimited && retryAfterMs == null) {
            if ("wait_until_reset".equals(retryCfg.strategy()) && primaryResetMs != null) {
                retryAfterMs = primaryResetMs;
            } else {
                retryAfterMs = retryCfg.defaultBackoffMs();
            }
        }

        return new RateLimitResult(
            pid,
            isLimited,
            primaryLimit,
            primaryRemaining,
            primaryResetMs,
            primaryResetAt,
            isLimited ? retryAfterMs : null,
            retryCfg.strategy(),
            buckets
        );
    }

    private record ResetParsed(Long resetAfterMs, String resetAt) {}

    private static Map<String, String> normalizeHeaders(Map<String, String> headers) {
        Map<String, String> out = new LinkedHashMap<>();
        if (headers == null) {
            return out;
        }
        for (Map.Entry<String, String> entry : headers.entrySet()) {
            if (entry.getKey() != null && entry.getValue() != null) {
                out.put(entry.getKey().toLowerCase(Locale.ROOT), entry.getValue().trim());
            }
        }
        return out;
    }

    private static String getNorm(Map<String, String> norm, String headerName) {
        if (headerName == null || headerName.isEmpty()) {
            return null;
        }
        return norm.get(headerName.toLowerCase(Locale.ROOT));
    }

    private static Double parseFiniteDouble(String val) {
        if (val == null) {
            return null;
        }
        String s = val.trim();
        if (s.isEmpty()) {
            return null;
        }
        char last = s.charAt(s.length() - 1);
        if (last == 'd' || last == 'D' || last == 'f' || last == 'F') {
            return null;
        }
        try {
            double d = Double.parseDouble(s);
            return Double.isFinite(d) ? d : null;
        } catch (NumberFormatException ex) {
            return null;
        }
    }

    static Long parseIntSafe(String val) {
        Double d = parseFiniteDouble(val);
        return d != null ? (long) d.doubleValue() : null;
    }

    static Long parseDurationMs(String val) {
        if (val == null || val.isEmpty()) {
            return null;
        }
        Matcher m = DURATION_PATTERN.matcher(val);
        double total = 0.0;
        boolean matched = false;
        while (m.find()) {
            matched = true;
            double amt = Double.parseDouble(m.group(1));
            String unit = m.group(2).toLowerCase(Locale.ROOT);
            switch (unit) {
                case "ms" -> total += amt;
                case "s" -> total += amt * 1000.0;
                case "m" -> total += amt * 60_000.0;
                case "h" -> total += amt * 3_600_000.0;
                case "d" -> total += amt * 86_400_000.0;
                default -> {}
            }
        }
        return matched ? Math.round(total) : null;
    }

    static Long parseRetryAfterMs(String raw, long nowMs) {
        if (raw == null || raw.trim().isEmpty()) {
            return null;
        }
        Double num = parseFiniteDouble(raw);
        if (num != null) {
            return Math.max(0L, Math.round(num * 1000.0));
        }
        try {
            long targetMs = ZonedDateTime.parse(raw.trim(), DateTimeFormatter.RFC_1123_DATE_TIME)
                .toInstant()
                .toEpochMilli();
            return Math.max(0L, targetMs - nowMs);
        } catch (DateTimeParseException ignored) {
        }
        try {
            long targetMs = OffsetDateTime.parse(raw.trim()).toInstant().toEpochMilli();
            return Math.max(0L, targetMs - nowMs);
        } catch (DateTimeParseException ignored) {
            return null;
        }
    }

    private static ResetParsed parseReset(String raw, String format, long nowMs) {
        if (raw == null || raw.isEmpty() || "none".equals(format)) {
            return new ResetParsed(null, null);
        }
        if ("epoch_milliseconds".equals(format)) {
            Long ms = parseIntSafe(raw);
            if (ms == null) {
                return new ResetParsed(null, null);
            }
            return new ResetParsed(Math.max(0L, ms - nowMs), Instant.ofEpochMilli(ms).toString());
        }
        if ("epoch_seconds".equals(format)) {
            Long sec = parseIntSafe(raw);
            if (sec == null) {
                return new ResetParsed(null, null);
            }
            long targetMs = sec * 1000L;
            return new ResetParsed(Math.max(0L, targetMs - nowMs), Instant.ofEpochMilli(targetMs).toString());
        }
        if ("delta_seconds".equals(format)) {
            Long sec = parseIntSafe(raw);
            if (sec == null) {
                return new ResetParsed(null, null);
            }
            long ms = Math.max(0L, sec * 1000L);
            return new ResetParsed(ms, Instant.ofEpochMilli(nowMs + ms).toString());
        }
        if ("rfc3339".equals(format)) {
            try {
                Instant instant = OffsetDateTime.parse(raw.trim()).toInstant();
                long targetMs = instant.toEpochMilli();
                return new ResetParsed(Math.max(0L, targetMs - nowMs), instant.toString());
            } catch (DateTimeParseException ex) {
                return new ResetParsed(null, null);
            }
        }
        if ("duration_string".equals(format)) {
            Long ms = parseDurationMs(raw);
            if (ms == null) {
                return new ResetParsed(null, null);
            }
            return new ResetParsed(ms, Instant.ofEpochMilli(nowMs + ms).toString());
        }
        return new ResetParsed(null, null);
    }
}
