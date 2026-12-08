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
; 1984 Mindset Personal Computer (Intel 80186 + Custom VLSI Display/GCP)
; native graphics and hardware detection routines.
;
; Native Mode 2 (INT EFh, AH=00h, AL=02h):
;   - 320x200, 16 colors from 512-color TV/analog palette (+ RGBI monitor bits)
;   - Linear 4bpp packed framebuffer at B800:0000 (160 bytes/scanline, 32,000 bytes)
;   - High nibble = left pixel, low nibble = right pixel
;   - IMPORTANT: B800:7D00..7FFF (BFD00h..BFFFFh) is reserved for Mindset GCP!

; Standard 16-color IBM/Tandy IRGB palette encoded for Mindset SET PALETTE:
;   Bits 15..12 = Monitor RGBI (I R G B)
;   Bit  9      = Genlock key (0)
;   Bits 8..6   = TV/Analog Blue  (0..7)
;   Bits 5..3   = TV/Analog Green (0..7)
;   Bits 2..0   = TV/Analog Red   (0..7)
mindset_palette_color:
        dw      0000h   ; 0  Black         (0,0,0)
        dw      1140h   ; 1  Dark Blue     (0,0,5)
        dw      2028h   ; 2  Dark Green    (0,5,0)
        dw      3168h   ; 3  Dark Cyan     (0,5,5)
        dw      4005h   ; 4  Dark Red      (5,0,0)
        dw      5145h   ; 5  Dark Magenta  (5,0,5)
        dw      6015h   ; 6  Brown         (5,2,0)
        dw      716dh   ; 7  Light Gray    (5,5,5)
        dw      8092h   ; 8  Dark Gray     (2,2,2)
        dw      91d2h   ; 9  Light Blue    (2,2,7)
        dw      0a0bah  ; 10 Light Green   (2,7,2)
        dw      0b1fah  ; 11 Light Cyan    (2,7,7)
        dw      0c097h  ; 12 Light Red     (7,2,2)
        dw      0d1d7h  ; 13 Light Magenta (7,2,7)
        dw      0e0bfh  ; 14 Yellow        (7,7,2)
        dw      0f1ffh  ; 15 White         (7,7,7)

mindset_palette_work:
        times 16 dw 0

; description:
;       Safely detect whether we are running on a 1984 Mindset Personal Computer
;       and whether the optional Stereo Sound Module is installed.
;       Must be called before setup_new_interrupt so timer/sound/RNG routines
;       use Mindset BIOS services instead of IBM PC 8253/8259/PPI I/O ports.
; variables:
;       is_mindset [out]
;       mindset_has_stereo [out]
detect_mindset:
        push    ax,bx,cx,dx,si,di,es
        mov     byte [is_mindset],0
        mov     byte [mindset_has_stereo],0

        ; Check IVT entries for INT EEh (Mindset general BIOS) and INT EFh (Mindset graphics)
        xor     ax,ax
        mov     es,ax
        mov     ax,[es:0eeh*4]          ; INT EEh offset
        mov     bx,[es:0eeh*4+2]        ; INT EEh segment
        mov     cx,[es:0efh*4]          ; INT EFh offset
        mov     dx,[es:0efh*4+2]        ; INT EFh segment

        ; Both vectors must reside in ROM BIOS (>= F000h)
        cmp     bx,0f000h
        jb      .done
        cmp     dx,0f000h
        jb      .done

        ; INT EEh and INT EFh must be distinct entry points (not a shared dummy IRET)
        cmp     bx,dx
        jne     .distinct
        cmp     ax,cx
        je      .done
.distinct:
        ; First opcode at INT EEh must not be IRET (CFh) or emulator callback (FEh)
        mov     es,bx
        mov     si,ax
        mov     al,[es:si]
        cmp     al,0cfh
        je      .done
        cmp     al,0feh
        je      .done

        ; First opcode at INT EFh must not be IRET (CFh) or emulator callback (FEh)
        mov     es,dx
        mov     si,cx
        mov     al,[es:si]
        cmp     al,0cfh
        je      .done
        cmp     al,0feh
        je      .done

        ; Invoke Mindset GET BUFFER INFO (INT EFh, AH=0Eh)
        mov     ah,0eh
        xor     bx,bx
        xor     cx,cx
        xor     dx,dx
        int     0efh
        cmp     bx,0b800h               ; Frame buffer 1 starts at B800h
        jne     .done
        test    cx,cx                   ; Buffer size must be non-zero
        jz      .done

        ; Genuine Mindset detected
        mov     byte [is_mindset],1

        ; Probe optional Stereo Sound Module (INT EEh, AH=27h -> AL=2 if present)
        mov     ah,27h
        xor     al,al
        int     0eeh
        cmp     al,2
        jne     .done
        mov     byte [mindset_has_stereo],1

