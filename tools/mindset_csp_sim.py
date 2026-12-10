#!/usr/bin/env python3
"""
mindset_csp_sim.py - Offline 1984 Mindset CSP & Mindset_MiSTer rtl/mindset_sound.sv
                     synthesizer, WAV previewer, and acoustic analyzer for px3_ose.

Faithfully models:
  - Mindset i8042 Custom Sound Processor (CSP) Mode 1 (4 voices, count = Hz * 6.5536,
    AM/FM/FM-ramp/Attack-Decay) and Mode 2 (3 voices, count = Hz * 8.0282, 10 kHz
    Noise Mask XOR & Sine Table Address Mask)
  - thePublicer/Mindset_MiSTer rtl/mindset_sound.sv analog output stage:
      signed(P1 - 0x80) * unsigned(P2) multiplying DAC with TDM voice averaging
      and 4-pole cascaded analog reconstruction low-pass filter:
        --lpf mister : exact rtl/mindset_sound.sv (>>> 5 @ 375 kHz, pole 1865 Hz, -3dB @ 811 Hz)
        --lpf bright : proposed tuned LPF         (>>> 4 @ 375 kHz, pole 3730 Hz, -3dB @ 1622 Hz)
        --lpf off    : unfiltered TDM DAC output
  - Exact src/audio/tnd_mindset.s driver logic for:
      * DEVICE_TANDY (header 2, T_*.BIN, raw or ZX7)
      * DEVICE_MINDSET_CSP (header 4, native 6-voice CSP tracks, raw or ZX7)
      * SOUNDS.BIN SFX (--sfx N, raw or ZX7)

Zero external Python dependencies (uses z88dk-dzx7 only when input is ZX7-compressed).
"""

from __future__ import annotations

import argparse
import array
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import wave
from typing import Dict, List, Optional, Tuple

DEVICE_SPEAKER = 1
DEVICE_TANDY = 2
DEVICE_ADLIB = 3
DEVICE_MINDSET_CSP = 4

TICK_HZ = 65217.39 / 896.0  # 72.79 Hz: native 80186 Timer 0 Max Count A = 896 (INT 08h)

# Exact tables from src/audio/tnd_mindset.s
MINDSET_VOL_LUT = [
    0xFF, 0xCB, 0xA1, 0x80, 0x66, 0x51, 0x40, 0x33,
    0x29, 0x20, 0x1A, 0x14, 0x10, 0x0D, 0x0A, 0x00,
]
MINDSET_NOISE_FREQ_LUT = [11200, 5600, 2800]
MINDSET_NOISE_MASK_LUT = [0xFF, 0x7F, 0x1F, 0x3F]
MINDSET_MONO_PERC_LUT = [6200, 3100, 1350, 2200]

# Exact 22-entry virtual register map ($D8..$ED -> SSY_CH_REGS[0..21])
MINDSET_VREG_MAP = [
    # (csp_index 0=onboard/1=stereo, reg_offset 0..25)
    (0, 0), (0, 1), (0, 14), (0, 15), (0, 16), (0, 17),
    (0, 18), (0, 19), (0, 22), (0, 23), (0, 24), (0, 25),
    (1, 0), (1, 1), (1, 8), (1, 9), (1, 20), (1, 21),
    (1, 22), (1, 23), (1, 24), (1, 25),
]

# 256-entry unsigned 8-bit sine table (peaks at 0x40 = 0xFF and 0xC0 = 0x01, center 0x80)
SINE_TABLE_S8 = [int(round(127.0 * math.sin(2.0 * math.pi * i / 256.0))) for i in range(256)]


