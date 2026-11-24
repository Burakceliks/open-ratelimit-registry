using System.Globalization;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace OpenRateLimitRegistry;

public sealed record BucketSpec(
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("unit")] string Unit,
    [property: JsonPropertyName("format")] string Format,
    [property: JsonPropertyName("limit_header")] string? LimitHeader = null,
    [property: JsonPropertyName("remaining_header")] string? RemainingHeader = null,
    [property: JsonPropertyName("reset_header")] string? ResetHeader = null,
    [property: JsonPropertyName("reset_format")] string? ResetFormat = null,
    [property: JsonPropertyName("ratio_header")] string? RatioHeader = null,
    [property: JsonPropertyName("structured_header")] string? StructuredHeader = null,
    [property: JsonPropertyName("policy_header")] string? PolicyHeader = null
);

public sealed record RetrySpec(
    [property: JsonPropertyName("status_codes")] IReadOnlyList<int> StatusCodes,
    [property: JsonPropertyName("retry_after_header")] string? RetryAfterHeader,
    [property: JsonPropertyName("strategy")] string Strategy,
    [property: JsonPropertyName("default_backoff_ms")] long? DefaultBackoffMs = null,
    [property: JsonPropertyName("retry_after_format")] string? RetryAfterFormat = null,
    [property: JsonPropertyName("notes")] string? Notes = null
);

public sealed record ExampleExpectedSpec(
    [property: JsonPropertyName("is_limited")] bool IsLimited,
    [property: JsonPropertyName("limit")] long? Limit = null,
    [property: JsonPropertyName("remaining")] long? Remaining = null,
    [property: JsonPropertyName("retry_after_ms")] long? RetryAfterMs = null
);

public sealed record ExampleSpec(
    [property: JsonPropertyName("description")] string Description,
    [property: JsonPropertyName("status")] int Status,
    [property: JsonPropertyName("headers")] Dictionary<string, string> Headers,
    [property: JsonPropertyName("expected")] ExampleExpectedSpec Expected
);

public sealed record ProviderSpec(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("category")] string Category,
    [property: JsonPropertyName("source_url")] string SourceUrl,
    [property: JsonPropertyName("last_verified")] string? LastVerified,
    [property: JsonPropertyName("detect_headers")] IReadOnlyList<string> DetectHeaders,
    [property: JsonPropertyName("buckets")] IReadOnlyList<BucketSpec> Buckets,
    [property: JsonPropertyName("retry")] RetrySpec Retry,
    [property: JsonPropertyName("examples")] IReadOnlyList<ExampleSpec> Examples
);

public sealed record RateLimitBucketState
{
    [JsonPropertyName("name")]
    public string Name { get; init; } = "";

    [JsonPropertyName("unit")]
    public string Unit { get; init; } = "";

    [JsonPropertyName("limit")]
    public long? Limit { get; set; }

    [JsonPropertyName("remaining")]
    public long? Remaining { get; set; }

    [JsonPropertyName("used")]
    public long? Used { get; set; }

    [JsonPropertyName("resetAfterMs")]
    public long? ResetAfterMs { get; set; }

    [JsonPropertyName("resetAt")]
    public string? ResetAt { get; set; }
}

public sealed record RateLimitResult(
    [property: JsonPropertyName("provider")] string? Provider,
    [property: JsonPropertyName("isLimited")] bool IsLimited,
    [property: JsonPropertyName("limit")] long? Limit = null,
    [property: JsonPropertyName("remaining")] long? Remaining = null,
    [property: JsonPropertyName("resetAfterMs")] long? ResetAfterMs = null,
    [property: JsonPropertyName("resetAt")] string? ResetAt = null,
    [property: JsonPropertyName("retryAfterMs")] long? RetryAfterMs = null,
    [property: JsonPropertyName("strategy")] string Strategy = "exponential_backoff_jitter",
    IReadOnlyDictionary<string, RateLimitBucketState>? Buckets = null
)
{
    [JsonPropertyName("buckets")]
    public IReadOnlyDictionary<string, RateLimitBucketState> Buckets { get; init; } =
        Buckets ?? new Dictionary<string, RateLimitBucketState>();
}

public static class RateLimitParser
{
    public const string Version = "3.0.0";

