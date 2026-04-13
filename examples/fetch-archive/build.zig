const std = @import("std");
const embed_zig_build = @import("embed_zig_build");

const ogg_tarball_url = "https://codeload.github.com/xiph/ogg/tar.gz/v1.3.6";
const ogg_version_key = "v1.3.6";

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const upstream = embed_zig_build.addFetchArchive(b, .{
        .url = ogg_tarball_url,
        .version_key = ogg_version_key,
        .cache_namespace = "example-ogg-upstream",
        .step_name = "example.ogg.fetch-archive.ensure",
    });

    const lib = b.addLibrary(.{
        .name = "ogg",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .sanitize_c = .off,
        }),
    });
    lib.addIncludePath(upstream.includePath("include"));
    lib.addCSourceFiles(.{
        .root = upstream.root(),
        .files = &.{
            "src/bitwise.c",
            "src/framing.c",
        },
    });
    upstream.dependOn(&lib.step);

    b.installArtifact(lib);
}
