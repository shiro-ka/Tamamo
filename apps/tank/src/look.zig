const std = @import("std");
const desktop = @import("tamamo_desktop");

pub const Name = @FieldType(desktop.Tank, "look");

pub const Look = struct {
    solid: [:0]const u8,
    back: ?[:0]const u8 = null,
    dots: u32 = 0,
    depth: f32 = 1,
};

pub fn of(name: Name) Look {
    return switch (name) {
        .plain => .{ .solid = plain },
        .glow => .{ .solid = glow, .back = shafts, .dots = 260, .depth = 0.4 },
    };
}

pub const vertex =
    \\#version 300 es
    \\layout(location = 0) in vec3 a_pos;
    \\layout(location = 1) in vec3 a_col;
    \\uniform mat4 u_viewproj;
    \\uniform vec4 u_fish;
    \\uniform vec4 u_swim;
    \\uniform float u_dot;
    \\out vec3 v_col;
    \\out vec3 v_world;
    \\out vec3 v_edge;
    \\flat out float v_sand;
    \\void main() {
    \\    vec3 p = a_pos;
    \\    float t = clamp(0.5 - p.x, 0.0, 1.2);
    \\    p.z += sin(u_swim.x - p.x * 6.0) * u_swim.z * t * t;
    \\    p *= u_swim.y;
    \\    float c = cos(u_fish.w);
    \\    float s = sin(u_fish.w);
    \\    vec3 w = vec3(c * p.x - s * p.z, p.y, s * p.x + c * p.z) + u_fish.xyz;
    \\    int k = gl_VertexID % 3;
    \\    v_edge = vec3(k == 0, k == 1, k == 2);
    \\    v_sand = u_swim.w;
    \\    v_col = a_col;
    \\    v_world = w;
    \\    gl_Position = u_viewproj * vec4(w, 1.0);
    \\    gl_PointSize = u_dot / gl_Position.w;
    \\}
;

pub const back_vertex =
    \\#version 300 es
    \\uniform vec4 u_view;
    \\out vec2 v_at;
    \\void main() {
    \\    vec2 p = vec2(gl_VertexID % 2 * 4 - 1, gl_VertexID / 2 * 4 - 1);
    \\    v_at = (p * u_view.xy + u_view.zw) * 0.5 + 0.5;
    \\    gl_Position = vec4(p, 1.0, 1.0);
    \\}
;

const plain =
    \\#version 300 es
    \\precision highp float;
    \\in vec3 v_col;
    \\in vec3 v_world;
    \\uniform vec3 u_cam;
    \\uniform vec3 u_water;
    \\out vec4 o_color;
    \\void main() {
    \\    vec3 n = normalize(cross(dFdx(v_world), dFdy(v_world)));
    \\    float l = 0.45 + 0.55 * abs(dot(n, normalize(vec3(0.3, 1.0, 0.2))));
    \\    float f = clamp((distance(v_world, u_cam) - 4.0) / 14.0, 0.0, 0.85);
    \\    o_color = vec4(mix(v_col * l, u_water, f), 1.0);
    \\}
;

const glow =
    \\#version 300 es
    \\precision highp float;
    \\in vec3 v_col;
    \\in vec3 v_world;
    \\in vec3 v_edge;
    \\flat in float v_sand;
    \\uniform vec3 u_cam;
    \\uniform vec3 u_water;
    \\out vec4 o_color;
    \\float line(float d, float w) {
    \\    return 1.0 - smoothstep(0.0, fwidth(d) * w, d);
    \\}
    \\void main() {
    \\    float far = distance(v_world, u_cam);
    \\    if (v_sand > 0.5) {
    \\        float h = v_world.y * 16.0;
    \\        float k = (1.0 - smoothstep(0.0, max(fwidth(h), 0.0001) * 1.1, abs(fract(h) - 0.5))) * 0.55;
    \\        float fade = 1.0 - clamp((far - 5.0) / 17.0, 0.0, 1.0);
    \\        o_color = vec4(mix(u_water, vec3(0.2, 0.6, 0.7), k * fade), 1.0);
    \\        return;
    \\    }
    \\    vec3 n = normalize(cross(dFdx(v_world), dFdy(v_world)));
    \\    float l = 0.45 + 0.55 * abs(dot(n, normalize(vec3(0.3, 1.0, 0.2))));
    \\    float e = line(min(v_edge.x, min(v_edge.y, v_edge.z)), 1.5);
    \\    vec3 lit = mix(vec3(1.0, 0.5, 0.28), vec3(1.0, 0.8, 0.6), v_edge.x);
    \\    vec3 body = mix(vec3(0.05, 0.1, 0.15), v_col * vec3(1.0, 0.62, 0.5), 0.16 + 0.36 * l * l);
    \\    float f = clamp((far - 4.0) / 14.0, 0.0, 0.85) * 0.85;
    \\    o_color = vec4(mix(body + lit * e * 0.8, u_water, f), 1.0);
    \\}
;

const shafts =
    \\#version 300 es
    \\precision highp float;
    \\in vec2 v_at;
    \\uniform vec3 u_water;
    \\uniform float u_time;
    \\out vec4 o_color;
    \\void main() {
    \\    float y = v_at.y;
    \\    float r = 0.0;
    \\    if (y > 0.25) for (int i = 0; i < 4; i++) {
    \\        float k = float(i);
    \\        float x = v_at.x + (1.0 - y) * (0.16 + 0.05 * k) - 0.24 - 0.2 * k + 0.012 * sin(u_time * 0.15 + k * 2.0);
    \\        float d = x / (0.03 + 0.045 * (1.0 - y));
    \\        r += exp(-d * d) * (0.6 + 0.4 * sin(u_time * 0.2 + k * 1.7));
    \\    }
    \\    vec3 c = u_water + vec3(0.05, 0.2, 0.25) * pow(y, 2.2) + vec3(0.05, 0.17, 0.2) * r * smoothstep(0.25, 1.0, y);
    \\    float grain = fract(sin(dot(gl_FragCoord.xy, vec2(12.98, 78.2))) * 43758.5) - 0.5;
    \\    o_color = vec4(c + grain / 255.0, 1.0);
    \\}
;

pub const dot =
    \\#version 300 es
    \\precision highp float;
    \\in vec3 v_col;
    \\in vec3 v_world;
    \\uniform vec3 u_cam;
    \\out vec4 o_color;
    \\void main() {
    \\    vec2 c = gl_PointCoord * 2.0 - 1.0;
    \\    float a = max(0.0, 1.0 - dot(c, c));
    \\    float f = clamp((distance(v_world, u_cam) - 4.0) / 14.0, 0.0, 0.85);
    \\    o_color = vec4(v_col, a * a * a * 0.4 * (1.0 - f));
    \\}
;
