//! Official 6.15.7 contract changes: user/gym unlocked gyms, calendar activity bounds,
//! named attack log schemas, stock analysis restocks, racing `available` races,
//! user/log nanostamp paging and `style: simple` multi-id paths. Offline and key-free;
//! the live fixtures under testdata/api-6.15.7 are scrubbed (ids and names anonymised).
const std = @import("std");
const model = @import("model.zig");
const current = @import("generated/current.zig");
const operations = @import("generated/operations.zig");
const contracts = @import("contracts.zig");
const selections = @import("generated/selections.zig");
const planner = @import("planner.zig");
const client = @import("client.zig");
const runtime = @import("runtime.zig");
const transport = @import("transport.zig");
const kit = @import("testing.zig");

const user_gym = @embedFile("testdata/api-6.15.7/user_gym.json");
const torn_calendar = @embedFile("testdata/api-6.15.7/torn_calendar.json");
const torn_attacklog = @embedFile("testdata/api-6.15.7/torn_attacklog.json");
const racing_races_available = @embedFile("testdata/api-6.15.7/racing_races_available.json");
const user_log = @embedFile("testdata/api-6.15.7/user_log.json");
// Built from the official ReportStockAnalysis schema: the test key's faction has no reports.
const faction_reports_stockanalysis = @embedFile("testdata/api-6.15.7/faction_reports_stockanalysis.json");

test "user/gym live payload decodes unlocked gyms, including unavailable ones" {
    var result = try contracts.decodeCurrent(current.UserGymResponse, std.testing.allocator, user_gym);
    defer result.deinit();
    const gym = result.value.gym;
    try std.testing.expectEqual(@as(current.GymId, 26), gym.id);
    try std.testing.expectEqualStrings("Frontline Fitness", gym.name);
    try std.testing.expectEqual(@as(usize, 4), gym.unlocked_gyms.len);
    try std.testing.expectEqual(@as(current.GymId, 1), gym.unlocked_gyms[0].id);
    try std.testing.expectEqualStrings("Premier Fitness", gym.unlocked_gyms[0].name);
    try std.testing.expect(gym.unlocked_gyms[0].available);
    const last = gym.unlocked_gyms[3];
    try std.testing.expectEqual(@as(current.GymId, 25), last.id);
    try std.testing.expect(!last.available);
    // `unlocked_gyms` and every UserUnlockedGym field are required.
    try std.testing.expectError(error.MissingField, contracts.decodeCurrent(current.UserGymResponse, std.testing.allocator,
        \\{"gym":{"id":26,"name":"Frontline Fitness"}}
    ));
    try std.testing.expectError(error.MissingField, contracts.decodeCurrent(current.UserUnlockedGym, std.testing.allocator,
        \\{"id":1,"name":"Premier Fitness"}
    ));
    try std.testing.expect(selections.user.gym.Response == current.UserGymResponse);
    try std.testing.expect(operations.getMyGym.Response == current.UserGymResponse);
}

test "torn/calendar live payload decodes earliest_start, latest_end and required fixed_start_time" {
    var result = try contracts.decodeCurrent(current.TornCalendarResponse, std.testing.allocator, torn_calendar);
    defer result.deinit();
    const calendar = result.value.calendar;
    try std.testing.expectEqual(@as(usize, 1), calendar.competitions.len);
    try std.testing.expectEqual(@as(usize, 20), calendar.events.len);
    const elimination = calendar.competitions[0];
    try std.testing.expectEqualStrings("Elimination", elimination.title);
    try std.testing.expectEqual(@as(i64, 1788609600), elimination.earliest_start);
    try std.testing.expectEqual(@as(i64, 1789732800), elimination.latest_end);
    try std.testing.expect(elimination.fixed_start_time);
    // Personal-time events span a wider window than their local start and end.
    const valentines = calendar.events[2];
    try std.testing.expectEqualStrings("Valentine's Day", valentines.title);
    try std.testing.expect(!valentines.fixed_start_time);
    try std.testing.expectEqual(@as(i64, 1771027200), valentines.start);
    try std.testing.expectEqual(@as(i64, 1770976800), valentines.earliest_start);
    try std.testing.expectEqual(@as(i64, 1771171199), valentines.latest_end);
    try std.testing.expect(valentines.earliest_start < valentines.start and valentines.latest_end > valentines.end);
    var personal: usize = 0;
    for (calendar.events) |event| {
        if (!event.fixed_start_time) personal += 1;
    }
    try std.testing.expectEqual(@as(usize, 15), personal);
    // All three fields are required since 6.15.7 (fixed_start_time was optional).
    try std.testing.expectError(error.MissingField, contracts.decodeCurrent(current.TornCalendarActivity, std.testing.allocator,
        \\{"title":"T","description":"D","start":1,"end":2,"earliest_start":1,"latest_end":2}
    ));
    try std.testing.expectError(error.MissingField, contracts.decodeCurrent(current.TornCalendarActivity, std.testing.allocator,
        \\{"title":"T","description":"D","start":1,"end":2,"fixed_start_time":true}
    ));
}

