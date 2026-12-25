const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const buffers = @import("buffer.zig");
const files = @import("file.zig");
const drafts = @import("draft.zig");
const cells = @import("cells.zig");
const syntax = @import("syntax.zig");
const Buffer = buffers.Buffer;
const Mark = buffers.Mark;

const sdl = dvui.backend.c;
const entypo = dvui.entypo;
const Physical = dvui.Rect.Physical;

pub const dvui_app: dvui.App = .{
    .config = .{ .options = .{
        .size = .{ .w = 900, .h = 700 },
        .title = "Tamamo Edit",
        .org = "shiro-ka",
        .app = "tamamo-edit",
    } },
    .initFn = init,
    .frameFn = frame,
    .deinitFn = deinit,
};

var start_at: ?[]const u8 = null;

pub fn main(main_init: std.process.Init) !u8 {
    var args = try main_init.minimal.args.iterateAllocator(main_init.gpa);
    defer args.deinit();
    _ = args.next();
    if (args.next()) |a| start_at = try main_init.arena.allocator().dupe(u8, a);
    cells.start();
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_APP_ID, "tamamo-edit");
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE, "0");
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_DRIVER, "wayland,x11");
    const desktop = if (std.c.getenv("XDG_CURRENT_DESKTOP")) |d| std.mem.span(d) else "";
    if (std.mem.indexOf(u8, desktop, "GNOME") == null) _ = sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_WAYLAND_ALLOW_LIBDECOR, "0");
    return dvui.App.main(main_init);
}
pub const panic = dvui.App.panic;
pub const std_options: std.Options = .{ .logFn = dvui.App.logFn };

const mono_family = "Tamamo Mono";
const symbol_family = "Tamamo Symbols";
const font_dir = "/usr/share/fonts/";
const mono_path = font_dir ++ "google-noto/NotoSansMono-Regular.ttf";
const symbol_path = font_dir ++ "google-noto/NotoSansSymbols2-Regular.ttf";
const default_font: f32 = 13;

const Mode = enum { edit, find, line, save_as, closing, changed, restore };
const Row = struct { line: usize, row: usize };
const Grid = struct { x: f32, y: f32, w: f32, h: f32, cols: usize, rows: usize, gutter: f32 };

var gpa: std.mem.Allocator = undefined;
var win_ptr: *dvui.Window = undefined;
const theme = &tamamo_theme.current;
var buf: Buffer = undefined;
var path: []u8 = "";
var form: files.Form = .{};
var stamp: ?files.Stamp = null;
var cursor: usize = 0;
var anchor: usize = 0;
var want_col: ?usize = null;
var top: Row = .{ .line = 0, .row = 0 };
var follow = true;
var grid: Grid = .{ .x = 0, .y = 0, .w = 1, .h = 1, .cols = 80, .rows = 24, .gutter = 0 };
var wraps: std.AutoHashMapUnmanaged(usize, []usize) = .empty;
var wraps_for: struct { version: u64, cols: usize } = .{ .version = 0, .cols = 0 };
var font_size: f32 = default_font;
var has_symbols = false;
var mode: Mode = .edit;
var focus_field = false;
var focus_text = true;
var preedit: std.ArrayList(u8) = .empty;
var wheel_rest: f32 = 0;
var clicks: u32 = 0;
var last_click: struct { at: usize, ns: i128 } = .{ .at = 0, .ns = 0 };
var dragging = false;
var held: dvui.enums.Mod = .none;
var message: []const u8 = "";
var message_bad = false;
var outside = false;
var keeper: ?drafts.Keeper = null;
var kept: struct { version: u64 = 0, ns: i128 = 0, on: bool = false } = .{};
var left_over: ?drafts.Found = null;
var leaving_now: std.atomic.Value(bool) = .init(false);
var left_ready: std.atomic.Value(bool) = .init(false);
var find_buf: [512]u8 = @splat(0);
var with_buf: [512]u8 = @splat(0);
var line_buf: [32]u8 = @splat(0);
var path_buf: [4096]u8 = @splat(0);
var hits: std.ArrayList(usize) = .empty;
var hits_for: struct { version: u64, len: usize, hash: u64 } = .{ .version = std.math.maxInt(u64), .len = 0, .hash = 0 };
var close_after = false;
var quit = false;
var asked_over: u64 = 0;
var shown_title: u64 = 0;
var checked_ns: i128 = 0;

fn readFont(p: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(dvui.io, p, gpa, .limited(16 << 20));
}

fn init(win: *dvui.Window) !void {
    gpa = win.gpa;
    win_ptr = win;
    try tamamo_theme.open(win);
    tamamo_theme.app.before_exit = &keepLast;
    tamamo_theme.app.start(dvui.io);
    try dvui.addFont(mono_family, try readFont(mono_path), gpa);
    if (readFont(symbol_path)) |bytes| {
        try dvui.addFont(symbol_family, bytes, gpa);
        has_symbols = true;
    } else |_| {}
    buf = try .init(gpa, "");
    if (start_at) |p| {
        const full = try absolute(p);
        defer gpa.free(full);
        open(full) catch |err| fail(err);
    }
    startDrafts() catch |err| std.log.warn("控えを用意できません: {}", .{err});
}

fn startDrafts() !void {
    const dir = try drafts.folder(gpa);
    defer gpa.free(dir);
    var b: [64]u8 = undefined;
    keeper = try .init(gpa, dvui.io, dir, try std.fmt.bufPrint(&b, "{d}-{d}", .{ std.os.linux.getpid(), dvui.frameTimeNS() }));
    left_over = drafts.find(gpa, dvui.io, dir, if (start_at == null) null else path);
    if (left_over != null) enter(.restore);
}

fn keepLast() void {
    leaving_now.store(true, .release);
    dvui.refresh(win_ptr, @src(), null);
    for (0..40) |_| {
        if (left_ready.load(.acquire)) return;
        dvui.io.sleep(.fromMilliseconds(10), .awake) catch return;
    }
}

fn keepDraft(force: bool) void {
    const k = if (keeper) |*x| x else return;
    if (!force and !buf.dirty()) {
        if (kept.on) k.drop();
        kept.on = false;
        return;
    }
    if (kept.on and kept.version == buf.version) return;
    const t = dvui.frameTimeNS();
    const gap = 2 * std.time.ns_per_s + @as(i128, buf.text.items.len) * 100;
    if (!force and t - kept.ns < gap) {
        dvui.timer(dvui.parentGet().data().id, @intCast(@divTrunc(gap - (t - kept.ns), std.time.ns_per_us) + 1000));
        return;
    }
    kept.ns = t;
    k.write(.{ .path = path, .form = form, .stamp = stamp }, buf.text.items) catch |err| return std.log.warn("控えを書けません: {}", .{err});
    kept = .{ .version = buf.version, .ns = t, .on = true };
}

fn restore() void {
    var f = left_over orelse return leave();
    left_over = null;
    defer f.deinit();
    if (!std.mem.eql(u8, f.head.path, path)) {
        if (f.head.path.len > 0) open(f.head.path) catch setPath(f.head.path) catch return;
    }
    change(0, buf.text.items.len, f.text, false);
    form = f.head.form;
    stamp = f.head.stamp;
    buf.saved = null;
    keepDraft(true);
    if (kept.on) f.remove();
    leave();
    say("書きかけを戻しました");
}

fn forget() void {
    if (left_over) |*f| {
        f.remove();
        f.deinit();
    }
    left_over = null;
    leave();
}

fn deinit(_: *dvui.Window) void {
    if (keeper) |*k| k.deinit();
    if (left_over) |*f| f.deinit();
    buf.deinit();
    dropWraps();
    wraps.deinit(gpa);
    hits.deinit(gpa);
    preedit.deinit(gpa);
    face_of.deinit(gpa);
    gpa.free(path);
}

