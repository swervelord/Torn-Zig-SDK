const std = @import("std");
const version = @import("version.zig");

/// Redacted key identity for reports, hooks and errors: `***` plus at most the
/// last four characters, and only for keys long enough that four characters reveal
/// little (16 characters, Torn's key length).
pub const KeyHint = struct {
    bytes: [7]u8 = "***\x00\x00\x00\x00".*,
    len: u8 = 3,
    pub fn of(key: []const u8) KeyHint {
        var hint: KeyHint = .{};
        if (key.len >= 16) {
            @memcpy(hint.bytes[3..7], key[key.len - 4 ..]);
            hint.len = 7;
        }
        return hint;
    }
    pub fn text(self: *const KeyHint) []const u8 {
        return self.bytes[0..self.len];
    }
    pub fn format(self: KeyHint, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll(self.bytes[0..self.len]);
    }
    pub fn jsonStringify(self: KeyHint, writer: anytype) !void {
        try writer.write(self.bytes[0..self.len]);
    }
};

/// A borrowed API key. The bytes are held behind a many-item pointer, so no
/// formatting path can print them: `{f}` and std.json write the redacted `KeyHint`,
/// `{any}` writes only an address and a length, and `{s}` does not compile. Call
/// `expose()` only where the key is actually sent (the Authorization header).
pub const Secret = struct {
    ptr: [*]const u8 = "".ptr,
    len: usize = 0,
    pub fn init(bytes: []const u8) Secret {
        return .{ .ptr = bytes.ptr, .len = bytes.len };
    }
    pub fn expose(self: Secret) []const u8 {
        return self.ptr[0..self.len];
    }
    pub fn hint(self: Secret) KeyHint {
        return KeyHint.of(self.expose());
    }
    pub fn eql(self: Secret, bytes: []const u8) bool {
        return std.mem.eql(u8, self.expose(), bytes);
    }
    pub fn format(self: Secret, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try self.hint().format(writer);
    }
    pub fn jsonStringify(self: Secret, writer: anytype) !void {
        try writer.write(self.hint().text());
    }
};
/// A borrowed list of API keys (`Config.keys`, `Config.key_groups`), redacted on every
/// formatting path like `Secret`. Build it with `.of(&.{key_a, key_b})`.
pub const Secrets = struct {
    ptr: [*]const []const u8 = (&[_][]const u8{}).ptr,
    len: usize = 0,
    pub fn of(keys: []const []const u8) Secrets {
        return .{ .ptr = keys.ptr, .len = keys.len };
    }
    pub fn count(self: Secrets) usize {
        return self.len;
    }
    pub fn get(self: Secrets, index: usize) Secret {
        return .init(self.ptr[index]);
    }
    pub fn expose(self: Secrets) []const []const u8 {
        return self.ptr[0..self.len];
    }
    pub fn format(self: Secrets, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll("[");
        for (self.expose(), 0..) |key, i| try writer.print("{s}{f}", .{ if (i == 0) "" else ", ", KeyHint.of(key) });
        try writer.writeAll("]");
    }
    pub fn jsonStringify(self: Secrets, writer: anytype) !void {
        try writer.beginArray();
        for (self.expose()) |key| try writer.write(KeyHint.of(key).text());
        try writer.endArray();
    }
};
/// Writes `url` with any userinfo (`user:password@`) replaced by `***@`.
pub fn writeRedactedUrl(writer: *std.Io.Writer, url: []const u8) std.Io.Writer.Error!void {
    const scheme_end = if (std.mem.indexOf(u8, url, "://")) |at| at + 3 else 0;
    const rest = url[scheme_end..];
    const authority_end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    if (std.mem.lastIndexOfScalar(u8, rest[0..authority_end], '@')) |at| {
        try writer.writeAll(url[0..scheme_end]);
        try writer.writeAll("***");
        try writer.writeAll(rest[at..]);
    } else try writer.writeAll(url);
}

