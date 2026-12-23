
UPX ?= upx
ZX7 ?= z88dk-zx7
PYTHON3 ?= python3

# Set MINDSET_ONLY=1 to build only the 1984 Mindset version (executable, assets, and disk images).
# Set TANDY2K_ONLY=1 to build only the 1983 Tandy 2000 version (executable, assets, and disk images).
# MINDSET_GFX controls which Mindset artwork formats are bundled: both (default), mnd, or tdy.
# MND_FLAGS passes extra flags to tools/vga2mnd.py (e.g. MND_FLAGS=--dither).
MINDSET_ONLY ?= 0
TANDY2K_ONLY ?= 0
MINDSET_GFX ?= both
MND_FLAGS ?=

SRC := src/3rdparty/*.s src/audio/*.s src/compat/*.s src/maingame/*.s src/system/*.s src/video/*.s

MAPS := map00.map map01.map map02.map map03.map map04.map map05.map map06.map map07.map map08.map map09.map map10.map map11.map map12.map map13.map
MAPS1 := map00.map map01.map map02.map map04.map map05.map map06.map map08.map map09.map map10.map map11.map map12.map map13.map
MAPS2 := map03.map map07.map

MUSIC_ADLIB := a_lose.bin a_menu.bin a_mus01.bin a_mus02.bin a_mus03.bin a_mus04.bin a_mus05.bin a_mus06.bin a_mus07.bin a_win.bin
MUSIC_TANDY := t_lose.bin t_menu.bin t_mus01.bin t_mus02.bin t_mus03.bin t_mus04.bin t_mus05.bin t_mus06.bin t_mus07.bin t_win.bin
MUSIC_SPEAKER := s_lose.bin s_menu.bin s_mus01.bin s_mus02.bin s_mus03.bin s_mus04.bin s_mus05.bin s_mus06.bin s_mus07.bin s_win.bin
MUSIC_MT32 := m_init.bin m_lose.bin m_menu.bin m_mus01.bin m_mus02.bin m_mus03.bin m_mus04.bin m_mus05.bin m_mus06.bin m_mus07.bin m_win.bin m_andrs1.bin m_andrs2.bin m_andrs3.bin m_andrs4.bin
MUSIC_SC55 := g_lose.bin g_menu.bin g_mus01.bin g_mus02.bin g_mus03.bin g_mus04.bin g_mus05.bin g_mus06.bin g_mus07.bin g_win.bin

MUSIC_NO_MIDI := $(MUSIC_ADLIB) $(MUSIC_TANDY) $(MUSIC_SPEAKER)
MUSIC_MIDI := $(MUSIC_MT32) $(MUSIC_SC55)

TILEDESC := tiledat1.dat tiledat2.dat tiledat3.dat mirrors1.dat mirrors2.dat mirrors3.dat
FONTS := font.cga font.cmp font.vga font.cgt
FONT_MINDSET := font.vga
SOUND := sounds.bin

# get most recent tag, suffix with distance from current commit and commit hash if the tag is not on HEAD
# the resulting string will be displayed in the program's exit message
GIT_TAG = "'$(shell git describe --always)'"

# determine whether there are uncommitted changes and write "" or " + mods" to a variable
# the resulting string will be displayed in the program's exit message
GIT_MODIFIED = "'$(shell git diff --quiet HEAD src/* || echo " + mods")'"

# synthesize a time stamp from the HEAD commit's author date and the version number (i.e. most recent tag) interpreted as time of day
# this time stamp will be used for all files on all generated disk images
GIT_TIME_FROM_TAG = $(shell (git describe --abbrev=0 2>/dev/null || echo 00:00:00) | sed -E -e 's/^([0-9])\./0\1./' -e 's/\.([0-9])\./.0\1./' -e 's/\.([0-9])$$/.0\1/' -e 's/\./:/g')
DATE_ISO = $(shell git show -s --format=%cs)T$(GIT_TIME_FROM_TAG)+00:00
DATE_UNIX = $(shell $(PYTHON3) -c "from datetime import datetime; print(int(datetime.fromisoformat('$(DATE_ISO)').timestamp()))")

# pass version strings to yasm and sneak in some compatibility headers
YASM_FLAGS := -I src/3rdparty/ -I src/audio/ -I src/compat/ -I src/maingame/ -I src/system/ -I src/video/ --mapfile=build/map.txt -D GIT_TAG=$(GIT_TAG) -D GIT_MODIFIED=$(GIT_MODIFIED) -P symmap.s -P pushpop.s -P emu80186.s
YASM_FLAGS_MINDSET := -I src/3rdparty/ -I src/audio/ -I src/compat/ -I src/maingame/ -I src/system/ -I src/video/ --mapfile=build/map_mnd.txt -D MINDSET_ONLY=1 -D GIT_TAG=$(GIT_TAG) -D GIT_MODIFIED=$(GIT_MODIFIED) -P symmap.s -P pushpop.s
YASM_FLAGS_TANDY2K := -I src/3rdparty/ -I src/audio/ -I src/compat/ -I src/maingame/ -I src/system/ -I src/video/ --mapfile=build/map_t2k.txt -D TANDY2K_ONLY=1 -D GIT_TAG=$(GIT_TAG) -D GIT_MODIFIED=$(GIT_MODIFIED) -P symmap.s -P pushpop.s

# environment variables for mtools: no long file names, fixed time stamps, fixed time zone
MCOPYOPTS := MTOOLS_NO_VFAT=1 SOURCE_DATE_EPOCH=$(DATE_UNIX) TZ=UTC

ifeq ($(MINDSET_ONLY),1)
default_target: mindset
else ifeq ($(TANDY2K_ONLY),1)
default_target: tandy2k
else
default_target: build/px3_ose.com
endif

build/px3_ose.com: build/game_rel.com
	rm -f build/px3_ose.com
	$(UPX) --8086 -o build/px3_ose.com build/game_rel.com
	touch build/px3_ose.com

build/game_rel.com: Makefile $(SRC)
	mkdir -p build
	yasm -o build/game_rel.com $(YASM_FLAGS) -f bin src/maingame/main.s

# Mindset-only build (strips non-Mindset video/audio drivers for extra 256 KiB RAM headroom)
mindset: build/px3_mnd.com

build/px3_mnd.com: build/game_mnd.com
	rm -f build/px3_mnd.com
	$(UPX) --8086 -o build/px3_mnd.com build/game_mnd.com
	touch build/px3_mnd.com

build/game_mnd.com: Makefile $(SRC)
	mkdir -p build
	yasm -o build/game_mnd.com $(YASM_FLAGS_MINDSET) -f bin src/maingame/main.s

# Tandy 2000-only build (strips non-Tandy 2000 video/audio drivers & uses native Intel 80186 opcodes)
tandy2k: build/px3_t2k.com

build/px3_t2k.com: build/game_t2k.com
	rm -f build/px3_t2k.com
	$(UPX) --8086 -o build/px3_t2k.com build/game_t2k.com
	touch build/px3_t2k.com

build/game_t2k.com: Makefile $(SRC)
	mkdir -p build
	yasm -o build/game_t2k.com $(YASM_FLAGS_TANDY2K) -f bin src/maingame/main.s

# game assets

ifeq ($(MINDSET_ONLY),1)
assets: assets_mindset
else ifeq ($(TANDY2K_ONLY),1)
assets: assets_tandy2k
else
assets: graphics maps music tiledesc fonts sound build/assets/manual.txt
endif

# engine manual with CRLF line endings

build/assets/manual.txt: assets/manual.txt
	mkdir -p build/assets
	dos2unix -n $< $@
	unix2dos $@ $@

# Mindset 4bpp .MND assets: compress pre-built assets/*.mnd if present,
# otherwise auto-convert from assets/*.vga via tools/vga2mnd.py

build/assets/%.mnd: assets/%.mnd
	mkdir -p build/assets
	$(ZX7) -f $< $@

build/assets/%.mnd: assets/%.vga tools/vga2mnd.py
	mkdir -p build/assets
	$(PYTHON3) tools/vga2mnd.py $< $(MND_FLAGS) -o $@.raw
	$(ZX7) -f $@.raw $@
	rm -f $@.raw

# Tandy 2000 dithered .T2K tilesets and title screen, converted from assets/*.vga via tools/vga2t2k.py

build/assets/%.t2k: assets/%.vga tools/vga2t2k.py tools/vga2mnd.py src/video/palsluts.s
	mkdir -p build/assets
	$(PYTHON3) tools/vga2t2k.py $< -o $@.raw
	$(ZX7) -f $@.raw $@
	rm -f $@.raw

# generic build rule for ZX7 compressed files

build/assets/%: assets/%
	mkdir -p build/assets
	$(ZX7) -f $< $@

# maps

maps: $(addprefix build/assets/, $(MAPS))

# music

music: music_adlib music_speaker music_tandy music_sc55 music_mt32

music_adlib: $(addprefix build/assets/, $(MUSIC_ADLIB))

music_speaker: $(addprefix build/assets/, $(MUSIC_SPEAKER))

music_tandy: $(addprefix build/assets/, $(MUSIC_TANDY))

# Optional native 6-voice Mindset CSP soundtrack conversion (MINDSET_MUSIC=csp):
# Upgrades assets/t_*.bin into native DEVICE_MINDSET_CSP=4 tracks via tools/mid2csp.py.
# Mode stamp ensures switching between tandy and csp always rebuilds build/assets/t_*.bin.
ifeq ($(MINDSET_MUSIC),csp)
build/assets/.mindset_music_csp:
	mkdir -p build/assets
	rm -f build/assets/.mindset_music_tandy $(addprefix build/assets/, $(MUSIC_TANDY))
	touch $@

build/assets/t_%.bin: assets/t_%.bin tools/mid2csp.py build/assets/.mindset_music_csp
	mkdir -p build/assets
	$(PYTHON3) tools/mid2csp.py $< $(CSP_FLAGS) --zx7 -o $@
else
build/assets/.mindset_music_tandy:
	mkdir -p build/assets
	rm -f build/assets/.mindset_music_csp $(addprefix build/assets/, $(MUSIC_TANDY))
	touch $@

build/assets/t_%.bin: assets/t_%.bin build/assets/.mindset_music_tandy
	mkdir -p build/assets
	$(ZX7) -f $< $@
endif

mindset_music_csp:
	$(MAKE) MINDSET_MUSIC=csp music_tandy

music_sc55: $(addprefix build/assets/, $(MUSIC_SC55))

music_mt32: $(addprefix build/assets/, $(MUSIC_MT32))

# sound

sound: $(addprefix build/assets/, $(SOUND))

# graphics

graphics: graphics_320x200_vga graphics_320x200_cga graphics_160x200_tdy graphics_160x200_cmp graphics_640x200_cga graphics_160x200_cgt

TILES_VGA := tile1.vga tile2.vga tile3.vga
SCREENS_VGA := menu.vga screen1.vga
TILES_CGA := tile1.cga tile2.cga tile3.cga
SCREENS_CGA := menu.cga screen1.cga
TILES_TDY := tile1.tdy tile2.tdy tile3.tdy
SCREENS_TDY := menu.tdy screen1.tdy
TILES_MND := tile1.mnd tile2.mnd tile3.mnd
SCREENS_MND := menu.mnd screen1.mnd
TILES_T2K := tile1.t2k tile2.t2k tile3.t2k
TILES_CMP := tile1.cmp tile2.cmp tile3.cmp
SCREENS_CMP := menu.cmp screen1.cmp
TILES_CG2 := tile1.cg2 tile2.cg2 tile3.cg2
TILES_CGT := tile1.cgt tile2.cgt tile3.cgt
SCREENS_CGT := menu.cgt screen1.cgt

TILES_ALL := $(TILES_VGA) $(TILES_CGA) $(TILES_TDY) $(TILES_CMP) $(TILES_CG2) $(TILES_CGT)
SCREENS_ALL := $(SCREENS_VGA) $(SCREENS_CGA) $(SCREENS_TDY) $(SCREENS_CMP) $(SCREENS_CGT)

ifeq ($(MINDSET_GFX),tdy)
MINDSET_GFX_FILES := $(TILES_TDY) $(SCREENS_TDY)
else ifeq ($(MINDSET_GFX),mnd)
MINDSET_GFX_FILES := $(TILES_MND) $(SCREENS_MND)
else
MINDSET_GFX_FILES := $(TILES_MND) $(SCREENS_MND) $(TILES_TDY) $(SCREENS_TDY)
endif

MINDSET_ASSETS := $(MINDSET_GFX_FILES) $(MUSIC_TANDY) $(MAPS) $(TILEDESC) $(FONT_MINDSET) $(SOUND)
TANDY2K_ASSETS := $(TILES_T2K) menu.t2k screen1.tdy $(MUSIC_SPEAKER) $(MAPS) $(TILEDESC) font.vga $(SOUND)

graphics_320x200_vga: $(addprefix build/assets/, $(TILES_VGA) $(SCREENS_VGA))

graphics_320x200_cga: $(addprefix build/assets/, $(TILES_CGA) $(SCREENS_CGA))

graphics_160x200_tdy: $(addprefix build/assets/, $(TILES_TDY) $(SCREENS_TDY))

graphics_320x200_mnd: $(addprefix build/assets/, $(TILES_MND) $(SCREENS_MND))

graphics_160x200_cmp: $(addprefix build/assets/, $(TILES_CMP) $(SCREENS_CMP))

graphics_640x200_cga: $(addprefix build/assets/, $(TILES_CG2))

graphics_160x200_cgt: $(addprefix build/assets/, $(TILES_CGT) $(SCREENS_CGT))

# tile descriptions

tiledesc: $(addprefix build/assets/, $(TILEDESC))

# fonts

fonts: $(addprefix build/assets/, $(FONTS))

# Mindset-only game assets (skips CGA/CMP/CG2/CGT/VGA/AdLib/Speaker/MIDI)

assets_mindset mindset_assets: $(addprefix build/assets/, $(MINDSET_ASSETS)) build/assets/manual.txt

# Tandy 2000-only game assets (T2K graphics + Speaker music + FONT.VGA + maps/sounds)

assets_tandy2k tandy2k_assets: $(addprefix build/assets/, $(TANDY2K_ASSETS)) build/assets/manual.txt

ifeq ($(MINDSET_ONLY),1)
px3_full: px3_mindset
else ifeq ($(TANDY2K_ONLY),1)
px3_full: px3_tandy2k
else
px3_full: build/full_720.img build/midi_720.img build/1st_360.img build/2nd_360.img build/midi_360.img build/full1440.img build/full1200.img
endif

# Mindset-only full package (binary + Mindset assets: ready-to-copy dir + 360K & 720K disk images)
px3_mindset mindset_full: mindset_dir build/mindset_360.img build/mindset_720.img

# Tandy 2000-only full package (binary + Tandy 2000 assets: ready-to-copy dir + 720K disk image)
px3_tandy2k tandy2k_full: tandy2k_dir build/tandy2k_720.img

tandy2k_dir: assets_tandy2k build/px3_t2k.com
	rm -rf build/tandy2k
	mkdir -p build/tandy2k
	cp build/px3_t2k.com build/tandy2k/px3_t2k.com
	cp build/assets/manual.txt build/tandy2k/manual.txt
	cp assets/maplist.bin build/tandy2k/maplist.bin
	set -e; $(foreach file,$(TANDY2K_ASSETS),cp build/assets/$(file) build/tandy2k/$(file);)

mindset_dir: assets_mindset build/px3_mnd.com
	rm -rf build/mindset
	mkdir -p build/mindset
	cp build/px3_mnd.com build/mindset/px3_mnd.com
	cp build/assets/manual.txt build/mindset/manual.txt
	cp assets/maplist.bin build/mindset/maplist.bin
	set -e; $(foreach file,$(MINDSET_ASSETS),cp build/assets/$(file) build/mindset/$(file);)

# Optional bootable Mindset floppy configuration:
#   MINDSET_BOOT=path/to/boot.bin       512-byte Mindset MS-DOS boot sector (mformat -B -k)
#   MINDSET_DOS_DIR=path/to/dos_sys     Directory containing IO.SYS, MSDOS.SYS, COMMAND.COM
#                                       (or IBMBIO.COM, IBMDOS.COM, COMMAND.COM)
#   MINDSET_AUTOEXEC="px3_mnd /vb /ab"  Write AUTOEXEC.BAT (use 1 for default "px3_mnd /vb /ab")
# Note: when MINDSET_BOOT is set, -k preserves MS-DOS 2.x boot code/messages at bytes 0x20..0x3D
# and the volume label is applied AFTER copying IO.SYS/MSDOS.SYS so they stay at dir entries 0..1.
MINDSET_AUTOEXEC_CMD := $(if $(filter 1,$(MINDSET_AUTOEXEC)),px3_mnd /vb /ab,$(MINDSET_AUTOEXEC))

define FORMAT_MINDSET_FLOPPY
	@if [ -n "$(MINDSET_BOOT)" ]; then \
		mformat -i $@ -C -f $(1) -B "$(MINDSET_BOOT)" -k; \
	else \
		mformat -i $@ -C -f $(1) -v "PX3-MND" -N "$(2)"; \
	fi
	@if [ -n "$(MINDSET_DOS_DIR)" ]; then \
		set -e; \
		for syspair in "IO.SYS:1" "IBMBIO.COM:1" "MSDOS.SYS:1" "IBMDOS.COM:1" "COMMAND.COM:0"; do \
			name="$${syspair%%:*}"; hidden="$${syspair##*:}"; \
			found="$$(find "$(MINDSET_DOS_DIR)" -maxdepth 1 -iname "$$name" -print -quit)"; \
			if [ -n "$$found" ]; then \
				$(MCOPYOPTS) mcopy -i $@ "$$found" "::$$name"; \
				if [ "$$hidden" = "1" ]; then mattrib -i $@ +s +h +r "::$$name"; fi; \
			fi; \
		done; \
	fi
	@if [ -n "$(MINDSET_BOOT)" ]; then \
		mlabel -i $@ ::PX3-MND; \
	fi
	@if [ -n "$(MINDSET_AUTOEXEC_CMD)" ]; then \
		printf '@echo off\r\n%s\r\n' "$(MINDSET_AUTOEXEC_CMD)" > $@.autoexec.bat; \
		$(MCOPYOPTS) mcopy -i $@ $@.autoexec.bat ::AUTOEXEC.BAT; \
		rm -f $@.autoexec.bat; \
	fi
endef

build/mindset_360.img: assets_mindset build/px3_mnd.com $(MINDSET_BOOT)
	rm -f $@
	$(call FORMAT_MINDSET_FLOPPY,360,8B03360D)
	$(MCOPYOPTS) mcopy -i $@ build/px3_mnd.com ::px3_mnd.com
	$(MCOPYOPTS) mcopy -i $@ build/assets/manual.txt ::manual.txt
	$(MCOPYOPTS) mcopy -i $@ assets/maplist.bin ::maplist.bin
	set -e; $(foreach file,$(MINDSET_ASSETS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)

build/mindset_720.img: assets_mindset build/px3_mnd.com $(MINDSET_BOOT)
	rm -f $@
	$(call FORMAT_MINDSET_FLOPPY,720,8B03720D)
	$(MCOPYOPTS) mcopy -i $@ build/px3_mnd.com ::px3_mnd.com
	$(MCOPYOPTS) mcopy -i $@ build/assets/manual.txt ::manual.txt
	$(MCOPYOPTS) mcopy -i $@ assets/maplist.bin ::maplist.bin
	set -e; $(foreach file,$(MINDSET_ASSETS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)

# Optional bootable Tandy 2000 720 KiB floppy configuration:
#   TANDY2K_BOOT=path/to/boot.bin       512-byte Tandy 2000 MS-DOS boot sector (mformat -B -k)
#   TANDY2K_DOS_DIR=path/to/dos_sys     Directory containing IO.SYS, MSDOS.SYS, COMMAND.COM
#   TANDY2K_AUTOEXEC="px3_t2k /va /ab"  Write AUTOEXEC.BAT (use 1 for default "px3_t2k /va /ab")
TANDY2K_AUTOEXEC_CMD := $(if $(filter 1,$(TANDY2K_AUTOEXEC)),px3_t2k /va /ab,$(TANDY2K_AUTOEXEC))

build/tandy2k_720.img: assets_tandy2k build/px3_t2k.com $(TANDY2K_BOOT)
	rm -f $@
	@if [ -n "$(TANDY2K_BOOT)" ]; then \
		mformat -i $@ -C -f 720 -B "$(TANDY2K_BOOT)" -k; \
	else \
		mformat -i $@ -C -f 720 -v "PX3-T2K" -N "8B037202"; \
	fi
	@if [ -n "$(TANDY2K_DOS_DIR)" ]; then \
		set -e; \
		for syspair in "IO.SYS:1" "IBMBIO.COM:1" "MSDOS.SYS:1" "IBMDOS.COM:1" "COMMAND.COM:0"; do \
			name="$${syspair%%:*}"; hidden="$${syspair##*:}"; \
			found="$$(find "$(TANDY2K_DOS_DIR)" -maxdepth 1 -iname "$$name" -print -quit)"; \
			if [ -n "$$found" ]; then \
				$(MCOPYOPTS) mcopy -i $@ "$$found" "::$$name"; \
				if [ "$$hidden" = "1" ]; then mattrib -i $@ +s +h +r "::$$name"; fi; \
			fi; \
		done; \
	fi
	@if [ -n "$(TANDY2K_BOOT)" ]; then \
		mlabel -i $@ ::PX3-T2K; \
	fi
	@if [ -n "$(TANDY2K_AUTOEXEC_CMD)" ]; then \
		printf '@echo off\r\n%s\r\n' "$(TANDY2K_AUTOEXEC_CMD)" > $@.autoexec.bat; \
		$(MCOPYOPTS) mcopy -i $@ $@.autoexec.bat ::AUTOEXEC.BAT; \
		rm -f $@.autoexec.bat; \
	fi
	$(MCOPYOPTS) mcopy -i $@ build/px3_t2k.com ::px3_t2k.com
	$(MCOPYOPTS) mcopy -i $@ build/assets/manual.txt ::manual.txt
	$(MCOPYOPTS) mcopy -i $@ assets/maplist.bin ::maplist.bin
	set -e; $(foreach file,$(TANDY2K_ASSETS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)

# - set serial number with -N
# - TODO: set boot sector with -B
# - force a specific file date and time
# - prevent VFAT names
build/full_720.img: assets build/px3_ose.com
	mformat -i $@ -C -f 720 -v "PX3-FULL" -N "8B03720F"
	$(MCOPYOPTS) mcopy -i $@ build/px3_ose.com ::px3_ose.com
	$(MCOPYOPTS) mcopy -i $@ build/assets/manual.txt ::manual.txt
	$(MCOPYOPTS) mcopy -i $@ assets/maplist.bin ::maplist.bin
	$(foreach file,$(TILES_ALL) $(SCREENS_ALL),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MUSIC_NO_MIDI),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MAPS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(TILEDESC),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(FONTS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(SOUND),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)

build/midi_720.img: assets
	mformat -i $@ -C -f 720 -v "PX3-MIDI" -N "8B03720A"
	$(foreach file,$(MUSIC_MIDI),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)

build/1st_360.img: assets build/px3_ose.com
	mformat -i $@ -C -f 360 -v "PX3-1ST" -N "8B033601"
	$(MCOPYOPTS) mcopy -i $@ build/px3_ose.com ::px3_ose.com
	$(MCOPYOPTS) mcopy -i $@ build/assets/manual.txt ::manual.txt
	$(MCOPYOPTS) mcopy -i $@ assets/maplist.bin ::maplist.bin
	$(foreach file,$(TILES_CGA) $(TILES_TDY) $(SCREENS_CGA) $(SCREENS_TDY) $(SCREENS_CMP),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MUSIC_NO_MIDI),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MAPS1),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(TILEDESC),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(FONTS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(SOUND),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)

build/2nd_360.img: assets build/px3_ose.com
	mformat -i $@ -C -f 360 -v "PX3-2ND" -N "8B033602"
	$(MCOPYOPTS) mcopy -i $@ build/px3_ose.com ::px3_ose.com
	$(MCOPYOPTS) mcopy -i $@ assets/maplist.bin ::maplist.bin
	$(foreach file,$(TILES_VGA) $(TILES_CMP) $(TILES_CG2) $(TILES_CGT) $(SCREENS_VGA) $(SCREENS_CMP) $(SCREENS_CG2) $(SCREENS_CGT),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MAPS2),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(TILEDESC),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(FONTS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(SOUND),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)

build/midi_360.img: assets
	mformat -i $@ -C -f 360 -v "PX3-MIDI" -N "8B03360A"
	$(foreach file,$(MUSIC_MIDI),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)

build/full1440.img: assets build/px3_ose.com
	mformat -i $@ -C -f 1440 -v "PX3-FULL" -N "8B031440"
	$(MCOPYOPTS) mcopy -i $@ build/px3_ose.com ::px3_ose.com
	$(MCOPYOPTS) mcopy -i $@ build/assets/manual.txt ::manual.txt
	$(MCOPYOPTS) mcopy -i $@ assets/maplist.bin ::maplist.bin
	$(foreach file,$(TILES_ALL) $(SCREENS_ALL),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MUSIC_NO_MIDI),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MAPS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(TILEDESC),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(FONTS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(SOUND),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MUSIC_MIDI),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)

build/full1200.img: assets build/px3_ose.com
	mformat -i $@ -C -f 1200 -v "PX3-FULL" -N "8B031200"
	$(MCOPYOPTS) mcopy -i $@ build/px3_ose.com ::px3_ose.com
	$(MCOPYOPTS) mcopy -i $@ build/assets/manual.txt ::manual.txt
	$(MCOPYOPTS) mcopy -i $@ assets/maplist.bin ::maplist.bin
	$(foreach file,$(TILES_ALL) $(SCREENS_ALL),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MUSIC_NO_MIDI),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MAPS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(TILEDESC),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(FONTS),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(SOUND),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)
	$(foreach file,$(MUSIC_MIDI),$(MCOPYOPTS) mcopy -i $@ build/assets/$(file) ::$(file);)

.PHONY: default_target clean mindset assets_mindset mindset_assets mindset_music_csp px3_mindset mindset_full mindset_dir graphics_320x200_mnd tandy2k assets_tandy2k tandy2k_assets px3_tandy2k tandy2k_full tandy2k_dir dosbox_vga dosbox_cga dosbox_tandy dosbox_hercules

clean:
	rm -f build/map.txt build/map_mnd.txt build/map_t2k.txt
	rm -f build/*.img
	rm -f build/*.com
	rm -rf build/mindset build/tandy2k
	rm -f build/assets/*.bin
	rm -f build/assets/*.dat
	rm -f build/assets/*.map
	rm -f build/assets/*.cg2
	rm -f build/assets/*.cga
	rm -f build/assets/*.cgt
	rm -f build/assets/*.cmp
	rm -f build/assets/*.tdy
	rm -f build/assets/*.mnd
	rm -f build/assets/*.t2k
	rm -f build/assets/*.vga
	rm -f build/assets/manual.txt

dosbox_vga: px3_full
	dosbox -conf dosbox/vga.conf

dosbox_ega: px3_full
	dosbox -conf dosbox/ega.conf

dosbox_cga: px3_full
	dosbox -conf dosbox/cga.conf

dosbox_tandy: px3_full
	dosbox -conf dosbox/tandy.conf

dosbox_hercules: px3_full
	dosbox -conf dosbox/hercules.conf