    private static readonly Regex DurationRegex = new(
        @"(\d+(?:\.\d+)?)(ms|s|m|h|d)",
        RegexOptions.IgnoreCase | RegexOptions.Compiled | RegexOptions.CultureInvariant
    );

    private static readonly Regex IetfRemainingRegex = new(
        @"\br=(\d+)",
        RegexOptions.Compiled | RegexOptions.CultureInvariant
    );

    private static readonly Regex IetfResetRegex = new(
        @"\bt=(\d+)",
        RegexOptions.Compiled | RegexOptions.CultureInvariant
    );

    private static readonly Regex IetfQuotaRegex = new(
        @"\bq=(\d+)",
        RegexOptions.Compiled | RegexOptions.CultureInvariant
    );

    private static readonly Regex HttpStatusRegex = new(
        @"^HTTP/\d(?:\.\d)?\s+(\d{3})\b",
        RegexOptions.IgnoreCase | RegexOptions.Compiled | RegexOptions.CultureInvariant
    );

    private static readonly IReadOnlyDictionary<string, ProviderSpec> Registry;
    private static readonly IReadOnlyList<string> SortedProviderIds;

    static RateLimitParser()
    {
        var asm = typeof(RateLimitParser).Assembly;
        var resourceName = asm.GetManifestResourceNames()
            .FirstOrDefault(n => n.EndsWith("registry.json", StringComparison.Ordinal))
            ?? throw new InvalidOperationException("Embedded resource registry.json not found.");

        using var stream = asm.GetManifestResourceStream(resourceName)
            ?? throw new InvalidOperationException("Unable to open embedded registry.json stream.");

        using var doc = JsonDocument.Parse(stream);
        var providersElement = doc.RootElement.GetProperty("providers");
        var dict = new Dictionary<string, ProviderSpec>(StringComparer.Ordinal);

        foreach (var prop in providersElement.EnumerateObject())
        {
            var spec = prop.Value.Deserialize<ProviderSpec>();
            if (spec is not null)
            {
                dict[prop.Name.ToLowerInvariant()] = spec;
            }
        }

        var sortedIds = dict.Keys.OrderBy(k => k, StringComparer.Ordinal).ToList();
        Registry = dict;
        SortedProviderIds = sortedIds;
    }

    public static IReadOnlyList<string> ListProviders() => SortedProviderIds;

    public static ProviderSpec? GetProvider(string providerId)
    {
        if (string.IsNullOrEmpty(providerId))
        {
            return null;
        }
        return Registry.TryGetValue(providerId.ToLowerInvariant(), out var spec) ? spec : null;
    }

    public static string? DetectProvider(IEnumerable<KeyValuePair<string, string>>? headers)
    {
        var norm = NormalizeHeaders(headers);
        foreach (var pid in SortedProviderIds)
        {
            var spec = Registry[pid];
            foreach (var hint in spec.DetectHeaders)
            {
                if (norm.ContainsKey(hint.ToLowerInvariant()))
                {
                    return pid;
                }
            }
        }
        return null;
    }

    public static (int Status, Dictionary<string, string> Headers) ParseHttpHeadersText(string rawText)
    {
        int status = 200;
        var headers = new Dictionary<string, string>(StringComparer.Ordinal);
        if (string.IsNullOrEmpty(rawText))
        {
            return (status, headers);
        }

        var lines = rawText.Split(["\r\n", "\n"], StringSplitOptions.None);
        foreach (var line in lines)
        {
            var trimmed = line.Trim();
            if (trimmed.Length == 0)
            {
                if (headers.Count > 0)
                {
                    break;
                }
                continue;
            }

            var statusMatch = HttpStatusRegex.Match(trimmed);
            if (statusMatch.Success)
            {
                status = int.Parse(statusMatch.Groups[1].Value, CultureInfo.InvariantCulture);
                continue;
            }

            int idx = trimmed.IndexOf(':');
            if (idx > 0)
            {
                var key = trimmed[..idx].Trim().ToLowerInvariant();
                var val = trimmed[(idx + 1)..].Trim();
                headers[key] = val;
            }
        }

        return (status, headers);
    }