.done:
        pop     es,di,si,dx,cx,bx,ax
        ret

; description:
;       Load the 16-color Mindset palette via INT EFh, AH=0Ah.
;       Respects /g (grayscale mode) using gray_ramp.
set_mindset_palette:
        push    ax,bx,cx,dx,si,di,es
        push    ds
        pop     es

        cmp     byte [cmd_arg_g],1
        je      .build_gray_palette

        mov     bx,mindset_palette_color
        jmp     .apply_palette

.build_gray_palette:
        ; Build a 16-entry palette where gray_ramp[i] gets monitor RGBI = gray_ramp[i]
        ; and TV/analog grayscale level (i >> 1) in 0..7 (multiplied by 049h -> R=G=B).
        xor     cx,cx
        mov     si,gray_ramp
.gray_loop:
        lodsb                           ; al = target palette index (0..15)
        mov     bl,al
        mov     bh,0
        shl     bx,1                    ; word offset in mindset_palette_work
        mov     ah,al
        shl     ah,4                    ; Monitor RGBI bits in 15..12
        mov     al,0
        mov     dx,cx
        shr     dx,1                    ; 0..7 gray level
        mov     di,dx
        shl     dx,3
        or      dx,di                   ; (g << 3) | g
        shl     dx,3
        or      dx,di                   ; (g << 6) | (g << 3) | g
        or      ax,dx
        mov     [mindset_palette_work+bx],ax
        inc     cx
        cmp     cx,16
        jne     .gray_loop
        mov     bx,mindset_palette_work

.apply_palette:
        mov     ax,0a00h                ; AH=0Ah (SET PALETTE), AL=0 (black border)
        mov     cx,16                   ; 16 entries
        xor     dx,dx                   ; start at palette index 0
        int     0efh

        pop     es,di,si,dx,cx,bx,ax
        ret

; description:
;       Initialize Mindset native 320x200x16 mode (mode 2) for TDY doubled-pixel artwork.
;       Uses only 16 KiB scratch + 32 KiB tileset for comfortable fit in 256 KiB RAM.
set_video_mode_mindset_tdy:
        mov     ax,0002h                ; INT EFh, AH=00h, AL=02h: 320x200 16-color linear
        int     0efh
        call    gen_gray_luts_if_needed
        call    set_mindset_palette
        call    prepare_color_vars_tdy
        ; Load compressed TDY tiles into SCRATCHSEG, then expand into TILESEG
        mov     ax,[SCRATCHSEG]
        mov     [TILELOADSEG],ax
        tcall   convert_vga_font_for_mtdy_and_atigs

; description:
;       Initialize Mindset native 320x200x16 mode (mode 2) for full-res VGA artwork.
set_video_mode_mindset:
        mov     ax,0002h                ; INT EFh, AH=00h, AL=02h: 320x200 16-color linear
        int     0efh
        call    gen_gray_luts_if_needed
        call    set_mindset_palette
        call    prepare_color_vars_tdy
        ; Load 64 KiB VGA tiles into SCRATCHSEG, then pack to 32 KiB 4bpp in TILESEG
        mov     ax,[SCRATCHSEG]
        mov     [TILELOADSEG],ax
        tcall   convert_vga_font_for_mtdy_and_atigs

; description:
;       Calculate offset in Mindset 320x200x4bpp linear VRAM from logical 160x200 coordinates.
; parameters:
;       di: logical coordinates (Y in upper byte, X/2 in lower byte)
; returns:
;       di: offset in video memory (es = 0B800h)
calc_screen_offset_mindset:
        mov     cx,di
        mov     bl,ch
        mov     al,160
        mov     ch,0
        mul     bl
        add     ax,cx
        mov     di,ax
        ret

; description:
;       Clears a rectangle on screen (nominally white) on Mindset 320x200x16.
; parameters:
;       di: destination offset in video memory (es)
;       cx: width on a logical 160x200 screen (= width in bytes)
;       bx: height on a logical 160x200 screen
clear_rect_white_mindset:
        mov     ax,0ffffh
        tcall   clear_rect_mindset.L1

; description:
;       Clears a rectangle on screen (nominally black) on Mindset 320x200x16.
; parameters:
;       di: destination offset in video memory (es)
;       cx: width on a logical 160x200 screen (= width in bytes)
;       bx: height on a logical 160x200 screen
clear_rect_mindset:
        xor     ax,ax
.L1:
        mov     dx,160
        sub     dx,cx
.yloop:
        push    cx
        shr     cx,1
        jnc     .even_w
        stosb
.even_w:
        rep     stosw
        pop     cx
        add     di,dx
        dec     bx
        jnz     .yloop
        ret

