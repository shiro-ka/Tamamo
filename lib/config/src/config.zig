const std = @import("std");
const linux = std.os.linux;
const Zoir = std.zig.Zoir;

pub const State = enum { missing, ok, renamed, partly, broken };

pub fn Read(comptime T: type) type {
    return struct { value: T, state: State };
}

pub fn folder(a: std.mem.Allocator) ![]const u8 {
    if (std.c.getenv("XDG_CONFIG_HOME")) |d| if (d[0] == '/') return a.dupe(u8, std.mem.span(d));
    return std.fs.path.join(a, &.{ std.mem.span(std.c.getenv("HOME") orelse return error.NoHome), ".config" });
}

pub fn path(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const base = try folder(a);
    defer a.free(base);
    return std.fs.path.join(a, &.{ base, "tamamo", name });
}

const Picker = struct {
    arena: std.mem.Allocator,
    ast: *const std.zig.Ast,
    zoir: *const Zoir,
    bad: bool = false,
    renamed: bool = false,

    fn whole(self: *Picker, comptime T: type, node: Zoir.Node.Index) ?T {
        var diagnostics: std.zon.parse.Diagnostics = undefined;
        return std.zon.parse.fromZoir(T, .{ .arena = self.arena, .ast = self.ast, .zoir = self.zoir, .node = node, .diagnostics = &diagnostics, .ignore_unknown_fields = true }) catch null;
    }

    fn into(self: *Picker, comptime T: type, node: Zoir.Node.Index, out: *T) void {
        switch (@typeInfo(T)) {
            .@"struct" => return self.fields(T, node, out),
            .pointer => |info| if (info.size == .slice and info.child != u8) return self.items(info.child, node, out),
            .array => |info| {
                const got = nodes(self.zoir, node) orelse return self.miss();
                if (got.len != info.len) self.bad = true;
                for (out, 0..) |*x, i| if (i < got.len) self.into(info.child, got.at(@intCast(i)), x);
                return;
            },
            .optional => |info| if (@typeInfo(info.child) == .pointer and info.child != []const u8 and node.get(self.zoir) != .null) {
                var inner: info.child = &.{};
                self.into(info.child, node, &inner);
                out.* = inner;
                return;
            },
            .@"enum" => if (@hasDecl(T, "old_names")) switch (node.get(self.zoir)) {
                .enum_literal => |n| inline for (T.old_names) |pair| if (std.mem.eql(u8, n.get(self.zoir), pair[0])) {
                    out.* = @field(T, pair[1]);
                    self.renamed = true;
                    return;
                },
                else => {},
            },
            else => {},
        }
        out.* = self.whole(T, node) orelse return self.miss();
    }

    fn miss(self: *Picker) void {
        self.bad = true;
    }

    fn fields(self: *Picker, comptime T: type, node: Zoir.Node.Index, out: *T) void {
        const got = switch (node.get(self.zoir)) {
            .struct_literal => |s| s,
            .empty_literal => return,
            else => return self.miss(),
        };
        for (got.names, 0..) |n, i| {
            const name = n.get(self.zoir);
            const known = inline for (@typeInfo(T).@"struct".field_names) |field| {
                if (std.mem.eql(u8, name, field)) {
                    self.into(@FieldType(T, field), got.vals.at(@intCast(i)), &@field(out, field));
                    break true;
                }
            } else self.oldField(T, got.names, name, got.vals.at(@intCast(i)), out);
            if (!known) self.bad = true;
        }
    }

    fn oldField(self: *Picker, comptime T: type, names: anytype, name: []const u8, node: Zoir.Node.Index, out: *T) bool {
        if (!@hasDecl(T, "old_names")) return false;
        inline for (T.old_names) |pair| if (std.mem.eql(u8, name, pair[0])) {
            self.renamed = true;
            for (names) |n| if (std.mem.eql(u8, n.get(self.zoir), pair[1])) return true;
            self.into(@FieldType(T, pair[1]), node, &@field(out, pair[1]));
            return true;
        };
        return false;
    }

    fn items(self: *Picker, comptime Child: type, node: Zoir.Node.Index, out: *[]const Child) void {
        const got = nodes(self.zoir, node) orelse return self.miss();
        var list: std.ArrayList(Child) = .empty;
        for (0..got.len) |i| {
            const one = self.whole(Child, got.at(@intCast(i))) orelse {
                self.bad = true;
                continue;
            };
            list.append(self.arena, one) catch return self.miss();
        }
        out.* = list.items;
    }
};

