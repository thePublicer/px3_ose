#!/usr/bin/env python3
"""
mid2csp.py - Native 1984 Mindset CSP (DEVICE_MINDSET_CSP = 4) music converter for px3_ose.

Converts:
  1. Standard MIDI files (.mid, SMF Format 0 or 1)
  2. Existing Planet X3 Tandy music files (T_*.BIN, raw or ZX7-compressed)
  3. Built-in 6-voice Mindset CSP showcase demo (--demo)

into native Planet X3 soundsys.s bytecode with header byte 4 (DEVICE_MINDSET_CSP),
directly driving:
  - Streams 1..3 -> On-board CSP Mode 1 Voices 1..3 (count = Hz * 6.5536, AM/FM/Attack-Decay)
  - Stream  4    -> Stereo CSP Mode 2 Voice 1 (count = Hz * 8.0282, Noise & Sine Masks;
                    gracefully folds to on-board Voice 4 on mono Mindsets when SFX is idle)
  - Stream  5    -> Stereo CSP Mode 2 Voice 2 (count = Hz * 8.0282, Sine & Noise Masks, FM)
  - Stream  6    -> Stereo CSP Mode 2 Voice 3 (count = Hz * 8.0282, stereo harmony/bass)

Virtual registers ($D8..$ED -> SSY_CH_REGS[0..21]) match src/audio/tnd_mindset.s exactly.
Zero external Python dependencies (uses z88dk-zx7 / z88dk-dzx7 only when --zx7 or ZX7 input).
"""

from __future__ import annotations

import argparse
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

DEVICE_TANDY = 2
DEVICE_MINDSET_CSP = 4

# Mindset timer runs at 400 / 5.5 = 72.7272... Hz (matching PC's 72.83 Hz)
TICK_HZ = 400.0 / 5.5
MAX_SONG_BYTES = 32768

# Virtual register opcodes ($D8..$ED) matching mindset_vreg_map in src/audio/tnd_mindset.s
VREG_OB_MOD1 = 0xD8       # On-board Mod Ctrl 1 (Attack/Decay enables)
VREG_OB_MOD2 = 0xD9       # On-board Mod Ctrl 2 (AM/FM/FM-Ramp enables)
VREG_OB_V1_ATK = 0xDA     # On-board V1 Attack / AM freq
VREG_OB_V1_DEC = 0xDB     # On-board V1 Decay
VREG_OB_V2_ATK = 0xDC     # On-board V2 Attack / AM freq
VREG_OB_V2_DEC = 0xDD     # On-board V2 Decay
VREG_OB_V3_ATK = 0xDE     # On-board V3 Attack / AM freq
VREG_OB_V3_DEC = 0xDF     # On-board V3 Decay
VREG_OB_V1_FM_LO = 0xE0   # On-board V1 FM freq / ramp lo
VREG_OB_V1_FM_HI = 0xE1   # On-board V1 FM ramp hi
VREG_OB_V2_FM_LO = 0xE2   # On-board V2 FM freq / ramp lo
VREG_OB_V2_FM_HI = 0xE3   # On-board V2 FM ramp hi
VREG_ST_MOD1 = 0xE4       # Stereo Mod Ctrl 1
VREG_ST_MOD2 = 0xE5       # Stereo Mod Ctrl 2
VREG_ST_V1_NMASK = 0xE6   # Stereo V1 Noise Mask
VREG_ST_V2_NMASK = 0xE7   # Stereo V2 Noise Mask
VREG_ST_V1_SMASK = 0xE8   # Stereo V1 Sine Address Mask (0x00 -> 0xFF pure sine)
VREG_ST_V2_SMASK = 0xE9   # Stereo V2 Sine Address Mask (0x00 -> 0xFF pure sine)
VREG_ST_V1_FM_LO = 0xEA   # Stereo V1 FM freq / ramp lo
VREG_ST_V1_FM_HI = 0xEB   # Stereo V1 FM ramp hi
VREG_ST_V2_FM_LO = 0xEC   # Stereo V2 FM freq / ramp lo
VREG_ST_V2_FM_HI = 0xED   # Stereo V2 FM ramp hi


def hz_to_mode1(hz: float, lpf_fold_hz: float = 2400.0) -> int:
    """Convert frequency in Hz to Mindset Mode 1 16-bit count (Hz * 6.5536, 0..7FFFh)."""
    if hz <= 0.0:
        return 0
    while lpf_fold_hz > 0.0 and hz > lpf_fold_hz:
        hz *= 0.5
    return max(1, min(0x7FFF, int(round(hz * 6.5536))))


def hz_to_mode2(hz: float, lpf_fold_hz: float = 2400.0) -> int:
    """Convert frequency in Hz to Mindset Mode 2 16-bit count (Hz * 8.0282, 0..7FFFh)."""
    if hz <= 0.0:
        return 0
    while lpf_fold_hz > 0.0 and hz > lpf_fold_hz:
        hz *= 0.5
    return max(1, min(0x7FFF, int(round(hz * 8.0282))))


def midi_note_to_hz(note: int) -> float:
    return 440.0 * (2.0 ** ((note - 69) / 12.0))


def vel_to_vol15(vel: int) -> int:
    if vel <= 0:
        return 0
    return max(1, min(15, int(round((vel / 127.0) * 15.0))))


def maybe_decompress_zx7(data: bytes) -> Tuple[bytes, bool]:
    """If data is not an uncompressed soundsys.s song header, try z88dk-dzx7."""
    if len(data) >= 4 and data[0] in (0, 1, 2, 3, 4) and 1 <= data[1] <= 6:
        nch = data[1]
        if len(data) >= 2 + 2 * nch:
            ptrs = [struct.unpack_from("<H", data, 2 + 2 * i)[0] for i in range(nch)]
            if all(2 + 2 * nch <= p < len(data) for p in ptrs):
                return data, False

    dzx7 = shutil.which("z88dk-dzx7")
    if not dzx7:
        return data, False

    with tempfile.TemporaryDirectory() as td:
        inp = os.path.join(td, "in.zx7")
        out = os.path.join(td, "out.bin")
        with open(inp, "wb") as f:
            f.write(data)
        res = subprocess.run([dzx7, "-f", inp, out], capture_output=True)
        if res.returncode == 0 and os.path.exists(out):
            with open(out, "rb") as f:
                return f.read(), True
    return data, False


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


