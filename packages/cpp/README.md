# open-ratelimit-registry (C++17 Header-Only SDK)

Zero-dependency C++17 single-header HTTP rate-limit parser, provider detector, RFC 9110 `Retry-After` HTTP-date parser, and proactive `RateLimitTracker` across 30+ APIs.

## Integration

### Direct Include

Add `packages/cpp/include` to your compiler include path and include `<open_ratelimit_registry/ratelimit.hpp>`:

```bash
g++ -std=c++17 -O2 -Ipackages/cpp/include app.cpp -o app
```

### CMake (`FetchContent` / `add_subdirectory`)

```cmake
add_subdirectory(packages/cpp)
target_link_libraries(your_target PRIVATE open_ratelimit_registry::open_ratelimit_registry)
```

## Usage

```cpp
#include <open_ratelimit_registry/ratelimit.hpp>
#include <iostream>

int main() {
    namespace orlr = open_ratelimit_registry;

    // Parse raw HTTP headers or pass any map/vector/initializer_list of header pairs
    auto parsed = orlr::parse_http_headers_text(
        "HTTP/2 429\r\nretry-after: 12\r\nanthropic-ratelimit-requests-remaining: 0\r\n\r\n"
    );

    auto res = orlr::parse_rate_limit(nullptr, parsed.headers, parsed.status);
    if (res.is_limited && res.retry_after_ms.has_value()) {
        std::cout << "Limited by " << res.provider.value_or("unknown")
                  << " — wait " << *res.retry_after_ms << " ms\n";
    }

    // Proactive per-provider / per-key quota tracking
    orlr::RateLimitTracker tracker;
    tracker.update("github", {
        {"x-ratelimit-limit", "5000"},
        {"x-ratelimit-remaining", "0"},
        {"x-ratelimit-reset", "1795443600"},
    }, 200);
    std::int64_t delay_ms = tracker.get_delay_ms("github");
    (void)delay_ms;
}
```

## Running Tests

```bash
g++ -std=c++17 -O2 -Wall -Wextra -Ipackages/cpp/include packages/cpp/tests/runner.cpp -o /tmp/orlr_cpp_runner
/tmp/orlr_cpp_runner --test
```
