package ratelimit

import (
	"testing"
	"time"
)

func ptrEqual(a, b *int64) bool {
	if a == nil && b == nil {
		return true
	}
	if a == nil || b == nil {
		return false
	}
	return *a == *b
}

func fmtPtr(p *int64) any {
	if p == nil {
		return nil
	}
	return *p
}

func TestAllRegistryExamples(t *testing.T) {
	providers := ListProviders()
	if len(providers) < 30 {
		t.Fatalf("expected at least 30 providers, got %d", len(providers))
	}

	const nowMs int64 = 1795443500000
	for _, pid := range providers {
		spec := GetProvider(pid)
		if spec == nil {
			t.Fatalf("GetProvider(%q) returned nil", pid)
		}
		for _, ex := range spec.Examples {
			res := ParseRateLimit(pid, ex.Headers, ex.Status, nowMs)
			if res.IsLimited != ex.Expected.IsLimited {
				t.Errorf("%s (%s): IsLimited = %v, want %v", pid, ex.Description, res.IsLimited, ex.Expected.IsLimited)
			}
			if !ptrEqual(res.Limit, ex.Expected.Limit) {
				t.Errorf("%s (%s): Limit = %v, want %v", pid, ex.Description, fmtPtr(res.Limit), fmtPtr(ex.Expected.Limit))
			}
			if !ptrEqual(res.Remaining, ex.Expected.Remaining) {
				t.Errorf("%s (%s): Remaining = %v, want %v", pid, ex.Description, fmtPtr(res.Remaining), fmtPtr(ex.Expected.Remaining))
			}
			if !ptrEqual(res.RetryAfterMs, ex.Expected.RetryAfterMs) {
				t.Errorf("%s (%s): RetryAfterMs = %v, want %v", pid, ex.Description, fmtPtr(res.RetryAfterMs), fmtPtr(ex.Expected.RetryAfterMs))
			}
		}
	}
}

func TestRFC9110HTTPDateRetryAfter(t *testing.T) {
	base, err := time.Parse(time.RFC3339, "2026-11-23T14:00:00Z")
	if err != nil {
		t.Fatalf("failed to parse base time: %v", err)
	}
	nowMs := base.UTC().UnixMilli()

	cases := []struct {
		name   string
		header string
		wantMs int64
	}{
		{"IMF-fixdate", "Mon, 23 Nov 2026 14:00:10 GMT", 10000},
		{"RFC850", "Monday, 23-Nov-26 14:00:10 GMT", 10000},
		{"ANSIC", "Mon Nov 23 14:00:10 2026", 10000},
	}

	for _, tc := range cases {
		res := ParseRateLimit("slack", map[string]string{"Retry-After": tc.header}, 429, nowMs)
		if !res.IsLimited {
			t.Errorf("%s: expected IsLimited=true", tc.name)
		}
		if res.RetryAfterMs == nil || *res.RetryAfterMs != tc.wantMs {
			t.Errorf("%s: RetryAfterMs = %v, want %d", tc.name, fmtPtr(res.RetryAfterMs), tc.wantMs)
		}
	}
}

