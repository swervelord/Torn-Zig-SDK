# Changelog

## 1.2.0 — 2026-12-15

- Supports Torn API v2 6.28.0 (256 operations, 806 schemas).
- New selections, with typed helpers and exact operations: `user/playerlists`, `user/referrals`, `user/bloodtype`, `company/incomechart` (director only) and `torn/itembonuses` (all bonuses, or by ID).
- `torn/{stockId}/stocks` takes `cat` (`hour`, `day`, `week`, `month`, `year`, `full`) for the chart period.
- `faction/news` takes the `nanostamp` cursor and returns it in `_metadata`. Send it without `to` to page past 100 entries in one second.
- Organized crimes: slot users gain `name` and payouts gain `amount` (null when the rewards included items). Both are optional in tolerant decoding so payloads stored earlier still decode; strict mode reports them as missing.
- Fixed: `key/log` failed to decode when Torn sent a numeric parameter value (`limit`, `from`, `id`, `log`), because the spec documents only strings. The value is now a string or an integer, so typed code that reads it must handle both.
- `user/search` accepts the `isOkay` and `notIsOkay` filters.
- Deprecated by Torn: `user/list`, replaced by `user/playerlists` and removed on June 1, 2027. The same date now applies to crime `filters=<field>` and attack/revive `filters=idFilter`.
- Compatibility note: faction news now has its own response type, `FactionNewsResponse` (previously `NewsResponse`). Company news is unchanged.

## 1.1.0 — 2026-12-12

- Supports Torn API v2 6.24.1 (250 operations, 786 schemas).
- `operations.searchForumPosts` and `selections.forum.search` for `GET /v2/forum/search`
  (Public key). The selection is standalone, so batches send it as its own request. Up
  to 20 posts per page; Torn allows 20 searches per player per minute (code 5).
- `sortby` on faction crimes (`created_at`, `executed_at`, `ready_at`, `expired_at`) and
  on user and faction `attacks`, `attacksfull`, `revives` and `revivesFull` (`timestamp`
  or `id`). Crime `filters=<field>` and attack/revive `filters=idFilter` still work but
  are deprecated; the current spec removes them on July 1, 2027 (Torn's December 8 post
  said June 1).
- `Config.http_status_codes` and `TORN_HTTP_STATUS_CODES` opt in to
  `X-Http-Status-Codes: true` on v2 (off by default). `transport.Request` gains
  `http_status_codes` (default false), which custom transports should honor.
- Key-log rows gain `is_cached` and `parameters`; organized-crime reward items gain
  `uids`. They decode as `Presence` so payloads stored earlier still decode; strict mode
  reports them as missing.
- `torn/stats` communication accepts the January 1, 2027 shape without `mails_friends`,
  `mails_coworkers` and `mails_spouses`; those fields become `Presence(i64)`, which
  changes code that reads them.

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
