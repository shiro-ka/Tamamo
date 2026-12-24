const std = @import("std");

pub const Kind = enum(u3) { plain, comment, string, number, keyword, type, call, heading };
pub const State = u8;

const in_block: State = 1;
const in_tag: State = 2;
const in_multi: State = 3;

const Shape = enum { code, markdown, markup, table };

pub const Lang = struct {
    ends: []const []const u8,
    names: []const []const u8 = &.{},
    shebang: []const []const u8 = &.{},
    shape: Shape = .code,
    line: []const []const u8 = &.{},
    block: ?[2][]const u8 = null,
    quotes: []const u8 = "\"'",
    multi: []const [2][]const u8 = &.{},
    words: []const u8 = "",
    values: []const u8 = " true false null ",
    types: []const u8 = "",
    capitals: bool = true,
    rest: ?[]const u8 = null,
    marks: []const u8 = "",
    dash: bool = false,
    between: u8 = '=',
};

const c_words = " auto break case const continue default do else enum extern for goto if inline register return sizeof static struct switch typedef union volatile while class namespace template typename using public private protected virtual override final new delete try catch throw constexpr noexcept operator friend this explicit nullptr include define ifdef ifndef endif elif pragma undef ";
const c_types = " void char short int long float double signed unsigned bool size_t ssize_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t ";
const js_words = " var let const function return if else for while do break continue switch case default new delete typeof instanceof in of class extends super this import export from as async await yield try catch finally throw static get set interface type enum implements namespace declare readonly public private protected abstract keyof satisfies ";
const sh_words = " if then else elif fi for while until do done case esac in function return exit local export readonly set shift break continue unset trap eval exec source alias echo printf read cd test ";

