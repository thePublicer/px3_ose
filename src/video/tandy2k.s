; Engine of Planet X3, a real-time strategy game originally for MS-DOS.
; Copyright (C) 2018-2023  8-Bit Productions LLC and contributors
;
; This program is free software: you can redistribute it and/or modify
; it under the terms of the GNU General Public License as published by
; the Free Software Foundation, either version 2 of the License, or
; (at your option) any later version.
;
; This program is distributed in the hope that it will be useful,
; but WITHOUT ANY WARRANTY; without even the implied warranty of
; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
; GNU General Public License for more details.
;
; You should have received a copy of the GNU General Public License
; along with this program.  If not, see <https://www.gnu.org/licenses/>.
;
; -----
;
; 1983 Tandy 2000 (Intel 80186 @ 8 MHz + Hi-Res Graphics Board)
; native 640x400 8-color planar graphics and hardware detection routines.
;
; Tandy 2000 Hi-Res Graphics Hardware:
;   - VRAM window at E000:0000..E000:7FFF (32 KiB banked across 3 planes)
;   - 640x400 linear: 80 bytes/scanline x 400 scanlines = 32,000 bytes/plane
;   - MSB (bit 7) is the leftmost pixel; color index = (P2<<2) | (P1<<1) | P0
;   - Port 01A0h: bits 2:0 = plane select (01h/02h/04h), bit 4 = gfx_on (10h),
;                 bit 5 = gfx display enable (20h); 00h restores text mode
;   - Ports 0180h..018Eh (even): 8 palette registers (4-bit IRGB, 0..15)
;   - Reading port 0180h returns 02h when the Hi-Res Graphics Board is present

T2K_PAL_BASE    equ     0180h
T2K_PLANE_REG   equ     01a0h
T2K_PLANE0      equ     31h             ; gfx | gfx_on | plane 0
T2K_PLANE1      equ     32h             ; gfx | gfx_on | plane 1
T2K_PLANE2      equ     34h             ; gfx | gfx_on | plane 2
T2K_TEXT_MODE   equ     00h             ; return CM-1 display to text mode

; 8-color IRGB palette (0..15) for Tandy 2000 CM-1 color monitor:
;   0=Black, 1=Bright Blue(9), 2=Green(2), 3=Light Gray(7),
;   4=Bright Red(12), 5=Brown(6), 6=Yellow(14), 7=Bright White(15)
tandy2k_palette_color:
        db      0, 9, 2, 7, 12, 6, 14, 15

; Palettes for the dithered *.T2K tilesets 1..3 (grass, snow, desert); they must match
; TILESETS in tools/vga2t2k.py. Text, menus and radar rely on the usual meaning of
; each index. Also used with /g: these are the right shades on a monochrome monitor.
tandy2k_scene_palettes:
        db      0, 9, 2, 7, 4, 6, 14, 15        ; dark red instead of bright red
        db      0, 9, 2, 7, 12, 11, 14, 15      ; bright cyan instead of brown
        db      0, 9, 2, 7, 12, 6, 14, 15

; Palette for the dithered title screen MENU.T2K; must match TITLE_PALETTE in
; tools/vga2t2k.py: dark blue instead of green, dark red instead of brown
tandy2k_palette_title:
        db      0, 9, 1, 7, 12, 4, 14, 15

tandy2k_probe_tiles:
        db      "TILE1.T2K",0
tandy2k_probe_title:
        db      "MENU.T2K",0

; 8-level grayscale ramp (/g) for a monochrome monitor on the Hi-Res board (a VM-1 on the
; main board only gets plane 0, without the palette):
tandy2k_palette_gray:
        db      0, 1, 2, 3, 6, 7, 14, 15