class StreamEncoder:
    """Encodes frame-by-frame pitch/volume/vreg events into compact soundsys.s bytecode."""

    def __init__(self) -> None:
        self.buf = bytearray()
        self.cur_vol: Optional[int] = None
        self.cur_pitch: Optional[int] = None
        self.pending_wait = 0

    def _flush_wait(self) -> None:
        while self.pending_wait > 0:
            chunk = min(self.pending_wait, 0xBF)
            self.buf.append(chunk)
            self.pending_wait -= chunk

    def mark_loop(self) -> None:
        self._flush_wait()
        self.buf.append(0xFE)

    def set_vreg(self, opcode: int, value: int) -> None:
        self._flush_wait()
        self.buf.append(opcode & 0xFF)
        self.buf.append(value & 0xFF)

    def set_vol(self, vol: int) -> None:
        vol = max(0, min(15, vol))
        if self.cur_vol == vol:
            return
        self._flush_wait()
        self.buf.append(0xC0 | vol)
        self.cur_vol = vol

    def set_pitch_and_advance(self, pitch: int) -> bool:
        """Emit compact pitch update ($D4/$D5/$D6). NOTE: pitch commands consume 1 frame!
        Returns True if 1 frame was consumed, False if pitch was unchanged."""
        pitch &= 0xFFFF
        if self.cur_pitch == pitch:
            return False
        self._flush_wait()
        lo = pitch & 0xFF
        hi = (pitch >> 8) & 0xFF
        if self.cur_pitch is not None and ((self.cur_pitch >> 8) & 0xFF) == hi:
            self.buf.extend((0xD4, lo))
        elif self.cur_pitch is not None and (self.cur_pitch & 0xFF) == lo:
            self.buf.extend((0xD5, hi))
        else:
            self.buf.extend((0xD6, lo, hi))
        self.cur_pitch = pitch
        return True

    def emit_frame(self, vol: int, pitch: int, vregs: Optional[List[Tuple[int, int]]] = None) -> None:
        if vregs:
            for op, val in vregs:
                self.set_vreg(op, val)
        self.set_vol(vol)
        if vol > 0 and self.set_pitch_and_advance(pitch):
            # Pitch opcodes ($D4/$D5/$D6) end the current frame automatically in soundsys.s!
            return
        self.pending_wait += 1

    def finish(self, loop: bool = True) -> bytes:
        self._flush_wait()
        if loop:
            self.buf.append(0xFF)
        else:
            self.set_vol(0)
            self.buf.append(0xFE)
            self.buf.append(0xBF)
            self.buf.append(0xFF)
        return bytes(self.buf)


def _tokenize_stream(stream: bytes) -> List[Tuple[str, bytes]]:
    """Split a flat soundsys.s stream into atomic ('TOK'|'BARRIER', bytes) items."""
    out: List[Tuple[str, bytes]] = []
    i = 0
    n = len(stream)
    while i < n:
        op = stream[i]
        if op < 0xC0 or (0xC0 <= op <= 0xCF):
            out.append(("TOK", stream[i:i + 1]))
            i += 1
        elif op in (0xD0, 0xD1, 0xD4, 0xD5) or (0xD8 <= op <= 0xFB):
            out.append(("TOK", stream[i:i + 2]))
            i += 2
        elif op in (0xD2, 0xD6):
            out.append(("TOK", stream[i:i + 3]))
            i += 3
        elif op in (0xFE, 0xFF):
            out.append(("BARRIER", stream[i:i + 1]))
            i += 1
        else:
            raise ValueError(f"Unexpected pre-packed opcode 0x{op:02X} at offset {i}")
    return out


def _expand_packed_stream(song: bytes, start_ptr: int) -> bytes:
    """Symbolically expand a single packed stream (resolving $D3/$FD/$D7/$FC) for lossless verification."""
    out = bytearray()
    si = start_ptr
    ret = 0
    refprev = 0
    steps = 0
    limit = 2_000_000
    while si < len(song):
        steps += 1
        if steps > limit:
            raise RuntimeError("Infinite loop detected while verifying packed stream")
        op = song[si]
        si += 1
        if op < 0xC0 or (0xC0 <= op <= 0xCF):
            out.append(op)
        elif op in (0xD0, 0xD1, 0xD4, 0xD5) or (0xD8 <= op <= 0xFB):
            out.append(op)
            out.append(song[si])
            si += 1
        elif op in (0xD2, 0xD6):
            out.append(op)
            out.extend(song[si:si + 2])
            si += 2
        elif op == 0xD3:
            off = song[si]
            si += 1
            if ret != 0:
                raise RuntimeError("Illegal nested $D3 call")
            ret = si
            si = si - 2 - off
            refprev = si
        elif op == 0xFD:
            target = struct.unpack_from("<H", song, si)[0]
            si += 2
            if ret != 0:
                raise RuntimeError("Illegal nested $FD call")
            ret = si
            si = target
            refprev = si
        elif op == 0xD7:
            if ret != 0:
                raise RuntimeError("Illegal nested $D7 call")
            ret = si
            si = refprev
        elif op == 0xFC:
            if ret != 0:
                si = ret
                ret = 0
        elif op == 0xFE:
            if ret != 0:
                raise RuntimeError("Illegal $FE inside pattern call")
            out.append(op)
        elif op == 0xFF:
            if ret != 0:
                raise RuntimeError("Illegal $FF inside pattern call")
            out.append(op)
            break
        else:
            raise RuntimeError(f"Unknown opcode 0x{op:02X}")
    return bytes(out)