pub const langs = [_]Lang{
    .{ .ends = &.{ ".zig", ".zon" }, .line = &.{"//"}, .rest = "\\\\", .marks = "@", .words = " const var fn pub return if else while for switch break continue defer errdefer try catch orelse and or struct enum union error comptime inline extern export packed test unreachable async await suspend resume usingnamespace threadlocal align callconv noalias volatile linksection opaque asm nosuspend allowzero addrspace anyframe ", .types = " u8 u16 u32 u64 u128 usize i8 i16 i32 i64 i128 isize f16 f32 f64 f80 f128 bool void type anytype anyopaque anyerror noreturn comptime_int comptime_float c_int c_uint c_long c_char ", .values = " true false null undefined " },
    .{ .ends = &.{ ".c", ".h", ".cc", ".cpp", ".cxx", ".hpp", ".hh", ".ino", ".glsl", ".vert", ".frag" }, .line = &.{"//"}, .block = .{ "/*", "*/" }, .marks = "#", .words = c_words, .types = c_types, .values = " true false NULL nullptr " },
    .{ .ends = &.{ ".js", ".mjs", ".cjs", ".jsx", ".ts", ".mts", ".tsx" }, .shebang = &.{ "node", "deno", "bun" }, .line = &.{"//"}, .block = .{ "/*", "*/" }, .multi = &.{.{ "`", "`" }}, .marks = "@", .words = js_words, .types = " string number boolean any unknown never void object bigint symbol ", .values = " true false null undefined NaN Infinity " },
    .{ .ends = &.{ ".json", ".jsonc", ".webmanifest" }, .line = &.{"//"}, .block = .{ "/*", "*/" }, .quotes = "\"", .capitals = false },
    .{ .ends = &.{ ".py", ".pyi" }, .names = &.{ "SConstruct", "meson.build" }, .shebang = &.{"python"}, .line = &.{"#"}, .multi = &.{ .{ "\"\"\"", "\"\"\"" }, .{ "'''", "'''" } }, .marks = "@", .words = " and as assert async await break class continue def del elif else except finally for from global if import in is lambda match case nonlocal not or pass raise return try while with yield self ", .types = " int float str bytes bool list dict set tuple object ", .values = " True False None " },
    .{ .ends = &.{ ".sh", ".bash", ".zsh", ".profile", ".bashrc" }, .names = &.{ ".bashrc", ".profile", ".bash_profile", "PKGBUILD" }, .shebang = &.{ "sh", "bash", "zsh", "dash" }, .line = &.{"#"}, .marks = "$", .dash = true, .capitals = false, .words = sh_words, .values = " true false " },
    .{ .ends = &.{".fish"}, .shebang = &.{"fish"}, .line = &.{"#"}, .marks = "$", .dash = true, .capitals = false, .words = " if else end for while in function return switch case begin and or not set break continue echo cd test source status " },
    .{ .ends = &.{".rs"}, .line = &.{"//"}, .block = .{ "/*", "*/" }, .quotes = "\"", .marks = "#", .words = " as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type unsafe use where while ", .types = " u8 u16 u32 u64 u128 usize i8 i16 i32 i64 i128 isize f32 f64 bool char str String Vec Option Result Box ", .values = " true false None Some Ok Err " },
    .{ .ends = &.{".go"}, .names = &.{"go.mod"}, .line = &.{"//"}, .block = .{ "/*", "*/" }, .multi = &.{.{ "`", "`" }}, .words = " break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var module require ", .types = " bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr any ", .values = " true false nil iota " },
    .{ .ends = &.{ ".java", ".kt", ".kts", ".cs", ".swift", ".dart" }, .line = &.{"//"}, .block = .{ "/*", "*/" }, .multi = &.{.{ "\"\"\"", "\"\"\"" }}, .marks = "@#", .words = " abstract as async await break case catch class companion const constructor continue data default defer do else enum extends extension final finally for foreach fun func guard if implements import in init inline instanceof interface internal is let namespace new object open operator out override package private protected protocol public return sealed static struct super suspend switch this throw throws try typealias using val var virtual when where while ", .types = " void boolean bool byte char short int long float double string String Int Long Float Double Boolean Any Unit ", .values = " true false null nil " },
    .{ .ends = &.{".lua"}, .line = &.{"--"}, .block = .{ "--[[", "]]" }, .multi = &.{.{ "[[", "]]" }}, .words = " and break do else elseif end for function goto if in local not or repeat return then until while ", .values = " true false nil " },
    .{ .ends = &.{ ".rb", ".gemspec" }, .names = &.{ "Gemfile", "Rakefile" }, .shebang = &.{"ruby"}, .line = &.{"#"}, .marks = "@:", .words = " alias and begin break case class def defined do else elsif end ensure for if in module next not or redo require rescue retry return self super then undef unless until when while yield " },
    .{ .ends = &.{".php"}, .line = &.{ "//", "#" }, .block = .{ "/*", "*/" }, .marks = "$", .words = js_words ++ "echo foreach elseif endif use require include array isset unset global " },
    .{ .ends = &.{".sql"}, .line = &.{"--"}, .block = .{ "/*", "*/" }, .capitals = false, .words = " select from where insert into values update set delete create table index view drop alter add column primary key foreign references unique not and or in is as on join left right inner outer group by order having limit offset union all distinct case when then else end begin commit rollback if exists default SELECT FROM WHERE INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE INDEX VIEW DROP ALTER ADD COLUMN PRIMARY KEY FOREIGN REFERENCES UNIQUE NOT AND OR IN IS AS ON JOIN LEFT RIGHT INNER OUTER GROUP BY ORDER HAVING LIMIT OFFSET UNION ALL DISTINCT CASE WHEN THEN ELSE END BEGIN COMMIT ROLLBACK IF EXISTS DEFAULT ", .types = " integer text real blob boolean timestamp INTEGER TEXT REAL BLOB BOOLEAN TIMESTAMP ", .values = " true false null TRUE FALSE NULL " },
    .{ .ends = &.{ ".css", ".scss", ".less" }, .block = .{ "/*", "*/" }, .marks = "@#", .dash = true, .capitals = false, .words = " important ", .values = " none auto inherit initial unset currentColor transparent " },
    .{ .ends = &.{ ".html", ".htm", ".xml", ".svg", ".xhtml", ".vue", ".svelte", ".ui", ".qrc", ".plist" }, .shape = .markup, .block = .{ "<!--", "-->" } },
    .{ .ends = &.{ ".md", ".markdown" }, .shape = .markdown },
    .{ .ends = &.{ ".toml", ".ini", ".conf", ".cfg", ".desktop", ".service", ".socket", ".timer", ".target", ".properties", ".env", ".repo", ".rules", ".gitconfig" }, .names = &.{ ".gitconfig", ".editorconfig", ".npmrc", "kdeglobals" }, .shape = .table, .line = &.{ "#", ";" }, .multi = &.{ .{ "\"\"\"", "\"\"\"" }, .{ "'''", "'''" } }, .capitals = false },
    .{ .ends = &.{ ".yml", ".yaml" }, .shape = .table, .between = ':', .line = &.{"#"}, .dash = true, .capitals = false, .values = " true false null yes no on off " },
    .{ .ends = &.{ ".mk", ".cmake", ".just" }, .names = &.{ "Makefile", "makefile", "CMakeLists.txt", "Justfile", "justfile", "Containerfile", "Dockerfile" }, .line = &.{"#"}, .marks = "$", .dash = true, .capitals = false, .words = sh_words ++ "FROM RUN COPY ADD ENV ARG WORKDIR USER CMD ENTRYPOINT LABEL EXPOSE VOLUME AS SHELL ifeq ifneq ifdef else endif include define endef set add_executable target_link_libraries project find_package " },
};