fn absolute(p: []const u8) ![]u8 {
    if (std.mem.eql(u8, p, "~") or std.mem.startsWith(u8, p, "~/")) return std.fs.path.resolve(gpa, &.{ homeDir(), p[@min(2, p.len)..] });
    if (std.fs.path.isAbsolute(p)) return std.fs.path.resolve(gpa, &.{p});
    var cwd: [std.fs.max_path_bytes]u8 = undefined;
    const n = try std.process.currentPath(dvui.io, &cwd);
    return std.fs.path.resolve(gpa, &.{ cwd[0..n], p });
}

fn homeDir() []const u8 {
    return if (std.c.getenv("HOME")) |h| std.mem.span(h) else "/";
}

fn say(text: []const u8) void {
    message = text;
    message_bad = false;
}

fn fail(err: anyerror) void {
    message_bad = true;
    message = switch (err) {
        error.AccessDenied, error.PermissionDenied => "権限がありません",
        error.FileNotFound => "その場所がありません",
        error.NotText => "文字のファイルではないので開けません",
        error.NotFile => "ファイルではありません",
        error.StreamTooLong => "大きすぎて開けません(256MB まで)",
        error.CannotConvert => "この文字コードでは書けない文字があります。右下の文字コードを UTF-8 にすると保存できます",
        error.NoConverter => "この文字コードを扱うプログラムがありません",
        error.NoSpaceLeft => "空きが足りません",
        error.ReadOnlyFileSystem => "書き込めない場所です",
        else => "できませんでした",
    };
}

fn setPath(p: []const u8) !void {
    const own = try gpa.dupe(u8, p);
    gpa.free(path);
    path = own;
}

fn open(p: []const u8) !void {
    const got = files.load(gpa, dvui.io, p) catch |err| {
        if (err != error.FileNotFound) return err;
        const parent = std.fs.path.dirname(p) orelse "/";
        var dir = try std.Io.Dir.cwd().openDir(dvui.io, parent, .{});
        dir.close(dvui.io);
        try setPath(p);
        return say("新しいファイル");
    };
    defer gpa.free(got.text);
    const next = try Buffer.init(gpa, got.text);
    buf.deinit();
    buf = next;
    states.clearRetainingCapacity();
    states_for = std.math.maxInt(u64);
    dropWraps();
    form = got.form;
    stamp = got.stamp;
    try setPath(p);
    outside = false;
    cursor = @min(cursor, buf.text.items.len);
    while (cursor > 0 and cursor < buf.text.items.len and buf.text.items[cursor] & 0xc0 == 0x80) cursor -= 1;
    anchor = cursor;
    if (top.line >= buf.lineCount()) top = .{ .line = 0, .row = 0 };
    top.row = 0;
    hits_for.version = std.math.maxInt(u64);
}

fn reload() !void {
    const got = try files.load(gpa, dvui.io, path);
    defer gpa.free(got.text);
    const old = buf.text.items;
    const least = @min(old.len, got.text.len);
    var head: usize = 0;
    while (head < least and old[head] == got.text[head]) head += 1;
    while (head > 0 and ((head < old.len and old[head] & 0xc0 == 0x80) or (head < got.text.len and got.text[head] & 0xc0 == 0x80))) head -= 1;
    var tail: usize = 0;
    while (tail < least - head and old[old.len - 1 - tail] == got.text[got.text.len - 1 - tail]) tail += 1;
    while (tail > 0 and old[old.len - tail] & 0xc0 == 0x80) tail -= 1;
    const at = cursor;
    change(head, old.len - head - tail, got.text[head .. got.text.len - tail], false);
    cursor = @min(at, buf.text.items.len);
    while (cursor > 0 and cursor < buf.text.items.len and buf.text.items[cursor] & 0xc0 == 0x80) cursor -= 1;
    anchor = cursor;
    follow = false;
    form = got.form;
    stamp = got.stamp;
    outside = false;
    buf.markSaved();
}

fn save(force: bool) bool {
    if (path.len == 0) {
        askPath();
        return false;
    }
    if (!force) if (files.stampOf(path)) |there| if (stamp == null or !std.meta.eql(stamp.?, there)) {
        mode = .changed;
        return false;
    };
    keepDraft(true);
    stamp = files.save(gpa, dvui.io, path, buf.text.items, form) catch |err| {
        close_after = false;
        buf.saved = null;
        stamp = files.stampOf(path);
        fail(err);
        return false;
    };
    outside = false;
    buf.markSaved();
    say("保存しました");
    mode = if (mode == .find) .find else .edit;
    focus_text = true;
    if (close_after) quit = true;
    return true;
}

fn askPath() void {
    path_buf = @splat(0);
    const home = homeDir();
    const text = if (path.len == 0)
        std.fmt.bufPrint(path_buf[0 .. path_buf.len - 1], "~/無題.txt", .{}) catch ""
    else if (std.mem.startsWith(u8, path, home) and path.len > home.len and path[home.len] == '/')
        std.fmt.bufPrint(path_buf[0 .. path_buf.len - 1], "~{s}", .{path[home.len..]}) catch ""
    else
        std.fmt.bufPrint(path_buf[0 .. path_buf.len - 1], "{s}", .{path}) catch "";
    _ = text;
    asked_over = 0;
    enter(.save_as);
}

fn saveAs(text: []const u8) void {
    const full = absolute(text) catch |err| return fail(err);
    defer gpa.free(full);
    if (std.mem.eql(u8, full, path)) {
        _ = save(false);
        return;
    }
    const hash = std.hash.Wyhash.hash(0, full);
    if (files.stampOf(full) != null and asked_over != hash) {
        asked_over = hash;
        message = "同じ名前のファイルがあります。もう一度押すと上書きします";
        message_bad = true;
        return;
    }
    const old = gpa.dupe(u8, path) catch return;
    defer gpa.free(old);
    const old_stamp = stamp;
    setPath(full) catch return;
    if (save(true)) return;
    setPath(old) catch {};
    stamp = old_stamp;
}

fn enter(m: Mode) void {
    mode = m;
    message = "";
    focus_field = true;
    if (m != .save_as) close_after = false;
}

fn leave() void {
    mode = .edit;
    close_after = false;
    message = "";
    focus_text = true;
}

fn dropWraps() void {
    var it = wraps.valueIterator();
    while (it.next()) |v| gpa.free(v.*);
    wraps.clearRetainingCapacity();
}

fn rowsOf(line: usize) []const usize {
    if (wraps_for.version != buf.version or wraps_for.cols != grid.cols or wraps.count() > 4000) {
        dropWraps();
        wraps_for = .{ .version = buf.version, .cols = grid.cols };
    }
    if (wraps.get(line)) |r| return r;
    var list: std.ArrayList(usize) = .empty;
    cells.wrap(gpa, buf.line(line), grid.cols, &list) catch return &.{0};
    const own = list.toOwnedSlice(gpa) catch return &.{0};
    wraps.put(gpa, line, own) catch return &.{0};
    return own;
}

fn rewrapLast() void {
    if (wraps_for.version + 1 != buf.version or wraps_for.cols != grid.cols or buf.last.lines) return;
    const line = buf.lineOf(buf.last.at);
    wraps_for.version = buf.version;
    const slot = wraps.getPtr(line) orelse return;
    if (cells.rewrap(gpa, buf.line(line), grid.cols, slot.*, buf.last.at - buf.lineStart(line), buf.last.del, buf.last.ins)) |next| {
        gpa.free(slot.*);
        slot.* = next;
    } else |_| {
        gpa.free(slot.*);
        _ = wraps.remove(line);
    }
}

fn rowText(line: usize, row: usize) struct { from: usize, text: []const u8 } {
    const rows = rowsOf(line);
    const text = buf.line(line);
    const a = rows[row];
    const b = if (row + 1 < rows.len) rows[row + 1] else text.len;
    return .{ .from = buf.lineStart(line) + a, .text = text[a..b] };
}

fn rowOf(at: usize) Row {
    const line = buf.lineOf(at);
    const rows = rowsOf(line);
    const rel = at - buf.lineStart(line);
    var row = rows.len - 1;
    while (row > 0 and rows[row] > rel) row -= 1;
    return .{ .line = line, .row = row };
}

