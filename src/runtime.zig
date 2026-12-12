const std = @import("std");
pub const transport = @import("transport.zig");
const errors = @import("errors.zig");
const version = @import("version.zig");
const shared = @import("generated/shared.zig");

pub const AccessLevel = shared.AccessLevel;
pub const KeyHint = transport.KeyHint;
/// Redacting key wrappers: no public struct holds raw key bytes.
pub const Secret = transport.Secret;
pub const Secrets = transport.Secrets;
pub const Jitter = enum { full, none };
/// Decode strictness; mirrors `model.Mode`.
pub const DecodeMode = enum { tolerant, strict };
/// Known access level of a configured key, e.g. from a stored `key/info` result.
pub const KeyAccess = struct {
    key: Secret,
    level: AccessLevel,
    pub fn format(self: KeyAccess, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("KeyAccess{{ key={f}, level={s} }}", .{ self.key, @tagName(self.level) });
    }
};

pub const Config = struct {
    /// API keys, e.g. `.keys = .of(&.{key_a, key_b})`. Redacted on every format path.
    keys: Secrets,
    user_agent: []const u8 = version.user_agent,
    /// Opt in to Torn's v2 HTTP status codes (`X-Http-Status-Codes: true`, never
    /// sent to v1). Torn then answers errors with their real status instead of
    /// 200; the JSON error envelope is decoded either way. Torn announced this
    /// becomes the v2 default on June 1, 2027.
    http_status_codes: bool = false,
    base_url_v2: []const u8 = "https://api.torn.com/v2",
    base_url_v1: []const u8 = "https://api.torn.com",
    attempt_timeout_ms: u32 = 30_000,
    /// Total HTTP sends per logical request, retries included. Key rotations
    /// (`rotate_key` codes, and code 5 moving to another key) do not count.
    max_attempts: u32 = errors.retry.max_attempts,
    /// Exponential backoff base: delay(n) = backoff_ms * 2^(n-1), capped.
    backoff_ms: u32 = errors.retry.base_delay_ms,
    max_backoff_ms: u32 = errors.retry.max_delay_ms,
    retry_after_cap_ms: u32 = errors.retry.retry_after_cap_ms,
    jitter: Jitter = if (errors.retry.jitter_full) .full else .none,
    max_in_flight: u32 = 8,
    /// Sliding-window budget per key group (one Torn user) over `rate_window_ms`.
    per_key_per_minute: u32 = 100,
    /// One client-wide sliding-window budget for this machine's IP across every key
    /// (Torn: 5,000 requests per minute per IP). There is no proxy support: Torn
    /// does not allow API traffic to be routed through proxies, and code 8 fails.
    per_ip_per_minute: u32 = 5000,
    rate_window_ms: u32 = 60_000,
    max_body_bytes: usize = 64 * 1024 * 1024,
    /// Keys of one Torn user share one budget. Unlisted keys form their own group.
    key_groups: []const Secrets = &.{},
    /// Known key access levels. `Client.detectKeys` fills the rest from key/info.
    key_access: []const KeyAccess = &.{},
    /// Refuse, before sending, calls whose required level no usable key has.
    check_access: bool = false,
    /// Run `key/info` for every key once, before the first typed call, to learn access
    /// levels and group keys of the same owner.
    detect_key_owners: bool = false,
    /// Client-wide decode mode default: tolerant unless set; a call's
    /// `client.Options.mode` overrides it. `TORN_VALIDATION=strict` sets it from the env.
    decode_mode: DecodeMode = .tolerant,
    /// Response cache lifetime for calls without documented upstream cache metadata when a
    /// cache is attached: the spec's documented global cache window, 29 s.
    default_cache_ttl_ms: u32 = 29_000,
    /// Attach an engine-owned `MemoryCache` at init. Off by default;
    /// `TORN_CACHE_TTL_SECS` turns it on with that default lifetime.
    memory_cache: bool = false,

    pub fn format(_: Config, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll("Config{redacted}");
    }
    pub fn jsonStringify(_: Config, writer: anytype) !void {
        try writer.write(.{ .configuration = "redacted" });
    }
};

pub const Options = struct {
    attempts: ?u32 = null,
    timeout_ms: ?u32 = null,
    deadline_ms: ?i64 = null,
    /// API version of the URL (both authenticate with the header).
    api_version: u8 = 2,
    /// Operation id or label reported to hooks.
    operation: []const u8 = "",
    /// Skip keys whose known access level is below this.
    min_access: ?AccessLevel = null,
    /// Pin one key index (used by key/info detection).
    key: ?usize = null,
    /// Cache a successful response for this long when a cache is attached.
    cache_ttl_ms: ?u32 = null,
    /// A caller-supplied key (for example a `key` query parameter) sent in the
    /// Authorization header instead of a pool key. A key of the pool pins that
    /// key; any other key is sent as is, without failover.
    forced_key: ?Secret = null,
};

/// Inject both clock and wait to advance deterministic quota/retry tests.
pub const Scheduler = struct {
    context: ?*anyopaque = null,
    now_fn: *const fn (?*anyopaque, std.Io) i64 = realNow,
    wait_fn: *const fn (?*anyopaque, std.Io, u64) anyerror!void = realWait,

    fn realNow(_: ?*anyopaque, io: std.Io) i64 {
        return std.Io.Clock.real.now(io).toMilliseconds();
    }
    fn realWait(_: ?*anyopaque, io: std.Io, ms: u64) !void {
        try std.Io.sleep(io, .fromMilliseconds(@intCast(@min(ms, std.math.maxInt(i64)))), .awake);
    }
};

pub const UsageObserver = struct {
    context: ?*anyopaque = null,
    /// Runs outside the accounting lock; callback must be thread safe. The last
    /// Arguments: the key index and the absolute minute of the send (now / 60 000).
    on_send: *const fn (?*anyopaque, usize, i64) void,
};

/// Redacted request lifecycle data for hooks. `url` never contains a key.
pub const Event = struct {
    operation: []const u8,
    url: []const u8,
    /// 1-based send number within the logical request.
    attempt: u32,
    key: KeyHint,
    status: ?u16 = null,
    api_code: ?u32 = null,
    duration_ms: i64 = 0,
    /// Delay before the next send (on_retry).
    delay_ms: u64 = 0,
    err: ?anyerror = null,
    /// API version of the request URL (1 or 2).
    api_version: u8 = 2,
    /// Torn error code of the response, when there is one.
    pub fn code(self: *const Event) ?errors.TornErrorCode {
        return if (self.api_code) |value| errors.fromInt(value) else null;
    }
    pub fn format(self: Event, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("Event{{ operation={s}, url={s}, attempt={d}, key={f}", .{ self.operation, self.url, self.attempt, self.key });
        if (self.status) |status| try writer.print(", status={d}", .{status});
        if (self.api_code) |value| try writer.print(", code={d}", .{value});
        try writer.writeAll(" }");
    }
};
pub const Hooks = struct {
    context: ?*anyopaque = null,
    /// Hooks run outside every lock and must be thread safe.
    on_request: ?*const fn (?*anyopaque, *const Event) void = null,
    on_response: ?*const fn (?*anyopaque, *const Event) void = null,
    on_retry: ?*const fn (?*anyopaque, *const Event) void = null,
    on_error: ?*const fn (?*anyopaque, *const Event) void = null,
    fn emit(self: Hooks, comptime field: []const u8, event: *const Event) void {
        if (@field(self, field)) |hook| hook(self.context, event);
    }
};

/// Pluggable response cache. Keys are `<identity> <url>`: the identity of the key
/// that sends (owner id when known, else a key fingerprint) and the request URL, which
/// never contains a key. Only successful, non-error bodies are stored.
pub const Cache = struct {
    context: ?*anyopaque = null,
    /// Returns an owned copy of a fresh body, or null.
    get_fn: *const fn (?*anyopaque, std.mem.Allocator, []const u8, i64) ?[]u8,
    put_fn: *const fn (?*anyopaque, []const u8, []const u8, i64) void,
};
/// Thread-safe in-memory TTL cache with a bounded entry count (oldest evicted first).
pub const MemoryCache = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    entries: std.StringArrayHashMapUnmanaged(Entry) = .empty,
    max_entries: usize = 1024,
    const Entry = struct { body: []u8, expires_ms: i64 };
    pub fn init(allocator: std.mem.Allocator, io: std.Io) MemoryCache {
        return .{ .allocator = allocator, .io = io };
    }
    pub fn deinit(self: *MemoryCache) void {
        var it = self.entries.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.body);
        }
        self.entries.deinit(self.allocator);
        self.* = undefined;
    }
    /// Number of stored entries (fresh or expired).
    pub fn len(self: *MemoryCache) usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.entries.count();
    }
    pub fn isEmpty(self: *MemoryCache) bool {
        return self.len() == 0;
    }
    pub fn cache(self: *MemoryCache) Cache {
        return .{ .context = self, .get_fn = get, .put_fn = put };
    }
    fn get(context: ?*anyopaque, allocator: std.mem.Allocator, key: []const u8, now: i64) ?[]u8 {
        const self: *MemoryCache = @ptrCast(@alignCast(context.?));
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const entry = self.entries.get(key) orelse return null;
        if (entry.expires_ms <= now) return null;
        return allocator.dupe(u8, entry.body) catch null;
    }
    fn put(context: ?*anyopaque, key: []const u8, body: []const u8, expires_ms: i64) void {
        const self: *MemoryCache = @ptrCast(@alignCast(context.?));
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const owned_body = self.allocator.dupe(u8, body) catch return;
        if (self.entries.getPtr(key)) |existing| {
            self.allocator.free(existing.body);
            existing.* = .{ .body = owned_body, .expires_ms = expires_ms };
            return;
        }
        const owned_key = self.allocator.dupe(u8, key) catch {
            self.allocator.free(owned_body);
            return;
        };
        if (self.entries.count() >= self.max_entries) {
            const oldest_key = self.entries.keys()[0];
            const oldest = self.entries.values()[0];
            self.entries.orderedRemoveAt(0);
            self.allocator.free(oldest_key);
            self.allocator.free(oldest.body);
        }
        self.entries.put(self.allocator, owned_key, .{ .body = owned_body, .expires_ms = expires_ms }) catch {
            self.allocator.free(owned_key);
            self.allocator.free(owned_body);
        };
    }
};

pub const KeyStatus = enum { healthy, rate_limited, disabled };
/// Redacted per-key introspection.
pub const KeyState = struct {
    /// Index of the key in the configured (deduplicated) pool.
    index: usize,
    key: KeyHint,
    status: KeyStatus,
    /// Rate-limited or temporarily disabled until this time (ms since epoch).
    until_ms: ?i64 = null,
    /// Torn error code that disabled the key.
    reason: ?u32 = null,
    /// Requests left in the key group's current sliding window.
    remaining: u32,
    access: ?AccessLevel = null,
    group: usize,
    /// Torn user id of the key owner, when learned from key/info.
    owner: ?i64 = null,
    pub fn format(self: KeyState, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("KeyState{{ index={d}, key={f}, status={s}, remaining={d}, group={d} }}", .{ self.index, self.key, @tagName(self.status), self.remaining, self.group });
    }
};

