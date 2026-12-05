//! Spec refresh. Reads the official contract from https://www.torn.com/swagger/openapi.json
//! (default) or a local file (`--file <path>`), compares it with the pinned snapshot named
//! first in spec/provenance.json and writes `spec/refresh-report.json`.
//!
//!   zig build refresh-spec                                   # online candidate only
//!   zig build refresh-spec -- --file openapi.json            # local candidate only
//!   zig build refresh-spec -- --file openapi.json --write --date 2026-11-29
//!
//! Without `--write` the candidate is written to `spec/openapi-candidate.json` for review.
//! With `--write` it becomes the pinned snapshot `spec/openapi-<version>.json` and a
//! provenance entry (version, file, sha256, retrieval date, operation and schema counts) is
//! prepended to spec/provenance.json. Then update the generator inputs and run
//! `zig build generate`.
const std = @import("std");
const torn = @import("torn");
const source_url = "https://www.torn.com/swagger/openapi.json";

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const cwd = std.Io.Dir.cwd();
    const args = try init.minimal.args.toSlice(a);
    var file: ?[]const u8 = null;
    var write = false;
    var date: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--file") and i + 1 < args.len) {
            i += 1;
            file = args[i];
        } else if (std.mem.eql(u8, arg, "--date") and i + 1 < args.len) {
            i += 1;
            date = args[i];
        } else if (std.mem.eql(u8, arg, "--write")) {
            write = true;
        } else return error.UnknownArgument;
    }
    const bytes = if (file) |path| try cwd.readFileAlloc(io, path, a, .limited(32 * 1024 * 1024)) else try fetch(a, io);
    const candidate = try std.json.parseFromSliceLeaky(std.json.Value, a, bytes, .{ .parse_numbers = false });
    const provenance_bytes = try cwd.readFileAlloc(io, "spec/provenance.json", a, .limited(1024 * 1024));
    const provenance = try std.json.parseFromSliceLeaky(std.json.Value, a, provenance_bytes, .{});
    const pinned = provenance.object.get("snapshots").?.array.items[0];
    const old_bytes = try cwd.readFileAlloc(io, pinned.object.get("file").?.string, a, .limited(32 * 1024 * 1024));
    const old = try std.json.parseFromSliceLeaky(std.json.Value, a, old_bytes, .{ .parse_numbers = false });
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const sha256 = std.fmt.bytesToHex(digest, .lower);
    const version = candidate.object.get("info").?.object.get("version").?.string;
    const report = try std.json.Stringify.valueAlloc(a, .{
        .source = if (file) |path| path else source_url,
        .previous_version = old.object.get("info").?.object.get("version").?.string,
        .candidate_version = version,
        .candidate_sha256 = &sha256,
        .semantically_equal = @import("audit.zig").equal(old, candidate),
        .paths = try diff(a, old.object.get("paths").?, candidate.object.get("paths").?),
        .schemas = try diff(a, old.object.get("components").?.object.get("schemas").?, candidate.object.get("components").?.object.get("schemas").?),
    }, .{ .whitespace = .indent_2 });
    try cwd.writeFile(io, .{ .sub_path = "spec/refresh-report.json", .data = report });
    if (!write) {
        try cwd.writeFile(io, .{ .sub_path = "spec/openapi-candidate.json", .data = bytes });
        return;
    }
    const target = try std.fmt.allocPrint(a, "spec/openapi-{s}.json", .{version});
    try cwd.writeFile(io, .{ .sub_path = target, .data = bytes });
    var operations: usize = 0;
    var paths = candidate.object.get("paths").?.object.iterator();
    while (paths.next()) |entry| {
        if (entry.value_ptr.object.get("get") != null) operations += 1;
    }
    const schemas = candidate.object.get("components").?.object.get("schemas").?.object.count();
    const day = date orelse today: {
        const seconds = @divFloor(std.Io.Clock.real.now(io).toMilliseconds(), 1000);
        const tct = try torn.helpers.fromTimestamp(seconds);
        break :today try std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}", .{ tct.year, tct.month, tct.day });
    };
    // Prepend the new snapshot entry, keeping existing entries byte-for-byte.
    const marker = "\"snapshots\": [\n";
    const at = (std.mem.indexOf(u8, provenance_bytes, marker) orelse return error.UnexpectedProvenanceLayout) + marker.len;
    if (std.mem.eql(u8, pinned.object.get("version").?.string, version)) return error.SnapshotAlreadyPinned;
    const entry = try std.fmt.allocPrint(a,
        \\    {{
        \\      "version": "{s}",
        \\      "file": "{s}",
        \\      "sha256": "{s}",
        \\      "retrieved_date": "{s}",
        \\      "operations": {d},
        \\      "schemas": {d}
        \\    }},
        \\
    , .{ version, target, &sha256, day, operations, schemas });
    const updated = try std.mem.concat(a, u8, &.{ provenance_bytes[0..at], entry, provenance_bytes[at..] });
    try cwd.writeFile(io, .{ .sub_path = "spec/provenance.json", .data = updated });
}
fn fetch(a: std.mem.Allocator, io: std.Io) ![]u8 {
    var client: std.http.Client = .{ .allocator = a, .io = io };
    defer client.deinit();
    const uri = try std.Uri.parse(source_url);
    var request = try client.request(.GET, uri, .{ .redirect_behavior = .unhandled, .headers = .{ .user_agent = .{ .override = "Torn-Zig-SDK-spec-refresh/" ++ torn.SDK_VERSION }, .accept_encoding = .{ .override = "identity" } } });
    defer request.deinit();
    try request.sendBodiless();
    var response = try request.receiveHead(&.{});
    if (response.head.status != .ok) return error.RefreshHttpFailure;
    var buffer: [8192]u8 = undefined;
    return response.reader(&buffer).allocRemaining(a, .limited(32 * 1024 * 1024));
}
const Diff = struct { added: []const []const u8, removed: []const []const u8, changed: []const []const u8 };
fn diff(a: std.mem.Allocator, old: std.json.Value, new: std.json.Value) !Diff {
    var added: std.ArrayList([]const u8) = .empty;
    var removed: std.ArrayList([]const u8) = .empty;
    var changed: std.ArrayList([]const u8) = .empty;
    var it = new.object.iterator();
    while (it.next()) |entry| {
        if (old.object.get(entry.key_ptr.*)) |previous| {
            if (!@import("audit.zig").equal(previous, entry.value_ptr.*)) try changed.append(a, entry.key_ptr.*);
        } else try added.append(a, entry.key_ptr.*);
    }
    var prior = old.object.iterator();
    while (prior.next()) |entry| if (!new.object.contains(entry.key_ptr.*)) {
        try removed.append(a, entry.key_ptr.*);
    };
    return .{ .added = try added.toOwnedSlice(a), .removed = try removed.toOwnedSlice(a), .changed = try changed.toOwnedSlice(a) };
}