def compress_streams_lz(streams: List[bytes]) -> bytes:
    """Losslessly compress streams using soundsys.s native $D3/$FD/$D7/$FC pattern references.

    Runs 3 passes largest-first (min match 32 B -> 12 B -> 4 B) so long repeating bars and
    choruses are captured whole before shorter motifs. Guarantees 1-level call depth,
    loop-safe $D7 emission, and verifies 100% byte-for-byte expansion equivalence.
    """
    n_streams = len(streams)
    header_size = 2 + 2 * n_streams

    # Each item is a mutable list with a stable unique ID:
    #   ["TOK", uid, bytes, end_ret_bool, locked_bool]
    #   ["BARRIER", uid, bytes]
    #   ["CALL", uid, target_uid]
    next_uid = 0
    items: List[List[list]] = []
    for raw_stream in streams:
        st_items = []
        for kind, payload in _tokenize_stream(raw_stream):
            if kind == "BARRIER":
                st_items.append(["BARRIER", next_uid, payload])
            else:
                st_items.append(["TOK", next_uid, payload, False, False])
            next_uid += 1
        items.append(st_items)

    # Track UIDs that serve as subroutine targets (cannot be replaced by a CALL in later passes)
    target_uids: set[int] = set()

    for min_bytes in (32, 12, 4):
        new_items: List[List[list]] = [[] for _ in range(n_streams)]
        pair_index: Dict[Tuple[bytes, bytes], List[Tuple[int, int]]] = {}
        approx_pos: List[List[int]] = [[] for _ in range(n_streams)]
        cur_approx = header_size

        for cur_s in range(n_streams):
            src = items[cur_s]
            n_src = len(src)
            pos = 0
            last_call_uid: Optional[int] = None

            while pos < n_src:
                cur_it = src[pos]
                if cur_it[0] != "TOK":
                    approx_pos[cur_s].append(cur_approx)
                    new_items[cur_s].append(cur_it)
                    if cur_it[0] == "BARRIER":
                        cur_approx += len(cur_it[2])
                        last_call_uid = None
                    else:
                        cur_approx += 2
                        last_call_uid = cur_it[2]
                    pos += 1
                    continue

                # Only attempt to replace a span starting at pos if pos is NOT part of an
                # already-defined subroutine (target, locked interior, or $FC terminator).
                can_replace_here = (
                    cur_it[1] not in target_uids and not cur_it[3] and not cur_it[4]
                )
                best_saving = 0
                best_match: Optional[Tuple[int, int, int]] = None  # (ts, s_idx, m_len)

                if (
                    can_replace_here
                    and pos + 1 < n_src
                    and src[pos + 1][0] == "TOK"
                    and src[pos + 1][1] not in target_uids
                    and not src[pos + 1][3]
                    and not src[pos + 1][4]
                ):
                    key = (cur_it[2], src[pos + 1][2])
                    cands = pair_index.get(key)
                    if cands:
                        # Check both earliest (long unfragmented definitions) and most recent ($D3)
                        if len(cands) <= 128:
                            probe = cands
                        else:
                            probe = cands[:64] + cands[-64:]
                        for ts, s_idx in probe:
                            t_items = new_items[ts]
                            t_len = len(t_items)
                            matched_bytes = 0
                            k = 0
                            while pos + k < n_src and s_idx + k < t_len:
                                s_it = src[pos + k]
                                if (
                                    s_it[0] != "TOK"
                                    or s_it[1] in target_uids
                                    or s_it[3]
                                    or s_it[4]
                                ):
                                    break
                                t_it = t_items[s_idx + k]
                                if t_it[0] != "TOK" or t_it[2] != s_it[2]:
                                    break
                                matched_bytes += len(t_it[2])
                                if k >= 1 and matched_bytes >= min_bytes and not t_it[4]:
                                    ret_cost = 0 if t_it[3] else 1
                                    t_uid = t_items[s_idx][1]
                                    if last_call_uid == t_uid:
                                        call_cost = 1
                                    elif (cur_approx - approx_pos[ts][s_idx]) <= 245:
                                        call_cost = 2
                                    else:
                                        call_cost = 3
                                    saving = matched_bytes - (call_cost + ret_cost)
                                    if saving > best_saving:
                                        best_saving = saving
                                        best_match = (ts, s_idx, k + 1)
                                if t_it[3]:  # cannot cross an existing $FC terminator
                                    break
                                k += 1

                if best_match is not None:
                    ts, s_idx, m_len = best_match
                    t_items = new_items[ts]
                    t_uid = t_items[s_idx][1]
                    target_uids.add(t_uid)
                    for j in range(s_idx, s_idx + m_len - 1):
                        t_items[j][4] = True  # lock interior
                    t_items[s_idx + m_len - 1][3] = True  # mark $FC end
                    approx_pos[cur_s].append(cur_approx)
                    new_items[cur_s].append(["CALL", next_uid, t_uid])
                    next_uid += 1
                    cur_approx += 2
                    last_call_uid = t_uid
                    pos += m_len
                else:
                    cur_idx = len(new_items[cur_s])
                    approx_pos[cur_s].append(cur_approx)
                    new_items[cur_s].append(cur_it)
                    cur_approx += len(cur_it[2]) + (1 if cur_it[3] else 0)
                    if cur_idx > 0:
                        prev_it = new_items[cur_s][cur_idx - 1]
                        if prev_it[0] == "TOK" and not prev_it[3]:
                            pair_index.setdefault((prev_it[2], cur_it[2]), []).append(
                                (cur_s, cur_idx - 1)
                            )
                    pos += 1

        items = new_items

    # Pass 2: Converge exact byte offsets so $D7 (1B) / $D3 (2B) / $FD (3B) are exact
    call_sizes: List[Dict[int, int]] = [{} for _ in range(n_streams)]
    for s in range(n_streams):
        last_uid: Optional[int] = None
        for idx, it in enumerate(items[s]):
            if it[0] == "BARRIER":
                last_uid = None
            elif it[0] == "CALL":
                t_uid = it[2]
                call_sizes[s][idx] = 1 if t_uid == last_uid else 3
                last_uid = t_uid

    uid_offsets: Dict[int, int] = {}
    stream_starts: List[int] = [0] * n_streams
    for _ in range(12):
        off = header_size
        uid_offsets.clear()
        for s in range(n_streams):
            stream_starts[s] = off
            for idx, it in enumerate(items[s]):
                uid_offsets[it[1]] = off
                if it[0] == "TOK":
                    off += len(it[2]) + (1 if it[3] else 0)
                elif it[0] == "BARRIER":
                    off += len(it[2])
                else:
                    off += call_sizes[s][idx]

        changed = False
        for s in range(n_streams):
            last_uid = None
            for idx, it in enumerate(items[s]):
                if it[0] == "BARRIER":
                    last_uid = None
                elif it[0] == "CALL":
                    t_uid = it[2]
                    t_off = uid_offsets[t_uid]
                    c_off = uid_offsets[it[1]]
                    if t_uid == last_uid:
                        new_sz = 1
                    elif 1 <= (c_off - t_off) <= 255:
                        new_sz = 2
                    else:
                        new_sz = 3
                    if new_sz != call_sizes[s][idx]:
                        call_sizes[s][idx] = new_sz
                        changed = True
                    last_uid = t_uid
        if not changed:
            break

    # Emit final binary song with exact pointers
    out = bytearray([DEVICE_MINDSET_CSP, n_streams])
    for s in range(n_streams):
        out.extend(struct.pack("<H", stream_starts[s]))

    for s in range(n_streams):
        for idx, it in enumerate(items[s]):
            if it[0] == "TOK":
                out.extend(it[2])
                if it[3]:
                    out.append(0xFC)
            elif it[0] == "BARRIER":
                out.extend(it[2])
            else:
                t_off = uid_offsets[it[2]]
                c_off = len(out)
                sz = call_sizes[s][idx]
                if sz == 1:
                    out.append(0xD7)
                elif sz == 2:
                    dist = c_off - t_off
                    assert 1 <= dist <= 255
                    out.extend((0xD3, dist))
                else:
                    out.extend(struct.pack("<BH", 0xFD, t_off))

    packed = bytes(out)

    # Strict round-trip verification: every stream must expand identically to input
    for s in range(n_streams):
        ptr = struct.unpack_from("<H", packed, 2 + 2 * s)[0]
        expanded = _expand_packed_stream(packed, ptr)
        if expanded != streams[s]:
            raise RuntimeError(
                f"Internal LZ pack verification failed on stream {s}: "
                f"expanded {len(expanded)} B != raw {len(streams[s])} B"
            )
    return packed