/// Ordered log of send times; a sliding window, not calendar minutes.
const Window = struct {
    times: std.ArrayList(i64) = .empty,
    head: usize = 0,
    fn count(self: *const Window) usize {
        return self.times.items.len - self.head;
    }
    fn prune(self: *Window, now: i64, span: i64) void {
        while (self.head < self.times.items.len and self.times.items[self.head] <= now - span) self.head += 1;
        if (self.head > 64 and self.head * 2 > self.times.items.len) {
            const live = self.times.items[self.head..];
            std.mem.copyForwards(i64, self.times.items[0..live.len], live);
            self.times.shrinkRetainingCapacity(live.len);
            self.head = 0;
        }
    }
    /// Time at which one more send fits, given `limit` sends per `span`.
    fn freeAt(self: *const Window, now: i64, limit: u32, span: i64) i64 {
        if (self.count() < limit) return now;
        return self.times.items[self.times.items.len - limit] + span;
    }
    fn oldest(self: *const Window) ?i64 {
        return if (self.count() > 0) self.times.items[self.head] else null;
    }
    fn record(self: *Window, allocator: std.mem.Allocator, at: i64) !void {
        // Sends arrive in time order; preloaded history may not, so keep it sorted.
        var index = self.times.items.len;
        while (index > self.head and self.times.items[index - 1] > at) index -= 1;
        try self.times.insert(allocator, index, at);
    }
    fn deinit(self: *Window, allocator: std.mem.Allocator) void {
        self.times.deinit(allocator);
    }
};
const KeySlot = struct {
    secret: Secret,
    group: usize,
    disabled: bool = false,
    /// Null with `disabled` means for the client lifetime.
    disabled_until: ?i64 = null,
    reason: ?u32 = null,
    access: ?AccessLevel = null,
    owner: ?i64 = null,
};
const Group = struct { window: Window = .{}, rate_limited_until: i64 = std.math.minInt(i64) };
const IpSlot = struct { window: Window = .{} };

