const std = @import("std");
const dvui = @import("dvui");
const desktop = @import("tamamo_desktop");
const config = @import("tamamo_config");
const run = @import("run.zig");
const ui = @import("ui.zig");
const link = @import("tamamo_link");
const tamamo_theme = @import("tamamo_theme");

var set: ?desktop.Settings = null;
var base: desktop.Settings = .{};

fn store(gpa: std.mem.Allocator) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const now = config.merge(desktop.Settings, base, set.?, desktop.load(arena.allocator(), dvui.io));
    desktop.save(arena.allocator(), dvui.io, now) catch return run.say("設定を保存できませんでした");
    set = now;
    base = now;
}

fn size(label: []const u8, idx: usize, value: *u16, min: u16, max: u16) bool {
    var f: f32 = @floatFromInt(value.*);
    if (!ui.slide(label, idx, "{d:.0}", &f, @floatFromInt(min), @floatFromInt(max), 1)) return false;
    value.* = @intFromFloat(@round(std.math.clamp(f, @as(f32, @floatFromInt(min)), @as(f32, @floatFromInt(max)))));
    return true;
}

pub fn printIdle(arena: std.mem.Allocator, io: std.Io) void {
    const s = desktop.load(arena, io).idle.seconds();
    var buf: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{d} {d} {d}\n", .{ s[0], s[1], s[2] }) catch return;
    _ = std.c.write(1, text.ptr, text.len);
}

fn load(gpa: std.mem.Allocator) void {
    if (set != null) return;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    set = desktop.load(arena.allocator(), dvui.io);
    base = set.?;
}

var kde_moves: ?bool = null;

pub fn moves() bool {
    load(std.heap.c_allocator);
    return switch (set.?.windows.motion) {
        .desktop => kde_moves orelse asked: {
            var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
            defer arena.deinit();
            kde_moves = desktop.kdeMoves(arena.allocator(), dvui.io);
            break :asked kde_moves.?;
        },
        .on => true,
        .off => false,
    };
}

const minutes = [_]u16{ 0, 1, 3, 5, 10, 15, 30, 60, 120 };
const minute_names = [_][]const u8{ "しない", "1分", "3分", "5分", "10分", "15分", "30分", "1時間", "2時間" };

fn after(label: []const u8, idx: usize, value: *u16) bool {
    var at: usize = 0;
    for (minutes, 0..) |m, i| if (m <= value.*) {
        at = i;
    };
    if (!ui.choose(label, idx, &minute_names, &at)) return false;
    value.* = minutes[at];
    return true;
}

pub fn powerFrame(gpa: std.mem.Allocator) void {
    load(gpa);
    const i = &set.?.idle;
    ui.heading("触っていないとき", 0);
    var changed = after("ロックするまで", 0, &i.lock_minutes);
    if (after("画面を消すまで", 1, &i.screen_off_minutes)) changed = true;
    if (after("ロック中に画面を消すまで", 3, &i.locked_screen_off_minutes)) changed = true;
    if (after("スリープするまで", 2, &i.sleep_minutes)) changed = true;
    ui.note("動画の再生中など、アプリが止めている間は数えません。ただし「ロック中に画面を消すまで」は、いつも数えます。スリープするときは、いつもロックします。", 0);
    if (!changed) return;
    store(gpa);
    run.act(&.{ "pkill", "-f", "^swayidle -w timeout" });
}

pub fn notesFrame(gpa: std.mem.Allocator) void {
    load(gpa);
    const n = &set.?.notifications;
    ui.heading("通知", 0);
    if (ui.check("通知を画面に出す", 0, &n.show)) store(gpa);
    ui.note("出さないときも、届いた通知はパネルのベルから読めます。急ぎの通知は、いつも出します。", 0);
    if (!n.show) return;
    if (size("出しておく秒数", 1, &n.seconds, 2, 30)) store(gpa);
    var at: usize = @backingInt(n.corner);
    if (ui.choose("出す場所", 2, &.{ "左上", "右上", "左下", "右下" }, &at)) {
        n.corner = @fromBackingInt(@intCast(at));
        store(gpa);
    }
    ui.note("画面が2枚以上あるときは、「画面」で選んだメインの画面に出ます。", 1);
}

var letters: ?u16 = null;
var letters_at: i128 = 0;
const letters_wait = 400 * std.time.ns_per_ms;

fn lettersRow(gpa: std.mem.Allocator) void {
    ui.heading("文字", 0);
    var now: u16 = letters orelse @round(tamamo_theme.current.font_size);
    if (size("文字の大きさ", 22, &now, 12, 24)) {
        letters = now;
        letters_at = run.nowNs() + letters_wait;
    }
    ui.note("パネルや設定などは、すぐに変わります。KDE のアプリと Floorp は、開き直すと変わります。", 8);
    const picked = letters orelse return;
    if (run.nowNs() < letters_at) return dvui.timer(dvui.parentGet().data().id, 100_000);
    letters = null;
    tamamo_theme.setFontSize(gpa, dvui.io, @intCast(picked)) catch return run.say("設定を保存できませんでした");
    var buf: [8]u8 = undefined;
    run.launch(&.{ "/usr/libexec/tamamo-font", std.fmt.bufPrint(&buf, "{d}", .{picked}) catch return });
}

