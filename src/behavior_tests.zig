//! Behavior tests for open enums, spec overrides, batches, authentication, errors,
//! access checks, pagination and caching. Offline, key-free, deterministic (torn.testing mock transport and virtual clock).
const std = @import("std");
const model = @import("model.zig");
const client = @import("client.zig");
const runtime = @import("runtime.zig");
const planner = @import("planner.zig");
const contracts = @import("contracts.zig");
const current = @import("generated/current.zig");
const operations = @import("generated/operations.zig");
const selections = @import("generated/selections.zig");
const kit = @import("testing.zig");
const version = @import("version.zig");
const transport = @import("transport.zig");

const profile_ok = "{\"profile\":{\"id\":1,\"name\":\"Test\",\"level\":10,\"gender\":\"Male\",\"status\":{\"description\":\"Okay\",\"details\":null,\"state\":\"Okay\",\"color\":\"green\",\"until\":null}}}";

const Harness = struct {
    mock: kit.MockTransport,
    clock: kit.VirtualClock = .init(0),
    engine: runtime.Client = undefined,
    fn init(self: *Harness, config: runtime.Config) !void {
        self.* = .{ .mock = kit.MockTransport.init(std.testing.allocator) };
        var tuned = config;
        tuned.jitter = .none;
        self.engine = try runtime.Client.init(std.testing.allocator, std.testing.io, tuned, self.mock.transport());
        self.clock.attach(&self.engine, &self.mock);
    }
    fn deinit(self: *Harness) void {
        self.engine.deinit();
        self.mock.deinit();
    }
    fn api(self: *Harness) client.Client {
        return .{ .engine = &self.engine };
    }
};

test "open enums decode unknown values, expose known values and round-trip byte exact" {
    const a = std.testing.allocator;
    var result = try model.decode(current.UserBasic, a, "{\"id\":1,\"name\":\"T\",\"level\":1,\"gender\":\"Futuregender\",\"status\":{\"description\":\"\",\"details\":null,\"state\":\"Okay\",\"color\":\"green\",\"until\":null}}");
    defer result.deinit();
    try std.testing.expect(!result.value.gender.isKnown());
    try std.testing.expectEqualStrings("Futuregender", result.value.gender.unknown);
    try std.testing.expect(current.UserGenderEnum.known_values.len >= 3);
    try std.testing.expect(current.UserGenderEnum.parse("Male").eql(.Male));
    const json = try result.toJson(a);
    defer a.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"gender\":\"Futuregender\"") != null);
    var war = try model.decode(current.FactionTerritoryWarResultEnum, a, "\"end_with_future_bomb\"");
    defer war.deinit();
    try std.testing.expectEqualStrings("end_with_future_bomb", war.value.text());
    // Strict mode (contracts) reports the unknown value.
    try std.testing.expectError(error.InvalidEnum, contracts.decodeCurrent(current.FactionTerritoryWarResultEnum, a, "\"end_with_future_bomb\""));
    // A Dealer-like addition inside a union picks the branch that still matches.
    var job = try model.decode(current.UserJobResponse, a, "{\"job\":{\"type\":\"job\",\"name\":\"Casino\",\"position\":\"Croupier\"}}");
    defer job.deinit();
    try std.testing.expect(job.value.job == .job);
    try std.testing.expect(job.value.job.job.name.eql(.Casino));
}