pub const Client = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    config: Config,
    wire: transport.Transport,
    scheduler: Scheduler = .{},
    observer: ?UsageObserver = null,
    hooks: Hooks = .{},
    /// Optional response cache (off by default).
    cache: ?Cache = null,
    mutex: std.Io.Mutex = .init,
    permits: std.Io.Semaphore,
    /// Owned copies of the configured keys (redacting wrappers).
    keys: []Secret,
    slots: []KeySlot,
    groups: []Group,
    /// The single IP budget.
    ip: IpSlot = .{},
    next_key: usize = 0,
    pool: ?*transport.Pool = null,
    /// Cache created for `Config.memory_cache`, released by `deinit`.
    owned_cache: ?*MemoryCache = null,
    prng: std.Random.DefaultPrng,
    /// Code of the most recent key-disabling error (for "no usable keys" reports).
    last_disable_code: ?u32 = null,
    detection: std.atomic.Value(u8) = .init(0),

    pub fn format(_: Client, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll("Client{redacted}");
    }
    pub fn jsonStringify(_: Client, writer: anytype) !void {
        try writer.write(.{ .client = "redacted" });
    }

    /// Allocator must support concurrent calls. Client must remain at a stable
    /// address and outlive every execute; join/cancel callers before deinit.
    /// With the default transport, one pooled HTTP client is shared by all sends.
    pub fn init(allocator: std.mem.Allocator, io: std.Io, config: Config, wire: transport.Transport) !Client {
        if (config.attempt_timeout_ms == 0 or config.max_attempts == 0 or config.max_in_flight == 0 or config.backoff_ms == 0 or
            config.per_key_per_minute == 0 or config.per_ip_per_minute == 0 or config.max_body_bytes == 0 or config.rate_window_ms == 0)
            return error.InvalidConfiguration;
        var keys: std.ArrayList([]const u8) = .empty;
        errdefer {
            for (keys.items) |key| allocator.free(key);
            keys.deinit(allocator);
        }
        for (config.keys.expose()) |raw| {
            const key = std.mem.trim(u8, raw, " \t\r\n");
            if (key.len == 0) continue;
            var duplicate = false;
            for (keys.items) |existing| if (std.mem.eql(u8, existing, key)) {
                duplicate = true;
                break;
            };
            if (duplicate) continue;
            const owned = try allocator.dupe(u8, key);
            errdefer allocator.free(owned);
            try keys.append(allocator, owned);
        }
        if (keys.items.len == 0) return error.NoApiKeys;
        const slots = try allocator.alloc(KeySlot, keys.items.len);
        errdefer allocator.free(slots);
        const groups = try allocator.alloc(Group, keys.items.len);
        errdefer allocator.free(groups);
        @memset(groups, .{});
        for (keys.items, slots, 0..) |key, *slot, i| {
            slot.* = .{ .secret = .init(key), .group = i };
            // Declared groups share the window of their first configured member.
            for (config.key_groups) |members| {
                var first: ?usize = null;
                var member = false;
                for (members.expose()) |raw_member| {
                    const name = std.mem.trim(u8, raw_member, " \t\r\n");
                    for (keys.items[0..i], 0..) |prior, j| if (first == null and std.mem.eql(u8, prior, name)) {
                        first = j;
                    };
                    if (std.mem.eql(u8, name, key)) member = true;
                }
                if (member) if (first) |j| {
                    slot.group = slots[j].group;
                };
            }
            for (config.key_access) |known| if (std.mem.eql(u8, std.mem.trim(u8, known.key.expose(), " \t\r\n"), key)) {
                slot.access = known.level;
            };
        }
        const agent = try allocator.dupe(u8, config.user_agent);
        errdefer allocator.free(agent);
        const base_v2 = try allocator.dupe(u8, config.base_url_v2);
        errdefer allocator.free(base_v2);
        const base_v1 = try allocator.dupe(u8, config.base_url_v1);
        errdefer allocator.free(base_v1);
        var effective_wire = wire;
        var pool: ?*transport.Pool = null;
        if (wire.context == null and wire.send_fn == transport.nativeSend) {
            const created = try allocator.create(transport.Pool);
            created.* = .init(allocator, io);
            pool = created;
            effective_wire = created.transport();
        }
        errdefer if (pool) |p| {
            p.deinit();
            allocator.destroy(p);
        };
        var owned_cache: ?*MemoryCache = null;
        if (config.memory_cache) {
            const memory = try allocator.create(MemoryCache);
            memory.* = .init(allocator, io);
            owned_cache = memory;
        }
        errdefer if (owned_cache) |memory| {
            memory.deinit();
            allocator.destroy(memory);
        };
        var seed: [8]u8 = undefined;
        io.random(&seed);
        const owned_keys = try allocator.alloc(Secret, keys.items.len);
        for (owned_keys, keys.items) |*owned, key| owned.* = .init(key);
        keys.deinit(allocator);
        var owned_config = config;
        owned_config.user_agent = agent;
        owned_config.base_url_v2 = base_v2;
        owned_config.base_url_v1 = base_v1;
        // The owned keys live in `Client.keys`; the borrowed caller list is dropped.
        owned_config.keys = .{};
        owned_config.key_groups = &.{};
        owned_config.key_access = &.{};
        for (slots, owned_keys) |*slot, key| slot.secret = key;
        return .{
            .allocator = allocator,
            .io = io,
            .config = owned_config,
            .wire = effective_wire,
            .keys = owned_keys,
            .slots = slots,
            .groups = groups,
            .pool = pool,
            .owned_cache = owned_cache,
            .cache = if (owned_cache) |memory| memory.cache() else null,
            .prng = .init(std.mem.readInt(u64, &seed, .little)),
            .permits = .{ .permits = config.max_in_flight },
        };
    }

    pub fn deinit(self: *Client) void {
        if (self.owned_cache) |memory| {
            memory.deinit();
            self.allocator.destroy(memory);
        }
        if (self.pool) |p| {
            p.deinit();
            self.allocator.destroy(p);
        }
        for (self.keys) |key| self.allocator.free(key.expose());
        self.allocator.free(self.keys);
        for (self.groups) |*group| group.window.deinit(self.allocator);
        self.allocator.free(self.groups);
        self.ip.window.deinit(self.allocator);
        self.allocator.free(self.slots);
        self.allocator.free(self.config.user_agent);
        self.allocator.free(self.config.base_url_v2);
        self.allocator.free(self.config.base_url_v1);
        self.* = undefined;
    }

    /// Reads an explicit environment snapshot, avoiding global mutable state.
    /// TORN_API_KEYS takes precedence over TORN_API_KEY; blank values count as unset.
    /// `diagnostic.variable` names the variable of an `InvalidEnvironment` error.
    pub fn initFromEnvironment(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ.Map, wire: transport.Transport) !Client {
        return initFromEnvironmentDiagnostic(allocator, io, environ, wire, null);
    }
    pub fn initFromEnvironmentDiagnostic(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ.Map, wire: transport.Transport, diagnostic: ?*EnvDiagnostic) !Client {
        var env = try EnvConfig.fromMap(allocator, environ, diagnostic);
        defer env.deinit();
        return init(allocator, io, env.config, wire);
    }
    /// `initFromEnvironment` plus `./.env`: variables from the process
    /// environment win over the file; a missing file is ignored.
    pub fn fromEnv(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ.Map, wire: transport.Transport, diagnostic: ?*EnvDiagnostic) !Client {
        var merged = try environ.clone(allocator);
        defer merged.deinit();
        try loadDotenv(allocator, io, std.Io.Dir.cwd(), ".env", &merged);
        return initFromEnvironmentDiagnostic(allocator, io, merged, wire, diagnostic);
    }

    pub fn now(self: *Client) i64 {
        return self.scheduler.now_fn(self.scheduler.context, self.io);
    }

    /// Check this during caller-side planning, serialization and decoding loops.
    pub fn check(self: *Client, options: Options) !void {
        try self.io.checkCancel();
        if (options.deadline_ms) |deadline| if (self.now() >= deadline) return error.Timeout;
    }

    fn wait(self: *Client, options: Options, ms: u64) !void {
        try self.check(options);
        var actual = ms;
        if (options.deadline_ms) |deadline| {
            const remaining = deadline - self.now();
            if (remaining <= 0) return error.Timeout;
            actual = @min(ms, @as(u64, @intCast(remaining)));
        }
        try self.scheduler.wait_fn(self.scheduler.context, self.io, actual);
        try self.check(options);
    }

    /// Redacted per-key state. Caller owns the returned slice.
    pub fn keyStates(self: *Client, allocator: std.mem.Allocator) ![]KeyState {
        const out = try allocator.alloc(KeyState, self.slots.len);
        errdefer allocator.free(out);
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const at = self.now();
        self.refresh(at);
        for (self.slots, out, 0..) |slot, *state, index| {
            const group = &self.groups[slot.group];
            const used = group.window.count();
            state.* = .{
                .key = slot.secret.hint(),
                .status = if (slot.disabled) .disabled else if (group.rate_limited_until > at) .rate_limited else .healthy,
                .until_ms = if (slot.disabled) slot.disabled_until else if (group.rate_limited_until > at) group.rate_limited_until else null,
                .reason = slot.reason,
                .remaining = if (used >= self.config.per_key_per_minute) 0 else self.config.per_key_per_minute - @as(u32, @intCast(used)),
                .access = slot.access,
                .group = slot.group,
                .owner = slot.owner,
                .index = index,
            };
        }
        return out;
    }
    /// Records the access level learned for a key.
    /// Records the Torn user owning a key (also the cache identity of its responses).
    pub fn setKeyOwner(self: *Client, key_index: usize, owner: ?i64) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        self.slots[key_index].owner = owner;
    }
    /// Index of `key` in the pool, if configured.
    pub fn keyIndex(self: *const Client, key: []const u8) ?usize {
        const wanted = std.mem.trim(u8, key, " \t\r\n");
        for (self.keys, 0..) |candidate, i| if (candidate.eql(wanted)) return i;
        return null;
    }
    /// Cache identity of the key that would serve `options`: `owner:<id>` when the
    /// owner is known, else `key:<fingerprint>` (16 hex digits of the key's SHA-256).
    fn cacheIdentity(self: *Client, options: Options, foreign: ?Secret, buffer: []u8) ![]const u8 {
        if (foreign) |key| return fingerprint(key, buffer);
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        var chosen: ?usize = options.key;
        if (chosen == null) for (0..self.keys.len) |offset| {
            const index = (self.next_key + offset) % self.keys.len;
            const slot = self.slots[index];
            if (slot.disabled) continue;
            if (options.min_access) |need| if (slot.access) |have| {
                if (have != .custom and need != .custom and @backingInt(have) < @backingInt(need)) continue;
            };
            chosen = index;
            break;
        };
        const index = chosen orelse return error.NoUsableKeys;
        if (index >= self.slots.len) return error.InvalidKey;
        if (self.slots[index].owner) |owner| return std.fmt.bufPrint(buffer, "owner:{d}", .{owner});
        return fingerprint(self.slots[index].secret, buffer);
    }
    fn identityOf(self: *Client, key_index: ?usize, foreign: ?Secret, buffer: []u8) ![]const u8 {
        if (foreign) |key| return fingerprint(key, buffer);
        const index = key_index orelse return error.InvalidKey;
        try self.mutex.lock(self.io);
        const owner = self.slots[index].owner;
        self.mutex.unlock(self.io);
        if (owner) |id| return std.fmt.bufPrint(buffer, "owner:{d}", .{id});
        return fingerprint(self.keys[index], buffer);
    }
    pub fn setKeyAccess(self: *Client, key_index: usize, level: ?AccessLevel) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        self.slots[key_index].access = level;
    }
    /// Makes `key_index` share the rate budget of `with_index` (same Torn user).
    pub fn joinKeyGroup(self: *Client, key_index: usize, with_index: usize) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const target = self.slots[with_index].group;
        const source = self.slots[key_index].group;
        if (target == source) return;
        for (self.groups[source].window.times.items[self.groups[source].window.head..]) |at| try self.groups[target].window.record(self.allocator, at);
        self.groups[target].rate_limited_until = @max(self.groups[target].rate_limited_until, self.groups[source].rate_limited_until);
        for (self.slots) |*slot| if (slot.group == source) {
            slot.group = target;
        };
    }
    /// Accounts a send made outside this client (another process, a restored budget or a
    /// test preload) against the key's group window.
    pub fn noteSend(self: *Client, key_index: usize, at_ms: i64) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        try self.groups[self.slots[key_index].group].window.record(self.allocator, at_ms);
    }

    /// Expires temporary key/route states and prunes windows. Caller holds the mutex.
    fn refresh(self: *Client, at: i64) void {
        const span: i64 = self.config.rate_window_ms;
        for (self.slots) |*slot| if (slot.disabled) if (slot.disabled_until) |until| if (until <= at) {
            slot.* = .{ .secret = slot.secret, .group = slot.group, .access = slot.access, .owner = slot.owner };
        };
        for (self.groups) |*group| group.window.prune(at, span);
        self.ip.window.prune(at, span);
    }
    fn keyEligible(self: *Client, index: usize, options: Options, excluded: []const bool) bool {
        const slot = self.slots[index];
        if (slot.disabled or excluded[index]) return false;
        if (options.key) |pinned| if (pinned != index) return false;
        if (options.min_access) |need| if (slot.access) |have| {
            if (have != .custom and need != .custom and @backingInt(have) < @backingInt(need)) return false;
        };
        return true;
    }

    const Reservation = struct { key: usize, at: i64 };
    /// Picks a healthy key (round-robin) with sliding-window budget while the IP budget
    /// allows a send, sleeping only when none can send.
    fn reserve(self: *Client, options: Options, excluded: []const bool) !Reservation {
        if (options.key) |key| if (key >= self.keys.len) return error.InvalidKey;
        const span: i64 = self.config.rate_window_ms;
        while (true) {
            try self.check(options);
            if (options.deadline_ms) |deadline| {
                const remaining = deadline - self.now();
                if (remaining <= 0) return error.Timeout;
                try self.permits.waitTimeout(self.io, .{ .duration = .{ .raw = .fromMilliseconds(remaining), .clock = .awake } });
            } else try self.permits.wait(self.io);
            var held = true;
            errdefer if (held) self.permits.post(self.io);
            try self.mutex.lock(self.io);
            const at = self.now();
            self.refresh(at);
            var chosen: ?Reservation = null;
            var wake: i64 = std.math.maxInt(i64);
            var any_key = false;
            var any_enabled = false;
            var access_blocked = false;
            for (0..self.keys.len) |index| {
                if (!self.slots[index].disabled) any_enabled = true;
                if (!self.slots[index].disabled and !excluded[index] and options.min_access != null and !self.keyEligible(index, options, excluded)) access_blocked = true;
            }
            const ip_free = self.ip.window.freeAt(at, self.config.per_ip_per_minute, span);
            for (0..self.keys.len) |offset| {
                const ki = (self.next_key + offset) % self.keys.len;
                if (!self.keyEligible(ki, options, excluded)) continue;
                any_key = true;
                const group = &self.groups[self.slots[ki].group];
                const key_free = @max(group.rate_limited_until, group.window.freeAt(at, self.config.per_key_per_minute, span));
                const ready = @max(key_free, ip_free);
                if (ready <= at) {
                    group.window.record(self.allocator, at) catch |err| {
                        self.mutex.unlock(self.io);
                        return err;
                    };
                    self.ip.window.record(self.allocator, at) catch |err| {
                        self.mutex.unlock(self.io);
                        return err;
                    };
                    self.next_key = (ki + 1) % self.keys.len;
                    chosen = .{ .key = ki, .at = at };
                    break;
                }
                wake = @min(wake, ready);
            }
            self.mutex.unlock(self.io);
            if (chosen) |selection| {
                if (self.observer) |observer| observer.on_send(observer.context, selection.key, @divFloor(at, 60_000));
                return selection;
            }
            self.permits.post(self.io);
            held = false;
            if (!any_key) {
                if (access_blocked) return error.AccessLevelInsufficient;
                return if (any_enabled) error.KeysExhausted else error.NoUsableKeys;
            }
            try self.wait(options, @intCast(@max(1, wake - at)));
        }
    }

    const Race = union(enum) { response: anyerror!transport.Response, timeout: anyerror!void };
    fn timer(io: std.Io, ms: u32) !void {
        try std.Io.sleep(io, .fromMilliseconds(ms), .awake);
    }
    fn send(self: *Client, request: transport.Request, timeout: u32) !transport.Response {
        var buffer: [2]Race = undefined;
        var select: std.Io.Select(Race) = .init(self.io, &buffer);
        defer while (select.cancel()) |result| switch (result) {
            .response => |value| {
                if (value) |owned| {
                    var response = owned;
                    response.deinit();
                } else |_| {}
            },
            .timeout => {},
        };
        try select.concurrent(.response, transport.Transport.send, .{ self.wire, self.allocator, self.io, request });
        try select.concurrent(.timeout, timer, .{ self.io, timeout });
        return switch (try select.await()) {
            .response => |result| result,
            .timeout => |result| blk: {
                try result;
                break :blk error.Timeout;
            },
        };
    }

    /// Exponential backoff with optional full jitter; `retry` is 1-based.
    pub fn backoffDelay(self: *Client, retry: u32) u64 {
        const shift: u6 = @intCast(@min(retry -| 1, 32));
        const base: u64 = self.config.backoff_ms;
        const raw = std.math.mul(u64, base, @as(u64, 1) << shift) catch std.math.maxInt(u64);
        const capped = @min(raw, @as(u64, self.config.max_backoff_ms));
        if (self.config.jitter == .none or capped == 0) return capped;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.prng.random().uintAtMost(u64, capped);
    }
    fn retryDelay(self: *Client, retry: u32, retry_after_ms: u64) u64 {
        if (retry_after_ms > 0) return @min(retry_after_ms, @as(u64, self.config.retry_after_cap_ms));
        return self.backoffDelay(retry);
    }

    fn markKey(self: *Client, selected: Reservation, code: u32, info: *const errors.CodeInfo, excluded: []bool) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        excluded[selected.key] = true;
        const slot = &self.slots[selected.key];
        switch (info.disable_key) {
            .none => {},
            .client_lifetime => {
                slot.disabled = true;
                slot.disabled_until = null;
                slot.reason = code;
                self.last_disable_code = code;
            },
            .until_utc_midnight => {
                slot.disabled = true;
                slot.disabled_until = (@divFloor(selected.at, std.time.ms_per_day) + 1) * std.time.ms_per_day;
                slot.reason = code;
                self.last_disable_code = code;
            },
        }
    }
    /// Code 5: the key's group is limited until its window frees.
    fn markRateLimited(self: *Client, selected: Reservation) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const at = self.now();
        const span: i64 = self.config.rate_window_ms;
        const group = &self.groups[self.slots[selected.key].group];
        group.window.prune(at, span);
        const until = if (group.window.oldest()) |oldest| oldest + span else at + span;
        group.rate_limited_until = @max(group.rate_limited_until, @max(until, at + 1));
    }
    /// Executes one logical request with key failover, sliding-window rate limits, and
    /// retries classified by Torn error code and HTTP status. Returns the owned
    /// HTTP response, including terminal error envelopes; `no_usable_keys` is set when
    /// every key was disabled while serving it. Errors: transport failures after
    /// retries, Timeout/Canceled, NoUsableKeys (no key enabled before any send),
    /// AccessLevelInsufficient (check_access refused every key).
    pub fn execute(self: *Client, url: []const u8, requested: Options) !transport.Response {
        var options = requested;
        const max_attempts = options.attempts orelse self.config.max_attempts;
        if (max_attempts == 0 or (options.timeout_ms orelse self.config.attempt_timeout_ms) == 0) return error.InvalidConfiguration;
        // A caller-supplied key travels in the header; a pool key is pinned.
        var foreign: ?Secret = null;
        if (options.forced_key) |forced| {
            if (self.keyIndex(forced.expose())) |index| options.key = index else foreign = forced;
        }
        // Cache entries are scoped to the identity of the sending key.
        const cache_ttl: ?u32 = if (self.cache != null) (options.cache_ttl_ms orelse self.config.default_cache_ttl_ms) else null;
        var identity_buffer: [64]u8 = undefined;
        var cache_key: ?[]u8 = null;
        defer if (cache_key) |key| self.allocator.free(key);
        if (self.cache) |c| if (cache_ttl) |ttl| if (ttl > 0) {
            const identity = self.cacheIdentity(options, foreign, &identity_buffer) catch null;
            if (identity) |id| {
                cache_key = try std.fmt.allocPrint(self.allocator, "{s} {s}", .{ id, url });
                if (c.get_fn(c.context, self.allocator, cache_key.?, self.now())) |body| return .{ .allocator = self.allocator, .status = 200, .body = body, .from_cache = true };
            }
        };
        const excluded = try self.allocator.alloc(bool, self.keys.len);
        defer self.allocator.free(excluded);
        @memset(excluded, false);
        const rate_limited = try self.allocator.alloc(bool, self.keys.len);
        defer self.allocator.free(rate_limited);
        @memset(rate_limited, false);
        var sends: u32 = 0;
        // Every HTTP send; `sends` excludes key failovers, which do not consume attempts.
        var total: u32 = 0;
        var retries: u32 = 0;
        var last: ?transport.Response = null;
        defer if (last) |*response| response.deinit();
        while (true) {
            const selected = self.reserve(options, excluded) catch |err| switch (err) {
                error.NoUsableKeys, error.KeysExhausted => {
                    if (last) |response| {
                        last = null;
                        var final = response;
                        final.no_usable_keys = err == error.NoUsableKeys;
                        return self.finish(final, null, total);
                    }
                    return error.NoUsableKeys;
                },
                else => return err,
            };
            const key = foreign orelse self.keys[selected.key];
            var event: Event = .{ .operation = options.operation, .url = url, .attempt = sends + 1, .key = key.hint(), .api_version = options.api_version };
            self.hooks.emit("on_request", &event);
            const started = self.now();
            // The in-flight permit is held only for the send itself, never while waiting.
            total += 1;
            const result = blk: {
                defer self.permits.post(self.io);
                var timeout = options.timeout_ms orelse self.config.attempt_timeout_ms;
                if (options.deadline_ms) |deadline| {
                    const remaining = deadline - self.now();
                    if (remaining <= 0) return error.Timeout;
                    timeout = @intCast(@min(timeout, @as(u64, @intCast(remaining))));
                }
                break :blk self.send(.{ .url = url, .api_key = key, .user_agent = self.config.user_agent, .max_body_bytes = self.config.max_body_bytes, .http_status_codes = self.config.http_status_codes and options.api_version == 2 }, timeout);
            };
            var response = result catch |err| {
                sends += 1;
                event.err = err;
                event.duration_ms = self.now() - started;
                const fatal = err == error.Canceled or err == error.OutOfMemory or err == error.ResponseTooLarge or err == error.InvalidHeader;
                if (fatal or !errors.retry.network_errors_retry or sends >= max_attempts) {
                    self.hooks.emit("on_error", &event);
                    return err;
                }
                retries += 1;
                event.delay_ms = self.backoffDelay(retries);
                self.hooks.emit("on_retry", &event);
                try self.wait(options, event.delay_ms);
                continue;
            };
            sends += 1;
            if (response.body.len > self.config.max_body_bytes) {
                response.deinit();
                return error.ResponseTooLarge;
            }
            const code = apiCode(response.body);
            response.api_code = code;
            response.key_index = if (foreign == null) selected.key else null;
            response.key_hint = key.hint();
            event.status = response.status;
            event.api_code = code;
            event.duration_ms = self.now() - started;
            self.hooks.emit("on_response", &event);
            if (last) |*previous| previous.deinit();
            last = null;
            const action: errors.Action = if (code) |c| errors.action(errors.fromInt(c)) else if (errors.isHttpRetryStatus(response.status)) .retry_backoff else .fail;
            const failed = code != null or response.status < 200 or response.status >= 300;
            if (!failed) {
                if (self.cache) |c| if (cache_ttl) |ttl| if (ttl > 0) {
                    // Stored under the identity of the key that actually sent.
                    var sent_buffer: [64]u8 = undefined;
                    if (self.identityOf(response.key_index, foreign, &sent_buffer)) |id| {
                        const stored = try std.fmt.allocPrint(self.allocator, "{s} {s}", .{ id, url });
                        defer self.allocator.free(stored);
                        c.put_fn(c.context, stored, response.body, self.now() + ttl);
                    } else |_| {}
                };
                return self.finish(response, selected, total);
            }
            // A caller-supplied key outside the pool has no failover.
            if (foreign != null and (action == .rotate_key or action == .wait_rate_window)) return self.finishError(response, selected, total, &event);
            switch (action) {
                .rotate_key => {
                    // Failover: retry immediately with the next healthy key.
                    self.markKey(selected, code.?, errors.info(errors.fromInt(code.?)).?, excluded) catch |err| {
                        response.deinit();
                        return err;
                    };
                    sends -= 1;
                    last = response;
                    self.hooks.emit("on_retry", &event);
                    continue;
                },
                .wait_rate_window => {
                    self.markRateLimited(selected) catch |err| {
                        response.deinit();
                        return err;
                    };
                    // Moving to another key does not consume an attempt; the
                    // same key hitting code 5 again in this request does.
                    if (!rate_limited[selected.key]) {
                        rate_limited[selected.key] = true;
                        sends -= 1;
                    } else if (sends >= max_attempts) return self.finishError(response, selected, total, &event);
                    last = response;
                    self.hooks.emit("on_retry", &event);
                    continue;
                },
                .retry_backoff => {
                    if (sends >= max_attempts) return self.finishError(response, selected, total, &event);
                    retries += 1;
                    event.delay_ms = self.retryDelay(retries, response.retry_after_ms);
                    response.deinit();
                    self.hooks.emit("on_retry", &event);
                    try self.wait(options, event.delay_ms);
                    continue;
                },
                .fail, .reroute_version => return self.finishError(response, selected, total, &event),
            }
        }
    }
    fn finishError(self: *Client, response: transport.Response, selected: Reservation, sends: u32, event: *const Event) !transport.Response {
        self.hooks.emit("on_error", event);
        return self.finish(response, selected, sends);
    }
    fn finish(self: *Client, response: transport.Response, selected: ?Reservation, sends: u32) !transport.Response {
        var owned = response;
        errdefer owned.deinit();
        owned.sends = sends;
        if (selected == null) {
            if (owned.key_index) |index| owned.key_hint = self.keys[index].hint();
        }
        return owned;
    }

    /// Learns access level and owner of every key from `key/info`: keys
    /// of one owner share a rate budget. Runs once per client when called repeatedly.
    pub fn detectKeys(self: *Client, options: Options) !void {
        if (self.detection.cmpxchgStrong(0, 1, .acq_rel, .acquire) != null) {
            while (self.detection.load(.acquire) == 1) try self.wait(options, 10);
            return;
        }
        errdefer self.detection.store(0, .release);
        const owners = try self.allocator.alloc(?i64, self.keys.len);
        defer self.allocator.free(owners);
        @memset(owners, null);
        const url = try std.fmt.allocPrint(self.allocator, "{s}/key/info", .{std.mem.trimEnd(u8, self.config.base_url_v2, "/")});
        defer self.allocator.free(url);
        for (0..self.keys.len) |index| {
            var pinned = options;
            pinned.key = index;
            pinned.operation = "getKeyInfo";
            var response = self.execute(url, pinned) catch |err| switch (err) {
                error.NoUsableKeys, error.AccessLevelInsufficient => continue,
                else => return err,
            };
            defer response.deinit();
            if (response.api_code != null or response.status != 200) continue;
            const Info = struct { info: struct { access: struct { type: []const u8 }, user: struct { id: i64 } } };
            const parsed = std.json.parseFromSlice(Info, self.allocator, response.body, .{ .ignore_unknown_fields = true }) catch continue;
            defer parsed.deinit();
            try self.setKeyAccess(index, accessFromType(parsed.value.info.access.type));
            owners[index] = parsed.value.info.user.id;
            try self.setKeyOwner(index, parsed.value.info.user.id);
            for (owners[0..index], 0..) |owner, prior| if (owner != null and owner.? == parsed.value.info.user.id) {
                try self.joinKeyGroup(index, prior);
                break;
            };
        }
        self.detection.store(2, .release);
    }
};

