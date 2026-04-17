const std = @import("std");
const clap = @import("clap");
const bump_version = @import("commands/bump_version.zig");

const main_params = clap.parseParamsComptime(
    \\-h, --help
    \\<command>
    \\
);
const main_parsers = .{
    .command = clap.parsers.enumeration(Command),
};

const Command = enum {
    @"bump-version",
};

pub fn main() void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();

    run(arena.allocator()) catch |err| {
        std.debug.print("error: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}

fn run(allocator: std.mem.Allocator) !void {
    var iter = try std.process.ArgIterator.initWithAllocator(allocator);
    defer iter.deinit();

    _ = iter.next();

    var main_diag = clap.Diagnostic{};
    var main_res = clap.parseEx(clap.Help, &main_params, main_parsers, &iter, .{
        .diagnostic = &main_diag,
        .allocator = allocator,
        .terminating_positional = 0,
    }) catch |err| {
        try main_diag.reportToFile(.stderr(), err);
        try printUsage(.stderr());
        std.process.exit(1);
    };
    defer main_res.deinit();

    if (main_res.args.help != 0) {
        try printHelp(.stdout());
        return;
    }

    const command = main_res.positionals[0] orelse {
        try printUsage(.stderr());
        std.process.exit(1);
    };
    switch (command) {
        .@"bump-version" => try bump_version.run(allocator, &iter),
    }
}

fn printHelp(file: std.fs.File) !void {
    var buf: [1024]u8 = undefined;
    var writer = file.writer(&buf);
    try writer.interface.writeAll(
        \\usage: mbedz [-h] <command> ...
        \\
        \\commands:
        \\  bump-version  
    );
    try writer.interface.writeAll(bump_version.summary);
    try writer.interface.writeAll(
        \\
        \\
        \\options:
        \\  -h, --help  Display this help and exit.
        \\
    );
    try writer.interface.flush();
}

fn printUsage(file: std.fs.File) !void {
    var buf: [256]u8 = undefined;
    var writer = file.writer(&buf);
    try writer.interface.writeAll("usage: mbedz [-h] <command> ...\n");
    try writer.interface.flush();
}
