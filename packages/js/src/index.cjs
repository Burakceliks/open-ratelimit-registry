"use strict";

// CommonJS entry. Requires Node >= 20.19 (require of ESM).
const {
  VERSION,
  parseRateLimit,
  detectProvider,
  listProviders,
  getProvider,
  parseHttpHeadersText,
  computeBackoffMs,
  RateLimitTracker,
  fetchWithRateLimit,
} = require("./index.mjs");

module.exports = {
  VERSION,
  parseRateLimit,
  detectProvider,
  listProviders,
  getProvider,
  parseHttpHeadersText,
  computeBackoffMs,
  RateLimitTracker,
  fetchWithRateLimit,
};