; description:
;       Scrolls a rectangle up by one text line (6 scanlines) on Mindset 320x200x16.
; parameters:
;       di: destination offset in video memory (es)
;       cx: width on a logical 160x200 screen (= width in bytes)
;       bx: height excluding the last text line
scroll_up_mindset:
        push    cx
        push    si
        mov     dx,160
        sub     dx,cx
        push    ds
        push    es
        pop     ds
        mov     si,di
        add     si,160*6
.L1:
        push    cx
        shr     cx,1
        jnc     .even_w
        movsb
.even_w:
        rep     movsw
        pop     cx
        add     si,dx
        add     di,dx
        dec     bx
        jnz     .L1
        pop     ds
        pop     si
        pop     cx
        mov     bx,6
        tcall   clear_rect_mindset

; description:
;       Internal 16x16 linear 4bpp tile plotting routine for Mindset 320x200x16.
; parameters:
;       ds:si: 128-byte linear tile bitmap (16 rows x 8 bytes)
;       es:di: destination offset in video memory
; returns:
;       di: next destination offset in video memory (di + 8)
i_plot_tile_mindset:
        mov     ax,152
%rep 15
        movsw
        movsw
        movsw
        movsw
        add     di,ax
%endrep
        movsw
        movsw
        movsw
        movsw
        sub     di,2400
        ret

; description:
;       String plotting routine for Mindset 320x200x16 (black background).
; parameters:
;       si: string
;       di: screen pos
;       cx: length
plot_string_mindset:
.L1:
        lodsb                   ; load character
        sub     al,32           ; make relative to whitespace
        mov     ah,0
        push    si
        mov     si,ax           ; multiply with 20
        shl     ax,2
        add     si,ax
        shl     si,2
        add     si,FONT         ; index into expanded 4bpp font data

        movsw
        movsw
        add     di,156
        movsw
        movsw
        add     di,156
        movsw
        movsw
        add     di,156
        movsw
        movsw
        add     di,156
        movsw
        movsw
        sub     di,640

        pop     si
        loop    .L1
        ret

; description:
;       String plotting routine for Mindset 320x200x16 (colored background).
; parameters:
;       font_bg_color: background color repeated across all 4 nibbles
;       si: string
;       di: screen pos
;       cx: length
plot_string_color_mindset:
        mov     dx,[font_bg_color]
.L1:
        lodsb                   ; load character
        sub     al,32           ; make relative to whitespace
        mov     ah,0
        push    si
        mov     si,ax           ; multiply with 20
        shl     ax,2
        add     si,ax
        shl     si,2
        add     si,FONT         ; index into expanded 4bpp font data

%rep 4
        lodsw
        or      ax,dx
        stosw
        lodsw
        or      ax,dx
        stosw
        add     di,156
%endrep
        lodsw
        or      ax,dx
        stosw
        lodsw
        or      ax,dx
        stosw
        sub     di,640

        pop     si
        loop    .L1
        ret

; description:
;       Plot a 16x16 graphical unit selection cursor on Mindset 320x200x16.
; parameters:
;       di: destination offset in video memory (es)
plot_cursor_mindset:
        push    di

        ; top edge (16 pixels = 8 bytes = 4 words)
        mov     ax,0f0f0h
        stosw
        stosw
        stosw
        stosw
        add     di,152

        ; 14 interior rows (7 alternating pairs)
        mov     cx,7
.L1:
        and     byte [es:di],0fh
        or      byte [es:di+7],0fh
        add     di,160
        or      byte [es:di],0f0h
        and     byte [es:di+7],0f0h
        add     di,160
        loop    .L1

        ; bottom edge
        mov     ax,0f0fh
        stosw
        stosw
        stosw
        stosw

        pop     di
        ret

; description:
;       Plot a 32x32 graphical building selection cursor on Mindset 320x200x16.
; parameters:
;       di: destination offset in video memory (es)
plot_cursor_big_mindset:
        push    di

        ; top edge (32 pixels = 16 bytes = 8 words)
        mov     ax,0f0f0h
        mov     cx,8
        rep     stosw
        add     di,144

        ; 30 interior rows (15 alternating pairs)
        mov     cx,15
.L1:
        and     byte [es:di],0fh
        or      byte [es:di+15],0fh
        add     di,160
        or      byte [es:di],0f0h
        and     byte [es:di+15],0f0h
        add     di,160
        loop    .L1

        ; bottom edge
        mov     ax,0f0fh
        mov     cx,8
        rep     stosw

        pop     di
        ret

; description:
;       Fade-in pixel transfer from 320x200x8bpp VGA buffer (ds:si) to
;       320x200x4bpp linear Mindset VRAM (es = 0B800h).
;       Strictly skips offsets >= 64000 to protect Mindset GCP memory at BFD00h.
emulate_movsb_to_vga_on_mindset:
        cmp     di,64000
        jae     .skip
        push    ax,bx,di
        lodsb                           ; al = 8-bit VGA pixel
        mov     bx,VGA_TO_IRGB_LUT
        cs      xlatb                   ; al = IRGB << 4 (low nibble is 0)
        shr     di,1                    ; di = linear byte offset (0..31999), CF = odd x
        jc      .odd_pixel
        and     byte [es:di],0fh
        or      byte [es:di],al
        pop     di,bx,ax
        ret