fn nodes(zoir: *const Zoir, node: Zoir.Node.Index) ?Zoir.Node.Index.Range {
    return switch (node.get(zoir)) {
        .array_literal => |r| r,
        .empty_literal => .{ .start = node, .len = 0 },
        else => null,
    };
}

pub fn parse(comptime T: type, arena: std.mem.Allocator, text: [:0]const u8, default: T) Read(T) {
    const ast = std.zig.Ast.parse(arena, text, .{ .mode = .zon }) catch return .{ .value = default, .state = .broken };
    const zoir = std.zig.ZonGen.generate(arena, ast, .{ .parse_str_lits = false }) catch return .{ .value = default, .state = .broken };
    if (zoir.hasCompileErrors()) return .{ .value = default, .state = .broken };
    var p: Picker = .{ .arena = arena, .ast = &ast, .zoir = &zoir };
    var out = default;
    p.into(T, .root, &out);
    return .{ .value = out, .state = if (p.bad) .partly else if (p.renamed) .renamed else .ok };
}

pub fn read(comptime T: type, arena: std.mem.Allocator, io: std.Io, file: []const u8, default: T) Read(T) {
    const text = std.Io.Dir.cwd().readFileAllocOptions(io, file, arena, .limited(1 << 20), .of(u8), 0) catch |err|
        return .{ .value = default, .state = if (err == error.FileNotFound) .missing else .broken };
    const out = parse(T, arena, text, default);
    if (out.state == .partly or out.state == .broken) std.log.warn("{s}: 読めない所は既定の値にしました", .{file});
    return out;
}

pub fn load(comptime T: type, arena: std.mem.Allocator, io: std.Io, name: []const u8) T {
    const file = path(arena, name) catch return .{};
    return read(T, arena, io, file, .{}).value;
}

pub fn loadOr(comptime T: type, arena: std.mem.Allocator, io: std.Io, name: []const u8, last: T) T {
    const file = path(arena, name) catch return last;
    const got = read(T, arena, io, file, .{});
    return if (got.state == .broken) last else got.value;
}

pub fn loadFirst(comptime T: type, arena: std.mem.Allocator, io: std.Io, names: []const []const u8) T {
    const files = arena.alloc([]const u8, names.len) catch return .{};
    for (files, names) |*file, name| file.* = path(arena, name) catch return .{};
    return readFirst(T, arena, io, files);
}

pub fn readFirst(comptime T: type, arena: std.mem.Allocator, io: std.Io, files: []const []const u8) T {
    for (files) |file| {
        const got = read(T, arena, io, file, .{});
        if (got.state != .missing) return got.value;
    }
    return .{};
}

pub fn same(comptime T: type, a: T, b: T) bool {
    switch (@typeInfo(T)) {
        .@"struct" => {
            inline for (@typeInfo(T).@"struct".field_names) |name| if (!same(@FieldType(T, name), @field(a, name), @field(b, name))) return false;
            return true;
        },
        .pointer => |info| {
            if (a.len != b.len) return false;
            for (a, b) |x, y| if (!same(info.child, x, y)) return false;
            return true;
        },
        .array => |info| {
            for (a, b) |x, y| if (!same(info.child, x, y)) return false;
            return true;
        },
        .optional => |info| {
            if (a == null or b == null) return a == null and b == null;
            return same(info.child, a.?, b.?);
        },
        else => return a == b,
    }
}

pub fn merge(comptime T: type, base: T, mine: T, theirs: T) T {
    var out = theirs;
    inline for (@typeInfo(T).@"struct".field_names) |name| {
        const F = @FieldType(T, name);
        if (@typeInfo(F) == .@"struct") {
            @field(out, name) = merge(F, @field(base, name), @field(mine, name), @field(theirs, name));
        } else if (!same(F, @field(base, name), @field(mine, name))) @field(out, name) = @field(mine, name);
    }
    return out;
}

pub fn save(comptime T: type, arena: std.mem.Allocator, io: std.Io, name: []const u8, value: T) !void {
    return write(T, arena, io, try path(arena, name), value);
}

