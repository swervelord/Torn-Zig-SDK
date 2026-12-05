# Runtime, ownership, and configuration

The SDK uses Zig 0.17.0 `std.Io`. Calls are synchronous from the caller's perspective; cancelable I/O and a concurrent timer task enforce each HTTP attempt's timeout. Supply a concurrent backend such as `std.Io.Threaded`. A backend without concurrency returns `ConcurrencyUnavailable`; the SDK does not pretend to enforce an unavailable timeout.

`runtime.Client.init(allocator, io, config, transport)` clones credentials, base URLs, and the user agent. Keep the client at a stable address. Simultaneous callers share its quota counters and semaphore. Its allocator must be thread safe; do not pass a shared, unsynchronized scratch arena. Each transport response owns its body and provides `deinit`. Typed executions keep their own arena and retain all borrowed model strings until execution/result `deinit`.

Finish or cancel and join every caller before destroying a client. The client does not own the application's Io backend or caller tasks. An execution/result may move between threads when its allocator supports that use, but mutation or destruction must not race another reader. An owned response/result can outlive the client.

## Defaults and environment

These are configurable SDK policies, not permanent Torn service limits:

| Policy | Default |
| --- | --- |
| HTTP attempt timeout | 30 seconds |
| Attempts (total sends; key failover excluded) | 4 (`error-codes.json` `retry.max_attempts`) |
| Exponential backoff base / cap | 500 ms / 30 s, full jitter |
| `Retry-After` cap | 120 s |
| Shared in-flight sends | 8 |
| Calls per key group per sliding 60 s | 100 |
| Calls per IP (client-wide, every key) per sliding 60 s | 5,000 (`per_ip_per_minute`) |
| Torn code 8 (IP blocked) | fails without retry |
| Response body limit | 64 MiB |
| Proxies | none (Torn forbids proxied API traffic; proxy environment variables are never read) |

`Client.initFromEnvironment(allocator, io, environ_map, transport)` reads an explicit environment snapshot; `Client.fromEnv(allocator, io, environ_map, transport, &diagnostic)` also reads `./.env` (process variables win; comments, `export` and quotes are handled), and `EnvConfig.fromMap` returns the configuration without building a client. `TORN_API_KEYS` accepts comma, semicolon, or newline separated credentials and takes precedence over `TORN_API_KEY` unless it is blank. Blank values count as unset. Credentials are trimmed and deduplicated; duplicate credentials share one quota counter. No credentials produces `NoApiKeys`. An invalid value fails with `InvalidEnvironment` and `EnvDiagnostic.variable` names the variable; the names are `runtime.env_names`.

| Environment variable | Config field |
| --- | --- |
| `TORN_API_BASE_URL_V2` | `base_url_v2` |
| `TORN_API_BASE_URL_V1` | `base_url_v1` |
| `TORN_HTTP_TIMEOUT_SECS` | `attempt_timeout_ms`, seconds converted with overflow checking |
| `TORN_USER_AGENT` | `user_agent` |
| `TORN_MAX_ATTEMPTS` | `max_attempts` |
| `TORN_NETWORK_RETRY_BACKOFF_MS` | `backoff_ms` |
| `TORN_RATE_LIMIT_PER_KEY_PER_MIN` | `per_key_per_minute` |
| `TORN_RATE_LIMIT_PER_IP_PER_MIN` | `per_ip_per_minute` |
| `TORN_MAX_IN_FLIGHT` | `max_in_flight` |
| `TORN_CACHE_TTL_SECS` | `default_cache_ttl_ms` and `memory_cache = true` (engine-owned `MemoryCache`) |
| `TORN_VALIDATION` | `decode_mode` (`tolerant` or `strict`) |

Numeric environment settings require positive decimal digits after trimming surrounding whitespace; signs, suffixes, zero, and overflow fail explicitly. Base URL environment settings require HTTP or HTTPS and reject credentials, query strings, and fragments. No additional aliases are silently read.

## Quotas, retry, and cancelation