; 16-entry LUT mapping 4-bit IBM/Tandy IRGB color (0..15) -> 3-bit Tandy 2000 index (0..7)
tandy2k_tdy_to_3bit:
        db      0       ; 0  Black         -> 0 (Black)
        db      1       ; 1  Dark Blue     -> 1 (Bright Blue)
        db      2       ; 2  Dark Green    -> 2 (Green)
        db      1       ; 3  Dark Cyan     -> 1 (Bright Blue)
        db      4       ; 4  Dark Red      -> 4 (Bright Red)
        db      4       ; 5  Dark Magenta  -> 4 (Bright Red)
        db      5       ; 6  Brown         -> 5 (Brown)
        db      3       ; 7  Light Gray    -> 3 (Light Gray)
        db      5       ; 8  Dark Gray     -> 5 (Brown)
        db      1       ; 9  Light Blue    -> 1 (Bright Blue)
        db      2       ; 10 Light Green   -> 2 (Green)
        db      3       ; 11 Light Cyan    -> 3 (Light Gray)
        db      4       ; 12 Light Red     -> 4 (Bright Red)
        db      4       ; 13 Light Magenta -> 4 (Bright Red)
        db      6       ; 14 Yellow        -> 6 (Yellow)
        db      7       ; 15 White         -> 7 (Bright White)

; Scratch buffer for 5 doubled 16-bit glyph rows during plot_string_*_tandy2k
tandy2k_glyph_buf:
        times 5 dw 0

; description:
;       Safely detect whether we are running on a Tandy 2000 with the Hi-Res
;       Graphics Board installed. Must be called after detect_mindset and before
;       setup_new_interrupt so timer/sound/RNG routines use native Tandy 2000 hardware.
; variables:
;       is_tandy2000 [out]
detect_tandy2000:
        push    ax,bx,cx,dx,es
        mov     byte [is_tandy2000],0

        ; Never misidentify a Mindset as a Tandy 2000
        cmp     byte [is_mindset],1
        je      .done

        ; Probe Tandy 2000 Hi-Res board ID at port 0180h (returns 02h when fitted)
        mov     dx,T2K_PAL_BASE
        in      al,dx
        cmp     al,02h
        jne     .done

        ; Confirm independent banked VRAM planes 0 and 1 at E000:0000
        pushf
        cli
        mov     ax,0e000h
        mov     es,ax
        mov     dx,T2K_PLANE_REG

        mov     al,01h                  ; select Plane 0 (display stays in text mode)
        out     dx,al
        mov     bh,[es:0]               ; save original Plane 0 byte

        mov     al,02h                  ; select Plane 1
        out     dx,al
        mov     bl,[es:0]               ; save original Plane 1 byte

        mov     al,01h
        out     dx,al
        mov     byte [es:0],55h

        mov     al,02h
        out     dx,al
        mov     byte [es:0],0aah

        mov     al,01h
        out     dx,al
        mov     cl,[es:0]               ; read back Plane 0

        mov     al,02h
        out     dx,al
        mov     ch,[es:0]               ; read back Plane 1

        ; Restore original bytes and unmap graphics planes
        mov     al,01h
        out     dx,al
        mov     [es:0],bh
        mov     al,02h
        out     dx,al
        mov     [es:0],bl
        mov     al,T2K_TEXT_MODE
        out     dx,al
        popf

        cmp     cl,55h
        jne     .done
        cmp     ch,0aah
        jne     .done

        mov     byte [is_tandy2000],1
.done:
        pop     es,dx,cx,bx,ax
        ret

; description:
;       Load the 8-entry Tandy 2000 Hi-Res palette into ports 0180h..018Eh.
;       Respects /g (grayscale mode). Without MENU.T2K, also called before each full
;       screen bitmap (all TDY artwork then) fades in, with ds = SCRATCHSEG.
set_tandy2k_palette:
        push    ax,cx,dx,si
        mov     si,tandy2k_palette_color
        cmp     byte [cs:cmd_arg_g],1
        jne     load_tandy2k_palette
        mov     si,tandy2k_palette_gray
load_tandy2k_palette:                           ; cs:si = palette; ax, cx, dx, si on the stack
        mov     dx,T2K_PAL_BASE
        mov     cx,8
.loop:
        cs lodsb
        out     dx,al
        add     dx,2
        loop    .loop
        pop     si,dx,cx,ax
        ret

; description:
;       Load the palette of the dithered title screen.
set_tandy2k_title_palette:
        push    ax,cx,dx,si
        mov     si,tandy2k_palette_title
        jmp     load_tandy2k_palette

; description:
;       Load the palette that belongs to the dithered *.T2K tileset just loaded. The tiles
;       themselves need no conversion.
set_tandy2k_scene_palette:
        push    ax,cx,dx,si
        mov     al,[FILENAME_TILES+4]           ; '1'..'3'
        sub     al,'1'
        mov     ah,0
        shl     ax,3
        add     ax,tandy2k_scene_palettes
        mov     si,ax
        jmp     load_tandy2k_palette

