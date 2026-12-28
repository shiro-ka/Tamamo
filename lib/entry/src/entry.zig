const std = @import("std");

pub const steam = ".var/app/com.valvesoftware.Steam/.local/share/applications";
pub const folders = [_][]const u8{ ".local/share/applications", ".local/share/flatpak/exports/share/applications", "/var/lib/flatpak/exports/share/applications", "/usr/share/applications", steam };

pub fn isSteamGame(exec: []const u8) bool {
    const number = for ([_][]const u8{ "steam steam://rungameid/", "flatpak run com.valvesoftware.Steam steam://rungameid/" }) |head| {
        if (std.mem.startsWith(u8, exec, head)) break exec[head.len..];
    } else return false;
    for (number) |x| if (!std.ascii.isDigit(x)) return false;
    return number.len > 0;
}

test "only Steam's own shortcuts are taken from its folder" {
    try std.testing.expect(isSteamGame("steam steam://rungameid/1234"));
    try std.testing.expect(!isSteamGame("steam steam://rungameid/1234; rm x"));
    try std.testing.expect(!isSteamGame("steam steam://rungameid/"));
    try std.testing.expect(!isSteamGame("sh -c 'x'"));
}

pub const Entry = struct {
    name: []const u8 = "",
    plain_name: []const u8 = "",
    kind: []const u8 = "",
    plain_kind: []const u8 = "",
    kind_rank: u8 = 0,
    comment: []const u8 = "",
    comment_rank: u8 = 0,
    keywords: []const u8 = "",
    exec: []const u8 = "",
    icon: []const u8 = "",
    wm_class: []const u8 = "",
    mime: []const u8 = "",
    app: bool = false,
    other_type: bool = false,
    hidden: bool = false,

    pub fn role(self: *const Entry) []const u8 {
        if (self.kind.len > 0 and self.kind_rank >= self.comment_rank) return self.kind;
        return if (self.comment.len > 0) self.comment else self.kind;
    }

    pub fn handles(self: *const Entry, mime: []const u8) bool {
        return listHas(self.mime, mime);
    }
};

pub fn listHas(list: []const u8, want: []const u8) bool {
    var parts = std.mem.splitScalar(u8, list, ';');
    while (parts.next()) |p| if (std.mem.eql(u8, p, want)) return true;
    return false;
}

pub const Lang = struct {
    full: []const u8 = "",
    short: []const u8 = "",

    pub fn of(raw: []const u8) Lang {
        const full = raw[0 .. std.mem.findAny(u8, raw, ".@") orelse raw.len];
        return .{ .full = full, .short = full[0 .. std.mem.findScalar(u8, full, '_') orelse full.len] };
    }

    pub fn current() Lang {
        for ([_][*:0]const u8{ "LC_ALL", "LC_MESSAGES", "LANG" }) |name| if (std.c.getenv(name)) |v| if (v[0] != 0) return of(std.mem.span(v));
        return .{};
    }

    fn rank(self: Lang, tag: []const u8) u8 {
        if (self.full.len > 0 and std.mem.eql(u8, tag, self.full)) return 3;
        if (self.short.len > 0 and std.mem.eql(u8, tag, self.short)) return 2;
        return 0;
    }
};

pub fn parse(text: []const u8, lang: Lang) Entry {
    var out: Entry = .{};
    var name_rank: u8 = 0;
    var keywords_rank: u8 = 0;
    var inside = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            inside = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!inside) continue;
        const eq = std.mem.findScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " ");
        const value = std.mem.trim(u8, line[eq + 1 ..], " ");
        const open = std.mem.findScalar(u8, key, '[') orelse key.len;
        const plain = open == key.len;
        const rank: u8 = if (plain) 1 else lang.rank(std.mem.trimEnd(u8, key[open + 1 ..], "]"));
        const Key = enum { Name, GenericName, Comment, Keywords, Exec, Icon, StartupWMClass, MimeType, Type, NoDisplay, Hidden };
        switch (std.meta.stringToEnum(Key, key[0..open]) orelse continue) {
            .Name => {
                if (plain) out.plain_name = value;
                better(&out.name, &name_rank, value, rank);
            },
            .GenericName => {
                if (plain) out.plain_kind = value;
                better(&out.kind, &out.kind_rank, value, rank);
            },
            .Comment => better(&out.comment, &out.comment_rank, value, rank),
            .Keywords => better(&out.keywords, &keywords_rank, value, rank),
            .Exec => if (plain) {
                out.exec = value;
            },
            .Icon => if (plain) {
                out.icon = value;
            },
            .StartupWMClass => if (plain) {
                out.wm_class = value;
            },
            .MimeType => if (plain) {
                out.mime = value;
            },
            .Type => if (std.mem.eql(u8, value, "Application")) {
                out.app = true;
            } else {
                out.other_type = true;
            },
            .NoDisplay, .Hidden => if (std.mem.eql(u8, value, "true")) {
                out.hidden = true;
            },
        }
    }
    return out;
}

