//! torn/rankedwartemplates, access levels, required inventory `cat`, display case
//! user-or-discord ids, the `dvds_copied` rename, the territory war category fix, the
//! itemstats overrides, pagers and item iterators, the public inventory and README
//! checks, error kinds, key states and hook payloads. Offline and key-free. The fixtures under
//! testdata/api-6.22.0 are synthetic: rankedwartemplates follows the 6.22.0 schema and
//! itemstats is the live shape reported by the shared spec override.
const std = @import("std");
const model = @import("model.zig");
const client = @import("client.zig");
const runtime = @import("runtime.zig");
const contracts = @import("contracts.zig");
const catalog = @import("catalog.zig");
const helpers = @import("helpers.zig");
const current = @import("generated/current.zig");
const operations = @import("generated/operations.zig");
const selections = @import("generated/selections.zig");
const kit = @import("testing.zig");
const version = @import("version.zig");

const torn_rankedwartemplates = @embedFile("testdata/api-6.22.0/torn_rankedwartemplates.json");
const torn_itemstats = @embedFile("testdata/api-6.22.0/torn_itemstats.json");

fn harness() !*kit.MockClient {
    return kit.MockClient.create(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"KEY_A0000000000A"}) });
}

test "6.22.0: torn/rankedwartemplates is an exact operation, a typed helper and a generic selection" {
    const op = operations.getTornRankedWarTemplates;
    try std.testing.expectEqualStrings("/torn/rankedwartemplates", op.path);
    try std.testing.expect(op.access_level == .public and !op.paginated);
    try std.testing.expect(op.Response == current.TornRankedWarTemplatesResponse);
    try std.testing.expect(selections.torn.rankedwartemplates.Response == current.TornRankedWarTemplatesResponse);
    var strict = try contracts.decodeCurrent(current.TornRankedWarTemplatesResponse, std.testing.allocator, torn_rankedwartemplates);
    defer strict.deinit();
    try std.testing.expectEqualStrings("Tug of War", strict.value.rankedwartemplates.modes[0].name);
    try std.testing.expect(strict.value.rankedwartemplates.rules[0].description == null);

    const h = try harness();
    defer h.destroy();
    try h.mock.pushJson(torn_rankedwartemplates);
    try h.mock.pushJson(torn_rankedwartemplates);
    var exact = try h.api().exact(op, .{}, .{ .mode = .strict });
    defer exact.deinit();
    try std.testing.expectEqual(@as(usize, 1), exact.value.?.rankedwartemplates.modes.len);
    try h.mock.assertRequest(0, "/v2/torn/rankedwartemplates");
    var typed = try h.api().select(selections.torn.rankedwartemplates, &.{}, &.{}, .{});
    defer typed.deinit();
    try std.testing.expectEqualStrings("Day War", typed.value.?.rankedwartemplates.rules[1].name);
    try h.mock.assertQuery(1, &.{.{ "selections", "rankedwartemplates" }});
}

test "6.22.0: access levels, required inventory cat, display ids and renamed fields" {
    try std.testing.expectEqual(runtime.AccessLevel.minimal, operations.getMyGym.access_level);
    try std.testing.expectEqual(runtime.AccessLevel.minimal, operations.getMyItemModsInformation.access_level);
    try std.testing.expectEqual(runtime.AccessLevel.minimal, operations.getMyPerks.access_level);
    try std.testing.expectEqual(runtime.AccessLevel.public, operations.getTornHalloween.access_level);
    try std.testing.expectEqual(@as(?runtime.AccessLevel, .minimal), selections.user.gym.access_level);
    // `cat` is required: a plain field, not model.Presence.
    try std.testing.expect(@FieldType(operations.getMyInventory.Params, "cat") == current.TornInventoryItemType);
    try std.testing.expect(@FieldType(operations.getUserDisplayCase.Params, "id") == current.UserDiscordPathId);
    const h = try harness();
    defer h.destroy();
    try h.mock.pushJson("{\"display\":{\"items\":[]},\"_metadata\":{\"links\":{\"next\":null,\"prev\":null}}}");
    var display = try h.api().exact(operations.getUserDisplayCase, .{ .id = .{ .discord = "123456789012345678" } }, .{});
    defer display.deinit();
    try h.mock.assertRequest(0, "/v2/user/123456789012345678/display");
    var bootlegging = try model.decode(current.UserCrimeDetailsBootlegging, std.testing.allocator, "{\"online_store\":{\"earnings\":1,\"visits\":2,\"customers\":3,\"sales\":4},\"dvd_sales\":{\"action\":0,\"comedy\":0,\"drama\":0,\"fantasy\":0,\"horror\":0,\"romance\":0,\"thriller\":0,\"sci_fi\":0,\"total\":0,\"earnings\":0},\"dvds_copied\":42}");
    defer bootlegging.deinit();
    try std.testing.expectEqual(@as(i64, 42), bootlegging.value.dvds_copied);
    // `finsihed` was fixed to `finished`; the old spelling still decodes (open enum).
    try std.testing.expect(current.FactionTerritoryWarsCategoryEnum.parse("finished").isKnown());
    const old = current.FactionTerritoryWarsCategoryEnum.parse("finsihed");
    try std.testing.expect(!old.isKnown() and std.mem.eql(u8, old.text(), "finsihed"));
}

