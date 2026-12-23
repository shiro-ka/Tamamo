const std = @import("std");

pub const Vertex = extern struct { pos: [3]f32, col: [3]f32 };

const Node = struct {
    mesh: ?usize = null,
    children: []const usize = &.{},
    translation: ?[3]f32 = null,
    rotation: ?[4]f32 = null,
    scale: ?[3]f32 = null,
    matrix: ?[16]f32 = null,
};

const Primitive = struct {
    attributes: struct { POSITION: ?usize = null, COLOR_0: ?usize = null },
    indices: ?usize = null,
    material: ?usize = null,
    mode: u32 = 4,
};

const Accessor = struct {
    bufferView: ?usize = null,
    byteOffset: usize = 0,
    componentType: u32,
    normalized: bool = false,
    count: usize,
    type: []const u8,
};

const BufferView = struct {
    buffer: usize = 0,
    byteOffset: usize = 0,
    byteLength: usize,
    byteStride: ?usize = null,
};

const Material = struct {
    pbrMetallicRoughness: ?struct { baseColorFactor: ?[4]f32 = null } = null,
};

const Doc = struct {
    scene: ?usize = null,
    scenes: []const struct { nodes: []const usize = &.{} } = &.{},
    nodes: []const Node = &.{},
    meshes: []const struct { primitives: []const Primitive } = &.{},
    accessors: []const Accessor = &.{},
    bufferViews: []const BufferView = &.{},
    materials: []const Material = &.{},
};

pub const Error = error{ NotGlb, BadGlb, Unsupported, OutOfMemory };

const Mat4 = [16]f32;
const identity: Mat4 = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };

fn mul(a: Mat4, b: Mat4) Mat4 {
    var r: Mat4 = undefined;
    for (0..4) |col| {
        for (0..4) |row| {
            var sum: f32 = 0;
            for (0..4) |k| sum += a[k * 4 + row] * b[col * 4 + k];
            r[col * 4 + row] = sum;
        }
    }
    return r;
}

fn nodeMatrix(n: Node) Mat4 {
    if (n.matrix) |m| return m;
    const t = n.translation orelse [3]f32{ 0, 0, 0 };
    const q = n.rotation orelse [4]f32{ 0, 0, 0, 1 };
    const s = n.scale orelse [3]f32{ 1, 1, 1 };
    const x = q[0];
    const y = q[1];
    const z = q[2];
    const w = q[3];
    return .{
        (1 - 2 * (y * y + z * z)) * s[0], (2 * (x * y + z * w)) * s[0],     (2 * (x * z - y * w)) * s[0],     0,
        (2 * (x * y - z * w)) * s[1],     (1 - 2 * (x * x + z * z)) * s[1], (2 * (y * z + x * w)) * s[1],     0,
        (2 * (x * z + y * w)) * s[2],     (2 * (y * z - x * w)) * s[2],     (1 - 2 * (x * x + y * y)) * s[2], 0,
        t[0],                             t[1],                             t[2],                             1,
    };
}

fn transform(m: Mat4, p: [3]f32) [3]f32 {
    return .{
        m[0] * p[0] + m[4] * p[1] + m[8] * p[2] + m[12],
        m[1] * p[0] + m[5] * p[1] + m[9] * p[2] + m[13],
        m[2] * p[0] + m[6] * p[1] + m[10] * p[2] + m[14],
    };
}

fn components(kind: []const u8) ?usize {
    const table = .{ .{ "SCALAR", 1 }, .{ "VEC2", 2 }, .{ "VEC3", 3 }, .{ "VEC4", 4 } };
    inline for (table) |entry| {
        if (std.mem.eql(u8, kind, entry[0])) return entry[1];
    }
    return null;
}

fn componentSize(ct: u32) ?usize {
    return switch (ct) {
        5120, 5121 => 1,
        5122, 5123 => 2,
        5125, 5126 => 4,
        else => null,
    };
}

const Reader = struct {
    doc: Doc,
    bin: []const u8,

    fn read(self: Reader, acc_index: usize, i: usize, comp: usize) Error!f32 {
        if (acc_index >= self.doc.accessors.len) return error.BadGlb;
        const acc = self.doc.accessors[acc_index];
        const view_index = acc.bufferView orelse return error.Unsupported;
        if (view_index >= self.doc.bufferViews.len) return error.BadGlb;
        const view = self.doc.bufferViews[view_index];
        const n = components(acc.type) orelse return error.Unsupported;
        const size = componentSize(acc.componentType) orelse return error.Unsupported;
        const stride = view.byteStride orelse n * size;
        const at = view.byteOffset + acc.byteOffset + i * stride + comp * size;
        if (at + size > self.bin.len or at + size > view.byteOffset + view.byteLength) return error.BadGlb;
        const b = self.bin[at..][0..size];
        return switch (acc.componentType) {
            5126 => @bitCast(std.mem.readInt(u32, b[0..4], .little)),
            5125 => @floatFromInt(std.mem.readInt(u32, b[0..4], .little)),
            5123 => blk: {
                const v: f32 = @floatFromInt(std.mem.readInt(u16, b[0..2], .little));
                break :blk if (acc.normalized) v / 65535.0 else v;
            },
            5121 => blk: {
                const v: f32 = @floatFromInt(b[0]);
                break :blk if (acc.normalized) v / 255.0 else v;
            },
            else => error.Unsupported,
        };
    }

    fn count(self: Reader, acc_index: usize) Error!usize {
        if (acc_index >= self.doc.accessors.len) return error.BadGlb;
        return self.doc.accessors[acc_index].count;
    }
};