fn better(text: *[]const u8, best: *u8, value: []const u8, rank: u8) void {
    if (rank <= best.*) return;
    best.* = rank;
    text.* = value;
}

pub fn pathOf(buf: []u8, home: []const u8, folder: []const u8, id: []const u8) ?[]const u8 {
    if (id.len == 0 or std.mem.findScalar(u8, id, '/') != null) return null;
    if (folder[0] == '/') return std.fmt.bufPrint(buf, "{s}/{s}.desktop", .{ folder, id }) catch null;
    return std.fmt.bufPrint(buf, "{s}/{s}/{s}.desktop", .{ home, folder, id }) catch null;
}

pub fn stripSuffix(name: []const u8) []const u8 {
    return std.mem.cutSuffix(u8, name, ".desktop") orelse name;
}

const sample =
    \\# made by hand
    \\[Desktop Entry]
    \\Type=Application
    \\Name=Files
    \\Name[ja]=ファイル
    \\Name[ja_JP]=ファイルズ
    \\GenericName=File Manager
    \\Comment=Browse files
    \\Comment[ja]=ファイルを見る
    \\Keywords=folder;disk;
    \\Exec=files %U
    \\Icon=system-file-manager
    \\StartupWMClass=Files
    \\MimeType=inode/directory;text/x-csrc;
    \\
    \\[Desktop Action new]
    \\Name=New Window
    \\Icon=window-new
;

test "the main entry is read in the wanted language" {
    const t = std.testing;
    const e = parse(sample, .of("ja_JP.UTF-8"));
    try t.expectEqualStrings("ファイルズ", e.name);
    try t.expectEqualStrings("Files", e.plain_name);
    try t.expectEqualStrings("ファイルを見る", e.role());
    try t.expectEqualStrings("folder;disk;", e.keywords);
    try t.expectEqualStrings("files %U", e.exec);
    try t.expectEqualStrings("system-file-manager", e.icon);
    try t.expectEqualStrings("Files", e.wm_class);
    try t.expect(e.app and !e.hidden and !e.other_type);
    try t.expect(e.handles("text/x-csrc"));
    try t.expect(!e.handles("text/x"));
    try t.expectEqualStrings("ファイル", parse(sample, .of("ja")).name);
    const c = parse(sample, .of("C"));
    try t.expectEqualStrings("Files", c.name);
    try t.expectEqualStrings("File Manager", c.role());
}

test "hidden entries and other kinds" {
    const t = std.testing;
    try t.expect(parse("[Desktop Entry]\nName=X\nNoDisplay=true\n", .{}).hidden);
    try t.expect(parse("[Desktop Entry]\nName=X\nHidden=true\n", .{}).hidden);
    try t.expect(parse("[Desktop Entry]\nType=Link\nName=X\n", .{}).other_type);
    const later = parse("[Desktop Action A]\nIcon=a\n[Desktop Entry]\nIcon=b\nIcon[ja]=c\n", .of("ja"));
    try t.expectEqualStrings("b", later.icon);
    try t.expectEqualStrings("", parse("Icon=a\n", .{}).icon);
}

test "an id cannot leave the folder" {
    const t = std.testing;
    var buf: [200]u8 = undefined;
    try t.expectEqualStrings("/home/a/.local/share/applications/x.y.desktop", pathOf(&buf, "/home/a", folders[0], "x.y").?);
    try t.expectEqualStrings("/usr/share/applications/x.desktop", pathOf(&buf, "/home/a", folders[3], "x").?);
    try t.expectEqual(null, pathOf(&buf, "/home/a", folders[3], "../../evil"));
    try t.expectEqualStrings("x", stripSuffix("x.desktop"));
}
