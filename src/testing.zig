//! Consumer test kit: a scripted mock transport that records requests, a
//! virtual clock for deterministic rate-limit and retry tests, and fixture helpers.
//! Nothing here performs network I/O.
const std = @import("std");
const wire = @import("transport.zig");
const runtime = @import("runtime.zig");
const facade = @import("client.zig");

/// One scripted reply. `network_error` makes the send fail with ConnectionResetByPeer.
/// `headers` are returned on the response; a `Retry-After` header (seconds or HTTP-date,
/// relative to the attached virtual clock) sets `retry_after_ms`.
pub const Reply = struct {
    status: u16 = 200,
    body: []const u8 = "{}",
    retry_after_ms: u64 = 0,
    network_error: bool = false,
    headers: []const wire.Header = &.{},
};
/// A recorded request. `api_key` (sent as the Authorization header) is kept as a
/// redacting `Secret` so tests can assert which key was used (`usedKey`); `{f}`,
/// `{any}` and std.json never show it.
pub const Recorded = struct {
    url: []const u8,
    api_key: wire.Secret,
    /// Virtual (or real) time of the send in milliseconds, when a clock is attached.
    at_ms: ?i64,
    /// Whether the request asked for HTTP status codes (`X-Http-Status-Codes: true`).
    http_status_codes: bool = false,
    pub fn format(self: Recorded, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("Recorded{{ url={s}, key={f} }}", .{ self.url, self.api_key });
    }
    pub fn jsonStringify(self: Recorded, writer: anytype) !void {
        try writer.write(.{ .url = self.url, .key = self.api_key.hint().text(), .at_ms = self.at_ms });
    }
    /// True when this request was sent with `key`.
    pub fn usedKey(self: Recorded, key: []const u8) bool {
        return self.api_key.eql(key);
    }
    /// Path component of the URL (after scheme and host).
    pub fn path(self: Recorded) []const u8 {
        const after_scheme = if (std.mem.indexOf(u8, self.url, "://")) |at| self.url[at + 3 ..] else self.url;
        const start = std.mem.indexOfScalar(u8, after_scheme, '/') orelse return "/";
        const rest = after_scheme[start..];
        return rest[0 .. std.mem.indexOfScalar(u8, rest, '?') orelse rest.len];
    }
    /// Raw (percent-encoded) value of a query parameter, or null.
    pub fn query(self: Recorded, name: []const u8) ?[]const u8 {
        const at = std.mem.indexOfScalar(u8, self.url, '?') orelse return null;
        var it = std.mem.splitScalar(u8, self.url[at + 1 ..], '&');
        while (it.next()) |part| {
            const eq = std.mem.indexOfScalar(u8, part, '=') orelse part.len;
            if (std.mem.eql(u8, part[0..eq], name)) return if (eq < part.len) part[eq + 1 ..] else "";
        }
        return null;
    }
};