test "6.22.0: itemstats live shape through the typed helper in tolerant and strict mode" {
    const h = try harness();
    defer h.destroy();
    inline for (.{ model.Mode.tolerant, model.Mode.strict }) |mode| {
        try h.mock.pushJson(torn_itemstats);
        var typed = try h.api().select(selections.torn.itemstats, &.{.{ .name = "id", .value = "247" }}, &.{}, .{ .mode = mode });
        defer typed.deinit();
        if (typed.execution.failure) |failure| std.debug.print("{f}\n", .{failure});
        try std.testing.expectEqualStrings("Katana", typed.value.?.itemdetails[0].name);
        try std.testing.expectEqualStrings("Katana", typed.value.?.itemstats[0].name);
    }
    // A client-wide strict default applies to every call path.
    h.engine.config.decode_mode = .strict;
    try h.mock.pushJson("{\"itemstats\":[],\"surprise\":1}");
    var strict_default = try h.api().rawPath("/torn/247/itemstats", .{});
    defer strict_default.deinit();
    try std.testing.expectError(error.UnknownField, strict_default.decode(current.TornItemStatsResponse));
}

test "public inventory and README versions" {
    const a = std.testing.allocator;
    var helpers_count: usize = 0;
    inline for (@typeInfo(selections).@"struct".decl_names) |resource| {
        const Resource = @field(selections, resource);
        if (@TypeOf(Resource) == type) inline for (@typeInfo(Resource).@"struct".decl_names) |name| {
            const Token = @field(Resource, name);
            if (@TypeOf(Token) == type and @hasDecl(Token, "Response") and !@hasDecl(Token, "required_target")) helpers_count += 1;
        };
    }
    try std.testing.expectEqual(@as(usize, 249), operations.operation_count);
    try std.testing.expectEqual(@as(usize, 775), current.schema_count);
    try std.testing.expectEqual(@as(usize, 214), helpers_count);
    try std.testing.expectEqual(@as(usize, 71), catalog.paginated_count);
    try std.testing.expectEqual(@as(usize, 7), catalog.generic_paginated_count);
    try std.testing.expectEqual(@as(usize, 3), catalog.csv_count);
    // Conformance scenarios in spec/shared/conformance.
    var dir = try std.Io.Dir.cwd().openDir(std.testing.io, "spec/shared/conformance", .{ .iterate = true });
    defer dir.close(std.testing.io);
    var scenarios: usize = 0;
    var it = dir.iterate();
    while (try it.next(std.testing.io)) |entry| if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".json")) {
        var parsed = try kit.loadJsonFixture(a, std.testing.io, dir, entry.name);
        defer parsed.deinit();
        scenarios += parsed.value.object.get("scenarios").?.array.items.len;
    };
    try std.testing.expectEqual(@as(usize, 33), scenarios);
    // The README install line and compatibility line name the current versions.
    const readme = try kit.loadFixture(a, std.testing.io, std.Io.Dir.cwd(), "README.md");
    defer a.free(readme);
    const claims = .{ "Torn-Zig-SDK#v" ++ version.SDK_VERSION, "Torn API v2 " ++ current.spec_version };
    inline for (claims) |text| {
        if (std.mem.indexOf(u8, readme, text) == null) {
            std.debug.print("README does not state \"{s}\"\n", .{text});
            return error.ReadmeVersionDrift;
        }
    }
}

const points_page_1 = "{\"pointshistory\":[{\"timestamp\":3,\"price\":30,\"circulation\":300},{\"timestamp\":2,\"price\":20,\"circulation\":200}],\"_metadata\":{\"links\":{\"prev\":\"https://api.torn.com/v2/market/pointshistory?limit=2&to=1&key=LEAK\",\"next\":null}}}";
const points_page_2 = "{\"pointshistory\":[{\"timestamp\":1,\"price\":10,\"circulation\":100}],\"_metadata\":{\"links\":{\"prev\":null,\"next\":null}}}";

