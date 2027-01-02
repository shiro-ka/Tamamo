const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const config = @import("tamamo_config");
const userdirs = @import("userdirs.zig");
const fileops = @import("fileops.zig");
const archive = @import("archive.zig");
const apps = @import("apps.zig");
const desktop_entry = @import("tamamo_entry");
const thumbs = @import("thumbs.zig");
const clip = @import("clip.zig");
const away = @import("away.zig");
const portal = @import("portal.zig");
const moving = @import("transfer.zig");
const look = @import("tamamo_look");
const hud = @import("parts.zig");
const kit = look.kit;

pub const dvui_app: dvui.App = .{
    .config = .{ .options = .{
        .size = .{ .w = 1080, .h = 700 },
        .transparent = true,
        .hidden = true,
        .title = "Tamamo Files",
        .org = "shiro-ka",
        .app = "tamamo-files",
    } },
    .initFn = init,
    .frameFn = frame,
    .deinitFn = deinit,
};
pub fn main(main_init: std.process.Init) !u8 {
    var args = try main_init.minimal.args.iterateAllocator(main_init.gpa);
    defer args.deinit();
    _ = args.next();
    if (args.next()) |a| start_at = try main_init.arena.allocator().dupe(u8, a);
    return tamamo_theme.app.main(main_init, "tamamo-files");
}
pub const panic = dvui.App.panic;
pub const std_options: std.Options = .{ .logFn = dvui.App.logFn };

const Entry = struct {
    name: []const u8,
    user_dir: ?userdirs.Label = null,
    is_dir: bool,
    size: u64 = 0,
    mtime: i64 = 0,
    orig_path: []const u8 = "",
    date: []const u8 = "",
    place: usize = 0,
};

const TrashPlace = struct { path: []u8, top: ?[]u8 };

const View = enum { folder, trash };
const Mode = enum { browse, new_folder, new_file, rename, confirm_delete, confirm_empty, goto, pack, password };
const Nav = enum { normal, back, forward };
const Layout = enum { list, grid };
const SortKey = enum { name, modified, size };
const sort_labels = [_][]const u8{ "名前", "更新した日時", "大きさ" };

const ThumbSlot = struct {
    state: std.atomic.Value(u8) = .init(0),
    rgba: []u8 = &.{},
    w: u32 = 0,
    h: u32 = 0,
    tex: ?dvui.Texture = null,
};

const ThumbJob = struct {
    dir: []u8,
    gen: u64,
    names: [][]u8,
    mtimes: []i64,
    slots: []ThumbSlot,
    index: std.StringHashMapUnmanaged(usize) = .empty,
    cancel: std.atomic.Value(bool) = .init(false),
    want_lo: std.atomic.Value(usize) = .init(0),
    want_hi: std.atomic.Value(usize) = .init(0),
    epoch: std.atomic.Value(u32) = .init(0),
    win: *dvui.Window,
    thread: ?std.Thread = null,
};

const AppChoice = struct { path: []u8, name: []u8, rank: usize };

const Single = struct {
    kind: []u8,
    mode: u32 = 0,
    owner: []u8,
    mtime: i64 = 0,
    atime: i64 = 0,
    btime: i64 = 0,
    is_dir: bool = false,
};

const Props = struct {
    dir_path: []u8,
    place: []u8,
    title: []u8,
    sized: bool = false,
    names: [][]u8,
    dirs: usize,
    single: ?Single = null,
    tally: fileops.Tally = .{},
    finished: std.atomic.Value(bool) = .init(false),
    win: *dvui.Window,
    thread: ?std.Thread = null,
};

const Job = struct {
    progress: fileops.Progress = .{},
    finished: std.atomic.Value(bool) = .init(false),
    items_done: std.atomic.Value(usize) = .init(0),
    failure: ?anyerror = null,
    src_dir: []u8,
    dst_dir: []u8,
    names: [][]u8,
    is_dirs: []bool,
    cut: bool,
    kind: enum { transfer, extract, pack } = .transfer,
    text: []u8 = &.{},
    from_clip: ?u64 = null,
    report: moving.Report = .{},
    missing: usize = 0,
    created: std.ArrayList([]u8) = .empty,
    win: *dvui.Window,
    thread: std.Thread = undefined,
};

const job_gpa = std.heap.smp_allocator;

var current_path: []const u8 = "";
var current_display: []const u8 = "";
var home_path: []const u8 = "";
var trash_path: []const u8 = "";
var trash_places: std.ArrayList(TrashPlace) = .empty;
var drives: std.ArrayList([]u8) = .empty;
var drives_dirty: std.atomic.Value(bool) = .init(true);
var view: View = .folder;
var entries: std.ArrayList(Entry) = .empty;
var marks: std.ArrayList(bool) = .empty;
var labels: []const userdirs.Label = &.{};
var side_labels: []const userdirs.Label = &.{};
var message: []const u8 = "";
var message_is_error = false;
var message_until: i128 = 0;
var message_buf: [512]u8 = undefined;

var cursor: ?usize = null;
var anchor: ?usize = null;
var scroll_to_cursor = false;
var last_click: u64 = 0;
var last_click_time: i128 = 0;
var mode: Mode = .browse;
var name_buf: [4096]u8 = @splat(0);
var password_archives: std.ArrayList([]const u8) = .empty;
var history_back: std.ArrayList([]const u8) = .empty;
var history_fwd: std.ArrayList([]const u8) = .empty;
var nav: Nav = .normal;
var filter_buf: [256]u8 = @splat(0);
var mime_globs: std.ArrayList(u8) = .empty;
var mime_subclasses: std.ArrayList(u8) = .empty;
var mime_loaded = false;
var open_with_for: []u8 = "";
var open_with: std.ArrayList(AppChoice) = .empty;
var launch_choice: ?usize = null;
var templates: std.ArrayList([]u8) = .empty;
var template_choice: ?usize = null;
var props: ?*Props = null;
var layout: Layout = .list;
var grid_cols: usize = 1;
var entries_gen: u64 = 0;
var thumb_job: ?*ThumbJob = null;
const ThumbTool = struct { text: []u8, tool: thumbs.Thumbnailer };
var thumb_tools: std.ArrayList(ThumbTool) = .empty;
var thumb_tools_loaded = false;
var watch_fd: i32 = -1;
var watch_wds: [16]i32 = undefined;
var watch_n: usize = 0;
var watch_path: []u8 = &.{};
var dir_changed: std.atomic.Value(bool) = .init(false);
var filter_on = false;
var filter_focus = false;
var filter_id: ?dvui.Id = null;
var list_id: ?dvui.Id = null;
var free_bytes: ?u64 = null;
var name_select_len: usize = 0;
var job: ?*Job = null;
var show_hidden = false;
var sort_key: SortKey = .name;

const Tab = struct {
    uid: usize,
    current_path: []const u8 = "",
    current_display: []const u8 = "",
    view: View = .folder,
    entries: std.ArrayList(Entry) = .empty,
    marks: std.ArrayList(bool) = .empty,
    cursor: ?usize = null,
    anchor: ?usize = null,
    history_back: std.ArrayList([]const u8) = .empty,
    history_fwd: std.ArrayList([]const u8) = .empty,
    filter_buf: [256]u8 = @splat(0),
    filter_on: bool = false,
    layout: Layout = .list,
    entries_gen: u64 = 0,
    thumb_job: ?*ThumbJob = null,
    grid_cols: usize = 1,
    last_click: u64 = 0,
    trash_places: std.ArrayList(TrashPlace) = .empty,
    split: ?*Tab = null,
    active_right: bool = false,
};
var tabs: std.ArrayList(Tab) = .empty;
var tab_index: usize = 0;
var tab_uid: usize = 0;
var tab_next_uid: usize = 1;
var tab_choice: ?usize = null;
var open_in_tab_row: ?usize = null;
var split_pane: ?*Tab = null;
var active_right = false;
var gen_counter: u64 = 0;

const sdl = dvui.backend.c;
var app_win: ?*dvui.Window = null;
var ext_paths: std.ArrayList([]u8) = .empty;
var ext_hover: ?dvui.Point.Natural = null;
var ext_drop_at: ?dvui.Point.Natural = null;
var ext_shift = false;
const DragPress = struct { p: dvui.Point.Physical, uid: u64, name: []u8 };
var drag_press: ?DragPress = null;
var band: ?Band = null;
var band_seen = false;
var drag_active = false;
var ext_copy = false;
var drag_src: ?u64 = null;
const Load = struct { dir: []u8, names: [][]u8, is_dirs: []bool };
var drag_load: ?Load = null;
var drag_point: ?dvui.Point.Physical = null;
const DropHint = struct { uid: u64, row: ?usize };
var drop_hint: ?DropHint = null;
var drop_dest: ?[]u8 = null;

const double_click_ns = 500 * std.time.ns_per_ms;

var start_at: ?[]const u8 = null;

fn openStart(gpa: std.mem.Allocator) !void {
    const path = try fileops.realPath(gpa, start_at orelse return error.FileNotFound);
    defer gpa.free(path);
    const st = try std.Io.Dir.cwd().statFile(dvui.io, path, .{});
    if (st.kind == .directory) return changeDir(gpa, try gpa.dupe(u8, path));
    try changeDir(gpa, try gpa.dupe(u8, std.fs.path.dirname(path) orelse "/"));
    try reload(gpa, &.{std.fs.path.basename(path)});
}

fn init(win: *dvui.Window) !void {
    const gpa = win.gpa;
    app_win = win;
    _ = sdl.SDL_AddEventWatch(sdlWatch, null);
    away.open(wayland(sdl.SDL_PROP_WINDOW_WAYLAND_DISPLAY_POINTER), &wakeUp);
    try tamamo_theme.open(win);
    tamamo_theme.app.before_exit = &stopJob;
    tamamo_theme.app.start(dvui.io);
    look.wear(win);
    look.readMotion();

    const home = std.mem.span(std.c.getenv("HOME") orelse "/");
    home_path = try gpa.dupe(u8, home);
    labels = loadLabels(gpa, home) catch &.{};
    if (gpa.dupe(userdirs.Label, labels)) |copy| {
        std.mem.sort(userdirs.Label, copy, {}, byRank);
        side_labels = copy;
    } else |_| {}
    const data_home = if (std.c.getenv("XDG_DATA_HOME")) |p| std.mem.span(p) else "";
    trash_path = if (data_home.len > 0)
        try std.fs.path.join(gpa, &.{ data_home, "Trash" })
    else
        try std.fs.path.join(gpa, &.{ home, ".local/share/Trash" });
    openStart(gpa) catch try changeDir(gpa, try gpa.dupe(u8, home));
    if (std.Thread.spawn(.{}, watchMounts, .{win})) |t| t.detach() else |_| {}
    look.frame.open(win);
}

fn watchMounts(win: *dvui.Window) void {
    const linux = std.os.linux;
    const rc = linux.open("/proc/self/mountinfo", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return;
    const fd: linux.fd_t = @intCast(rc);
    var buf: [4096]u8 = undefined;
    while (true) {
        _ = linux.lseek(fd, 0, linux.SEEK.SET);
        while (true) {
            const n = linux.read(fd, &buf, buf.len);
            if (linux.errno(n) != .SUCCESS or n == 0) break;
        }
        var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.PRI }};
        const r = linux.poll(&fds, 1, -1);
        if (linux.errno(r) != .SUCCESS) continue;
        drives_dirty.store(true, .release);
        dvui.refresh(win, @src(), null);
    }
}

fn freeDrives(gpa: std.mem.Allocator) void {
    for (drives.items) |d| gpa.free(d);
    drives.deinit(gpa);
    drives = .empty;
}

fn loadDrives(gpa: std.mem.Allocator) void {
    freeDrives(gpa);
    const mounts = fileops.diskMounts(gpa, dvui.io) catch return;
    defer gpa.free(mounts);
    for (mounts) |m| {
        const removable = std.mem.startsWith(u8, m, "/run/media/") or std.mem.startsWith(u8, m, "/media/") or std.mem.startsWith(u8, m, "/mnt/");
        if (removable) {
            drives.append(gpa, m) catch gpa.free(m);
        } else gpa.free(m);
    }
}

fn displayRoots(gpa: std.mem.Allocator) ![]userdirs.Root {
    const roots = try gpa.alloc(userdirs.Root, drives.items.len + 1);
    roots[0] = .{ .path = home_path, .name = "ホーム" };
    for (drives.items, 1..) |d, i| roots[i] = .{ .path = d, .name = std.fs.path.basename(d) };
    return roots;
}

fn byRank(_: void, a: userdirs.Label, b: userdirs.Label) bool {
    return a.rank < b.rank;
}

fn loadLabels(gpa: std.mem.Allocator, home: []const u8) ![]const userdirs.Label {
    const base = try config.folder(gpa);
    defer gpa.free(base);
    const path = try std.fs.path.join(gpa, &.{ base, "user-dirs.dirs" });
    defer gpa.free(path);
    const text = try std.Io.Dir.cwd().readFileAlloc(dvui.io, path, gpa, .limited(1 << 16));
    defer gpa.free(text);
    return userdirs.parse(gpa, text, home);
}

fn setEntries(gpa: std.mem.Allocator, new_entries: std.ArrayList(Entry)) !void {
    gen_counter += 1;
    entries_gen = gen_counter;
    try marks.resize(gpa, new_entries.items.len);
    @memset(marks.items, false);
    freeEntries(gpa, &entries);
    entries = new_entries;
    cursor = null;
    anchor = null;
    message = "";
    mode = .browse;
}

fn clearPaths(gpa: std.mem.Allocator, list: *std.ArrayList([]const u8)) void {
    for (list.items) |p| gpa.free(p);
    list.clearRetainingCapacity();
}

fn changeDir(gpa: std.mem.Allocator, path: []const u8) !void {
    defer nav = .normal;
    if (view != .folder or !std.mem.eql(u8, path, current_path)) closeFilter();
    var new_entries: std.ArrayList(Entry) = .empty;
    errdefer freeEntries(gpa, &new_entries);
    try loadEntries(gpa, path, &new_entries);
    const roots = try displayRoots(gpa);
    defer gpa.free(roots);
    const display = try userdirs.displayPath(gpa, labels, roots, path);
    errdefer gpa.free(display);

    var came_from: ?usize = null;
    if (view == .folder and current_path.len > 0 and fileops.isInside(path, current_path) and !std.mem.eql(u8, path, current_path)) {
        const child = std.fs.path.basename(current_path);
        for (new_entries.items, 0..) |entry, i| {
            if (std.mem.eql(u8, entry.name, child)) came_from = i;
        }
    }

    try setEntries(gpa, new_entries);
    if (current_path.len > 0) {
        if (view == .folder and !std.mem.eql(u8, path, current_path)) {
            if (nav == .normal) clearPaths(gpa, &history_fwd);
            const target = if (nav == .back) &history_fwd else &history_back;
            target.append(gpa, current_path) catch gpa.free(current_path);
        } else gpa.free(current_path);
    }
    if (current_display.len > 0) gpa.free(current_display);
    current_path = path;
    current_display = display;
    view = .folder;
    if (came_from) |i| markOnly(i);
}

fn freePlaces(gpa: std.mem.Allocator, list: *std.ArrayList(TrashPlace)) void {
    for (list.items) |p| {
        gpa.free(p.path);
        if (p.top) |t| gpa.free(t);
    }
    list.deinit(gpa);
    list.* = .empty;
}

fn findPlaces(gpa: std.mem.Allocator, list: *std.ArrayList(TrashPlace)) !void {
    try list.append(gpa, .{ .path = try gpa.dupe(u8, trash_path), .top = null });
    const mounts = fileops.diskMounts(gpa, dvui.io) catch return;
    defer {
        for (mounts) |m| gpa.free(m);
        gpa.free(mounts);
    }
    const uid = std.os.linux.getuid();
    for (mounts) |m| {
        if (fileops.sameDevice(m, trash_path)) continue;
        const path = (fileops.topTrash(gpa, dvui.io, m, uid, false) catch continue) orelse continue;
        errdefer gpa.free(path);
        const top = try gpa.dupe(u8, m);
        errdefer gpa.free(top);
        try list.append(gpa, .{ .path = path, .top = top });
    }
}

fn newerEntry(_: void, a: Entry, b: Entry) bool {
    return std.mem.order(u8, a.date, b.date) == .gt;
}

fn openTrash(gpa: std.mem.Allocator) !void {
    var places: std.ArrayList(TrashPlace) = .empty;
    errdefer freePlaces(gpa, &places);
    try findPlaces(gpa, &places);
    var new_entries: std.ArrayList(Entry) = .empty;
    errdefer freeEntries(gpa, &new_entries);
    for (places.items, 0..) |place, index| {
        var trash_dir = (if (index == 0)
            std.Io.Dir.cwd().createDirPathOpen(dvui.io, place.path, .{})
        else
            std.Io.Dir.cwd().openDir(dvui.io, place.path, .{})) catch |err| {
            if (index == 0) return err;
            continue;
        };
        defer trash_dir.close(dvui.io);
        const items = fileops.listTrash(gpa, dvui.io, trash_dir, place.top) catch |err| {
            if (index == 0) return err;
            continue;
        };
        defer gpa.free(items);
        var taken: usize = 0;
        errdefer for (items[taken..]) |item| item.deinit(gpa);
        try new_entries.ensureUnusedCapacity(gpa, items.len);
        for (items) |item| {
            new_entries.appendAssumeCapacity(.{ .name = item.name, .is_dir = item.is_dir, .orig_path = item.orig_path, .date = item.date, .place = index });
            taken += 1;
        }
    }
    std.mem.sort(Entry, new_entries.items, {}, newerEntry);
    try setEntries(gpa, new_entries);
    freePlaces(gpa, &trash_places);
    trash_places = places;
    view = .trash;
}

fn keyOf(gpa: std.mem.Allocator, entry: Entry) ![]u8 {
    if (view == .folder) return gpa.dupe(u8, entry.name);
    return std.fs.path.join(gpa, &.{ trash_places.items[entry.place].path, entry.name });
}

fn isKey(entry: Entry, key: []const u8) bool {
    if (view == .folder) return std.mem.eql(u8, entry.name, key);
    const place = trash_places.items[entry.place].path;
    return key.len == place.len + 1 + entry.name.len and std.mem.startsWith(u8, key, place) and std.mem.endsWith(u8, key, entry.name);
}

fn reload(gpa: std.mem.Allocator, keep: []const []const u8) !void {
    switch (view) {
        .folder => try changeDir(gpa, try gpa.dupe(u8, current_path)),
        .trash => try openTrash(gpa),
    }
    for (entries.items, 0..) |entry, i| {
        for (keep) |name| {
            if (isKey(entry, name)) {
                marks.items[i] = true;
                if (cursor == null) cursor = i;
                anchor = cursor;
            }
        }
    }
    scroll_to_cursor = true;
}

fn freeEntries(gpa: std.mem.Allocator, list: *std.ArrayList(Entry)) void {
    for (list.items) |entry| {
        gpa.free(entry.name);
        if (entry.orig_path.len > 0) gpa.free(entry.orig_path);
        if (entry.date.len > 0) gpa.free(entry.date);
    }
    list.deinit(gpa);
    list.* = .empty;
}

fn openFile(gpa: std.mem.Allocator, path: []const u8) !void {
    defer gpa.free(path);
    try spawnDetached(&.{ "xdg-open", path });
}

fn dataDirs(gpa: std.mem.Allocator) !std.ArrayList([]u8) {
    var list: std.ArrayList([]u8) = .empty;
    errdefer freeList(gpa, &list);
    if (std.c.getenv("XDG_DATA_HOME")) |p| {
        try list.append(gpa, try gpa.dupe(u8, std.mem.span(p)));
    } else try list.append(gpa, try std.fs.path.join(gpa, &.{ home_path, ".local/share" }));
    const dirs = if (std.c.getenv("XDG_DATA_DIRS")) |p| std.mem.span(p) else "/usr/local/share:/usr/share";
    var parts = std.mem.splitScalar(u8, dirs, ':');
    while (parts.next()) |d| {
        if (d.len > 0) try list.append(gpa, try gpa.dupe(u8, d));
    }
    return list;
}

fn fromSandbox(dir: []const u8) bool {
    return std.mem.find(u8, dir, "/.var/app/") != null;
}