def maybe_decompress_zx7(data: bytes, is_sfx: bool = False) -> Tuple[bytes, bool]:
    if not is_sfx:
        if len(data) >= 4 and data[0] in (0, 1, 2, 3, 4) and 1 <= data[1] <= 6:
            nch = data[1]
            if len(data) >= 2 + 2 * nch:
                ptrs = [struct.unpack_from("<H", data, 2 + 2 * i)[0] for i in range(nch)]
                if all(2 + 2 * nch <= p < len(data) for p in ptrs):
                    return data, False
    else:
        if len(data) >= 4 and 1 <= data[1] <= 64:
            nsfx = data[1]
            if len(data) >= 2 + 2 * nsfx:
                ptrs = [struct.unpack_from("<H", data, 2 + 2 * i)[0] for i in range(nsfx)]
                if all(2 + 2 * nsfx <= p < len(data) for p in ptrs):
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


class FourPoleLPF:
    """4-pole cascaded analog reconstruction LPF matching rtl/mindset_sound.sv."""

    def __init__(self, sample_rate: int, mode: str) -> None:
        self.mode = mode
        self.y0 = self.y1 = self.y2 = self.y3 = 0.0
        if mode == "mister":
            # rtl/mindset_sound.sv: ce_12m / 32 = 375 kHz, alpha = 1/32 -> fc_pole = 1865.1 Hz
            fc_pole = (12_000_000.0 / 32.0) / (32.0 * 2.0 * math.pi)
            self.alpha = 1.0 - math.exp(-2.0 * math.pi * fc_pole / sample_rate)
        elif mode == "bright":
            # Proposed tuned LPF: alpha = 1/16 @ 375 kHz -> fc_pole = 3730.2 Hz
            fc_pole = (12_000_000.0 / 32.0) / (16.0 * 2.0 * math.pi)
            self.alpha = 1.0 - math.exp(-2.0 * math.pi * fc_pole / sample_rate)
        else:
            self.alpha = 1.0

    def step(self, x: float) -> float:
        if self.mode == "off":
            return x
        a = self.alpha
        y0 = self.y0 + a * (x - self.y0)
        y1 = self.y1 + a * (y0 - self.y1)
        y2 = self.y2 + a * (y1 - self.y2)
        y3 = self.y3 + a * (y2 - self.y3)
        self.y0, self.y1, self.y2, self.y3 = y0, y1, y2, y3
        return y3