; description:
;       Initialize Tandy 2000 640x400 8-color Hi-Res graphics mode.
set_video_mode_tandy2k:
        push    ax,bx,cx,dx,di,es
        mov     ax,0e000h
        mov     es,ax

        ; Clear all 3 graphics planes (32,000 bytes each) and enable Hi-Res display
        mov     dx,T2K_PLANE_REG
        mov     bl,T2K_PLANE0
.clear_plane:
        mov     al,bl
        out     dx,al
        xor     di,di
        xor     ax,ax
        mov     cx,16000
        rep     stosw
        mov     al,bl
        and     al,07h
        shl     al,1
        or      al,30h
        mov     bl,al
        test    bl,07h
        jnz     .clear_plane

        call    set_tandy2k_palette

        ; Without *.T2K tilesets in the current directory, use the *.TDY ones: load 16 KiB
        ; into SCRATCHSEG, then convert to 48 KiB planar TILESEG
        mov     dx,tandy2k_probe_tiles
        call    .probe
        jnc     .tiles_done
        mov     ax,[SCRATCHSEG]
        mov     [TILELOADSEG],ax
        mov     word [tileset_size],16384
        mov     word [convert_tiles],convert_tiles_tandy2k
        mov     word [FILENAME_TILES+6],"TD"
        mov     byte [FILENAME_TILES+8],"Y"
.tiles_done:

        ; Likewise for the title screen. With MENU.T2K, load_title_tandy2k and the tilesets
        ; set the palette, and it stays as it is while other screens fade in over them.
        mov     dx,tandy2k_probe_title
        call    .probe
        jc      .title_tdy
        mov     word [convert_screen],dummy_func
        jmp     .title_done
.title_tdy:
        mov     word [FILENAME_MENU+5],"TD"
        mov     byte [FILENAME_MENU+7],"Y"
.title_done:

        pop     es,di,dx,cx,bx,ax
        ret

; Helper: return with carry set if the file named at ds:dx is not in the current directory
.probe:
        mov     ax,3d00h
        int     21h
        jc      .probe_done
        mov     bx,ax
        mov     ah,3eh
        int     21h
        clc
.probe_done:
        ret

; description:
;       Load the dithered title screen MENU.T2K (3 planes of 200 rows x 80 bytes) and fade
;       it in. It is too big for SCRATCHSEG with 256 KiB of RAM, so it goes to TILESEG,
;       which is free: every game loads its tileset when it starts.
; parameters:
;       ds:si = filename
load_title_tandy2k:
        push    es
        push    di
        push    word [SCRATCHSEG]
        mov     bp,[TILESEG]
        mov     [SCRATCHSEG],bp                 ; decompress in place
        mov     es,bp
        xor     di,di
        mov     cx,48000
        call    loadfile
        pop     word [SCRATCHSEG]
        pop     di
        pop     es

        call    set_tandy2k_title_palette
        push    word [converting_sys_to_vid_movsb]
        mov     word [converting_sys_to_vid_movsb],title_movsb_tandy2k
        push    ds
        mov     ds,[TILESEG]
        xor     si,si
        mov     di,si
        call    fadestart
        pop     ds
        pop     word [converting_sys_to_vid_movsb]
        ret

; description:
;       Fade-in pixel transfer of 8 pixels, 2 scanlines tall, from the title screen in
;       TILESEG to video memory. Ignores offsets beyond the 16000 bytes of a plane.
; parameters:
;       ds: TILESEG
;       di: offset within a plane
;       es: 0E000h
title_movsb_tandy2k:
        cmp     di,16000
        jae     .skip
        push    ax,bx,dx,di
        mov     bx,di
        mov     ax,di
        mov     dl,80
        div     dl                              ; al = row
        mul     dl
        add     di,ax                           ; di = row * 160 + column
        mov     dx,T2K_PLANE_REG
        mov     al,T2K_PLANE0
        out     dx,al
        mov     al,[bx]
        mov     [es:di],al
        mov     [es:di+80],al
        mov     al,T2K_PLANE1
        out     dx,al
        mov     al,[bx+16000]
        mov     [es:di],al
        mov     [es:di+80],al
        mov     al,T2K_PLANE2
        out     dx,al
        mov     al,[bx+32000]
        mov     [es:di],al
        mov     [es:di+80],al
        pop     di,dx,bx,ax