test "torn/attacklog live payload decodes named attacker, defender and item schemas" {
    var result = try contracts.decodeCurrent(current.AttackLogResponse, std.testing.allocator, torn_attacklog);
    defer result.deinit();
    const log = result.value.attacklog.log;
    try std.testing.expectEqual(@as(usize, 7), log.len);
    try std.testing.expectEqual(@as(usize, 5), result.value.attacklog.summary.len);
    const hit = log[3];
    try std.testing.expect(hit.action.eql(.hit));
    const attacker: current.AttackLogAttacker = hit.attacker.?;
    try std.testing.expectEqual(@as(current.UserId, 1001), attacker.id);
    try std.testing.expectEqualStrings("PlayerA", attacker.name);
    const weapon: current.AttackLogItem = attacker.item.?;
    try std.testing.expectEqual(@as(current.ItemId, 177), weapon.id);
    try std.testing.expectEqualStrings("Cobra Derringer", weapon.name);
    const defender: current.AttackLogDefender = hit.defender.?;
    try std.testing.expectEqual(@as(current.UserId, 1002), defender.id);
    try std.testing.expect(hit.attacker_item == .absent);
    // Stealthed entry: attacker, defender and attacker_item are all null.
    const stealthed = log[6];
    try std.testing.expectEqualStrings("Someone hit PlayerB", stealthed.text);
    try std.testing.expect(stealthed.attacker == null);
    try std.testing.expect(stealthed.defender == null);
    try std.testing.expect(stealthed.attacker_item == .null);
    // A stealthed attacker's temporary item is an AttackLogItem.
    var with_item = try contracts.decodeCurrent(current.AttackLog, std.testing.allocator,
        \\{"text":"Someone threw a Grenade","timestamp":1,"action":"hit","icon":"i","attacker":null,"defender":{"id":2,"name":"B"},"attacker_item":{"id":220,"name":"Grenade"}}
    );
    defer with_item.deinit();
    const item: current.AttackLogItem = with_item.value.attacker_item.value.?;
    try std.testing.expectEqual(@as(current.ItemId, 220), item.id);
    try std.testing.expectEqualStrings("Grenade", item.name);
    // The item object itself is no longer partial: both fields are required.
    try std.testing.expectError(error.MissingField, contracts.decodeCurrent(current.AttackLogItem, std.testing.allocator,
        \\{"id":220}
    ));
    try std.testing.expectError(error.MissingField, contracts.decodeCurrent(current.AttackLogAttacker, std.testing.allocator,
        \\{"id":1,"name":"A"}
    ));
}

test "faction/reports stock analysis decodes restock_timestamp as null and as a value" {
    var result = try contracts.decodeCurrent(current.ReportsResponse, std.testing.allocator, faction_reports_stockanalysis);
    defer result.deinit();
    try std.testing.expectEqual(@as(usize, 1), result.value.reports.len);
    const report = result.value.reports[0];
    try std.testing.expect(report.type.eql(.stockanalysis));
    try std.testing.expectEqual(@as(?current.UserId, null), report.target_id);
    const items = report.report.stock_analysis.items;
    try std.testing.expectEqual(@as(usize, 2), items.len);
    try std.testing.expect(items[0].country.eql(.Mexico));
    try std.testing.expectEqual(@as(?i64, 1794231800), items[0].restock_timestamp);
    try std.testing.expectEqual(@as(i64, 0), items[0].item.stock);
    try std.testing.expectEqual(@as(?i64, null), items[1].restock_timestamp);
    try std.testing.expectEqual(@as(i64, 1520), items[1].item.stock);
    try std.testing.expectEqual(@as(?i64, null), items[1].item.due);
    // restock_timestamp is required-nullable: omitting it fails.
    try std.testing.expectError(error.MissingField, contracts.decodeCurrent(current.ReportStockAnalysis, std.testing.allocator,
        \\{"items":[{"country":"Japan","item":{"id":277,"name":"Cherry Blossom","stock":1,"price":500,"value":1600,"due":null},"trip_duration":9480,"hourly_profit":830000}]}
    ));
    // `stock` gained its integer schema; it was previously an untyped required value.
    try std.testing.expectError(error.InvalidType, contracts.decodeCurrent(current.ReportStockAnalysis, std.testing.allocator,
        \\{"items":[{"country":"Japan","item":{"id":277,"name":"Cherry Blossom","stock":"many","price":500,"value":1600,"due":null},"trip_duration":9480,"hourly_profit":830000,"restock_timestamp":null}]}
    ));
}

