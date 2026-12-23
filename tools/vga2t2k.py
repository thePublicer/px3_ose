#!/usr/bin/env python3
"""
vga2t2k.py - Offline 320x200x8bpp (*.VGA) tileset and title screen to dithered
             640x400 8-color planar (*.T2K) asset converter for the 1983 Tandy
             2000 port.

Every VGA pixel covers 2x2 pixels of the Tandy 2000's 640x400 screen. The left
and right pixel may differ, the two scanlines are the same. This keeps a tileset
at the 48 KiB that 160x200 tiles take in TILESEG, in just the layout that
i_plot_tile_tandy2k expects, so the game loads it without any conversion:

    3 planes of 16 KiB (bit 0, 1 and 2 of the color index), each with
    256 tiles x 16 rows x 4 bytes (32 pixels, bit 7 = leftmost)

The title screen (MENU) is 3 planes of 200 rows x 80 bytes. It does not have to
join up like tiles do, so it uses error diffusion instead of fixed patterns.

Each file has its own 8 of the 16 IRGB colors. They must match
tandy2k_scene_palettes and tandy2k_palette_title in src/video/tandy2k.s.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from itertools import combinations_with_replacement
from typing import List, Tuple

from vga2mnd import decode_input_vga, fill_transparent_pixels

# Tileset -> palette, contrast penalty and hue weight, all chosen by eye.
# Contrast penalty: avoids mixing colors that are far apart. Such patterns are closer
# to the original color, but look noisy. Hue weight: extra weight for the right hue,
# so that dark greens and blues do not turn into gray dots.
TILESETS = {
    "1": ((0, 9, 2, 7, 4, 6, 14, 15), 0.07, 2),    # grass: dark red for the roads
    "2": ((0, 9, 2, 7, 12, 11, 14, 15), 0.07, 3),  # snow: cyan for the ice
    "3": ((0, 9, 2, 7, 12, 6, 14, 15), 0.04, 0),   # desert
}

# No green, but dark blue and dark red. Bright blue and bright red keep their usual
# places, because the frame of the game screen fades in with this palette.
TITLE_PALETTE = (0, 9, 1, 7, 12, 4, 14, 15)
TITLE_DIFFUSION = 0.9                   # part of the error to pass on; less = calmer

# Pixels of the brighter color for 0..8 eighths, in a cell of 4 pixels x 2 rows.
# Not nested, so that 2/8 and 6/8 do not turn into horizontal lines.
PATTERNS = [
    ("....", "...."),
    ("#...", "...."),
    ("#...", "..#."),
    ("#.#.", "...#"),
    ("#.#.", ".#.#"),
    ("#.##", ".#.#"),
    (".###", "##.#"),
    (".###", "####"),
    ("####", "####"),
]

RGB = Tuple[int, int, int]
GAMMA = 2.2


def load_vga_palette() -> List[RGB]:
    """Read VGA_PALETTE from src/video/palsluts.s."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src", "video", "palsluts.s")
    with open(path, encoding="latin-1") as f:
        text = f.read()
    text = text[text.index("VGA_PALETTE"):]
    rows = re.findall(r"^(?:VGA_PALETTE)?\s+db\s+(\d+),(\d+),(\d+)\b", text, re.M)[:256]
    if len(rows) != 256:
        raise RuntimeError(f"{path}: expected 256 colors in VGA_PALETTE, found {len(rows)}")
    return [(int(r), int(g), int(b)) for r, g, b in rows]


def irgb_to_rgb(c: int) -> RGB:
    if c == 8:
        return (0, 0, 0)                # the Hi-Res board shows it as black
    lo = 85 if c & 8 else 0
    return tuple((170 if c >> bit & 1 else 0) + lo for bit in (2, 1, 0))


def distance(a, b) -> float:
    """Squared RGB distance, weighted for how the eye sees red, green and blue."""
    r = (a[0] + b[0]) / 512
    return (2 + r) * (a[0] - b[0]) ** 2 + 4 * (a[1] - b[1]) ** 2 + (3 - r) * (a[2] - b[2]) ** 2


def luma(c) -> float:
    return 0.30 * c[0] + 0.59 * c[1] + 0.11 * c[2]


def hue_distance(a, b) -> float:
    """Squared RGB distance without the difference in brightness."""
    d = luma(a) - luma(b)
    return sum((x - y - d) ** 2 for x, y in zip(a, b))