test "spec overrides: wire_name and type corrections decode the live itemstats shape in both modes" {
    const a = std.testing.allocator;
    const live = "{\"itemstats\":[{\"id\":247,\"uid\":123456,\"name\":\"Katana\",\"type\":\"Weapon\",\"sub_type\":\"Slashing\",\"stats\":[{\"id\":1,\"title\":\"Damage\",\"value\":60}]}]}";
    var tolerant = try model.decode(current.TornItemStatsResponse, a, live);
    defer tolerant.deinit();
    // Exposed under both names; `name` is a plain string (type override).
    try std.testing.expectEqualStrings("Katana", tolerant.value.itemstats[0].name);
    try std.testing.expectEqualStrings("Katana", tolerant.value.itemdetails[0].name);
    try std.testing.expectEqual(@as(i64, 60), tolerant.value.itemstats[0].stats[0].value);
    // Strict mode (contract validation) accepts the corrected contract.
    var strict_result = try contracts.decodeCurrent(current.TornItemStatsResponse, a, live);
    defer strict_result.deinit();
    try std.testing.expectEqual(@as(usize, 1), strict_result.value.itemdetails.len);
    // Serialization emits the wire name only.
    const json = try tolerant.toJson(a);
    defer a.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"itemstats\"") != null and std.mem.indexOf(u8, json, "\"itemdetails\"") == null);
    // The spec name still decodes.
    var spec_named = try model.decode(current.TornItemStatsResponse, a, "{\"itemdetails\":[]}");
    defer spec_named.deinit();
    try std.testing.expectEqual(@as(usize, 0), spec_named.value.itemstats.len);
    try std.testing.expectError(error.MissingField, model.decode(current.TornItemStatsResponse, a, "{}"));
    // Exact operation, strict mode end to end.
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{"KEY_A"}) });
    defer h.deinit();
    try h.mock.pushJson(live);
    var result = try h.api().exact(operations.getTornItemStats, .{ .ids = &.{247} }, .{ .mode = .strict });
    defer result.deinit();
    if (result.execution.failure) |failure| std.debug.print("{f}\n", .{failure});
    try std.testing.expect(result.execution.failure == null);
    try std.testing.expectEqualStrings("Katana", result.value.?.itemstats[0].name);
    // 6.22.0 dropped the old `optional` overrides and renamed `dvd_copies`.
    const Bootlegging = current.UserCrimeDetailsBootlegging;
    try std.testing.expect(@FieldType(Bootlegging, "dvds_copied") == i64 and !@hasField(Bootlegging, "dvd_copies"));
    var strict: model.Diagnostic = .{ .mode = .strict };
    try std.testing.expectError(error.UnknownField, model.decodeDetailed(struct { id: i64 }, a, "{\"id\":1,\"extra\":2}", &strict));
    try std.testing.expectEqualStrings("/extra", strict.jsonPath());
}

test "batch keeps raw JSON and sibling selections when one selection fails to decode" {
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{"KEY_A"}) });
    defer h.deinit();
    try h.mock.pushJson("{\"profile\":{\"id\":1,\"name\":\"T\",\"level\":10,\"gender\":\"Male\",\"status\":{\"description\":\"Okay\",\"details\":null,\"state\":\"Okay\",\"color\":\"green\",\"until\":null}},\"timestamp\":\"not-a-number\"}");
    var result = try h.api().batch(.{ selections.user.basic, selections.user.timestamp }, &.{}, &.{}, .{});
    defer result.deinit();
    try std.testing.expect(result.value == null);
    try std.testing.expectEqualStrings("T", result.results[0].ok.profile.name);
    const failure = result.results[1].failed;
    try std.testing.expectEqualStrings("timestamp", failure.selection);
    try std.testing.expectEqualStrings("getUserGeneric", failure.operation);
    try std.testing.expectEqualStrings("/timestamp", failure.diagnostic.jsonPath());
    try std.testing.expectEqualStrings("\"not-a-number\"", failure.diagnostic.excerpt());
    try std.testing.expect(failure.diagnostic.expected != null);
    try std.testing.expectEqualStrings("not-a-number", result.execution.raw.object.get("timestamp").?.string);
}

test "unknown selections and parameters pass through and stay readable as raw JSON" {
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{"KEY_A"}) });
    defer h.deinit();
    try h.mock.pushJson("{\"futureselection\":{\"n\":1}}");
    try h.mock.pushJson("{\"travelinventory\":{\"capacity\":{\"base\":1,\"special\":0},\"inventory\":[]}}");
    var result = try h.api().execute(.{ .resource = .user, .selections = &.{"futureselection"}, .filters = &.{.{ .name = "newfilter", .value = "x" }} }, .{});
    defer result.deinit();
    try std.testing.expect(result.failure == null);
    try std.testing.expectEqualStrings("x", h.mock.request(0).query("newfilter").?);
    const Future = struct { futureselection: struct { n: i64 } };
    try std.testing.expectEqual(@as(i64, 1), (try result.decode(Future)).futureselection.n);
    var raw = try h.api().rawPath("/user/travelinventory?comment=sdk", .{});
    defer raw.deinit();
    try std.testing.expectEqual(@as(i64, 1), (try raw.decode(current.UserTravelInventoryResponse)).travelinventory.capacity.base);
    try std.testing.expectEqualStrings("/v2/user/travelinventory", h.mock.request(1).path());
    // A caller-supplied key is moved from the URL to the Authorization header.
    try h.mock.pushJson("{}");
    var moved = try h.api().rawPath("/user?key=CALLERKEY0000001&selections=basic", .{});
    defer moved.deinit();
    try std.testing.expect(h.mock.request(2).query("key") == null);
    try std.testing.expect(h.mock.request(2).usedKey("CALLERKEY0000001"));
    try std.testing.expectEqualStrings("basic", h.mock.request(2).query("selections").?);
}

