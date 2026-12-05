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
