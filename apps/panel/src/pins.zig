const std = @import("std");

pub const Pin = struct {
    id: []const u8,
    path: []const u8,
    name: []const u8 = "",
    role: []const u8 = "",
    words: []const u8 = "",
    plain: [2][]const u8 = @splat(""),
    exec: []const u8 = "",
    icon: []const u8 = "",
    wm_class: []const u8 = "",
    hidden: bool = false,

    pub fn matches(self: Pin, app_id: []const u8) bool {
        if (app_id.len == 0) return false;
        if (std.ascii.eqlIgnoreCase(self.id, app_id)) return true;
        if (self.wm_class.len > 0 and std.ascii.eqlIgnoreCase(self.wm_class, app_id)) return true;
        if (std.mem.lastIndexOfScalar(u8, self.id, '.')) |dot| {
            if (std.ascii.eqlIgnoreCase(self.id[dot + 1 ..], app_id)) return true;
        }
        if (std.mem.lastIndexOfScalar(u8, app_id, '.')) |dot| {
            if (std.ascii.eqlIgnoreCase(self.id, app_id[dot + 1 ..])) return true;
        }
        return false;
    }
};

const desktop_dirs = [_][]const u8{ ".local/share/applications", ".local/share/flatpak/exports/share/applications", "/var/lib/flatpak/exports/share/applications", "/usr/share/applications", ".var/app/com.valvesoftware.Steam/.local/share/applications" };

pub fn load(gpa: std.mem.Allocator, io: std.Io, home: []const u8, saved: ?[]const []const u8) []Pin {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    const arena = arena_state.allocator();
    var ids: std.ArrayList([]const u8) = .empty;
    if (saved) |list| {
        for (list) |id| ids.append(arena, id) catch {};
    } else {
        const launchers = kdeLaunchers(arena, io, home) orelse "preferred://filemanager,preferred://browser";
        var it = std.mem.splitScalar(u8, launchers, ',');
        while (it.next()) |raw| {
            if (launcherId(arena, io, home, std.mem.trim(u8, raw, " "))) |id| ids.append(arena, id) catch {};
        }
    }
    var out: std.ArrayList(Pin) = .empty;
    for (ids.items) |id| {
        const pin = resolve(gpa, io, home, id) orelse continue;
        out.append(gpa, pin) catch {};
    }
    arena_state.deinit();
    return out.toOwnedSlice(gpa) catch &.{};
}

fn kdeLaunchers(arena: std.mem.Allocator, io: std.Io, home: []const u8) ?[]const u8 {
    const path = std.fs.path.join(arena, &.{ home, ".config/plasma-org.kde.plasma.desktop-appletsrc" }) catch return null;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch return null;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (std.mem.startsWith(u8, line, "launchers=")) {
            const v = line["launchers=".len..];
            if (v.len > 0) return v;
        }
    }
    return null;
}

fn launcherId(arena: std.mem.Allocator, io: std.Io, home: []const u8, entry: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, entry, "applications:")) return stripDesktop(entry["applications:".len..]);
    if (std.mem.startsWith(u8, entry, "file://")) return stripDesktop(std.fs.path.basename(entry["file://".len..]));
    if (std.mem.eql(u8, entry, "preferred://browser")) {
        return defaultApp(arena, io, home, "x-scheme-handler/https") orelse defaultApp(arena, io, home, "x-scheme-handler/http");
    }
    if (std.mem.eql(u8, entry, "preferred://filemanager")) {
        return defaultApp(arena, io, home, "inode/directory") orelse "org.kde.dolphin";
    }
    return null;
}

fn stripDesktop(name: []const u8) []const u8 {
    if (std.mem.endsWith(u8, name, ".desktop")) return name[0 .. name.len - ".desktop".len];
    return name;
}

fn defaultApp(arena: std.mem.Allocator, io: std.Io, home: []const u8, mime: []const u8) ?[]const u8 {
    const path = std.fs.path.join(arena, &.{ home, ".config/mimeapps.list" }) catch return null;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 18)) catch return null;
    var in_defaults = false;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len > 0 and line[0] == '[') {
            in_defaults = std.mem.eql(u8, line, "[Default Applications]");
            continue;
        }
        if (!in_defaults) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!std.mem.eql(u8, line[0..eq], mime)) continue;
        var vals = std.mem.splitScalar(u8, line[eq + 1 ..], ';');
        const first = vals.next() orelse return null;
        if (first.len == 0) return null;
        return stripDesktop(first);
    }
    return null;
}

