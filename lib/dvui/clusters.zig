const std = @import("std");

const Point = struct { len: usize, cp: u32 };

fn pointAt(text: []const u8, at: usize) ?Point {
    if (at >= text.len) return null;
    const len = std.unicode.utf8ByteSequenceLength(text[at]) catch return null;
    if (at + len > text.len) return null;
    return .{ .len = len, .cp = std.unicode.utf8Decode(text[at..][0..len]) catch return null };
}

fn isPicture(cp: u32) bool {
    return switch (cp) {
        0xA9, 0xAE, 0x203C, 0x2049, 0x2122, 0x2139, 0x2190...0x21FF, 0x2300...0x23FF, 0x24C2, 0x25A0...0x27BF, 0x2900...0x297F, 0x2B00...0x2BFF, 0x3030, 0x303D, 0x3297, 0x3299, 0x1F000...0x1F1E5, 0x1F200...0x1F3FA, 0x1F400...0x1FAFF => true,
        else => false,
    };
}

fn isLetter(cp: u32) bool {
    return cp >= 0x1F1E6 and cp <= 0x1F1FF;
}

fn isPart(cp: u32) bool {
    return switch (cp) {
        0x200D, 0x20E3, 0xFE0F, 0x1F3FB...0x1F3FF, 0xE0020...0xE007F => true,
        else => isPicture(cp) or isLetter(cp),
    };
}

pub fn length(text: []const u8) usize {
    if (text.len < 4) return 0;
    if (text[0] < 0x80) {
        const digit = std.ascii.isDigit(text[0]) or text[0] == '#' or text[0] == '*';
        return if (digit and std.mem.startsWith(u8, text[1..], "\u{FE0F}\u{20E3}")) 7 else 0;
    }
    const first = pointAt(text, 0) orelse return 0;
    if (isLetter(first.cp)) {
        const second = pointAt(text, first.len) orelse return 0;
        return if (isLetter(second.cp)) first.len + second.len else 0;
    }
    if (!isPicture(first.cp)) return 0;
    var at = first.len;
    while (pointAt(text, at)) |p| {
        switch (p.cp) {
            0xFE0F, 0x20E3, 0x1F3FB...0x1F3FF, 0xE0020...0xE007F => at += p.len,
            0x200D => {
                const next = pointAt(text, at + p.len) orelse break;
                if (!isPicture(next.cp)) break;
                at += p.len + next.len;
            },
            else => break,
        }
    }
    return if (at > first.len) at else 0;
}

pub fn before(text: []const u8) usize {
    var from = text.len;
    while (from > 0) {
        var k = from - 1;
        while (k > 0 and text[k] & 0xc0 == 0x80) k -= 1;
        const p = pointAt(text, k) orelse break;
        if (p.cp < 0x80) {
            if (from < text.len) from = k;
            break;
        }
        if (!isPart(p.cp)) break;
        from = k;
    }
    while (from < text.len) {
        const n = length(text[from..]);
        const step = if (n > 0) n else (pointAt(text, from) orelse return 0).len;
        if (from + step >= text.len) return n;
        from += step;
    }
    return 0;
}

test "what counts as one" {
    const t = std.testing;
    for ([_][]const u8{ "👨‍👩‍👧‍👦", "🇯🇵", "👍🏽", "❤️", "❤️‍🔥", "1️⃣", "🏴󠁧󠁢󠁳󠁣󠁴󠁿", "🏳️‍🌈" }) |s| {
        try t.expectEqual(s.len, length(s));
        try t.expectEqual(s.len, before(s));
        var buf: [80]u8 = undefined;
        const around = try std.fmt.bufPrint(&buf, "あ{s}", .{s});
        try t.expectEqual(s.len, before(around));
        const tail = try std.fmt.bufPrint(&buf, "{s}b", .{s});
        try t.expectEqual(s.len, length(tail));
        try t.expectEqual(@as(usize, 0), before(tail));
    }
    for ([_][]const u8{ "👨", "abcd", "12345", "日本語", "か\u{3099}か", "", "🇯", "©2026", "👨\u{200D}" }) |s| try t.expectEqual(@as(usize, 0), length(s));
    try t.expectEqual(@as(usize, 8), before("🇯🇵🇺🇸"));
    try t.expectEqual(@as(usize, 0), before("🇯🇵🇺"));
    try t.expectEqual(@as(usize, 0), before("👍🏽👨"));
}

test "broken text does not stop it" {
    var buf: [12]u8 = undefined;
    var r: std.Random.DefaultPrng = .init(1);
    for (0..200000) |_| {
        const good = "👨‍❤🇯1️⃣";
        for (&buf) |*b| b.* = good[r.random().uintLessThan(usize, good.len)];
        try std.testing.expect(length(&buf) <= buf.len);
        try std.testing.expect(before(&buf) <= buf.len);
    }
}
