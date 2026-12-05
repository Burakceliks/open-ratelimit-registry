# Open RateLimit Registry

[🇬🇧 English](README.md) | [🇹🇷 Türkçe](README.tr.md) | [🇨🇳 简体中文](README.zh-CN.md) | [🇯🇵 日本語](README.ja.md) | [🇪🇸 Español](README.es.md) | [🇩🇪 Deutsch](README.de.md) | [🇫🇷 Français](README.fr.md) | [🇧🇷 Português](README.pt-BR.md) | [🇰🇷 한국어](README.ko.md) | 🇷🇺 **Русский** | [🇮🇳 हिन्दी](README.hi.md)

Поддерживаемый сообществом YAML-реестр HTTP-заголовков ограничения скорости (rate-limit), форматов сброса и правил повтора `429` — в комплекте с **12 SDK без внешних зависимостей** (**Python, JavaScript/TypeScript, Go, Rust, C#/.NET, Java, Kotlin, PHP, Ruby, Dart, C++17 и Lua**), проактивным трекером (`RateLimitTracker`) и CLI с поддержкой `curl`.

## Основные возможности (v3.0.0)
- **30 проверенных API-провайдеров** со ссылками на официальную документацию и автоматическими тестами JSON Schema.
- **12 SDK без зависимостей:** Идентичное поведение парсера в Python, JS/TS, Go, Rust, C#, Java, Kotlin, PHP, Ruby, Dart, C++17 и Lua подтверждается в CI.
- **Проактивное троттлинг-управление (`RateLimitTracker`):** Замедляйте воркеры *до* получения блокировок `429`.
- **Встроенный разбор `Retry-After` HTTP-date (RFC 9110) и экспоненциальный backoff с full-jitter.**
- **Мгновенный CLI:** Передавайте вывод `curl -si` напрямую в `open-ratelimit inspect`.

## Быстрый старт

```bash
pip install open-ratelimit-registry
# или: npm install -g open-ratelimit-registry

curl -si https://api.github.com/zen | open-ratelimit inspect
```

```python
from open_ratelimit_registry import RateLimitTracker, parse_rate_limit

tracker = RateLimitTracker()
res = parse_rate_limit("anthropic", headers, status=429)
```

## Поддерживаемые провайдеры и SDK
Актуальная таблица всех **30 провайдеров** и документация по **12 SDK** доступны в основном [README.md](README.md).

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
