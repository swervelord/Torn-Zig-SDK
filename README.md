# Torn-Zig-SDK

A typed Zig client for the [Torn API](https://www.torn.com/swagger/index.html), for
bots, services and scripts. It handles keys, rate limits, retries, batching and
pagination, and returns typed results that you free with one `deinit`.

- Supports Torn API v2 6.24.1 (all 250 operations), with v1 fallbacks.
- Requires Zig 0.17.0. No dependencies beyond the Zig standard library.

## Install

```sh
zig fetch --save git+https://github.com/swervelord/Torn-Zig-SDK#v1.1.0
```

This adds a `torn_zig_sdk` dependency to your `build.zig.zon`. Then import the
module in `build.zig`:

```zig
const torn = b.dependency("torn_zig_sdk", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("torn", torn.module("torn"));
```

## Quickstart

Create a key under Settings > API Keys on Torn (Public access is enough here). In a
project made with `zig init`, put this in `src/main.zig` and run
`TORN_API_KEY=... zig build run`:

```zig
const std = @import("std");
const torn = @import("torn");

pub fn main(init: std.process.Init) !void {
    const key = init.environ_map.get("TORN_API_KEY") orelse return error.MissingTornApiKey;

    // The engine owns keys, rate limits, retries and the HTTP connection pool.
    // Keep it at a stable address; `torn.Client` is the typed facade over it.
    var engine = try torn.runtime.Client.init(init.gpa, init.io, .{ .keys = .of(&.{key}) }, .{});
    defer engine.deinit();
    const client: torn.Client = .{ .engine = &engine };

    // GET /v2/user/profile for the key owner. Every result owns its memory: deinit it.
    var result = try client.exact(torn.operations.getMyProfile, .{}, .{});
    defer result.deinit();

    if (result.value) |value| {
        const me = value.profile;
        std.debug.print("{s} [{d}], level {d}: {s}\n", .{ me.name, me.id, me.level, me.status.description });
    } else if (result.execution.failure) |failure| {
        // Redacted one-line summary: kind, Torn code and message, never the key.
        std.debug.print("request failed: {f}\n", .{failure});
    }
}
```

Strings in `result.value` stay valid until `result.deinit()`. Give the engine a
thread-safe allocator such as `init.gpa`. The snippets below come from
[`examples/`](examples/recipes.zig), which CI compiles.

## Authentication & keys

Keys are sent only in the `Authorization: ApiKey <key>` header, never in a URL, and
every `{f}`, `{any}` and JSON formatting path prints them redacted (`***` plus the
last four characters). Pass several keys to spread load; the engine rotates over
the healthy ones. To read keys and settings from the environment and `./.env`:

```zig
// TORN_API_KEYS="key1,key2" (or TORN_API_KEY), plus the optional TORN_* settings.
var diagnostic: torn.runtime.EnvDiagnostic = .{};
return torn.runtime.Client.fromEnv(gpa, io, environ, .{}, &diagnostic) catch |err| {
    if (err == error.InvalidEnvironment) std.debug.print("invalid {s}\n", .{diagnostic.variable});
    return err;
};
```

Other variables include `TORN_CACHE_TTL_SECS`, `TORN_VALIDATION`, `TORN_USER_AGENT`,
`TORN_HTTP_TIMEOUT_SECS`, `TORN_MAX_ATTEMPTS` and `TORN_RATE_LIMIT_PER_KEY_PER_MIN`;
see [docs/runtime.md](docs/runtime.md).

## Typed calls

Every endpoint is a typed operation under `torn.operations`, named by its official
`operationId` (`getMyProfile`, `getFactionMembers`, `getMarketItemMarketItem`, ...;
see the [Torn API reference](https://www.torn.com/swagger/index.html)). Parameters
are a struct; required ones have no default, optional ones are `.absent` or
`.{ .value = x }`.

Online members of a faction:

```zig
var result = try client.exact(torn.operations.getFactionMembers, .{ .id = faction_id }, .{});
defer result.deinit();
const roster = result.value orelse return;
for (roster.members) |member| {
    if (member.last_action.status.eql(.Online)) {
        std.debug.print("{s} (level {d}) is online: {s}\n", .{ member.name, member.level, member.status.description });
    }
}
```

Cheapest item market listing:

```zig
var result = try client.exact(torn.operations.getMarketItemMarketItem, .{ .id = item_id, .limit = .{ .value = 20 } }, .{});
defer result.deinit();
const market = (result.value orelse return).itemmarket;
var cheapest: ?i64 = null;
for (market.listings) |listing| {
    const price = switch (listing) {
        .stackable => |l| l.price,
        .nonstackable => |l| l.price,
        .unknown_variant => continue,
    };
    if (cheapest == null or price < cheapest.?) cheapest = price;
}
if (cheapest) |price| std.debug.print("{s}: cheapest ${d}\n", .{ market.item.name, price });
```

## Batching

Selection tokens (`torn.selections.<resource>.<name>`) combine into one request and
return a typed tuple in the order you asked (this one needs a Limited key for `money`):

```zig
// One request: GET /v2/user?selections=profile,bars,cooldowns,money
var result = try client.batch(.{
    torn.selections.user.profile,
    torn.selections.user.bars,
    torn.selections.user.cooldowns,
    torn.selections.user.money,
}, &.{}, &.{}, .{});
defer result.deinit();

if (result.value) |v| {
    std.debug.print("{s}: energy {d}/{d}, drug cooldown {d}s, wallet ${d}\n", .{
        v[0].profile.name,
        v[1].bars.energy.current,
        v[1].bars.energy.maximum,
        v[2].cooldowns.drug,
        v[3].money.wallet,
    });
}
// Each selection also reports its own outcome, even when a sibling failed.
switch (result.results[3]) {
    .ok => {},
    .failed => |failure| std.debug.print("money: {f}\n", .{failure}),
}
```

The second argument targets another entity (`&.{.{ .name = "id", .value = "123" }}`)
and the third adds filters. Mixing resources is a compile error. Selections that
need their own endpoint are sent as separate requests automatically, and if Torn
rejects a combined request, each selection is retried alone so one bad selection
does not hide the others.

## Pagination

`client.pages` follows `_metadata.links` for any paginated operation, and `items()`
walks the list across pages:

```zig
// Follows `_metadata.links.next` for up to 5 pages of 100 attacks.
var pages = try client.pages(torn.operations.getMyAttacks, .{ .limit = .{ .value = 100 } }, .{ .max_pages = 5 });
defer pages.deinit();
var attacks = pages.items();
defer attacks.deinit();
while (try attacks.next()) |attack| {
    const attacker = if (attack.attacker) |a| a.name else "someone";
    std.debug.print("{s} vs {s}: {s}\n", .{ attacker, attack.defender.name, attack.result.text() });
}
```

Attacks and revives can page by ID with `.sortby = .{ .value = .of(.id) }` (then `from` and `to`
are IDs), and `getMyFactionOrganizedCrimes` takes `.sortby` with `created_at`,
`executed_at`, `ready_at` or `expired_at`. The older crime `filters` values and
`filters=idFilter` still work but are deprecated; the current spec removes them on
July 1, 2027. `searchForumPosts` (Public key, standalone) pages through Torn's
cursor links, 20 posts per page and at most 20 searches per player per minute.

The same works for logs (`getMyLogs`), faction news (`getMyFactionNews` with
`.cat = .of(.attack)`), revives, item market listings and the rest. `PageOptions`
also takes `limit` (total items) and `direction = .prev`. Every page goes through
the same rate limiting and retries, and links to another host are rejected.

## Errors

A Torn error or network failure is a value on the result, not a Zig error; Zig
errors are reserved for out-of-memory, cancellation and misuse.

```zig
var result = try client.exact(torn.operations.getMyLogs, .{}, .{});
defer result.deinit();
const failure = result.execution.failure orelse return;
if (failure.code()) |code| switch (code) {
    .incorrect_key => std.debug.print("code 2: the key is wrong; check TORN_API_KEY\n", .{}),
    .too_many_requests => std.debug.print("code 5: over 100 requests in the last 60 seconds for this user\n", .{}),
    .key_temporary_disabled, .api_key_paused => std.debug.print("code {d}: key paused or owner inactive\n", .{@backingInt(code)}),
    .access_level_too_low => std.debug.print("code 16: this call needs a {s} key\n", .{@tagName(torn.operations.getMyLogs.access_level)}),
    else => std.debug.print("{f}\n", .{failure}),
} else std.debug.print("{f}\n", .{failure}); // network, timeout, decode, ...
```

| Code | Meaning | What the SDK does |
| --- | --- | --- |
| 2 | Incorrect key | Disables that key, retries with the next one |
| 5 | Too many requests (100 per user per rolling 60 s) | Waits for the window or switches key |
| 8 | IP blocked | Fails without retrying |
| 13 | Key disabled: owner inactive for over 7 days | Disables that key, retries with the next one |
| 16 | Access level too low | Retries this request with another key |
| 17 | Backend error | Retries with backoff |
| 18 | Key paused by its owner | Disables that key, retries with the next one |

`failure.kind` is `api`, `http`, `network`, `decode`, `planning`, `validation`,
`no_usable_keys`, `timeout` or `canceled`. Helpers: `isKeyError()`, `isRateLimit()`,
`isAccessError()`, `isRetryable()`. The full code table is `torn.errors`.

## Rate limits & retries

Torn allows 100 requests per player and 5,000 per IP, each over a rolling 60
seconds (every request ages out on its own; there is no fixed-minute reset).
The engine keeps a rolling 60-second window per key and waits (or switches to a key
with budget) instead of sending a request that would get code 5. Keys of the same
player share one window when listed together in `Config.key_groups`, or after
`client.detectKeys()` has looked up their owners; a key whose owner is unknown is
budgeted on its own. A client-wide rolling budget of 5,000 requests per IP applies
on top. Budgets are local to the engine: other processes or services using the same
player's keys or IP are invisible to it. Torn logs requests it answers from its own
cache (`is_cached` in `key/log`), but those use no key quota; responses from the
SDK's optional cache make no request at all.

Torn currently sends errors with HTTP 200. `Config.http_status_codes = true` (or
`TORN_HTTP_STATUS_CODES=true`) sends `X-Http-Status-Codes: true` on v2 requests so
errors carry their real status; Torn plans this as the v2 default on June 1, 2027.
Either way the JSON error body sets `failure.api_code`, with the HTTP status in
`failure.http_status`.

Network errors, HTTP 429/500/502/503/504 and transient Torn codes (12, 17, 24, 31)
are retried with exponential backoff and jitter, honoring `Retry-After`;
`max_attempts` defaults to 4. Budgets belong to one engine, so share one engine
across threads instead of creating several. Torn does not allow API traffic through
proxies, so there is no proxy option.

## Access levels

Every operation and selection token has an `access_level` (`public`, `minimal`,
`limited`, `full` or `custom`): `torn.operations.getMyLogs.access_level` is `.full`,
and `torn.catalog.requiredAccess(.user, &.{ "bars", "money" })` gives `.limited` for
a batch. Roughly: profiles, faction members and market data need a Public key; your
bars, cooldowns and faction news need Minimal; money, attacks and travel inventory
need Limited; logs need Full. With `Config.check_access = true` and known key levels
(`Config.key_access` or `client.detectKeys()`), a call that no key can serve fails
before anything is sent.

## Forward compatibility

Torn adds enum values and fields over time. Enums decode unknown values as
`.unknown` with the raw text (compare with `value.eql(.Online)`, print with
`value.text()`), unions keep unknown shapes as `unknown_variant`, and unknown fields
stay in the raw JSON (`result.execution.raw`). Pass `.mode = .strict` in the call
options (or set `TORN_VALIDATION=strict`) to reject anything outside the 6.24.1 spec.

## Caching

Off by default. Attach `engine.cache = memory.cache()`, where `memory` is a
`torn.runtime.MemoryCache.init(gpa, io)` that outlives the engine. Responses are
cached for the lifetime Torn documents for each endpoint (one hour for item market
listings, for example), otherwise 29 seconds. Entries are keyed by key
owner and URL, so one player's data is never served to another player's key.
`TORN_CACHE_TTL_SECS` does the same for `fromEnv`.

## Hooks

Set `engine.hooks = .{ .on_retry = logRetry }` (also `on_request`, `on_response`,
`on_error`) to log or meter traffic. Each callback receives a
`*const torn.runtime.Event` with the operation, URL (without the key), attempt,
status, Torn code and timing; see `logRetry` in
[`examples/recipes.zig`](examples/recipes.zig). Hooks run outside the engine's locks
and must be thread safe.

## Testing

`torn.testing` lets you test your bot without a key or network: a scripted
`MockTransport`, a `VirtualClock` for rate-limit and retry timing, and `MockClient`
to wire them together.

```zig
test "an incorrect key is reported with its Torn error code" {
    const h = try torn.testing.MockClient.create(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"TEST_KEY_0001"}) });
    defer h.destroy();
    try h.mock.respondTornError(2, "Incorrect Key");

    var result = try h.api().exact(torn.operations.getMyProfile, .{}, .{});
    defer result.deinit();

    try std.testing.expectEqual(torn.TornErrorCode.incorrect_key, result.execution.failure.?.code().?);
    try h.mock.assertRequest(0, "/v2/user/profile");
}
```

## Raw access

Any path and query, returning the exact JSON:

```zig
var execution = try client.rawPath("/torn/items?cat=Drug", .{});
defer execution.deinit();
const items = execution.field("items") orelse return;
std.debug.print("{d} drugs\n", .{items.array.items.len});
```

Pass `.request = .{ .api_version = 1 }` in the options for v1, and use
`execution.decode(T)` to decode into any generated or custom type.

## Helpers

`torn.helpers` builds Torn web links (`profileUrl`, `attackUrl`, `factionUrl`,
`bazaarUrl`, `itemMarketUrl`, `tradeUrl`, ...) into a caller buffer and handles Torn
City Time (UTC): `tctNow`, `formatTct`, `nextTctMidnight`, `msUntilTctMidnight`.

## Versioning

Semantic versioning. `torn.SDK_VERSION` is `1.1.0`, `torn.SPEC_VERSION` is the Torn
API version the SDK was generated from, and the default user agent is
`Torn-Zig-SDK/1.0.0`. See the [CHANGELOG](CHANGELOG.md).

## Contracts and generation

Types and operations are generated from Torn's OpenAPI spec, pinned in
`spec/openapi-6.24.1.json`, and embedded in the package, so nothing is read from
disk at run time.

`torn.operations` holds every endpoint and `torn.selections` the batching tokens
(`selections.user.itemmod` and `selections.faction.dirtbombs` are the old names of
`itemmods` and `dirtybombs`, which Torn renamed in 6.21.0, and send the new names).
`torn.current` has the 6.24.1 schemas and `torn.compatibility` hand-maintained
models for combined and v1 responses. More in [docs/models.md](docs/models.md) and
[docs/runtime.md](docs/runtime.md).

### Regenerating from a new Torn API spec

```sh
zig build refresh-spec              # download, diff against the pinned spec -> spec/refresh-report.json
zig build refresh-spec -- --write   # pin spec/openapi-<version>.json and record it in spec/provenance.json
```

Then point the `spec/openapi-6.24.1.json` paths in `tools/generate.zig` and
`tools/generate_routing.zig` at the new file, add new selections to
`spec/routing-manifest.json` and their levels to `spec/shared/access-levels.json`,
run `zig build generate`, update the pinned counts in `tools/audit.zig` and
`src/inventory_pager_tests.zig`, remove the old snapshot and its provenance entry,
and finish with `zig build test generate-check audit examples`. With a Limited key,
`TORN_API_KEY=... zig build live-test` runs a read-only check against the real API.

MIT License. Copyright (c) 2026 swervelord.
