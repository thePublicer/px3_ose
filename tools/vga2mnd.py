#!/usr/bin/env python3
"""
vga2mnd.py - Offline 320x200x8bpp (*.VGA) to 32 KiB 4bpp 16-color (*.MND) asset
             converter for the 1984 Mindset Personal Computer port of px3_ose.

Why *.MND?
  A stock 1984 Mindset M1001 has 256 KiB conventional RAM and 32 KiB VRAM (100%
  used by the 320x200x4bpp Mode 2 display). Loading 64 KiB 8bpp *.VGA files into
  SCRATCHSEG requires ~224 KiB game RAM + ~40 KiB MS-DOS > 256 KiB.
  Pre-packing full-res 320x200x16 (EGA-depth 4bpp) assets to 32 KiB linear *.MND:
    - MENU.MND / SCREEN1.MND : 32,000 bytes (320x200 linear 4bpp, high nibble = left px)
    - TILE1..3.MND           : 32,768 bytes (256 tiles x 16x16 linear 4bpp, transparency filled)
  cuts total game RAM to ~190 KiB (~66 KiB free for Mindset MS-DOS 2.x), loads
  tiles directly into TILESEG with zero runtime conversion, and halves disk size.

Uses px3_ose's exact VGA_TO_IRGB_LUT (and optional --dither via VGA_TO_ETGA_LUT)
from src/video/palsluts.s and fill_transparent_pixels from src/video/ega.s.
Includes a built-in pure-Python ZX7 decompressor (zero external deps for reading;
uses z88dk-zx7 only when --zx7 output compression is requested).
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from typing import Optional, Tuple

# Exact VGA_TO_IRGB_LUT from src/video/palsluts.s (high nibble = best 4-bit IRGB match)
VGA_TO_IRGB_LUT = [
    0, 64, 96, 32, 48, 16, 80, 112, 128, 192, 224, 160, 176, 144, 208, 240,
    0, 64, 192, 192, 192, 192, 224, 224, 224, 224, 224, 240, 240, 224, 224, 224,
    0, 96, 96, 208, 192, 192, 192, 192, 112, 112, 224, 224, 224, 240, 112, 192,
    0, 80, 128, 128, 96, 192, 208, 112, 112, 112, 112, 144, 112, 112, 128, 128,
    0, 0, 128, 96, 96, 96, 224, 224, 240, 240, 112, 112, 144, 144, 48, 32,
    0, 128, 96, 192, 112, 112, 160, 160, 160, 176, 176, 176, 176, 240, 112, 112,
    192, 224, 224, 224, 224, 160, 176, 176, 176, 240, 240, 176, 176, 112, 144, 144,
    192, 192, 224, 224, 160, 160, 48, 176, 176, 176, 176, 144, 112, 144, 144, 144,
    96, 96, 96, 224, 32, 160, 48, 48, 48, 48, 48, 48, 144, 16, 16, 16,
    64, 96, 96, 96, 48, 32, 48, 128, 128, 128, 128, 128, 128, 16, 16, 16,
    0, 0, 128, 128, 0, 32, 32, 128, 128, 128, 0, 128, 0, 0, 0, 0,
    0, 128, 128, 144, 144, 112, 192, 192, 192, 192, 224, 224, 240, 240, 240, 240,
    0, 0, 0, 0, 128, 128, 128, 64, 96, 192, 96, 96, 112, 112, 112, 112,
    0, 0, 0, 0, 0, 16, 16, 128, 128, 128, 128, 160, 112, 224, 240, 240,
    0, 0, 0, 0, 0, 96, 0, 0, 32, 32, 160, 160, 160, 160, 224, 160,
    0, 0, 128, 128, 64, 128, 112, 112, 112, 112, 112, 112, 240, 112, 48, 112,
]

# Exact VGA_TO_ETGA_LUT from src/video/palsluts.s (high nibble / low nibble dither pair)
VGA_TO_ETGA_LUT = [
    0, 68, 102, 34, 51, 17, 85, 15, 136, 204, 238, 170, 187, 153, 221, 255,
    4, 68, 76, 108, 108, 78, 110, 238, 238, 126, 239, 239, 239, 238, 238, 238,
    8, 6, 70, 44, 44, 206, 206, 124, 207, 207, 207, 239, 239, 207, 207, 205,
    8, 8, 24, 72, 108, 108, 124, 94, 94, 79, 61, 121, 105, 23, 136, 8,
    0, 6, 6, 36, 44, 44, 78, 206, 126, 111, 79, 45, 121, 153, 19, 2,
    4, 6, 104, 44, 44, 39, 138, 58, 58, 171, 187, 187, 191, 191, 63, 120,
    94, 126, 238, 238, 62, 171, 123, 187, 187, 187, 123, 123, 155, 155, 155, 153,
    204, 78, 78, 110, 106, 58, 43, 187, 155, 155, 27, 57, 57, 57, 25, 25,
    12, 102, 44, 224, 10, 10, 26, 11, 41, 41, 19, 9, 9, 9, 17, 17,
    4, 6, 6, 36, 40, 2, 40, 3, 3, 24, 24, 24, 24, 1, 1, 1,
    4, 6, 6, 6, 2, 2, 8, 136, 8, 8, 8, 8, 8, 0, 0, 0,
    1, 24, 24, 137, 105, 87, 140, 108, 108, 206, 206, 206, 126, 239, 239, 255,
    0, 0, 1, 1, 8, 8, 8, 72, 70, 102, 44, 44, 142, 30, 15, 127,
    0, 0, 0, 0, 1, 1, 1, 24, 136, 40, 40, 138, 30, 126, 239, 239,
    0, 0, 0, 0, 0, 0, 0, 2, 2, 2, 34, 10, 42, 42, 170, 170,
    0, 0, 8, 136, 104, 44, 103, 30, 111, 111, 15, 119, 119, 121, 23, 56,
]

SCREEN_VGA_BYTES = 64000
TILES_VGA_BYTES = 65536


def dzx7_decompress(src: bytes, max_out: int = 131072) -> bytes:
    """Pure-Python Einar Saukas ZX7 decompressor matching src/3rdparty/zx7_8086.s."""
    if not src:
        raise ValueError("Empty input")
    out = bytearray()
    pos = 0
    n = len(src)
    bit_mask = 0
    bit_val = 0

    def read_byte() -> int:
        nonlocal pos
        if pos >= n:
            raise ValueError("Unexpected EOF in ZX7 stream")
        b = src[pos]
        pos += 1
        return b

    def read_bit() -> int:
        nonlocal bit_mask, bit_val
        bit_mask >>= 1
        if bit_mask == 0:
            bit_mask = 0x80
            bit_val = read_byte()
        return 1 if (bit_val & bit_mask) else 0

    out.append(read_byte())
    while True:
        if read_bit() == 0:
            out.append(read_byte())
            if len(out) > max_out:
                raise ValueError("ZX7 output exceeds maximum expected size")
            continue

        nbits = 0
        while read_bit() == 0:
            nbits += 1
            if nbits > 16:
                raise ValueError("Invalid ZX7 Elias gamma length")
        if nbits == 16:
            break

        length = 1
        for _ in range(nbits):
            length = (length << 1) | read_bit()
        length += 1

        off_lo = read_byte()
        if off_lo & 0x80:
            off_hi = 0
            for _ in range(4):
                off_hi = (off_hi << 1) | read_bit()
            offset = ((off_hi << 7) | (off_lo & 0x7F)) + 128
        else:
            offset = off_lo & 0x7F
        offset += 1

        if offset > len(out):
            raise ValueError(f"ZX7 back-reference offset {offset} > current output {len(out)}")
        if len(out) + length > max_out:
            raise ValueError("ZX7 output exceeds maximum expected size")
        for _ in range(length):
            out.append(out[-offset])

    return bytes(out)


def infer_kind_from_name(path: str) -> Optional[str]:
    base = os.path.basename(path).lower()
    if "tile" in base:
        return "tileset"
    if "menu" in base or "screen" in base:
        return "screen"
    return None


def _is_raw_uncompressed(data: bytes, kind_hint: Optional[str]) -> bool:
    n = len(data)
    if n in (SCREEN_VGA_BYTES, SCREEN_VGA_BYTES + 768, SCREEN_VGA_BYTES + 7, TILES_VGA_BYTES, TILES_VGA_BYTES - 1):
        return True
    # Uncompressed partial tileset (e.g. 224..256 tiles, multiple of 256 bytes, >= 48 KiB)
    if kind_hint == "tileset" and 49152 <= n <= TILES_VGA_BYTES and (n % 256 == 0 or n == 65535):
        return True
    return False


def decode_input_vga(data: bytes, in_path: str) -> Tuple[bytes, str, bool]:
    """Decode raw or ZX7-compressed *.VGA file into normalized (raw_bytes, 'screen'|'tileset', was_zx7)."""
    kind_hint = infer_kind_from_name(in_path)
    was_zx7 = False

    if _is_raw_uncompressed(data, kind_hint):
        raw = data
    else:
        try:
            raw = dzx7_decompress(data)
            was_zx7 = True
        except ValueError as err:
            hex_head = " ".join(f"{b:02X}" for b in data[:16])
            raise RuntimeError(
                f"{in_path} ({len(data)} bytes): not a recognized uncompressed VGA asset and "
                f"ZX7 decompression failed ({err}).\n"
                f"  First 16 bytes: {hex_head}\n"
                f"  Note: px3_ose expects raw or ZX7-compressed 320x200x8bpp *.VGA screens "
                f"(64000 B) and 256-tile *.VGA tilesets (65535/65536 B), e.g. from DISTRO.720 or assets/."
            ) from None

    n = len(raw)

    # Determine final kind & normalize exact length
    if kind_hint == "screen" or (kind_hint is None and n in (SCREEN_VGA_BYTES, SCREEN_VGA_BYTES + 768, SCREEN_VGA_BYTES + 7)):
        if n == SCREEN_VGA_BYTES + 7 and raw[0] == 0xFD:
            raw = raw[7:]
        elif n == SCREEN_VGA_BYTES + 768:
            raw = raw[:SCREEN_VGA_BYTES]
        elif n > SCREEN_VGA_BYTES and n <= TILES_VGA_BYTES:
            raw = raw[:SCREEN_VGA_BYTES]
        if len(raw) != SCREEN_VGA_BYTES:
            raise RuntimeError(
                f"{in_path}: expected 64000-byte VGA screen after decode, got {len(raw)} bytes"
            )
        return raw, "screen", was_zx7

    if kind_hint == "tileset" or (kind_hint is None and 49152 <= n <= TILES_VGA_BYTES):
        if n < 49152 or n > TILES_VGA_BYTES:
            raise RuntimeError(
                f"{in_path}: expected 49152..65536-byte VGA tileset after decode, got {n} bytes"
            )
        if n < TILES_VGA_BYTES:
            raw = raw + bytes(TILES_VGA_BYTES - n)
        return raw, "tileset", was_zx7

    raise RuntimeError(
        f"{in_path}: unexpected decoded size {n} bytes (expected 64000 B screen or 65535/65536 B tileset)"
    )


def compress_zx7(data: bytes) -> bytes:
    zx7 = shutil.which("z88dk-zx7")
    if not zx7:
        raise RuntimeError("z88dk-zx7 not found in PATH (needed for --zx7)")
    with tempfile.TemporaryDirectory() as td:
        inp = os.path.join(td, "in.bin")
        out = os.path.join(td, "out.zx7")
        with open(inp, "wb") as f:
            f.write(data)
        res = subprocess.run([zx7, "-f", inp, out], capture_output=True, text=True)
        if res.returncode != 0:
            raise RuntimeError(f"z88dk-zx7 failed: {res.stderr.strip()}")
        with open(out, "rb") as f:
            return f.read()


def fill_transparent_pixels(tiles_vga: bytearray) -> None:
    """Exact mirror of fill_transparent_pixels in src/video/ega.s (non-transparent mode)."""
    for tile in range(256):
        base = tile * 256
        if tiles_vga[base] != 14:
            continue
        is_water = 94 <= tile <= 97
        for p in range(256):
            if tiles_vga[base + p] == 14:
                checker = ((p & 0x0F) ^ (p >> 4)) & 1
                if is_water:
                    src_tile = 26 if checker else 24
                else:
                    src_tile = 34 if checker else 0
                tiles_vga[base + p] = tiles_vga[src_tile * 256 + p]


def _pick_irgb(vga_px: int, x: int, y: int, dither: bool) -> int:
    if not dither:
        return (VGA_TO_IRGB_LUT[vga_px] >> 4) & 0x0F
    pair = VGA_TO_ETGA_LUT[vga_px]
    return ((pair >> 4) if ((x ^ y) & 1) == 0 else pair) & 0x0F


def convert_screen_vga_to_mnd(raw: bytes, dither: bool = False) -> bytes:
    if len(raw) != SCREEN_VGA_BYTES:
        raise ValueError(f"Expected 64000-byte VGA screen, got {len(raw)}")
    out = bytearray(32000)
    idx = 0
    for y in range(200):
        row = y * 320
        for x in range(0, 320, 2):
            hi = _pick_irgb(raw[row + x], x, y, dither)
            lo = _pick_irgb(raw[row + x + 1], x + 1, y, dither)
            out[idx] = (hi << 4) | lo
            idx += 1
    return bytes(out)


def convert_tiles_vga_to_mnd(raw: bytes, dither: bool = False) -> bytes:
    if len(raw) != TILES_VGA_BYTES:
        raise ValueError(f"Expected 65536-byte VGA tileset, got {len(raw)}")
    buf = bytearray(raw)
    fill_transparent_pixels(buf)
    out = bytearray(32768)
    idx = 0
    for tile in range(256):
        base = tile * 256
        for y in range(16):
            row = base + y * 16
            for x in range(0, 16, 2):
                hi = _pick_irgb(buf[row + x], x, y, dither)
                lo = _pick_irgb(buf[row + x + 1], x + 1, y, dither)
                out[idx] = (hi << 4) | lo
                idx += 1
    return bytes(out)


def convert_file(in_path: str, out_path: str, dither: bool = False, zx7: bool = False) -> None:
    with open(in_path, "rb") as f:
        data = f.read()
    raw, kind, was_zx7 = decode_input_vga(data, in_path)
    if kind == "screen":
        label = "SCREEN (320x200x4bpp)"
        mnd = convert_screen_vga_to_mnd(raw, dither=dither)
    else:
        label = "TILESET (256x16x16x4bpp)"
        mnd = convert_tiles_vga_to_mnd(raw, dither=dither)

    final_bytes = compress_zx7(mnd) if zx7 else mnd
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(final_bytes)

    zx7_note = f", ZX7={len(final_bytes)} B" if zx7 else ""
    in_note = f"ZX7 {len(data)}B" if was_zx7 else f"raw {len(data)}B"
    print(f"[vga2mnd] {os.path.basename(in_path)} ({in_note}) -> {out_path}: {label}, raw={len(mnd)} B{zx7_note}")


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Convert Planet X3 320x200x8bpp *.VGA screens & tilesets to 32 KiB 4bpp *.MND assets for Mindset /vs."
    )
    ap.add_argument(
        "input",
        help="Input *.VGA file (raw or ZX7) OR directory containing MENU.VGA, SCREEN1.VGA, TILE1..3.VGA",
    )
    ap.add_argument("-o", "--output", required=True, help="Output *.MND file (or output directory for batch mode)")
    ap.add_argument("--zx7", action="store_true", help="Compress output *.MND with z88dk-zx7 for direct use in px3_ose")
    ap.add_argument(
        "--dither",
        action="store_true",
        help="Enable 2-color ordered dithering (VGA_TO_ETGA_LUT) instead of flat 16-color nearest match",
    )
    args = ap.parse_args()

    try:
        if os.path.isdir(args.input):
            targets = {"menu.vga", "screen1.vga", "tile1.vga", "tile2.vga", "tile3.vga"}
            os.makedirs(args.output, exist_ok=True)
            found = 0
            for name in sorted(os.listdir(args.input)):
                if name.lower() in targets:
                    stem = os.path.splitext(name)[0]
                    ext = ".MND" if name.isupper() else ".mnd"
                    convert_file(
                        os.path.join(args.input, name),
                        os.path.join(args.output, stem + ext),
                        dither=args.dither,
                        zx7=args.zx7,
                    )
                    found += 1
            if found == 0:
                print(f"No MENU.VGA / SCREEN1.VGA / TILE1..3.VGA files found in {args.input}", file=sys.stderr)
                return 1
        else:
            convert_file(args.input, args.output, dither=args.dither, zx7=args.zx7)
    except RuntimeError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
