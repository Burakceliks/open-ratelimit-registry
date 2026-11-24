# Changelog

All notable changes to this project will be documented in this file.

## [3.0.0] - 2026-11-24
### Added
- **10 New Zero-Dependency Language SDKs** (expanding `open-ratelimit-registry` to **12 languages total**: Python, JavaScript/TypeScript, **Go**, **Rust**, **C# / .NET**, **Java**, **Kotlin**, **PHP**, **Ruby**, **Dart**, **C++17**, and **Lua**):
  - `packages/go`: Embedded `//go:embed registry.json` Go module (`github.com/Burakceliks/open-ratelimit-registry/packages/go`).
  - `packages/rust`: Zero-dependency Rust crate (`open-ratelimit-registry`) with compile-time static provider specs.
  - `packages/dotnet`: Zero-dependency .NET 8+ library (`OpenRateLimitRegistry`) powered by `System.Text.Json`.
  - `packages/java`: Zero-dependency Java 17+ SDK (`dev.ratelimit.registry`).
  - `packages/kotlin`: Zero-dependency Kotlin SDK (`dev.ratelimit.registry`).
  - `packages/php`: Zero-dependency PHP 8.1+ Composer package (`burakceliks/open-ratelimit-registry`).
  - `packages/ruby`: Zero-dependency Ruby 3.0+ gem (`open_ratelimit_registry`).
  - `packages/dart`: Pure Dart 3 / Flutter package (`open_ratelimit_registry`) compatible with native and web targets.
  - `packages/cpp`: C++17 single-header library (`include/open_ratelimit_registry/ratelimit.hpp`).
  - `packages/lua`: Zero-dependency Lua / LuaRocks module (`open_ratelimit_registry`) for OpenResty, Kong, APISIX, Nginx, and Redis gateways.
- **4 New Verified API Providers** (expanding registry coverage to **30 API providers**):
  - Groq Cloud LPU API (`groq`)
  - Mistral AI API (`mistral`)
  - Cohere API (`cohere`)
  - DigitalOcean REST API (`digitalocean`)
- **12-Language Automated Codegen & CI Parity Gate**:
  - Upgraded `scripts/build_registry.py` to compile `providers/*.yaml` into JSON bundles and strongly-typed static data modules across all 12 SDKs in a single command.
  - Upgraded `scripts/verify_parity.py` (`--require-all`) and `.github/workflows/ci.yml` to compile, unit-test, and cross-verify identical parser results across all 12 languages (480 cross-language assertions).
- Added PEP 561 `py.typed` marker to the Python package.

## [2.0.0] - 2026-11-23
### Added
- Expanded registry to **25 verified API providers** (added Vercel, Figma, Zendesk, Sentry, Supabase, Airtable, Google Gemini, Discord, Linear, Resend, GitLab, Cloudflare, Notion, Twilio, Spotify, Reddit, and X API v2).
- Added `RateLimitTracker` proactive throttling class to both Python and JavaScript/TypeScript packages.
- Added RFC 9110 HTTP-date `Retry-After` parsing and `computeBackoffMs` / `compute_backoff_ms` jittered exponential backoff engine.
- Added `open-ratelimit` CLI (`list`, `show`, `inspect` with `curl -si` stdin piping and `--json`).
- Added TypeScript `.d.ts` definitions and `epoch_milliseconds` reset format support.
- Added cross-language Python/JS parity verification script (`scripts/verify_parity.py`) and automated README table generation.
- Added `.gitattributes`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, and automated tag-based release workflow.

## [0.1.0] - 2026-11-23
### Added
- Initial YAML provider schema, 8 core API providers, and zero-dependency Python & JS parsers.
