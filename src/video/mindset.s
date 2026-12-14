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
;       Initialize Mindset native 320x200x16 mode (mode 2) for 32 KiB 4bpp *.MND artwork.
;       Tiles decompress directly into TILESEG (TILELOADSEG = TILESEG) and screens use
;       only 32 KiB in SCRATCHSEG, fitting comfortably in a stock 256 KiB Mindset.
set_video_mode_mindset:
        mov     ax,0002h                ; INT EFh, AH=00h, AL=02h: 320x200 16-color linear
        int     0efh
        call    gen_gray_luts_if_needed
        call    set_mindset_palette
        call    prepare_color_vars_tdy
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

; Mindset Graphics Coprocessor (GCP) hardware mailbox in VRAM (es = 0B800h):
;   B800:7D74 (0BFD74h): status word (raw LE; GCP ORs 0300h on done, BIOS polls 0200h)
;   B800:7D76 (0BFD76h): global_mode (big-endian; 0005h = polled BLT, no IRQ)
;   B800:7D78 (0BFD78h): 14-word descriptor packet offset (big-endian)
;   B800:7D7A (0BFD7Ah): 14-word descriptor packet segment (big-endian)
; Triggered by writing to I/O port 8300h; GCP BUSY pin drives the 80186 TEST pin (WAIT).
MND_GCP_STATUS  equ     7d74h
MND_GCP_GMODE   equ     7d76h
MND_GCP_PKT_OFF equ     7d78h
MND_GCP_PKT_SEG equ     7d7ah
MND_GCP_TRIGGER equ     8300h

; 1-word solid fill source for GCP rectangle fills (0000h black / FFFFh white)
mindset_gcp_fill_word:
        dw      0

; Pre-initialized 14-word big-endian GCP descriptor for 16x16x4bpp tile blits
; (Fast Word Copy mode = 4000h, width = 64 bits = 4 words, height = 16, sy = 8, dy = 160)
mindset_gcp_tile_pkt:
        dw      0040h                   ; +0  mode    = 4000h (Fast Word Copy)
        dw      0000h                   ; +2  src_adr (filled at runtime)
        dw      0000h                   ; +4  src_sft = 0
        dw      0000h                   ; +6  dst_adr (filled at runtime)
        dw      0000h                   ; +8  dst_sft = 0
        dw      4000h                   ; +10 width   = 64 bits (8 bytes = 4 words)
        dw      1000h                   ; +12 height  = 16 rows
        dw      0800h                   ; +14 sy      = 8 bytes/row
        dw      0a000h                  ; +16 dy      = 160 bytes/row
        dw      0ffffh                  ; +18 rmask   = FFFFh
        dw      0000h                   ; +20 src_seg (filled at runtime)
        dw      00b8h                   ; +22 dst_seg = B800h
        dw      0ffffh                  ; +24 wmask   = FFFFh
        dw      0000h                   ; +26 kmask   = 0

; Shared 14-word big-endian GCP descriptor for 2D rectangle fills and VRAM scrolling
mindset_gcp_rect_pkt:
        dw      0000h                   ; +0  mode    (0000h fill / 4000h or 0100h scroll)
        dw      0000h                   ; +2  src_adr
        dw      0f00h                   ; +4  src_sft (15 even / 7 odd)
        dw      0000h                   ; +6  dst_adr (word-aligned)
        dw      0f00h                   ; +8  dst_sft (15 even / 7 odd)
        dw      0000h                   ; +10 width   (bits)
        dw      0000h                   ; +12 height  (rows)
        dw      0000h                   ; +14 sy      (0 fill / 160 scroll)
        dw      0a000h                  ; +16 dy      = 160 bytes/row
        dw      0ffffh                  ; +18 rmask   = FFFFh
        dw      0000h                   ; +20 src_seg
        dw      00b8h                   ; +22 dst_seg = B800h
        dw      0ffffh                  ; +24 wmask   = FFFFh
        dw      0000h                   ; +26 kmask   = 0

; description:
;       Trigger Mindset GCP directly with 14-word big-endian packet at cs:ax (es = 0B800h)
;       and wait for completion. Clobbers ax, dx.
mindset_gcp_exec:
        xchg    al,ah
        wait                            ; ensure any prior GCP command finished
        mov     word [es:MND_GCP_GMODE],0500h   ; global_mode = 0005h (polled BLT, no IRQ)
        mov     word [es:MND_GCP_PKT_OFF],ax
        mov     ax,cs
        xchg    al,ah
        mov     word [es:MND_GCP_PKT_SEG],ax
        mov     word [es:MND_GCP_STATUS],0
        mov     dx,MND_GCP_TRIGGER
        out     dx,ax                   ; start GCP blit
        wait                            ; stall on hardware BUSY -> 80186 TEST pin
.poll:
        test    word [es:MND_GCP_STATUS],0200h
        jz      .poll
        ret

; description:
;       Clears a rectangle on screen (nominally white) on Mindset 320x200x16 via GCP.
; parameters:
;       di: destination offset in video memory (es = 0B800h)
;       cx: width on a logical 160x200 screen (= width in bytes)
;       bx: height on a logical 160x200 screen
clear_rect_white_mindset:
        mov     ax,0ffffh
        tcall   clear_rect_mindset.L1

; description:
;       Clears a rectangle on screen (nominally black) on Mindset 320x200x16 via GCP.
; parameters:
;       di: destination offset in video memory (es = 0B800h)
;       cx: width on a logical 160x200 screen (= width in bytes)
;       bx: height on a logical 160x200 screen
clear_rect_mindset:
        xor     ax,ax
