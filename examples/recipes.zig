//! The README recipes. `zig build examples` compiles this program but does not run it:
//! it makes real requests with the keys in `TORN_API_KEYS` or `TORN_API_KEY`.
const std = @import("std");
const torn = @import("torn");

pub fn main(init: std.process.Init) !void {
    var memory = torn.runtime.MemoryCache.init(init.gpa, init.io);
    defer memory.deinit();
    var engine = try keysFromEnvironment(init.gpa, init.io, init.environ_map.*);
    defer engine.deinit();
    const client: torn.Client = .{ .engine = &engine };
    engine.cache = memory.cache();
    engine.hooks = .{ .on_retry = logRetry };

    try batchOwnStatus(client);
    try factionRoster(client, 9356);
    try cheapestListing(client, 206);
    try recentAttacks(client);
    try factionAttackNews(client);
    try handleErrors(client);
    try rawRequest(client);
    accessLevels();
}

// Authentication & keys
fn keysFromEnvironment(gpa: std.mem.Allocator, io: std.Io, environ: std.process.Environ.Map) !torn.runtime.Client {
    // TORN_API_KEYS="key1,key2" (or TORN_API_KEY), plus the optional TORN_* settings.
    var diagnostic: torn.runtime.EnvDiagnostic = .{};
    return torn.runtime.Client.fromEnv(gpa, io, environ, .{}, &diagnostic) catch |err| {
        if (err == error.InvalidEnvironment) std.debug.print("invalid {s}\n", .{diagnostic.variable});
        return err;
    };
}

// Batching
fn batchOwnStatus(client: torn.Client) !void {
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
}

// Faction members
fn factionRoster(client: torn.Client, faction_id: i64) !void {
    var result = try client.exact(torn.operations.getFactionMembers, .{ .id = faction_id }, .{});
    defer result.deinit();
    const roster = result.value orelse return;
    for (roster.members) |member| {
        if (member.last_action.status.eql(.Online)) {
            std.debug.print("{s} (level {d}) is online: {s}\n", .{ member.name, member.level, member.status.description });
        }
    }
}

// Item market
fn cheapestListing(client: torn.Client, item_id: i64) !void {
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
}

// Pagination
fn recentAttacks(client: torn.Client) !void {
    // Follows `_metadata.links.next` for up to 5 pages of 100 attacks.
    var pages = try client.pages(torn.operations.getMyAttacks, .{ .limit = .{ .value = 100 } }, .{ .max_pages = 5 });
    defer pages.deinit();
    var attacks = pages.items();
    defer attacks.deinit();
    while (try attacks.next()) |attack| {
        const attacker = if (attack.attacker) |a| a.name else "someone";
        std.debug.print("{s} vs {s}: {s}\n", .{ attacker, attack.defender.name, attack.result.text() });
    }
}

fn factionAttackNews(client: torn.Client) !void {
    var pages = try client.pages(torn.operations.getMyFactionNews, .{ .cat = .of(.attack) }, .{ .limit = 250 });
    defer pages.deinit();
    var news = pages.items();
    defer news.deinit();
    while (try news.next()) |entry| std.debug.print("{d}: {s}\n", .{ entry.timestamp, entry.text });
}

// Errors
fn handleErrors(client: torn.Client) !void {
    var result = try client.exact(torn.operations.getMyLogs, .{}, .{});
    defer result.deinit();
    const failure = result.execution.failure orelse return;
    if (failure.code()) |code| switch (code) {
        .incorrect_key => std.debug.print("code 2: the key is wrong; check TORN_API_KEY\n", .{}),
        .too_many_requests => std.debug.print("code 5: over 100 requests per minute for this user\n", .{}),
        .key_temporary_disabled, .api_key_paused => std.debug.print("code {d}: key paused or owner inactive\n", .{@backingInt(code)}),
        .access_level_too_low => std.debug.print("code 16: this call needs a {s} key\n", .{@tagName(torn.operations.getMyLogs.access_level)}),
        else => std.debug.print("{f}\n", .{failure}),
    } else std.debug.print("{f}\n", .{failure}); // network, timeout, decode, ...
}

// Access levels
fn accessLevels() void {
    std.debug.print("logs need a {s} key\n", .{@tagName(torn.operations.getMyLogs.access_level)}); // full
    const needed = torn.catalog.requiredAccess(.user, &.{ "bars", "money" }); // .limited
    std.debug.assert(needed.? == .limited);
}

// Hooks
fn logRetry(_: ?*anyopaque, event: *const torn.runtime.Event) void {
    std.debug.print("retrying {s} (attempt {d}) in {d} ms\n", .{ event.operation, event.attempt, event.delay_ms });
}

// Raw access
fn rawRequest(client: torn.Client) !void {
    var execution = try client.rawPath("/torn/items?cat=Drug", .{});
    defer execution.deinit();
    const items = execution.field("items") orelse return;
    std.debug.print("{d} drugs\n", .{items.array.items.len});
}
