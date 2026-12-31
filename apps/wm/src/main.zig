const std = @import("std");
const wayland = @import("wayland");
const tokens = @import("tamamo_tokens");
const tree = @import("tree.zig");
const Server = @import("server.zig").Server;
const link = @import("tamamo_link");
const ring = @import("tamamo_ring");
const devices = @import("devices.zig");
const frames = @import("frame.zig");
const bars = @import("bar.zig");
const desktop = @import("tamamo_desktop");
const panel = @import("tamamo_panel");
const game = @import("game.zig");
const skin = @import("skin.zig");
const wp = wayland.client.wp;
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;
const zwp = wayland.client.zwp;
const river = wayland.client.river;
const tamamo = wayland.client.tamamo;
const Rect = tree.Rect;
const Dir = tree.Dir;

const Theme = tokens.Tokens(tokens.Rgba);
const Mods = river.SeatV1.Modifiers;

var gap: i32 = (desktop.Windows{}).gap;
var border: i32 = (desktop.Windows{}).border;
var radius: i32 = (desktop.Windows{}).corner();
var kit: ?frames.Kit = null;
var title_bar = (desktop.Windows{}).title_bar;
var bars_ready = false;
var bar_font: f32 = 14;
var bar_generation: u32 = 0;
const tab_bar = 34;
const tab_space = 4;
const tab_most = 240;
const grab_least = 12;
const rise = 28;
const carry_least = 40;
const edge_reach = 16;
const least = [2]i32{ 400, 240 };
const tile_least = 100;
const space_count = 9;
const nudge_px = 40;
const no_display = 3;
const btn_left = 0x110;
const btn_right = 0x111;
const btn_mark = 0x11f;
const key_ctrl = 29;
const key_shift = 42;

const Space = struct {
    tiles: tree.Tree(*Window),
    stack: std.ArrayList(*Window) = .empty,
    tiling: bool = true,
    touched: bool = false,

    fn init() Space {
        return .{ .tiles = .{ .gpa = gpa, .needs = &groupNeeds } };
    }

    fn deinit(self: *Space) void {
        self.tiles.deinit();
        self.stack.deinit(gpa);
    }

    fn top(self: *const Space) ?*Window {
        return self.nth(0);
    }

    fn nth(self: *const Space, n: usize) ?*Window {
        var left = n;
        var i = self.stack.items.len;
        while (i > 0) {
            i -= 1;
            const w = self.stack.items[i];
            if (w.minimized) continue;
            if (left == 0) return w;
            left -= 1;
        }
        return null;
    }

    fn lastTile(self: *const Space) ?*Window {
        var i = self.stack.items.len;
        while (i > 0) {
            i -= 1;
            if (self.tiles.find(self.stack.items[i]) != null) return self.stack.items[i];
        }
        return null;
    }

    fn forget(self: *Space, w: *Window) void {
        self.tiles.remove(w);
        for (self.stack.items, 0..) |x, i| if (x == w) {
            _ = self.stack.orderedRemove(i);
            break;
        };
    }

    fn add(self: *Space, w: *Window) !void {
        w.space = self;
        try self.stack.append(gpa, w);
        try self.settle(w);
    }

    fn wants(self: *const Space, w: *const Window) bool {
        return self.tiling and !w.floating and !w.minimized;
    }

    fn follow(self: *Space, plan_of: *const tree.Tree(*Window)) !void {
        var t = try plan_of.copy();
        errdefer t.deinit();
        var all: std.ArrayList(*Window) = .empty;
        defer all.deinit(gpa);
        if (t.root) |root| try t.gather(root, &all);
        for (all.items) |w| if (w.space != self or !self.wants(w)) t.remove(w);
        t.whole = self.tiles.whole;
        self.tiles.deinit();
        self.tiles = t;
        for (self.stack.items) |w| try self.settle(w);
    }

    fn settle(self: *Space, w: *Window) !void {
        const tiled = self.wants(w);
        const now = self.tiles.find(w) != null;
        if (tiled == now) return;
        if (tiled) try self.tiles.insert(w, self.lastTile()) else self.tiles.remove(w);
    }

    fn raise(self: *Space, w: *Window) void {
        for (self.stack.items, 0..) |x, i| if (x == w) {
            _ = self.stack.orderedRemove(i);
            self.stack.appendAssumeCapacity(w);
            return;
        };
    }
};

const Output = struct {
    scale: i32 = 1,
    obj: *river.OutputV1,
    layer: ?*river.LayerShellOutputV1 = null,
    rect: Rect = .{},
    usable: ?Rect = null,
    placed: ?Rect = null,
    spaces: [space_count]Space,
    active: usize = 0,
    removed: bool = false,
    wl_obj: ?*wl.Output = null,
    frame_ns: i128 = std.time.ns_per_s / 60,
    shown: Rect = .{},
    name: Name = .{},
    named: bool = false,
    unreadable: bool = false,
    told_format: bool = false,

    fn space(self: *Output) *Space {
        return &self.spaces[self.active];
    }

    fn area(self: *const Output) Rect {
        return self.usable orelse self.rect;
    }

    fn indexOf(self: *Output, s: *const Space) usize {
        for (&self.spaces, 0..) |*x, i| if (x == s) return i;
        return 0;
    }

    fn owns(self: *Output, s: *const Space) bool {
        for (&self.spaces) |*x| if (x == s) return true;
        return false;
    }
};

const Name = struct {
    buf: [32]u8 = undefined,
    len: usize = 0,

    fn set(self: *Name, text: []const u8) void {
        self.len = @min(text.len, self.buf.len);
        @memcpy(self.buf[0..self.len], text[0..self.len]);
    }

    fn eql(self: *const Name, other: *const Name) bool {
        return self.len > 0 and std.mem.eql(u8, self.buf[0..self.len], other.buf[0..other.len]);
    }
};

const Home = struct { output: Name, space: usize };

const Window = struct {
    obj: *river.WindowV1,
    node: *river.NodeV1,
    space: *Space = undefined,
    frame: ?frames.Frame = null,
    bar: ?bars.Bar = null,
    hint: river.WindowV1.DecorationHint = .no_preference,
    told_own: ?bool = null,
    fresh: bool = true,
    ready: enum { waiting, sized, yes } = .waiting,
    wait_until: i128 = 0,
    born: i128 = 0,
    closed: bool = false,
    want_close: bool = false,
    floating: bool = false,
    maximized: bool = false,
    fullscreen: bool = false,
    minimized: bool = false,
    id: u32 = 0,
    ident: std.ArrayList(u8) = .empty,
    app_id: std.ArrayList(u8) = .empty,
    title: std.ArrayList(u8) = .empty,
    pid: i32 = 0,
    game: ?bool = null,
    skins: [2]?tokens.Rgba = @splat(null),
    skins_known: [2]bool = @splat(false),
    probe: ?*skin.Probe = null,
    watch: skin.Watch = .{},
    top: [3]i32 = @splat(0),
    parent: ?*river.WindowV1 = null,
    home: ?Home = null,
    fixed: bool = false,
    min: [2]i32 = .{ 0, 0 },
    mine: bool = false,
    w: i32 = 0,
    h: i32 = 0,
    float: Rect = .{},
    float_known: bool = false,
    resized: bool = false,
    proposed: ?[2]i32 = null,
    entering: bool = true,
    rising: bool = false,
    told_tiled: ?bool = null,
    told_max: bool = false,
    told_full: bool = false,
    full_on: ?*Output = null,
    rect: Rect = .{},
    visible: bool = false,
    at: ?Rect = null,
    at_on: ?*Output = null,
    goal: Rect = .{},
    from: Rect = .{},
    since: i128 = 0,

    fn isTiled(self: *const Window) bool {
        return self.space.tiles.find(@constCast(self)) != null;
    }

    fn drawsOwn(self: *const Window) bool {
        return self.hint == .only_supports_csd or self.hint == .prefers_csd;
    }

    fn takesBar(self: *const Window) bool {
        return title_bar and kit != null and bars_ready and !self.drawsOwn();
    }

    fn barHeight(self: *const Window) i32 {
        if (!self.takesBar() or self.fullscreen or self.fresh) return 0;
        if (!self.maximized) if (self.space.tiles.find(@constCast(self))) |n| if (n.kind.leaf.tabs) return 0;
        return bars.height;
    }

    fn inside(self: *const Window, r: Rect, edge: i32) Rect {
        var out = r.inset(edge);
        const h = self.barHeight();
        out.y += h;
        out.h = @max(1, out.h - h);
        return out;
    }
};

const Op = struct {
    kind: enum { move, resize },
    win: *Window,
    start: Rect,
    from: [2]i32,
    side: [2]Dir,
    ratio: [2]?f32 = .{ null, null },
    dx: i32 = 0,
    dy: i32 = 0,
    begun: bool = false,
    checked: bool = false,
    released: bool = false,
    gap: bool = false,
    bar: bool = false,
    carry: bool = false,
    moved: bool = false,
    born: i128 = 0,

    fn still(self: *const Op) bool {
        return self.kind == .move and !self.carry and !self.moved;
    }
};

const Grip = struct { strip: frames.Strip, win: *Window, side: Dir };

const Seat = struct {
    obj: *river.SeatV1,
    layer: ?*river.LayerShellSeatV1 = null,
    xkb: ?*river.XkbBindingsSeatV1 = null,
    watching: bool = false,
    keys: std.ArrayList(*Key) = .empty,
    buttons: [2]*DragButton = undefined,
    removed: bool = false,
    hover: ?*Window = null,
    pointer: [2]i32 = .{ 0, 0 },
    focused: ?*Window = null,
    refocus: bool = true,
    layer_focus: bool = false,
    op: ?Op = null,
    triggers: std.ArrayList(*Trigger) = .empty,
    hold: ?Hold = null,
    gen: u32 = 0,
    both: bool = false,
    drags: bool = false,
    armed: bool = false,
    picks: std.ArrayList(*Pick) = .empty,
    quiet: i128 = 0,
    paste: i128 = 0,
    replayed: i128 = 0,
    wl_seat: ?*wl.Seat = null,
    typist: ?*zwp.VirtualKeyboardV1 = null,
    abandon: bool = false,
    tick: i128 = 0,
    mark: ?*river.PointerBindingV1 = null,
    mouse: ?*wl.Pointer = null,
    shape: ?*wp.CursorShapeDeviceV1 = null,
    serial: u32 = 0,
    over: ?*Grip = null,
    on_bar: ?*Window = null,
    bar_x: i32 = 0,
    bar_y: i32 = 0,
    bar_down: ?bars.Button = null,
    bar_from: u32 = 0,
    bar_tap: struct { id: u32 = 0, at: i128 = 0, x: i32 = 0, y: i32 = 0 } = .{},
    carry: ?*Window = null,
    tapped: struct { id: u32 = 0, side: Dir = .left, at: i128 = 0 } = .{},
    sync: ?*wl.Callback = null,
};

const Trigger = struct {
    obj: union(enum) { button: *river.PointerBindingV1, key: *river.XkbBindingV1 },
    seat: *Seat,
    kind: enum { plain, drag, menu, main },
    code: u32 = 0,
    mods: Mods = .{},
    on: bool = false,
};

const RingView = struct { seq: u32, center: [2]i32, at: ?usize = null, grab: bool, open: bool = true, items: [8]ring.Item };

const Pick = struct {
    obj: *river.XkbBindingV1,
    seat: *Seat,
    what: union(enum) { arrow: usize, number: usize, run, cancel },
    on: bool = false,
};

const Hold = struct {
    phase: enum { look, ask, probe, pass, passing, passed, waiting, open, stay, leaving, clicking, acting, sent, done } = .waiting,
    trigger: *Trigger,
    win: ?*Window,
    since: i128,
    origin: ?[2]i32 = null,
    base: [2]i32 = .{ 0, 0 },
    center: [2]i32 = .{ 0, 0 },
    at: ?usize = null,
    chose: bool = false,
    forced: bool = false,
    seen: [2]i32 = .{ 0, 0 },
    layered: bool = false,
    released: bool = false,
    op: bool = false,
    clear: bool = false,
    held: bool = true,
    marked: bool = false,
    echo: bool = false,
    again: bool = false,
    lost: bool = false,
    last: [2]i32 = .{ 0, 0 },
    stirred: i128 = 0,
};

const Mode = enum { normal, resize, switching, carrying };

const max_switch = 32;
const Switch = struct { ids: [max_switch]u32 = undefined, n: usize = 0, at: usize = 0 };

const Action = union(enum) {
    focus: Dir,
    move: Dir,
    space: usize,
    send: usize,
    step: i8,
    send_step: i8,
    output: Dir,
    send_output: Dir,
    nudge: Dir,
    mode: Mode,
    close,
    toggle_tabs,
    turn,
    toggle_tiling,
    toggle_float,
    maximize,
    fullscreen,
    cycle: i8,
    cancel,
    put_back,
    exit,
    ask: Ask,
    tap,
    spawn: []const u8,
    key: []const u8,
};

const Key = struct { obj: *river.XkbBindingV1, mode: Mode, action: Action, on: bool = false };
const DragButton = struct { obj: *river.PointerBindingV1, seat: *Seat, resize: bool, on: bool = false };

const super: Mods = .{ .mod4 = true };
const super_shift: Mods = .{ .mod4 = true, .shift = true };
const super_ctrl: Mods = .{ .mod4 = true, .ctrl = true };
const super_ctrl_shift: Mods = .{ .mod4 = true, .ctrl = true, .shift = true };
const super_alt: Mods = .{ .mod4 = true, .mod1 = true };
const super_alt_shift: Mods = .{ .mod4 = true, .mod1 = true, .shift = true };
const alt: Mods = .{ .mod1 = true };
const alt_shift: Mods = .{ .mod1 = true, .shift = true };

const Ask = link.Ask.Kind;

