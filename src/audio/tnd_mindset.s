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
; 1984 Mindset Personal Computer Custom Sound Processor (CSP) audio driver.
;
; Hardware (Intel i8042 @ 12.000 MHz + multiplying DAC + analog LPF):
;   On-board CSP (I/O 82A0h-82A3h) & optional Stereo Module (Slot 0 8080h-80BFh)
;   drive P1 (8-bit signed waveform, 80h center) * P2 (8-bit linear volume 0..FFh)
;   via ~9.6 kHz time-division multiplexing (TDM) followed by an analog low-pass
;   reconstruction filter. Because TDM averages voice time slices rather than
;   summing digitally, full-scale P2 = FFh per voice cannot clip.
;
; Uses Mindset ROM BIOS INT EEh sound commands:
;   AH=24h: SET SOUND MODE      (AL=1 on-board, 2 stereo, 3 both; BL=1/2/4/8)
;   AH=25h: SET SOUND REGISTERS (AL=1/2/3, BX=on-board mask, CX=stereo mask, ES:SI=table)
;
; Supports BOTH:
;   1. DEVICE_TANDY (header byte 2, T_*.BIN): SN76489 emulation via mindset_out_c0_emu
;   2. DEVICE_MINDSET_CSP (header byte 4): Native 6-voice CSP music with hardware
;      AM/FM/FM-ramp/Attack-Decay (on-board Mode 1) and Noise/Sine-Mask timbres
;      (stereo Mode 2), with automatic mono Voice 4 fallback when Stereo is absent.
;
; Voice allocation:
;   On-board CSP (Mode 1, 4 voices, count = Hz * 6.5536):
;     Voice 1..3: Tandy Tones 1..3  / Native CSP Streams 1..3
;     Voice 4:    Game SFX / PC Speaker emulation (plus mono Stream 4 / percussion fallback)
;   Optional Stereo Sound Module CSP (Mode 2, 3 voices + noise/wave masks, count = Hz * 8.0282):
;     Voice 1:    Tandy Noise (hardware noise/sine mask) / Native CSP Stream 4
;     Voice 2..3: Stereo Tones 2..3 fill / Native CSP Streams 5..6

; Full-scale SN76489 2 dB/step attenuation (0=loudest .. 15=silent) -> linear CSP volume (0..255).
; Native DEVICE_MINDSET_CSP indexes this table as [15 - vol] (vol 0=silent .. 15=loudest).
mindset_vol_lut:
        db      0ffh, 0cbh, 0a1h, 080h, 066h, 051h, 040h, 033h
        db      029h, 020h, 01ah, 014h, 010h, 00dh, 00ah, 000h

; Mindset Mode 2 noise frequencies for SN76489 shift rates 0, 1, 2 (within LPF passband)
mindset_noise_freq_lut:
        dw      11200   ; rate 0: high (~1395 Hz * 8.0282, clear through LPF)
        dw      5600    ; rate 1: mid  (~698 Hz  * 8.0282)
        dw      2800    ; rate 2: low  (~349 Hz  * 8.0282)

; Mindset Mode 2 white-noise masks for SN76489 shift rates 0..3. The Sound MCU ROM
; computes (rand & noise_mask) ^ freq_hi, so narrower masks for slower shift rates
; yield distinct hi-hat / snare / kick timbres instead of identical flat white noise.
mindset_noise_mask_lut:
        db      0ffh    ; rate 0: hi-hat (full-band noise)
        db      07fh    ; rate 1: snare
        db      01fh    ; rate 2: kick / low tom
        db      03fh    ; rate 3: tone3-coupled

; Mono Mode 1 percussion fallback frequencies for SN76489 shift rates 0, 1, 2, 3
mindset_mono_perc_lut:
        dw      6200    ; rate 0: hi-hat / crisp tick (~946 Hz)
        dw      3100    ; rate 1: snare mid (~473 Hz)
        dw      1350    ; rate 2: kick / low tom (~206 Hz)
        dw      2200    ; rate 3: tone3-coupled fallback (~336 Hz)