fn colOf(at: usize) usize {
    const r = rowOf(at);
    const t = rowText(r.line, r.row);
    var it: cells.Cells = .{ .text = t.text };
    while (it.next()) |c| if (t.from + c.at >= at) return c.col;
    return it.col;
}

fn atCol(r: Row, col: usize, nearest: bool) usize {
    const t = rowText(r.line, r.row);
    var it: cells.Cells = .{ .text = t.text };
    var last = t.from;
    while (it.next()) |c| {
        if (c.w == 0) continue;
        if (nearest and c.col * 2 + c.w > col * 2 + 1 and c.w > 1 and col >= c.col) return t.from + c.at + (if (col * 2 + 1 >= c.col * 2 + c.w) c.len else 0);
        if (c.col + c.w > col) return t.from + c.at;
        last = t.from + c.at;
    }
    if (r.row + 1 < rowsOf(r.line).len) return last;
    return t.from + t.text.len;
}

fn walk(from: Row, d: isize) Row {
    var r = from;
    var left = d;
    while (left > 0) {
        const n = rowsOf(r.line).len;
        const room: isize = @intCast(n - 1 - r.row);
        if (left <= room) {
            r.row += @intCast(left);
            return r;
        }
        if (r.line + 1 >= buf.lineCount()) {
            r.row = n - 1;
            return r;
        }
        left -= room + 1;
        r = .{ .line = r.line + 1, .row = 0 };
    }
    while (left < 0) {
        const room: isize = @intCast(r.row);
        if (-left <= room) {
            r.row -= @intCast(-left);
            return r;
        }
        if (r.line == 0) return .{ .line = 0, .row = 0 };
        left += room + 1;
        r.line -= 1;
        r.row = rowsOf(r.line).len - 1;
    }
    return r;
}

fn earlier(a: Row, b: Row) bool {
    return a.line < b.line or (a.line == b.line and a.row < b.row);
}

fn showCursor() void {
    const at = rowOf(cursor);
    if (earlier(at, top)) {
        top = at;
    } else if (at.line - top.line > grid.rows or earlier(walk(top, @intCast(grid.rows - 1)), at)) {
        const far = at.line - top.line > grid.rows * 2;
        top = walk(at, -@as(isize, @intCast(if (far) grid.rows / 2 else grid.rows - 1)));
    }
}

fn selection() [2]usize {
    return .{ @min(cursor, anchor), @max(cursor, anchor) };
}

fn now() Mark {
    return .{ .cursor = cursor, .anchor = anchor };
}

fn change(at: usize, del: usize, ins: []const u8, join: bool) void {
    const to = at + ins.len;
    buf.replace(at, del, ins, now(), .{ .cursor = to, .anchor = to }, join) catch return fail(error.OutOfMemory);
    rewrapLast();
    cursor = to;
    anchor = to;
    want_col = null;
    follow = true;
    message = "";
    message_bad = false;
    clampTop();
}

fn clampTop() void {
    if (top.line >= buf.lineCount()) top = .{ .line = buf.lineCount() - 1, .row = 0 };
    top.row = @min(top.row, rowsOf(top.line).len - 1);
}

fn insert(text: []const u8, join: bool) void {
    const s = selection();
    change(s[0], s[1] - s[0], text, join and s[0] == s[1]);
}

fn insertClean(text: []const u8) void {
    if (!std.unicode.utf8ValidateSlice(text)) return;
    const plain = gpa.alloc(u8, text.len) catch return;
    defer gpa.free(plain);
    var n: usize = 0;
    for (text, 0..) |c, i| {
        if (c == '\r') {
            if (i + 1 < text.len and text[i + 1] == '\n') continue;
            plain[n] = '\n';
        } else plain[n] = c;
        n += 1;
    }
    insert(plain[0..n], false);
}

fn cpAt(at: usize) u21 {
    const t = buf.text.items;
    const len = std.unicode.utf8ByteSequenceLength(t[at]) catch return 0xfffd;
    if (at + len > t.len) return 0xfffd;
    return std.unicode.utf8Decode(t[at..][0..len]) catch 0xfffd;
}

fn stepBack(at: usize) usize {
    const joined = cells.clusters.before(buf.text.items[0..at]);
    if (joined > 0) return at - joined;
    var i = at;
    while (i > 0) {
        i -= 1;
        while (i > 0 and buf.text.items[i] & 0xc0 == 0x80) i -= 1;
        if (cells.width(cpAt(i)) > 0) break;
    }
    return i;
}

fn stepOn(at: usize) usize {
    const t = buf.text.items;
    var i = at;
    if (i >= t.len) return t.len;
    const joined = cells.clusters.length(t[i..]);
    if (joined > 0) return i + joined;
    i += std.unicode.utf8ByteSequenceLength(t[i]) catch 1;
    while (i < t.len and t[i] != '\n' and cells.width(cpAt(i)) == 0) i += std.unicode.utf8ByteSequenceLength(t[i]) catch 1;
    return @min(i, t.len);
}

fn wordBack(at: usize) usize {
    var i = at;
    while (i > 0 and cells.kind(cpAt(stepBack(i))) == .space) i = stepBack(i);
    if (i == 0) return 0;
    const k = cells.kind(cpAt(stepBack(i)));
    while (i > 0 and cells.kind(cpAt(stepBack(i))) == k) i = stepBack(i);
    return i;
}

fn wordOn(at: usize) usize {
    const end = buf.text.items.len;
    var i = at;
    if (i < end) {
        const k = cells.kind(cpAt(i));
        while (i < end and cells.kind(cpAt(i)) == k) i = stepOn(i);
        if (k != .space) while (i < end and (cpAt(i) == ' ' or cpAt(i) == '\t')) {
            i = stepOn(i);
        };
    }
    return i;
}

fn moveTo(at: usize, keep: bool) void {
    cursor = at;
    if (!keep) anchor = at;
    want_col = null;
    follow = true;
}

fn moveRows(d: isize, keep: bool) void {
    const from = rowOf(cursor);
    const col = want_col orelse colOf(cursor);
    const to = walk(from, d);
    if (std.meta.eql(from, to)) {
        moveTo(if (d < 0) 0 else buf.text.items.len, keep);
    } else moveTo(atCol(to, col, false), keep);
    want_col = col;
}

fn lineHome() usize {
    const line = buf.lineOf(cursor);
    const from = buf.lineStart(line);
    const t = buf.line(line);
    const lead = for (t, 0..) |c, i| {
        if (c != ' ' and c != '\t') break i;
    } else t.len;
    return if (cursor == from + lead) from else from + lead;
}

fn newline() void {
    const line = buf.lineOf(selection()[0]);
    const t = buf.line(line);
    const reach = selection()[0] - buf.lineStart(line);
    var n: usize = 0;
    while (n < @min(t.len, reach) and (t[n] == ' ' or t[n] == '\t')) n += 1;
    const text = std.mem.concat(dvui.currentWindow().arena(), u8, &.{ "\n", t[0..n] }) catch return;
    insert(text, false);
}

fn indentUnit() []const u8 {
    for (0..@min(buf.lineCount(), 500)) |i| {
        const t = buf.line(i);
        if (t.len == 0) continue;
        if (t[0] == '\t') return "\t";
        var n: usize = 0;
        while (n < t.len and t[n] == ' ') n += 1;
        if (n == 2) return "  ";
        if (n == 4) return "    ";
    }
    return "    ";
}

fn indent(out: bool) void {
    const s = selection();
    const unit = indentUnit();
    const first = buf.lineOf(s[0]);
    const last = buf.lineOf(if (s[1] > s[0]) s[1] - 1 else s[1]);
    if (!out and first == last) return insert(unit, false);
    const arena = dvui.currentWindow().arena();
    var text: std.ArrayList(u8) = .empty;
    for (first..last + 1) |i| {
        var t = buf.line(i);
        if (out) {
            if (t.len > 0 and t[0] == '\t') {
                t = t[1..];
            } else {
                var n: usize = 0;
                while (n < t.len and n < unit.len and t[n] == ' ') n += 1;
                t = t[n..];
            }
        } else if (t.len > 0) text.appendSlice(arena, unit) catch return;
        text.appendSlice(arena, t) catch return;
        if (i < last) text.append(arena, '\n') catch return;
    }
    const from = buf.lineStart(first);
    const len = buf.lineEnd(last) - from;
    if (std.mem.eql(u8, text.items, buf.text.items[from..][0..len])) return;
    const one = first == last;
    const at = cursor;
    change(from, len, text.items, false);
    if (one) moveTo(@max(from, at -| (len - text.items.len)), false) else anchor = from;
}

