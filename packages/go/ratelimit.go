package ratelimit

import (
	_ "embed"
	"encoding/json"
	"math"
	"math/rand"
	"net/http"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Version is the Open RateLimit Registry specification version bundled in this package.
const Version = "3.0.0"

//go:embed registry.json
var registryJSON []byte

// BucketSpec describes a single rate-limit bucket definition for a provider.
type BucketSpec struct {
	Name             string `json:"name"`
	Unit             string `json:"unit"`
	Format           string `json:"format"`
	LimitHeader      string `json:"limit_header"`
	RemainingHeader  string `json:"remaining_header"`
	ResetHeader      string `json:"reset_header"`
	ResetFormat      string `json:"reset_format"`
	RatioHeader      string `json:"ratio_header"`
	StructuredHeader string `json:"structured_header"`
	PolicyHeader     string `json:"policy_header"`
}

// RetrySpec describes retry status codes, header names, and fallback backoff policy.
type RetrySpec struct {
	StatusCodes      []int  `json:"status_codes"`
	RetryAfterHeader string `json:"retry_after_header"`
	RetryAfterFormat string `json:"retry_after_format"`
	Strategy         string `json:"strategy"`
	DefaultBackoffMs *int64 `json:"default_backoff_ms"`
	Notes            string `json:"notes"`
}

// ExpectedSpec holds expected test assertions for a provider example.
type ExpectedSpec struct {
	IsLimited    bool   `json:"is_limited"`
	Limit        *int64 `json:"limit"`
	Remaining    *int64 `json:"remaining"`
	RetryAfterMs *int64 `json:"retry_after_ms"`
}

// ExampleSpec represents a documented HTTP response example for a provider.
type ExampleSpec struct {
	Description string            `json:"description"`
	Status      int               `json:"status"`
	Headers     map[string]string `json:"headers"`
	Expected    ExpectedSpec      `json:"expected"`
}

// ProviderSpec holds the complete rate-limit specification for an API provider.
type ProviderSpec struct {
	ID            string        `json:"id"`
	Name          string        `json:"name"`
	Category      string        `json:"category"`
	SourceURL     string        `json:"source_url"`
	LastVerified  string        `json:"last_verified"`
	DetectHeaders []string      `json:"detect_headers"`
	Buckets       []BucketSpec  `json:"buckets"`
	Retry         RetrySpec     `json:"retry"`
	Examples      []ExampleSpec `json:"examples"`
}

// BucketState contains parsed quota values for a single rate-limit bucket.
type BucketState struct {
	Name         string  `json:"name"`
	Unit         string  `json:"unit"`
	Limit        *int64  `json:"limit"`
	Remaining    *int64  `json:"remaining"`
	Used         *int64  `json:"used"`
	ResetAfterMs *int64  `json:"resetAfterMs"`
	ResetAt      *string `json:"resetAt"`
}

// RateLimitResult contains normalized rate-limit state parsed from HTTP response headers.
type RateLimitResult struct {
	Provider     string                 `json:"provider"`
	IsLimited    bool                   `json:"isLimited"`
	Limit        *int64                 `json:"limit"`
	Remaining    *int64                 `json:"remaining"`
	ResetAfterMs *int64                 `json:"resetAfterMs"`
	ResetAt      *string                `json:"resetAt"`
	RetryAfterMs *int64                 `json:"retryAfterMs"`
	Strategy     string                 `json:"strategy"`
	Buckets      map[string]BucketState `json:"buckets"`
}

type registryBundle struct {
	Version   string                  `json:"version"`
	Providers map[string]ProviderSpec `json:"providers"`
}

var (
	registryMap map[string]ProviderSpec
	providerIDs []string

	durationRe   = regexp.MustCompile(`(?i)(\d+(?:\.\d+)?)(ms|s|m|h|d)`)
	ietfRRe      = regexp.MustCompile(`\br=(\d+)`)
	ietfTRe      = regexp.MustCompile(`\bt=(\d+)`)
	ietfQRe      = regexp.MustCompile(`\bq=(\d+)`)
	httpStatusRe = regexp.MustCompile(`(?i)^HTTP/\d(?:\.\d)?\s+(\d{3})\b`)
)

func init() {
	var bundle registryBundle
	if err := json.Unmarshal(registryJSON, &bundle); err != nil {
		panic("open-ratelimit-registry: failed to unmarshal embedded registry.json: " + err.Error())
	}
	registryMap = bundle.Providers
	providerIDs = make([]string, 0, len(registryMap))
	for id := range registryMap {
		providerIDs = append(providerIDs, id)
	}
	sort.Strings(providerIDs)
}

func int64Ptr(v int64) *int64    { return &v }
func stringPtr(v string) *string { return &v }

func maxInt64(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}

// ListProviders returns all registered provider IDs in sorted order.
func ListProviders() []string {
	out := make([]string, len(providerIDs))
	copy(out, providerIDs)
	return out
}

// GetProvider returns a copy of the ProviderSpec for id (case-insensitive), or nil if unknown.
func GetProvider(id string) *ProviderSpec {
	spec, ok := registryMap[strings.ToLower(id)]
	if !ok {
		return nil
	}
	cp := spec
	return &cp
}

func normalizeHeaders(headers map[string]string) map[string]string {
	norm := make(map[string]string, len(headers))
	for k, v := range headers {
		norm[strings.ToLower(k)] = strings.TrimSpace(v)
	}
	return norm
}

func parseIntSafe(val string) *int64 {
	s := strings.TrimSpace(val)
	if s == "" {
		return nil
	}
	if n, err := strconv.ParseInt(s, 10, 64); err == nil {
		return int64Ptr(n)
	}
	f, err := strconv.ParseFloat(s, 64)
	if err != nil || math.IsNaN(f) || math.IsInf(f, 0) {
		return nil
	}
	return int64Ptr(int64(f))
}

func parseDurationMs(val string) *int64 {
	matches := durationRe.FindAllStringSubmatch(val, -1)
	if len(matches) == 0 {
		return nil
	}
	total := 0.0
	for _, m := range matches {
		amt, err := strconv.ParseFloat(m[1], 64)
		if err != nil || math.IsNaN(amt) || math.IsInf(amt, 0) {
			continue
		}
		switch strings.ToLower(m[2]) {
		case "ms":
			total += amt
		case "s":
			total += amt * 1000.0
		case "m":
			total += amt * 60000.0
		case "h":
			total += amt * 3600000.0
		case "d":
			total += amt * 86400000.0
		}
	}
	return int64Ptr(int64(math.Round(total)))
}

func parseHTTPDateMs(raw string) (int64, bool) {
	if t, err := http.ParseTime(raw); err == nil {
		return t.UTC().UnixMilli(), true
	}
	for _, layout := range []string{time.RFC1123, time.RFC1123Z} {
		if t, err := time.Parse(layout, raw); err == nil {
			return t.UTC().UnixMilli(), true
		}
	}
	return 0, false
}

func parseRetryAfterMs(raw string, nowMs int64) *int64 {
	s := strings.TrimSpace(raw)
	if s == "" {
		return nil
	}
	if num, err := strconv.ParseFloat(s, 64); err == nil && !math.IsNaN(num) && !math.IsInf(num, 0) {
		ms := int64(math.Round(num * 1000.0))
		return int64Ptr(maxInt64(0, ms))
	}
	if targetMs, ok := parseHTTPDateMs(s); ok {
		return int64Ptr(maxInt64(0, targetMs-nowMs))
	}
	return nil
}

func formatISO8601UTC(epochMs int64) string {
	t := time.UnixMilli(epochMs).UTC()
	if epochMs%1000 == 0 {
		return t.Format("2006-01-02T15:04:05Z")
	}
	return t.Format("2006-01-02T15:04:05.000Z")
}

func parseRFC3339Ms(raw string) (int64, bool) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return 0, false
	}
	// Normalize lowercase 't' or space separator and lowercase 'z' for ISO-8601 compatibility.
	norm := s
	if len(norm) >= 19 && (norm[10] == 't' || norm[10] == ' ') {
		norm = norm[:10] + "T" + norm[11:]
	}
	if strings.HasSuffix(norm, "z") {
		norm = norm[:len(norm)-1] + "Z"
	}
	if t, err := time.Parse(time.RFC3339Nano, norm); err == nil {
		return t.UTC().UnixMilli(), true
	}
	return 0, false
}