fn listed(list: []const u8, word: []const u8) bool {
    if (word.len == 0 or list.len == 0) return false;
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, list, from, word)) |i| : (from = i + 1) {
        if (i > 0 and list[i - 1] == ' ' and i + word.len < list.len and list[i + word.len] == ' ') return true;
    }
    return false;
}

pub fn of(path: []const u8, first: []const u8) ?*const Lang {
    const name = std.fs.path.basename(path);
    for (&langs) |*l| {
        for (l.names) |n| if (std.mem.eql(u8, n, name)) return l;
    }
    for (&langs) |*l| {
        for (l.ends) |e| if (name.len > e.len and std.ascii.endsWithIgnoreCase(name, e)) return l;
    }
    if (std.mem.startsWith(u8, first, "#!")) {
        var parts = std.mem.tokenizeAny(u8, first[2..], " /\t\r");
        var last: []const u8 = "";
        while (parts.next()) |p| {
            if (p[0] == '-') continue;
            last = std.mem.trimEnd(u8, p, "0123456789.");
            for (&langs) |*l| for (l.shebang) |s| if (std.mem.eql(u8, s, last) and !std.mem.eql(u8, last, "env")) return l;
        }
    }
    if (std.mem.startsWith(u8, first, "<?xml") or std.ascii.startsWithIgnoreCase(first, "<!doctype")) return of("x.xml", "");
    return null;
}

const Pen = struct {
    out: ?[]Kind,

    fn mark(self: Pen, from: usize, to: usize, kind: Kind) void {
        const o = self.out orelse return;
        if (from < to) @memset(o[from..@min(to, o.len)], kind);
    }
};

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

pub fn scan(l: *const Lang, line: []const u8, before: State, out: ?[]Kind) State {
    const pen: Pen = .{ .out = out };
    pen.mark(0, line.len, .plain);
    return switch (l.shape) {
        .code => code(l, line, 0, before, pen),
        .markdown => markdown(line, before, pen),
        .markup => markup(l, line, before, pen),
        .table => table(l, line, before, pen),
    };
}