.skip:
        ret

; description:
;       Restore Tandy 2000 text mode and default text-mode palette entries (pal[4..7]).
restore_old_mode_tandy2k:
        push    ax,dx
        mov     dx,T2K_PLANE_REG
        mov     al,T2K_TEXT_MODE
        out     dx,al

        ; Text mode indexes pal[4 | (intense << 1) | fg]: restore 4=0, 5=7, 6=0, 7=15
        mov     dx,T2K_PAL_BASE+8
        mov     al,0
        out     dx,al
        add     dx,2
        mov     al,7
        out     dx,al
        add     dx,2
        mov     al,0
        out     dx,al
        add     dx,2
        mov     al,15
        out     dx,al

        mov     ah,0
        mov     al,[cs:old_mode]
        int     10h
        pop     dx,ax
        ret

; description:
;       Calculate offset in Tandy 2000 640x400 linear VRAM from logical 160x200 coordinates.
; parameters:
;       di: logical coordinates (Y in upper byte, X in lower byte)
; returns:
;       di: offset in video memory (es = 0E000h) for scanline 2*Y
calc_screen_offset_tandy2k:
        mov     cx,di
        mov     bl,ch
        mov     al,160                  ; 2 physical scanlines * 80 bytes/scanline
        mov     ch,0
        mul     bl
        shr     cl,1                    ; 4 physical pixels per logical X -> X/2 bytes
        add     ax,cx
        mov     di,ax
        ret

; description:
;       Clears a rectangle on screen (nominally white) on Tandy 2000 640x400x8.
; parameters:
;       di: destination offset in video memory (es = 0E000h)
;       cx: width on a logical 160x200 screen
;       bx: height on a logical 160x200 screen
clear_rect_white_tandy2k:
        not     word [cs:screen_xor]
        call    clear_rect_tandy2k
        not     word [cs:screen_xor]
        ret

; description:
;       Clears a rectangle on screen (nominally black, or screen_xor) on Tandy 2000.
; parameters:
;       di: destination offset in video memory (es = 0E000h)
;       cx: width on a logical 160x200 screen
;       bx: height on a logical 160x200 screen
clear_rect_tandy2k:
        push    ax,bx,cx,dx,si,di,bp
        shr     cx,1                    ; byte width = logical width / 2
        shl     bx,1                    ; physical scanline count = logical height * 2
        mov     si,bx                   ; si = physical scanline count
        mov     bp,di                   ; bp = saved starting offset
        mov     bl,T2K_PLANE0
.plane_loop:
        mov     dx,T2K_PLANE_REG
        mov     al,bl
        out     dx,al
        mov     ax,[cs:screen_xor]
        mov     di,bp
        mov     dx,si                   ; dx = remaining scanlines
.yloop:
        push    cx
        push    di
        shr     cx,1
        jnc     .even_w
        stosb
.even_w:
        rep     stosw
        pop     di
        pop     cx
        add     di,80
        dec     dx
        jnz     .yloop

        mov     al,bl
        and     al,07h
        shl     al,1
        or      al,30h
        mov     bl,al
        test    bl,07h
        jnz     .plane_loop

        pop     bp,di,si,dx,cx,bx,ax
        ret

; description:
;       Scrolls a rectangle up by one text line (6 logical rows = 12 physical scanlines)
;       on Tandy 2000 640x400x8, clearing the bottom text line.
; parameters:
;       di: destination offset in video memory (es = 0E000h)
;       cx: width on a logical 160x200 screen
;       bx: height on a logical 160x200 screen, excluding the last text line
scroll_up_tandy2k:
        push    ax,bx,cx,dx,si,di,bp,ds
        push    bx                      ; save logical height for bottom clear
        push    cx                      ; save logical width for bottom clear
        push    di                      ; save base offset for bottom clear

        shr     cx,1                    ; byte width
        shl     bx,1                    ; physical scanline count
        mov     bp,di                   ; bp = base offset
        mov     dx,bx                   ; dx = physical scanline count
        push    es
        pop     ds                      ; ds = es = 0E000h

        mov     bl,T2K_PLANE0