class MindsetCSPChip:
    """Cycle-accurate behavioral model of one Mindset i8042 CSP chip (Mode 1 or Mode 2)."""

    def __init__(self, mode: int, sample_rate: int) -> None:
        self.mode = mode  # 1 (4 voices, /6.5536) or 2 (3 voices + masks, /8.0282)
        self.sample_rate = sample_rate
        self.nvoices = 4 if mode == 1 else 3
        self.div_factor = 6.5536 if mode == 1 else 8.0282
        self.regs = bytearray(26)
        if mode == 2:
            self.regs[20] = 0xFF
            self.regs[21] = 0xFF

        self.phase = [0.0] * self.nvoices
        self.am_phase = [0.0] * self.nvoices
        self.fm_phase = [0.0, 0.0]
        self.env_vol = [0.0] * self.nvoices
        self.env_attacking = [False] * self.nvoices
        self.mod_accum = 0.0
        self.noise_accum = 0.0
        self.noise_lfsr = 0xACE1
        self.noise_byte = 0
        self.ramp_freq = [0, 0]

    def _effective_freq_hz(self, count16: int) -> float:
        # Mindset Developer's Guide p. 5-4: 0..7FFFh rises, 8000h..FFFFh mirrors down
        c = count16 & 0xFFFF
        if c > 0x7FFF:
            c = 0xFFFF - c
        return c / self.div_factor

    def step_sample(self) -> float:
        """Synthesize one TDM-averaged multiplying DAC sample in [-32640, +32385]."""
        dt = 1.0 / self.sample_rate

        # Update ~10 kHz random noise generator (Mode 2)
        if self.mode == 2:
            self.noise_accum += dt * 10000.0
            if self.noise_accum >= 1.0:
                self.noise_accum -= int(self.noise_accum)
                lsb = self.noise_lfsr & 1
                self.noise_lfsr >>= 1
                if lsb:
                    self.noise_lfsr ^= 0xB400
                self.noise_byte = self.noise_lfsr & 0xFF

        # Update 3.2 ms modulation tick (Attack/Decay & FM frequency ramping)
        mod1 = self.regs[0]
        mod2 = self.regs[1]
        self.mod_accum += dt
        if self.mod_accum >= 0.0032:
            self.mod_accum -= 0.0032
            for v in range(self.nvoices):
                if mod1 & (1 << (v * 2)):
                    atk = self.regs[14 + v * 2]
                    dec = self.regs[15 + v * 2]
                    if self.env_attacking[v]:
                        nv = self.env_vol[v] + atk
                        if nv >= 255.0:
                            self.env_vol[v] = 255.0
                            self.env_attacking[v] = False
                        else:
                            self.env_vol[v] = nv
                    else:
                        self.env_vol[v] = max(0.0, self.env_vol[v] - dec)
            for v in range(2):
                if mod2 & (0x40 << v):
                    ramp = struct.unpack_from("<h", self.regs, 22 + v * 2)[0]
                    cur = struct.unpack_from("<H", self.regs, 2 + v * 2)[0]
                    cur = (cur + ramp) & 0xFFFF
                    struct.pack_into("<H", self.regs, 2 + v * 2, cur)

        # TDM average across active voice slots (matching i8042 4-voice/3-voice loop)
        total = 0.0
        for v in range(self.nvoices):
            vol = self.env_vol[v] if (mod1 & (1 << (v * 2))) else float(self.regs[10 + v])
            if vol <= 0.0:
                continue

            # AM modulation (Mod Ctrl 2 bits 0..3)
            if mod2 & (1 << v):
                am_reg = self.regs[14 + v * 2]
                am_hz = am_reg * 0.24  # Mindset guide: low-frequency modulating sine
                self.am_phase[v] = (self.am_phase[v] + am_hz * dt) % 1.0
                am_idx = int(self.am_phase[v] * 256.0) & 0xFF
                vol *= (SINE_TABLE_S8[am_idx] + 128.0) / 256.0

            count = self.regs[2 + v * 2] | (self.regs[3 + v * 2] << 8)

            # FM modulation (Mod Ctrl 2 bits 4..5, affects low byte of frequency count)
            if v < 2 and (mod2 & (0x10 << v)) and not (mod2 & (0x40 << v)):
                fm_reg = self.regs[22 + v * 2]
                fm_hz = fm_reg * 1.5
                self.fm_phase[v] = (self.fm_phase[v] + fm_hz * dt) % 1.0
                fm_idx = int(self.fm_phase[v] * 256.0) & 0xFF
                fm_delta = SINE_TABLE_S8[fm_idx] // 4
                count = max(0, min(0x7FFF, count + fm_delta))

            # Mode 2 Noise Mask XOR on high byte of frequency control register (V1 & V2)
            if self.mode == 2 and v < 2:
                nmask = self.regs[8 + v]
                if nmask:
                    hi = (count >> 8) ^ (self.noise_byte & nmask)
                    count = (count & 0x00FF) | ((hi & 0x7F) << 8)

            hz = self._effective_freq_hz(count)
            self.phase[v] = (self.phase[v] + hz * dt) % 1.0
            idx = int(self.phase[v] * 256.0) & 0xFF

            # Mode 2 Sine Table Address Mask (V1 & V2)
            if self.mode == 2 and v < 2:
                idx &= self.regs[20 + v]

            wave_s8 = SINE_TABLE_S8[idx]
            total += wave_s8 * vol

        return total / self.nvoices