const Bind = struct { u32, Mods, Action };
const binds = [_]Bind{
    .{ 'q', super, .close },
    .{ 0xffc1, alt, .close },
    .{ 'o', super, .turn },
    .{ 's', super, .toggle_tabs },
    .{ 'y', super, .toggle_tiling },
    .{ 'g', super, .toggle_float },
    .{ 'm', super, .maximize },
    .{ 0xffc8, super, .fullscreen },
    .{ 0xff09, alt, .{ .cycle = 1 } },
    .{ 0xff09, super, .{ .cycle = 1 } },
    .{ 0xff09, alt_shift, .{ .cycle = -1 } },
    .{ 0xff09, super_shift, .{ .cycle = -1 } },
    .{ 0xfe20, alt_shift, .{ .cycle = -1 } },
    .{ 0xfe20, super_shift, .{ .cycle = -1 } },
    .{ 'r', super, .{ .mode = .resize } },
    .{ 0xff1b, super_shift, .{ .ask = .power } },
    .{ 0x1008ff2a, .{}, .{ .ask = .power } },
    .{ 0xffff, .{ .ctrl = true, .mod1 = true }, .exit },
    .{ 0xffeb, .{}, .tap },
    .{ 0xffec, .{}, .tap },
    .{ '/', super, .{ .ask = .launcher } },
    .{ 'v', super, .{ .ask = .clipboard } },
    .{ 't', super, .{ .spawn = "tamamo-term" } },
    .{ 'f', super, .{ .spawn = "tamamo-files" } },
    .{ 0xff1b, super, .{ .key = "lock" } },
    .{ 0xff61, .{}, .{ .key = "screenshot-choose" } },
    .{ 0xff61, .{ .shift = true }, .{ .key = "screenshot" } },
    .{ 0xff61, alt, .{ .key = "screenshot-window" } },
    .{ 's', super_shift, .{ .key = "screenshot-area" } },
    .{ 0x1008ff13, .{}, .{ .key = "volume-up" } },
    .{ 0x1008ff11, .{}, .{ .key = "volume-down" } },
    .{ 0x1008ff12, .{}, .{ .key = "volume-mute" } },
    .{ 0x1008ffb2, .{}, .{ .key = "mic-mute" } },
    .{ 0x1008ff02, .{}, .{ .key = "light-up" } },
    .{ 0x1008ff03, .{}, .{ .key = "light-down" } },
    .{ 0x1008ff14, .{}, .{ .key = "play" } },
    .{ 0x1008ff31, .{}, .{ .key = "play" } },
    .{ 0x1008ff17, .{}, .{ .key = "next" } },
    .{ 0x1008ff16, .{}, .{ .key = "previous" } },
};

const arrows = [_]struct { [2]u32, Dir }{
    .{ .{ 0xff51, 'h' }, .left },
    .{ .{ 0xff54, 'j' }, .down },
    .{ .{ 0xff52, 'k' }, .up },
    .{ .{ 0xff53, 'l' }, .right },
};

var gpa: std.mem.Allocator = undefined;
var io: std.Io = undefined;
var focus_color: tokens.Rgba = .{ .r = 0, .g = 0, .b = 0 };
var border_color: tokens.Rgba = .{ .r = 0, .g = 0, .b = 0 };

var manager: ?*river.WindowManagerV1 = null;
var bindings: ?*river.XkbBindingsV1 = null;
var layers: ?*river.LayerShellV1 = null;

var windows: std.ArrayList(*Window) = .empty;
var outputs: std.ArrayList(*Output) = .empty;
var seats: std.ArrayList(*Seat) = .empty;
var limbo: Space = undefined;
var current: ?*Output = null;
var mode: Mode = .normal;
var ahead: ?Ahead = null;
var board: ?frames.Board = null;
var grips: std.ArrayList(*Grip) = .empty;
var drop_center: desktop.Windows.DropCenter = .tabs;
var drag_gaps = true;
var when_small: desktop.Windows.WhenSmall = .auto;
var glide_ms: u16 = 0;
var farewell: ?*tamamo.FarewellV1 = null;
var away: [2]i32 = .{ rise, 0 };
var glide_at: i128 = 0;
var screens_eye: ?*zwlr.ScreencopyManagerV1 = null;
var shapes: ?*wp.CursorShapeManagerV1 = null;
var running = true;
var locked = false;
var next_id: u32 = 0;
var ask_seq: u32 = 0;
var asked_for: Ask = .launcher;
var menu_seq: u32 = 0;
var menu_for: struct { u32, i32, i32 } = .{ 0, 0, 0 };
var tap = false;
var switching: Switch = .{};
var registry_obj: ?*wl.Registry = null;
var display_obj: *wl.Display = undefined;
var pointers: ?*zwlr.VirtualPointerManagerV1 = null;
var fake: ?*zwlr.VirtualPointerV1 = null;
var inputs_name: ?u32 = null;
var globals: struct { compositor: ?*wl.Compositor = null, subs: ?*wl.Subcompositor = null, shm: ?*wl.Shm = null, views: ?*wp.Viewporter = null, pixels: ?*wp.SinglePixelBufferManagerV1 = null } = .{};
var config_name: ?u32 = null;
var typists: ?*zwp.VirtualKeyboardManagerV1 = null;
var ring_set: ring.Settings = .{};
var ring_arena: std.heap.ArenaAllocator = undefined;
var ring_gen: u32 = 0;
var ring_moves = true;
var ring_view: ?RingView = null;
var ring_seq: u32 = 0;
var ring_rest: i128 = 0;
var restore_at: i128 = 0;
var screens_rest: i128 = 0;
var scatter_at: i128 = 0;
var memos: std.ArrayList(*Memo) = .empty;
var last_current: Name = .{};
var server: Server = undefined;
var snapshot: std.ArrayList(u8) = .empty;

pub fn main(init: std.process.Init) !u8 {
    gpa = init.gpa;
    io = init.io;
    limbo = .init();
    ring_arena = .init(gpa);
    ring_set = ring.load(ring_arena.allocator(), io);
    ring_moves = ring.moves(ring_arena.allocator(), io, ring_set);

    const display = wl.Display.connect(null) catch return no_display;
    display_obj = display;
    const registry = try display.getRegistry();
    registry_obj = registry;
    registry.setListener(?*anyopaque, onGlobal, null);
    if (display.roundtrip() != .SUCCESS) return error.Roundtrip;
    if (inputs_name) |a| if (config_name) |b| {
        devices.start(gpa, io, try registry.bind(a, river.InputManagerV1, 1), try registry.bind(b, river.LibinputConfigV1, 1));
    };
    const m = manager orelse {
        std.log.err("river_window_manager_v1 がありません", .{});
        return 1;
    };
    if (bindings == null) {
        std.log.err("river_xkb_bindings_v1 がありません", .{});
        return 1;
    }
    loadLook();
    const g = globals;
    if (g.compositor != null and g.subs != null and g.shm != null and g.views != null and g.pixels != null)
        kit = .{ .gpa = gpa, .compositor = g.compositor.?, .subs = g.subs.?, .shm = g.shm.?, .views = g.views.?, .pixels = g.pixels.? };
    server = .init(gpa, std.c.getenv("XDG_RUNTIME_DIR"), std.c.getenv("WAYLAND_DISPLAY"));
    defer server.deinit();
    locked = server.marked() and lockerRuns();
    if (!locked) server.mark(false);
    m.setListener(?*anyopaque, onManager, null);
    while (running) {
        while (!display.prepareRead()) if (display.dispatchPending() != .SUCCESS) return 1;
        const stuck = display.flush() == .AGAIN;
        const ready = server.wait(display.getFd(), waitMs(), stuck);
        if (ready) {
            if (display.readEvents() != .SUCCESS) return 1;
        } else display.cancelRead();
        if (display.dispatchPending() != .SUCCESS) return 1;
        server.read(onCommand);
        if (onTime()) m.manageDirty();
    }
    return 0;
}

fn leave() void {
    if (manager.?.getVersion() >= 4) manager.?.exitSession();
}

fn onCommand(line: []const u8) void {
    switch (link.Order.read(line) catch |err| return std.log.err("命令を読めません: {s}: {}", .{ line, err })) {
        .logout => return leave(),
        .@"reload-ring" => loadRing(),
        .@"pause-ring" => |on| ring_rest = if (on) nowNs() + 20 * std.time.ns_per_s else 0,
        .@"reload-windows" => loadLook(),
        .@"pause-screens" => |on| {
            screens_rest = if (on) nowNs() + 30 * std.time.ns_per_s else 0;
            if (on) restore_at = 0;
            return;
        },
        .arrange => |a| rearrange(outputAt(a.x, a.y) orelse return, a.shape) catch |err| std.log.err("arrange: {}", .{err}),
        .screen => |a| {
            current = outputAt(a.x, a.y) orelse return;
            for (seats.items) |s| s.refocus = true;
        },
        .paste => for (seats.items) |s| {
            s.paste = nowNs() + std.time.ns_per_s;
        },
        .activate => |id| {
            const w = shownWindow(id) orelse return;
            setMinimized(w, false);
            focus(w);
            for (seats.items) |s| s.refocus = true;
        },
        .drag => |id| {
            const w = shownWindow(id) orelse return;
            if (!w.isTiled() or seats.items.len == 0) return;
            const s = seats.items[0];
            startOp(s, w, .move);
            if (s.op == null) return;
            focus(w);
            s.refocus = true;
        },
        .minimize => |id| setMinimized(shownWindow(id) orelse return, true),
        .close => |id| (shownWindow(id) orelse return).want_close = true,
    }
    manager.?.manageDirty();
}

fn shownWindow(id: u32) ?*Window {
    return for (windows.items) |w| {
        if (w.id == id and !w.fresh) break w;
    } else null;
}

fn rearrange(o: *Output, shape: tree.Shape) !void {
    const s = o.space();
    s.tiling = true;
    for (s.stack.items) |w| {
        w.maximized = false;
        w.fullscreen = false;
        try s.settle(w);
    }
    s.touched = true;
    try s.tiles.arrange(shape, s.lastTile());
    if (s.tiles.root) |root| mineAll(root);
}

fn setMinimized(w: *Window, on: bool) void {
    if (w.minimized == on) return;
    if (on and w.visible) if (farewell) |f| f.leave(w.obj);
    w.minimized = on;
    if (!w.fresh) w.space.settle(w) catch |err| std.log.err("minimize: {}", .{err});
}

fn setText(list: *std.ArrayList(u8), value: ?[*:0]const u8) void {
    list.clearRetainingCapacity();
    const text = std.mem.span(value orelse return);
    list.appendSlice(gpa, text) catch return;
    for (list.items) |*c| if (c.* < 0x20) {
        c.* = ' ';
    };
}

fn publishTabs(out: *std.Io.Writer, n: *const tree.Tree(*Window).Node) !void {
    switch (n.kind) {
        .split => |s| for (s.kids.items) |k| try publishTabs(out, k),
        .leaf => |g| if (g.tabs) {
            var t: link.Tabs = .{ .x = n.rect.x, .y = n.rect.y, .w = @intCast(@max(1, n.rect.w)), .active = g.active().id };
            for (g.items.items) |w| t.ids.add(w.id);
            try (link.State{ .tabs = t }).write(out);
        },
    }
}

fn publish() !void {
    snapshot.clearRetainingCapacity();
    var all: std.Io.Writer.Allocating = .fromArrayList(gpa, &snapshot);
    defer snapshot = all.toArrayList();
    const out = &all.writer;
    if (current) |o| try (link.State{ .ask = .{ .seq = ask_seq, .kind = asked_for, .x = o.rect.x + @divTrunc(o.rect.w, 2), .y = o.rect.y + @divTrunc(o.rect.h, 2) } }).write(out);
    try (link.State{ .menu = .{ .seq = menu_seq, .id = menu_for[0], .x = menu_for[1], .y = menu_for[2] } }).write(out);
    if (ring_view) |v| {
        const ms: [3]u16 = if (ring_moves) .{ ring_set.appear_ms, ring_set.fade_ms, ring_set.linger_ms } else .{ 0, 0, 0 };
        try (link.State{ .ring = .{ .seq = v.seq, .x = v.center[0], .y = v.center[1], .at = v.at, .grab = v.grab, .open = v.open, .appear = ms[0], .fade = ms[1], .linger = ms[2], .items = v.items } }).write(out);
    }
    try (link.State{ .corner = @intCast(radius) }).write(out);
    for (outputs.items) |o| if (o.space().tiles.root) |root| try publishTabs(out, root);
    if (switching.n > 0) {
        var s: link.Switcher = .{ .at = switching.at };
        for (switching.ids[0..switching.n]) |id| s.ids.add(id);
        try (link.State{ .switcher = s }).write(out);
    }
    var stack: link.Ids = .{};
    for (outputs.items) |o| for ([_]bool{ false, true }) |low| for (0..o.space().stack.items.len) |i| {
        const w = o.space().stack.items[o.space().stack.items.len - 1 - i];
        if (w.visible and !w.minimized and (w.isTiled() and !w.maximized and !w.fullscreen) == low) stack.add(w.id);
    };
    if (stack.n > 0) try (link.State{ .stack = stack }).write(out);
    var games: link.Ids = .{};
    for (outputs.items) |o| for (o.space().stack.items) |w| if (w.fullscreen and w.visible and !w.minimized and isGame(w)) games.add(w.id);
    if (games.n > 0) try (link.State{ .games = games }).write(out);
    const f = focused();
    for (windows.items) |w| {
        if (w.fresh) continue;
        const here = if (outputOf(w.space)) |o| o.space() == w.space else false;
        try (link.State{ .window = .{
            .id = w.id,
            .focused = w == f,
            .here = here,
            .minimized = w.minimized,
            .x = w.rect.x,
            .y = w.rect.y,
            .w = @intCast(@max(0, w.rect.w)),
            .h = @intCast(@max(0, w.rect.h)),
            .ident = w.ident.items,
            .app_id = w.app_id.items,
            .title = w.title.items,
        } }).write(out);
    }
    try out.writeByte('\n');
    server.publish(all.written());
}

fn onGlobal(registry: *wl.Registry, event: wl.Registry.Event, _: ?*anyopaque) void {
    switch (event) {
        .global => |g| {
            const name = std.mem.span(g.interface);
            if (std.mem.eql(u8, name, "river_window_manager_v1")) {
                manager = registry.bind(g.name, river.WindowManagerV1, @min(g.version, 4)) catch return;
            } else if (std.mem.eql(u8, name, "river_xkb_bindings_v1")) {
                bindings = registry.bind(g.name, river.XkbBindingsV1, @min(g.version, 3)) catch return;
            } else if (std.mem.eql(u8, name, "zwlr_virtual_pointer_manager_v1")) {
                pointers = registry.bind(g.name, zwlr.VirtualPointerManagerV1, 1) catch return;
            } else if (std.mem.eql(u8, name, "zwlr_screencopy_manager_v1")) {
                screens_eye = registry.bind(g.name, zwlr.ScreencopyManagerV1, @min(g.version, 2)) catch return;
            } else if (std.mem.eql(u8, name, "zwp_virtual_keyboard_manager_v1")) {
                typists = registry.bind(g.name, zwp.VirtualKeyboardManagerV1, 1) catch return;
            } else if (std.mem.eql(u8, name, "wl_compositor")) {
                globals.compositor = registry.bind(g.name, wl.Compositor, 4) catch return;
            } else if (std.mem.eql(u8, name, "wl_subcompositor")) {
                globals.subs = registry.bind(g.name, wl.Subcompositor, 1) catch return;
            } else if (std.mem.eql(u8, name, "wl_shm")) {
                globals.shm = registry.bind(g.name, wl.Shm, 1) catch return;
            } else if (std.mem.eql(u8, name, "wp_viewporter")) {
                globals.views = registry.bind(g.name, wp.Viewporter, 1) catch return;
            } else if (std.mem.eql(u8, name, "wp_cursor_shape_manager_v1")) {
                shapes = registry.bind(g.name, wp.CursorShapeManagerV1, 1) catch return;
            } else if (std.mem.eql(u8, name, "wp_single_pixel_buffer_manager_v1")) {
                globals.pixels = registry.bind(g.name, wp.SinglePixelBufferManagerV1, 1) catch return;
            } else if (std.mem.eql(u8, name, "river_input_manager_v1")) {
                inputs_name = g.name;
            } else if (std.mem.eql(u8, name, "river_libinput_config_v1")) {
                config_name = g.name;
            } else if (std.mem.eql(u8, name, "tamamo_farewell_v1")) {
                farewell = registry.bind(g.name, tamamo.FarewellV1, 1) catch return;
            } else if (std.mem.eql(u8, name, "river_layer_shell_v1")) {
                layers = registry.bind(g.name, river.LayerShellV1, 1) catch return;
            }
        },
        .global_remove => {},
    }
}

