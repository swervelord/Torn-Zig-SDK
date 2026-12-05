//! Torn domain helpers: web URL builders and Torn time (TCT = UTC) conversion.
//! URL builders write into a caller buffer and never allocate.
const std = @import("std");

pub const web_base = "https://www.torn.com";

fn build(buffer: []u8, comptime pattern: []const u8, args: anytype) ![]const u8 {
    return std.fmt.bufPrint(buffer, web_base ++ pattern, args);
}
pub fn profileUrl(buffer: []u8, user_id: i64) ![]const u8 {
    return build(buffer, "/profiles.php?XID={d}", .{user_id});
}
pub fn attackUrl(buffer: []u8, user_id: i64) ![]const u8 {
    return build(buffer, "/loader.php?sid=attack&user2ID={d}", .{user_id});
}
pub fn factionUrl(buffer: []u8, faction_id: i64) ![]const u8 {
    return build(buffer, "/factions.php?step=profile&ID={d}", .{faction_id});
}
pub fn companyUrl(buffer: []u8, company_id: i64) ![]const u8 {
    return build(buffer, "/joblist.php#/p=corpinfo&ID={d}", .{company_id});
}
pub fn bazaarUrl(buffer: []u8, user_id: i64) ![]const u8 {
    return build(buffer, "/bazaar.php?userId={d}", .{user_id});
}
pub fn itemMarketUrl(buffer: []u8, item_id: i64) ![]const u8 {
    return build(buffer, "/page.php?sid=ItemMarket#/market/view=search&itemID={d}", .{item_id});
}
pub fn tradeUrl(buffer: []u8, trade_id: i64) ![]const u8 {
    return build(buffer, "/trade.php#step=view&ID={d}", .{trade_id});
}
pub fn forumThreadUrl(buffer: []u8, forum_id: i64, thread_id: i64) ![]const u8 {
    return build(buffer, "/forums.php#/p=threads&f={d}&t={d}", .{ forum_id, thread_id });
}
pub fn propertyUrl(buffer: []u8, property_id: i64) ![]const u8 {
    return build(buffer, "/properties.php#/p=propertyinfo&ID={d}", .{property_id});
}

pub fn sendMessageUrl(buffer: []u8, user_id: i64) ![]const u8 {
    return build(buffer, "/messages.php?p=compose&XID={d}", .{user_id});
}
/// User search by name; the name is percent-encoded (RFC 3986 unreserved kept).
pub fn userSearchUrl(buffer: []u8, name: []const u8) ![]const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    writer.writeAll(web_base ++ "/page.php?sid=UserList&searchname=") catch return error.NoSpaceLeft;
    const hex = "0123456789ABCDEF";
    for (name) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '.' or c == '_' or c == '~') {
            writer.writeByte(c) catch return error.NoSpaceLeft;
        } else writer.writeAll(&.{ '%', hex[c >> 4], hex[c & 15] }) catch return error.NoSpaceLeft;
    }
    return writer.buffered();
}

