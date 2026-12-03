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
