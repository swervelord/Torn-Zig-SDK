//! The README testing example, run by `zig build examples`.
const std = @import("std");
const torn = @import("torn");

test "an incorrect key is reported with its Torn error code" {
    const h = try torn.testing.MockClient.create(std.testing.allocator, std.testing.io, .{ .keys = .of(&.{"TEST_KEY_0001"}) });
    defer h.destroy();
    try h.mock.respondTornError(2, "Incorrect Key");

    var result = try h.api().exact(torn.operations.getMyProfile, .{}, .{});
    defer result.deinit();

    try std.testing.expectEqual(torn.TornErrorCode.incorrect_key, result.execution.failure.?.code().?);
    try h.mock.assertRequest(0, "/v2/user/profile");
}