/// Environment variable names read by `EnvConfig` / `Client.fromEnv`.
pub const env_names = struct {
    pub const api_key = "TORN_API_KEY";
    pub const api_keys = "TORN_API_KEYS";
    pub const base_url_v2 = "TORN_API_BASE_URL_V2";
    pub const base_url_v1 = "TORN_API_BASE_URL_V1";
    pub const user_agent = "TORN_USER_AGENT";
    pub const http_timeout_secs = "TORN_HTTP_TIMEOUT_SECS";
    pub const max_attempts = "TORN_MAX_ATTEMPTS";
    pub const network_retry_backoff_ms = "TORN_NETWORK_RETRY_BACKOFF_MS";
    pub const rate_limit_per_key_per_min = "TORN_RATE_LIMIT_PER_KEY_PER_MIN";
    pub const rate_limit_per_ip_per_min = "TORN_RATE_LIMIT_PER_IP_PER_MIN";
    pub const max_in_flight = "TORN_MAX_IN_FLIGHT";
    pub const validation = "TORN_VALIDATION";
    pub const cache_ttl_secs = "TORN_CACHE_TTL_SECS";
    pub const http_status_codes = "TORN_HTTP_STATUS_CODES";
};
/// Names the variable that made environment loading fail.
pub const EnvDiagnostic = struct {
    variable: []const u8 = "",
};
/// Runtime configuration read from environment variables. Owns the key and
/// string copies its `config` borrows; release with `deinit` after `Client.init`.
pub const EnvConfig = struct {
    arena: std.heap.ArenaAllocator,
    config: Config,
    pub fn deinit(self: *EnvConfig) void {
        self.arena.deinit();
        self.* = undefined;
    }
    pub fn format(self: EnvConfig, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try self.config.format(writer);
    }
    /// Blank values are unset; numeric values are trimmed; `TORN_API_KEYS` (comma or
    /// semicolon separated) wins over `TORN_API_KEY` unless it is blank.
    pub fn fromMap(allocator: std.mem.Allocator, environ: std.process.Environ.Map, diagnostic: ?*EnvDiagnostic) !EnvConfig {
        var self: EnvConfig = .{ .arena = .init(allocator), .config = .{ .keys = .{} } };
        errdefer self.arena.deinit();
        const a = self.arena.allocator();
        var keys: std.ArrayList([]const u8) = .empty;
        const raw_keys = value(environ, env_names.api_keys) orelse value(environ, env_names.api_key) orelse "";
        var tokens = std.mem.tokenizeAny(u8, raw_keys, ",;\r\n");
        while (tokens.next()) |token| {
            const key = std.mem.trim(u8, token, " \t");
            if (key.len > 0) try keys.append(a, try a.dupe(u8, key));
        }
        var config: Config = .{ .keys = .of(keys.items) };
        if (value(environ, env_names.base_url_v2)) |text| config.base_url_v2 = try a.dupe(u8, text);
        if (value(environ, env_names.base_url_v1)) |text| config.base_url_v1 = try a.dupe(u8, text);
        if (value(environ, env_names.user_agent)) |text| config.user_agent = try a.dupe(u8, text);
        if (value(environ, env_names.http_timeout_secs)) |text| config.attempt_timeout_ms = std.math.mul(u32, try positive(text, env_names.http_timeout_secs, diagnostic), 1000) catch return invalid(env_names.http_timeout_secs, diagnostic);
        if (value(environ, env_names.max_attempts)) |text| config.max_attempts = try positive(text, env_names.max_attempts, diagnostic);
        if (value(environ, env_names.network_retry_backoff_ms)) |text| config.backoff_ms = try positive(text, env_names.network_retry_backoff_ms, diagnostic);
        if (value(environ, env_names.rate_limit_per_key_per_min)) |text| config.per_key_per_minute = try positive(text, env_names.rate_limit_per_key_per_min, diagnostic);
        if (value(environ, env_names.rate_limit_per_ip_per_min)) |text| config.per_ip_per_minute = try positive(text, env_names.rate_limit_per_ip_per_min, diagnostic);
        if (value(environ, env_names.max_in_flight)) |text| config.max_in_flight = try positive(text, env_names.max_in_flight, diagnostic);
        if (value(environ, env_names.validation)) |text| config.decode_mode = std.meta.stringToEnum(DecodeMode, std.mem.trim(u8, text, " \t")) orelse return invalid(env_names.validation, diagnostic);
        if (value(environ, env_names.http_status_codes)) |text| {
            const flag = std.mem.trim(u8, text, " \t");
            if (std.ascii.eqlIgnoreCase(flag, "true") or std.mem.eql(u8, flag, "1")) {
                config.http_status_codes = true;
            } else if (!(std.ascii.eqlIgnoreCase(flag, "false") or std.mem.eql(u8, flag, "0"))) return invalid(env_names.http_status_codes, diagnostic);
        }
        if (value(environ, env_names.cache_ttl_secs)) |text| {
            config.default_cache_ttl_ms = std.math.mul(u32, try positive(text, env_names.cache_ttl_secs, diagnostic), 1000) catch return invalid(env_names.cache_ttl_secs, diagnostic);
            config.memory_cache = true;
        }
        inline for (.{ .{ "base_url_v2", env_names.base_url_v2 }, .{ "base_url_v1", env_names.base_url_v1 } }) |pair| {
            const base = @field(config, pair[0]);
            const uri = std.Uri.parse(base) catch return invalid(pair[1], diagnostic);
            if ((!std.mem.eql(u8, uri.scheme, "http") and !std.mem.eql(u8, uri.scheme, "https")) or uri.host == null or uri.user != null or uri.password != null or uri.query != null or uri.fragment != null) return invalid(pair[1], diagnostic);
        }
        self.config = config;
        return self;
    }
    fn value(environ: std.process.Environ.Map, name: []const u8) ?[]const u8 {
        const text = environ.get(name) orelse return null;
        return if (std.mem.trim(u8, text, " \t\r\n").len == 0) null else text;
    }
    fn invalid(name: []const u8, diagnostic: ?*EnvDiagnostic) error{InvalidEnvironment} {
        if (diagnostic) |d| d.variable = name;
        return error.InvalidEnvironment;
    }
    fn positive(raw: []const u8, name: []const u8, diagnostic: ?*EnvDiagnostic) !u32 {
        const text = std.mem.trim(u8, raw, " \t\r\n");
        if (text.len == 0) return invalid(name, diagnostic);
        for (text) |c| if (c < '0' or c > '9') return invalid(name, diagnostic);
        const number = std.fmt.parseInt(u32, text, 10) catch return invalid(name, diagnostic);
        if (number == 0) return invalid(name, diagnostic);
        return number;
    }
};
/// Adds `NAME=value` lines of a dotenv file to `environ` without overriding variables
/// already present (the process environment wins). Supports comments, `export `,
/// and single or double quotes. A missing file is not an error.
pub fn loadDotenv(allocator: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8, environ: *std.process.Environ.Map) !void {
    const bytes = dir.readFileAlloc(io, path, allocator, .limited(1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer allocator.free(bytes);
    try applyDotenv(bytes, environ);
}
/// Parses dotenv text into `environ` (existing names win).
pub fn applyDotenv(text: []const u8, environ: *std.process.Environ.Map) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        var line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.startsWith(u8, line, "export ")) line = std.mem.trimStart(u8, line["export ".len..], " \t");
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const name = std.mem.trim(u8, line[0..eq], " \t");
        if (name.len == 0) continue;
        var val = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (val.len >= 2 and (val[0] == '"' or val[0] == '\'') and val[val.len - 1] == val[0]) {
            val = val[1 .. val.len - 1];
        } else if (std.mem.indexOf(u8, val, " #")) |comment| val = std.mem.trimEnd(u8, val[0..comment], " \t");
        if (environ.get(name) != null) continue;
        try environ.put(name, val);
    }
}

