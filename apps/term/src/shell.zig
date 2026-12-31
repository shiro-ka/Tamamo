const std = @import("std");

const plain = "/._-+=:,@%";

pub fn quote(w: *std.Io.Writer, path: []const u8) !void {
    var odd = path.len == 0;
    var control = false;
    for (path) |c| {
        if (c < 0x20 or c == 0x7f) control = true;
        if (c < 0x80 and !std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, plain, c) == null) odd = true;
    }
    if (!odd) return w.writeAll(path);
    try w.writeAll(if (control) "$'" else "'");
    for (path) |c| switch (c) {
        '\'' => try w.writeAll(if (control) "\\'" else "'\\''"),
        '\\' => try w.writeAll(if (control) "\\\\" else "\\"),
        0...0x1f, 0x7f => try w.print("\\{o:0>3}", .{c}),
        else => try w.writeByte(c),
    };
    try w.writeByte('\'');
}

test quote {
    const t = std.testing;
    for ([_][2][]const u8{
        .{ "/home/a/kick.wav", "/home/a/kick.wav" },
        .{ "/home/a/スネア.wav", "/home/a/スネア.wav" },
        .{ "/home/a/kick 01.wav", "'/home/a/kick 01.wav'" },
        .{ "/a/it's $x", "'/a/it'\\''s $x'" },
        .{ "/a/b\\c", "'/a/b\\c'" },
        .{ "/a/b\nc'd", "$'/a/b\\012c\\'d'" },
        .{ "~/x", "'~/x'" },
    }) |x| {
        var out: std.Io.Writer.Allocating = .init(t.allocator);
        defer out.deinit();
        try quote(&out.writer, x[0]);
        try t.expectEqualStrings(x[1], out.written());
    }
}
