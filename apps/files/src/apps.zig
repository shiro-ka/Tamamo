const std = @import("std");
const testing = std.testing;

pub const Desktop = struct {
    name: []const u8,
    mime: []const u8,
};

pub fn mimeFromGlobs(globs: []const u8, file_name: []const u8) ?[]const u8 {
    var best: ?[]const u8 = null;
    var best_weight: u32 = 0;
    var best_len: usize = 0;
    var lines = std.mem.splitScalar(u8, globs, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        var fields = std.mem.splitScalar(u8, line, ':');
        const weight = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
        const mime = fields.next() orelse continue;
        const glob = fields.next() orelse continue;
        const flags = fields.next() orelse "";
        const case_sensitive = std.mem.indexOf(u8, flags, "cs") != null;
        if (!globMatch(glob, file_name, case_sensitive)) continue;
        if (best == null or weight > best_weight or (weight == best_weight and glob.len > best_len)) {
            best = mime;
            best_weight = weight;
            best_len = glob.len;
        }
    }
    return best;
}

fn globMatch(glob: []const u8, name: []const u8, case_sensitive: bool) bool {
    if (glob.len > 1 and glob[0] == '*' and std.mem.indexOfAny(u8, glob[1..], "*?[") == null) {
        const tail = glob[1..];
        if (name.len < tail.len) return false;
        const end = name[name.len - tail.len ..];
        return if (case_sensitive) std.mem.eql(u8, end, tail) else std.ascii.eqlIgnoreCase(end, tail);
    }
    if (std.mem.indexOfAny(u8, glob, "*?[") != null) return false;
    return if (case_sensitive) std.mem.eql(u8, glob, name) else std.ascii.eqlIgnoreCase(glob, name);
}

pub fn mimeChain(gpa: std.mem.Allocator, subclasses: []const u8, mime: []const u8) !std.ArrayList([]const u8) {
    var chain: std.ArrayList([]const u8) = .empty;
    errdefer chain.deinit(gpa);
    try chain.append(gpa, mime);
    var i: usize = 0;
    while (i < chain.items.len) : (i += 1) {
        const child = chain.items[i];
        var lines = std.mem.splitScalar(u8, subclasses, '\n');
        while (lines.next()) |line| {
            var parts = std.mem.splitScalar(u8, line, ' ');
            if (!std.mem.eql(u8, parts.next() orelse continue, child)) continue;
            const parent = parts.next() orelse continue;
            if (!contains(chain.items, parent)) try chain.append(gpa, parent);
        }
    }
    if (std.mem.startsWith(u8, mime, "text/") and !contains(chain.items, "text/plain")) try chain.append(gpa, "text/plain");
    return chain;
}

fn contains(list: []const []const u8, item: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, item)) return true;
    }
    return false;
}

pub fn parseDesktop(text: []const u8, lang: []const u8) ?Desktop {
    var in_entry = false;
    var name: ?[]const u8 = null;
    var local_name: ?[]const u8 = null;
    var local_rank: u8 = 0;
    var mime: []const u8 = "";
    var is_app = false;
    var lang_short = lang;
    if (std.mem.indexOfAny(u8, lang, "_.@")) |k| lang_short = lang[0..k];
    var lang_region = lang;
    if (std.mem.indexOfAny(u8, lang, ".@")) |k| lang_region = lang[0..k];

    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            in_entry = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!in_entry) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " ");
        const value = std.mem.trim(u8, line[eq + 1 ..], " ");
        if (std.mem.eql(u8, key, "Name")) {
            name = value;
        } else if (std.mem.startsWith(u8, key, "Name[") and key[key.len - 1] == ']') {
            const tag = key[5 .. key.len - 1];
            const rank: u8 = if (lang_region.len > 0 and std.mem.eql(u8, tag, lang_region)) 2 else if (lang_short.len > 0 and std.mem.eql(u8, tag, lang_short)) 1 else 0;
            if (rank > local_rank) {
                local_name = value;
                local_rank = rank;
            }
        } else if (std.mem.eql(u8, key, "MimeType")) {
            mime = value;
        } else if (std.mem.eql(u8, key, "Type")) {
            is_app = std.mem.eql(u8, value, "Application");
        } else if (std.mem.eql(u8, key, "NoDisplay") or std.mem.eql(u8, key, "Hidden")) {
            if (std.mem.eql(u8, value, "true")) return null;
        }
    }
    if (!is_app or mime.len == 0) return null;
    return .{ .name = local_name orelse name orelse return null, .mime = mime };
}

pub fn handles(mime_field: []const u8, mime: []const u8) bool {
    var parts = std.mem.splitScalar(u8, mime_field, ';');
    while (parts.next()) |m| {
        if (std.mem.eql(u8, m, mime)) return true;
    }
    return false;
}

