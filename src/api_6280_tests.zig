//! Torn API 6.28.0: player lists, referrals, blood type, company income chart, item
//! bonuses, the faction news cursor and crime payout amounts. Offline and key-free.
const std = @import("std");
const model = @import("model.zig");
const contracts = @import("contracts.zig");
const current = @import("generated/current.zig");
const operations = @import("generated/operations.zig");
const selections = @import("generated/selections.zig");
const kit = @import("testing.zig");

const a = std.testing.allocator;

test "6.28.0: new selections decode strictly" {
    var blood = try contracts.decodeCurrent(current.UserBloodTypeResponse, a, "{\"bloodtype\":{\"type\":\"AB-\",\"bag\":{\"id\":739,\"name\":\"Blood Bag : AB-\"},\"compatible_bags\":[{\"id\":739,\"name\":\"Blood Bag : AB-\"}]}}");
    defer blood.deinit();
    var unknown = try contracts.decodeCurrent(current.UserBloodTypeResponse, a, "{\"bloodtype\":null}");
    defer unknown.deinit();
    var chart = try contracts.decodeCurrent(current.CompanyIncomeChartResponse, a, "{\"incomechart\":{\"chart\":[{\"timestamp\":1765756800,\"income\":500,\"stock\":[{\"id\":1,\"income\":500,\"amount\":5}]}],\"totals\":{\"income\":500,\"amount\":5,\"stock\":[{\"id\":1,\"income\":500,\"amount\":5}]}}}");
    defer chart.deinit();
    try std.testing.expectEqual(@as(i64, 500), chart.value.incomechart.totals.income);
    var bonuses = try contracts.decodeCurrent(current.TornItemBonusesResponse, a, "{\"itembonuses\":[{\"id\":1,\"name\":\"Achilles\",\"description\":\"Increased foot damage\",\"type\":\"Weapon\",\"items\":[1,2]}]}");
    defer bonuses.deinit();
    try std.testing.expectEqual(@as(usize, 2), bonuses.value.itembonuses[0].items.len);
    var referrals = try contracts.decodeCurrent(current.UserReferralsResponse, a, "{\"referrals\":[{\"id\":1,\"name\":\"A\",\"level\":5,\"status\":{\"description\":\"Okay\",\"details\":null,\"state\":\"Okay\",\"color\":\"green\",\"until\":null},\"signed_up\":1,\"last_action\":{\"status\":\"Offline\",\"timestamp\":1,\"relative\":\"1 hour ago\"}}],\"_metadata\":{\"links\":{\"next\":null,\"prev\":null},\"total\":1}}");
    defer referrals.deinit();
    try std.testing.expectEqualStrings("A", referrals.value.referrals[0].name);
}

test "6.28.0: access levels, typed helpers and parameters" {
    try std.testing.expect(operations.getMyBloodType.access_level == .minimal);
    try std.testing.expect(operations.getMyReferrals.access_level == .minimal and operations.getMyReferrals.paginated);
    try std.testing.expect(operations.getMyPlayerLists.access_level == .limited and operations.getMyPlayerLists.paginated);
    try std.testing.expect(operations.getMyCompanyIncomeChart.access_level == .limited);
    try std.testing.expect(operations.getTornItemBonuses.access_level == .public);
    try std.testing.expectEqualStrings("/torn/{ids}/itembonuses", operations.getTornItemBonusesSpecific.path);
    try std.testing.expect(selections.user.playerlists.Response == current.UserPlayerListsResponse);
    try std.testing.expect(selections.company.incomechart.Response == current.CompanyIncomeChartResponse);
    try std.testing.expect(operations.getMyFactionNews.Response == current.FactionNewsResponse);
    try std.testing.expect(@hasField(operations.getMyFactionNews.Params, "nanostamp"));
    try std.testing.expect(@hasField(operations.getSpecificTornStock.Params, "cat"));
}

test "6.28.0: player lists page through the next link" {
    const h = try kit.MockClient.create(a, std.testing.io, .{ .keys = .of(&.{"KEY_A0000000000A"}), .max_attempts = 1 });
    defer h.destroy();
    try h.mock.pushJson("{\"playerlists\":[{\"id\":1,\"name\":\"A\",\"level\":5,\"faction_id\":null,\"description\":null,\"status\":{\"description\":\"Okay\",\"details\":null,\"state\":\"Okay\",\"color\":\"green\",\"until\":null},\"last_action\":{\"status\":\"Offline\",\"timestamp\":1,\"relative\":\"1 hour ago\"}}],\"_metadata\":{\"links\":{\"next\":\"https://api.torn.com/v2/user/playerlists?cat=targets&limit=1&offset=1\",\"prev\":null}}}");
    try h.mock.pushJson("{\"playerlists\":[{\"id\":1,\"name\":\"A\",\"level\":5,\"faction_id\":null,\"description\":null,\"status\":{\"description\":\"Okay\",\"details\":null,\"state\":\"Okay\",\"color\":\"green\",\"until\":null},\"last_action\":{\"status\":\"Offline\",\"timestamp\":1,\"relative\":\"1 hour ago\"}}],\"_metadata\":{\"links\":{\"next\":null,\"prev\":null}}}");
    var pager = try h.api().paginate("/user/playerlists?cat=targets", .{});
    defer pager.deinit();
    var items = try pager.items();
    defer items.deinit();
    var count: usize = 0;
    while (try items.next()) |_| count += 1;
    try std.testing.expectEqual(@as(usize, 2), count);
    try std.testing.expectEqualStrings("1", h.mock.request(1).query("offset").?);
}

test "6.28.0: crime payout amount, and payloads stored before it existed" {
    inline for (.{ "{\"type\":\"balance\",\"percentage\":80,\"amount\":5000000000,\"paid_by\":1,\"paid_at\":2}", "{\"type\":\"balance\",\"percentage\":80,\"amount\":null,\"paid_by\":1,\"paid_at\":2}" }) |body| {
        var payout = try contracts.decodeCurrent(current.FactionCrimeRewardPayout, a, body);
        payout.deinit();
    }
    const stored = "{\"type\":\"balance\",\"percentage\":80,\"paid_by\":1,\"paid_at\":2}";
    var old = try model.decode(current.FactionCrimeRewardPayout, a, stored);
    defer old.deinit();
    try std.testing.expect(old.value.amount == .absent);
    try std.testing.expect(std.meta.isError(contracts.decodeCurrent(current.FactionCrimeRewardPayout, a, stored)));
}

test "6.28.0: key-log parameter values are strings or integers" {
    var log = try contracts.decodeCurrent(current.KeyLogResponse, a, "{\"log\":[{\"timestamp\":1,\"type\":\"user\",\"selections\":\"log\",\"id\":null,\"comment\":null,\"ip\":\"203.0.113.9\",\"parameters\":[{\"name\":\"limit\",\"value\":2},{\"name\":\"cat\",\"value\":\"main\"}],\"is_cached\":false}]}");
    defer log.deinit();
    const parameters = log.value.log[0].parameters.value;
    try std.testing.expectEqual(@as(i64, 2), parameters[0].value.integer);
    try std.testing.expectEqualStrings("main", parameters[1].value.string);
}