def pack_csp_song(streams: List[bytes], compress: bool = True) -> bytes:
    """Pack 1..6 encoded streams into a DEVICE_MINDSET_CSP (4) binary song."""
    if not (1 <= len(streams) <= 6):
        raise ValueError(f"Expected 1..6 streams, got {len(streams)}")
    if compress:
        packed = compress_streams_lz(streams)
        flat_size = 2 + 2 * len(streams) + sum(len(s) for s in streams)
        if len(packed) < flat_size:
            return packed
    header_size = 2 + 2 * len(streams)
    out = bytearray([DEVICE_MINDSET_CSP, len(streams)])
    offset = header_size
    for st in streams:
        out.extend(struct.pack("<H", offset))
        offset += len(st)
    for st in streams:
        out.extend(st)
    return bytes(out)


# ---------------------------------------------------------------------------
# Pure-Python Standard MIDI File (SMF Format 0 & 1) Parser
# ---------------------------------------------------------------------------

def _read_vlq(data: bytes, pos: int) -> Tuple[int, int]:
    val = 0
    while True:
        b = data[pos]
        pos += 1
        val = (val << 7) | (b & 0x7F)
        if not (b & 0x80):
            return val, pos


@dataclass
class MidiEvent:
    tick: int
    kind: str  # "note_on", "note_off", "program", "tempo"
    ch: int = 0
    a: int = 0
    b: int = 0


def parse_midi(data: bytes) -> Tuple[int, List[MidiEvent]]:
    if len(data) < 14 or data[0:4] != b"MThd":
        raise ValueError("Not a valid Standard MIDI file (missing MThd header)")
    hdr_len = struct.unpack_from(">I", data, 4)[0]
    _fmt, ntrks, division = struct.unpack_from(">HHH", data, 8)
    if division & 0x8000:
        raise ValueError("SMPTE MIDI time division is not supported")
    pos = 8 + hdr_len
    events: List[MidiEvent] = []

    for _ in range(ntrks):
        if pos + 8 > len(data) or data[pos:pos + 4] != b"MTrk":
            break
        trk_len = struct.unpack_from(">I", data, pos + 4)[0]
        pos += 8
        end = min(len(data), pos + trk_len)
        tick = 0
        running_status = 0

        while pos < end:
            delta, pos = _read_vlq(data, pos)
            tick += delta
            if pos >= end:
                break
            b = data[pos]
            if b & 0x80:
                status = b
                pos += 1
                if status < 0xF0:
                    running_status = status
            else:
                status = running_status

            if status == 0xFF:  # Meta event
                if pos >= end:
                    break
                mtype = data[pos]
                pos += 1
                mlen, pos = _read_vlq(data, pos)
                mdata = data[pos:pos + mlen]
                pos += mlen
                if mtype == 0x51 and len(mdata) == 3:
                    tempo = (mdata[0] << 16) | (mdata[1] << 8) | mdata[2]
                    events.append(MidiEvent(tick, "tempo", a=tempo))
                elif mtype == 0x2F:
                    break
            elif status in (0xF0, 0xF7):  # SysEx
                slen, pos = _read_vlq(data, pos)
                pos += slen
            else:
                hi = status & 0xF0
                ch = status & 0x0F
                if hi in (0xC0, 0xD0):
                    d1 = data[pos]
                    pos += 1
                    if hi == 0xC0:
                        events.append(MidiEvent(tick, "program", ch=ch, a=d1))
                elif hi in (0x80, 0x90, 0xA0, 0xB0, 0xE0):
                    d1 = data[pos]
                    d2 = data[pos + 1]
                    pos += 2
                    if hi == 0x90 and d2 > 0:
                        events.append(MidiEvent(tick, "note_on", ch=ch, a=d1, b=d2))
                    elif hi == 0x80 or (hi == 0x90 and d2 == 0):
                        events.append(MidiEvent(tick, "note_off", ch=ch, a=d1, b=d2))
                else:
                    break
        pos = end

    events.sort(key=lambda e: e.tick)
    return division, events


def gm_drum_to_csp(note: int) -> Tuple[float, int, int, int]:
    """Map GM channel 10 percussion note -> (hz, noise_mask, sine_mask, decay_frames)."""
    if note in (35, 36):          # Bass Drum / Kick
        return (145.0, 0x18, 0xFF, 6)
    if note in (38, 40, 37, 39):  # Snare / Side Stick / Clap
        return (620.0, 0xFF, 0x3F, 7)
    if note in (42, 44):          # Closed / Pedal Hi-Hat
        return (1550.0, 0xFF, 0xFF, 3)
    if note in (46, 49, 51, 52, 55, 57, 59):  # Open Hat / Cymbals
        return (1350.0, 0xFF, 0xFF, 9)
    if note in (41, 43, 45, 47, 48, 50):      # Toms
        tom_hz = 170.0 + (note - 41) * 28.0
        return (tom_hz, 0x3F, 0xFF, 6)
    return (800.0, 0xDF, 0xFF, 5)


def gm_program_to_smask(prog: int) -> int:
    """Pick a Mindset Mode 2 Sine Address Mask matching GM instrument brightness."""
    if 80 <= prog <= 87:   # Synth Lead -> sawtooth/ramp harmonics
        return 0x3F
    if 56 <= prog <= 63:   # Brass -> warm bright wave
        return 0x7F
    if 24 <= prog <= 39:   # Guitar / Bass -> rich odd/even blend
        return 0x7F
    if 48 <= prog <= 55:   # Strings / Ensemble -> gentle bright
        return 0xDF
    return 0xFF            # Pure sine (keys, flutes, pads)