fn menu(rect: Physical) void {
    const s = selection();
    const some = s[0] != s[1];
    const chosen = tamamo_theme.ui.contextMenu(@src(), rect, &.{
        .{ .text = "コピー", .on = some },
        .{ .text = "切り取り", .on = some },
        .{ .text = "貼り付け", .on = sdl.SDL_HasClipboardText() },
        .{ .text = "全部選ぶ", .on = buf.text.items.len > 0 },
        .{ .text = "元に戻す", .on = buf.done.items.len > 0 },
    }) orelse return;
    switch (chosen) {
        0 => copy(false),
        1 => copy(true),
        2 => paste(false),
        3 => {
            anchor = 0;
            cursor = buf.text.items.len;
            want_col = null;
        },
        else => step(true),
    }
    dvui.refresh(null, @src(), null);
}

fn copy(cut: bool) void {
    var s = selection();
    if (s[0] == s[1]) {
        const line = buf.lineOf(cursor);
        s = .{ buf.lineStart(line), @min(buf.text.items.len, buf.lineEnd(line) + 1) };
        if (s[0] == s[1]) return;
    }
    const z = gpa.dupeSentinel(u8, buf.text.items[s[0]..s[1]], 0) catch return;
    defer gpa.free(z);
    _ = sdl.SDL_SetClipboardText(z.ptr);
    if (cut) change(s[0], s[1] - s[0], "", false);
}

fn paste(primary: bool) void {
    const t = if (primary) sdl.SDL_GetPrimarySelectionText() else sdl.SDL_GetClipboardText();
    if (t == null) return;
    defer sdl.SDL_free(t);
    insertClean(std.mem.span(t));
}

fn fieldText(b: []const u8) []const u8 {
    return std.mem.sliceTo(b, 0);
}

fn sameCase(q: []const u8) bool {
    for (q) |c| if (std.ascii.isUpper(c)) return true;
    return false;
}

fn findAll() void {
    const q = fieldText(&find_buf);
    const hash = std.hash.Wyhash.hash(0, q);
    if (hits_for.version == buf.version and hits_for.hash == hash and hits_for.len == q.len) return;
    hits_for = .{ .version = buf.version, .len = q.len, .hash = hash };
    hits.clearRetainingCapacity();
    if (q.len == 0) return;
    const exact = sameCase(q);
    const t = buf.text.items;
    const a = std.ascii.toLower(q[0]);
    const b = std.ascii.toUpper(q[0]);
    var i: usize = 0;
    while (i + q.len <= t.len) {
        const next = (if (exact or a == b) std.mem.indexOfScalarPos(u8, t, i, q[0]) else std.mem.indexOfAnyPos(u8, t, i, &.{ a, b })) orelse break;
        if (next + q.len > t.len) break;
        const got = t[next..][0..q.len];
        if (if (exact) std.mem.eql(u8, got, q) else std.ascii.eqlIgnoreCase(got, q)) {
            hits.append(gpa, next) catch return;
            i = next + q.len;
        } else i = next + 1;
    }
}

fn hitFrom(at: usize) usize {
    var lo: usize = 0;
    var hi = hits.items.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (hits.items[mid] < at) lo = mid + 1 else hi = mid;
    }
    return lo;
}

fn takeHit(i: usize) void {
    if (hits.items.len == 0) return;
    const at = hits.items[i % hits.items.len];
    anchor = at;
    cursor = at + hits_for.len;
    want_col = null;
    follow = true;
}

fn nextHit(back: bool) void {
    findAll();
    const n = hits.items.len;
    if (n == 0) return;
    const s = selection();
    if (back) takeHit((hitFrom(s[0]) + n - 1) % n) else takeHit(hitFrom(if (s[0] == s[1]) s[0] else s[0] + 1));
}

fn currentHit() ?usize {
    const s = selection();
    if (s[1] - s[0] != hits_for.len or hits_for.len == 0) return null;
    const i = hitFrom(s[0]);
    return if (i < hits.items.len and hits.items[i] == s[0]) i else null;
}

fn replaceOne() void {
    findAll();
    if (currentHit() != null) insert(fieldText(&with_buf), false);
    nextHit(false);
}

fn replaceAll() void {
    findAll();
    const n = hits.items.len;
    if (n == 0) return;
    const with = fieldText(&with_buf);
    const from = hits.items[0];
    const end = hits.items[n - 1] + hits_for.len;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    var at = from;
    for (hits.items) |h| {
        text.appendSlice(gpa, buf.text.items[at..h]) catch return;
        text.appendSlice(gpa, with) catch return;
        at = h + hits_for.len;
    }
    change(from, end - from, text.items, false);
    say(std.fmt.bufPrint(&said_buf, "{d} か所を置き換えました", .{n}) catch "置き換えました");
}
var said_buf: [96]u8 = undefined;

fn title() void {
    const name = if (path.len == 0) "無題" else std.fs.path.basename(path);
    const hash = std.hash.Wyhash.hash(@intFromBool(buf.dirty()), name);
    if (hash == shown_title) return;
    shown_title = hash;
    const z = std.fmt.allocPrintSentinel(gpa, "{s}{s}", .{ if (buf.dirty()) "● " else "", name }, 0) catch return;
    defer gpa.free(z);
    var n: c_int = 0;
    const list = sdl.SDL_GetWindows(&n) orelse return;
    defer sdl.SDL_free(@ptrCast(list));
    if (n > 0) _ = sdl.SDL_SetWindowTitle(list[0], z.ptr);
}

fn lookOutside() void {
    const t = dvui.frameTimeNS();
    if (path.len == 0 or t - checked_ns < std.time.ns_per_s) return;
    checked_ns = t;
    const s = stamp orelse return;
    const n = files.stampOf(path) orelse {
        buf.saved = null;
        stamp = null;
        outside = false;
        message = "ファイルが消えました。保存すると作り直します";
        message_bad = true;
        return;
    };
    outside = !std.meta.eql(s, n);
    if (!outside or buf.dirty() or mode == .restore) return;
    reload() catch |err| return fail(err);
    say("ほかで変更されたので、読み直しました");
}

fn saveAndClose() void {
    close_after = true;
    _ = save(false);
}

fn askClose() void {
    if (!buf.dirty()) {
        quit = true;
        return;
    }
    enter(.closing);
    dvui.focusWidget(null, null, null);
}

fn frame() !dvui.App.Result {
    _ = tamamo_theme.follow();
    if (leaving_now.load(.acquire) and !left_ready.load(.acquire)) {
        if (buf.dirty()) keepDraft(true);
        left_ready.store(true, .release);
    }
    for (dvui.events()) |*e| {
        const leaving = switch (e.evt) {
            .window => |w| w.action == .close,
            .app => |a| a.action == .quit,
            else => false,
        };
        if (!leaving or !buf.dirty()) continue;
        e.handled = true;
        askClose();
    }
    lookOutside();
    {
        var all = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .background = true, .style = .window });
        defer all.deinit();
        globalKeys();
        bar();
        statusBar();
        try textArea();
    }
    title();
    keepDraft(false);
    return if (quit) .close else .ok;
}