pub fn resolve(gpa: std.mem.Allocator, io: std.Io, home: []const u8, id: []const u8) ?Pin {
    if (std.mem.indexOfScalar(u8, id, '/') != null) return null;
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    for (desktop_dirs) |dir| {
        const path = if (dir[0] == '/')
            std.fmt.bufPrint(&path_buf, "{s}/{s}.desktop", .{ dir, id }) catch continue
        else
            std.fmt.bufPrint(&path_buf, "{s}/{s}/{s}.desktop", .{ home, dir, id }) catch continue;
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 16)) catch continue;
        var pin: Pin = .{
            .id = gpa.dupe(u8, id) catch return null,
            .path = gpa.dupe(u8, path) catch return null,
        };
        parseEntry(bytes, &pin);
        return pin;
    }
    return null;
}

fn langs() [2][]const u8 {
    const raw: []const u8 = if (std.c.getenv("LC_MESSAGES")) |v| std.mem.span(v) else if (std.c.getenv("LANG")) |v| std.mem.span(v) else "";
    const full = raw[0 .. std.mem.indexOfAny(u8, raw, ".@") orelse raw.len];
    const short = full[0 .. std.mem.indexOfScalar(u8, full, '_') orelse full.len];
    return .{ full, short };
}

fn parseEntry(bytes: []const u8, pin: *Pin) void {
    const lang = langs();
    var ranks: [4]u8 = @splat(0);
    var texts: [4][]const u8 = @splat("");
    defer {
        pin.name = texts[0];
        pin.role = if (texts[1].len > 0 and ranks[1] >= ranks[2]) texts[1] else if (texts[2].len > 0) texts[2] else texts[1];
        pin.words = texts[3];
    }
    var in_entry = false;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len > 0 and line[0] == '[') {
            in_entry = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!in_entry) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " ");
        const value = std.mem.trim(u8, line[eq + 1 ..], " ");
        const open = std.mem.indexOfScalar(u8, key, '[') orelse key.len;
        const rank: u8 = if (open == key.len) 1 else rank: {
            const l = std.mem.trimEnd(u8, key[open + 1 ..], "]");
            if (lang[0].len > 0 and std.mem.eql(u8, l, lang[0])) break :rank 3;
            if (lang[1].len > 0 and std.mem.eql(u8, l, lang[1])) break :rank 2;
            break :rank 0;
        };
        for ([_][]const u8{ "Name", "GenericName", "Comment", "Keywords" }, &ranks, &texts) |want, *best, *text| {
            if (!std.mem.eql(u8, key[0..open], want)) continue;
            if (open == key.len and std.mem.eql(u8, want, "Name")) pin.plain[0] = value;
            if (open == key.len and std.mem.eql(u8, want, "GenericName")) pin.plain[1] = value;
            if (rank <= best.*) continue;
            best.* = rank;
            text.* = value;
        }
        if (std.mem.eql(u8, key, "Exec")) pin.exec = value;
        if (std.mem.eql(u8, key, "Icon")) pin.icon = value;
        if (std.mem.eql(u8, key, "StartupWMClass")) pin.wm_class = value;
        if (std.mem.eql(u8, key, "NoDisplay") or std.mem.eql(u8, key, "Hidden")) {
            if (std.mem.eql(u8, value, "true")) pin.hidden = true;
        }
        if (std.mem.eql(u8, key, "Type") and !std.mem.eql(u8, value, "Application")) pin.hidden = true;
    }
}

pub fn appsStamp(home: []const u8) u64 {
    const linux = std.os.linux;
    var h: std.hash.Wyhash = .init(0);
    for (desktop_dirs) |rel| {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const path = (if (rel[0] == '/') std.fmt.bufPrintSentinel(&buf, "{s}", .{rel}, 0) else std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ home, rel }, 0)) catch continue;
        var st: linux.Statx = undefined;
        if (linux.errno(linux.statx(linux.AT.FDCWD, path, 0, .{ .MTIME = true }, &st)) != .SUCCESS) continue;
        h.update(std.mem.asBytes(&st.mtime.sec));
        h.update(std.mem.asBytes(&st.mtime.nsec));
    }
    return h.final();
}

pub fn listApps(gpa: std.mem.Allocator, io: std.Io, home: []const u8) []Pin {
    var out: std.ArrayList(Pin) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(gpa);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    for (desktop_dirs) |rel| {
        const dir_path = if (rel[0] == '/') rel else std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ home, rel }) catch continue;
        var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (!std.mem.endsWith(u8, entry.name, ".desktop")) continue;
            const id = entry.name[0 .. entry.name.len - ".desktop".len];
            if (seen.contains(id)) continue;
            const pin = resolve(gpa, io, home, id) orelse continue;
            seen.put(gpa, pin.id, {}) catch {};
            if (pin.hidden or pin.exec.len == 0) continue;
            out.append(gpa, pin) catch {};
        }
    }
    std.mem.sort(Pin, out.items, {}, struct {
        fn lt(_: void, a: Pin, b: Pin) bool {
            return std.ascii.lessThanIgnoreCase(a.name, b.name);
        }
    }.lt);
    return out.toOwnedSlice(gpa) catch &.{};
}

