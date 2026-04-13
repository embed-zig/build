const std = @import("std");
const ensure_fetch = @import("ensure_fetch.zig");

pub const AddZigOptions = struct {
    /// Tarball URL (HTTPS). May be codeload, release .tar.gz, etc.
    url: []const u8,
    /// Cache subdirectory and marker content (e.g. commit SHA or tarball id).
    version_key: []const u8,
    cache_namespace: []const u8 = "upstream",
    step_name: []const u8 = "fetch-archive.ensure",
};

pub const Archive = struct {
    b: *std.Build,
    steps: Steps,
    prefix_path: []const u8,
    source_root_path: []const u8,

    const EnsureGraph = struct {
        ready: std.Build.Step,
        tail: *std.Build.Step,
    };

    pub const Steps = struct {
        graph: *EnsureGraph,
    };

    pub fn root(self: Archive) std.Build.LazyPath {
        return .{ .cwd_relative = self.source_root_path };
    }

    pub fn path(self: Archive, sub_path: []const u8) std.Build.LazyPath {
        if (sub_path.len == 0 or std.mem.eql(u8, sub_path, ".")) {
            return self.root();
        }
        return .{ .cwd_relative = joinPath(self.b, self.source_root_path, sub_path) };
    }

    pub fn sourcePath(self: Archive, sub_path: []const u8) std.Build.LazyPath {
        return self.path(sub_path);
    }

    pub fn includePath(self: Archive, sub_path: []const u8) std.Build.LazyPath {
        return self.path(sub_path);
    }

    pub fn dependOn(self: Archive, step: *std.Build.Step) void {
        step.dependOn(&self.steps.graph.ready);
    }
};

const EnsureStep = struct {
    step: std.Build.Step,
    prefix_path: []const u8,
    url: []const u8,
    version_key: []const u8,

    fn create(b: *std.Build, step_name: []const u8, prefix_path: []const u8, url: []const u8, version_key: []const u8) *EnsureStep {
        const self = b.allocator.create(EnsureStep) catch @panic("OOM");
        self.* = .{
            .step = std.Build.Step.init(.{
                .id = .custom,
                .name = step_name,
                .owner = b,
                .makeFn = make,
            }),
            .prefix_path = b.dupe(prefix_path),
            .url = b.dupe(url),
            .version_key = b.dupe(version_key),
        };
        return self;
    }

    fn make(step: *std.Build.Step, options: std.Build.Step.MakeOptions) !void {
        const self: *EnsureStep = @alignCast(@fieldParentPtr("step", step));
        var arena = std.heap.ArenaAllocator.init(options.gpa);
        defer arena.deinit();
        try ensure_fetch.ensureTarball(arena.allocator(), self.prefix_path, self.url, self.version_key);
    }
};

pub fn addArchiveZig(b: *std.Build, opts: AddZigOptions) Archive {
    const prefix_path = b.cache_root.join(b.allocator, &.{
        opts.cache_namespace,
        opts.version_key,
    }) catch @panic("OOM");

    const ensure_step = EnsureStep.create(b, opts.step_name, prefix_path, opts.url, opts.version_key);
    return finishGraph(b, prefix_path, opts.version_key, &ensure_step.step);
}

fn finishGraph(b: *std.Build, prefix_path: []const u8, version_key: []const u8, tail: *std.Build.Step) Archive {
    const graph = b.allocator.create(Archive.EnsureGraph) catch @panic("OOM");
    graph.* = .{
        .ready = std.Build.Step.init(.{
            .id = .custom,
            .name = b.fmt("fetch-archive.ready.{s}", .{version_key}),
            .owner = b,
        }),
        .tail = tail,
    };
    graph.ready.dependOn(tail);

    return .{
        .b = b,
        .steps = .{ .graph = graph },
        .prefix_path = prefix_path,
        .source_root_path = prefix_path,
    };
}

fn joinPath(b: *std.Build, base: []const u8, sub_path: []const u8) []const u8 {
    return std.fs.path.join(b.allocator, &.{ base, sub_path }) catch @panic("OOM");
}