fn onManager(m: *river.WindowManagerV1, event: river.WindowManagerV1.Event, _: ?*anyopaque) void {
    switch (event) {
        .unavailable => {
            std.log.err("ほかのウィンドウ管理が動いています", .{});
            running = false;
        },
        .finished => running = false,
        .manage_start => {
            server.start();
            manage() catch |err| std.log.err("manage: {}", .{err});
            m.manageFinish();
        },
        .render_start => {
            render();
            m.renderFinish();
            afterRender();
            const busy = for (seats.items) |s| {
                if (s.op != null) break true;
            } else false;
            if (!busy or std.mem.find(u8, server.last.items, "\ntabs\t") != null) publish() catch |err| std.log.err("publish: {}", .{err});
        },
        .session_locked => {
            locked = true;
            mode = .normal;
            switching.n = 0;
            for (seats.items) |s| s.abandon = true;
            server.mark(true);
        },
        .session_unlocked => {
            locked = false;
            server.mark(false);
            for (seats.items) |s| s.refocus = true;
        },
        .window => |e| addWindow(e.id) catch |err| std.log.err("window: {}", .{err}),
        .output => |e| addOutput(e.id) catch |err| std.log.err("output: {}", .{err}),
        .seat => |e| addSeat(e.id) catch |err| std.log.err("seat: {}", .{err}),
    }
}

fn addWindow(obj: *river.WindowV1) !void {
    const w = try gpa.create(Window);
    next_id += 1;
    w.* = .{ .obj = obj, .node = try obj.getNode(), .id = next_id, .born = nowNs() };
    w.wait_until = w.born + wait_new_ns;
    try windows.append(gpa, w);
    obj.setListener(*Window, onWindow, w);
}

fn isGame(w: *Window) bool {
    if (w.game == null) w.game = game.check(gpa, io, w.app_id.items, w.pid);
    return w.game.?;
}

fn mayMaximize(w: *const Window) bool {
    if (w.fresh) return if (current) |o| !o.space().tiling else true;
    return nowNs() - w.born > std.time.ns_per_s or !w.isTiled();
}

fn onWindow(_: *river.WindowV1, event: river.WindowV1.Event, w: *Window) void {
    switch (event) {
        .closed => w.closed = true,
        .dimensions_hint => |d| {
            const fixed = d.max_width > 0 and d.max_width == d.min_width and d.max_height > 0 and d.max_height == d.min_height;
            const late = fixed and !w.fixed and !w.fresh and w.isTiled() and nowNs() - w.born < std.time.ns_per_s;
            w.fixed = fixed;
            if (late) lift(w);
            w.min = .{ d.min_width, d.min_height };
        },
        .dimensions => |d| {
            w.w = d.width;
            w.h = d.height;
            if (w.ready == .waiting) {
                w.ready = .sized;
                manager.?.manageDirty();
            }
            const p = w.proposed orelse [2]i32{ 0, 0 };
            w.resized = p[0] != d.width or p[1] != d.height;
        },
        .parent => |p| adopt(w, p.parent),
        .decoration_hint => |h| w.hint = h.hint,
        .pointer_move_requested => |e| if (seatOf(e.seat)) |s| pressHead(s, w, s.pointer),
        .show_window_menu_requested => |e| askMenu(w, w.top[0] + e.x, w.top[1] + e.y),
        .pointer_resize_requested => |e| if (seatOf(e.seat)) |s| startOp(s, w, .resize),
        .maximize_requested => w.maximized = w.maximized or mayMaximize(w),
        .unmaximize_requested => w.maximized = false,
        .fullscreen_requested => w.fullscreen = true,
        .exit_fullscreen_requested => w.fullscreen = false,
        .minimize_requested => setMinimized(w, true),
        .identifier => |e| setText(&w.ident, e.identifier),
        .app_id => |e| {
            setText(&w.app_id, e.app_id);
            w.game = null;
        },
        .unreliable_pid => |e| w.pid = e.unreliable_pid,
        .title => |e| {
            setText(&w.title, e.title);
            w.watch.retitle(nowNs());
        },
        else => {},
    }
}

fn adopt(w: *Window, parent: ?*river.WindowV1) void {
    const late = !w.fresh and w.parent == null and parent != null and w.isTiled();
    w.parent = parent;
    if (late) lift(w);
}

fn lift(w: *Window) void {
    w.floating = true;
    if (!w.fullscreen) {
        w.maximized = false;
        w.w = 0;
        w.h = 0;
        for (w.space.stack.items) |x| if (x.fullscreen) {
            x.fullscreen = false;
            x.maximized = true;
        };
    }
    w.space.settle(w) catch |err| std.log.err("settle: {}", .{err});
}

fn addOutput(obj: *river.OutputV1) !void {
    const o = try gpa.create(Output);
    o.* = .{ .obj = obj, .spaces = undefined };
    for (&o.spaces) |*s| s.* = .init();
    try outputs.append(gpa, o);
    obj.setListener(*Output, onOutput, o);
    if (layers) |l| {
        o.layer = try l.getOutput(obj);
        o.layer.?.setListener(*Output, onLayerOutput, o);
    }
    if (current == null) current = o;
}

fn onOutput(_: *river.OutputV1, event: river.OutputV1.Event, o: *Output) void {
    switch (event) {
        .removed => {
            o.removed = true;
            const now = nowNs();
            if (now >= screens_rest) restore_at = now + 400 * std.time.ns_per_ms;
        },
        .wl_output => |e| {
            const r = registry_obj orelse return;
            const out = r.bind(e.name, wl.Output, 4) catch return;
            o.wl_obj = out;
            out.setListener(*Output, onWlOutput, o);
        },
        .position => |p| {
            o.rect.x = p.x;
            o.rect.y = p.y;
        },
        .dimensions => |d| {
            o.rect.w = d.width;
            o.rect.h = d.height;
        },
    }
}

fn onWlOutput(_: *wl.Output, event: wl.Output.Event, o: *Output) void {
    switch (event) {
        .scale => |e| o.scale = e.factor,
        .mode => |e| if (e.flags.current and e.refresh > 0) {
            o.unreadable = false;
            o.told_format = false;
            o.frame_ns = @divTrunc(std.time.ns_per_s * 1000, @as(i128, e.refresh));
        },
        .name => |e| {
            o.name.set(std.mem.span(e.name));
            o.named = true;
            const now = nowNs();
            if (now >= screens_rest) restore_at = now + 400 * std.time.ns_per_ms;
            manager.?.manageDirty();
        },
        else => {},
    }
}

fn onLayerOutput(_: *river.LayerShellOutputV1, event: river.LayerShellOutputV1.Event, o: *Output) void {
    switch (event) {
        .non_exclusive_area => |a| o.usable = .{ .x = a.x, .y = a.y, .w = a.width, .h = a.height },
    }
}

fn addSeat(obj: *river.SeatV1) !void {
    const s = try gpa.create(Seat);
    s.* = .{ .obj = obj };
    obj.setListener(*Seat, onSeat, s);
    if (layers) |l| {
        s.layer = try l.getSeat(obj);
        s.layer.?.setListener(*Seat, onLayerSeat, s);
    }
    if (bindings.?.getVersion() >= 3) {
        s.xkb = try bindings.?.getSeat(obj);
        s.xkb.?.setListener(*Seat, onXkbSeat, s);
    }
    for (binds) |b| {
        try bind(s, .normal, b[0], b[1], b[2]);
        if (b[2] == .cycle) try bind(s, .switching, b[0], b[1], b[2]);
    }
    for ([_]Mods{ alt, super }) |m| {
        try bind(s, .switching, 0xff1b, m, .cancel);
        for ([_]u32{ 0xff52, 0xff51 }) |sym| try bind(s, .switching, sym, m, .{ .cycle = -1 });
        for ([_]u32{ 0xff54, 0xff53 }) |sym| try bind(s, .switching, sym, m, .{ .cycle = 1 });
    }
    for (arrows) |a| for (a[0]) |sym| {
        const dir = a[1];
        const step: i8 = if (dir == .right or dir == .down) 1 else -1;
        try bind(s, .normal, sym, super, .{ .focus = dir });
        try bind(s, .normal, sym, super_shift, .{ .move = dir });
        try bind(s, .normal, sym, super_ctrl, .{ .step = step });
        try bind(s, .normal, sym, super_ctrl_shift, .{ .send_step = step });
        try bind(s, .normal, sym, super_alt, .{ .output = dir });
        try bind(s, .normal, sym, super_alt_shift, .{ .send_output = dir });
        try bind(s, .resize, sym, .{}, .{ .nudge = dir });
        try bind(s, .resize, sym, super, .{ .nudge = dir });
    };
    for (0..space_count) |i| {
        const sym: u32 = @intCast('1' + i);
        try bind(s, .normal, sym, super, .{ .space = i });
        try bind(s, .normal, sym, super_shift, .{ .send = i });
    }
    for ([_]u32{ 0xff1b, 0xff0d }) |sym| try bind(s, .resize, sym, .{}, .{ .mode = .normal });
    try bind(s, .resize, 'r', super, .{ .mode = .normal });
    try bind(s, .carrying, 0xff1b, .{}, .put_back);
    try addPicks(s);
    try addTriggers(s);
    for (&s.buttons, [_]u32{ btn_left, btn_right }, [_]bool{ false, true }) |*slot, code, resize| {
        const b = try gpa.create(DragButton);
        b.* = .{ .obj = try obj.getPointerBinding(code, super), .seat = s, .resize = resize };
        b.obj.setListener(*DragButton, onDragButton, b);
        slot.* = b;
    }
    if (std.c.getenv("XCURSOR_THEME")) |name| if (obj.getVersion() >= 2) {
        const size = std.fmt.parseInt(u32, std.mem.span(std.c.getenv("XCURSOR_SIZE") orelse "24"), 10) catch 24;
        obj.setXcursorTheme(name, @max(1, size));
    };
    try seats.append(gpa, s);
}

fn bind(s: *Seat, in: Mode, sym: u32, mods: Mods, action: Action) !void {
    const k = try gpa.create(Key);
    k.* = .{ .obj = try bindings.?.getXkbBinding(s.obj, sym, mods), .mode = in, .action = action };
    k.obj.setListener(*Key, onKey, k);
    try s.keys.append(gpa, k);
}

fn onKey(_: *river.XkbBindingV1, event: river.XkbBindingV1.Event, k: *Key) void {
    switch (event) {
        .pressed => {
            tap = k.action == .tap;
            act(k.action) catch |err| std.log.err("key: {}", .{err});
        },
        .stop_repeat => tap = false,
        .released => if (tap and k.action == .tap) {
            tap = false;
            ask(.launcher);
        },
    }
}

fn onTriggerButton(_: *river.PointerBindingV1, event: river.PointerBindingV1.Event, t: *Trigger) void {
    switch (event) {
        .pressed => pressTrigger(t),
        .released => releaseTrigger(t),
    }
}

fn onTriggerKey(_: *river.XkbBindingV1, event: river.XkbBindingV1.Event, t: *Trigger) void {
    switch (event) {
        .pressed => pressTrigger(t),
        .released => releaseTrigger(t),
        else => {},
    }
}

fn pressTrigger(t: *Trigger) void {
    const s = t.seat;
    tap = false;
    if (s.hold) |*h| {
        if (h.trigger == t and h.phase == .probe) {
            h.held = true;
            h.again = true;
            return;
        }
        if (h.phase == .waiting and t.kind == .main) h.forced = true;
        if (h.phase == .stay) {
            if (t.kind != .main) h.at = null;
            h.phase = .leaving;
        }
        return;
    }
    if (s.op) |op| {
        if (op.carry and t.kind == .menu) putBack(s);
        return;
    }
    s.hold = .{ .phase = if (t.kind == .menu or t.kind == .main) .look else .waiting, .trigger = t, .win = if (t.obj == .key) focused() else s.hover, .since = nowNs() };
}

fn releaseTrigger(t: *Trigger) void {
    if (t.seat.hold) |*h| if (h.trigger == t) {
        h.held = false;
        if (h.echo) h.echo = false else h.released = true;
    };
}

fn onMark(_: *river.PointerBindingV1, event: river.PointerBindingV1.Event, s: *Seat) void {
    if (event != .released) return;
    if (s.hold) |*h| if (h.phase == .probe or h.phase == .passing) {
        h.marked = true;
        h.echo = h.held;
    };
}

fn echo(h: *Hold) void {
    const f = fake orelse return;
    h.marked = false;
    h.echo = false;
    h.again = false;
    for ([_]u32{ btn_mark, codeOf(h.trigger) }, [_][2]wl.Pointer.ButtonState{ .{ .pressed, .released }, .{ .released, .pressed } }) |code, states| for (states) |state| {
        f.button(nowMs(), code, state);
        f.frame();
    };
}

fn letGo(h: *const Hold) void {
    const f = fake orelse return;
    f.button(nowMs(), codeOf(h.trigger), .released);
    f.frame();
}

fn decide(s: *Seat, h: *Hold) void {
    if (h.clear) {
        if (h.op) s.obj.opEnd();
        h.op = false;
        h.phase = .pass;
        return;
    }
    if (h.held and h.released) letGo(h);
    openRing(s, h);
}

fn nowNs() i128 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec;
}

fn nowMs() u32 {
    return @truncate(@as(u128, @intCast(@divTrunc(nowNs(), std.time.ns_per_ms))));
}

const chord_ns = 300 * std.time.ns_per_ms;
const wait_new_ns = 400 * std.time.ns_per_ms;

const echo_ns = std.time.ns_per_s;

const stay_ns = 60 * std.time.ns_per_s;

fn waitMs() i32 {
    var next: i128 = std.math.maxInt(i128);
    for (seats.items) |s| for ([_]i128{ s.quiet, s.tick }) |t| if (t != 0) {
        next = @min(next, t);
    };
    for ([_]i128{ restore_at, scatter_at, ring_rest, glide_at }) |t| if (t != 0) {
        next = @min(next, t);
    };
    for (windows.items) |w| for ([_]i128{ w.watch.at, w.wait_until }) |t| if (t != 0) {
        next = @min(next, t);
    };
    if (next == std.math.maxInt(i128)) return -1;
    return @intCast(@min(60_000, @divTrunc(@max(0, next - nowNs()) + std.time.ns_per_ms - 1, std.time.ns_per_ms)));
}

fn takeDue(at: *i128, now: i128) bool {
    if (at.* == 0 or now < at.*) return false;
    at.* = 0;
    return true;
}

