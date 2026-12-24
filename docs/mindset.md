# How the Mindset port works

This document explains how Planet X3 runs on the 1984 Mindset Personal Computer: what the machine needs that an IBM PC does not, and where the code for it lives. For command lines, build options and the asset tools, see the [README](../README.md).

## The machine

| | Mindset | What it means for the game |
| --- | --- | --- |
| CPU | Intel 80186 at 6 MHz | The timer and interrupt controller are inside the CPU, not the PC's 8253 and 8259 |
| Memory | 256 KiB, plus 32 KiB of video memory | Artwork has to be small |
| Video | 320x200, 16 colors out of 512, with a graphics coprocessor (GCP) | Tiles, fills and scrolling are done by hardware |
| Sound | i8042-based Custom Sound Processor (CSP), optional stereo module | Tandy music has to be translated |
| BIOS | `INT EFh` for graphics, `INT EEh` for sound and input | Used for setup, sound and input |

The Mindset runs MS-DOS, but it is not a PC clone at the hardware level. Most of the port replaces code that writes directly to PC chips.

## Where the code is

| File | Contents |
| --- | --- |
| [`src/video/mindset.s`](../src/video/mindset.s) | Detection, palette, drawing routines, tile conversion |
| [`src/audio/tnd_mindset.s`](../src/audio/tnd_mindset.s) | Sound driver |
| [`src/system/mndinput.s`](../src/system/mndinput.s) | Joystick and mouse |
| [`src/system/interrup.s`](../src/system/interrup.s) | Timer interrupt |
| [`src/maingame/modevars.s`](../src/maingame/modevars.s) | `mode_vars_mindset_tdy`, `mode_vars_mindset` and `music_mode_vars_mindset` |
| [`tools/`](../tools) | `vga2mnd.py` (artwork), `mid2csp.py` (music), `mindset_csp_sim.py` (sound preview) |

The game logic is shared with every other platform. The engine calls its drawing and sound routines through tables of pointers and settings, and choosing a video or audio mode copies the matching table into place. The Mindset supplies its own tables. Code that cannot go through a table, such as the timer, checks the `is_mindset` flag.

There are two executables:

- `px3_ose.com` supports all platforms and detects the Mindset when it starts.
- `px3_mnd.com` is built with `MINDSET_ONLY=1`. It leaves out the other platforms' drivers and uses 80186 instructions directly. Unpacked, it is about 44 KiB instead of 63 KiB, which matters on a 256 KiB machine.

## Startup

1. `detect_mindset` runs before anything touches the timer, because the PC timer code must not run on a Mindset. It requires that:
   - the `INT EEh` and `INT EFh` vectors both point into ROM (segment `F000h` or above) and are different;
   - neither handler starts with `IRET` or with the `FEh` byte emulators use for callbacks;
   - the BIOS call "get buffer info" (`INT EFh`, `AH=0Eh`) reports a frame buffer at `B800h` with a non-zero size.
2. If those checks pass, `INT EEh`, `AH=27h` reports whether the stereo module is fitted.
3. The timer interrupt is installed.
4. The video and audio modes are taken from the command line, or from a menu if they were not given.
5. Memory is divided up, the font is loaded, and video and sound are set up.

## Memory

The program lays out its memory in this order, straight after its own code:

| Block | `/va` | `/vb` | Use |
| --- | ---: | ---: | --- |
| Program and stack | 45 KiB | 45 KiB | `px3_mnd.com`, unpacked |
| `MAPSEG` | 32 KiB | 32 KiB | Current map |
| `TILESEG` | 32 KiB | 32 KiB | 256 tiles of 16x16 pixels, ready to draw |
| `SSY_SEG` | 33.5 KiB | 33.5 KiB | Music data and sound state |
| `SCRATCHSEG` | 16 KiB | 31.25 KiB | Loading and unpacking files |
| **Total** | **about 159 KiB** | **about 174 KiB** | |

This is why the PC's VGA artwork is not used directly. It has one byte per pixel, so a full screen or tile set takes about 64 KiB. That would not fit beside DOS in 256 KiB.

## Graphics

### Screen layout

Both video modes use the Mindset's native mode 2 (`INT EFh`, `AX=0002h`). Each byte holds two pixels, with the left pixel in the high four bits. A row is 160 bytes, and rows follow each other in memory from `B800:0000`, without the interleaving used by CGA and Tandy modes.

The picture takes 32,000 bytes. The space from `B800:7D00` to the end of video memory belongs to the GCP, so the game must never draw there. The routines that fade in full screens skip any offset that would land in it.

### The two artwork modes

| `px3_mnd` | `px3_ose` | Files | How they are used |
| :---: | :---: | --- | --- |
| `/va` | `/vr` | `*.TDY` | The original 160x200 Tandy artwork. Every pixel is drawn twice as wide. |
| `/vb` | `/vs` | `*.MND` | Full 320x200 artwork, already in the Mindset's own format. |

With `/va`, tiles are unpacked into `SCRATCHSEG`, then `convert_tiles_mindset_tdy` removes the Tandy interleaving and doubles each pixel into `TILESEG`.

With `/vb`, tiles unpack straight into `TILESEG` with no conversion. `tools/vga2mnd.py` does that work ahead of time: it reduces the VGA artwork to 16 colors, using the same color table as the engine, and packs two pixels per byte.

After loading, both modes draw with the same routines.

### Palette

`set_mindset_palette` loads 16 colors with `INT EFh`, `AH=0Ah`. Each entry holds two versions of the color: four bits for an RGBI monitor, and three bits each of red, green and blue for a TV or analog display. The `/g` option loads a gray ramp instead.

