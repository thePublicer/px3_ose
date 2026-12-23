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
; AUTHORS of this file (in chronological order)
;
; - David Murray*
; - Jim Leonard**
; - Alex Semenov*
;
; *)  Of or for 8-Bit Productions LLC
; **) Partly for 8-Bit Productions LLC

; ======== Interrupt section begins ========
; The Mode/Command register at I/O address 43h is defined as follows:
;
;       7 6 5 4 3 2 1 0
;       * * . . . . . .  Select chan:   0 0 = Channel 0
;                                       0 1 = Channel 1
;                                       1 0 = Channel 2
;                                       1 1 = Read-back command (8254 only)
;                                             (Illegal on 8253, PS/2)
;       . . * * . . . .  Cmd/Acc mode:  0 0 = Latch count value command
;                                       0 1 = Access mode: lobyte only
;                                       1 0 = Access mode: hibyte only
;                                       1 1 = Access mode: lobyte/hibyte
;       . . . . * * * .  Oper. mode:  0 0 0 = Mode 0
;                                     0 0 1 = Mode 1
;                                     0 1 0 = Mode 2
;                                     0 1 1 = Mode 3
;                                     1 0 0 = Mode 4
;                                     1 0 1 = Mode 5
;                                     1 1 0 = Mode 2
;                                     1 1 1 = Mode 3
;       . . . . . . . *  BCD/Binary mode: 0 = 16-bit binary
;                                         1 = four-digit BCD
;
; PC and XT : I/O address 61h, "PPI Port B", read/write
;       7 6 5 4 3 2 1 0
;       * * * * * * . .  Not relevant to speaker - do not modify!
;       . . . . . . * .  Speaker Data
;       . . . . . . . *  Timer 2 Gate


CHAN0           equ     00000000b
CHAN1           equ     01000000b
CHAN2           equ     10000000b
AMREAD          equ     00000000b
AMLOBYTE        equ     00010000b
AMHIBYTE        equ     00100000b
AMBOTH          equ     00110000b
MODE0           equ     00000000b
MODE1           equ     00000010b
MODE2           equ     00000100b
MODE3           equ     00000110b
MODE4           equ     00001000b
MODE5           equ     00001010b
BINARY          equ     00000000b
BCD             equ     00000001b
changeTickRate  equ     CHAN0 | AMBOTH | MODE2 | BINARY


CTCMODECMDREG   equ     043h
CHAN0PORT       equ     040h
CHAN2PORT       equ     042h
CGAPITDIVRATE   equ     (912*262) / 12 ; 19912
PPIPORTB        equ     61h

soundIntDivisor equ     16384

; Mindset native Intel 80186 peripheral control block (Timer 0 / interrupt controller)
MND_EOI_REG     equ     0ff22h          ; 80186 interrupt controller EOI register
MND_EOI_TIMER0  equ     0008h           ; specific EOI, interrupt type 8 (Timer 0)
MND_T0_COUNT    equ     0ff50h          ; Timer 0 count register
MND_T0_MAXA     equ     0ff52h          ; Timer 0 Max Count A
MND_T0_CTRL     equ     0ff56h          ; Timer 0 mode/control word
MND_T0_BIOS_MAX equ     0dfeh           ; Mindset BIOS default: 65217.39 Hz / 3582 = 18.2 Hz
MND_T0_GAME_MAX equ     896             ; 65217.39 Hz / 896 = 72.79 Hz (4x BIOS tick)

; Tandy 2000: same 80186 Timer 0, but clocked at 2.000 MHz (8 MHz CPU clock / 4), and
; MS-DOS counts hundredths of a second with it: Max Count A = 20000 -> 100 Hz.
T2K_T0_GAME_CTRL equ    0e001h          ; EN | INH | INT | CONT (no prescaler)
T2K_T0_INH      equ     4000h           ; lets a control word write change EN; reads as 0
T2K_T0_BIOS_MAX equ     20000           ; 2 MHz / 20000 = 100 Hz
T2K_T0_GAME_MAX equ     13736           ; 2 MHz / 13736 = 145.60 Hz = 2 * 72.80 Hz


; Hook the existing int 08 timer interrupt (8253 PIT on PC, native 80186 Timer 0 on Mindset).
setup_new_interrupt:
        ; First, we save the existing vector so we can restore it later
        pushf
        cli

        cmp     byte [cs:is_mindset],1
        je      .mindset_setup