fn code(l: *const Lang, line: []const u8, from: usize, before: State, pen: Pen) State {
    var i = from;
    var state = before;
    if (state == in_block) {
        const end = l.block.?[1];
        const at = std.mem.indexOfPos(u8, line, i, end) orelse {
            pen.mark(i, line.len, .comment);
            return in_block;
        };
        pen.mark(i, at + end.len, .comment);
        i = at + end.len;
        state = 0;
    } else if (state >= in_multi and state - in_multi < l.multi.len) {
        i = closeMulti(l, line, i, state, pen) orelse return state;
        state = 0;
    } else state = 0;
    while (i < line.len) {
        const c = line[i];
        if (l.rest) |r| if (std.mem.startsWith(u8, line[i..], r)) {
            pen.mark(i, line.len, .string);
            return 0;
        };
        if (l.block) |b| if (std.mem.startsWith(u8, line[i..], b[0])) {
            const at = std.mem.indexOfPos(u8, line, i + b[0].len, b[1]) orelse {
                pen.mark(i, line.len, .comment);
                return in_block;
            };
            pen.mark(i, at + b[1].len, .comment);
            i = at + b[1].len;
            continue;
        };
        if (startsAny(l.line, line[i..]) and (line[i] != '#' or i == 0 or std.ascii.isWhitespace(line[i - 1]) or !l.dash)) {
            pen.mark(i, line.len, .comment);
            return 0;
        }
        const multi = for (l.multi, 0..) |m, k| {
            if (std.mem.startsWith(u8, line[i..], m[0])) break k;
        } else null;
        if (multi) |k| {
            const open = l.multi[k][0].len;
            pen.mark(i, i + open, .string);
            i = closeMulti(l, line, i + open, in_multi + @as(State, @intCast(k)), pen) orelse return in_multi + @as(State, @intCast(k));
            continue;
        }
        if (std.mem.indexOfScalar(u8, l.quotes, c) != null) {
            const end = quoted(line, i);
            var next = end;
            while (next < line.len and line[next] == ' ') next += 1;
            const is_key = next < line.len and line[next] == ':' and std.mem.eql(u8, l.ends[0], ".json");
            pen.mark(i, end, if (is_key) .call else .string);
            i = end;
            continue;
        }
        if (std.ascii.isDigit(c)) {
            const start = i;
            while (i < line.len and (isWord(line[i]) or line[i] == '.' and i + 1 < line.len and std.ascii.isDigit(line[i + 1]))) i += 1;
            pen.mark(start, i, .number);
            continue;
        }
        if (std.mem.indexOfScalar(u8, l.marks, c) != null and i + 1 < line.len and (isWord(line[i + 1]) or c == '$' and line[i + 1] == '{')) {
            const start = i;
            i += 1;
            if (line[i] == '{') i = (std.mem.indexOfScalarPos(u8, line, i, '}') orelse line.len - 1) + 1 else while (i < line.len and (isWord(line[i]) or l.dash and c != '$' and line[i] == '-')) i += 1;
            pen.mark(start, i, if (c == '$') .type else .keyword);
            continue;
        }
        if (!isWord(c)) {
            i += 1;
            continue;
        }
        const start = i;
        while (i < line.len and (isWord(line[i]) or l.dash and line[i] == '-')) i += 1;
        if (pen.out == null) continue;
        const word = line[start..i];
        const kind: Kind = if (start > 0 and line[start - 1] == '.' and !(i < line.len and line[i] == '('))
            .plain
        else if (listed(l.words, word))
            .keyword
        else if (listed(l.values, word))
            .number
        else if (listed(l.types, word))
            .type
        else if (i < line.len and line[i] == '(')
            .call
        else if (l.capitals and std.ascii.isUpper(word[0]) and word.len > 1 and hasLower(word))
            .type
        else
            .plain;
        pen.mark(start, i, kind);
    }
    return 0;
}

fn hasLower(word: []const u8) bool {
    for (word) |c| if (std.ascii.isLower(c)) return true;
    return false;
}

fn startsAny(list: []const []const u8, text: []const u8) bool {
    for (list) |x| if (std.mem.startsWith(u8, text, x)) return true;
    return false;
}

fn closeMulti(l: *const Lang, line: []const u8, from: usize, state: State, pen: Pen) ?usize {
    const end = l.multi[state - in_multi][1];
    var i = from;
    while (i < line.len) : (i += 1) {
        if (line[i] == '\\') {
            i += 1;
            continue;
        }
        if (std.mem.startsWith(u8, line[i..], end)) {
            pen.mark(from, i + end.len, .string);
            return i + end.len;
        }
    }
    pen.mark(from, line.len, .string);
    return null;
}

fn quoted(line: []const u8, from: usize) usize {
    var i = from + 1;
    while (i < line.len) : (i += 1) {
        if (line[i] == '\\') {
            i += 1;
            continue;
        }
        if (line[i] == line[from]) return i + 1;
    }
    return line.len;
}