; Virtual register map for DEVICE_MINDSET_CSP (SSY_CH_REGS[0..21] = $D8..$ED):
; Each entry is 3 bytes: db csp_table_offset (0..25 on-board, 26..51 stereo), dw dirty_mask
MINDSET_NATIVE_VREGS    equ     22
mindset_vreg_map:
        ; On-board CSP Mode 1 registers ($D8..$E3)
        db      0
        dw      0001h   ; 0  ($D8): On-board Mod Ctrl 1 (Attack/Decay enables)
        db      1
        dw      0002h   ; 1  ($D9): On-board Mod Ctrl 2 (AM/FM/FM-Ramp enables)
        db      14
        dw      0400h   ; 2  ($DA): On-board V1 Attack / AM freq
        db      15
        dw      0400h   ; 3  ($DB): On-board V1 Decay
        db      16
        dw      0800h   ; 4  ($DC): On-board V2 Attack / AM freq
        db      17
        dw      0800h   ; 5  ($DD): On-board V2 Decay
        db      18
        dw      1000h   ; 6  ($DE): On-board V3 Attack / AM freq
        db      19
        dw      1000h   ; 7  ($DF): On-board V3 Decay
        db      22
        dw      4000h   ; 8  ($E0): On-board V1 FM freq / ramp lo
        db      23
        dw      4000h   ; 9  ($E1): On-board V1 FM ramp hi
        db      24
        dw      8000h   ; 10 ($E2): On-board V2 FM freq / ramp lo
        db      25
        dw      8000h   ; 11 ($E3): On-board V2 FM ramp hi
        ; Stereo Module CSP Mode 2 registers ($E4..$ED, offset +26)
        db      26+0
        dw      0001h   ; 12 ($E4): Stereo Mod Ctrl 1
        db      26+1
        dw      0002h   ; 13 ($E5): Stereo Mod Ctrl 2
        db      26+8
        dw      0020h   ; 14 ($E6): Stereo V1 Noise Mask
        db      26+9
        dw      0020h   ; 15 ($E7): Stereo V2 Noise Mask
        db      26+20
        dw      2000h   ; 16 ($E8): Stereo V1 Sine Address Mask (00h -> FFh pure sine)
        db      26+21
        dw      2000h   ; 17 ($E9): Stereo V2 Sine Address Mask (00h -> FFh pure sine)
        db      26+22
        dw      4000h   ; 18 ($EA): Stereo V1 FM freq / ramp lo
        db      26+23
        dw      4000h   ; 19 ($EB): Stereo V1 FM ramp hi
        db      26+24
        dw      8000h   ; 20 ($EC): Stereo V2 FM freq / ramp lo
        db      26+25
        dw      8000h   ; 21 ($ED): Stereo V2 FM ramp hi

; 52-byte shadow register table (26 bytes on-board CSP + 26 bytes stereo CSP)
mindset_csp_regs:
        times 26 db 0
mindset_csp_stereo_regs:
        times 26 db 0

mindset_csp_dirty_main   dw 0
mindset_csp_dirty_stereo dw 0
mindset_tnd_first_byte   db 0
mindset_t3_div           dw 0
mindset_noise_mode       db 0
mindset_noise_vol        db 0
mindset_mono_v4_freq     dw 0
mindset_mono_v4_vol      db 0
mindset_csp_mode_set     db 0   ; 1 once INT EEh AH=24h sound modes have been programmed
mindset_csp_lock         db 0   ; >0 while the main thread is talking to the i8042 via INT EEh

; Mindset ROM BIOS INT EEh starts with STI, and its i8042 transfer helper writes the
; register address (82A2h) and then the data byte (82A0h) with interrupts enabled.
; If the timer ISR flushed in between, it would overwrite the i8042 address latch (R0)
; and the main thread's data byte would land in the wrong CSP register. Main-thread
; CSP routines therefore hold mindset_csp_lock; the ISR flush (mindset_csp_flush_isr)
; defers while it is held, leaving dirty bits set for the next 13.7 ms tick.

; description:
;       Initialize Mindset Custom Sound Processor(s) and mute all voices.
;       Programs the CSP sound modes (INT EEh AH=24h) - call once at startup.
;       Safe no-op if not running on a Mindset computer.
mindset_csp_init:
        cmp     byte [cs:is_mindset],1
        jne     .ret_early
        push    ax,bx,cx,dx,si,di,es
        inc     byte [cs:mindset_csp_lock]

        ; Zero shadow register tables
        pushf
        cli
        push    cs
        pop     es
        mov     di,mindset_csp_regs
        xor     ax,ax
        mov     cx,26                   ; 52 bytes = 26 words
        rep     stosw

        mov     word [cs:mindset_t3_div],0
        mov     byte [cs:mindset_noise_mode],0
        mov     byte [cs:mindset_noise_vol],0
        mov     word [cs:mindset_mono_v4_freq],0
        mov     byte [cs:mindset_mono_v4_vol],0
        popf

        ; Set on-board CSP to Mode 1 (4 musical voices, independent linear volumes)
        mov     ax,2401h                ; AH=24h SET SOUND MODE, AL=1 on-board
        mov     bl,1                    ; BL=1 Mode 1 (Music)
        int     0eeh

        ; Push zeroed mod controls + volumes to on-board CSP
        or      word [cs:mindset_csp_dirty_main],03ffh

        cmp     byte [cs:mindset_has_stereo],1
        jne     .flush_init

        ; Set Stereo Sound Module CSP to Mode 2 (3 voices + noise & sine masks)
        mov     ax,2402h                ; AH=24h SET SOUND MODE, AL=2 stereo
        mov     bl,2                    ; BL=2 Mode 2 (Sound Effects/Music)
        int     0eeh

        ; Default sine address masks to pure sine (FFh) for stereo voices 1 & 2
        mov     word [cs:mindset_csp_stereo_regs+20],0ffffh
        or      word [cs:mindset_csp_dirty_stereo],23ffh

