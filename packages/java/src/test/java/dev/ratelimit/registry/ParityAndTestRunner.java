package dev.ratelimit.registry;

import java.util.Map;
import java.util.Objects;

public final class ParityAndTestRunner {
    private static int assertions = 0;
    private static int failures = 0;

    private ParityAndTestRunner() {}

    public static void main(String[] args) {
        if (args.length > 0 && "--parity".equals(args[0])) {
            long nowMs = args.length > 1 ? Long.parseLong(args[1]) : 1795443500000L;
            runParity(nowMs);
            return;
        }
        if (args.length > 0 && "--test".equals(args[0])) {
            int code = runTests();
            System.exit(code);
            return;
        }
        System.err.println("Usage: ParityAndTestRunner [--test | --parity [nowMs]]");
        System.exit(1);
    }

    private static void check(boolean condition, String msg) {
        assertions++;
        if (!condition) {
            failures++;
            System.err.println("FAIL: " + msg);
        }
    }

    private static int runTests() {
        assertions = 0;
        failures = 0;

        check(RegistryData.PROVIDERS.size() >= 30, "Expected >= 30 providers, got " + RegistryData.PROVIDERS.size());
        check(RateLimitRegistry.listProviders().size() == RegistryData.PROVIDERS.size(),
            "listProviders() size mismatch");

        int examplesChecked = 0;
        for (RegistryData.ProviderSpec spec : RegistryData.PROVIDERS) {
            check(RateLimitRegistry.getProvider(spec.id()) != null, "getProvider null for " + spec.id());
            for (int idx = 0; idx < spec.examples().size(); idx++) {
                examplesChecked++;
                RegistryData.ExampleSpec ex = spec.examples().get(idx);
                RateLimitResult res = RateLimitRegistry.parseRateLimit(
                    spec.id(),
                    ex.headers(),
                    ex.status(),
                    1795443500000L
                );
                String prefix = spec.id() + "[" + idx + "] (" + ex.description() + "): ";
                check(res.isLimited() == ex.expectedIsLimited(),
                    prefix + "isLimited expected " + ex.expectedIsLimited() + ", got " + res.isLimited());
                check(Objects.equals(res.limit(), ex.expectedLimit()),
                    prefix + "limit expected " + ex.expectedLimit() + ", got " + res.limit());
                check(Objects.equals(res.remaining(), ex.expectedRemaining()),
                    prefix + "remaining expected " + ex.expectedRemaining() + ", got " + res.remaining());
                check(Objects.equals(res.retryAfterMs(), ex.expectedRetryAfterMs()),
                    prefix + "retryAfterMs expected " + ex.expectedRetryAfterMs() + ", got " + res.retryAfterMs());
            }
        }

        // RFC 9110 HTTP-date Retry-After
        long httpDateNowMs = 1795442400000L; // 2026-11-23T14:00:00Z
        RateLimitResult slackRes = RateLimitRegistry.parseRateLimit(
            "slack",
            Map.of("Retry-After", "Mon, 23 Nov 2026 14:00:10 GMT"),
            429,
            httpDateNowMs
        );
        check(slackRes.isLimited(), "HTTP-date Retry-After should be limited");
        check(Objects.equals(slackRes.retryAfterMs(), 10000L),
            "HTTP-date Retry-After expected 10000, got " + slackRes.retryAfterMs());

        // RateLimitTracker & computeBackoffMs
        long[] now = new long[] { 1795443500000L };
        RateLimitTracker tracker = new RateLimitTracker(() -> now[0]);
        tracker.update(
            "github",
            Map.of(
                "x-ratelimit-limit", "5000",
                "x-ratelimit-remaining", "0",
                "x-ratelimit-reset", "1795443520"
            ),
            200
        );
        check(tracker.getDelayMs("github", 1L) == 20000L, "Tracker initial delay expected 20000");
        now[0] += 5000L;
        check(tracker.getDelayMs("github", 1L) == 15000L, "Tracker delay after 5s expected 15000");
        check(tracker.snapshot().containsKey("github"), "Tracker snapshot should contain github");
        tracker.clear("github");
        check(tracker.getDelayMs("github") == 0L, "Tracker delay after clear expected 0");

        check(RateLimitRegistry.computeBackoffMs(2, 1000L, 10000L, "none") == 4000L,
            "computeBackoffMs none expected 4000");
        check(RateLimitRegistry.computeBackoffMs(2, 1000L, 10000L, "equal", () -> 0.5) == 3000L,
            "computeBackoffMs equal expected 3000");
        check(RateLimitRegistry.computeBackoffMs(2, 1000L, 10000L, "full", () -> 0.25) == 1000L,
            "computeBackoffMs full expected 1000");

        // parseHttpHeadersText & detectProvider
        String rawCurl = "HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n{}";
        ParsedHttpHeaders parsed = RateLimitRegistry.parseHttpHeadersText(rawCurl);
        check(parsed.status() == 429, "parseHttpHeadersText status expected 429, got " + parsed.status());
        check("anthropic".equals(RateLimitRegistry.detectProvider(parsed.headers())),
            "detectProvider expected anthropic");
        RateLimitResult autoRes = RateLimitRegistry.parseRateLimit(null, parsed.headers(), parsed.status(), 1795443500000L);
        check(autoRes.isLimited() && Objects.equals(autoRes.retryAfterMs(), 12000L),
            "Auto-detected anthropic 429 expected 12000ms");

        // GitHub 403 non-rate-limited check
        RateLimitResult ghPerm403 = RateLimitRegistry.parseRateLimit(
            "github",
            Map.of("x-ratelimit-limit", "5000", "x-ratelimit-remaining", "4999"),
            403,
            1795443500000L
        );
        check(!ghPerm403.isLimited(), "GitHub 403 with remaining > 0 and no retry-after must not be limited");

        if (failures > 0) {
            System.err.println("Self-test FAILED: " + failures + " failure(s) out of " + assertions + " assertions.");
            return 1;
        }
        System.out.println("OK: Verified " + RegistryData.PROVIDERS.size() + " providers ("
            + examplesChecked + " examples, " + assertions + " assertions).");
        return 0;
    }

    private static void runParity(long nowMs) {
        StringBuilder sb = new StringBuilder(4096);
        sb.append('{');
        boolean firstProvider = true;
        for (String pid : RateLimitRegistry.listProviders()) {
            RegistryData.ProviderSpec spec = RateLimitRegistry.getProvider(pid);
            if (!firstProvider) {
                sb.append(',');
            }
            firstProvider = false;
            sb.append('"').append(escapeJson(pid)).append("\":[");
            for (int i = 0; i < spec.examples().size(); i++) {
                if (i > 0) {
                    sb.append(',');
                }
                RegistryData.ExampleSpec ex = spec.examples().get(i);
                RateLimitResult res = RateLimitRegistry.parseRateLimit(pid, ex.headers(), ex.status(), nowMs);
                sb.append("{\"isLimited\":").append(res.isLimited())
                  .append(",\"limit\":").append(formatNullableLong(res.limit()))
                  .append(",\"remaining\":").append(formatNullableLong(res.remaining()))
                  .append(",\"retryAfterMs\":").append(formatNullableLong(res.retryAfterMs()))
                  .append(",\"resetAfterMs\":").append(formatNullableLong(res.resetAfterMs()))
                  .append('}');
            }
            sb.append(']');
        }
        sb.append('}');
        System.out.println(sb);
    }

    private static String formatNullableLong(Long val) {
        return val == null ? "null" : val.toString();
    }

    private static String escapeJson(String s) {
        return s.replace("\\", "\\\\").replace("\"", "\\\"");
    }
}