func parseReset(raw string, format string, nowMs int64) (*int64, *string) {
	s := strings.TrimSpace(raw)
	if s == "" || format == "" || format == "none" {
		return nil, nil
	}
	switch format {
	case "epoch_milliseconds":
		ms := parseIntSafe(s)
		if ms == nil {
			return nil, nil
		}
		iso := formatISO8601UTC(*ms)
		return int64Ptr(maxInt64(0, *ms-nowMs)), stringPtr(iso)
	case "epoch_seconds":
		sec := parseIntSafe(s)
		if sec == nil {
			return nil, nil
		}
		targetMs := *sec * 1000
		iso := formatISO8601UTC(targetMs)
		return int64Ptr(maxInt64(0, targetMs-nowMs)), stringPtr(iso)
	case "delta_seconds":
		sec := parseIntSafe(s)
		if sec == nil {
			return nil, nil
		}
		ms := maxInt64(0, *sec*1000)
		iso := formatISO8601UTC(nowMs + ms)
		return int64Ptr(ms), stringPtr(iso)
	case "rfc3339":
		targetMs, ok := parseRFC3339Ms(s)
		if !ok {
			return nil, nil
		}
		iso := formatISO8601UTC(targetMs)
		return int64Ptr(maxInt64(0, targetMs-nowMs)), stringPtr(iso)
	case "duration_string":
		ms := parseDurationMs(s)
		if ms == nil {
			return nil, nil
		}
		iso := formatISO8601UTC(nowMs + *ms)
		return ms, stringPtr(iso)
	default:
		return nil, nil
	}
}

