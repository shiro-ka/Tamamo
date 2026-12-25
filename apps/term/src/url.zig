const std = @import("std");

pub const most_rows = 24;
const schemes = [_][]const u8{ "https://", "http://", "file://" };

pub fn find(text: []const u8, at: usize) ?[]const u8 {
    for (schemes) |scheme| {
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, text, from, scheme)) |start| {
            const end = start + length(text[start..]);
            if (at >= start and at < end and end - start > scheme.len) return text[start..end];
            from = start + scheme.len;
        }
    }
    return null;
}

fn length(text: []const u8) usize {
    var n: usize = 0;
    var open: usize = 0;
    while (n < text.len) : (n += 1) switch (text[n]) {
        ' ', '"', '<', '>', '`', '|', '\'', '\\', '^', '{', '}' => break,
        '(' => open += 1,
        ')' => {
            if (open == 0) break;
            open -= 1;
        },
        else => {},
    };
    while (n > 0 and std.mem.indexOfScalar(u8, ".,:;!?", text[n - 1]) != null) n -= 1;
    return n;
}

test find {
    const t = std.testing;
    const line = "see https://example.com/a?b=1, (http://x.y/z_(1)) end";
    try t.expectEqualStrings("https://example.com/a?b=1", find(line, 10).?);
    try t.expectEqualStrings("http://x.y/z_(1)", find(line, 40).?);
    try t.expect(find(line, 1) == null);
    try t.expect(find(line, 51) == null);
    try t.expect(find("https://", 2) == null);
}