/// Non-reversible key fingerprint for cache identities: `key:` + 16 hex digits of SHA-256.
fn fingerprint(key: Secret, buffer: []u8) ![]const u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(key.expose(), &digest, .{});
    return std.fmt.bufPrint(buffer, "key:{x}", .{digest[0..8]});
}

/// Maps key/info `access.type` ("Public Only", "Limited Access", ...) to a level.
pub fn accessFromType(text: []const u8) ?AccessLevel {
    const pairs = .{ .{ "Public Only", AccessLevel.public }, .{ "Minimal Access", AccessLevel.minimal }, .{ "Limited Access", AccessLevel.limited }, .{ "Full Access", AccessLevel.full }, .{ "Custom", AccessLevel.custom } };
    inline for (pairs) |pair| if (std.ascii.eqlIgnoreCase(text, pair[0])) return pair[1];
    return null;
}

/// Torn error envelope code (`{"error":{"code":N,...}}`) without parsing large bodies.
pub fn apiCode(body: []const u8) ?u32 {
    const start = std.mem.trimStart(u8, body, " \t\r\n");
    if (start.len == 0 or start[0] != '{') return null;
    const after = std.mem.trimStart(u8, start[1..], " \t\r\n");
    if (!std.mem.startsWith(u8, after, "\"error\"")) return null;
    if (body.len > 64 * 1024) return null;
    var buffer: [4096]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    const Envelope = struct { @"error": ?struct { code: u32 } = null };
    const parsed = std.json.parseFromSliceLeaky(Envelope, fixed.allocator(), body, .{ .ignore_unknown_fields = true }) catch return null;
    return if (parsed.@"error") |failure| failure.code else null;
}

/// True when a response would be retried under the default policy.
pub fn shouldRetry(status: u16, body: []const u8) bool {
    if (apiCode(body)) |code| return switch (errors.action(errors.fromInt(code))) {
        .retry_backoff, .wait_rate_window, .rotate_key => true,
        else => false,
    };
    return errors.isHttpRetryStatus(status);
}

/// Deterministic test harness: virtual clock, scripted responses, recorded sends.
const Scripted = struct {
    now: i64 = 0,
    bodies: []const []const u8 = &.{},
    statuses: []const u16 = &.{},
    sends: usize = 0,
    keys: [16][]const u8 = undefined,
    waits: [16]u64 = undefined,
    wait_count: usize = 0,
    client: ?*Client = null,
    fn nowFn(ctx: ?*anyopaque, _: std.Io) i64 {
        return (@as(*@This(), @ptrCast(@alignCast(ctx.?)))).now;
    }
    fn waitFn(ctx: ?*anyopaque, _: std.Io, ms: u64) !void {
        const self: *@This() = @ptrCast(@alignCast(ctx.?));
        if (self.client) |c| try std.testing.expectEqual(c.config.max_in_flight, @as(u32, @intCast(c.permits.permits)));
        self.waits[self.wait_count] = ms;
        self.wait_count += 1;
        self.now += @intCast(ms);
    }
    fn sendFn(ctx: ?*anyopaque, allocator: std.mem.Allocator, _: std.Io, request: transport.Request) !transport.Response {
        const self: *@This() = @ptrCast(@alignCast(ctx.?));
        defer self.sends += 1;
        self.keys[self.sends] = request.api_key.expose();
        const status: u16 = if (self.sends < self.statuses.len) self.statuses[self.sends] else 200;
        return .{ .allocator = allocator, .status = status, .body = try allocator.dupe(u8, self.bodies[self.sends]) };
    }
    fn attach(self: *@This(), client: *Client) void {
        self.client = client;
        client.scheduler = .{ .context = self, .now_fn = nowFn, .wait_fn = waitFn };
    }
};

test "Torn code 5 waits for the sliding window of a single key" {
    var state: Scripted = .{ .now = 1000, .bodies = &.{ "{\"error\":{\"code\":5,\"error\":\"Too many requests\"}}", "{}" } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"a"}), .jitter = .none }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    try client.noteSend(0, 0);
    var response = try client.execute("http://mock", .{});
    defer response.deinit();
    try std.testing.expectEqualStrings("{}", response.body);
    try std.testing.expectEqual(@as(usize, 2), state.sends);
    try std.testing.expectEqual(@as(i64, 60_000), state.now);
    try std.testing.expectEqual(@as(u32, 2), response.sends);
}

test "Torn code 5 rotates to a key with budget without waiting" {
    var state: Scripted = .{ .bodies = &.{ "{\"error\":{\"code\":5,\"error\":\"Too many requests\"}}", "{}" } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "a", "b" }), .jitter = .none }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    var response = try client.execute("http://mock", .{});
    defer response.deinit();
    try std.testing.expectEqual(@as(usize, 0), state.wait_count);
    try std.testing.expectEqualStrings("b", state.keys[1]);
    const states = try client.keyStates(std.testing.allocator);
    defer std.testing.allocator.free(states);
    try std.testing.expectEqual(KeyStatus.rate_limited, states[0].status);
    try std.testing.expectEqual(KeyStatus.healthy, states[1].status);
}