fn globalKeys() void {
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .key) continue;
        const ke = e.evt.key;
        if (ke.action == .up) continue;
        if (preedit.items.len > 0) continue;
        const shift = ke.mod.shift();
        if (ke.code == .escape and mode != .edit) {
            e.handled = true;
            leave();
            continue;
        }
        if (mode == .closing and ke.action == .down and (ke.code == .enter or ke.code == .kp_enter) and dvui.focusedWidgetId() == null) {
            e.handled = true;
            saveAndClose();
            continue;
        }
        if (ke.code == .f3) {
            e.handled = true;
            nextHit(shift);
            continue;
        }
        if (!ke.mod.control() or ke.mod.alt()) continue;
        switch (ke.code) {
            .s => if (shift) askPath() else {
                _ = save(false);
            },
            .f, .h => openFind(),
            .g => {
                line_buf = @splat(0);
                enter(.line);
            },
            .n => newWindow(),
            .q, .w => askClose(),
            .equal, .semicolon, .kp_add => font_size = @min(40, font_size + 1),
            .minus, .kp_subtract => font_size = @max(8, font_size - 1),
            .zero, .kp_0 => font_size = default_font,
            else => continue,
        }
        e.handled = true;
        dvui.refresh(null, @src(), null);
    }
}

fn openFind() void {
    const s = selection();
    if (s[1] > s[0] and s[1] - s[0] < find_buf.len and std.mem.indexOfScalar(u8, buf.text.items[s[0]..s[1]], '\n') == null) {
        find_buf = @splat(0);
        @memcpy(find_buf[0 .. s[1] - s[0]], buf.text.items[s[0]..s[1]]);
    }
    enter(.find);
}

fn newWindow() void {
    const child = std.process.spawn(dvui.io, .{ .argv = &.{"/proc/self/exe"}, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch return;
    (std.Thread.spawn(.{}, reap, .{child}) catch return).detach();
}

fn reap(child: std.process.Child) void {
    var c = child;
    _ = c.wait(dvui.io) catch {};
}

const Field = struct { changed: bool, entered: bool };

fn field(src: std.builtin.SourceLocation, b: []u8, hint: []const u8, w: f32, first: bool, part: ?[2]usize) Field {
    var te = dvui.textEntry(src, .{ .text = .{ .buffer = b[0 .. b.len - 1] }, .placeholder = hint }, .{ .gravity_y = 0.5, .min_size_content = .{ .w = w, .h = dvui.themeGet().font_body.lineHeight() }, .max_size_content = .{ .w = w, .h = 100 } });
    defer te.deinit();
    if (first and focus_field) {
        focus_field = false;
        dvui.focusWidget(te.data().id, null, null);
        const p = part orelse [2]usize{ 0, te.len };
        te.textLayout.selection.start = p[0];
        te.textLayout.selection.end = p[1];
        te.textLayout.selection.cursor = te.textLayout.selection.end;
    }
    return .{ .changed = te.text_changed, .entered = te.enter_pressed };
}

fn icon(src: std.builtin.SourceLocation, name: []const u8, svg: []const u8) bool {
    return dvui.buttonIcon(src, name, svg, .{ .draw_focus = false }, .{}, .{ .gravity_y = 0.5, .min_size_content = .all(16), .padding = .all(theme.space.part + 3), .margin = .{ .x = 2, .w = 2 }, .corners = .all(theme.radius.part), .tab_index = 0 });
}

fn button(src: std.builtin.SourceLocation, text: []const u8, main_one: bool) bool {
    return dvui.button(src, text, .{ .draw_focus = false }, .{ .gravity_y = 0.5, .style = if (main_one) .highlight else .control });
}

fn label(src: std.builtin.SourceLocation, text: []const u8) void {
    dvui.labelNoFmt(src, text, .{}, .{ .gravity_y = 0.5 });
}

fn bar() void {
    if (mode == .edit) return;
    var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .id_extra = @backingInt(mode), .expand = .horizontal, .padding = .all(theme.space.part + 2) });
    defer row.deinit();
    const notice: []const u8 = switch (mode) {
        .closing => "保存していない変更があります",
        .changed => "開いたあとに、ほかで変更されています",
        .restore => "前に、保存しないまま終わった文があります",
        else => "",
    };
    if (notice.len > 0) dvui.labelNoFmt(@src(), notice, .{}, .{ .margin = .all(4) });
    var group = dvui.box(@src(), .{ .dir = .horizontal }, .{});
    defer group.deinit();
    switch (mode) {
        .edit => {},
        .find => {
            const w = std.math.clamp((dvui.windowRect().w - 460) / 2, 60, 220);
            const f = field(@src(), &find_buf, "探す", w, true, null);
            findAll();
            if (f.changed) {
                anchor = selection()[0];
                cursor = anchor;
                if (hits.items.len > 0) takeHit(hitFrom(cursor));
            } else if (f.entered) nextHit(sdl.SDL_GetModState() & sdl.SDL_KMOD_SHIFT != 0);
            if (icon(@src(), "前", entypo.chevron_up)) nextHit(true);
            if (icon(@src(), "次", entypo.chevron_down)) nextHit(false);
            const r = field(@src(), &with_buf, "置き換える文字", w, false, null);
            if (button(@src(), "置き換える", false) or r.entered) replaceOne();
            if (button(@src(), "全部", false)) replaceAll();
            var b: [48]u8 = undefined;
            const n = hits.items.len;
            label(@src(), if (hits_for.len == 0) "" else if (n == 0) "見つかりません" else if (currentHit()) |i| std.fmt.bufPrint(&b, "{d} / {d}", .{ i + 1, n }) catch "" else std.fmt.bufPrint(&b, "{d} か所", .{n}) catch "");
        },
        .line => {
            label(@src(), "行の番号");
            const f = field(@src(), &line_buf, "", 100, true, null);
            if (button(@src(), "移る", true) or f.entered) {
                const n = std.fmt.parseInt(usize, std.mem.trim(u8, fieldText(&line_buf), " "), 10) catch return leave();
                leave();
                moveTo(buf.lineStart(std.math.clamp(n, 1, buf.lineCount()) - 1), false);
            }
        },
        .save_as => {
            label(@src(), "保存する場所");
            const text = fieldText(&path_buf);
            const f = field(@src(), &path_buf, "", std.math.clamp(dvui.windowRect().w - 330, 120, 420), true, .{ text.len - std.fs.path.basename(text).len, text.len - std.fs.path.extension(text).len });
            if (f.changed) asked_over = 0;
            const go = button(@src(), if (asked_over != 0) "上書きする" else "保存", true) or f.entered;
            if (go and fieldText(&path_buf).len > 0) saveAs(fieldText(&path_buf));
        },
        .closing => {
            if (button(@src(), "保存して閉じる", true)) saveAndClose();
            if (button(@src(), "保存しないで閉じる", false)) quit = true;
        },
        .changed => {
            if (button(@src(), "上書きする", true)) _ = save(true);
            if (button(@src(), "変更を捨てて読み直す", false)) {
                close_after = false;
                if (reload()) {
                    leave();
                    say("読み直しました");
                } else |err| fail(err);
            }
        },
        .restore => {
            if (button(@src(), "戻す", true)) return restore();
            if (tamamo_theme.ui.pressTwice(@src(), "", "捨てる", "もう一度押すと捨てる", .{ .gravity_y = 0.5 })) return forget();
        },
    }
    if (icon(@src(), if (mode == .find or mode == .line) "閉じる" else if (mode == .restore) "あとで" else "やめる", entypo.cross)) leave();
}