def build_patterns(palette, vga_palette, penalty: float, hue_weight: float):
    """For each VGA color: 2 rows of 4 palette indices."""
    choices = []
    for a, b in combinations_with_replacement(range(8), 2):
        lo, hi = sorted((a, b), key=lambda i: luma(irgb_to_rgb(palette[i])))
        dark, bright = irgb_to_rgb(palette[lo]), irgb_to_rgb(palette[hi])
        apart = distance(dark, bright)
        for n in range(1, 8) if a != b else (0,):
            f = n / 8
            mix = tuple(
                255 * ((1 - f) * (x / 255) ** GAMMA + f * (y / 255) ** GAMMA) ** (1 / GAMMA)
                for x, y in zip(dark, bright)
            )
            cell = tuple(tuple(hi if p == "#" else lo for p in row) for row in PATTERNS[n])
            choices.append((mix, penalty * 4 * f * (1 - f) * apart, cell))

    def pick(want):
        return min(choices, key=lambda c: distance(c[0], want) + hue_weight * hue_distance(c[0], want) + c[1])[2]

    return [pick(want) for want in vga_palette]


def convert_tiles_vga_to_t2k(raw: bytes, palette, penalty: float, hue_weight: float) -> bytes:
    tiles = bytearray(raw)
    fill_transparent_pixels(tiles)
    patterns = build_patterns(palette, load_vga_palette(), penalty, hue_weight)
    out = bytearray(3 * 0x4000)
    for i in range(0, 65536, 4):        # 4 VGA pixels = 8 pixels = 1 byte per plane
        row = i >> 4 & 1
        for x in range(4):
            cell = patterns[tiles[i + x]][row]
            for half in (0, 1):
                index = cell[(2 * x + half) & 3]
                for plane in range(3):
                    if index >> plane & 1:
                        out[plane * 0x4000 + i // 4] |= 0x80 >> (2 * x + half)
    return bytes(out)


def convert_title_vga_to_t2k(raw: bytes) -> bytes:
    """Floyd-Steinberg error diffusion in linear light, alternating direction."""
    vga_palette = load_vga_palette()
    colors = [irgb_to_rgb(c) for c in TITLE_PALETTE]
    linear = [[(v / 255) ** GAMMA for v in c] for c in colors]
    out = bytearray(3 * 16000)
    error = [[0.0] * 3 for _ in range(642)]
    for y in range(200):
        below = [[0.0] * 3 for _ in range(642)]
        step = 1 if y % 2 == 0 else -1
        for x in range(640)[::step]:
            color = vga_palette[raw[y * 320 + x // 2]]
            if color == (0, 0, 0):
                continue                # keep the menu window clean
            want = [min(1.0, max(0.0, (v / 255) ** GAMMA + TITLE_DIFFUSION * e)) for v, e in zip(color, error[x + 1])]
            shown = [255 * v ** (1 / GAMMA) for v in want]
            index = min(range(8), key=lambda i: distance(colors[i], shown))
            for i in range(3):
                e = (want[i] - linear[index][i]) / 16
                error[x + 1 + step][i] += 7 * e
                below[x + 1 - step][i] += 3 * e
                below[x + 1][i] += 5 * e
                below[x + 1 + step][i] += e
            for plane in range(3):
                if index >> plane & 1:
                    out[plane * 16000 + y * 80 + x // 8] |= 0x80 >> (x & 7)
        error = below
    return bytes(out)


def main() -> int:
    ap = argparse.ArgumentParser(description="Convert TILE1..3.VGA and MENU.VGA (raw or ZX7) to dithered *.T2K.")
    ap.add_argument("input", help="input TILE1.VGA, TILE2.VGA, TILE3.VGA or MENU.VGA")
    ap.add_argument("-o", "--output", required=True, help="output *.T2K file (uncompressed)")
    args = ap.parse_args()

    name = re.fullmatch(r"(?:tile([123])|menu)\.vga", os.path.basename(args.input), re.I)
    if not name:
        print(f"ERROR: {args.input}: expected a file named TILE1.VGA, TILE2.VGA, TILE3.VGA or MENU.VGA", file=sys.stderr)
        return 1
    try:
        with open(args.input, "rb") as f:
            raw, _, _ = decode_input_vga(f.read(), args.input)
        data = convert_tiles_vga_to_t2k(raw, *TILESETS[name[1]]) if name[1] else convert_title_vga_to_t2k(raw)
    except (OSError, RuntimeError) as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1
    with open(args.output, "wb") as f:
        f.write(data)
    print(f"[vga2t2k] {args.input} -> {args.output}: {len(data)} B")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
