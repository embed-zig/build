const std = @import("std");

pub fn ensureClone(gpa: std.mem.Allocator, dest_dir: []const u8, remote_url: []const u8, revision: []const u8) !void {
    const dest_abs: []const u8 = if (std.fs.path.isAbsolute(dest_dir))
        try gpa.dupe(u8, dest_dir)
    else
        blk: {
            const cwd_abs = try std.fs.cwd().realpathAlloc(gpa, ".");
            defer gpa.free(cwd_abs);
            break :blk try std.fs.path.join(gpa, &.{ cwd_abs, dest_dir });
        };
    defer gpa.free(dest_abs);

    const lock_path = try std.fmt.allocPrint(gpa, "{s}.lock", .{dest_abs});
    defer gpa.free(lock_path);

    const parent = std.fs.path.dirname(dest_abs) orelse ".";
    try std.fs.cwd().makePath(parent);

    var lock = try std.fs.createFileAbsolute(lock_path, .{
        .read = true,
        .truncate = false,
        .lock = .exclusive,
    });
    defer lock.close();

    if (try markerMatches(gpa, dest_abs, remote_url, revision)) return;

    try std.fs.deleteTreeAbsolute(dest_abs);

    var uniq: [8]u8 = undefined;
    std.crypto.random.bytes(&uniq);
    const tmp_name = try std.fmt.allocPrint(gpa, ".git-repo-tmp.{s}", .{std.fmt.bytesToHex(uniq, .lower)});
    defer gpa.free(tmp_name);
    const tmp_root = try std.fs.path.join(gpa, &.{ parent, tmp_name });
    defer gpa.free(tmp_root);
    const checkout_path = try std.fs.path.join(gpa, &.{ tmp_root, "checkout" });
    defer gpa.free(checkout_path);

    try std.fs.makeDirAbsolute(tmp_root);
    errdefer std.fs.deleteTreeAbsolute(tmp_root) catch {};

    try runGit(gpa, null, &.{ "git", "clone", remote_url, checkout_path });
    try runGit(gpa, checkout_path, &.{ "git", "checkout", "-q", revision });

    try std.fs.renameAbsolute(checkout_path, dest_abs);
    std.fs.deleteTreeAbsolute(tmp_root) catch {};

    var dest_handle = try std.fs.openDirAbsolute(dest_abs, .{});
    defer dest_handle.close();
    try dest_handle.writeFile(.{ .sub_path = ".git-repo-remote-url", .data = remote_url, .flags = .{} });
    try dest_handle.writeFile(.{ .sub_path = ".git-repo-version", .data = revision, .flags = .{} });
}

fn markerMatches(gpa: std.mem.Allocator, dest_abs: []const u8, remote_url: []const u8, revision: []const u8) !bool {
    var dest_dir = std.fs.openDirAbsolute(dest_abs, .{}) catch return false;
    defer dest_dir.close();

    var git_dir = dest_dir.openDir(".git", .{}) catch return false;
    git_dir.close();

    const prev_remote_url = dest_dir.readFileAlloc(gpa, ".git-repo-remote-url", std.math.maxInt(usize)) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => |e| return e,
    };
    defer gpa.free(prev_remote_url);

    const prev = dest_dir.readFileAlloc(gpa, ".git-repo-version", std.math.maxInt(usize)) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => |e| return e,
    };
    defer gpa.free(prev);

    const trimmed_remote_url = std.mem.trimRight(u8, prev_remote_url, &std.ascii.whitespace);
    const trimmed = std.mem.trimRight(u8, prev, &std.ascii.whitespace);
    return std.mem.eql(u8, trimmed_remote_url, remote_url) and std.mem.eql(u8, trimmed, revision);
}

fn runGit(gpa: std.mem.Allocator, cwd: ?[]const u8, argv: []const []const u8) !void {
    const result = try std.process.Child.run(.{
        .allocator = gpa,
        .argv = argv,
        .cwd = cwd,
        .max_output_bytes = 1024 * 1024,
    });
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);

    switch (result.term) {
        .Exited => |code| {
            if (code == 0) return;
        },
        else => {},
    }

    if (result.stderr.len != 0) {
        std.log.err("git failed: {s}", .{result.stderr});
    }
    return error.GitFailed;
}