    public static long ComputeBackoffMs(
        int attempt,
        long baseMs = 1000,
        long maxMs = 60_000,
        string jitter = "full",
        Func<double>? rng = null
    )
    {
        var nextRandom = rng ?? (() => Random.Shared.NextDouble());
        double cap = Math.Min((double)maxMs, baseMs * Math.Pow(2.0, Math.Max(0, attempt)));
        if (string.Equals(jitter, "none", StringComparison.Ordinal))
        {
            return (long)Math.Round(cap, MidpointRounding.AwayFromZero);
        }
        if (string.Equals(jitter, "equal", StringComparison.Ordinal))
        {
            return (long)Math.Round((cap / 2.0) + (nextRandom() * (cap / 2.0)), MidpointRounding.AwayFromZero);
        }
        return (long)Math.Round(nextRandom() * cap, MidpointRounding.AwayFromZero);
    }

    public static RateLimitResult ParseRateLimit(
        string? provider,
        IEnumerable<KeyValuePair<string, string>>? headers,
        int status = 200,
        long? nowMs = null
    )
    {
        var norm = NormalizeHeaders(headers);
        long now = nowMs ?? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        string? pid = !string.IsNullOrEmpty(provider)
            ? provider.ToLowerInvariant()
            : DetectProvider(norm);
        ProviderSpec? spec = pid is not null && Registry.TryGetValue(pid, out var found) ? found : null;

        if (spec is null)
        {
            long? retryMs = ParseRetryAfterMs(norm.GetValueOrDefault("retry-after"), now);
            bool unknownLimited = status == 429;
            return new RateLimitResult(
                Provider: pid,
                IsLimited: unknownLimited,
                RetryAfterMs: unknownLimited ? (retryMs ?? 5000L) : null,
                Strategy: "exponential_backoff_jitter",
                Buckets: new Dictionary<string, RateLimitBucketState>()
            );
        }

        var parsedBuckets = new Dictionary<string, RateLimitBucketState>(StringComparer.Ordinal);
        long? primaryLimit = null;
        long? primaryRemaining = null;
        long? primaryResetMs = null;
        string? primaryResetAt = null;

        foreach (var b in spec.Buckets)
        {
            var state = new RateLimitBucketState
            {
                Name = b.Name,
                Unit = b.Unit
            };

            if (string.Equals(b.Format, "triplet", StringComparison.Ordinal))
            {
                state.Limit = ParseIntSafe(GetNormHeader(norm, b.LimitHeader));
                state.Remaining = ParseIntSafe(GetNormHeader(norm, b.RemainingHeader));
                if (state.Limit is not null && state.Remaining is not null)
                {
                    state.Used = Math.Max(0L, state.Limit.Value - state.Remaining.Value);
                }
                var (resetAfterMs, resetAt) = ParseReset(
                    GetNormHeader(norm, b.ResetHeader),
                    string.IsNullOrEmpty(b.ResetFormat) ? "none" : b.ResetFormat,
                    now
                );
                state.ResetAfterMs = resetAfterMs;
                state.ResetAt = resetAt;
            }
            else if (string.Equals(b.Format, "ratio", StringComparison.Ordinal))
            {
                string rawRatio = GetNormHeader(norm, b.RatioHeader) ?? "";
                int slashIdx = rawRatio.IndexOf('/');
                if (slashIdx >= 0)
                {
                    long? used = ParseIntSafe(rawRatio[..slashIdx]);
                    long? limit = ParseIntSafe(rawRatio[(slashIdx + 1)..]);
                    if (used is not null && limit is not null)
                    {
                        state.Used = used;
                        state.Limit = limit;
                        state.Remaining = Math.Max(0L, limit.Value - used.Value);
                    }
                }
            }
            else if (string.Equals(b.Format, "ietf_structured", StringComparison.Ordinal))
            {
                string rlRaw = GetNormHeader(norm, b.StructuredHeader) ?? "";
                string polRaw = GetNormHeader(norm, b.PolicyHeader) ?? "";

                var rMatch = IetfRemainingRegex.Match(rlRaw);
                var tMatch = IetfResetRegex.Match(rlRaw);
                var qMatch = IetfQuotaRegex.Match(polRaw);

                state.Remaining = rMatch.Success ? ParseIntSafe(rMatch.Groups[1].Value) : null;
                state.Limit = qMatch.Success ? ParseIntSafe(qMatch.Groups[1].Value) : null;
                if (state.Limit is not null && state.Remaining is not null)
                {
                    state.Used = Math.Max(0L, state.Limit.Value - state.Remaining.Value);
                }
                if (tMatch.Success)
                {
                    var (resetAfterMs, resetAt) = ParseReset(tMatch.Groups[1].Value, "delta_seconds", now);
                    state.ResetAfterMs = resetAfterMs;
                    state.ResetAt = resetAt;
                }
            }

            if (state.Limit is not null || state.Remaining is not null || state.ResetAfterMs is not null)
            {
                parsedBuckets[b.Name] = state;
                if (primaryLimit is null && state.Limit is not null)
                {
                    primaryLimit = state.Limit;
                }
                if (primaryRemaining is null && state.Remaining is not null)
                {
                    primaryRemaining = state.Remaining;
                }
                if (primaryResetMs is null && state.ResetAfterMs is not null)
                {
                    primaryResetMs = state.ResetAfterMs;
                    primaryResetAt = state.ResetAt;
                }
            }
        }

        var retryCfg = spec.Retry;
        string retryHeader = (string.IsNullOrEmpty(retryCfg.RetryAfterHeader) ? "retry-after" : retryCfg.RetryAfterHeader)
            .ToLowerInvariant();
        long? retryAfterMs = ParseRetryAfterMs(norm.GetValueOrDefault(retryHeader), now);

        bool isLimited = retryCfg.StatusCodes.Contains(status);
        if (string.Equals(pid, "github", StringComparison.Ordinal) && status == 403)
        {
            isLimited = (primaryRemaining == 0L) || (retryAfterMs is not null);
        }

        if (isLimited && retryAfterMs is null)
        {
            if (string.Equals(retryCfg.Strategy, "wait_until_reset", StringComparison.Ordinal) && primaryResetMs is not null)
            {
                retryAfterMs = primaryResetMs;
            }
            else
            {
                retryAfterMs = retryCfg.DefaultBackoffMs ?? 1000L;
            }
        }

        return new RateLimitResult(
            Provider: pid,
            IsLimited: isLimited,
            Limit: primaryLimit,
            Remaining: primaryRemaining,
            ResetAfterMs: primaryResetMs,
            ResetAt: primaryResetAt,
            RetryAfterMs: isLimited ? retryAfterMs : null,
            Strategy: retryCfg.Strategy,
            Buckets: parsedBuckets
        );
    }