pub fn frame(gpa: std.mem.Allocator) void {
    lettersRow(gpa);
    load(gpa);
    ui.heading("ウィンドウ", 2);
    const w = &set.?.windows;
    var moved = size("枠の太さ", 10, &w.border, 0, 8);
    const most = desktop.Windows.most(w.border);
    if (moved) w.radius = most;
    if (most > 0 and size("角の丸み", 11, &w.radius, 0, most)) moved = true;
    if (size("ウィンドウの間", 12, &w.gap, 0, 32)) moved = true;
    ui.note("丸みは、中のアプリの角を枠で隠せる範囲で選べます。枠の太さを変えると、いちばん大きい丸みになります。", 2);
    if (ui.check("タイトルバーを出す", 21, &w.title_bar)) moved = true;
    ui.note("題名と、閉じるなどのボタンが出ます。自分でボタンを描くアプリ、全画面、タブで重ねたものには出しません。", 7);
    var at_center: usize = @backingInt(w.drop_center);
    if (ui.choose("真ん中に落とすと", 13, &.{ "タブにする", "入れ替える" }, &at_center)) {
        w.drop_center = @fromBackingInt(@intCast(at_center));
        moved = true;
    }
    if (ui.check("ウィンドウの間をつかんで大きさを変える", 14, &w.drag_gaps)) moved = true;
    if (w.drag_gaps) ui.note("間を2回続けて押すと、同じ大きさに戻ります。", 3);
    var small: usize = @backingInt(w.when_small);
    if (ui.choose("小さすぎるとき", 17, &.{ "場面に合わせて選ぶ", "いちばん大きいものを半分にする", "タブで重ねる", "そのまま小さくする" }, &small)) {
        w.when_small = @fromBackingInt(@intCast(small));
        moved = true;
    }
    switch (w.when_small) {
        .auto => ui.note("新しく開くウィンドウが使えない小ささになるときは、いちばん大きいウィンドウの場所を半分にします。それを自分で並べていたときは、タブで重ねます。全画面や最大化のときは、いっぱいの大きさで前に出ます。", 4),
        .split_largest, .tabs => ui.note("全画面や最大化のときは、いっぱいの大きさで前に出ます。", 4),
        .shrink => {},
    }
    ui.heading("動き", 5);
    var motion: usize = @backingInt(w.motion);
    if (ui.choose("ふわっと動かす", 15, &.{ "KDE の設定に合わせる", "動かす", "動かさない" }, &motion)) {
        w.motion = @fromBackingInt(@intCast(motion));
        moved = true;
    }
    if (w.motion != .off and size("動く時間(ミリ秒)", 16, &w.glide_ms, 50, 500)) moved = true;
    ui.note("ウィンドウを開くときと場所が替わるとき、起動メニューや通知が出入りするときの動きです。", 9);
    if (moved) {
        store(gpa);
        link.tell(.@"reload-windows");
    }

    ui.heading("水槽", 6);
    var look: usize = @backingInt(set.?.tank.look);
    if (ui.choose("見た目", 19, &.{ "夜光", "昼" }, &look)) {
        set.?.tank.look = @fromBackingInt(@intCast(look));
        store(gpa);
    }
    var beside: usize = @backingInt(set.?.tank.beside_game);
    if (ui.choose("ゲームの全画面中", 23, &.{ "止める", "ゆっくり", "そのまま" }, &beside)) {
        set.?.tank.beside_game = @fromBackingInt(@intCast(beside));
        store(gpa);
    }
    ui.note("画面が2枚以上あるとき、ゲームを全画面にしていないほうの画面の水槽です。", 10);

    const t = &set.?.timer;
    ui.heading("水槽の前に出すもの", 1);
    if (ui.check("タイマー", 0, &t.on)) store(gpa);
    if (t.on) {
        ui.note("何もない所を押したまま動かすと、場所を変えられます。時間は、ホイールで1分ずつ変わります。", 0);
        if (ui.check("時間が来たら音を鳴らす", 1, &t.sound)) store(gpa);
    }

    const k = &set.?.clipboard;
    ui.heading("コピー履歴", 3);
    if (ui.check("コピーしたものを覚えて、Super+V で選ぶ", 2, &k.on)) store(gpa);
    if (!k.on) return;
    ui.note("電源を切るかログアウトすると消えます。パスワード管理のアプリが秘密の印を付けたものは、覚えません。", 1);
    if (ui.check("選んだら、そのまま貼り付ける", 3, &k.paste_on_pick)) store(gpa);
    if (ui.check("コピーした元のアプリを閉じても、貼り付けられるようにする", 5, &k.keep_after_close)) store(gpa);
    ui.note("オンのあいだは、アプリがわざと空にしたコピーも戻ります。パスワードなどを時間で消すアプリを使うなら、オフにしてください。", 6);
    var f: f32 = @floatFromInt(k.max_items);
    if (ui.slide("覚える数", 4, "{d:.0}", &f, 10, 200, 10)) {
        k.max_items = @round(std.math.clamp(f, 10, 200));
        store(gpa);
    }
}