/// Credentials are borrowed only for the duration of send. Never format Request.
/// The key is sent only as `Authorization: ApiKey <key>`, for v1 and v2 alike;
/// no URL ever carries it. `api_key` is a redacting wrapper. There is no proxy
/// support: Torn does not allow API traffic to be routed through proxies.
pub const Request = struct {
    url: []const u8,
    api_key: Secret,
    user_agent: []const u8 = version.user_agent,
    max_body_bytes: usize = 64 * 1024 * 1024,
    /// Send `X-Http-Status-Codes: true` (v2 only; set by the runtime from
    /// `Config.http_status_codes`). Custom transports should honor it.
    http_status_codes: bool = false,

    pub fn format(_: Request, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll("Request{redacted}");
    }
    pub fn jsonStringify(_: Request, writer: anytype) !void {
        try writer.write(.{ .request = "redacted" });
    }
};

pub const Header = struct { name: []const u8, value: []const u8 };
pub const Response = struct {
    allocator: std.mem.Allocator,
    status: u16,
    body: []u8,
    retry_after_ms: u64 = 0,
    /// Runtime metadata (set by runtime.Client.execute, defaults for raw transports).
    key_index: ?usize = null,
    key_hint: KeyHint = .{},
    /// Total HTTP sends made for this logical request.
    sends: u32 = 0,
    /// Torn error code of the returned envelope, if any.
    api_code: ?u32 = null,
    /// Every key was disabled while serving this request; the body is the last error.
    no_usable_keys: bool = false,
    from_cache: bool = false,
    /// Response headers when the transport reports them (the test kit does), owned by
    /// `allocator` when `headers_owned`.
    headers: []const Header = &.{},
    headers_owned: bool = false,

    /// First header named `name` (case-insensitive).
    pub fn header(self: *const Response, name: []const u8) ?[]const u8 {
        for (self.headers) |entry| if (std.ascii.eqlIgnoreCase(entry.name, name)) return entry.value;
        return null;
    }
    pub fn deinit(self: *Response) void {
        if (self.headers_owned) {
            for (self.headers) |entry| {
                self.allocator.free(entry.name);
                self.allocator.free(entry.value);
            }
            self.allocator.free(self.headers);
        }
        self.allocator.free(self.body);
        self.* = undefined;
    }
};

pub const Transport = struct {
    context: ?*anyopaque = null,
    send_fn: *const fn (?*anyopaque, std.mem.Allocator, std.Io, Request) anyerror!Response = nativeSend,

    pub fn send(self: Transport, allocator: std.mem.Allocator, io: std.Io, request: Request) !Response {
        return self.send_fn(self.context, allocator, io, request) catch |err| {
            try io.checkCancel();
            return err;
        };
    }
};

fn validHeader(value: []const u8) bool {
    return std.mem.indexOfAny(u8, value, "\r\n\x00") == null;
}

/// One `std.http.Client` shared by every direct send of a runtime client: connections
/// are pooled (keep-alive) and the CA bundle is scanned once (std.http.Client is safe
/// for concurrent requests).
pub const Pool = struct {
    client: std.http.Client,
    pub fn init(allocator: std.mem.Allocator, io: std.Io) Pool {
        return .{ .client = .{ .allocator = allocator, .io = io } };
    }
    pub fn deinit(self: *Pool) void {
        self.client.deinit();
        self.* = undefined;
    }
    pub fn transport(self: *Pool) Transport {
        return .{ .context = self, .send_fn = pooledSend };
    }
    fn pooledSend(context: ?*anyopaque, allocator: std.mem.Allocator, io: std.Io, request: Request) !Response {
        const self: *Pool = @ptrCast(@alignCast(context.?));
        return sendWith(&self.client, allocator, io, request, true);
    }
};

/// Uses the selected Io backend for cancelable DNS, TCP, TLS and body reads.
/// Every send owns its HTTP client; credentials never cross a redirect.
/// runtime.Client uses a shared `Pool` instead for direct sends.
pub fn nativeSend(_: ?*anyopaque, allocator: std.mem.Allocator, io: std.Io, request: Request) !Response {
    var client: std.http.Client = .{ .allocator = allocator, .io = io };
    defer client.deinit();
    return sendWith(&client, allocator, io, request, true);
}