Accounting belongs to one client in this process. Separate clients, other processes, and external applications do not share counters (`noteSend` can account external sends). Budgets are sliding windows: a log of send times over `rate_window_ms` (60 s), never calendar minutes. Keys rotate round-robin over healthy keys. Keys listed together in `Config.key_groups`, or found to share an owner by `detectKeys` (key/info), share one budget, because Torn limits per user. Every send also takes a slot in one client-wide per-IP budget (`Config.per_ip_per_minute`, default 5000 per rolling 60 s, Torn's per-IP limit); zero is rejected.

Quota sleepers release the semaphore, so a caller waiting for budget cannot occupy the only permit. The in-flight permit is held only for the send itself, never during backoff. The accounting reservation is charged before the transport call; a canceled or failed attempt consumes a window slot. Reports are successful contributions; `Report.sends` counts the HTTP sends behind each.

Classification is by Torn error code (policy generated from `spec/shared/error-codes.json`) and HTTP status, never by message text:

| Action | Codes | Behavior |
| --- | --- | --- |
| `rotate_key` | 2, 10, 13, 14, 16, 18 | Retry immediately with the next healthy key; no attempt consumed. 2/10/13/18 disable the key for the client lifetime, 14 until the next UTC midnight, 16 only skips it for this request. With every key disabled the response is flagged `no_usable_keys`. |
| `wait_rate_window` | 5 | Mark the key group rate limited until its window frees; rotate at once to a key with budget, else sleep until the earliest key frees. The first code 5 per key in a request does not consume an attempt. |
| `retry_backoff` | 12, 17, 24, 31; HTTP 429/500/502/503/504; network errors | Exponential backoff `backoff_ms * 2^(n-1)` capped at `max_backoff_ms`, full jitter (`jitter = .none` for tests); `Retry-After` (delta seconds or IMF-fixdate) replaces it, capped at `retry_after_cap_ms`. |
| `reroute_version` | 22, 23 | Returned to the typed client, which re-plans once on the other API version. |
| `fail` | all others, unknown codes | Returned immediately. |

Allocation failure, cancelation, and an oversized response are terminal.

Per-request options override attempts, timeout, pinned key, minimum key access (`check_access`), cache TTL, and an absolute outer `deadline_ms`. The outer deadline includes quota waits, semaphore waits, retries, and network I/O. Caller-side serialization can use the public `Client.check(options)` to observe cancelation and that deadline.

The timer race cancels and joins the losing task. Completed allocated responses from a race are explicitly drained and released. Semaphore, quota, backoff, and native network/body-read paths use the backend's cancelation facilities. The application cancels its surrounding Io task to cancel a call. Scheduler injection supplies a clock and wait callback for deterministic tests; callbacks must remain cancelable. Observer callbacks run outside the accounting lock and must be thread safe, fast, and non-reentrant with respect to the client.

## Transport and credential handling

Keys are held in redacting wrappers (`torn.Secret`, `torn.Secrets`); no public struct holds raw key bytes, so `{f}`, `{any}` and JSON serialization print `***` plus at most the last four characters. `Secret.expose()` is the only way to the bytes. The SDK itself does not log credentials or format request URLs into errors. Never serialize credentials manually or place them in query filters. Injectable transports must obey the same confidentiality and body-size contracts.

## Default transport

The default transport uses `std.http.Client` for HTTP and TLS with the system trust roots and verifies the hostname and certificate chain. `runtime.Client.init` creates one pooled `std.http.Client` (`transport.Pool`) shared by every send, so connections are kept alive and the CA bundle is scanned once. The API key is sent only in the `Authorization: ApiKey ...` header, for v1 and v2 alike; request URLs, reports, hooks and errors never contain it. Redirects are returned, not followed. An oversized JSON or CSV body (declared or streamed) fails with `ResponseTooLarge`; no partial body is returned as a success. The transport requests identity encoding and rejects unexpected compressed responses. There is no proxy support, and proxy environment variables are never read.

Zig 0.17.0 optimization names are `debug`, `safe`, `fast`, and `small`: for example, `zig build test -Doptimize=safe`. These correspond to the familiar debug, optimized-with-safety, optimized-for-speed, and optimized-for-size behaviors. This project tests runtime behavior with safety disabled as well as enabled.
