# Changelog

## 1.0.0 — 2026-12-05

First public release. Supports Torn API v2 6.22.0 and requires Zig 0.17.0 (no
dependencies beyond the standard library).

- Typed access to all 249 Torn API v2 operations (`torn.operations`) and typed
  selection tokens (`torn.selections`) that batch several selections into one request,
  with per-selection results and automatic splitting when Torn rejects a combination.
  v1-only selections are routed to v1.
- Key pools with per-player rate limiting (100 requests per minute, rolling window),
  key groups, failover on key errors, exponential backoff with jitter, `Retry-After`
  support, deadlines and cancellation through `std.Io`.
- Keys sent only in the `Authorization` header and redacted on every formatting path.
- Errors as values with the Torn error code, message, required access level and
  decode diagnostics; a generated table of every Torn error code.
- Typed pagination with item iterators for all 71 paginated operations.
- Access-level metadata for every operation and selection, with optional checks
  before sending.
- Forward-compatible decoding (open enums and unions, unknown fields kept) and an
  opt-in strict mode that validates against the official spec.
- Optional in-memory cache keyed by key owner, request hooks, configuration from
  environment variables or `.env`.
- `torn.testing`: mock transport, virtual clock and fixtures for offline tests.
- Torn web URL builders and Torn City Time helpers.