test "racing/races cat=available payload decodes open races with a null end" {
    var result = try contracts.decodeCurrent(current.RacingRacesResponse, std.testing.allocator, racing_races_available);
    defer result.deinit();
    try std.testing.expectEqual(@as(usize, 3), result.value.races.len);
    for (result.value.races) |race| {
        try std.testing.expect(race.status.eql(.open));
        try std.testing.expectEqual(@as(?i64, null), race.schedule.end);
        try std.testing.expect(!race.is_official);
    }
    const first = result.value.races[0];
    try std.testing.expectEqualStrings("Revenant Racing", first.title);
    try std.testing.expectEqual(@as(i64, 1794337195), first.schedule.start);
}

test "RacingRacesCategoryEnum has official, custom and available; RacingRaceTypeEnum is unchanged" {
    const E = current.RacingRacesCategoryEnum;
    try std.testing.expectEqual(@as(usize, 3), E.known_values.len);
    inline for (.{ "official", "custom", "available" }) |literal| {
        var decoded = try contracts.decodeCurrent(E, std.testing.allocator, "\"" ++ literal ++ "\"");
        defer decoded.deinit();
        try std.testing.expect(decoded.value.isKnown());
        try std.testing.expectEqualStrings(literal, decoded.value.text());
    }
    try std.testing.expectEqual(@as(usize, 2), current.RacingRaceTypeEnum.known_values.len);
    // Strict contracts reject values beyond the pinned contract; tolerant decoding keeps them.
    try std.testing.expectError(error.InvalidEnum, contracts.decodeCurrent(E, std.testing.allocator, "\"future\""));
    var tolerant = try model.decode(E, std.testing.allocator, "\"future\"");
    defer tolerant.deinit();
    try std.testing.expect(!tolerant.value.isKnown());
    try std.testing.expectEqualStrings("future", tolerant.value.text());
    // The typed exact and generic `cat` parameters accept `available`.
    const exact: operations.getRacingRaces.Params = .{ .cat = .{ .value = .of(.available) } };
    try std.testing.expect(exact.cat.value.eql(.available));
    const generic: operations.getRacingGeneric.Params = .{ .cat = .{ .value = .{ .racing_races_category = .of(.available) } } };
    try std.testing.expect(generic.cat.value.racing_races_category.eql(.available));
}

test "planner sends racing races with cat=available and rejects unknown categories" {
    var plan = try planner.build(std.testing.allocator, .{ .resource = .racing, .selections = &.{"races"}, .filters = &.{.{ .name = "cat", .value = "available" }} });
    defer plan.deinit();
    try std.testing.expectEqual(@as(usize, 1), plan.calls.len);
    try std.testing.expectEqual(@as(u8, 2), plan.calls[0].version);
    try std.testing.expect(std.mem.indexOf(u8, plan.calls[0].query, "cat=available") != null);
    try std.testing.expectError(error.InvalidParameterValue, planner.build(std.testing.allocator, .{ .resource = .racing, .selections = &.{"races"}, .filters = &.{.{ .name = "cat", .value = "joinable" }} }));
}

const Wire = struct {
    url: []const u8,
    body: []const u8,
    count: usize = 0,
    fn send(ctx: ?*anyopaque, a: std.mem.Allocator, _: std.Io, request: transport.Request) !transport.Response {
        const self: *@This() = @ptrCast(@alignCast(ctx.?));
        try std.testing.expectEqualStrings(self.url, request.url);
        self.count += 1;
        return .{ .allocator = a, .status = 200, .body = try a.dupe(u8, self.body) };
    }
    fn engine(self: *@This()) !runtime.Client {
        return runtime.Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"test-only-placeholder"}), .base_url_v2 = "https://example.invalid/v2", .base_url_v1 = "https://example.invalid", .max_attempts = 1 }, .{ .context = self, .send_fn = send });
    }
};