.flush_init:
        mov     byte [cs:mindset_csp_mode_set],1
        call    mindset_csp_flush
        dec     byte [cs:mindset_csp_lock]
        pop     es,di,si,dx,cx,bx,ax
.ret_early:
        ret

; description:
;       Per-song Mindset CSP reset (SSY_DEV_INIT for DEVICE_MINDSET_CSP / speaker songs).
;       Resets the music voices and modulation shadow registers WITHOUT re-sending
;       INT EEh AH=24h: the Sound MCU applies a Mode 2 (re-)entry asynchronously up to
;       ~3.2 ms later and resets its sine masks (RAM 41h/43h) to FFh, which would wipe a
;       native track's frame-0 custom sine masks. Voice 4 (game SFX) is left untouched.
ssy_mindset_csp_init:
        cmp     byte [cs:is_mindset],1
        je      .is_mnd
        ret
.is_mnd:
        cmp     byte [cs:mindset_csp_mode_set],1
        je      .mode_ready
        jmp     mindset_csp_init        ; modes not programmed yet -> full init
.mode_ready:
        push    ax,cx,di,es
        inc     byte [cs:mindset_csp_lock]

        pushf
        cli
        push    cs
        pop     es
        xor     ax,ax
        ; On-board: Mod Ctrl 1/2 + V1..V3 frequencies (bytes 0..7)
        mov     di,mindset_csp_regs
        mov     cx,4
        rep     stosw
        ; On-board: V1..V3 volumes (bytes 10..12), keep V4 freq (8..9) + V4 volume (13)
        mov     di,mindset_csp_regs+10
        stosb
        stosw
        ; On-board: attack/decay/AM/FM registers (bytes 14..25)
        mov     di,mindset_csp_regs+14
        mov     cx,6
        rep     stosw

        mov     word [cs:mindset_t3_div],ax
        mov     byte [cs:mindset_noise_mode],al
        mov     byte [cs:mindset_noise_vol],al
        mov     word [cs:mindset_mono_v4_freq],ax
        mov     byte [cs:mindset_mono_v4_vol],al
        ; Mod Ctrl 1/2, V1..V3 freq, V1..V3 volume (V4 freq 0020h / vol 0200h excluded)
        or      word [cs:mindset_csp_dirty_main],01dfh

        cmp     byte [cs:mindset_has_stereo],1
        jne     .flush_song
        mov     di,mindset_csp_stereo_regs
        mov     cx,13
        rep     stosw
        mov     word [cs:mindset_csp_stereo_regs+20],0ffffh     ; pure sine masks
        or      word [cs:mindset_csp_dirty_stereo],23ffh
.flush_song:
        popf

        call    mindset_csp_flush
        dec     byte [cs:mindset_csp_lock]
        pop     es,di,cx,ax
.ret_early:
        ret

; description:
;       Silence all music and SFX voices on Mindset CSP(s) and clear modulation regs.
mindset_csp_shut:
        cmp     byte [cs:is_mindset],1
        je      .is_mnd
        ret
.is_mnd:
        push    ax,bx,cx,si,es
        inc     byte [cs:mindset_csp_lock]

        mov     word [cs:mindset_csp_regs+0],0  ; clear Mod Ctrl 1 & 2
        mov     byte [cs:mindset_csp_regs+10],0
        mov     byte [cs:mindset_csp_regs+11],0
        mov     byte [cs:mindset_csp_regs+12],0
        mov     byte [cs:mindset_csp_regs+13],0
        mov     byte [cs:mindset_noise_vol],0
        mov     byte [cs:mindset_noise_mode],0
        mov     byte [cs:mindset_mono_v4_vol],0
        or      word [cs:mindset_csp_dirty_main],03c3h

        cmp     byte [cs:mindset_has_stereo],1
        jne     .do_flush
        mov     word [cs:mindset_csp_stereo_regs+0],0
        mov     byte [cs:mindset_csp_stereo_regs+10],0
        mov     byte [cs:mindset_csp_stereo_regs+11],0
        mov     byte [cs:mindset_csp_stereo_regs+12],0
        ; Reset V1/V2 noise masks (00h) and sine address masks (FFh = pure sine) so a
        ; following Tandy T_*.BIN track does not inherit a native track's noise/buzz timbre
        mov     word [cs:mindset_csp_stereo_regs+8],0
        mov     word [cs:mindset_csp_stereo_regs+20],0ffffh
        or      word [cs:mindset_csp_dirty_stereo],21e3h