fn freeList(gpa: std.mem.Allocator, list: *std.ArrayList([]u8)) void {
    for (list.items) |x| gpa.free(x);
    list.deinit(gpa);
}

fn loadMime(gpa: std.mem.Allocator) void {
    mime_loaded = true;
    var dirs = dataDirs(gpa) catch return;
    defer freeList(gpa, &dirs);
    for (dirs.items) |d| {
        if (fromSandbox(d)) continue;
        for ([_][]const u8{ "globs2", "subclasses" }, [_]*std.ArrayList(u8){ &mime_globs, &mime_subclasses }) |name, out| {
            const path = std.fs.path.join(gpa, &.{ d, "mime", name }) catch continue;
            defer gpa.free(path);
            const text = std.Io.Dir.cwd().readFileAlloc(dvui.io, path, gpa, .limited(1 << 22)) catch continue;
            defer gpa.free(text);
            out.appendSlice(gpa, text) catch continue;
            out.append(gpa, '\n') catch {};
        }
    }
}

fn clearOpenWith(gpa: std.mem.Allocator) void {
    for (open_with.items) |app| {
        gpa.free(app.path);
        gpa.free(app.name);
    }
    open_with.clearRetainingCapacity();
    if (open_with_for.len > 0) gpa.free(open_with_for);
    open_with_for = "";
}

fn appLess(_: void, a: AppChoice, b: AppChoice) bool {
    if (a.rank != b.rank) return a.rank < b.rank;
    return std.mem.lessThan(u8, a.name, b.name);
}

fn loadOpenWith(gpa: std.mem.Allocator, path: []const u8, is_dir: bool) !void {
    if (std.mem.eql(u8, open_with_for, path)) return;
    clearOpenWith(gpa);
    open_with_for = try gpa.dupe(u8, path);
    if (!mime_loaded) loadMime(gpa);
    const mime = if (is_dir) "inode/directory" else apps.mimeFromGlobs(mime_globs.items, std.fs.path.basename(path)) orelse return;
    var chain = try apps.mimeChain(gpa, mime_subclasses.items, mime);
    defer chain.deinit(gpa);
    const lang: desktop_entry.Lang = .current();

    var dirs = try dataDirs(gpa);
    defer freeList(gpa, &dirs);
    var seen: std.ArrayList([]u8) = .empty;
    defer freeList(gpa, &seen);
    for (dirs.items) |d| {
        const app_dir = try std.fs.path.join(gpa, &.{ d, "applications" });
        defer gpa.free(app_dir);
        var dir = std.Io.Dir.cwd().openDir(dvui.io, app_dir, .{ .iterate = true }) catch continue;
        defer dir.close(dvui.io);
        var it = dir.iterate();
        while (it.next(dvui.io) catch null) |e| {
            if (!std.mem.endsWith(u8, e.name, ".desktop")) continue;
            var dup = false;
            for (seen.items) |id| dup = dup or std.mem.eql(u8, id, e.name);
            if (dup) continue;
            try seen.append(gpa, try gpa.dupe(u8, e.name));
            const text = dir.readFileAlloc(dvui.io, e.name, gpa, .limited(1 << 18)) catch continue;
            defer gpa.free(text);
            const app = desktop_entry.parse(text, lang);
            if (!app.app or app.hidden or app.name.len == 0) continue;
            const rank = for (chain.items, 0..) |m, k| {
                if (app.handles(m)) break k;
            } else continue;
            const full = try std.fs.path.join(gpa, &.{ app_dir, e.name });
            errdefer gpa.free(full);
            const name = try gpa.dupe(u8, app.name);
            errdefer gpa.free(name);
            try open_with.append(gpa, .{ .path = full, .name = name, .rank = rank });
        }
    }
    std.mem.sort(AppChoice, open_with.items, {}, appLess);
}

fn langEnv() []const u8 {
    return std.mem.span(std.c.getenv("LC_ALL") orelse std.c.getenv("LC_MESSAGES") orelse std.c.getenv("LANG") orelse "");
}

fn kindText(gpa: std.mem.Allocator, name: []const u8, is_dir: bool) ![]u8 {
    if (is_dir) return gpa.dupe(u8, "フォルダ");
    if (!mime_loaded) loadMime(gpa);
    const mime = apps.mimeFromGlobs(mime_globs.items, name) orelse return gpa.dupe(u8, "不明");
    var dirs = try dataDirs(gpa);
    defer freeList(gpa, &dirs);
    for (dirs.items) |d| {
        const file = try std.mem.concat(gpa, u8, &.{ d, "/mime/", mime, ".xml" });
        defer gpa.free(file);
        const xml = std.Io.Dir.cwd().readFileAlloc(dvui.io, file, gpa, .limited(1 << 18)) catch continue;
        defer gpa.free(xml);
        if (apps.mimeComment(xml, langEnv())) |c| return gpa.print("{s} ({s})", .{ c, mime });
    }
    return gpa.dupe(u8, mime);
}

fn ownerText(gpa: std.mem.Allocator, uid: u32) ![]u8 {
    const passwd = std.Io.Dir.cwd().readFileAlloc(dvui.io, "/etc/passwd", gpa, .limited(1 << 20)) catch "";
    defer if (passwd.len > 0) gpa.free(passwd);
    if (fileops.ownerName(passwd, uid)) |n| return gpa.dupe(u8, n);
    return gpa.print("{d}", .{uid});
}

fn readSingle(gpa: std.mem.Allocator, path: []const u8) !Single {
    const linux = std.os.linux;
    const z = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(z);
    var stx: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, z, linux.AT.SYMLINK_NOFOLLOW, .{ .TYPE = true, .MODE = true, .UID = true, .ATIME = true, .MTIME = true, .BTIME = true }, &stx);
    if (linux.errno(rc) != .SUCCESS) return error.FileNotFound;
    const is_dir = stx.mode & linux.S.IFMT == linux.S.IFDIR;
    const kind = if (stx.mode & linux.S.IFMT == linux.S.IFLNK) try gpa.dupe(u8, "リンク") else try kindText(gpa, std.fs.path.basename(path), is_dir);
    errdefer gpa.free(kind);
    return .{
        .kind = kind,
        .mode = stx.mode,
        .owner = try ownerText(gpa, stx.uid),
        .mtime = stx.mtime.sec,
        .atime = if (stx.mask.ATIME) stx.atime.sec else 0,
        .btime = if (stx.mask.BTIME) stx.btime.sec else 0,
        .is_dir = is_dir,
    };
}

fn countProps(p: *Props) void {
    defer {
        p.finished.store(true, .release);
        dvui.refresh(p.win, @src(), null);
    }
    var dir = std.Io.Dir.cwd().openDir(dvui.io, p.dir_path, .{}) catch return;
    defer dir.close(dvui.io);
    for (p.names) |name| fileops.tally(dvui.io, dir, name, 0, &p.tally) catch return;
}

fn openProps(gpa: std.mem.Allocator, win: *dvui.Window) !void {
    closeProps(gpa);
    if (view != .folder) return;
    var names: std.ArrayList([]u8) = .empty;
    errdefer freeList(gpa, &names);
    var dirs: usize = 0;
    var dir_path: []u8 = undefined;
    var title: []const u8 = "";
    if (markedCount() == 0) {
        const parent = std.fs.path.dirname(current_path) orelse return;
        dir_path = try gpa.dupe(u8, parent);
        try names.append(gpa, try gpa.dupe(u8, std.fs.path.basename(current_path)));
        const cut = std.mem.findLast(u8, current_display, " / ");
        title = if (cut) |k| current_display[k + 3 ..] else current_display;
        dirs = 1;
    } else {
        dir_path = try gpa.dupe(u8, current_path);
        for (marks.items, 0..) |m, i| {
            if (!m) continue;
            try names.append(gpa, try gpa.dupe(u8, entries.items[i].name));
            title = shownName(entries.items[i]);
            if (entries.items[i].is_dir) dirs += 1;
        }
    }
    errdefer gpa.free(dir_path);
    const title_copy = try gpa.dupe(u8, title);
    errdefer gpa.free(title_copy);
    const roots = try displayRoots(gpa);
    defer gpa.free(roots);
    const place = try userdirs.displayPath(gpa, labels, roots, dir_path);
    errdefer gpa.free(place);
    const p = try gpa.create(Props);
    errdefer gpa.destroy(p);
    p.* = .{ .dir_path = dir_path, .place = place, .title = title_copy, .names = try names.toOwnedSlice(gpa), .dirs = dirs, .win = win };
    if (p.names.len == 1) {
        const full = try std.fs.path.join(gpa, &.{ dir_path, p.names[0] });
        defer gpa.free(full);
        p.single = readSingle(gpa, full) catch null;
    }
    p.thread = std.Thread.spawn(.{}, countProps, .{p}) catch null;
    if (p.thread == null) p.finished.store(true, .release);
    props = p;
}

fn closeProps(gpa: std.mem.Allocator) void {
    const p = props orelse return;
    props = null;
    p.tally.cancel.store(true, .monotonic);
    if (p.thread) |t| t.join();
    for (p.names) |n| gpa.free(n);
    gpa.free(p.names);
    gpa.free(p.dir_path);
    gpa.free(p.place);
    gpa.free(p.title);
    if (p.single) |sg| {
        gpa.free(sg.kind);
        gpa.free(sg.owner);
    }
    gpa.destroy(p);
}

const prop_keys = [_][]const u8{ "名前", "選んだもの", "種類", "場所", "大きさ", "中身", "フォルダの中身", "更新した日時", "作った日時", "最後に開いた日時", "持ち主", "持ち主の権限", "グループの権限", "ほかの人の権限", "実行" };

fn propRow(src: std.lang.SourceLocation, id: usize, key: []const u8, value: []const u8, font: dvui.Font) void {
    var key_w: f32 = 0;
    for (prop_keys) |k| key_w = @max(key_w, font.textSize(k).w);
    var row = dvui.box(src, .{ .dir = .horizontal }, .{ .id_extra = id, .expand = .horizontal });
    defer row.deinit();
    const pad: dvui.Rect = .{ .x = 4, .y = 3, .w = 4, .h = 3 };
    dvui.label(@src(), "{s}", .{key}, .{ .font = font, .padding = pad, .min_size_content = .{ .w = key_w + font.size }, .color_text = .{ .color = tamamo_theme.current.text_note } });
    dvui.label(@src(), "{s}", .{value}, .{ .font = font, .padding = pad, .expand = .horizontal });
}

fn propsWindow(gpa: std.mem.Allocator, font: dvui.Font) void {
    const p = props orelse return;
    var open = true;
    {
        var fw = dvui.floatingWindow(@src(), .{ .open_flag = &open }, .{ .min_size_content = .{ .w = 420 } });
        defer fw.deinit();
        if (!p.sized) {
            fw.autoSize();
            fw.autoPosition();
            p.sized = true;
        }
        fw.dragAreaSet(dvui.windowHeader(.{ .title = "プロパティ", .open_flag = &open }));
        var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both });
        defer scroll.deinit();
        var body = dvui.box(@src(), .{}, .{ .expand = .horizontal, .padding = .all(tamamo_theme.current.space.card + 2) });
        defer body.deinit();

        var buf: [128]u8 = undefined;
        var k: usize = 0;
        if (p.names.len == 1) {
            propRow(@src(), k, "名前", p.title, font);
        } else {
            propRow(@src(), k, "選んだもの", std.fmt.bufPrint(&buf, "{d}個 (ファイル {d}個、フォルダ {d}個)", .{ p.names.len, p.names.len - p.dirs, p.dirs }) catch "", font);
        }
        k += 1;
        if (p.single) |sg| {
            propRow(@src(), k, "種類", sg.kind, font);
            k += 1;
        }
        propRow(@src(), k, "場所", p.place, font);
        k += 1;
        const done = p.finished.load(.acquire);
        var size_buf: [32]u8 = undefined;
        const bytes = p.tally.bytes.load(.monotonic);
        const size = std.fmt.bufPrint(&buf, "{s} ({d} バイト){s}", .{ sizeText(&size_buf, bytes), bytes, if (done) "" else "  数えています" }) catch "";
        propRow(@src(), k, "大きさ", size, font);
        k += 1;
        if (p.dirs > 0) {
            var inner: [96]u8 = undefined;
            propRow(@src(), k, if (p.names.len == 1) "中身" else "フォルダの中身", std.fmt.bufPrint(&inner, "ファイル {d}個、フォルダ {d}個", .{ p.tally.files.load(.monotonic), p.tally.dirs.load(.monotonic) }) catch "", font);
            k += 1;
        }
        if (p.single) |sg| {
            var date: [64]u8 = undefined;
            propRow(@src(), k, "更新した日時", dateText(&date, sg.mtime), font);
            k += 1;
            if (sg.btime != 0) {
                propRow(@src(), k, "作った日時", dateText(&date, sg.btime), font);
                k += 1;
            }
            if (sg.atime != 0) {
                propRow(@src(), k, "最後に開いた日時", dateText(&date, sg.atime), font);
                k += 1;
            }
            propRow(@src(), k, "持ち主", sg.owner, font);
            k += 1;
            const shifts = [_]u5{ 6, 3, 0 };
            const who = [_][]const u8{ "持ち主の権限", "グループの権限", "ほかの人の権限" };
            for (shifts, who) |sh, w| {
                propRow(@src(), k, w, fileops.accessText(sg.mode, sh), font);
                k += 1;
            }
            if (!sg.is_dir and sg.mode & 0o111 != 0) {
                propRow(@src(), k, "実行", "プログラムとして実行できる", font);
                k += 1;
            }
        }
        if (!done) dvui.timer(body.data().id, 200_000);
    }
    if (!open) closeProps(gpa);
}

fn findInPath(gpa: std.mem.Allocator, name: []const u8) ?[]u8 {
    if (std.mem.findScalar(u8, name, '/') != null) {
        std.Io.Dir.cwd().access(dvui.io, name, .{ .execute = true }) catch return null;
        return gpa.dupe(u8, name) catch null;
    }
    const path = std.mem.span(std.c.getenv("PATH") orelse "/usr/local/bin:/usr/bin");
    var parts = std.mem.splitScalar(u8, path, ':');
    while (parts.next()) |d| {
        if (d.len == 0) continue;
        const full = std.fs.path.join(gpa, &.{ d, name }) catch return null;
        if (std.Io.Dir.cwd().access(dvui.io, full, .{ .execute = true })) |_| return full else |_| gpa.free(full);
    }
    return null;
}

const terminals = [_][]const u8{ "xdg-terminal-exec", "tamamo-term", "konsole", "ptyxis", "kgx", "gnome-terminal", "foot", "alacritty", "kitty", "wezterm", "xterm" };

fn openTerminal(gpa: std.mem.Allocator) !void {
    const target = if (singleMarked()) |entry| (if (entry.is_dir) try std.fs.path.join(gpa, &.{ current_path, entry.name }) else try gpa.dupe(u8, current_path)) else try gpa.dupe(u8, current_path);
    defer gpa.free(target);
    const term = blk: {
        if (std.c.getenv("TERMINAL")) |t| if (findInPath(gpa, std.mem.span(t))) |p| break :blk p;
        for (terminals) |name| if (findInPath(gpa, name)) |p| break :blk p;
        return error.NoTerminal;
    };
    defer gpa.free(term);
    try spawnIn(&.{term}, target);
}

fn templatesDir() ?[]const u8 {
    const rank = userdirs.lookup("TEMPLATES") orelse return null;
    for (labels) |label| {
        if (label.rank == rank) return label.path;
    }
    return null;
}