func detectProviderNorm(norm map[string]string) string {
	for _, pid := range providerIDs {
		spec := registryMap[pid]
		for _, hint := range spec.DetectHeaders {
			if _, ok := norm[strings.ToLower(hint)]; ok {
				return pid
			}
		}
	}
	return ""
}

// DetectProvider identifies the provider ID from HTTP response headers, or returns "" if unknown.
func DetectProvider(headers map[string]string) string {
	return detectProviderNorm(normalizeHeaders(headers))
}

// ParseHTTPHeadersText parses raw HTTP response header text (such as `curl -si` output)
// into an HTTP status code and normalized lowercase header map.
func ParseHTTPHeadersText(raw string) (int, map[string]string) {
	status := 200
	headers := make(map[string]string)
	for _, line := range strings.Split(raw, "\n") {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" {
			if len(headers) > 0 {
				break
			}
			continue
		}
		if m := httpStatusRe.FindStringSubmatch(trimmed); m != nil {
			if code, err := strconv.Atoi(m[1]); err == nil {
				status = code
			}
			continue
		}
		if idx := strings.IndexByte(trimmed, ':'); idx > 0 {
			k := strings.ToLower(strings.TrimSpace(trimmed[:idx]))
			v := strings.TrimSpace(trimmed[idx+1:])
			headers[k] = v
		}
	}
	return status, headers
}

// ComputeBackoffMs computes exponential backoff delay in milliseconds with "full", "equal", or "none" jitter.
func ComputeBackoffMs(attempt int, baseMs int64, maxMs int64, jitter string, rng func() float64) int64 {
	if baseMs <= 0 {
		baseMs = 1000
	}
	if maxMs <= 0 {
		maxMs = 60000
	}
	if jitter == "" {
		jitter = "full"
	}
	if rng == nil {
		rng = rand.Float64
	}
	exp := 0
	if attempt > 0 {
		exp = attempt
	}
	capVal := math.Min(float64(maxMs), float64(baseMs)*math.Pow(2.0, float64(exp)))
	switch jitter {
	case "none":
		return int64(math.Round(capVal))
	case "equal":
		return int64(math.Round(capVal/2.0 + rng()*(capVal/2.0)))
	default:
		return int64(math.Round(rng() * capVal))
	}
}

