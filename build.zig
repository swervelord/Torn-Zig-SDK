const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // The only thing a dependent package uses. Every step below reads tools/, tests/,
    // examples/ or spec/, which are not part of the fetched package; those steps are
    // only created here and never run for dependents.
    const torn = b.addModule("torn", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = optimize });
    const tests = b.addTest(.{ .root_module = torn });
    const test_step = b.step("test", "Run offline tests with allocation checks");
    const tests_run = b.addRunArtifact(tests);
    // Inventory and fixture tests read spec/ and README.md relative to the repository root.
    tests_run.setCwd(b.path("."));
    test_step.dependOn(&tests_run.step);
    const tls_tests = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("tests/tls_tests.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "torn", .module = torn }} }) });
    test_step.dependOn(&b.addRunArtifact(tls_tests).step);
    // Conformance scenarios, read from spec/shared/conformance at run time.
    const conformance_options = b.addOptions();
    conformance_options.addOption([]const u8, "dir", "spec/shared/conformance");
    const conformance = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("tests/conformance.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "torn", .module = torn }, .{ .name = "conformance_options", .module = conformance_options.createModule() } } }) });
    const conformance_run = b.addRunArtifact(conformance);
    conformance_run.setCwd(b.path("."));
    // Scenario files are read at run time; always rerun so new or changed files count.
    conformance_run.has_side_effects = true;
    test_step.dependOn(&conformance_run.step);
    b.step("conformance", "Run the conformance scenarios").dependOn(&conformance_run.step);
    // Each case passes only when its intended compile error occurs.
    const compile_fail = b.step("compile-fail", "Verify invalid static API combinations are rejected");
    const compile_fail_cases = [_][2][]const u8{
        .{ "cross_resource", "Cannot batch selections from different resources" },
        .{ "empty_batch", "A batch requires at least one selection" },
        .{ "wrong_exact_parameter", "expected type 'i64', found '*const [13:0]u8'" },
        .{ "missing_required_parameter", "missing struct field: tradeId" },
        .{ "invalid_closed_enum", "has no member named 'DoesNotExist'" },
    };
    for (compile_fail_cases) |case| {
        const compile = b.addObject(.{ .name = b.fmt("compile-fail-{s}", .{case[0]}), .root_module = b.createModule(.{ .root_source_file = b.path(b.fmt("tests/compile-fail/{s}.zig", .{case[0]})), .target = target, .optimize = optimize, .imports = &.{.{ .name = "torn", .module = torn }} }) });
        compile.expect_errors = .{ .contains = case[1] };
        compile_fail.dependOn(&compile.step);
    }
    const check = b.step("check", "Compile public types and runtime");
    check.dependOn(&tests.step);
    check.dependOn(&tls_tests.step);
    check.dependOn(&conformance.step);
    check.dependOn(compile_fail);
    const generate = b.step("generate", "Regenerate contracts from spec/ offline");
    const fresh = b.step("generate-check", "Verify generated files match spec/");
    for ([_][]const u8{ "generate", "generate_routing" }) |name| {
        const tool = b.addExecutable(.{ .name = name, .root_module = b.createModule(.{ .root_source_file = b.path(b.fmt("tools/{s}.zig", .{name})), .target = b.graph.host, .optimize = .safe }) });
        const run = b.addRunArtifact(tool);
        run.setCwd(b.path("."));
        generate.dependOn(&run.step);
        const verify = b.addRunArtifact(tool);
        verify.setCwd(b.path("."));
        verify.addArg("--check");
        fresh.dependOn(&verify.step);
    }
    const examples = b.step("examples", "Run the offline examples and compile the README examples");
    for ([_][]const u8{ "typed_batch", "numeric_ownership" }) |name| {
        const example = b.addExecutable(.{ .name = name, .root_module = b.createModule(.{ .root_source_file = b.path(b.fmt("examples/{s}.zig", .{name})), .target = target, .optimize = optimize, .imports = &.{.{ .name = "torn", .module = torn }} }) });
        examples.dependOn(&b.addRunArtifact(example).step);
    }
    // These need a real API key, so they are compiled but not run.
    for ([_][]const u8{ "quickstart", "recipes" }) |name| {
        const example = b.addExecutable(.{ .name = name, .root_module = b.createModule(.{ .root_source_file = b.path(b.fmt("examples/{s}.zig", .{name})), .target = target, .optimize = optimize, .imports = &.{.{ .name = "torn", .module = torn }} }) });
        examples.dependOn(&example.step);
    }
    const mock_test = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("examples/mock_test.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "torn", .module = torn }} }) });
    examples.dependOn(&b.addRunArtifact(mock_test).step);
    const cross = b.addObject(.{ .name = "cross-consumer", .root_module = b.createModule(.{ .root_source_file = b.path("examples/cross_consumer.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "torn", .module = torn }} }) });
    b.step("cross-check", "Compile exported typed batching, numeric and ownership consumers").dependOn(&cross.step);
    for ([_][]const u8{ "audit", "fuzz", "refresh_spec", "live_test" }) |name| {
        const tool = b.addExecutable(.{ .name = name, .root_module = b.createModule(.{ .root_source_file = b.path(b.fmt("tools/{s}.zig", .{name})), .target = target, .optimize = optimize, .imports = &.{.{ .name = "torn", .module = torn }} }) });
        const run = b.addRunArtifact(tool);
        run.setCwd(b.path("."));
        run.addPassthruArgs();
        b.step(if (std.mem.eql(u8, name, "refresh_spec")) "refresh-spec" else if (std.mem.eql(u8, name, "live_test")) "live-test" else name, "Run Zig-native verification or explicit refresh").dependOn(&run.step);
    }
}