fn loadTemplates(gpa: std.mem.Allocator) void {
    for (templates.items) |t| gpa.free(t);
    templates.clearRetainingCapacity();
    const path = templatesDir() orelse return;
    var dir = std.Io.Dir.cwd().openDir(dvui.io, path, .{ .iterate = true }) catch return;
    defer dir.close(dvui.io);
    var it = dir.iterate();
    while (it.next(dvui.io) catch null) |e| {
        if (e.name[0] == '.' or e.kind == .directory) continue;
        const name = gpa.dupe(u8, e.name) catch return;
        templates.append(gpa, name) catch gpa.free(name);
    }
    std.mem.sort([]u8, templates.items, {}, struct {
        fn less(_: void, a: []u8, b: []u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
}

fn fromTemplate(gpa: std.mem.Allocator, name: []const u8) !void {
    const path = templatesDir() orelse return;
    var src = try std.Io.Dir.cwd().openDir(dvui.io, path, .{});
    defer src.close(dvui.io);
    var dst = try openCurrent();
    defer dst.close(dvui.io);
    const made = try moving.copyInto(gpa, dvui.io, src, name, dst, false, .{});
    defer gpa.free(made);
    try reload(gpa, &.{made});
    startNameInput(.rename, made, fileops.splitExt(made, false)[0].len);
}

fn thumbCacheDir(gpa: std.mem.Allocator) ![]u8 {
    if (std.c.getenv("XDG_CACHE_HOME")) |p| return std.fs.path.join(gpa, &.{ std.mem.span(p), "thumbnails/normal" });
    return std.fs.path.join(gpa, &.{ home_path, ".cache/thumbnails/normal" });
}

fn decodeThumb(gpa: std.mem.Allocator, slot: *ThumbSlot, data: []const u8, fit: bool) !void {
    var w: c_int = 0;
    var h: c_int = 0;
    var ch: c_int = 0;
    const px = dvui.c.stbi_load_from_memory(data.ptr, @intCast(data.len), &w, &h, &ch, 4) orelse return error.BadImage;
    defer dvui.c.stbi_image_free(px);
    const uw: u32 = @intCast(w);
    const uh: u32 = @intCast(h);
    const size = if (fit) thumbs.fitSize(uw, uh, thumbs.normal_size) else thumbs.Size{ .w = uw, .h = uh };
    slot.rgba = try thumbs.downscale(gpa, px[0 .. @as(usize, uw) * uh * 4], uw, uh, size.w, size.h);
    slot.w = size.w;
    slot.h = size.h;
}

fn loadThumbTools(gpa: std.mem.Allocator) void {
    thumb_tools_loaded = true;
    var dirs = dataDirs(gpa) catch return;
    defer freeList(gpa, &dirs);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer {
        var it = seen.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        seen.deinit(gpa);
    }
    for (dirs.items) |d| {
        if (fromSandbox(d)) continue;
        const path = std.fs.path.join(gpa, &.{ d, "thumbnailers" }) catch continue;
        defer gpa.free(path);
        var dir = std.Io.Dir.cwd().openDir(dvui.io, path, .{ .iterate = true }) catch continue;
        defer dir.close(dvui.io);
        var it = dir.iterate();
        while (it.next(dvui.io) catch null) |e| {
            if (!std.mem.endsWith(u8, e.name, ".thumbnailer") or seen.contains(e.name)) continue;
            const key = gpa.dupe(u8, e.name) catch continue;
            seen.put(gpa, key, {}) catch {
                gpa.free(key);
                continue;
            };
            const text = dir.readFileAlloc(dvui.io, e.name, gpa, .limited(1 << 16)) catch continue;
            const tool = thumbs.parseThumbnailer(text) orelse {
                gpa.free(text);
                continue;
            };
            const prog = if (tool.try_exec.len > 0) tool.try_exec else (std.mem.sliceTo(tool.exec, ' '));
            const found = findInPath(gpa, prog) orelse {
                gpa.free(text);
                continue;
            };
            gpa.free(found);
            thumb_tools.append(gpa, .{ .text = text, .tool = tool }) catch gpa.free(text);
        }
    }
}

fn thumbTool(gpa: std.mem.Allocator, name: []const u8) ?thumbs.Thumbnailer {
    if (thumb_tools.items.len == 0) return null;
    const mime = apps.mimeFromGlobs(mime_globs.items, name) orelse return null;
    var chain = apps.mimeChain(gpa, mime_subclasses.items, mime) catch return null;
    defer chain.deinit(gpa);
    for (chain.items) |m| {
        for (thumb_tools.items) |t| if (desktop_entry.listHas(t.tool.mime, m)) return t.tool;
    }
    return null;
}

fn runThumbTool(gpa: std.mem.Allocator, j: *ThumbJob, tool: thumbs.Thumbnailer, input: []const u8, uri: []const u8, out: []const u8) ![]u8 {
    var argv = try thumbs.thumbnailerArgv(gpa, tool.exec, thumbs.normal_size, input, uri, out);
    defer {
        for (argv.items) |a| gpa.free(a);
        argv.deinit(gpa);
    }
    if (argv.items.len == 0) return error.BadTool;
    var child = try std.process.spawn(dvui.io, .{ .argv = @ptrCast(argv.items), .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    const cwd = std.Io.Dir.cwd();
    defer cwd.deleteFile(dvui.io, out) catch {};
    const linux = std.os.linux;
    const rc = linux.pidfd_open(child.id.?, 0);
    if (linux.errno(rc) == .SUCCESS) {
        const fd: linux.fd_t = @intCast(rc);
        defer _ = linux.close(fd);
        var p = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        var waited: usize = 0;
        while (p[0].revents == 0) : (waited += 1) {
            if (j.cancel.load(.monotonic) or waited > 300) {
                child.kill(dvui.io);
                return error.Canceled;
            }
            _ = linux.poll(&p, 1, 100);
        }
    }
    _ = try child.wait(dvui.io);
    return cwd.readFileAlloc(dvui.io, out, gpa, .limited(16 << 20));
}

fn makeThumb(gpa: std.mem.Allocator, j: *ThumbJob, i: usize, cache: []const u8) !bool {
    const slot = &j.slots[i];
    const full = try std.fs.path.join(gpa, &.{ j.dir, j.names[i] });
    defer gpa.free(full);
    if ((try std.Io.Dir.cwd().statFile(dvui.io, full, .{})).kind != .file) return false;
    const uri = try thumbs.fileUri(gpa, full);
    defer gpa.free(uri);
    var cache_name: [36]u8 = undefined;
    const cache_path = try std.fs.path.join(gpa, &.{ cache, thumbs.cacheName(&cache_name, uri) });
    defer gpa.free(cache_path);
    var mt_buf: [24]u8 = undefined;
    const mt = try std.fmt.bufPrint(&mt_buf, "{d}", .{j.mtimes[i]});

    if (std.Io.Dir.cwd().readFileAlloc(dvui.io, cache_path, gpa, .limited(1 << 22))) |png| {
        defer gpa.free(png);
        if (thumbs.pngText(png, "Thumb::MTime")) |m| if (std.mem.eql(u8, m, mt)) {
            if (decodeThumb(gpa, slot, png, true)) |_| return true else |_| {}
        };
    } else |_| {}

    const data = if (thumbs.canDecode(j.names[i]))
        std.Io.Dir.cwd().readFileAlloc(dvui.io, full, gpa, .limited(64 << 20)) catch return false
    else blk: {
        const tool = thumbTool(gpa, j.names[i]) orelse return false;
        const out = try std.mem.concat(gpa, u8, &.{ cache_path, ".tool.png" });
        defer gpa.free(out);
        break :blk runThumbTool(gpa, j, tool, full, uri, out) catch return false;
    };
    defer gpa.free(data);
    decodeThumb(gpa, slot, data, true) catch return false;

    var out_len: c_int = 0;
    const png_c = dvui.c.stbi_write_png_to_mem(slot.rgba.ptr, @intCast(slot.w * 4), @intCast(slot.w), @intCast(slot.h), 4, &out_len);
    if (png_c == null) return true;
    defer std.c.free(png_c);
    const with = thumbs.addText(gpa, png_c[0..@intCast(out_len)], &.{ .{ "Thumb::URI", uri }, .{ "Thumb::MTime", mt } }) catch return true;
    defer gpa.free(with);
    const tmp = try std.mem.concat(gpa, u8, &.{ cache_path, ".tamamo" });
    defer gpa.free(tmp);
    const cwd = std.Io.Dir.cwd();
    cwd.writeFile(dvui.io, .{ .sub_path = tmp, .data = with, .flags = .{ .permissions = .fromMode(0o600) } }) catch return true;
    std.Io.Dir.rename(cwd, tmp, cwd, cache_path, dvui.io) catch {};
    return true;
}

fn makePrivate(path: []const u8) void {
    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(dvui.io, std.fs.path.dirname(std.fs.path.dirname(path) orelse return) orelse return) catch {};
    for ([_][]const u8{ std.fs.path.dirname(path).?, path }) |p| cwd.createDir(dvui.io, p, .fromMode(0o700)) catch {};
}

fn thumbWorker(j: *ThumbJob) void {
    const gpa = job_gpa;
    const cache = thumbCacheDir(gpa) catch return;
    defer gpa.free(cache);
    if (std.fs.path.dirname(cache)) |all| if (fileops.isInside(all, j.dir)) return;
    makePrivate(cache);
    while (!j.cancel.load(.monotonic)) {
        const epoch = j.epoch.load(.acquire);
        const hi = @min(j.want_hi.load(.monotonic), j.slots.len);
        var next: ?usize = null;
        for (j.want_lo.load(.monotonic)..@max(hi, j.want_lo.load(.monotonic))) |i| {
            if (j.slots[i].state.load(.acquire) == 0) {
                next = i;
                break;
            }
        }
        const i = next orelse {
            dvui.io.futexWaitUncancelable(u32, &j.epoch.raw, epoch);
            continue;
        };
        const ok = makeThumb(gpa, j, i, cache) catch false;
        if (ok) _ = dvui.Color.PMA.sliceFromRGBA(j.slots[i].rgba);
        j.slots[i].state.store(if (ok) 1 else 2, .release);
        if (ok) dvui.refresh(j.win, @src(), null);
    }
}

fn wakeThumbs(j: *ThumbJob) void {
    _ = j.epoch.fetchAdd(1, .release);
    dvui.io.futexWake(u32, &j.epoch.raw, 1);
}

fn wantThumbs(lo: usize, hi: usize) void {
    const j = thumb_job orelse return;
    if (lo >= hi) return;
    const span = hi - lo;
    const want_lo = lo -| span;
    const want_hi = @min(j.slots.len, hi + span);
    if (want_lo == j.want_lo.load(.monotonic) and want_hi == j.want_hi.load(.monotonic)) return;
    const keep_lo = want_lo -| span;
    const keep_hi = want_hi + span;
    for (j.slots, 0..) |*slot, k| {
        if (k >= keep_lo and k < keep_hi) continue;
        if (slot.state.load(.acquire) != 1) continue;
        if (slot.tex) |t| t.destroyLater();
        slot.tex = null;
        if (slot.rgba.len > 0) job_gpa.free(slot.rgba);
        slot.rgba = &.{};
        slot.state.store(0, .release);
    }
    j.want_lo.store(want_lo, .monotonic);
    j.want_hi.store(want_hi, .monotonic);
    wakeThumbs(j);
}

fn stopThumbs() void {
    const j = thumb_job orelse return;
    thumb_job = null;
    freeThumbJob(j);
}

fn freeThumbJob(j: *ThumbJob) void {
    const gpa = job_gpa;
    j.cancel.store(true, .monotonic);
    wakeThumbs(j);
    if (j.thread) |t| t.join();
    for (j.slots) |*slot| {
        if (dvui.current_window != null) if (slot.tex) |t| t.destroyLater();
        if (slot.rgba.len > 0) gpa.free(slot.rgba);
    }
    j.index.deinit(gpa);
    for (j.names) |n| gpa.free(n);
    gpa.free(j.names);
    gpa.free(j.mtimes);
    gpa.free(j.slots);
    gpa.free(j.dir);
    gpa.destroy(j);
}

fn startThumbs(win: *dvui.Window) !void {
    if (!mime_loaded) loadMime(win.gpa);
    if (!thumb_tools_loaded) loadThumbTools(win.gpa);
    const gpa = job_gpa;
    var n: usize = 0;
    for (entries.items) |e| n += @intFromBool(!e.is_dir);
    const j = try gpa.create(ThumbJob);
    errdefer gpa.destroy(j);
    j.* = .{ .dir = try gpa.dupe(u8, current_path), .gen = entries_gen, .names = try gpa.alloc([]u8, n), .mtimes = try gpa.alloc(i64, n), .slots = try gpa.alloc(ThumbSlot, n), .win = win };
    var k: usize = 0;
    for (entries.items) |e| {
        if (e.is_dir) continue;
        j.names[k] = try gpa.dupe(u8, e.name);
        j.mtimes[k] = e.mtime;
        j.slots[k] = .{};
        try j.index.put(gpa, j.names[k], k);
        k += 1;
    }
    j.thread = std.Thread.spawn(.{}, thumbWorker, .{j}) catch null;
    thumb_job = j;
}

fn thumbTexture(name: []const u8, seen: *[2]usize) ?dvui.Texture {
    const j = thumb_job orelse return null;
    const k = j.index.get(name) orelse return null;
    seen[0] = @min(seen[0], k);
    seen[1] = @max(seen[1], k + 1);
    const slot = &j.slots[k];
    if (slot.tex) |t| return t;
    if (slot.state.load(.acquire) != 1) return null;
    const pma: []const dvui.Color.PMA = @ptrCast(slot.rgba);
    slot.tex = dvui.Texture.fromPixelsPMA(pma, slot.w, slot.h, .linear) catch return null;
    job_gpa.free(slot.rgba);
    slot.rgba = &.{};
    return slot.tex;
}

fn watchWorker(win: *dvui.Window) void {
    const linux = std.os.linux;
    var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
    while (true) {
        const rc = linux.read(watch_fd, &buf, buf.len);
        switch (linux.errno(rc)) {
            .SUCCESS => if (rc == 0) return,
            .INTR => continue,
            else => return,
        }
        const pause: linux.timespec = .{ .sec = 0, .nsec = 250 * std.time.ns_per_ms };
        _ = linux.nanosleep(&pause, null);
        dir_changed.store(true, .release);
        dvui.refresh(win, @src(), null);
    }
}

fn updateWatch(gpa: std.mem.Allocator, win: *dvui.Window) void {
    const linux = std.os.linux;
    if (watch_fd < 0) {
        const rc = linux.inotify_init1(linux.IN.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return;
        watch_fd = @intCast(rc);
        const t = std.Thread.spawn(.{}, watchWorker, .{win}) catch return;
        t.detach();
    }
    var key_buf: [32]u8 = undefined;
    const want: []const u8 = if (view == .folder) current_path else std.fmt.bufPrint(&key_buf, "\x00trash{d}", .{trash_places.items.len}) catch return;
    if (std.mem.eql(u8, want, watch_path)) return;
    for (watch_wds[0..watch_n]) |wd| _ = linux.inotify_rm_watch(watch_fd, wd);
    watch_n = 0;
    gpa.free(watch_path);
    watch_path = gpa.dupe(u8, want) catch &.{};
    if (view == .folder) {
        addWatch(gpa, want);
    } else for (trash_places.items) |place| {
        const info = std.fs.path.join(gpa, &.{ place.path, "info" }) catch continue;
        defer gpa.free(info);
        addWatch(gpa, info);
    }
}

fn addWatch(gpa: std.mem.Allocator, path: []const u8) void {
    const linux = std.os.linux;
    if (watch_n == watch_wds.len) return;
    const z = gpa.dupeSentinel(u8, path, 0) catch return;
    defer gpa.free(z);
    const mask = linux.IN.CREATE | linux.IN.DELETE | linux.IN.MOVED_FROM | linux.IN.MOVED_TO | linux.IN.CLOSE_WRITE | linux.IN.ATTRIB | linux.IN.DELETE_SELF | linux.IN.MOVE_SELF;
    const rc = linux.inotify_add_watch(watch_fd, z, mask);
    if (linux.errno(rc) != .SUCCESS) return;
    watch_wds[watch_n] = @intCast(rc);
    watch_n += 1;
}

fn unchanged(gpa: std.mem.Allocator) bool {
    if (view != .folder) return false;
    var fresh: std.ArrayList(Entry) = .empty;
    defer freeEntries(gpa, &fresh);
    loadEntries(gpa, current_path, &fresh) catch return false;
    if (fresh.items.len != entries.items.len) return false;
    for (fresh.items, entries.items) |a, b| {
        if (a.is_dir != b.is_dir or a.size != b.size or a.mtime != b.mtime or !std.mem.eql(u8, a.name, b.name)) return false;
    }
    return true;
}

fn autoReload(gpa: std.mem.Allocator) !void {
    if (unchanged(gpa)) return;
    var keep: std.ArrayList([]const u8) = .empty;
    defer {
        for (keep.items) |n| gpa.free(n);
        keep.deinit(gpa);
    }
    for (entries.items, marks.items) |entry, m| if (m) try keep.append(gpa, try keyOf(gpa, entry));
    const at: ?[]u8 = if (cursor) |c| try keyOf(gpa, entries.items[c]) else null;
    defer if (at) |a| gpa.free(a);
    cursor = null;
    const said = message;
    const bad = message_is_error;
    try reload(gpa, keep.items);
    message = said;
    message_is_error = bad;
    scroll_to_cursor = false;
    if (at) |a| for (entries.items, 0..) |entry, i| {
        if (isKey(entry, a)) {
            cursor = i;
            anchor = i;
        }
    };
}

fn currentPane() Tab {
    return .{
        .uid = tab_uid,
        .current_path = current_path,
        .current_display = current_display,
        .view = view,
        .entries = entries,
        .marks = marks,
        .cursor = cursor,
        .anchor = anchor,
        .history_back = history_back,
        .history_fwd = history_fwd,
        .filter_buf = filter_buf,
        .filter_on = filter_on,
        .layout = layout,
        .entries_gen = entries_gen,
        .thumb_job = thumb_job,
        .grid_cols = grid_cols,
        .last_click = last_click,
        .trash_places = trash_places,
    };
}

fn applyPane(t: Tab) void {
    tab_uid = t.uid;
    current_path = t.current_path;
    current_display = t.current_display;
    view = t.view;
    entries = t.entries;
    marks = t.marks;
    cursor = t.cursor;
    anchor = t.anchor;
    history_back = t.history_back;
    history_fwd = t.history_fwd;
    filter_buf = t.filter_buf;
    filter_on = t.filter_on;
    layout = t.layout;
    entries_gen = t.entries_gen;
    thumb_job = t.thumb_job;
    grid_cols = t.grid_cols;
    last_click = t.last_click;
    trash_places = t.trash_places;
}

fn swapPanes() void {
    const other = split_pane orelse return;
    const here = currentPane();
    applyPane(other.*);
    other.* = here;
    active_right = !active_right;
}

fn saveTab() void {
    if (tabs.items.len == 0) return;
    var t = currentPane();
    t.split = split_pane;
    t.active_right = active_right;
    tabs.items[tab_index] = t;
}

fn loadTab(i: usize) void {
    const t = tabs.items[i];
    tab_index = i;
    applyPane(t);
    split_pane = t.split;
    active_right = t.active_right;
    filter_focus = false;
    mode = .browse;
    message = "";
}

fn openSplit(gpa: std.mem.Allocator) !void {
    if (split_pane != null) return;
    try ensureTabs(gpa);
    const p = try gpa.create(Tab);
    p.* = .{ .uid = tab_next_uid, .layout = layout };
    tab_next_uid += 1;
    split_pane = p;
    swapPanes();
    const dup = try gpa.dupe(u8, if (split_pane.?.view == .folder) split_pane.?.current_path else home_path);
    changeDir(gpa, dup) catch |err| {
        gpa.free(dup);
        swapPanes();
        closeSplit(gpa);
        return err;
    };
    swapPanes();
}

fn closeSplit(gpa: std.mem.Allocator) void {
    const p = split_pane orelse return;
    freeTab(gpa, p);
    gpa.destroy(p);
    split_pane = null;
    active_right = false;
}

fn ensureTabs(gpa: std.mem.Allocator) !void {
    if (tabs.items.len > 0) return;
    try tabs.append(gpa, .{ .uid = 0 });
    tab_index = 0;
    tab_uid = 0;
}

fn newTab(gpa: std.mem.Allocator, path: []const u8, focus: bool) !void {
    try ensureTabs(gpa);
    const dup = try gpa.dupe(u8, path);
    saveTab();
    const back = tab_index;
    try tabs.insert(gpa, tab_index + 1, .{ .uid = tab_next_uid });
    tab_next_uid += 1;
    loadTab(back + 1);
    layout = tabs.items[back].layout;
    changeDir(gpa, dup) catch |err| {
        gpa.free(dup);
        saveTab();
        freeTab(gpa, &tabs.items[back + 1]);
        _ = tabs.orderedRemove(back + 1);
        loadTab(back);
        return err;
    };
    if (!focus) {
        saveTab();
        loadTab(back);
    }
}

fn freeTab(gpa: std.mem.Allocator, t: *Tab) void {
    if (t.split) |p| {
        freeTab(gpa, p);
        gpa.destroy(p);
        t.split = null;
    }
    if (t.thumb_job) |j| freeThumbJob(j);
    t.thumb_job = null;
    clearPaths(gpa, &t.history_back);
    t.history_back.deinit(gpa);
    clearPaths(gpa, &t.history_fwd);
    t.history_fwd.deinit(gpa);
    freeEntries(gpa, &t.entries);
    freePlaces(gpa, &t.trash_places);
    t.marks.deinit(gpa);
    if (t.current_path.len > 0) gpa.free(t.current_path);
    if (t.current_display.len > 0) gpa.free(t.current_display);
}

fn closeTab(gpa: std.mem.Allocator, i: usize) void {
    if (tabs.items.len < 2) return;
    saveTab();
    freeTab(gpa, &tabs.items[i]);
    _ = tabs.orderedRemove(i);
    var next = tab_index;
    if (i < tab_index or (i == tab_index and next == tabs.items.len)) next -= 1;
    loadTab(next);
}

fn switchTab(i: usize) void {
    if (i == tab_index or i >= tabs.items.len) return;
    saveTab();
    loadTab(i);
    scroll_to_cursor = cursor != null;
    dir_changed.store(true, .release);
}

fn tabTitle(t: Tab) []const u8 {
    if (t.view == .trash) return "ゴミ箱";
    const d = t.current_display;
    if (std.mem.findLast(u8, d, " / ")) |k| return d[k + 3 ..];
    return d;
}

fn spawnDetached(argv: []const []const u8) !void {
    try spawnIn(argv, null);
}

fn spawnIn(argv: []const []const u8, cwd: ?[]const u8) !void {
    tamamo_theme.app.reap(try std.process.spawn(dvui.io, .{
        .argv = argv,
        .cwd = if (cwd) |c| .{ .path = c } else .inherit,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }));
}

fn errorText(err: anyerror) []const u8 {
    return switch (err) {
        error.AccessDenied, error.PermissionDenied => "権限がありません",
        error.FileNotFound => "見つかりません",
        error.AlreadyExists, error.PathAlreadyExists => "同じ名前がすでにあります",
        error.BadName => "その名前は使えません",
        error.IntoItself => "フォルダをその中には入れられません",
        error.CrossDevice => "別のドライブなのでゴミ箱に入れられません",
        error.NoSpaceLeft => "空きが足りません",
        error.NoTerminal => "ターミナルが見つかりません",
        error.ReadOnlyFileSystem => "書き込めない場所です",
        error.Busy => "ほかの作業が終わってからにしてください",
        error.NeedsPassword => "パスワードがかかっています",
        error.WrongPassword => "パスワードが違います",
        error.BadArchive => "展開できませんでした。壊れているか、対応していない形です",
        error.EmptyArchive => "中身がありません",
        error.UnknownFormat => "名前の最後は .zip .7z .tar.gz .tar.xz .tar.zst のどれかにしてください",
        error.PackFailed => "圧縮できませんでした",
        error.LeftBehind => "一部を元に残しました",
        error.Unsupported => "コピーできない種類のものです",
        error.NoOrigin => "元の場所が分かりません",
        error.BadTrash => "このドライブのゴミ箱が使えません",
        error.InputOutput => "読み書きに失敗しました。元はそのまま残っています",
        error.NoTool => "展開や圧縮に使うプログラムがありません",
        else => "できませんでした",
    };
}

fn showError(err: anyerror) void {
    message = errorText(err);
    message_is_error = true;
}

fn showInfo(text: []const u8) void {
    message = text;
    message_is_error = false;
    message_until = dvui.frameTimeNS() + 2500 * std.time.ns_per_ms;
}

fn loadEntries(gpa: std.mem.Allocator, path: []const u8, list: *std.ArrayList(Entry)) !void {
    var dir = try std.Io.Dir.cwd().openDir(dvui.io, path, .{ .iterate = true });
    defer dir.close(dvui.io);

    var it = dir.iterate();
    while (try it.next(dvui.io)) |entry| {
        if (entry.name[0] == '.' and !show_hidden) continue;
        var is_dir = entry.kind == .directory;
        var size: u64 = 0;
        var mtime: i64 = 0;
        if (dir.statFile(dvui.io, entry.name, .{})) |st| {
            is_dir = st.kind == .directory;
            size = st.size;
            mtime = st.mtime.toSeconds();
        } else |_| {}
        const full_path = try std.fs.path.join(gpa, &.{ path, entry.name });
        defer gpa.free(full_path);
        const name = try gpa.dupe(u8, entry.name);
        errdefer gpa.free(name);
        try list.append(gpa, .{
            .name = name,
            .user_dir = if (is_dir) userdirs.find(labels, full_path) else null,
            .is_dir = is_dir,
            .size = size,
            .mtime = mtime,
        });
    }
    std.mem.sort(Entry, list.items, {}, lessThan);
}

fn lessThan(_: void, a: Entry, b: Entry) bool {
    if (sort_key == .name and (a.user_dir != null or b.user_dir != null)) {
        const a_dir = a.user_dir orelse return false;
        const b_dir = b.user_dir orelse return true;
        return a_dir.rank < b_dir.rank;
    }
    if (a.is_dir != b.is_dir) return a.is_dir;
    switch (sort_key) {
        .name => {},
        .modified => if (a.mtime != b.mtime) return a.mtime > b.mtime,
        .size => if (!a.is_dir and a.size != b.size) return a.size > b.size,
    }
    return fileops.naturalLess(a.name, b.name);
}

fn filterText() []const u8 {
    const len = std.mem.findScalar(u8, &filter_buf, 0) orelse filter_buf.len;
    return filter_buf[0..len];
}

fn shownName(entry: Entry) []const u8 {
    return if (entry.user_dir) |dir| dir.name else entry.name;
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len > haystack.len) return false;
    for (0..haystack.len - needle.len + 1) |k| {
        if (std.ascii.startsWithIgnoreCase(haystack[k..], needle)) return true;
    }
    return false;
}

fn visible(i: usize) bool {
    if (!filter_on) return true;
    const entry = entries.items[i];
    return containsIgnoreCase(shownName(entry), filterText()) or containsIgnoreCase(entry.name, filterText());
}

fn typeFilter(txt: []const u8) void {
    const len = filterText().len;
    const n = @min(txt.len, filter_buf.len - 1 - len);
    @memcpy(filter_buf[len..][0..n], txt[0..n]);
    filter_on = true;
    filter_focus = true;
}

fn closeFilter() void {
    if (typing()) dvui.focusWidget(null, null, null);
    filter_buf = @splat(0);
    filter_on = false;
}

fn pruneHidden() void {
    for (marks.items, 0..) |*m, i| {
        if (!visible(i)) m.* = false;
    }
    if (cursor) |c| if (c >= entries.items.len or !visible(c)) {
        cursor = null;
        anchor = null;
    };
}

fn firstVisible() ?usize {
    for (0..entries.items.len) |i| {
        if (visible(i)) return i;
    }
    return null;
}

fn markOnly(i: usize) void {
    @memset(marks.items, false);
    if (i < marks.items.len) marks.items[i] = true;
    cursor = i;
    anchor = i;
}

fn markRange(from: usize, to: usize) void {
    @memset(marks.items, false);
    const lo = @min(from, to);
    const hi = @min(@max(from, to), marks.items.len -| 1);
    if (marks.items.len == 0) return;
    for (lo..hi + 1) |k| marks.items[k] = visible(k);
}

fn markedCount() usize {
    var n: usize = 0;
    for (marks.items) |m| n += @intFromBool(m);
    return n;
}

fn singleMarked() ?Entry {
    if (markedCount() != 1) return null;
    for (marks.items, 0..) |m, i| {
        if (m) return entries.items[i];
    }
    return null;
}

fn cursorEntry() ?Entry {
    const i = cursor orelse return null;
    if (i >= entries.items.len) return null;
    return entries.items[i];
}

fn markedNames(gpa: std.mem.Allocator) !std.ArrayList([]const u8) {
    var names: std.ArrayList([]const u8) = .empty;
    errdefer names.deinit(gpa);
    for (marks.items, 0..) |m, i| {
        if (m) try names.append(gpa, entries.items[i].name);
    }
    return names;
}

fn openCurrent() !std.Io.Dir {
    return std.Io.Dir.cwd().openDir(dvui.io, current_path, .{});
}

fn openTrashDir() !std.Io.Dir {
    return std.Io.Dir.cwd().createDirPathOpen(dvui.io, trash_path, .{});
}

fn openPlace(index: usize) !std.Io.Dir {
    if (index >= trash_places.items.len) return error.FileNotFound;
    return std.Io.Dir.cwd().openDir(dvui.io, trash_places.items[index].path, .{});
}

fn startNameInput(new_mode: Mode, initial: []const u8, select_len: usize) void {
    name_buf = @splat(0);
    const n = @min(initial.len, name_buf.len - 1);
    @memcpy(name_buf[0..n], initial[0..n]);
    name_select_len = @min(select_len, n);
    mode = new_mode;
}

fn enteredName() []const u8 {
    const len = std.mem.findScalar(u8, &name_buf, 0) orelse name_buf.len;
    return std.mem.trim(u8, name_buf[0..len], " ");
}

fn submitGoto(gpa: std.mem.Allocator, next_path: *?[]const u8) !void {
    const text = enteredName();
    if (text.len == 0) return;
    const expanded = if (std.mem.startsWith(u8, text, "~"))
        try std.mem.concat(gpa, u8, &.{ home_path, text[1..] })
    else if (std.fs.path.isAbsolute(text))
        try gpa.dupe(u8, text)
    else
        try std.fs.path.join(gpa, &.{ current_path, text });
    defer gpa.free(expanded);
    const resolved = try std.fs.path.resolve(gpa, &.{expanded});
    errdefer gpa.free(resolved);
    var dir = try std.Io.Dir.cwd().openDir(dvui.io, resolved, .{});
    dir.close(dvui.io);
    mode = .browse;
    next_path.* = resolved;
}

fn submitName(gpa: std.mem.Allocator) !void {
    const name = enteredName();
    var dir = try openCurrent();
    defer dir.close(dvui.io);
    switch (mode) {
        .new_folder => try fileops.makeFolder(dvui.io, dir, name),
        .new_file => try fileops.makeFile(dvui.io, dir, name),
        .rename => {
            const entry = singleMarked() orelse return;
            try fileops.renameEntry(dvui.io, dir, entry.name, name);
        },
        else => return,
    }
    const keep = try gpa.dupe(u8, name);
    defer gpa.free(keep);
    try reload(gpa, &.{keep});
}

const Tm = extern struct {
    sec: c_int,
    min: c_int,
    hour: c_int,
    mday: c_int,
    mon: c_int,
    year: c_int,
    wday: c_int,
    yday: c_int,
    isdst: c_int,
    gmtoff: c_long,
    zone: ?[*:0]const u8,
};
extern "c" fn time(t: ?*i64) i64;
extern "c" fn localtime_r(t: *const i64, tm: *Tm) ?*Tm;

fn localTm(seconds: i64) !Tm {
    var tm: Tm = undefined;
    if (localtime_r(&seconds, &tm) == null) return error.Unexpected;
    return tm;
}

fn trashTimestamp(buf: []u8) ![]const u8 {
    const tm = try localTm(time(null));
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}", .{
        @as(u32, @intCast(tm.year + 1900)), @as(u32, @intCast(tm.mon + 1)), @as(u32, @intCast(tm.mday)),
        @as(u32, @intCast(tm.hour)),        @as(u32, @intCast(tm.min)),     @as(u32, @intCast(tm.sec)),
    });
}

fn dateText(buf: []u8, seconds: i64) []const u8 {
    if (seconds == 0) return "";
    const tm = localTm(seconds) catch return "";
    return std.fmt.bufPrint(buf, "{d:0>4}/{d:0>2}/{d:0>2} {d:0>2}:{d:0>2}", .{
        @as(u32, @intCast(tm.year + 1900)), @as(u32, @intCast(tm.mon + 1)), @as(u32, @intCast(tm.mday)),
        @as(u32, @intCast(tm.hour)),        @as(u32, @intCast(tm.min)),
    }) catch "";
}

fn trashDateText(buf: []u8, date: []const u8) []const u8 {
    if (date.len < 16) return date;
    return std.fmt.bufPrint(buf, "{s}/{s}/{s} {s}", .{ date[0..4], date[5..7], date[8..10], date[11..16] }) catch date;
}

fn sizeText(buf: []u8, size: u64) []const u8 {
    const units = [_][]const u8{ "B", "KB", "MB", "GB", "TB" };
    var value: f64 = @floatFromInt(size);
    var u: usize = 0;
    while (value >= 1000 and u + 1 < units.len) : (u += 1) value /= 1000;
    if (u == 0) return std.fmt.bufPrint(buf, "{d} B", .{size}) catch "";
    if (value < 10) return std.fmt.bufPrint(buf, "{d:.1} {s}", .{ value, units[u] }) catch "";
    return std.fmt.bufPrint(buf, "{d:.0} {s}", .{ value, units[u] }) catch "";
}

fn trashSelected(gpa: std.mem.Allocator) !void {
    var names = try markedNames(gpa);
    defer names.deinit(gpa);
    if (names.items.len == 0) return;
    var dir_path: []const u8 = current_path;
    var real: ?[]u8 = null;
    defer if (real) |r| gpa.free(r);
    var top: ?[]u8 = null;
    defer if (top) |t| gpa.free(t);
    var other_path: ?[]u8 = null;
    defer if (other_path) |p| gpa.free(p);
    {
        var own = try openTrashDir();
        own.close(dvui.io);
    }
    if (!fileops.sameDevice(current_path, trash_path)) {
        real = try fileops.realPath(gpa, current_path);
        dir_path = real.?;
        top = try fileops.topDir(gpa, real.?);
        if (!try fileops.isDiskMount(gpa, dvui.io, top.?)) {
            mode = .confirm_delete;
            return;
        }
        other_path = (try fileops.topTrash(gpa, dvui.io, top.?, std.os.linux.getuid(), true)) orelse return error.FileNotFound;
    }
    var trash_dir = if (other_path) |p| try std.Io.Dir.cwd().openDir(dvui.io, p, .{}) else try openTrashDir();
    defer trash_dir.close(dvui.io);
    var dir = try openCurrent();
    defer dir.close(dvui.io);
    var date_buf: [32]u8 = undefined;
    const date = try trashTimestamp(&date_buf);
    const near = cursor;
    var failure: ?anyerror = null;
    for (names.items) |name| {
        fileops.trash(gpa, dvui.io, dir, dir_path, name, trash_dir, top, date) catch |err| {
            failure = err;
        };
    }
    try reload(gpa, &.{});
    if (near) |i| {
        if (entries.items.len > 0) markOnly(@min(i, entries.items.len - 1));
    }
    if (failure) |err| return err;
    showInfo("ゴミ箱に入れました");
}

fn restoreSelected(gpa: std.mem.Allocator) !void {
    var failure: ?anyerror = null;
    for (marks.items, 0..) |m, i| {
        if (!m) continue;
        restoreOne(gpa, entries.items[i]) catch |err| {
            failure = err;
        };
    }
    try reload(gpa, &.{});
    if (failure) |err| return err;
    showInfo("元の場所に戻しました");
}

fn restoreOne(gpa: std.mem.Allocator, entry: Entry) !void {
    var trash_dir = try openPlace(entry.place);
    defer trash_dir.close(dvui.io);
    try fileops.restore(gpa, dvui.io, trash_dir, entry.name, entry.orig_path);
}

fn deleteSelected(gpa: std.mem.Allocator, all: bool) !void {
    var failure: ?anyerror = null;
    for (marks.items, 0..) |m, i| {
        if (!m and !all) continue;
        deleteOne(gpa, entries.items[i]) catch |err| {
            failure = err;
        };
    }
    try reload(gpa, &.{});
    if (failure) |err| return err;
    showInfo("完全に消しました");
}

fn deleteOne(gpa: std.mem.Allocator, entry: Entry) !void {
    if (view == .folder) {
        var dir = try openCurrent();
        defer dir.close(dvui.io);
        return moving.removeTree(dvui.io, dir, entry.name);
    }
    var trash_dir = try openPlace(entry.place);
    defer trash_dir.close(dvui.io);
    try fileops.deleteForever(gpa, dvui.io, trash_dir, entry.name);
}

fn freeNames(alloc: std.mem.Allocator, names: [][]u8) void {
    for (names) |n| alloc.free(n);
    alloc.free(names);
}

fn placedData(data: ?*anyopaque, mime: [*c]const u8, size: [*c]usize) callconv(.c) ?*const anyopaque {
    size.* = 0;
    const d: *const clip.Data = @ptrCast(@alignCast(data orelse return null));
    const bytes = d.get(std.mem.span(mime orelse return null)) orelse return null;
    size.* = bytes.len;
    return bytes.ptr;
}

fn placedGone(data: ?*anyopaque) callconv(.c) void {
    const d: *clip.Data = @ptrCast(@alignCast(data orelse return));
    d.deinit(job_gpa);
    job_gpa.destroy(d);
}

fn setClip(gpa: std.mem.Allocator, cut: bool) !void {
    if (view != .folder or markedCount() == 0) return;
    var names = try markedNames(gpa);
    defer names.deinit(gpa);
    const d = try job_gpa.create(clip.Data);
    d.* = clip.Data.make(job_gpa, current_path, names.items, cut) catch |err| {
        job_gpa.destroy(d);
        return err;
    };
    if (!cut) d.grant = portal.Grant.open(job_gpa, dvui.io, current_path, names.items);
    var mimes = [_][*c]const u8{ portal.mime, clip.uris, clip.gnome, clip.kde, clip.texts[0], clip.texts[1], clip.texts[2] };
    const offered = mimes[@intFromBool(d.grant == null)..];
    if (!sdl.SDL_SetClipboardData(placedData, placedGone, d, offered.ptr, offered.len)) return error.NoClipboard;
    showInfo(if (cut) "切り取りました" else "コピーしました");
}

fn forgetClip() void {
    var mimes = [_][*c]const u8{clip.mark};
    _ = sdl.SDL_SetClipboardData(placedData, null, null, &mimes, mimes.len);
}

fn readClip(gpa: std.mem.Allocator, mime: [:0]const u8) ?[]u8 {
    if (!sdl.SDL_HasClipboardData(mime)) return null;
    var len: usize = 0;
    const data = sdl.SDL_GetClipboardData(mime, &len) orelse return null;
    defer sdl.SDL_free(data);
    return gpa.dupe(u8, @as([*]const u8, @ptrCast(data))[0..len]) catch null;
}

fn readClipFiles(gpa: std.mem.Allocator) ?[]u8 {
    return readClip(gpa, clip.uris) orelse readClip(gpa, clip.gnome);
}

fn canPaste() bool {
    return sdl.SDL_HasClipboardData(clip.uris) or sdl.SDL_HasClipboardData(clip.gnome);
}

fn paste() !void {
    if (view != .folder) return;
    const gpa = dvui.currentWindow().gpa;
    const text = readClipFiles(gpa) orelse return;
    defer gpa.free(text);
    const from_gnome = readClip(gpa, clip.gnome);
    defer if (from_gnome) |t| gpa.free(t);
    const from_kde = readClip(gpa, clip.kde);
    defer if (from_kde) |t| gpa.free(t);
    const paths = try clip.parse(gpa, text);
    defer clip.freePaths(gpa, paths);
    if (paths.len == 0) return;
    try sendPaths(gpa, paths, current_path, clip.isCut(from_gnome, from_kde), std.hash.Wyhash.hash(0, text));
}

fn finishClip(gpa: std.mem.Allocator, hash: u64) void {
    const text = readClipFiles(gpa) orelse return;
    defer gpa.free(text);
    if (std.hash.Wyhash.hash(0, text) == hash) forgetClip();
}

fn sendToOther(gpa: std.mem.Allocator, cut: bool) !void {
    const other = split_pane orelse return;
    if (other.view != .folder) return;
    try sendMarked(gpa, other.current_path, cut);
}

fn transfer(gpa: std.mem.Allocator, dir: []const u8, names: []const []const u8, is_dirs: []const bool, dest: []const u8, cut: bool, from_clip: ?u64) !void {
    if (job != null) return error.Busy;
    for (names, is_dirs) |name, is_dir| {
        if (!is_dir) continue;
        const src_full = try std.fs.path.join(gpa, &.{ dir, name });
        defer gpa.free(src_full);
        if (fileops.isInside(src_full, dest)) return error.IntoItself;
    }

    const j = try job_gpa.create(Job);
    errdefer job_gpa.destroy(j);
    const src_dir = try job_gpa.dupe(u8, dir);
    errdefer job_gpa.free(src_dir);
    const dst_dir = try job_gpa.dupe(u8, dest);
    errdefer job_gpa.free(dst_dir);
    const own = try job_gpa.alloc([]u8, names.len);
    var filled: usize = 0;
    errdefer {
        for (own[0..filled]) |n| job_gpa.free(n);
        job_gpa.free(own);
    }
    for (names) |name| {
        own[filled] = try job_gpa.dupe(u8, name);
        filled += 1;
    }
    const dirs = try job_gpa.dupe(bool, is_dirs);
    errdefer job_gpa.free(dirs);
    j.* = .{
        .src_dir = src_dir,
        .dst_dir = dst_dir,
        .names = own,
        .is_dirs = dirs,
        .cut = cut,
        .from_clip = from_clip,
        .win = dvui.currentWindow(),
    };
    j.thread = try std.Thread.spawn(.{}, runJob, .{j});
    job = j;
    message = "";
}

fn stopJob() void {
    const j = job orelse return;
    j.progress.cancel.store(true, .monotonic);
    const step: std.os.linux.timespec = .{ .sec = 0, .nsec = 20 * std.time.ns_per_ms };
    for (0..1500) |_| {
        if (j.finished.load(.acquire)) return;
        _ = std.os.linux.nanosleep(&step, null);
    }
}

fn deinit(win: *dvui.Window) void {
    const gpa = win.gpa;
    if (job) |j| {
        j.progress.cancel.store(true, .monotonic);
        j.thread.join();
        job = null;
        freeJob(j);
    }
    stopThumbs();
    saveTab();
    for (tabs.items, 0..) |*t, i| if (i != tab_index) freeTab(gpa, t);
    tabs.deinit(gpa);
    closeSplit(gpa);
    gpa.free(watch_path);
    watch_path = &.{};
    for (thumb_tools.items) |t| gpa.free(t.text);
    thumb_tools.deinit(gpa);
    closeProps(gpa);
    clearOpenWith(gpa);
    open_with.deinit(gpa);
    for (templates.items) |t| gpa.free(t);
    templates.deinit(gpa);
    mime_globs.deinit(gpa);
    mime_subclasses.deinit(gpa);
    sdl.SDL_RemoveEventWatch(sdlWatch, null);
    app_win = null;
    freeExtPaths(gpa);
    ext_paths.deinit(gpa);
    if (drop_dest) |d| gpa.free(d);
    drop_dest = null;
    forgetPress(gpa);
    forgetBand(gpa);
    clearPaths(gpa, &history_back);
    history_back.deinit(gpa);
    clearPaths(gpa, &history_fwd);
    history_fwd.deinit(gpa);
    freeEntries(gpa, &entries);
    marks.deinit(gpa);
    freePlaces(gpa, &trash_places);
    freeDrives(gpa);
    for (labels) |label| gpa.free(label.path);
    gpa.free(labels);
    gpa.free(side_labels);
    for ([_][]const u8{ current_path, current_display, home_path, trash_path }) |text| {
        if (text.len > 0) gpa.free(text);
    }
}

fn runJob(j: *Job) void {
    runJobItems(j) catch |err| {
        j.failure = err;
    };
    j.finished.store(true, .release);
    dvui.refresh(j.win, @src(), null);
}

fn runJobItems(j: *Job) !void {
    const io = dvui.io;
    switch (j.kind) {
        .transfer => {},
        .extract => {
            for (j.names) |name| {
                const made = try archive.extract(job_gpa, io, j.dst_dir, name, if (j.text.len > 0) j.text else null, &j.progress);
                j.created.append(job_gpa, made) catch |err| {
                    job_gpa.free(made);
                    return err;
                };
                _ = j.items_done.fetchAdd(1, .monotonic);
                dvui.refresh(j.win, @src(), null);
            }
            return;
        },
        .pack => {
            const made = try archive.pack(job_gpa, io, j.dst_dir, j.names, j.text, &j.progress);
            errdefer job_gpa.free(made);
            return j.created.append(job_gpa, made);
        },
    }
    var src = try std.Io.Dir.cwd().openDir(io, j.src_dir, .{});
    defer src.close(io);
    var dst = try std.Io.Dir.cwd().openDir(io, j.dst_dir, .{});
    defer dst.close(io);

    const sizes = try job_gpa.alloc(u64, j.names.len);
    defer job_gpa.free(sizes);
    var total: u64 = 0;
    for (j.names, sizes) |name, *size| {
        size.* = fileops.measure(io, src, name, 0) catch 0;
        total += size.*;
    }
    j.progress.total.store(total, .monotonic);
    dvui.refresh(j.win, @src(), null);

    const options: moving.Options = .{ .progress = &j.progress, .report = &j.report };
    var finished_bytes: u64 = 0;
    for (j.names, j.is_dirs, sizes) |name, is_dir, size| {
        if (j.progress.cancel.load(.monotonic)) return error.Canceled;
        const new_name = (if (j.cut)
            moving.moveInto(job_gpa, io, src, name, dst, is_dir, options)
        else
            moving.copyInto(job_gpa, io, src, name, dst, is_dir, options)) catch |err| {
            if (j.names.len == 1 or !moving.canSkip(err)) return err;
            j.report.note(&j.report.skipped, name);
            continue;
        };
        j.created.append(job_gpa, new_name) catch |err| {
            job_gpa.free(new_name);
            return err;
        };
        finished_bytes += size;
        j.progress.done.store(finished_bytes, .monotonic);
        _ = j.items_done.fetchAdd(1, .monotonic);
        dvui.refresh(j.win, @src(), null);
    }
}

fn freeJob(j: *Job) void {
    job_gpa.free(j.src_dir);
    job_gpa.free(j.dst_dir);
    freeNames(job_gpa, j.names);
    job_gpa.free(j.is_dirs);
    if (j.kind == .extract) std.crypto.secureZero(u8, j.text);
    job_gpa.free(j.text);
    for (j.created.items) |n| job_gpa.free(n);
    j.created.deinit(job_gpa);
    job_gpa.destroy(j);
}

fn finishJob(gpa: std.mem.Allocator) void {
    const j = job orelse return;
    if (!j.finished.load(.acquire)) return;
    j.thread.join();
    job = null;
    defer freeJob(j);

    if (j.failure == null and j.cut) if (j.from_clip) |hash| finishClip(gpa, hash);
    const here = view == .folder and (std.mem.eql(u8, current_path, j.dst_dir) or (j.cut and std.mem.eql(u8, current_path, j.src_dir)));
    if (here and mode == .browse) {
        const keep: []const []const u8 = if (std.mem.eql(u8, current_path, j.dst_dir)) @ptrCast(j.created.items) else &.{};
        (if (markedCount() > 0) autoReload(gpa) else reload(gpa, keep)) catch |err| showError(err);
    }
    if (split_pane) |other| {
        const there = other.view == .folder and (std.mem.eql(u8, other.current_path, j.dst_dir) or (j.cut and std.mem.eql(u8, other.current_path, j.src_dir)));
        if (there) {
            const saved_mode = mode;
            swapPanes();
            mode = .browse;
            const keep: []const []const u8 = if (std.mem.eql(u8, current_path, j.dst_dir)) @ptrCast(j.created.items) else &.{};
            reload(gpa, keep) catch |err| showError(err);
            for (marks.items) |*m| m.* = false;
            swapPanes();
            mode = saved_mode;
        }
    }
    if (j.failure) |err| {
        if (err == error.Canceled) showInfo("やめました") else showError(err);
        if (j.kind == .extract and (err == error.NeedsPassword or err == error.WrongPassword) and view == .folder and mode == .browse and std.mem.eql(u8, current_path, j.dst_dir)) {
            askPassword(gpa, j.names[j.items_done.load(.monotonic)..]) catch |e| showError(e);
        }
    } else if (j.missing > 0) {
        message = std.fmt.bufPrint(&message_buf, "{s}。もう無かったものが{d}個あります", .{ if (j.cut) "移動が終わりました" else "コピーが終わりました", j.missing }) catch "";
        message_is_error = true;
    } else if (j.report.left() > 0) {
        const what = if (!j.cut) "コピーが終わりました。コピーできなかったもの" else if (j.report.kept > 0) "移動が終わりました。元に残したもの" else "移動が終わりました。移動できず元に残したもの";
        message = std.fmt.bufPrint(&message_buf, "{s}が{d}個あります({s} など)", .{ what, j.report.left(), moving.cutName(j.report.exampleName(), 60) }) catch what;
        message_is_error = true;
    } else {
        showInfo(if (j.kind == .extract) "展開しました" else if (j.kind == .pack) "圧縮しました" else if (j.cut) "移動が終わりました" else "コピーが終わりました");
    }
}

fn askPassword(gpa: std.mem.Allocator, names: []const []u8) !void {
    clearPaths(gpa, &password_archives);
    for (names) |n| {
        const own = try gpa.dupe(u8, n);
        errdefer gpa.free(own);
        try password_archives.append(gpa, own);
    }
    startNameInput(.password, "", 0);
}

fn archivesMarked() bool {
    var any = false;
    for (entries.items, marks.items) |e, m| {
        if (!m) continue;
        if (e.is_dir or !archive.isArchive(e.name)) return false;
        any = true;
    }
    return any;
}

fn startArchiveJob(kind: @FieldType(Job, "kind"), names: []const []const u8, text: []const u8) !void {
    if (job != null) return error.Busy;
    if (names.len == 0) return;
    const j = try job_gpa.create(Job);
    errdefer job_gpa.destroy(j);
    const src_dir = try job_gpa.dupe(u8, current_path);
    errdefer job_gpa.free(src_dir);
    const dst_dir = try job_gpa.dupe(u8, current_path);
    errdefer job_gpa.free(dst_dir);
    const list = try job_gpa.alloc([]u8, names.len);
    var filled: usize = 0;
    errdefer {
        for (list[0..filled]) |n| job_gpa.free(n);
        job_gpa.free(list);
    }
    for (names) |n| {
        list[filled] = try job_gpa.dupe(u8, n);
        filled += 1;
    }
    const is_dirs = try job_gpa.alloc(bool, names.len);
    errdefer job_gpa.free(is_dirs);
    @memset(is_dirs, false);
    const own = try job_gpa.dupe(u8, text);
    errdefer job_gpa.free(own);
    j.* = .{ .src_dir = src_dir, .dst_dir = dst_dir, .names = list, .is_dirs = is_dirs, .cut = false, .kind = kind, .text = own, .win = dvui.currentWindow() };
    j.thread = try std.Thread.spawn(.{}, runJob, .{j});
    job = j;
    showInfo("");
}

fn extractMarked(gpa: std.mem.Allocator) !void {
    var names = try markedNames(gpa);
    defer names.deinit(gpa);
    try startArchiveJob(.extract, names.items, "");
}

fn submitArchive(gpa: std.mem.Allocator) !void {
    const name = enteredName();
    if (name.len == 0) return;
    if (mode == .password) {
        try startArchiveJob(.extract, password_archives.items, name);
        std.crypto.secureZero(u8, &name_buf);
        clearPaths(gpa, &password_archives);
    } else {
        if (!archive.canPack(name)) return error.UnknownFormat;
        var dir = try openCurrent();
        defer dir.close(dvui.io);
        if (fileops.exists(dvui.io, dir, name)) return error.AlreadyExists;
        var names = try markedNames(gpa);
        defer names.deinit(gpa);
        try startArchiveJob(.pack, names.items, name);
    }
    mode = .browse;
}

fn startPack() void {
    const one = singleMarked();
    const base = if (one) |e| fileops.splitExt(e.name, e.is_dir)[0] else std.fs.path.basename(current_path);
    var buf: [300]u8 = undefined;
    const name = std.fmt.bufPrint(&buf, "{s}.zip", .{if (base.len > 0) base else "まとめ"}) catch "まとめ.zip";
    startNameInput(.pack, name, name.len - ".zip".len);
}

const MenuEntry = struct { text: []const u8, action: Action };

fn contextEntries(buf: *[19]MenuEntry) []const MenuEntry {
    var n: usize = 0;
    const marked = markedCount();
    const list = [_]struct { ok: bool, text: []const u8, action: Action }{
        .{ .ok = view == .folder and marked == 1 and !archivesMarked(), .text = "開く", .action = .open },
        .{ .ok = view == .folder and archivesMarked(), .text = "ここに展開", .action = .extract },
        .{ .ok = view == .folder and singleMarked() != null and singleMarked().?.is_dir, .text = "新しいタブで開く", .action = .open_in_tab },
        .{ .ok = view == .folder and marked == 1, .text = "名前を変える", .action = .rename },
        .{ .ok = view == .folder and marked > 0, .text = "コピー", .action = .copy },
        .{ .ok = view == .folder and marked > 0, .text = "切り取り", .action = .cut },
        .{ .ok = view == .folder and canPaste(), .text = "貼り付け", .action = .paste },
        .{ .ok = view == .folder and marked > 0 and split_pane != null, .text = "もう片方へコピー", .action = .copy_other },
        .{ .ok = view == .folder and marked > 0 and split_pane != null, .text = "もう片方へ移動", .action = .move_other },
        .{ .ok = view == .folder and marked > 0, .text = "圧縮する", .action = .pack },
        .{ .ok = view == .folder and marked > 0, .text = "ゴミ箱へ", .action = .trash },
        .{ .ok = view == .folder and marked == 0, .text = "新しいフォルダ", .action = .new_folder },
        .{ .ok = view == .folder and marked == 0, .text = "新しいファイル", .action = .new_file },
        .{ .ok = view == .folder and (marked == 0 or (singleMarked() != null and singleMarked().?.is_dir)), .text = "ターミナルで開く", .action = .terminal },
        .{ .ok = view == .folder and marked == 0, .text = if (show_hidden) "隠しファイルを隠す" else "隠しファイルを表示", .action = .toggle_hidden },
        .{ .ok = view == .folder, .text = "プロパティ", .action = .properties },
        .{ .ok = view == .trash and marked > 0, .text = "元の場所に戻す", .action = .restore },
        .{ .ok = view == .trash and marked > 0, .text = "完全に消す", .action = .ask_delete },
        .{ .ok = view == .trash and marked == 0 and entries.items.len > 0, .text = "ゴミ箱を空にする", .action = .ask_empty },
    };
    for (list) |item| {
        if (!item.ok or n == buf.len) continue;
        buf[n] = .{ .text = item.text, .action = item.action };
        n += 1;
    }
    return buf[0..n];
}

const Action = enum { none, back, forward, goto_path, up, enter, open, new_folder, rename, trash, copy, cut, paste, submit, cancel, select_all, clear_marks, filter, clear_filter, open_with, properties, new_file, terminal, from_template, show_grid, show_list, refresh, new_tab, close_tab, next_tab, prev_tab, select_tab, open_in_tab, toggle_split, copy_other, move_other, toggle_hidden, restore, ask_delete, ask_empty, delete, empty, go_home, go_trash, extract, pack };

fn run(gpa: std.mem.Allocator, action: Action, next_path: *?[]const u8, open_path: *?[]const u8) !void {
    switch (action) {
        .none => {},
        .back => if (history_back.pop()) |p| {
            next_path.* = p;
            nav = .back;
        },
        .forward => if (history_fwd.pop()) |p| {
            next_path.* = p;
            nav = .forward;
        },
        .goto_path => startNameInput(.goto, current_path, current_path.len),
        .up => switch (view) {
            .folder => if (std.fs.path.dirname(current_path)) |parent| {
                next_path.* = try gpa.dupe(u8, parent);
            },
            .trash => next_path.* = try gpa.dupe(u8, current_path),
        },
        .enter, .open => {
            if (view != .folder) return;
            const entry = cursorEntry() orelse return;
            if (!entry.is_dir and archive.isArchive(entry.name)) return startArchiveJob(.extract, &.{entry.name}, "");
            const full = try std.fs.path.join(gpa, &.{ current_path, entry.name });
            if (entry.is_dir) next_path.* = full else open_path.* = full;
        },
        .new_folder => if (view == .folder) startNameInput(.new_folder, "新しいフォルダ", "新しいフォルダ".len),
        .rename => if (view == .folder) {
            if (singleMarked()) |entry| startNameInput(.rename, entry.name, fileops.splitExt(entry.name, entry.is_dir)[0].len);
        },
        .trash => switch (view) {
            .folder => try trashSelected(gpa),
            .trash => if (markedCount() > 0) {
                mode = .confirm_delete;
            },
        },
        .copy => try setClip(gpa, false),
        .cut => try setClip(gpa, true),
        .paste => try paste(),
        .submit => switch (mode) {
            .goto => try submitGoto(gpa, next_path),
            .pack, .password => try submitArchive(gpa),
            else => try submitName(gpa),
        },
        .cancel => {
            if (mode == .password) std.crypto.secureZero(u8, &name_buf);
            mode = .browse;
        },
        .extract => try extractMarked(gpa),
        .pack => startPack(),
        .select_all => for (marks.items, 0..) |*m, i| {
            m.* = visible(i);
        },
        .filter => {
            filter_focus = true;
            dvui.refresh(null, @src(), null);
        },
        .clear_filter => {
            closeFilter();
            dvui.focusWidget(null, null, null);
        },
        .properties => try openProps(gpa, dvui.currentWindow()),
        .show_grid => layout = .grid,
        .new_tab => if (view == .folder) try newTab(gpa, current_path, true) else try newTab(gpa, home_path, true),
        .toggle_split => if (split_pane != null) closeSplit(gpa) else try openSplit(gpa),
        .copy_other => try sendToOther(gpa, false),
        .move_other => try sendToOther(gpa, true),
        .close_tab => {
            const i = tab_choice orelse tab_index;
            tab_choice = null;
            closeTab(gpa, i);
        },
        .next_tab => if (tabs.items.len > 1) switchTab((tab_index + 1) % tabs.items.len),
        .prev_tab => if (tabs.items.len > 1) switchTab((tab_index + tabs.items.len - 1) % tabs.items.len),
        .select_tab => if (tab_choice) |i| {
            tab_choice = null;
            switchTab(i);
        },
        .open_in_tab => {
            const i = open_in_tab_row orelse cursor orelse return;
            open_in_tab_row = null;
            if (view != .folder or i >= entries.items.len or !entries.items[i].is_dir) return;
            const path = try std.fs.path.join(gpa, &.{ current_path, entries.items[i].name });
            defer gpa.free(path);
            try newTab(gpa, path, false);
        },
        .refresh => {
            var keep: std.ArrayList([]const u8) = .empty;
            defer {
                for (keep.items) |n| gpa.free(n);
                keep.deinit(gpa);
            }
            for (entries.items, marks.items) |entry, m| if (m) try keep.append(gpa, try keyOf(gpa, entry));
            cursor = null;
            try reload(gpa, keep.items);
        },
        .show_list => layout = .list,
        .new_file => if (view == .folder) startNameInput(.new_file, "新しいファイル.txt", "新しいファイル".len),
        .terminal => if (view == .folder) try openTerminal(gpa),
        .from_template => if (template_choice) |k| {
            template_choice = null;
            if (k < templates.items.len) try fromTemplate(gpa, templates.items[k]);
        },
        .open_with => if (launch_choice) |k| {
            launch_choice = null;
            const entry = singleMarked() orelse return;
            if (k >= open_with.items.len) return;
            const path = try std.fs.path.join(gpa, &.{ current_path, entry.name });
            defer gpa.free(path);
            try spawnDetached(&.{ "gio", "launch", open_with.items[k].path, path });
        },
        .clear_marks => @memset(marks.items, false),
        .toggle_hidden => {
            show_hidden = !show_hidden;
            if (view == .folder) {
                var keep = try markedNames(gpa);
                defer keep.deinit(gpa);
                const copies = try gpa.alloc([]const u8, keep.items.len);
                defer gpa.free(copies);
                var made: usize = 0;
                defer for (copies[0..made]) |n| gpa.free(n);
                for (keep.items) |n| {
                    copies[made] = try gpa.dupe(u8, n);
                    made += 1;
                }
                try reload(gpa, copies);
            }
        },
        .restore => try restoreSelected(gpa),
        .ask_delete => if (markedCount() > 0) {
            mode = .confirm_delete;
        },
        .ask_empty => if (entries.items.len > 0) {
            mode = .confirm_empty;
        },
        .delete => try deleteSelected(gpa, false),
        .empty => try deleteSelected(gpa, true),
        .go_home => next_path.* = try gpa.dupe(u8, home_path),
        .go_trash => {
            closeFilter();
            try openTrash(gpa);
        },
    }
}

fn repeats(a: Action) bool {
    return switch (a) {
        .none, .up, .back, .forward, .next_tab, .prev_tab => true,
        else => false,
    };
}

fn keyAction(ke: dvui.Event.Key) Action {
    if (mode != .browse) {
        return switch (ke.code) {
            .escape => .cancel,
            .enter => if (mode == .confirm_delete) .delete else if (mode == .confirm_empty) .empty else .none,
            else => .none,
        };
    }
    const ctrl = ke.mod.control();
    const alt = ke.mod.alt();
    return switch (ke.code) {
        .left => if (alt) .back else .none,
        .right => if (alt) .forward else .none,
        .up => if (alt) .up else .none,
        .l => if (ctrl) .goto_path else .none,
        .enter => if (alt) .properties else .enter,
        .backspace => .up,
        .f2 => .rename,
        .f4 => if (ke.mod.shift()) .terminal else .none,
        .f5 => if (ke.mod.shift()) .copy_other else .refresh,
        .f6 => if (ke.mod.shift()) .move_other else .none,
        .f3 => .toggle_split,
        .t => if (ctrl) .new_tab else .none,
        .w => if (ctrl) .close_tab else .none,
        .tab => if (ctrl) (if (ke.mod.shift()) .prev_tab else .next_tab) else .none,
        .page_down => if (ctrl) .next_tab else .none,
        .page_up => if (ctrl) .prev_tab else .none,
        .r => if (ctrl) .refresh else .none,
        .one, .kp_1 => if (ctrl) .show_grid else .none,
        .two, .three, .kp_2, .kp_3 => if (ctrl) .show_list else .none,
        .delete => .trash,
        .escape => if (filter_on or typing()) .clear_filter else .clear_marks,
        .f, .i => if (ctrl) .filter else .none,
        .a => if (ctrl) .select_all else .none,
        .h => if (ctrl) .toggle_hidden else .none,
        .c => if (ctrl) .copy else .none,
        .x => if (ctrl) .cut else .none,
        .v => if (ctrl) .paste else .none,
        .n => if (ctrl and ke.mod.shift()) .new_folder else .none,
        else => .none,
    };
}

fn moveCursor(delta: i32, extend: bool) void {
    var count: usize = 0;
    var pos: ?usize = null;
    for (0..entries.items.len) |i| {
        if (!visible(i)) continue;
        if (cursor == i) pos = count;
        count += 1;
    }
    if (count == 0) return;
    const cur: i64 = if (pos) |p| @intCast(p) else if (delta > 0) -1 else @intCast(count);
    const want: usize = @intCast(std.math.clamp(cur + @as(i64, delta), 0, @as(i64, @intCast(count - 1))));
    var next: usize = 0;
    var k: usize = 0;
    for (0..entries.items.len) |i| {
        if (!visible(i)) continue;
        if (k == want) {
            next = i;
            break;
        }
        k += 1;
    }
    if (extend) {
        const a = anchor orelse next;
        markRange(a, next);
        anchor = a;
        cursor = next;
    } else {
        markOnly(next);
    }
    scroll_to_cursor = true;
}

fn clickRow(i: usize, mod: dvui.enums.Mod) Action {
    if (mod.control()) {
        marks.items[i] = !marks.items[i];
        cursor = i;
        anchor = i;
        last_click = 0;
        return .none;
    }
    if (mod.shift()) {
        const a = anchor orelse i;
        markRange(a, i);
        anchor = a;
        cursor = i;
        last_click = 0;
        return .none;
    }
    const now = dvui.frameTimeNS();
    const which = std.hash.Wyhash.hash(1, entries.items[i].name) | 1;
    const double = last_click == which and now - last_click_time < double_click_ns;
    markOnly(i);
    if (double) {
        last_click = 0;
        return .open;
    }
    last_click = which;
    last_click_time = now;
    return .none;
}

fn dirGlyph(rank: usize) kit.Glyph {
    return if (rank < 9) @fromBackingInt(@intCast(rank + 1)) else .folder;
}

fn hasExt(name: []const u8, exts: []const []const u8) bool {
    const ext = std.fs.path.extension(name);
    if (ext.len < 2) return false;
    for (exts) |e| {
        if (std.ascii.eqlIgnoreCase(ext[1..], e)) return true;
    }
    return false;
}

fn entryGlyph(entry: Entry) kit.Glyph {
    if (entry.is_dir) return if (entry.user_dir) |d| dirGlyph(d.rank) else .folder;
    if (hasExt(entry.name, &.{ "png", "jpg", "jpeg", "gif", "webp", "avif", "svg", "bmp", "jxl" })) return .image;
    if (hasExt(entry.name, &.{ "mp3", "flac", "ogg", "opus", "wav", "m4a", "aac" })) return .music;
    if (hasExt(entry.name, &.{ "mp4", "mkv", "webm", "mov", "avi" })) return .video;
    if (hasExt(entry.name, &.{ "txt", "md", "pdf", "odt", "ods", "odp", "doc", "docx", "xls", "xlsx", "csv", "epub" })) return .doc;
    if (hasExt(entry.name, &.{ "c", "h", "cpp", "zig", "zon", "rs", "go", "py", "js", "ts", "html", "css", "json", "toml", "yaml", "yml", "xml", "sh", "lua", "java" })) return .code;
    if (archive.isArchive(entry.name)) return .zip;
    return .file;
}

fn pathGlyph(path: []const u8) kit.Glyph {
    if (std.mem.eql(u8, path, home_path)) return .home;
    if (userdirs.find(labels, path)) |l| return dirGlyph(l.rank);
    if (std.mem.eql(u8, path, "/")) return .drive;
    for (drives.items) |d| if (std.mem.eql(u8, path, d)) return .drive;
    return .folder;
}

fn within(path: []const u8, dir: []const u8) bool {
    const rest = std.mem.cutPrefix(u8, path, dir) orelse return false;
    return rest.len == 0 or rest[0] == '/' or std.mem.endsWith(u8, dir, "/");
}

fn freeExtPaths(gpa: std.mem.Allocator) void {
    for (ext_paths.items) |p| gpa.free(p);
    ext_paths.clearRetainingCapacity();
}

fn wayland(name: [*c]const u8) ?*anyopaque {
    const window = sdl.SDL_GetWindows(null);
    if (window == null) return null;
    defer sdl.SDL_free(@ptrCast(window));
    return sdl.SDL_GetPointerProperty(sdl.SDL_GetWindowProperties(window[0]), name, null);
}

fn wakeUp() void {
    if (app_win) |win| dvui.refresh(win, @src(), null);
}

fn ownDrop(gpa: std.mem.Allocator) bool {
    const l = drag_load orelse return false;
    if (l.names.len != ext_paths.items.len) return false;
    for (l.names, ext_paths.items) |name, path| {
        const full = std.fs.path.join(gpa, &.{ l.dir, name }) catch return false;
        defer gpa.free(full);
        if (std.mem.eql(u8, full, path)) continue;
        const a = fileops.realPath(gpa, full) catch return false;
        defer gpa.free(a);
        const b = fileops.realPath(gpa, path) catch return false;
        defer gpa.free(b);
        if (!std.mem.eql(u8, a, b)) return false;
    }
    return true;
}

fn sendOut(gpa: std.mem.Allocator) bool {
    const l = drag_load orelse return false;
    const data = clip.Data.make(gpa, l.dir, @ptrCast(l.names), false) catch return false;
    gpa.free(data.marked);
    gpa.free(data.plain);
    const grant = portal.Grant.open(gpa, dvui.io, l.dir, @ptrCast(l.names));
    if (away.start(gpa, wayland(sdl.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER), data.list, grant)) return true;
    if (grant) |g| g.close();
    gpa.free(data.list);
    return false;
}

fn sdlWatch(_: ?*anyopaque, ev: [*c]sdl.SDL_Event) callconv(.c) bool {
    const win = app_win orelse return true;
    const e = ev.*;
    switch (e.type) {
        sdl.SDL_EVENT_DROP_BEGIN => {
            freeExtPaths(win.gpa);
            ext_hover = null;
        },
        sdl.SDL_EVENT_DROP_POSITION => ext_hover = .{ .x = e.drop.x, .y = e.drop.y },
        sdl.SDL_EVENT_DROP_FILE => {
            if (e.drop.data != null) {
                var buf: [std.fs.max_path_bytes]u8 = undefined;
                const dup = win.gpa.dupe(u8, tamamo_theme.app.landed(&buf, std.mem.span(e.drop.data))) catch return true;
                ext_paths.append(win.gpa, dup) catch win.gpa.free(dup);
            }
            ext_hover = .{ .x = e.drop.x, .y = e.drop.y };
        },
        sdl.SDL_EVENT_DROP_COMPLETE => {
            if (ext_paths.items.len > 0) {
                ext_drop_at = .{ .x = e.drop.x, .y = e.drop.y };
                ext_shift = (sdl.SDL_GetModState() & sdl.SDL_KMOD_SHIFT) != 0;
                ext_copy = (sdl.SDL_GetModState() & sdl.SDL_KMOD_CTRL) != 0;
            }
            ext_hover = null;
        },
        sdl.SDL_EVENT_CLIPBOARD_UPDATE => {},
        else => return true,
    }
    dvui.refresh(win, @src(), null);
    return true;
}

const Band = struct {
    uid: u64,
    gen: u64,
    from: dvui.Point,
    p: dvui.Point.Physical,
    press: dvui.Point.Physical,
    how: enum { only, add, flip },
    before: []bool,
    blank: bool,
    on: bool = false,

    fn rect(self: *const Band, to: dvui.Point) dvui.Rect {
        const x = @min(self.from.x, to.x);
        const y = @min(self.from.y, to.y);
        return .{ .x = x, .y = y, .w = @max(self.from.x, to.x) - x, .h = @max(self.from.y, to.y) - y };
    }
};

fn forgetBand(gpa: std.mem.Allocator) void {
    if (band) |b| gpa.free(b.before);
    band = null;
}

fn bandPoint(p: dvui.Point.Physical, field: dvui.RectScale, scrolled: f32) dvui.Point {
    return .{ .x = (p.x - field.r.x) / field.s, .y = (p.y - field.r.y) / field.s + scrolled };
}

fn bandSpeed(p: f32, top: f32, bottom: f32, s: f32) f32 {
    const edge = 24 * s;
    if (p < top + edge) return -@min(top + edge - p, 120 * s) / s * 10;
    if (p > bottom - edge) return @min(p - bottom + edge, 120 * s) / s * 10;
    return 0;
}

fn markBand(b: *const Band, area: dvui.Rect, grid: bool, cols: usize, row_h: f32, tile_w: f32, pad: f32) void {
    var vk: usize = 0;
    var near: ?usize = null;
    const down = area.y + area.h > b.from.y + 0.5;
    var moved = false;
    defer if (moved) dvui.refresh(null, @src(), null);
    for (entries.items, marks.items, 0..) |_, *m, i| {
        const was = b.before[i];
        const old = m.*;
        defer moved = moved or m.* != old;
        m.* = was and b.how != .only;
        if (!visible(i)) continue;
        defer vk += 1;
        const y = pad + @as(f32, @floatFromInt(vk / cols)) * row_h;
        var cell: dvui.Rect = .{ .x = area.x, .y = y, .w = 1, .h = row_h };
        if (grid) cell = .{ .x = pad + @as(f32, @floatFromInt(vk % cols)) * tile_w + 10, .y = y + 6, .w = tile_w - 20, .h = row_h - 14 };
        if (cell.x > area.x + area.w or cell.x + cell.w <= area.x or cell.y >= area.y + area.h or cell.y + cell.h <= area.y) continue;
        m.* = if (b.how == .flip) !was else true;
        if (near == null or down) near = i;
    }
    if (near) |i| {
        cursor = i;
        anchor = i;
    }
}

fn forgetPress(gpa: std.mem.Allocator) void {
    if (drag_press) |dp| gpa.free(dp.name);
    drag_press = null;
}

fn rowNamed(name: []const u8) ?usize {
    for (entries.items, 0..) |e, i| if (std.mem.eql(u8, e.name, name)) return i;
    return null;
}

fn naturalToPhysical(p: dvui.Point.Natural) dvui.Point.Physical {
    const k = dvui.windowNaturalScale();
    return .{ .x = p.x * k, .y = p.y * k };
}

fn sendPaths(gpa: std.mem.Allocator, paths: []const []const u8, dest: []const u8, cut: bool, from_clip: ?u64) !void {
    const first = std.fs.path.dirname(paths[0]) orelse return;
    const together = for (paths) |p| {
        if (!std.mem.eql(u8, std.fs.path.dirname(p) orelse "", first)) break false;
    } else true;
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    var dirs: std.ArrayList(bool) = .empty;
    defer dirs.deinit(gpa);
    var stay = false;
    var missing: usize = 0;
    for (paths) |p| {
        const dir = std.fs.path.dirname(p) orelse continue;
        if ((cut or from_clip == null) and fileops.sameFolder(dir, dest)) {
            stay = true;
            continue;
        }
        const st = std.Io.Dir.cwd().statFile(dvui.io, p, .{}) catch
            std.Io.Dir.cwd().statFile(dvui.io, p, .{ .follow_symlinks = false }) catch {
            missing += 1;
            continue;
        };
        try names.append(gpa, if (together) std.fs.path.basename(p) else p[1..]);
        try dirs.append(gpa, st.kind == .directory);
    }
    if (names.items.len == 0) {
        if (!stay) return error.FileNotFound;
        if (from_clip) |hash| finishClip(gpa, hash);
        return;
    }
    try transfer(gpa, if (together) first else "/", names.items, dirs.items, dest, cut, from_clip);
    job.?.missing = missing;
}

fn takeLoad(gpa: std.mem.Allocator) !void {
    freeLoad(gpa);
    var names: std.ArrayList([]u8) = .empty;
    var is_dirs: std.ArrayList(bool) = .empty;
    errdefer {
        freeList(gpa, &names);
        is_dirs.deinit(gpa);
    }
    const n = markedCount();
    try names.ensureTotalCapacityPrecise(gpa, n);
    try is_dirs.ensureTotalCapacityPrecise(gpa, n);
    for (entries.items, marks.items) |entry, m| if (m) {
        names.appendAssumeCapacity(try gpa.dupe(u8, entry.name));
        is_dirs.appendAssumeCapacity(entry.is_dir);
    };
    const dir = try gpa.dupe(u8, current_path);
    drag_load = .{ .dir = dir, .names = names.toOwnedSliceAssert(), .is_dirs = is_dirs.toOwnedSliceAssert() };
}

fn freeLoad(gpa: std.mem.Allocator) void {
    const l = drag_load orelse return;
    drag_load = null;
    gpa.free(l.dir);
    for (l.names) |n| gpa.free(n);
    gpa.free(l.names);
    gpa.free(l.is_dirs);
}

fn dropLoad(gpa: std.mem.Allocator, dest: []const u8, cut: bool) !void {
    const l = drag_load orelse return;
    if (l.names.len == 0 or fileops.sameFolder(l.dir, dest)) return;
    try transfer(gpa, l.dir, @ptrCast(l.names), l.is_dirs, dest, cut, null);
}

fn sendMarked(gpa: std.mem.Allocator, dest: []const u8, cut: bool) !void {
    if (view != .folder or markedCount() == 0 or fileops.sameFolder(current_path, dest)) return;
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    var dirs: std.ArrayList(bool) = .empty;
    defer dirs.deinit(gpa);
    for (marks.items, 0..) |m, i| {
        if (!m) continue;
        try names.append(gpa, entries.items[i].name);
        try dirs.append(gpa, entries.items[i].is_dir);
    }
    try transfer(gpa, current_path, names.items, dirs.items, dest, cut, null);
}

fn dropExternal(gpa: std.mem.Allocator, dest: []const u8, cut: bool) !void {
    if (ext_paths.items.len == 0) return;
    try sendPaths(gpa, ext_paths.items, dest, cut, null);
}

fn setDropDest(gpa: std.mem.Allocator, path: []const u8, hint: DropHint) void {
    const dup = gpa.dupe(u8, path) catch return;
    if (drop_dest) |d| gpa.free(d);
    drop_dest = dup;
    drop_hint = hint;
}

fn typing() bool {
    return filter_id != null and dvui.focusedWidgetId() == filter_id;
}

fn listKeys() void {
    const grid = layout == .grid and view == .folder;
    const field = typing();
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .key) continue;
        const ke = e.evt.key;
        if (ke.action == .up or ke.mod.alt() or ke.mod.control()) continue;
        const line: i32 = if (grid) @intCast(grid_cols) else 1;
        const page = if (list_id) |id| pageLines(id, grid) else 1;
        const delta: i32 = switch (ke.code) {
            .up => -line,
            .down => line,
            .left => if (grid and !field) -1 else continue,
            .right => if (grid and !field) 1 else continue,
            .home => if (field) continue else -std.math.maxInt(i32),
            .end => if (field) continue else std.math.maxInt(i32),
            .page_up => -line * page,
            .page_down => line * page,
            else => continue,
        };
        moveCursor(delta, ke.mod.shift());
        e.handled = true;
        dvui.refresh(null, @src(), null);
    }
}