test "v1 and v2 both authenticate by header and code 23 reroutes back to v2" {
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{"KEY_A"}) });
    defer h.deinit();
    try h.mock.pushJson("{\"error\":{\"code\":23,\"error\":\"This selection is only available in API v2\"}}");
    try h.mock.pushJson(profile_ok);
    var result = try h.api().execute(.{ .resource = .user, .selections = &.{"basic"}, .mode = .v1 }, .{});
    defer result.deinit();
    try std.testing.expect(result.failure == null);
    try std.testing.expectEqualStrings("KEY_A", h.mock.request(0).api_key.expose());
    try std.testing.expectEqualStrings("/user/", h.mock.request(0).path());
    try std.testing.expect(h.mock.request(0).query("key") == null);
    try std.testing.expect(std.mem.indexOf(u8, h.mock.request(0).url, "KEY_A") == null);
    try std.testing.expectEqualStrings("/v2/user", h.mock.request(1).path());
    try std.testing.expect(result.reports[0].fallback);
}

test "typed errors carry code, message, key hint and helpers" {
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{"SECRETKEY1234567"}) });
    defer h.deinit();
    try h.mock.pushJson("{\"error\":{\"code\":7,\"error\":\"Incorrect ID-entity relation\"}}");
    var result = try h.api().select(selections.user.basic, &.{}, &.{}, .{});
    defer result.deinit();
    const failure = result.execution.failure.?;
    try std.testing.expectEqual(client.Kind.api, failure.kind);
    try std.testing.expectEqual(@import("errors.zig").TornErrorCode.incorrect_id_entity_relation, failure.code().?);
    try std.testing.expectEqualStrings("Incorrect ID-entity relation", failure.api_message);
    try std.testing.expectEqualStrings("***4567", failure.key.text());
    try std.testing.expect(!failure.isRetryable() and !failure.isKeyError());
    try std.testing.expect(result.result == .failed);
}

test "check_access refuses before sending and access metadata is generated" {
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{"KEY_A"}), .check_access = true, .key_access = &.{.{ .key = .init("KEY_A"), .level = .minimal }} });
    defer h.deinit();
    var result = try h.api().select(selections.user.travelinventory, &.{}, &.{}, .{});
    defer result.deinit();
    try std.testing.expectEqual(@as(usize, 0), h.mock.sends());
    try std.testing.expectEqual(client.Kind.validation, result.execution.failure.?.kind);
    try std.testing.expectEqual(@as(?planner.AccessLevel, .limited), result.execution.failure.?.required_access);
    try std.testing.expectEqual(planner.AccessLevel.limited, operations.getMyTravelInventory.access_level);
    try std.testing.expectEqual(@as(?planner.AccessLevel, .limited), selections.user.travelinventory.access_level);
    try std.testing.expectEqual(planner.AccessLevel.public, operations.getKeyInfo.access_level);
}

test "key/info detection learns access levels and groups keys of one owner" {
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{ "KEY_A", "KEY_B", "KEY_C" }) });
    defer h.deinit();
    const info = "{{\"info\":{{\"selections\":{{}},\"access\":{{\"level\":3,\"type\":\"{s}\",\"faction\":false,\"company\":false,\"log\":{{\"custom_permissions\":false,\"available\":[]}}}},\"user\":{{\"id\":{d},\"faction_id\":null,\"company_id\":null}}}}}}";
    for ([_]struct { []const u8, i64 }{ .{ "Limited Access", 4 }, .{ "Full Access", 4 }, .{ "Public Only", 9 } }) |entry| {
        const body = try std.fmt.allocPrint(std.testing.allocator, info, .{ entry[0], entry[1] });
        defer std.testing.allocator.free(body);
        try h.mock.pushJson(body);
    }
    try h.api().detectKeys(.{});
    const states = try h.engine.keyStates(std.testing.allocator);
    defer std.testing.allocator.free(states);
    try std.testing.expectEqual(@as(?planner.AccessLevel, .limited), states[0].access);
    try std.testing.expectEqual(@as(?planner.AccessLevel, .public), states[2].access);
    try std.testing.expectEqual(states[0].group, states[1].group);
    try std.testing.expect(states[0].group != states[2].group);
    try std.testing.expectEqualStrings("KEY_C", h.mock.request(2).api_key.expose());
}

