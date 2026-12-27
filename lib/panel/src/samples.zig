const plates = @import("plates.zig");

pub const Sample = struct { total: f32, plates: []const plates.Plate, want: []const [2]f32, parts: []const [2]f32 };

pub const all = [_]Sample{
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{.{ .part = .date, .length = 3, .fill = false }}, .length = 5, .fill = false },
        },
        .want = &.{.{ 0, 5 }},
        .parts = &.{.{ 1, 3 }},
    },
    .{
        .total = 12.1667,
        .plates = &.{
            .{ .parts = &.{.{ .part = .date, .length = 0.5, .fill = true }}, .length = 1, .fill = false },
            .{ .parts = &.{ .{ .part = .notes, .length = 1, .fill = false }, .{ .part = .clock, .length = 3, .fill = false }, .{ .part = .tray, .length = 3, .fill = false } }, .length = 10, .fill = true },
        },
        .want = &.{ .{ 0, 1 }, .{ 1.1667, 11 } },
        .parts = &.{ .{ 0, 1 }, .{ 2, 1 }, .{ 3, 3 }, .{ 6, 3 } },
    },
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{.{ .part = .date, .length = 0.5, .fill = false }}, .length = 6, .fill = false },
        },
        .want = &.{.{ 0, 6 }},
        .parts = &.{.{ 2.75, 0.5 }},
    },
    .{
        .total = 12.1667,
        .plates = &.{
            .{ .parts = &.{}, .length = 0.5, .fill = true },
            .{ .parts = &.{}, .length = 3, .fill = false },
            .{ .parts = &.{.{ .part = .date, .length = 3, .fill = false }}, .length = 3, .fill = false },
            .{ .parts = &.{ .{ .part = .space, .length = 2, .fill = false }, .{ .part = .notes, .length = 1, .fill = false } }, .length = 3, .fill = false },
        },
        .want = &.{ .{ 0, 2.6667 }, .{ 2.8333, 3 }, .{ 6, 3 }, .{ 9.1667, 3 } },
        .parts = &.{ .{ 0, 3 }, .{ 0, 2 }, .{ 2, 1 } },
    },
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .date, .length = 2, .fill = false }, .{ .part = .arrange, .length = 2, .fill = true } }, .length = 6, .fill = true },
            .{ .parts = &.{}, .length = 2, .fill = false },
        },
        .want = &.{ .{ 0, 20 }, .{ 20.1667, 2 } },
        .parts = &.{ .{ 0, 2 }, .{ 2, 18 } },
    },
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{}, .length = 3, .fill = true },
        },
        .want = &.{.{ 0, 22.1667 }},
        .parts = &.{},
    },
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .space, .length = 0.5, .fill = false }, .{ .part = .date, .length = 2, .fill = false }, .{ .part = .clock, .length = 0.5, .fill = true } }, .length = 3, .fill = false },
            .{ .parts = &.{.{ .part = .notes, .length = 1, .fill = true }}, .length = 4, .fill = false },
            .{ .parts = &.{ .{ .part = .arrange, .length = 2, .fill = true }, .{ .part = .launcher, .length = 1, .fill = false }, .{ .part = .tray, .length = 2, .fill = true } }, .length = 4, .fill = false },
        },
        .want = &.{ .{ 0, 3 }, .{ 3.1667, 4 }, .{ 7.3333, 4 } },
        .parts = &.{ .{ 0, 0.5 }, .{ 0.5, 2 }, .{ 2.5, 0.5 }, .{ 0, 4 }, .{ 0, 1.5 }, .{ 1.5, 1 }, .{ 2.5, 1.5 } },
    },
    .{
        .total = 12.1667,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .date, .length = 3, .fill = true }, .{ .part = .clock, .length = 2, .fill = false } }, .length = 5, .fill = true },
        },
        .want = &.{.{ 0, 12.1667 }},
        .parts = &.{ .{ 0, 10.1667 }, .{ 10.1667, 2 } },
    },
    .{
        .total = 24.5,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .notes, .length = 1, .fill = true }, .{ .part = .space, .length = 2, .fill = false }, .{ .part = .clock, .length = 3, .fill = false } }, .length = 6, .fill = true },
            .{ .parts = &.{ .{ .part = .tray, .length = 0.5, .fill = false }, .{ .part = .date, .length = 1, .fill = false } }, .length = 5, .fill = true },
            .{ .parts = &.{}, .length = 2, .fill = false },
            .{ .parts = &.{ .{ .part = .launcher, .length = 3, .fill = false }, .{ .part = .apps, .length = 1, .fill = false } }, .length = 4, .fill = false },
            .{ .parts = &.{ .{ .part = .arrange, .length = 3, .fill = false }, .{ .part = .space, .length = 3, .fill = false } }, .length = 6, .fill = false },
        },
        .want = &.{ .{ 0, 6.4545 }, .{ 6.6212, 5.3788 }, .{ 12.1667, 2 }, .{ 14.3333, 4 }, .{ 18.5, 6 } },
        .parts = &.{ .{ 0, 1.4545 }, .{ 1.4545, 2 }, .{ 3.4545, 3 }, .{ 1.9394, 0.5 }, .{ 2.4394, 1 }, .{ 0, 3 }, .{ 3, 1 }, .{ 0, 3 }, .{ 3, 3 } },
    },
    .{
        .total = 12.1667,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .notes, .length = 3, .fill = false }, .{ .part = .date, .length = 0.5, .fill = false }, .{ .part = .arrange, .length = 1, .fill = false } }, .length = 5, .fill = false },
            .{ .parts = &.{}, .length = 1, .fill = true },
        },
        .want = &.{ .{ 0, 5 }, .{ 5.1667, 7 } },
        .parts = &.{ .{ 0.25, 3 }, .{ 3.25, 0.5 }, .{ 3.75, 1 } },
    },
    .{
        .total = 12.1667,
        .plates = &.{
            .{ .parts = &.{}, .length = 0.5, .fill = true },
        },
        .want = &.{.{ 0, 12.1667 }},
        .parts = &.{},
    },
    .{
        .total = 12.1667,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .date, .length = 1, .fill = false }, .{ .part = .clock, .length = 0.5, .fill = false } }, .length = 3, .fill = true },
            .{ .parts = &.{ .{ .part = .space, .length = 2, .fill = true }, .{ .part = .space, .length = 1, .fill = false } }, .length = 5, .fill = false },
        },
        .want = &.{ .{ 0, 7 }, .{ 7.1667, 5 } },
        .parts = &.{ .{ 2.75, 1 }, .{ 3.75, 0.5 }, .{ 0, 4 }, .{ 4, 1 } },
    },
    .{
        .total = 24.5,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .date, .length = 2, .fill = true }, .{ .part = .space, .length = 3, .fill = false } }, .length = 4, .fill = false },
            .{ .parts = &.{ .{ .part = .clock, .length = 1, .fill = true }, .{ .part = .notes, .length = 3, .fill = false }, .{ .part = .arrange, .length = 1, .fill = false } }, .length = 5, .fill = true },
            .{ .parts = &.{.{ .part = .tray, .length = 2, .fill = false }}, .length = 2, .fill = false },
        },
        .want = &.{ .{ 0, 4 }, .{ 4.1667, 18.1667 }, .{ 22.5, 2 } },
        .parts = &.{ .{ 0, 1 }, .{ 1, 3 }, .{ 0, 14.1667 }, .{ 14.1667, 3 }, .{ 17.1667, 1 }, .{ 0, 2 } },
    },
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .arrange, .length = 1, .fill = false }, .{ .part = .tray, .length = 3, .fill = true } }, .length = 5, .fill = false },
            .{ .parts = &.{ .{ .part = .space, .length = 3, .fill = false }, .{ .part = .clock, .length = 3, .fill = false }, .{ .part = .space, .length = 1, .fill = false } }, .length = 10, .fill = false },
            .{ .parts = &.{ .{ .part = .date, .length = 1, .fill = false }, .{ .part = .apps, .length = 1, .fill = false } }, .length = 2, .fill = false },
            .{ .parts = &.{ .{ .part = .launcher, .length = 1, .fill = false }, .{ .part = .notes, .length = 3, .fill = false } }, .length = 4, .fill = false },
        },
        .want = &.{ .{ 0, 5 }, .{ 5.1667, 10 }, .{ 15.3333, 2 }, .{ 17.5, 4 } },
        .parts = &.{ .{ 0, 1 }, .{ 1, 4 }, .{ 1.5, 3 }, .{ 4.5, 3 }, .{ 7.5, 1 }, .{ 0, 1 }, .{ 1, 1 }, .{ 0, 1 }, .{ 1, 3 } },
    },
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{.{ .part = .space, .length = 0.5, .fill = true }}, .length = 1, .fill = true },
            .{ .parts = &.{ .{ .part = .notes, .length = 3, .fill = true }, .{ .part = .date, .length = 0.5, .fill = true } }, .length = 1, .fill = false },
        },
        .want = &.{ .{ 0, 21 }, .{ 21.1667, 1 } },
        .parts = &.{ .{ 0, 21 }, .{ 0, 0.5 }, .{ 0.5, 0.5 } },
    },
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .clock, .length = 0.5, .fill = true }, .{ .part = .notes, .length = 0.5, .fill = false } }, .length = 1, .fill = false },
            .{ .parts = &.{.{ .part = .arrange, .length = 1, .fill = true }}, .length = 1, .fill = true },
            .{ .parts = &.{.{ .part = .date, .length = 3, .fill = false }}, .length = 5, .fill = true },
        },
        .want = &.{ .{ 0, 1 }, .{ 1.1667, 3.4722 }, .{ 4.8056, 17.3611 } },
        .parts = &.{ .{ 0, 0.5 }, .{ 0.5, 0.5 }, .{ 0, 3.4722 }, .{ 7.1806, 3 } },
    },
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .notes, .length = 3, .fill = true }, .{ .part = .date, .length = 0.5, .fill = false } }, .length = 2, .fill = false },
            .{ .parts = &.{ .{ .part = .tray, .length = 3, .fill = false }, .{ .part = .apps, .length = 2, .fill = false } }, .length = 6, .fill = false },
            .{ .parts = &.{.{ .part = .arrange, .length = 1, .fill = true }}, .length = 1, .fill = false },
            .{ .parts = &.{}, .length = 0.5, .fill = false },
            .{ .parts = &.{}, .length = 1, .fill = true },
        },
        .want = &.{ .{ 0, 2 }, .{ 2.1667, 6 }, .{ 8.3333, 1 }, .{ 9.5, 0.5 }, .{ 10.1667, 12 } },
        .parts = &.{ .{ 0, 1.5 }, .{ 1.5, 0.5 }, .{ 0.5, 3 }, .{ 3.5, 2 }, .{ 0, 1 } },
    },
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{.{ .part = .clock, .length = 1, .fill = true }}, .length = 3, .fill = false },
            .{ .parts = &.{ .{ .part = .arrange, .length = 1, .fill = false }, .{ .part = .notes, .length = 1, .fill = false }, .{ .part = .launcher, .length = 1, .fill = false } }, .length = 3, .fill = false },
        },
        .want = &.{ .{ 0, 3 }, .{ 3.1667, 3 } },
        .parts = &.{ .{ 0, 3 }, .{ 0, 1 }, .{ 1, 1 }, .{ 2, 1 } },
    },
    .{
        .total = 12.1667,
        .plates = &.{
            .{ .parts = &.{}, .length = 0.5, .fill = false },
            .{ .parts = &.{ .{ .part = .clock, .length = 1, .fill = false }, .{ .part = .apps, .length = 2, .fill = false }, .{ .part = .tray, .length = 0.5, .fill = true } }, .length = 4, .fill = false },
            .{ .parts = &.{ .{ .part = .notes, .length = 0.5, .fill = true }, .{ .part = .launcher, .length = 2, .fill = false } }, .length = 3, .fill = false },
            .{ .parts = &.{}, .length = 2, .fill = true },
        },
        .want = &.{ .{ 0, 0.5 }, .{ 0.6667, 4 }, .{ 4.8333, 3 }, .{ 8, 4.1667 } },
        .parts = &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 3, 1 }, .{ 0, 1 }, .{ 1, 2 } },
    },
    .{
        .total = 24.5,
        .plates = &.{
            .{ .parts = &.{}, .length = 3, .fill = false },
        },
        .want = &.{.{ 0, 3 }},
        .parts = &.{},
    },
    .{
        .total = 24.5,
        .plates = &.{
            .{ .parts = &.{.{ .part = .clock, .length = 0.5, .fill = false }}, .length = 4, .fill = true },
            .{ .parts = &.{.{ .part = .date, .length = 1, .fill = false }}, .length = 1, .fill = false },
        },
        .want = &.{ .{ 0, 23.3333 }, .{ 23.5, 1 } },
        .parts = &.{ .{ 11.4167, 0.5 }, .{ 0, 1 } },
    },
    .{
        .total = 22.1667,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .clock, .length = 3, .fill = false }, .{ .part = .tray, .length = 1, .fill = false } }, .length = 5, .fill = false },
        },
        .want = &.{.{ 0, 5 }},
        .parts = &.{ .{ 0.5, 3 }, .{ 3.5, 1 } },
    },
    .{
        .total = 24.5,
        .plates = &.{
            .{ .parts = &.{ .{ .part = .clock, .length = 0.5, .fill = false }, .{ .part = .notes, .length = 0.5, .fill = false } }, .length = 3, .fill = false },
            .{ .parts = &.{ .{ .part = .space, .length = 0.5, .fill = false }, .{ .part = .arrange, .length = 1, .fill = true } }, .length = 2, .fill = false },
            .{ .parts = &.{ .{ .part = .tray, .length = 3, .fill = true }, .{ .part = .apps, .length = 1, .fill = false } }, .length = 4, .fill = true },
            .{ .parts = &.{ .{ .part = .date, .length = 1, .fill = false }, .{ .part = .launcher, .length = 2, .fill = false } }, .length = 6, .fill = true },
            .{ .parts = &.{}, .length = 0.5, .fill = false },
        },
        .want = &.{ .{ 0, 3 }, .{ 3.1667, 2 }, .{ 5.3333, 7.3333 }, .{ 12.8333, 11 }, .{ 24, 0.5 } },
        .parts = &.{ .{ 1, 0.5 }, .{ 1.5, 0.5 }, .{ 0, 0.5 }, .{ 0.5, 1.5 }, .{ 0, 6.3333 }, .{ 6.3333, 1 }, .{ 4, 1 }, .{ 5, 2 } },
    },
    .{
        .total = 12.1667,
        .plates = &.{
            .{ .parts = &.{}, .length = 0.5, .fill = true },
            .{ .parts = &.{ .{ .part = .clock, .length = 1, .fill = false }, .{ .part = .tray, .length = 0.5, .fill = false } }, .length = 2, .fill = false },
            .{ .parts = &.{.{ .part = .apps, .length = 2, .fill = false }}, .length = 4, .fill = false },
            .{ .parts = &.{.{ .part = .date, .length = 3, .fill = false }}, .length = 3, .fill = true },
            .{ .parts = &.{}, .length = 3, .fill = true },
        },
        .want = &.{ .{ 0, 0.625 }, .{ 0.7917, 2 }, .{ 2.9583, 4 }, .{ 7.125, 3 }, .{ 10.2917, 1.875 } },
        .parts = &.{ .{ 0.25, 1 }, .{ 1.25, 0.5 }, .{ 1, 2 }, .{ 0, 3 } },
    },
};