fn pageLines(pane_id: dvui.Id, grid: bool) i32 {
    const sizes = dvui.dataGet(null, pane_id, "row_size", [2]f32) orelse return 1;
    const si = dvui.dataGet(null, pane_id, "scroll", dvui.ScrollInfo) orelse return 1;
    const h = if (grid) sizes[1] else sizes[0];
    if (h <= 0) return 1;
    return @max(1, @as(i32, @intFromFloat(si.viewport.h / h)) - 1);
}

const row_height = 35;

fn columns(whole: f32) struct { middle: f32, last: f32 } {
    const k = @max(1, tamamo_theme.current.font_size / 17);
    const room = whole / k;
    if (view == .trash) return .{ .middle = if (room > 420) k * @min(240, (room - 190) * 0.45) else 0, .last = if (room > 300) k * 150 else 0 };
    return .{ .middle = if (room > 340) k * 150 else 0, .last = if (room > 440) k * 96 else 0 };
}

fn cellText(src: std.lang.SourceLocation, text: []const u8, width: f32, align_x: f32, color: dvui.ColorOrGradient) void {
    dvui.labelNoFmt(src, text, .{ .align_x = align_x }, .{ .font = look.font(13.5), .gravity_x = 1, .gravity_y = 0.5, .padding = .{}, .margin = .{ .x = 12 }, .min_size_content = .{ .w = width - 12 }, .max_size_content = .width(width - 12), .color_text = color });
}