fn onTime() bool {
    const now = nowNs();
    var again = false;
    for (seats.items) |s| {
        if (takeDue(&s.quiet, now)) again = true;
        if (takeDue(&s.tick, now)) again = true;
    }
    if (takeDue(&ring_rest, now)) again = true;
    if (takeDue(&glide_at, now)) again = true;
    if (scatter_at != 0 and now >= scatter_at) again = true;
    for (windows.items) |w| {
        if (lookAt(w, now)) again = true;
        if (takeDue(&w.wait_until, now)) again = true;
    }
    if (takeDue(&restore_at, now)) spawn("tamamo-settings --restore-screens");
    return again;
}

fn skinOf(w: *const Window) ?tokens.Rgba {
    const on = @intFromBool(w == focused());
    return w.skins[if (w.skins_known[on]) on else 1 - on];
}

fn plain(w: *const Window) bool {
    return (w.skins_known[0] or w.skins_known[1]) and skinOf(w) == null;
}

fn aimAll() void {
    const now = nowNs();
    const still = calm();
    for (windows.items) |w| aim(w, if (still) keyOf(w) else null, now);
}

fn aim(w: *Window, key: ?skin.Key, now: i128) void {
    const known = if (key) |k| w.skins_known[@intFromBool(k.on)] else false;
    if (w.watch.aim(key, known, now)) stopLooking(w);
}

fn stopLooking(w: *Window) void {
    const p = w.probe orelse return;
    p.stop();
    gpa.destroy(p);
    w.probe = null;
}

fn calm() bool {
    if (locked or ahead != null) return false;
    if (ring_view) |v| if (v.open) return false;
    for (seats.items) |s| if (s.layer_focus) return false;
    for (outputs.items) |o| for (o.space().stack.items) |w| if (w.fullscreen and w.visible and !w.minimized and isGame(w)) return false;
    return true;
}

fn behindFull(w: *const Window) bool {
    for (w.space.stack.items) |x| if (x != w and x.fullscreen and x.visible and !x.minimized) return true;
    return false;
}

fn lies(w: *const Window) bool {
    return w.isTiled() and !w.maximized and !w.fullscreen;
}

fn keyOf(w: *Window) ?skin.Key {
    const o = outputOf(w.space) orelse return null;
    if (w.bar == null or !w.visible or w.minimized or o.space() != w.space or o.unreadable or o.wl_obj == null or behindFull(w)) return null;
    if (screens_eye == null or w.since != 0 or held(w)) return null;
    const x0 = @max(w.top[0], o.rect.x);
    const x1 = @min(w.top[0] + w.top[2], o.rect.x + o.rect.w);
    const y = w.top[1] + 1;
    if (x1 - x0 < 40 or y < o.rect.y or y >= o.rect.y + o.rect.h) return null;
    const me = std.mem.findScalar(*Window, w.space.stack.items, w) orelse return null;
    for (w.space.stack.items, 0..) |other, i| {
        if (other == w or !other.visible or other.minimized) continue;
        if (!held(other) and !skin.above(lies(other), i, lies(w), me)) continue;
        const r = other.at orelse other.rect;
        if (r.x < x1 and r.x + r.w > x0 and r.y <= y and r.y + r.h > y) return null;
    }
    return .{ .on = w == focused(), .screen = @intFromPtr(o), .x = x0 - o.rect.x, .y = y - o.rect.y, .w = x1 - x0 };
}

fn lookAt(w: *Window, now: i128) bool {
    if (w.watch.key == null) return false;
    if (w.probe == null and (w.watch.at == 0 or now < w.watch.at)) return false;
    if (w.probe) |p| if (p.state == .waiting) return false;
    const key = if (calm()) keyOf(w) else null;
    if (!std.meta.eql(key, w.watch.key)) {
        aim(w, key, now);
        return false;
    }
    const o = outputOf(w.space) orelse return false;
    if (w.probe) |p| {
        const found = p.color();
        const state = p.state;
        if (state == .unreadable or !o.told_format) {
            o.told_format = true;
            std.debug.print("画面 {s} の色の形式: 0x{x}{s}\n", .{ o.name.buf[0..o.name.len], if (p.format) |f| @as(u32, @bitCast(@backingInt(f))) else 0, if (state == .unreadable) " (読めないので、この画面ではバーの色を合わせません)" else "" });
        }
        stopLooking(w);
        if (state == .unreadable) o.unreadable = true;
        if (state != .ready) {
            w.watch.failed(now);
            return false;
        }
        const on = @intFromBool(w.watch.key.?.on);
        const before = skinOf(w);
        const bare = plain(w);
        const same = w.skins_known[on] and skin.same(found, w.skins[on]);
        w.watch.got(same, now);
        if (!same) w.skins[on] = if (skin.same(found, before)) before else found;
        w.skins_known[on] = true;
        return bare != plain(w) or !std.meta.eql(before, skinOf(w));
    }
    if (!w.watch.due(now)) return false;
    beginLook(w, o) catch |err| {
        std.log.err("skin: {}", .{err});
        w.watch.failed(now);
    };
    return false;
}

fn beginLook(w: *Window, o: *const Output) !void {
    const k = w.watch.key.?;
    const p = try gpa.create(skin.Probe);
    errdefer gpa.destroy(p);
    try p.start(screens_eye orelse return error.NoEye, globals.shm orelse return error.NoShm, o.wl_obj orelse return error.NoOutput, k.x, k.y, k.w);
    w.probe = p;
}

fn finishOp(s: *Seat, h: *Hold) bool {
    if (h.trigger.kind == .menu or h.trigger.kind == .main) {
        if (!h.clear) return false;
        h.op = false;
        s.obj.opEnd();
        return true;
    }
    if (!h.released) return false;
    if (!h.op) return true;
    h.op = false;
    s.obj.opEnd();
    return true;
}

fn wantsTrigger(s: *Seat, t: *Trigger) bool {
    if (locked) return false;
    if (s.op) |op| if (op.carry) return t.kind == .menu;
    if (t.kind != .plain and fake == null) return false;
    if (t.kind == .drag and s.quiet != 0) return false;
    if (s.hold) |h| if (h.trigger == t) switch (h.phase) {
        .look, .ask, .probe => return true,
        else => {},
    };
    if (s.hold) |h| return switch (t.kind) {
        .menu => h.phase == .stay,
        .main => h.phase == .stay or (s.both and h.phase == .waiting and h.trigger.kind == .drag),
        .drag => h.phase == .waiting or h.phase == .open,
        .plain => h.phase == .waiting or h.phase == .open or h.phase == .stay,
    };
    if (t.kind == .main and !s.armed) return false;
    if (t.kind == .menu and (!s.both or s.drags)) return false;
    if (ring_rest > nowNs()) return false;
    const w = (if (t.obj == .key) focused() else s.hover) orelse return true;
    if (w.fullscreen) return false;
    for (ring_set.hidden_apps) |id| if (std.ascii.eqlIgnoreCase(id, w.app_id.items)) return false;
    return true;
}

fn openRing(s: *Seat, h: *Hold) void {
    h.phase = .open;
    h.center = h.origin.?;
    if (outputAt(h.center[0], h.center[1])) |o| {
        const r = o.rect;
        h.center[0] = std.math.clamp(h.center[0], r.x + @min(ring.reach, @divTrunc(r.w, 2)), r.x + r.w - @min(ring.reach, @divTrunc(r.w, 2)));
        h.center[1] = std.math.clamp(h.center[1], r.y + @min(ring.reach, @divTrunc(r.h, 2)), r.y + r.h - @min(ring.reach, @divTrunc(r.h, 2)));
    }
    if (!std.meta.eql(h.center, h.origin.?)) s.obj.pointerWarp(h.center[0], h.center[1]);
    h.seen = h.center;
    h.last = h.center;
    h.stirred = nowNs();
    ring_seq +%= 1;
    ring_view = .{ .seq = ring_seq, .center = h.center, .grab = h.trigger.kind == .main, .items = undefined };
    for (&ring_view.?.items, 0..) |*it, i| it.* = itemAt(h.*, i);
}

fn abandon(s: *Seat) void {
    s.abandon = false;
    if (s.hold) |*h| {
        if (h.op) s.obj.opEnd();
        if (h.phase == .probe or h.phase == .passing) letGo(h);
    }
    s.hold = null;
    endOp(s);
    s.paste = 0;
    s.quiet = 0;
    s.tick = 0;
    s.armed = false;
    if (ring_view) |*v| {
        v.at = null;
        v.open = false;
    }
}

fn plan(s: *Seat) void {
    s.tick = 0;
    const h = if (s.hold) |*x| x else return;
    const now = nowNs();
    switch (h.phase) {
        .waiting => {
            const end = h.since + @as(i128, ring_set.settle_ms) * std.time.ns_per_ms;
            if (now < end) s.tick = end;
        },
        .open, .stay => if (!h.op) {
            if (ring.far(s.pointer, h.last, 2)) {
                h.last = s.pointer;
                h.stirred = now;
            }
            s.tick = now + @as(i128, if (now - h.stirred < 400 * std.time.ns_per_ms) 8 else 60) * std.time.ns_per_ms;
        },
        .probe, .passing => {
            s.tick = @max(now, h.since + echo_ns);
            if (now >= h.since + echo_ns) s.abandon = true;
        },
        else => {},
    }
}

fn runHold(s: *Seat) void {
    if (s.abandon) abandon(s);
    if (s.hold) |*h| switch (h.phase) {
        .look => {
            h.origin = s.pointer;
            h.op = true;
            s.obj.opStartPointer();
        },
        .ask => if (h.released) decide(s, h),
        .probe => {
            if (h.released and h.clear and h.op) {
                h.op = false;
                s.obj.opEnd();
            }
            if (h.again) decide(s, h);
        },
        .passing => if (h.marked and !h.echo) {
            h.phase = .passed;
        },
        .waiting => {
            if (h.origin == null) {
                h.origin = s.pointer;
                h.base = s.pointer;
                if (h.trigger.obj == .button) {
                    h.op = true;
                    s.obj.opStartPointer();
                }
            }
            const slop: i32 = @min(ring_set.drag_distance, 500);
            if (h.lost) {
                if (finishOp(s, h)) h.phase = .leaving;
            } else if (h.trigger.kind == .plain) {
                openRing(s, h);
            } else if (h.released) {
                if (finishOp(s, h)) h.phase = if (h.clear) .clicking else .done;
            } else {
                const early = nowNs() - h.since < @as(i128, ring_set.settle_ms) * std.time.ns_per_ms;
                if (early and !ring.far(s.pointer, h.origin.?, slop * 3)) {
                    h.base = s.pointer;
                }
                if (h.forced or ring.far(s.pointer, h.base, slop)) openRing(s, h);
            }
        },
        .open => {
            h.at = ring.pick(s.pointer[0] - h.center[0], s.pointer[1] - h.center[1]);
            if (h.at != null) h.chose = true;
            if (s.layer_focus) h.layered = true;
            if (finishOp(s, h)) {
                h.phase = if (h.trigger.kind == .plain and !h.chose and !h.lost) .stay else .leaving;
            }
        },
        .stay => {
            if (ring.far(s.pointer, h.seen, 2)) {
                h.seen = s.pointer;
                h.at = ring.pick(s.pointer[0] - h.center[0], s.pointer[1] - h.center[1]);
            }
            if (nowNs() - h.stirred > stay_ns) h.lost = true;
            if (h.lost) h.phase = .leaving;
        },
        else => {},
    };
    if (s.hold) |h| if (ring_view) |*v| if (v.open) switch (h.phase) {
        .open, .stay => v.at = h.at,
        .leaving => {
            v.at = if (h.lost) null else h.at;
            v.open = false;
        },
        else => {},
    };
    if (s.hold) |*h| if (h.phase == .leaving and !(h.layered and s.layer_focus)) {
        s.obj.pointerWarp(h.origin.?[0], h.origin.?[1]);
        h.phase = if (h.at != null and !h.lost) .acting else .done;
        if (h.phase == .acting) if (h.win) |w| {
            focus(w);
            s.refocus = true;
        };
    };
    if (s.hold) |h| if (h.phase == .done) {
        s.hold = null;
    };
    if (s.hold == null and s.gen != ring_gen) resetTriggers(s) catch |err| std.log.err("ring: {}", .{err});
    for (s.buttons) |b| {
        const on = for (s.triggers.items) |t| {
            if (t.obj == .button and t.code == @as(u32, if (b.resize) btn_right else btn_left) and std.meta.eql(t.mods, super)) break false;
        } else !locked;
        if (on == b.on) continue;
        b.on = on;
        if (on) b.obj.enable() else b.obj.disable();
    }
    const staying = if (s.hold) |h| h.phase == .stay else false;
    for (s.picks.items) |k| if (k.on != staying) {
        k.on = staying;
        if (staying) k.obj.enable() else k.obj.disable();
    };
    for (s.triggers.items) |t| {
        const on = wantsTrigger(s, t);
        if (on == t.on) continue;
        t.on = on;
        switch (t.obj) {
            inline else => |o| if (on) o.enable() else o.disable(),
        }
    }
    plan(s);
}

fn afterRender() void {
    for (seats.items) |s| if (s.paste != 0 and (!s.layer_focus or nowNs() > s.paste)) {
        const fits = nowNs() <= s.paste;
        s.paste = 0;
        if (fits) doItem(s, .paste, s.focused) catch |err| std.log.err("paste: {}", .{err});
    };
    for (seats.items) |s| if (s.op) |*op| if (op.begun and !op.checked) {
        op.checked = true;
        if (fake) |f| for ([_]wl.Pointer.ButtonState{ .pressed, .released }) |state| {
            f.button(nowMs(), btn_mark, state);
            f.frame();
        };
    };
    for (seats.items) |s| if (s.hold) |*h| switch (h.phase) {
        .look => {
            h.phase = .ask;
            manager.?.manageDirty();
        },
        .ask => {
            h.phase = .probe;
            echo(h);
        },
        .pass => if (h.held) {
            h.phase = .passing;
            echo(h);
        } else {
            const f = fake orelse return;
            f.button(nowMs(), codeOf(h.trigger), .pressed);
            f.frame();
            letGo(h);
            s.armed = h.trigger.kind == .menu;
            waitDone(s, h);
        },
        .passed => {
            if (h.released) letGo(h);
            s.armed = h.trigger.kind == .menu;
            waitDone(s, h);
        },
        .clicking => {
            const f = fake orelse return;
            const t = nowMs();
            f.button(t, btn_right, .pressed);
            f.frame();
            f.button(t, btn_right, .released);
            f.frame();
            waitDone(s, h);
        },
        .acting => {
            doItem(s, itemAt(h.*, h.at.?), h.win) catch |err| std.log.err("ring: {}", .{err});
            waitDone(s, h);
        },
        else => {},
    };
}

fn codeOf(t: *const Trigger) u32 {
    return if (t.kind == .main) btn_left else btn_right;
}

