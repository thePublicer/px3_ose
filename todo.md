# TODO

Tracking open verification tasks, Mindset port enhancements, and upstream `px3_ose` engine items.

## 1. 1984 Mindset Hardware & MiSTer Verification

Because DOSBox does not emulate Mindset hardware (`INT EEh`/`INT EFh`, native 80186 Timer 0, or the i8042 CSP), the following must be verified on a real **1984 Mindset Personal Computer** or **[Mindset_MiSTer](https://github.com/thePublicer/Mindset_MiSTer)**:

- [ ] **System timer & DOS clock (`src/system/interrup.s`)**: Confirm the native 80186 Timer 0 `INT 08h` hook (`FF52h = 896`, 72.79 Hz) keeps the MS-DOS wall clock accurate at 18.2 Hz, drives game ticks smoothly, and cleanly restores `0DFEh` on exit.
- [ ] **Mindset CSP audio — Mono (`src/audio/tnd_mindset.s`)**: Verify `T_*.BIN` playback, Voice 4 SFX + LPF octave folding (`> 2.5 kHz`), and mono percussion/Stream 4 fallback when no Stereo Sound Module is installed.
- [ ] **Mindset CSP audio — Stereo Sound Module (`src/audio/tnd_mindset.s`)**: Verify `INT EEh AH=27h` auto-detection, Mode 2 rate-dependent noise masks (`FFh`/`7Fh`/`1Fh`/`3Fh`) for distinct hi-hat/snare/kick percussion, stereo fill balance, and switching between native CSP (`DEVICE_MINDSET_CSP = 4`) and `T_*.BIN` tracks without stale noise/sine masks.
- [ ] **Audio edge cases**: Verify no i8042 register corruption under rapid song switches / music toggle / exit (`mindset_csp_lock`), frame-0 custom sine masks survive song start (no `AH=24h` re-entry), and toggling SFX off while music is off immediately silences Voice 4 (`ssy_sound_stop`).
- [ ] **Video modes (`src/video/mindset.s`)**: Verify both `/va` (`*.TDY` doubled pixels) and `/vb` (`*.MND` 4bpp full-res 320×200×16) on RGBI monitor and analog/TV output, `/g` grayscale palette, and confirm no corruption of the GCP mailbox (`B800:7D00..7FFF`).
- [ ] **256 KiB RAM & 360 KiB floppy fit**: Boot `build/mindset_360.img` on a stock 256 KiB Mindset M1001 under MS-DOS 2.x and verify full gameplay (title, map load, save/load, music/SFX, exit to DOS) with both `px3_mnd.com` and `px3_ose.com`.

## 2. Mindset Port Enhancements

- [ ] **Native Mindset CSP soundtrack**: Convert Planet X3's tracks into dedicated 6-voice `DEVICE_MINDSET_CSP = 4` tracks using `tools/mid2csp.py` and audition them with `tools/mindset_csp_sim.py` and on hardware/MiSTer.
- [ ] **Graphics Coprocessor (GCP) acceleration**: Investigate offloading tile blits, playfield scrolling, and UI rectangle fills in `src/video/mindset.s` to Mindset's custom VLSI Graphics Coprocessor (`INT EFh` BLT commands).
- [ ] **Mindset mouse / joystick support**: Check whether Mindset's native mouse/joystick BIOS services can be wired into the existing input layer.
- [ ] **Bootable Mindset floppy image (`Makefile`)**: Support building a bootable 360 KiB Mindset disk image (e.g., `mformat -B` with a supplied boot sector).
- [ ] **Automated simulator regression test**: Add a small test script that runs `tools/mid2csp.py --demo` → `tools/mindset_csp_sim.py` (stereo + mono) to catch audio regressions in CI.

## 3. General `px3_ose` Engine Items

- [ ] **Fighter unit** (`src/maingame/game.s`): Implement and re-enable `F-FIGHTER` (`TEXT_FACTORY007` and unit handler).
- [ ] **Sound segment sizing cleanup** (`src/maingame/modevars.s`): Remove hardcoded `ssy_seg_paragraphs` (`860h`) / `ssy_mus_data_size` (`32768`) defaults for silent mode once all callers handle `0`.
- [ ] **MDA video hardware flag** (`src/maingame/modevars.s`): Review `VIDEO_HW_MDA_LIKE` `FIXME` entry.
- [ ] **Assembler warnings**: Clean up pre-existing YASM `value does not fit in signed 16 bit field` warnings across `src/`.