fn sortBy(gpa: std.mem.Allocator, key: SortKey) !void {
    sort_key = key;
    var keep = try markedNames(gpa);
    defer keep.deinit(gpa);
    std.mem.sort(Entry, entries.items, {}, lessThan);
    @memset(marks.items, false);
    for (entries.items, 0..) |entry, i| {
        for (keep.items) |n| {
            if (n.ptr == entry.name.ptr) marks.items[i] = true;
        }
    }
    cursor = null;
    anchor = null;
    stopThumbs();
}

fn headCell(gpa: std.mem.Allocator, key: ?SortKey, text: []const u8, width: ?f32, align_x: f32, font: dvui.Font) void {
    var bw: dvui.ButtonWidget = undefined;
    var opts: dvui.Options = .{ .id_extra = text.len + @as(usize, text[3]) * 256, .background = false, .margin = .{}, .padding = .{}, .gravity_y = 0.5, .label = .{ .text = text } };
    if (width) |w| {
        opts.gravity_x = 1;
        opts.margin = .{ .x = 12 };
        opts.min_size_content = .{ .w = w - 12, .h = 30 };
        opts.max_size_content = .width(w - 12);
    } else opts.min_size_content = .{ .h = 30 };
    bw.init(@src(), .{ .draw_focus = false }, opts);
    defer bw.deinit();
    if (key != null) bw.processEvents();
    const on = key != null and key.? == sort_key;
    const lit = look.warm(bw.data().id, key != null and look.aimed(&bw));
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = align_x, .gravity_y = 0.5 });
    defer line.deinit();
    dvui.labelNoFmt(@src(), text, .{}, .{ .font = font, .padding = .{}, .gravity_y = 0.5, .color_text = .{ .color = if (on) look.ink else look.dim.lerp(look.ink, lit) } });
    if (on) {
        const mark = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 8, .h = 8 }, .margin = .{ .x = 6 }, .gravity_y = 0.5 });
        look.Pen.middle(mark.contentRectScale()).diamond(0, 0, 3, look.accent);
    }
    if (bw.clicked()) if (key) |k| sortBy(gpa, k) catch |err| showError(err);
}