/// Torn City Time is UTC. Torn timestamps are Unix seconds (negative before 1970).
pub const Tct = struct {
    year: i32,
    month: u4,
    day: u5,
    hour: u5,
    minute: u6,
    second: u6,
    /// `HH:MM:SS - DD/MM/YY`, the TCT datetime format of the Torn site.
    pub fn format(self: Tct, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{d:0>2}:{d:0>2}:{d:0>2} - {d:0>2}/{d:0>2}/{d:0>2}", .{ self.hour, self.minute, self.second, self.day, self.month, @as(u32, @intCast(@mod(self.year, 100))) });
    }
};
const seconds_per_day = 86_400;
/// Days since 1970-01-01 to a civil date (proleptic Gregorian, any i64 day count in range).
fn civilFromDays(days: i64) struct { year: i64, month: u4, day: u5 } {
    const z = days + 719_468;
    const era = @divFloor(z, 146_097);
    const doe = z - era * 146_097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36_524) - @divFloor(doe, 146_096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const day = doy - @divFloor(153 * mp + 2, 5) + 1;
    const month = if (mp < 10) mp + 3 else mp - 9;
    return .{ .year = yoe + era * 400 + @as(i64, if (month <= 2) 1 else 0), .month = @intCast(month), .day = @intCast(day) };
}
fn daysFromCivil(year: i64, month: i64, day: i64) i64 {
    const y = if (month <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = if (month > 2) month - 3 else month + 9;
    const doy = @divFloor(153 * mp + 2, 5) + day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146_097 + doe - 719_468;
}
fn leapYear(year: i64) bool {
    return @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
}
fn daysIn(year: i64, month: u4) u5 {
    const lengths = [_]u5{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    return if (month == 2 and leapYear(year)) 29 else lengths[month - 1];
}
/// Converts a Torn (Unix seconds) timestamp to TCT calendar fields. Zero is the Unix
/// epoch; negative timestamps (before 1970) are supported.
pub fn fromTimestamp(timestamp: i64) !Tct {
    const days = @divFloor(timestamp, seconds_per_day);
    const rest: i64 = @mod(timestamp, seconds_per_day);
    const date = civilFromDays(days);
    return .{
        .year = std.math.cast(i32, date.year) orelse return error.InvalidTimestamp,
        .month = date.month,
        .day = date.day,
        .hour = @intCast(@divFloor(rest, 3600)),
        .minute = @intCast(@divFloor(@mod(rest, 3600), 60)),
        .second = @intCast(@mod(rest, 60)),
    };
}
/// Converts TCT calendar fields back to a Torn timestamp.
pub fn toTimestamp(tct: Tct) !i64 {
    if (tct.month < 1 or tct.month > 12 or tct.day < 1 or tct.hour > 23 or tct.minute > 59 or tct.second > 59) return error.InvalidDate;
    if (tct.day > daysIn(tct.year, tct.month)) return error.InvalidDate;
    const days = daysFromCivil(tct.year, tct.month, tct.day);
    return ((days * 24 + tct.hour) * 60 + tct.minute) * 60 + tct.second;
}
/// Current Torn timestamp from the given Io clock.
pub fn nowTimestamp(io: std.Io) i64 {
    return @divFloor(std.Io.Clock.real.now(io).toMilliseconds(), 1000);
}
/// Current TCT calendar fields.
pub fn tctNow(io: std.Io) Tct {
    return fromTimestamp(nowTimestamp(io)) catch unreachable;
}
/// Milliseconds (runtime clock unit) to a Torn timestamp and back.
pub fn timestampFromMillis(ms: i64) i64 {
    return @divFloor(ms, 1000);
}
pub fn millisFromTimestamp(timestamp: i64) i64 {
    return timestamp * 1000;
}
/// Torn timestamp to Zig's native time value (`std.Io.Timestamp`, real clock) and back.
pub fn toIoTimestamp(timestamp: i64) std.Io.Timestamp {
    return .fromNanoseconds(@as(i96, timestamp) * std.time.ns_per_s);
}
pub fn fromIoTimestamp(value: std.Io.Timestamp) i64 {
    return @intCast(@divFloor(value.nanoseconds, std.time.ns_per_s));
}
/// Start (00:00:00 TCT) of the TCT day containing `timestamp`.
pub fn tctStartOfDay(timestamp: i64) i64 {
    return @divFloor(timestamp, seconds_per_day) * seconds_per_day;
}
/// The next TCT midnight strictly after `timestamp` (daily resets, code 14 recovery).
pub fn nextTctMidnight(timestamp: i64) i64 {
    return tctStartOfDay(timestamp) + seconds_per_day;
}
/// Milliseconds from `now_ms` (Unix milliseconds) to the next TCT midnight.
pub fn msUntilTctMidnight(now_ms: i64) i64 {
    const day_ms: i64 = seconds_per_day * 1000;
    return day_ms - @mod(now_ms, day_ms);
}
/// TCT clock string `HH:MM:SS` into `buffer`.
pub fn formatTctClock(buffer: []u8, timestamp: i64) ![]const u8 {
    const tct = try fromTimestamp(timestamp);
    return std.fmt.bufPrint(buffer, "{d:0>2}:{d:0>2}:{d:0>2}", .{ tct.hour, tct.minute, tct.second });
}
/// TCT datetime string `HH:MM:SS - DD/MM/YY` into `buffer` (one call).
pub fn formatTct(buffer: []u8, timestamp: i64) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{f}", .{try fromTimestamp(timestamp)});
}

test "web URL builders" {
    var buffer: [128]u8 = undefined;
    try std.testing.expectEqualStrings("https://www.torn.com/profiles.php?XID=4", try profileUrl(&buffer, 4));
    try std.testing.expectEqualStrings("https://www.torn.com/loader.php?sid=attack&user2ID=4", try attackUrl(&buffer, 4));
    try std.testing.expectEqualStrings("https://www.torn.com/factions.php?step=profile&ID=9", try factionUrl(&buffer, 9));
    try std.testing.expectEqualStrings("https://www.torn.com/joblist.php#/p=corpinfo&ID=7", try companyUrl(&buffer, 7));
    try std.testing.expectEqualStrings("https://www.torn.com/bazaar.php?userId=4", try bazaarUrl(&buffer, 4));
    try std.testing.expectEqualStrings("https://www.torn.com/page.php?sid=ItemMarket#/market/view=search&itemID=206", try itemMarketUrl(&buffer, 206));
    try std.testing.expectEqualStrings("https://www.torn.com/trade.php#step=view&ID=5", try tradeUrl(&buffer, 5));
    try std.testing.expectEqualStrings("https://www.torn.com/forums.php#/p=threads&f=2&t=16000000", try forumThreadUrl(&buffer, 2, 16_000_000));
    try std.testing.expectEqualStrings("https://www.torn.com/properties.php#/p=propertyinfo&ID=3", try propertyUrl(&buffer, 3));
    try std.testing.expectEqualStrings("https://www.torn.com/messages.php?p=compose&XID=4", try sendMessageUrl(&buffer, 4));
    try std.testing.expectEqualStrings("https://www.torn.com/page.php?sid=UserList&searchname=Duke%20%26%20Co", try userSearchUrl(&buffer, "Duke & Co"));
    var small: [8]u8 = undefined;
    try std.testing.expectError(error.NoSpaceLeft, profileUrl(&small, 4));
    try std.testing.expectError(error.NoSpaceLeft, userSearchUrl(&small, "x"));
}

test "TCT conversion round-trips and formats like Torn" {
    const tct = try fromTimestamp(1_700_000_000);
    try std.testing.expectEqual(Tct{ .year = 2023, .month = 11, .day = 14, .hour = 22, .minute = 13, .second = 20 }, tct);
    try std.testing.expectEqual(@as(i64, 1_700_000_000), try toTimestamp(tct));
    const text = try std.fmt.allocPrint(std.testing.allocator, "{f}", .{tct});
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("22:13:20 - 14/11/23", text);
    try std.testing.expectEqual(@as(i64, 951_782_400), try toTimestamp(.{ .year = 2000, .month = 2, .day = 29, .hour = 0, .minute = 0, .second = 0 }));
    try std.testing.expectError(error.InvalidDate, toTimestamp(.{ .year = 2001, .month = 2, .day = 29, .hour = 0, .minute = 0, .second = 0 }));
    try std.testing.expectEqual(@as(i64, 1), timestampFromMillis(1999));
}

test "TCT helpers: epoch, negative timestamps, midnights and formatting" {
    try std.testing.expectEqual(Tct{ .year = 1970, .month = 1, .day = 1, .hour = 0, .minute = 0, .second = 0 }, try fromTimestamp(0));
    const before = try fromTimestamp(-1);
    try std.testing.expectEqual(Tct{ .year = 1969, .month = 12, .day = 31, .hour = 23, .minute = 59, .second = 59 }, before);
    try std.testing.expectEqual(@as(i64, -1), try toTimestamp(before));
    try std.testing.expectEqual(@as(i64, -86_400 * 365), try toTimestamp(.{ .year = 1969, .month = 1, .day = 1, .hour = 0, .minute = 0, .second = 0 }));
    try std.testing.expectEqual(@as(i64, 1_699_920_000), tctStartOfDay(1_700_000_000));
    try std.testing.expectEqual(@as(i64, 1_700_006_400), nextTctMidnight(1_700_000_000));
    try std.testing.expectEqual(@as(i64, 86_400), nextTctMidnight(0));
    try std.testing.expectEqual(@as(i64, 6_400_000), msUntilTctMidnight(1_700_000_000_000));
    try std.testing.expectEqual(@as(i64, 86_400_000), msUntilTctMidnight(0));
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("22:13:20", try formatTctClock(&buffer, 1_700_000_000));
    try std.testing.expectEqualStrings("22:13:20 - 14/11/23", try formatTct(&buffer, 1_700_000_000));
    try std.testing.expectEqual(@as(i64, 1_700_000_000), fromIoTimestamp(toIoTimestamp(1_700_000_000)));
    try std.testing.expectEqual(@as(i64, -5), fromIoTimestamp(toIoTimestamp(-5)));
}
