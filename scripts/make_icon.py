#!/usr/bin/env python3
"""Render the plugin icon (stdlib only): a 'live broadcast' glyph, i.e. a dot
with two pairs of radio-wave arcs, in white on a rounded teal square.

    python scripts/make_icon.py
"""

import math
import struct
import zlib
from pathlib import Path

SIZE = 256
SS = 4  # supersampling per axis for anti-aliasing
OUT = Path(__file__).resolve().parent.parent / "Lively/HTML/EN/plugins/Lively/html/images/icon.png"

BG_TOP = (20, 150, 140)
BG_BOTTOM = (12, 96, 110)
FG = (255, 255, 255)


def inside_rounded_square(x, y, size, radius):
    cx = min(max(x, radius), size - radius)
    cy = min(max(y, radius), size - radius)
    return (x - cx) ** 2 + (y - cy) ** 2 <= radius ** 2


def in_glyph(x, y):
    cx, cy = SIZE / 2, SIZE / 2
    dx, dy = x - cx, y - cy
    r = math.hypot(dx, dy)
    if r <= 22:
        return True
    # arcs: only the left and right 100-degree wedges
    angle = abs(math.degrees(math.atan2(dy, dx)))
    side = angle <= 50 or angle >= 130
    if not side:
        return False
    for radius in (54, 86):
        if abs(r - radius) <= 9:
            return True
    return False


def render():
    rows = []
    for py in range(SIZE):
        row = bytearray([0])  # filter type 0
        t = py / (SIZE - 1)
        bg = tuple(round(a + (b - a) * t) for a, b in zip(BG_TOP, BG_BOTTOM))
        for px in range(SIZE):
            cover = 0
            fg = 0
            for sy in range(SS):
                for sx in range(SS):
                    x = px + (sx + 0.5) / SS
                    y = py + (sy + 0.5) / SS
                    if inside_rounded_square(x, y, SIZE, 48):
                        cover += 1
                        if in_glyph(x, y):
                            fg += 1
            n = SS * SS
            if cover == 0:
                row += bytes(4)
                continue
            f = fg / cover
            rgb = [round(b * (1 - f) + w * f) for b, w in zip(bg, FG)]
            row += bytes(rgb + [round(255 * cover / n)])
        rows.append(bytes(row))
    return b"".join(rows)


def png(raw):
    def chunk(kind, data):
        c = kind + data
        return struct.pack(">I", len(data)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0)  # 8-bit RGBA
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


if __name__ == "__main__":
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(png(render()))
    print(f"wrote {OUT}")