.do_flush:
        call    mindset_csp_flush
        dec     byte [cs:mindset_csp_lock]
        pop     es,si,cx,bx,ax
.ret_early:
        ret

; description:
;       Silence only Voice 4 (SFX / PC Speaker voice) on Mindset on-board CSP.
mindset_csp_shut_sfx:
        cmp     byte [cs:is_mindset],1
        jne     .ret_early
        push    ax,bx,cx,si,es
        inc     byte [cs:mindset_csp_lock]
        mov     byte [cs:mindset_csp_regs+13],0
        or      word [cs:mindset_csp_dirty_main],0200h
        call    mindset_csp_flush
        dec     byte [cs:mindset_csp_lock]
        pop     es,si,cx,bx,ax
.ret_early:
        ret

; description:
;       Timer-ISR entry to mindset_csp_flush. Defers (keeps dirty bits set) while the
;       main thread holds mindset_csp_lock, so the i8042 address/data pair of the main
;       thread's INT EEh call can never be split by an ISR flush.
mindset_csp_flush_isr:
        cmp     byte [cs:mindset_csp_lock],0
        je      mindset_csp_flush
        ret

; description:
;       Flush any dirty shadow registers to Mindset CSP(s) via a single INT EEh AH=25h call.
;       Preserves all registers.
mindset_csp_flush:
        cmp     byte [cs:is_mindset],1
        jne     .done
        push    ax,bx,cx,si,es

        ; Fetch and clear the dirty masks atomically w.r.t. the timer ISR
        pushf
        cli
        mov     bx,[cs:mindset_csp_dirty_main]
        xor     cx,cx
        cmp     byte [cs:mindset_has_stereo],1
        jne     .no_stereo
        mov     cx,[cs:mindset_csp_dirty_stereo]
.no_stereo:
        mov     word [cs:mindset_csp_dirty_main],0
        mov     word [cs:mindset_csp_dirty_stereo],0
        popf

        mov     al,0
        test    bx,bx
        jz      .check_stereo
        or      al,1                    ; bit 0 = update on-board CSP
.check_stereo:
        test    cx,cx
        jz      .maybe_send
        or      al,2                    ; bit 1 = update stereo CSP
.maybe_send:
        test    al,al
        jz      .pop_done

        push    cs
        pop     es
        mov     si,mindset_csp_regs
        mov     ah,25h                  ; SET SOUND REGISTERS
        int     0eeh

.pop_done:
        pop     es,si,cx,bx,ax
.done:
        ret

; description:
;       Native DEVICE_MINDSET_CSP (header byte 4) tick update called from ssy_timer_isr.
;       Assumes DS = SSY_SEG. Updates shadow registers only; mindset_csp_sfx_update flushes.
;       Streams 1..3 -> On-board CSP Mode 1 Voices 1..3 (CH_PITCH_2 = direct Mode 1 count).
;       Streams 4..6 -> Stereo CSP Mode 2 Voices 1..3 (CH_PITCH_2 = direct Mode 2 count),
;                       with Stream 4 falling back to on-board Voice 4 on mono systems.
;       Virtual regs SSY_CH_REGS[0..21] ($D8..$ED) -> CSP modulation/envelope/noise/sine regs.
ssy_mindset_csp_update:
        cmp     byte [cs:is_mindset],1
        je      .is_mnd
        ret
.is_mnd:

        ; --- 1. On-board CSP Mode 1 Voices 1..3 (Streams 1..3) ---
        mov     di,SSY_CH_VARS+(1*CH_STRUCT_SIZE)
        mov     si,0                    ; voice index 0..2
        mov     cx,3
        mov     dx,0004h                ; freq dirty bit (0004h, 0008h, 0010h)
.ob_loop:
        mov     al,byte [di+CH_VOLUME]
        and     al,0fh
        mov     bl,15
        sub     bl,al
        mov     bh,0
        mov     al,[cs:mindset_vol_lut+bx]
        cmp     al,[cs:mindset_csp_regs+10+si]
        je      .ob_freq
        mov     [cs:mindset_csp_regs+10+si],al
        push    dx
        shl     dx,4                    ; vol dirty bit (0040h, 0080h, 0100h)
        or      word [cs:mindset_csp_dirty_main],dx
        pop     dx
.ob_freq:
        mov     ax,word [di+CH_PITCH_2]
        mov     bx,si
        shl     bx,1
        cmp     ax,[cs:mindset_csp_regs+2+bx]
        je      .ob_next
        mov     [cs:mindset_csp_regs+2+bx],ax
        or      word [cs:mindset_csp_dirty_main],dx