%ifndef MINDSET_ONLY
        cmp     byte [cs:is_tandy2000],1
        je      .tandy2k_setup
%endif

        push    es
        push    bx
        mov     ah,35h                  ; Get Interrupt Vector
        mov     al,08h                  ; we want the existing 08h vector
        int     21h                     ; do it
        mov     word [cs:oldINT08],bx   ; save offset portion
        mov     word [cs:oldINT08+2],es ; save segment portion
        pop     bx
        pop     es

        ; Next, we install our own interrupt handler at 08h
        mov     ah,25h                  ; Set Interrupt Vector
        mov     al,08h                  ; we want to replace 08h
        push    ds                      ; save DS, as we'll be changing it
        push    cs                      ; push CS...
        pop     ds                      ; ...so we can copy it to DS
        mov     dx,gameInt              ; Now DS:DX points to our code
        int     21h                     ; do it
        pop     ds                      ; restore previous DS

        ; Finally, speed up the tick rate 4x
        push    ax
        mov     al,changeTickRate
        out     CTCMODECMDREG,al
        mov     ax,soundIntDivisor
        out     CHAN0PORT,al            ; output lobyte first
        ; out     04fh,al                 ; allow device recovery time
        in      al,61h                  ; safer device recovery on clones
        xchg    al,ah
        out     CHAN0PORT,al
        pop     ax

        popf
        ret                             ; done, return to main program

