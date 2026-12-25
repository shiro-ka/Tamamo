const std = @import("std");
const linux = std.os.linux;
const Io = std.Io;

pub const Code = enum {
    utf8,
    utf8_bom,
    sjis,
    eucjp,
    utf16le,
    utf16be,

    pub fn label(self: Code) []const u8 {
        return switch (self) {
            .utf8 => "UTF-8",
            .utf8_bom => "UTF-8 (BOM)",
            .sjis => "Shift_JIS",
            .eucjp => "EUC-JP",
            .utf16le => "UTF-16 LE",
            .utf16be => "UTF-16 BE",
        };
    }

    fn name(self: Code) [:0]const u8 {
        return switch (self) {
            .utf8, .utf8_bom => "UTF-8",
            .sjis => "CP932",
            .eucjp => "EUC-JP",
            .utf16le => "UTF-16LE",
            .utf16be => "UTF-16BE",
        };
    }

    fn head(self: Code) []const u8 {
        return switch (self) {
            .utf8_bom => "\xef\xbb\xbf",
            .utf16le => "\xff\xfe",
            .utf16be => "\xfe\xff",
            else => "",
        };
    }
};

pub const Form = struct { code: Code = .utf8, crlf: bool = false, mixed: bool = false };
pub const Stamp = struct { sec: i64 = 0, nsec: u32 = 0, size: u64 = 0 };
pub const Loaded = struct { text: []u8, form: Form, stamp: Stamp };

pub const limit = 256 << 20;

extern "c" fn iconv_open(to: [*:0]const u8, from: [*:0]const u8) ?*anyopaque;
extern "c" fn iconv(cd: *anyopaque, in: *?[*]const u8, in_left: *usize, out: *?[*]u8, out_left: *usize) usize;
extern "c" fn iconv_close(cd: *anyopaque) c_int;

fn convert(gpa: std.mem.Allocator, bytes: []const u8, from: Code, to: Code) ![]u8 {
    const cd = iconv_open(to.name(), from.name()) orelse return error.NoConverter;
    if (@intFromPtr(cd) == std.math.maxInt(usize)) return error.NoConverter;
    defer _ = iconv_close(cd);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var in: ?[*]const u8 = bytes.ptr;
    var left = bytes.len;
    while (left > 0) {
        try out.ensureUnusedCapacity(gpa, @max(64, left + left / 2));
        const space = out.unusedCapacitySlice();
        var to_ptr: ?[*]u8 = space.ptr;
        var to_left = space.len;
        const rc = iconv(cd, &in, &left, &to_ptr, &to_left);
        out.items.len += space.len - to_left;
        if (rc == std.math.maxInt(usize) and std.c._errno().* != @intFromEnum(std.c.E.@"2BIG")) return error.CannotConvert;
    }
    return out.toOwnedSlice(gpa);
}

fn halfKana(text: []const u8) usize {
    var n: usize = 0;
    var it = (std.unicode.Utf8View.init(text) catch return std.math.maxInt(usize)).iterator();
    while (it.nextCodepoint()) |cp| if ((cp >= 0xff61 and cp <= 0xff9f) or (cp >= 0xe000 and cp <= 0xf8ff)) {
        n += 1;
    };
    return n;
}

pub fn decode(gpa: std.mem.Allocator, bytes: []const u8) !struct { []u8, Form } {
    var form: Form = .{};
    const text = blk: {
        for ([_]Code{ .utf8_bom, .utf16le, .utf16be }) |code| if (std.mem.startsWith(u8, bytes, code.head())) {
            form.code = code;
            const body = bytes[code.head().len..];
            if (code != .utf8_bom) break :blk try convert(gpa, body, code, .utf8);
            if (!std.unicode.utf8ValidateSlice(body)) return error.NotText;
            break :blk try gpa.dupe(u8, body);
        };
        if (std.mem.indexOfScalar(u8, bytes, 0) != null) return error.NotText;
        if (std.unicode.utf8ValidateSlice(bytes)) break :blk try gpa.dupe(u8, bytes);
        const sjis: ?[]u8 = convert(gpa, bytes, .sjis, .utf8) catch null;
        const euc: ?[]u8 = convert(gpa, bytes, .eucjp, .utf8) catch null;
        if (sjis == null and euc == null) return error.NotText;
        const pick_euc = euc != null and (sjis == null or halfKana(euc.?) < halfKana(sjis.?));
        form.code = if (pick_euc) .eucjp else .sjis;
        if (if (pick_euc) sjis else euc) |t| gpa.free(t);
        break :blk if (pick_euc) euc.? else sjis.?;
    };
    const breaks = std.mem.count(u8, text, "\n");
    const pairs = std.mem.count(u8, text, "\r\n");
    form.mixed = pairs > 0 and pairs < breaks;
    if (pairs == 0 or form.mixed) return .{ text, form };
    form.crlf = true;
    defer gpa.free(text);
    return .{ try joinBreaks(gpa, text), form };
}

pub fn joinBreaks(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    const plain = try gpa.alloc(u8, text.len - std.mem.count(u8, text, "\r\n"));
    var n: usize = 0;
    for (text, 0..) |c, i| {
        if (c == '\r' and i + 1 < text.len and text[i + 1] == '\n') continue;
        plain[n] = c;
        n += 1;
    }
    return plain;
}