.ob_next:
        add     di,CH_STRUCT_SIZE
        inc     si
        shl     dx,1
        loop    .ob_loop

        ; --- 2. Stereo CSP Mode 2 Voices 1..3 (Streams 4..6) or Mono Stream 4 Fallback ---
        cmp     word [SSY_CHANNELS],5   ; at least 4 music streams (+1 SFX = 5)?
        jb      .clear_mono_v4

        cmp     byte [cs:mindset_has_stereo],1
        jne     .mono_stream4

        ; Stereo present: map Streams 4..6 (up to available SSY_CHANNELS-4)
        mov     cx,word [SSY_CHANNELS]
        sub     cx,4                    ; number of stereo music streams (1..3)
        cmp     cx,3
        jbe     .st_count_ok
        mov     cx,3
.st_count_ok:
        mov     si,0
        mov     dx,0004h
.st_loop:
        mov     al,byte [di+CH_VOLUME]
        and     al,0fh
        mov     bl,15
        sub     bl,al
        mov     bh,0
        mov     al,[cs:mindset_vol_lut+bx]
        cmp     al,[cs:mindset_csp_stereo_regs+10+si]
        je      .st_freq
        mov     [cs:mindset_csp_stereo_regs+10+si],al
        push    dx
        shl     dx,4
        or      word [cs:mindset_csp_dirty_stereo],dx
        pop     dx
.st_freq:
        mov     ax,word [di+CH_PITCH_2]
        mov     bx,si
        shl     bx,1
        cmp     ax,[cs:mindset_csp_stereo_regs+2+bx]
        je      .st_next
        mov     [cs:mindset_csp_stereo_regs+2+bx],ax
        or      word [cs:mindset_csp_dirty_stereo],dx
.st_next:
        add     di,CH_STRUCT_SIZE
        inc     si
        shl     dx,1
        loop    .st_loop
        jmp     .update_vregs

.clear_mono_v4:
        mov     byte [cs:mindset_mono_v4_vol],0
        jmp     .update_vregs

.mono_stream4:
        ; Fold Stream 4 (Mode 2 count) onto on-board Voice 4 (Mode 1 count ~= 0.8125 * count)
        mov     al,byte [di+CH_VOLUME]
        and     al,0fh
        mov     bl,15
        sub     bl,al
        mov     bh,0
        mov     al,[cs:mindset_vol_lut+bx]
        mov     [cs:mindset_mono_v4_vol],al
        mov     ax,word [di+CH_PITCH_2]
        mov     bx,ax
        shr     bx,2                    ; ax / 4
        sub     ax,bx                   ; 0.75 * ax
        shr     bx,2                    ; ax / 16
        add     ax,bx                   ; 0.8125 * ax (vs exact 6.5536/8.0282 = 0.8163)
        mov     [cs:mindset_mono_v4_freq],ax

        ; --- 3. Virtual CSP Modulation / Envelope / Noise / Sine-Mask Registers ($D8..$ED) ---
.update_vregs:
        push    bp
        xor     si,si                   ; vreg index 0..21
        mov     bp,mindset_vreg_map
.vreg_loop:
        mov     al,byte [SSY_CH_REGS+si]
        cmp     al,byte [SSY_CH_REGS_PREV+si]
        je      .vreg_next
        mov     byte [SSY_CH_REGS_PREV+si],al

        mov     bl,byte [cs:bp]         ; target offset in mindset_csp_regs (0..51)
        mov     bh,0
        mov     dx,word [cs:bp+1]       ; dirty bitmask

        cmp     bl,26
        jae     .vreg_stereo
        mov     byte [cs:mindset_csp_regs+bx],al
        or      word [cs:mindset_csp_dirty_main],dx
        jmp     .vreg_next

.vreg_stereo:
        cmp     byte [cs:mindset_has_stereo],1
        jne     .vreg_next
        ; For Stereo Sine Address Masks (table offsets 26+20, 26+21), map 00h -> FFh (pure sine)
        cmp     bl,26+20
        jb      .vreg_st_store
        cmp     bl,26+21
        ja      .vreg_st_store
        test    al,al
        jnz     .vreg_st_store
        mov     al,0ffh
.vreg_st_store:
        mov     byte [cs:mindset_csp_regs+bx],al
        or      word [cs:mindset_csp_dirty_stereo],dx

.vreg_next:
        add     bp,3
        inc     si
        cmp     si,MINDSET_NATIVE_VREGS
        jb      .vreg_loop
        pop     bp

.ret_early:
        ret