test "exact racing races with cat=available sends the category" {
    var wire: Wire = .{ .url = "https://example.invalid/v2/racing/races?cat=available", .body = racing_races_available };
    var engine = try wire.engine();
    defer engine.deinit();
    const c: client.Client = .{ .engine = &engine };
    var result = try c.exact(operations.getRacingRaces, .{ .cat = .{ .value = .of(.available) } }, .{});
    defer result.deinit();
    try std.testing.expect(result.execution.failure == null);
    try std.testing.expectEqual(@as(usize, 1), wire.count);
    try std.testing.expectEqual(@as(usize, 3), result.value.?.races.len);
}

test "style simple multi-id paths keep literal commas: torn/1,2/items" {
    var wire: Wire = .{ .url = "https://example.invalid/v2/torn/1,2/items", .body =
        \\{"items":[]}
    };
    var engine = try wire.engine();
    defer engine.deinit();
    const c: client.Client = .{ .engine = &engine };
    var result = try c.exact(operations.getTornItemsSpecific, .{ .ids = &.{ 1, 2 } }, .{});
    defer result.deinit();
    try std.testing.expect(result.execution.failure == null);
    try std.testing.expectEqual(@as(usize, 1), wire.count);
    // Every multi-id path parameter in the contract is `style: simple`.
    inline for (.{ operations.getTornItemsSpecific, operations.getTornItemDetails, operations.getTornItemStats, operations.getTornHonorsSpecific, operations.getTornMedalsSpecific, operations.getForumThreads }) |Op| {
        try std.testing.expect(std.mem.indexOf(u8, Op.contract_json, "\"in\":\"path\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, Op.contract_json, "\"style\":\"simple\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, Op.contract_json, "\"explode\"") == null);
    }
    // Planned direct calls keep the delimiter too; each id is still percent-encoded.
    var plan = try planner.build(std.testing.allocator, .{ .resource = .torn, .selections = &.{"items"}, .target = &.{.{ .name = "ids", .value = "1,2" }}, .force_direct = true });
    defer plan.deinit();
    try std.testing.expectEqual(@as(usize, 1), plan.calls.len);
    try std.testing.expectEqualStrings("/torn/1,2/items", plan.calls[0].path);
}

fn expectExactUrl(comptime Op: type, params: Op.Params, url: []const u8) !void {
    // The body need not decode: Wire.send fails the call before counting on any other URL.
    var wire: Wire = .{ .url = url, .body = "{}" };
    var engine = try wire.engine();
    defer engine.deinit();
    const c: client.Client = .{ .engine = &engine };
    var result = try c.exact(Op, params, .{});
    defer result.deinit();
    try std.testing.expectEqual(@as(usize, 1), wire.count);
}

test "every multi-id exact path and planned direct path sends literal commas, never %2C" {
    try expectExactUrl(operations.getTornItemDetails, .{ .ids = &.{ 11, 12 } }, "https://example.invalid/v2/torn/11,12/itemdetails");
    try expectExactUrl(operations.getTornItemStats, .{ .ids = &.{ 11, 12 } }, "https://example.invalid/v2/torn/11,12/itemstats");
    try expectExactUrl(operations.getTornHonorsSpecific, .{ .ids = &.{ 1, 2, 3 } }, "https://example.invalid/v2/torn/1,2,3/honors");
    try expectExactUrl(operations.getTornMedalsSpecific, .{ .ids = &.{ 4, 5 } }, "https://example.invalid/v2/torn/4,5/medals");
    try expectExactUrl(operations.getForumThreads, .{ .categoryIds = &.{ 2, 9 } }, "https://example.invalid/v2/forum/2,9/threads");
    // A single id has no delimiter, so the path is unchanged.
    try expectExactUrl(operations.getTornItemsSpecific, .{ .ids = &.{7} }, "https://example.invalid/v2/torn/7/items");
    const cases = [_]struct { resource: planner.Resource, selection: []const u8, name: []const u8, path: []const u8 }{
        .{ .resource = .torn, .selection = "honors", .name = "ids", .path = "/torn/1,2/honors" },
        .{ .resource = .torn, .selection = "medals", .name = "ids", .path = "/torn/1,2/medals" },
        .{ .resource = .torn, .selection = "itemstats", .name = "ids", .path = "/torn/1,2/itemstats" },
        .{ .resource = .forum, .selection = "threads", .name = "categoryIds", .path = "/forum/1,2/threads" },
    };
    for (cases) |case| {
        var plan = try planner.build(std.testing.allocator, .{ .resource = case.resource, .selections = &.{case.selection}, .target = &.{.{ .name = case.name, .value = "1,2" }}, .force_direct = true });
        defer plan.deinit();
        try std.testing.expectEqualStrings(case.path, plan.calls[0].path);
        try std.testing.expect(std.mem.indexOf(u8, plan.calls[0].path, "%2C") == null);
    }
}

