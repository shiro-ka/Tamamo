const std = @import("std");

const alloc = std.heap.c_allocator;
const gap = "\x1f";
const most = 8 << 20;
const widest = 2048;

const Parts = struct { playing: bool, title: []const u8, artist: []const u8, art: []const u8 };

fn split(line: []const u8, key: []const u8) ?Parts {
    var parts = std.mem.splitSequence(u8, line, gap);
    if (!std.mem.eql(u8, parts.first(), key)) return null;
    const status = parts.next() orelse return null;
    const playing = std.mem.eql(u8, status, "Playing");
    if (!playing and !std.mem.eql(u8, status, "Paused")) return null;
    const art = parts.next() orelse return null;
    const artist = parts.next() orelse return null;
    const title = parts.rest();
    if (title.len == 0 and artist.len == 0) return null;
    return .{ .playing = playing, .title = title, .artist = artist, .art = art };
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
    key: [16]u8,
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
    var seed: [8]u8 = undefined;
    if (std.os.linux.getrandom(&seed, seed.len, 0) != seed.len) return;
    const key = std.fmt.bytesToHex(seed, .lower);
    var buf: [128]u8 = undefined;
    const format = std.fmt.bufPrint(&buf, "{s}" ++ gap ++ "{{{{status}}}}" ++ gap ++ "{{{{mpris:artUrl}}}}" ++ gap ++ "{{{{artist}}}}" ++ gap ++ "{{{{title}}}}", .{&key}) catch return;
    var child = std.process.spawn(io, .{ .argv = &.{ "playerctl", "--follow", "metadata", "--format", format }, .stdin = .ignore, .stdout = .pipe, .stderr = .ignore }) catch return;
    const s = alloc.create(Session) catch return child.kill(io);
    s.* = .{ .io = io, .wake = wake, .pid = child.id.?, .key = key };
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
    var buf: [32 << 10]u8 = undefined;
    var reader = own.stdout.?.reader(io, &buf);
    var art_url: []u8 = &.{};
    var art: ?[]u8 = null;
    defer {
        alloc.free(art_url);
        if (art) |old| alloc.free(old);
    }
    while (true) {
        const line = reader.interface.takeDelimiter('\n') catch |err| switch (err) {
            error.StreamTooLong => {
                _ = reader.interface.discardDelimiterInclusive('\n') catch break;
                continue;
            },
            else => break,
        } orelse break;
        if (line.len > 0 and !std.mem.startsWith(u8, line, &s.key)) continue;
        const p = split(line, &s.key);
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
    const bytes = fetch(io, url) orelse return null;
    if (size(bytes)) |d| if (d[0] > 0 and d[1] > 0 and d[0] <= widest and d[1] <= widest) return bytes;
    alloc.free(bytes);
    return null;
}

fn fetch(io: std.Io, url: []const u8) ?[]u8 {
    if (std.mem.startsWith(u8, url, "file://")) {
        const raw = alloc.dupe(u8, url["file://".len..]) catch return null;
        defer alloc.free(raw);
        const path = std.Uri.percentDecodeInPlace(raw);
        if ((std.Io.Dir.cwd().statFile(io, path, .{}) catch return null).kind != .file) return null;
        return std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(most)) catch null;
    }
    if (!outside(url)) return null;
    const got = std.process.run(alloc, io, .{ .argv = &.{ "curl", "-q", "-sfL", "--globoff", "--proto", "=https", "--max-redirs", "3", "--max-time", "5", "--max-filesize", std.fmt.comptimePrint("{d}", .{most}), "--", url }, .stdout_limit = .limited(most) }) catch return null;
    alloc.free(got.stderr);
    if (got.term == .exited and got.term.exited == 0 and got.stdout.len > 0) return got.stdout;
    alloc.free(got.stdout);
    return null;
}

fn outside(url: []const u8) bool {
    if (!std.mem.startsWith(u8, url, "https://")) return false;
    const after = url["https://".len..];
    const host = after[0 .. std.mem.findAny(u8, after, "/?#") orelse after.len];
    if (std.mem.findAny(u8, host, "@[:\\") != null) return false;
    if (std.ascii.endsWithIgnoreCase(host, ".ts.net")) return false;
    const dot = std.mem.findScalarLast(u8, host, '.') orelse return false;
    const last = host[dot + 1 ..];
    if (last.len < 2) return false;
    for (last) |x| if (!std.ascii.isAlphabetic(x)) return false;
    for ([_][]const u8{ "local", "lan", "internal", "arpa", "localhost", "home" }) |x| if (std.ascii.eqlIgnoreCase(last, x)) return false;
    return true;
}

fn size(b: []const u8) ?[2]u32 {
    if (b.len >= 24 and std.mem.startsWith(u8, b, "\x89PNG\r\n\x1a\n")) return .{ std.mem.readInt(u32, b[16..20], .big), std.mem.readInt(u32, b[20..24], .big) };
    if (b.len < 4 or b[0] != 0xff or b[1] != 0xd8) return null;
    var i: usize = 2;
    while (i + 9 <= b.len) {
        if (b[i] != 0xff) return null;
        const kind = b[i + 1];
        if (kind == 0xff) {
            i += 1;
            continue;
        }
        if (kind >= 0xc0 and kind <= 0xcf and kind != 0xc4 and kind != 0xc8 and kind != 0xcc) return .{ std.mem.readInt(u16, b[i + 7 ..][0..2], .big), std.mem.readInt(u16, b[i + 5 ..][0..2], .big) };
        i += 2 + @as(usize, std.mem.readInt(u16, b[i + 2 ..][0..2], .big));
    }
    return null;
}

test "再生中の曲を読む" {
    const p = split("k\x1fPlaying\x1fhttps://a/b\x1f人\x1f曲\x1f続き", "k").?;
    try std.testing.expect(p.playing);
    try std.testing.expectEqualStrings("曲\x1f続き", p.title);
    try std.testing.expectEqualStrings("https://a/b", p.art);
    try std.testing.expect(!split("k\x1fPaused\x1f\x1f\x1f曲", "k").?.playing);
    try std.testing.expect(split("", "k") == null);
    try std.testing.expect(split("x\x1fPlaying\x1f\x1f\x1f曲", "k") == null);
    try std.testing.expect(split("k\x1fStopped\x1f\x1f人\x1f曲", "k") == null);
    try std.testing.expect(split("k\x1fPlaying\x1f\x1f\x1f", "k") == null);
}

test "外の住所だけを取りに行く" {
    try std.testing.expect(outside("https://i.scdn.co/image/ab67"));
    for ([_][]const u8{ "http://a.com/x", "https://192.168.0.1/", "https://localhost/x", "https://nas/x", "https://nas.local/x", "https://[::1]/x", "https://a.com:8443/x", "https://a.com@10.0.0.1/", "https://127.1/x", "https://nas.tail1234.ts.net/x" }) |url| try std.testing.expect(!outside(url));
}

test "画像の縦横を読む" {
    try std.testing.expectEqual([2]u32{ 640, 480 }, size("\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x02\x80\x00\x00\x01\xe0").?);
    try std.testing.expectEqual([2]u32{ 300, 200 }, size("\xff\xd8\xff\xe0\x00\x04ab\xff\xc0\x00\x11\x08\x00\xc8\x01\x2c\x03").?);
    try std.testing.expect(size("RIFFxxxxWEBPVP8 aaaaaaaaaaaa") == null);
    try std.testing.expect(size("\xff\xd8\xff\xe0\x00\x00") == null);
}