fn waitDone(s: *Seat, h: *Hold) void {
    h.phase = .sent;
    s.replayed = nowNs();
    const cb = display_obj.sync() catch {
        h.phase = .done;
        return;
    };
    s.sync = cb;
    cb.setListener(*Seat, onDone, s);
}

fn onDone(cb: *wl.Callback, _: wl.Callback.Event, s: *Seat) void {
    cb.destroy();
    s.sync = null;
    if (s.hold) |*h| if (h.phase == .sent) {
        h.phase = .done;
    };
    manager.?.manageDirty();
}

fn itemAt(h: Hold, i: usize) ring.Item {
    const item = ring_set.items[i];
    return switch (item) {
        .none, .launcher, .screenshot, .mute, .clipboard => item,
        .close, .move => if (h.win == null) .none else item,
        else => if (h.win) |w| if (ring.pressFor(item, w.app_id.items) == null) .none else item else .none,
    };
}

fn doItem(s: *Seat, item: ring.Item, win: ?*Window) !void {
    switch (item) {
        .none => {},
        .close => if (win) |w| {
            w.want_close = true;
            manager.?.manageDirty();
        },
        .move => s.carry = win,
        .launcher => ask(.launcher),
        .clipboard => ask(.clipboard),
        .screenshot => spawn("/usr/libexec/tamamo-key screenshot-area"),
        .mute => spawn("/usr/libexec/tamamo-key volume-mute"),
        .copy, .paste, .cut, .undo => {
            const w = win orelse return;
            const p = ring.pressFor(item, w.app_id.items) orelse return;
            const k = try typistOf(s);
            k.key(nowMs(), key_ctrl, 1);
            k.modifiers(4, 0, 0, 0);
            if (p.shift) {
                k.key(nowMs(), key_shift, 1);
                k.modifiers(5, 0, 0, 0);
            }
            k.key(nowMs(), p.key, 1);
            k.key(nowMs(), p.key, 0);
            if (p.shift) {
                k.key(nowMs(), key_shift, 0);
                k.modifiers(4, 0, 0, 0);
            }
            k.key(nowMs(), key_ctrl, 0);
            k.modifiers(0, 0, 0, 0);
        },
    }
}

const keymap =
    \\xkb_keymap {
    \\ xkb_keycodes { include "evdev+aliases(qwerty)" };
    \\ xkb_types { include "complete" };
    \\ xkb_compat { include "complete" };
    \\ xkb_symbols { include "pc+us+inet(evdev)" };
    \\};
    \\
;

fn typistOf(s: *Seat) !*zwp.VirtualKeyboardV1 {
    if (s.typist) |k| return k;
    const m = typists orelse return error.NoVirtualKeyboard;
    const k = try m.createVirtualKeyboard(s.wl_seat orelse return error.NoSeat);
    const linux = std.os.linux;
    const rc = linux.memfd_create("keymap", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return error.NoMemory;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const text: []const u8 = keymap ++ "\x00";
    if (linux.write(fd, text.ptr, text.len) != text.len) return error.NoMemory;
    k.keymap(1, fd, text.len);
    s.typist = k;
    return k;
}

fn modsOf(list: []const ring.Mod) Mods {
    var m: Mods = .{};
    for (list) |x| switch (x) {
        .shift => m.shift = true,
        .ctrl => m.ctrl = true,
        .alt => m.mod1 = true,
        .super => m.mod4 = true,
    };
    return m;
}

fn loadRing() void {
    _ = ring_arena.reset(.free_all);
    ring_set = ring.load(ring_arena.allocator(), io);
    ring_moves = ring.moves(ring_arena.allocator(), io, ring_set);
    ring_gen +%= 1;
}

fn dropTriggers(s: *Seat) void {
    for (s.triggers.items) |t| {
        switch (t.obj) {
            inline else => |o| o.destroy(),
        }
        gpa.destroy(t);
    }
    s.triggers.clearRetainingCapacity();
}

fn resetTriggers(s: *Seat) !void {
    dropTriggers(s);
    s.armed = false;
    try addTriggers(s);
}

fn addTriggers(s: *Seat) !void {
    s.gen = ring_gen;
    s.both = false;
    s.drags = false;
    if (pointers) |v| if (fake == null) {
        fake = v.createVirtualPointer(null) catch null;
    };
    if (!ring_set.on) return;
    if (s.mark == null) {
        const m = try s.obj.getPointerBinding(btn_mark, .{});
        m.setListener(*Seat, onMark, s);
        m.enable();
        s.mark = m;
    }
    try addButtonTrigger(s, btn_right, .{}, .menu);
    try addButtonTrigger(s, btn_left, .{}, .main);

    for (ring_set.triggers) |x| {
        const mods = modsOf(x.mods);
        if (x.both) s.both = true;
        if (x.button) |code| try addButtonTrigger(s, code, mods, if (code == btn_right and x.mods.len == 0) .drag else .plain);
        if (x.key) |sym| {
            const t = try gpa.create(Trigger);
            errdefer gpa.destroy(t);
            t.* = .{ .obj = .{ .key = try bindings.?.getXkbBinding(s.obj, sym, mods) }, .seat = s, .kind = .plain };
            t.obj.key.setListener(*Trigger, onTriggerKey, t);
            try s.triggers.append(gpa, t);
        }
    }
}

fn addPicks(s: *Seat) !void {
    for ([_]u32{ 0xff52, 0xff53, 0xff54, 0xff51 }, 0..) |sym, i| try addPick(s, sym, .{ .arrow = i * 2 });
    for (0..8) |i| {
        try addPick(s, @intCast('1' + i), .{ .number = i });
        try addPick(s, @intCast(0xffb1 + i), .{ .number = i });
    }
    for ([_]u32{ 0xff0d, 0xff8d, ' ' }) |sym| try addPick(s, sym, .run);
    try addPick(s, 0xff1b, .cancel);
}

fn addPick(s: *Seat, sym: u32, what: @FieldType(Pick, "what")) !void {
    const k = try gpa.create(Pick);
    errdefer gpa.destroy(k);
    k.* = .{ .obj = try bindings.?.getXkbBinding(s.obj, sym, .{}), .seat = s, .what = what };
    k.obj.setListener(*Pick, onPick, k);
    try s.picks.append(gpa, k);
}

fn onPick(_: *river.XkbBindingV1, event: river.XkbBindingV1.Event, k: *Pick) void {
    if (event != .pressed) return;
    const h = if (k.seat.hold) |*x| x else return;
    if (h.phase != .stay) return;
    switch (k.what) {
        .arrow => |d| h.at = ring.step(h.at, d),
        .number => |i| h.at = i,
        .run => {},
        .cancel => h.at = null,
    }
    h.stirred = nowNs();
    if (k.what != .arrow) h.phase = .leaving;
}

fn addButtonTrigger(s: *Seat, code: u32, mods: Mods, kind: @FieldType(Trigger, "kind")) !void {
    const t = try gpa.create(Trigger);
    errdefer gpa.destroy(t);
    t.* = .{ .obj = .{ .button = try s.obj.getPointerBinding(code, mods) }, .seat = s, .kind = kind, .code = code, .mods = mods };
    if (kind == .drag) s.drags = true;
    t.obj.button.setListener(*Trigger, onTriggerButton, t);
    try s.triggers.append(gpa, t);
}

fn onDragButton(_: *river.PointerBindingV1, event: river.PointerBindingV1.Event, b: *DragButton) void {
    if (event != .pressed) return;
    const w = b.seat.hover orelse return;
    tap = false;
    focus(w);
    startOp(b.seat, w, if (b.resize) .resize else .move);
}

fn onSeat(_: *river.SeatV1, event: river.SeatV1.Event, s: *Seat) void {
    switch (event) {
        .removed => s.removed = true,
        .pointer_enter => |e| s.hover = windowOf(e.window),
        .pointer_leave => s.hover = null,
        .wl_seat => |e| if (registry_obj) |reg| {
            s.wl_seat = reg.bind(e.name, wl.Seat, 5) catch null;
            if (s.wl_seat) |x| x.setListener(*Seat, onWlSeat, s);
        },
        .pointer_position => |p| s.pointer = .{ p.x, p.y },
        .window_interaction => |e| if (windowOf(e.window)) |w| {
            const now = nowNs();
            if (s.hold == null and now - s.replayed > 100 * std.time.ns_per_ms) s.quiet = now + chord_ns;
            focus(w);
            s.refocus = true;
        },
        .op_delta => |d| if (s.op) |*op| {
            op.dx = d.dx;
            op.dy = d.dy;
            if (@abs(d.dx) >= 4 or @abs(d.dy) >= 4) s.bar_tap = .{};
        },
        .op_release => if (s.op) |*op| {
            op.released = true;
        } else if (s.hold) |*h| {
            h.clear = true;
        },
        else => {},
    }
}

fn onWlSeat(x: *wl.Seat, event: wl.Seat.Event, s: *Seat) void {
    if (event != .capabilities or event.capabilities.capabilities.pointer == (s.mouse != null)) return;
    if (s.mouse != null) return dropMouse(s);
    const m = x.getPointer() catch return;
    m.setListener(*Seat, onMouse, s);
    s.mouse = m;
    if (shapes) |k| s.shape = k.getPointer(m) catch null;
}

fn dropMouse(s: *Seat) void {
    if (s.shape) |x| x.destroy();
    if (s.mouse) |x| x.release();
    s.shape = null;
    s.mouse = null;
    s.over = null;
}

fn onMouse(_: *wl.Pointer, event: wl.Pointer.Event, s: *Seat) void {
    switch (event) {
        .enter => |e| {
            s.serial = e.serial;
            s.over = for (grips.items) |g| {
                if (g.strip.root == e.surface) break g;
            } else null;
            s.on_bar = for (windows.items) |w| {
                if (w.bar) |b| if (b.root == e.surface) break w;
            } else null;
            s.bar_x = e.surface_x.toInt();
            s.bar_y = e.surface_y.toInt();
            if (s.on_bar != null) manager.?.manageDirty();
            point(s);
        },
        .leave => {
            s.over = null;
            if (s.on_bar != null) manager.?.manageDirty();
            s.on_bar = null;
            s.bar_down = null;
            if (s.op == null) point(s);
        },
        .motion => |e| if (s.on_bar) |w| {
            const was = barButton(s, w);
            s.bar_x = e.surface_x.toInt();
            s.bar_y = e.surface_y.toInt();
            if (barButton(s, w) != was) manager.?.manageDirty();
        },
        .button => |e| {
            if (e.button == btn_right) {
                if (e.state == .pressed) if (s.on_bar) |w| askMenu(w, w.top[0] + s.bar_x, w.top[1] - w.barHeight() + s.bar_y);
                return;
            }
            if (e.button != btn_left) return;
            if (e.state == .released) {
                if (s.op) |*op| if ((op.gap or op.bar) and !op.begun) {
                    op.released = true;
                };
                if (s.on_bar) |w| releaseBar(s, w);
                return;
            }
            if (s.on_bar) |w| return pressBar(s, w);
            const g = s.over orelse return;
            if (std.mem.findScalar(*Window, windows.items, g.win) == null) return;
            const n = g.win.space.tiles.edge(g.win, g.side) orelse return;
            if (!mayStart(s)) return;
            s.op = .{ .kind = .resize, .win = g.win, .start = g.win.rect, .from = s.pointer, .side = .{ g.side, g.side }, .gap = true, .born = nowNs() };
            s.op.?.ratio[@backingInt(g.side.axis())] = n.ratio();
            manager.?.manageDirty();
        },
        else => {},
    }
}

fn barButton(s: *const Seat, w: *const Window) ?bars.Button {
    const b = w.bar orelse return null;
    return bars.buttonAt(b.look orelse return null, s.bar_x, s.bar_y);
}

fn pressBar(s: *Seat, w: *Window) void {
    if (locked) return;
    defer manager.?.manageDirty();
    s.bar_down = barButton(s, w);
    s.bar_from = w.id;
    if (s.bar_down != null) return;
    pressHead(s, w, .{ s.bar_x, s.bar_y });
}

fn pressHead(s: *Seat, w: *Window, at: [2]i32) void {
    const now = nowNs();
    const still = @abs(at[0] - s.bar_tap.x) < 4 and @abs(at[1] - s.bar_tap.y) < 4;
    const twice = s.bar_tap.id == w.id and still and now - s.bar_tap.at < 400 * std.time.ns_per_ms;
    s.bar_tap = if (twice) .{} else .{ .id = w.id, .at = now, .x = at[0], .y = at[1] };
    if (twice) {
        if (canMaximize(w)) w.maximized = !w.maximized;
        return;
    }
    startOp(s, w, .move);
    if (s.op) |*op| if (op.win == w) {
        op.bar = true;
    };
}

fn releaseBar(s: *Seat, w: *Window) void {
    const down = s.bar_down orelse return;
    s.bar_down = null;
    manager.?.manageDirty();
    if (locked or s.bar_from != w.id or barButton(s, w) != down) return;
    switch (down) {
        .close => w.want_close = true,
        .maximize => w.maximized = !w.maximized,
        .minimize => setMinimized(w, true),
    }
}

fn canMaximize(w: *const Window) bool {
    return !w.fixed and w.parent == null;
}

fn askMenu(w: *const Window, x: i32, y: i32) void {
    if (locked) return;
    menu_seq +%= 1;
    menu_for = .{ w.id, @intCast(x), @intCast(y) };
    publish() catch |err| std.log.err("publish: {}", .{err});
}

fn point(s: *Seat) void {
    const x = s.shape orelse return;
    const g = s.over orelse return x.setShape(s.serial, .default);
    x.setShape(s.serial, if (g.side.axis() == .row) .ew_resize else .ns_resize);
}

fn onXkbSeat(_: *river.XkbBindingsSeatV1, event: river.XkbBindingsSeatV1.Event, _: *Seat) void {
    switch (event) {
        .modifiers_update => |e| if (mode == .switching and !e.new.mod1 and !e.new.mod4) endSwitch(true),
        else => {},
    }
}

fn cycle(s: *Space, d: i8) void {
    if (mode != .switching) {
        switching = .{};
        for ([_]bool{ false, true }) |minimized| {
            var i = s.stack.items.len;
            while (i > 0 and switching.n < max_switch) {
                i -= 1;
                const w = s.stack.items[i];
                if (w.minimized != minimized) continue;
                switching.ids[switching.n] = w.id;
                switching.n += 1;
            }
        }
        if (switching.n == 0) return;
        if (s.top() == null) switching.at = switching.n - 1;
        mode = .switching;
    }
    const n: i32 = @intCast(switching.n);
    switching.at = @intCast(@mod(@as(i32, @intCast(switching.at)) + d, n));
    for (seats.items) |x| if (x.xkb != null) return;
    endSwitch(true);
}

fn endSwitch(take: bool) void {
    if (mode != .switching) return;
    mode = .normal;
    const id = switching.ids[switching.at];
    switching.n = 0;
    if (!take) return;
    for (windows.items) |w| if (w.id == id and !w.fresh and !w.closed) {
        setMinimized(w, false);
        focus(w);
        for (seats.items) |s| s.refocus = true;
        return;
    };
}

fn onLayerSeat(_: *river.LayerShellSeatV1, event: river.LayerShellSeatV1.Event, s: *Seat) void {
    s.layer_focus = event != .focus_none;
    if (event == .focus_none) s.refocus = true;
}

fn windowOf(obj: ?*river.WindowV1) ?*Window {
    const o = obj orelse return null;
    for (windows.items) |w| if (w.obj == o) return w;
    return null;
}

fn seatOf(obj: ?*river.SeatV1) ?*Seat {
    const o = obj orelse return null;
    for (seats.items) |s| if (s.obj == o) return s;
    return null;
}

fn outputOf(s: *const Space) ?*Output {
    for (outputs.items) |o| if (o.owns(s)) return o;
    return null;
}

fn focused() ?*Window {
    return (current orelse return null).space().top();
}

fn focus(w: *Window) void {
    w.space.raise(w);
    const o = outputOf(w.space) orelse return;
    current = o;
    for (&o.spaces, 0..) |*s, i| if (s == w.space) {
        o.active = i;
    };
}

fn beside(o: *Output, dir: Dir) ?*Output {
    var best: ?*Output = null;
    var best_dist: i32 = 0;
    for (outputs.items) |x| {
        if (x == o) continue;
        const dist = switch (dir) {
            .left => o.rect.x - x.rect.x,
            .right => x.rect.x - o.rect.x,
            .up => o.rect.y - x.rect.y,
            .down => x.rect.y - o.rect.y,
        };
        if (dist <= 0) continue;
        if (best == null or dist < best_dist) {
            best = x;
            best_dist = dist;
        }
    }
    return best;
}

fn sendTo(w: *Window, s: *Space) !void {
    w.home = null;
    if (w.space == s) return;
    try s.stack.ensureUnusedCapacity(gpa, 1);
    w.space.forget(w);
    w.float_known = w.float_known and outputOf(w.space) == outputOf(s);
    try s.add(w);
}

fn loadLook() void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    if (tokens.load(Theme, gpa, arena.allocator(), io)) |t| {
        focus_color = t.accent;
        border_color = blend(t.line_strong, t.bg);
        bars.setFamily(t.font_family);
        bar_font = @max(9, t.font_size - 2);
        bar_generation +%= 1;
        bars_ready = bars.ready();
    } else |err| std.log.err("テーマを読めません: {}", .{err});
    const look = desktop.load(arena.allocator(), io).windows;
    gap = @min(look.gap, 64);
    border = @min(look.border, 16);
    radius = look.corner();
    drop_center = look.drop_center;
    title_bar = look.title_bar;
    drag_gaps = look.drag_gaps;
    when_small = look.when_small;
    glide_ms = if (desktop.moves(arena.allocator(), io, look.motion)) @min(look.glide_ms, 1000) else 0;
    var bar = panel.load(gpa, io);
    defer bar.deinit();
    away = switch (bar.settings.side) {
        .right => .{ rise, 0 },
        .left => .{ -rise, 0 },
        .top => .{ 0, -rise },
        .bottom => .{ 0, rise },
    };
    if (farewell) |f| f.setMotion(away[0], away[1], glide_ms);
}

