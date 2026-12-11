import assert from "node:assert/strict";
import { createRequire } from "node:module";
import test from "node:test";
import * as esm from "open-ratelimit-registry";

const require = createRequire(import.meta.url);
const cjs = require("open-ratelimit-registry");

const EXPECTED_EXPORTS = [
  "VERSION",
  "parseRateLimit",
  "detectProvider",
  "listProviders",
  "getProvider",
  "parseHttpHeadersText",
  "computeBackoffMs",
  "RateLimitTracker",
  "fetchWithRateLimit",
];

const HEADERS = {
  "x-ratelimit-limit": "5000",
  "x-ratelimit-remaining": "4999",
  "x-ratelimit-reset": "1795443520",
};
const NOW_MS = 1795443500000;

for (const [name, pkg] of [["ESM", esm], ["CommonJS", cjs]]) {
  test(`${name} entry exposes the public API`, () => {
    for (const key of EXPECTED_EXPORTS) {
      assert.ok(key in pkg, `missing export: ${key}`);
    }
    assert.equal(typeof pkg.VERSION, "string");
    assert.equal(typeof pkg.parseRateLimit, "function");
    assert.equal(typeof pkg.RateLimitTracker, "function");
  });

  test(`${name} entry parses rate-limit headers`, () => {
    const res = pkg.parseRateLimit("github", HEADERS, 200, NOW_MS);
    assert.equal(res.provider, "github");
    assert.equal(res.limit, 5000);
    assert.equal(res.remaining, 4999);
    assert.equal(res.isLimited, false);
  });
}

test("ESM and CommonJS entries agree", () => {
  assert.equal(esm.VERSION, cjs.VERSION);
  assert.deepEqual(
    esm.parseRateLimit("github", HEADERS, 200, NOW_MS),
    cjs.parseRateLimit("github", HEADERS, 200, NOW_MS)
  );
});
