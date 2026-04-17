const std = @import("std");
const clap = @import("clap");

const zon_path = "build.zig.zon";
const output_limit = 1024 * 1024;
const version_field = ".version = \"";
const whitespace = " \t\r\n";
const params = clap.parseParamsComptime(
    \\-h, --help
    \\<kind>
    \\<repo_root>
    \\
);
const parsers = .{
    .kind = clap.parsers.enumeration(BumpKind),
    .repo_root = clap.parsers.string,
};

pub const summary = "Increment the package version and create a matching tag.";

const BumpKind = enum {
    patch,
    minor,
    major,
};

const Version = struct {
    major: u64,
    minor: u64,
    patch: u64,

    fn parse(text: []const u8) !Version {
        var parts = std.mem.splitScalar(u8, text, '.');
        const major_text = parts.next() orelse return error.InvalidVersion;
        const minor_text = parts.next() orelse return error.InvalidVersion;
        const patch_text = parts.next() orelse return error.InvalidVersion;
        if (parts.next() != null) return error.InvalidVersion;

        return .{
            .major = try std.fmt.parseUnsigned(u64, major_text, 10),
            .minor = try std.fmt.parseUnsigned(u64, minor_text, 10),
            .patch = try std.fmt.parseUnsigned(u64, patch_text, 10),
        };
    }

    fn format(self: Version, allocator: std.mem.Allocator) ![]const u8 {
        return std.fmt.allocPrint(allocator, "{d}.{d}.{d}", .{
            self.major,
            self.minor,
            self.patch,
        });
    }

    fn order(self: Version, other: Version) std.math.Order {
        if (self.major < other.major) return .lt;
        if (self.major > other.major) return .gt;
        if (self.minor < other.minor) return .lt;
        if (self.minor > other.minor) return .gt;
        if (self.patch < other.patch) return .lt;
        if (self.patch > other.patch) return .gt;
        return .eq;
    }

    fn max(self: Version, other: Version) Version {
        return switch (self.order(other)) {
            .lt => other,
            .eq, .gt => self,
        };
    }

    fn bump(self: Version, kind: BumpKind) Version {
        return switch (kind) {
            .patch => .{
                .major = self.major,
                .minor = self.minor,
                .patch = self.patch + 1,
            },
            .minor => .{
                .major = self.major,
                .minor = self.minor + 1,
                .patch = 0,
            },
            .major => .{
                .major = self.major + 1,
                .minor = 0,
                .patch = 0,
            },
        };
    }
};

pub fn run(allocator: std.mem.Allocator, iter: *std.process.ArgIterator) !void {
    var diag = clap.Diagnostic{};
    var res = clap.parseEx(clap.Help, &params, parsers, iter, .{
        .diagnostic = &diag,
        .allocator = allocator,
    }) catch |err| {
        try diag.reportToFile(.stderr(), err);
        try printUsage(.stderr());
        std.process.exit(1);
    };
    defer res.deinit();

    if (res.args.help != 0) {
        try printHelp(.stdout());
        return;
    }

    const kind = res.positionals[0] orelse {
        try printUsage(.stderr());
        std.process.exit(1);
    };
    const repo_root = res.positionals[1] orelse ".";
    const repo_root_abs = try resolveRepoRoot(allocator, repo_root);

    try runBumpCommand(allocator, repo_root_abs, kind);
}

fn runBumpCommand(
    allocator: std.mem.Allocator,
    repo_root_abs: []const u8,
    bump_kind: BumpKind,
) !void {
    try ensureCleanGit(allocator, repo_root_abs);

    var repo_dir = try std.fs.openDirAbsolute(repo_root_abs, .{});
    defer repo_dir.close();

    const manifest_text = try repo_dir.readFileAlloc(allocator, zon_path, std.math.maxInt(usize));
    const manifest_version = try parseManifestVersion(manifest_text);
    const latest_tag_version = try readLatestTagVersion(allocator, repo_root_abs);

    if (latest_tag_version) |tag_version| {
        if (manifest_version.order(tag_version) == .lt) {
            const manifest_version_text = try manifest_version.format(allocator);
            const tag_version_text = try tag_version.format(allocator);
            std.debug.print(
                "note: build.zig.zon version {s} is behind latest tag v{s}; bumping from the latest tag\n",
                .{ manifest_version_text, tag_version_text },
            );
        }
    }

    const base_version = if (latest_tag_version) |tag_version|
        manifest_version.max(tag_version)
    else
        manifest_version;
    const next_version = base_version.bump(bump_kind);
    const next_version_text = try next_version.format(allocator);
    const next_tag = try std.fmt.allocPrint(allocator, "v{s}", .{next_version_text});

    try ensureTagMissing(allocator, repo_root_abs, next_tag);

    const updated_manifest = try replaceManifestVersion(allocator, manifest_text, next_version_text);
    try repo_dir.writeFile(.{
        .sub_path = zon_path,
        .data = updated_manifest,
    });

    const repo_name = std.fs.path.basename(repo_root_abs);
    const commit_message = try std.fmt.allocPrint(allocator, "repo: set package version to {s}", .{
        next_version_text,
    });
    const tag_message = try std.fmt.allocPrint(allocator, "{s} {s}", .{
        repo_name,
        next_tag,
    });

    _ = try runGit(allocator, repo_root_abs, &.{ "add", "--", zon_path });
    _ = try runGit(allocator, repo_root_abs, &.{ "commit", "-m", commit_message });
    _ = try runGit(allocator, repo_root_abs, &.{ "tag", "-a", next_tag, "-m", tag_message });

    std.debug.print(
        "bumped version to {s}, committed build.zig.zon, and created tag {s}\n",
        .{ next_version_text, next_tag },
    );
}