fn lockerRuns() bool {
    var dir = std.Io.Dir.cwd().openDir(io, "/proc", .{ .iterate = true }) catch return false;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (e.name.len == 0 or !std.ascii.isDigit(e.name[0])) continue;
        var path: [64]u8 = undefined;
        var buf: [32]u8 = undefined;
        const file = std.fmt.bufPrint(&path, "{s}/comm", .{e.name}) catch continue;
        const name = std.mem.trimEnd(u8, dir.readFile(io, file, &buf) catch continue, "\n");
        if (!std.mem.eql(u8, name, "tamamo-lock") and !std.mem.eql(u8, name, "swaylock")) continue;
        if (sameDisplay(dir, e.name)) return true;
    }
    return false;
}

fn sameDisplay(proc: std.Io.Dir, pid: []const u8) bool {
    var path: [64]u8 = undefined;
    const env = game.slurp(gpa, io, proc, std.fmt.bufPrint(&path, "{s}/environ", .{pid}) catch return false) orelse return false;
    defer gpa.free(env);
    for ([_][*:0]const u8{ "XDG_RUNTIME_DIR", "WAYLAND_DISPLAY" }) |key| {
        const mine = std.mem.span(std.c.getenv(key) orelse return false);
        var it = std.mem.splitScalar(u8, env, 0);
        while (it.next()) |line| {
            const eq = std.mem.findScalar(u8, line, '=') orelse continue;
            if (std.mem.eql(u8, line[0..eq], std.mem.span(key)) and std.mem.eql(u8, line[eq + 1 ..], mine)) break;
        } else return false;
    }
    return true;
}

fn worksLocked(action: Action) bool {
    const name = switch (action) {
        .key => |k| k,
        else => return false,
    };
    for ([_][]const u8{ "volume", "mic", "brightness", "light", "play", "next", "previous", "lock" }) |start| if (std.mem.startsWith(u8, name, start)) return true;
    return false;
}

fn act(action: Action) !void {
    if (locked and !worksLocked(action)) return;
    const o = current orelse return;
    const s = o.space();
    const w = s.top();
    switch (action) {
        .move, .nudge, .turn, .toggle_tabs, .toggle_tiling, .toggle_float => {
            s.touched = true;
            if (w) |x| x.mine = true;
        },
        else => {},
    }
    switch (action) {
        .focus => |d| {
            if (w) |x| {
                if (d == .left or d == .right) if (s.tiles.beside(x, if (d == .right) 1 else -1)) |n| return focus(n);
                if (s.tiles.neighbor(x, d)) |n| return focus(n);
            }
            if (beside(o, d)) |n| current = n;
        },
        .move => |d| if (w) |x| {
            if (!x.isTiled()) {
                const step = 40;
                switch (d) {
                    .left => x.float.x -= step,
                    .right => x.float.x += step,
                    .up => x.float.y -= step,
                    .down => x.float.y += step,
                }
            } else if (!try s.tiles.move(x, d)) if (beside(o, d)) |n| {
                try sendTo(x, n.space());
                current = n;
            };
        },
        .space => |i| o.active = i,
        .send => |i| if (w) |x| {
            try sendTo(x, &o.spaces[i]);
            o.active = i;
        },
        .step => |d| o.active = stepped(o.active, d),
        .send_step => |d| if (w) |x| {
            o.active = stepped(o.active, d);
            try sendTo(x, o.space());
        },
        .output => |d| if (beside(o, d)) |n| {
            current = n;
        },
        .send_output => |d| if (w) |x| if (beside(o, d)) |n| {
            try sendTo(x, n.space());
            current = n;
        },
        .nudge => |d| if (w) |x| {
            if (x.isTiled()) s.tiles.nudge(x, d, nudge_px) else switch (d) {
                .left => x.float.w = @max(80, x.float.w - nudge_px),
                .right => x.float.w += nudge_px,
                .up => x.float.h = @max(60, x.float.h - nudge_px),
                .down => x.float.h += nudge_px,
            }
        },
        .mode => |m| mode = m,
        .close => if (w) |x| {
            x.want_close = true;
        },
        .put_back => for (seats.items) |x| if (x.op) |op| if (op.carry) putBack(x),
        .turn => if (w) |x| s.tiles.turn(x),
        .toggle_tabs => if (w) |x| try s.tiles.toggle(x),
        .toggle_tiling => {
            s.tiling = !s.tiling;
            for (s.stack.items) |x| {
                if (!s.tiling and x.isTiled()) {
                    if (x.maximized or x.fullscreen) ensureFloat(x) else {
                        x.float = x.rect;
                        x.float_known = true;
                    }
                }
                try s.settle(x);
            }
        },
        .toggle_float => if (w) |x| {
            ensureFloat(x);
            x.floating = !x.floating;
            try s.settle(x);
        },
        .maximize => if (w) |x| {
            x.maximized = !x.maximized;
        },
        .fullscreen => if (w) |x| {
            x.fullscreen = !x.fullscreen;
        },
        .cycle => |d| cycle(s, d),
        .cancel => endSwitch(false),
        .exit => leave(),
        .ask => |what| ask(what),
        .tap => {},
        .spawn => |cmd| spawn(cmd),
        .key => |what| {
            var buf: [64]u8 = undefined;
            spawn(std.fmt.bufPrint(&buf, "/usr/libexec/tamamo-key {s}", .{what}) catch return);
        },
    }
}

fn ask(what: Ask) void {
    ask_seq +%= 1;
    asked_for = what;
    manager.?.manageDirty();
}

fn stepped(i: usize, d: i8) usize {
    if (d < 0) return i -| 1;
    return @min(space_count - 1, i + 1);
}

fn ensureFloat(w: *Window) void {
    if (w.float_known or !w.isTiled()) return;
    const o = outputOf(w.space) orelse return;
    const a = o.area();
    const width = @divTrunc(a.w * 3, 5);
    const height = @divTrunc(a.h * 3, 5);
    w.float = .{ .x = a.x + @divTrunc(a.w - width, 2), .y = a.y + @divTrunc(a.h - height, 2), .w = width, .h = height };
    w.float_known = true;
}

fn spawn(cmd: []const u8) void {
    var buf: [256]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "exec setsid -f {s} >/dev/null 2>&1", .{cmd}) catch return;
    var child = std.process.spawn(io, .{ .argv = &.{ "/bin/sh", "-c", line }, .stdin = .ignore }) catch |err| {
        std.log.err("spawn {s}: {}", .{ cmd, err });
        return;
    };
    _ = child.wait(io) catch {};
}

fn mayStart(s: *const Seat) bool {
    if (s.hold) |h| if (h.phase != .sent and h.phase != .done) return false;
    return !locked and s.op == null;
}

fn startOp(s: *Seat, w: *Window, kind: @FieldType(Op, "kind")) void {
    if (!mayStart(s) or w.maximized or w.fullscreen) return;
    var op: Op = .{
        .kind = kind,
        .win = w,
        .start = w.rect,
        .from = s.pointer,
        .side = .{
            if (s.pointer[0] < w.rect.x + @divTrunc(w.rect.w, 2)) .left else .right,
            if (s.pointer[1] < w.rect.y + @divTrunc(w.rect.h, 2)) .up else .down,
        },
    };
    if (w.isTiled()) for (op.side, &op.ratio) |side, *r| {
        if (grip(w, side)) |n| r.* = n.ratio();
    };
    s.op = op;
}

fn grip(w: *Window, side: Dir) ?tree.Tree(*Window).Edge {
    return w.space.tiles.edge(w, side) orelse w.space.tiles.edge(w, side.opposite());
}

fn runOp(s: *Seat) !void {
    ahead = null;
    const op = &(s.op orelse return);
    const w = op.win;
    if (!op.begun) {
        op.begun = true;
        op.from = s.pointer;
        s.obj.opStartPointer();
    }
    if (!op.moved) {
        op.moved = @max(@abs(op.dx), @abs(op.dy)) >= 4;
        if (op.gap and !op.moved and op.released) tapGap(s, op);
    }
    if (op.still()) {
        if (op.released) focus(w);
    } else if (op.gap and (!op.moved or !w.isTiled())) {} else if (op.kind == .resize) {
        if (w.isTiled()) {
            for (op.side, op.ratio, [_]i32{ op.dx, op.dy }) |side, ratio, d| {
                const start = ratio orelse continue;
                const n = grip(w, side) orelse continue;
                w.space.touched = true;
                if (op.released) for (n.pair()) |k| mineAll(k);
                n.set(start + @as(f32, @floatFromInt(d)) / @as(f32, @floatFromInt(n.length())));
            }
        } else {
            var r = op.start;
            if (op.side[0] == .left) {
                r.w = @max(80, r.w - op.dx);
                r.x = op.start.x + op.start.w - r.w;
            } else r.w = @max(80, r.w + op.dx);
            if (op.side[1] == .up) {
                r.h = @max(60, r.h - op.dy);
                r.y = op.start.y + op.start.h - r.h;
            } else r.h = @max(60, r.h + op.dy);
            w.float = r;
        }
    } else if (w.isTiled()) {
        const x = op.from[0] + op.dx;
        const y = op.from[1] + op.dy;
        const over = outputAt(x, y);
        const near = op.bar and @max(@abs(op.dx), @abs(op.dy)) < carry_least;
        const how = if (near and !(w.space.tiles.alone(w) and op.dy <= -4 and y <= w.space.tiles.whole.y + 1)) null else if (over) |o| landing(w, o, x, y) else null;
        if (!op.released) {
            if (how) |h| ahead = foresee(w, over.?, h) catch null;
        } else {
            if (how) |h| {
                const s_to = over.?.space();
                s_to.touched = true;
                w.space.touched = true;
                w.mine = true;
                w.home = null;
                if (s_to == w.space) try s_to.tiles.land(w, h) else if (!s_to.tiling) try sendTo(w, s_to) else {
                    try s_to.stack.ensureUnusedCapacity(gpa, 1);
                    w.space.forget(w);
                    w.space = s_to;
                    s_to.stack.appendAssumeCapacity(w);
                    try s_to.tiles.land(w, h);
                }
            }
            focus(w);
        }
    } else {
        w.float.x = op.start.x + op.dx;
        w.float.y = op.start.y + op.dy;
        if (op.released) if (outputAt(op.from[0] + op.dx, op.from[1] + op.dy)) |o| if (o.space() != w.space) {
            const keep = w.float;
            try sendTo(w, o.space());
            w.float = keep;
            w.float_known = true;
            focus(w);
        };
    }
    if (op.released) endOp(s);
}

fn endOp(s: *Seat) void {
    const op = s.op orelse return;
    if (op.begun) {
        s.obj.opEnd();
    }
    s.op = null;
    ahead = null;
    if (op.gap) point(s);
    if (op.carry and mode == .carrying) mode = .normal;
}

fn putBack(s: *Seat) void {
    const op = s.op orelse return;
    if (!op.win.isTiled()) op.win.float = op.start;
    s.abandon = true;
    manager.?.manageDirty();
}

fn tapGap(s: *Seat, op: *const Op) void {
    const w = op.win;
    const side = op.side[0];
    const twice = s.tapped.id == w.id and s.tapped.side == side and op.born - s.tapped.at < 400 * std.time.ns_per_ms;
    s.tapped = if (twice) .{} else .{ .id = w.id, .side = side, .at = op.born };
    if (twice) if (w.space.tiles.edge(w, side)) |n| {
        n.even();
        w.space.touched = true;
    };
}

fn pulled(w: *const Window) bool {
    for (seats.items) |s| if (s.op) |op| if (op.win == w and op.kind == .move) return true;
    return false;
}

fn faceOf(g: *const tree.Tree(*Window).Group) *Window {
    const w = g.active();
    if (g.items.items.len < 2 or !pulled(w)) return w;
    return g.items.items[if (g.at > 0) g.at - 1 else 1];
}

const Landing = tree.Landing(*Window);

