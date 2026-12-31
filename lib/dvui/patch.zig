const std = @import("std");

const Change = struct { file: []const u8, old: []const u8, new: []const u8 };

const changes = [_]Change{
    .{
        .file = "video/wayland/SDL_waylandevents.c",
        .old = "FILE_PORTAL_MIME, &length, false);",
        .new = "FILE_PORTAL_MIME, &length, true);",
    },
    .{
        .file = "video/wayland/SDL_waylandevents.c",
        .old = "data_device->mime_type, &length, false);",
        .new = "data_device->mime_type, &length, true);",
    },
    .{
        .file = "dvui.zig",
        .old = "pub fn clipGet() Rect.Physical {\n",
        .new = "pub const covers = @import(\"covers.zig\");\n\npub fn clipGet() Rect.Physical {\n",
    },
    .{
        .file = "Rect.zig",
        .old = "            path.addRect(self, corners);\n            path.build().fillConvex(opts);\n",
        .new = "            path.addRect(self, corners);\n            path.build().fillConvex(opts);\n            if (dvui.covers.heard) |f| f(self, opts.color.toColor().a);\n",
    },
    .{
        .file = "Window.zig",
        .old = "    self.positionMouseEventRemove();\n\n    self.event_num += 1;\n    try self.events.append(self.arena(), Event{\n        .num = self.event_num,\n        .target_widgetId = self.data().id,\n        .evt = .{ .window = evt },\n",
        .new = "    self.positionMouseEventRemove();\n    if (evt.action == .leave) self.mouse_pt = .{ .x = -1, .y = -1 };\n\n    self.event_num += 1;\n    try self.events.append(self.arena(), Event{\n        .num = self.event_num,\n        .target_widgetId = self.data().id,\n        .evt = .{ .window = evt },\n",
    },
    .{
        .file = "Window.zig",
        .old = "                // Put off-screen to avoid things like hover to appear stuck\n                self.mouse_pt = .{ .x = -1, .y = -1 };\n",
        .new = "",
    },
    .{
        .file = "Font.zig",
        .old = "glyph_load_flags: LoadFlags = .{ .force_autohint = true };",
        .new = "glyph_load_flags: LoadFlags = .{ .force_autohint = true, .target_light = true };",
    },
    .{
        .file = "FontCache.zig",
        .old = "const Cache = @This();\n",
        .new = "const Cache = @This();\nconst Outside = @import(\"outside.zig\");\n",
    },
    .{
        .file = "FontCache.zig",
        .old = "    glyph_info: std.AutoHashMapUnmanaged(u32, GlyphInfo) = .empty,\n",
        .new = "    glyph_info: std.AutoHashMapUnmanaged(u32, GlyphInfo) = .empty,\n    outside: Outside = .{},\n    even: ?bool = null,\n",
    },
    .{
        .file = "FontCache.zig",
        .old = "        uv: @Vector(2, f32),\n    };\n",
        .new = "        uv: @Vector(2, f32),\n        colored: bool = false,\n    };\n",
    },
    .{
        .file = "FontCache.zig",
        .old = "        self.glyph_info.deinit(gpa);\n",
        .new = "        self.glyph_info.deinit(gpa);\n        self.outside.deinit();\n",
    },
    .{
        .file = "FontCache.zig",
        .old = "            try self.loadGlyph(codepoint);\n",
        .new =
        \\            if (self.even == null) {
        \\                var wide: [2]c_long = .{ 0, 1 };
        \\                for ([_]u32{ 'i', 'M' }, &wide) |ch, *w| {
        \\                    if (c.FT_Load_Char(self.face, ch, @as(i32, @bitCast(FreeType.glyph_load_flags))) == 0) w.* = self.face.*.glyph.*.linearHoriAdvance;
        \\                }
        \\                self.even = wide[0] == wide[1];
        \\            }
        \\            const even = self.even.?;
        \\            if ((codepoint >= 0x1F000 and codepoint < 0x1FB00) or c.FT_Get_Char_Index(self.face, codepoint) == 0) if (self.outside.get(codepoint, @floatFromInt(self.face.*.size.*.metrics.y_ppem))) |g| break :blk .{
        \\                .advance = g.advance,
        \\                .leftBearing = g.left,
        \\                .topBearing = g.top,
        \\                .w = @floatFromInt(g.w),
        \\                .h = @floatFromInt(g.h),
        \\                .uv = .{ 0, 0 },
        \\                .colored = g.colored,
        \\            };
        \\            try self.loadGlyph(codepoint);
        \\
        ,
    },
    .{
        .file = "FontCache.zig",
        .old = "            if (impl == .FreeType) blk: {\n                self.loadGlyph(codepoint) catch {\n",
        .new =
        \\            if (impl == .FreeType) blk: {
        \\                if (self.outside.glyphs.get(codepoint)) |g| {
        \\                    row_height = @max(row_height, g.h);
        \\                    for (0..g.h) |row| for (0..g.w) |col| {
        \\                        const px = g.pixels[(row * g.w + col) * 4 ..][0..4];
        \\                        pixels[(@as(usize, @intCast(y)) + row + pad) * @as(usize, @trunc(s.w)) + @as(usize, @intCast(x)) + col + pad] = .{ .r = px[2], .g = px[1], .b = px[0], .a = px[3] };
        \\                    };
        \\                    break :blk;
        \\                }
        \\                self.loadGlyph(codepoint) catch {
        \\
        ,
    },
    .{
        .file = "FontCache.zig",
        .old = "            const adv = @as(f32, @floatFromInt(self.face.*.glyph.*.advance.x)) / 64.0;\n",
        .new =
        \\            const adv = if (even and self.face.*.glyph.*.linearHoriAdvance > 0) @as(f32, @floatFromInt(self.face.*.glyph.*.linearHoriAdvance)) / 65536.0 else @as(f32, @floatFromInt(self.face.*.glyph.*.advance.x)) / 64.0;
        \\
        ,
    },
    .{
        .file = "render.zig",
        .old = ".opacity(cw.alpha)) else col;\n            v.uv = gi.uv;\n",
        .new = ".opacity(cw.alpha)) else if (gi.colored) .fromColor(.{ .r = 255, .g = 255, .b = 255, .a = color.a }) else col;\n            v.uv = gi.uv;\n",
    },
    .{
        .file = "FontCache.zig",
        .old = "            const cplen = std.unicode.utf8ByteSequenceLength(text[i]) catch unreachable;\n            const codepoint = std.unicode.utf8Decode(text[i..][0..cplen]) catch unreachable;\n",
        .new = "            const cplen, const codepoint = Outside.step(text[i..]);\n",
    },
    .{
        .file = "render.zig",
        .old = "const std = @import(\"std\");\n",
        .new = "const std = @import(\"std\");\nconst Outside = @import(\"outside.zig\");\n",
    },
    .{
        .file = "render.zig",
        .old = "        var utf8it = std.unicode.Utf8View.initUnchecked(utf8_text).iterator();\n        while (utf8it.nextCodepoint()) |codepoint| {\n",
        .new = "        var at: usize = 0;\n        while (at < utf8_text.len) {\n            const step, const codepoint = Outside.step(utf8_text[at..]);\n            at += step;\n",
    },
    .{
        .file = "render.zig",
        .old = "        const cplen = std.unicode.utf8ByteSequenceLength(opts.text[i]) catch unreachable;\n        const codepoint = std.unicode.utf8Decode(opts.text[i..][0..cplen]) catch unreachable;\n",
        .new = "        const cplen, const codepoint = Outside.step(opts.text[i..]);\n",
    },
    .{
        .file = "render.zig",
        .old = "            bytes_seen += std.unicode.utf8CodepointSequenceLength(codepoint) catch unreachable;\n",
        .new = "            bytes_seen += cplen;\n",
    },
    .{
        .file = "widgets/TextEntryWidget.zig",
        .old =
        \\                            while (sel.cursor - i > 0 and self.text[sel.cursor - i] & 0xc0 == 0x80) : (i += 1) {}
        ,
        .new =
        \\                            while (sel.cursor - i > 0 and self.text[sel.cursor - i] & 0xc0 == 0x80) : (i += 1) {}
        \\                            i = @max(i, @import("../clusters.zig").before(self.text[0..sel.cursor]));
        ,
    },
    .{
        .file = "widgets/TextEntryWidget.zig",
        .old =
        \\                            const ii = std.unicode.utf8ByteSequenceLength(self.text[sel.cursor]) catch 1;
        ,
        .new =
        \\                            const ii = @max(std.unicode.utf8ByteSequenceLength(self.text[sel.cursor]) catch 1, @import("../clusters.zig").length(self.text[sel.cursor..self.len]));
        ,
    },
    .{
        .file = "widgets/TextLayoutWidget.zig",
        .old =
        \\                    cur += std.unicode.utf8ByteSequenceLength(txt[cur - start_idx]) catch 1;
        ,
        .new =
        \\                    cur += @max(std.unicode.utf8ByteSequenceLength(txt[cur - start_idx]) catch 1, @import("../clusters.zig").length(txt[cur - start_idx ..]));
        ,
    },
    .{
        .file = "widgets/TextLayoutWidget.zig",
        .old =
        \\                        // move cursor one utf8 char left
        \\                        cur -|= 1;
        ,
        .new =
        \\                        const near_end = clr.buf.len - (oldcur - cur);
        \\                        const joined = @import("../clusters.zig").before(clr.buf[near_end -| cur..near_end]);
        \\                        if (joined > 0) {
        \\                            cur -= joined;
        \\                            self.selection.moveCursor(cur, clr.select);
        \\                            clr.count += 1;
        \\                            continue;
        \\                        }
        \\                        // move cursor one utf8 char left
        \\                        cur -|= 1;
        ,
    },
    .{
        .file = "widgets/TextLayoutWidget.zig",
        .old = "        buf: [20]u8 = @splat(0), // only used when count < 0\n",
        .new = "        buf: [64]u8 = @splat(0), // only used when count < 0\n",
    },
    .{
        .file = "widgets/TextLayoutWidget.zig",
        .old = "                    .end => {\n                        self.scroll_to_cursor_next_frame = true;\n",
        .new = "                    .end => {\n                        self.selection.moveCursor(self.selection.cursor, ep.select);\n                        self.scroll_to_cursor_next_frame = true;\n",
    },
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const name = args[1];
    const cwd = std.Io.Dir.cwd();
    var text: []const u8 = try cwd.readFileAlloc(init.io, args[2], arena, .limited(1 << 22));
    for (changes) |change| {
        if (!std.mem.eql(u8, change.file, name)) continue;
        const n = std.mem.count(u8, text, change.old);
        if (n != 1) {
            std.debug.print("{s}: 変える場所が {d} か所あります。dvui と SDL のバージョンが変わっていないか見てください:\n{s}\n", .{ name, n, change.old });
            return error.Changed;
        }
        text = try std.mem.replaceOwned(u8, arena, text, change.old, change.new);
    }
    try cwd.writeFile(init.io, .{ .sub_path = args[3], .data = text });
}