fn listHead(gpa: std.mem.Allocator, room: f32, small: dvui.Font) void {
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .x = 16, .w = 18 }, .min_size_content = .{ .h = 30 } });
    defer line.deinit();
    const wide = columns(room - 34);
    const folder = view == .folder;
    if (wide.last > 0) headCell(gpa, if (folder) .size else null, if (folder) "大きさ" else "捨てた日時", wide.last, 1, small);
    if (wide.middle > 0) headCell(gpa, if (folder) .modified else null, if (folder) "更新した日時" else "元の場所", wide.middle, 0, small);
    headCell(gpa, if (folder) .name else null, "名前", null, 0, small);
}

fn onTop(p: dvui.Point.Physical) bool {
    return dvui.currentWindow().subwindows.windowFor(p) == dvui.subwindowCurrentId();
}

fn paneView(gpa: std.mem.Allocator, font: dvui.Font, small: dvui.Font, note: dvui.ColorOrGradient, active: bool, split: bool, action: *Action, pressed: *bool, dropping: ?dvui.Point.Physical, last_hint: ?DropHint) !void {
    const drop_p = if (dropping) |p| if (onTop(p)) p else null else null;
    const grid = layout == .grid and view == .folder;
    if (grid) {
        if (thumb_job) |j| if (j.gen != entries_gen) stopThumbs();
        if (thumb_job == null) startThumbs(dvui.currentWindow()) catch {};
    } else stopThumbs();
    const pane_hint = if (last_hint) |h| h.uid == tab_uid and h.row == null else false;
    var column = dvui.box(@src(), .{}, .{ .expand = .both, .id_extra = tab_uid, .border = if (pane_hint) .all(2) else if (split) .all(1) else null, .color_border = if (pane_hint) .{ .color = dvui.themeGet().focus } else if (active) null else .transparent, .corners = if (split) .all(tamamo_theme.current.radius.control) else null, .margin = if (split) .all(2) else null });
    defer column.deinit();
    for (dvui.events()) |*e| {
        if (e.handled) continue;
        switch (e.evt) {
            .mouse => |me| if (me.action == .press and onTop(me.p) and column.data().borderRectScale().r.contains(me.p)) {
                pressed.* = true;
            },
            else => {},
        }
    }
    if (drop_p) |p| if (view == .folder and column.data().borderRectScale().r.contains(p)) setDropDest(gpa, current_path, .{ .uid = tab_uid, .row = null });
    if (split) {
        dvui.label(@src(), "{s}", .{if (view == .trash) "ゴミ箱" else current_display}, .{ .font = small, .expand = .horizontal, .padding = .{ .x = 8, .y = 2, .w = 8, .h = 2 }, .color_text = if (active) null else note });
    }
    if (filter_on) pruneHidden();
    if (active) list_id = column.data().id;
    if (active and mode == .browse and !typing()) dvui.wantTextInput(column.data().contentRectScale().r.toNatural());
    if (entries.items.len == 0) {
        dvui.label(@src(), "{s}", .{if (view == .trash) "ゴミ箱は空です" else "空のフォルダです"}, .{ .font = small, .padding = .{ .x = 16, .y = 22 }, .color_text = note });
    } else if (filter_on and firstVisible() == null) {
        dvui.label(@src(), "一致するものはありません", .{}, .{ .font = small, .padding = .{ .x = 16, .y = 22 }, .color_text = note });
    } else if (!grid) listHead(gpa, column.data().contentRect().w, small);
    const tile_w: f32 = 124;
    const pad: f32 = if (grid) 4 else 0;
    const pane_id = column.data().id;
    const sizes = dvui.dataGetPtrDefault(null, pane_id, "row_size", [2]f32, .{ 0, 0 });
    const row_h = if (grid) sizes[1] else sizes[0];
    var n_vis: usize = 0;
    var cursor_k: ?usize = null;
    if (filter_on) {
        for (0..entries.items.len) |i| if (visible(i)) {
            if (cursor == i) cursor_k = n_vis;
            n_vis += 1;
        };
    } else {
        n_vis = entries.items.len;
        cursor_k = cursor;
    }
    var si: dvui.ScrollInfo = .{ .vertical = .given };
    if (dvui.dataGet(null, pane_id, "scroll", dvui.ScrollInfo)) |v| si = v;
    const filter_hash = if (filter_on) std.hash.Wyhash.hash(0, filterText()) else 0;
    const seen_hash = dvui.dataGetPtrDefault(null, pane_id, "filter", u64, 0);
    if (seen_hash.* != filter_hash) {
        seen_hash.* = filter_hash;
        si.viewport.y = 0;
    }
    const prev_cols: usize = if (grid) @max(1, @as(usize, @intFromFloat(@max(0, si.viewport.w - 2 * pad) / tile_w))) else 1;
    if (active and scroll_to_cursor and row_h > 0) if (cursor_k) |k| {
        const y = pad + @as(f32, @floatFromInt(k / prev_cols)) * row_h;
        if (y < si.viewport.y) si.viewport.y = y else if (y + row_h > si.viewport.y + si.viewport.h) si.viewport.y = y + row_h - si.viewport.h;
    };
    if (row_h > 0) {
        const whole = @as(f32, @floatFromInt((n_vis + prev_cols - 1) / prev_cols)) * row_h + 2 * pad;
        si.viewport.y = @min(si.viewport.y, @max(0, whole - si.viewport.h));
    }
    if (band) |*b| if (b.uid == tab_uid) {
        if (b.gen != entries_gen or mode != .browse or b.before.len != entries.items.len) forgetBand(gpa) else if (b.on) {
            const seen = dvui.dataGetPtrDefault(null, pane_id, "seen", [3]f32, .{ 0, 0, 1 });
            const speed = bandSpeed(b.p.y, seen[0], seen[1], seen[2]);
            const whole = @as(f32, @floatFromInt((n_vis + prev_cols - 1) / prev_cols)) * row_h + 2 * pad;
            const to = std.math.clamp(si.viewport.y + speed * @min(dvui.secondsSinceLastFrame(), 0.05), 0, @max(0, whole - si.viewport.h));
            if (to != si.viewport.y) {
                si.viewport.y = to;
                dvui.refresh(null, @src(), null);
            }
        }
    };
    defer dvui.dataSet(null, pane_id, "scroll", si);
    var scroll = dvui.scrollArea(@src(), .{ .scroll_info = &si, .vertical_bar = .auto_overlay }, .{ .expand = .both, .id_extra = tab_uid, .background = false });
    defer scroll.deinit();
    const cols: usize = if (grid) @max(1, @as(usize, @intFromFloat(@max(0, si.viewport.w - 2 * pad) / tile_w))) else 1;
    if (grid) grid_cols = cols;
    const lines = (n_vis + cols - 1) / cols;
    si.virtual_size.h = @as(f32, @floatFromInt(lines)) * row_h + 2 * pad;
    var lo: usize = 0;
    var hi: usize = @min(n_vis, cols);
    if (row_h > 0) {
        const top = @max(0, si.viewport.y - pad);
        const bottom = @max(0, si.viewport.y + si.viewport.h - pad);
        lo = @min(n_vis, @as(usize, @intFromFloat(top / row_h)) * cols);
        hi = @min(n_vis, (@as(usize, @intFromFloat(bottom / row_h)) + 1) * cols);
    }
    const bar_room = kit.barRoom(&si);
    var measure_id: ?dvui.Id = null;
    var thumb_seen: [2]usize = .{ std.math.maxInt(usize), 0 };

    var right_p: ?dvui.Point.Physical = null;
    var middle_row_p: ?dvui.Point.Physical = null;
    var left_p: ?dvui.Point.Physical = null;
    var left_mod: dvui.enums.Mod = .none;
    const field = scroll.data().contentRectScale();
    dvui.dataSet(null, pane_id, "seen", [3]f32{ field.r.y, field.r.y + field.r.h, field.s });
    var band_done = false;
    var let_go = false;
    if (band) |b| band_seen = band_seen or b.uid == tab_uid;
    for (dvui.events()) |*e| {
        if (e.evt == .mouse and e.evt.mouse.button == .left) switch (e.evt.mouse.action) {
            .press => let_go = false,
            .release => let_go = left_p != null,
            else => {},
        };
        if (e.evt == .mouse) if (band) |*b| if (b.uid == tab_uid) {
            const me = e.evt.mouse;
            if (me.action == .motion) {
                b.p = me.p;
                if (@abs(me.p.x - b.press.x) + @abs(me.p.y - b.press.y) > 6 * field.s) b.on = true;
            } else if (me.action == .release and me.button == .left) {
                if (b.on) {
                    band_done = true;
                } else if (b.blank and b.how == .only) {
                    @memset(marks.items, false);
                    dvui.refresh(null, @src(), null);
                }
                if (b.on) {
                    b.p = me.p;
                    markBand(b, b.rect(bandPoint(b.p, field, si.viewport.y)), grid, cols, row_h, tile_w, pad);
                }
                forgetBand(gpa);
            }
        };
        if (e.handled) continue;
        switch (e.evt) {
            .mouse => |me| if (me.action == .press and onTop(me.p) and scroll.data().borderRectScale().r.contains(me.p)) switch (me.button) {
                .left => {
                    left_p = me.p;
                    left_mod = me.mod;
                },
                .right => right_p = me.p,
                .middle => middle_row_p = me.p,
                else => {},
            },
            else => {},
        }
    }
    var right_row: ?usize = null;
    var taken = false;
    var on_row = false;
    if (band) |*b| if (b.uid == tab_uid and b.on) markBand(b, b.rect(bandPoint(b.p, field, si.viewport.y)), grid, cols, row_h, tile_w, pad);

    var clicked: ?usize = null;
    var clicked_mod: dvui.enums.Mod = .none;
    {
        var i: usize = if (filter_on) 0 else lo;
        var vk: usize = i;
        while (i < entries.items.len and vk < hi) : (i += 1) {
            if (!visible(i)) continue;
            defer vk += 1;
            if (vk < lo) continue;
            const entry = entries.items[i];
            const is_marked = marks.items[i];
            const row_hint = if (last_hint) |h| h.uid == tab_uid and h.row == i else false;
            const line: f32 = @floatFromInt(vk / cols);
            var row = if (grid) dvui.box(@src(), .{}, .{
                .id_extra = i,
                .rect = .{ .x = pad + @as(f32, @floatFromInt(vk % cols)) * tile_w, .y = pad + line * row_h, .w = tile_w, .h = row_h },
                .min_size_content = .{ .w = tile_w - 12, .h = 0 },
                .max_size_content = .width(tile_w - 12),
                .margin = .all(2),
                .padding = .all(4),
            }) else dvui.box(@src(), .{ .dir = .horizontal }, .{
                .id_extra = i,
                .rect = .{ .x = 0, .y = line * row_h, .w = 0, .h = row_h },
                .expand = .horizontal,
                .margin = .{ .w = bar_room },
                .padding = .{ .x = 16, .w = 18 - bar_room },
                .min_size_content = .{ .h = row_height },
            });
            defer row.deinit();
            if (measure_id == null) measure_id = row.data().id;
            if (right_p) |p| if (row.data().borderRectScale().r.contains(p)) {
                right_row = i;
            };
            if (row_hint) {
                const rs = row.data().borderRectScale();
                rs.r.insetAll(rs.s).stroke(.{}, .{ .thickness = 2 * rs.s, .color = .{ .color = dvui.themeGet().focus }, .closed = true });
            }
            if (left_p) |p| if (row.data().borderRectScale().r.contains(p)) {
                forgetPress(gpa);
                on_row = true;
                const at = row.data().contentRectScale().pointFromPhysical(p);
                const named = if (grid) at.x > 6 and at.x < tile_w - 14 and at.y < row_h - 14 else at.x < 48 + font.textSize(shownName(entry)).w;
                if (named or (is_marked and !left_mod.control() and !left_mod.shift())) {
                    taken = true;
                    if (!let_go) {
                        if (gpa.dupe(u8, entry.name)) |name| {
                            drag_press = .{ .p = p, .uid = tab_uid, .name = name };
                        } else |_| {}
                    }
                }
            };
            if (drop_p) |p| if (entry.is_dir and view == .folder and row.data().borderRectScale().r.contains(p) and !(is_marked and drag_src != null and drag_src.? == tab_uid)) {
                const full = try std.fs.path.join(gpa, &.{ current_path, entry.name });
                defer gpa.free(full);
                setDropDest(gpa, full, .{ .uid = tab_uid, .row = i });
            };
            if (middle_row_p) |p| if (entry.is_dir and row.data().borderRectScale().r.contains(p)) {
                open_in_tab_row = i;
                action.* = .open_in_tab;
            };
            var hovered = false;
            if (dvui.clickedEx(row.data(), .{ .hovered = &hovered, .hover_cursor = null })) |ev| switch (ev) {
                .key => |ke| {
                    const a = keyAction(ke);
                    if (a != .none) action.* = a;
                },
                .mouse => |me| if (!away.active()) {
                    clicked = i;
                    clicked_mod = me.mod;
                },
                else => {
                    clicked = i;
                    clicked_mod = .none;
                },
            };
            const shown = shownName(entry);
            if (grid) {
                var pic = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = 104, .h = 84 }, .gravity_x = 0.5 });
                hud.shadow(pic.data(), is_marked, hovered);
                const tex = if (entry.is_dir) null else thumbTexture(entry.name, &thumb_seen);
                if (tex) |t| {
                    const fw: f32 = @floatFromInt(t.width);
                    const fh: f32 = @floatFromInt(t.height);
                    const k = @min(1.0, @min(80 / fw, 68 / fh));
                    _ = dvui.image(@src(), .{ .source = .{ .texture = t } }, .{ .label = .{ .text = shown }, .gravity_x = 0.5, .gravity_y = 0.5, .min_size_content = .{ .w = fw * k, .h = fh * k } });
                } else kit.glyph(@src(), entryGlyph(entry), 46, if (entry.is_dir) look.accent else look.dim, .{ .gravity_x = 0.5 });
                pic.deinit();
                dvui.label(@src(), "{s}", .{shown}, .{ .font = look.font(13), .gravity_x = 0.5, .padding = .{ .x = 2, .y = 4, .w = 2, .h = 4 } });
                continue;
            }
            kit.row(row.data(), is_marked, hovered);
            kit.glyph(@src(), entryGlyph(entry), 21, if (entry.is_dir) look.accent else look.dim, .{ .margin = .{ .x = 2, .w = 15 } });
            var buf_a: [64]u8 = undefined;
            var buf_b: [64]u8 = undefined;
            const wide = columns(row.data().contentRect().w);
            switch (view) {
                .folder => {
                    if (wide.last > 0) cellText(@src(), if (entry.is_dir) "" else sizeText(&buf_b, entry.size), wide.last, 1, note);
                    if (wide.middle > 0) cellText(@src(), dateText(&buf_a, entry.mtime), wide.middle, 0, note);
                },
                .trash => {
                    const folder = std.fs.path.dirname(entry.orig_path) orelse "";
                    const roots = displayRoots(gpa) catch &.{};
                    defer gpa.free(roots);
                    const origin = userdirs.displayPath(gpa, labels, roots, folder) catch null;
                    defer if (origin) |o| gpa.free(o);
                    if (wide.last > 0) cellText(@src(), trashDateText(&buf_a, entry.date), wide.last, 1, note);
                    if (wide.middle > 0) cellText(@src(), origin orelse folder, wide.middle, 0, note);
                },
            }
            dvui.label(@src(), "{s}", .{shown}, .{ .font = font, .expand = .horizontal, .gravity_y = 0.5, .padding = .{ .w = 12 } });
        }
    }
    if (band_done) clicked = null;
    if (left_p) |p| if (!taken and mode == .browse) {
        forgetBand(gpa);
        const only = !left_mod.control() and !left_mod.shift();
        if (let_go) {
            if (only and !on_row) {
                @memset(marks.items, false);
                dvui.refresh(null, @src(), null);
            }
        } else if (gpa.dupe(bool, marks.items)) |before| {
            band = .{ .uid = tab_uid, .gen = entries_gen, .from = bandPoint(p, field, si.viewport.y), .p = p, .press = p, .how = if (left_mod.control()) .flip else if (left_mod.shift()) .add else .only, .before = before, .blank = !on_row };
            band_seen = true;
        } else |_| {}
    };
    if (band) |*b| if (b.uid == tab_uid and b.on) {
        const area = b.rect(bandPoint(b.p, field, si.viewport.y));
        const shown: dvui.Rect.Physical = .{ .x = field.r.x + area.x * field.s, .y = field.r.y + (area.y - si.viewport.y) * field.s, .w = area.w * field.s, .h = area.h * field.s };
        if (bandSpeed(b.p.y, field.r.y, field.r.y + field.r.h, field.s) != 0) dvui.refresh(null, @src(), null);
        shown.fill(.{}, .{ .color = .{ .color = look.accent.opacity(0.14) }, .fade = 0 });
        shown.stroke(.{}, .{ .thickness = @max(1, @round(field.s)), .color = .{ .color = look.accent.opacity(0.8) }, .closed = true });
    };
    if (grid) wantThumbs(thumb_seen[0], thumb_seen[1]);
    if (measure_id) |id| if (dvui.minSizeGet(id)) |ms| if (ms.h != row_h) {
        if (grid) sizes[1] = ms.h else sizes[0] = ms.h;
        dvui.refresh(null, @src(), null);
    };
    if (active and row_h > 0) scroll_to_cursor = false;

    if (right_p != null) {
        mode = .browse;
        loadTemplates(gpa);
        if (right_row) |i| {
            if (!marks.items[i]) {
                @memset(marks.items, false);
                marks.items[i] = true;
            }
            cursor = i;
            anchor = i;
        } else @memset(marks.items, false);
    }
    {
        const ctx = dvui.context(@src(), .{ .rect = scroll.data().borderRectScale().r }, .{});
        defer ctx.deinit();
        const left = tamamo_theme.app.lostFocus();
        if (ctx.activePoint()) |cp| {
            var menu = dvui.floatingMenu(@src(), .{ .from = dvui.Rect.Natural.fromPoint(cp) }, .{});
            defer menu.deinit();
            if (left) menu.menu.close_chain(.unintentional);
            var buf: [19]MenuEntry = undefined;
            for (contextEntries(&buf), 0..) |item, k| {
                if (dvui.menuItemLabel(@src(), item.text, .{}, .{ .id_extra = k, .expand = .horizontal, .font = small }) != null) {
                    action.* = item.action;
                    menu.close();
                }
                if (item.action == .toggle_hidden) if (dvui.menuItemLabel(@src(), "並べ替え", .{ .submenu = true }, .{ .expand = .horizontal, .font = small })) |r| {
                    var sub = dvui.floatingMenu(@src(), .{ .from = r }, .{});
                    defer sub.deinit();
                    for (sort_labels, std.enums.values(SortKey), 0..) |text, key, j| {
                        var label_buf: [64]u8 = undefined;
                        const label = std.fmt.bufPrint(&label_buf, "{s}{s}", .{ if (key == sort_key) "● " else "　 ", text }) catch text;
                        if (dvui.menuItemLabel(@src(), label, .{}, .{ .id_extra = j, .expand = .horizontal, .font = small }) != null) {
                            sortBy(gpa, key) catch |err| showError(err);
                            sub.close();
                            menu.close();
                        }
                    }
                };
                if (item.action == .new_file and templates.items.len > 0) {
                    if (dvui.menuItemLabel(@src(), "テンプレートから作る", .{ .submenu = true }, .{ .expand = .horizontal, .font = small })) |r| {
                        var sub = dvui.floatingMenu(@src(), .{ .from = r }, .{});
                        defer sub.deinit();
                        for (templates.items, 0..) |t, j| {
                            if (dvui.menuItemLabel(@src(), fileops.splitExt(t, false)[0], .{}, .{ .id_extra = j, .expand = .horizontal, .font = small }) != null) {
                                template_choice = j;
                                action.* = .from_template;
                                sub.close();
                                menu.close();
                            }
                        }
                    }
                }
                if (item.action == .open or item.action == .extract) if (singleMarked()) |entry| {
                    const path = try std.fs.path.join(gpa, &.{ current_path, entry.name });
                    defer gpa.free(path);
                    loadOpenWith(gpa, path, entry.is_dir) catch {};
                    if (open_with.items.len > 0) if (dvui.menuItemLabel(@src(), "ほかのアプリで開く", .{ .submenu = true }, .{ .expand = .horizontal, .font = small })) |r| {
                        var sub = dvui.floatingMenu(@src(), .{ .from = r }, .{});
                        defer sub.deinit();
                        for (open_with.items, 0..) |app, j| {
                            if (dvui.menuItemLabel(@src(), app.name, .{}, .{ .id_extra = j, .expand = .horizontal, .font = small }) != null) {
                                launch_choice = j;
                                action.* = .open_with;
                                sub.close();
                                menu.close();
                            }
                        }
                    };
                };
            }
        }
    }

    if (clicked) |i| {
        if (mode == .rename or mode == .confirm_delete) mode = .browse;
        const a = clickRow(i, clicked_mod);
        if (a != .none) action.* = a;
    }
    if (left_p != null) dvui.focusWidget(null, null, null);
}

