//! Torn API 6.24.1: forum search, sortby, opt-in HTTP status codes, key-log fields,
//! reward uids and the January 1, 2027 shapes. Offline and key-free.
const std = @import("std");
const model = @import("model.zig");
const contracts = @import("contracts.zig");
const current = @import("generated/current.zig");
const operations = @import("generated/operations.zig");
const selections = @import("generated/selections.zig");
const kit = @import("testing.zig");

fn harness(status_codes: bool) !*kit.MockClient {
    return kit.MockClient.create(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"KEY_A0000000000A"}), .http_status_codes = status_codes, .max_attempts = 1 });
}

const forum_post = "{\"id\":1,\"thread_id\":7,\"author\":{\"id\":1,\"username\":\"Tester\",\"karma\":3},\"is_legacy\":false,\"is_topic\":false,\"is_edited\":false,\"is_pinned\":false,\"created_time\":1765000000,\"edited_by\":null,\"has_quote\":false,\"quoted_post_id\":null,\"content\":\"hi\",\"likes\":0,\"dislikes\":0,\"thread_title\":\"Thread\",\"forum_id\":2}";
const search_page_1 = "{\"search\":[" ++ forum_post ++ "],\"_metadata\":{\"links\":{\"next\":\"https://api.torn.com/v2/forum/search?name=%2Bxanax%20-sell%20%22buy%20now%22&filters=titles&stripTags=false&cursor=abc%3D%3D&limit=20\",\"prev\":null},\"total\":23}}";
const search_page_2 = "{\"search\":[" ++ forum_post ++ "],\"_metadata\":{\"links\":{\"next\":null,\"prev\":null},\"total\":23}}";

test "6.24.1: forum/search is a Public, standalone, paginated exact operation" {
    const op = operations.searchForumPosts;
    try std.testing.expectEqualStrings("/forum/search", op.path);
    try std.testing.expect(op.access_level == .public and op.paginated);
    try std.testing.expect(op.Response == current.ForumSearchResponse);
    try std.testing.expect(selections.forum.search.Response == current.ForumSearchResponse);
    var decoded = try contracts.decodeCurrent(current.ForumSearchResponse, std.testing.allocator, search_page_2);
    defer decoded.deinit();
    try std.testing.expectEqualStrings("Thread", decoded.value.search[0].thread_title);
    try std.testing.expectEqualStrings("Tester", decoded.value.search[0].author.username);
}

test "6.24.1: forum search pages follow cursor, filters and stripTags links" {
    const h = try harness(false);
    defer h.destroy();
    try h.mock.pushJson(search_page_1);
    try h.mock.pushJson(search_page_2);
    var pager = try h.api().paginate("/forum/search?name=%2Bxanax%20-sell%20%22buy%20now%22&filters=titles", .{});
    defer pager.deinit();
    var items = try pager.items();
    defer items.deinit();
    var count: usize = 0;
    while (try items.next()) |_| count += 1;
    try std.testing.expectEqual(@as(usize, 2), count);
    const second = h.mock.request(1);
    try std.testing.expectEqualStrings("abc==", second.query("cursor").?);
    try std.testing.expectEqualStrings("false", second.query("stripTags").?);
    try std.testing.expectEqualStrings("titles", second.query("filters").?);
    try std.testing.expectEqualStrings("+xanax -sell \"buy now\"", second.query("name").?);
    try std.testing.expect(second.query("key") == null);
}

test "6.24.1: sortby on every dedicated crime, attack and revive path" {
    inline for (.{ operations.getMyAttacks, operations.getMyAttacksSimplified, operations.getMyRevives, operations.getMyRevivesSimplified, operations.getMyFactionAttacks, operations.getMyFactionAttacksSimplified, operations.getMyFactionRevives, operations.getMyFactionRevivesSimplified, operations.getMyFactionOrganizedCrimes, operations.getFactionGeneric }) |op| {
        try std.testing.expect(@hasField(op.Params, "sortby"));
    }
    try std.testing.expectEqualStrings("/user/revivesFull", operations.getMyRevivesSimplified.path);
}

test "6.24.1: X-Http-Status-Codes is opt-in" {
    inline for (.{ false, true }) |enabled| {
        const h = try harness(enabled);
        defer h.destroy();
        try h.mock.pushJson("{\"profile\":{}}");
        var execution = try h.api().rawPath("/user/basic", .{});
        defer execution.deinit();
        try std.testing.expectEqual(enabled, h.mock.request(0).http_status_codes);
    }
}