pub fn sameExec(a: []const u8, b: []const u8) bool {
    if (a.len == 0 or b.len == 0) return false;
    var ba: [32][]const u8 = undefined;
    var bb: [32][]const u8 = undefined;
    const xa = execArgv(a, &ba);
    const xb = execArgv(b, &bb);
    if (xa.len == 0 or xa.len != xb.len) return false;
    for (xa, xb) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

pub const Matcher = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    cache: std.StringHashMapUnmanaged(?Pin) = .empty,

    pub fn matches(self: *Matcher, pin: Pin, app_id: []const u8) bool {
        if (pin.matches(app_id)) return true;
        const other = self.lookup(app_id) orelse return false;
        return sameExec(pin.exec, other.exec);
    }

    pub fn lookup(self: *Matcher, app_id: []const u8) ?Pin {
        if (app_id.len == 0) return null;
        if (self.cache.get(app_id)) |hit| return hit;
        const found = resolve(self.gpa, self.io, self.home, app_id);
        const key = self.gpa.dupe(u8, app_id) catch return found;
        self.cache.put(self.gpa, key, found) catch self.gpa.free(key);
        return found;
    }
};

pub fn execArgv(exec: []const u8, buf: [][]const u8) [][]const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < exec.len and n < buf.len) {
        while (i < exec.len and exec[i] == ' ') i += 1;
        if (i >= exec.len) break;
        var start = i;
        var end: usize = undefined;
        if (exec[i] == '"') {
            start = i + 1;
            end = std.mem.indexOfScalarPos(u8, exec, start, '"') orelse exec.len;
            i = @min(end + 1, exec.len);
        } else {
            end = std.mem.indexOfScalarPos(u8, exec, i, ' ') orelse exec.len;
            i = end;
        }
        const tok = exec[start..end];
        if (tok.len == 2 and tok[0] == '%' and tok[1] != '%') continue;
        if (std.mem.startsWith(u8, tok, "@@")) continue;
        buf[n] = tok;
        n += 1;
    }
    return buf[0..n];
}

pub fn launch(io: std.Io, pin: Pin) void {
    var buf: [32][]const u8 = undefined;
    const argv = execArgv(pin.exec, &buf);
    if (argv.len == 0) return;
    const child = std.process.spawn(io, .{
        .argv = argv,
        .cwd = .inherit,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return;
    const thread = std.Thread.spawn(.{}, reap, .{ io, child }) catch return;
    thread.detach();
}

fn reap(io: std.Io, child: std.process.Child) void {
    var c = child;
    _ = c.wait(io) catch {};
}

test "execArgv drops field codes" {
    var buf: [32][]const u8 = undefined;
    const a = execArgv("/usr/bin/flatpak run --branch=stable --command=firefox org.mozilla.firefox @@u %u @@", &buf);
    try std.testing.expectEqual(@as(usize, 5), a.len);
    try std.testing.expectEqualStrings("org.mozilla.firefox", a[4]);
    const b = execArgv("\"/opt/My App/app\" --new %F", &buf);
    try std.testing.expectEqual(@as(usize, 2), b.len);
    try std.testing.expectEqualStrings("/opt/My App/app", b[0]);
}

test "sameExec ignores field codes" {
    try std.testing.expect(sameExec("systemsettings", "systemsettings %u"));
    try std.testing.expect(!sameExec("/usr/bin/flatpak run a.b", "/usr/bin/flatpak run c.d"));
}

test "parseEntry picks the local name" {
    var p: Pin = .{ .id = "x", .path = "" };
    parseEntry("[Desktop Entry]\nName=Files\nName[de]=Dateien\nNoDisplay=true\n[Desktop Action a]\nName=Other\n", &p);
    try std.testing.expect(p.hidden);
    try std.testing.expect(std.mem.eql(u8, p.name, "Files") or std.mem.eql(u8, p.name, "Dateien"));
}

test "matches app ids" {
    const p: Pin = .{ .id = "org.kde.konsole", .path = "" };
    try std.testing.expect(p.matches("org.kde.konsole"));
    try std.testing.expect(p.matches("konsole"));
    try std.testing.expect(!p.matches("dolphin"));
    const f: Pin = .{ .id = "firefox", .path = "", .wm_class = "firefox" };
    try std.testing.expect(f.matches("org.mozilla.firefox"));
}

test "roles come from the desktop entry" {
    var pin: Pin = .{ .id = "x", .path = "" };
    parseEntry("[Desktop Entry]\nName=Files\nGenericName=File Manager\nComment=Browse files\nKeywords=folder;disk;\nExec=x\n[Other]\nName=no\n", &pin);
    try std.testing.expectEqualStrings("Files", pin.name);
    try std.testing.expectEqualStrings("File Manager", pin.role);
    try std.testing.expectEqualStrings("folder;disk;", pin.words);
}
