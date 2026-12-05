//! Opt-in, read-only live checks. Never writes or prints account response data.
//! Key: `TORN_API_KEY`. The smoke batch includes
//! `travelinventory`, so the key needs at least limited access.
//!
//! `zig build live-test` runs the one-send typed smoke batch, the typed 6.15.7
//! checks (user/gym, torn/calendar, racing/races?cat=available, torn/1,2/items) and the
//! typed 6.21.0 checks (headlines, points/item history, native v2 user bazaar, display,
//! criminal record and auction house, honors/medals categories, ongoing auction house,
//! key info flags; faction headlines/OC history skip on code 7 without a faction), then
//! the live sweep:
//! every typed operation whose path parameters can be filled with the key owner's own
//! ids (user, faction, company) and that has no other required parameter is called
//! and decoded in the default (tolerant) mode. Torn API errors (private data, access
//! level, not in a faction, ...) are reported as skips; any decode failure fails the
//! run and is printed with its JSON path. Calls are spaced >= 0.75 s apart and code 5
//! backs off 61 s. `zig build live-test -- --smoke` skips the sweep.
const std = @import("std");
const torn = @import("torn");
const Counter = struct {
    sends: usize = 0,
    fn observe(ctx: ?*anyopaque, _: usize, _: i64) void {
        const self: *@This() = @ptrCast(@alignCast(ctx.?));
        self.sends += 1;
    }
};
const Ids = struct { user: ?i64 = null, faction: ?i64 = null, company: ?i64 = null };

pub fn main(init: std.process.Init) !void {
    const key = init.environ_map.get("TORN_API_KEY") orelse return error.LiveCredentialRequired;
    if (std.mem.trim(u8, key, " \t\r\n").len == 0) return error.LiveCredentialRequired;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const smoke_only = args.len > 1 and std.mem.eql(u8, args[1], "--smoke");
    var engine = try torn.runtime.Client.init(init.gpa, init.io, .{ .keys = .of(&.{key}), .max_attempts = 1 }, .{});
    defer engine.deinit();
    var counter: Counter = .{};
    engine.observer = .{ .context = &counter, .on_send = Counter.observe };
    const client: torn.Client = .{ .engine = &engine };
    var result = try client.batch(.{ torn.selections.user.profile, torn.selections.user.job, torn.selections.user.travelinventory }, &.{}, &.{}, .{ .request = .{ .attempts = 1 }, .split_recovery = false, .legacy_fallback = false });
    defer result.deinit();
    if (result.execution.failure) |failure| {
        std.debug.print("live batch failed: {f}\n", .{failure});
        return error.LiveBatchFailed;
    }
    if (result.value == null) return error.LiveBatchFailed;
    if (counter.sends != 1 or result.execution.reports.len != 1) return error.LiveCallCountMismatch;
    if (result.value.?[0].profile.id <= 0) return error.InvalidLiveProfile;
    switch (result.value.?[1].job) {
        .job => |job| _ = job.name,
        .company => |company| _ = company.id,
        .null => {},
        // Open union: a live job that matches no spec branch is a decode gap to report.
        .unknown_variant => return error.InvalidLiveJob,
    }
    const travel = result.value.?[2].travelinventory;
    if (travel.capacity.base < 0 or travel.capacity.special < 0) return error.InvalidLiveTravelInventory;
    for (travel.inventory) |slot| if (slot.item) |item| {
        if (item.id <= 0) return error.InvalidLiveTravelInventory;
    };
    std.debug.print("Live typed profile/job/travelinventory batch passed: exactly one HTTP send; no response data retained.\n", .{});
    try contract6157(init.io, client);
    try contract621(init.io, client);
    if (!smoke_only) try sweep(init.io, client);
}

fn pause(io: std.Io, ms: i64) !void {
    try std.Io.sleep(io, .fromMilliseconds(ms), .awake);
}

/// One spaced typed exact call; a code 5 backs off 61 s and retries once.
fn exactLive(io: std.Io, client: torn.Client, comptime Op: type, params: Op.Params) !torn.client.ExactResult(Op) {
    var attempt: usize = 0;
    while (true) : (attempt += 1) {
        try pause(io, 750);
        var result = try client.exact(Op, params, .{});
        if (result.execution.failure) |failure| {
            if (failure.api_code == 5 and attempt == 0) {
                result.deinit();
                std.debug.print("  {s}: rate limited, backing off 61 s\n", .{Op.operation_id});
                try pause(io, 61_000);
                continue;
            }
            std.debug.print("live {s} failed: {f}\n", .{ Op.operation_id, failure });
            result.deinit();
            return error.LiveContractCheckFailed;
        }
        if (result.value == null) {
            result.deinit();
            return error.LiveContractCheckFailed;
        }
        return result;
    }
}

