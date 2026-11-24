using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using OpenRateLimitRegistry;

namespace OpenRateLimitRegistry.Cli;

internal sealed record ParityCase(
    [property: JsonPropertyName("isLimited")] bool IsLimited,
    [property: JsonPropertyName("limit")] long? Limit,
    [property: JsonPropertyName("remaining")] long? Remaining,
    [property: JsonPropertyName("retryAfterMs")] long? RetryAfterMs,
    [property: JsonPropertyName("resetAfterMs")] long? ResetAfterMs
);

public static class Program
{
    public static int Main(string[] args)
    {
        if (args.Length == 0)
        {
            PrintUsage();
            return 1;
        }

        string cmd = args[0];
        if (cmd == "--test")
        {
            return RunSelfTests();
        }

        if (cmd == "--parity")
        {
            long nowMs = args.Length > 1
                ? long.Parse(args[1], CultureInfo.InvariantCulture)
                : 1795443500000L;
            RunParity(nowMs);
            return 0;
        }

        if (cmd == "--version")
        {
            Console.WriteLine($"open-ratelimit {RateLimitParser.Version}");
            return 0;
        }

        if (cmd == "list")
        {
            foreach (var pid in RateLimitParser.ListProviders())
            {
                Console.WriteLine(pid);
            }
            return 0;
        }

        if (cmd == "show" && args.Length > 1)
        {
            var spec = RateLimitParser.GetProvider(args[1]);
            if (spec is null)
            {
                Console.Error.WriteLine($"Unknown provider: {args[1]}");
                return 1;
            }
            Console.WriteLine(JsonSerializer.Serialize(spec, new JsonSerializerOptions { WriteIndented = true }));
            return 0;
        }

        if (cmd == "inspect")
        {
            return RunInspect(args[1..]);
        }

        PrintUsage();
        return 1;
    }

    private static void RunParity(long nowMs)
    {
        var map = new Dictionary<string, List<ParityCase>>();
        foreach (var pid in RateLimitParser.ListProviders())
        {
            var spec = RateLimitParser.GetProvider(pid)!;
            var list = new List<ParityCase>(spec.Examples.Count);
            foreach (var ex in spec.Examples)
            {
                var res = RateLimitParser.ParseRateLimit(pid, ex.Headers, ex.Status, nowMs);
                list.Add(new ParityCase(
                    res.IsLimited,
                    res.Limit,
                    res.Remaining,
                    res.RetryAfterMs,
                    res.ResetAfterMs
                ));
            }
            map[pid] = list;
        }
        Console.WriteLine(JsonSerializer.Serialize(map));
    }

    private static int RunInspect(string[] args)
    {
        string? provider = null;
        int? statusOverride = null;
        string? filePath = null;
        bool asJson = false;

        for (int i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--provider" when i + 1 < args.Length:
                    provider = args[++i];
                    break;
                case "--status" when i + 1 < args.Length:
                    statusOverride = int.Parse(args[++i], CultureInfo.InvariantCulture);
                    break;
                case "--file" when i + 1 < args.Length:
                    filePath = args[++i];
                    break;
                case "--json":
                    asJson = true;
                    break;
            }
        }

        string raw = filePath is not null ? File.ReadAllText(filePath) : Console.In.ReadToEnd();
        var (detectedStatus, headers) = RateLimitParser.ParseHttpHeadersText(raw);
        int status = statusOverride ?? detectedStatus;
        var result = RateLimitParser.ParseRateLimit(provider, headers, status);

