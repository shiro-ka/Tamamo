const std = @import("std");
const testing = std.testing;

pub const normal_size = 128;

pub fn fileUri(gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "file://");
    for (path) |c| {
        const keep = std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-._~!$&'()*+,=:@/", c) != null;
        if (keep) {
            try out.append(gpa, c);
        } else {
            var buf: [3]u8 = undefined;
            _ = std.fmt.bufPrint(&buf, "%{X:0>2}", .{c}) catch unreachable;
            try out.appendSlice(gpa, &buf);
        }
    }
    return out.toOwnedSlice(gpa);
}

pub fn cacheName(buf: *[36]u8, uri: []const u8) []const u8 {
    var digest: [16]u8 = undefined;
    std.crypto.hash.Md5.hash(uri, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    @memcpy(buf[0..32], &hex);
    @memcpy(buf[32..36], ".png");
    return buf;
}

const png_signature = "\x89PNG\r\n\x1a\n";

pub fn pngText(png: []const u8, key: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, png, png_signature)) return null;
    var pos: usize = png_signature.len;
    while (pos + 12 <= png.len) {
        const len = std.mem.readInt(u32, png[pos..][0..4], .big);
        const kind = png[pos + 4 .. pos + 8];
        const data_start = pos + 8;
        if (data_start + len + 4 > png.len) return null;
        const data = png[data_start .. data_start + len];
        if (std.mem.eql(u8, kind, "tEXt")) {
            if (std.mem.indexOfScalar(u8, data, 0)) |z| {
                if (std.mem.eql(u8, data[0..z], key)) return data[z + 1 ..];
            }
        }
        if (std.mem.eql(u8, kind, "IDAT") or std.mem.eql(u8, kind, "IEND")) return null;
        pos = data_start + len + 4;
    }
    return null;
}

pub fn addText(gpa: std.mem.Allocator, png: []const u8, pairs: []const [2][]const u8) ![]u8 {
    if (!std.mem.startsWith(u8, png, png_signature) or png.len < png_signature.len + 12) return error.BadPng;
    const ihdr_len = std.mem.readInt(u32, png[png_signature.len..][0..4], .big);
    const after_ihdr = png_signature.len + 12 + ihdr_len;
    if (after_ihdr > png.len) return error.BadPng;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, png[0..after_ihdr]);
    for (pairs) |pair| {
        const len: u32 = @intCast(pair[0].len + 1 + pair[1].len);
        var len_buf: [4]u8 = undefined;
        std.mem.writeInt(u32, &len_buf, len, .big);
        try out.appendSlice(gpa, &len_buf);
        const start = out.items.len;
        try out.appendSlice(gpa, "tEXt");
        try out.appendSlice(gpa, pair[0]);
        try out.append(gpa, 0);
        try out.appendSlice(gpa, pair[1]);
        var crc_buf: [4]u8 = undefined;
        std.mem.writeInt(u32, &crc_buf, std.hash.Crc32.hash(out.items[start..]), .big);
        try out.appendSlice(gpa, &crc_buf);
    }
    try out.appendSlice(gpa, png[after_ihdr..]);
    return out.toOwnedSlice(gpa);
}

pub const Size = struct { w: u32, h: u32 };

pub fn fitSize(w: u32, h: u32, max: u32) Size {
    if (w <= max and h <= max) return .{ .w = w, .h = h };
    if (w >= h) return .{ .w = max, .h = @max(1, @as(u32, @intCast(@as(u64, h) * max / w))) };
    return .{ .w = @max(1, @as(u32, @intCast(@as(u64, w) * max / h))), .h = max };
}

pub fn downscale(gpa: std.mem.Allocator, src: []const u8, w: u32, h: u32, dw: u32, dh: u32) ![]u8 {
    const out = try gpa.alloc(u8, @as(usize, dw) * dh * 4);
    for (0..dh) |y| {
        const y0 = y * h / dh;
        const y1 = @max(y0 + 1, (y + 1) * h / dh);
        for (0..dw) |x| {
            const x0 = x * w / dw;
            const x1 = @max(x0 + 1, (x + 1) * w / dw);
            var sum = [4]u64{ 0, 0, 0, 0 };
            for (y0..y1) |sy| {
                for (x0..x1) |sx| {
                    const p = (sy * w + sx) * 4;
                    for (0..4) |c| sum[c] += src[p + c];
                }
            }
            const n = (y1 - y0) * (x1 - x0);
            const o = (y * dw + x) * 4;
            for (0..4) |c| out[o + c] = @intCast(sum[c] / n);
        }
    }
    return out;
}

const decodable = [_][]const u8{ ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tga", ".psd", ".pnm", ".ppm", ".pgm" };

pub fn canDecode(name: []const u8) bool {
    for (decodable) |ext| {
        if (name.len > ext.len and std.ascii.eqlIgnoreCase(name[name.len - ext.len ..], ext)) return true;
    }
    return false;
}

pub const Thumbnailer = struct {
    exec: []const u8,
    try_exec: []const u8,
    mime: []const u8,
};

pub fn parseThumbnailer(text: []const u8) ?Thumbnailer {
    var in_entry = false;
    var t: Thumbnailer = .{ .exec = "", .try_exec = "", .mime = "" };
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            in_entry = std.mem.eql(u8, line, "[Thumbnailer Entry]");
            continue;
        }
        if (!in_entry) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " ");
        const value = std.mem.trim(u8, line[eq + 1 ..], " ");
        if (std.mem.eql(u8, key, "Exec")) t.exec = value else if (std.mem.eql(u8, key, "TryExec")) t.try_exec = value else if (std.mem.eql(u8, key, "MimeType")) t.mime = value;
    }
    if (t.exec.len == 0 or t.mime.len == 0) return null;
    return t;
}

