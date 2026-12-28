const dvui = @import("dvui.zig");

pub var heard: ?*const fn (dvui.Rect.Physical, u8) void = null;