def convert_midi_to_csp(
    midi_bytes: bytes,
    lpf_fold_hz: float = 2400.0,
    vibrato: bool = True,
    max_seconds: float = 0.0,
    num_streams: int = 6,
    compress: bool = True,
) -> Tuple[bytes, dict]:
    division, events = parse_midi(midi_bytes)
    if not events:
        raise ValueError("MIDI file contains no musical events")

    # Convert MIDI ticks to Mindset 72.73 Hz frame indices using tempo map
    tempo = 500000  # default 120 BPM (us/quarter)
    last_tick = 0
    cur_sec = 0.0
    frame_events: Dict[int, List[MidiEvent]] = {}
    max_frame = 0

    for ev in events:
        dt = ev.tick - last_tick
        if dt > 0:
            cur_sec += (dt * (tempo / 1_000_000.0)) / division
            last_tick = ev.tick
        if ev.kind == "tempo":
            tempo = ev.a
            continue
        if max_seconds > 0.0 and cur_sec > max_seconds:
            break
        fr = int(round(cur_sec * TICK_HZ))
        frame_events.setdefault(fr, []).append(ev)
        if fr > max_frame:
            max_frame = fr

    total_frames = max_frame + 12

    # Active note trackers
    melodic_active: Dict[Tuple[int, int], Tuple[int, int]] = {}  # (ch, note) -> (vel, order)
    ch_program: Dict[int, int] = {}
    note_seq = 0
    drum_state = {"vol": 0, "hz": 500.0, "nmask": 0xFF, "smask": 0xFF, "ttl": 0}

    encs = [StreamEncoder() for _ in range(6)]
    for e in encs:
        e.mark_loop()

    # Initial Mindset CSP register state emitted on Stream 0
    cur_vregs: Dict[int, int] = {}
    init_vregs = [
        (VREG_OB_MOD1, 0x00),
        (VREG_OB_MOD2, 0x10 if vibrato else 0x00),  # optional subtle FM vibrato on Voice 1
        (VREG_OB_V1_FM_LO, 0x03 if vibrato else 0x00),
        (VREG_ST_MOD1, 0x00),
        (VREG_ST_MOD2, 0x00),
        (VREG_ST_V1_NMASK, 0xFF),
        (VREG_ST_V2_NMASK, 0x00),
        (VREG_ST_V1_SMASK, 0xFF),
        (VREG_ST_V2_SMASK, 0x7F),
    ]
    for op, val in init_vregs:
        cur_vregs[op] = val

    first_frame = True
    voices_used = set()

    for fr in range(total_frames):
        for ev in frame_events.get(fr, ()):
            if ev.kind == "program":
                ch_program[ev.ch] = ev.a
            elif ev.kind == "note_on":
                if ev.ch == 9:  # GM Percussion
                    hz, nmask, smask, ttl = gm_drum_to_csp(ev.a)
                    drum_state.update(
                        vol=vel_to_vol15(ev.b), hz=hz, nmask=nmask, smask=smask, ttl=ttl
                    )
                else:
                    note_seq += 1
                    melodic_active[(ev.ch, ev.a)] = (ev.b, note_seq)
            elif ev.kind == "note_off":
                if ev.ch != 9:
                    melodic_active.pop((ev.ch, ev.a), None)

        # Allocate up to 5 melodic voices cleanly:
        #   - Highest note -> Stream 1 (on-board V1 lead)
        #   - Lowest note  -> Stream 3 (on-board V3 bass)
        #   - Remaining sorted by recency -> Stream 2 (on-board V2), Stream 5 (stereo V2), Stream 6 (stereo V3)
        notes = sorted(melodic_active.items(), key=lambda kv: (kv[0][1], kv[1][1]))
        assigned: List[Optional[Tuple[int, int, int]]] = [None] * 6  # (ch, note, vel)

        if notes:
            # Highest pitch -> lead (Stream 1 = idx 0)
            (ch_hi, n_hi), (v_hi, _) = notes[-1]
            assigned[0] = (ch_hi, n_hi, v_hi)
            rest = notes[:-1]
            if rest:
                # Lowest pitch -> bass (Stream 3 = idx 2)
                (ch_lo, n_lo), (v_lo, _) = rest[0]
                assigned[2] = (ch_lo, n_lo, v_lo)
                rest = rest[1:]
            # Fill Streams 2 (idx 1), 5 (idx 4), 6 (idx 5) by recency
            rest.sort(key=lambda kv: kv[1][1], reverse=True)
            for slot_idx, ((ch_m, n_m), (v_m, _)) in zip((1, 4, 5), rest):
                assigned[slot_idx] = (ch_m, n_m, v_m)

        # Stream 4 (idx 3) = percussion (Mode 2 V1 with noise/sine mask)
        vreg_updates: List[Tuple[int, int]] = []
        if first_frame:
            vreg_updates.extend(init_vregs)
            first_frame = False

        if drum_state["ttl"] > 0:
            d_vol = max(1, int(round(drum_state["vol"] * (drum_state["ttl"] / 7.0))))
            d_vol = min(15, d_vol)
            d_pitch = hz_to_mode2(drum_state["hz"], lpf_fold_hz=lpf_fold_hz)
            for op, val in (
                (VREG_ST_V1_NMASK, drum_state["nmask"]),
                (VREG_ST_V1_SMASK, drum_state["smask"]),
            ):
                if cur_vregs.get(op) != val:
                    cur_vregs[op] = val
                    vreg_updates.append((op, val))
            drum_state["ttl"] -= 1
            voices_used.add(4)
        else:
            d_vol = 0
            d_pitch = 0

        # Update Stereo V2 sine mask if Stream 5 changes instrument
        if assigned[4] is not None:
            smask = gm_program_to_smask(ch_program.get(assigned[4][0], 0))
            if cur_vregs.get(VREG_ST_V2_SMASK) != smask:
                cur_vregs[VREG_ST_V2_SMASK] = smask
                vreg_updates.append((VREG_ST_V2_SMASK, smask))

        # Emit all 6 streams
        for idx in range(6):
            vr = vreg_updates if idx == 0 else None
            if idx == 3:
                encs[idx].emit_frame(d_vol, d_pitch, vr)
            elif assigned[idx] is not None:
                _ch, note, vel = assigned[idx]
                hz = midi_note_to_hz(note)
                pitch = (
                    hz_to_mode1(hz, lpf_fold_hz=lpf_fold_hz)
                    if idx < 3
                    else hz_to_mode2(hz, lpf_fold_hz=lpf_fold_hz)
                )
                encs[idx].emit_frame(vel_to_vol15(vel), pitch, vr)
                voices_used.add(idx + 1)
            else:
                encs[idx].emit_frame(0, 0, vr)

    streams = [e.finish(loop=True) for e in encs[:num_streams]]
    flat_bytes = 2 + 2 * len(streams) + sum(len(s) for s in streams)
    packed = pack_csp_song(streams, compress=compress)
    info = {
        "source": "MIDI",
        "frames": total_frames,
        "duration_sec": total_frames / TICK_HZ,
        "streams": len(streams),
        "voices_used": sorted(v for v in voices_used if v <= num_streams),
        "flat_bytes": flat_bytes,
        "size_bytes": len(packed),
    }
    return packed, info