/// Shape checks for the 6.15.7 contract additions; only counts and booleans are inspected.
fn contract6157(io: std.Io, client: torn.Client) !void {
    var gym = try exactLive(io, client, torn.operations.getMyGym, .{});
    defer gym.deinit();
    if (gym.value.?.gym.unlocked_gyms.len == 0) return error.InvalidLiveUnlockedGyms;
    for (gym.value.?.gym.unlocked_gyms) |entry| if (entry.id <= 0) return error.InvalidLiveUnlockedGyms;
    var calendar = try exactLive(io, client, torn.operations.getTornCalendar, .{});
    defer calendar.deinit();
    const activities = calendar.value.?.calendar;
    if (activities.competitions.len + activities.events.len == 0) return error.InvalidLiveCalendar;
    for (activities.events) |event| if (event.earliest_start > event.latest_end) return error.InvalidLiveCalendar;
    var races = try exactLive(io, client, torn.operations.getRacingRaces, .{ .cat = .{ .value = .of(.available) } });
    defer races.deinit();
    for (races.value.?.races) |race| if (race.id <= 0) return error.InvalidLiveRaces;
    // `style: simple` path list: sent as /torn/1,2/items.
    var items = try exactLive(io, client, torn.operations.getTornItemsSpecific, .{ .ids = &.{ 1, 2 } });
    defer items.deinit();
    if (items.value.?.items.len != 2) return error.InvalidLiveItems;
    std.debug.print("Live 6.15.7 checks passed: user/gym unlocked_gyms, torn/calendar bounds, racing/races cat=available, torn/1,2/items.\n", .{});
}

/// Faction-only checks: code 7 (the key owner is not in a faction, or lacks faction API
/// access) is an expected skip, like the sweep's API-error skips.
fn exactFactionLive(io: std.Io, client: torn.Client, comptime Op: type, params: Op.Params) !?torn.client.ExactResult(Op) {
    try pause(io, 750);
    var result = try client.exact(Op, params, .{});
    if (result.execution.failure) |failure| {
        if (failure.api_code == 7) {
            result.deinit();
            std.debug.print("  skip {s}: code 7 (no faction access)\n", .{Op.operation_id});
            return null;
        }
        std.debug.print("live {s} failed: {f}\n", .{ Op.operation_id, failure });
        result.deinit();
        return error.LiveContractCheckFailed;
    }
    if (result.value == null) {
        result.deinit();
        return error.LiveContractCheckFailed;
    }
    return result;
}

/// Shape checks for the 6.21.0 contract additions; only counts, ids and flags are inspected.
fn contract621(io: std.Io, client: torn.Client) !void {
    var headlines = try exactLive(io, client, torn.operations.getTornHeadlines, .{});
    defer headlines.deinit();
    for (headlines.value.?.headlines) |headline| if (headline.end_at < headline.start_at) return error.InvalidLiveHeadlines;
    var points = try exactLive(io, client, torn.operations.getMarketPointsHistory, .{ .limit = .{ .value = 3 } });
    defer points.deinit();
    if (points.value.?.pointshistory.len == 0) return error.InvalidLiveHistory;
    var item = try exactLive(io, client, torn.operations.getMarketItemHistory, .{ .id = 206, .limit = .{ .value = 3 } });
    defer item.deinit();
    if (item.value.?.itemhistory.len == 0) return error.InvalidLiveHistory;
    var own_record = try exactLive(io, client, torn.operations.getMyCriminalRecord, .{});
    defer own_record.deinit();
    var record = try exactLive(io, client, torn.operations.getUserCriminalRecord, .{ .id = .{ .user = 1 } });
    defer record.deinit();
    switch (record.value.?.criminalrecord) {
        .v2 => |v| if (v.total < 0) return error.InvalidLiveCriminalRecord,
        .v1 => |v| if (v.total < 0) return error.InvalidLiveCriminalRecord,
        .unknown_variant => return error.InvalidLiveCriminalRecord,
    }
    var display = try exactLive(io, client, torn.operations.getMyDisplayCase, .{ .limit = .{ .value = 5 } });
    defer display.deinit();
    for (display.value.?.display.items) |entry| if (entry.id <= 0) return error.InvalidLiveDisplay;
    var bazaar = try exactLive(io, client, torn.operations.getMyBazaar, .{ .limit = .{ .value = 5 } });
    defer bazaar.deinit();
    for (bazaar.value.?.bazaar.items) |entry| if (entry.id <= 0) return error.InvalidLiveBazaar;
    var auctions = try exactLive(io, client, torn.operations.getMyAuctionHouseListings, .{ .limit = .{ .value = 3 } });
    defer auctions.deinit();
    for (auctions.value.?.auctionhouse) |listing| if (listing.id <= 0) return error.InvalidLiveAuctionHouse;
    // A category returns the detailed shape (`latest`: recently achieved, all unlocked).
    var honors = try exactLive(io, client, torn.operations.getMyHonors, .{ .cat = .{ .value = .of(.latest) } });
    defer honors.deinit();
    if (honors.value.? != .detailed) return error.InvalidLiveHonors;
    var medals = try exactLive(io, client, torn.operations.getMyMedals, .{ .cat = .{ .value = .of(.latest) } });
    defer medals.deinit();
    if (medals.value.? != .detailed) return error.InvalidLiveMedals;
    var ongoing = try exactLive(io, client, torn.operations.getMarketAuctionHouse, .{ .cat = .{ .value = .of(.ongoing) }, .limit = .{ .value = 2 } });
    defer ongoing.deinit();
    if (ongoing.value.?.auctionhouse_timestamp != .value or ongoing.value.?.auctionhouse_delay != .value) return error.InvalidLiveAuctionHouse;
    var info = try exactLive(io, client, torn.operations.getKeyInfo, .{});
    defer info.deinit();
    const access = info.value.?.info.access;
    if (access.level >= 3 and !access.sensitive_data) return error.InvalidLiveKeyInfo;
    if (try exactFactionLive(io, client, torn.operations.getMyFactionHeadlines, .{})) |faction_headlines| {
        var owned = faction_headlines;
        owned.deinit();
    }
    if (try exactFactionLive(io, client, torn.operations.getMyFactionOrganizedCrimeHistory, .{ .crimeId = 1 })) |history| {
        var owned = history;
        owned.deinit();
    }
    std.debug.print("Live 6.21.0 checks passed: headlines, points/item history, criminal record, display, bazaar, auction house, honors/medals categories, ongoing auction house, key info flags.\n", .{});
}

