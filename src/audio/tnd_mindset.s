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
; Uses Mindset ROM BIOS INT EEh sound commands:
;   AH=24h: SET SOUND MODE      (AL=1 on-board, 2 stereo, 3 both; BL=1/2/4/8)
;   AH=25h: SET SOUND REGISTERS (AL=1/2/3, BX=on-board mask, CX=stereo mask, ES:SI=table)
;
; Voice allocation:
;   On-board CSP (Mode 1, 4 voices, count = Hz * 6.5536):
;     Voice 1..3: Tandy SN76489 tone channels 1..3
;     Voice 4:    Game SFX / PC Speaker emulation (and mono percussion fallback)
;   Optional Stereo Sound Module CSP (Mode 2, 3 voices + noise/wave masks, count = Hz * 8.0282):
;     Voice 1:    Tandy SN76489 noise channel (hardware noise/sine mask)
;     Voice 2..3: Stereo accompaniment for Tandy tone channels 2..3

; SN76489 attenuation (0=loudest .. 15=silent, 2 dB/step) -> linear CSP volume (0..192)
mindset_vol_lut:
        db      0c0h, 098h, 079h, 060h, 04ch, 03ch, 030h, 026h
        db      01eh, 018h, 013h, 00fh, 00ch, 009h, 007h, 000h

; Mindset Mode 2 noise frequencies for SN76489 shift rates 0, 1, 2
mindset_noise_freq_lut:
        dw      14033   ; rate 0: high (~1748 Hz * 8.0282)
        dw      7016    ; rate 1: mid  (~874 Hz  * 8.0282)
        dw      3508    ; rate 2: low  (~437 Hz  * 8.0282)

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

; description:
;       Initialize Mindset Custom Sound Processor(s) and mute all voices.
;       Safe no-op if not running on a Mindset computer.
mindset_csp_init:
        cmp     byte [cs:is_mindset],1
        jne     .ret_early
        push    ax,bx,cx,dx,si,di,es

        ; Zero shadow register tables
        push    cs
        pop     es
        mov     di,mindset_csp_regs
        xor     ax,ax
        mov     cx,26                   ; 52 bytes = 26 words
        rep     stosw

        mov     word [cs:mindset_t3_div],0
        mov     byte [cs:mindset_noise_mode],0
        mov     byte [cs:mindset_noise_vol],0

        ; Set on-board CSP to Mode 1 (4 musical voices, independent linear volumes)
        mov     ax,2401h                ; AH=24h SET SOUND MODE, AL=1 on-board
        mov     bl,1                    ; BL=1 Mode 1 (Music)
        int     0eeh

        ; Push zeroed mod controls + volumes to on-board CSP
        mov     word [cs:mindset_csp_dirty_main],03ffh

        cmp     byte [cs:mindset_has_stereo],1
        jne     .flush_init

        ; Set Stereo Sound Module CSP to Mode 2 (3 voices + noise & sine masks)
        mov     ax,2402h                ; AH=24h SET SOUND MODE, AL=2 stereo
        mov     bl,2                    ; BL=2 Mode 2 (Sound Effects/Music)
        int     0eeh

        ; Default sine address masks to pure sine (FFh) for stereo voices 1 & 2
        mov     byte [cs:mindset_csp_stereo_regs+20],0ffh
        mov     byte [cs:mindset_csp_stereo_regs+21],0ffh
        mov     word [cs:mindset_csp_dirty_stereo],23ffh

.flush_init:
        call    mindset_csp_flush
        pop     es,di,si,dx,cx,bx,ax
.ret_early:
        ret

; description:
;       Silence all music voices on Mindset CSP (and SFX voice).
mindset_csp_shut:
        cmp     byte [cs:is_mindset],1
        jne     .ret_early
        push    ax,bx,cx,si,es

        mov     byte [cs:mindset_csp_regs+10],0
        mov     byte [cs:mindset_csp_regs+11],0
        mov     byte [cs:mindset_csp_regs+12],0
        mov     byte [cs:mindset_csp_regs+13],0
        mov     byte [cs:mindset_noise_vol],0
        or      word [cs:mindset_csp_dirty_main],03c0h

        cmp     byte [cs:mindset_has_stereo],1
        jne     .do_flush
        mov     byte [cs:mindset_csp_stereo_regs+10],0
        mov     byte [cs:mindset_csp_stereo_regs+11],0
        mov     byte [cs:mindset_csp_stereo_regs+12],0
        or      word [cs:mindset_csp_dirty_stereo],01c0h

