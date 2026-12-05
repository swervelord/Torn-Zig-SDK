//! Official 6.21.0 contract changes: torn/faction headlines, faction OC history, market
//! points/item history, native v2 user auctionhouse/bazaar/display/criminalrecord,
//! detailed honors and medals categories, ongoing auction house listings, ranked war
//! templates, key info access flags, revives at minimal access and the renamed
//! selection names. Offline and key-free; the fixtures under testdata/api-6.21.0 are
//! scrubbed live payloads (ids and names anonymised) or built from the official schemas
//! where the test key cannot reach the endpoint (faction-only, criminal record v1).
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

const torn_headlines = @embedFile("testdata/api-6.21.0/torn_headlines.json");
// Spec-built: the test key has no faction (code 7).
const faction_headlines = @embedFile("testdata/api-6.21.0/faction_headlines.json");
// Spec-built: one entry per action, plus an action Torn may add later (entry 9000).
const faction_ochistory = @embedFile("testdata/api-6.21.0/faction_ochistory.json");
const faction_rankedwars = @embedFile("testdata/api-6.21.0/faction_rankedwars.json");
const key_info = @embedFile("testdata/api-6.21.0/key_info.json");
const market_auctionhouse_ongoing = @embedFile("testdata/api-6.21.0/market_auctionhouse_ongoing.json");
const market_itemhistory = @embedFile("testdata/api-6.21.0/market_itemhistory.json");
const market_pointshistory = @embedFile("testdata/api-6.21.0/market_pointshistory.json");
const user_auctionhouse = @embedFile("testdata/api-6.21.0/user_auctionhouse.json");
const user_bazaar = @embedFile("testdata/api-6.21.0/user_bazaar.json");
const user_bazaar_empty = @embedFile("testdata/api-6.21.0/user_bazaar_empty.json");
// Spec-built: live keys only return the v2 record.
const user_criminalrecord_v1 = @embedFile("testdata/api-6.21.0/user_criminalrecord_v1.json");
const user_criminalrecord_v2 = @embedFile("testdata/api-6.21.0/user_criminalrecord_v2.json");
const user_display = @embedFile("testdata/api-6.21.0/user_display.json");
const user_honors_basic = @embedFile("testdata/api-6.21.0/user_honors_basic.json");
const user_honors_detailed = @embedFile("testdata/api-6.21.0/user_honors_detailed.json");
const user_medals_detailed = @embedFile("testdata/api-6.21.0/user_medals_detailed.json");