test "typed item iterators follow links across pages and stop at the item limit" {
    const h = try harness();
    defer h.destroy();
    try h.mock.pushJson(points_page_1);
    try h.mock.pushJson(points_page_2);
    var pages = try h.api().pages(operations.getMarketPointsHistory, .{ .limit = .{ .value = 2 } }, .{ .direction = .prev });
    defer pages.deinit();
    var items = pages.items();
    defer items.deinit();
    var prices: [3]?i64 = undefined;
    var n: usize = 0;
    while (try items.next()) |item| : (n += 1) prices[n] = item.price;
    try std.testing.expectEqual(@as(usize, 3), n);
    try std.testing.expectEqual(@as(?i64, 10), prices[2]);
    try std.testing.expectEqual(@as(usize, 2), h.mock.sends());
    try std.testing.expect(h.mock.request(1).query("key") == null);
    try std.testing.expectEqualStrings("1", h.mock.request(1).query("to").?);
    try std.testing.expect(ItemIs(operations.getMarketPointsHistory, current.MarketHistoryEntry));
    // Total item limit: one page is enough for two items, so only one request is sent.
    try h.mock.pushJson(points_page_1);
    var limited = try h.api().pages(operations.getMarketPointsHistory, .{}, .{ .direction = .prev, .limit = 2 });
    defer limited.deinit();
    var limited_items = limited.items();
    defer limited_items.deinit();
    var count: usize = 0;
    while (try limited_items.next()) |_| count += 1;
    try std.testing.expectEqual(@as(usize, 2), count);
    try std.testing.expectEqual(@as(usize, 3), h.mock.sends());
    // Raw item iterator on a raw pager; hooks and failures name the real operation.
    try h.mock.pushJson(points_page_2);
    var raw_pager = try h.api().paginate("/market/pointshistory?limit=1", .{});
    defer raw_pager.deinit();
    try std.testing.expectEqualStrings("getMarketPointsHistory", raw_pager.operation.?.id);
    var raw_items = try raw_pager.items();
    defer raw_items.deinit();
    const first = (try raw_items.next()).?;
    try std.testing.expectEqualStrings("10", first.object.get("price").?.number_string);
    try std.testing.expect((try raw_items.next()) == null);
    var unknown_pager = try h.api().paginate("/not/an/operation", .{});
    defer unknown_pager.deinit();
    try std.testing.expectError(error.UnknownListField, unknown_pager.items());
}

fn ItemIs(comptime Op: type, comptime T: type) bool {
    return client.ItemOf(Op) == T;
}

test "item models: nested lists, unions of lists and generic pagers" {
    try std.testing.expectEqualStrings("bazaar/items", operations.getMyBazaar.list_path.?);
    try std.testing.expectEqualStrings("attacklog/log", operations.getTornAttackLog.list_path.?);
    try std.testing.expect(@typeInfo(client.ItemOf(operations.getWarfare)) == .@"union");
    try std.testing.expect(@hasField(client.ItemOf(operations.getWarfare), "ranked_war_details_list"));
    try std.testing.expect(operations.getUserGeneric.paginated and operations.getUserGeneric.generic and operations.getUserGeneric.list_path == null);
    // Generic operations get (page) pagers.
    const h = try harness();
    defer h.destroy();
    try h.mock.pushJson("{\"attacks\":[],\"_metadata\":{\"links\":{\"next\":null,\"prev\":null}}}");
    var generic = try h.api().pages(operations.getUserGeneric, .{}, .{});
    defer generic.deinit();
    var page = (try generic.next()).?;
    defer page.deinit();
    try std.testing.expect(page.execution.failure == null);
}

test "open enums round-trip through std.json" {
    const a = std.testing.allocator;
    const Gender = current.UserGenderEnum;
    const json = try std.json.Stringify.valueAlloc(a, [_]Gender{ .of(.Male), .parse("Futuregender") }, .{});
    defer a.free(json);
    try std.testing.expectEqualStrings("[\"Male\",\"Futuregender\"]", json);
    var parsed = try std.json.parseFromSlice([]const Gender, a, json, .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value[0].eql(.Male));
    try std.testing.expectEqualStrings("Futuregender", parsed.value[1].unknown);
}