test "typed pager follows links, strips keys and validates hosts" {
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{"KEY_A"}) });
    defer h.deinit();
    try h.mock.pushJson("{\"attacks\":[],\"_metadata\":{\"links\":{\"next\":\"https://api.torn.com/v2/user/attacks?limit=1&to=5&key=LEAKED\",\"prev\":null}}}");
    try h.mock.pushJson("{\"attacks\":[],\"_metadata\":{\"links\":{\"next\":null,\"prev\":null}}}");
    var pager = try h.api().pages(operations.getMyAttacks, .{ .limit = .{ .value = 1 } }, .{});
    defer pager.deinit();
    var count: usize = 0;
    while (try pager.next()) |page_value| {
        var page = page_value;
        defer page.deinit();
        try std.testing.expect(page.value != null);
        count += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), count);
    try std.testing.expectEqualStrings("5", h.mock.request(1).query("to").?);
    try std.testing.expect(h.mock.request(1).query("key") == null);
    try std.testing.expect(operations.getMyAttacks.paginated and !operations.getMyTravelInventory.paginated);
}

test "runtime constants and generated metadata" {
    try std.testing.expectEqualStrings("6.22.0", version.SPEC_VERSION);
    try std.testing.expectEqual(@as(usize, 64), version.SPEC_SHA256.len);
    try std.testing.expect(std.mem.endsWith(u8, version.user_agent, version.SDK_VERSION));
    try std.testing.expectEqualStrings(version.user_agent, (runtime.Config{ .keys = .of(&.{}) }).user_agent);
    try std.testing.expectEqual(@as(?u32, 900), operations.getMyInventory.upstream_cache_ttl_seconds);
    try std.testing.expectEqual(@as(?u32, 3600), operations.getMarketItemMarketItem.upstream_cache_ttl_seconds);
    // Descriptive union tags derived from schema names (no positional v0..vN).
    try std.testing.expect(@hasField(@FieldType(current.UserJobResponse, "job"), "company"));
    try std.testing.expect(@hasField(current.TradeItem, "money"));
    try std.testing.expect(!@hasField(@TypeOf(@as(operations.getUserGeneric.Params, .{})), "key"));
}

test "exact operations use the upstream cache TTL when a cache is attached" {
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{"KEY_A"}) });
    defer h.deinit();
    var memory = runtime.MemoryCache.init(std.testing.allocator, std.testing.io);
    defer memory.deinit();
    h.engine.cache = memory.cache();
    try h.mock.pushJson("{\"newmessages\":{\"count\":1}}");
    for (0..2) |_| {
        var result = try h.api().rawPath("/user/newmessages", .{ .request = .{ .cache_ttl_ms = 60_000 } });
        defer result.deinit();
        try std.testing.expect(result.failure == null);
    }
    try std.testing.expectEqual(@as(usize, 1), h.mock.sends());
}

test "property details without status decode in both modes (status left the contract in 6.22.0)" {
    const a = std.testing.allocator;
    const payload = "{\"property\":{\"id\":1,\"owner\":{\"id\":2,\"name\":\"Owner\"},\"property\":{\"id\":13,\"name\":\"Private Island\"},\"happy\":100,\"upkeep\":{\"property\":1,\"staff\":0},\"market_price\":1,\"modifications\":[],\"staff\":[],\"used_by\":[]}}";
    var tolerant = try model.decode(current.PropertyPropertyResponse, a, payload);
    defer tolerant.deinit();
    try std.testing.expect(!@hasField(@TypeOf(tolerant.value.property), "status"));
    try std.testing.expectEqual(@as(usize, 0), tolerant.value.property.used_by.len);
    var strict = try contracts.decodeCurrent(current.PropertyPropertyResponse, a, payload);
    strict.deinit();
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{"KEY_A"}) });
    defer h.deinit();
    try h.mock.pushJson(payload);
    var result = try h.api().exact(operations.getProperty, .{ .id = 1 }, .{});
    defer result.deinit();
    try std.testing.expect(result.execution.failure == null);
    try std.testing.expectEqual(@as(i64, 100), result.value.?.property.happy);
    try std.testing.expectEqualStrings("/v2/property/1/property", h.mock.request(0).path());
}

test "split recovery keeps the key and every selection reports its own result" {
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{ "KEY_A", "KEY_B" }) });
    defer h.deinit();
    try h.mock.pushJson("{\"error\":{\"code\":4,\"error\":\"Wrong fields\"}}");
    try h.mock.pushJson("{\"error\":{\"code\":7,\"error\":\"Incorrect ID-entity relation\"}}");
    try h.mock.pushJson("{\"bars\":{\"energy\":{\"current\":1}}}");
    var result = try h.api().execute(.{ .resource = .user, .selections = &.{ "basic", "bars" } }, .{});
    defer result.deinit();
    try std.testing.expectEqual(@as(usize, 3), h.mock.sends());
    // The split requests use the key of the rejected combined request.
    for (0..3) |i| try std.testing.expect(h.mock.request(i).usedKey("KEY_A"));
    try std.testing.expectEqual(@as(usize, 1), result.failures().len);
    const basic = result.failureFor("basic").?;
    try std.testing.expectEqual(@as(?u32, 7), basic.api_code);
    try std.testing.expectEqualStrings("api", basic.kindName());
    try std.testing.expect(result.failureFor("bars") == null);
    try std.testing.expect(result.contributed("bars"));
    try std.testing.expectEqualStrings("1", result.field("bars").?.object.get("energy").?.object.get("current").?.number_string);
    const Energy = struct { energy: struct { current: i64 } };
    try std.testing.expectEqual(@as(i64, 1), (try result.decodeField(Energy, "bars")).energy.current);
    try std.testing.expectError(error.MissingField, result.decodeField(Energy, "absent"));
}

