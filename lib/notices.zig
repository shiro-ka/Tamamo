const std = @import("std");
const Build = std.Build;
const Module = Build.Module;

const Inner = struct { name: []const u8, files: []const []const u8 };

const inner = [_]Inner{
    .{ .name = "dvui", .files = &.{ "src/fonts/bitstream-vera/COPYRIGHT.TXT", "src/hsluv.zig", "vendor/tfd/tinyfiledialogs.h" } },
    .{ .name = "freetype", .files = &.{"docs/FTL.TXT"} },
    .{ .name = "simdutf", .files = &.{ "vendor/LICENSE-APACHE", "vendor/LICENSE-MIT" } },
    .{ .name = "svg2tvg", .files = &.{ "src/tessellation.zig", "src/tessellation_antialias.zig" } },
};

const Linked = struct {
    owners: std.array_hash_map.Auto(*Build, void) = .empty,
    cpp: bool = false,

    fn note(self: *Linked, b: *Build, p: Build.LazyPath) void {
        const owner = switch (p) {
            .src_path => |s| s.owner,
            .dependency => |d| d.dependency.builder,
            .generated => |g| b.graph.generated_files.items[@backingInt(g.index)].owner,
            else => return,
        };
        self.add(b, owner);
    }

    fn add(self: *Linked, b: *Build, owner: *Build) void {
        self.owners.put(b.allocator, owner, {}) catch @panic("OOM");
    }
};

fn linked(b: *Build, root: *Module) Linked {
    var found: Linked = .{};
    var mods: std.array_hash_map.Auto(*Module, void) = .empty;
    mods.put(b.allocator, root, {}) catch @panic("OOM");
    var i: usize = 0;
    while (i < mods.count()) : (i += 1) {
        const m = mods.keys()[i];
        found.add(b, m.owner);
        if (m.link_libcpp == true) found.cpp = true;
        if (m.root_source_file) |p| found.note(b, p);
        for (m.import_table.values()) |v| mods.put(b.allocator, v, {}) catch @panic("OOM");
        for (m.link_objects.items) |o| switch (o) {
            .static_path, .assembly_file => |p| found.note(b, p),
            .other_step => |s| mods.put(b.allocator, s.root_module, {}) catch @panic("OOM"),
            .c_source_file => |f| found.note(b, f.file),
            .c_source_files => |f| found.note(b, f.root),
            .system_lib, .win32_resource_file => {},
        };
        for (m.include_dirs.items) |d| switch (d) {
            .path, .path_system, .path_after => |p| found.note(b, p),
            else => {},
        };
    }
    return found;
}

fn isNotice(name: []const u8) bool {
    for ([_][]const u8{ "licen", "copying", "copyright", "notice" }) |w| if (std.ascii.startsWithIgnoreCase(name, w)) return true;
    return false;
}

const Shelf = struct {
    b: *Build,
    name: []const u8,
    seen: std.StringHashMapUnmanaged(void) = .empty,

    fn put(self: *Shelf, path: []const u8) void {
        const b = self.b;
        const file = std.fs.path.basename(path);
        if (self.seen.contains(file)) return;
        std.Io.Dir.cwd().access(b.graph.io, path, .{}) catch std.debug.panic("no notice: {s}", .{path});
        self.seen.put(b.allocator, file, {}) catch @panic("OOM");
        b.getInstallStep().dependOn(&b.addInstallFile(.{ .cwd_relative = path }, b.fmt("share/licenses/tamamo/{s}/{s}", .{ self.name, file })).step);
    }

    fn putAll(self: *Shelf, folder: []const u8, every: bool) void {
        const io = self.b.graph.io;
        var dir = std.Io.Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch return;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch @panic("unreadable folder")) |e| {
            if (e.kind == .file and (every or isNotice(e.name))) self.put(self.b.pathJoin(&.{ folder, e.name }));
        }
    }
};

fn nameOf(o: *const Build) []const u8 {
    if (!std.mem.startsWith(u8, o.pkg_hash, "N-V-") and std.mem.findScalar(u8, o.pkg_hash, '/') == null) {
        if (std.mem.findScalar(u8, o.pkg_hash, '-')) |i| return o.pkg_hash[0..i];
    }
    const prefix = std.mem.trimEnd(u8, o.dep_prefix, ".");
    return if (std.mem.findScalarLast(u8, prefix, '.')) |i| prefix[i + 1 ..] else prefix;
}

fn rootOf(b: *Build) []const u8 {
    return b.root.joinString(b.allocator, "") catch @panic("OOM");
}

fn insideAnother(root: []const u8, owners: []const *Build) bool {
    for (owners) |o| {
        const r = rootOf(o);
        if (root.len > r.len and std.mem.startsWith(u8, root, r) and root[r.len] == '/') return true;
    }
    return false;
}

pub fn install(b: *Build, here: *Build, root: *Module, also: []const *Build) void {
    var found = linked(b, root);
    for (also) |o| found.add(b, o);
    for (found.owners.keys()) |o| {
        if (o == b or o == here) continue;
        const name = nameOf(o);
        const from = rootOf(o);
        var shelf: Shelf = .{ .b = b, .name = name };
        shelf.putAll(from, false);
        shelf.putAll(b.pathJoin(&.{ rootOf(here), "../licenses", name }), true);
        for (inner) |x| if (std.mem.eql(u8, x.name, name)) for (x.files) |f| shelf.put(b.pathJoin(&.{ from, f }));
        if (shelf.seen.count() == 0 and !insideAnother(from, found.owners.keys())) std.debug.panic("no license found for {s} ({s})", .{ name, from });
    }
    const zig = std.fs.path.dirname(b.graph.zig_exe) orelse ".";
    var std_lib: Shelf = .{ .b = b, .name = "zig" };
    std_lib.put(b.pathJoin(&.{ zig, "LICENSE" }));
    if (found.cpp) for ([_][]const u8{ "libcxx", "libcxxabi", "libunwind" }) |part| {
        var shelf: Shelf = .{ .b = b, .name = part };
        shelf.put(b.pathJoin(&.{ zig, "lib", part, "LICENSE.TXT" }));
    };
}