.plane_loop:
        push    dx
        mov     dx,T2K_PLANE_REG
        mov     al,bl
        out     dx,al
        pop     dx

        mov     di,bp
        mov     si,bp
        add     si,960                  ; 12 physical scanlines * 80 bytes
        push    dx                      ; save scanline count
.yloop:
        push    cx
        push    si
        push    di
        shr     cx,1
        jnc     .even_w
        movsb
.even_w:
        rep     movsw
        pop     di
        pop     si
        pop     cx
        add     si,80
        add     di,80
        dec     dx
        jnz     .yloop
        pop     dx

        mov     al,bl
        and     al,07h
        shl     al,1
        or      al,30h
        mov     bl,al
        test    bl,07h
        jnz     .plane_loop

        pop     di                      ; base offset
        pop     cx                      ; logical width
        pop     bx                      ; logical height
        ; Compute bottom text line offset = base + bx * 160
        mov     ax,160
        mul     bx
        add     di,ax
        mov     bx,6                    ; 6 logical rows
        call    clear_rect_tandy2k

        pop     ds,bp,di,si,dx,cx,bx,ax
        ret

; description:
;       Convert 256 2-bank interleaved 8x16x4bpp TDY tiles (16 KiB in TILELOADSEG)
;       to 3 planar 16 KiB arrays in TILESEG (48 KiB total: Plane 0 at +0000h,
;       Plane 1 at +4000h, Plane 2 at +8000h; 64 bytes/tile/plane, linear rows).
convert_tiles_tandy2k:
        push    ds,es
        push    ax,bx,cx,dx,si,di,bp
        mov     ds,[cs:TILELOADSEG]
        mov     es,[cs:TILESEG]
        xor     si,si
        xor     di,di
        mov     bp,256                  ; 256 tiles
.tile_loop:
        push    si                      ; save start of even-row bank (32 bytes)
        add     si,32                   ; si = odd-row bank (32 bytes)
        mov     cx,8                    ; 8 pairs of (even row, odd row)
.pair_loop:
        push    cx
        ; Even row (4 bytes)
        pop     ax                      ; temporarily grab pair count
        pop     bx                      ; bx = even-row pointer
        push    ax                      ; put pair count back
        push    si                      ; save odd-row pointer
        mov     si,bx
        call    .convert_4bytes
        mov     bx,si                   ; advanced even-row pointer
        pop     si                      ; restore odd-row pointer
        pop     ax                      ; pair count
        push    bx                      ; save updated even-row pointer
        push    ax                      ; save pair count

        ; Odd row (4 bytes)
        call    .convert_4bytes

        pop     cx
        loop    .pair_loop

        pop     ax                      ; discard finished even-row pointer
        ; si now points to the start of the next 64-byte TDY tile
        dec     bp
        jnz     .tile_loop

        pop     bp,di,si,dx,cx,bx,ax
        pop     es,ds
        call    set_tandy2k_palette
        ret

; Helper: convert 4 TDY bytes at ds:si into 4 bytes in each of 3 planes at es:di (+0/+4000h/+8000h)
.convert_4bytes:
        mov     cx,4
        mov     bx,tandy2k_tdy_to_3bit
.byte_loop:
        lodsb                           ; al = P0:P1 (two 4-bit IRGB pixels)
        mov     ah,al
        shr     al,4                    ; al = P0 (0..15)
        cs xlatb                        ; al = 3-bit color c0 (0..7)
        xchg    al,ah
        and     al,0fh                  ; al = P1 (0..15)
        cs xlatb                        ; al = 3-bit color c1 (0..7)
        ; ah = c0 (bits 2:0), al = c1 (bits 2:0)
        xor     dx,dx                   ; dl = plane 0, dh = plane 1
        ; Plane 0 (bit 0)
        shr     ah,1
        jnc     .p0_lo
        or      dl,0f0h
.p0_lo:
        shr     al,1
        jnc     .p1_hi
        or      dl,0fh
.p1_hi:
        ; Plane 1 (bit 1)
        shr     ah,1
        jnc     .p1_lo
        or      dh,0f0h
.p1_lo:
        shr     al,1
        jnc     .p2_hi
        or      dh,0fh