    private static Dictionary<string, string> NormalizeHeaders(IEnumerable<KeyValuePair<string, string>>? headers)
    {
        var norm = new Dictionary<string, string>(StringComparer.Ordinal);
        if (headers is null)
        {
            return norm;
        }
        foreach (var kv in headers)
        {
            if (kv.Key is not null && kv.Value is not null)
            {
                norm[kv.Key.ToLowerInvariant()] = kv.Value.Trim();
            }
        }
        return norm;
    }

    private static string? GetNormHeader(Dictionary<string, string> norm, string? headerName)
    {
        if (string.IsNullOrEmpty(headerName))
        {
            return null;
        }
        return norm.GetValueOrDefault(headerName.ToLowerInvariant());
    }

    internal static long? ParseIntSafe(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return null;
        }
        if (double.TryParse(value.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out double d) &&
            double.IsFinite(d))
        {
            return (long)d;
        }
        return null;
    }

    internal static long? ParseDurationMs(string? value)
    {
        if (string.IsNullOrEmpty(value))
        {
            return null;
        }
        double totalMs = 0.0;
        bool matched = false;
        foreach (Match m in DurationRegex.Matches(value))
        {
            matched = true;
            double amount = double.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture);
            string unit = m.Groups[2].Value.ToLowerInvariant();
            totalMs += unit switch
            {
                "ms" => amount,
                "s" => amount * 1000.0,
                "m" => amount * 60_000.0,
                "h" => amount * 3_600_000.0,
                "d" => amount * 86_400_000.0,
                _ => 0.0
            };
        }
        return matched ? (long)Math.Round(totalMs, MidpointRounding.AwayFromZero) : null;
    }

    internal static long? ParseRetryAfterMs(string? raw, long nowMs)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }
        if (double.TryParse(raw.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out double num) &&
            double.IsFinite(num))
        {
            return Math.Max(0L, (long)Math.Round(num * 1000.0, MidpointRounding.AwayFromZero));
        }
        if (DateTimeOffset.TryParse(
                raw.Trim(),
                CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                out var dto))
        {
            long targetMs = dto.ToUnixTimeMilliseconds();
            return Math.Max(0L, targetMs - nowMs);
        }
        return null;
    }

    internal static (long? ResetAfterMs, string? ResetAt) ParseReset(string? raw, string resetFormat, long nowMs)
    {
        if (string.IsNullOrEmpty(raw) || string.Equals(resetFormat, "none", StringComparison.Ordinal))
        {
            return (null, null);
        }

        if (string.Equals(resetFormat, "epoch_milliseconds", StringComparison.Ordinal))
        {
            long? ms = ParseIntSafe(raw);
            if (ms is null)
            {
                return (null, null);
            }
            return (Math.Max(0L, ms.Value - nowMs), FormatIsoUtc(ms.Value));
        }

        if (string.Equals(resetFormat, "epoch_seconds", StringComparison.Ordinal))
        {
            long? sec = ParseIntSafe(raw);
            if (sec is null)
            {
                return (null, null);
            }
            long targetMs = sec.Value * 1000L;
            return (Math.Max(0L, targetMs - nowMs), FormatIsoUtc(targetMs));
        }

        if (string.Equals(resetFormat, "delta_seconds", StringComparison.Ordinal))
        {
            long? sec = ParseIntSafe(raw);
            if (sec is null)
            {
                return (null, null);
            }
            long ms = Math.Max(0L, sec.Value * 1000L);
            return (ms, FormatIsoUtc(nowMs + ms));
        }

        if (string.Equals(resetFormat, "rfc3339", StringComparison.Ordinal))
        {
            if (raw.Length >= 10 && raw.Contains('-') &&
                DateTimeOffset.TryParse(
                    raw.Trim(),
                    CultureInfo.InvariantCulture,
                    DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                    out var dto))
            {
                long targetMs = dto.ToUnixTimeMilliseconds();
                return (Math.Max(0L, targetMs - nowMs), FormatIsoUtc(targetMs));
            }
            return (null, null);
        }

        if (string.Equals(resetFormat, "duration_string", StringComparison.Ordinal))
        {
            long? ms = ParseDurationMs(raw);
            if (ms is null)
            {
                return (null, null);
            }
            return (ms.Value, FormatIsoUtc(nowMs + ms.Value));
        }

        return (null, null);
    }

    private static string FormatIsoUtc(long epochMs)
    {
        var utc = DateTimeOffset.FromUnixTimeMilliseconds(epochMs).UtcDateTime;
        return utc.Millisecond == 0
            ? utc.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture)
            : utc.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture);
    }
}