test "Torn code 5 cooldown respects operation deadline and cancellation without another attempt" {
    const State = struct {
        now: i64 = 100,
        cancel: bool,
        calls: usize = 0,
        waits: usize = 0,
        fn nowFn(ctx: ?*anyopaque, _: std.Io) i64 {
            return (@as(*@This(), @ptrCast(@alignCast(ctx.?)))).now;
        }
        fn sendFn(ctx: ?*anyopaque, allocator: std.mem.Allocator, _: std.Io, _: transport.Request) !transport.Response {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.calls += 1;
            return .{ .allocator = allocator, .status = 200, .body = try allocator.dupe(u8, "{\"error\":{\"code\":5}}") };
        }
        fn waitFn(ctx: ?*anyopaque, _: std.Io, ms: u64) !void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.waits += 1;
            if (self.cancel) return error.Canceled;
            try std.testing.expectEqual(@as(u64, 900), ms);
            self.now += @intCast(ms);
        }
    };
    for ([_]bool{ false, true }) |cancel| {
        var state: State = .{ .cancel = cancel };
        var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"a"}), .max_in_flight = 1, .max_attempts = 2 }, .{ .context = &state, .send_fn = State.sendFn });
        defer client.deinit();
        client.scheduler = .{ .context = &state, .now_fn = State.nowFn, .wait_fn = State.waitFn };
        try std.testing.expectError(if (cancel) error.Canceled else error.Timeout, client.execute("http://mock", .{ .deadline_ms = if (cancel) null else 1000 }));
        try std.testing.expectEqual(@as(usize, 1), state.calls);
        try std.testing.expectEqual(@as(usize, 1), state.waits);
        try std.testing.expectEqual(@as(usize, 1), client.permits.permits);
    }
}

test "retry policy is classified by error code and status, never message text" {
    try std.testing.expect(shouldRetry(503, ""));
    try std.testing.expect(shouldRetry(200, "{\"error\":{\"code\":5}}"));
    try std.testing.expect(shouldRetry(200, "{\"error\":{\"code\":17,\"error\":\"x\"}}"));
    try std.testing.expect(!shouldRetry(400, "{\"error\":{\"code\":4}}"));
    try std.testing.expect(!shouldRetry(200, "{\"error\":{\"code\":6,\"error\":\"Too many requests backend error please try again\"}}"));
    try std.testing.expect(!shouldRetry(408, ""));
    try std.testing.expectEqual(@as(?u32, 2), apiCode(" {\"error\":{\"code\":2,\"error\":\"Incorrect key\"}}"));
    try std.testing.expectEqual(@as(?u32, null), apiCode("{\"profile\":{\"error\":{\"code\":2}}}"));
}

test "backoff is exponential, capped, and fully jittered" {
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"a"}), .jitter = .none, .max_backoff_ms = 3000 }, .{ .send_fn = Scripted.sendFn });
    defer client.deinit();
    try std.testing.expectEqual(@as(u64, 500), client.backoffDelay(1));
    try std.testing.expectEqual(@as(u64, 1000), client.backoffDelay(2));
    try std.testing.expectEqual(@as(u64, 2000), client.backoffDelay(3));
    try std.testing.expectEqual(@as(u64, 3000), client.backoffDelay(4));
    try std.testing.expectEqual(@as(u64, 3000), client.backoffDelay(60));
    try std.testing.expectEqual(@as(u64, 120_000), client.retryDelay(1, 999_999));
    client.config.retry_after_cap_ms = 120_000;
    try std.testing.expectEqual(@as(u64, 7000), client.retryDelay(1, 7000));
    client.config.jitter = .full;
    for (0..32) |_| try std.testing.expect(client.backoffDelay(3) <= 2000);
}

test "failover disables bad keys and reports when none remain" {
    var state: Scripted = .{ .bodies = &.{ "{\"error\":{\"code\":2,\"error\":\"x\"}}", "{\"error\":{\"code\":18,\"error\":\"x\"}}" } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "a", "b" }), .max_attempts = 1 }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    var response = try client.execute("http://mock", .{});
    defer response.deinit();
    try std.testing.expect(response.no_usable_keys);
    try std.testing.expectEqual(@as(?u32, 18), response.api_code);
    try std.testing.expectEqual(@as(u32, 2), response.sends);
    try std.testing.expectError(error.NoUsableKeys, client.execute("http://mock", .{}));
    try std.testing.expectEqual(@as(?u32, 18), client.last_disable_code);
}

test "code 14 disables a key until the next UTC midnight and code 16 rotates without disabling" {
    var state: Scripted = .{ .now = std.time.ms_per_day + 5, .bodies = &.{ "{\"error\":{\"code\":14}}", "{\"error\":{\"code\":16}}", "{}" } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "a", "b", "c" }) }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    var response = try client.execute("http://mock", .{});
    defer response.deinit();
    try std.testing.expectEqualStrings("c", state.keys[2]);
    const states = try client.keyStates(std.testing.allocator);
    defer std.testing.allocator.free(states);
    try std.testing.expectEqual(KeyStatus.disabled, states[0].status);
    try std.testing.expectEqual(@as(?i64, 2 * std.time.ms_per_day), states[0].until_ms);
    try std.testing.expectEqual(KeyStatus.healthy, states[1].status);
    state.now = 2 * std.time.ms_per_day;
    const later = try client.keyStates(std.testing.allocator);
    defer std.testing.allocator.free(later);
    try std.testing.expectEqual(KeyStatus.healthy, later[0].status);
}

test "IP block fails without retry on any key" {
    var state: Scripted = .{ .bodies = &.{ "{\"error\":{\"code\":8}}", "{}" } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "a", "b" }) }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    var response = try client.execute("http://mock", .{});
    defer response.deinit();
    try std.testing.expectEqual(@as(?u32, 8), response.api_code);
    try std.testing.expectEqual(@as(usize, 1), state.sends);
}

test "key groups share one sliding budget" {
    var state: Scripted = .{ .now = 45_000, .bodies = &.{"{}"} };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "a", "b" }), .per_key_per_minute = 2, .key_groups = &.{.of(&.{ "a", "b" })} }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    try client.noteSend(0, 10_000);
    try client.noteSend(1, 30_000);
    var response = try client.execute("http://mock", .{});
    defer response.deinit();
    try std.testing.expectEqual(@as(i64, 70_000), state.now);
    try std.testing.expectEqual(client.slots[0].group, client.slots[1].group);
}

test "check_access skips keys with a known insufficient level" {
    var state: Scripted = .{ .bodies = &.{"{}"} };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "a", "b" }), .key_access = &.{ .{ .key = .init("a"), .level = .public }, .{ .key = .init("b"), .level = .full } } }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    var response = try client.execute("http://mock", .{ .min_access = .limited });
    defer response.deinit();
    try std.testing.expectEqualStrings("b", state.keys[0]);
    try client.setKeyAccess(1, .minimal);
    try std.testing.expectError(error.AccessLevelInsufficient, client.execute("http://mock", .{ .min_access = .limited }));
    try std.testing.expectEqual(@as(?AccessLevel, .limited), accessFromType("Limited Access"));
}

test "hooks receive redacted lifecycle events and the cache never stores errors" {
    const Recorder = struct {
        requests: usize = 0,
        responses: usize = 0,
        retries: usize = 0,
        errors_seen: usize = 0,
        leaked: bool = false,
        fn check(self: *@This(), event: *const Event) void {
            if (std.mem.indexOf(u8, event.url, "SECRETKEY1234567") != null) self.leaked = true;
            if (!std.mem.eql(u8, event.key.text(), "***4567")) self.leaked = true;
        }
        fn onRequest(ctx: ?*anyopaque, event: *const Event) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.requests += 1;
            self.check(event);
        }
        fn onResponse(ctx: ?*anyopaque, event: *const Event) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.responses += 1;
            self.check(event);
        }
        fn onRetry(ctx: ?*anyopaque, _: *const Event) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.retries += 1;
        }
        fn onError(ctx: ?*anyopaque, _: *const Event) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.errors_seen += 1;
        }
    };
    var state: Scripted = .{ .bodies = &.{ "{\"error\":{\"code\":17}}", "{\"ok\":1}", "{\"error\":{\"code\":6}}" } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"SECRETKEY1234567"}), .jitter = .none }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    var recorder: Recorder = .{};
    client.hooks = .{ .context = &recorder, .on_request = Recorder.onRequest, .on_response = Recorder.onResponse, .on_retry = Recorder.onRetry, .on_error = Recorder.onError };
    var memory = MemoryCache.init(std.testing.allocator, std.testing.io);
    defer memory.deinit();
    client.cache = memory.cache();
    var first = try client.execute("http://mock/a", .{ .cache_ttl_ms = 1000 });
    first.deinit();
    var cached = try client.execute("http://mock/a", .{ .cache_ttl_ms = 1000 });
    defer cached.deinit();
    try std.testing.expect(cached.from_cache);
    try std.testing.expectEqualStrings("{\"ok\":1}", cached.body);
    var failed = try client.execute("http://mock/b", .{ .cache_ttl_ms = 1000 });
    failed.deinit();
    try std.testing.expectEqual(@as(usize, 3), state.sends);
    try std.testing.expect(!recorder.leaked);
    try std.testing.expectEqual(@as(usize, 3), recorder.requests);
    try std.testing.expectEqual(@as(usize, 1), recorder.retries);
    try std.testing.expectEqual(@as(usize, 1), recorder.errors_seen);
    // One entry, keyed by the key fingerprint and URL; never by the key itself.
    try std.testing.expectEqual(@as(usize, 1), memory.len());
    const entry_key = memory.entries.keys()[0];
    try std.testing.expect(std.mem.startsWith(u8, entry_key, "key:") and std.mem.endsWith(u8, entry_key, " http://mock/a"));
    try std.testing.expect(std.mem.indexOf(u8, entry_key, "SECRETKEY") == null);
    state.now += 1000;
    try std.testing.expect(MemoryCache.get(&memory, std.testing.allocator, entry_key, state.now) == null);
}

