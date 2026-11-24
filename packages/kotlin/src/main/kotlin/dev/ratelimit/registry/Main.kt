package dev.ratelimit.registry

import kotlin.system.exitProcess

private fun escapeJson(s: String): String {
    val sb = StringBuilder(s.length + 2)
    sb.append('"')
    for (ch in s) {
        when (ch) {
            '"' -> sb.append("\\\"")
            '\\' -> sb.append("\\\\")
            '\b' -> sb.append("\\b")
            '\u000C' -> sb.append("\\f")
            '\n' -> sb.append("\\n")
            '\r' -> sb.append("\\r")
            '\t' -> sb.append("\\t")
            else -> if (ch.code < 0x20) {
                sb.append("\\u%04x".format(ch.code))
            } else {
                sb.append(ch)
            }
        }
    }
    sb.append('"')
    return sb.toString()
}

private fun assertEq(actual: Any?, expected: Any?, message: String) {
    if (actual != expected) {
        System.err.println("ASSERTION FAILED: $message (expected=$expected, actual=$actual)")
        exitProcess(1)
    }
}

private fun runTests() {
    val providers = RateLimitRegistry.listProviders()
    assertEq(providers.size >= 30, true, "Expected at least 30 providers")
    assertEq(providers.size, PROVIDERS.size, "Provider list count matches PROVIDERS")

    val nowMs = 1795443500000L
    var checkedExamples = 0
    for (spec in PROVIDERS) {
        for ((idx, ex) in spec.examples.withIndex()) {
            val res = RateLimitRegistry.parseRateLimit(spec.id, ex.headers, ex.status, nowMs)
            assertEq(res.isLimited, ex.expectedIsLimited, "${spec.id}[$idx] isLimited")
            assertEq(res.limit, ex.expectedLimit, "${spec.id}[$idx] limit")
            assertEq(res.remaining, ex.expectedRemaining, "${spec.id}[$idx] remaining")
            assertEq(res.retryAfterMs, ex.expectedRetryAfterMs, "${spec.id}[$idx] retryAfterMs")
            checkedExamples++
        }
    }

    // RFC 9110 HTTP-date Retry-After: 2026-11-23T14:00:10Z = 1795442410000
    val httpDateRes = RateLimitRegistry.parseRateLimit(
        provider = "slack",
        headers = mapOf("Retry-After" to "Mon, 23 Nov 2026 14:00:10 GMT"),
        status = 429,
        nowMs = 1795442400000L,
    )
    assertEq(httpDateRes.isLimited, true, "HTTP-date Retry-After isLimited")
    assertEq(httpDateRes.retryAfterMs, 10000L, "HTTP-date Retry-After retryAfterMs")

    // GitHub 403 special rule (non-rate-limit 403 when remaining > 0 and no retry-after)
    val ghForbidden = RateLimitRegistry.parseRateLimit(
        provider = "github",
        headers = mapOf("x-ratelimit-limit" to "5000", "x-ratelimit-remaining" to "4999"),
        status = 403,
        nowMs = nowMs,
    )
    assertEq(ghForbidden.isLimited, false, "GitHub 403 permission error isLimited")
    assertEq(ghForbidden.retryAfterMs, null, "GitHub 403 permission error retryAfterMs")

    // Proactive RateLimitTracker & computeBackoffMs
    var clock = 1795443500000L
    val tracker = RateLimitTracker { clock }
    tracker.update(
        provider = "github",
        headers = mapOf(
            "x-ratelimit-limit" to "5000",
            "x-ratelimit-remaining" to "0",
            "x-ratelimit-reset" to "1795443520",
        ),
        status = 200,
    )
    assertEq(tracker.getDelayMs("github", minRemaining = 1), 20000L, "Tracker initial delay")
    clock += 5000L
    assertEq(tracker.getDelayMs("github", minRemaining = 1), 15000L, "Tracker elapsed delay")
    tracker.clear("github")
    assertEq(tracker.getDelayMs("github", minRemaining = 1), 0L, "Tracker cleared delay")

    assertEq(
        RateLimitRegistry.computeBackoffMs(2, baseMs = 1000L, maxMs = 10000L, jitter = "none"),
        4000L,
        "computeBackoffMs none jitter",
    )
    assertEq(
        RateLimitRegistry.computeBackoffMs(2, baseMs = 1000L, maxMs = 10000L, jitter = "equal", rng = { 0.5 }),
        3000L,
        "computeBackoffMs equal jitter",
    )
    assertEq(
        RateLimitRegistry.computeBackoffMs(2, baseMs = 1000L, maxMs = 10000L, jitter = "full", rng = { 0.25 }),
        1000L,
        "computeBackoffMs full jitter",
    )

    // Raw curl HTTP headers parsing + auto-detection
    val rawCurl = "HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n{}"
    val (status, parsedHeaders) = RateLimitRegistry.parseHttpHeadersText(rawCurl)
    assertEq(status, 429, "parseHttpHeadersText status")
    assertEq(RateLimitRegistry.detectProvider(parsedHeaders), "anthropic", "detectProvider anthropic")
    val detectedRes = RateLimitRegistry.parseRateLimit(null, parsedHeaders, status, nowMs)
    assertEq(detectedRes.isLimited, true, "detected anthropic isLimited")
    assertEq(detectedRes.retryAfterMs, 12000L, "detected anthropic retryAfterMs")

    println("Kotlin SDK tests passed (${PROVIDERS.size} providers, $checkedExamples examples).")
}

private fun runParity(nowMs: Long) {
    val sortedSpecs = PROVIDERS.sortedBy { it.id }
    val sb = StringBuilder(4096)
    sb.append('{')
    for ((pIdx, spec) in sortedSpecs.withIndex()) {
        if (pIdx > 0) sb.append(',')
        sb.append(escapeJson(spec.id)).append(":[")
        for ((eIdx, ex) in spec.examples.withIndex()) {
            if (eIdx > 0) sb.append(',')
            val res = RateLimitRegistry.parseRateLimit(spec.id, ex.headers, ex.status, nowMs)
            sb.append("{\"isLimited\":").append(res.isLimited)
                .append(",\"limit\":").append(res.limit?.toString() ?: "null")
                .append(",\"remaining\":").append(res.remaining?.toString() ?: "null")
                .append(",\"retryAfterMs\":").append(res.retryAfterMs?.toString() ?: "null")
                .append(",\"resetAfterMs\":").append(res.resetAfterMs?.toString() ?: "null")
                .append('}')
        }
        sb.append(']')
    }
    sb.append('}')
    println(sb.toString())
}

fun main(args: Array<String>) {
    when (args.firstOrNull()) {
        "--test" -> runTests()
        "--parity" -> {
            val nowMs = args.getOrNull(1)?.toLongOrNull() ?: 1795443500000L
            runParity(nowMs)
        }
        else -> {
            System.err.println("Usage: java -jar ratelimit-kt.jar [--test | --parity [nowMs]]")
            exitProcess(1)
        }
    }
}
