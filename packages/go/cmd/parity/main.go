package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"

	ratelimit "github.com/Burakceliks/open-ratelimit-registry/packages/go"
)

type parityItem struct {
	IsLimited    bool   `json:"isLimited"`
	Limit        *int64 `json:"limit"`
	Remaining    *int64 `json:"remaining"`
	RetryAfterMs *int64 `json:"retryAfterMs"`
	ResetAfterMs *int64 `json:"resetAfterMs"`
}

func main() {
	nowMs := int64(1795443500000)
	if len(os.Args) > 1 {
		if parsed, err := strconv.ParseInt(os.Args[1], 10, 64); err == nil {
			nowMs = parsed
		}
	}

	out := make(map[string][]parityItem)
	for _, pid := range ratelimit.ListProviders() {
		spec := ratelimit.GetProvider(pid)
		if spec == nil {
			continue
		}
		items := make([]parityItem, 0, len(spec.Examples))
		for _, ex := range spec.Examples {
			res := ratelimit.ParseRateLimit(pid, ex.Headers, ex.Status, nowMs)
			items = append(items, parityItem{
				IsLimited:    res.IsLimited,
				Limit:        res.Limit,
				Remaining:    res.Remaining,
				RetryAfterMs: res.RetryAfterMs,
				ResetAfterMs: res.ResetAfterMs,
			})
		}
		out[pid] = items
	}

	encoded, err := json.Marshal(out)
	if err != nil {
		fmt.Fprintf(os.Stderr, "marshal error: %v\n", err)
		os.Exit(1)
	}
	fmt.Println(string(encoded))
}