fn header(gpa: std.mem.Allocator, action: *Action) void {
    ensureTabs(gpa) catch return;
    saveTab();
    var strip: kit.Strip = .begin(@src(), tabs.items.len);
    for (tabs.items, 0..) |t, i| switch (strip.item(t.uid, tabTitle(t), if (t.view == .trash) .trash else pathGlyph(t.current_path), i == tab_index)) {
        .none => {},
        .pick, .close => |hit| {
            tab_choice = i;
            action.* = if (hit == .pick) .select_tab else .close_tab;
        },
    };
    if (strip.end("新しいタブ")) action.* = .new_tab;
}

fn nameField(action: *Action, small: dvui.Font, wide: bool) void {
    var opts: dvui.Options = .{ .font = small, .gravity_y = 0.5, .expand = .horizontal, .margin = .{ .x = 6, .w = 6 }, .padding = .{ .x = 8, .y = 5, .w = 8, .h = 5 } };
    if (!wide) opts.max_size_content = .width(460);
    var te = dvui.textEntry(@src(), .{ .text = .{ .buffer = name_buf[0 .. name_buf.len - 1] }, .password_char = if (mode == .password) "•" else null }, opts);
    if (dvui.firstFrame(te.data().id)) {
        dvui.focusWidget(te.data().id, null, null);
        te.textLayout.selection.start = 0;
        te.textLayout.selection.end = name_select_len;
        te.textLayout.selection.cursor = name_select_len;
    }
    const entered = te.enter_pressed;
    te.deinit();
    if (entered) action.* = .submit;
}

fn rowButton(src: std.lang.SourceLocation, text: []const u8, side: f32) bool {
    return dvui.button(src, text, .{ .draw_focus = false }, .{ .font = look.font(13.5), .gravity_x = side, .gravity_y = 0.5, .margin = .{ .x = 6 }, .padding = .{ .x = 12, .y = 5, .w = 12, .h = 5 } });
}