fn markdown(line: []const u8, before: State, pen: Pen) State {
    const text = std.mem.trimStart(u8, line, " ");
    const fence = std.mem.startsWith(u8, text, "```") or std.mem.startsWith(u8, text, "~~~");
    if (before == in_block or fence) {
        pen.mark(0, line.len, .string);
        return if ((before == in_block) != fence) in_block else 0;
    }
    if (text.len > 0 and text[0] == '#') {
        const n = std.mem.indexOfNone(u8, text, "#") orelse text.len;
        if (n <= 6 and (n == text.len or text[n] == ' ')) {
            pen.mark(0, line.len, .heading);
            return 0;
        }
    }
    if (text.len > 0 and text[0] == '>') {
        pen.mark(0, line.len, .comment);
        return 0;
    }
    var i: usize = line.len - text.len;
    if (text.len > 1 and std.mem.indexOfScalar(u8, "-*+", text[0]) != null and text[1] == ' ') {
        pen.mark(i, i + 1, .keyword);
        i += 1;
    }
    while (i < line.len) {
        const c = line[i];
        if (c == '\\') {
            i += 2;
            continue;
        }
        if (c == '`') {
            const end = (std.mem.indexOfScalarPos(u8, line, i + 1, '`') orelse line.len - 1) + 1;
            pen.mark(i, end, .string);
            i = end;
            continue;
        }
        if (std.mem.startsWith(u8, line[i..], "**")) if (std.mem.indexOfPos(u8, line, i + 2, "**")) |at| {
            pen.mark(i, at + 2, .type);
            i = at + 2;
            continue;
        };
        if (c == '[') if (std.mem.indexOfPos(u8, line, i, "](")) |mid| if (std.mem.indexOfScalarPos(u8, line, mid, ')')) |end| {
            pen.mark(i, mid + 1, .call);
            pen.mark(mid + 1, end + 1, .comment);
            i = end + 1;
            continue;
        };
        if (std.mem.startsWith(u8, line[i..], "https://") or std.mem.startsWith(u8, line[i..], "http://")) {
            const end = std.mem.indexOfAnyPos(u8, line, i, " \t)>") orelse line.len;
            pen.mark(i, end, .call);
            i = end;
            continue;
        }
        i += 1;
    }
    return 0;
}

fn markup(l: *const Lang, line: []const u8, before: State, pen: Pen) State {
    var i: usize = 0;
    var state = before;
    while (i < line.len) {
        if (state == in_block) {
            const at = std.mem.indexOfPos(u8, line, i, l.block.?[1]) orelse {
                pen.mark(i, line.len, .comment);
                return in_block;
            };
            pen.mark(i, at + 3, .comment);
            i = at + 3;
            state = 0;
        } else if (state == in_tag) {
            const c = line[i];
            if (c == '>') {
                pen.mark(i, i + 1, .keyword);
                state = 0;
                i += 1;
            } else if (c == '"' or c == '\'') {
                const end = (std.mem.indexOfScalarPos(u8, line, i + 1, c) orelse line.len - 1) + 1;
                pen.mark(i, end, .string);
                i = end;
            } else if (isWord(c)) {
                const start = i;
                while (i < line.len and (isWord(line[i]) or line[i] == '-' or line[i] == ':')) i += 1;
                pen.mark(start, i, .type);
            } else i += 1;
        } else if (std.mem.startsWith(u8, line[i..], l.block.?[0])) {
            state = in_block;
        } else if (line[i] == '<' and i + 1 < line.len and (std.ascii.isAlphabetic(line[i + 1]) or std.mem.indexOfScalar(u8, "/!?", line[i + 1]) != null)) {
            const start = i;
            i += 2;
            while (i < line.len and (isWord(line[i]) or line[i] == '-' or line[i] == ':')) i += 1;
            pen.mark(start, i, .keyword);
            state = in_tag;
        } else if (line[i] == '&') {
            const end = std.mem.indexOfScalarPos(u8, line, i, ';') orelse i;
            if (end > i and end - i < 12) pen.mark(i, end + 1, .number);
            i = @max(end, i) + 1;
        } else i += 1;
    }
    return state;
}