fn statusBar() void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .gravity_y = 1, .padding = .{ .x = 10, .y = 2, .w = 6, .h = 2 } });
    defer row.deinit();
    const small = tamamo_theme.ui.small();
    const flat: dvui.Options = .{ .gravity_x = 1, .gravity_y = 0.5, .font = small, .background = false, .padding = .{ .x = 8, .y = 3, .w = 8, .h = 3 }, .margin = .{} };
    if (dvui.button(@src(), form.code.label(), .{ .draw_focus = false }, flat)) {
        form.code = if (form.code == .utf8) .sjis else .utf8;
        touched();
    }
    if (dvui.button(@src(), if (mixed()) "LF と CRLF" else if (form.crlf) "CRLF" else "LF", .{ .draw_focus = false }, flat)) {
        if (mixed()) {
            if (files.joinBreaks(gpa, buf.text.items)) |plain| {
                defer gpa.free(plain);
                change(0, buf.text.items.len, plain, false);
            } else |err| fail(err);
        } else form.crlf = !form.crlf;
        touched();
    }
    var b: [64]u8 = undefined;
    const line = buf.lineOf(cursor);
    const count = std.unicode.utf8CountCodepoints(buf.text.items[buf.lineStart(line)..cursor]) catch 0;
    const s = selection();
    const chars = if (s[1] > s[0]) std.unicode.utf8CountCodepoints(buf.text.items[s[0]..s[1]]) catch 0 else 0;
    const place = if (chars > 0) std.fmt.bufPrint(&b, "{d} 文字を選択", .{chars}) catch "" else std.fmt.bufPrint(&b, "{d} 行 {d} 文字目", .{ line + 1, count + 1 }) catch "";
    dvui.labelNoFmt(@src(), place, .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .font = small });
    if (message.len > 0) {
        dvui.labelNoFmt(@src(), message, .{}, .{ .gravity_y = 0.5, .font = small, .style = if (message_bad) .err else .window, .background = message_bad, .corners = .all(theme.radius.part), .padding = .{ .x = 6, .y = 2, .w = 6, .h = 2 } });
    } else if (outside) {
        dvui.labelNoFmt(@src(), "ほかで変更されています", .{}, .{ .gravity_y = 0.5, .font = small, .style = .err, .background = true, .corners = .all(theme.radius.part), .padding = .{ .x = 6, .y = 2, .w = 6, .h = 2 } });
    } else dvui.labelNoFmt(@src(), if (path.len == 0) "無題" else dvui.toUtf8(dvui.currentWindow().arena(), path) catch "", .{}, .{ .gravity_y = 0.5, .font = small });
}

var mixed_for: struct { version: u64 = std.math.maxInt(u64), yes: bool = false } = .{};

fn mixed() bool {
    if (!form.mixed) return false;
    if (mixed_for.version != buf.version) mixed_for = .{ .version = buf.version, .yes = std.mem.indexOf(u8, buf.text.items, "\r\n") != null };
    return mixed_for.yes;
}

fn touched() void {
    buf.saved = null;
    message = "";
}

const Face = enum(u8) { mono, cjk, symbols };
var face_of: std.AutoHashMapUnmanaged(u32, Face) = .empty;

const Fonts = struct {
    list: [3]dvui.Font,
    entries: [3]*dvui.Font.Cache.Entry,
    scale: f32,

    fn init(size: f32, scale: f32) !Fonts {
        const mono: dvui.Font = .find(.{ .family = mono_family, .size = size });
        var self: Fonts = .{ .list = .{ mono, mono.withFamily(theme.font_family).withSize(size * 1.12), if (has_symbols) mono.withFamily(symbol_family) else mono }, .entries = undefined, .scale = scale };
        for (self.list) |f| _ = try dvui.fontCacheGet(f.withSize(f.size * scale));
        for (self.list, &self.entries) |f, *e| e.* = try dvui.fontCacheGet(f.withSize(f.size * scale));
        return self;
    }

    fn face(self: *const Fonts, cp: u21) Face {
        if (cp < 0x80 or cp >= 0x1F000 and cp < 0x1FB00) return .mono;
        if (face_of.get(cp)) |f| return f;
        const found: Face = for ([_]Face{ .mono, .cjk, .symbols }) |f| {
            if (dvui.c.FT_Get_Char_Index(self.entries[@backingInt(f)].face, cp) != 0) break f;
        } else .mono;
        face_of.put(gpa, cp, found) catch {};
        return found;
    }

    fn advance(self: *const Fonts, f: Face, cp: u21) f32 {
        const gi = self.entries[@backingInt(f)].glyphInfoGetOrReplacement(dvui.currentWindow().gpa, cp) catch return 0;
        return gi.advance;
    }

    fn draw(self: *const Fonts, f: Face, str: []const u8, r: Physical, fg: dvui.Color) !void {
        const entry = self.entries[@backingInt(f)];
        try dvui.renderText(.{
            .font = self.list[@backingInt(f)],
            .text = str,
            .rs = .{ .r = r, .s = self.scale },
            .p = .{ .x = r.x, .y = r.y + @round((r.h - entry.height) / 2) },
            .color = fg,
            .kerning = false,
        });
    }
};

fn textArea() !void {
    var box = dvui.box(@src(), .{}, .{ .expand = .both, .background = true, .color_fill = .{ .color = theme.bg }, .padding = .{ .y = 4 }, .corners = .all(0) });
    defer box.deinit();
    const wd = box.data();
    dvui.tabIndexSet(wd.id, null, null);
    if (focus_text or mode == .edit and !tamamo_theme.ui.menu_open and dvui.focusedWidgetId() != wd.id) {
        focus_text = false;
        dvui.focusWidget(wd.id, null, null);
    }
    const focused = dvui.focusedWidgetId() == wd.id and sdl.SDL_GetKeyboardFocus() != null;
    const mono: dvui.Font = .find(.{ .family = mono_family, .size = font_size });
    const rs = wd.contentRectScale();
    const m = mono.textSize("MMMMMMMMMM");
    const cw = @max(1, m.w * rs.s / 10);
    const ch = @max(1, @round(m.h * rs.s * 1.15));
    var digits: f32 = 3;
    var n = buf.lineCount();
    while (n >= 1000) : (n /= 10) digits += 1;
    const gutter = @round(cw * (digits + 2));
    const bar_w = 10 * rs.s;
    const keep_cols = grid.cols;
    grid = .{
        .x = @round(rs.r.x),
        .y = @round(rs.r.y),
        .w = cw,
        .h = ch,
        .gutter = gutter,
        .cols = @intFromFloat(std.math.clamp(@floor((rs.r.w - gutter - bar_w) / cw), 8, 4000)),
        .rows = @intFromFloat(std.math.clamp(@floor(rs.r.h / ch), 1, 2000)),
    };
    if (keep_cols != grid.cols) top.row = @min(top.row, rowsOf(top.line).len - 1);
    for (dvui.events()) |*e| {
        if (e.evt == .key) held = e.evt.key.mod;
        if (!dvui.eventMatchSimple(e, wd)) continue;
        if (mode == .closing and (e.evt == .key or e.evt == .text)) continue;
        switch (e.evt) {
            .key => |ke| if (ke.action != .up and preedit.items.len == 0) {
                if (key(ke)) e.handle(@src(), wd);
            },
            .text => |te| {
                e.handle(@src(), wd);
                typed(te);
            },
            .mouse => |me| mouse(wd, e, me),
            else => {},
        }
    }
    menu(rs.r);
    top.line = @min(top.line, buf.lineCount() - 1);
    top.row = @min(top.row, rowsOf(top.line).len - 1);
    if (follow) {
        follow = false;
        showCursor();
    }
    const old = dvui.clip(rs.r);
    defer dvui.clipSet(old);
    const fonts: Fonts = try .init(font_size, rs.s);
    try draw(&fonts, focused);
    scrollMark(rs);
}

fn typed(te: dvui.Event.Text) void {
    switch (te.action) {
        .value => |v| {
            preedit.clearRetainingCapacity();
            if (v.selected) {
                preedit.appendSlice(gpa, v.txt) catch {};
                follow = true;
            } else if (!held.control() and !held.command()) insert(v.txt, true);
        },
        .selection => {},
    }
}