test "user/log nanostamp metadata decodes and the prev link keeps the nanostamp cursor" {
    var decoded = try contracts.decodeCurrent(current.UserLogsResponse, std.testing.allocator, user_log);
    defer decoded.deinit();
    try std.testing.expectEqual(@as(usize, 3), decoded.value.log.len);
    try std.testing.expectEqualStrings("1794235873988461998", decoded.value._metadata.nanostamp.value);
    try std.testing.expectEqualStrings("https://api.torn.com/v2/user/log?&limit=3&nanostamp=1794235873988461998", decoded.value._metadata.links.prev.?);

    var h: struct { mock: kit.MockTransport, engine: runtime.Client } = undefined;
    h.mock = kit.MockTransport.init(std.testing.allocator);
    defer h.mock.deinit();
    h.engine = try runtime.Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"KEY_A"}), .jitter = .none }, h.mock.transport());
    defer h.engine.deinit();
    // A key smuggled into a link is dropped; the runtime sends it only as a header.
    const leaked = try std.mem.replaceOwned(u8, std.testing.allocator, user_log, "&nanostamp=", "&key=LEAKED&nanostamp=");
    defer std.testing.allocator.free(leaked);
    try h.mock.pushJson(leaked);
    try h.mock.pushJson(
        \\{"log":[],"_metadata":{"links":{"prev":null,"next":null}}}
    );
    const api: client.Client = .{ .engine = &h.engine };
    var pager = try api.pages(operations.getMyLogs, .{ .limit = .{ .value = 3 } }, .{ .direction = .prev });
    defer pager.deinit();
    var count: usize = 0;
    while (try pager.next()) |page_value| {
        var page = page_value;
        defer page.deinit();
        try std.testing.expect(page.value != null);
        count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), count);
    try std.testing.expectEqual(@as(usize, 2), h.mock.sends());
    const second = h.mock.request(1);
    try std.testing.expect(std.mem.startsWith(u8, second.url, "https://api.torn.com/v2/user/log?"));
    try std.testing.expectEqualStrings("1794235873988461998", second.query("nanostamp").?);
    try std.testing.expectEqualStrings("3", second.query("limit").?);
    try std.testing.expect(second.query("key") == null);
    try std.testing.expect(std.mem.indexOf(u8, second.url, "LEAKED") == null);
    try std.testing.expectEqualStrings("KEY_A", second.api_key.expose());
}

test "6.15.7 metadata: new schemas are counted and removed ones are gone" {
    inline for (.{ "UserUnlockedGym", "AttackLogItem", "AttackLogAttacker", "AttackLogDefender", "RacingRacesCategoryEnum" }) |name| {
        try std.testing.expectEqualStrings(name, current.schemaName(@field(current, name)).?);
    }
    // CompanySearchParameter, Parameters and UserSearchParameter left the official contract.
    inline for (.{ "CompanySearchParameter", "Parameters", "UserSearchParameter" }) |name| try std.testing.expect(!@hasDecl(current, name));
    inline for (current.all_schema_names) |name| {
        try std.testing.expect(!std.mem.eql(u8, name, "CompanySearchParameter") and !std.mem.eql(u8, name, "Parameters") and !std.mem.eql(u8, name, "UserSearchParameter"));
    }
    // The user/log `from` and `to` bounds moved to ApiFromLog/ApiToLog: same wire names.
    try std.testing.expect(std.mem.indexOf(u8, operations.getMyLogs.contract_json, "#/components/parameters/ApiFromLog") != null);
    try std.testing.expect(std.mem.indexOf(u8, operations.getMyLogs.contract_json, "#/components/parameters/ApiToLog") != null);
    try std.testing.expect(@hasField(operations.getMyLogs.Params, "from") and @hasField(operations.getMyLogs.Params, "to") and @hasField(operations.getMyLogs.Params, "nanostamp"));
}
