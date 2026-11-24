package dev.ratelimit.registry

import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import kotlin.math.pow
import kotlin.math.roundToLong
import kotlin.random.Random

data class BucketState(
    val name: String,
    val unit: String,
    val limit: Long? = null,
    val remaining: Long? = null,
    val used: Long? = null,
    val resetAfterMs: Long? = null,
    val resetAt: String? = null,
)

data class RateLimitResult(
    val provider: String?,
    val isLimited: Boolean,
    val limit: Long? = null,
    val remaining: Long? = null,
    val resetAfterMs: Long? = null,
    val resetAt: String? = null,
    val retryAfterMs: Long? = null,
    val strategy: String = "exponential_backoff_jitter",
    val buckets: Map<String, BucketState> = emptyMap(),
)

data class ParsedHttpHeaders(
    val status: Int,
    val headers: Map<String, String>,
)

object RateLimitRegistry {
    const val VERSION: String = REGISTRY_VERSION

    private val PROVIDER_MAP: Map<String, ProviderSpec> = PROVIDERS.associateBy { it.id }
    private val DURATION_RE = Regex("(\\d+(?:\\.\\d+)?)(ms|s|m|h|d)", RegexOption.IGNORE_CASE)
    private val HTTP_STATUS_RE = Regex("^HTTP/\\d(?:\\.\\d)?\\s+(\\d{3})\\b", RegexOption.IGNORE_CASE)
    private val IETF_R_RE = Regex("\\br=(\\d+)")
    private val IETF_T_RE = Regex("\\bt=(\\d+)")
    private val IETF_Q_RE = Regex("\\bq=(\\d+)")

    fun listProviders(): List<String> = PROVIDER_MAP.keys.sorted()

    fun getProvider(id: String): ProviderSpec? = PROVIDER_MAP[id.lowercase()]

    fun detectProvider(headers: Map<String, String?>): String? {
        val norm = normalizeHeaders(headers)
        return detectProviderNormalized(norm)
    }

    private fun detectProviderNormalized(norm: Map<String, String>): String? {
        for (spec in PROVIDERS) {
            for (hint in spec.detectHeaders) {
                if (norm.containsKey(hint.lowercase())) {
                    return spec.id
                }
            }
        }
        return null
    }

    private fun normalizeHeaders(headers: Map<String, String?>): Map<String, String> {
        val out = LinkedHashMap<String, String>(headers.size)
        for ((k, v) in headers) {
            if (v != null) {
                out[k.lowercase()] = v.trim()
            }
        }
        return out
    }

    private fun parseDoubleFinite(raw: String?): Double? {
        if (raw == null) return null
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val last = trimmed.last()
        if (last == 'f' || last == 'F' || last == 'd' || last == 'D') return null
        val num = trimmed.toDoubleOrNull() ?: return null
        return if (num.isFinite()) num else null
    }

    private fun parseIntSafe(raw: String?): Long? = parseDoubleFinite(raw)?.toLong()

    private fun parseDurationMs(raw: String): Long? {
        var total = 0.0
        var matched = false
        for (m in DURATION_RE.findAll(raw)) {
            matched = true
            val amt = m.groupValues[1].toDouble()
            when (m.groupValues[2].lowercase()) {
                "ms" -> total += amt
                "s" -> total += amt * 1000.0
                "m" -> total += amt * 60000.0
                "h" -> total += amt * 3600000.0
                "d" -> total += amt * 86400000.0
            }
        }
        return if (matched) total.roundToLong() else null
    }

    private fun parseRetryAfterMs(raw: String?, nowMs: Long): Long? {
        if (raw.isNullOrEmpty()) return null
        val num = parseDoubleFinite(raw)
        if (num != null) {
            return maxOf(0L, (num * 1000.0).roundToLong())
        }
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        return try {
            val parsedMs = ZonedDateTime.parse(trimmed, DateTimeFormatter.RFC_1123_DATE_TIME)
                .toInstant()
                .toEpochMilli()
            maxOf(0L, parsedMs - nowMs)
        } catch (_: DateTimeParseException) {
            try {
                val parsedMs = OffsetDateTime.parse(trimmed).toInstant().toEpochMilli()
                maxOf(0L, parsedMs - nowMs)
            } catch (_: DateTimeParseException) {
                null
            }
        }
    }

