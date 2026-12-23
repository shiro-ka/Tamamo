import math
import re
import sys
from pathlib import Path

css_path = Path.home() / "dev/Suisou/pages/palette.css"
theme = sys.argv[1] if len(sys.argv) > 1 else "trench"
accent = sys.argv[2] if len(sys.argv) > 2 else "jelly"
out = Path(sys.argv[3]) if len(sys.argv) > 3 else Path(__file__).resolve().parent.parent / "src/default.zon"

text = css_path.read_text()
blocks = re.findall(r"(\[[^{]*\])\s*\{([^}]*)\}", text)


def decls(body):
    return dict(re.findall(r"(--[\w-]+)\s*:\s*([^;]+);", body))


vars = {}
for sel, body in blocks:
    names = re.findall(r'~="([^"]+)"', sel)
    if not names or names == [theme] or sorted(names) == sorted([theme, accent]):
        vars.update(decls(body))


def resolve(v):
    while "var(" in v:
        v = re.sub(r"var\((--[\w-]+)\)", lambda m: vars[m.group(1)], v)
    return v


def oklch_to_rgba(v):
    m = re.fullmatch(r"oklch\(\s*([\d.]+)%\s+([\d.]+)\s+([\d.]+)\s*(?:/\s*([\d.]+))?\s*\)", resolve(v).strip())
    L, C, H = float(m.group(1)) / 100, float(m.group(2)), float(m.group(3))
    alpha = float(m.group(4)) if m.group(4) else 1.0
    a = C * math.cos(math.radians(H))
    b = C * math.sin(math.radians(H))
    l_ = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3
    m_ = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3
    s_ = (L - 0.0894841775 * a - 1.2914855480 * b) ** 3
    lin = (
        4.0767416621 * l_ - 3.3077115913 * m_ + 0.2309699292 * s_,
        -1.2684380046 * l_ + 2.6097574011 * m_ - 0.3413193965 * s_,
        -0.0041960863 * l_ - 0.7034186147 * m_ + 1.7076147010 * s_,
    )

    def enc(x):
        x = min(max(x, 0.0), 1.0)
        return 12.92 * x if x <= 0.0031308 else 1.055 * x ** (1 / 2.4) - 0.055

    r, g, b2 = (round(enc(x) * 255) for x in lin)
    return r, g, b2, round(alpha * 255)


keys = [
    ("bg", "bg"), ("panel", "panel"), ("item", "item"), ("tint", "tint"),
    ("text", "text"), ("text_control", "text-control"), ("text_note", "text-note"),
    ("text_disabled", "text-disabled"), ("accent", "accent"), ("accent_tint", "accent-tint"),
    ("err", "error"), ("err_tint", "error-tint"), ("line_weak", "line-weak"),
    ("line_strong", "line-strong"), ("hover", "hover"), ("field", "field"),
]
lines = [".{", f'    .name = "suisou {theme} {accent}",']
for zig, css in keys:
    r, g, b, a = oklch_to_rgba(vars[f"--suisou-color-{css}"])
    lines.append(f"    .{zig} = .{{ .r = {r}, .g = {g}, .b = {b}, .a = {a} }},")
lines += [
    "    .water = .{ .r = 10, .g = 41, .b = 61, .a = 255 },",
    '    .font_family = "Noto Sans CJK JP",',
    '    .font_path = "/usr/share/fonts/google-noto-sans-cjk-fonts/NotoSansCJK-Regular.ttc",',
    "    .font_size = 16,",
    "    .corner = 6,",
    "}",
]
out.write_text("\n".join(lines) + "\n")
print(f"wrote {out}")