pub fn encode(gpa: std.mem.Allocator, text: []const u8, form: Form) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, form.code.head());
    const plain = form.code == .utf8 or form.code == .utf8_bom;
    if (plain and !form.crlf) {
        try out.appendSlice(gpa, text);
        return out.toOwnedSlice(gpa);
    }
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(gpa);
    for (text, 0..) |c, i| {
        if (c == '\n' and form.crlf and (i == 0 or text[i - 1] != '\r')) try body.append(gpa, '\r');
        try body.append(gpa, c);
    }
    if (plain) {
        try out.appendSlice(gpa, body.items);
    } else {
        const made = try convert(gpa, body.items, .utf8, form.code);
        defer gpa.free(made);
        try out.appendSlice(gpa, made);
    }
    return out.toOwnedSlice(gpa);
}

fn statOf(path: []const u8) !linux.Statx {
    var buf: [std.fs.max_path_bytes:0]u8 = undefined;
    if (path.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    var st: linux.Statx = undefined;
    return switch (linux.errno(linux.statx(linux.AT.FDCWD, &buf, 0, linux.STATX.BASIC_STATS, &st))) {
        .SUCCESS => st,
        .NOENT => error.FileNotFound,
        .ACCES, .PERM => error.AccessDenied,
        else => error.StatFailed,
    };
}

pub fn stampOf(path: []const u8) ?Stamp {
    const st = statOf(path) catch return null;
    return .{ .sec = st.mtime.sec, .nsec = st.mtime.nsec, .size = st.size };
}

pub fn load(gpa: std.mem.Allocator, io: Io, path: []const u8) !Loaded {
    const st = try statOf(path);
    if (st.mode & linux.S.IFMT != linux.S.IFREG) return error.NotFile;
    const stamp = stampOf(path) orelse return error.FileNotFound;
    const bytes = try Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(limit));
    defer gpa.free(bytes);
    const text, const form = try decode(gpa, bytes);
    return .{ .text = text, .form = form, .stamp = stamp };
}

pub fn save(gpa: std.mem.Allocator, io: Io, path: []const u8, text: []const u8, form: Form) !Stamp {
    const bytes = try encode(gpa, text, form);
    defer gpa.free(bytes);
    const cwd = Io.Dir.cwd();
    const old: ?linux.Statx = statOf(path) catch |err| if (err == error.FileNotFound) null else return err;
    const real = if (old != null) try cwd.realPathFileAlloc(io, path, gpa) else try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(real);
    const alone = if (old) |st| st.uid == linux.getuid() and st.nlink == 1 else true;
    if (!alone or !(try swapIn(gpa, real, bytes, if (old) |st| st.mode & 0o7777 else 0o666, old != null))) {
        try writeOver(real, bytes);
    }
    return stampOf(path) orelse error.FileNotFound;
}

fn swapIn(gpa: std.mem.Allocator, real: [:0]const u8, bytes: []const u8, mode: u32, exact: bool) !bool {
    const tmp = try std.fmt.allocPrintSentinel(gpa, "{s}/.{s}.tamamo-{d}", .{ std.fs.path.dirname(real) orelse "/", std.fs.path.basename(real), linux.getpid() }, 0);
    defer gpa.free(tmp);
    const rc = linux.open(tmp, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, mode);
    switch (linux.errno(rc)) {
        .SUCCESS => {},
        .NOSPC, .DQUOT => return error.NoSpaceLeft,
        .NOENT => return error.FileNotFound,
        else => return false,
    }
    const fd: i32 = @intCast(rc);
    errdefer _ = linux.unlink(tmp);
    {
        defer _ = linux.close(fd);
        if (exact) _ = linux.fchmod(fd, mode);
        try writeAll(fd, bytes);
        if (linux.errno(linux.fsync(fd)) != .SUCCESS) return error.WriteFailed;
    }
    if (linux.errno(linux.rename(tmp, real)) != .SUCCESS) return error.WriteFailed;
    return true;
}

fn writeOver(real: [:0]const u8, bytes: []const u8) !void {
    const rc = linux.open(real, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o666);
    switch (linux.errno(rc)) {
        .SUCCESS => {},
        .ROFS => return error.ReadOnlyFileSystem,
        .ACCES, .PERM => return error.AccessDenied,
        else => return error.WriteFailed,
    }
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    try writeAll(fd, bytes);
    if (linux.errno(linux.fsync(fd)) != .SUCCESS) return error.WriteFailed;
}

pub fn writeAll(fd: i32, bytes: []const u8) !void {
    var rest = bytes;
    while (rest.len > 0) {
        const rc = linux.write(fd, rest.ptr, rest.len);
        switch (linux.errno(rc)) {
            .SUCCESS => rest = rest[rc..],
            .INTR => {},
            .NOSPC, .DQUOT => return error.NoSpaceLeft,
            else => return error.WriteFailed,
        }
    }
}

test "mixed line breaks are known and never doubled" {
    const gpa = std.testing.allocator;
    const text, var form = try decode(gpa, "a\r\nb\nc\r\n");
    defer gpa.free(text);
    try std.testing.expect(form.mixed and !form.crlf);
    form.crlf = true;
    const out = try encode(gpa, text, form);
    defer gpa.free(out);
    try std.testing.expectEqualStrings("a\r\nb\r\nc\r\n", out);
}

test "codes survive a round trip" {
    const gpa = std.testing.allocator;
    const text = "玉藻の前\n日本語のテスト。カタカナ\nabc\n";
    for (std.enums.values(Code)) |code| for ([_]bool{ false, true }) |crlf| {
        const bytes = encode(gpa, text, .{ .code = code, .crlf = crlf }) catch |err| if (err == error.NoConverter) continue else return err;
        defer gpa.free(bytes);
        const back, const form = try decode(gpa, bytes);
        defer gpa.free(back);
        try std.testing.expectEqualStrings(text, back);
        try std.testing.expectEqual(code, form.code);
        try std.testing.expectEqual(crlf, form.crlf);
    };
    try std.testing.expectError(error.NotText, decode(gpa, "\x7fELF\x00\x01"));
}