fn key(ke: dvui.Event.Key) bool {
    const shift = ke.mod.shift();
    const ctrl = ke.mod.control();
    const s = selection();
    const some = s[1] > s[0];
    const page: isize = @intCast(@max(1, grid.rows -| 2));
    if (ke.mod.alt() or ke.mod.command()) return false;
    if (ctrl) {
        switch (ke.code) {
            .a => {
                anchor = 0;
                cursor = buf.text.items.len;
            },
            .c => copy(false),
            .x => copy(true),
            .v => paste(false),
            .z => step(!shift),
            .y => step(false),
            .left => moveTo(wordBack(cursor), shift),
            .right => moveTo(wordOn(cursor), shift),
            .home => moveTo(0, shift),
            .end => moveTo(buf.text.items.len, shift),
            .up => top = walk(top, -1),
            .down => top = walk(top, 1),
            .backspace => if (some) insert("", false) else change(wordBack(cursor), cursor - wordBack(cursor), "", false),
            .delete => if (some) insert("", false) else change(cursor, wordOn(cursor) - cursor, "", false),
            else => return false,
        }
        dvui.refresh(null, @src(), null);
        return true;
    }
    switch (ke.code) {
        .left => moveTo(if (some and !shift) s[0] else stepBack(cursor), shift),
        .right => moveTo(if (some and !shift) s[1] else stepOn(cursor), shift),
        .up => moveRows(-1, shift),
        .down => moveRows(1, shift),
        .page_up => {
            top = walk(top, -page);
            moveRows(-page, shift);
        },
        .page_down => {
            top = walk(top, page);
            moveRows(page, shift);
        },
        .home => moveTo(lineHome(), shift),
        .end => moveTo(buf.lineEnd(buf.lineOf(cursor)), shift),
        .enter, .kp_enter => newline(),
        .tab => indent(shift),
        .backspace => if (some) insert("", false) else {
            const to = stepBack(cursor);
            change(to, cursor - to, "", true);
        },
        .delete => if (shift) copy(true) else if (some) insert("", false) else change(cursor, stepOn(cursor) - cursor, "", false),
        .insert => if (shift) paste(false) else return false,
        else => return false,
    }
    dvui.refresh(null, @src(), null);
    return true;
}

fn step(back: bool) void {
    const got = (if (back) buf.undo() else buf.redo()) catch return fail(error.OutOfMemory);
    const m = got orelse return;
    rewrapLast();
    cursor = m.cursor;
    anchor = m.anchor;
    want_col = null;
    follow = true;
    clampTop();
}

fn placeAt(p: dvui.Point.Physical) usize {
    const y = @floor((p.y - grid.y) / grid.h);
    const r = walk(top, @intFromFloat(std.math.clamp(y, -3, @as(f32, @floatFromInt(grid.rows + 3)))));
    const x = (p.x - grid.x - grid.gutter) / grid.w;
    if (x <= 0) return rowText(r.line, r.row).from;
    const half = @floor(x);
    const at = atCol(r, @intFromFloat(half), true);
    return if (x - half > 0.5 and at < buf.lineEnd(r.line) and cells.width(cpAt(at)) == 1) stepOn(at) else at;
}

fn mouse(wd: *dvui.WidgetData, e: *dvui.Event, me: dvui.Event.Mouse) void {
    switch (me.action) {
        .focus => {
            e.handle(@src(), wd);
            dvui.focusWidget(wd.id, null, e.num);
        },
        .press => {
            if (me.button == .right) {
                const at = placeAt(me.p);
                const s = selection();
                if (at < s[0] or at >= s[1]) moveTo(at, false);
                return;
            }
            if (me.button != .left and me.button != .middle) return;
            e.handle(@src(), wd);
            const at = placeAt(me.p);
            if (me.button == .middle) {
                moveTo(at, false);
                return paste(true);
            }
            dvui.captureMouse(wd, e.num);
            const t = dvui.frameTimeNS();
            clicks = if (last_click.at == at and t - last_click.ns < 400 * std.time.ns_per_ms) clicks % 3 + 1 else 1;
            last_click = .{ .at = at, .ns = t };
            const line = buf.lineOf(at);
            if (me.p.x < grid.x + grid.gutter or clicks == 3) {
                anchor = buf.lineStart(line);
                cursor = @min(buf.text.items.len, buf.lineEnd(line) + 1);
                want_col = null;
            } else if (clicks == 2 and at < buf.lineEnd(line)) {
                const k = cells.kind(cpAt(at));
                var a = at;
                var b = at;
                while (a > buf.lineStart(line) and cells.kind(cpAt(stepBack(a))) == k) a = stepBack(a);
                while (b < buf.lineEnd(line) and cells.kind(cpAt(b)) == k) b = stepOn(b);
                anchor = a;
                cursor = b;
                want_col = null;
            } else {
                moveTo(at, me.mod.shift());
                dragging = true;
            }
            dvui.refresh(null, @src(), wd.id);
        },
        .motion => {
            if (!dvui.captured(wd.id) or !dragging) return;
            e.handle(@src(), wd);
            moveTo(placeAt(me.p), true);
            dvui.refresh(null, @src(), wd.id);
        },
        .release => {
            if (!dvui.captured(wd.id)) return;
            e.handle(@src(), wd);
            dvui.captureMouse(null, e.num);
            dragging = false;
            const s = selection();
            if (s[1] == s[0]) return;
            const z = gpa.dupeSentinel(u8, buf.text.items[s[0]..s[1]], 0) catch return;
            defer gpa.free(z);
            _ = sdl.SDL_SetPrimarySelectionText(z.ptr);
        },
        .wheel_y => |dy| {
            e.handle(@src(), wd);
            if (me.mod.control()) {
                font_size = std.math.clamp(font_size + @as(f32, if (dy > 0) 1 else -1), 8, 40);
                return;
            }
            wheel_rest += dy / @max(1, grid.h);
            const lines: isize = @intFromFloat(@trunc(wheel_rest));
            wheel_rest -= @floatFromInt(lines);
            top = walk(top, -lines);
            dvui.refresh(null, @src(), wd.id);
        },
        .position => dvui.cursorSet(.ibeam),
        else => {},
    }
}

fn spot(row: usize, col: usize, n: usize) Physical {
    const x = @round(@as(f32, @floatFromInt(col)) * grid.w);
    return .{ .x = grid.x + grid.gutter + x, .y = grid.y + @as(f32, @floatFromInt(row)) * grid.h, .w = @round(@as(f32, @floatFromInt(col + n)) * grid.w) - x, .h = grid.h };
}

fn shade(row: usize, text: []const u8, from: usize, a: usize, b: usize, c: dvui.Color) void {
    if (b <= from or a > from + text.len or a == b) return;
    var it: cells.Cells = .{ .text = text };
    var x0: ?usize = null;
    var x1: usize = 0;
    while (it.next()) |cell| {
        const at = from + cell.at;
        if (at < a or at >= b) continue;
        if (x0 == null) x0 = cell.col;
        x1 = cell.col + cell.w;
    }
    if (b > from + text.len and from + text.len >= a and from + text.len < buf.text.items.len and buf.text.items[from + text.len] == '\n') {
        if (x0 == null) x0 = it.col;
        x1 = it.col + 1;
    }
    if (x0) |x| spot(row, x, x1 - x).fill(.{}, .{ .color = .{ .color = c } });
}

const max_colored = 64 << 20;
const max_colored_line = 20000;
var lang: ?*const syntax.Lang = null;
var states: std.ArrayList(syntax.State) = .empty;
var states_for: u64 = 0;

fn pickLang() void {
    const next = if (buf.text.items.len > max_colored) null else syntax.of(path, buf.line(0));
    if (next != lang) states.clearRetainingCapacity();
    lang = next;
    if (states_for == buf.version) return;
    const keep = if (states_for +% 1 == buf.version) buf.lineOf(@min(buf.last.at, buf.text.items.len)) + 1 else 0;
    states.shrinkRetainingCapacity(@min(states.items.len, keep));
    states_for = buf.version;
}

fn stateAt(line: usize) syntax.State {
    const l = lang orelse return 0;
    if (states.items.len == 0) states.append(gpa, 0) catch return 0;
    while (states.items.len <= line) {
        const i = states.items.len - 1;
        states.append(gpa, syntax.scan(l, buf.line(i), states.items[i], null)) catch return 0;
    }
    return states.items[line];
}

fn colorsOf(arena: std.mem.Allocator, line: usize) ?[]const syntax.Kind {
    const l = lang orelse return null;
    const text = buf.line(line);
    if (text.len > max_colored_line) return null;
    const out = arena.alloc(syntax.Kind, text.len) catch return null;
    _ = syntax.scan(l, text, stateAt(line), out);
    return out;
}