pub fn write(comptime T: type, arena: std.mem.Allocator, io: std.Io, file: []const u8, value: T) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, std.fs.path.dirname(file).?);
    switch (read(T, arena, io, file, value).state) {
        .missing, .ok => {},
        .renamed => try keepOld(arena, io, file, "old"),
        .partly, .broken => try keepOld(arena, io, file, "bad"),
    }
    var out: std.Io.Writer.Allocating = .init(arena);
    try std.zon.stringify.serialize(value, .{ .emit_default_optional_fields = false }, &out.writer);
    try out.writer.writeByte('\n');
    var to = try cwd.createFileAtomic(io, file, .{ .replace = true });
    defer to.deinit(io);
    try to.file.writeStreamingAll(io, out.written());
    try to.file.sync(io);
    try to.replace(io);
}

fn keepOld(arena: std.mem.Allocator, io: std.Io, file: []const u8, comptime end: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    const text = try cwd.readFileAlloc(io, file, arena, .limited(16 << 20));
    var k: usize = 1;
    while (k < 100) : (k += 1) {
        const name = if (k == 1) try arena.print("{s}." ++ end, .{file}) else try arena.print("{s}." ++ end ++ "{d}", .{ file, k });
        var to = cwd.createFile(io, name, .{ .exclusive = true }) catch |err| {
            if (err == error.PathAlreadyExists) continue;
            return err;
        };
        defer to.close(io);
        return to.writeStreamingAll(io, text);
    }
    return error.PathAlreadyExists;
}

pub const Watcher = struct {
    gpa: std.mem.Allocator,
    fd: linux.fd_t,
    names: []const []const u8,
    changed: std.atomic.Value(bool) = .init(false),
    wake: *const fn () void,

    pub fn start(gpa: std.mem.Allocator, io: std.Io, names: []const []const u8, wake: *const fn () void) ?*Watcher {
        const rc = linux.inotify_init1(linux.IN.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return null;
        const self = gpa.create(Watcher) catch return null;
        self.* = .{ .gpa = gpa, .fd = @intCast(rc), .names = names, .wake = wake };
        const dir = path(gpa, "") catch return null;
        defer gpa.free(dir);
        std.Io.Dir.cwd().createDirPath(io, dir) catch {};
        const z = gpa.dupeSentinel(u8, dir, 0) catch return null;
        defer gpa.free(z);
        if (linux.errno(linux.inotify_add_watch(self.fd, z, linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.MOVED_FROM | linux.IN.DELETE)) != .SUCCESS) return null;
        const t = std.Thread.spawn(.{}, run, .{self}) catch return null;
        t.detach();
        return self;
    }

    pub fn take(self: *Watcher) bool {
        return self.changed.swap(false, .acq_rel);
    }

    fn run(self: *Watcher) void {
        var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
        while (true) {
            const n = linux.read(self.fd, &buf, buf.len);
            switch (linux.errno(n)) {
                .SUCCESS => {},
                .INTR => continue,
                else => return,
            }
            var at: usize = 0;
            var mine = false;
            while (at < n) {
                const e: *const linux.inotify_event = @ptrCast(@alignCast(&buf[at]));
                if (e.getName()) |name| for (self.names) |want| {
                    if (std.mem.eql(u8, name, want)) mine = true;
                };
                at += @sizeOf(linux.inotify_event) + e.len;
            }
            if (!mine) continue;
            self.changed.store(true, .release);
            self.wake();
        }
    }
};

const Kind = enum { a, b };
const Inner = struct { on: bool = true, n: u16 = 3 };
const Row = struct { name: []const u8, n: i32 = 0 };
const Sample = struct {
    kind: Kind = .a,
    list: [3]Kind = .{ .a, .a, .a },
    inner: Inner = .{},
    rows: []const Row = &.{},
    names: ?[]const []const u8 = null,
    text: ?[]const u8 = null,
};

fn sample(arena: std.mem.Allocator, text: [:0]const u8) Read(Sample) {
    return parse(Sample, arena, text, .{});
}

test "only what cannot be read falls back" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = sample(a, ".{ .kind = .b, .inner = .{ .n = 9 }, .rows = .{ .{ .name = \"x\", .n = 1 } }, .names = .{ \"p\", \"q\" }, .text = \"t\" }");
    try t.expectEqual(State.ok, good.state);
    try t.expectEqual(Kind.b, good.value.kind);
    try t.expectEqual(@as(u16, 9), good.value.inner.n);
    try t.expect(good.value.inner.on);
    try t.expectEqualStrings("q", good.value.names.?[1]);
    const odd = sample(a, ".{ .kind = .later, .list = .{ .b, .later, .b }, .inner = .{ .n = -1, .on = false }, .rows = .{ .{ .n = 1 }, .{ .name = \"y\" } }, .fresh = 1, .text = \"t\" }");
    try t.expectEqual(State.partly, odd.state);
    try t.expectEqual(Kind.a, odd.value.kind);
    try t.expectEqual([3]Kind{ .b, .a, .b }, odd.value.list);
    try t.expectEqual(@as(u16, 3), odd.value.inner.n);
    try t.expect(!odd.value.inner.on);
    try t.expectEqual(@as(usize, 1), odd.value.rows.len);
    try t.expectEqualStrings("y", odd.value.rows[0].name);
    try t.expectEqualStrings("t", odd.value.text.?);
    try t.expectEqual(State.broken, sample(a, ".{ .kind = ").state);
    try t.expectEqual(State.ok, sample(a, ".{}").state);
    try t.expectEqual(State.partly, sample(a, "3").state);
}

