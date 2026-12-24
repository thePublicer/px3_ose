# How the Tandy 2000 port works

This document explains how Planet X3 runs on the 1983 Tandy 2000: what the machine needs that an IBM PC does not, and where the code for it lives. For command lines, build options and the asset tools, see the [README](../README.md). The Mindset port has [its own document](mindset.md).

## The machine

| | Tandy 2000 | What it means for the game |
| --- | --- | --- |
| CPU | Intel 80186 at 8 MHz | The system timer and interrupt controller are inside the CPU |
| Memory | 256 KiB is enough for the game | Artwork has to be small |
| Video | Hi-Res Graphics Board: 640x400, 8 colors out of 16 | Four times the dots of the VGA version, but far fewer colors |
| Sound | Speaker driven by an 8253 timer chip | The PC speaker music works, with different ports and pitch values |
| DOS clock | 100 ticks a second, not 18.2 | The game cannot simply call the old timer handler on every fourth tick |

The Tandy 2000 runs MS-DOS, but its chips are at different addresses from a PC's. The game needs the Hi-Res Graphics Board and does not use the text-only display.

## Where the code is

| File | Contents |
| --- | --- |
| [`src/video/tandy2k.s`](../src/video/tandy2k.s) | Detection, palettes, drawing routines, title screen, tile conversion |
| [`src/system/interrup.s`](../src/system/interrup.s) | Timer interrupt |
| [`src/audio/soundsys.s`](../src/audio/soundsys.s) | Speaker output, in the parts that check `is_tandy2000` |
| [`src/system/diskio.s`](../src/system/diskio.s) | Loading the dithered artwork |
| [`src/maingame/modevars.s`](../src/maingame/modevars.s) | `mode_vars_tandy2k`, the table of settings and drawing routines |
| [`tools/vga2t2k.py`](../tools/vga2t2k.py) | Artwork converter |

The game logic is shared with every other platform. The engine calls its drawing routines through a table, and the Tandy 2000 supplies its own. Code that cannot go through a table, such as the timer, checks the `is_tandy2000` flag.

There are two executables:

- `px3_ose.com` supports all platforms and detects the Tandy 2000 when it starts. The video mode is `/vt`.
- `px3_t2k.com` is built with `TANDY2K_ONLY=1`. It leaves out the other platforms' drivers and uses 80186 instructions directly. Unpacked, it is about 43 KiB instead of 63 KiB. The video mode is `/va`, and `/vt` works too.

## Startup

`detect_tandy2000` runs before anything touches the timer, because the PC timer code must not run on this machine. It checks that:

1. the machine has not already been recognized as a Mindset;
2. port `0180h` reads `02h`, the Hi-Res board's identification;
3. two planes of video memory at `E000:0000` can hold different values at the same address. The original contents are put back afterwards.

The timer interrupt is installed next, then the video and audio modes are taken from the command line or a menu. After that the game divides up its memory, loads the font and switches to graphics.

## Memory

The program lays out its memory in this order, straight after its own code:

| Block | Size | Use |
| --- | ---: | --- |
| Program and stack | 44 KiB | `px3_t2k.com`, unpacked |
| `MAPSEG` | 32 KiB | Current map |
| `TILESEG` | 48 KiB | 256 tiles, ready to draw |
| `SSY_SEG` | 33.5 KiB | Music data and sound state |
| `SCRATCHSEG` | 16 KiB | Loading and unpacking files |
| **Total** | **about 173 KiB** | |

The dithered files are too big for `SCRATCHSEG`, and they barely compress. They are unpacked in place inside `TILESEG` instead, by pointing `SCRATCHSEG` there while they load. `TILESEG` has 32 spare bytes at its end so that this can work. The title screen can use the same space because every game loads its tiles when it starts.

## Graphics

### Screen layout

The screen is made of three planes, each holding one bit of the color number for every dot. A row is 80 bytes and a plane is 32,000 bytes. In each byte, the highest bit is the leftmost dot.

All three planes share the same addresses, starting at `E000:0000`. Port `01A0h` chooses which one the CPU sees:

| Value | Meaning |
| ---: | --- |
| `31h`, `32h`, `34h` | Graphics on, plane 0, 1 or 2 |
| `00h` | Back to text |

Ports `0180h` to `018Eh` (even numbers) hold the eight palette entries, each one of the 16 usual IRGB colors.

There is no drawing hardware, so the CPU does everything. Each drawing routine finishes one plane before moving to the next. `i_plot_tile_tandy2k` therefore changes planes only three times per tile, however many rows it has.

### From 320x200 to 640x400

The game was designed around a 320x200 picture, so each of its pixels covers two dots across and two rows down. A tile of 16x16 pixels becomes 32x32 dots.

