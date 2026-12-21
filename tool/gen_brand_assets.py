#!/usr/bin/env python3
"""Regenerate Aquascope brand raster icons, navigation SVGs and design exports.

The single source of truth is the brand specification in
`Aquascope产品与技术设计文档-合并版.md` (appendix "Aqua Pulse"):

* 512x512 wave path, white stroke 21, round caps/joins;
* diagonal gradient #60CDFB -> #29A5FC (48%) -> #007BFF.

Everything below is derived from those numbers so the launcher icon, the
ability icon, the layered foreground/background pair and the About page image
cannot drift apart. Run:

    python tool/gen_brand_assets.py          # write all assets
    python tool/gen_brand_assets.py --check  # verify checked-in assets are current

The script uses Pillow only.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import math
import re
import sys
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent

WAVE_PATH = (
    "M83 248.5 H138 C150 248.5 155 242 161 230 L181 191 "
    "C189 174 197 172 203 193 L229 292 C235 314 242 313 250 293 "
    "L261 265 C265 254 270 248.5 280 248.5 H296 "
    "C304 248.5 309 244 315 237 C325 224 334 224 345 237 "
    "C352 245 356 248.5 365 248.5 H428"
)
VIEWBOX = 512.0
STROKE = 21.0
GRADIENT_STOPS = ((0.0, (96, 205, 251)), (0.48, (41, 165, 252)), (1.0, (0, 123, 255)))

APPSCOPE_MEDIA = ROOT / "ohos/AppScope/resources/base/media"
ENTRY_MEDIA = ROOT / "ohos/entry/src/main/resources/base/media"
OHOS_TEST_MEDIA = ROOT / "ohos/entry/src/ohosTest/resources/base/media"
DESIGN = ROOT / "design/brand"


# ---------------------------------------------------------------------------
# Path flattening
# ---------------------------------------------------------------------------


def _tokenize(path: str) -> list[str]:
    """Split glued commands such as ``M83`` into ``M`` and ``83``."""
    return re.findall(r"[A-Za-z]|-?\d*\.?\d+(?:[eE][-+]?\d+)?", path)


def flatten_path(path: str, steps: int = 24) -> list[tuple[float, float]]:
    """Flatten the subset of SVG path commands used by the brand wave."""
    tokens = _tokenize(path)
    points: list[tuple[float, float]] = []
    cursor = (0.0, 0.0)
    start = (0.0, 0.0)
    i = 0
    command = ""
    while i < len(tokens):
        token = tokens[i]
        if token.isalpha():
            command = token
            i += 1
            if command in "Zz":
                cursor = start
                points.append(cursor)
                continue
        if command == "M":
            cursor = (float(tokens[i]), float(tokens[i + 1]))
            start = cursor
            points.append(cursor)
            i += 2
            command = "L"
        elif command == "L":
            cursor = (float(tokens[i]), float(tokens[i + 1]))
            points.append(cursor)
            i += 2
        elif command == "H":
            cursor = (float(tokens[i]), cursor[1])
            points.append(cursor)
            i += 1
        elif command == "V":
            cursor = (cursor[0], float(tokens[i]))
            points.append(cursor)
            i += 1
        elif command == "C":
            p0 = cursor
            p1 = (float(tokens[i]), float(tokens[i + 1]))
            p2 = (float(tokens[i + 2]), float(tokens[i + 3]))
            p3 = (float(tokens[i + 4]), float(tokens[i + 5]))
            for s in range(1, steps + 1):
                t = s / steps
                mt = 1 - t
                x = (mt ** 3) * p0[0] + 3 * (mt ** 2) * t * p1[0] + 3 * mt * (t ** 2) * p2[0] + (t ** 3) * p3[0]
                y = (mt ** 3) * p0[1] + 3 * (mt ** 2) * t * p1[1] + 3 * mt * (t ** 2) * p2[1] + (t ** 3) * p3[1]
                points.append((x, y))
            cursor = p3
            i += 6
        else:
            raise ValueError(f"unsupported path command {command!r}")
    return points


WAVE_POINTS = flatten_path(WAVE_PATH)


def wave_bounds(points: list[tuple[float, float]]) -> tuple[float, float, float, float]:
    xs = [p[0] for p in points]
    ys = [p[1] for p in points]
    return min(xs), min(ys), max(xs), max(ys)


WAVE_BOX = wave_bounds(WAVE_POINTS)
WAVE_CENTER = ((WAVE_BOX[0] + WAVE_BOX[2]) / 2, (WAVE_BOX[1] + WAVE_BOX[3]) / 2)


# ---------------------------------------------------------------------------
# Gradient + wave painting
# ---------------------------------------------------------------------------


def _gradient_stop(t: float) -> tuple[int, int, int]:
    """Sample the piecewise-linear gradient at ``t`` in [0, 1]."""
    for index in range(1, len(GRADIENT_STOPS)):
        left = GRADIENT_STOPS[index - 1]
        right = GRADIENT_STOPS[index]
        if t <= right[0]:
            span = right[0] - left[0]
            factor = 0.0 if span == 0 else (t - left[0]) / span
            return tuple(round(left[1][channel] + (right[1][channel] - left[1][channel]) * factor)
                         for channel in range(3))
    return GRADIENT_STOPS[-1][1]


def gradient_rgba(size: int) -> Image.Image:
    """Diagonal two-axis gradient matching the SVG objectBoundingBox vector.

    The value at (x, y) is t=(x+y)/(2*(size-1)), so each row is a shifted slice
    of one 2*size-1 long ramp: Pillow alone, with C-level byte copies per row.
    """
    ramp_len = 2 * size - 1
    ramp = bytearray()
    for index in range(ramp_len):
        red, green, blue = _gradient_stop(index / (ramp_len - 1))
        ramp += bytes((red, green, blue, 255))
    stride = size * 4
    raw = bytearray(stride * size)
    for y in range(size):
        raw[y * stride:(y + 1) * stride] = ramp[y * 4:(y + size) * 4]
    return Image.frombytes("RGBA", (size, size), bytes(raw))


def _scaled(points: list[tuple[float, float]], size: int, scale: float) -> list[tuple[float, float]]:
    factor = (size * 1.0 / VIEWBOX) * scale
    return [
        (
            (x - WAVE_CENTER[0]) * factor + size / 2.0,
            (y - WAVE_CENTER[1]) * factor + size / 2.0,
        )
        for x, y in points
    ]


def _stroke_polyline(draw: ImageDraw.ImageDraw, points: list[tuple[float, float]], width: float,
                     color: tuple[int, int, int, int]) -> None:
    """Round-cap/round-join stroke as a dense disc sweep.

    Pillow's ``joint="curve"`` produced a beaded edge on long curves; overlapping
    discs are slower but give the clean envelope the brand mark needs.
    """
    radius = width / 2.0
    step = max(0.75, width / 6.0)
    for start, end in zip(points, points[1:]):
        dx, dy = end[0] - start[0], end[1] - start[1]
        length = math.hypot(dx, dy)
        count = max(1, int(math.ceil(length / step)))
        for index in range(count + 1):
            t = index / count
            x = start[0] + dx * t
            y = start[1] + dy * t
            draw.ellipse([x - radius, y - radius, x + radius, y + radius], fill=color)


def wave_layer(size: int, scale: float, stroke: float, color: tuple[int, int, int, int],
               supersample: int = 4) -> Image.Image:
    """Transparent layer with a smooth round-capped wave, downsized from 4x."""
    big = size * supersample
    layer = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    points = _scaled(WAVE_POINTS, big, scale)
    width = max(1, round(stroke * (big / VIEWBOX) * scale))
    _stroke_polyline(draw, points, width, color)
    return layer.resize((size, size), Image.Resampling.LANCZOS)


def icon_rgba(size: int, scale: float = 0.92, stroke: float = 22.0) -> Image.Image:
    base = gradient_rgba(size)
    base.alpha_composite(wave_layer(size, scale, stroke, (255, 255, 255, 255)))
    return base


def png_bytes(image: Image.Image) -> bytes:
    buffer = io.BytesIO()
    image.save(buffer, format="PNG")
    return buffer.getvalue()


# ---------------------------------------------------------------------------
# SVG snippets
# ---------------------------------------------------------------------------


def wave_svg_path(scale: float = 1.0, stroke: float = STROKE, color: str = "#FFFFFF") -> str:
    return (
        f'<path d="{WAVE_PATH}" fill="none" stroke="{color}" stroke-width="{stroke}" '
        'stroke-linecap="round" stroke-linejoin="round"/>'
    )


def gradient_defs() -> str:
    stops = "".join(
        f'<stop offset="{offset}" stop-color="{_hex(rgb)}"/>' for offset, rgb in GRADIENT_STOPS
    )
    return (
        '<defs><linearGradient id="aqua" x1="0" y1="0" x2="1" y2="1">'
        f"{stops}</linearGradient></defs>"
    )


def _hex(rgb: tuple[int, int, int]) -> str:
    return "#{:02X}{:02X}{:02X}".format(*rgb)


def svg_document(width: int, height: int, body: str) -> str:
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
        f'viewBox="0 0 {width} {height}">{body}</svg>\n'
    )


def app_icon_svg() -> str:
    body = (
        f'<rect width="512" height="512" fill="url(#aqua)"/>'
        f'<g transform="translate(256 256) scale(0.92) translate(-256 -256)">'
        f"{wave_svg_path()}</g>"
    )
    return svg_document(512, 512, gradient_defs() + body)


def wave_svg() -> str:
    return svg_document(512, 512, wave_svg_path())


def background_svg() -> str:
    return svg_document(1024, 1024, f"{gradient_defs()}<rect width=\"1024\" height=\"1024\" fill=\"url(#aqua)\"/>" )


# ---------------------------------------------------------------------------
# Navigation icons: capsule/disc/polygon primitives -> SVG + preview raster
# ---------------------------------------------------------------------------


class NavIcon:
    def __init__(self, name: str):
        self.name = name
        self.capsules: list[tuple[float, float, float, float, float]] = []
        self.discs: list[tuple[float, float, float]] = []
        self.polygons: list[list[tuple[float, float]]] = []
        self.rings: list[tuple[float, float, float, float]] = []
        self.teeth: list[tuple[float, float, float, float, float]] = []

    def capsule(self, x1: float, y1: float, x2: float, y2: float, width: float) -> "NavIcon":
        self.capsules.append((x1, y1, x2, y2, width))
        return self

    def disc(self, cx: float, cy: float, radius: float) -> "NavIcon":
        self.discs.append((cx, cy, radius))
        return self

    def polygon(self, points: list[tuple[float, float]]) -> "NavIcon":
        self.polygons.append(points)
        return self

    def ring(self, cx: float, cy: float, outer: float, inner: float) -> "NavIcon":
        self.rings.append((cx, cy, outer, inner))
        return self

    def tooth(self, cx: float, cy: float, width: float, height: float, angle_deg: float) -> "NavIcon":
        self.teeth.append((cx, cy, width, height, angle_deg))
        return self

    def svg(self) -> str:
        parts: list[str] = []
        for x1, y1, x2, y2, width in self.capsules:
            dx, dy = x2 - x1, y2 - y1
            length = math.hypot(dx, dy)
            angle = math.degrees(math.atan2(dy, dx))
            cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
            parts.append(
                f'<rect x="{cx - length / 2:.3f}" y="{cy - width / 2:.3f}" width="{length:.3f}" '
                f'height="{width:.3f}" rx="{width / 2:.3f}" transform="rotate({angle:.3f} {cx:.3f} {cy:.3f})"/>'
            )
        for cx, cy, radius in self.discs:
            parts.append(f'<circle cx="{cx:.3f}" cy="{cy:.3f}" r="{radius:.3f}"/>')
        for points in self.polygons:
            coords = " ".join(f"{x:.3f},{y:.3f}" for x, y in points)
            parts.append(f'<polygon points="{coords}"/>')
        for cx, cy, outer, inner in self.rings:
            parts.append(
                f'<path fill-rule="evenodd" d="M{cx:.3f} {cy - outer:.3f} '
                f'A{outer:.3f} {outer:.3f} 0 1 1 {cx:.3f} {cy + outer:.3f} '
                f'A{outer:.3f} {outer:.3f} 0 1 1 {cx:.3f} {cy - outer:.3f} Z '
                f'M{cx:.3f} {cy - inner:.3f} '
                f'A{inner:.3f} {inner:.3f} 0 1 0 {cx:.3f} {cy + inner:.3f} '
                f'A{inner:.3f} {inner:.3f} 0 1 0 {cx:.3f} {cy - inner:.3f} Z"/>'
            )
        for cx, cy, width, height, angle in self.teeth:
            parts.append(
                f'<rect x="{cx - width / 2:.3f}" y="{cy - height / 2:.3f}" width="{width:.3f}" '
                f'height="{height:.3f}" rx="0.9" transform="rotate({angle:.3f} {cx:.3f} {cy:.3f})"/>'
            )
        inner = "".join(parts)
        return (
            '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">'
            f'<g fill="#000000">{inner}</g></svg>\n'
        )

    def draw(self, draw: ImageDraw.ImageDraw, scale: float, offset: tuple[float, float],
             color: tuple[int, int, int, int]) -> None:
        ox, oy = offset
        def point(x: float, y: float) -> tuple[float, float]:
            return (ox + x * scale, oy + y * scale)
        for x1, y1, x2, y2, width in self.capsules:
            a, b = point(x1, y1), point(x2, y2)
            w = max(1, round(width * scale))
            draw.line([a, b], fill=color, width=w)
            radius = w / 2
            for px, py in (a, b):
                draw.ellipse([px - radius, py - radius, px + radius, py + radius], fill=color)
        for cx, cy, radius in self.discs:
            px, py = point(cx, cy)
            r = radius * scale
            draw.ellipse([px - r, py - r, px + r, py + r], fill=color)
        for points in self.polygons:
            draw.polygon([point(x, y) for x, y in points], fill=color)
        for cx, cy, outer, inner in self.rings:
            px, py = point(cx, cy)
            draw.ellipse(
                [px - outer * scale, py - outer * scale, px + outer * scale, py + outer * scale],
                outline=color, width=max(1, round((outer - inner) * scale)),
            )
        for cx, cy, width, height, angle in self.teeth:
            half_w, half_h = width / 2, height / 2
            rad = math.radians(angle)
            corners = []
            for sx, sy in ((-half_w, -half_h), (half_w, -half_h), (half_w, half_h), (-half_w, half_h)):
                rx = sx * math.cos(rad) - sy * math.sin(rad)
                ry = sx * math.sin(rad) + sy * math.cos(rad)
                corners.append(point(cx + rx, cy + ry))
            draw.polygon(corners, fill=color)


def nav_icons() -> list[NavIcon]:
    dashboard = NavIcon("native_nav_dashboard")
    dashboard.capsule(3.0, 13.0, 6.4, 13.0, 2.1)
    dashboard.capsule(6.4, 13.0, 8.7, 8.6, 2.1)
    dashboard.capsule(8.7, 8.6, 11.2, 17.3, 2.1)
    dashboard.capsule(11.2, 17.3, 13.7, 10.9, 2.1)
    dashboard.capsule(13.7, 10.9, 15.5, 13.0, 2.1)
    dashboard.capsule(15.5, 13.0, 21.0, 13.0, 2.1)

    policy = NavIcon("native_nav_policy")
    policy.capsule(4.6, 12.0, 19.2, 7.6, 1.8)
    policy.capsule(4.6, 12.0, 19.2, 16.4, 1.8)
    policy.disc(4.6, 12.0, 1.9)
    policy.disc(19.2, 7.6, 2.0)
    policy.disc(19.2, 16.4, 2.0)

    requests = NavIcon("native_nav_requests")
    requests.capsule(4.2, 8.2, 19.2, 8.2, 2.0)
    requests.polygon([(21.8, 8.2), (18.6, 6.3), (18.6, 10.1)])
    requests.capsule(19.8, 15.8, 4.8, 15.8, 2.0)
    requests.polygon([(2.2, 15.8), (5.4, 13.9), (5.4, 17.7)])

    config = NavIcon("native_nav_config")
    for y in (7.0, 12.0, 17.0):
        config.capsule(3.0, y, 21.0, y, 1.6)
    config.disc(9.0, 7.0, 2.35)
    config.disc(16.0, 12.0, 2.35)
    config.disc(7.0, 17.0, 2.35)

    settings = NavIcon("native_nav_settings")
    settings.ring(12.0, 12.0, 7.4, 3.3)
    for step in range(8):
        angle = step * 45.0
        rad = math.radians(angle)
        cx = 12.0 + 8.6 * math.sin(rad)
        cy = 12.0 - 8.6 * math.cos(rad)
        settings.tooth(cx, cy, 2.8, 2.6, angle)
    return [dashboard, policy, requests, config, settings]


def nav_preview(icons: list[NavIcon]) -> Image.Image:
    sizes = (24, 32, 48)
    cell_w = 120
    sheet = Image.new("RGBA", (cell_w * len(icons), 40 + sum(s + 34 for s in sizes)), (247, 248, 250, 255))
    draw = ImageDraw.Draw(sheet)
    tint = (67, 97, 222, 255)
    y = 30
    for size in sizes:
        for index, icon in enumerate(icons):
            icon.draw(draw, size / 24.0, (index * cell_w + (cell_w - size) / 2, y), tint)
        y += size + 34
    return sheet


# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------


def outputs() -> dict[Path, bytes]:
    data: dict[Path, bytes] = {}
    master = icon_rgba(1024, scale=0.92, stroke=22.0)
    icon512 = master.resize((512, 512), Image.Resampling.LANCZOS)
    icon_bytes = png_bytes(icon512)
    data[APPSCOPE_MEDIA / "app_icon.png"] = icon_bytes
    data[ENTRY_MEDIA / "icon.png"] = icon_bytes
    data[OHOS_TEST_MEDIA / "icon.png"] = icon_bytes

    foreground = wave_layer(512, 0.72, 22.0, (255, 255, 255, 255))
    background = gradient_rgba(512)
    data[APPSCOPE_MEDIA / "foreground.png"] = png_bytes(foreground)
    data[APPSCOPE_MEDIA / "background.png"] = png_bytes(background)
    layered = {"layered-image": {"background": "$media:background", "foreground": "$media:foreground"}}
    data[APPSCOPE_MEDIA / "layered_image.json"] = (
        json.dumps(layered, ensure_ascii=False, indent=2) + "\n"
    ).encode("utf-8")

    for icon in nav_icons():
        data[ENTRY_MEDIA / f"{icon.name}.svg"] = icon.svg().encode("utf-8")

    # The simple start window must not paint a static icon: the launch motion
    # is the first frame of the app. A fully transparent icon leaves only the
    # (transparent) start-window background until the first frame is drawn.
    data[ENTRY_MEDIA / "start_window_blank.png"] = png_bytes(Image.new("RGBA", (512, 512), (0, 0, 0, 0)))

    data[DESIGN / "aquascope.svg"] = app_icon_svg().encode("utf-8")
    data[DESIGN / "aquascope_wave.svg"] = wave_svg().encode("utf-8")
    data[DESIGN / "aquascope_background.svg"] = background_svg().encode("utf-8")
    data[DESIGN / "aquascope_original.png"] = png_bytes(master)
    data[DESIGN / "preview.png"] = png_bytes(nav_preview(nav_icons()))
    return data


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="only verify checked-in files match the generator")
    args = parser.parse_args()

    data = outputs()
    failures: list[str] = []
    if args.check:
        for path, expected in data.items():
            if not path.exists():
                failures.append(f"missing  {path.relative_to(ROOT)}")
                continue
            actual = path.read_bytes()
            if actual != expected:
                failures.append(
                    f"stale    {path.relative_to(ROOT)} "
                    f"(sha256 {hashlib.sha256(actual).hexdigest()[:12]} != {hashlib.sha256(expected).hexdigest()[:12]})"
                )
        if failures:
            print("brand assets are not current:")
            for line in failures:
                print("  " + line)
            return 1
        print(f"brand assets OK: {len(data)} files match the generator")
        return 0

    for path, payload in data.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        if path.exists() and path.read_bytes() == payload:
            continue
        path.write_bytes(payload)
        print(f"wrote {path.relative_to(ROOT)} ({len(payload)} bytes)")
    print(f"{len(data)} brand assets generated ({len(data)} files inspected)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