.p2_hi:
        mov     [es:di],dl
        mov     [es:di+4000h],dh
        ; Plane 2 (bit 2)
        xor     dl,dl
        shr     ah,1
        jnc     .p2_lo
        or      dl,0f0h
.p2_lo:
        shr     al,1
        jnc     .p2_store
        or      dl,0fh
.p2_store:
        mov     [es:di+8000h],dl
        inc     di
        loop    .byte_loop
        ret

; description:
;       Plot a 16x16 logical (32x32 physical) tile on Tandy 2000 640x400x8.
;       Switches planes only 3 times per tile for high throughput on the 80186.
; parameters:
;       ds:si: tile plane 0 data in TILESEG (plane 1 at +4000h, plane 2 at +8000h)
;       es:di: destination offset in video memory (es = 0E000h)
; returns:
;       di: next destination offset in video memory (di + 4)
i_plot_tile_tandy2k:
        push    ax,bx,cx,dx,si,di
        mov     bl,T2K_PLANE0
.plane_loop:
        mov     dx,T2K_PLANE_REG
        mov     al,bl
        out     dx,al
        push    di
        mov     cx,16
.row_loop:
        lodsw
        mov     [es:di],ax
        mov     [es:di+80],ax
        lodsw
        mov     [es:di+2],ax
        mov     [es:di+82],ax
        add     di,160
        loop    .row_loop
        pop     di
        add     si,4000h-64             ; advance si to next plane of the same tile

        mov     al,bl
        and     al,07h
        shl     al,1
        or      al,30h
        mov     bl,al
        test    bl,07h
        jnz     .plane_loop

        pop     di,si,dx,cx,bx,ax
        add     di,4
        ret

; description:
;       String plotting routine for Tandy 2000 640x400x8 (white on black).
; parameters:
;       si: string
;       di: screen pos (es = 0E000h)
;       cx: length
; returns:
;       si: end of string (the credits screen depends on it)
;       di: next screen pos
plot_string_tandy2k:
        push    word [cs:font_bg_color]
        mov     word [cs:font_bg_color],0
        call    plot_string_color_tandy2k
        pop     word [cs:font_bg_color]
        ret

; description:
;       String plotting routine for Tandy 2000 640x400x8 (white on colored background).
; parameters:
;       font_bg_color: 3-bit background color (0..7)
;       si: string
;       di: screen pos (es = 0E000h)
;       cx: length
; returns:
;       si: end of string
;       di: next screen pos
plot_string_color_tandy2k:
        push    ax,bx,cx,dx,bp
        mov     bp,[cs:font_bg_color]
.char_loop:
        lodsb                           ; load ASCII character
        sub     al,32                   ; relative to space
        mov     ah,0
        push    si
        push    cx

        ; Compute FONT + char * 5
        mov     si,ax
        shl     ax,2
        add     si,ax
        add     si,FONT

        ; Expand 5 8-bit glyph rows into 5 doubled 16-bit words in tandy2k_glyph_buf
        mov     bx,tandy2k_glyph_buf
        mov     ch,5
.exp_row:
        lodsb                           ; al = 8-bit glyph row
        mov     cl,8
        xor     dx,dx
.exp_bit:
        shr     al,1
        rcr     dx,1
        sar     dx,1
        dec     cl
        jnz     .exp_bit
        xchg    dl,dh                   ; big-endian pixel order in little-endian word
        mov     [cs:bx],dx
        add     bx,2
        dec     ch
        jnz     .exp_row

        ; Write expanded character across all 3 planes
        mov     bh,T2K_PLANE0
        mov     bl,1                    ; plane bit mask (1, 2, 4)
.plane_loop:
        mov     dx,T2K_PLANE_REG
        mov     al,bh
        out     dx,al
        push    di
        test    bp,bx                   ; is background bit set for this plane?
        jnz     .solid_plane
        mov     si,tandy2k_glyph_buf
        mov     cx,5
.row_glyph:
        mov     ax,[cs:si]
        add     si,2
        mov     [es:di],ax
        mov     [es:di+80],ax
        add     di,160
        loop    .row_glyph
        jmp     .next_plane
.solid_plane:
        mov     ax,0ffffh
        mov     cx,5