    private fun parseReset(raw: String?, format: String, nowMs: Long): Pair<Long?, String?> {
        if (raw.isNullOrEmpty() || format == "none") return Pair(null, null)
        return when (format) {
            "epoch_milliseconds" -> {
                val ms = parseIntSafe(raw) ?: return Pair(null, null)
                Pair(maxOf(0L, ms - nowMs), Instant.ofEpochMilli(ms).toString())
            }
            "epoch_seconds" -> {
                val sec = parseIntSafe(raw) ?: return Pair(null, null)
                val targetMs = sec * 1000L
                Pair(maxOf(0L, targetMs - nowMs), Instant.ofEpochMilli(targetMs).toString())
            }
            "delta_seconds" -> {
                val sec = parseIntSafe(raw) ?: return Pair(null, null)
                val ms = maxOf(0L, sec * 1000L)
                Pair(ms, Instant.ofEpochMilli(nowMs + ms).toString())
            }
            "rfc3339" -> {
                try {
                    val targetMs = OffsetDateTime.parse(raw.trim()).toInstant().toEpochMilli()
                    Pair(maxOf(0L, targetMs - nowMs), Instant.ofEpochMilli(targetMs).toString())
                } catch (_: DateTimeParseException) {
                    Pair(null, null)
                }
            }
            "duration_string" -> {
                val ms = parseDurationMs(raw) ?: return Pair(null, null)
                Pair(ms, Instant.ofEpochMilli(nowMs + ms).toString())
            }
            else -> Pair(null, null)
        }
    }

    fun parseHttpHeadersText(rawText: String): ParsedHttpHeaders {
        var status = 200
        val headers = LinkedHashMap<String, String>()
        for (line in rawText.split(Regex("\\r?\\n"))) {
            val trimmed = line.trim()
            if (trimmed.isEmpty()) {
                if (headers.isNotEmpty()) break
                continue
            }
            val statusMatch = HTTP_STATUS_RE.find(trimmed)
            if (statusMatch != null) {
                status = statusMatch.groupValues[1].toInt()
                continue
            }
            val idx = trimmed.indexOf(':')
            if (idx > 0) {
                headers[trimmed.substring(0, idx).trim().lowercase()] = trimmed.substring(idx + 1).trim()
            }
        }
        return ParsedHttpHeaders(status, headers)
    }

    fun computeBackoffMs(
        attempt: Int,
        baseMs: Long = 1000L,
        maxMs: Long = 60000L,
        jitter: String = "full",
        rng: () -> Double = { Random.nextDouble() },
    ): Long {
        val cap = minOf(maxMs.toDouble(), baseMs.toDouble() * 2.0.pow(maxOf(0, attempt).toDouble()))
        return when (jitter) {
            "none" -> cap.roundToLong()
            "equal" -> (cap / 2.0 + rng() * (cap / 2.0)).roundToLong()
            else -> (rng() * cap).roundToLong()
        }
    }