# ---------------------------------------------------------------------------
# Planet X3 T_*.BIN (DEVICE_TANDY = 2) -> Native DEVICE_MINDSET_CSP = 4 Upgrader
# ---------------------------------------------------------------------------

def decode_tandy_bin(data: bytes, max_frames: int = 30000) -> List[dict]:
    """Decode a DEVICE_TANDY (2) soundsys.s song into per-frame tone/noise snapshots."""
    if len(data) < 10 or data[0] != DEVICE_TANDY:
        raise ValueError(f"Expected DEVICE_TANDY (2) header, got {data[0] if data else 'empty'}")
    nch = data[1]
    if not (1 <= nch <= 6):
        raise ValueError(f"Invalid channel count {nch}")

    ch_state = []
    for i in range(nch):
        ptr = struct.unpack_from("<H", data, 2 + 2 * i)[0]
        ch_state.append({
            "wait": 0, "vol": 15, "ret": 0, "ptr": ptr,
            "loop": ptr, "pitch1": 0, "pitch2": 0, "refprev": 0, "looped": False,
        })
    regs = bytearray(36)
    frames: List[dict] = []

    for _ in range(max_frames):
        all_looped = True
        for st in ch_state:
            if not st["looped"]:
                all_looped = False
            if st["wait"] > 0:
                st["wait"] -= 1
                if st["wait"] > 0:
                    continue
            si = st["ptr"]
            if si == 0:
                continue
            while True:
                if si >= len(data):
                    si = 0
                    break
                op = data[si]
                si += 1
                if op < 0xC0:
                    st["wait"] = op
                    break
                elif op <= 0xCF:
                    st["vol"] = op & 0x0F
                elif op == 0xD0:
                    st["vol"] = op
                    st["pitch1"] = (st["pitch1"] & 0xFF00) | data[si]
                    si += 1
                    break
                elif op == 0xD1:
                    st["vol"] = op
                    st["pitch1"] = (st["pitch1"] & 0x00FF) | (data[si] << 8)
                    si += 1
                    break
                elif op == 0xD2:
                    st["vol"] = op
                    st["pitch1"] = struct.unpack_from("<H", data, si)[0]
                    si += 2
                    break
                elif op == 0xD3:
                    off = data[si]
                    si += 1
                    st["ret"] = si
                    si = (si - 2 - off) & 0xFFFF
                    st["refprev"] = si
                elif op == 0xD4:
                    st["pitch2"] = (st["pitch2"] & 0xFF00) | data[si]
                    si += 1
                    break
                elif op == 0xD5:
                    st["pitch2"] = (st["pitch2"] & 0x00FF) | (data[si] << 8)
                    si += 1
                    break
                elif op == 0xD6:
                    st["pitch2"] = struct.unpack_from("<H", data, si)[0]
                    si += 2
                    break
                elif op == 0xD7:
                    st["ret"] = si
                    si = st["refprev"]
                elif 0xD8 <= op <= 0xFB:
                    regs[op - 0xD8] = data[si]
                    si += 1
                elif op == 0xFC:
                    if st["ret"]:
                        si = st["ret"]
                        st["ret"] = 0
                elif op == 0xFD:
                    target = struct.unpack_from("<H", data, si)[0]
                    si += 2
                    st["ret"] = si
                    si = target
                    st["refprev"] = si
                elif op == 0xFE:
                    st["loop"] = si
                elif op == 0xFF:
                    st["looped"] = True
                    si = st["loop"]
            st["ptr"] = si

        if all_looped and len(frames) > 0:
            break

        # Extract SN76489 10-bit dividers & attenuations from ch 0..3
        tones = []
        for idx in range(min(3, nch)):
            p2 = ch_state[idx]["pitch2"]
            b0 = p2 & 0xFF
            b1 = (p2 >> 8) & 0xFF
            div = ((b1 & 0x3F) << 4) | (b0 & 0x0F)
            atten = ch_state[idx]["vol"] & 0x0F
            tones.append((div, atten))
        while len(tones) < 3:
            tones.append((0, 15))
        n_atten = (ch_state[3]["vol"] & 0x0F) if nch >= 4 else 15
        n_mode = regs[0] & 0x07
        frames.append({"tones": tones, "n_atten": n_atten, "n_mode": n_mode})

    return frames