pub const MockTransport = struct {
    allocator: std.mem.Allocator,
    replies: std.ArrayList(Reply) = .empty,
    requests: std.ArrayList(Recorded) = .empty,
    next_reply: usize = 0,
    clock: ?*VirtualClock = null,
    mutex: std.Io.Mutex = .init,

    pub fn format(self: MockTransport, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("MockTransport{{ replies={d}, sends={d} }}", .{ self.replies.items.len, self.requests.items.len });
    }
    pub fn init(allocator: std.mem.Allocator) MockTransport {
        return .{ .allocator = allocator };
    }
    pub fn deinit(self: *MockTransport) void {
        for (self.replies.items) |reply| {
            self.allocator.free(reply.body);
            freeHeaders(self.allocator, reply.headers);
        }
        self.replies.deinit(self.allocator);
        for (self.requests.items) |entry| {
            self.allocator.free(entry.url);
            self.allocator.free(entry.api_key.expose());
        }
        self.requests.deinit(self.allocator);
        self.* = undefined;
    }
    /// Appends a reply; the body and headers are copied.
    pub fn push(self: *MockTransport, reply: Reply) !void {
        var owned = reply;
        owned.body = try self.allocator.dupe(u8, reply.body);
        errdefer self.allocator.free(owned.body);
        owned.headers = try copyHeaders(self.allocator, reply.headers);
        errdefer freeHeaders(self.allocator, owned.headers);
        try self.replies.append(self.allocator, owned);
    }
    pub fn pushJson(self: *MockTransport, body: []const u8) !void {
        try self.push(.{ .body = body });
    }
    /// Scripts a Torn error envelope `{"error":{"code":N,"error":"message"}}`.
    pub fn respondTornError(self: *MockTransport, code: u32, message: []const u8) !void {
        const body = try std.json.Stringify.valueAlloc(self.allocator, .{ .@"error" = .{ .code = code, .@"error" = message } }, .{});
        defer self.allocator.free(body);
        try self.push(.{ .body = body });
    }
    /// Scripts a network failure (the send fails with ConnectionResetByPeer).
    pub fn respondNetworkError(self: *MockTransport) !void {
        try self.push(.{ .network_error = true });
    }
    /// Scripts the contents of a fixture file as a 200 response.
    pub fn respondFixture(self: *MockTransport, io: std.Io, dir: std.Io.Dir, path: []const u8) !void {
        const body = try loadFixture(self.allocator, io, dir, path);
        defer self.allocator.free(body);
        try self.push(.{ .body = body });
    }
    /// Scripted replies not consumed yet.
    pub fn remaining(self: *const MockTransport) usize {
        return self.replies.items.len - self.next_reply;
    }
    /// Fails unless request `index` exists and has path `path` (e.g. "/v2/user").
    pub fn assertRequest(self: *const MockTransport, index: usize, path: []const u8) !void {
        if (index >= self.requests.items.len) return error.MissingRequest;
        if (!std.mem.eql(u8, self.requests.items[index].path(), path)) return error.UnexpectedPath;
    }
    /// Fails unless request `index` has every `{ name, value }` query pair (raw,
    /// percent-encoded values); other parameters are ignored (subset match).
    pub fn assertQuery(self: *const MockTransport, index: usize, subset: []const [2][]const u8) !void {
        if (index >= self.requests.items.len) return error.MissingRequest;
        for (subset) |pair| {
            const actual = self.requests.items[index].query(pair[0]) orelse return error.MissingQueryParameter;
            if (!std.mem.eql(u8, actual, pair[1])) return error.UnexpectedQueryValue;
        }
    }
    pub fn transport(self: *MockTransport) wire.Transport {
        return .{ .context = self, .send_fn = send };
    }
    pub fn sends(self: *const MockTransport) usize {
        return self.requests.items.len;
    }
    pub fn request(self: *const MockTransport, index: usize) Recorded {
        return self.requests.items[index];
    }
    /// Fails when scripted replies were not all consumed.
    pub fn expectDrained(self: *const MockTransport) !void {
        if (self.next_reply != self.replies.items.len) return error.UnusedReplies;
    }
    fn send(context: ?*anyopaque, allocator: std.mem.Allocator, io: std.Io, request_value: wire.Request) !wire.Response {
        const self: *MockTransport = @ptrCast(@alignCast(context.?));
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.requests.ensureUnusedCapacity(self.allocator, 1);
        const url = try self.allocator.dupe(u8, request_value.url);
        const key = self.allocator.dupe(u8, request_value.api_key.expose()) catch |err| {
            self.allocator.free(url);
            return err;
        };
        self.requests.appendAssumeCapacity(.{ .url = url, .api_key = .init(key), .at_ms = if (self.clock) |c| c.now_ms else null, .http_status_codes = request_value.http_status_codes });
        if (self.next_reply >= self.replies.items.len) return error.UnexpectedRequest;
        const reply = self.replies.items[self.next_reply];
        self.next_reply += 1;
        if (reply.network_error) return error.ConnectionResetByPeer;
        var retry_after_ms = reply.retry_after_ms;
        for (reply.headers) |header| if (std.ascii.eqlIgnoreCase(header.name, "retry-after")) {
            retry_after_ms = wire.parseRetryAfter(header.value, if (self.clock) |c| c.now_ms else 0);
        };
        const body = try allocator.dupe(u8, reply.body);
        errdefer allocator.free(body);
        const headers = try copyHeaders(allocator, reply.headers);
        return .{ .allocator = allocator, .status = reply.status, .body = body, .retry_after_ms = retry_after_ms, .headers = headers, .headers_owned = true };
    }
};
fn copyHeaders(allocator: std.mem.Allocator, headers: []const wire.Header) ![]const wire.Header {
    const out = try allocator.alloc(wire.Header, headers.len);
    var done: usize = 0;
    errdefer {
        for (out[0..done]) |header| {
            allocator.free(header.name);
            allocator.free(header.value);
        }
        allocator.free(out);
    }
    for (headers, out) |header, *copy| {
        const name = try allocator.dupe(u8, header.name);
        errdefer allocator.free(name);
        copy.* = .{ .name = name, .value = try allocator.dupe(u8, header.value) };
        done += 1;
    }
    return out;
}
fn freeHeaders(allocator: std.mem.Allocator, headers: []const wire.Header) void {
    for (headers) |header| {
        allocator.free(header.name);
        allocator.free(header.value);
    }
    allocator.free(headers);
}