fn landing(w: *Window, o: *Output, x: i32, y: i32) ?Landing {
    const s = o.space();
    const target = tileAt(s, x, y);
    const n = if (target) |x_t| s.tiles.find(x_t) else null;
    const tabs = if (n) |x_n| x_n.kind.leaf.tabs else false;
    const on_tabs = tabs and y < target.?.rect.y;
    if (s.tiling and !on_tabs) {
        if (s.tiles.edgeAt(x, y, edge_reach, w)) |d| return .{ .edge = d };
        if (s.tiles.gapAt(x, y, gap, edge_reach)) |e| return e.landing(w);
    }
    const near = target orelse {
        if (s.tiling) if (s.tiles.half) |side| if (!s.tiles.alone(w)) return .{ .edge = side.opposite() };
        return if (s == w.space and s.tiles.half == null) null else .{ .near = s.lastTile() };
    };
    if (near == w) return null;
    if (!on_tabs) if (dropSide(near.rect, x, y)) |d| return .{ .beside = .{ .target = near, .side = d } };
    if (n == s.tiles.find(w)) return null;
    if (tabs or drop_center == .tabs) return .{ .join = near };
    return if (s == w.space) .{ .swap = near } else null;
}

const Ahead = struct { scale: i32, boxes: [frames.Board.max_boxes]Rect, n: usize };

fn foresee(w: *Window, o: *Output, how: Landing) !?Ahead {
    const s = o.space();
    if (!s.tiling) return null;
    var t = try s.tiles.copy();
    defer t.deinit();
    try t.land(w, how);
    t.layout(o.area().inset(gap), gap);
    const n = t.find(w) orelse return null;
    const g = &n.kind.leaf;
    var out: Ahead = .{ .scale = @max(1, o.scale), .boxes = @splat(n.rect), .n = 1 };
    if (g.tabs) {
        const count: i32 = @intCast(g.items.items.len);
        const each = @min(tab_most, @divTrunc(n.rect.w - tab_space * (count - 1), count));
        out.n = 2;
        out.boxes[0].x += (each + tab_space) * @as(i32, @intCast(g.at));
        out.boxes[0].w = each;
        out.boxes[0].h = link.tab_height;
        out.boxes[1].y += tab_bar;
        out.boxes[1].h = @max(1, n.rect.h - tab_bar);
    }
    return out;
}

fn outputAt(x: i32, y: i32) ?*Output {
    for (outputs.items) |o| if (o.rect.contains(x, y)) return o;
    return null;
}

fn tileAt(s: *Space, x: i32, y: i32) ?*Window {
    for (s.stack.items) |w| if (s.tiles.find(w)) |n| if (faceOf(&n.kind.leaf) == w and n.rect.contains(x, y)) return w;
    return null;
}

fn dropSide(r: Rect, x: i32, y: i32) ?Dir {
    const fx = @as(f32, @floatFromInt(x - r.x)) / @as(f32, @floatFromInt(@max(1, r.w)));
    const fy = @as(f32, @floatFromInt(y - r.y)) / @as(f32, @floatFromInt(@max(1, r.h)));
    if (fx > 0.3 and fx < 0.7 and fy > 0.3 and fy < 0.7) return null;
    const d = [_]f32{ fx, 1 - fx, fy, 1 - fy };
    var best: usize = 0;
    for (d, 0..) |v, i| if (v < d[best]) {
        best = i;
    };
    return ([_]Dir{ .left, .right, .up, .down })[best];
}

const Kept = struct { win: *Window, space: usize, float: Rect, float_known: bool, maximized: bool, fullscreen: bool };

const Memo = struct {
    name: Name,
    active: usize,
    rect: Rect,
    trees: [space_count]tree.Tree(*Window),
    tiling: [space_count]bool,
    kept: std.ArrayList(Kept) = .empty,

    fn free(self: *Memo) void {
        for (&self.trees) |*x| x.deinit();
        self.kept.deinit(gpa);
        gpa.destroy(self);
    }

    fn forget(self: *Memo, w: *Window) void {
        for (&self.trees) |*x| x.remove(w);
        var i = self.kept.items.len;
        while (i > 0) {
            i -= 1;
            if (self.kept.items[i].win == w) _ = self.kept.orderedRemove(i);
        }
    }
};

fn memoOf(name: *const Name) ?*Memo {
    return for (memos.items) |m| {
        if (m.name.eql(name)) break m;
    } else null;
}

fn outputNamed(name: *const Name) ?*Output {
    return for (outputs.items) |o| {
        if (!o.removed and o.name.eql(name)) break o;
    } else null;
}

fn remember(o: *Output) !void {
    if (o.name.len == 0) return;
    const old = memoOf(&o.name);
    const m = old orelse blk: {
        try memos.ensureUnusedCapacity(gpa, 1);
        const m = try gpa.create(Memo);
        m.* = .{ .name = o.name, .active = o.active, .rect = o.rect, .trees = @splat(.{ .gpa = gpa, .needs = &groupNeeds }), .tiling = @splat(true) };
        memos.appendAssumeCapacity(m);
        break :blk m;
    };
    m.active = o.active;
    m.rect = o.rect;
    for (&o.spaces, 0..) |*s, i| {
        if (old != null and !s.touched) continue;
        const now = try s.tiles.copy();
        m.trees[i].deinit();
        m.trees[i] = now;
        m.tiling[i] = s.tiling;
        s.touched = false;
        for (s.stack.items) |w| if (w.home == null) {
            var k = m.kept.items.len;
            while (k > 0) {
                k -= 1;
                if (m.kept.items[k].win == w) _ = m.kept.orderedRemove(k);
            }
            try m.kept.append(gpa, .{ .win = w, .space = i, .float = w.float, .float_known = w.float_known, .maximized = w.maximized, .fullscreen = w.fullscreen });
        };
    }
}

fn bringBack(o: *Output) !void {
    const m = memoOf(&o.name) orelse return;
    const f = focused();
    for (m.kept.items) |k| if (k.win.home) |h| if (h.output.eql(&o.name) and !k.win.closed) {
        const s = &o.spaces[h.space];
        try sendTo(k.win, s);
        k.win.float = k.float;
        k.win.float_known = k.float_known;
        k.win.maximized = k.maximized;
        k.win.fullscreen = k.fullscreen;
        s.raise(k.win);
    };
    for (windows.items) |w| if (!w.fresh and !w.closed) if (w.home) |h| if (h.output.eql(&o.name)) try sendTo(w, &o.spaces[h.space]);
    for (&o.spaces, &m.trees, m.tiling) |*s, *x, tiling| {
        s.tiling = tiling;
        try s.follow(x);
        s.touched = false;
    }
    o.active = m.active;
    o.placed = m.rect;
    for (outputs.items) |x| if (x != o) if (memoOf(&x.name)) |own| {
        for (&x.spaces, &own.trees) |*s, *y| if (!s.touched) try s.follow(y);
    };
    if (current == null or last_current.eql(&o.name)) current = o;
    if (f) |w| if (outputOf(w.space) == o) focus(w);
}

fn sweepOutputs() !void {
    const gone = for (outputs.items) |o| {
        if (o.removed) break true;
    } else false;
    if (gone) {
        for (outputs.items) |o| try remember(o);
        const rest = for (outputs.items) |o| {
            if (!o.removed) break true;
        } else false;
        if (!rest) if (current) |c| {
            last_current = c.name;
        };
    }
    var i: usize = 0;
    while (i < outputs.items.len) {
        const o = outputs.items[i];
        if (!o.removed) {
            i += 1;
            continue;
        }
        _ = outputs.orderedRemove(i);
        if (current == o) current = for (outputs.items) |x| {
            if (!x.removed) break x;
        } else null;
        for (windows.items) |w| if (w.at_on == o) {
            w.at = null;
            w.at_on = null;
        };
        for (windows.items) |w| if (w.full_on == o) {
            w.full_on = null;
        };
        try scatter(&o.spaces, o.active, o.name);
        if (o.layer) |l| l.destroy();
        if (o.wl_obj) |x| x.release();
        o.obj.destroy();
        gpa.destroy(o);
    }
    for (outputs.items) |o| if (o.named) {
        o.named = false;
        try bringBack(o);
    };
    const missing = for (memos.items) |m| {
        if (outputNamed(&m.name) == null) break true;
    } else false;
    if (!missing) {
        while (memos.pop()) |m| m.free();
        last_current = .{};
    }
    const c = current orelse {
        scatter_at = 0;
        return;
    };
    const waits = for (limbo.stack.items) |w| {
        if (w.home) |h| if (memoOf(&h.output) != null) break true;
    } else false;
    const now = nowNs();
    if (!waits) scatter_at = 0 else if (scatter_at == 0) scatter_at = now + 1500 * std.time.ns_per_ms;
    var k: usize = 0;
    while (k < limbo.stack.items.len) {
        const w = limbo.stack.items[k];
        const home = w.home;
        if (home) |h| if (memoOf(&h.output) != null and now < scatter_at) {
            k += 1;
            continue;
        };
        try sendTo(w, c.space());
        w.home = home;
    }
    if (now >= scatter_at) scatter_at = 0;
}

fn scatter(spaces: *[space_count]Space, active: usize, name: Name) !void {
    const to = if (current) |c| c.space() else &limbo;
    var at: usize = 0;
    for (0..space_count) |n| {
        const i = if (n + 1 == space_count) active else if (n < active) n else n + 1;
        const s = &spaces[i];
        while (s.stack.items.len > 0) {
            const w = s.stack.items[0];
            const home = w.home orelse Home{ .output = name, .space = i };
            try sendTo(w, to);
            _ = to.stack.pop();
            to.stack.insertAssumeCapacity(at, w);
            at += 1;
            w.home = home;
        }
        s.deinit();
    }
}

fn sweep() !void {
    try sweepOutputs();
    var i: usize = 0;
    while (i < windows.items.len) {
        const w = windows.items[i];
        if (!w.closed) {
            i += 1;
            continue;
        }
        _ = windows.orderedRemove(i);
        if (!w.fresh) w.space.forget(w);
        for (memos.items) |m| m.forget(w);
        for (seats.items) |s| {
            if (s.op) |op| if (op.win == w) endOp(s);
            if (s.hold) |*h| if (h.win == w) {
                h.win = null;
                h.lost = true;
            };
            if (s.hover == w) s.hover = null;
            if (s.carry == w) s.carry = null;
            if (s.on_bar == w) s.on_bar = null;
            if (s.bar_from == w.id) s.bar_down = null;
            if (s.focused == w) s.focused = null;
            s.refocus = true;
        }
        w.node.destroy();
        stopLooking(w);
        dropFrame(w);
        dropBar(w);
        w.obj.destroy();
        w.ident.deinit(gpa);
        w.app_id.deinit(gpa);
        w.title.deinit(gpa);
        gpa.destroy(w);
    }

    i = 0;
    while (i < seats.items.len) {
        const s = seats.items[i];
        if (!s.removed) {
            i += 1;
            continue;
        }
        _ = seats.orderedRemove(i);
        if (s.sync) |cb| cb.destroy();
        dropMouse(s);
        if (s.mark) |m| m.destroy();
        if (s.typist) |k| k.destroy();
        if (s.wl_seat) |x| x.release();
        if (s.xkb) |x| x.destroy();
        for (s.keys.items) |k| {
            k.obj.destroy();
            gpa.destroy(k);
        }
        s.keys.deinit(gpa);
        for (s.buttons) |b| {
            b.obj.destroy();
            gpa.destroy(b);
        }
        for (s.picks.items) |k| {
            k.obj.destroy();
            gpa.destroy(k);
        }
        s.picks.deinit(gpa);
        dropTriggers(s);
        s.triggers.deinit(gpa);
        if (s.layer) |l| l.destroy();
        s.obj.destroy();
        gpa.destroy(s);
    }
}

fn manage() !void {
    try sweep();
    for (windows.items) |w| if (w.fresh) {
        w.fresh = false;
        w.obj.setCapabilities(.{ .window_menu = true, .maximize = true, .fullscreen = true, .minimize = true });
        w.floating = w.parent != null or w.fixed;
        const home = if (windowOf(w.parent)) |p| p.space else if (current) |c| c.space() else &limbo;
        try openIn(home, w);
        for (seats.items) |s| s.refocus = true;
    } else if (w.ready == .sized) {
        w.ready = .yes;
        w.wait_until = 0;
    };
    for (seats.items) |s| {
        if (s.xkb) |x| if (s.watching != (mode == .switching)) {
            s.watching = !s.watching;
            x.modifiersWatch(if (s.watching) .{ .mod1 = true, .mod4 = true } else .{});
        };
        for (s.keys.items) |k| {
            const on = k.mode == mode and (!locked or worksLocked(k.action));
            if (on == k.on) continue;
            k.on = on;
            if (on) k.obj.enable() else k.obj.disable();
        }
        runHold(s);
        if (s.hold == null) if (s.carry) |w| {
            s.carry = null;
            startOp(s, w, .move);
            if (s.op) |*op| if (op.win == w) {
                op.carry = true;
                op.checked = true;
                mode = .carrying;
            };
        };
        try runOp(s);
    }
    for (windows.items) |w| {
        w.visible = false;
        if (w.want_close) {
            w.want_close = false;
            w.obj.close();
        }
    }
    for (windows.items) |w| {
        const own = title_bar and w.hint == .prefers_csd;
        if (w.told_own == own) continue;
        w.told_own = own;
        if (own) w.obj.useCsd() else w.obj.useSsd();
    }
    for (outputs.items) |o| arrange(o);
    if (current) |c| if (c.layer) |l| l.setDefault();

    const f = focused();
    for (seats.items) |s| {
        if (s.focused == f and !s.refocus) continue;
        if (s.layer_focus and s.focused == f) continue;
        s.focused = f;
        s.refocus = false;
        if (f) |w| s.obj.focusWindow(w.obj) else s.obj.clearFocus();
    }
}

fn openIn(s: *Space, w: *Window) !void {
    if (when_small == .shrink or !s.wants(w)) return s.add(w);
    if (s.top()) |t| if (t.maximized or t.fullscreen) {
        w.maximized = true;
    };
    const near = s.lastTile() orelse return s.add(w);
    try s.stack.ensureUnusedCapacity(gpa, 1);
    const n = s.tiles.find(near).?;
    if (n.kind.leaf.tabs or s.tiles.half != null) try s.tiles.land(w, .{ .near = near }) else {
        const at = if (halves(n, w)) |side| .{ n, side } else at: {
            if (when_small == .tabs) break :at null;
            const big = s.tiles.biggest().?;
            if (when_small == .auto) for (big.kind.leaf.items.items) |x| if (x.mine) break :at null;
            break :at .{ big, halves(big, w) orelse break :at null };
        };
        try s.tiles.land(w, if (at) |a| .{ .beside = .{ .target = a[0].kind.leaf.active(), .side = a[1] } } else .{ .join = near });
    }
    w.space = s;
    s.stack.appendAssumeCapacity(w);
}

