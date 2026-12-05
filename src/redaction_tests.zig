//! No public type that holds an API key may print the secret on
//! any formatting path: `{f}`, `{any}` (which bypasses `format` and prints fields) and
//! std.json. `{any}` renders a raw byte slice as decimal numbers, so every check also
//! looks for that rendering, not only for the literal text.
const std = @import("std");
const runtime = @import("runtime.zig");
const transport = @import("transport.zig");
const client = @import("client.zig");
const kit = @import("testing.zig");

const key_a = "SECRETKEYAAAA111";
const key_b = "SECRETKEYBBBB222";

/// `{any}` rendering of the first eight bytes, e.g. "83, 69, 67, 82, ...".
fn numeric(a: std.mem.Allocator, secret: []const u8) ![]const u8 {
    const text = try std.fmt.allocPrint(a, "{any}", .{secret[0..8]});
    defer a.free(text);
    return a.dupe(u8, std.mem.trim(u8, text, "{} "));
}
fn leaks(text: []const u8) !bool {
    const a = std.testing.allocator;
    inline for (.{ key_a, key_b }) |secret| {
        if (std.mem.indexOf(u8, text, secret) != null) return true;
        const bytes = try numeric(a, secret);
        defer a.free(bytes);
        if (std.mem.indexOf(u8, text, bytes) != null) return true;
    }
    return false;
}
fn expectClean(text: []const u8) !void {
    if (try leaks(text)) {
        std.debug.print("secret disclosed: {s}\n", .{text});
        return error.SecretDisclosed;
    }
}
fn expectAny(value: anytype) !void {
    const text = try std.fmt.allocPrint(std.testing.allocator, "{any}", .{value});
    defer std.testing.allocator.free(text);
    try expectClean(text);
}
fn expectFormat(value: anytype) !void {
    const text = try std.fmt.allocPrint(std.testing.allocator, "{f}", .{value});
    defer std.testing.allocator.free(text);
    try expectClean(text);
}
fn expectJson(value: anytype) !void {
    const text = try std.json.Stringify.valueAlloc(std.testing.allocator, value, .{});
    defer std.testing.allocator.free(text);
    try expectClean(text);
}
fn expectAll(value: anytype) !void {
    try expectAny(value);
    try expectFormat(value);
}

test "the check itself detects raw slices printed by {any}" {
    const Leaky = struct { key: []const u8 };
    const text = try std.fmt.allocPrint(std.testing.allocator, "{any}", .{Leaky{ .key = key_a }});
    defer std.testing.allocator.free(text);
    try std.testing.expect(try leaks(text));
}

test "Secret and Secrets redact {any}, {f} and JSON" {
    const secret: transport.Secret = .init(key_a);
    try expectAll(secret);
    try expectJson(secret);
    try std.testing.expectEqualStrings(key_a, secret.expose());
    const text = try std.fmt.allocPrint(std.testing.allocator, "{f}", .{secret});
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("***A111", text);
    const list: transport.Secrets = .of(&.{ key_a, key_b });
    try expectAll(list);
    try expectJson(list);
    try std.testing.expectEqual(@as(usize, 2), list.count());
}

test "configuration types redact keys on every format path" {
    const config: runtime.Config = .{
        .keys = .of(&.{ key_a, key_b }),
        .key_groups = &.{.of(&.{ key_a, key_b })},
        .key_access = &.{.{ .key = .init(key_a), .level = .full }},
    };
    try expectAll(config);
    try expectJson(config);
    try expectAll(config.key_access[0]);
    const request: transport.Request = .{ .url = "https://api.torn.com/v2/user", .api_key = .init(key_a) };
    try expectAll(request);
    try expectJson(request);
}

test "engine, facade, pager, test kit and results redact {any} and {f}" {
    const a = std.testing.allocator;
    var mock = kit.MockTransport.init(a);
    defer mock.deinit();
    try mock.pushJson("{\"error\":{\"code\":2,\"error\":\"Incorrect key\"}}");
    try mock.pushJson("{\"profile\":{}}");
    var engine = try runtime.Client.init(a, std.testing.io, .{
        .keys = .of(&.{ key_a, key_b }),
        .jitter = .none,
    }, mock.transport());
    defer engine.deinit();
    try expectAll(engine);
    try expectJson(engine);
    const api: client.Client = .{ .engine = &engine };
    try expectAll(api);
    var execution = try api.rawPath("/user/profile", .{});
    defer execution.deinit();
    try expectAny(execution);
    try expectAny(execution.reports);
    try std.testing.expectEqual(@as(usize, 2), mock.sends());
    try expectAll(mock.request(0));
    try expectJson(mock.request(0));
    try std.testing.expect(mock.request(0).usedKey(key_a));
    try expectAll(mock);
    const states = try engine.keyStates(a);
    defer a.free(states);
    for (states) |state| {
        try expectAll(state);
        try expectJson(state);
    }
    var pager = try api.paginate("/user/attacks", .{});
    defer pager.deinit();
    try expectAll(pager);
    const failure: client.Failure = .{ .kind = .api, .api_code = 2, .key = transport.KeyHint.of(key_a) };
    try expectAll(failure);
    try expectJson(failure);
}