/// Deterministic clock: waits advance time instantly.
pub const VirtualClock = struct {
    now_ms: i64 = 0,
    start_ms: i64 = 0,
    waits: usize = 0,
    pub fn init(start_ms: i64) VirtualClock {
        return .{ .now_ms = start_ms, .start_ms = start_ms };
    }
    pub fn elapsed(self: *const VirtualClock) i64 {
        return self.now_ms - self.start_ms;
    }
    /// Moves virtual time forward by `ms`.
    pub fn advance(self: *VirtualClock, ms: i64) void {
        self.now_ms += ms;
    }
    /// Sets virtual time to `ms` since the epoch.
    pub fn set(self: *VirtualClock, ms: i64) void {
        self.now_ms = ms;
    }
    pub fn scheduler(self: *VirtualClock) runtime.Scheduler {
        return .{ .context = self, .now_fn = nowFn, .wait_fn = waitFn };
    }
    /// Installs this clock (and, optionally, request timestamps on a mock).
    pub fn attach(self: *VirtualClock, engine: *runtime.Client, mock: ?*MockTransport) void {
        engine.scheduler = self.scheduler();
        if (mock) |m| m.clock = self;
    }
    fn nowFn(context: ?*anyopaque, _: std.Io) i64 {
        const self: *VirtualClock = @ptrCast(@alignCast(context.?));
        return self.now_ms;
    }
    fn waitFn(context: ?*anyopaque, io: std.Io, ms: u64) !void {
        const self: *VirtualClock = @ptrCast(@alignCast(context.?));
        try io.checkCancel();
        self.now_ms += @intCast(@min(ms, std.math.maxInt(i64)));
        self.waits += 1;
    }
};

/// Reads a fixture file (text) relative to `dir`.
pub fn loadFixture(allocator: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8) ![]u8 {
    return dir.readFileAlloc(io, path, allocator, .limited(64 * 1024 * 1024));
}
/// Reads and parses a JSON fixture file (exact numbers kept as text); release with `deinit`.
pub fn loadJsonFixture(allocator: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8) !std.json.Parsed(std.json.Value) {
    const bytes = try loadFixture(allocator, io, dir, path);
    defer allocator.free(bytes);
    return std.json.parseFromSlice(std.json.Value, allocator, bytes, .{ .parse_numbers = false, .allocate = .alloc_always });
}

/// Mock-client factory: a scripted transport, a virtual clock and an engine wired
/// together at a stable heap address. `api()` is the typed facade.
pub const MockClient = struct {
    allocator: std.mem.Allocator,
    mock: MockTransport,
    clock: VirtualClock,
    engine: runtime.Client,
    pub fn create(allocator: std.mem.Allocator, io: std.Io, config: runtime.Config) !*MockClient {
        const self = try allocator.create(MockClient);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .mock = .init(allocator), .clock = .init(0), .engine = undefined };
        errdefer self.mock.deinit();
        var tuned = config;
        tuned.jitter = .none;
        self.engine = try runtime.Client.init(allocator, io, tuned, self.mock.transport());
        self.clock.attach(&self.engine, &self.mock);
        return self;
    }
    pub fn destroy(self: *MockClient) void {
        self.engine.deinit();
        self.mock.deinit();
        self.allocator.destroy(self);
    }
    pub fn api(self: *MockClient) facade.Client {
        return .{ .engine = &self.engine };
    }
    pub fn format(self: MockClient, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("MockClient{{ sends={d} }}", .{self.mock.requests.items.len});
    }
};
/// Replaces every occurrence of `secret` in `bytes` with `*` (in place), for
/// scrubbing recorded fixtures of keys before they are written anywhere.
pub fn scrubSecret(bytes: []u8, secret: []const u8) usize {
    if (secret.len == 0) return 0;
    var count: usize = 0;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, bytes, at, secret)) |found| {
        @memset(bytes[found..][0..secret.len], '*');
        at = found + secret.len;
        count += 1;
    }
    return count;
}

