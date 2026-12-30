const std = @import("std");
const tray = @import("tray.zig");
const Watcher = @import("watcher.zig").Watcher;
const preview = @import("preview.zig");
const Sd = tray.Sd;
const Bus = tray.Bus;
const Msg = tray.Msg;
const Err = tray.Err;
const Text = tray.Text;

pub const max_notes = 5;
const name_queue = 1 << 2;
pub const max_actions = 3;
pub const max_past = 30;
pub const image_wide = 320;
pub const image_tall = 180;

pub const Action = struct { key: Text(64) = .{}, label: Text(64) = .{} };

pub const Note = struct {
    id: u32 = 0,
    app: Text(64) = .{},
    icon: Text(128) = .{},
    desktop: Text(96) = .{},
    summary: Text(200) = .{},
    body: Text(800) = .{},
    actions: [max_actions]Action = @splat(.{}),
    action_n: usize = 0,
    clickable: bool = false,
    critical: bool = false,
    tag: Text(64) = .{},
    value: ?u8 = null,
    left_ns: ?i64 = null,
    fresh: bool = true,
    image: [image_wide * image_tall * 4]u8 = undefined,
    image_w: u32 = 0,
    image_h: u32 = 0,
    transient: bool = false,
};

pub const Past = struct {
    id: u32,
    app: Text(64),
    icon: Text(128),
    desktop: Text(96),
    summary: Text(200),
    body: Text(800),
    at: i64,
};

extern "c" fn time(out: ?*i64) i64;

pub const Reason = enum(u32) { expired = 1, dismissed = 2, closed = 3 };

const Request = union(enum) {
    closed: struct { id: u32, reason: Reason },
    invoked: struct { id: u32, key: Text(64) },
};

const path = "/org/freedesktop/Notifications";
const iface = "org.freedesktop.Notifications";