        if (asJson)
        {
            Console.WriteLine(JsonSerializer.Serialize(result, new JsonSerializerOptions { WriteIndented = true }));
        }
        else
        {
            Console.WriteLine($"Provider   : {result.Provider ?? "unknown"}");
            Console.WriteLine($"Limited    : {(result.IsLimited ? "YES" : "no")} (HTTP {status})");
            Console.WriteLine($"Quota      : {result.Remaining?.ToString(CultureInfo.InvariantCulture) ?? "null"} / {result.Limit?.ToString(CultureInfo.InvariantCulture) ?? "null"}");
            if (result.ResetAt is not null)
            {
                Console.WriteLine($"Reset At   : {result.ResetAt} ({result.ResetAfterMs} ms)");
            }
            if (result.RetryAfterMs is not null)
            {
                Console.WriteLine($"Retry After: {result.RetryAfterMs} ms ({result.Strategy})");
            }
        }
        return 0;
    }

    private static int RunSelfTests()
    {
        int failures = 0;
        int assertions = 0;

        void Check(bool condition, string message)
        {
            assertions++;
            if (!condition)
            {
                failures++;
                Console.Error.WriteLine($"FAIL: {message}");
            }
        }

        var providers = RateLimitParser.ListProviders();
        Check(providers.Count >= 30, $"Expected >= 30 providers, got {providers.Count}");

        int exampleCount = 0;
        foreach (var pid in providers)
        {
            var spec = RateLimitParser.GetProvider(pid);
            Check(spec is not null, $"Provider {pid} returned null spec");
            if (spec is null) continue;

            for (int idx = 0; idx < spec.Examples.Count; idx++)
            {
                exampleCount++;
                var ex = spec.Examples[idx];
                var res = RateLimitParser.ParseRateLimit(pid, ex.Headers, ex.Status, 1795443500000L);
                var exp = ex.Expected;

                Check(res.IsLimited == exp.IsLimited,
                    $"{pid}[{idx}] ({ex.Description}): IsLimited expected {exp.IsLimited}, got {res.IsLimited}");
                Check(res.Limit == exp.Limit,
                    $"{pid}[{idx}] ({ex.Description}): Limit expected {exp.Limit}, got {res.Limit}");
                Check(res.Remaining == exp.Remaining,
                    $"{pid}[{idx}] ({ex.Description}): Remaining expected {exp.Remaining}, got {res.Remaining}");
                Check(res.RetryAfterMs == exp.RetryAfterMs,
                    $"{pid}[{idx}] ({ex.Description}): RetryAfterMs expected {exp.RetryAfterMs}, got {res.RetryAfterMs}");
            }
        }

        // RFC 9110 HTTP-date Retry-After
        long httpDateNowMs = 1795442400000L; // 2026-11-23T14:00:00Z
        var slackRes = RateLimitParser.ParseRateLimit(
            "slack",
            new Dictionary<string, string> { ["Retry-After"] = "Mon, 23 Nov 2026 14:00:10 GMT" },
            status: 429,
            nowMs: httpDateNowMs
        );
        Check(slackRes.IsLimited, "HTTP-date Retry-After: expected IsLimited=true");
        Check(slackRes.RetryAfterMs == 10000L, $"HTTP-date Retry-After: expected 10000, got {slackRes.RetryAfterMs}");

        // Proactive RateLimitTracker & ComputeBackoffMs
        long clock = 1795443500000L;
        var tracker = new RateLimitTracker(() => clock);
        tracker.Update(
            "github",
            new Dictionary<string, string>
            {
                ["x-ratelimit-limit"] = "5000",
                ["x-ratelimit-remaining"] = "0",
                ["x-ratelimit-reset"] = "1795443520"
            },
            status: 200
        );
        Check(tracker.GetDelayMs("github", minRemaining: 1) == 20000L, "Tracker initial delay should be 20000ms");
        clock += 5000L;
        Check(tracker.GetDelayMs("github", minRemaining: 1) == 15000L, "Tracker delay after 5s should be 15000ms");
        Check(tracker.Snapshot().ContainsKey("github"), "Tracker snapshot should contain github");
        tracker.Clear("github");
        Check(tracker.GetDelayMs("github") == 0L, "Tracker delay after Clear should be 0ms");

        Check(RateLimitParser.ComputeBackoffMs(2, baseMs: 1000, maxMs: 10000, jitter: "none") == 4000L,
            "ComputeBackoffMs(2, 1000, 10000, none) should be 4000");
        Check(RateLimitParser.ComputeBackoffMs(2, baseMs: 1000, maxMs: 10000, jitter: "equal", rng: () => 0.5) == 3000L,
            "ComputeBackoffMs equal jitter with rng=0.5 should be 3000");
        Check(RateLimitParser.ComputeBackoffMs(2, baseMs: 1000, maxMs: 10000, jitter: "full", rng: () => 0.25) == 1000L,
            "ComputeBackoffMs full jitter with rng=0.25 should be 1000");

        // ParseHttpHeadersText & DetectProvider
        string rawCurl = "HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n{}";
        var (parsedStatus, parsedHeaders) = RateLimitParser.ParseHttpHeadersText(rawCurl);
        Check(parsedStatus == 429, $"ParseHttpHeadersText status expected 429, got {parsedStatus}");
        Check(RateLimitParser.DetectProvider(parsedHeaders) == "anthropic", "DetectProvider expected anthropic");
        var autoRes = RateLimitParser.ParseRateLimit(null, parsedHeaders, parsedStatus, 1795443500000L);
        Check(autoRes.IsLimited && autoRes.RetryAfterMs == 12000L, "Auto-detected anthropic 429 expected 12000ms");

        // GitHub 403 non-rate-limit vs rate-limit check
        var ghPerm403 = RateLimitParser.ParseRateLimit(
            "github",
            new Dictionary<string, string> { ["x-ratelimit-limit"] = "5000", ["x-ratelimit-remaining"] = "4999" },
            status: 403,
            nowMs: 1795443500000L
        );
        Check(!ghPerm403.IsLimited, "GitHub 403 with remaining > 0 and no retry-after must not be limited");

        if (failures > 0)
        {
            Console.Error.WriteLine($"Self-test FAILED: {failures} failure(s) out of {assertions} assertions.");
            return 1;
        }

        Console.WriteLine($"OK: Verified {providers.Count} providers ({exampleCount} examples, {assertions} assertions).");
        return 0;
    }

    private static void PrintUsage()
    {
        Console.WriteLine("Usage: OpenRateLimitRegistry.Cli [--test | --parity [nowMs] | list | show <id> | inspect [--json]]");
    }
}
