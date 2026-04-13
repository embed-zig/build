const std = @import("std");
const embed_zig_build = @import("embed_zig_build");

const ogg_remote_url = "https://github.com/xiph/ogg.git";
const ogg_revision = "v1.3.6";

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const upstream = embed_zig_build.addGitRepo(b, .{
        .remote_url = ogg_remote_url,
        .revision = ogg_revision,
        .cache_namespace = "example-ogg-git-https-upstream",
        .step_name = "example.ogg.git-clone-https.ensure",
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