pub const Center = struct {
    io: std.Io,
    sd: Sd,
    bus: *Bus,
    wake: *const fn () void,
    pipe: [2]c_int = .{ -1, -1 },
    mutex: std.Io.Mutex = .init,
    notes: [max_notes]Note = undefined,
    note_n: usize = 0,
    generation: u64 = 0,
    next_id: u32 = 0,
    past: [max_past]Past = undefined,
    past_n: usize = 0,
    unseen: usize = 0,
    show: std.atomic.Value(bool) = .init(true),
    default_ms: std.atomic.Value(u32) = .init(6000),
    requests: [16]Request = undefined,
    request_n: usize = 0,

    pub fn start(gpa: std.mem.Allocator, io: std.Io, wake: *const fn () void) ?*Center {
        const sd = Sd.load() orelse return null;
        var bus: ?*Bus = null;
        if (sd.open_user(&bus) < 0) return null;
        const self = gpa.create(Center) catch return null;
        self.* = .{ .io = io, .sd = sd, .bus = bus.?, .wake = wake };
        if (std.c.pipe(&self.pipe) != 0) return null;
        if (sd.add_object(self.bus, null, path, &onCall, self) < 0) return null;
        if (sd.request_name(self.bus, iface, name_queue) < 0) return null;
        Watcher.attach(gpa, sd, self.bus);
        const t = std.Thread.spawn(.{}, run, .{self}) catch return null;
        t.detach();
        return self;
    }

    pub fn lock(self: *Center) void {
        self.mutex.lockUncancelable(self.io);
    }

    pub fn unlock(self: *Center) void {
        self.mutex.unlock(self.io);
    }

    fn drop(self: *Center, i: usize) void {
        std.mem.copyForwards(Note, self.notes[i .. self.note_n - 1], self.notes[i + 1 .. self.note_n]);
        self.note_n -= 1;
        self.generation += 1;
    }

    fn queue(self: *Center, r: Request) void {
        if (self.request_n == self.requests.len) return;
        self.requests[self.request_n] = r;
        self.request_n += 1;
        const b = [1]u8{1};
        _ = std.c.write(self.pipe[1], &b, 1);
    }

    pub fn close(self: *Center, id: u32, reason: Reason) void {
        self.lock();
        defer self.unlock();
        for (self.notes[0..self.note_n], 0..) |n, i| if (n.id == id) {
            self.drop(i);
            self.queue(.{ .closed = .{ .id = id, .reason = reason } });
            return;
        };
    }

    fn remember(self: *Center, n: *const Note) void {
        if (n.tag.len > 0 or n.transient) return;
        const known = for (self.past[0..self.past_n], 0..) |*p, i| {
            if (p.id == n.id) break i;
        } else null;
        if (known) |i| {
            std.mem.copyForwards(Past, self.past[i .. self.past_n - 1], self.past[i + 1 .. self.past_n]);
            self.past_n -= 1;
        } else self.unseen += 1;
        if (self.past_n == max_past) {
            std.mem.copyForwards(Past, self.past[0 .. max_past - 1], self.past[1..]);
            self.past_n -= 1;
        }
        self.past[self.past_n] = .{ .id = n.id, .app = n.app, .icon = n.icon, .desktop = n.desktop, .summary = n.summary, .body = n.body, .at = time(null) };
        self.past_n += 1;
    }

    pub fn forget(self: *Center) void {
        self.lock();
        defer self.unlock();
        self.past_n = 0;
        self.unseen = 0;
    }

    pub fn invoke(self: *Center, id: u32, key: []const u8) void {
        self.lock();
        var r: Request = .{ .invoked = .{ .id = id, .key = .{} } };
        r.invoked.key.set(key);
        self.queue(r);
        self.unlock();
        self.close(id, .dismissed);
    }

    pub fn tick(self: *Center, passed_ns: i64, held: bool) ?i64 {
        var next: ?i64 = null;
        var expired: [max_notes]u32 = undefined;
        var n: usize = 0;
        self.lock();
        for (self.notes[0..self.note_n]) |*note| {
            const left = spend(note, passed_ns, held) orelse continue;
            if (left <= 0) {
                expired[n] = note.id;
                n += 1;
            } else next = @min(next orelse std.math.maxInt(i64), left);
        }
        self.unlock();
        for (expired[0..n]) |id| self.close(id, .expired);
        return next;
    }

    fn run(self: *Center) void {
        while (true) {
            while (self.sd.process(self.bus, null) > 0) {}
            self.sendRequests();
            _ = self.sd.flush(self.bus);
            var fds = [2]std.posix.pollfd{
                .{ .fd = self.sd.get_fd(self.bus), .events = @intCast(self.sd.get_events(self.bus)), .revents = 0 },
                .{ .fd = self.pipe[0], .events = std.posix.POLL.IN, .revents = 0 },
            };
            _ = std.posix.poll(&fds, -1) catch {};
            if (fds[1].revents != 0) {
                var b: [64]u8 = undefined;
                _ = std.c.read(self.pipe[0], &b, b.len);
            }
        }
    }

    fn sendRequests(self: *Center) void {
        var list: [16]Request = undefined;
        self.lock();
        const n = self.request_n;
        @memcpy(list[0..n], self.requests[0..n]);
        self.request_n = 0;
        self.unlock();
        for (list[0..n]) |*r| {
            var m: ?*Msg = null;
            const name: [*:0]const u8 = if (r.* == .closed) "NotificationClosed" else "ActionInvoked";
            if (self.sd.new_signal(self.bus, &m, path, iface, name) < 0) continue;
            defer _ = self.sd.unref(m);
            switch (r.*) {
                .closed => |c| {
                    _ = self.sd.append_basic(m.?, 'u', &c.id);
                    const reason: u32 = @backingInt(c.reason);
                    _ = self.sd.append_basic(m.?, 'u', &reason);
                },
                .invoked => |*c| {
                    _ = self.sd.append_basic(m.?, 'u', &c.id);
                    _ = self.sd.append_basic(m.?, 's', c.key.z());
                },
            }
            _ = self.sd.send(self.bus, m.?, null);
        }
    }

    fn onCall(msg: ?*Msg, data: ?*anyopaque, _: ?*Err) callconv(.c) c_int {
        const self: *Center = @ptrCast(@alignCast(data));
        const m = msg orelse return 0;
        const sd = &self.sd;
        if (sd.is_call(m, iface, "Notify") > 0) {
            const id = self.add(m) orelse return -22;
            const r = self.reply(m) orelse return -12;
            defer _ = sd.unref(r);
            _ = sd.append_basic(r, 'u', &id);
            _ = sd.send(self.bus, r, null);
            self.wake();
            return 1;
        }
        if (sd.is_call(m, iface, "CloseNotification") > 0) {
            var id: u32 = 0;
            _ = sd.read_basic(m, 'u', &id);
            self.close(id, .closed);
            const r = self.reply(m) orelse return -12;
            defer _ = sd.unref(r);
            _ = sd.send(self.bus, r, null);
            self.wake();
            return 1;
        }
        if (sd.is_call(m, iface, "GetCapabilities") > 0) {
            const r = self.reply(m) orelse return -12;
            defer _ = sd.unref(r);
            _ = sd.open_container(r, 'a', "s");
            for ([_][*:0]const u8{ "body", "actions" }) |c| _ = sd.append_basic(r, 's', c);
            _ = sd.close_container(r);
            _ = sd.send(self.bus, r, null);
            return 1;
        }
        if (sd.is_call(m, iface, "GetServerInformation") > 0) {
            const r = self.reply(m) orelse return -12;
            defer _ = sd.unref(r);
            for ([_][*:0]const u8{ "tamamo-panel", "Tamamo", "0", "1.2" }) |c| _ = sd.append_basic(r, 's', c);
            _ = sd.send(self.bus, r, null);
            return 1;
        }
        return 0;
    }

    fn reply(self: *Center, m: *Msg) ?*Msg {
        var r: ?*Msg = null;
        return if (self.sd.new_return(m, &r) < 0) null else r;
    }

    fn readText(self: *Center, m: *Msg) ?[]const u8 {
        var s: ?[*:0]const u8 = null;
        if (self.sd.read_basic(m, 's', @ptrCast(&s)) <= 0) return null;
        return std.mem.span(s.?);
    }

    fn readImage(self: *Center, m: *Msg, note: *Note) void {
        const sd = &self.sd;
        if (sd.enter(m, 'r', "iiibiiay") <= 0) return;
        defer _ = sd.exit(m);
        var n: [6]i32 = undefined;
        for ("iiibii", &n) |t, *v| _ = sd.read_basic(m, t, v);
        var ptr: ?[*]const u8 = null;
        var size: usize = 0;
        _ = sd.read_array(m, 'y', &ptr, &size);
        const data = (ptr orelse return)[0..size];
        setImage(note, data, n[0], n[1], n[2], n[4], n[5]);
    }

    fn add(self: *Center, m: *Msg) ?u32 {
        const sd = &self.sd;
        var note: Note = .{};
        note.app.set(self.readText(m) orelse return null);
        var replaces: u32 = 0;
        if (sd.read_basic(m, 'u', &replaces) <= 0) return null;
        note.icon.set(self.readText(m) orelse return null);
        setPlain(&note.summary, self.readText(m) orelse return null, false);
        setPlain(&note.body, self.readText(m) orelse return null, true);
        if (sd.enter(m, 'a', "s") < 0) return null;
        while (self.readText(m)) |key| {
            var a: Action = .{};
            a.key.set(key);
            a.label.set(self.readText(m) orelse break);
            if (std.mem.eql(u8, key, "default")) {
                note.clickable = true;
            } else if (note.action_n < max_actions) {
                note.actions[note.action_n] = a;
                note.action_n += 1;
            }
        }
        _ = sd.exit(m);
        if (sd.enter(m, 'a', "{sv}") > 0) {
            while (sd.enter(m, 'e', "sv") > 0) {
                const key = self.readText(m) orelse break;
                var t: u8 = 0;
                var contents: ?[*:0]const u8 = null;
                _ = sd.peek(m, &t, &contents);
                const sig = if (contents) |c| std.mem.span(c) else "";
                if (sd.enter(m, 'v', contents) > 0) {
                    if (std.mem.eql(u8, sig, "y") and std.mem.eql(u8, key, "urgency")) {
                        var level: u8 = 1;
                        _ = sd.read_basic(m, 'y', &level);
                        note.critical = level == 2;
                    } else if (std.mem.eql(u8, sig, "(iiibiiay)")) {
                        self.readImage(m, &note);
                    } else if (std.mem.eql(u8, sig, "i") and std.mem.eql(u8, key, "value")) {
                        var v: i32 = 0;
                        _ = sd.read_basic(m, 'i', &v);
                        note.value = @intCast(std.math.clamp(v, 0, 100));
                    } else if (std.mem.eql(u8, sig, "b") and std.mem.eql(u8, key, "transient")) {
                        var on: i32 = 0;
                        _ = sd.read_basic(m, 'b', &on);
                        note.transient = on != 0;
                    } else if (std.mem.eql(u8, sig, "s") and std.mem.eql(u8, key, "x-canonical-private-synchronous")) {
                        note.tag.set(self.readText(m) orelse "");
                    } else if (std.mem.eql(u8, sig, "s") and std.mem.eql(u8, key, "desktop-entry")) {
                        note.desktop.set(self.readText(m) orelse "");
                    } else if (std.mem.eql(u8, sig, "s") and (std.mem.eql(u8, key, "image-path") or std.mem.eql(u8, key, "image_path"))) {
                        const v = self.readText(m) orelse "";
                        if (note.icon.len == 0) note.icon.set(v);
                    } else _ = sd.skip(m, contents);
                    _ = sd.exit(m);
                } else _ = sd.skip(m, "v");
                _ = sd.exit(m);
            }
            _ = sd.exit(m);
        }
        var expire: i32 = -1;
        _ = sd.read_basic(m, 'i', &expire);
        const ms: i64 = if (expire < 0) (if (note.critical) 0 else self.default_ms.load(.acquire)) else expire;
        note.left_ns = if (ms == 0) null else ms * std.time.ns_per_ms;

        self.lock();
        defer self.unlock();
        for (self.notes[0..self.note_n]) |*old| if ((replaces != 0 and old.id == replaces) or (note.tag.len > 0 and std.mem.eql(u8, old.tag.get(), note.tag.get()))) {
            note.id = old.id;
            self.remember(&note);
            old.* = note;
            self.generation += 1;
            return note.id;
        };
        if (replaces != 0 and replaces <= self.next_id) {
            note.id = replaces;
        } else {
            self.next_id +%= 1;
            if (self.next_id == 0) self.next_id = 1;
            note.id = self.next_id;
        }
        self.remember(&note);
        if (!self.show.load(.acquire) and !note.critical and note.tag.len == 0) {
            self.queue(.{ .closed = .{ .id = note.id, .reason = .expired } });
            return note.id;
        }
        if (self.note_n == max_notes) {
            const gone = self.notes[0].id;
            self.drop(0);
            self.queue(.{ .closed = .{ .id = gone, .reason = .expired } });
        }
        self.notes[self.note_n] = note;
        self.note_n += 1;
        self.generation += 1;
        return note.id;
    }
};