fn table(l: *const Lang, line: []const u8, before: State, pen: Pen) State {
    if (before >= in_multi) return code(l, line, 0, before, pen);
    const text = std.mem.trimStart(u8, line, " \t");
    var i = line.len - text.len;
    if (text.len == 0) return 0;
    if (startsAny(l.line, text)) {
        pen.mark(0, line.len, .comment);
        return 0;
    }
    if (l.between == '=' and text[0] == '[') {
        pen.mark(i, line.len, .heading);
        return 0;
    }
    if (l.between == ':') while (i + 1 < line.len and line[i] == '-' and line[i + 1] == ' ') {
        pen.mark(i, i + 1, .keyword);
        i += 2;
    };
    if (std.mem.indexOfScalarPos(u8, line, i, l.between)) |at| {
        const key = line[i..at];
        const ok = std.mem.indexOfAny(u8, key, "\"'{#") == null and (l.between == '=' or at + 1 == line.len or line[at + 1] == ' ');
        if (ok) {
            pen.mark(i, at, .call);
            i = at + 1;
        }
    }
    return code(l, line, i, 0, pen);
}

fn show(name: []const u8, before: State, text: []const u8, want: []const u8, after: State) !void {
    var buf: [256]Kind = undefined;
    const l = of(name, "") orelse return error.NoLang;
    const state = scan(l, text, before, buf[0..text.len]);
    var got: [256]u8 = undefined;
    for (buf[0..text.len], 0..) |k, i| got[i] = switch (k) {
        .plain => '.',
        .comment => '#',
        .string => 's',
        .number => 'n',
        .keyword => 'k',
        .type => 't',
        .call => 'c',
        .heading => 'h',
    };
    try std.testing.expectEqualStrings(want, got[0..text.len]);
    try std.testing.expectEqual(after, state);
}

test "code" {
    try show("a.zig", 0, "const x: u8 = 0x1f; // hi", "kkkkk....tt...nnnn..#####", 0);
    try show("a.zig", 0, "try f(\"a\\\"b\", .on);", "kkk.c.ssssss.......", 0);
    try show("a.c", 0, "int a; /* b", "ttt....####", in_block);
    try show("a.c", in_block, "b */ return 1;", "####.kkkkkk.n.", 0);
    try show("a.js", 0, "f(`a ${b}", "c.sssssss", in_multi);
    try show("a.js", in_multi, "x`; new Map()", "ss..kkk.ccc..", 0);
    try show("a.py", 0, "\"\"\"doc", "ssssss", in_multi);
    try show("a.sh", 0, "echo $HOME a#b # c", "kkkk.ttttt.....###", 0);
}

test "documents and tables" {
    try show("a.md", 0, "# 題", "hhhhh", 0);
    try show("a.md", 0, "- `x` **y**", "k.sss.ttttt", 0);
    try show("a.md", 0, "```zig", "ssssss", in_block);
    try show("a.md", in_block, "```", "sss", 0);
    try show("a.html", 0, "<a href=\"x\">b</a>", "kk.tttt.sssk.kkkk", 0);
    try show("a.toml", 0, "a = \"b\" # c", "cc..sss.###", 0);
    try show("a.yml", 0, "- on: true", "k.cc..nnnn", 0);
    try show("a.json", 0, "{\"a\": \"b\"}", ".ccc..sss.", 0);
}

test "names and first lines" {
    try std.testing.expect(of("x/Makefile", "") != null);
    try std.testing.expect(of("run", "#!/usr/bin/env python3") == of("a.py", ""));
    try std.testing.expect(of("run", "#!/bin/sh") == of("a.sh", ""));
    try std.testing.expect(of("memo.txt", "hello") == null);
}

test "every length of every language ends" {
    const text = "a \"b' `c` /* <x y=\"z\" ${q -- [[ \\ \\\\ # & ; ''' 9.9. **";
    for (&langs) |*l| for (0..text.len + 1) |n| for (0..6) |s| {
        var buf: [128]Kind = undefined;
        const state: State = if (s == in_block and l.block == null and l.shape != .markdown) 0 else @intCast(s);
        _ = scan(l, text[0..n], state, buf[0..n]);
        _ = scan(l, text[n..], state, buf[0 .. text.len - n]);
    };
}