; description:
;       Convert 10-bit SN76489 divider (AX) to Mindset Mode 1 frequency count (733091 / AX).
;       Clamps to 0..7FFFh.
; parameters:
;       ax: 10-bit SN76489 divider (0..1023)
; returns:
;       ax: 16-bit CSP Mode 1 frequency count (0..7FFFh)
mindset_sn_to_mode1:
        test    ax,ax
        jz      .zero
        cmp     ax,23
        jb      .clamp
        push    bx,dx
        mov     bx,ax
        mov     dx,000bh                ; 733091 = 000B_2FA3h
        mov     ax,2fa3h
        div     bx
        pop     dx,bx
        ret
.clamp:
        mov     ax,7fffh
.zero:
        ret

; description:
;       Convert 10-bit SN76489 divider (AX) to Mindset Mode 2 frequency count (898041 / AX).
;       Clamps to 0..7FFFh.
; parameters:
;       ax: 10-bit SN76489 divider (0..1023)
; returns:
;       ax: 16-bit CSP Mode 2 frequency count (0..7FFFh)
mindset_sn_to_mode2:
        test    ax,ax
        jz      .zero
        cmp     ax,28
        jb      .clamp
        push    bx,dx
        mov     bx,ax
        mov     dx,000dh                ; 898041 = 000D_B3F9h
        mov     ax,0b3f9h
        div     bx
        pop     dx,bx
        ret
.clamp:
        mov     ax,7fffh
.zero:
        ret

; description:
;       Emulate Tandy SN76489 "out 0c0h, al" on Mindset CSP.
;       Updates shadow registers only; mindset_csp_sfx_update flushes once per tick.
; parameters:
;       al: SN76489 command/data byte
mindset_out_c0_emu:
        cmp     byte [cs:is_mindset],1
        je      .is_mnd
        ret
.is_mnd:
        pushf
        push    ax,bx,cx,dx

        test    al,80h
        jnz     .first_byte
        jmp     .second_byte

.first_byte:
        mov     [cs:mindset_tnd_first_byte],al
        mov     ah,al
        and     al,70h

        cmp     al,10h                  ; Tone 1 attenuation
        jne     .not_v1
        mov     bl,ah
        and     bx,0fh
        mov     al,[cs:mindset_vol_lut+bx]
        cmp     al,[cs:mindset_csp_regs+10]
        je      .done_mid
        mov     [cs:mindset_csp_regs+10],al
        or      word [cs:mindset_csp_dirty_main],0040h
        jmp     .done

.not_v1:
        cmp     al,30h                  ; Tone 2 attenuation
        jne     .not_v2
        mov     bl,ah
        and     bx,0fh
        mov     al,[cs:mindset_vol_lut+bx]
        cmp     al,[cs:mindset_csp_regs+11]
        je      .v2_stereo
        mov     [cs:mindset_csp_regs+11],al
        or      word [cs:mindset_csp_dirty_main],0080h
.v2_stereo:
        cmp     byte [cs:mindset_has_stereo],1
        jne     .done_mid
        ; 3/4 stereo fill on right channel for balanced width
        mov     bl,al
        shr     bl,2
        sub     al,bl
        cmp     al,[cs:mindset_csp_stereo_regs+11]
        je      .done_mid
        mov     [cs:mindset_csp_stereo_regs+11],al
        or      word [cs:mindset_csp_dirty_stereo],0080h
.done_mid:
        jmp     .done

.not_v2:
        cmp     al,50h                  ; Tone 3 attenuation
        jne     .not_v3
        mov     bl,ah
        and     bx,0fh
        mov     al,[cs:mindset_vol_lut+bx]
        cmp     al,[cs:mindset_csp_regs+12]
        je      .v3_stereo
        mov     [cs:mindset_csp_regs+12],al
        or      word [cs:mindset_csp_dirty_main],0100h
.v3_stereo:
        cmp     byte [cs:mindset_has_stereo],1
        jne     .done_mid
        mov     bl,al
        shr     bl,2
        sub     al,bl
        cmp     al,[cs:mindset_csp_stereo_regs+12]
        je      .done_mid
        mov     [cs:mindset_csp_stereo_regs+12],al
        or      word [cs:mindset_csp_dirty_stereo],0100h
        jmp     .done

.not_v3:
        cmp     al,60h                  ; Noise control (bits 2:white, 1..0:rate)
        jne     .not_nctrl
        and     ah,07h
        mov     [cs:mindset_noise_mode],ah
        call    mindset_update_stereo_noise
        jmp     .done

.not_nctrl:
        cmp     al,70h                  ; Noise attenuation
        jne     .done_mid
        mov     bl,ah
        and     bx,0fh
        mov     al,[cs:mindset_vol_lut+bx]
        mov     [cs:mindset_noise_vol],al
        cmp     byte [cs:mindset_has_stereo],1
        jne     .done_mid
        cmp     al,[cs:mindset_csp_stereo_regs+10]
        je      .done_mid
        mov     [cs:mindset_csp_stereo_regs+10],al
        or      word [cs:mindset_csp_dirty_stereo],0040h