fn setImage(note: *Note, data: []const u8, w: i32, h: i32, stride: i32, bits: i32, channels: i32) void {
    if (w <= 0 or h <= 0 or w > 4096 or h > 4096 or bits != 8 or (channels != 3 and channels != 4)) return;
    const uw: usize = @intCast(w);
    const uh: usize = @intCast(h);
    const ch: usize = @intCast(channels);
    if (stride < w * channels) return;
    const us: usize = @intCast(stride);
    if (data.len < us * (uh - 1) + uw * ch) return;
    const alloc = std.heap.c_allocator;
    const rgba = alloc.alloc(u8, uw * uh * 4) catch return;
    defer alloc.free(rgba);
    for (0..uh) |y| for (0..uw) |x| {
        const src = data[y * us + x * ch ..][0..ch];
        rgba[(y * uw + x) * 4 ..][0..4].* = .{ src[0], src[1], src[2], if (ch == 4) src[3] else 255 };
    };
    const t = preview.scale(rgba, @intCast(uw), @intCast(uh), @intCast(uw * 4), 17, image_wide, image_tall) orelse return;
    defer t.free();
    @memcpy(note.image[0..t.pixels.len], t.pixels);
    note.image_w = t.w;
    note.image_h = t.h;
}

test "画像を縮めて持つ" {
    var note: Note = .{};
    const data: [130 * 100 * 3]u8 = @splat(200);
    setImage(&note, &data, 130, 100, 390, 8, 3);
    try std.testing.expectEqual(@as(u32, 130), note.image_w);
    try std.testing.expectEqual(@as(u32, 100), note.image_h);
    try std.testing.expectEqual(@as(u8, 200), note.image[0]);
    var bad: Note = .{};
    setImage(&bad, data[0..100], 130, 100, 390, 8, 3);
    try std.testing.expectEqual(@as(u32, 0), bad.image_w);
}