public sealed class RateLimitTracker
{
    private readonly Func<long> _clockMs;
    private readonly Dictionary<string, (long RecordedMs, RateLimitResult Result)> _state = new(StringComparer.Ordinal);

    public RateLimitTracker(Func<long>? clockMs = null)
    {
        _clockMs = clockMs ?? (() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
    }

    public RateLimitResult Update(
        string? provider,
        IEnumerable<KeyValuePair<string, string>>? headers,
        int status = 200,
        string? key = null
    )
    {
        long now = _clockMs();
        var result = RateLimitParser.ParseRateLimit(provider, headers, status, now);
        string slot = key ?? result.Provider ?? "default";
        _state[slot] = (now, result);
        return result;
    }

    public long GetDelayMs(string key, long minRemaining = 1)
    {
        if (!_state.TryGetValue(key, out var entry))
        {
            return 0L;
        }
        long elapsed = Math.Max(0L, _clockMs() - entry.RecordedMs);
        var result = entry.Result;
        if (result.IsLimited && result.RetryAfterMs is not null)
        {
            return Math.Max(0L, result.RetryAfterMs.Value - elapsed);
        }
        if (result.Remaining is not null && result.Remaining.Value < minRemaining && result.ResetAfterMs is not null)
        {
            return Math.Max(0L, result.ResetAfterMs.Value - elapsed);
        }
        return 0L;
    }

    public void Clear(string? key = null)
    {
        if (key is null)
        {
            _state.Clear();
        }
        else
        {
            _state.Remove(key);
        }
    }

    public IReadOnlyDictionary<string, RateLimitResult> Snapshot()
    {
        var copy = new Dictionary<string, RateLimitResult>(_state.Count, StringComparer.Ordinal);
        foreach (var (k, v) in _state)
        {
            copy[k] = v.Result;
        }
        return copy;
    }
}
