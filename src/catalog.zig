//! Runtime operation catalog: look up an official operation by id or by request
//! path and read its access level, pagination, list field, stability (`x-stability`) and
//! upstream cache lifetime; compute the access a set of selections needs. Built at compile
//! time from `torn.operations`; no allocation, no JSON at run time.
const std = @import("std");
const operations = @import("generated/operations.zig");
const shared = @import("generated/shared.zig");
const planner = @import("planner.zig");

pub const AccessLevel = shared.AccessLevel;
pub const OperationInfo = struct {
    id: []const u8,
    /// OpenAPI path template, e.g. `/user/{id}/attacks`.
    path: []const u8,
    access_level: AccessLevel,
    /// `_metadata.links` pagination (generic operations: any union branch).
    paginated: bool,
    /// Generic operation (`/{resource}` with combined selection branches).
    generic: bool,
    /// `x-stability` of the operation ("Stable", "Unstable", ...).
    stability: []const u8,
    upstream_cache_ttl_seconds: ?u32,
    media_type: []const u8,
    /// Spec-known list field of a non-generic paginated response (`/`-separated).
    list_path: ?[]const u8,
    pub fn isCsv(self: *const OperationInfo) bool {
        return std.mem.eql(u8, self.media_type, "text/csv");
    }
};

/// Every official operation, in contract order.
pub const all: [operations.operation_count]OperationInfo = blk: {
    @setEvalBranchQuota(1_000_000);
    var out: [operations.operation_count]OperationInfo = undefined;
    for (operations.all_operations, 0..) |Op, i| out[i] = .{
        .id = Op.operation_id,
        .path = Op.path,
        .access_level = Op.access_level,
        .paginated = Op.paginated,
        .generic = Op.generic,
        .stability = Op.stability,
        .upstream_cache_ttl_seconds = Op.upstream_cache_ttl_seconds,
        .media_type = Op.media_type,
        .list_path = Op.list_path,
    };
    break :blk out;
};
pub const operation_count = all.len;
/// Operations with `_metadata.links` pagers, generic ones included.
pub const paginated_count = count: {
    var n: usize = 0;
    for (all) |op| {
        if (op.paginated) n += 1;
    }
    break :count n;
};
pub const generic_paginated_count = count: {
    var n: usize = 0;
    for (all) |op| {
        if (op.paginated and op.generic) n += 1;
    }
    break :count n;
};
pub const csv_count = count: {
    var n: usize = 0;
    for (all) |op| {
        if (std.mem.eql(u8, op.media_type, "text/csv")) n += 1;
    }
    break :count n;
};

/// The operation with `operationId` `id`.
pub fn byId(id: []const u8) ?*const OperationInfo {
    for (&all) |*op| if (std.mem.eql(u8, op.id, id)) return op;
    return null;
}

/// The operation serving a request path such as `/user/attacks`, `/v2/user/123/attacks`
/// or `/torn/1,2/items?cat=x` (query and a `/v2` prefix are ignored). Literal path segments
/// win over `{parameter}` segments when several templates match.
pub fn byPath(request_path: []const u8) ?*const OperationInfo {
    var path = request_path[0 .. std.mem.indexOfAny(u8, request_path, "?#") orelse request_path.len];
    if (std.mem.startsWith(u8, path, "/v2/")) path = path[3..];
    path = std.mem.trimEnd(u8, path, "/");
    if (path.len == 0) return null;
    var best: ?*const OperationInfo = null;
    var best_literals: usize = 0;
    for (&all) |*op| {
        const literals = matches(op.path, path) orelse continue;
        if (best == null or literals > best_literals) {
            best = op;
            best_literals = literals;
        }
    }
    return best;
}
/// Number of literal segments when `template` matches `path`, else null.
fn matches(template: []const u8, path: []const u8) ?usize {
    var t = std.mem.tokenizeScalar(u8, template, '/');
    var p = std.mem.tokenizeScalar(u8, path, '/');
    var literals: usize = 0;
    while (true) {
        const want = t.next();
        const have = p.next();
        if (want == null and have == null) return literals;
        if (want == null or have == null) return null;
        if (want.?.len > 1 and want.?[0] == '{' and want.?[want.?.len - 1] == '}') continue;
        if (!std.mem.eql(u8, want.?, have.?)) return null;
        literals += 1;
    }
}

/// Access level a request for `selections` of `resource` needs: the highest known
/// level among them. `custom` selections (and unknown names) are skipped and never disable
/// the check for the others; null when no selection has a known level.
pub fn requiredAccess(resource: planner.Resource, selections: []const []const u8) ?AccessLevel {
    var level: ?AccessLevel = null;
    for (selections) |name| {
        const need = planner.selectionAccess(resource, name) orelse continue;
        if (need == .custom) continue;
        if (level == null or @backingInt(need) > @backingInt(level.?)) level = need;
    }
    return level;
}

test "operations are found by id and by request path" {
    const attacks = byId("getMyAttacks").?;
    try std.testing.expectEqualStrings("/user/attacks", attacks.path);
    try std.testing.expect(attacks.paginated and !attacks.generic);
    try std.testing.expectEqualStrings("attacks", attacks.list_path.?);
    try std.testing.expectEqual(byId("getMyAttacks"), byPath("/v2/user/attacks?limit=5"));
    try std.testing.expectEqualStrings("getUserGeneric", byPath("/user").?.id);
    try std.testing.expectEqualStrings("getTornItemsSpecific", byPath("/torn/1,2/items").?.id);
    try std.testing.expectEqualStrings("getTornRankedWarTemplates", byPath("/torn/rankedwartemplates").?.id);
    try std.testing.expectEqual(AccessLevel.public, byId("getTornRankedWarTemplates").?.access_level);
    try std.testing.expectEqualStrings("Unstable", byId("getTornRankedWarTemplates").?.stability);
    try std.testing.expect(byId("getUserGeneric").?.paginated and byId("getUserGeneric").?.generic);
    try std.testing.expect(byPath("/nothing/here") == null and byId("nothing") == null);
}

test "required access skips custom selections without disabling the check" {
    try std.testing.expectEqual(@as(?AccessLevel, .minimal), requiredAccess(.user, &.{ "gym", "profile" }));
    try std.testing.expectEqual(@as(?AccessLevel, .limited), requiredAccess(.user, &.{ "attacks", "futureselection" }));
    try std.testing.expect(requiredAccess(.user, &.{"futureselection"}) == null);
}