.L1:
        test    cx,cx
        jz      .done
        test    bx,bx
        jz      .done
        mov     [cs:mindset_gcp_fill_word],ax

        ; General ROP blit (mode=0000h: src_inc=0, rop=COPY) fills any even/odd
        ; byte-aligned 2D rectangle in a single hardware GCP command.
        mov     word [cs:mindset_gcp_rect_pkt+0],0000h
        mov     ax,mindset_gcp_fill_word
        xchg    al,ah
        mov     [cs:mindset_gcp_rect_pkt+2],ax
        mov     ax,cs
        xchg    al,ah
        mov     [cs:mindset_gcp_rect_pkt+20],ax
        mov     word [cs:mindset_gcp_rect_pkt+14],0000h ; sy = 0

        mov     ax,di
        and     ax,0fffeh               ; word-aligned dst_adr
        xchg    al,ah
        mov     [cs:mindset_gcp_rect_pkt+6],ax
        mov     ax,0f00h                ; dst_sft = src_sft = 15 (even byte)
        test    di,1
        jz      .even_dst
        mov     ax,0700h                ; dst_sft = src_sft = 7 (odd byte)
.even_dst:
        mov     [cs:mindset_gcp_rect_pkt+4],ax
        mov     [cs:mindset_gcp_rect_pkt+8],ax

        mov     ax,cx
        shl     ax,3                    ; width in bits = cx * 8
        xchg    al,ah
        mov     [cs:mindset_gcp_rect_pkt+10],ax
        mov     ax,bx
        xchg    al,ah
        mov     [cs:mindset_gcp_rect_pkt+12],ax

        mov     ax,mindset_gcp_rect_pkt
        call    mindset_gcp_exec
.done:
        ret

; description:
;       Scrolls a rectangle up by one text line (6 scanlines) on Mindset 320x200x16 via GCP.
; parameters:
;       di: destination offset in video memory (es = 0B800h)
;       cx: width on a logical 160x200 screen (= width in bytes)
;       bx: height excluding the last text line
scroll_up_mindset:
        test    cx,cx
        jz      .clear_bottom
        test    bx,bx
        jz      .clear_bottom

        ; Use Fast Word Copy (4000h) when both di and cx are even; otherwise use
        ; General ROP Copy (0100h, src_inc=1) with matching src_sft/dst_sft (15 or 7).
        mov     ax,di
        or      ax,cx
        test    ax,1
        jnz     .odd_copy
        mov     word [cs:mindset_gcp_rect_pkt+0],0040h  ; 4000h Fast Word Copy
        mov     ax,0000h
        jmp     .set_sft
.odd_copy:
        mov     word [cs:mindset_gcp_rect_pkt+0],0001h  ; 0100h General ROP Copy (src_inc=1)
        mov     ax,0f00h
        test    di,1
        jz      .set_sft
        mov     ax,0700h
.set_sft:
        mov     [cs:mindset_gcp_rect_pkt+4],ax
        mov     [cs:mindset_gcp_rect_pkt+8],ax

        lea     ax,[di+160*6]
        and     ax,0fffeh
        xchg    al,ah
        mov     [cs:mindset_gcp_rect_pkt+2],ax          ; src_adr = (di + 960) & ~1
        mov     ax,di
        and     ax,0fffeh
        xchg    al,ah
        mov     [cs:mindset_gcp_rect_pkt+6],ax          ; dst_adr = di & ~1
        mov     word [cs:mindset_gcp_rect_pkt+14],0a000h ; sy = 160 bytes/row
        mov     word [cs:mindset_gcp_rect_pkt+20],00b8h  ; src_seg = B800h

        mov     ax,cx
        shl     ax,3                    ; width in bits = cx * 8
        xchg    al,ah
        mov     [cs:mindset_gcp_rect_pkt+10],ax
        mov     ax,bx
        xchg    al,ah
        mov     [cs:mindset_gcp_rect_pkt+12],ax

        mov     ax,mindset_gcp_rect_pkt
        call    mindset_gcp_exec

        ; Advance di to the bottom 6 scanlines and clear them via GCP
        mov     ax,160
        mul     bx
        add     di,ax
.clear_bottom:
        mov     bx,6
        tcall   clear_rect_mindset

; description:
;       Internal 16x16 linear 4bpp tile plotting routine for Mindset 320x200x16 via GCP.
; parameters:
;       ds:si: 128-byte linear tile bitmap (16 rows x 8 bytes) in TILESEG
;       es:di: destination offset in video memory (es = 0B800h)
; returns:
;       di: next destination offset in video memory (di + 8)
i_plot_tile_mindset:
        mov     ax,si
        xchg    al,ah
        mov     [cs:mindset_gcp_tile_pkt+2],ax
        mov     ax,di
        xchg    al,ah
        mov     [cs:mindset_gcp_tile_pkt+6],ax
        mov     ax,ds
        xchg    al,ah
        mov     [cs:mindset_gcp_tile_pkt+20],ax
        mov     ax,mindset_gcp_tile_pkt
        call    mindset_gcp_exec
        add     di,8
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
;       Fade-in byte transfer from 320x200x4bpp linear *.MND buffer (ds:si) to
;       320x200x4bpp linear Mindset VRAM (es = 0B800h).
;       Strictly skips offsets >= 32000 to protect Mindset GCP memory at BFD00h.
emulate_movsb_to_mnd_on_mindset:
        cmp     di,32000
        jae     .skip
        movsb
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