### Drawing with the coprocessor

Three operations are handed to the GCP:

| Routine | Used for |
| --- | --- |
| `i_plot_tile_mindset` | Drawing a 16x16 tile |
| `clear_rect_mindset`, `clear_rect_white_mindset` | Filling a rectangle |
| `scroll_up_mindset` | Scrolling text up by one line (6 rows) |

The game talks to the GCP directly to avoid the cost of a BIOS call for each tile. Each operation is described by a 14-word packet giving the source, destination, size and row spacing. The GCP reads its values high byte first, the opposite of the 80186, so the code swaps bytes before storing them. `mindset_gcp_exec` then:

1. waits for any earlier command to finish;
2. writes the packet's address into the mailbox at `B800:7D74`–`7D7B` and clears the status word;
3. writes to I/O port `8300h` to start the operation;
4. executes `WAIT`, which stalls the CPU while the GCP holds its busy line, then checks the status word for the "done" bit.

Most of the tile packet never changes, so drawing a tile only fills in the source and destination.

Text, cursors and the radar are small and are drawn by the CPU.

### Fade-in

Full screens appear as a scatter of dots. The picture is unpacked into `SCRATCHSEG`, and a shift register visits every offset once in a scrambled order, copying as it goes. This is shared engine code. The Mindset only supplies the routine that copies one position, and that routine doubles the pixels for `/va`. The fade has 64 steps and is held to the timer, so it takes at least about 0.9 seconds.

## Timer

The game needs a tick about 73 times a second, four times the usual DOS clock rate. On a Mindset the DOS clock is driven by the 80186's internal Timer 0.

`setup_new_interrupt` takes over `INT 08h` and changes the Timer 0 limit (port `FF52h`) from the BIOS value of 3582 to 896. This raises the rate from 18.2 Hz to 72.79 Hz. Then, on each tick:

- the sound code runs;
- every fourth tick goes on to the original BIOS handler, so the DOS clock still advances at the right speed;
- the other three are acknowledged through the 80186's own interrupt controller (port `FF22h`).

The BIOS can also speed up the timer (`INT EEh`, `AH=34h`), but its handler advances the DOS clock on every interrupt, so the clock would run fast.

On a PC the game takes random numbers from the 8253 timer chip. The Mindset uses a 16-bit shift register mixed with the tick counters instead.

## Sound

### The hardware

The built-in CSP is used in its mode 1, which has four voices. The optional stereo module is a second CSP, used in mode 2, which has three voices and can produce noise.

| Voice | Tandy music | Native CSP music |
| --- | --- | --- |
| Built-in 1–3 | Tones 1–3 | Streams 1–3 |
| Built-in 4 | Sound effects | Sound effects |
| Stereo 1 | Noise (percussion) | Stream 4 |
| Stereo 2–3 | Tones 2–3 again, at three quarters volume | Streams 5–6 |

Without the stereo module, built-in voice 4 also stands in for the missing percussion or for stream 4, whenever no sound effect is playing. Streams 5 and 6 are not heard.

### Two music formats

The first byte of a music file says which kind it is. Both kinds are named `T_*.BIN`, so either can be used without changing the program.

- **Tandy music (type 2)** is written for the SN76489 chip. `mindset_out_c0_emu` receives the bytes that would have gone to that chip and turns them into CSP frequencies and volumes.
- **Native music (type 4)** is made by `tools/mid2csp.py`. It sets CSP frequencies directly and has 22 extra registers for the chip's vibrato, tremolo, envelopes and noise shapes.

### Sound effects

The effects in `SOUNDS.BIN` are written for the PC speaker. `mindset_csp_sfx_update` converts their pitch for voice 4. Anything above 2.5 kHz is lowered by whole octaves, because the Mindset's output filter would muffle it.

### Sending values to the chip

The driver does not write to the chip on every change. It keeps a copy of all CSP registers and marks the ones that changed. Once per tick, the marked registers are sent with a single BIOS call (`INT EEh`, `AH=25h`).

Two details are easy to break:

- **The lock.** The BIOS sends a register number and then its value, with interrupts enabled. If the timer interrupt sent its own data in between, the value would end up in the wrong register. The main program therefore sets `mindset_csp_lock` while it talks to the chip, and the interrupt leaves its changes for the next tick.
- **Setting the mode once.** The sound modes are set once and not again for each song. Entering mode 2 again resets some of the chip's registers a few milliseconds later, which would spoil the start of a song.

## Joystick and mouse

The joystick goes in port A and the mouse in port B. `mndinput.s` reads both with one BIOS call (`INT EEh`, `AH=1Fh`) and turns them into ordinary key codes, so the rest of the game sees only a keyboard.

| Input | In menus | In the game |
| --- | --- | --- |
| Joystick direction, mouse movement | Arrow keys | Arrow keys |
| Button 1, left mouse button | Enter | Space |
| Button 2, right mouse button | Esc | Esc |

The keyboard is always checked first. Holding a joystick direction repeats it after a short delay, and the mouse sends one arrow key for every 8 counts of movement.

## Leaving the game

`EXITPROG` restores the original video mode, timer rate and `INT 08h` handler, and silences the sound chip. It prints its closing message with the DOS call `INT 21h`, `AH=02h`. `INT 29h`, a common shortcut for this, has no handler in the Mindset's MS-DOS 2.11 and would crash.

## Testing

DOSBox does not emulate the Mindset. The port has been tested in the [Mindset_Rust](https://github.com/thePublicer/Mindset_Rust) emulator, but it has not yet been confirmed on a real Mindset. The remaining checks are listed in [`todo.md`](../todo.md).