.row_solid:
        mov     [es:di],ax
        mov     [es:di+80],ax
        add     di,160
        loop    .row_solid
.next_plane:
        pop     di
        shl     bl,1
        mov     al,bl
        or      al,30h
        mov     bh,al
        test    bl,07h
        jnz     .plane_loop

        add     di,2                    ; advance 16 physical pixels (2 bytes)
        pop     cx
        pop     si
        dec     cx
        jz      .done
        jmp     .char_loop
.done:
        pop     bp,dx,cx,bx,ax
        ret

; description:
;       Plot a horizontally aligned group of 8 logical pixels (16 physical pixels = 2 bytes,
;       2 scanlines tall) in 3-bit color bp on black background.
; parameters:
;       ch: 8-bit bitmask
;       di: destination offset in video memory (es = 0E000h)
;       bp: 3-bit color (0..7)
; returns:
;       di: next destination offset in video memory (di + 2)
plot8pix_tandy2k:
        push    bx
        ; Double 8 bits in ch -> 16-bit pixel mask in bx
        mov     cl,8
        xor     bx,bx
.exp:
        shr     ch,1
        rcr     bx,1
        sar     bx,1
        dec     cl
        jnz     .exp
        xchg    bl,bh                   ; byte order for screen word write

        mov     dx,T2K_PLANE_REG
        ; Plane 0
        mov     al,T2K_PLANE0
        out     dx,al
        xor     ax,ax
        test    bp,1
        jz      .p0_w
        mov     ax,bx
.p0_w:
        mov     [es:di],ax
        mov     [es:di+80],ax

        ; Plane 1
        mov     al,T2K_PLANE1
        out     dx,al
        xor     ax,ax
        test    bp,2
        jz      .p1_w
        mov     ax,bx
.p1_w:
        mov     [es:di],ax
        mov     [es:di+80],ax

        ; Plane 2
        mov     al,T2K_PLANE2
        out     dx,al
        xor     ax,ax
        test    bp,4
        jz      .p2_w
        mov     ax,bx
.p2_w:
        mov     [es:di],ax
        mov     [es:di+80],ax

        add     di,2
        pop     bx
        ret

; description:
;       Plot a 16x16 logical (32x32 physical) unit selection cursor on Tandy 2000.
; parameters:
;       di: destination offset in video memory (es = 0E000h)
plot_cursor_tandy2k:
        push    ax,bx,cx,dx,di
        mov     bl,T2K_PLANE0
.plane_loop:
        mov     dx,T2K_PLANE_REG
        mov     al,bl
        out     dx,al
        push    di

        ; Top edge (2 physical scanlines, 4 bytes wide)
        mov     ax,0f0f0h
        mov     [es:di],ax
        mov     [es:di+2],ax
        mov     [es:di+80],ax
        mov     [es:di+82],ax
        add     di,160

        ; 14 interior logical rows (7 alternating pairs of 2 scanlines each)
        mov     cx,7
.L1:
        and     byte [es:di],0fh
        or      byte [es:di+3],0fh
        and     byte [es:di+80],0fh
        or      byte [es:di+83],0fh
        add     di,160
        or      byte [es:di],0f0h
        and     byte [es:di+3],0f0h
        or      byte [es:di+80],0f0h
        and     byte [es:di+83],0f0h
        add     di,160
        loop    .L1

        ; Bottom edge (2 physical scanlines, 4 bytes wide)
        mov     ax,0f0fh
        mov     [es:di],ax
        mov     [es:di+2],ax
        mov     [es:di+80],ax
        mov     [es:di+82],ax

        pop     di
        mov     al,bl
        and     al,07h
        shl     al,1
        or      al,30h
        mov     bl,al
        test    bl,07h
        jnz     .plane_loop

        pop     di,dx,cx,bx,ax
        ret

; description:
;       Plot a 32x32 logical (64x64 physical) building selection cursor on Tandy 2000.
; parameters:
;       di: destination offset in video memory (es = 0E000h)
plot_cursor_big_tandy2k:
        push    ax,bx,cx,dx,di
        mov     bl,T2K_PLANE0