fn tagName(inside: []const u8) ?[]const u8 {
    const text = if (std.mem.startsWith(u8, inside, "/")) inside[1..] else inside;
    var n: usize = 0;
    while (n < text.len and std.ascii.isAlphabetic(text[n])) n += 1;
    if (n < text.len and text[n] != ' ' and text[n] != '/') return null;
    return for ([_][]const u8{ "b", "i", "u", "a", "img", "br" }) |known| {
        if (std.ascii.eqlIgnoreCase(text[0..n], known)) break known;
    } else null;
}

fn setPlain(out: anytype, raw: []const u8, markup: bool) void {
    var n: usize = 0;
    var i: usize = 0;
    while (i < raw.len) {
        var piece = raw[i..][0 .. std.unicode.utf8ByteSequenceLength(raw[i]) catch 1];
        if (i + piece.len > raw.len) break;
        i += piece.len;
        if (markup and piece[0] == '<') {
            if (std.mem.findScalarPos(u8, raw, i, '>')) |end| {
                if (tagName(raw[i..end])) |tag| {
                    i = end + 1;
                    if (!std.mem.eql(u8, tag, "br")) continue;
                    piece = "\n";
                }
            }
        } else if (markup and piece[0] == '&') {
            for ([_][2][]const u8{ .{ "amp;", "&" }, .{ "lt;", "<" }, .{ "gt;", ">" }, .{ "quot;", "\"" }, .{ "apos;", "'" }, .{ "#39;", "'" } }) |e| {
                if (!std.mem.startsWith(u8, raw[i..], e[0])) continue;
                i += e[0].len;
                piece = e[1];
                break;
            }
        }
        if (piece[0] < 0x20 and piece[0] != '\n') continue;
        if (n + piece.len > out.buf.len) break;
        @memcpy(out.buf[n..][0..piece.len], piece);
        n += piece.len;
    }
    while (n > 0 and out.buf[n - 1] == '\n') n -= 1;
    out.buf[n] = 0;
    out.len = n;
}