pub fn thumbnailerArgv(gpa: std.mem.Allocator, exec: []const u8, size: u32, input: []const u8, uri: []const u8, output: []const u8) !std.ArrayList([]u8) {
    var argv: std.ArrayList([]u8) = .empty;
    errdefer {
        for (argv.items) |a| gpa.free(a);
        argv.deinit(gpa);
    }
    var cur: std.ArrayList(u8) = .empty;
    defer cur.deinit(gpa);
    var in_token = false;
    var quoted = false;
    var i: usize = 0;
    while (i < exec.len) : (i += 1) {
        const c = exec[i];
        if (c == '"') {
            quoted = !quoted;
            in_token = true;
        } else if (c == '\\' and quoted and i + 1 < exec.len) {
            i += 1;
            try cur.append(gpa, exec[i]);
        } else if ((c == ' ' or c == '\t') and !quoted) {
            if (in_token) try argv.append(gpa, try cur.toOwnedSlice(gpa));
            in_token = false;
        } else if (c == '%' and i + 1 < exec.len) {
            i += 1;
            in_token = true;
            switch (exec[i]) {
                's' => try cur.print(gpa, "{d}", .{size}),
                'i' => try cur.appendSlice(gpa, input),
                'u' => try cur.appendSlice(gpa, uri),
                'o' => try cur.appendSlice(gpa, output),
                '%' => try cur.append(gpa, '%'),
                else => {},
            }
        } else {
            try cur.append(gpa, c);
            in_token = true;
        }
    }
    if (in_token) try argv.append(gpa, try cur.toOwnedSlice(gpa));
    return argv;
}

test "fileUri" {
    const uri = try fileUri(testing.allocator, "/home/a b/写真.png");
    defer testing.allocator.free(uri);
    try testing.expectEqualStrings("file:///home/a%20b/%E5%86%99%E7%9C%9F.png", uri);
}

test "cacheName" {
    var buf: [36]u8 = undefined;
    try testing.expectEqualStrings("c6ee772d9e49320e97ec29a7eb5b1697.png", cacheName(&buf, "file:///home/jens/photos/me.png"));
}

test "addText と pngText" {
    const ihdr_data: [13]u8 = @splat(0);
    var png: std.ArrayList(u8) = .empty;
    defer png.deinit(testing.allocator);
    try png.appendSlice(testing.allocator, png_signature);
    try png.appendSlice(testing.allocator, &.{ 0, 0, 0, 13 });
    try png.appendSlice(testing.allocator, "IHDR");
    try png.appendSlice(testing.allocator, &ihdr_data);
    try png.appendSlice(testing.allocator, &.{ 0, 0, 0, 0 });
    try png.appendSlice(testing.allocator, &.{ 0, 0, 0, 0 });
    try png.appendSlice(testing.allocator, "IEND");
    try png.appendSlice(testing.allocator, &.{ 0xae, 0x42, 0x60, 0x82 });

    try testing.expect(pngText(png.items, "Thumb::MTime") == null);
    const with = try addText(testing.allocator, png.items, &.{ .{ "Thumb::URI", "file:///a.png" }, .{ "Thumb::MTime", "1700000000" } });
    defer testing.allocator.free(with);
    try testing.expectEqualStrings("1700000000", pngText(with, "Thumb::MTime").?);
    try testing.expectEqualStrings("file:///a.png", pngText(with, "Thumb::URI").?);
    try testing.expect(std.mem.endsWith(u8, with, "IEND\xae\x42\x60\x82"));
    const chunk_start = png_signature.len + 25;
    const crc = std.mem.readInt(u32, with[chunk_start + 8 + 24 ..][0..4], .big);
    try testing.expectEqual(std.hash.Crc32.hash(with[chunk_start + 4 .. chunk_start + 8 + 24]), crc);
}

test "fitSize と downscale" {
    try testing.expectEqual(Size{ .w = 128, .h = 64 }, fitSize(400, 200, 128));
    try testing.expectEqual(Size{ .w = 32, .h = 128 }, fitSize(100, 400, 128));
    try testing.expectEqual(Size{ .w = 50, .h = 40 }, fitSize(50, 40, 128));
    const src = [_]u8{ 0, 0, 0, 255, 200, 100, 50, 255, 0, 0, 0, 255, 200, 100, 50, 255 };
    const out = try downscale(testing.allocator, &src, 2, 2, 1, 1);
    defer testing.allocator.free(out);
    try testing.expectEqualSlices(u8, &.{ 100, 50, 25, 255 }, out);
    try testing.expect(canDecode("写真.JPG"));
    try testing.expect(!canDecode("動画.mp4"));
}

test "thumbnailer" {
    const text =
        \\[Thumbnailer Entry]
        \\TryExec=ffmpegthumbnailer
        \\Exec=ffmpegthumbnailer -i %i -o %o -s %s -f "-t 10%%"
        \\MimeType=video/mp4;video/webm;
    ;
    const t = parseThumbnailer(text).?;
    try testing.expectEqualStrings("ffmpegthumbnailer", t.try_exec);
    var argv = try thumbnailerArgv(testing.allocator, t.exec, 128, "/a b/動画.mp4", "file:///a%20b/x", "/c/o.png");
    defer {
        for (argv.items) |a| testing.allocator.free(a);
        argv.deinit(testing.allocator);
    }
    const want = [_][]const u8{ "ffmpegthumbnailer", "-i", "/a b/動画.mp4", "-o", "/c/o.png", "-s", "128", "-f", "-t 10%" };
    try testing.expectEqual(want.len, argv.items.len);
    for (want, argv.items) |w, a| try testing.expectEqualStrings(w, a);
    try testing.expect(parseThumbnailer("[Desktop Entry]\nExec=x\nMimeType=a/b;") == null);
}
