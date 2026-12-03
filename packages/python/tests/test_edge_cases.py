import pathlib, sys, unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "packages" / "python"))

from open_ratelimit_registry import parse_rate_limit


class TestParserEdgeCases(unittest.TestCase):
    def test_case_insensitive_header_lookup(self):
        now_ms = 1795443500000
        mixed = {"X-RateLimit-Limit": "5000", "x-RATELIMIT-Remaining": "42", "X-RATELIMIT-RESET": "1795443560"}
        lower = {k.lower(): v for k, v in mixed.items()}
        r1 = parse_rate_limit("github", mixed, status=200, now_ms=now_ms)
        r2 = parse_rate_limit("github", lower, status=200, now_ms=now_ms)
        self.assertEqual((r1.limit, r1.remaining, r1.retry_after_ms), (r2.limit, r2.remaining, r2.retry_after_ms))
        self.assertEqual(r1.limit, 5000)
        self.assertEqual(r1.remaining, 42)

    def test_retry_after_http_date_and_delta_seconds(self):
        now_ms = 1795442400000
        r_date = parse_rate_limit("slack", {"Retry-After": "Mon, 23 Nov 2026 14:00:30 GMT"}, status=429, now_ms=now_ms)
        self.assertTrue(r_date.is_limited)
        self.assertEqual(r_date.retry_after_ms, 30000)
        r_sec = parse_rate_limit("slack", {"retry-after": "12"}, status=429, now_ms=now_ms)
        self.assertEqual(r_sec.retry_after_ms, 12000)
        r_bad = parse_rate_limit("slack", {"Retry-After": "not-a-date"}, status=429, now_ms=now_ms)
        self.assertTrue(r_bad.is_limited)

    def test_ietf_ratelimit_structured_headers(self):
        import json
        reg = json.loads((ROOT / "packages" / "python" / "open_ratelimit_registry" / "registry.json").read_text(encoding="utf-8"))
        spec = reg["providers"]["ietf-ratelimit"]
        self.assertGreaterEqual(len(spec["examples"]), 1)
        for ex in spec["examples"]:
            res = parse_rate_limit("ietf-ratelimit", ex["headers"], status=ex["status"], now_ms=1795443500000)
            self.assertEqual(res.is_limited, ex["expected"]["is_limited"])
            self.assertEqual(res.remaining, ex["expected"].get("remaining"))

    def test_non_numeric_duration_reset_headers(self):
        now_ms = 1795443500000
        res = parse_rate_limit("openai", {"x-ratelimit-limit-requests": "60", "x-ratelimit-remaining-requests": "0", "x-ratelimit-reset-requests": "1m30s"}, status=429, now_ms=now_ms)
        self.assertTrue(res.is_limited)
        self.assertEqual(res.limit, 60)
        self.assertEqual(res.remaining, 0)