class MindsetDriverSim:
    """Exact Python mirror of src/audio/tnd_mindset.s + soundsys.s bytecode player."""

    def __init__(self, stereo: bool, sample_rate: int, lpf_mode: str) -> None:
        self.stereo = stereo
        self.ob = MindsetCSPChip(mode=1, sample_rate=sample_rate)
        self.st = MindsetCSPChip(mode=2, sample_rate=sample_rate) if stereo else None
        self.lpf_l = FourPoleLPF(sample_rate, lpf_mode)
        self.lpf_r = FourPoleLPF(sample_rate, lpf_mode)
        self.tnd_first = 0
        self.t3_div = 0
        self.noise_mode = 0
        self.noise_vol = 0
        self.mono_v4_freq = 0
        self.mono_v4_vol = 0
        self.rng_tick = 0
        self.freq_histogram: List[float] = []

    @staticmethod
    def sn_to_mode1(div: int) -> int:
        if div == 0:
            return 0
        if div < 23:
            return 0x7FFF
        return 733091 // div

    @staticmethod
    def sn_to_mode2(div: int) -> int:
        if div == 0:
            return 0
        if div < 28:
            return 0x7FFF
        return 898041 // div

    def out_c0_emu(self, al: int) -> None:
        al &= 0xFF
        if al & 0x80:
            self.tnd_first = al
            cmd = al & 0x70
            lo = al & 0x0F
            if cmd == 0x10:
                self.ob.regs[10] = MINDSET_VOL_LUT[lo]
            elif cmd == 0x30:
                v = MINDSET_VOL_LUT[lo]
                self.ob.regs[11] = v
                if self.st:
                    self.st.regs[11] = v - (v >> 2)
            elif cmd == 0x50:
                v = MINDSET_VOL_LUT[lo]
                self.ob.regs[12] = v
                if self.st:
                    self.st.regs[12] = v - (v >> 2)
            elif cmd == 0x60:
                self.noise_mode = al & 0x07
                self._update_stereo_noise()
            elif cmd == 0x70:
                v = MINDSET_VOL_LUT[lo]
                self.noise_vol = v
                if self.st:
                    self.st.regs[10] = v
        else:
            if self.tnd_first & 0x10:
                # Data byte after an attenuation latch: not a tone frequency (ignored)
                return
            div = ((al & 0x3F) << 4) | (self.tnd_first & 0x0F)
            ch = self.tnd_first & 0x60
            if ch == 0x00:
                c = self.sn_to_mode1(div)
                struct.pack_into("<H", self.ob.regs, 2, c)
            elif ch == 0x20:
                struct.pack_into("<H", self.ob.regs, 4, self.sn_to_mode1(div))
                if self.st:
                    struct.pack_into("<H", self.st.regs, 4, self.sn_to_mode2(div))
            elif ch == 0x40:
                self.t3_div = div
                struct.pack_into("<H", self.ob.regs, 6, self.sn_to_mode1(div))
                if self.st:
                    struct.pack_into("<H", self.st.regs, 6, self.sn_to_mode2(div))
                if (self.noise_mode & 3) == 3:
                    self._update_stereo_noise()

    def _update_stereo_noise(self) -> None:
        if not self.st:
            return
        rate = self.noise_mode & 3
        if self.noise_mode & 4:
            # Sound MCU computes (rand & noise_mask) ^ freq_hi: narrower masks for
            # slower SN76489 shift rates give distinct hi-hat / snare / kick timbres.
            self.st.regs[8] = MINDSET_NOISE_MASK_LUT[rate]
            self.st.regs[20] = 0xFF
        else:
            self.st.regs[8] = 0x00
            self.st.regs[20] = 0x3F
        c = self.sn_to_mode2(self.t3_div) if rate == 3 else MINDSET_NOISE_FREQ_LUT[rate]
        struct.pack_into("<H", self.st.regs, 2, c)

    def update_native_csp(self, ch_vars: List[dict], ch_regs: bytearray, ch_regs_prev: bytearray) -> None:
        # On-board V1..3 = streams 1..3
        for i in range(3):
            st = ch_vars[1 + i]
            vol = MINDSET_VOL_LUT[15 - (st["vol"] & 0x0F)]
            self.ob.regs[10 + i] = vol
            struct.pack_into("<H", self.ob.regs, 2 + i * 2, st["pitch2"] & 0xFFFF)

        n_music = len(ch_vars) - 1
        if n_music >= 4:
            if self.st:
                for i in range(min(3, n_music - 3)):
                    st = ch_vars[4 + i]
                    vol = MINDSET_VOL_LUT[15 - (st["vol"] & 0x0F)]
                    self.st.regs[10 + i] = vol
                    struct.pack_into("<H", self.st.regs, 2 + i * 2, st["pitch2"] & 0xFFFF)
            else:
                st = ch_vars[4]
                self.mono_v4_vol = MINDSET_VOL_LUT[15 - (st["vol"] & 0x0F)]
                p = st["pitch2"] & 0xFFFF
                self.mono_v4_freq = p - (p >> 2) + (p >> 4)
        else:
            self.mono_v4_vol = 0

        for idx, (chip_id, reg_off) in enumerate(MINDSET_VREG_MAP):
            val = ch_regs[idx]
            if val == ch_regs_prev[idx]:
                continue
            ch_regs_prev[idx] = val
            if chip_id == 0:
                self.ob.regs[reg_off] = val
            elif self.st:
                if reg_off in (20, 21) and val == 0:
                    val = 0xFF
                self.st.regs[reg_off] = val

    def update_sfx_and_mono_fallback(self, sfx_en: int, sfx_period: int) -> None:
        self.rng_tick = (self.rng_tick + 5) & 0xFFFF
        if sfx_en and sfx_period:
            c = 0x7FFF if sfx_period < 239 else (7819624 // sfx_period)
            while c > 16384:
                c >>= 1
            struct.pack_into("<H", self.ob.regs, 8, c)
            self.ob.regs[13] = 0xFF
            return

        if self.st:
            self.ob.regs[13] = 0
            return

        if self.mono_v4_vol:
            struct.pack_into("<H", self.ob.regs, 8, self.mono_v4_freq)
            self.ob.regs[13] = self.mono_v4_vol
            return

        if self.noise_vol:
            c = MINDSET_MONO_PERC_LUT[self.noise_mode & 3]
            if self.noise_mode & 4:
                c ^= (self.rng_tick & 0x03FF)
            struct.pack_into("<H", self.ob.regs, 8, c)
            self.ob.regs[13] = self.noise_vol >> 1
        else:
            self.ob.regs[13] = 0

    def sample_stereo(self) -> Tuple[int, int]:
        raw_l = self.ob.step_sample()
        out_l = self.lpf_l.step(raw_l)
        if self.st:
            raw_r = self.st.step_sample()
            out_r = self.lpf_r.step(raw_r)
        else:
            out_r = out_l
        il = max(-32768, min(32767, int(round(out_l))))
        ir = max(-32768, min(32767, int(round(out_r))))
        return il, ir


def step_soundsys_channel(data: bytes, st: dict, regs: bytearray, is_sfx_ch0: bool) -> None:
    if st["wait"] > 0:
        st["wait"] -= 1
        if st["wait"] > 0:
            return
    si = st["ptr"]
    if si == 0:
        return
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
            if is_sfx_ch0:
                si = 0
                st["vol"] = 0
                break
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
            si = st["loop"]
    st["ptr"] = si


def render_wav(
    data: bytes,
    out_wav: str,
    stereo: bool = True,
    lpf_mode: str = "mister",
    sample_rate: int = 48000,
    duration_sec: float = 10.0,
    sfx_index: Optional[int] = None,
) -> dict:
    is_sfx = sfx_index is not None
    raw, was_zx7 = maybe_decompress_zx7(data, is_sfx=is_sfx)

    dev_id = 0
    ch_vars: List[dict] = []
    ch_regs = bytearray(36)
    ch_regs_prev = bytearray([0x55] * 36)

    if is_sfx:
        nsfx = raw[1]
        if not (0 <= sfx_index < nsfx):
            raise ValueError(f"SFX index {sfx_index} out of range 0..{nsfx - 1}")
        ptr = struct.unpack_from("<H", raw, 2 + 2 * sfx_index)[0]
        ch_vars.append({"wait": 0, "vol": 0, "ret": 0, "ptr": ptr, "loop": ptr, "pitch1": 0, "pitch2": 0, "refprev": 0})
    else:
        dev_id = raw[0]
        nch = raw[1]
        if dev_id not in (DEVICE_TANDY, DEVICE_MINDSET_CSP, DEVICE_SPEAKER):
            raise ValueError(f"Unsupported song device ID {dev_id} (expected 1=Speaker, 2=Tandy, 4=Mindset CSP)")
        ch_vars.append({"wait": 0, "vol": 0, "ret": 0, "ptr": 0, "loop": 0, "pitch1": 0, "pitch2": 0, "refprev": 0})
        for i in range(nch):
            ptr = struct.unpack_from("<H", raw, 2 + 2 * i)[0]
            init_vol = 15 if dev_id == DEVICE_TANDY else 0
            ch_vars.append({
                "wait": 0, "vol": init_vol, "ret": 0, "ptr": ptr,
                "loop": ptr, "pitch1": 0, "pitch2": 0, "refprev": 0,
            })

    sim = MindsetDriverSim(stereo=stereo, sample_rate=sample_rate, lpf_mode=lpf_mode)
    total_ticks = max(1, int(round(duration_sec * TICK_HZ)))
    samples_per_tick_f = sample_rate / TICK_HZ
    sample_accum = 0.0

    pcm = array.array("h")
    peak_l = peak_r = 0
    sum_sq_l = sum_sq_r = 0.0
    n_samples = 0
    max_hz_seen = 0.0
    above_2khz_ticks = 0

    for _ in range(total_ticks):
        for ci, st in enumerate(ch_vars):
            step_soundsys_channel(raw, st, ch_regs, is_sfx_ch0=(ci == 0))

        sfx_en = 0
        sfx_per = 0

        if not is_sfx:
            if dev_id == DEVICE_TANDY:
                # Mirror ssy_tandy_update -> mindset_out_c0_emu
                for i in range(min(3, len(ch_vars) - 1)):
                    st = ch_vars[1 + i]
                    sim.out_c0_emu(0x90 + i * 32 + (st["vol"] & 0x0F))
                    sim.out_c0_emu(st["pitch2"] & 0xFF)
                    sim.out_c0_emu((st["pitch2"] >> 8) & 0xFF)
                if len(ch_vars) >= 5:
                    sim.out_c0_emu(0xF0 + (ch_vars[4]["vol"] & 0x0F))
                    sim.out_c0_emu(ch_regs[0])
            elif dev_id == DEVICE_MINDSET_CSP:
                sim.update_native_csp(ch_vars, ch_regs, ch_regs_prev)
            elif dev_id == DEVICE_SPEAKER:
                for i in range(len(ch_vars) - 1, 0, -1):
                    if ch_vars[i]["vol"]:
                        sfx_en = ch_vars[i]["vol"]
                        sfx_per = ch_vars[i]["pitch1"]
                        break

        if ch_vars[0]["vol"]:
            sfx_en = ch_vars[0]["vol"]
            sfx_per = ch_vars[0]["pitch1"]

        sim.update_sfx_and_mono_fallback(sfx_en, sfx_per)

        # Track active frequencies for acoustic report
        tick_high = False
        for v in range(4):
            if sim.ob.regs[10 + v] > 0:
                c = sim.ob.regs[2 + v * 2] | (sim.ob.regs[3 + v * 2] << 8)
                hz = sim.ob._effective_freq_hz(c)
                if hz > max_hz_seen:
                    max_hz_seen = hz
                if hz > 2000.0:
                    tick_high = True
        if tick_high:
            above_2khz_ticks += 1

        sample_accum += samples_per_tick_f
        n_tick = int(sample_accum)
        sample_accum -= n_tick

        for _s in range(n_tick):
            il, ir = sim.sample_stereo()
            pcm.append(il)
            pcm.append(ir)
            al, ar = abs(il), abs(ir)
            if al > peak_l:
                peak_l = al
            if ar > peak_r:
                peak_r = ar
            sum_sq_l += il * il
            sum_sq_r += ir * ir
            n_samples += 1

        if is_sfx and ch_vars[0]["ptr"] == 0 and ch_vars[0]["vol"] == 0 and n_samples > sample_rate * 0.25:
            break

    os.makedirs(os.path.dirname(os.path.abspath(out_wav)), exist_ok=True)
    with wave.open(out_wav, "wb") as wf:
        wf.setnchannels(2)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(pcm.tobytes())

    rms_l = math.sqrt(sum_sq_l / max(1, n_samples))
    rms_r = math.sqrt(sum_sq_r / max(1, n_samples))

    def to_dbfs(val: float) -> float:
        return 20.0 * math.log10(max(val, 1e-6) / 32768.0)

    return {
        "device_id": "SFX" if is_sfx else dev_id,
        "was_zx7": was_zx7,
        "stereo": stereo,
        "lpf": lpf_mode,
        "sample_rate": sample_rate,
        "duration_sec": n_samples / sample_rate,
        "peak_l_dbfs": to_dbfs(peak_l),
        "peak_r_dbfs": to_dbfs(peak_r),
        "rms_l_dbfs": to_dbfs(rms_l),
        "rms_r_dbfs": to_dbfs(rms_r),
        "max_hz": max_hz_seen,
        "above_2khz_pct": 100.0 * above_2khz_ticks / max(1, total_ticks),
    }


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Simulate 1984 Mindset CSP + rtl/mindset_sound.sv DAC/LPF and render px3_ose music/SFX to stereo WAV."
    )
    ap.add_argument("input", help="Input px3_ose song (T_*.BIN, native CSP .bin) or SOUNDS.BIN (raw or ZX7)")
    ap.add_argument("-o", "--output", required=True, help="Output 16-bit stereo WAV file")
    ap.add_argument("--mono", action="store_true", help="Simulate stock mono Mindset (no Slot 0 Stereo Sound Module)")
    ap.add_argument(
        "--lpf",
        choices=("mister", "bright", "off"),
        default="mister",
        help="Analog LPF model: mister (rtl/mindset_sound.sv >>>5, -3dB@811Hz), bright (>>>4, -3dB@1622Hz), off",
    )
    ap.add_argument("--rate", type=int, default=48000, help="Output WAV sample rate in Hz (default: 48000)")
    ap.add_argument("--duration", type=float, default=10.0, help="Render duration in seconds (default: 10.0)")
    ap.add_argument("--sfx", type=int, default=None, help="Render SFX index N from SOUNDS.BIN instead of music")
    args = ap.parse_args()

    with open(args.input, "rb") as f:
        data = f.read()

    stats = render_wav(
        data=data,
        out_wav=args.output,
        stereo=not args.mono,
        lpf_mode=args.lpf,
        sample_rate=args.rate,
        duration_sec=args.duration,
        sfx_index=args.sfx,
    )

    mode_str = "Stereo (OB+Slot0)" if stats["stereo"] else "Mono (OB only)"
    print(
        f"[mindset_csp_sim] dev={stats['device_id']} ({mode_str}, lpf={stats['lpf']}) -> {args.output}\n"
        f"  length={stats['duration_sec']:.2f}s @ {stats['sample_rate']} Hz, zx7={stats['was_zx7']}\n"
        f"  L: peak={stats['peak_l_dbfs']:.1f} dBFS, rms={stats['rms_l_dbfs']:.1f} dBFS | "
        f"R: peak={stats['peak_r_dbfs']:.1f} dBFS, rms={stats['rms_r_dbfs']:.1f} dBFS\n"
        f"  max_voice_freq={stats['max_hz']:.0f} Hz, ticks>2kHz={stats['above_2khz_pct']:.1f}%"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