.done_mid2:
        jmp     .done

.second_byte:
        ; Combine first_byte (low 4 bits) + second_byte (high 6 bits) -> 10-bit divider in AX
        mov     dl,[cs:mindset_tnd_first_byte]
        test    dl,10h                  ; data byte after an attenuation latch?
        jnz     .done_mid2              ; not a tone frequency -> ignore
        and     al,3fh
        mov     ah,0
        shl     ax,4
        mov     bl,dl
        and     bl,0fh
        or      al,bl                   ; ax = 10-bit SN76489 divider N (0..1023)

        mov     cl,dl
        and     cl,60h
        cmp     cl,40h                  ; Tone 3 (C0h..CFh)
        je      .tone3
        cmp     cl,20h                  ; Tone 2 (A0h..AFh)
        je      .tone2
        test    cl,cl                   ; Tone 1 (80h..8Fh)
        jnz     .done_mid2

        ; Tone 1 frequency -> On-board Voice 1 (regs 2..3, dirty bit 2 = 0004h)
        call    mindset_sn_to_mode1
        cmp     ax,[cs:mindset_csp_regs+2]
        je      .done_mid2
        mov     [cs:mindset_csp_regs+2],ax
        or      word [cs:mindset_csp_dirty_main],0004h
        jmp     .done

.tone2:
        ; Tone 2 frequency -> On-board Voice 2 (regs 4..5, dirty bit 3 = 0008h)
        mov     dx,ax
        call    mindset_sn_to_mode1
        cmp     ax,[cs:mindset_csp_regs+4]
        je      .tone2_stereo
        mov     [cs:mindset_csp_regs+4],ax
        or      word [cs:mindset_csp_dirty_main],0008h
.tone2_stereo:
        cmp     byte [cs:mindset_has_stereo],1
        jne     .done
        mov     ax,dx
        call    mindset_sn_to_mode2
        cmp     ax,[cs:mindset_csp_stereo_regs+4]
        je      .done
        mov     [cs:mindset_csp_stereo_regs+4],ax
        or      word [cs:mindset_csp_dirty_stereo],0008h
        jmp     .done

.tone3:
        ; Tone 3 frequency -> On-board Voice 3 (regs 6..7, dirty bit 4 = 0010h)
        mov     [cs:mindset_t3_div],ax
        mov     dx,ax
        call    mindset_sn_to_mode1
        cmp     ax,[cs:mindset_csp_regs+6]
        je      .tone3_stereo
        mov     [cs:mindset_csp_regs+6],ax
        or      word [cs:mindset_csp_dirty_main],0010h
.tone3_stereo:
        cmp     byte [cs:mindset_has_stereo],1
        jne     .done
        mov     ax,dx
        call    mindset_sn_to_mode2
        cmp     ax,[cs:mindset_csp_stereo_regs+6]
        je      .tone3_noise
        mov     [cs:mindset_csp_stereo_regs+6],ax
        or      word [cs:mindset_csp_dirty_stereo],0010h
.tone3_noise:
        ; If noise mode uses Tone 3 rate (rate == 3), refresh stereo noise freq
        mov     al,[cs:mindset_noise_mode]
        and     al,3
        cmp     al,3
        jne     .done
        call    mindset_update_stereo_noise

.done:
        pop     dx,cx,bx,ax
        popf
.ret_early:
        ret

; description:
;       Update Stereo Module CSP Mode 2 Voice 1 frequency, noise mask, and sine mask
;       from mindset_noise_mode and mindset_t3_div.
mindset_update_stereo_noise:
        cmp     byte [cs:mindset_has_stereo],1
        jne     .done
        push    ax,bx

        mov     al,[cs:mindset_noise_mode]
        ; Set noise mask (byte 8, dirty bit 5) and sine mask (byte 20, dirty bit 13)
        test    al,4                    ; white noise vs periodic noise?
        jz      .periodic
        mov     bl,al
        and     bx,3
        mov     ah,[cs:mindset_noise_mask_lut+bx]       ; white noise: rate-dependent mask
        mov     bl,0ffh                 ; normal sine table
        jmp     .set_masks
.periodic:
        mov     ah,00h                  ; periodic: no random noise
        mov     bl,3fh                  ; buzz/ramp waveform via sine address mask
.set_masks:
        cmp     ah,[cs:mindset_csp_stereo_regs+8]
        je      .check_smask
        mov     [cs:mindset_csp_stereo_regs+8],ah
        or      word [cs:mindset_csp_dirty_stereo],0020h
.check_smask:
        cmp     bl,[cs:mindset_csp_stereo_regs+20]
        je      .calc_nfreq
        mov     [cs:mindset_csp_stereo_regs+20],bl
        or      word [cs:mindset_csp_dirty_stereo],2000h