def convert_tandy_to_csp(
    raw_bytes: bytes,
    lpf_fold_hz: float = 2400.0,
    vibrato: bool = True,
    num_streams: int = 6,
    compress: bool = True,
) -> Tuple[bytes, dict]:
    data, was_zx7 = maybe_decompress_zx7(raw_bytes)
    frames = decode_tandy_bin(data)
    if not frames:
        raise ValueError("Decoded 0 frames from Tandy input")

    encs = [StreamEncoder() for _ in range(6)]
    for e in encs:
        e.mark_loop()

    cur_nmask = -1
    cur_smask = -1
    first = True

    noise_hz_lut = [1395.0, 698.0, 349.0]

    for f in frames:
        vregs: List[Tuple[int, int]] = []
        if first:
            vregs.extend([
                (VREG_OB_MOD1, 0x00),
                (VREG_OB_MOD2, 0x10 if vibrato else 0x00),
                (VREG_OB_V1_FM_LO, 0x02 if vibrato else 0x00),
                (VREG_ST_MOD1, 0x00),
                (VREG_ST_MOD2, 0x00),
                (VREG_ST_V2_NMASK, 0x00),
                (VREG_ST_V2_SMASK, 0x7F),  # warm harmonic stereo voice 2
            ])
            first = False

        # On-board Voices 1..3 = Tones 1..3
        t3_hz = 0.0
        for idx in range(3):
            div, atten = f["tones"][idx]
            vol = 15 - atten
            hz = (111860.78 / div) if div > 0 else 0.0
            if idx == 2:
                t3_hz = hz
            pitch_m1 = hz_to_mode1(hz, lpf_fold_hz=lpf_fold_hz)
            encs[idx].emit_frame(vol, pitch_m1, vregs if idx == 0 else None)

        # Stereo Voice 1 (Stream 4) = Noise channel with hardware noise/sine mask
        n_vol = 15 - f["n_atten"]
        n_mode = f["n_mode"]
        n_white = bool(n_mode & 4)
        n_rate = n_mode & 3
        nmask = 0xFF if n_white else 0x00
        smask = 0xFF if n_white else 0x3F
        n_vregs: List[Tuple[int, int]] = []
        if nmask != cur_nmask:
            cur_nmask = nmask
            n_vregs.append((VREG_ST_V1_NMASK, nmask))
        if smask != cur_smask:
            cur_smask = smask
            n_vregs.append((VREG_ST_V1_SMASK, smask))
        n_hz = t3_hz if n_rate == 3 else noise_hz_lut[n_rate]
        encs[3].emit_frame(n_vol, hz_to_mode2(n_hz, lpf_fold_hz=lpf_fold_hz), n_vregs)

        # Stereo Voices 2 & 3 (Streams 5 & 6) = detuned/rich stereo fill of Tones 2 & 3
        for st_idx, t_idx in ((4, 1), (5, 2)):
            div, atten = f["tones"][t_idx]
            vol = max(0, (15 - atten) - 2) if atten < 15 else 0
            hz = (111860.78 / div) if div > 0 else 0.0
            # Subtle 1.003x stereo chorus detune on Voice 2
            if st_idx == 4 and hz > 0.0:
                hz *= 1.003
            encs[st_idx].emit_frame(vol, hz_to_mode2(hz, lpf_fold_hz=lpf_fold_hz))

    streams = [e.finish(loop=True) for e in encs[:num_streams]]
    flat_bytes = 2 + 2 * len(streams) + sum(len(s) for s in streams)
    packed = pack_csp_song(streams, compress=compress)
    info = {
        "source": "TANDY_ZX7" if was_zx7 else "TANDY",
        "frames": len(frames),
        "duration_sec": len(frames) / TICK_HZ,
        "streams": len(streams),
        "voices_used": list(range(1, num_streams + 1)),
        "flat_bytes": flat_bytes,
        "size_bytes": len(packed),
    }
    return packed, info


# ---------------------------------------------------------------------------
# Built-in 6-Voice Native Mindset CSP Showcase Demo Generator (--demo)
# ---------------------------------------------------------------------------

