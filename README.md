Planet X3 Open Source Edition
=============================

This is the game engine of Planet X3, a real time strategy game originally written for MS-DOS compatible computers.

The version contained in this source code repository is written in 8086 assembly language and supports IBM PC/XT/AT, Tandy, EGA/VGA/Hercules/Plantronics/Amstrad, the **1984 Mindset Personal Computer**, and the **1983 Tandy 2000**.

See `assets/manual.txt` for the engine manual.

Further information, especially concerning the build process, can be found in the accompanying wiki.

1984 Mindset Personal Computer Port
-----------------------------------

This fork adds native support for the **1984 Mindset Personal Computer** (Intel 80186 @ 6 MHz, MS-DOS 2.x, 256 KiB conventional RAM + 32 KiB VRAM, custom VLSI Display Processor + Graphics Coprocessor, and i8042 Custom Sound Processor + optional Stereo Sound Module), while preserving full compatibility with all existing IBM PC / DOSBox video and audio modes.

For an explanation of how the port works, see [`docs/mindset.md`](docs/mindset.md).

### Quick Start on Mindset

* **Stock 256 KiB Mindset with standard TDY assets (no conversion needed):**
  ```
  px3_mnd /va /ab          (Mindset-only build: ~158 KiB game RAM; /vr /ak also accepted)
  px3_ose /vr /ak          (Universal build:    ~174 KiB game RAM)
  ```
* **Stock 256 KiB Mindset with full-res 320×200×16 4bpp `*.MND` assets:**
  ```
  px3_mnd /vb /ab          (Mindset-only build: ~174 KiB game RAM; /vs /ak also accepted)
  px3_ose /vs /ak          (Universal build:    ~190 KiB game RAM)
  ```
* Add `/g` for grayscale palette output on monochrome TVs/monitors.

### Video Modes (`src/video/mindset.s`)

| `px3_mnd` | `px3_ose` | Mode | Artwork | RAM (`px3_mnd` / `px3_ose`) | Notes |
| :---: | :---: | --- | --- | ---: | --- |
| `/va` | `/vr` | Mindset 320×200 / 16-color (doubled pixels) | `*.TDY` + `FONT.VGA` | ~158 KiB / ~174 KiB | Works out of the box with standard Planet X3 `*.TDY` files |
| `/vb` | `/vs` | Mindset 320×200 / 16-color (`4bpp .MND`) | `*.MND` + `FONT.VGA` | ~174 KiB / ~190 KiB | Full-res 320×200 EGA-depth 4bpp assets (`tools/vga2mnd.py`); leaves ~82 KiB free for DOS on 256 KiB Mindset with `px3_mnd.com` |

* Why `*.MND` instead of raw `*.VGA`: a stock 1984 Mindset M1001 has 256 KiB conventional RAM and 32 KiB VRAM (100% occupied by the 320×200×4bpp framebuffer). Loading 64 KiB 8bpp `*.VGA` files into `SCRATCHSEG` would require ~224 KiB + MS-DOS (> 256 KiB). Pre-packing to 32 KiB linear 4bpp `*.MND` cuts `SCRATCHSEG` in half, loads `TILE1..3.MND` directly into `TILESEG` with zero runtime conversion, and halves floppy disk usage.
* Uses native Mindset Mode 2 (`INT EFh, AH=00h, AL=02h`, linear 4bpp framebuffer at `B800:0000`, 160 bytes/row).
* Programs both Monitor RGBI (`bits 15..12`) and 512-color TV/analog BGR (`bits 8..0`) palette registers via `INT EFh, AH=0Ah`, with `/g` grayscale support.
* Directly drives Mindset's custom VLSI **Graphics Coprocessor (GCP)** hardware mailbox (`B800:7D74..7D7B`, I/O trigger `8300h`, `WAIT` + status poll) — bypassing `INT EFh` overhead to offload 16×16×4bpp tile blits (`i_plot_tile_mindset`, Fast Word Copy `4000h`), UI/playfield scrolling (`scroll_up_mindset`), and 2D solid rectangle fills (`clear_rect_mindset` / `clear_rect_white_mindset`).
* Strictly keeps all VRAM pixel writes within bytes `0..31999`, protecting Mindset's Graphics Coprocessor (GCP) mailbox at `B800:7D00..7FFF` (`BFD00h..BFFFFh`).