func TestDurationsRFC3339OffsetsAndEdgeCases(t *testing.T) {
	const nowMs int64 = 1795442400000 // 2026-11-23T14:00:00Z

	// Duration string parsing: 2m59.56s = 120000 + 59560 = 179560ms
	resDur := ParseRateLimit("openai", map[string]string{
		"x-ratelimit-limit-requests":     "100",
		"x-ratelimit-remaining-requests": "50",
		"x-ratelimit-reset-requests":     "2m59.56s",
	}, 200, nowMs)
	if resDur.ResetAfterMs == nil || *resDur.ResetAfterMs != 179560 {
		t.Fatalf("ResetAfterMs = %v, want 179560", fmtPtr(resDur.ResetAfterMs))
	}

	// RFC 3339 offset (+02:00): 16:00:15+02:00 == 14:00:15Z -> +15000ms
	resOffset := ParseRateLimit("anthropic", map[string]string{
		"anthropic-ratelimit-requests-limit":     "1000",
		"anthropic-ratelimit-requests-remaining": "999",
		"anthropic-ratelimit-requests-reset":     "2026-11-23T16:00:15+02:00",
	}, 200, nowMs)
	if resOffset.ResetAfterMs == nil || *resOffset.ResetAfterMs != 15000 {
		t.Fatalf("RFC3339 offset ResetAfterMs = %v, want 15000", fmtPtr(resOffset.ResetAfterMs))
	}

	// IETF structured headers word boundary check (other=99 must not match r=)
	resIETF := ParseRateLimit("ietf-ratelimit", map[string]string{
		"RateLimit-Policy": `"default";other=99;q=100;w=60`,
		"RateLimit":        `"default";other=99;r=42;t=18`,
	}, 200, nowMs)
	if resIETF.Remaining == nil || *resIETF.Remaining != 42 {
		t.Fatalf("IETF Remaining = %v, want 42", fmtPtr(resIETF.Remaining))
	}
	if resIETF.Limit == nil || *resIETF.Limit != 100 {
		t.Fatalf("IETF Limit = %v, want 100", fmtPtr(resIETF.Limit))
	}

	// GitHub 403 non-rate-limited permission error (remaining > 0, no retry-after)
	resGH := ParseRateLimit("github", map[string]string{
		"x-ratelimit-limit":     "5000",
		"x-ratelimit-remaining": "4999",
		"x-ratelimit-reset":     "1795443600",
	}, 403, nowMs)
	if resGH.IsLimited {
		t.Fatalf("expected non-ratelimit GitHub 403 to have IsLimited=false")
	}
}

func TestRateLimitTrackerAndComputeBackoffMs(t *testing.T) {
	now := int64(1795443500000)
	tracker := NewRateLimitTracker(func() int64 { return now })

	tracker.Update("github", map[string]string{
		"x-ratelimit-limit":     "5000",
		"x-ratelimit-remaining": "0",
		"x-ratelimit-reset":     "1795443520",
	}, 200, "")

	if delay := tracker.GetDelayMs("github", 1); delay != 20000 {
		t.Fatalf("GetDelayMs = %d, want 20000", delay)
	}
	now += 5000
	if delay := tracker.GetDelayMs("github", 1); delay != 15000 {
		t.Fatalf("GetDelayMs after 5s = %d, want 15000", delay)
	}
	if len(tracker.Snapshot()) != 1 {
		t.Fatalf("Snapshot length = %d, want 1", len(tracker.Snapshot()))
	}
	tracker.Clear("github")
	if delay := tracker.GetDelayMs("github", 1); delay != 0 {
		t.Fatalf("GetDelayMs after Clear = %d, want 0", delay)
	}

	if b := ComputeBackoffMs(2, 1000, 10000, "none", nil); b != 4000 {
		t.Fatalf("ComputeBackoffMs(none) = %d, want 4000", b)
	}
	if b := ComputeBackoffMs(2, 1000, 10000, "equal", func() float64 { return 0.5 }); b != 3000 {
		t.Fatalf("ComputeBackoffMs(equal, 0.5) = %d, want 3000", b)
	}
	if b := ComputeBackoffMs(2, 1000, 10000, "full", func() float64 { return 0.25 }); b != 1000 {
		t.Fatalf("ComputeBackoffMs(full, 0.25) = %d, want 1000", b)
	}
}

func TestParseHTTPHeadersText(t *testing.T) {
	raw := "HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n{}"
	status, headers := ParseHTTPHeadersText(raw)
	if status != 429 {
		t.Fatalf("status = %d, want 429", status)
	}
	if got := DetectProvider(headers); got != "anthropic" {
		t.Fatalf("DetectProvider = %q, want %q", got, "anthropic")
	}
	res := ParseRateLimit("", headers, status, 1795443500000)
	if !res.IsLimited || res.RetryAfterMs == nil || *res.RetryAfterMs != 12000 {
		t.Fatalf("unexpected ParseRateLimit result: %+v", res)
	}
}