fn hasText(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

test "torn and faction headlines decode HTML text, urgent importance and null id/link" {
    var torn = try contracts.decodeCurrent(current.TornHeadlinesResponse, std.testing.allocator, torn_headlines);
    defer torn.deinit();
    const headlines = torn.value.headlines;
    try std.testing.expectEqual(@as(usize, 3), headlines.len);
    try std.testing.expectEqual(@as(?i64, 51), headlines[0].id);
    // `striptags` defaults to false here: the HTML markup is kept.
    try std.testing.expect(hasText(headlines[0].headline, "<b>Yazoo</b>"));
    try std.testing.expectEqualStrings("https://www.torn.com/page.php?sid=stocks", headlines[0].link.?);
    try std.testing.expectEqualStrings("stockMarketDailyDecrease", headlines[0].type);
    try std.testing.expect(headlines[0].importance.eql(.normal));
    try std.testing.expect(!headlines[0].has_countdown);
    const urgent = headlines[2];
    try std.testing.expectEqual(@as(?i64, null), urgent.id);
    try std.testing.expectEqual(@as(?[]const u8, null), urgent.link);
    try std.testing.expect(urgent.importance.eql(.urgent));
    try std.testing.expect(urgent.start_at < urgent.end_at);

    var faction = try contracts.decodeCurrent(current.FactionHeadlinesResponse, std.testing.allocator, faction_headlines);
    defer faction.deinit();
    try std.testing.expectEqual(@as(usize, 2), faction.value.headlines.len);
    // Both responses share the TornHeadline item schema.
    const item: current.TornHeadline = faction.value.headlines[1];
    try std.testing.expectEqual(@as(?i64, null), item.id);
    try std.testing.expect(item.importance.eql(.urgent));
    try std.testing.expect(item.has_countdown);
    // id and link are required-nullable: omitting them fails.
    try std.testing.expectError(error.MissingField, contracts.decodeCurrent(current.TornHeadline, std.testing.allocator,
        \\{"id":1,"headline":"H","type":"t","importance":"normal","start_at":1,"end_at":2,"has_countdown":false}
    ));
    // A later importance level decodes tolerantly and is rejected by strict contracts.
    var tolerant = try model.decode(current.TornHeadline, std.testing.allocator,
        \\{"id":null,"headline":"H","link":null,"type":"t","importance":"critical","start_at":1,"end_at":2,"has_countdown":false}
    );
    defer tolerant.deinit();
    try std.testing.expect(!tolerant.value.importance.isKnown());
    try std.testing.expectEqualStrings("critical", tolerant.value.importance.text());
}

test "faction OC history maps every details shape and tolerates an unknown action" {
    // Entry 9000 carries an action this contract does not know: tolerant decoding keeps it.
    var result = try model.decode(current.FactionOcHistoryResponse, std.testing.allocator, faction_ochistory);
    defer result.deinit();
    const history = result.value.ochistory;
    try std.testing.expectEqual(@as(current.FactionCrimeId, 123456), history.crime_id);
    const entries = history.history;
    try std.testing.expectEqual(@as(usize, 11), entries.len);

    const received = entries[0];
    try std.testing.expect(received.action.eql(.PayoutReceived));
    try std.testing.expect(received.performed_by == null);
    const share = received.details.payout_received_details;
    try std.testing.expect(share.type.eql(.money));
    try std.testing.expect(share.destination.?.eql(.wallet));
    try std.testing.expectEqual(@as(f64, 25.0), share.percentage);
    try std.testing.expectEqual(@as(?i64, 2500000), share.money);
    try std.testing.expectEqualStrings("Muscle", share.role.label);
    try std.testing.expectEqual(@as(?current.FactionCrimeId, 123456), share.crime_id);

    const payout = entries[1];
    try std.testing.expect(payout.action.eql(.Payout));
    try std.testing.expect(payout.user == null);
    const paid = payout.details.payout_details;
    try std.testing.expect(paid.type.eql(.item));
    try std.testing.expect(paid.destination == null);
    try std.testing.expectEqual(@as(?i64, null), paid.money);
    try std.testing.expectEqual(@as(current.ItemId, 206), paid.items[0].item_id);
    try std.testing.expectEqual(@as(i64, 2), paid.items[0].quantity);
    try std.testing.expectEqualSlices(current.UserId, &.{ 2001, 2002 }, paid.participants);

    try std.testing.expect(entries[2].action.eql(.Completed));
    try std.testing.expect(entries[2].details == .null);
    try std.testing.expect(entries[3].action.eql(.Injured));
    try std.testing.expectEqual(@as(i64, 250), entries[3].details.injury_details.life_lost);
    try std.testing.expect(entries[4].action.eql(.Jailed));
    try std.testing.expectEqual(@as(?[]const u8, null), entries[4].details.punishment_details.reason);
    try std.testing.expectEqual(@as(i64, 3600), entries[4].details.punishment_details.duration);
    try std.testing.expect(entries[5].action.eql(.ItemUsed));
    try std.testing.expectEqualStrings("Lockpick", entries[5].details.item.item_name);
    try std.testing.expect(entries[6].action.eql(.RoleChanged));
    try std.testing.expectEqualStrings("Picklock", entries[6].details.role_change_details.old_role.label);
    try std.testing.expectEqualStrings("Muscle", entries[6].details.role_change_details.new_role.label);
    try std.testing.expect(entries[7].action.eql(.Spawned));
    try std.testing.expectEqual(@as(i64, 4), entries[7].details.spawn_details.scope);
    // An unassigned role has a null position id.
    try std.testing.expect(entries[8].action.eql(.Kicked));
    try std.testing.expect(entries[8].details.role_details.role.id == null);
    try std.testing.expectEqualStrings("Unassigned", entries[8].details.role_details.role.label);
    try std.testing.expect(entries[9].action.eql(.Joined));
    try std.testing.expect(entries[9].details.role_details.role.id.?.eql(.P2));
    try std.testing.expect(share.role.id.?.eql(.P1));

    const future = entries[10];
    try std.testing.expectEqual(@as(i64, 9000), future.id);
    try std.testing.expect(!future.action.isKnown());
    try std.testing.expectEqualStrings("SomeFutureAction", future.action.text());
    try std.testing.expect(future.details == .null);
    // Strict contracts reject the unknown action instead of guessing.
    try std.testing.expectError(error.InvalidEnum, contracts.decodeCurrent(current.FactionOcHistoryResponse, std.testing.allocator, faction_ochistory));
    // Details are matched by shape, not by action: a known shape under an unknown or
    // mismatched action still decodes.
    var mismatched = try model.decode(current.FactionOcHistoryEntry, std.testing.allocator,
        \\{"id":1,"timestamp":1,"action":"Hospitalized","user":null,"performed_by":null,"text":"t","details":{"life_lost":10}}
    );
    defer mismatched.deinit();
    try std.testing.expectEqual(@as(i64, 10), mismatched.value.details.injury_details.life_lost);
    var unknown_known_shape = try model.decode(current.FactionOcHistoryEntry, std.testing.allocator,
        \\{"id":1,"timestamp":1,"action":"Promoted","user":null,"performed_by":null,"text":"t","details":{"role":{"id":null,"label":"Lead"},"extra":true}}
    );
    defer unknown_known_shape.deinit();
    try std.testing.expectEqualStrings("Lead", unknown_known_shape.value.details.role_details.role.label);
    try std.testing.expectEqual(@as(usize, 15), current.FactionOcHistoryActionEnum.known_values.len);
    try std.testing.expectEqual(@as(usize, 2), current.FactionOcHistoryPayoutTypeEnum.known_values.len);
    try std.testing.expectEqual(@as(usize, 2), current.FactionOcHistoryPayoutDestinationEnum.known_values.len);
}

test "points and item history entries keep null prices and circulation" {
    var points = try contracts.decodeCurrent(current.MarketPointsHistoryResponse, std.testing.allocator, market_pointshistory);
    defer points.deinit();
    const p = points.value.pointshistory;
    try std.testing.expectEqual(@as(usize, 4), p.len);
    try std.testing.expectEqual(@as(?i64, 33454), p[0].price);
    try std.testing.expectEqual(@as(?i64, 330090827), p[0].circulation);
    try std.testing.expectEqual(@as(?i64, null), p[3].price);
    try std.testing.expectEqual(@as(?i64, null), p[3].circulation);
    try std.testing.expect(points.value._metadata.links.next == null);
    try std.testing.expect(hasText(points.value._metadata.links.prev.?, "/v2/market/pointshistory?"));

    var items = try contracts.decodeCurrent(current.MarketItemHistoryResponse, std.testing.allocator, market_itemhistory);
    defer items.deinit();
    const i = items.value.itemhistory;
    try std.testing.expectEqual(@as(usize, 4), i.len);
    try std.testing.expectEqual(@as(i64, 1795564800), i[0].timestamp);
    try std.testing.expectEqual(@as(?i64, 832389), i[0].price);
    try std.testing.expectEqual(@as(?i64, null), i[3].price);
    try std.testing.expectEqual(@as(?i64, 9450000), i[3].circulation);
    // price and circulation are required-nullable.
    try std.testing.expectError(error.MissingField, contracts.decodeCurrent(current.MarketHistoryEntry, std.testing.allocator,
        \\{"timestamp":1,"circulation":2}
    ));
}

test "criminal record decodes the v2 and v1 shapes by version" {
    var v2 = try contracts.decodeCurrent(current.UserCriminalRecordResponse, std.testing.allocator, user_criminalrecord_v2);
    defer v2.deinit();
    const record2 = v2.value.criminalrecord.v2;
    try std.testing.expect(record2.version.eql(.v2));
    try std.testing.expectEqual(@as(i64, 2121), record2.counterfeiting);
    try std.testing.expectEqual(@as(i64, 3797), record2.total);
    var v1 = try contracts.decodeCurrent(current.UserCriminalRecordResponse, std.testing.allocator, user_criminalrecord_v1);
    defer v1.deinit();
    const record1 = v1.value.criminalrecord.v1;
    try std.testing.expect(record1.version.eql(.v1));
    try std.testing.expectEqual(@as(i64, 12), record1.sell_illegal_goods);
    try std.testing.expectEqual(@as(i64, 434), record1.total);
    // Neither branch accepts a record missing its required counters.
    try std.testing.expectError(error.InvalidUnion, contracts.decodeCurrent(current.UserCriminalRecordResponse, std.testing.allocator,
        \\{"criminalrecord":{"version":"v2","total":1}}
    ));
}

test "user bazaar decodes uid prices, null prices and item details; an empty bazaar too" {
    var result = try contracts.decodeCurrent(current.UserBazaarResponse, std.testing.allocator, user_bazaar);
    defer result.deinit();
    const bazaar = result.value.bazaar;
    try std.testing.expect(bazaar.exists and bazaar.is_open);
    try std.testing.expectEqual(@as(usize, 2), bazaar.items.len);
    const stack = bazaar.items[0];
    try std.testing.expectEqual(@as(current.ItemId, 206), stack.id);
    try std.testing.expectEqual(@as(usize, 0), stack.uids.len);
    try std.testing.expectEqual(@as(?i64, 830000), stack.price);
    try std.testing.expect(stack.item_details == null);
    const knives = bazaar.items[1];
    try std.testing.expectEqual(@as(?i64, null), knives.price);
    try std.testing.expectEqual(@as(usize, 2), knives.uids.len);
    try std.testing.expectEqual(@as(current.ItemUid, 10000000001), knives.uids[0].uid);
    try std.testing.expectEqual(@as(i64, 960000), knives.uids[1].price);
    const details = knives.item_details.?;
    try std.testing.expectEqual(@as(?f64, null), details.stats.?.armor);
    try std.testing.expectEqual(@as(f64, 51.7), details.stats.?.quality);
    try std.testing.expect(details.rarity == null);

    var empty = try contracts.decodeCurrent(current.UserBazaarResponse, std.testing.allocator, user_bazaar_empty);
    defer empty.deinit();
    try std.testing.expect(empty.value.bazaar.exists);
    try std.testing.expect(!empty.value.bazaar.is_open);
    try std.testing.expectEqual(@as(usize, 0), empty.value.bazaar.items.len);
}

test "user display decodes circulation, uids and armour-less weapon stats" {
    var result = try contracts.decodeCurrent(current.UserDisplayResponse, std.testing.allocator, user_display);
    defer result.deinit();
    const items = result.value.display.items;
    try std.testing.expectEqual(@as(usize, 3), items.len);
    try std.testing.expectEqualStrings("Black Easter Egg", items[0].name);
    try std.testing.expectEqual(@as(i64, 28795), items[0].circulation);
    try std.testing.expect(items[0].item_details == null);
    const knife = items[2];
    try std.testing.expectEqualSlices(current.ItemUid, &.{10000000000}, knife.uids);
    const details = knife.item_details.?;
    try std.testing.expectEqual(@as(?f64, null), details.stats.?.armor);
    try std.testing.expect(details.rarity.?.eql(.yellow));
    try std.testing.expectEqual(@as(usize, 1), details.bonuses.len);
    // The display uses offset paging.
    try std.testing.expect(hasText(result.value._metadata.links.next.?, "offset=3"));
}

test "user auction house listings decode weapon items through the shared item union" {
    var result = try contracts.decodeCurrent(current.UserAuctionHouseResponse, std.testing.allocator, user_auctionhouse);
    defer result.deinit();
    const listings = result.value.auctionhouse;
    try std.testing.expectEqual(@as(usize, 3), listings.len);
    const first = listings[0];
    try std.testing.expectEqual(@as(current.AuctionListingId, 594039), first.id);
    try std.testing.expectEqual(@as(i64, 6), first.bids);
    const weapon = first.item.torn_item_details;
    try std.testing.expectEqualStrings("Swiss Army Knife", weapon.name);
    try std.testing.expect(weapon.rarity.?.eql(.yellow));
    try std.testing.expect(weapon.stats.?.armor == null);
    // Same item alternatives as the market's AuctionHouseListing.
    inline for (.{ current.UserAuctionHouseListing, current.AuctionHouseListing }) |Listing| {
        const Item = @FieldType(Listing, "item");
        try std.testing.expect(@FieldType(Item, "auction_house_stackable_item") == current.AuctionHouseStackableItem);
        try std.testing.expect(@FieldType(Item, "torn_item_details") == current.TornItemDetails);
    }
    try std.testing.expectEqual(@as(usize, 3), current.UserAuctionHouseCategory.known_values.len);
}

test "market auction house ongoing listings carry the cache timestamp and delay" {
    var result = try contracts.decodeCurrent(current.AuctionHouseResponse, std.testing.allocator, market_auctionhouse_ongoing);
    defer result.deinit();
    try std.testing.expectEqual(@as(i64, 1795651880), result.value.auctionhouse_timestamp.value);
    try std.testing.expectEqual(@as(i64, 900), result.value.auctionhouse_delay.value);
    try std.testing.expectEqual(@as(usize, 2), result.value.auctionhouse.len);
    try std.testing.expectEqualStrings("P90", result.value.auctionhouse[1].item.torn_item_details.name);
    // Completed listings omit both fields.
    var complete = try contracts.decodeCurrent(current.AuctionHouseResponse, std.testing.allocator,
        \\{"auctionhouse":[],"_metadata":{"links":{"prev":null,"next":null}}}
    );
    defer complete.deinit();
    try std.testing.expect(complete.value.auctionhouse_timestamp == .absent);
    try std.testing.expect(complete.value.auctionhouse_delay == .absent);
    try std.testing.expectEqual(@as(usize, 2), current.MarketAuctionHouseCategory.known_values.len);
    // The listing endpoints document a 15 minute global cache.
    try std.testing.expectEqual(@as(?u32, 900), operations.getMarketAuctionHouse.upstream_cache_ttl_seconds);
    try std.testing.expectEqual(@as(?u32, 900), operations.getMarketAuctionHouseItem.upstream_cache_ttl_seconds);
}

test "honors and medals: basic shape by default, detailed shape for a category" {
    var basic = try contracts.decodeCurrent(current.UserHonorsResponse, std.testing.allocator, user_honors_basic);
    defer basic.deinit();
    try std.testing.expectEqual(@as(usize, 3), basic.value.honors.len);
    try std.testing.expectEqual(@as(i64, 1748501303), basic.value.honors[0].timestamp);

    var honors = try contracts.decodeCurrent(current.UserHonorsDetailedResponse, std.testing.allocator, user_honors_detailed);
    defer honors.deinit();
    const locked = honors.value.honors[0];
    try std.testing.expectEqualStrings("Cinephile", locked.name);
    try std.testing.expect(!locked.is_unlocked and locked.is_tracked);
    try std.testing.expectEqual(@as(?i64, null), locked.timestamp);
    try std.testing.expectEqual(@as(i64, 5), locked.progress.?.current);
    try std.testing.expectEqual(@as(i64, 8), locked.progress.?.target);
    const unlocked = honors.value.honors[2];
    try std.testing.expect(unlocked.is_unlocked);
    try std.testing.expectEqual(@as(?i64, 1764862259), unlocked.timestamp);
    try std.testing.expect(unlocked.progress == null);

    var medals = try contracts.decodeCurrent(current.UserMedalsDetailedResponse, std.testing.allocator, user_medals_detailed);
    defer medals.deinit();
    try std.testing.expectEqual(@as(usize, 4), medals.value.medals.len);
    try std.testing.expectEqual(@as(i64, 95), medals.value.medals[1].progress.?.target);
    try std.testing.expect(medals.value.medals[2].is_unlocked and medals.value.medals[2].progress == null);
    try std.testing.expect(!@hasField(current.UserMedalDetailed, "is_tracked"));

    // The exact operations answer either shape; the union picks the matching one.
    var exact_basic = try model.decode(operations.getMyHonors.Response, std.testing.allocator, user_honors_basic);
    defer exact_basic.deinit();
    try std.testing.expect(exact_basic.value == .response);
    var exact_detailed = try model.decode(operations.getMyHonors.Response, std.testing.allocator, user_honors_detailed);
    defer exact_detailed.deinit();
    try std.testing.expectEqual(@as(usize, 4), exact_detailed.value.detailed.honors.len);
    var exact_medals = try model.decode(operations.getMyMedals.Response, std.testing.allocator, user_medals_detailed);
    defer exact_medals.deinit();
    try std.testing.expect(exact_medals.value == .detailed);
    // The selection tokens keep the default (no `cat`) basic response; another user's
    // medals have no category parameter.
    try std.testing.expect(selections.user.honors.Response == current.UserHonorsResponse);
    try std.testing.expect(selections.user.medals.Response == current.UserMedalsResponse);
    try std.testing.expect(operations.getUserMedals.Response == current.UserMedalsResponse);
    try std.testing.expect(!@hasField(operations.getUserMedals.Params, "cat"));
    try std.testing.expectEqual(@as(usize, 20), current.UserHonorsCategory.known_values.len);
    try std.testing.expectEqual(@as(usize, 9), current.UserMedalsCategory.known_values.len);
}

test "ranked wars carry a template with a named or null mode" {
    var result = try contracts.decodeCurrent(current.FactionRankedWarResponse, std.testing.allocator, faction_rankedwars);
    defer result.deinit();
    const wars = result.value.rankedwars;
    try std.testing.expectEqual(@as(usize, 2), wars.len);
    const named = wars[0].template;
    try std.testing.expect(named.mode.?.named.eql(.@"Tug of War"));
    try std.testing.expectEqual(@as(usize, 1), named.rules.len);
    try std.testing.expect(named.rules[0].named.eql(.@"Day War"));
    try std.testing.expect(wars[1].template.mode == null);
    try std.testing.expectEqual(@as(usize, 0), wars[1].template.rules.len);
    // Mode and rules are open strings: unlisted values decode as plain text, strictly too.
    var open = try contracts.decodeCurrent(current.FactionRankedWarTemplate, std.testing.allocator,
        \\{"mode":"King of the Hill","rules":["Frying Pans","No Armor"]}
    );
    defer open.deinit();
    try std.testing.expectEqualStrings("King of the Hill", open.value.mode.?.string);
    try std.testing.expect(open.value.rules[0].named.eql(.@"Frying Pans"));
    try std.testing.expectEqualStrings("No Armor", open.value.rules[1].string);
    // `template` is a new required field on all three ranked war shapes.
    try std.testing.expectError(error.MissingField, contracts.decodeCurrent(current.FactionRankedWarDetails, std.testing.allocator,
        \\{"id":1,"start":1,"end":2,"target":3,"winner":null,"factions":[]}
    ));
    inline for (.{ current.FactionRankedWar, current.FactionRankedWarDetails, @FieldType(current.FactionRankedWarReportResponse, "rankedwarreport") }) |T| {
        try std.testing.expect(@FieldType(T, "template") == current.FactionRankedWarTemplate);
    }
}

test "key info exposes sensitive_data and legacy_permissions" {
    var result = try contracts.decodeCurrent(current.KeyInfoResponse, std.testing.allocator, key_info);
    defer result.deinit();
    const access = result.value.info.access;
    try std.testing.expect(access.sensitive_data);
    try std.testing.expect(!access.legacy_permissions);
    try std.testing.expect(!access.faction);
    try std.testing.expectEqual(@as(?current.FactionId, null), result.value.info.user.faction_id);
    try std.testing.expectError(error.MissingField, model.decode(@FieldType(@FieldType(current.KeyInfoResponse, "info"), "access"), std.testing.allocator,
        \\{"level":4,"type":"Full Access","faction":false,"company":true,"log":{"custom_permissions":false,"available":[]}}
    ));
}

test "selection enums gain the new names and drop the retired spellings" {
    const User = @FieldType(current.UserSelectionName, "named").Known;
    inline for (.{ "auctionhouse", "bazaar", "criminalrecord", "display", "itemmods", "organizedcrimes", "virus" }) |name| try std.testing.expect(@hasField(User, name));
    inline for (.{ "factionbalance", "itemmod", "snapshot" }) |name| try std.testing.expect(!@hasField(User, name));
    const Faction = @FieldType(current.FactionSelectionName, "named").Known;
    inline for (.{ "dirtybombs", "headlines", "inventory", "ochistory", "warfare" }) |name| try std.testing.expect(@hasField(Faction, name));
    inline for (.{ "dirtbombs", "search" }) |name| try std.testing.expect(!@hasField(Faction, name));
    try std.testing.expect(!@hasField(@FieldType(current.CompanySelectionName, "named").Known, "snapshot"));
    try std.testing.expect(@hasField(@FieldType(current.TornSelectionName, "named").Known, "headlines"));
    const Market = @FieldType(current.MarketSelectionName, "named").Known;
    try std.testing.expect(@hasField(Market, "itemhistory") and @hasField(Market, "pointshistory"));
    // The selection enums stay open: a retired name still decodes as a plain string.
    var retired = try contracts.decodeCurrent(current.UserSelectionName, std.testing.allocator, "\"factionbalance\"");
    defer retired.deinit();
    try std.testing.expectEqualStrings("factionbalance", retired.value.string);
    // The old token names of renamed selections are the new tokens.
    try std.testing.expect(selections.user.itemmod == selections.user.itemmods);
    try std.testing.expectEqualStrings("itemmods", selections.user.itemmod.name);
    try std.testing.expect(selections.faction.dirtbombs == selections.faction.dirtybombs);
    try std.testing.expectEqualStrings("dirtybombs", selections.faction.dirtbombs.name);
    // The removed factionbalance selection has no token and no schemas.
    try std.testing.expect(!@hasDecl(selections.user, "factionbalance"));
    try std.testing.expect(!@hasDecl(current, "UserFactionBalance") and !@hasDecl(current, "UserFactionBalanceResponse"));
}

test "new tokens and operations expose responses, paths and access levels" {
    const Case = struct { token: type, response: type, op: type, path: []const u8, level: ?@import("generated/shared.zig").AccessLevel };
    inline for (.{
        Case{ .token = selections.torn.headlines, .response = current.TornHeadlinesResponse, .op = operations.getTornHeadlines, .path = "/torn/headlines", .level = .public },
        Case{ .token = selections.faction.headlines, .response = current.FactionHeadlinesResponse, .op = operations.getMyFactionHeadlines, .path = "/faction/headlines", .level = .minimal },
        Case{ .token = selections.faction.ochistory, .response = current.FactionOcHistoryResponse, .op = operations.getMyFactionOrganizedCrimeHistory, .path = "/faction/{crimeId}/ochistory", .level = .limited },
        Case{ .token = selections.market.pointshistory, .response = current.MarketPointsHistoryResponse, .op = operations.getMarketPointsHistory, .path = "/market/pointshistory", .level = .public },
        Case{ .token = selections.market.itemhistory, .response = current.MarketItemHistoryResponse, .op = operations.getMarketItemHistory, .path = "/market/{id}/itemhistory", .level = .public },
        Case{ .token = selections.user.auctionhouse, .response = current.UserAuctionHouseResponse, .op = operations.getMyAuctionHouseListings, .path = "/user/auctionhouse", .level = .limited },
        Case{ .token = selections.user.bazaar, .response = current.UserBazaarResponse, .op = operations.getMyBazaar, .path = "/user/bazaar", .level = .limited },
        Case{ .token = selections.user.display, .response = current.UserDisplayResponse, .op = operations.getUserDisplayCase, .path = "/user/{id}/display", .level = .public },
        Case{ .token = selections.user.criminalrecord, .response = current.UserCriminalRecordResponse, .op = operations.getUserCriminalRecord, .path = "/user/{id}/criminalrecord", .level = .public },
    }) |c| {
        try std.testing.expect(c.token.Response == c.response);
        try std.testing.expect(c.op.Response == c.response);
        try std.testing.expectEqualStrings(c.path, c.op.path);
        try std.testing.expectEqual(c.level, c.token.access_level);
        try std.testing.expectEqual(c.level.?, c.op.access_level);
    }
    try std.testing.expect(operations.getMarketItemHistory.paginated and operations.getMarketPointsHistory.paginated);
    try std.testing.expect(operations.getMyBazaar.paginated and operations.getMyDisplayCase.paginated and operations.getMyAuctionHouseListings.paginated);
    try std.testing.expect(!operations.getTornHeadlines.paginated and !operations.getMyCriminalRecord.paginated);
    // The new history endpoints use ApiLimit1000Default100.
    try std.testing.expect(hasText(operations.getMarketItemHistory.contract_json, "#/components/parameters/ApiLimit1000Default100"));
    try std.testing.expect(hasText(operations.getMarketPointsHistory.parameters_json, "\"default\":100,\"maximum\":1000"));
    // Headlines keep HTML by default (ApiStripTagsFalse); OC history strips it (ApiStripTagsTrue).
    try std.testing.expect(hasText(operations.getTornHeadlines.contract_json, "#/components/parameters/ApiStripTagsFalse"));
    try std.testing.expect(hasText(operations.getMyFactionOrganizedCrimeHistory.contract_json, "#/components/parameters/ApiStripTagsTrue"));
    // Revives moved from limited to minimal access.
    inline for (.{ operations.getMyRevives, operations.getMyRevivesSimplified, operations.getMyFactionRevives, operations.getMyFactionRevivesSimplified }) |Op| {
        try std.testing.expectEqual(@import("generated/shared.zig").AccessLevel.minimal, Op.access_level);
        try std.testing.expect(hasText(Op.contract_json, "Requires minimal access key"));
    }
    try std.testing.expectEqual(@as(?@import("generated/shared.zig").AccessLevel, .minimal), selections.user.revives.access_level);
    try std.testing.expectEqual(@as(?@import("generated/shared.zig").AccessLevel, .minimal), selections.faction.revivesfull.access_level);
    // Native v2 now: no v1 fallback detour, and v1 catalog membership is kept for mode=v1.
    inline for (.{ "bazaar", "criminalrecord", "display" }) |name| {
        const cap = planner.capability(.user, name).?;
        try std.testing.expect(!cap.legacy and cap.generic and cap.v2_enum);
        try std.testing.expect(planner.v1Contains(.user, name));
    }
    try std.testing.expect(!planner.v1Contains(.torn, "headlines"));
}

test "planner routes the new selections: generic batches, id domains and direct paths" {
    const cases = [_]struct { resource: planner.Resource, selections: []const []const u8, target: []const planner.Argument = &.{}, filters: []const planner.Argument = &.{}, force_direct: bool = false, path: []const u8, query: []const u8 }{
        .{ .resource = .market, .selections = &.{"itemhistory"}, .target = &.{.{ .name = "id", .value = "206" }}, .filters = &.{ .{ .name = "limit", .value = "3" }, .{ .name = "sort", .value = "DESC" } }, .force_direct = true, .path = "/market/206/itemhistory", .query = "limit=3&sort=DESC" },
        .{ .resource = .market, .selections = &.{ "itemhistory", "itemmarket" }, .target = &.{.{ .name = "itemId", .value = "206" }}, .path = "/market", .query = "selections=itemhistory%2Citemmarket&id=206" },
        .{ .resource = .market, .selections = &.{ "pointshistory", "pointsmarket" }, .path = "/market", .query = "selections=pointshistory%2Cpointsmarket" },
        .{ .resource = .user, .selections = &.{"display"}, .filters = &.{ .{ .name = "cat", .value = "Melee" }, .{ .name = "offset", .value = "3" } }, .force_direct = true, .path = "/user/display", .query = "cat=Melee&offset=3" },
        .{ .resource = .user, .selections = &.{ "bazaar", "display", "criminalrecord", "auctionhouse" }, .path = "/user", .query = "selections=bazaar%2Cdisplay%2Ccriminalrecord%2Cauctionhouse" },
        .{ .resource = .user, .selections = &.{"criminalrecord"}, .target = &.{.{ .name = "id", .value = "1" }}, .path = "/user", .query = "selections=criminalrecord&id=1" },
        .{ .resource = .user, .selections = &.{"criminalrecord"}, .target = &.{.{ .name = "id", .value = "1" }}, .force_direct = true, .path = "/user/1/criminalrecord", .query = "" },
        .{ .resource = .user, .selections = &.{"honors"}, .filters = &.{.{ .name = "cat", .value = "crimes" }}, .force_direct = true, .path = "/user/honors", .query = "cat=crimes" },
        .{ .resource = .faction, .selections = &.{ "ochistory", "crime" }, .target = &.{.{ .name = "crimeId", .value = "123" }}, .path = "/faction", .query = "selections=ochistory%2Ccrime&id=123" },
        .{ .resource = .faction, .selections = &.{"ochistory"}, .target = &.{.{ .name = "crimeId", .value = "123" }}, .force_direct = true, .path = "/faction/123/ochistory", .query = "" },
        .{ .resource = .faction, .selections = &.{ "headlines", "dirtybombs", "basic" }, .path = "/faction", .query = "selections=headlines%2Cdirtybombs%2Cbasic" },
        .{ .resource = .market, .selections = &.{"auctionhouse"}, .filters = &.{.{ .name = "cat", .value = "ongoing" }}, .force_direct = true, .path = "/market/auctionhouse", .query = "cat=ongoing" },
        .{ .resource = .torn, .selections = &.{ "headlines", "timestamp" }, .path = "/torn", .query = "selections=headlines%2Ctimestamp" },
    };
    for (cases) |case| {
        var plan = try planner.build(std.testing.allocator, .{ .resource = case.resource, .selections = case.selections, .target = case.target, .filters = case.filters, .force_direct = case.force_direct });
        defer plan.deinit();
        try std.testing.expectEqual(@as(usize, 1), plan.calls.len);
        try std.testing.expectEqualStrings(case.path, plan.calls[0].path);
        try std.testing.expectEqualStrings(case.query, plan.calls[0].query);
        try std.testing.expectEqual(@as(u8, 2), plan.calls[0].version);
    }
    // Item history ids are item ids: they do not combine with auction listing ids.
    try std.testing.expectError(error.ConflictingTargetDomains, planner.build(std.testing.allocator, .{ .resource = .market, .selections = &.{ "itemhistory", "auctionhouselisting" }, .target = &.{.{ .name = "id", .value = "1" }} }));
    // Category filters are checked against the official choices.
    try std.testing.expectError(error.InvalidParameterValue, planner.build(std.testing.allocator, .{ .resource = .market, .selections = &.{"auctionhouse"}, .filters = &.{.{ .name = "cat", .value = "pending" }} }));
    try std.testing.expectError(error.InvalidParameterValue, planner.build(std.testing.allocator, .{ .resource = .user, .selections = &.{"honors"}, .filters = &.{.{ .name = "cat", .value = "none" }} }));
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

test "exact operations send the documented paths and queries" {
    {
        var wire: Wire = .{ .url = "https://example.invalid/v2/market/206/itemhistory?limit=3&sort=DESC", .body = market_itemhistory };
        var engine = try wire.engine();
        defer engine.deinit();
        const c: client.Client = .{ .engine = &engine };
        var result = try c.exact(operations.getMarketItemHistory, .{ .id = 206, .limit = .{ .value = 3 }, .sort = .{ .value = .of(.DESC) } }, .{});
        defer result.deinit();
        try std.testing.expect(result.execution.failure == null);
        try std.testing.expectEqual(@as(?i64, null), result.value.?.itemhistory[3].price);
    }
    {
        var wire: Wire = .{ .url = "https://example.invalid/v2/user/display?cat=Melee&offset=3", .body = user_display };
        var engine = try wire.engine();
        defer engine.deinit();
        const c: client.Client = .{ .engine = &engine };
        var result = try c.exact(operations.getMyDisplayCase, .{ .cat = .{ .value = .of(.Melee) }, .offset = .{ .value = 3 } }, .{});
        defer result.deinit();
        try std.testing.expect(result.execution.failure == null);
        try std.testing.expectEqual(@as(usize, 3), result.value.?.display.items.len);
    }
    {
        var wire: Wire = .{ .url = "https://example.invalid/v2/faction/123/ochistory", .body = faction_ochistory };
        var engine = try wire.engine();
        defer engine.deinit();
        const c: client.Client = .{ .engine = &engine };
        var result = try c.exact(operations.getMyFactionOrganizedCrimeHistory, .{ .crimeId = 123 }, .{});
        defer result.deinit();
        // Tolerant by default: the unknown future action does not fail the call.
        try std.testing.expect(result.execution.failure == null);
        try std.testing.expectEqual(@as(usize, 11), result.value.?.ochistory.history.len);
    }
    {
        var wire: Wire = .{ .url = "https://example.invalid/v2/user/honors?cat=crimes", .body = user_honors_detailed };
        var engine = try wire.engine();
        defer engine.deinit();
        const c: client.Client = .{ .engine = &engine };
        var result = try c.exact(operations.getMyHonors, .{ .cat = .{ .value = .of(.crimes) } }, .{});
        defer result.deinit();
        try std.testing.expect(result.execution.failure == null);
        try std.testing.expectEqualStrings("Cinephile", result.value.?.detailed.honors[0].name);
    }
    {
        var wire: Wire = .{ .url = "https://example.invalid/v2/market/auctionhouse?cat=ongoing", .body = market_auctionhouse_ongoing };
        var engine = try wire.engine();
        defer engine.deinit();
        const c: client.Client = .{ .engine = &engine };
        var result = try c.exact(operations.getMarketAuctionHouse, .{ .cat = .{ .value = .of(.ongoing) } }, .{});
        defer result.deinit();
        try std.testing.expect(result.execution.failure == null);
        try std.testing.expectEqual(@as(i64, 900), result.value.?.auctionhouse_delay.value);
    }
    {
        var wire: Wire = .{ .url = "https://example.invalid/v2/user/1/criminalrecord", .body = user_criminalrecord_v2 };
        var engine = try wire.engine();
        defer engine.deinit();
        const c: client.Client = .{ .engine = &engine };
        var result = try c.exact(operations.getUserCriminalRecord, .{ .id = .{ .user = 1 } }, .{});
        defer result.deinit();
        try std.testing.expect(result.execution.failure == null);
        try std.testing.expectEqual(@as(i64, 3797), result.value.?.criminalrecord.v2.total);
    }
}

test "typed batch decodes native v2 bazaar, display and criminal record from one send" {
    var wire: Wire = .{
        .url = "https://example.invalid/v2/user?selections=bazaar%2Cdisplay%2Ccriminalrecord",
        .body =
        \\{"bazaar":{"exists":true,"is_open":false,"items":[]},"display":{"items":[]},"criminalrecord":{"version":"v2","vandalism":1,"theft":2,"counterfeiting":3,"fraud":4,"illicit_services":5,"cybercrime":6,"extortion":7,"illegal_production":8,"total":36},"_metadata":{"links":{"prev":null,"next":null}}}
        ,
    };
    var engine = try wire.engine();
    defer engine.deinit();
    const c: client.Client = .{ .engine = &engine };
    var result = try c.batch(.{ selections.user.bazaar, selections.user.display, selections.user.criminalrecord }, &.{}, &.{}, .{});
    defer result.deinit();
    try std.testing.expect(result.execution.failure == null);
    try std.testing.expectEqual(@as(usize, 1), wire.count);
    try std.testing.expectEqual(@as(u8, 2), result.execution.reports[0].api_version);
    try std.testing.expect(!result.execution.reports[0].fallback);
    const data = result.value.?;
    try std.testing.expect(!data[0].bazaar.is_open);
    try std.testing.expectEqual(@as(usize, 0), data[1].display.items.len);
    try std.testing.expectEqual(@as(i64, 36), data[2].criminalrecord.v2.total);
}

test "typed batch combines torn headlines and the old itemmod token sends itemmods" {
    {
        var wire: Wire = .{ .url = "https://example.invalid/v2/torn?selections=headlines%2Ctimestamp", .body =
            \\{"headlines":[{"id":null,"headline":"H","link":null,"type":"t","importance":"urgent","start_at":1,"end_at":2,"has_countdown":true}],"timestamp":5}
        };
        var engine = try wire.engine();
        defer engine.deinit();
        const c: client.Client = .{ .engine = &engine };
        var result = try c.batch(.{ selections.torn.headlines, selections.torn.timestamp }, &.{}, &.{}, .{});
        defer result.deinit();
        try std.testing.expect(result.execution.failure == null);
        try std.testing.expect(result.value.?[0].headlines[0].importance.eql(.urgent));
        try std.testing.expectEqual(@as(i64, 5), result.value.?[1].timestamp);
    }
    {
        var wire: Wire = .{ .url = "https://example.invalid/v2/user?selections=itemmods", .body =
            \\{"itemmods":[]}
        };
        var engine = try wire.engine();
        defer engine.deinit();
        const c: client.Client = .{ .engine = &engine };
        var result = try c.select(selections.user.itemmod, &.{}, &.{}, .{});
        defer result.deinit();
        try std.testing.expect(result.execution.failure == null);
        try std.testing.expectEqual(@as(usize, 1), wire.count);
    }
}

test "pagers follow item history and offset-based display links without leaking keys" {
    var h: struct { mock: kit.MockTransport, engine: runtime.Client } = undefined;
    h.mock = kit.MockTransport.init(std.testing.allocator);
    defer h.mock.deinit();
    h.engine = try runtime.Client.init(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"KEY_A"}), .jitter = .none }, h.mock.transport());
    defer h.engine.deinit();
    const api: client.Client = .{ .engine = &h.engine };

    // Item history pages backwards through `prev` (`to` cursor).
    const leaked = try std.mem.replaceOwned(u8, std.testing.allocator, market_itemhistory, "&sort=desc", "&key=LEAKED&sort=desc");
    defer std.testing.allocator.free(leaked);
    try h.mock.pushJson(leaked);
    try h.mock.pushJson(
        \\{"itemhistory":[],"_metadata":{"links":{"prev":null,"next":null}}}
    );
    {
        var pager = try api.pages(operations.getMarketItemHistory, .{ .id = 206, .limit = .{ .value = 3 } }, .{ .direction = .prev });
        defer pager.deinit();
        var count: usize = 0;
        while (try pager.next()) |page_value| {
            var page = page_value;
            defer page.deinit();
            try std.testing.expect(page.value != null);
            count += 1;
        }
        try std.testing.expectEqual(@as(usize, 2), count);
    }
    const first = h.mock.request(0);
    try std.testing.expect(std.mem.startsWith(u8, first.url, "https://api.torn.com/v2/market/206/itemhistory?"));
    const second = h.mock.request(1);
    try std.testing.expectEqualStrings("1795391999", second.query("to").?);
    try std.testing.expectEqualStrings("desc", second.query("sort").?);
    try std.testing.expect(second.query("key") == null);
    try std.testing.expect(std.mem.indexOf(u8, second.url, "LEAKED") == null);
    try std.testing.expectEqualStrings("KEY_A", second.api_key.expose());

    // The display case pages forwards through `next` with an offset.
    try h.mock.pushJson(user_display);
    try h.mock.pushJson(
        \\{"display":{"items":[]},"_metadata":{"links":{"prev":null,"next":null}}}
    );
    {
        var pager = try api.pages(operations.getMyDisplayCase, .{ .limit = .{ .value = 3 }, .cat = .{ .value = .of(.All) } }, .{});
        defer pager.deinit();
        var count: usize = 0;
        while (try pager.next()) |page_value| {
            var page = page_value;
            defer page.deinit();
            try std.testing.expect(page.value != null);
            count += 1;
        }
        try std.testing.expectEqual(@as(usize, 2), count);
    }
    try std.testing.expectEqual(@as(usize, 4), h.mock.sends());
    const fourth = h.mock.request(3);
    try std.testing.expect(std.mem.startsWith(u8, fourth.url, "https://api.torn.com/v2/user/display?"));
    try std.testing.expectEqualStrings("3", fourth.query("offset").?);
    try std.testing.expectEqualStrings("All", fourth.query("cat").?);
    try std.testing.expect(fourth.query("key") == null);
}

test "6.21.0 metadata: schema names and documented cache durations" {
    inline for (.{ "TornHeadline", "FactionOcHistoryEntry", "MarketHistoryEntry", "UserBazaarItemUid", "UserArmouryItemDetails", "FactionRankedWarTemplate", "UserHonorsDetailedResponse", "UserMedalsDetailedResponse", "UserItemsCategory" }) |name| {
        try std.testing.expectEqualStrings(name, current.schemaName(@field(current, name)).?);
    }
    try std.testing.expectEqual(@as(?u32, 900), operations.getMyNetworth.upstream_cache_ttl_seconds);
    try std.testing.expectEqual(@as(?u32, 3600), operations.getMarketItemMarketItem.upstream_cache_ttl_seconds);
    try std.testing.expectEqual(@as(?u32, 300), operations.getTornBounties.upstream_cache_ttl_seconds);
    // user/newmessages no longer documents a cache.
    try std.testing.expectEqual(@as(?u32, null), operations.getMyNewMessages.upstream_cache_ttl_seconds);
}