### Audio Driver (`src/audio/tnd_mindset.s`)

* Select **`b-Mindset CSP`** (`/ab`, or `/ak` alias) in `px3_mnd.com`, or **`k-Mindset CSP`** (`/ak`) in `px3_ose.com`.
* Uses Mindset ROM BIOS `INT EEh` (`AH=24h` Set Sound Mode, `AH=25h` Set Sound Registers, `AH=27h` Stereo Module Check) with dirty-bitmask batching (one BIOS call per tick) and full-scale `0xFF` TDM linear volumes.
* Supports **both** music formats transparently:
  * **Existing `T_*.BIN` (`DEVICE_TANDY = 2`)**: emulates SN76489 Tones 1–3 on on-board CSP Mode 1 Voices 1–3 and Noise + stereo fill on the optional Slot 0 Stereo Sound Module (Mode 2), with mono percussion fallback on Voice 4.
  * **Native Mindset CSP (`DEVICE_MINDSET_CSP = 4`)**: plays 1–6 dedicated CSP streams plus 22 virtual CSP registers (`$D8..$ED`) for hardware AM/FM/FM-ramp/Attack-Decay and Mode 2 Noise & Sine-Address Masks, with automatic mono Voice 4 fallback when no Stereo Module is installed.
* Routes all game sound effects (`SOUNDS.BIN`) to on-board CSP Voice 4 with LPF-aware high-pitch octave folding (`> 2.5 kHz`) so lasers and beeps stay clear through the analog reconstruction low-pass filter.

### System Compatibility

