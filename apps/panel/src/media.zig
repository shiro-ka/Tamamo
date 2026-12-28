const std = @import("std");

const alloc = std.heap.c_allocator;
const gap = "\x1f";
const format = "{{status}}" ++ gap ++ "{{title}}" ++ gap ++ "{{artist}}" ++ gap ++ "{{mpris:artUrl}}";
const most = 8 << 20;

const Parts = struct { playing: bool, title: []const u8, artist: []const u8, art: []const u8 };

fn split(line: []const u8) ?Parts {
    var parts = std.mem.splitSequence(u8, line, gap);
    const status = parts.first();
    const playing = std.mem.eql(u8, status, "Playing");
    if (!playing and !std.mem.eql(u8, status, "Paused")) return null;
    const title = parts.next() orelse return null;
    const artist = parts.next() orelse "";
    if (title.len == 0 and artist.len == 0) return null;
    return .{ .playing = playing, .title = title, .artist = artist, .art = parts.next() orelse "" };
}

pub const Song = struct {
    playing: bool,
    title: []u8,
    artist: []u8,
    cover: ?[]u8,

    pub fn free(self: Song) void {
        alloc.free(self.title);
        alloc.free(self.artist);
        if (self.cover) |c| alloc.free(c);
    }
};

const Session = struct {
    io: std.Io,
    wake: *const fn () void,
    pid: std.posix.pid_t,
    alive: bool = true,
    closed: bool = false,
    fresh: bool = false,
    song: ?Song = null,

    fn free(self: *Session) void {
        if (self.song) |s| s.free();
        alloc.destroy(self);
    }
};

var mutex: std.Io.Mutex = .init;
var current: ?*Session = null;

pub fn start(io: std.Io, wake: *const fn () void) void {
    stop(io);
    var child = std.process.spawn(io, .{ .argv = &.{ "playerctl", "--follow", "metadata", "--format", format }, .stdin = .ignore, .stdout = .pipe, .stderr = .ignore }) catch return;
    const s = alloc.create(Session) catch return child.kill(io);
    s.* = .{ .io = io, .wake = wake, .pid = child.id.? };
    const t = std.Thread.spawn(.{}, follow, .{ s, child }) catch {
        alloc.destroy(s);
        return child.kill(io);
    };
    t.detach();
    current = s;
}

pub fn stop(io: std.Io) void {
    const s = current orelse return;
    current = null;
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    s.closed = true;
    if (s.alive) _ = std.c.kill(s.pid, .TERM) else s.free();
}

pub fn take(io: std.Io, song: *?Song) void {
    const s = current orelse return;
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (!s.fresh) return;
    s.fresh = false;
    if (song.*) |old| old.free();
    song.* = s.song;
    s.song = null;
}

fn follow(s: *Session, child: std.process.Child) void {
    var own = child;
    const io = s.io;
    var buf: [8192]u8 = undefined;
    var reader = own.stdout.?.reader(io, &buf);
    var art_url: []u8 = &.{};
    var art: ?[]u8 = null;
    defer {
        alloc.free(art_url);
        if (art) |old| alloc.free(old);
    }
    while (reader.interface.takeDelimiter('\n') catch null) |line| {
        const p = split(line);
        const url = if (p) |x| x.art else "";
        const same = std.mem.eql(u8, url, art_url);
        if (!give(s, p, if (same) art else null)) break;
        if (same) continue;
        const next = alloc.dupe(u8, url) catch continue;
        alloc.free(art_url);
        art_url = next;
        if (art) |old| alloc.free(old);
        art = cover(io, url);
        if (art != null and !give(s, p, art)) break;
    }
    mutex.lockUncancelable(io);
    s.alive = false;
    if (s.closed) s.free();
    mutex.unlock(io);
    _ = std.c.kill(own.id.?, .TERM);
    _ = own.wait(io) catch {};
}

fn give(s: *Session, p: ?Parts, art: ?[]const u8) bool {
    const song = if (p) |x| copy(x, art) else null;
    mutex.lockUncancelable(s.io);
    defer mutex.unlock(s.io);
    if (s.song) |old| old.free();
    s.song = song;
    s.fresh = true;
    if (s.closed) return false;
    s.wake();
    return true;
}

fn copy(p: Parts, art: ?[]const u8) ?Song {
    const title = alloc.dupe(u8, p.title) catch return null;
    const artist = alloc.dupe(u8, p.artist) catch {
        alloc.free(title);
        return null;
    };
    return .{ .playing = p.playing, .title = title, .artist = artist, .cover = if (art) |x| alloc.dupe(u8, x) catch null else null };
}

fn cover(io: std.Io, url: []const u8) ?[]u8 {
    if (std.mem.startsWith(u8, url, "file://")) {
        const path = alloc.dupe(u8, url["file://".len..]) catch return null;
        defer alloc.free(path);
        return std.Io.Dir.cwd().readFileAlloc(io, std.Uri.percentDecodeInPlace(path), alloc, .limited(most)) catch null;
    }
    if (!std.mem.startsWith(u8, url, "https://")) return null;
    const got = std.process.run(alloc, io, .{ .argv = &.{ "curl", "-sfL", "--proto", "=https", "--max-time", "5", "--max-filesize", "8388608", "--", url }, .stdout_limit = .limited(most) }) catch return null;
    alloc.free(got.stderr);
    if (got.term == .exited and got.term.exited == 0 and got.stdout.len > 0) return got.stdout;
    alloc.free(got.stdout);
    return null;
}

test "再生中の曲を読む" {
    const p = split("Playing\x1f曲\x1f人\x1fhttps://a/b").?;
    try std.testing.expect(p.playing);
    try std.testing.expectEqualStrings("曲", p.title);
    try std.testing.expectEqualStrings("https://a/b", p.art);
    try std.testing.expect(!split("Paused\x1f曲\x1f\x1f").?.playing);
    try std.testing.expect(split("") == null);
    try std.testing.expect(split("Stopped\x1f曲\x1f人\x1f") == null);
    try std.testing.expect(split("Playing\x1f\x1f\x1f") == null);
}