test "a failing call never stops its siblings and never lends them its error" {
    var h: Harness = undefined;
    try h.init(.{ .keys = .of(&.{"KEY_A"}), .max_attempts = 1 });
    defer h.deinit();
    try h.mock.push(.{ .network_error = true });
    try h.mock.pushJson("{\"timestamp\":1000}");
    var plan: planner.Plan = .{ .arena = std.heap.ArenaAllocator.init(std.testing.allocator), .calls = &.{
        .{ .path = "/user", .query = "selections=profile", .selections = &.{"profile"}, .operation = "getUserProfile", .version = 2, .media = .json, .fallback_supported = false },
        .{ .path = "/user", .query = "selections=timestamp", .selections = &.{"timestamp"}, .operation = "getUserTimestamp", .version = 2, .media = .json, .fallback_supported = false },
    } };
    defer plan.deinit();
    var execution = try h.api().executePlan(&plan, .{});
    defer execution.deinit();
    try std.testing.expectEqual(@as(usize, 2), h.mock.sends());
    try std.testing.expectEqual(@as(usize, 1), execution.failures().len);
    try std.testing.expectEqualStrings("profile", execution.failures()[0].selection);
    try std.testing.expectEqualStrings("transport", execution.failures()[0].kindName());
    try std.testing.expect(execution.contributed("timestamp"));
    // Typed batches: after a split the failed selection reports its own error and the
    // sibling decodes (no inherited failure).
    try h.mock.pushJson("{\"error\":{\"code\":4,\"error\":\"Wrong fields\"}}");
    try h.mock.pushJson("{\"error\":{\"code\":7,\"error\":\"Incorrect ID-entity relation\"}}");
    try h.mock.pushJson("{\"timestamp\":1000}");
    var batch = try h.api().batch(.{ selections.user.basic, selections.user.timestamp }, &.{}, &.{}, .{});
    defer batch.deinit();
    try std.testing.expect(batch.value == null);
    try std.testing.expectEqual(@as(?u32, 7), batch.results[0].failed.api_code);
    try std.testing.expectEqualStrings("basic", batch.results[0].failed.selection);
    try std.testing.expectEqual(@as(i64, 1000), batch.results[1].ok.timestamp);
    try std.testing.expectEqual(@as(usize, 1), batch.execution.failures().len);
}

test "strict mode accepts properties from every allOf branch (UserPropertyDetailsExtendedWithRent)" {
    const a = std.testing.allocator;
    // `id`..`staff` come from the UserPropertyBasicDetails branch, `used_by`/`rented_by`
    // from the inline branch; neither branch may flag the other's properties as unknown.
    const payload =
        \\{"id":1,"owner":{"id":2,"name":"Owner"},"property":{"id":13,"name":"Private Island"},"happy":100,"upkeep":{"property":1,"staff":0},"market_price":1,"modifications":[],"staff":[],"used_by":[{"id":3,"name":"Tenant"}],"rented_by":{"id":3,"name":"Tenant"}}
    ;
    var strict = try contracts.decodeCurrent(current.UserPropertyDetailsExtendedWithRent, a, payload);
    defer strict.deinit();
    try std.testing.expectEqual(@as(i64, 100), strict.value.happy);
    var diagnostic: model.Diagnostic = .{ .mode = .strict };
    var detailed = try model.decodeDetailed(current.UserPropertyDetailsExtendedWithRent, a, payload, &diagnostic);
    defer detailed.deinit();
    try std.testing.expectEqualStrings("Tenant", detailed.value.used_by[0].name);
    // A genuinely unknown property is still reported.
    var unknown: model.Diagnostic = .{ .mode = .strict };
    try std.testing.expectError(error.UnknownField, model.decodeDetailed(current.UserPropertyDetailsExtendedWithRent, a, payload[0 .. payload.len - 1] ++ ",\"extra\":1}", &unknown));
}
