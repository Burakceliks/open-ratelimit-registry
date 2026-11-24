package dev.ratelimit.registry;

import java.util.Collections;
import java.util.Map;

public record ParsedHttpHeaders(int status, Map<String, String> headers) {
    public ParsedHttpHeaders {
        headers = headers == null ? Map.of() : Collections.unmodifiableMap(headers);
    }
}
