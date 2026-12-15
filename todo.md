# TODO

Tracking open verification tasks, Mindset port enhancements, and upstream `px3_ose` engine items.

## 1. 1984 Mindset Hardware & MiSTer Verification

Because DOSBox does not emulate Mindset hardware (`INT EEh`/`INT EFh`, native 80186 Timer 0, or the i8042 CSP), the items below were first tested in **[Mindset_Rust](https://github.com/thePublicer/Mindset_Rust)** (real BIOS v1.7, cycle-exact i8042 Sound MCU ROM `253006-001.u16`, MS-DOS 2.11Z, 256 KiB RAM / 32 KiB VRAM) and still need final sign-off on a real **1984 Mindset Personal Computer** or **[Mindset_MiSTer](https://github.com/thePublicer/Mindset_MiSTer)**:

- [x] **Emulated Mindset_Rust smoke & regression suite**: Verified `px3_mnd /vb /ab` (4bpp `.MND` + stereo 6-voice CSP), `px3_mnd /va /ab` (2-bank `.TDY` + mono Voice 4 fallback + `/g` grayscale), `px3_ose /vs /ak` (universal build on 256 KiB RAM), MS-DOS `TIME` accuracy (`0:01:05.00` at 65.06 s elapsed), and clean exit back to DOS with full CSP silence.
- [ ] **Real hardware / MiSTer — System timer & DOS clock (`src/system/interrup.s`)**: Confirm the native 80186 Timer 0 `INT 08h` hook (`FF52h = 896`, 72.79 Hz) keeps the MS-DOS wall clock accurate at 18.2 Hz, drives game ticks smoothly, and cleanly restores `0DFEh` on exit.
- [ ] **Real hardware / MiSTer — Mindset CSP audio (Mono & Stereo, `src/audio/tnd_mindset.s`)**: Audition `T_*.BIN` playback, Voice 4 SFX + LPF octave folding (`> 2.5 kHz`), mono percussion fallback, `INT EEh AH=27h` stereo auto-detection, Mode 2 rate-dependent noise masks (`FFh`/`7Fh`/`1Fh`/`3Fh`), and switching between native CSP (`DEVICE_MINDSET_CSP = 4`) and `T_*.BIN` tracks.
- [ ] **Real hardware / MiSTer — Audio edge cases**: Verify no i8042 register corruption under rapid song switches / music toggle / exit (`mindset_csp_lock`), frame-0 custom sine masks survive song start (no `AH=24h` re-entry), and toggling SFX off while music is off immediately silences Voice 4 (`ssy_sound_stop`).
- [ ] **Real hardware / MiSTer — Video modes (`src/video/mindset.s`)**: Verify `/va` (`*.TDY`) and `/vb` (`*.MND`) on RGBI monitor and analog/TV output, `/g` grayscale palette, and confirm no corruption of the GCP mailbox (`B800:7D00..7FFF`).
- [ ] **Real hardware / MiSTer — Full game assets on 256 KiB RAM & 360 KiB floppy**: Boot `build/mindset_360.img` with real Planet X3 assets on a stock 256 KiB Mindset M1001 under MS-DOS 2.x and verify full gameplay (title, map load, save/load, music/SFX, exit to DOS) with both `px3_mnd.com` and `px3_ose.com`.

## 2. Mindset Port Enhancements

- [x] **Native Mindset CSP soundtrack**: Added `MINDSET_MUSIC=csp` / `make mindset_music_csp` in `Makefile` and batch directory conversion in `tools/mid2csp.py` to upgrade all Planet X3 `T_*.BIN` (or `*.mid`) tracks to native 6-voice `DEVICE_MINDSET_CSP = 4` tracks; verified with `tools/mindset_csp_sim.py` (stereo + mono).
- [x] **Graphics Coprocessor (GCP) acceleration**: Offloaded 16×16×4bpp tile blits (`i_plot_tile_mindset`), UI/playfield scrolling (`scroll_up_mindset`), and 2D rectangle fills (`clear_rect_mindset` / `clear_rect_white_mindset`) directly to Mindset's GCP hardware mailbox (`B800:7D74..7D7B` / port `8300h`); verified on `Mindset_Rust`.
- [x] **Mindset mouse / joystick support**: Added `src/system/mndinput.s` polling BIOS `INT EEh AH=1Fh` for Port A Joystick + Port B Mouse across menus, playfield, and browse mode; verified both `--joy` and `--mouse` in `Mindset_Rust`.
- [x] **Bootable Mindset floppy image (`Makefile`)**: Added `MINDSET_BOOT` (`mformat -B -k`), `MINDSET_DOS_DIR` (`IO.SYS`/`MSDOS.SYS`/`COMMAND.COM` installed first with `+s +h +r`), and `MINDSET_AUTOEXEC` (`AUTOEXEC.BAT`); verified cold-booting directly from Drive `A:` into `PX3_MND /vb /ab` on `Mindset_Rust`.
- [ ] **Automated simulator regression test**: Add a small test script that runs `tools/mid2csp.py --demo` → `tools/mindset_csp_sim.py` (stereo + mono) to catch audio regressions in CI.

## 3. General `px3_ose` Engine Items

- [ ] **Fighter unit** (`src/maingame/game.s`): Implement and re-enable `F-FIGHTER` (`TEXT_FACTORY007` and unit handler).
- [ ] **Sound segment sizing cleanup** (`src/maingame/modevars.s`): Remove hardcoded `ssy_seg_paragraphs` (`860h`) / `ssy_mus_data_size` (`32768`) defaults for silent mode once all callers handle `0`.
- [ ] **MDA video hardware flag** (`src/maingame/modevars.s`): Review `VIDEO_HW_MDA_LIKE` `FIXME` entry.
- [ ] **Assembler warnings**: Clean up pre-existing YASM `value does not fit in signed 16 bit field` warnings across `src/`.
