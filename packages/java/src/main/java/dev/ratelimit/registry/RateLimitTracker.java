package dev.ratelimit.registry;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.function.LongSupplier;

public final class RateLimitTracker {
    private record Entry(long recordedMs, RateLimitResult result) {}

    private final LongSupplier clockMs;
    private final Map<String, Entry> state = new LinkedHashMap<>();

    public RateLimitTracker() {
        this(System::currentTimeMillis);
    }

    public RateLimitTracker(LongSupplier clockMs) {
        this.clockMs = clockMs != null ? clockMs : System::currentTimeMillis;
    }

    public RateLimitResult update(String provider, Map<String, String> headers) {
        return update(provider, headers, 200, null);
    }

    public RateLimitResult update(String provider, Map<String, String> headers, int status) {
        return update(provider, headers, status, null);
    }

    public RateLimitResult update(String provider, Map<String, String> headers, int status, String key) {
        long now = clockMs.getAsLong();
        RateLimitResult result = RateLimitRegistry.parseRateLimit(provider, headers, status, now);
        String slot = key != null ? key : (result.provider() != null ? result.provider() : "default");
        state.put(slot, new Entry(now, result));
        return result;
    }

    public long getDelayMs(String key) {
        return getDelayMs(key, 1L);
    }

    public long getDelayMs(String key, long minRemaining) {
        Entry entry = state.get(key);
        if (entry == null) {
            return 0L;
        }
        long elapsed = Math.max(0L, clockMs.getAsLong() - entry.recordedMs());
        RateLimitResult result = entry.result();
        if (result.isLimited() && result.retryAfterMs() != null) {
            return Math.max(0L, result.retryAfterMs() - elapsed);
        }
        if (result.remaining() != null && result.remaining() < minRemaining && result.resetAfterMs() != null) {
            return Math.max(0L, result.resetAfterMs() - elapsed);
        }
        return 0L;
    }

    public void clear() {
        state.clear();
    }

    public void clear(String key) {
        if (key == null) {
            state.clear();
        } else {
            state.remove(key);
        }
    }

    public Map<String, RateLimitResult> snapshot() {
        Map<String, RateLimitResult> out = new LinkedHashMap<>(state.size());
        for (Map.Entry<String, Entry> e : state.entrySet()) {
            out.put(e.getKey(), e.getValue().result());
        }
        return Collections.unmodifiableMap(out);
    }
}