.do_flush:
        call    mindset_csp_flush
        pop     es,si,cx,bx,ax
.ret_early:
        ret

; description:
;       Silence only Voice 4 (SFX / PC Speaker voice) on Mindset on-board CSP.
mindset_csp_shut_sfx:
        cmp     byte [cs:is_mindset],1
        jne     .ret_early
        push    ax,bx,cx,si,es
        mov     byte [cs:mindset_csp_regs+13],0
        or      word [cs:mindset_csp_dirty_main],0200h
        call    mindset_csp_flush
        pop     es,si,cx,bx,ax
.ret_early:
        ret

; description:
;       Flush any dirty shadow registers to Mindset CSP(s) via a single INT EEh AH=25h call.
;       Preserves all registers.
mindset_csp_flush:
        cmp     byte [cs:is_mindset],1
        jne     .done
        push    ax,bx,cx,si,es

        mov     bx,[cs:mindset_csp_dirty_main]
        xor     cx,cx
        cmp     byte [cs:mindset_has_stereo],1
        jne     .no_stereo
        mov     cx,[cs:mindset_csp_dirty_stereo]
.no_stereo:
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

        mov     word [cs:mindset_csp_dirty_main],0
        mov     word [cs:mindset_csp_dirty_stereo],0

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
        jne     .ret_early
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
        je      .done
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
        jne     .done
        shr     al,1                    ; gentle stereo fill on right channel
        cmp     al,[cs:mindset_csp_stereo_regs+11]
        je      .done
        mov     [cs:mindset_csp_stereo_regs+11],al
        or      word [cs:mindset_csp_dirty_stereo],0080h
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
        jne     .done
        shr     al,1
        cmp     al,[cs:mindset_csp_stereo_regs+12]
        je      .done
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
        jne     .done
        mov     bl,ah
        and     bx,0fh
        mov     al,[cs:mindset_vol_lut+bx]
        mov     [cs:mindset_noise_vol],al
        cmp     byte [cs:mindset_has_stereo],1
        jne     .done
        cmp     al,[cs:mindset_csp_stereo_regs+10]
        je      .done
        mov     [cs:mindset_csp_stereo_regs+10],al
        or      word [cs:mindset_csp_dirty_stereo],0040h
        jmp     .done

.second_byte:
        ; Combine first_byte (low 4 bits) + second_byte (high 6 bits) -> 10-bit divider in AX
        mov     dl,[cs:mindset_tnd_first_byte]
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
        jnz     .done

        ; Tone 1 frequency -> On-board Voice 1 (regs 2..3, dirty bit 2 = 0004h)
        call    mindset_sn_to_mode1
        cmp     ax,[cs:mindset_csp_regs+2]
        je      .done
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
        mov     ah,0ffh                 ; white noise: full random noise mask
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
;       Mindset on-board CSP Voice 4, then flushes all dirty CSP registers once.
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
        jmp     .sfx_set
.sfx_clamp:
        mov     ax,7fffh
.sfx_set:
        cmp     ax,[cs:mindset_csp_regs+8]
        je      .sfx_vol
        mov     [cs:mindset_csp_regs+8],ax
        or      word [cs:mindset_csp_dirty_main],0020h
.sfx_vol:
        mov     al,0b0h                 ; clear, audible SFX volume on Voice 4
        cmp     al,[cs:mindset_csp_regs+13]
        je      .flush
        mov     [cs:mindset_csp_regs+13],al
        or      word [cs:mindset_csp_dirty_main],0200h
        jmp     .flush

.sfx_off:
        ; On mono Mindset, if Tandy noise channel is active, use Voice 4 for light percussion
        cmp     byte [cs:mindset_has_stereo],1
        je      .mute_v4
        mov     al,[cs:mindset_noise_vol]
        test    al,al
        jz      .mute_v4
        ; Low percussive pulse scaled by noise volume
        shr     al,2
        mov     bx,1400                 ; ~213 Hz low percussion thump
        cmp     bx,[cs:mindset_csp_regs+8]
        je      .mono_nvol
        mov     [cs:mindset_csp_regs+8],bx
        or      word [cs:mindset_csp_dirty_main],0020h
.mono_nvol:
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
        call    mindset_csp_flush
        ret
