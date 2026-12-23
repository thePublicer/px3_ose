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
; 1984 Mindset Personal Computer native Joystick (Port A) & Mouse (Port B) driver.
;
; Uses Mindset ROM BIOS INT EEh AH=1Fh (pure RAM read of keyboard MCU state, zero I/O wait):
;   AL    = Port A active-low switches (bits 0..5: U/D/L/R/B1/B2; 0=pressed, 1=released)
;   AH    = Port B active-low switches (bits 4..5: Mouse Left/Right buttons)
;   BX,CX = Port A signed dX, dY
;   DX,SI = Port B signed dX, dY (positive = right / down)
;
; Translates joystick directions/buttons and mouse motion/clicks into standard BIOS
; INT 16h AX keycodes so all existing menus, playfield movement, and browse mode work
; seamlessly alongside the keyboard. Safe no-op (ZF=1) when not running on a Mindset.

%ifdef TANDY2K_ONLY
mindset_poll_game_input:
mindset_poll_menu_input:
        xor     ax,ax
        ret
%else
MND_MOUSE_THRESH        equ     8       ; mouse counts per cursor step (~16 px = 1 tile)
MND_JOY_INIT_DELAY      equ     12      ; ~165 ms initial repeat delay @ 72.79 Hz
MND_JOY_REPEAT_DELAY    equ     8       ; ~110 ms held repeat interval @ 72.79 Hz

mindset_prev_btn        db      0
mindset_prev_dir        db      0
mindset_joy_next_tick   dw      0
mindset_mouse_acc_x     dw      0
mindset_mouse_acc_y     dw      0

; description:
;       Poll Mindset joystick/mouse for in-game / browse loops (B1/Left-click -> Space).
; returns:
;       ZF=1, AX=0 if no event; ZF=0, AX=BIOS keycode if event ready.
mindset_poll_game_input:
        push    bx
        xor     bl,bl                   ; 0 = gameplay mode (B1/Left -> Space 3920h)
        call    mindset_poll_input
        pop     bx
        ret

; description:
;       Poll Mindset joystick/mouse for menu loops (B1/Left-click -> Enter).
; returns:
;       ZF=1, AX=0 if no event; ZF=0, AX=BIOS keycode if event ready.
mindset_poll_menu_input:
        push    bx
        mov     bl,1                    ; 1 = menu mode (B1/Left -> Enter 1C0Dh)
        call    mindset_poll_input
        pop     bx
        ret

; description:
;       Core non-blocking Mindset joystick (Port A) + mouse (Port B) poller.
; parameters:
;       bl: 0 = game mode (B1/Left -> Space), 1 = menu mode (B1/Left -> Enter)
; returns:
;       ZF=1, AX=0 if no event; ZF=0, AX=BIOS keycode if event ready.
;       Preserves cx, dx, si, di, ds, es, bp.
mindset_poll_input:
        cmp     byte [cs:is_mindset],1
        je      .is_mnd
        xor     ax,ax
        ret
.is_mnd:
        push    bx,cx,dx,si
        mov     bh,bl                   ; save mode flag in BH

        ; Read Port A/B switches and mouse deltas via BIOS INT EEh AH=1Fh
        push    bx
        mov     ah,1fh
        int     0eeh                    ; AL=PortA sw, AH=PortB sw, DX=PortB dX, SI=PortB dY
        pop     bx                      ; restore BH (mode flag)

        ; --- 1. Mouse motion on Port B (DX = signed dX, SI = signed dY) ---
        ; Guard against a joystick in Port B: idle joystick has (AH & 0Fh) == 0Fh and
        ; accumulates +15/scan on DX/SI, whereas a mouse has DX=SI=0 when stationary.
        mov     cl,ah
        and     cl,0fh
        cmp     cl,0fh
        jne     .mouse_ok
        cmp     dx,12
        jl      .mouse_ok
        cmp     si,12
        jge     .skip_mouse
.mouse_ok:
        add     word [cs:mindset_mouse_acc_x],dx
        add     word [cs:mindset_mouse_acc_y],si