.calc_nfreq:
        and     al,3
        cmp     al,3
        je      .use_t3
        mov     bl,al
        mov     bh,0
        shl     bx,1
        mov     ax,[cs:mindset_noise_freq_lut+bx]
        jmp     .store_nfreq
.use_t3:
        mov     ax,[cs:mindset_t3_div]
        call    mindset_sn_to_mode2
.store_nfreq:
        cmp     ax,[cs:mindset_csp_stereo_regs+2]
        je      .pop_done
        mov     [cs:mindset_csp_stereo_regs+2],ax
        or      word [cs:mindset_csp_dirty_stereo],0004h

.pop_done:
        pop     bx,ax
.done:
        ret

; description:
;       Called from _ss_ti_speaker_output in soundsys.s when running on Mindset.
;       Routes PC Speaker / SFX pitch (SSY_PCSPE_PERIOD, SSY_PCSPE_ENABLE) to
;       Mindset on-board CSP Voice 4 (with LPF-aware high-pitch octave folding and
;       full 0xFF volume), then flushes all dirty CSP registers once.
;       When SFX is silent on mono Mindset, falls back to native Stream 4 or Tandy percussion.
;       Assumes DS = SSY_SEG.
mindset_csp_sfx_update:
        mov     al,byte [SSY_PCSPE_ENABLE]
        or      al,al
        jz      .sfx_off

        ; Convert 8253 PIT period P to Mindset Mode 1 count = 7819624 / P
        mov     bx,word [SSY_PCSPE_PERIOD]
        test    bx,bx
        jz      .sfx_off
        cmp     bx,239
        jb      .sfx_clamp
        mov     dx,0077h                ; 7819624 = 0077_51A8h
        mov     ax,51a8h
        div     bx
        jmp     .sfx_lpf_fold
.sfx_clamp:
        mov     ax,7fffh
.sfx_lpf_fold:
        ; Keep ultra-high PC Speaker SFX within the analog LPF passband (<= 2.5 kHz)
        ; so beeps/lasers stay crisp through Mindset's reconstruction low-pass filter.
        cmp     ax,16384                ; > 2500 Hz in Mode 1?
        jbe     .sfx_set
        shr     ax,1                    ; fold down one octave
        jmp     .sfx_lpf_fold
.sfx_set:
        cmp     ax,[cs:mindset_csp_regs+8]
        je      .sfx_vol
        mov     [cs:mindset_csp_regs+8],ax
        or      word [cs:mindset_csp_dirty_main],0020h
.sfx_vol:
        mov     al,0ffh                 ; full-scale SFX volume (no TDM clipping)
        cmp     al,[cs:mindset_csp_regs+13]
        je      .sfx_done
        mov     [cs:mindset_csp_regs+13],al
        or      word [cs:mindset_csp_dirty_main],0200h
.sfx_done:
        jmp     .flush

.sfx_off:
        ; On mono Mindset, use idle Voice 4 for native Stream 4 or Tandy percussion
        cmp     byte [cs:mindset_has_stereo],1
        je      .mute_v4

        ; Prefer native DEVICE_MINDSET_CSP Stream 4 fallback if active
        mov     al,[cs:mindset_mono_v4_vol]
        test    al,al
        jz      .check_tandy_perc
        mov     bx,[cs:mindset_mono_v4_freq]
        jmp     .set_v4_fallback

.check_tandy_perc:
        mov     al,[cs:mindset_noise_vol]
        test    al,al
        jz      .mute_v4
        shr     al,1                    ; crisp, balanced mono percussion level
        mov     bl,[cs:mindset_noise_mode]
        and     bx,3
        shl     bx,1
        mov     bx,[cs:mindset_mono_perc_lut+bx]
        ; Add subtle pseudo-random pitch jitter for white noise mode (bit 2)
        test    byte [cs:mindset_noise_mode],4
        jz      .set_v4_fallback
        mov     dx,[cs:mindset_rng_tick]
        and     dx,03ffh
        xor     bx,dx

.set_v4_fallback:
        cmp     bx,[cs:mindset_csp_regs+8]
        je      .v4_fb_vol
        mov     [cs:mindset_csp_regs+8],bx
        or      word [cs:mindset_csp_dirty_main],0020h
.v4_fb_vol:
        cmp     al,[cs:mindset_csp_regs+13]
        je      .flush
        mov     [cs:mindset_csp_regs+13],al
        or      word [cs:mindset_csp_dirty_main],0200h
        jmp     .flush

.mute_v4:
        cmp     byte [cs:mindset_csp_regs+13],0
        je      .flush
        mov     byte [cs:mindset_csp_regs+13],0
        or      word [cs:mindset_csp_dirty_main],0200h

.flush:
        call    mindset_csp_flush_isr
        ret