fn inkOf(kind: syntax.Kind) dvui.Color {
    return switch (kind) {
        .plain => theme.text,
        .comment => theme.text_disabled,
        .string => theme.code.string,
        .number => theme.code.number,
        .keyword, .heading => theme.accent,
        .type => theme.code.type,
        .call => theme.code.call,
    };
}

fn draw(fonts: *const Fonts, focused: bool) !void {
    const arena = dvui.currentWindow().arena();
    const line_w = @max(1, @round(fonts.scale));
    var r = top;
    const Shown = struct { r: Row, from: usize, text: []const u8 };
    var shown: std.ArrayList(Shown) = .empty;
    for (0..grid.rows + 1) |_| {
        const t = rowText(r.line, r.row);
        try shown.append(arena, .{ .r = r, .from = t.from, .text = try arena.dupe(u8, t.text) });
        const next = walk(r, 1);
        if (std.meta.eql(next, r)) break;
        r = next;
    }
    for (shown.items) |v| {
        var it: cells.Cells = .{ .text = v.text };
        while (it.next()) |c| if (c.cp >= 0x80) {
            _ = fonts.advance(fonts.face(c.cp), c.cp);
        };
    }
    {
        var it = (std.unicode.Utf8View.init(preedit.items) catch return).iterator();
        while (it.nextCodepoint()) |cp| _ = fonts.advance(fonts.face(cp), cp);
    }
    const here = rowOf(cursor);
    const s = selection();
    if (mode == .find) findAll();
    pickLang();
    var inked: ?usize = null;
    var inks: ?[]const syntax.Kind = null;
    for (shown.items, 0..) |v, y| {
        const now_line = v.r.line == here.line;
        if (now_line and s[0] == s[1]) (Physical{ .x = grid.x, .y = spot(y, 0, 1).y, .w = grid.gutter + grid.w * @as(f32, @floatFromInt(grid.cols + 2)), .h = grid.h }).fill(.{}, .{ .color = .{ .color = theme.item.opacity(0.45) } });
        if (v.r.row == 0) {
            const num = try std.fmt.allocPrint(arena, "{d}", .{v.r.line + 1});
            const w = grid.w * @as(f32, @floatFromInt(num.len));
            try fonts.draw(.mono, num, .{ .x = grid.x + grid.gutter - grid.w - w, .y = spot(y, 0, 1).y, .w = w, .h = grid.h }, if (now_line) theme.text else theme.text_disabled);
        }
        if (mode == .find and hits_for.len > 0) {
            var i = hitFrom(v.from -| hits_for.len);
            while (i < hits.items.len and hits.items[i] <= v.from + v.text.len) : (i += 1) {
                shade(y, v.text, v.from, hits.items[i], hits.items[i] + hits_for.len, theme.hit.opacity(0.35));
            }
        }
        if (s[1] > s[0]) shade(y, v.text, v.from, s[0], s[1], theme.accent.opacity(0.4));
        if (inked != v.r.line) {
            inked = v.r.line;
            inks = colorsOf(arena, v.r.line);
        }
        const skip = v.from - buf.lineStart(v.r.line);
        try drawRow(fonts, arena, v.text, y, if (inks) |k| k[skip..][0..v.text.len] else null);
    }
    if (earlier(here, top)) return;
    const y = for (shown.items, 0..) |v, i| {
        if (std.meta.eql(v.r, here)) break i;
    } else return;
    var at = spot(y, @min(colOf(cursor), grid.cols), 1);
    if (preedit.items.len > 0) at.x += try drawPreedit(fonts, at, line_w);
    if (focused) dvui.wantTextInput(at.toNatural());
    (Physical{ .x = at.x, .y = at.y + line_w, .w = 2 * line_w, .h = at.h - 2 * line_w }).fill(.{}, .{ .color = .{ .color = if (focused) theme.accent else theme.accent.opacity(0.4) } });
}

fn drawRow(fonts: *const Fonts, arena: std.mem.Allocator, text: []const u8, y: usize, inks: ?[]const syntax.Kind) !void {
    var it: cells.Cells = .{ .text = text };
    var run: std.ArrayList(u8) = .empty;
    var run_col: usize = 0;
    var ink = theme.text;
    while (it.next()) |c| {
        const next_ink = if (inks) |k| inkOf(k[c.at]) else theme.text;
        if (run.items.len > 0 and c.cp != ' ' and !std.meta.eql(next_ink, ink)) {
            try fonts.draw(.mono, run.items, spot(y, run_col, run.items.len), ink);
            run = .empty;
        }
        if (c.cp != ' ') ink = next_ink;
        if (c.cp > 0x20 and c.cp < 0x7f or c.cp == ' ' and run.items.len > 0) {
            if (run.items.len == 0) run_col = c.col;
            try run.append(arena, @intCast(c.cp));
            continue;
        }
        if (run.items.len > 0) {
            try fonts.draw(.mono, run.items, spot(y, run_col, run.items.len), ink);
            run = .empty;
        }
        if (c.cp == ' ' or c.cp == '\t') continue;
        if (c.cp < 0x20 or c.cp == 0x7f) {
            spot(y, c.col, 1).insetAll(2).fill(.{}, .{ .color = .{ .color = theme.err_tint } });
            continue;
        }
        if (c.cp == 0x3000) {
            spot(y, c.col, 2).insetAll(grid.w * 0.35).stroke(.{}, .{ .thickness = 1, .color = .{ .color = theme.text.opacity(0.2) }, .closed = true });
            continue;
        }
        try glyph(fonts, text[c.at..][0..c.len], c.cp, spot(y, if (c.w == 0) c.col -| 1 else c.col, @max(1, c.w)), ink);
    }
    if (run.items.len > 0) try fonts.draw(.mono, run.items, spot(y, run_col, run.items.len), ink);
}

fn glyph(fonts: *const Fonts, str: []const u8, cp: u21, r: Physical, fg: dvui.Color) !void {
    const f = fonts.face(cp);
    var box = r;
    if (cells.width(cp) == 2) box.x += @round((r.w - fonts.advance(f, cp)) / 2);
    try fonts.draw(f, str, box, fg);
}

fn drawPreedit(fonts: *const Fonts, at: Physical, line_w: f32) !f32 {
    var it: cells.Cells = .{ .text = preedit.items };
    while (it.next()) |_| {}
    const total = @as(f32, @floatFromInt(it.col)) * grid.w;
    var r = at;
    r.w = total;
    const right = grid.x + grid.gutter + grid.w * @as(f32, @floatFromInt(grid.cols));
    const shift = @min(0, right - (r.x + r.w));
    r.x = @max(grid.x, r.x + shift);
    r.fill(.{}, .{ .color = .{ .color = theme.item } });
    (Physical{ .x = r.x, .y = r.y + r.h - 2 * line_w, .w = r.w, .h = 2 * line_w }).fill(.{}, .{ .color = .{ .color = theme.accent } });
    it = .{ .text = preedit.items };
    while (it.next()) |c| try glyph(fonts, preedit.items[c.at..][0..c.len], c.cp, .{ .x = r.x + @as(f32, @floatFromInt(c.col)) * grid.w, .y = r.y, .w = @as(f32, @floatFromInt(c.w)) * grid.w, .h = r.h }, theme.text);
    return r.x + total - at.x;
}

fn scrollMark(rs: dvui.RectScale) void {
    const lines: f32 = @floatFromInt(buf.lineCount());
    const rows: f32 = @floatFromInt(grid.rows);
    if (lines <= rows) return;
    const h = @max(24 * rs.s, rs.r.h * rows / (lines + rows));
    const y = @min(1, @as(f32, @floatFromInt(top.line)) / lines) * (rs.r.h - h);
    const w = 5 * rs.s;
    (Physical{ .x = rs.r.x + rs.r.w - w - 2, .y = rs.r.y + y, .w = w, .h = h }).fill(.all(w / 2), .{ .color = .{ .color = theme.text_disabled } });
}

test {
    _ = buffers;
    _ = files;
    _ = drafts;
    _ = cells;
}