    fun parseRateLimit(
        provider: String? = null,
        headers: Map<String, String?> = emptyMap(),
        status: Int = 200,
        nowMs: Long = System.currentTimeMillis(),
    ): RateLimitResult {
        val norm = normalizeHeaders(headers)
        val pid = if (!provider.isNullOrEmpty()) provider.lowercase() else detectProviderNormalized(norm)
        val spec = if (pid != null) PROVIDER_MAP[pid] else null

        if (spec == null) {
            val retryMs = parseRetryAfterMs(norm["retry-after"], nowMs)
            val isLimited = status == 429
            return RateLimitResult(
                provider = pid,
                isLimited = isLimited,
                retryAfterMs = if (isLimited) (retryMs ?: 5000L) else null,
                strategy = "exponential_backoff_jitter",
                buckets = emptyMap(),
            )
        }

        val parsedBuckets = LinkedHashMap<String, BucketState>()
        var primaryLimit: Long? = null
        var primaryRemaining: Long? = null
        var primaryResetMs: Long? = null
        var primaryResetAt: String? = null

        for (b in spec.buckets) {
            var limit: Long? = null
            var remaining: Long? = null
            var used: Long? = null
            var resetAfterMs: Long? = null
            var resetAt: String? = null

            when (b.format) {
                "triplet" -> {
                    limit = if (b.limitHeader.isNotEmpty()) parseIntSafe(norm[b.limitHeader.lowercase()]) else null
                    remaining = if (b.remainingHeader.isNotEmpty()) parseIntSafe(norm[b.remainingHeader.lowercase()]) else null
                    if (limit != null && remaining != null) {
                        used = maxOf(0L, limit - remaining)
                    }
                    val resetRaw = if (b.resetHeader.isNotEmpty()) norm[b.resetHeader.lowercase()] else null
                    val resetPair = parseReset(resetRaw, b.resetFormat.ifEmpty { "none" }, nowMs)
                    resetAfterMs = resetPair.first
                    resetAt = resetPair.second
                }
                "ratio" -> {
                    val raw = if (b.ratioHeader.isNotEmpty()) (norm[b.ratioHeader.lowercase()] ?: "") else ""
                    val slashIdx = raw.indexOf('/')
                    if (slashIdx >= 0) {
                        val u = parseIntSafe(raw.substring(0, slashIdx))
                        val l = parseIntSafe(raw.substring(slashIdx + 1))
                        if (u != null && l != null) {
                            used = u
                            limit = l
                            remaining = maxOf(0L, l - u)
                        }
                    }
                }
                "ietf_structured" -> {
                    val rlRaw = if (b.structuredHeader.isNotEmpty()) (norm[b.structuredHeader.lowercase()] ?: "") else ""
                    val polRaw = if (b.policyHeader.isNotEmpty()) (norm[b.policyHeader.lowercase()] ?: "") else ""
                    val rMatch = IETF_R_RE.find(rlRaw)
                    val tMatch = IETF_T_RE.find(rlRaw)
                    val qMatch = IETF_Q_RE.find(polRaw)
                    remaining = rMatch?.groupValues?.get(1)?.toLongOrNull()
                    limit = qMatch?.groupValues?.get(1)?.toLongOrNull()
                    if (limit != null && remaining != null) {
                        used = maxOf(0L, limit - remaining)
                    }
                    if (tMatch != null) {
                        val resetPair = parseReset(tMatch.groupValues[1], "delta_seconds", nowMs)
                        resetAfterMs = resetPair.first
                        resetAt = resetPair.second
                    }
                }
            }

            if (limit != null || remaining != null || resetAfterMs != null) {
                val state = BucketState(
                    name = b.name,
                    unit = b.unit,
                    limit = limit,
                    remaining = remaining,
                    used = used,
                    resetAfterMs = resetAfterMs,
                    resetAt = resetAt,
                )
                parsedBuckets[b.name] = state
                if (primaryLimit == null && limit != null) primaryLimit = limit
                if (primaryRemaining == null && remaining != null) primaryRemaining = remaining
                if (primaryResetMs == null && resetAfterMs != null) {
                    primaryResetMs = resetAfterMs
                    primaryResetAt = resetAt
                }
            }
        }

        val retryCfg = spec.retry
        val retryHeader = retryCfg.retryAfterHeader.ifEmpty { "retry-after" }.lowercase()
        var retryAfterMs = parseRetryAfterMs(norm[retryHeader], nowMs)

        var isLimited = retryCfg.statusCodes.contains(status)
        if (pid == "github" && status == 403) {
            isLimited = (primaryRemaining == 0L) || (retryAfterMs != null)
        }

        if (isLimited && retryAfterMs == null) {
            retryAfterMs = if (retryCfg.strategy == "wait_until_reset" && primaryResetMs != null) {
                primaryResetMs
            } else {
                retryCfg.defaultBackoffMs
            }
        }

        return RateLimitResult(
            provider = pid,
            isLimited = isLimited,
            limit = primaryLimit,
            remaining = primaryRemaining,
            resetAfterMs = primaryResetMs,
            resetAt = primaryResetAt,
            retryAfterMs = if (isLimited) retryAfterMs else null,
            strategy = retryCfg.strategy,
            buckets = parsedBuckets,
        )
    }
}

class RateLimitTracker(
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    private data class Entry(val recordedMs: Long, val result: RateLimitResult)

    private val state = LinkedHashMap<String, Entry>()

    fun update(
        provider: String?,
        headers: Map<String, String?>,
        status: Int = 200,
        key: String? = null,
    ): RateLimitResult {
        val now = clockMs()
        val result = RateLimitRegistry.parseRateLimit(provider, headers, status, now)
        val slot = if (!key.isNullOrEmpty()) key else (result.provider ?: "default")
        state[slot] = Entry(now, result)
        return result
    }

    fun getDelayMs(key: String, minRemaining: Long = 1L): Long {
        val entry = state[key] ?: return 0L
        val elapsed = maxOf(0L, clockMs() - entry.recordedMs)
        val result = entry.result
        if (result.isLimited && result.retryAfterMs != null) {
            return maxOf(0L, result.retryAfterMs - elapsed)
        }
        val remaining = result.remaining
        val resetAfterMs = result.resetAfterMs
        if (remaining != null && remaining < minRemaining && resetAfterMs != null) {
            return maxOf(0L, resetAfterMs - elapsed)
        }
        return 0L
    }

    fun getDelayMs(key: String, minRemaining: Int): Long = getDelayMs(key, minRemaining.toLong())

    fun clear(key: String? = null) {
        if (key == null) {
            state.clear()
        } else {
            state.remove(key)
        }
    }

    fun snapshot(): Map<String, RateLimitResult> = state.mapValues { it.value.result }
}