def generate_demo_csp(num_streams: int = 6, compress: bool = True) -> Tuple[bytes, dict]:
    """Generate a 6-voice sci-fi chiptune showcase exercising all Mindset CSP features:
      - Stream 1 (OB V1): Lead melody with subtle hardware FM vibrato
      - Stream 2 (OB V2): Arpeggiated chords
      - Stream 3 (OB V3): Driving synth bass
      - Stream 4 (ST V1 / Mono V4 fallback): Hardware noise-masked kick/snare/hi-hat
      - Stream 5 (ST V2): Ramp-wave (sine mask 0x3F) counter-melody
      - Stream 6 (ST V3): Stereo pad/fifth harmony
    """
    step_frames = 10  # ~7.27 steps/sec (~109 BPM sixteenth-ish groove)
    total_steps = 64  # ~8.8 second looping theme

    # A minor / Dorian sci-fi progression: Am -> F -> G -> Em
    lead_notes = [
        69, 0, 72, 76,  79, 0, 76, 72,   74, 0, 72, 69,  71, 0, 67, 0,
        69, 0, 72, 76,  81, 0, 79, 76,   74, 76, 74, 72, 69, 0, 0, 0,
        65, 0, 69, 72,  76, 0, 72, 69,   67, 0, 71, 74,  79, 0, 74, 71,
        69, 0, 72, 76,  79, 76, 74, 72,  71, 0, 67, 64,  69, 0, 0, 0,
    ]
    arp_chords = [
        [57, 60, 64, 69],  # Am
        [57, 60, 64, 69],
        [53, 57, 60, 65],  # F
        [55, 59, 62, 67],  # G
        [57, 60, 64, 69],  # Am
        [53, 57, 60, 65],  # F
        [55, 59, 62, 67],  # G
        [52, 55, 59, 64],  # Em
    ]
    bass_roots = [45, 45, 41, 43, 45, 41, 43, 40]  # A2, A2, F2, G2, A2, F2, G2, E2

    encs = [StreamEncoder() for _ in range(6)]
    for e in encs:
        e.mark_loop()

    first = True
    cur_nmask = -1
    cur_smask = -1

    for step in range(total_steps):
        bar = step // 8
        beat = step % 8
        chord = arp_chords[bar]
        lead = lead_notes[step]
        arp = chord[step % 4]
        bass = bass_roots[bar] + (12 if (step % 2 == 1) else 0)
        counter = chord[(step + 2) % 4] + 12
        pad = chord[2]

        # Percussion pattern: Kick on 0,4; Snare on 2,6; Hi-hat on odd steps
        if beat in (0, 4):
            drum = (145.0, 0x18, 0xFF, 15, 5)
        elif beat in (2, 6):
            drum = (620.0, 0xFF, 0x3F, 14, 6)
        else:
            drum = (1500.0, 0xFF, 0xFF, 9, 3)

        for sub in range(step_frames):
            vregs: List[Tuple[int, int]] = []
            if first:
                vregs.extend([
                    (VREG_OB_MOD1, 0x00),
                    (VREG_OB_MOD2, 0x10),       # subtle FM vibrato on Voice 1
                    (VREG_OB_V1_FM_LO, 0x03),
                    (VREG_ST_MOD1, 0x00),
                    (VREG_ST_MOD2, 0x00),
                    (VREG_ST_V2_NMASK, 0x00),
                    (VREG_ST_V2_SMASK, 0x3F),   # ramp-wave timbre on Stereo V2
                ])
                first = False

            # Stream 1: Lead with natural note decay
            l_vol = max(0, 14 - (sub // 3)) if lead else 0
            encs[0].emit_frame(l_vol, hz_to_mode1(midi_note_to_hz(lead)) if lead else 0, vregs)

            # Stream 2: Crisp arpeggio
            a_vol = max(0, 10 - sub) if sub < 7 else 0
            encs[1].emit_frame(a_vol, hz_to_mode1(midi_note_to_hz(arp)))

            # Stream 3: Driving bass
            b_vol = 13 if sub < 7 else 6
            encs[2].emit_frame(b_vol, hz_to_mode1(midi_note_to_hz(bass)))

            # Stream 4: Hardware noise/sine percussion
            d_hz, d_nmask, d_smask, d_base_vol, d_len = drum
            d_vregs: List[Tuple[int, int]] = []
            if d_nmask != cur_nmask:
                cur_nmask = d_nmask
                d_vregs.append((VREG_ST_V1_NMASK, d_nmask))
            if d_smask != cur_smask:
                cur_smask = d_smask
                d_vregs.append((VREG_ST_V1_SMASK, d_smask))
            d_vol = max(0, d_base_vol - sub * 2) if sub < d_len else 0
            encs[3].emit_frame(d_vol, hz_to_mode2(d_hz), d_vregs)

            # Stream 5: Stereo ramp-wave counter-melody
            c_vol = 10 if (step % 2 == 0 and sub < 8) else 0
            encs[4].emit_frame(c_vol, hz_to_mode2(midi_note_to_hz(counter)))

            # Stream 6: Stereo pad
            encs[5].emit_frame(8, hz_to_mode2(midi_note_to_hz(pad)))

    streams = [e.finish(loop=True) for e in encs[:num_streams]]
    flat_bytes = 2 + 2 * len(streams) + sum(len(s) for s in streams)
    packed = pack_csp_song(streams, compress=compress)
    total_frames = total_steps * step_frames
    info = {
        "source": "DEMO",
        "frames": total_frames,
        "duration_sec": total_frames / TICK_HZ,
        "streams": len(streams),
        "voices_used": list(range(1, num_streams + 1)),
        "flat_bytes": flat_bytes,
        "size_bytes": len(packed),
    }
    return packed, info


def _convert_single_file(in_path: str, out_path: str, args: argparse.Namespace) -> None:
    with open(in_path, "rb") as f:
        raw = f.read()
    if raw[:4] == b"MThd":
        packed, info = convert_midi_to_csp(
            raw,
            lpf_fold_hz=args.lpf_fold,
            vibrato=not args.no_vibrato,
            max_seconds=args.max_sec,
            num_streams=args.streams,
            compress=not args.no_pack,
        )
    else:
        packed, info = convert_tandy_to_csp(
            raw,
            lpf_fold_hz=args.lpf_fold,
            vibrato=not args.no_vibrato,
            num_streams=args.streams,
            compress=not args.no_pack,
        )
    _write_csp_output(packed, info, out_path, args.zx7)


def _write_csp_output(packed: bytes, info: dict, out_path: str, use_zx7: bool) -> None:
    if len(packed) > MAX_SONG_BYTES:
        print(
            f"WARNING: Uncompressed size {len(packed)} bytes exceeds px3_ose ssy_mus_data_size ({MAX_SONG_BYTES} bytes)! "
            f"Try --streams 4 or --max-sec to fit within 32 KiB.",
            file=sys.stderr,
        )

    out_bytes = compress_zx7(packed) if use_zx7 else packed
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(out_bytes)

    zx7_note = f", ZX7={len(out_bytes)} B" if use_zx7 else ""
    pack_note = (
        f"packed={info['size_bytes']} B (flat={info['flat_bytes']} B, "
        f"-{100.0 * (1.0 - info['size_bytes'] / max(1, info['flat_bytes'])):.1f}%)"
        if info["size_bytes"] < info["flat_bytes"]
        else f"raw={info['size_bytes']} B"
    )
    print(
        f"[mid2csp] {info['source']} -> {out_path}: "
        f"{info['frames']} frames ({info['duration_sec']:.2f}s @ {TICK_HZ:.2f} Hz), "
        f"{info['streams']} streams, voices={info['voices_used']}, "
        f"{pack_note}{zx7_note}"
    )


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Convert MIDI (.mid) or Tandy (T_*.BIN) tracks (or a directory of tracks) to native Mindset CSP (DEVICE_MINDSET_CSP = 4) for px3_ose."
    )
    ap.add_argument("input", nargs="?", help="Input .mid, T_*.BIN file, or directory of soundtrack files (omit with --demo)")
    ap.add_argument("-o", "--output", required=True, help="Output .bin file (or output directory when input is a directory)")
    ap.add_argument("--demo", action="store_true", help="Generate built-in 6-voice Mindset CSP showcase song")
    ap.add_argument("--zx7", action="store_true", help="Compress output with z88dk-zx7 for direct use in px3_ose")
    ap.add_argument("--no-vibrato", action="store_true", help="Disable subtle hardware FM vibrato on Voice 1")
    ap.add_argument("--no-pack", action="store_true", help="Disable native soundsys.s $D3/$FD/$D7/$FC pattern compression")
    ap.add_argument(
        "--streams",
        type=int,
        choices=(4, 6),
        default=6,
        help="Number of CSP streams: 6 (full Stereo, default) or 4 (compact 3 tones + percussion)",
    )
    ap.add_argument(
        "--lpf-fold",
        type=float,
        default=2400.0,
        help="Octave-fold notes above this Hz to stay in Mindset's analog LPF passband (default: 2400, 0=disable)",
    )
    ap.add_argument("--max-sec", type=float, default=0.0, help="Truncate MIDI conversion after N seconds (0=full song)")
    args = ap.parse_args()

    if args.demo:
        packed, info = generate_demo_csp(num_streams=args.streams, compress=not args.no_pack)
        _write_csp_output(packed, info, args.output, args.zx7)
        return 0

    if not args.input:
        ap.error("Provide an input .mid, T_*.BIN file, or directory, or pass --demo")

    if os.path.isdir(args.input):
        os.makedirs(args.output, exist_ok=True)
        entries = sorted(os.listdir(args.input))
        targets = [
            name for name in entries
            if (name.lower().startswith("t_") and name.lower().endswith(".bin"))
            or name.lower().endswith(".mid")
        ]
        if not targets:
            print(f"No t_*.bin or *.mid soundtrack files found in {args.input}", file=sys.stderr)
            return 1
        for name in targets:
            in_path = os.path.join(args.input, name)
            if name.lower().endswith(".mid"):
                stem = os.path.splitext(name)[0]
                out_name = (stem if stem.lower().startswith("t_") else f"t_{stem}") + ".bin"
            else:
                out_name = name
            _convert_single_file(in_path, os.path.join(args.output, out_name), args)
        print(f"[mid2csp] Converted {len(targets)} soundtrack file(s) into {args.output}")
        return 0

    _convert_single_file(args.input, args.output, args)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