test "mock transport scripts replies, records requests and drives the runtime" {
    const a = std.testing.allocator;
    var mock = MockTransport.init(a);
    defer mock.deinit();
    try mock.push(.{ .status = 503, .body = "busy" });
    try mock.pushJson("{\"ok\":true}");
    var clock = VirtualClock.init(1000);
    var engine = try runtime.Client.init(a, std.testing.io, .{ .keys = .of(&.{"TESTKEY000000001"}), .jitter = .none }, mock.transport());
    defer engine.deinit();
    clock.attach(&engine, &mock);
    var response = try engine.execute("https://api.torn.com/v2/user?selections=basic", .{});
    defer response.deinit();
    try std.testing.expectEqualStrings("{\"ok\":true}", response.body);
    try std.testing.expectEqual(@as(usize, 2), mock.sends());
    try std.testing.expectEqual(@as(i64, 500), clock.elapsed());
    try std.testing.expectEqualStrings("/v2/user", mock.request(1).path());
    try std.testing.expectEqualStrings("basic", mock.request(1).query("selections").?);
    try std.testing.expectEqual(@as(?i64, 1500), mock.request(1).at_ms);
    try mock.expectDrained();
    const text = try std.fmt.allocPrint(a, "{f}", .{mock.request(0)});
    defer a.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "TESTKEY000000001") == null);
    var fixture = "{\"key\":\"TESTKEY000000001\"}".*;
    try std.testing.expectEqual(@as(usize, 1), scrubSecret(&fixture, "TESTKEY000000001"));
    try std.testing.expect(std.mem.indexOf(u8, &fixture, "TESTKEY") == null);
}

test "test kit: Torn errors, headers, request assertions, remaining and the mock client" {
    const a = std.testing.allocator;
    var mock_client = try MockClient.create(a, std.testing.io, .{ .keys = .of(&.{"TESTKEY000000001"}), .max_attempts = 2 });
    defer mock_client.destroy();
    const mock = &mock_client.mock;
    try mock.push(.{ .status = 503, .body = "busy", .headers = &.{.{ .name = "Retry-After", .value = "2" }} });
    try mock.respondTornError(7, "Incorrect ID-entity relation");
    try std.testing.expectEqual(@as(usize, 2), mock.remaining());
    var execution = try mock_client.api().rawPath("/user/profile?striptags=true", .{});
    defer execution.deinit();
    try std.testing.expectEqual(@as(usize, 0), mock.remaining());
    // Retry-After from a header: the virtual clock waited 2 s before the second send.
    try std.testing.expectEqual(@as(i64, 2000), mock_client.clock.elapsed());
    try std.testing.expectEqual(@as(?u32, 7), execution.failure.?.api_code);
    try std.testing.expectEqualStrings("getMyProfile", execution.failure.?.operation);
    try mock.assertRequest(1, "/v2/user/profile");
    try mock.assertQuery(1, &.{.{ "striptags", "true" }});
    try std.testing.expectError(error.UnexpectedPath, mock.assertRequest(0, "/v2/user"));
    try std.testing.expectError(error.MissingQueryParameter, mock.assertQuery(0, &.{.{ "cat", "x" }}));
    try std.testing.expectError(error.MissingRequest, mock.assertRequest(5, "/"));
    mock_client.clock.advance(500);
    mock_client.clock.set(10_000);
    try std.testing.expectEqual(@as(i64, 10_000), mock_client.clock.now_ms);
    const json = try std.json.Stringify.valueAlloc(a, mock.request(0), .{});
    defer a.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "TESTKEY000000001") == null);
}

test "test kit: response headers reach the response and fixtures load as text and JSON" {
    const a = std.testing.allocator;
    var mock = MockTransport.init(a);
    defer mock.deinit();
    try mock.push(.{ .body = "{}", .headers = &.{.{ .name = "X-Custom", .value = "yes" }} });
    var response = try mock.transport().send(a, std.testing.io, .{ .url = "https://api.torn.com/v2/user", .api_key = .init("k") });
    defer response.deinit();
    try std.testing.expectEqualStrings("yes", response.header("x-custom").?);
    var json = try loadJsonFixture(a, std.testing.io, std.Io.Dir.cwd(), "spec/shared/error-codes.json");
    defer json.deinit();
    try std.testing.expect(json.value.object.get("codes") != null);
    try mock.respondFixture(std.testing.io, std.Io.Dir.cwd(), "spec/shared/error-codes.json");
    try std.testing.expectEqual(@as(usize, 1), mock.remaining());
}