pub fn printHelp(file: std.fs.File) !void {
    var buf: [1024]u8 = undefined;
    var writer = file.writer(&buf);
    try writer.interface.writeAll(
        \\usage: mbedz bump-version [-h] <patch|minor|major> [repo-root]
        \\
        \\arguments:
        \\  patch|minor|major  Version component to increment.
        \\  repo-root          Repository root to operate on. Defaults to the current directory.
        \\
        \\options:
        \\  -h, --help         Display this help and exit.
        \\
    );
    try writer.interface.flush();
}

pub fn printUsage(file: std.fs.File) !void {
    var buf: [256]u8 = undefined;
    var writer = file.writer(&buf);
    try writer.interface.writeAll("usage: mbedz bump-version [-h] <patch|minor|major> [repo-root]\n");
    try writer.interface.flush();
}

fn resolveRepoRoot(allocator: std.mem.Allocator, repo_root: []const u8) ![]const u8 {
    if (std.fs.path.isAbsolute(repo_root)) {
        return try allocator.dupe(u8, repo_root);
    }

    const cwd = try std.fs.cwd().realpathAlloc(allocator, ".");
    return try std.fs.path.join(allocator, &.{ cwd, repo_root });
}

fn ensureCleanGit(allocator: std.mem.Allocator, repo_root: []const u8) !void {
    const result = try runGit(allocator, repo_root, &.{ "status", "--porcelain" });
    const status = std.mem.trim(u8, result.stdout, whitespace);
    if (status.len != 0) {
        fail("git working tree must be clean before bumping the version", .{});
    }
}

fn parseManifestVersion(manifest_text: []const u8) !Version {
    const start = std.mem.indexOf(u8, manifest_text, version_field) orelse {
        return error.MissingVersionField;
    };
    const version_start = start + version_field.len;
    const version_end_offset = std.mem.indexOfScalar(u8, manifest_text[version_start..], '"') orelse {
        return error.InvalidVersionField;
    };
    return Version.parse(manifest_text[version_start .. version_start + version_end_offset]);
}

fn readLatestTagVersion(allocator: std.mem.Allocator, repo_root: []const u8) !?Version {
    const result = try runGit(allocator, repo_root, &.{
        "tag",
        "--list",
        "v[0-9]*.[0-9]*.[0-9]*",
        "--sort=-v:refname",
    });
    const tags = std.mem.trim(u8, result.stdout, whitespace);
    if (tags.len == 0) return null;

    var lines = std.mem.splitScalar(u8, tags, '\n');
    const first_line = lines.next() orelse return null;
    const latest_tag = std.mem.trim(u8, first_line, whitespace);
    if (!std.mem.startsWith(u8, latest_tag, "v")) {
        return error.InvalidTag;
    }

    return try Version.parse(latest_tag["v".len..]);
}

fn ensureTagMissing(allocator: std.mem.Allocator, repo_root: []const u8, tag_name: []const u8) !void {
    const result = try runGit(allocator, repo_root, &.{ "tag", "--list", tag_name });
    const existing = std.mem.trim(u8, result.stdout, whitespace);
    if (existing.len != 0) {
        fail("tag already exists: {s}", .{tag_name});
    }
}

fn replaceManifestVersion(
    allocator: std.mem.Allocator,
    manifest_text: []const u8,
    next_version_text: []const u8,
) ![]const u8 {
    const start = std.mem.indexOf(u8, manifest_text, version_field) orelse {
        return error.MissingVersionField;
    };
    const version_start = start + version_field.len;
    const version_end_offset = std.mem.indexOfScalar(u8, manifest_text[version_start..], '"') orelse {
        return error.InvalidVersionField;
    };
    const version_end = version_start + version_end_offset;

    return std.fmt.allocPrint(allocator, "{s}{s}{s}", .{
        manifest_text[0..version_start],
        next_version_text,
        manifest_text[version_end..],
    });
}

fn runGit(
    allocator: std.mem.Allocator,
    repo_root: []const u8,
    git_args: []const []const u8,
) !std.process.Child.RunResult {
    const argv = try allocator.alloc([]const u8, git_args.len + 1);
    argv[0] = "git";
    for (git_args, 0..) |arg, i| {
        argv[i + 1] = arg;
    }

    const result = try std.process.Child.run(.{
        .allocator = allocator,
        .argv = argv,
        .cwd = repo_root,
        .max_output_bytes = output_limit,
    });

    switch (result.term) {
        .Exited => |code| {
            if (code != 0) {
                emitProcessOutput(result.stdout, result.stderr);
                return error.GitCommandFailed;
            }
        },
        else => return error.GitCommandFailed,
    }

    emitProcessOutput(result.stdout, result.stderr);
    return result;
}

fn emitProcessOutput(stdout: []const u8, stderr: []const u8) void {
    if (stdout.len != 0) std.debug.print("{s}", .{stdout});
    if (stderr.len != 0) std.debug.print("{s}", .{stderr});
}

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print(fmt ++ "\n", args);
    std.process.exit(1);
}