The two rows are always identical, so only one is stored and it is drawn twice. A tile then takes 64 bytes per plane, and 256 tiles in three planes take 48 KiB.

### Dithered artwork (`*.T2K`)

Eight colors are too few for the VGA artwork, but the extra dots help: two different dots side by side look like a color in between. `tools/vga2t2k.py` uses this to convert the VGA tiles and title screen ahead of time.

- **Tiles** use a set of fixed 4x2 dot patterns. Tiles must join up without visible seams, and a fixed pattern gives the same result wherever a tile is placed. The converter avoids mixing colors that are far apart, because those patterns look noisy.
- **The title screen** is a single picture with no seams to worry about, so it uses error diffusion: the error left by each dot is passed on to its neighbors.

Each picture has its own eight colors:

| Picture | Differs from the standard palette |
| --- | --- |
| Tiles 1 (grass) | Dark red instead of bright red |
| Tiles 2 (snow) | Bright cyan instead of brown |
| Tiles 3 (desert) | No difference |
| Title | Dark blue instead of green, dark red instead of brown |

The standard palette is black, bright blue, green, light gray, bright red, brown, yellow and white. Text, menus and the radar use the same color numbers with every tile set, so a replacement has to suit them too.

The palettes are written down twice, in `tools/vga2t2k.py` and in `src/video/tandy2k.s`. **If you change one, change the other**, or the colors will be wrong.

### Fallback artwork (`*.TDY`)

At startup the game looks for `TILE1.T2K` and `MENU.T2K` in the current directory. If either is missing, it uses the 160x200 Tandy version of the tiles or the title screen instead. The two are checked separately. Each Tandy pixel covers four dots across and two rows down, and a table maps its 16 colors onto the eight.

The frame around the playing field (`SCREEN1.TDY`) always uses the Tandy artwork.

### Gray scale

The `/g` option is for a monochrome monitor on the Hi-Res board. It loads a gray ramp for the Tandy artwork. The dithered pictures keep their own palettes, because those already give the right shades on such a monitor.

### Fade-in

Full screens appear as a scatter of dots. A shift register visits every offset once in a scrambled order, and a small routine copies that position into all three planes. The shift register is shared engine code. The Tandy 2000 supplies two copy routines, one for Tandy artwork and one for the dithered title.

## Timer

The game needs about 72.8 ticks a second. MS-DOS on the Tandy 2000 keeps time by counting 100 interrupts a second from the 80186's internal Timer 0. Neither rate is a multiple of the other.

`setup_new_interrupt` runs Timer 0 at 145.6 Hz, twice the game's rate, by dividing its 2 MHz clock by 13736. Then:

- **Every second interrupt is a game tick**, which gives 72.8 Hz.
- **The DOS handler is called 100 times a second.** The code adds 13736 to a counter on every interrupt. When the counter reaches 20000, the length of one DOS tick, it subtracts 20000 and calls the old handler. The remainder is kept, so the clock does not drift.
- **All other interrupts** are acknowledged directly at the 80186's interrupt controller (port `FF22h`).

Because 145.6 is more than 100, one interrupt never has to call the DOS handler twice.

On a PC the game takes random numbers from the 8253 timer chip. The Tandy 2000 uses a 16-bit shift register mixed with the tick counters instead, the same code as the Mindset.

## Sound

The game plays its PC speaker music (`S_*.BIN`) and sound effects through the Tandy 2000's speaker. Only the last step, sending the pitch to the hardware, is different:

| | IBM PC | Tandy 2000 |
| --- | --- | --- |
| 8253 channel | 2 | 0 |
| Pitch goes to port | `42h` | `40h` |
| Control port | `43h` | `46h` |
| Chip's clock | 1.193 MHz | 1.000 MHz |
| Speaker on and off | Port `61h` | Port `00h` |

Because the clock is slower, the same number would give a lower note. The code multiplies each value by 54925/65536, about 0.838, to correct the pitch.

Port `00h` also controls other parts of the machine, including the keyboard and the inputs that let the system timers run. The values the game writes (`FDh` for on, `F1h` for off) keep all of those enabled.

## Leaving the game

`EXITPROG` switches the board back to text, restores the four palette entries that text mode uses, and puts back the timer settings and the `INT 08h` handler. The speaker is turned off.

## Testing

DOSBox does not emulate the Tandy 2000. The port has been tested in the [Tandy2000_Rust](https://github.com/thePublicer/Tandy2000_Rust) emulator with 256 KiB of memory: all three tile sets, saving and loading, returning to the title, leaving to DOS, `/g`, and the fallback artwork.

It has not been tried on a real Tandy 2000 or a real color monitor. Combat, and every single unit and building, have not been checked either.