test "error kind names, key states and hook payloads" {
    try std.testing.expectEqualStrings("timeout", client.errorKind(error.Timeout));
    try std.testing.expectEqualStrings("cancelled", client.errorKind(error.Canceled));
    try std.testing.expectEqualStrings("no_usable_keys", client.errorKind(error.NoUsableKeys));
    try std.testing.expectEqualStrings("validation", client.errorKind(error.InvalidRoute));
    try std.testing.expectEqualStrings("decode", client.errorKind(error.MissingField));
    try std.testing.expectEqualStrings("transport", client.errorKind(error.ConnectionResetByPeer));
    const Recorder = struct {
        attempts: [4]u32 = undefined,
        versions: [4]u8 = undefined,
        codes: [4]?u32 = undefined,
        count: usize = 0,
        fn record(ctx: ?*anyopaque, event: *const runtime.Event) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            if (self.count < 4) {
                self.attempts[self.count] = event.attempt;
                self.versions[self.count] = event.api_version;
                self.codes[self.count] = event.api_code;
            }
            self.count += 1;
        }
    };
    const h = try kit.MockClient.create(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{ "KEY_A0000000000A", "KEY_B0000000000B" }), .detect_key_owners = true });
    defer h.destroy();
    var recorder: Recorder = .{};
    h.engine.hooks = .{ .context = &recorder, .on_request = Recorder.record, .on_retry = Recorder.record };
    try h.mock.pushJson("{\"info\":{\"access\":{\"type\":\"Full Access\"},\"user\":{\"id\":42}}}");
    try h.mock.pushJson("{\"info\":{\"access\":{\"type\":\"Limited Access\"},\"user\":{\"id\":7}}}");
    try h.mock.push(.{ .status = 503, .body = "busy", .headers = &.{.{ .name = "Retry-After", .value = "Thu, 01 Jan 1970 00:00:03 GMT" }} });
    try h.mock.pushJson("{\"timestamp\":1}");
    var result = try h.api().select(selections.user.timestamp, &.{}, &.{}, .{});
    defer result.deinit();
    try std.testing.expect(result.value != null);
    const states = try h.engine.keyStates(std.testing.allocator);
    defer std.testing.allocator.free(states);
    try std.testing.expectEqual(@as(usize, 1), states[1].index);
    try std.testing.expectEqual(@as(?i64, 42), states[0].owner);
    try std.testing.expectEqual(@as(?i64, 7), states[1].owner);
    // An HTTP-date Retry-After (3 s after the virtual epoch) is honoured.
    try std.testing.expectEqual(@as(i64, 3000), h.clock.elapsed());
    // Detection (2 requests), then request, retry, request of the logical call: attempts are 1-based.
    try std.testing.expectEqual(@as(u32, 1), recorder.attempts[2]);
    try std.testing.expectEqual(@as(u32, 1), recorder.attempts[3]);
    try std.testing.expectEqual(@as(u8, 2), recorder.versions[2]);
}

test "required access lookups and helpers" {
    try std.testing.expectEqual(@as(?runtime.AccessLevel, .minimal), catalog.requiredAccess(.user, &.{ "gym", "basic" }));
    var buffer: [96]u8 = undefined;
    try std.testing.expectEqualStrings("https://www.torn.com/messages.php?p=compose&XID=1", try helpers.sendMessageUrl(&buffer, 1));
    try std.testing.expectEqual(@as(i64, 86_400), helpers.nextTctMidnight(1));
}

test "old token names of renamed selections are the new tokens" {
    try std.testing.expect(selections.user.itemmod == selections.user.itemmods);
    try std.testing.expect(selections.faction.dirtbombs == selections.faction.dirtybombs);
}

test "open unions keep an unknown shape in tolerant mode and reject it in strict mode" {
    const payload = "{\"competition\":{\"name\":\"Winter Games\",\"snowballs\":7}}";
    var tolerant = try model.decode(current.UserCompetitionResponse, std.testing.allocator, payload);
    defer tolerant.deinit();
    switch (tolerant.value.competition) {
        .unknown_variant => |raw| try std.testing.expectEqualStrings("7", raw.object.get("snowballs").?.number_string),
        else => return error.TestExpectedUnknownVariant,
    }
    var strict_diagnostic: model.Diagnostic = .{ .mode = .strict };
    try std.testing.expectError(error.InvalidUnion, model.decodeDetailed(current.UserCompetitionResponse, std.testing.allocator, payload, &strict_diagnostic));
}

test "typed resource options route path parameters and filters" {
    const h = try harness();
    defer h.destroy();
    try h.mock.pushJson("{\"race\":{}}");
    const opts: selections.racing.Options = .{ .raceId = 18900843, .limit = 5, .comment = "typed" };
    var race = try h.api().selectOptions(selections.racing.race, opts, .{});
    defer race.deinit();
    // The planner may serve a path target through the generic endpoint (`id`).
    try h.mock.assertRequest(0, "/v2/racing");
    try h.mock.assertQuery(0, &.{ .{ "selections", "race" }, .{ "id", "18900843" }, .{ "limit", "5" }, .{ "comment", "typed" } });
    // Every resource has an Options struct with the generic `id` target and `extra`.
    inline for (.{ selections.user, selections.faction, selections.company, selections.forum, selections.key, selections.market, selections.property, selections.racing, selections.torn }) |resource| {
        try std.testing.expect(@hasField(resource.Options, "id") and @hasField(resource.Options, "extra"));
    }
}