fn halves(n: *const tree.Tree(*Window).Node, w: *const Window) ?Dir {
    var need = needs(w);
    for (n.kind.leaf.items.items) |x| for (&need, needs(x)) |*a, b| {
        a.* = @max(a.*, b);
    };
    const r = n.rect;
    const inner = [2]i32{ r.w, r.h - if (n.kind.leaf.tabs) @as(i32, tab_bar) else 0 };
    const beside_fits = @divTrunc(r.w - gap, 2) >= need[0] and inner[1] >= need[1];
    const below_fits = @divTrunc(r.h - gap, 2) >= need[1] and inner[0] >= need[0];
    if (r.h > r.w) return if (below_fits) .down else if (beside_fits) .right else null;
    return if (beside_fits) .right else if (below_fits) .down else null;
}

fn needs(w: *const Window) [2]i32 {
    var out = least;
    for (&out, w.min) |*a, min| if (min >= 100) {
        a.* = min + 2 * border;
    };
    if (w.min[1] >= 100 and w.takesBar()) out[1] += bars.height;
    return out;
}

fn groupNeeds(g: *const tree.Tree(*Window).Group) [2]i32 {
    var out = [2]i32{ tile_least, tile_least };
    for (g.items.items) |w| {
        const need = needs(w);
        for (&out, need, w.min) |*a, b, min| if (min >= 100) {
            a.* = @max(a.*, b);
        };
    }
    if (g.tabs) out[1] += tab_bar;
    return out;
}

fn mineAll(n: *const tree.Tree(*Window).Node) void {
    switch (n.kind) {
        .leaf => |g| for (g.items.items) |w| {
            w.mine = true;
        },
        .split => |s| for (s.kids.items) |k| mineAll(k),
    }
}

fn follow(o: *Output) void {
    const old = o.placed orelse o.rect;
    o.placed = o.rect;
    if (std.meta.eql(old, o.rect)) return;
    const a = o.area();
    for (&o.spaces) |*s| for (s.stack.items) |w| if (w.float_known) {
        w.float.x += o.rect.x - old.x;
        w.float.y += o.rect.y - old.y;
        fit(w, a);
    };
}

fn fit(w: *Window, a: Rect) void {
    if (a.w <= 0 or a.h <= 0) return;
    w.float.w = @min(w.float.w, a.w);
    w.float.h = @min(w.float.h, a.h);
    w.float.x = std.math.clamp(w.float.x, a.x, a.x + a.w - w.float.w);
    w.float.y = std.math.clamp(w.float.y, a.y, a.y + a.h - w.float.h);
}

fn arrange(o: *Output) void {
    follow(o);
    const s = o.space();
    const a = o.area();
    if (s.top()) |t| if (t.w > 0 and t.isTiled() and !t.maximized and !t.fullscreen) {
        for (s.stack.items) |w| {
            w.maximized = false;
            w.fullscreen = false;
        }
    };
    if (s.top()) |t| s.tiles.activate(t);
    s.tiles.layout(a.inset(gap), gap);
    const coming = for (s.stack.items) |w| {
        if (w.wait_until != 0 and w.isTiled()) break true;
    } else false;
    for (s.stack.items) |w| {
        if (w.minimized) continue;
        const tiled = s.tiles.find(w);
        if (w.fullscreen and w != s.top()) if (s.top()) |t| if (t.maximized or t.fullscreen) {
            w.visible = false;
            continue;
        };
        w.visible = tiled == null or w.maximized or w.fullscreen or tiled.?.kind.leaf.active() == w or faceOf(&tiled.?.kind.leaf) == w;
        if (w.fullscreen) {
            if (!w.told_full or w.full_on != o) {
                w.obj.informFullscreen();
                w.obj.fullscreen(o.obj);
                w.told_full = true;
                w.full_on = o;
                w.proposed = null;
            }
            w.rect = o.rect;
            continue;
        }
        if (w.told_full) {
            w.obj.informNotFullscreen();
            w.obj.exitFullscreen();
            w.told_full = false;
            w.full_on = null;
        }
        if (w.maximized != w.told_max) {
            w.told_max = w.maximized;
            if (w.maximized) w.obj.informMaximized() else w.obj.informUnmaximized();
        }
        if (w.told_tiled != (tiled != null)) {
            w.told_tiled = tiled != null;
            w.obj.setTiled(if (tiled != null) .{ .top = true, .bottom = true, .left = true, .right = true } else .{});
        }
        if (w.maximized) {
            w.rect = a;
            const r = w.inside(a, 0);
            propose(w, r.w, r.h);
        } else if (tiled) |n| {
            if (coming and w.ready == .yes and w.proposed != null) continue;
            w.rect = n.rect;
            if (n.kind.leaf.tabs) {
                w.rect.y += tab_bar;
                w.rect.h = @max(1, w.rect.h - tab_bar);
            }
            const r = w.inside(w.rect, border);
            propose(w, r.w, r.h);
        } else if (w.float_known) {
            w.rect = w.float;
            const r = w.inside(w.float, border);
            propose(w, r.w, r.h);
        } else propose(w, 0, 0);
    }
}

fn propose(w: *Window, width: i32, height: i32) void {
    if (w.proposed) |p| if (p[0] == width and p[1] == height) return;
    w.proposed = .{ width, height };
    w.obj.proposeDimensions(width, height);
}

fn render() void {
    var grip_n: usize = 0;
    glide_at = 0;
    for (outputs.items) |o| {
        const s = o.space();
        const jumped = !std.meta.eql(o.shown, o.area());
        o.shown = o.area();
        if (jumped) for (s.stack.items) |w| {
            w.at = null;
        };
        for ([_]bool{ true, false }) |low| {
            for (s.stack.items) |w| if (w.visible and (w.isTiled() and !w.maximized and !w.fullscreen) == low) show(o, w);
            if (low and drag_gaps and !locked) if (s.tiles.root) |root| layGrips(root, &grip_n) catch |err| std.log.err("grip: {}", .{err});
        }
        for (seats.items) |seat| if (seat.op) |op| if (op.kind == .move) op.win.node.placeTop();
    }
    for (windows.items) |w| if (!w.visible) {
        w.obj.hide();
        w.at = null;
        w.entering = true;
    };
    while (grips.items.len > grip_n) {
        const g = grips.pop().?;
        for (seats.items) |s| if (s.over == g) {
            s.over = null;
            if (s.op == null) point(s);
        };
        g.strip.destroy();
        gpa.destroy(g);
    }
    showAhead() catch |err| std.log.err("board: {}", .{err});
    aimAll();
}

fn layGrips(n: *tree.Tree(*Window).Node, count: *usize) !void {
    if (n.kind != .split) return;
    const k = if (kit) |*k| k else return;
    const kids = n.kind.split.kids.items;
    for (0..kids.len - 1) |i| {
        const e: tree.Tree(*Window).Edge = .{ .split = n, .at = i };
        const win, const side = e.holder();
        if (count.* == grips.items.len) {
            const g = try gpa.create(Grip);
            errdefer gpa.destroy(g);
            try grips.ensureUnusedCapacity(gpa, 1);
            g.* = .{ .strip = try .create(k, manager.?), .win = win, .side = side };
            grips.appendAssumeCapacity(g);
        }
        const g = grips.items[count.*];
        count.* += 1;
        g.win = win;
        g.side = side;
        g.strip.place(e.place(gap, @max(grab_least, gap + 2 * border)));
    }
    for (kids) |kid| try layGrips(kid, count);
}

fn showAhead() !void {
    const k = if (kit) |*k| k else return;
    const a = ahead orelse {
        if (board) |*b| b.destroy();
        board = null;
        return;
    };
    if (board == null) board = try .create(k, manager.?);
    var fill = focus_color;
    fill.a = 90;
    try board.?.update(.{ .radius = radius, .border = @max(1, border), .color = focus_color, .fill = fill, .scale = a.scale }, a.boxes[0..a.n]);
}

fn held(w: *const Window) bool {
    for (seats.items) |s| if (s.op) |op| if (op.win == w) return true;
    return false;
}

fn show(o: *Output, w: *Window) void {
    if (w.w == 0 or w.h == 0) return;
    if (w.ready != .yes) return w.obj.hide();
    if (!w.isTiled() and !w.maximized and !w.fullscreen and !held(w) and (!w.float_known or w.resized)) {
        w.resized = false;
        const a = o.area();
        const around = if (!w.float_known) a else w.float;
        const width = @min(w.w + 2 * border, a.w);
        const height = @min(w.h + 2 * border + w.barHeight(), a.h);
        const middle = !w.float_known or w.fixed or w.parent != null;
        const x = if (middle) around.x + @divTrunc(around.w - width, 2) else around.x;
        const y = if (middle) around.y + @divTrunc(around.h - height, 2) else around.y;
        w.float = .{ .x = x, .y = y, .w = width, .h = height };
        if (middle) {
            w.float.x = std.math.clamp(x, a.x, a.x + a.w - width);
            w.float.y = std.math.clamp(y, a.y, a.y + a.h - height);
        }
        w.float_known = true;
        w.rect = w.float;
        const r = w.inside(w.float, border);
        const asked = if (w.proposed) |p| p[0] == r.w and p[1] == r.h else false;
        if (!asked) {
            w.proposed = .{ w.w, w.h };
            if (r.w < w.w or r.h < w.h) manager.?.manageDirty();
        }
    }
    w.obj.show();
    const edge: i32 = if (w.maximized or w.fullscreen) 0 else border;
    const r = w.inside(glide(o, w), edge);
    w.node.setPosition(r.x, r.y);
    w.node.placeTop();
    if (w.fullscreen) {
        dropBar(w);
        return dropFrame(w);
    }
    const clip = w.isTiled() and (w.w > r.w or w.h > r.h);
    w.obj.setContentClipBox(0, 0, if (clip) r.w else 0, if (clip) r.h else 0);
    w.top = .{ r.x, r.y, if (clip) @min(w.w, r.w) else w.w };
    const bar_h = showBar(o, w, w.top[2], edge);
    const c = if (w == focused()) focus_color else border_color;
    if (kit) |*k| if (edge > 0) {
        if (w.frame == null) w.frame = frames.Frame.create(k, w.obj) catch null;
        if (w.frame) |*f| {
            w.obj.setBorders(.{}, 0, 0, 0, 0, 0);
            const width = if (clip) @min(w.w, r.w) else w.w;
            const height = if (clip) @min(w.h, r.h) else w.h;
            f.update(.{ .radius = radius, .border = edge, .color = c, .scale = @max(1, o.scale) }, width + 2 * edge, height + 2 * edge + bar_h, bar_h) catch |err| std.log.err("frame: {}", .{err});
            return;
        }
    };
    dropFrame(w);
    w.obj.setBorders(if (edge == 0) .{} else .{ .top = true, .bottom = true, .left = true, .right = true }, edge, wide(c.r, c.a), wide(c.g, c.a), wide(c.b, c.a), wide(c.a, 255));
}

fn glide(o: *Output, w: *Window) Rect {
    var r = w.rect;
    if (w.entering) {
        w.entering = false;
        const tabbed = if (w.space.tiles.find(w)) |n| n.kind.leaf.tabs else false;
        w.rising = glide_ms > 0 and w.at == null and !w.fullscreen and !tabbed;
        if (w.rising) {
            w.at = r;
            w.at.?.x += away[0];
            w.at.?.y += away[1];
            w.goal = .{};
            w.at_on = o;
        }
    }
    var may = glide_ms > 0 and w.at != null and w.at_on == o and !w.fullscreen and (w.rising or w.isTiled() and !w.maximized);
    for (seats.items) |s| if (s.op) |op| {
        if (op.kind == .resize) may = false;
        if (op.kind == .move and op.win == w and w.isTiled() and !op.still()) {
            r.x += op.dx;
            r.y += op.dy;
            w.goal = .{};
            w.since = 0;
            w.rising = false;
            w.at = r;
            w.at_on = o;
            return r;
        }
    };
    const now = nowNs();
    if (!std.meta.eql(w.goal, r)) {
        w.goal = r;
        w.from = w.at orelse r;
        w.since = if (may) now else 0;
    }
    if (!may) {
        w.since = 0;
        w.rising = false;
    }
    if (w.since != 0) {
        const slower: f32 = if (w.rising) 1.22 else 1;
        const part = @as(f32, @floatFromInt(now - w.since)) / (@as(f32, @floatFromInt(glide_ms)) * slower * std.time.ns_per_ms);
        if (part >= 1) {
            w.since = 0;
            w.rising = false;
        } else {
            const left = 1 - part;
            const done = 1 - left * left * left;
            r = .{ .x = between(w.from.x, r.x, done), .y = between(w.from.y, r.y, done), .w = between(w.from.w, r.w, done), .h = between(w.from.h, r.h, done) };
            const next = now + o.frame_ns;
            glide_at = if (glide_at == 0) next else @min(glide_at, next);
        }
    }
    w.at = r;
    w.at_on = o;
    return r;
}

fn between(a: i32, b: i32, part: f32) i32 {
    return a + @as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(b - a)) * part)));
}

fn showBar(o: *const Output, w: *Window, width: i32, edge: i32) i32 {
    const h = w.barHeight();
    if (h == 0) {
        dropBar(w);
        return 0;
    }
    if (w.bar == null) w.bar = bars.Bar.create(&kit.?, w.obj) catch return 0;
    if (w.bar.?.look != null and (locked or behindFull(w))) return h;
    var look: bars.Look = .{
        .w = width,
        .scale = @max(1, o.scale),
        .radius = @max(0, if (edge == 0) 0 else radius - edge),
        .focused = w == focused(),
        .maximized = w.maximized,
        .can_maximize = canMaximize(w),
        .can_minimize = w.parent == null,
        .ground = skinOf(w),
        .orbit = if (plain(w)) w.id else null,
        .size = bar_font,
        .generation = bar_generation,
    };
    for (seats.items) |s| if (s.on_bar == w and s.op == null) {
        look.hover = bars.buttonAt(look, s.bar_x, s.bar_y);
        look.down = s.bar_down != null and s.bar_down == look.hover;
    };
    w.bar.?.update(look, if (w.title.items.len > 0) w.title.items else w.app_id.items) catch |err| std.log.err("bar: {}", .{err});
    return h;
}

fn dropBar(w: *Window) void {
    if (w.bar) |*b| b.destroy();
    w.bar = null;
    for (seats.items) |s| if (s.on_bar == w) {
        s.on_bar = null;
    };
}

fn dropFrame(w: *Window) void {
    if (w.frame) |*f| f.destroy();
    w.frame = null;
}

fn blend(top: tokens.Rgba, under: tokens.Rgba) tokens.Rgba {
    const mix = struct {
        fn mix(a: u8, b: u8, part: u32) u8 {
            return @intCast((@as(u32, a) * part + @as(u32, b) * (255 - part)) / 255);
        }
    }.mix;
    return .{ .r = mix(top.r, under.r, top.a), .g = mix(top.g, under.g, top.a), .b = mix(top.b, under.b, top.a) };
}

fn wide(v: u8, a: u8) u32 {
    return @as(u32, @intCast(@as(u32, v) * a / 255)) * 0x01010101;
}

test {
    _ = frames;
}
