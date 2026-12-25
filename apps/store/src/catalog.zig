const std = @import("std");

pub const App = struct {
    id: []const u8,
    name: []const u8,
    name_en: []const u8,
    summary: []const u8,
    developer: []const u8,
    license: []const u8,
    ref: []const u8,
    cats: u32,
    updated: i64,
    version: []const u8,
    raw: []const u8,
};

pub const categories = [_][2][]const u8{
    .{ "ゲーム", "Game" },
    .{ "音と動画", "AudioVideo" },
    .{ "画像", "Graphics" },
    .{ "文書", "Office" },
    .{ "ネット", "Network" },
    .{ "開発", "Development" },
    .{ "学び", "Education" },
    .{ "道具", "Utility" },
};

fn entity(name: []const u8) ?u21 {
    const list = .{ .{ "amp", '&' }, .{ "lt", '<' }, .{ "gt", '>' }, .{ "quot", '"' }, .{ "apos", '\'' } };
    inline for (list) |e| if (std.mem.eql(u8, name, e[0])) return e[1];
    if (name.len > 2 and name[0] == '#' and name[1] == 'x') return std.fmt.parseInt(u21, name[2..], 16) catch null;
    if (name.len > 1 and name[0] == '#') return std.fmt.parseInt(u21, name[1..], 10) catch null;
    return null;
}

pub fn plain(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var space = true;
    while (i < text.len) {
        const c = text[i];
        if (c == '<') {
            i = (std.mem.indexOfScalarPos(u8, text, i, '>') orelse text.len - 1) + 1;
            continue;
        }
        if (std.ascii.isWhitespace(c)) {
            if (!space) try out.append(a, ' ');
            space = true;
            i += 1;
            continue;
        }
        space = false;
        if (c == '&') if (std.mem.indexOfScalarPos(u8, text, i, ';')) |end| if (end - i < 12) if (entity(text[i + 1 .. end])) |cp| {
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &buf) catch 0;
            try out.appendSlice(a, buf[0..n]);
            i = end + 1;
            continue;
        };
        try out.append(a, c);
        i += 1;
    }
    const got = std.mem.trimEnd(u8, out.items, " ");
    return if (std.unicode.utf8ValidateSlice(got)) got else "";
}

const Tag = struct { attrs: []const u8, body: []const u8, end: usize };

fn next(text: []const u8, name: []const u8, from: usize) ?Tag {
    var at = from;
    while (std.mem.indexOfPos(u8, text, at, name)) |i| {
        at = i + name.len;
        if (i == 0 or text[i - 1] != '<' or at >= text.len) continue;
        if (text[at] != '>' and text[at] != ' ' and text[at] != '/') continue;
        const open = std.mem.indexOfScalarPos(u8, text, at, '>') orelse return null;
        if (text[open - 1] == '/') return .{ .attrs = text[at..open], .body = text[open..open], .end = open + 1 };
        var close = open + 1;
        while (std.mem.indexOfPos(u8, text, close, name)) |j| : (close = j + name.len) {
            if (j >= 2 and text[j - 1] == '/' and text[j - 2] == '<') return .{ .attrs = text[at..open], .body = text[open + 1 .. j - 2], .end = j + name.len + 1 };
        }
        return null;
    }
    return null;
}

fn without(text: []const u8, name: []const u8) [2][]const u8 {
    const t = next(text, name, 0) orelse return .{ text, "" };
    const start = std.mem.lastIndexOfScalar(u8, text[0 .. @intFromPtr(t.body.ptr) - @intFromPtr(text.ptr)], '<') orelse 0;
    return .{ text[0..start], text[t.end..] };
}

fn lang(attrs: []const u8) enum { none, ja, other } {
    const i = std.mem.indexOf(u8, attrs, "xml:lang=\"") orelse return .none;
    return if (std.mem.startsWith(u8, attrs[i + 10 ..], "ja\"")) .ja else .other;
}

fn both(text: []const u8, name: []const u8) struct { en: []const u8 = "", ja: []const u8 = "" } {
    var out: @TypeOf(both(text, name)) = .{};
    var at: usize = 0;
    while (next(text, name, at)) |t| {
        at = t.end;
        switch (lang(t.attrs)) {
            .none => if (out.en.len == 0) {
                out.en = t.body;
            },
            .ja => if (out.ja.len == 0) {
                out.ja = t.body;
            },
            .other => {},
        }
    }
    return out;
}

fn attr(attrs: []const u8, name: []const u8) []const u8 {
    const i = std.mem.indexOf(u8, attrs, name) orelse return "";
    const from = i + name.len + 2;
    if (from > attrs.len) return "";
    const end = std.mem.indexOfScalarPos(u8, attrs, from, '"') orelse return "";
    return attrs[from..end];
}

pub fn parse(a: std.mem.Allocator, xml: []const u8) ![]App {
    var out: std.ArrayList(App) = .empty;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, xml, at, "<component ")) |i| {
        const end = std.mem.indexOfPos(u8, xml, i, "</component>") orelse break;
        at = end;
        const open = std.mem.indexOfScalarPos(u8, xml, i, '>') orelse break;
        const kind = attr(xml[i..open], "type");
        if (!std.mem.eql(u8, kind, "desktop-application") and !std.mem.eql(u8, kind, "desktop") and !std.mem.eql(u8, kind, "console-application")) continue;
        try one(a, xml[open + 1 .. end], &out);
    }
    std.mem.sort(App, out.items, {}, struct {
        fn less(_: void, x: App, y: App) bool {
            return x.updated > y.updated;
        }
    }.less);
    return out.items;
}