fn spend(note: *Note, passed_ns: i64, held: bool) ?i64 {
    const left = note.left_ns orelse return null;
    if (!note.fresh and !held) note.left_ns = left - passed_ns;
    note.fresh = false;
    return note.left_ns;
}

test "届く前にたった時間は引かない" {
    var n: Note = .{ .id = 1, .left_ns = 6 };
    try std.testing.expectEqual(6, spend(&n, 1000, false));
    try std.testing.expectEqual(4, spend(&n, 2, false));
    try std.testing.expectEqual(4, spend(&n, 2, true));
    try std.testing.expectEqual(0, spend(&n, 4, false));
    var forever: Note = .{ .id = 2 };
    try std.testing.expectEqual(null, spend(&forever, 4, false));
}

test "飾りの記号を外す" {
    var t: Text(64) = .{};
    setPlain(&t, "<b>太字</b> &amp; <i>斜め</i><br/>次\n", true);
    try std.testing.expectEqualStrings("太字 & 斜め\n次", t.get());
    setPlain(&t, "Foo <foo@example.com> <a@b.jp> <a href=\"x\">y</a>", true);
    try std.testing.expectEqualStrings("Foo <foo@example.com> <a@b.jp> y", t.get());
    setPlain(&t, "1 < 2 & 3", true);
    try std.testing.expectEqualStrings("1 < 2 & 3", t.get());
    setPlain(&t, "<b>", false);
    try std.testing.expectEqualStrings("<b>", t.get());
}

test "入りきらない文字は途中で切らない" {
    var t: Text(8) = .{};
    setPlain(&t, "あいう", false);
    try std.testing.expectEqualStrings("あい", t.get());
}

test "差し替えた通知は、過ぎた通知の中でも1つ" {
    const c = try std.testing.allocator.create(Center);
    defer std.testing.allocator.destroy(c);
    c.past_n = 0;
    c.unseen = 0;
    var n: Note = .{ .id = 1 };
    c.remember(&n);
    n.id = 2;
    c.remember(&n);
    n.id = 1;
    for (0..40) |_| c.remember(&n);
    try std.testing.expectEqual(2, c.past_n);
    try std.testing.expectEqual(2, c.unseen);
    try std.testing.expectEqual(1, c.past[1].id);
    n = .{ .id = 3, .transient = true };
    c.remember(&n);
    try std.testing.expectEqual(2, c.past_n);
}