fn sendWith(client: *std.http.Client, allocator: std.mem.Allocator, io: std.Io, request: Request, keep_alive: bool) !Response {
    if (!validHeader(request.api_key.expose()) or !validHeader(request.user_agent) or !validHeader(request.url)) return error.InvalidHeader;
    if (request.max_body_bytes == 0) return error.InvalidBodyLimit;
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    const uri = try std.Uri.parse(request.url);
    const authorization = try std.fmt.allocPrint(allocator, "ApiKey {s}", .{request.api_key.expose()});
    defer allocator.free(authorization);
    const status_header = [_]std.http.Header{.{ .name = "X-Http-Status-Codes", .value = "true" }};
    var req = try client.request(.GET, uri, .{
        .redirect_behavior = .unhandled,
        .keep_alive = keep_alive,
        .extra_headers = if (request.http_status_codes) &status_header else &.{},
        .headers = .{
            .authorization = .{ .override = authorization },
            .user_agent = .{ .override = request.user_agent },
            .accept_encoding = .{ .override = "identity" },
        },
    });
    defer req.deinit();
    try req.sendBodiless();
    var response = try req.receiveHead(&.{});
    const status: u16 = @backingInt(response.head.status);
    var retry_after_ms: u64 = 0;
    var headers = response.head.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "retry-after")) {
            retry_after_ms = parseRetryAfter(header.value, std.Io.Clock.real.now(io).toMilliseconds());
        }
    }
    if (response.head.content_length) |len| if (len > request.max_body_bytes) return error.ResponseTooLarge;
    if (response.head.content_encoding != .identity) return error.UnsupportedResponseCompression;
    var buffer: [8192]u8 = undefined;
    const reader = response.reader(&buffer);
    const body = reader.allocRemaining(allocator, .limited(request.max_body_bytes)) catch |err| switch (err) {
        error.StreamTooLong => return error.ResponseTooLarge,
        error.ReadFailed => return response.bodyErr() orelse error.BodyReadFailed,
        else => return err,
    };
    if (response.head.content_length) |expected| if (body.len != expected) {
        allocator.free(body);
        return error.BodyReadFailed;
    };
    return .{ .allocator = allocator, .status = status, .body = body, .retry_after_ms = retry_after_ms };
}

test "key hints reveal at most the last four characters" {
    try std.testing.expectEqualStrings("***", KeyHint.of("short").text());
    try std.testing.expectEqualStrings("***4567", KeyHint.of("SECRETKEY1234567").text());
}

