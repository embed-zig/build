//! Fetch a `.tar.gz` into a cache directory and write `.fetch-archive-version`.
//! Intended for use from `build.zig` custom steps.

const std = @import("std");
const flate = std.compress.flate;
const tar = std.tar;

/// When the marker file already matches `version_key`, returns immediately.
/// `dest_dir` may be relative (e.g. under `.zig-cache`); it is resolved against `cwd`.
pub fn ensureTarball(gpa: std.mem.Allocator, dest_dir: []const u8, url: []const u8, version_key: []const u8) !void {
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

    if (try markerMatches(gpa, dest_abs, version_key)) return;

    try std.fs.deleteTreeAbsolute(dest_abs);

    var uniq: [8]u8 = undefined;
    std.crypto.random.bytes(&uniq);
    const tmp_name = try std.fmt.allocPrint(gpa, ".fetch-archive-tmp.{s}", .{std.fmt.bytesToHex(uniq, .lower)});
    defer gpa.free(tmp_name);
    const tmp_path = try std.fs.path.join(gpa, &.{ parent, tmp_name });
    defer gpa.free(tmp_path);

    try std.fs.makeDirAbsolute(tmp_path);
    errdefer std.fs.deleteTreeAbsolute(tmp_path) catch {};

    try fetchTarballToDir(gpa, url, tmp_path);

    try std.fs.renameAbsolute(tmp_path, dest_abs);

    var dest_handle = try std.fs.openDirAbsolute(dest_abs, .{});
    defer dest_handle.close();
    try dest_handle.writeFile(.{ .sub_path = ".fetch-archive-version", .data = version_key, .flags = .{} });
}

fn markerMatches(gpa: std.mem.Allocator, dest_abs: []const u8, version_key: []const u8) !bool {
    var dest_dir = std.fs.openDirAbsolute(dest_abs, .{}) catch return false;
    defer dest_dir.close();

    const prev = dest_dir.readFileAlloc(gpa, ".fetch-archive-version", std.math.maxInt(usize)) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => |e| return e,
    };
    defer gpa.free(prev);

    const trimmed = std.mem.trimRight(u8, prev, &std.ascii.whitespace);
    return std.mem.eql(u8, trimmed, version_key);
}

fn fetchTarballToDir(gpa: std.mem.Allocator, url: []const u8, tmp_path: []const u8) !void {
    const curl_result = try std.process.Child.run(.{
        .allocator = gpa,
        .argv = &.{ "curl", "-fsSL", url },
        .max_output_bytes = std.math.maxInt(usize),
    });
    defer gpa.free(curl_result.stdout);
    defer gpa.free(curl_result.stderr);

    switch (curl_result.term) {
        .Exited => |code| {
            if (code != 0) {
                if (curl_result.stderr.len != 0) {
                    std.log.err("curl failed: {s}", .{curl_result.stderr});
                }
                return error.CurlFailed;
            }
        },
        else => return error.CurlFailed,
    }

    var tmp_dir = try std.fs.openDirAbsolute(tmp_path, .{});
    defer tmp_dir.close();

    var raw_reader = std.Io.Reader.fixed(curl_result.stdout);
    var window: [flate.max_window_len]u8 = undefined;
    var decompress = flate.Decompress.init(&raw_reader, .gzip, &window);
    try tar.pipeToFileSystem(tmp_dir, &decompress.reader, .{ .strip_components = 1 });
}