func lookupHeader(norm map[string]string, headerName string) string {
	if headerName == "" {
		return ""
	}
	return norm[strings.ToLower(headerName)]
}

// ParseRateLimit parses HTTP status and response headers into a normalized RateLimitResult.
// Pass provider="" to auto-detect the provider from response headers.
func ParseRateLimit(provider string, headers map[string]string, status int, nowMs int64) RateLimitResult {
	norm := normalizeHeaders(headers)
	var pid string
	if provider != "" {
		pid = strings.ToLower(provider)
	} else {
		pid = detectProviderNorm(norm)
	}

	spec, hasSpec := registryMap[pid]
	if pid == "" || !hasSpec {
		retryMs := parseRetryAfterMs(norm["retry-after"], nowMs)
		isLimited := status == 429
		var finalRetry *int64
		if isLimited {
			if retryMs != nil {
				finalRetry = retryMs
			} else {
				finalRetry = int64Ptr(5000)
			}
		}
		return RateLimitResult{
			Provider:     pid,
			IsLimited:    isLimited,
			RetryAfterMs: finalRetry,
			Strategy:     "exponential_backoff_jitter",
			Buckets:      map[string]BucketState{},
		}
	}

	buckets := make(map[string]BucketState)
	var primaryLimit *int64
	var primaryRemaining *int64
	var primaryResetMs *int64
	var primaryResetAt *string

	for _, b := range spec.Buckets {
		state := BucketState{
			Name: b.Name,
			Unit: b.Unit,
		}

		switch b.Format {
		case "triplet":
			state.Limit = parseIntSafe(lookupHeader(norm, b.LimitHeader))
			state.Remaining = parseIntSafe(lookupHeader(norm, b.RemainingHeader))
			if state.Limit != nil && state.Remaining != nil {
				state.Used = int64Ptr(maxInt64(0, *state.Limit-*state.Remaining))
			}
			resetFmt := b.ResetFormat
			if resetFmt == "" {
				resetFmt = "none"
			}
			state.ResetAfterMs, state.ResetAt = parseReset(lookupHeader(norm, b.ResetHeader), resetFmt, nowMs)

		case "ratio":
			rawRatio := lookupHeader(norm, b.RatioHeader)
			if uStr, lStr, ok := strings.Cut(rawRatio, "/"); ok {
				used := parseIntSafe(uStr)
				limit := parseIntSafe(lStr)
				if used != nil && limit != nil {
					state.Used = used
					state.Limit = limit
					state.Remaining = int64Ptr(maxInt64(0, *limit-*used))
				}
			}

		case "ietf_structured":
			rlRaw := lookupHeader(norm, b.StructuredHeader)
			polRaw := lookupHeader(norm, b.PolicyHeader)
			if m := ietfRRe.FindStringSubmatch(rlRaw); m != nil {
				state.Remaining = parseIntSafe(m[1])
			}
			if m := ietfQRe.FindStringSubmatch(polRaw); m != nil {
				state.Limit = parseIntSafe(m[1])
			}
			if state.Limit != nil && state.Remaining != nil {
				state.Used = int64Ptr(maxInt64(0, *state.Limit-*state.Remaining))
			}
			if m := ietfTRe.FindStringSubmatch(rlRaw); m != nil {
				state.ResetAfterMs, state.ResetAt = parseReset(m[1], "delta_seconds", nowMs)
			}
		}

		if state.Limit != nil || state.Remaining != nil || state.ResetAfterMs != nil {
			buckets[b.Name] = state
			if primaryLimit == nil && state.Limit != nil {
				primaryLimit = state.Limit
			}
			if primaryRemaining == nil && state.Remaining != nil {
				primaryRemaining = state.Remaining
			}
			if primaryResetMs == nil && state.ResetAfterMs != nil {
				primaryResetMs = state.ResetAfterMs
				primaryResetAt = state.ResetAt
			}
		}
	}

	retryCfg := spec.Retry
	retryHeader := "retry-after"
	if retryCfg.RetryAfterHeader != "" {
		retryHeader = strings.ToLower(retryCfg.RetryAfterHeader)
	}
	retryAfterMs := parseRetryAfterMs(norm[retryHeader], nowMs)

	isLimited := false
	for _, code := range retryCfg.StatusCodes {
		if status == code {
			isLimited = true
			break
		}
	}
	if pid == "github" && status == 403 {
		isLimited = (primaryRemaining != nil && *primaryRemaining == 0) || (retryAfterMs != nil)
	}

	if isLimited && retryAfterMs == nil {
		if retryCfg.Strategy == "wait_until_reset" && primaryResetMs != nil {
			retryAfterMs = primaryResetMs
		} else if retryCfg.DefaultBackoffMs != nil {
			retryAfterMs = int64Ptr(*retryCfg.DefaultBackoffMs)
		} else {
			retryAfterMs = int64Ptr(1000)
		}
	}

	var finalRetry *int64
	if isLimited {
		finalRetry = retryAfterMs
	}

	return RateLimitResult{
		Provider:     pid,
		IsLimited:    isLimited,
		Limit:        primaryLimit,
		Remaining:    primaryRemaining,
		ResetAfterMs: primaryResetMs,
		ResetAt:      primaryResetAt,
		RetryAfterMs: finalRetry,
		Strategy:     retryCfg.Strategy,
		Buckets:      buckets,
	}
}