fn pathRow(gpa: std.mem.Allocator, action: *Action, next_path: *?[]const u8, small: dvui.Font) !void {
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .min_size_content = .{ .h = 34 }, .padding = .{ .x = 13, .y = 7, .w = 18, .h = 11 } });
    defer line.deinit();
    if (kit.small(@src(), .back, "戻る", history_back.items.len > 0, .{ .w = 27, .h = 30 }, 18)) action.* = .back;
    if (kit.small(@src(), .fwd, "進む", history_fwd.items.len > 0, .{ .w = 27, .h = 30 }, 18)) action.* = .forward;
    _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 8 } });

    if (view == .folder) if (hud.views(layout == .grid)) |grid| {
        action.* = if (grid) .show_grid else .show_list;
    };
    filterField(action);
    const count = markedCount();
    if (view == .trash and mode == .browse) {
        if (entries.items.len > 0 and rowButton(@src(), "ゴミ箱を空にする", 1)) action.* = .ask_empty;
        if (count > 0 and rowButton(@src(), "完全に消す", 1)) action.* = .ask_delete;
        if (count > 0 and rowButton(@src(), "元の場所に戻す", 1)) action.* = .restore;
    }
    switch (mode) {
        .browse => {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            var list: std.ArrayList(hud.Crumb) = .empty;
            if (view == .trash) try list.append(a, .{ .name = "ゴミ箱", .path = "", .glyph = .trash }) else {
                for (try userdirs.steps(a, labels, try displayRoots(a), current_path)) |step| try list.append(a, .{ .name = step.name, .path = step.path, .glyph = pathGlyph(step.path) });
            }
            switch (hud.crumbs(list.items)) {
                .none => {},
                .go => |i| next_path.* = try gpa.dupe(u8, list.items[i].path),
                .edit => if (view == .folder) {
                    action.* = .goto_path;
                },
            }
        },
        .goto => nameField(action, small, true),
        .new_folder, .new_file, .rename, .pack, .password => {
            dvui.label(@src(), "{s}", .{switch (mode) {
                .new_folder => "新しいフォルダの名前",
                .new_file => "新しいファイルの名前",
                .pack => "圧縮したファイルの名前",
                .password => "パスワード",
                else => "新しい名前",
            }}, .{ .font = small, .gravity_y = 0.5, .color_text = .{ .color = look.dim } });
            nameField(action, small, false);
            if (rowButton(@src(), "決定", 0)) action.* = .submit;
            if (rowButton(@src(), "やめる", 0)) action.* = .cancel;
        },
        .confirm_delete, .confirm_empty => {
            const n = if (mode == .confirm_empty) entries.items.len else count;
            if (rowButton(@src(), "やめる", 1)) action.* = .cancel;
            if (rowButton(@src(), "消す", 1)) action.* = if (mode == .confirm_empty) .empty else .delete;
            const lead = if (view == .folder) "ここにはゴミ箱がありません。" else "";
            var what: [400]u8 = undefined;
            const text = if (mode == .confirm_delete and n > 0) blk: {
                const first = for (entries.items, marks.items) |entry, m| {
                    if (m) break moving.cutName(shownName(entry), 60);
                } else "";
                break :blk if (n == 1) std.fmt.bufPrint(&what, "{s}「{s}」を完全に消します。元に戻せません", .{ lead, first }) catch "" else std.fmt.bufPrint(&what, "{s}「{s}」など{d}個を完全に消します。元に戻せません", .{ lead, first, n }) catch "";
            } else std.fmt.bufPrint(&what, "{s}{d}個を完全に消します。元に戻せません", .{ lead, n }) catch "";
            dvui.labelNoFmt(@src(), text, .{}, .{ .font = small, .gravity_y = 0.5, .style = .err, .background = true, .corners = .all(3), .padding = .{ .x = 10, .y = 6, .w = 10, .h = 6 } });
        },
    }
}

fn filterField(action: *Action) void {
    if (mode != .browse) return;
    const wide = std.math.clamp(dvui.windowRect().w * 0.19, 110, 200);
    const field = kit.field(@src(), .search, &filter_buf, "絞り込み", wide, if (filter_focus) .{ filter_buf.len, filter_buf.len } else null, .{ .id_extra = tab_uid, .gravity_x = 1, .margin = .{ .x = 12 } });
    filter_focus = false;
    filter_id = field.id;
    filter_on = filterText().len > 0;
    if (field.cleared) action.* = .clear_filter;
    const entered = field.entered;
    if (entered) {
        if (cursor == null or !visible(cursor.?)) if (firstVisible()) |i| markOnly(i);
        if (cursor != null) action.* = .enter;
    }
}

fn sidebar(gpa: std.mem.Allocator, action: *Action, next_path: *?[]const u8) !void {
    var side = dvui.box(@src(), .{}, .{ .expand = .vertical, .min_size_content = .{ .w = 188 }, .max_size_content = .width(188), .padding = .{ .x = 14, .y = 4, .w = 14, .h = 12 } });
    defer side.deinit();
    hud.upright(side.data());
    var scroll = dvui.scrollArea(@src(), .{ .vertical_bar = .hide, .horizontal_bar = .hide }, .{ .expand = .both, .background = false });
    defer scroll.deinit();
    var here: []const u8 = "";
    if (view == .folder) {
        if (within(current_path, home_path)) here = home_path;
        for (side_labels) |l| if (within(current_path, l.path) and l.path.len > here.len) {
            here = l.path;
        };
        for (drives.items) |d| if (within(current_path, d) and d.len > here.len) {
            here = d;
        };
    }
    hud.heading("場所", 0);
    if (hud.place(@src(), 0, "ホーム", .home, std.mem.eql(u8, here, home_path))) action.* = .go_home;
    for (side_labels, 0..) |label, k| {
        if (hud.place(@src(), k + 1, label.name, dirGlyph(label.rank), std.mem.eql(u8, here, label.path))) next_path.* = try gpa.dupe(u8, label.path);
    }
    if (hud.place(@src(), side_labels.len + 1, "ゴミ箱", .trash, view == .trash)) action.* = .go_trash;
    if (drives.items.len == 0) return;
    hud.heading("ドライブ", 1);
    for (drives.items, 0..) |drive, k| {
        if (hud.place(@src(), side_labels.len + 2 + k, std.fs.path.basename(drive), .drive, std.mem.eql(u8, here, drive))) next_path.* = try gpa.dupe(u8, drive);
    }
}

extern "c" fn statfs(path: [*:0]const u8, out: *[32]u64) c_int;
var free_gen: ?u64 = null;

fn freeSpace() ?u64 {
    if (free_gen == entries_gen) return free_bytes;
    free_gen = entries_gen;
    free_bytes = null;
    var buf: [std.fs.max_path_bytes:0]u8 = undefined;
    if (current_path.len >= buf.len) return null;
    @memcpy(buf[0..current_path.len], current_path);
    buf[current_path.len] = 0;
    var info: [32]u64 = @splat(0);
    if (statfs(&buf, &info) == 0 and info[2] > 0) free_bytes = info[1] *| info[4];
    return free_bytes;
}

const Glow = struct {
    job: ?*Job = null,
    since: i128 = 0,
    on: bool = false,
    level: f32 = 0,
    done: ?i128 = null,
};
var glow: Glow = .{};
const glow_stay = 500 * std.time.ns_per_ms;

fn jobPart(j: *Job) f32 {
    const total = j.progress.total.load(.monotonic);
    if (total == 0) return 0;
    const done = j.progress.done.load(.monotonic);
    return @as(f32, @floatFromInt(@min(done, total))) / @as(f32, @floatFromInt(total));
}

fn worthShowing(part: f32, seconds: f32) bool {
    return seconds > 1 and part > 0 and seconds * (1 - part) / part > 1;
}

test worthShowing {
    const t = std.testing;
    try t.expect(!worthShowing(0.5, 0.9));
    try t.expect(!worthShowing(0, 5));
    try t.expect(worthShowing(0.3, 1.2));
    try t.expect(!worthShowing(0.9, 1.2));
    try t.expect(!worthShowing(1, 30));
}

fn jobSeconds() f32 {
    return @as(f32, @floatFromInt(@divTrunc(dvui.frameTimeNS() - glow.since, std.time.ns_per_ms))) / 1000;
}

fn followJob() void {
    const now = dvui.frameTimeNS();
    const id = dvui.currentWindow().data().id;
    if (job) |j| {
        if (glow.job != j) glow = .{ .job = j, .since = now };
        const ended = j.finished.load(.acquire);
        const part = jobPart(j);
        if (j.kind == .transfer and worthShowing(part, jobSeconds())) glow.on = true;
        if (glow.on and glow.level < part) {
            glow.level = if (look.still) part else @min(part, glow.level + @min(dvui.secondsSinceLastFrame(), 0.05) * 1.2);
            dvui.refresh(null, @src(), null);
        }
        if (!ended) {
            dvui.timer(id.update("job"), 200_000);
            return;
        }
        const good = j.failure == null;
        glow.job = null;
        if (!glow.on) return;
        if (good) glow.level = 1;
        glow.done = if (good) now else now - glow_stay;
    }
    const done = glow.done orelse return;
    const past = now - done;
    if (past < glow_stay) return dvui.timer(id.update("glow"), @intCast(@divTrunc(glow_stay - past, 1000) + 1));
    if (past < 2 * glow_stay) return dvui.refresh(null, @src(), null);
    glow = .{};
}

fn glowStrength() f32 {
    const done = glow.done orelse return if (glow.on) 1 else 0;
    const past: f32 = @floatFromInt(@max(0, dvui.frameTimeNS() - done - glow_stay));
    return 1 - @min(1, past / glow_stay);
}

fn jobText(j: *Job, buf: []u8) []const u8 {
    if (jobSeconds() < 1) return "";
    const n = j.names.len;
    switch (j.kind) {
        .pack => return "圧縮しています",
        .extract => return if (n > 1) std.fmt.bufPrint(buf, "展開しています　{d}/{d}", .{ j.items_done.load(.monotonic), n }) catch "" else "展開しています",
        .transfer => {},
    }
    if (j.progress.removing.load(.monotonic)) return "移動元を消しています";
    if (j.progress.settling.load(.monotonic)) return "ドライブに書き終わるのを待っています";
    if (j.progress.total.load(.monotonic) == 0) return "大きさを調べています";
    if (!glow.on) return "";
    var a: [32]u8 = undefined;
    var b: [32]u8 = undefined;
    return std.fmt.bufPrint(buf, "{d}個を{s}しています　{d}%　{s} / {s}", .{ n, if (j.cut) "移動" else "コピー", @as(u32, @intFromFloat(jobPart(j) * 100)), sizeText(&a, j.progress.done.load(.monotonic)), sizeText(&b, j.progress.total.load(.monotonic)) }) catch "";
}

fn footer() void {
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .gravity_y = 1, .min_size_content = .{ .h = 32 }, .padding = .{ .x = 24, .w = 16 } });
    defer line.deinit();
    const font = look.font(13);
    const dim: dvui.ColorOrGradient = .{ .color = look.dim };
    if (message.len > 0 and !message_is_error) {
        const left = message_until - dvui.frameTimeNS();
        if (left <= 0) message = "" else dvui.timer(line.data().id, @intCast(@divTrunc(left, 1000) + 1));
    }
    var buf: [256]u8 = undefined;
    const working = if (job) |j| jobText(j, &buf) else "";
    const selected = markedCount();
    if (working.len > 0) {
        dvui.labelNoFmt(@src(), working, .{}, .{ .font = font, .gravity_y = 0.5, .padding = .{}, .color_text = dim });
        if (dvui.button(@src(), "やめる", .{ .draw_focus = false }, .{ .font = font, .gravity_y = 0.5, .padding = .{ .x = 10, .y = 3, .w = 10, .h = 3 }, .margin = .{ .x = 12 } })) job.?.progress.cancel.store(true, .monotonic);
        return;
    }
    if (message.len > 0) {
        dvui.labelNoFmt(@src(), message, .{}, if (message_is_error) .{ .font = font, .gravity_y = 0.5, .style = .err, .background = true, .corners = .all(3), .padding = .{ .x = 8, .y = 3, .w = 8, .h = 3 } } else .{ .font = font, .gravity_y = 0.5, .padding = .{}, .color_text = dim });
        return;
    }
    const text = if (selected > 0) std.fmt.bufPrint(&buf, "{d}個を選んでいます", .{selected}) catch "" else std.fmt.bufPrint(&buf, "{d}個", .{entries.items.len}) catch "";
    dvui.labelNoFmt(@src(), text, .{}, .{ .font = font, .gravity_y = 0.5, .padding = .{}, .margin = .{ .w = 16 }, .color_text = dim });
    var size_buf: [32]u8 = undefined;
    if (view == .folder) if (freeSpace()) |bytes| dvui.label(@src(), "空き {s}", .{sizeText(&size_buf, bytes)}, .{ .font = font, .gravity_y = 0.5, .padding = .{}, .color_text = dim });
}

fn frame() !dvui.App.Result {
    if (tamamo_theme.follow()) look.wear(dvui.currentWindow());
    look.frame.begin();
    defer look.frame.end(kit.head_height);
    const closing = tamamo_theme.app.closeAsked() or (mode == .browse and tamamo_theme.app.takeCtrl(.q));
    const tab_closing = mode == .browse and typing() and tamamo_theme.app.takeCtrl(.w);
    const tab_opening = mode == .browse and typing() and tamamo_theme.app.takeCtrl(.t);
    const gpa = dvui.currentWindow().gpa;
    const font = look.font(14.5);
    const small = look.font(13.5);
    const note: dvui.ColorOrGradient = .{ .color = look.dim };
    if (drives_dirty.swap(false, .acq_rel)) loadDrives(gpa);
    var next_path: ?[]const u8 = null;
    var open_path: ?[]const u8 = null;
    var action: Action = if (tab_closing) .close_tab else if (tab_opening) .new_tab else .none;
    if (mode == .browse and dvui.currentWindow().subwindows.stack.items.len < 2) listKeys();

    followJob();
    finishJob(gpa);
    updateWatch(gpa, dvui.currentWindow());
    if (mode == .browse and dir_changed.swap(false, .acq_rel)) autoReload(gpa) catch |err| showError(err);

    {
        var box = dvui.box(@src(), .{}, .{ .expand = .both, .background = true, .color_fill = .{ .color = look.bg.opacity(0.95) } });
        defer box.deinit();
        hud.hexes(box.data().contentRectScale(), glow.level, glowStrength());

        header(gpa, &action);
        try pathRow(gpa, &action, &next_path, small);

        {
            var body = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
            defer body.deinit();

            if (dvui.windowRect().w > 560) try sidebar(gpa, &action, &next_path);

            var main_part = dvui.box(@src(), .{}, .{ .expand = .both });
            defer main_part.deinit();
            footer();
            var content = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .padding = .{ .x = 8, .w = 14, .h = 4 } });
            defer content.deinit();

            var drop_now: ?dvui.Point.Physical = null;
            var drop_copy = false;
            for (dvui.events()) |e| switch (e.evt) {
                .mouse => |me| if (me.action == .press and away.active()) {
                    away.giveUp();
                } else if (drag_press) |dp| {
                    if (me.action == .release and me.button == .left) {
                        if (drag_active) {
                            drop_now = me.p;
                            drop_copy = me.mod.control();
                        }
                        forgetPress(gpa);
                        drag_active = false;
                        drag_point = null;
                    } else if (me.action == .motion) {
                        if (!drag_active and dp.uid == tab_uid and view == .folder and mode == .browse and @abs(me.p.x - dp.p.x) + @abs(me.p.y - dp.p.y) > 8) {
                            if (rowNamed(dp.name)) |i| {
                                drag_active = true;
                                drag_src = tab_uid;
                                if (!marks.items[i]) markOnly(i);
                                takeLoad(gpa) catch |err| {
                                    drag_active = false;
                                    forgetPress(gpa);
                                    showError(err);
                                    break;
                                };
                                if (sendOut(gpa)) {
                                    drag_active = false;
                                    drag_point = null;
                                    forgetPress(gpa);
                                    break;
                                }
                            } else forgetPress(gpa);
                        }
                        if (drag_active) drag_point = me.p;
                    }
                },
                else => {},
            };
            if (drag_active) dvui.cursorSet(.hand);
            band_seen = false;
            defer if (!band_seen) forgetBand(gpa);
            const ext_now: ?dvui.Point.Physical = if (ext_drop_at) |p| naturalToPhysical(p) else null;
            const drop_p: ?dvui.Point.Physical = drop_now orelse ext_now orelse drag_point orelse if (ext_hover) |p| naturalToPhysical(p) else null;
            const last_hint = drop_hint;
            drop_hint = null;
            if (drop_dest) |d| gpa.free(d);
            drop_dest = null;
            if (split_pane == null) {
                var pressed = false;
                try paneView(gpa, font, small, note, true, false, &action, &pressed, drop_p, last_hint);
            } else {
                var panes = dvui.box(@src(), .{ .dir = .horizontal, .equal_space = true }, .{ .expand = .both });
                defer panes.deinit();
                const was_right = active_right;
                if (was_right) swapPanes();
                var acts = [2]Action{ .none, .none };
                var pressed = [2]bool{ false, false };
                try paneView(gpa, font, small, note, !was_right, true, &acts[0], &pressed[0], drop_p, last_hint);
                swapPanes();
                try paneView(gpa, font, small, note, was_right, true, &acts[1], &pressed[1], drop_p, last_hint);
                const want_right = if (pressed[0] != pressed[1]) pressed[1] else was_right;
                if (!want_right) swapPanes();
                if (want_right != was_right) {
                    mode = .browse;
                    dir_changed.store(true, .release);
                }
                const a = acts[@intFromBool(want_right)];
                if (a != .none) action = a;
            }
            if (drop_now != null) {
                if (drop_dest) |d| dropLoad(gpa, d, !drop_copy) catch |err| showError(err);
            }
            if (ext_now != null) {
                if (drop_dest) |d| (if (ownDrop(gpa)) dropLoad(gpa, d, !ext_copy) else dropExternal(gpa, d, ext_shift)) catch |err| showError(err);
                freeExtPaths(gpa);
                ext_drop_at = null;
            }
            if (drop_p == null) drop_hint = null;
            if (!std.meta.eql(drop_hint, last_hint)) dvui.refresh(null, @src(), null);
            const traveling = !away.settle() or ext_drop_at != null;
            if (!drag_active and !away.active()) drag_src = null;
            if (!drag_active and !traveling) freeLoad(gpa);
        }

        for (dvui.events()) |*e| {
            if (e.handled) continue;
            switch (e.evt) {
                .key => |ke| {
                    if (ke.action == .up) continue;
                    const a = keyAction(ke);
                    if (ke.action == .repeat and !repeats(a)) continue;
                    if (a != .none) {
                        action = a;
                        e.handle(@src(), box.data());
                    }
                },
                .mouse => |me| if (me.action == .press and mode == .browse and !drag_active and onTop(me.p)) {
                    action = switch (me.button) {
                        .four => .back,
                        .five => .forward,
                        else => continue,
                    };
                    e.handle(@src(), box.data());
                },
                .text => |te| switch (te.action) {
                    .value => |v| if (mode == .browse and v.txt.len > 0 and v.txt[0] > ' ') {
                        typeFilter(v.txt);
                        e.handle(@src(), box.data());
                        dvui.refresh(null, @src(), null);
                    },
                    else => {},
                },
                else => {},
            }
        }
    }

    propsWindow(gpa, small);
    const last_tab = action == .close_tab and tabs.items.len < 2;
    run(gpa, action, &next_path, &open_path) catch |err| showError(err);
    if (next_path) |path| changeDir(gpa, path) catch |err| {
        gpa.free(path);
        showError(err);
    };
    if (open_path) |path| openFile(gpa, path) catch |err| showError(err);
    if (action != .none) dvui.refresh(null, @src(), null);
    if (!closing and !last_tab) return .ok;
    if (job == null) return .close;
    showInfo("作業が終わってから閉じてください");
    dvui.refresh(null, @src(), null);
    return .ok;
}

test "what a sandboxed app wrote is not trusted" {
    try std.testing.expect(fromSandbox("/home/a/.var/app/com.valvesoftware.Steam/.local/share"));
    try std.testing.expect(!fromSandbox("/home/a/.local/share/flatpak/exports/share"));
    try std.testing.expect(!fromSandbox("/usr/share"));
}
