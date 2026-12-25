const std = @import("std");

pub fn Field(comptime c: type) type {
    return struct {
        const Self = @This();

        buf: [512]u8 = @splat(0),
        n: usize = 0,

        pub const Did = enum { none, changed, enter, cancel };

        pub fn lockMemory(self: *Self) void {
            _ = std.os.linux.mlock(&self.buf, self.buf.len);
        }

        pub fn clear(self: *Self) void {
            std.crypto.secureZero(u8, &self.buf);
            self.n = 0;
        }

        pub fn text(self: *const Self) []const u8 {
            return self.buf[0..self.n];
        }

        pub fn count(self: *const Self) usize {
            return std.unicode.utf8CountCodepoints(self.text()) catch self.n;
        }

        pub fn press(self: *Self, k: *const c.SDL_KeyboardEvent) Did {
            switch (k.key) {
                c.SDLK_RETURN, c.SDLK_KP_ENTER => return .enter,
                c.SDLK_ESCAPE => return .cancel,
                c.SDLK_BACKSPACE => {
                    while (self.n > 0) {
                        self.n -= 1;
                        const last = self.buf[self.n];
                        self.buf[self.n] = 0;
                        if (last & 0xC0 != 0x80) break;
                    }
                    return .changed;
                },
                else => {},
            }
            if (k.mod & c.SDL_KMOD_CTRL != 0) {
                if (k.key != c.SDLK_U) return .none;
                self.clear();
                return .changed;
            }
            if (k.mod & (c.SDL_KMOD_GUI | c.SDL_KMOD_LALT) != 0) return .none;
            const ch: u32 = switch (k.key) {
                c.SDLK_KP_0 => '0',
                c.SDLK_KP_1...c.SDLK_KP_9 => '1' + (k.key - c.SDLK_KP_1),
                c.SDLK_KP_PERIOD => '.',
                c.SDLK_KP_PLUS => '+',
                c.SDLK_KP_MINUS => '-',
                c.SDLK_KP_MULTIPLY => '*',
                c.SDLK_KP_DIVIDE => '/',
                else => c.SDL_GetKeyFromScancode(k.scancode, k.mod, false),
            };
            if (ch < 0x20 or ch == 0x7f or ch >= 0x110000) return .none;
            var one: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(@intCast(ch), &one) catch return .none;
            if (self.n + len >= self.buf.len) return .none;
            @memcpy(self.buf[self.n..][0..len], one[0..len]);
            self.n += len;
            return .changed;
        }
    };
}