.odd_pixel:
        shr     al,4
        and     byte [es:di],0f0h
        or      byte [es:di],al
        pop     di,bx,ax
.skip:
        ret

; description:
;       Fade-in pixel transfer from 160x200x4bpp 2-bank TDY buffer (ds:si) to
;       320x200x4bpp linear Mindset VRAM (es = 0B800h), doubling pixels horizontally.
;       Strictly skips bank padding bytes 8000..8191 to protect BFD00h GCP memory.
emulate_movsb_to_tdy_on_mindset:
        push    ax,bx,dx,di
        mov     ax,di
        and     ax,1fffh                ; offset within 8 KiB bank
        cmp     ax,8000
        jae     .skip                   ; ignore unused bank padding
        mov     bl,80
        div     bl                      ; al = y/2 (0..99), ah = x_byte (0..79)
        mov     dl,ah
        mov     dh,0
        shl     al,1                    ; al = (y/2) * 2
        test    di,2000h                ; odd scanline bank?
        jz      .even_line
        inc     al
.even_line:
        mov     bl,160
        mul     bl                      ; ax = y * 160 (0..31840)
        shl     dx,1                    ; dx = x_byte * 2 (0..158)
        add     ax,dx                   ; ax = linear offset (0..31998)
        mov     di,ax

        lodsb                           ; al = P0:P1 (two 4-bit pixels)
        mov     ah,al
        and     al,0f0h
        mov     dl,al
        shr     dl,4
        or      al,dl                   ; al = P0:P0
        and     ah,0fh
        mov     dl,ah
        shl     dl,4
        or      ah,dl                   ; ah = P1:P1
        stosw                           ; store 4 pixels (2 bytes)
.skip:
        pop     di,dx,bx,ax
        ret

; description:
;       Convert 256 linear 16x16x8bpp VGA tiles (64 KiB in TILELOADSEG) to
;       256 linear 16x16x4bpp IRGB tiles (32 KiB in TILESEG) for Mindset mode 2.
convert_tiles_mindset_vga:
        call    fill_transparent_pixels
        push    ds,es,si,di,bx,cx,dx
        mov     ds,[cs:TILELOADSEG]
        mov     es,[cs:TILESEG]
        xor     si,si
        xor     di,di
        mov     bx,VGA_TO_IRGB_LUT
        mov     cx,32768
.loop:
        lodsw                           ; al = left pixel, ah = right pixel
        cs      xlatb                   ; al = left IRGB << 4
        mov     dl,al
        mov     al,ah
        cs      xlatb                   ; al = right IRGB << 4
        shr     al,4                    ; al = right IRGB
        or      al,dl                   ; pack two 4bpp pixels into one byte
        stosb
        loop    .loop
        pop     dx,cx,bx,di,si,es,ds
        ret

; description:
;       Convert 256 2-bank interleaved 8x16x4bpp TDY tiles (16 KiB in TILELOADSEG)
;       to 256 linear 16x16x4bpp doubled-pixel tiles (32 KiB in TILESEG).
convert_tiles_mindset_tdy:
        push    ds,es,si,di,bx,cx,dx,bp
        mov     ds,[cs:TILELOADSEG]
        mov     es,[cs:TILESEG]
        xor     si,si
        xor     di,di
        mov     bp,256                  ; 256 tiles
.tile_loop:
        mov     bx,si                   ; bx = even-rows pointer (32 bytes)
        add     si,32                   ; si = odd-rows pointer (32 bytes)
        mov     cx,8                    ; 8 pairs of (even row, odd row)
.pair_loop:
        ; Even row: 4 bytes -> 8 bytes doubled
        push    cx
        mov     cx,4
.even_row:
        mov     al,[bx]
        inc     bx
        mov     ah,al
        and     al,0f0h
        mov     dl,al
        shr     dl,4
        or      al,dl
        and     ah,0fh
        mov     dl,ah
        shl     dl,4
        or      ah,dl
        stosw
        loop    .even_row

        ; Odd row: 4 bytes -> 8 bytes doubled
        mov     cx,4
.odd_row:
        lodsb
        mov     ah,al
        and     al,0f0h
        mov     dl,al
        shr     dl,4
        or      al,dl
        and     ah,0fh
        mov     dl,ah
        shl     dl,4
        or      ah,dl
        stosw
        loop    .odd_row

        pop     cx
        loop    .pair_loop

        ; si is now at the start of the next 64-byte TDY tile
        dec     bp
        jnz     .tile_loop

        pop     bp,dx,cx,bx,di,si,es,ds
        ret
