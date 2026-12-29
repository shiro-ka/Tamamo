const std = @import("std");
const dvui = @import("dvui");
const tokens = @import("tokens.zig");
const config = @import("tamamo_config");

pub const app = @import("app.zig");
pub const ui = @import("ui.zig");

pub const Tokens = tokens.Tokens(dvui.Color);

pub var current: Tokens = undefined;

fn load(gpa: std.mem.Allocator, io: std.Io) !Tokens {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    errdefer arena.deinit();
    return tokens.load(Tokens, gpa, arena.allocator(), io);
}

pub fn setFontSize(gpa: std.mem.Allocator, io: std.Io, size: u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const cwd = std.Io.Dir.cwd();
    const file = try config.path(a, "theme.zon");
    const old = cwd.readFileAlloc(io, file, a, .limited(1 << 16)) catch |err| if (err == error.FileNotFound) "" else return err;
    try cwd.createDirPath(io, std.fs.path.dirname(file).?);
    var to = try cwd.createFileAtomic(io, file, .{ .replace = true });
    defer to.deinit(io);
    try to.file.writeStreamingAll(io, try tokens.withFontSize(a, old, size));
    try to.file.sync(io);
    try to.replace(io);
}

pub fn build(t: Tokens) dvui.Theme {
    const body: dvui.Font = .find(.{ .family = t.font_family, .size = t.font_size });
    const press = t.tint.lerp(t.text, 0.08);
    return .{
        .name = t.name,
        .dark = true,
        .font_body = body,
        .font_heading = body.withWeight(.bold),
        .font_title = body.withSize(t.font_size + 4).withWeight(.bold),
        .font_mono = body,
        .focus = t.accent,
        .text_select = t.accent_tint,
        .fill = t.panel,
        .fill_hover = t.item,
        .fill_press = t.tint,
        .text = t.text,
        .text_hover = t.text,
        .text_press = t.text,
        .border = t.line_strong,
        .corner = .round(t.radius.control),
        .control = .{
            .fill = t.item,
            .fill_hover = t.tint,
            .fill_press = press,
            .text = t.text_control,
            .text_hover = t.text,
            .text_press = t.text,
            .border = t.line_weak,
        },
        .window = .{
            .fill = t.bg,
            .text = t.text,
        },
        .highlight = .{
            .fill = t.text,
            .fill_hover = t.text,
            .fill_press = t.text_control,
            .text = t.bg,
            .text_hover = t.bg,
            .text_press = t.bg,
            .border = t.text,
        },
        .err = .{
            .fill = t.err_tint,
            .text = t.err,
            .border = t.err,
        },
    };
}

var font_bytes: []const u8 = "";
var font_from: []const u8 = "";
const spare_font = "/usr/share/fonts/google-noto-sans-cjk-fonts/NotoSansCJK-Regular.ttc";
var turn: u32 = 0;
var watcher: ?*config.Watcher = null;
var watching: *dvui.Window = undefined;

fn same(a: Tokens, b: Tokens) bool {
    inline for (@typeInfo(Tokens).@"struct".field_names) |name| {
        const x = @field(a, name);
        const y = @field(b, name);
        if (@TypeOf(x) == []const u8) {
            if (!std.mem.eql(u8, x, y)) return false;
        } else if (!std.meta.eql(x, y)) return false;
    }
    return true;
}

pub fn reread(gpa: std.mem.Allocator, io: std.Io) !bool {
    const t = try load(gpa, io);
    if (turn > 0 and same(current, t)) return false;
    if (!std.mem.eql(u8, font_from, t.font_path)) {
        font_bytes = mapFile(t.font_path) catch try mapFile(spare_font);
        font_from = t.font_path;
    }
    current = t;
    turn +%= 1;
    return true;
}

fn wear(win: *dvui.Window) !void {
    for (win.fonts.database.items) |f| {
        if (f.bytes.ptr == font_bytes.ptr) break;
    } else try win.addFont(current.font_family, font_bytes, null);
    win.themeSet(build(current));
}

pub fn apply(win: *dvui.Window, io: std.Io) !void {
    if (turn == 0) {
        _ = try reread(win.gpa, io);
    }
    try wear(win);
}

pub fn open(win: *dvui.Window) !void {
    try apply(win, dvui.io);
    watching = win;
    watcher = config.Watcher.start(std.heap.c_allocator, dvui.io, &.{"theme.zon"}, &wake);
}

fn wake() void {
    dvui.refresh(watching, @src(), null);
}

pub fn follow() bool {
    const w = watcher orelse return false;
    if (!w.take()) return false;
    const win = dvui.currentWindow();
    if (!(reread(win.gpa, dvui.io) catch false)) return false;
    wear(win) catch return false;
    return true;
}

fn mapFile(path: []const u8) ![]const u8 {
    const linux = std.os.linux;
    var buf: [std.fs.max_path_bytes:0]u8 = undefined;
    if (path.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const rc = linux.open(buf[0..path.len :0], .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return error.FileNotFound;
    const fd: linux.fd_t = @intCast(rc);
    defer _ = linux.close(fd);
    const len = linux.lseek(fd, 0, linux.SEEK.END);
    if (linux.errno(len) != .SUCCESS or len == 0) return error.FileNotFound;
    return std.posix.mmap(null, @intCast(len), .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
}