fn sweep(io: std.Io, client: torn.Client) !void {
    var ids: Ids = .{};
    try pause(io, 750);
    var info = try client.keyInfo(.{});
    defer info.deinit();
    const owner = (info.value orelse return error.KeyInfoFailed).info.user;
    ids.user = owner.id;
    ids.faction = owner.faction_id;
    ids.company = owner.company_id;
    var arena = std.heap.ArenaAllocator.init(client.engine.allocator);
    defer arena.deinit();
    var decoded: usize = 0;
    var skipped: usize = 0;
    var unreachable_count: usize = 0;
    var failures: usize = 0;
    inline for (torn.operations.all_operations) |Op| {
        _ = arena.reset(.retain_capacity);
        if (try livePath(arena.allocator(), Op, ids)) |path| {
            var attempt: usize = 0;
            while (true) : (attempt += 1) {
                try pause(io, 750);
                var execution = try client.rawPath(path, .{});
                defer execution.deinit();
                if (execution.failure) |failure| {
                    if (failure.api_code == 5 and attempt == 0) {
                        std.debug.print("  {s}: rate limited, backing off 61 s\n", .{Op.operation_id});
                        try pause(io, 61_000);
                        continue;
                    }
                    std.debug.print("  skip {s}: {s} code={any}\n", .{ Op.operation_id, failure.kindName(), failure.api_code });
                    skipped += 1;
                } else if (comptime Op.Response == []const u8) {
                    decoded += 1;
                } else {
                    _ = execution.decode(Op.Response) catch |err| {
                        const failure = execution.failure.?;
                        std.debug.print("  DECODE FAILED {s}: {s} at {s} (expected {s})\n", .{ Op.operation_id, @errorName(err), failure.diagnostic.jsonPath(), failure.diagnostic.expected orelse "?" });
                        failures += 1;
                        break;
                    };
                    decoded += 1;
                }
                break;
            }
        } else unreachable_count += 1;
    }
    std.debug.print("Live sweep: {d} decoded, {d} skipped (API errors), {d} not reachable with own ids, {d} decode failures.\n", .{ decoded, skipped, unreachable_count, failures });
    if (failures != 0) return error.LiveSweepDecodeFailures;
}

/// Fills `{id}`/`{userId}`/`{factionId}`/`{companyId}` with the key owner's ids; null
/// when another path or required query parameter is needed.
fn livePath(a: std.mem.Allocator, comptime Op: type, ids: Ids) !?[]const u8 {
    const params = try std.json.parseFromSliceLeaky(std.json.Value, a, Op.parameters_json, .{});
    for (params.array.items) |p| {
        if (p.object.get("required").?.bool and std.mem.eql(u8, p.object.get("in").?.string, "query")) return null;
    }
    var out: std.ArrayList(u8) = .empty;
    var rest: []const u8 = Op.path;
    const resource = Op.path[1 .. std.mem.indexOfScalarPos(u8, Op.path, 1, '/') orelse Op.path.len];
    while (std.mem.indexOfScalar(u8, rest, '{')) |open| {
        const close = std.mem.indexOfScalarPos(u8, rest, open, '}') orelse return null;
        const name = rest[open + 1 .. close];
        const value: ?i64 = if (std.mem.eql(u8, name, "userId")) ids.user else if (std.mem.eql(u8, name, "factionId")) ids.faction else if (std.mem.eql(u8, name, "companyId")) ids.company else if (std.mem.eql(u8, name, "id")) (if (std.mem.eql(u8, resource, "user")) ids.user else if (std.mem.eql(u8, resource, "faction")) ids.faction else if (std.mem.eql(u8, resource, "company")) ids.company else null) else null;
        try out.appendSlice(a, rest[0..open]);
        try out.print(a, "{d}", .{value orelse return null});
        rest = rest[close + 1 ..];
    }
    try out.appendSlice(a, rest);
    return out.items;
}