fn failureFor(status: u16, body: []const u8) !struct { api_code: ?u32, http_status: ?u16, rate: bool, key: bool, retry: bool } {
    const h = try harness(true);
    defer h.destroy();
    for (0..4) |_| try h.mock.push(.{ .status = status, .body = body });
    var execution = try h.api().rawPath("/faction/crimes", .{});
    defer execution.deinit();
    const failure = execution.failure.?;
    return .{ .api_code = failure.api_code, .http_status = failure.http_status, .rate = failure.isRateLimit(), .key = failure.isKeyError(), .retry = failure.isRetryable() };
}

test "6.24.1: the error envelope decodes on 200 and non-2xx; bare statuses stay HTTP errors" {
    for ([_]u16{ 200, 403 }) |status| {
        const f = try failureFor(status, "{\"error\":{\"code\":7,\"error\":\"x\"}}");
        try std.testing.expectEqual(@as(?u32, 7), f.api_code);
        try std.testing.expectEqual(@as(?u16, status), f.http_status);
    }
    try std.testing.expect((try failureFor(403, "{\"error\":{\"code\":2,\"error\":\"x\"}}")).key);
    try std.testing.expect(!(try failureFor(400, "{\"error\":{\"code\":4,\"error\":\"x\"}}")).key);
    const limited = try failureFor(429, "{\"error\":{\"code\":5,\"error\":\"x\"}}");
    try std.testing.expect(limited.rate and limited.api_code.? == 5);
    const bare = try failureFor(429, "");
    try std.testing.expect(bare.rate and bare.api_code == null);
    const blocked = try failureFor(403, "{\"error\":{\"code\":8,\"error\":\"x\"}}");
    try std.testing.expect(blocked.api_code.? == 8 and !blocked.retry);
    const generic = try failureFor(403, "<html>Forbidden</html>");
    try std.testing.expect(generic.api_code == null and generic.http_status.? == 403);
    const backend = try failureFor(503, "{\"error\":{\"code\":17,\"error\":\"x\"}}");
    try std.testing.expect(backend.api_code.? == 17 and backend.retry);
    const gateway = try failureFor(502, "Bad gateway");
    try std.testing.expect(gateway.api_code == null and gateway.retry);
}

test "6.24.1: key-log rows, reward uids and January 1, 2027 shapes" {
    const modern = "{\"log\":[{\"timestamp\":1765400000,\"type\":\"user\",\"selections\":\"basic\",\"id\":null,\"comment\":null,\"ip\":\"203.0.113.9\",\"parameters\":[{\"name\":\"stripTags\",\"value\":\"false\"}],\"is_cached\":true}]}";
    const old = "{\"log\":[{\"timestamp\":1700000000,\"type\":\"user\",\"selections\":\"basic\",\"id\":3,\"ip\":\"203.0.113.9\"}]}";
    var strict = try contracts.decodeCurrent(current.KeyLogResponse, std.testing.allocator, modern);
    defer strict.deinit();
    try std.testing.expect(strict.value.log[0].is_cached.value);
    var tolerant = try model.decode(current.KeyLogResponse, std.testing.allocator, old);
    defer tolerant.deinit();
    try std.testing.expect(tolerant.value.log[0].is_cached == .absent);
    try std.testing.expect(std.meta.isError(contracts.decodeCurrent(current.KeyLogResponse, std.testing.allocator, old)));

    var uids = try contracts.decodeCurrent(current.FactionCrimeRewardItem, std.testing.allocator, "{\"id\":206,\"quantity\":2,\"uids\":[1,2]}");
    defer uids.deinit();
    try std.testing.expectEqual(@as(usize, 2), uids.value.uids.value.len);
    var no_uids = try model.decode(current.FactionCrimeRewardItem, std.testing.allocator, "{\"id\":206,\"quantity\":1}");
    defer no_uids.deinit();
    try std.testing.expect(no_uids.value.uids == .absent);

    const comm = "\"messages\":1,\"mails_faction\":1,\"mails_total\":1,\"chats\":1,\"articles\":1,\"article_views\":1,\"article_reads\":1,\"events\":1,\"total_events\":1,\"forum_posts\":1,\"forum_threads\":1,\"forum_likes\":1,\"forum_dislikes\":1,\"total_messages\":1,\"classified_ads_placed\":1,\"personals_placed\":1";
    inline for (.{ comm ++ ",\"mails_friends\":1,\"mails_coworkers\":1,\"mails_spouses\":1", comm }) |shape| {
        var stats = try model.decode(@FieldType(@FieldType(current.TornCityStatsResponse, "stats"), "communication"), std.testing.allocator, "{" ++ shape ++ "}");
        stats.deinit();
    }
}