.plane_loop:
        mov     dx,T2K_PLANE_REG
        mov     al,bl
        out     dx,al
        push    di

        ; Top edge (2 physical scanlines, 8 bytes wide)
        mov     ax,0f0f0h
        mov     [es:di],ax
        mov     [es:di+2],ax
        mov     [es:di+4],ax
        mov     [es:di+6],ax
        mov     [es:di+80],ax
        mov     [es:di+82],ax
        mov     [es:di+84],ax
        mov     [es:di+86],ax
        add     di,160

        ; 30 interior logical rows (15 alternating pairs of 2 scanlines each)
        mov     cx,15
.L1:
        and     byte [es:di],0fh
        or      byte [es:di+7],0fh
        and     byte [es:di+80],0fh
        or      byte [es:di+87],0fh
        add     di,160
        or      byte [es:di],0f0h
        and     byte [es:di+7],0f0h
        or      byte [es:di+80],0f0h
        and     byte [es:di+87],0f0h
        add     di,160
        loop    .L1

        ; Bottom edge (2 physical scanlines, 8 bytes wide)
        mov     ax,0f0fh
        mov     [es:di],ax
        mov     [es:di+2],ax
        mov     [es:di+4],ax
        mov     [es:di+6],ax
        mov     [es:di+80],ax
        mov     [es:di+82],ax
        mov     [es:di+84],ax
        mov     [es:di+86],ax

        pop     di
        mov     al,bl
        and     al,07h
        shl     al,1
        or      al,30h
        mov     bl,al
        test    bl,07h
        jz      .done
        jmp     .plane_loop
.done:
        pop     di,dx,cx,bx,ax
        ret

; description:
;       Fade-in pixel transfer from 160x200x4bpp 2-bank TDY buffer (ds:si) to
;       Tandy 2000 640x400x8 planar VRAM (es = 0E000h).
;       Ignores unused bank padding bytes (8000..8191).
; parameters:
;       ds:si: source byte in 16 KiB 2-bank TDY buffer
;       di: offset in 16 KiB 2-bank TDY buffer
;       es: 0E000h
emulate_movsb_to_tdy_on_tandy2k:
        push    ax,bx,cx,dx,di
        mov     ax,di
        and     ax,1fffh                ; offset within 8 KiB bank
        cmp     ax,8000
        jae     .skip                   ; ignore bank padding

        mov     bl,80
        div     bl                      ; al = y/2 (0..99), ah = x_byte (0..79)
        mov     cl,ah
        mov     ch,0                    ; cx = x_byte (0..79)
        shl     al,1                    ; al = (y/2) * 2
        test    di,2000h                ; odd scanline bank?
        jz      .even_line
        inc     al
.even_line:
        mov     bl,160                  ; 2 physical scanlines * 80 bytes
        mul     bl                      ; ax = y * 160 (0..31840)
        add     ax,cx                   ; ax = linear offset (0..31919)
        mov     di,ax

        ; Map TDY byte (P0:P1) -> 3-bit colors ah=c0, al=c1
        lodsb
        mov     bx,tandy2k_tdy_to_3bit
        mov     ah,al
        shr     al,4
        cs xlatb
        xchg    al,ah
        and     al,0fh
        cs xlatb

        ; Compute Plane 0 (cl), Plane 1 (ch), Plane 2 (bl)
        xor     cx,cx
        shr     ah,1
        jnc     .p0_lo
        or      cl,0f0h
.p0_lo:
        shr     al,1
        jnc     .p1_hi
        or      cl,0fh
.p1_hi:
        shr     ah,1
        jnc     .p1_lo
        or      ch,0f0h
.p1_lo:
        shr     al,1
        jnc     .p2_hi
        or      ch,0fh
.p2_hi:
        xor     bl,bl
        shr     ah,1
        jnc     .p2_lo
        or      bl,0f0h
.p2_lo:
        shr     al,1
        jnc     .write_planes
        or      bl,0fh
.write_planes:
        mov     dx,T2K_PLANE_REG
        mov     al,T2K_PLANE0
        out     dx,al
        mov     [es:di],cl
        mov     [es:di+80],cl

        mov     al,T2K_PLANE1
        out     dx,al
        mov     [es:di],ch
        mov     [es:di+80],ch

        mov     al,T2K_PLANE2
        out     dx,al
        mov     [es:di],bl
        mov     [es:di+80],bl
.skip:
        pop     di,dx,cx,bx,ax
        ret
