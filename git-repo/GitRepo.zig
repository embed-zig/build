const std = @import("std");
const ensure_clone = @import("ensure_clone.zig");

pub const AddZigOptions = struct {
    remote_url: []const u8,
    /// Branch, tag, or commit to `git checkout`.
    revision: []const u8,
    cache_namespace: []const u8 = "upstream",
    step_name: []const u8 = "git-repo.ensure",
};

/// Cached checkout root (same layout as `fetch-archive.Archive` for include/source helpers).
pub const Repo = struct {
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

    pub fn root(self: Repo) std.Build.LazyPath {
        return .{ .cwd_relative = self.source_root_path };
    }

    pub fn path(self: Repo, sub_path: []const u8) std.Build.LazyPath {
        if (sub_path.len == 0 or std.mem.eql(u8, sub_path, ".")) {
            return self.root();
        }
        return .{ .cwd_relative = joinPath(self.b, self.source_root_path, sub_path) };
    }

    pub fn sourcePath(self: Repo, sub_path: []const u8) std.Build.LazyPath {
        return self.path(sub_path);
    }

    pub fn includePath(self: Repo, sub_path: []const u8) std.Build.LazyPath {
        return self.path(sub_path);
    }

    pub fn dependOn(self: Repo, step: *std.Build.Step) void {
        step.dependOn(&self.steps.graph.ready);
    }

    pub fn dependOnPrerequisite(self: Repo, step: *std.Build.Step) void {
        self.steps.graph.tail.dependOn(step);
    }
};

const EnsureStep = struct {
    step: std.Build.Step,
    prefix_path: []const u8,
    remote_url: []const u8,
    revision: []const u8,

    fn create(b: *std.Build, step_name: []const u8, prefix_path: []const u8, remote_url: []const u8, revision: []const u8) *EnsureStep {
        const self = b.allocator.create(EnsureStep) catch @panic("OOM");
        self.* = .{
            .step = std.Build.Step.init(.{
                .id = .custom,
                .name = step_name,
                .owner = b,
                .makeFn = make,
            }),
            .prefix_path = b.dupe(prefix_path),
            .remote_url = b.dupe(remote_url),
            .revision = b.dupe(revision),
        };
        return self;
    }

    fn make(step: *std.Build.Step, options: std.Build.Step.MakeOptions) !void {
        const self: *EnsureStep = @alignCast(@fieldParentPtr("step", step));
        var arena = std.heap.ArenaAllocator.init(options.gpa);
        defer arena.deinit();
        try ensure_clone.ensureClone(arena.allocator(), self.prefix_path, self.remote_url, self.revision);
    }
};

pub fn addRepoZig(b: *std.Build, opts: AddZigOptions) Repo {
    const remote_url_key = b.fmt("{x}", .{std.hash.Wyhash.hash(0, opts.remote_url)});
    const prefix_path = b.cache_root.join(b.allocator, &.{
        opts.cache_namespace,
        remote_url_key,
        opts.revision,
    }) catch @panic("OOM");

    const ensure_step = EnsureStep.create(b, opts.step_name, prefix_path, opts.remote_url, opts.revision);

    const graph = b.allocator.create(Repo.EnsureGraph) catch @panic("OOM");
    graph.* = .{
        .ready = std.Build.Step.init(.{
            .id = .custom,
            .name = b.fmt("git-repo.ready.{s}", .{opts.revision}),
            .owner = b,
        }),
        .tail = &ensure_step.step,
    };
    graph.ready.dependOn(&ensure_step.step);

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
