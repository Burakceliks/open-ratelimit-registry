# Open RateLimit Registry

🇬🇧 **English** | [🇹🇷 Türkçe](README.tr.md) | [🇨🇳 简体中文](README.zh-CN.md) | [🇯🇵 日本語](README.ja.md) | [🇪🇸 Español](README.es.md) | [🇩🇪 Deutsch](README.de.md) | [🇫🇷 Français](README.fr.md) | [🇧🇷 Português](README.pt-BR.md) | [🇰🇷 한국어](README.ko.md) | [🇷🇺 Русский](README.ru.md) | [🇮🇳 हिन्दी](README.hi.md)

[![Validate & Test Registry](https://github.com/Burakceliks/open-ratelimit-registry/actions/workflows/ci.yml/badge.svg)](https://github.com/Burakceliks/open-ratelimit-registry/actions/workflows/ci.yml)
[![PyPI version](https://img.shields.io/pypi/v/open-ratelimit-registry.svg)](https://pypi.org/project/open-ratelimit-registry/)
[![npm version](https://img.shields.io/npm/v/open-ratelimit-registry.svg)](https://www.npmjs.com/package/open-ratelimit-registry)
[![Languages: 12](https://img.shields.io/badge/SDKs-12%20Languages-7C3AED.svg)](#official-zero-dependency-sdks-12-languages)
[![License: MIT](https://img.shields.io/badge/License-MIT-0F766E.svg)](LICENSE)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-1D4ED8.svg)](#official-zero-dependency-sdks-12-languages)

A production-ready, community-maintained YAML registry of HTTP API rate-limit headers, reset formats, and `429` retry rules — paired with **12 zero-dependency language SDKs** (**Python, JavaScript/TypeScript, Go, Rust, C#/.NET, Java, Kotlin, PHP, Ruby, Dart, C++17, and Lua**), a **proactive rate-limit tracker**, and a **`curl`-pipeable CLI**.

Stop hardcoding `anthropic-ratelimit-*` (RFC 3339), GitHub's `403` vs `429` quirks, Linear's epoch milliseconds, OpenAI & Groq's `2m59.56s` duration strings, Shopify's `10/40` ratio header, RFC 9110 HTTP-date `Retry-After`, and IETF `RateLimit` structured fields in every service or API gateway.

## Highlights (v3.0.0)
- **30 verified API providers** with official documentation links and automated JSON Schema + example tests
- **12 zero-dependency SDKs with CI-enforced parity:** Every single provider example is tested across Python, JS/TS, Go, Rust, C#, Java, Kotlin, PHP, Ruby, Dart, C++17, and Lua (`480` cross-language parity assertions on every push)
- **Proactive throttling (`RateLimitTracker`):** Slow down workers *before* hitting `429` bans
- **RFC 9110 `Retry-After` HTTP-date & full-jitter exponential backoff** built in across all SDKs
- **Instant CLI:** Pipe `curl -si` output straight into `open-ratelimit inspect`

## Official Zero-Dependency SDKs (12 Languages)

| Language | Package Directory | Runtime / Target | External Dependencies |
| :--- | :--- | :--- | :---: |
| **Python** | [`packages/python`](packages/python) | Python 3.10+ (`pip`) | `0` |
| **JavaScript / TypeScript** | [`packages/js`](packages/js) | Node.js 18+, Deno, Bun (`npm`) | `0` |
| **Go** | [`packages/go`](packages/go) | Go 1.21+ (`go get`, `go:embed`) | `0` |
| **Rust** | [`packages/rust`](packages/rust) | Rust 2021 (`Cargo.toml`) | `0` |
| **C# / .NET** | [`packages/dotnet`](packages/dotnet) | .NET 8.0+ (`System.Text.Json`) | `0` |
| **Java** | [`packages/java`](packages/java) | Java 17+ (`dev.ratelimit.registry`) | `0` |
| **Kotlin** | [`packages/kotlin`](packages/kotlin) | Kotlin JVM (`dev.ratelimit.registry`) | `0` |
| **PHP** | [`packages/php`](packages/php) | PHP 8.1+ (`Composer` PSR-4) | `0` |
| **Ruby** | [`packages/ruby`](packages/ruby) | Ruby 3.0+ (`RubyGems`) | `0` |
| **Dart / Flutter** | [`packages/dart`](packages/dart) | Dart 3.0+ (CLI, Flutter, Web) | `0` |
| **C++** | [`packages/cpp`](packages/cpp) | C++17 single-header (`ratelimit.hpp`) | `0` |
| **Lua** | [`packages/lua`](packages/lua) | Lua 5.1–5.4 / LuaJIT (OpenResty, Kong, Nginx) | `0` |

## Quick Start

### CLI (`curl` pipe)
```bash
# Install via pip or npm
pip install open-ratelimit-registry
# or: npm install -g open-ratelimit-registry

curl -si https://api.github.com/zen | open-ratelimit inspect
curl -si https://api.github.com/zen | open-ratelimit inspect --json
```

### Python
```python
import requests
from open_ratelimit_registry import RateLimitTracker, parse_rate_limit, request_with_rate_limit

tracker = RateLimitTracker()
res = requests.get("https://api.github.com/user", headers={"Authorization": "Bearer ..."})
tracker.update("github", res.headers, status=res.status_code)
delay_ms = tracker.get_delay_ms("github", min_remaining=5)
```

### JavaScript / TypeScript
```ts
import { RateLimitTracker, fetchWithRateLimit } from "open-ratelimit-registry";

const tracker = new RateLimitTracker();
const { response, rateLimit } = await fetchWithRateLimit(
  "https://api.resend.com/emails",
  { method: "POST", headers: { Authorization: "Bearer ..." } },
  { provider: "resend", maxRetries: 3 }
);
tracker.update("resend", response.headers, response.status);
```

### Go
```go
import ratelimit "github.com/Burakceliks/open-ratelimit-registry/packages/go"

res := ratelimit.ParseRateLimit("anthropic", headers, 429, time.Now().UnixMilli())
// res.IsLimited == true, res.RetryAfterMs != nil
```

### Rust
```rust
use open_ratelimit_registry::parse_rate_limit;

let res = parse_rate_limit(Some("openai"), &headers, 200, now_ms);
```

> See each SDK's `README.md` inside [`packages/`](packages/) for idiomatic examples in **C#/.NET**, **Java**, **Kotlin**, **PHP**, **Ruby**, **Dart**, **C++17**, and **Lua**.

## Supported Providers

<!-- PROVIDERS:START -->
Currently tracking **31 API providers**:

| Provider | ID | Format | Reset Format | Retry Strategy | Docs |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Airtable Web API | `airtable` | `retry-after only` | `retry-after` | `exponential_backoff_jitter` | [Docs](https://airtable.com/developers/web/api/rate-limits) |
| Anthropic Claude API | `anthropic` | `triplet` | `rfc3339` | `honor_retry_after` | [Docs](https://platform.claude.com/docs/en/api/rate-limits) |
| Cloudflare API & Edge | `cloudflare` | `retry-after only` | `retry-after` | `honor_retry_after` | [Docs](https://developers.cloudflare.com/fundamentals/api/reference/limits/) |
| Cohere API | `cohere` | `triplet` | `retry-after` | `exponential_backoff_jitter` | [Docs](https://docs.cohere.com/docs/going-live) |
| DigitalOcean REST API | `digitalocean` | `triplet` | `epoch_seconds` | `wait_until_reset` | [Docs](https://docs.digitalocean.com/reference/api/api-reference/) |
| Discord REST API | `discord` | `triplet` | `delta_seconds` | `honor_retry_after` | [Docs](https://docs.discord.com/developers/topics/rate-limits) |
| Figma REST API | `figma` | `retry-after only` | `retry-after` | `honor_retry_after` | [Docs](https://developers.figma.com/docs/rest-api/rate-limits/) |
| Google Gemini API | `gemini` | `retry-after only` | `retry-after` | `exponential_backoff_jitter` | [Docs](https://ai.google.dev/gemini-api/docs/rate-limits) |
| GitHub REST & GraphQL API | `github` | `triplet` | `epoch_seconds` | `honor_retry_after` | [Docs](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api) |
| GitLab REST API | `gitlab` | `triplet` | `epoch_seconds` | `honor_retry_after` | [Docs](https://docs.gitlab.com/user/gitlab_com/rate_limits/) |
| Groq Cloud LPU API | `groq` | `triplet` | `duration_string` | `honor_retry_after` | [Docs](https://console.groq.com/docs/rate-limits) |
| HubSpot API | `hubspot` | `triplet` | `retry-after` | `exponential_backoff_jitter` | [Docs](https://developers.hubspot.com/docs/api/usage-details) |
| IETF RateLimit Structured Fields (Draft) | `ietf-ratelimit` | `ietf_structured` | `delta_seconds` | `wait_until_reset` | [Docs](https://datatracker.ietf.org/doc/draft-ietf-httpapi-ratelimit-headers/) |
| Linear GraphQL API | `linear` | `triplet` | `epoch_milliseconds` | `wait_until_reset` | [Docs](https://linear.app/developers/rate-limiting) |
| Mistral AI API | `mistral` | `triplet` | `delta_seconds` | `wait_until_reset` | [Docs](https://docs.mistral.ai/deployment/ai-studio/tier) |
| Notion API | `notion` | `retry-after only` | `retry-after` | `honor_retry_after` | [Docs](https://developers.notion.com/reference/request-limits) |
| OpenAI API | `openai` | `triplet` | `duration_string` | `wait_until_reset` | [Docs](https://platform.openai.com/docs/guides/rate-limits) |
| PayPal REST API | `paypal` | `retry-after only` | `retry-after` | `honor_retry_after` | [Docs](https://developer.paypal.com/api/rate-limiting/) |
| Postmark Email API | `postmark` | `retry-after only` | `retry-after` | `exponential_backoff_jitter` | [Docs](https://postmarkapp.com/developer/api/overview) |
| Reddit Data API | `reddit` | `triplet` | `delta_seconds` | `wait_until_reset` | [Docs](https://support.reddithelp.com/hc/en-us/articles/16160319875092-Reddit-Data-API-Wiki) |
| Resend Email API | `resend` | `triplet` | `delta_seconds` | `honor_retry_after` | [Docs](https://resend.com/docs/api-reference/rate-limit) |
| Sentry Ingest & REST API | `sentry` | `retry-after only` | `retry-after` | `honor_retry_after` | [Docs](https://docs.sentry.io/concepts/otlp/forwarding/pipelines/sentry-exporter/) |
| Shopify REST Admin API | `shopify` | `ratio` | `retry-after` | `honor_retry_after` | [Docs](https://shopify.dev/docs/api/admin-rest/usage/rate-limits) |
| Slack Web API | `slack` | `retry-after only` | `retry-after` | `honor_retry_after` | [Docs](https://docs.slack.dev/apis/web-api/rate-limits) |
| Spotify Web API | `spotify` | `retry-after only` | `retry-after` | `honor_retry_after` | [Docs](https://developer.spotify.com/documentation/web-api/concepts/rate-limits) |
| Stripe API | `stripe` | `retry-after only` | `retry-after` | `exponential_backoff_jitter` | [Docs](https://docs.stripe.com/rate-limits) |
| Supabase Management API | `supabase` | `retry-after only` | `retry-after` | `honor_retry_after` | [Docs](https://supabase.com/docs/reference/api/introduction) |
| Twilio REST API | `twilio` | `retry-after only` | `retry-after` | `honor_retry_after` | [Docs](https://www.twilio.com/docs/usage/api-limits) |
| Vercel REST API | `vercel` | `triplet` | `epoch_seconds` | `honor_retry_after` | [Docs](https://vercel.com/docs/rest-api) |
| X (Twitter) API v2 | `x-api` | `triplet` | `epoch_seconds` | `wait_until_reset` | [Docs](https://opentweet.io/answers/x-api-rate-limit-429) |
| Zendesk Support API | `zendesk` | `triplet` | `retry-after` | `honor_retry_after` | [Docs](https://developer.zendesk.com/api-reference/introduction/rate-limits/) |
<!-- PROVIDERS:END -->

## Contributing (5-Minute PR)
Missing an API you integrate with? Read [CONTRIBUTING.md](CONTRIBUTING.md) and open a PR with a single `providers/<name>.yaml` file — `scripts/build_registry.py` compiles your spec across all **12 language SDKs** and GitHub Actions verifies schema, unit tests, and 12-language parity automatically.