* Safe ROM detection (`detect_mindset`) verifies distinct non-`IRET` ROM vectors (`>= F000h`) at `INT EEh`/`INT EFh` and `GET BUFFER INFO` (`BX == 0B800h`) before enabling Mindset hooks.
* Hooks `INT 08h` and reprograms the native Intel 80186 Timer 0 (Max Count A `FF52h` = 896 → **72.79 Hz**, within 0.06% of the PC's 72.83 Hz), chaining to the Mindset BIOS tick handler every 4th tick so the DOS clock stays at 18.2 Hz and issuing the native 80186 Timer 0 EOI (`FF22h`) otherwise. (The Mindset BIOS `INT 08h` advances the DOS clock on *every* Timer 0 interrupt, so speeding it up with `INT EEh AH=34h` would make the DOS clock run fast.) A 16-bit Galois LFSR + timer tick PRNG replaces the IBM PC 8253/8259/PPI/CGA I/O ports (`20h`, `40h`, `42h`, `43h`, `61h`, `3D9h`), which are trapped on Mindset.
* Mindset sound driver details verified against the real 1984 Mindset BIOS and i8042 Sound MCU ROM (`253006-001.u16`): main-thread `INT EEh` CSP calls hold a lock so the timer ISR never splits the i8042 address/data byte pair (the BIOS runs `INT EEh` with interrupts enabled); `INT EEh AH=24h` sound modes are programmed only once at startup (a Mode 2 re-entry resets the Sound MCU sine masks asynchronously); Tandy percussion uses rate-dependent Mode 2 noise masks (`FFh`/`7Fh`/`1Fh`/`3Fh`) for distinct hi-hat/snare/kick timbres.
* Native **Mindset Joystick (Port A) & Mouse (Port B)** input (`src/system/mndinput.s`): polls BIOS `INT EEh AH=1Fh` (zero-I/O RAM read of keyboard MCU state) in menus, playfield movement, and browse mode alongside the keyboard — Joystick directions & Mouse motion steer the cursor/menu, Button 1 / Left-click selects (`Enter` in menus, `Space` in-game), and Button 2 / Right-click acts as `Esc`.

Mindset Asset & Audio Tools (`tools/`)
--------------------------------------

Three zero-dependency Python 3 tools are included for converting Mindset graphics/audio assets and previewing CSP sound (including compatibility with [Mindset_MiSTer](https://github.com/thePublicer/Mindset_MiSTer)'s `rtl/mindset_sound.sv`):

### 1. 4bpp 16-Color Mindset Artwork Converter (`tools/vga2mnd.py`)

Converts Planet X3's 64 KiB 8bpp `*.VGA` screens (`MENU.VGA`, `SCREEN1.VGA`) and tilesets (`TILE1..3.VGA`) offline into 32 KiB linear 4bpp 16-color `*.MND` assets for `/vs` using `px3_ose`'s exact `VGA_TO_IRGB_LUT` (or optional `--dither` via `VGA_TO_ETGA_LUT`) and `fill_transparent_pixels`:

```bash
# Batch-convert all MENU.VGA, SCREEN1.VGA, TILE1..3.VGA in a folder to ZX7-compressed *.MND
python3 tools/vga2mnd.py path/to/px3_assets/ -o mindset_assets/ --zx7

# Convert a single file with optional 2-color ordered dithering
python3 tools/vga2mnd.py TILE1.VGA --dither --zx7 -o TILE1.MND
```

### 2. Native Mindset CSP Music Converter (`tools/mid2csp.py`)

Converts Standard MIDI (`.mid`) files or existing Planet X3 `T_*.BIN` tracks into native 6-voice `DEVICE_MINDSET_CSP = 4` `.bin` files (drop-in replacements for `T_*.BIN` on Mindset), with built-in **3-pass lossless `soundsys.s` pattern compression** (`$D3`/`$FD`/`$D7`/`$FC`) and byte-exact verification to stay well under the 32 KiB `ssy_mus_data_size` buffer:

```bash
# Convert a MIDI file to a ZX7-compressed 6-voice native Mindset CSP track
python3 tools/mid2csp.py song.mid --zx7 -o T_MUS01.BIN

# Compact 4-stream mode (3 on-board voices + percussion) for very long songs
python3 tools/mid2csp.py song.mid --streams 4 --zx7 -o T_MUS01.BIN

# Upgrade an existing Planet X3 T_*.BIN track to 6-voice native Mindset CSP
python3 tools/mid2csp.py T_MENU.BIN --zx7 -o T_MENU_CSP.BIN

# Generate a built-in 6-voice Mindset CSP showcase demo track
python3 tools/mid2csp.py --demo --zx7 -o demo_csp.bin
```

### 3. Offline Mindset CSP & DAC/LPF WAV Simulator (`tools/mindset_csp_sim.py`)

Simulates Mindset's Mode 1/2 CSP chips, the exact `src/audio/tnd_mindset.s` register translation, and `Mindset_MiSTer` `rtl/mindset_sound.sv`'s multiplying DAC + 4-pole analog reconstruction LPF, rendering 16-bit stereo PCM `.wav` previews (transparently decompressing ZX7 files when `z88dk-dzx7` is on `PATH`):

```bash
# Preview a T_*.BIN or native CSP track with Mindset_MiSTer's exact 4-pole LPF
python3 tools/mindset_csp_sim.py demo_csp.bin --lpf mister -o preview_mister.wav

# A/B compare against a brighter LPF cutoff (>>>4) or stock mono Mindset
python3 tools/mindset_csp_sim.py demo_csp.bin --lpf bright -o preview_bright.wav
python3 tools/mindset_csp_sim.py demo_csp.bin --mono -o preview_mono.wav

# Preview SFX index N from SOUNDS.BIN
python3 tools/mindset_csp_sim.py SOUNDS.BIN --sfx 4 -o sfx_laser.wav
```

1983 Tandy 2000 Port
--------------------

The universal build (`px3_ose.com`) also includes native support for the **1983 Tandy 2000** (Intel 80186 @ 8 MHz, MS-DOS 2.x, Hi-Res Graphics Board 640×400 8-color planar display, and 1.000 MHz 8253 Channel 0 speaker):

```
px3_t2k /va /ab          (Tandy 2000-only build; /vt also accepted)
px3_ose /vt /ab          (Universal build: 640x400 / 8-color Hi-Res + Tandy 2000 speaker)
px3_t2k /va /ab /g       (grayscale palette ramp for a monochrome monitor on the Hi-Res board)
```

For an explanation of how the port works, see [`docs/tandy2000.md`](docs/tandy2000.md).

* **Hardware Detection (`detect_tandy2000` in `src/video/tandy2k.s`)**: probes the Hi-Res board ID at port `0180h` (`02h` when fitted) and non-destructively confirms independent banked VRAM planes at `E000:0000` via port `01A0h` (`01h`/`02h`), with zero false positives on IBM PC/XT/AT, Tandy 1000, or Mindset.
* **640×400 8-Color Planar Video (`src/video/tandy2k.s`)**: uses the standard `SCREEN1.TDY` + `FONT.VGA` mapped 4× horizontally × 2× vertically onto the 3-plane 32 KiB banked framebuffer at `E000:0000` (`01A0h` = `31h`/`32h`/`34h`), programming the 8-entry IRGB palette at ports `0180h..018Eh` and cleanly restoring text mode (`01A0h = 00h`) and text palette entries `pal[4..7]` on exit. Tiles are 3 planar 16 KiB banks in `TILESEG` (48 KiB) so `i_plot_tile_tandy2k` switches planes only 3 times per tile.
* **Dithered `*.T2K` Graphics (`tools/vga2t2k.py`)**: the VGA tiles and title screen, dithered to 640 dots across in 8 colors, each with its own palette. `make px3_tandy2k` converts them from `assets/tile1..3.vga` and `assets/menu.vga`. If the current directory has no `TILE1.T2K` or `MENU.T2K` (for example with the universal disk images, which do not include them), the game uses the coarser `*.TDY` tiles or title screen instead.
* **Native 80186 Timer 0 (`src/system/interrup.s`) & LFSR PRNG (`src/maingame/game.s`)**: hooks `INT 08h` and runs the 80186 PCB Timer 0 (`FF50h..FF56h`) at 145.6 Hz (2 MHz / 13736). Every other interrupt is a 72.8 Hz game tick, and `oldINT08` is called at exactly the 100 Hz that Tandy 2000 MS-DOS needs for its clock (other interrupts end with the specific Timer 0 EOI `0008h` to `FF22h`), avoiding IBM PC 8253/8259/CGA ports (`20h`, `43h`, `61h`, `3D9h`) and AT `INT 16h AH=03h`.
* **Native 1 MHz 8253 Speaker Audio (`src/audio/soundsys.s`)**: drives 8253 Channel 0 (control port `46h` = `36h`, data port `40h`) with 1.193182 MHz → 1.000 MHz divider scaling (`(pc_div * 54925) >> 16`) and gates speaker output via enable register port `00h` (`0FDh` on / `0F1h` off, preserving bits 6–7 `TMRIN0`/`TMRIN1` so the 80186 system timer stays running).

Building
--------

Requires `yasm`, `upx` (`upx-ucl`), `z88dk-zx7`/`z88dk-dzx7`, `mtools`, `dos2unix`, and `python3`:

```bash
# Universal executable only (IBM PC/XT/AT, Tandy, EGA/VGA/Hercules/Plantronics/Amstrad + Mindset + Tandy 2000)
make build/px3_ose.com

# Mindset-only executable (strips non-Mindset video/audio drivers & uses native Intel 80186 opcodes)
make mindset                 # or: make MINDSET_ONLY=1

# Mindset-only build WITH game assets (requires Planet X3 assets in assets/)
make px3_mindset             # or: make mindset_full  /  make MINDSET_ONLY=1 px3_full

# Tandy 2000-only executable (strips non-Tandy 2000 video/audio drivers & uses native Intel 80186 opcodes)
make tandy2k                 # or: make TANDY2K_ONLY=1

# Tandy 2000-only build WITH game assets (dithered T2K graphics + speaker music + 720 KiB floppy image)
make px3_tandy2k             # or: make tandy2k_full  /  make TANDY2K_ONLY=1 px3_full
make tandy2k_assets          # compress Tandy 2000 assets only (no disk image)

# Optional bootable 720 KiB Tandy 2000 floppy:
make px3_tandy2k TANDY2K_BOOT=boot.bin TANDY2K_DOS_DIR=dos_sys/ TANDY2K_AUTOEXEC=1

# Optional Mindset asset build customizations:
make px3_mindset MINDSET_GFX=mnd MND_FLAGS=--dither   # bundle only dithered 4bpp *.MND graphics
make px3_mindset MINDSET_GFX=tdy                      # bundle only doubled-pixel *.TDY graphics
make px3_mindset MINDSET_MUSIC=csp                    # convert all T_*.BIN tracks to native 6-voice Mindset CSP
make mindset_music_csp                                # convert only the Mindset CSP soundtrack (assets/t_*.bin -> build/assets/)
make mindset_assets                                   # compress/convert Mindset assets only (no images)

# Bootable 360 KiB / 720 KiB Mindset floppy (boots straight into Planet X3):
# Extract 512-byte boot sector from a Mindset MS-DOS disk: dd if=mindset_dos.img of=boot.bin bs=512 count=1
make px3_mindset MINDSET_BOOT=boot.bin MINDSET_DOS_DIR=dos_sys/ MINDSET_AUTOEXEC=1
```

* `make build/px3_ose.com` produces `build/game_rel.com` (~62.2 KiB) and UPX-packed `build/px3_ose.com` (~27.6 KiB).
* `make mindset` (`-D MINDSET_ONLY=1`) produces `build/game_mnd.com` (~44.3 KiB) and UPX-packed `build/px3_mnd.com` (~17.9 KiB), saving **~17.9 KiB of conventional RAM** on a stock 256 KiB Mindset M1001.
* `make tandy2k` (`-D TANDY2K_ONLY=1`) produces `build/game_t2k.com` (~42.4 KiB) and UPX-packed `build/px3_t2k.com` (~16.6 KiB), saving **~19.8 KiB of conventional RAM** and using native Intel 80186 opcodes. `make px3_tandy2k` outputs `build/tandy2k/` and a 720 KiB floppy image `build/tandy2k_720.img`.
* `make px3_mindset` (or `make MINDSET_ONLY=1 px3_full`) builds `build/px3_mnd.com` and **only** the game assets needed by Mindset — automatically converting `assets/*.vga` into 32 KiB 4bpp `build/assets/*.mnd` via `tools/vga2mnd.py` (or compressing pre-built `assets/*.mnd` if present) and skipping all CGA/CMP/CG2/CGT/VGA/AdLib/PC-Speaker/MIDI assets. Outputs:
  * `build/mindset/` — ready-to-copy directory containing `px3_mnd.com`, `manual.txt`, `maplist.bin`, `*.mnd`/`*.tdy` graphics, `t_*.bin` music, `map00..13.map`, `tiledat1..3.dat`, `mirrors1..3.dat`, `font.vga`, and `sounds.bin`.
  * `build/mindset_360.img` — single native 360 KiB 5.25" Mindset floppy disk image.
  * `build/mindset_720.img` — 720 KiB floppy disk image.

License
-------

GNU GPL version 2 or later for original source code.  The license for third-party components may differ.