.mindset_setup:
        ; Mindset: hook INT 08h directly, exactly like on the IBM PC. The Mindset ROM
        ; BIOS INT 08h handler increments the BIOS tick (0040:006Ch) on EVERY native
        ; 80186 Timer 0 interrupt before calling INT 1Ch, so speeding Timer 0 up via
        ; INT EEh AH=34h (400 Hz) and hooking INT 1Ch would make the DOS clock run 22x
        ; too fast. Instead we reprogram Timer 0 Max Count A to 896 (65217.39 Hz / 896
        ; = 72.79 Hz, within 0.06% of the PC's 72.83 Hz), and gameInt chains to the
        ; BIOS handler on every 4th tick, keeping the DOS clock at 18.2 Hz.
        push    ax,bx,dx,es
        mov     ax,3508h                ; Get Interrupt Vector 08h
        int     21h
        mov     word [cs:oldINT08],bx
        mov     word [cs:oldINT08+2],es

        push    ds
        push    cs
        pop     ds
        mov     ax,2508h                ; Set Interrupt Vector 08h
        mov     dx,gameInt_mindset
        int     21h
        pop     ds

        ; Save and reprogram native 80186 Timer 0 (BIOS default Max Count A = 0DFEh)
        mov     dx,MND_T0_MAXA
        in      ax,dx
        mov     word [cs:old_mindset_t0_max],ax
        xor     ax,ax
        mov     dx,MND_T0_COUNT
        out     dx,ax                   ; restart count so it cannot overrun the new max
        mov     ax,MND_T0_GAME_MAX
        mov     dx,MND_T0_MAXA
        out     dx,ax

        pop     es,dx,bx,ax
        popf
        ret

%ifndef MINDSET_ONLY
.tandy2k_setup:
        ; Tandy 2000: the BIOS tick is 100 Hz, which is not a multiple of the 72.8 Hz that
        ; the game needs. Timer 0 therefore runs at 2 * 72.8 Hz. gameInt_tandy2k does a game
        ; tick on every other interrupt and calls the BIOS handler 100 times per second.
        ; As this is faster than 100 Hz, an interrupt never has to call the BIOS twice.
        push    ax,bx,dx,es
        mov     ax,3508h                ; Get Interrupt Vector 08h
        int     21h
        mov     word [cs:oldINT08],bx
        mov     word [cs:oldINT08+2],es

        push    ds
        push    cs
        pop     ds
        mov     ax,2508h                ; Set Interrupt Vector 08h
        mov     dx,gameInt_tandy2k
        int     21h
        pop     ds

        mov     dx,MND_T0_MAXA
        in      ax,dx
        mov     word [cs:old_mindset_t0_max],ax
        mov     dx,MND_T0_CTRL
        in      ax,dx
        mov     word [cs:old_tandy2k_t0_ctrl],ax
        xor     ax,ax
        mov     dx,MND_T0_COUNT
        out     dx,ax                   ; restart count so it cannot overrun the new max
        mov     ax,T2K_T0_GAME_MAX
        mov     dx,MND_T0_MAXA
        out     dx,ax
        mov     ax,T2K_T0_GAME_CTRL
        mov     dx,MND_T0_CTRL
        out     dx,ax

        pop     es,dx,bx,ax
        popf
        ret
%endif ; !MINDSET_ONLY

restore_old_interrupt:
        pushf
        cli

        cmp     byte [cs:is_mindset],1
        je      restore_old_interrupt_mindset
%ifndef MINDSET_ONLY
        cmp     byte [cs:is_tandy2000],1
        je      restore_old_interrupt_mindset
%endif

        ; Restore original firing rate no matter what state we're in
        mov     al,changeTickRate
        out     CTCMODECMDREG,al
        xor     ax,ax                   ; xtal / 65536 iterations = 18.2Hz
        out     CHAN0PORT,al
        ; out     04fh,al                 ; allow device recovery time
        in      al,61h                  ; safer device recovery on clones
        xchg    al,ah
        out     CHAN0PORT,al

        ; Restore previous 08h user interrupt handler
        push    ds
        push    ax
        mov     ah,25h                  ; Set Interrupt Vector
        mov     al,08h                  ; we want to replace 08h
        mov     dx,word [oldINT08]      ; retrieve offset portion
        mov     ds,word [oldINT08+2]    ; retrieve segment portion
        int     21h                     ; do it
        pop     ax
        pop     ds                      ; restore previous DS
E0:
        popf
        ret

restore_old_interrupt_mindset:
        push    ax,dx,ds
        ; Restore original native 80186 Timer 0 rate (18.2 Hz BIOS tick)
        mov     ax,word [cs:old_mindset_t0_max]
        test    ax,ax
        jnz     .rate_ok
        mov     ax,MND_T0_BIOS_MAX      ; fallback: BIOS default 0DFEh (18.2 Hz)
.rate_ok:
        push    ax
        xor     ax,ax
        mov     dx,MND_T0_COUNT
        out     dx,ax
        pop     ax
        mov     dx,MND_T0_MAXA
        out     dx,ax

%ifndef MINDSET_ONLY
        cmp     byte [cs:is_tandy2000],1
        jne     .ctrl_ok
        mov     ax,word [cs:old_tandy2k_t0_ctrl]
        or      ax,T2K_T0_INH
        mov     dx,MND_T0_CTRL
        out     dx,ax
.ctrl_ok:
%endif

        ; Restore previous INT 08h vector
        mov     ax,2508h
        mov     dx,word [cs:oldINT08]
        mov     ds,word [cs:oldINT08+2]
        int     21h

        pop     ds,dx,ax
        popf
        ret

; Our custom interrupt handler.  Performs game housekeeping.
; Our handler runs at the same 18.2 tick rate as the system BIOS tick.
gameInt:
        inc     word [cs:handler_ticks]

        %if DEBUG
        ; toggle a screen byte at the tick rate to show we're alive
        push    bx
        push    es
        mov     bx,[VIDEO_SEG]
        mov     es,bx
        xor     byte es:[0],0ffh
        pop     es
        pop     bx
        %endif

        ; perform sound tick
        cmp     byte [cs:SOUND_INITIALIZED],1   ; is sound system initialized?
        jne     skip_sound_isr                  ; skip if not
        push    ax                              ; save scratch register
        mov     al,byte [cs:MUSIC_ON]           ; load music state
        or      al,byte [cs:SOUNDFX_ON]         ; are music or sound on?
        pop     ax                              ; restore scratch register
        jz      skip_sound_isr                  ; skip sound if both are off

        %if DEBUG
        ; toggle a screen byte to see if music+sound routines are being called
        push    bx
        push    es
        mov     bx,[VIDEO_SEG]
        mov     es,bx
        xor     byte es:[4],0ffh
        pop     es
        pop     bx
        %endif

        push    ax,bx,cx,dx,si,di,ds            ; save regs sound routines touch
        push    cs
        pop     ds                              ; DS=CS for sound routines
        call    ssy_timer_isr                   ; do sound routine tick
        pop     ds,di,si,dx,cx,bx,ax            ; restore regs in proper order
skip_sound_isr:

        ; Handler is 4x BIOS tick speed.
        ; If on 4th tick, call the BIOS tick handler.
        test    byte [cs:handler_ticks],3       ; on 4th tick?
        jnz     exitHandler                     ; if not, exit

        ; Perform game housekeeping:
        cmp     byte [cs:clock_active],1        ; Is game clock active?
        jne     doneHousekeeping                ; skip housekeeping if not
        %if DEBUG
        ; toggle a screen byte at the housekeeping rate to show it is alive
        push    bx
        push    es
        mov     bx,[VIDEO_SEG]
        mov     es,bx
        xor     byte es:[2],0ffh
        pop     es
        pop     bx
        %endif
        mov     byte [CS:BG_TIMER_MAIN],1       ; reset our timer
        inc     word [CS:GAME_CLOCK_TICKS]
        cmp     word [CS:GAME_CLOCK_TICKS],1092 ; one minute
        jne     doneHousekeeping
        mov     word [CS:GAME_CLOCK_TICKS],0
        inc     byte [CS:GAME_CLOCK_MINUTES]
        cmp     byte [CS:GAME_CLOCK_MINUTES],60 ; one hour
        jne     doneHousekeeping
        inc     byte [CS:GAME_CLOCK_HOURS]
        mov     byte [CS:GAME_CLOCK_MINUTES],0

doneHousekeeping:

maintainBIOStick:
%ifndef MINDSET_ONLY
        cmp     byte [cs:is_tandy2000],1
        je      tandy2k_int_end
%endif
        ; call BIOS tick int. at 18.2 Hz or else the system clock will be wrong
        jmp     far [cs:oldINT08]       ; Old int08 will ACK PIC and return here

exitHandler:
        cmp     byte [cs:is_mindset],1
        je      .mindset_eoi
%ifndef MINDSET_ONLY
        cmp     byte [cs:is_tandy2000],1
        je      tandy2k_int_end
%endif
        push    ax
        mov     al,20h
        out     20h,al                  ; acknowledge hardware PIC
        pop     ax
.mindset_iret:
        iret
.mindset_eoi:
        ; Native 80186 Timer 0 EOI (same sequence as the Mindset ROM BIOS INT 08h)
        push    ax
        push    dx
        mov     dx,MND_T0_CTRL
        in      ax,dx
        mov     ax,MND_EOI_TIMER0
        mov     dx,MND_EOI_REG
        out     dx,ax
        pop     dx
        pop     ax
        iret

; Mindset INT 08h handler (native 80186 Timer 0 at 72.79 Hz).
; Advances the Mindset RNG tick and shares the main gameInt body.
gameInt_mindset:
        inc     word [cs:mindset_rng_tick]
        jmp     gameInt

%ifndef MINDSET_ONLY
; Tandy 2000 INT 08h handler (native 80186 Timer 0 at 145.6 Hz).
gameInt_tandy2k:
        xor     byte [cs:tandy2k_int_phase],1
        jz      tandy2k_int_end
        inc     word [cs:mindset_rng_tick]
        jmp     gameInt                 ; continues at tandy2k_int_end

; Every Tandy 2000 timer interrupt ends here. Calls the BIOS handler, if a BIOS tick
; (20000 timer clocks) has passed since the last one. It keeps the time of day.
tandy2k_int_end:
        add     word [cs:tandy2k_bios_clocks],T2K_T0_GAME_MAX
        cmp     word [cs:tandy2k_bios_clocks],T2K_T0_BIOS_MAX
        jb      .eoi
        sub     word [cs:tandy2k_bios_clocks],T2K_T0_BIOS_MAX
        jmp     far [cs:oldINT08]       ; old INT 08h will send the EOI and return
.eoi:
        push    ax
        push    dx
        mov     ax,MND_EOI_TIMER0
        mov     dx,MND_EOI_REG
        out     dx,ax
        pop     dx
        pop     ax
        iret

tandy2k_int_phase       db      0
tandy2k_bios_clocks     dw      0       ; timer clocks since the last BIOS tick
old_tandy2k_t0_ctrl     dw      0
%endif ; !MINDSET_ONLY

; gameHousekeepingInt variables -- keep in same segment as int. code
BG_TIMER_MAIN           db      0
GAME_CLOCK_TICKS        dw      0
GAME_CLOCK_SECONDS      db      0
GAME_CLOCK_MINUTES      db      0
GAME_CLOCK_HOURS        db      0
handler_ticks           dw      0
clock_active            db      1
old_mindset_t0_max      dw      0dfeh
mindset_rng_tick        dw      0

; ======== Interrupt section ends ========