test "cache entries are scoped to the key owner and the default TTL applies" {
    var state: Scripted = .{ .bodies = &.{ "{\"n\":1}", "{\"n\":2}", "{\"n\":3}" } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "KEYA000000000001", "KEYB000000000002" }), .jitter = .none }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    var memory = MemoryCache.init(std.testing.allocator, std.testing.io);
    defer memory.deinit();
    client.cache = memory.cache();
    try std.testing.expect(memory.isEmpty());
    // No explicit TTL: the engine default (29 s) applies when a cache is attached.
    var first = try client.execute("http://mock/x", .{ .key = 0 });
    first.deinit();
    // Another key of an unknown owner never receives the first key's entry.
    var other = try client.execute("http://mock/x", .{ .key = 1 });
    defer other.deinit();
    try std.testing.expect(!other.from_cache);
    try std.testing.expectEqualStrings("{\"n\":2}", other.body);
    // Same owner: keys share entries.
    try client.setKeyOwner(0, 42);
    try client.setKeyOwner(1, 42);
    var owned = try client.execute("http://mock/y", .{ .key = 0 });
    owned.deinit();
    var shared_entry = try client.execute("http://mock/y", .{ .key = 1 });
    defer shared_entry.deinit();
    try std.testing.expect(shared_entry.from_cache);
    try std.testing.expectEqual(@as(usize, 3), state.sends);
    state.now += 29_000;
    try std.testing.expect(MemoryCache.get(&memory, std.testing.allocator, "owner:42 http://mock/y", state.now) == null);
}

test "a caller-supplied key is sent in the header, pool keys are pinned" {
    var state: Scripted = .{ .bodies = &.{ "{}", "{}" } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "a", "b" }) }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    var foreign = try client.execute("http://mock/x", .{ .forced_key = .init("caller") });
    foreign.deinit();
    var pinned = try client.execute("http://mock/x", .{ .forced_key = .init("b") });
    pinned.deinit();
    try std.testing.expectEqualStrings("caller", state.keys[0]);
    try std.testing.expectEqualStrings("b", state.keys[1]);
}

test "credentials are trimmed and deduplicated with owned lifetime" {
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ " a ", "a", "b" }) }, .{});
    defer client.deinit();
    try std.testing.expectEqual(@as(usize, 2), client.keys.len);
    try std.testing.expectEqualStrings("a", client.keys[0].expose());
    try std.testing.expect(client.pool != null);
}

test "injected execution returns owned body and observes actual send" {
    const Mock = struct {
        fn send(_: ?*anyopaque, allocator: std.mem.Allocator, _: std.Io, request: transport.Request) !transport.Response {
            try std.testing.expectEqualStrings("http://test/user?selections=profile,job", request.url);
            try std.testing.expectEqualStrings("a", request.api_key.expose());
            return .{ .allocator = allocator, .status = 200, .body = try allocator.dupe(u8, "{}") };
        }
    };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"a"}) }, .{ .send_fn = Mock.send });
    defer client.deinit();
    var response = try client.execute("http://test/user?selections=profile,job", .{});
    defer response.deinit();
    try std.testing.expectEqualStrings("{}", response.body);
}

test "configuration construction cleans up every allocation failure" {
    const Scenario = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var client = try Client.init(allocator, std.testing.io, .{
                .keys = .of(&.{ "one", "two", "one" }),
                .key_groups = &.{.of(&.{ "one", "two" })},
            }, .{});
            defer client.deinit();
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Scenario.run, .{});
}

test "environment limits reject zero signs overflow and malformed values" {
    var env: std.process.Environ.Map = .init(std.testing.allocator);
    defer env.deinit();
    try env.put("TORN_API_KEY", "single");
    try env.put("TORN_API_KEYS", " multi, multi ; second ");
    try env.put("TORN_MAX_IN_FLIGHT", "2");
    var client = try Client.initFromEnvironment(std.testing.allocator, std.testing.io, env, .{});
    defer client.deinit();
    try std.testing.expectEqual(@as(usize, 2), client.keys.len);
    try std.testing.expectEqualStrings("multi", client.keys[0].expose());
    try std.testing.expectEqual(@as(u32, 2), client.config.max_in_flight);
    for ([_][]const u8{ "0", "-1", "+2", "4294967296", "1s" }) |bad| {
        try env.put("TORN_MAX_IN_FLIGHT", bad);
        var diagnostic: EnvDiagnostic = .{};
        try std.testing.expectError(error.InvalidEnvironment, Client.initFromEnvironmentDiagnostic(std.testing.allocator, std.testing.io, env, .{}, &diagnostic));
        // The error names the variable.
        try std.testing.expectEqualStrings(env_names.max_in_flight, diagnostic.variable);
    }
}

test "environment: blank values are unset, numbers are trimmed, TORN_VALIDATION and .env" {
    const a = std.testing.allocator;
    var env: std.process.Environ.Map = .init(a);
    defer env.deinit();
    try env.put(env_names.api_keys, "  ");
    try env.put(env_names.api_key, " single ");
    try env.put(env_names.max_in_flight, " 3 ");
    try env.put(env_names.max_attempts, "");
    try env.put(env_names.validation, "strict");
    var config = try EnvConfig.fromMap(a, env, null);
    defer config.deinit();
    try std.testing.expectEqual(@as(usize, 1), config.config.keys.count());
    try std.testing.expectEqualStrings("single", config.config.keys.get(0).expose());
    try std.testing.expectEqual(@as(u32, 3), config.config.max_in_flight);
    try std.testing.expectEqual(errors.retry.max_attempts, config.config.max_attempts);
    try std.testing.expectEqual(DecodeMode.strict, config.config.decode_mode);
    try std.testing.expect(!config.config.memory_cache);
    // TORN_CACHE_TTL_SECS enables the engine-owned cache; TORN_PROXY_URL is ignored (no proxies).
    try env.put(env_names.cache_ttl_secs, " 60 ");
    try env.put("TORN_PROXY_URL", "http://user:pass@127.0.0.1:8080");
    var cached = try Client.initFromEnvironment(a, std.testing.io, env, .{ .send_fn = Scripted.sendFn });
    defer cached.deinit();
    try std.testing.expect(cached.cache != null and cached.owned_cache != null);
    try std.testing.expectEqual(@as(u32, 60_000), cached.config.default_cache_ttl_ms);
    try std.testing.expectEqual(@as(u32, 5000), cached.config.per_ip_per_minute);
    inline for (.{ .{ env_names.cache_ttl_secs, "0" }, .{ env_names.cache_ttl_secs, "soon" } }) |bad| {
        var broken = try env.clone(a);
        defer broken.deinit();
        try broken.put(bad[0], bad[1]);
        var named: EnvDiagnostic = .{};
        try std.testing.expectError(error.InvalidEnvironment, EnvConfig.fromMap(a, broken, &named));
        try std.testing.expectEqualStrings(bad[0], named.variable);
    }
    try env.put(env_names.cache_ttl_secs, "");
    try env.put(env_names.validation, "lenient");
    var diagnostic: EnvDiagnostic = .{};
    try std.testing.expectError(error.InvalidEnvironment, EnvConfig.fromMap(a, env, &diagnostic));
    try std.testing.expectEqualStrings(env_names.validation, diagnostic.variable);
    // .env: process variables win, quotes and comments are handled.
    var dotted: std.process.Environ.Map = .init(a);
    defer dotted.deinit();
    try dotted.put(env_names.api_key, "process-key");
    try applyDotenv("# comment\nexport TORN_API_KEY=file-key\nTORN_MAX_ATTEMPTS = \"7\"\nTORN_USER_AGENT=agent # trailing\n", &dotted);
    try std.testing.expectEqualStrings("process-key", dotted.get(env_names.api_key).?);
    try std.testing.expectEqualStrings("7", dotted.get(env_names.max_attempts).?);
    try std.testing.expectEqualStrings("agent", dotted.get(env_names.user_agent).?);
    try loadDotenv(a, std.testing.io, std.Io.Dir.cwd(), "does-not-exist.env", &dotted);
}

test "credential bearing types redact supported formatting and JSON serialization" {
    const secret = "DO_NOT_DISCLOSE_TEST_SECRET";
    const config: Config = .{ .keys = .of(&.{secret}) };
    const formatted = try std.fmt.allocPrint(std.testing.allocator, "{f}", .{config});
    defer std.testing.allocator.free(formatted);
    try std.testing.expect(std.mem.indexOf(u8, formatted, secret) == null);
    const json = try std.json.Stringify.valueAlloc(std.testing.allocator, config, .{});
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, secret) == null);
    var client = try Client.init(std.testing.allocator, std.testing.io, config, .{ .send_fn = Scripted.sendFn });
    defer client.deinit();
    const states = try client.keyStates(std.testing.allocator);
    defer std.testing.allocator.free(states);
    inline for (.{ "{f}", "{any}" }) |pattern| {
        const text = try std.fmt.allocPrint(std.testing.allocator, pattern, .{states[0]});
        defer std.testing.allocator.free(text);
        try std.testing.expect(std.mem.indexOf(u8, text, secret) == null);
        const engine_text = try std.fmt.allocPrint(std.testing.allocator, "{f}", .{client});
        defer std.testing.allocator.free(engine_text);
        try std.testing.expect(std.mem.indexOf(u8, engine_text, secret) == null);
    }
    const state_json = try std.json.Stringify.valueAlloc(std.testing.allocator, states[0], .{});
    defer std.testing.allocator.free(state_json);
    try std.testing.expect(std.mem.indexOf(u8, state_json, secret) == null);
    const request_text = try std.fmt.allocPrint(std.testing.allocator, "{f}", .{transport.Request{ .url = "u", .api_key = .init(secret) }});
    defer std.testing.allocator.free(request_text);
    try std.testing.expect(std.mem.indexOf(u8, request_text, secret) == null);
}

test "sliding-window quotas rotate unique credentials and release permit while waiting" {
    const Scenario = struct {
        now: i64 = 59_900,
        calls: usize = 0,
        waits: usize = 0,
        client: ?*Client = null,
        fn nowFn(ctx: ?*anyopaque, _: std.Io) i64 {
            return (@as(*@This(), @ptrCast(@alignCast(ctx.?)))).now;
        }
        fn waitFn(ctx: ?*anyopaque, _: std.Io, ms: u64) !void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            try std.testing.expectEqual(@as(usize, 1), self.client.?.permits.permits);
            // A sliding window frees 60 s after the oldest send, not at the minute boundary.
            try std.testing.expectEqual(@as(u64, 60_000), ms);
            self.now += @intCast(ms);
            self.waits += 1;
        }
        fn sendFn(ctx: ?*anyopaque, allocator: std.mem.Allocator, _: std.Io, request: transport.Request) !transport.Response {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            try std.testing.expectEqualStrings(if (self.calls == 1) "b" else "a", request.api_key.expose());
            self.calls += 1;
            return .{ .allocator = allocator, .status = 200, .body = try allocator.dupe(u8, "{}") };
        }
    };
    var state: Scenario = .{};
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "a", "a", "b" }), .per_key_per_minute = 1, .max_in_flight = 1 }, .{ .context = &state, .send_fn = Scenario.sendFn });
    defer client.deinit();
    state.client = &client;
    client.scheduler = .{ .context = &state, .now_fn = Scenario.nowFn, .wait_fn = Scenario.waitFn };
    for (0..3) |_| {
        var response = try client.execute("http://mock", .{});
        response.deinit();
    }
    try std.testing.expectEqual(@as(usize, 1), state.waits);
    try std.testing.expectEqual(@as(usize, 3), state.calls);
}

