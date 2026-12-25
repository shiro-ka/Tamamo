const std = @import("std");
const dvui = @import("dvui");
const vt = @import("ghostty-vt");

fn physical(code: dvui.enums.Key) vt.input.Key {
    return switch (code) {
        .zero => .digit_0,
        .one => .digit_1,
        .two => .digit_2,
        .three => .digit_3,
        .four => .digit_4,
        .five => .digit_5,
        .six => .digit_6,
        .seven => .digit_7,
        .eight => .digit_8,
        .nine => .digit_9,
        .kp_divide => .numpad_divide,
        .kp_multiply => .numpad_multiply,
        .kp_subtract => .numpad_subtract,
        .kp_add => .numpad_add,
        .kp_decimal => .numpad_decimal,
        .kp_equal => .numpad_equal,
        .kp_enter => .numpad_enter,
        .left => .arrow_left,
        .right => .arrow_right,
        .up => .arrow_up,
        .down => .arrow_down,
        .left_shift => .shift_left,
        .right_shift => .shift_right,
        .left_control => .control_left,
        .right_control => .control_right,
        .left_alt => .alt_left,
        .right_alt => .alt_right,
        .left_command => .meta_left,
        .right_command => .meta_right,
        .menu => .context_menu,
        .print => .print_screen,
        .left_bracket => .bracket_left,
        .right_bracket => .bracket_right,
        .apostrophe => .quote,
        .grave => .backquote,
        .unknown => .unidentified,
        inline else => |c| blk: {
            const name = @tagName(c);
            if (comptime name.len == 1) break :blk @field(vt.input.Key, "key_" ++ name);
            if (comptime std.mem.startsWith(u8, name, "kp_")) break :blk @field(vt.input.Key, "numpad_" ++ name[3..]);
            break :blk @field(vt.input.Key, name);
        },
    };
}

pub fn char(code: dvui.enums.Key) u8 {
    return switch (code) {
        .zero => '0',
        .one => '1',
        .two => '2',
        .three => '3',
        .four => '4',
        .five => '5',
        .six => '6',
        .seven => '7',
        .eight => '8',
        .nine => '9',
        .space => ' ',
        .minus => '-',
        .equal => '=',
        .left_bracket => '[',
        .right_bracket => ']',
        .backslash => '\\',
        .semicolon => ';',
        .apostrophe => '\'',
        .comma => ',',
        .period => '.',
        .slash => '/',
        .grave => '`',
        else => {
            const name = @tagName(code);
            return if (name.len == 1) name[0] else 0;
        },
    };
}

pub fn mods(mod: dvui.enums.Mod) vt.input.KeyMods {
    return .{ .shift = mod.shift(), .ctrl = mod.control(), .alt = mod.alt(), .super = mod.command() };
}

pub fn makesText(ke: dvui.Event.Key) bool {
    if (ke.mod.control() or ke.mod.alt() or ke.mod.command()) return false;
    if (char(ke.code) != 0) return true;
    return switch (ke.code) {
        .unknown, .kp_divide, .kp_multiply, .kp_subtract, .kp_add, .kp_decimal, .kp_equal => true,
        .kp_0, .kp_1, .kp_2, .kp_3, .kp_4, .kp_5, .kp_6, .kp_7, .kp_8, .kp_9 => true,
        else => false,
    };
}

fn plainControl(code: dvui.enums.Key, m: vt.input.KeyMods, opts: vt.input.KeyEncodeOptions) ?u8 {
    if (!m.ctrl or m.shift or m.super or opts.modify_other_keys_state_2 or opts.kitty_flags.int() != 0) return null;
    return switch (code) {
        .left_bracket => 0x1b,
        .i => '\t',
        .m => '\r',
        else => null,
    };
}

pub fn encode(writer: *std.Io.Writer, ke: dvui.Event.Key, shifted: u8, opts: vt.input.KeyEncodeOptions) !void {
    const base = char(ke.code);
    if (plainControl(ke.code, mods(ke.mod), opts)) |byte| {
        if (ke.action == .up) return;
        if (ke.mod.alt()) try writer.writeByte(0x1b);
        return writer.writeByte(byte);
    }
    var text = [1]u8{base};
    const m = mods(ke.mod);
    if (m.shift) text[0] = if (shifted != 0) shifted else std.ascii.toUpper(base);
    try vt.input.encodeKey(writer, .{
        .action = switch (ke.action) {
            .down => .press,
            .repeat => .repeat,
            .up => .release,
        },
        .key = physical(ke.code),
        .mods = m,
        .consumed_mods = .{ .shift = m.shift and base != 0 },
        .utf8 = if (base != 0) &text else "",
        .unshifted_codepoint = base,
    }, opts);
}