pub fn mimeComment(xml: []const u8, lang: []const u8) ?[]const u8 {
    var short = lang;
    if (std.mem.indexOfAny(u8, lang, "_.@")) |k| short = lang[0..k];
    var plain: ?[]const u8 = null;
    var rest = xml;
    while (std.mem.indexOf(u8, rest, "<comment")) |start| {
        rest = rest[start + "<comment".len ..];
        const close = std.mem.indexOfScalar(u8, rest, '>') orelse return plain;
        const attrs = rest[0..close];
        const body_start = close + 1;
        const end = std.mem.indexOf(u8, rest[body_start..], "</comment>") orelse return plain;
        const body = rest[body_start .. body_start + end];
        rest = rest[body_start + end ..];
        if (std.mem.trim(u8, attrs, " ").len == 0) {
            if (plain == null) plain = body;
            continue;
        }
        var want_buf: [40]u8 = undefined;
        const want = std.fmt.bufPrint(&want_buf, "xml:lang=\"{s}\"", .{short}) catch continue;
        if (short.len > 0 and std.mem.indexOf(u8, attrs, want) != null) return body;
    }
    return plain;
}

test "mimeComment" {
    const xml =
        \\<mime-type type="text/plain">
        \\  <comment>Plain text document</comment>
        \\  <comment xml:lang="ja-x">X</comment>
        \\  <comment xml:lang="ja">プレーンテキストドキュメント</comment>
        \\</mime-type>
    ;
    try testing.expectEqualStrings("プレーンテキストドキュメント", mimeComment(xml, "ja_JP.UTF-8").?);
    try testing.expectEqualStrings("Plain text document", mimeComment(xml, "C").?);
    try testing.expect(mimeComment("<mime-type/>", "ja") == null);
}

const sample_globs =
    \\# comment
    \\50:text/plain:*.txt
    \\50:text/x-csrc:*.c:cs
    \\50:text/x-c++src:*.C:cs
    \\50:model/gltf-binary:*.glb
    \\50:application/gzip:*.gz
    \\50:application/x-compressed-tar:*.tar.gz
    \\50:text/x-makefile:makefile
;

test "mimeFromGlobs" {
    try testing.expectEqualStrings("text/plain", mimeFromGlobs(sample_globs, "メモ.TXT").?);
    try testing.expectEqualStrings("text/x-csrc", mimeFromGlobs(sample_globs, "a.c").?);
    try testing.expectEqualStrings("text/x-c++src", mimeFromGlobs(sample_globs, "a.C").?);
    try testing.expectEqualStrings("model/gltf-binary", mimeFromGlobs(sample_globs, "fish2.glb").?);
    try testing.expectEqualStrings("application/x-compressed-tar", mimeFromGlobs(sample_globs, "x.tar.gz").?);
    try testing.expectEqualStrings("text/x-makefile", mimeFromGlobs(sample_globs, "Makefile").?);
    try testing.expect(mimeFromGlobs(sample_globs, "README") == null);
}

test "mimeChain" {
    const subclasses =
        \\text/x-csrc text/x-c++src
        \\text/x-c++src text/plain
        \\model/gltf+json application/json
    ;
    var chain = try mimeChain(testing.allocator, subclasses, "text/x-csrc");
    defer chain.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 3), chain.items.len);
    try testing.expectEqualStrings("text/x-c++src", chain.items[1]);
    try testing.expectEqualStrings("text/plain", chain.items[2]);

    var md = try mimeChain(testing.allocator, subclasses, "text/markdown");
    defer md.deinit(testing.allocator);
    try testing.expectEqualStrings("text/plain", md.items[1]);
}

test "parseDesktop" {
    const kate =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Kate
        \\Name[ja]=Kate ja
        \\Name[ja_JP]=Kate jp
        \\MimeType=text/plain;text/x-csrc;
        \\
        \\[Desktop Action new]
        \\Name=New Window
    ;
    const d = parseDesktop(kate, "ja_JP.UTF-8").?;
    try testing.expectEqualStrings("Kate jp", d.name);
    try testing.expect(handles(d.mime, "text/x-csrc"));
    try testing.expect(!handles(d.mime, "text/x"));
    try testing.expectEqualStrings("Kate ja", parseDesktop(kate, "ja").?.name);
    try testing.expectEqualStrings("Kate", parseDesktop(kate, "C").?.name);

    const hidden =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=X
        \\NoDisplay=true
        \\MimeType=text/plain;
    ;
    try testing.expect(parseDesktop(hidden, "ja") == null);
    try testing.expect(parseDesktop("[Desktop Entry]\nType=Application\nName=Y\n", "ja") == null);
}