fn toSrgb(v: f32) f32 {
    return std.math.pow(f32, std.math.clamp(v, 0.0, 1.0), 1.0 / 2.2);
}

fn addNode(r: Reader, gpa: std.mem.Allocator, out: *std.ArrayList(Vertex), node_index: usize, parent: Mat4, depth: usize) Error!void {
    if (node_index >= r.doc.nodes.len or depth > 64) return error.BadGlb;
    const node = r.doc.nodes[node_index];
    const m = mul(parent, nodeMatrix(node));
    if (node.mesh) |mesh_index| {
        if (mesh_index >= r.doc.meshes.len) return error.BadGlb;
        for (r.doc.meshes[mesh_index].primitives) |prim| {
            if (prim.mode != 4) continue;
            const pos_acc = prim.attributes.POSITION orelse continue;
            var base = [3]f32{ 0.8, 0.8, 0.8 };
            if (prim.material) |mi| {
                if (mi < r.doc.materials.len) {
                    if (r.doc.materials[mi].pbrMetallicRoughness) |pbr| {
                        if (pbr.baseColorFactor) |f| base = .{ f[0], f[1], f[2] };
                    }
                }
            }
            const n = if (prim.indices) |ia| try r.count(ia) else try r.count(pos_acc);
            try out.ensureUnusedCapacity(gpa, n);
            for (0..n) |k| {
                const vi: usize = if (prim.indices) |ia| @intFromFloat(try r.read(ia, k, 0)) else k;
                const p = transform(m, .{ try r.read(pos_acc, vi, 0), try r.read(pos_acc, vi, 1), try r.read(pos_acc, vi, 2) });
                var col = base;
                if (prim.attributes.COLOR_0) |ca| {
                    for (0..3) |ci| col[ci] *= try r.read(ca, vi, ci);
                }
                out.appendAssumeCapacity(.{ .pos = p, .col = .{ toSrgb(col[0]), toSrgb(col[1]), toSrgb(col[2]) } });
            }
        }
    }
    for (node.children) |child| try addNode(r, gpa, out, child, m, depth + 1);
}

fn normalize(verts: []Vertex) void {
    if (verts.len == 0) return;
    var lo = verts[0].pos;
    var hi = verts[0].pos;
    for (verts) |v| {
        for (0..3) |i| {
            lo[i] = @min(lo[i], v.pos[i]);
            hi[i] = @max(hi[i], v.pos[i]);
        }
    }
    const length = hi[0] - lo[0];
    const scale: f32 = if (length > 0) 1.0 / length else 1.0;
    for (verts) |*v| {
        for (0..3) |i| v.pos[i] = (v.pos[i] - (lo[i] + hi[i]) / 2.0) * scale;
    }
}

pub fn load(gpa: std.mem.Allocator, bytes: []const u8) Error![]Vertex {
    if (bytes.len < 20 or !std.mem.eql(u8, bytes[0..4], "glTF")) return error.NotGlb;
    if (std.mem.readInt(u32, bytes[4..8], .little) != 2) return error.Unsupported;
    const json_len = std.mem.readInt(u32, bytes[12..16], .little);
    if (!std.mem.eql(u8, bytes[16..20], "JSON") or 20 + json_len > bytes.len) return error.BadGlb;
    const json = bytes[20..][0..json_len];
    var bin: []const u8 = &.{};
    const bin_at = 20 + json_len;
    if (bin_at + 8 <= bytes.len and std.mem.eql(u8, bytes[bin_at + 4 ..][0..4], "BIN\x00")) {
        const bin_len = std.mem.readInt(u32, bytes[bin_at..][0..4], .little);
        if (bin_at + 8 + bin_len > bytes.len) return error.BadGlb;
        bin = bytes[bin_at + 8 ..][0..bin_len];
    }

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const doc = std.json.parseFromSliceLeaky(Doc, arena_state.allocator(), json, .{ .ignore_unknown_fields = true }) catch return error.BadGlb;
    const r: Reader = .{ .doc = doc, .bin = bin };

    var out: std.ArrayList(Vertex) = .empty;
    errdefer out.deinit(gpa);
    if (doc.scenes.len > 0) {
        const si = doc.scene orelse 0;
        if (si >= doc.scenes.len) return error.BadGlb;
        for (doc.scenes[si].nodes) |ni| try addNode(r, gpa, &out, ni, identity, 0);
    } else {
        for (0..doc.nodes.len) |ni| try addNode(r, gpa, &out, ni, identity, 0);
    }
    normalize(out.items);
    return out.toOwnedSlice(gpa);
}

test "箱の魚を読む" {
    const bytes = @embedFile("testdata/box-fish.glb");
    const verts = try load(std.testing.allocator, bytes);
    defer std.testing.allocator.free(verts);
    try std.testing.expectEqual(@as(usize, 36 + 3), verts.len);
    var lo: f32 = 1;
    var hi: f32 = -1;
    for (verts) |v| {
        lo = @min(lo, v.pos[0]);
        hi = @max(hi, v.pos[0]);
    }
    try std.testing.expectApproxEqAbs(@as(f32, -0.5), lo, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), hi, 1e-5);
    try std.testing.expect(verts[0].col[0] > verts[0].col[1]);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), verts[36].col[1], 1e-5);
}

test "glTF でないものは断る" {
    try std.testing.expectError(error.NotGlb, load(std.testing.allocator, "hello world, not a glb"));
}