test "one IP budget covers every key over a sliding window" {
    var state: Scripted = .{ .now = 59_900, .bodies = &.{ "{}", "{}", "{}" } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{
        .keys = .of(&.{ "a", "b" }),
        .max_in_flight = 1,
        .per_ip_per_minute = 2,
    }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    for (0..3) |_| {
        var response = try client.execute("http://mock", .{});
        response.deinit();
    }
    // Both keys still had key budget; the third send waited for the shared IP budget.
    try std.testing.expectEqual(@as(usize, 1), state.wait_count);
    try std.testing.expectEqual(@as(u64, 60_000), state.waits[0]);
}

test "default IP budget is Torn's 5000 per minute and a zero budget is rejected" {
    const defaults: Config = .{ .keys = .of(&.{"a"}) };
    try std.testing.expectEqual(@as(u32, 5000), defaults.per_ip_per_minute);
    try std.testing.expectError(error.InvalidConfiguration, Client.init(std.testing.allocator, std.testing.io, .{
        .keys = .of(&.{"a"}),
        .per_ip_per_minute = 0,
    }, .{}));
}

test "timeout cancels and joins transport and restores permits" {
    const State = struct {
        cleaned: bool = false,
        fn sendFn(ctx: ?*anyopaque, _: std.mem.Allocator, io: std.Io, _: transport.Request) !transport.Response {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            defer self.cleaned = true;
            try std.Io.sleep(io, .fromSeconds(60), .awake);
            return error.UnexpectedCompletion;
        }
    };
    var state: State = .{};
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"a"}), .max_attempts = 1 }, .{ .context = &state, .send_fn = State.sendFn });
    defer client.deinit();
    try std.testing.expectError(error.Timeout, client.execute("http://mock", .{ .timeout_ms = 1 }));
    try std.testing.expect(state.cleaned);
    try std.testing.expectEqual(@as(usize, 8), client.permits.permits);
}

test "retry honors Retry-After and backoff never owns a permit" {
    var state: Scripted = .{ .bodies = &.{ "{}", "{}" }, .statuses = &.{ 429, 200 } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"a"}) }, .{ .context = &state, .send_fn = struct {
        fn send(ctx: ?*anyopaque, allocator: std.mem.Allocator, io: std.Io, request: transport.Request) !transport.Response {
            var response = try Scripted.sendFn(ctx, allocator, io, request);
            response.retry_after_ms = 700;
            return response;
        }
    }.send });
    defer client.deinit();
    state.attach(&client);
    var response = try client.execute("http://mock", .{});
    defer response.deinit();
    try std.testing.expectEqual(@as(usize, 2), state.sends);
    try std.testing.expectEqual(@as(usize, 1), state.wait_count);
    try std.testing.expectEqual(@as(u64, 700), state.waits[0]);
}

test "an exhausted pinned key does not block another key" {
    const State = struct {
        waiting: std.Io.Event = .unset,
        fn nowFn(_: ?*anyopaque, _: std.Io) i64 {
            return 0;
        }
        fn waitFn(ctx: ?*anyopaque, io: std.Io, _: u64) !void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.waiting.set(io);
            try std.Io.sleep(io, .fromSeconds(60), .awake);
        }
        fn sendFn(_: ?*anyopaque, allocator: std.mem.Allocator, _: std.Io, _: transport.Request) !transport.Response {
            return .{ .allocator = allocator, .status = 200, .body = try allocator.dupe(u8, "{}") };
        }
    };
    const io = std.testing.io;
    var state: State = .{};
    var client = try Client.init(std.testing.allocator, io, .{ .keys = .of(&.{ "a", "b" }), .max_in_flight = 1, .per_key_per_minute = 1 }, .{ .send_fn = State.sendFn });
    defer client.deinit();
    client.scheduler = .{ .context = &state, .now_fn = State.nowFn, .wait_fn = State.waitFn };
    var first = try client.execute("http://mock", .{ .key = 0 });
    defer first.deinit();
    var blocked = try io.concurrent(Client.execute, .{ &client, "http://mock", Options{ .key = 0 } });
    defer if (blocked.cancel(io)) |value| {
        var owned = value;
        owned.deinit();
    } else |_| {};
    try state.waiting.wait(io);
    var available = try client.execute("http://mock", .{ .key = 1, .timeout_ms = 100 });
    defer available.deinit();
    try std.testing.expectEqual(@as(?usize, 1), available.key_index);
    try std.testing.expectError(error.Canceled, blocked.cancel(io));
    try std.testing.expectEqual(@as(usize, 1), client.permits.permits);
}

test "native stalled HTTP body is canceled by per-attempt deadline" {
    const State = struct {
        fn serve(listener: *std.Io.net.Server, io: std.Io) !void {
            const stream = try listener.accept(io);
            defer stream.close(io);
            var buffer: [8192]u8 = undefined;
            var reader = stream.reader(io, &buffer);
            while (try reader.interface.takeDelimiter('\n')) |line| if (std.mem.eql(u8, line, "\r")) break;
            var writer = stream.writer(io, &buffer);
            try writer.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Length: 20\r\nConnection: close\r\n\r\n");
            try writer.interface.flush();
            try std.Io.sleep(io, .fromSeconds(60), .awake);
        }
    };
    const io = std.testing.io;
    const address = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var server = try io.concurrent(State.serve, .{ &listener, io });
    defer server.cancel(io) catch {};
    var client = try Client.init(std.testing.allocator, io, .{ .keys = .of(&.{"synthetic-test-key"}), .max_attempts = 1 }, .{});
    defer client.deinit();
    const url = try std.fmt.allocPrint(std.testing.allocator, "http://127.0.0.1:{d}/", .{listener.socket.address.getPort()});
    defer std.testing.allocator.free(url);
    try std.testing.expectError(error.Timeout, client.execute(url, .{ .timeout_ms = 30 }));
    try std.testing.expectEqual(@as(usize, 8), client.permits.permits);
}

test "execution response and retry inspection clean up every allocation failure" {
    const Scenario = struct {
        fn sendFn(_: ?*anyopaque, allocator: std.mem.Allocator, _: std.Io, _: transport.Request) !transport.Response {
            return .{ .allocator = allocator, .status = 200, .body = try allocator.dupe(u8, "{\"value\":1}") };
        }
        fn run(allocator: std.mem.Allocator) !void {
            var client = try Client.init(allocator, std.testing.io, .{ .keys = .of(&.{"a"}) }, .{ .send_fn = sendFn });
            defer client.deinit();
            var response = try client.execute("http://mock", .{});
            defer response.deinit();
            try std.testing.expectEqualStrings("{\"value\":1}", response.body);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Scenario.run, .{});
}

test "pooled native HTTP reuses one client and keep-alive connection across sends" {
    const Server = struct {
        requests: usize = 0,
        fn serve(self: *@This(), listener: *std.Io.net.Server, io: std.Io) !void {
            const stream = try listener.accept(io);
            defer stream.close(io);
            var read_buffer: [8192]u8 = undefined;
            var write_buffer: [1024]u8 = undefined;
            var reader = stream.reader(io, &read_buffer);
            var writer = stream.writer(io, &write_buffer);
            for (0..2) |_| {
                while (try reader.interface.takeDelimiter('\n')) |line| if (std.mem.eql(u8, line, "\r")) break;
                self.requests += 1;
                try writer.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}");
                try writer.interface.flush();
            }
        }
    };
    const io = std.testing.io;
    const address = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var state: Server = .{};
    var server = try io.concurrent(Server.serve, .{ &state, &listener, io });
    defer server.cancel(io) catch {};
    var client = try Client.init(std.testing.allocator, io, .{ .keys = .of(&.{"synthetic-key"}), .max_attempts = 1 }, .{});
    defer client.deinit();
    const url = try std.fmt.allocPrint(std.testing.allocator, "http://127.0.0.1:{d}/", .{listener.socket.address.getPort()});
    defer std.testing.allocator.free(url);
    for (0..2) |_| {
        var response = try client.execute(url, .{});
        defer response.deinit();
        try std.testing.expectEqualStrings("{}", response.body);
    }
    // Both requests were served on the single accepted connection.
    try server.await(io);
    try std.testing.expectEqual(@as(usize, 2), state.requests);
}

test "native body-read failure retries instead of returning truncated success" {
    const Server = struct {
        calls: usize = 0,
        fn serve(self: *@This(), listener: *std.Io.net.Server, io: std.Io) !void {
            for (0..2) |attempt| {
                const stream = try listener.accept(io);
                defer stream.close(io);
                var buffer: [8192]u8 = undefined;
                var reader = stream.reader(io, &buffer);
                while (try reader.interface.takeDelimiter('\n')) |line| if (std.mem.eql(u8, line, "\r")) break;
                var writer = stream.writer(io, &buffer);
                try writer.interface.writeAll(if (attempt == 0) "HTTP/1.1 200 OK\r\nContent-Length: 20\r\nConnection: close\r\n\r\n{}" else "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}");
                try writer.interface.flush();
                self.calls += 1;
            }
        }
        fn waitFn(_: ?*anyopaque, _: std.Io, ms: u64) !void {
            try std.testing.expectEqual(@as(u64, 500), ms);
        }
    };
    const io = std.testing.io;
    const address = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var state: Server = .{};
    var server = try io.concurrent(Server.serve, .{ &state, &listener, io });
    defer server.cancel(io) catch {};
    var client = try Client.init(std.testing.allocator, io, .{ .keys = .of(&.{"synthetic-key"}), .max_attempts = 2, .jitter = .none }, .{});
    defer client.deinit();
    client.scheduler.wait_fn = Server.waitFn;
    const url = try std.fmt.allocPrint(std.testing.allocator, "http://127.0.0.1:{d}/", .{listener.socket.address.getPort()});
    defer std.testing.allocator.free(url);
    var response = try client.execute(url, .{});
    defer response.deinit();
    try std.testing.expectEqualStrings("{}", response.body);
    try server.await(io);
    try std.testing.expectEqual(@as(usize, 2), state.calls);
}

test "key rotations on codes 2 and 5 do not consume attempts" {
    var state: Scripted = .{ .bodies = &.{ "{\"error\":{\"code\":2}}", "{\"error\":{\"code\":5}}", "{}" } };
    var client = try Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "a", "b", "c" }), .max_attempts = 1 }, .{ .context = &state, .send_fn = Scripted.sendFn });
    defer client.deinit();
    state.attach(&client);
    var response = try client.execute("http://mock", .{});
    defer response.deinit();
    try std.testing.expectEqualStrings("{}", response.body);
    try std.testing.expectEqualStrings("c", state.keys[2]);
    try std.testing.expectEqual(@as(u32, 3), response.sends);
    try std.testing.expectEqual(@as(usize, 0), state.wait_count);
}