fn one(a: std.mem.Allocator, raw: []const u8, out: *std.ArrayList(App)) !void {
    const bundle = next(raw, "bundle", 0) orelse return;
    const ref = std.mem.trim(u8, bundle.body, " \n");
    if (!std.mem.startsWith(u8, ref, "app/")) return;
    var it = std.mem.splitScalar(u8, ref, '/');
    _ = it.next();
    const id = it.next() orelse return;
    const parts = without(raw, "developer");
    var name = both(parts[0], "name");
    if (name.en.len == 0) name = both(parts[1], "name");
    const summary = both(raw, "summary");
    const dev = if (next(raw, "developer", 0)) |d| both(d.body, "name").en else "";
    var cats: u32 = 0;
    if (next(raw, "categories", 0)) |c| {
        var k: usize = 0;
        while (next(c.body, "category", k)) |t| {
            k = t.end;
            for (categories, 0..) |known, n| if (std.mem.eql(u8, t.body, known[1])) {
                cats |= @as(u32, 1) << @intCast(n);
            };
        }
    }
    const release: []const u8 = if (next(raw, "release", 0)) |r| r.attrs else "";
    const en = try plain(a, name.en);
    try out.append(a, .{
        .id = id,
        .name = if (name.ja.len > 0) try plain(a, name.ja) else en,
        .name_en = en,
        .summary = try plain(a, if (summary.ja.len > 0) summary.ja else summary.en),
        .developer = try plain(a, dev),
        .license = if (next(raw, "project_license", 0)) |l| try plain(a, l.body) else "",
        .ref = ref,
        .cats = cats,
        .updated = std.fmt.parseInt(i64, attr(release, "timestamp"), 10) catch 0,
        .version = attr(release, " version"),
        .raw = raw,
    });
}

pub fn describe(a: std.mem.Allocator, app: *const App) ![]const u8 {
    const parts = without(app.raw, "releases");
    var d = both(parts[0], "description");
    if (d.en.len == 0) d = both(parts[1], "description");
    const text = if (d.ja.len > 0) d.ja else d.en;
    var out: std.ArrayList(u8) = .empty;
    var at: usize = 0;
    var was_item = false;
    while (at < text.len) {
        const p = next(text, "p", at);
        const l = next(text, "li", at);
        const item = l != null and (p == null or l.?.end < p.?.end);
        const t = if (item) l.? else p orelse break;
        at = t.end;
        if (lang(t.attrs) == .other) continue;
        const line = try plain(a, t.body);
        if (line.len == 0) continue;
        if (out.items.len > 0) try out.appendSlice(a, if (item and was_item) "\n" else "\n\n");
        if (item) try out.appendSlice(a, "・");
        try out.appendSlice(a, line);
        was_item = item;
    }
    return out.items;
}

pub fn score(app: *const App, q: []const u8) u32 {
    var best: u32 = 0;
    for ([_][]const u8{ app.name, app.name_en }) |n| {
        const i = std.ascii.findIgnoreCase(n, q) orelse continue;
        const v: u32 = if (n.len == q.len) 100 else if (i == 0) 80 else if (n[i - 1] == ' ') 70 else 50;
        best = @max(best, v);
    }
    if (best == 0 and std.ascii.findIgnoreCase(app.id, q) != null) best = 40;
    if (best == 0 and std.ascii.findIgnoreCase(app.summary, q) != null) best = 20;
    return best;
}

test "reads a component" {
    const xml =
        \\<components><component type="desktop-application"><id>org.x.App</id>
        \\<developer id="x"><name>Dev &amp; Co</name></developer>
        \\<name xml:lang="de">Rechner</name><name>Calc</name><name xml:lang="ja">電卓</name>
        \\<summary>Add  numbers</summary><project_license>MIT</project_license>
        \\<releases><release timestamp="5" version="1.2"><description><p>Fixes</p></description></release></releases>
        \\<description><p>Hello &lt;you&gt;</p><ul><li>one</li><li>two</li></ul></description>
        \\<categories><category>Game</category><category>Utility</category></categories>
        \\<bundle type="flatpak" runtime="r">app/org.x.App/x86_64/stable</bundle></component>
        \\<component type="addon"><id>a</id></component></components>
    ;
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const apps = try parse(ar.allocator(), xml);
    try std.testing.expectEqual(@as(usize, 1), apps.len);
    const x = apps[0];
    try std.testing.expectEqualStrings("電卓", x.name);
    try std.testing.expectEqualStrings("Calc", x.name_en);
    try std.testing.expectEqualStrings("Dev & Co", x.developer);
    try std.testing.expectEqualStrings("Add numbers", x.summary);
    try std.testing.expectEqualStrings("1.2", x.version);
    try std.testing.expectEqual(@as(i64, 5), x.updated);
    try std.testing.expectEqual(@as(u32, 0b10000001), x.cats);
    try std.testing.expectEqualStrings("Hello <you>\n\n・one\n・two", try describe(ar.allocator(), &x));
    try std.testing.expectEqual(@as(u32, 80), score(&x, "ca"));
}