.skip_mouse:

        ; --- 2. Buttons (edge-triggered: Port A B1/B2 OR Port B Mouse Left/Right) ---
        mov     cx,ax
        not     cl                      ; active-high Port A switches
        not     ch                      ; active-high Port B switches
        mov     dl,cl
        or      dl,ch
        and     dl,30h                  ; bit 4 = B1/Left, bit 5 = B2/Right
        mov     dh,[cs:mindset_prev_btn]
        mov     [cs:mindset_prev_btn],dl
        not     dh
        and     dl,dh                   ; rising edges only

        test    dl,10h                  ; B1 / Mouse Left pressed?
        jz      .check_b2
        mov     ax,3920h                ; Space (gameplay)
        test    bh,bh
        jz      .b1_done
        mov     ax,1c0dh                ; Enter (menus)
.b1_done:
        jmp     .emit_key

.check_b2:
        test    dl,20h                  ; B2 / Mouse Right pressed?
        jz      .check_mouse_step
        mov     ax,011bh                ; ESC
        jmp     .emit_key

        ; --- 3. Mouse accumulated step threshold -> arrow keys ---
.check_mouse_step:
        mov     dx,[cs:mindset_mouse_acc_x]
        cmp     dx,MND_MOUSE_THRESH
        jl      .check_mouse_left
        sub     dx,MND_MOUSE_THRESH
        mov     [cs:mindset_mouse_acc_x],dx
        mov     ax,4d00h                ; Right arrow
        jmp     .emit_key

.check_mouse_left:
        cmp     dx,-MND_MOUSE_THRESH
        jg      .check_mouse_down
        add     dx,MND_MOUSE_THRESH
        mov     [cs:mindset_mouse_acc_x],dx
        mov     ax,4b00h                ; Left arrow
        jmp     .emit_key

.check_mouse_down:
        mov     dx,[cs:mindset_mouse_acc_y]
        cmp     dx,MND_MOUSE_THRESH
        jl      .check_mouse_up
        sub     dx,MND_MOUSE_THRESH
        mov     [cs:mindset_mouse_acc_y],dx
        mov     ax,5000h                ; Down arrow
        jmp     .emit_key

.check_mouse_up:
        cmp     dx,-MND_MOUSE_THRESH
        jg      .check_joy_dir
        add     dx,MND_MOUSE_THRESH
        mov     [cs:mindset_mouse_acc_y],dx
        mov     ax,4800h                ; Up arrow
        jmp     .emit_key

        ; --- 4. Joystick directions on Port A (AL low 4 bits, active-low) ---
        ; Guard: (AL & 0Fh) == 0 is impossible on a 4-way joystick (occurs if a
        ; stationary mouse is plugged into Port A instead of a joystick).
.check_joy_dir:
        test    al,0fh
        jz      .joy_idle
        mov     dl,cl
        and     dl,0fh                  ; active-high: 1=Up, 2=Down, 4=Left, 8=Right
        jz      .joy_idle

        mov     ax,[cs:handler_ticks]
        cmp     dl,[cs:mindset_prev_dir]
        jne     .joy_new_dir

        ; Direction held: repeat once handler_ticks reaches mindset_joy_next_tick
        sub     ax,[cs:mindset_joy_next_tick]
        js      .no_event
        mov     ax,[cs:handler_ticks]
        add     ax,MND_JOY_REPEAT_DELAY
        mov     [cs:mindset_joy_next_tick],ax
        jmp     .joy_emit

.joy_new_dir:
        mov     [cs:mindset_prev_dir],dl
        add     ax,MND_JOY_INIT_DELAY
        mov     [cs:mindset_joy_next_tick],ax

.joy_emit:
        test    dl,01h                  ; Up
        jz      .not_up
        mov     ax,4800h
        jmp     .emit_key
.not_up:
        test    dl,02h                  ; Down
        jz      .not_down
        mov     ax,5000h
        jmp     .emit_key
.not_down:
        test    dl,04h                  ; Left
        jz      .not_left
        mov     ax,4b00h
        jmp     .emit_key
.not_left:
        mov     ax,4d00h                ; Right
        jmp     .emit_key

.joy_idle:
        mov     byte [cs:mindset_prev_dir],0
.no_event:
        xor     ax,ax                   ; ZF = 1
        pop     si,dx,cx,bx
        ret

.emit_key:
        or      ax,ax                   ; ZF = 0
        pop     si,dx,cx,bx
        ret
%endif ; !TANDY2K_ONLY