/// RFC 9110 delta-seconds and preferred IMF-fixdate. Invalid dates are ignored.
pub fn parseRetryAfter(raw: []const u8, now_ms: i64) u64 {
    const value = std.mem.trim(u8, raw, " \t");
    if (std.fmt.parseInt(u64, value, 10)) |seconds| {
        return std.math.mul(u64, seconds, 1000) catch std.math.maxInt(u64);
    } else |_| {}
    if (value.len != 29 or !std.mem.eql(u8, value[25..], " GMT") or value[3] != ',' or value[4] != ' ' or value[7] != ' ' or value[11] != ' ' or value[16] != ' ' or value[19] != ':' or value[22] != ':') return 0;
    const day = std.fmt.parseInt(u8, value[5..7], 10) catch return 0;
    const year = std.fmt.parseInt(u16, value[12..16], 10) catch return 0;
    const hour = std.fmt.parseInt(u8, value[17..19], 10) catch return 0;
    const minute = std.fmt.parseInt(u8, value[20..22], 10) catch return 0;
    const second = std.fmt.parseInt(u8, value[23..25], 10) catch return 0;
    if (year < 1970 or hour > 23 or minute > 59 or second > 59) return 0;
    const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    var month: ?usize = null;
    for (months, 0..) |name, i| if (std.mem.eql(u8, value[8..11], name)) {
        month = i;
        break;
    };
    const m = month orelse return 0;
    const lengths = [_]u16{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    if (day == 0 or day > lengths[m] + @as(u16, if (m == 1 and leap(year)) 1 else 0)) return 0;
    var days: i64 = 0;
    for (1970..year) |y| days += if (leap(y)) @as(i64, 366) else @as(i64, 365);
    for (lengths[0..m], 0..) |len, i| days += len + @as(u16, if (i == 1 and leap(year)) 1 else 0);
    days += day - 1;
    const timestamp = ((days * 24 + hour) * 3600 + @as(i64, minute) * 60 + second) * 1000;
    if (timestamp <= now_ms) return 0;
    return @intCast(std.math.sub(i64, timestamp, now_ms) catch return std.math.maxInt(u64));
}

fn leap(year: usize) bool {
    return year % 4 == 0 and (year % 100 != 0 or year % 400 == 0);
}

test "Retry-After handles seconds dates and invalid calendar boundaries" {
    try std.testing.expectEqual(@as(u64, 3000), parseRetryAfter("3", 0));
    try std.testing.expectEqual(@as(u64, 1000), parseRetryAfter("Thu, 01 Jan 1970 00:00:01 GMT", 0));
    try std.testing.expectEqual(@as(u64, 0), parseRetryAfter("Thu, 31 Feb 2026 00:00:01 GMT", 0));
    try std.testing.expectEqual(@as(u64, 0), parseRetryAfter("Thu, 01 Jan 1970 00:00:01 GMT", 2000));
}

test "header validation rejects injection" {
    try std.testing.expect(validHeader("safe"));
    try std.testing.expect(!validHeader("secret\r\nX: y"));
    try std.testing.expectError(error.InvalidHeader, nativeSend(null, std.testing.allocator, std.testing.io, .{ .url = "http://127.0.0.1", .api_key = .init("x\r\n") }));
}

const LocalServer = struct {
    listener: std.Io.net.Server,
    payload: []const u8,
    expected_start: []const u8,

    fn serve(self: *LocalServer, io: std.Io) !void {
        const stream = try self.listener.accept(io);
        defer stream.close(io);
        var read_buffer: [8192]u8 = undefined;
        var reader = stream.reader(io, &read_buffer);
        const line = (try reader.interface.takeDelimiter('\n')) orelse return error.MissingRequest;
        try std.testing.expect(std.mem.startsWith(u8, line, self.expected_start));
        try std.testing.expect(std.mem.indexOf(u8, line, "test-key") == null);
        var authorization_seen = false;
        while (try reader.interface.takeDelimiter('\n')) |header| {
            if (std.mem.eql(u8, header, "\r")) break;
            if (std.mem.startsWith(u8, header, "authorization: ApiKey test-key")) authorization_seen = true;
        }
        try std.testing.expect(authorization_seen);
        var write_buffer: [8192]u8 = undefined;
        var writer = stream.writer(io, &write_buffer);
        try writer.interface.writeAll(self.payload);
        try writer.interface.flush();
    }

    fn init(payload: []const u8, expected_start: []const u8) !LocalServer {
        const address = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
        return .{ .listener = try address.listen(std.testing.io, .{ .reuse_address = true }), .payload = payload, .expected_start = expected_start };
    }
};

test "native HTTP owns response and preserves retry headers" {
    const io = std.testing.io;
    var server = try LocalServer.init("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\nRetry-After: 3\r\n\r\n{}", "GET /user HTTP/1.1");
    defer server.listener.deinit(io);
    var future = try io.concurrent(LocalServer.serve, .{ &server, io });
    defer future.cancel(io) catch {};
    const url = try std.fmt.allocPrint(std.testing.allocator, "http://127.0.0.1:{d}/user", .{server.listener.socket.address.getPort()});
    defer std.testing.allocator.free(url);
    var response = try nativeSend(null, std.testing.allocator, io, .{ .url = url, .api_key = .init("test-key") });
    defer response.deinit();
    try std.testing.expectEqual(@as(u16, 200), response.status);
    try std.testing.expectEqualStrings("{}", response.body);
    try std.testing.expectEqual(@as(u64, 3000), response.retry_after_ms);
    try future.await(io);
}

test "native redirect response is returned without forwarding credentials" {
    const io = std.testing.io;
    var server = try LocalServer.init("HTTP/1.1 302 Found\r\nContent-Length: 0\r\nConnection: close\r\nLocation: http://127.0.0.1:1/leak\r\n\r\n", "GET / HTTP/1.1");
    defer server.listener.deinit(io);
    var future = try io.concurrent(LocalServer.serve, .{ &server, io });
    defer future.cancel(io) catch {};
    const url = try std.fmt.allocPrint(std.testing.allocator, "http://127.0.0.1:{d}/", .{server.listener.socket.address.getPort()});
    defer std.testing.allocator.free(url);
    var response = try nativeSend(null, std.testing.allocator, io, .{ .url = url, .api_key = .init("test-key") });
    defer response.deinit();
    try std.testing.expectEqual(@as(u16, 302), response.status);
    try future.await(io);
}

test "native HTTP rejects body beyond configured limit" {
    const io = std.testing.io;
    var server = try LocalServer.init("HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nlong", "GET / HTTP/1.1");
    defer server.listener.deinit(io);
    var future = try io.concurrent(LocalServer.serve, .{ &server, io });
    defer future.cancel(io) catch {};
    const url = try std.fmt.allocPrint(std.testing.allocator, "http://127.0.0.1:{d}/", .{server.listener.socket.address.getPort()});
    defer std.testing.allocator.free(url);
    try std.testing.expectError(error.ResponseTooLarge, nativeSend(null, std.testing.allocator, io, .{ .url = url, .api_key = .init("test-key"), .max_body_bytes = 3 }));
    try future.await(io);
}

test "native HTTPS rejects a malformed TLS peer before sending authentication" {
    const Peer = struct {
        fn serve(listener: *std.Io.net.Server, io: std.Io) !void {
            const stream = try listener.accept(io);
            defer stream.close(io);
            var read_buffer: [4096]u8 = undefined;
            var reader = stream.reader(io, &read_buffer);
            // A TLS handshake record precedes application authentication.
            try std.testing.expectEqual(@as(u8, 0x16), try reader.interface.takeByte());
            var write_buffer: [512]u8 = undefined;
            var writer = stream.writer(io, &write_buffer);
            try writer.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n");
            try writer.interface.flush();
        }
    };
    const io = std.testing.io;
    const address = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var peer = try io.concurrent(Peer.serve, .{ &listener, io });
    defer peer.cancel(io) catch {};
    const url = try std.fmt.allocPrint(std.testing.allocator, "https://127.0.0.1:{d}/", .{listener.socket.address.getPort()});
    defer std.testing.allocator.free(url);
    try std.testing.expectError(error.TlsInitializationFailed, nativeSend(null, std.testing.allocator, io, .{ .url = url, .api_key = .init("test-key") }));
    try peer.await(io);
}

test "native chunked HTTP body fails explicitly beyond streaming limit" {
    const io = std.testing.io;
    var server = try LocalServer.init("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\nlong\r\n0\r\n\r\n", "GET / HTTP/1.1");
    defer server.listener.deinit(io);
    var future = try io.concurrent(LocalServer.serve, .{ &server, io });
    defer future.cancel(io) catch {};
    const url = try std.fmt.allocPrint(std.testing.allocator, "http://127.0.0.1:{d}/", .{server.listener.socket.address.getPort()});
    defer std.testing.allocator.free(url);
    try std.testing.expectError(error.ResponseTooLarge, nativeSend(null, std.testing.allocator, io, .{ .url = url, .api_key = .init("test-key"), .max_body_bytes = 3 }));
    try future.await(io);
}