type trackerEntry struct {
	recordedMs int64
	result     RateLimitResult
}

// RateLimitTracker tracks proactive rate-limit delays across providers and API keys in memory.
type RateLimitTracker struct {
	mu      sync.RWMutex
	clockMs func() int64
	state   map[string]trackerEntry
}

// NewRateLimitTracker creates a new RateLimitTracker using clockMs (or UTC system clock if nil).
func NewRateLimitTracker(clockMs func() int64) *RateLimitTracker {
	if clockMs == nil {
		clockMs = func() int64 { return time.Now().UTC().UnixMilli() }
	}
	return &RateLimitTracker{
		clockMs: clockMs,
		state:   make(map[string]trackerEntry),
	}
}

func (t *RateLimitTracker) now() int64 {
	if t.clockMs != nil {
		return t.clockMs()
	}
	return time.Now().UTC().UnixMilli()
}

// Update parses response headers and records the latest rate-limit state under key
// (falling back to the detected provider ID or "default" when key is empty).
func (t *RateLimitTracker) Update(provider string, headers map[string]string, status int, key string) RateLimitResult {
	now := t.now()
	res := ParseRateLimit(provider, headers, status, now)
	slot := key
	if slot == "" {
		slot = res.Provider
	}
	if slot == "" {
		slot = "default"
	}
	t.mu.Lock()
	if t.state == nil {
		t.state = make(map[string]trackerEntry)
	}
	t.state[slot] = trackerEntry{recordedMs: now, result: res}
	t.mu.Unlock()
	return res
}

// GetDelayMs returns the recommended wait duration in milliseconds before issuing the next request for key.
func (t *RateLimitTracker) GetDelayMs(key string, minRemaining int64) int64 {
	t.mu.RLock()
	entry, ok := t.state[key]
	t.mu.RUnlock()
	if !ok {
		return 0
	}
	elapsed := maxInt64(0, t.now()-entry.recordedMs)
	res := entry.result
	if res.IsLimited && res.RetryAfterMs != nil {
		return maxInt64(0, *res.RetryAfterMs-elapsed)
	}
	if res.Remaining != nil && *res.Remaining < minRemaining && res.ResetAfterMs != nil {
		return maxInt64(0, *res.ResetAfterMs-elapsed)
	}
	return 0
}

// Clear removes stored state for key, or clears all tracked entries if key is empty.
func (t *RateLimitTracker) Clear(key string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.state == nil {
		return
	}
	if key == "" {
		t.state = make(map[string]trackerEntry)
	} else {
		delete(t.state, key)
	}
}

// Snapshot returns a shallow copy of all currently tracked RateLimitResult entries.
func (t *RateLimitTracker) Snapshot() map[string]RateLimitResult {
	t.mu.RLock()
	defer t.mu.RUnlock()
	out := make(map[string]RateLimitResult, len(t.state))
	for k, v := range t.state {
		out[k] = v.result
	}
	return out
}