test "saving keeps a file that could not be read" {
    const t = std.testing;
    const io = t.io;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(io, &buf)];
    const file = try std.fs.path.join(a, &.{ dir, "deep/x.zon" });
    try write(Sample, a, io, file, .{ .kind = .b });
    try t.expectEqual(Kind.b, read(Sample, a, io, file, .{}).value.kind);
    try write(Sample, a, io, file, .{ .kind = .a, .text = "z" });
    try t.expectError(error.FileNotFound, tmp.dir.statFile(io, "deep/x.zon.bad", .{}));
    for ([_][]const u8{ "", "2" }) |n| {
        try tmp.dir.writeFile(io, .{ .sub_path = "deep/x.zon", .data = "mine {" });
        try write(Sample, a, io, file, .{});
        const kept = try a.print("deep/x.zon.bad{s}", .{n});
        try t.expectEqualStrings("mine {", try tmp.dir.readFileAlloc(io, kept, a, .limited(100)));
        try t.expectEqual(State.ok, read(Sample, a, io, file, .{}).state);
    }
}

test "saving keeps what another window changed" {
    const t = std.testing;
    const base: Sample = .{ .rows = &.{.{ .name = "a" }}, .text = "x" };
    var mine = base;
    mine.inner.n = 9;
    var theirs = base;
    theirs.inner.on = false;
    theirs.kind = .b;
    theirs.text = "y";
    const got = merge(Sample, base, mine, theirs);
    try t.expectEqual(9, got.inner.n);
    try t.expect(!got.inner.on and got.kind == .b);
    try t.expectEqualStrings("y", got.text.?);
    mine.rows = &.{ .{ .name = "a" }, .{ .name = "b" } };
    try t.expectEqual(2, merge(Sample, base, mine, theirs).rows.len);
}

pub fn landed(buf: []u8, dropped: []const u8) []const u8 {
    const home = std.mem.span(std.c.getenv("HOME") orelse return dropped);
    var real_buf: [std.fs.max_path_bytes]u8 = undefined;
    const real = std.mem.span(std.c.realpath(std.c.getenv("HOME").?, &real_buf) orelse return dropped);
    return underHome(buf, dropped, home, real);
}

fn underHome(buf: []u8, dropped: []const u8, home: []const u8, real: []const u8) []const u8 {
    if (real.len < 2 or !std.mem.startsWith(u8, dropped, real)) return dropped;
    const rest = dropped[real.len..];
    if (rest.len > 0 and rest[0] != '/') return dropped;
    return std.fmt.bufPrint(buf, "{s}{s}", .{ std.mem.trimEnd(u8, home, "/"), rest }) catch dropped;
}

test "a dropped path comes back under the home the user knows" {
    const t = std.testing;
    var buf: [99]u8 = undefined;
    try t.expectEqualStrings("/home/a/b.png", underHome(&buf, "/var/home/a/b.png", "/home/a", "/var/home/a"));
    try t.expectEqualStrings("/home/a", underHome(&buf, "/var/home/a", "/home/a/", "/var/home/a"));
    try t.expectEqualStrings("/var/home/ab/c", underHome(&buf, "/var/home/ab/c", "/home/a", "/var/home/a"));
    try t.expectEqualStrings("/mnt/x", underHome(&buf, "/mnt/x", "/home/a", "/var/home/a"));
}
