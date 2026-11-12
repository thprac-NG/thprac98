ideal
model tiny, cpp
radix 10
locals
p386

include "..\src\asmdefs.asm"
include "..\src\games\th01_inc.asm"

segment cseg para private 'CODE' USE16
org 100h
        assume  cs:cseg, ds:cseg

start:
        jmp     real_start

ENV_SEG_OFF     = 2Ch

BS_MENU_WIDTH   = 21
BS_MENU_HEIGHT  = 8
FX_COUNT        = (BS_MENU_HEIGHT - 2)  ; Should be no greater than 6,
                                        ; otherwise INT18h/04h won't work
                                        ; properly.

f1_text         db 'F1: Invincible', 0
f2_text         db 'F2: Inf. Lives', 0
f3_text         db 'F3: Inf. Bombs', 0
f4_text         db 'F4: Time Lock', 0
f5_text         db 'F5: Inf. Card Combo', 0
f6_text         db 'F6: Inf. PIV', 0
fx_text         dw offset f1_text, offset f2_text, offset f3_text, \
                   offset f4_text, offset f5_text, offset f6_text

bs_covered_tram         dw (BS_MENU_HEIGHT * BS_MENU_WIDTH) dup (?)
bs_covered_tram_attr    dw (BS_MENU_HEIGHT * BS_MENU_WIDTH) dup (?)

; The high byte represents "down", and the low byte alternates each time pressed
bs_state        dw 0
fx_state        dw FX_COUNT dup(0)
prac_menu_state dw 0
key_z_up_once   db 0
arrow_state     db 0    ; stored in bit 2,3,4,5 for up, left, right, down
space_state     db 0    ; stored in bit 4

INVICIBLE_STATE         = ((offset fx_state) + 1)
INF_LIFES_STATE         = ((offset fx_state) + 3)
INF_BOMBS_STATE         = ((offset fx_state) + 5)
TIME_LOCK_STATE         = ((offset fx_state) + 7)
INF_CARD_COMBO_STATE    = ((offset fx_state) + 9)
INF_ITEM_COMBO_STATE    = ((offset fx_state) + 11)

; These are byte ptrs, and need to check if is both cleared before any DOS call
; in a TSR. Unused for now, but they will be useful if we want to make any
; non-trivial DOS call inside a ISR.
indos_flag_addr                 dd ?
critical_error_flag_addr        dd ?

cur_psp         dw ?
temp_proc       dd ?

; This variable must be set *before* entering the REIIDEN.EXE for the
; timer-interrupt-driven inject code to work as intended.
current_practise_boss   db 0

include 'interupt.asm'  ; Hooked Interrupts

; --------------------------------------------------------------------------
; Function: after_load_exe
; Description: Handles procedures after loading an executable. Get called
;              `WAIT_LOAD_TIME`*10 ms after every INT 21h/4Bh call.
; Input/Output: Nothing
; --------------------------------------------------------------------------
proc after_load_exe near
        call    store_covered_tram
        call    show_bs_menu
        call    inject
        ret
endp

; --------------------------------------------------------------------------
; Function: on_tick
; Description: Maintains the UI of the practice menu and backspace menu, and
;              injects the code. Get called every `MY_INT8_CALL_INTERVAL`*10 ms.
; Input/Output: Nothing
; --------------------------------------------------------------------------
proc on_tick near
local @@return_val:byte
        ; Maintain the backspace menu. The return value of `maintain_bs_menu_ui`
        ; indicates whether the status of the FX has been updated, and we are
        ; passing the value to `inject`.
        call    maintain_bs_menu_ui
        mov     [@@return_val], al
        call    inject
        call    maintain_prac_menu_ui
        movzx   ax, [@@return_val]
        ret
endp on_tick

; --------------------------------------------------------------------------
; Function: on_game_start
; Description: Get called every time the game is started.
; Input/Output: Nothing
; --------------------------------------------------------------------------
proc on_game_start near
        ret
endp on_game_start

; ===========================================================================
;                                INJECT CODE
; ===========================================================================

reiiden_exe     db "REIIDEN.EXE", 0
op_exe          db "OP.EXE", 0
fuuin_exe       db "FUUIN.EXE", 0

include "..\src\inject.asm"

macro inject_def name, var_mem, file_basename, seg_val, off_val, len_val
        IF var_mem
        &name           inject_code_t {                 \
                filename = offset &file_basename&_exe,  \
                seg = seg_val,                          \
                off = off_val,                          \
                len = len_val,                          \
                original_mem = offset &name&_org,       \
                patched_mem = offset &name&_pat,        \
                variable_mem = offset &name&_var        \
        }
        ELSE
        &name           inject_code_t {                 \
                filename = offset &file_basename&_exe,  \
                seg = seg_val,                          \
                off = off_val,                          \
                len = len_val,                          \
                original_mem = offset &name&_org,       \
                patched_mem = offset &name&_pat         \
        }
        ENDIF
endm

; (Omitted hooks in TH01.ASM)

inject_failed   db 0

; --------------------------------------------------------------------------
; Function: inject
; Description: Check the filename of the current program, and inject the
;              code if needed.
; Input/Output: Nothing
; --------------------------------------------------------------------------
proc inject near
arg @@updated:word
local @@saved_psp:word, @@saved_filename_ptr:dword
        push    si di

        mov     ax, [@@updated]
        or      al, [inject_failed]
        test    ax, ax
        jz      @@return

        mov     ah, 62h
        int     21h     ; This function doesn't use any DOS-internal stacks and
                        ; thus can be called at any time.
        mov     [@@saved_psp], bx  ; Stored PSP segment
        mov     [cs:cur_psp], bx
        mov     es, bx
        mov     es, [es:2Ch]  ; Get environment segment
        xor     di, di
@@find_2_continuous_zero_loop:
        mov     cx, [word ptr es:di]
        inc     di
        test    cx, cx
        jnz     @@find_2_continuous_zero_loop
        ; Now, ES:DI is pointing to the full path of the executing program
        add     di, 3
        lea     dx, [di - 1]    ; DX: last encountered 3C
@@scan_for_backslash_loop:
        mov     cl, [byte ptr es:di]
        cmp     cl, '\'
        jne     @@not_backslash
        mov     dx, di
@@not_backslash:
        inc     di
        test    cl, cl
        jnz     @@scan_for_backslash_loop
        inc     dx  ; the filename of the executing program

        mov     si, [@@saved_psp]
        mov     [word ptr @@saved_filename_ptr], dx
        mov     [word ptr @@saved_filename_ptr + 2], es
        push    es dx ds (offset reiiden_exe)
        call    strcmp_ignore_case
        add     sp, 8
        test    ax, ax
        jnz     @@skip_reiiden_exe_patches

        ; REIIDEN.EXE patches
@@skip_reiiden_exe_patches:

        push    [dword ptr @@saved_filename_ptr] ds (offset op_exe)
        call    strcmp_ignore_case
        add     sp, 8
        test    ax, ax
        jnz     @@skip_op_exe_patches

        ; OP.EXE patches
@@skip_op_exe_patches:

        push    [dword ptr @@saved_filename_ptr] ds (offset fuuin_exe)
        call    strcmp_ignore_case
        add     sp, 8
        test    ax, ax
        jnz     @@skip_fuuin_exe_patches

        ; FUUIN.EXE patches
@@skip_fuuin_exe_patches:

@@return:
        pop     di si
        ret
endp inject

; --------------------------------------------------------------------------
; Function: maintain_bs_menu_ui
; Description: Maintain the UI of the backspace menu.
; Input: Nothing
; Output (in AX): 1 if the FX status has been updated, 0 otherwise
; --------------------------------------------------------------------------
proc maintain_bs_menu_ui near
local @@update:word, @@prev_bs_state:byte, @@prev_fx_state:byte:FX_COUNT, \
@@return_val:word
        mov     al, [byte ptr bs_state + 1]
        mov     [@@prev_bs_state], al
        xor     dx, dx
@@save_fx_state_loop:
        mov     bx, offset fx_state + 1
        add     bx, dx
        add     bx, dx
        mov     al, [byte ptr ds:bx]
        lea     bx, [@@prev_fx_state]
        add     bx, dx
        mov     [byte ptr ss:bx], al
        inc     dx
        cmp     dx, FX_COUNT
        jne     @@save_fx_state_loop

        mov     [word ptr @@update], 0
        mov     [word ptr @@return_val], 0
        mov     ax, 0401h
        int     18h
        shr     ah, 6
        and     ah, 1
        cmp     [byte ptr bs_state], ah
        jge     @@skip_flipping_bs_state
        xor     [byte ptr bs_state + 1], 1  ; [bs_state] == 0, prev == 1, flip
        mov     [@@update], 1
@@skip_flipping_bs_state:
        mov     [byte ptr bs_state], ah
        cmp     [byte ptr bs_state + 1], 1
        jne     @@skip_fx_checking  ; if the BS menu is hidden, ignore FX inputs
        mov     ax, 040Ch
        int     18h
        shr     ah, 2
        mov     bx, offset fx_state
        mov     dx, 0
@@check_single_fx:
        mov     ch, ah
        and     ch, 1
        cmp     [byte ptr bx], ch
        jge     @@skip_flipping_fx_state
        xor     [byte ptr bx + 1], 1  ; current state == 0, prev == 1, flip
        mov     [@@update], 1
        mov     [@@return_val], 1
@@skip_flipping_fx_state:
        mov     [byte ptr bx], ch
        shr     ah, 1
        add     bx, 2
        inc     dx
        cmp     dx, FX_COUNT
        jne     @@check_single_fx
@@skip_fx_checking:

        ; Update the BackSpace Menu
        cmp     [@@update], 1
        jne     @@end_of_bs_menu_update
        mov     al, [@@prev_bs_state]
        cmp     al, [byte ptr bs_state + 1]
        jl      @@show_bs_menu
        jg      @@restore_bs_covered
        ; @@update has changed, but bs_state doesn't change. Thus, this is a
        ; FX update.
        jmp     @@show_bs_menu_without_storing
@@show_bs_menu:
        ; Store the covered TRAM space
        call    store_covered_tram
@@show_bs_menu_without_storing:
        ; Show the BS menu
        call    show_bs_menu
        jmp     @@end_of_bs_menu_update
@@restore_bs_covered:
        call    restore_covered_tram
@@end_of_bs_menu_update:
        mov     ax, [@@return_val]
        ret
endp maintain_bs_menu_ui

; --------------------------------------------------------------------------
; Function: link_components
; Description: Link the given component list. Note that the front/tail
;              component of the window object is not modified.
; Input:  Argument 1 (word): offset to an 0FFFFh-ending array of component
;                            offsets.
; Output: Nothing
; --------------------------------------------------------------------------
proc link_components near
arg @@component_arr:word
        push    si di
        mov     bx, [@@component_arr]
@@main_loop:
        mov     si, [bx]
        mov     di, [bx + 2]
        cmp     di, 0FFFFh
        je      @@return
        mov     [word ptr si + ui_component_common.next_component_off], di
        mov     [word ptr di + ui_component_common.prev_component_off], si
        add     bx, 2
        jmp     @@main_loop
@@return:
        pop     di si
        ret
endp link_components

enum ui_boss_t  UI_REGULAR, UI_SHINGYOKU, UI_YUUGENMAGAN, UI_ELIS, UI_SARIEL, \
                UI_MIMA, UI_KIKURI, UI_KONGARA

current_ui_boss db 0
prev_phase      db 0
first_time_showing_prac_menu db 1
do_link_only    db 0

YUUGENMAGAN_INITIAL_HP          = 16
KIKURI_INITIAL_HP               = 14
KONGARA_INITIAL_HP              = 18
yuugenmagan_min_hp_in_phases    db 17, 16, 13, 11, 9, 1
elis_min_hp_in_phases           db 15, 10, 6, 1
sariel_init_hp_in_phases        db 18, 6
mima_min_hp_in_phases           db 13, 7, 1
kikuri_min_hp_in_phases         db 11, 7, 7, 1
kikuri_default_hp_in_phases     db 14, 10, 10, 6
kongara_min_hp_in_phases        db 16, 13, 10, 1
kongara_default_hp_in_phases    db 18, 15, 12, 9

regular_stage_linking   dw (offset stage_slider), (offset life_slider), 0FFFFh
shingyoku_linking       dw (offset stage_slider), (offset phase_slider), \
                           (offset hp_slider), (offset p2_attack), \
                           (offset skip_opening), (offset life_slider), 0FFFFh
yuugenmagan_linking     dw (offset stage_slider), (offset phase_slider), \
                           (offset hp_slider), (offset life_slider), 0FFFFh
elis_linking            dw (offset stage_slider), (offset phase_slider), \
                           (offset hp_slider), (offset p1_attack), \
                           (offset p2_attack), (offset p3_attack), \
                           (offset p4_attack), (offset skip_opening), \
                           (offset life_slider), 0FFFFh
sariel_linking          dw (offset stage_slider), \
                           (offset sariel_phase_slider), \
                           (offset phase_slider), (offset lock_form), \
                           (offset hp_slider), (offset p1_attack), \
                           (offset p2_attack), (offset p3_attack), \
                           (offset p4_attack), (offset skip_opening), \
                           (offset life_slider), 0FFFFh
mima_linking            dw (offset stage_slider), (offset phase_slider), \
                           (offset hp_slider), (offset p1_attack), \
                           (offset p2_attack), (offset life_slider), 0FFFFh
kikuri_linking          dw (offset stage_slider), (offset phase_slider), \
                           (offset hp_slider), (offset p4_attack), \
                           (offset skip_opening), (offset life_slider), 0FFFFh
kongara_linking         dw (offset stage_slider), (offset phase_slider), \
                           (offset hp_slider), (offset p1_attack), \
                           (offset p2_attack), (offset p3_attack), \
                           (offset p4_attack), (offset skip_opening), \
                           (offset life_slider), 0FFFFh

; --------------------------------------------------------------------------
; Function: update_prac_window_components_from_its_values
; Description: As the name suggests, the components of the practise window is
;              relavant to its value (e.g. only the game mode slider is visible
;              when its value is 'Original'). This procedure updates it.
; Warning: This function assumes the next component (if any) of the playing
;          mode slider is always the section slider, and the last component (if
;          any) is always the lock rank tickbox.
; Input:  Nothing
; Output: Nothing
; --------------------------------------------------------------------------
proc update_prac_window_components_from_its_values near
        ; Set the values of a phase slider.
macro set_phase_attack_value phase_index, attack_count
        mov     [byte ptr p&phase_index&_attack.value], 0
        mov     [byte ptr p&phase_index&_attack.min_value], 0
        mov     [byte ptr p&phase_index&_attack.max_value], &attack_count
endm

        ; Dealing with the game mode slider. AL: whether the game mode is
        ; 'Original', AH: whether the window only contains the game mode slider.
        cmp     [byte ptr playing_mode_slider.value], 0
        setz    al
        cmp     [playing_mode_slider.next_component_off], 0FFFFh
        setz    ah
        cmp     ah, al
        je      @@end_of_updating_game_mode_slider  ; skip if already up to date
        ; If the playing mode is 'Original', remove all other components on the
        ; list. Note that we don't modify the data of the removed components.
        test    al, al
        jz      @@skip_unlinking_every_other_slider
        mov     [playing_mode_slider.next_component_off], 0FFFFh
        mov     [practise_menu_window.tail_component_off], \
                        (offset playing_mode_slider)
        jmp     @@end_of_updating_game_mode_slider
@@skip_unlinking_every_other_slider:
        ; If the playing mode is 'Custom', link the section slider right after
        ; the playing mode slider. Destroys AX.
        mov     [playing_mode_slider.next_component_off], \
                        (offset section_slider)
        mov     [practise_menu_window.tail_component_off], (offset lock_rank)
@@end_of_updating_game_mode_slider:

        ; Regular stage
        cmp     [byte ptr stage_slider.value], 5
        je      @@add_bosses
        cmp     [byte ptr current_ui_boss], UI_REGULAR
        je      @@skip_regular_stage
        mov     [byte ptr current_ui_boss], UI_REGULAR
        push    (offset regular_stage_linking)
        call    link_components
        add     sp, 2
@@skip_regular_stage:
        jmp     @@skip_adding_bosses

@@add_bosses:
        ; Change the UI component according to the boss selected
@@skip_adding_bosses:

@@return:
        ret
endp update_prac_window_components_from_its_values

; --------------------------------------------------------------------------
; Function: maintain_prac_menu_ui
; Description: As the name suggests, the components of the practise window is
;              relavant to its value (e.g. only the game mode slider is visible
;              when its value is 'Original'). This procedure updates it.
; Warning: This function assumes the next component (if any) of the playing
;          mode slider is always the section slider, and the last component (if
;          the playing mode is 'Custom') is always the bomb slider (does it?).
; Input/Output: Nothing
; --------------------------------------------------------------------------
proc maintain_prac_menu_ui near
local @@to_redraw:byte, \
@@arrow_state_rising_edge:byte  ; bit 2,3,4,5: up, left, right, down
        cmp     [prac_menu_state], 0
        je      @@return

        mov     [byte ptr @@to_redraw], 0

        ; Check and respond to arrow key presses
        mov     ax, 0407h
        int     18h
        mov     bl, [arrow_state]
        not     bl
        and     bl, ah
        mov     [@@arrow_state_rising_edge], bl
        mov     [arrow_state], ah

        mov     si, offset practise_menu_window
        mov     di, [si + ui_window.cur_component_off]
        cmp     [byte ptr di + ui_component_common.ui_type], UI_SLIDER_NUM
        jne     @@skip_left_right
        test    [byte ptr @@arrow_state_rising_edge], 08h
        jz      @@skip_left
        push    0 di
        call    slider_change_value
        add     sp, 4
@@skip_left:
        test    [byte ptr @@arrow_state_rising_edge], 10h
        jz      @@skip_right
        push    1 di
        call    slider_change_value
        add     sp, 4
@@skip_right:
@@skip_left_right:
        test    [byte ptr @@arrow_state_rising_edge], 04h
        jz      @@skip_up
        push    0 si
        call    window_switch_cur
        add     sp, 4
@@skip_up:
        test    [byte ptr @@arrow_state_rising_edge], 20h
        jz      @@skip_down
        push    1 si
        call    window_switch_cur
        add     sp, 4
@@skip_down:
        test    [byte ptr @@arrow_state_rising_edge], 3Ch
        setnz   al
        mov     [@@to_redraw], al

        ; Check and respond to the Space key press
        mov     di, [si + ui_window.cur_component_off]
        cmp     [byte ptr di + ui_component_common.ui_type], UI_TICKBOX_NUM
        jne     @@skip_space_check
        mov     ax, 0406h
        int     18h
        mov     bl, [space_state]
        not     bl
        and     bl, ah
        mov     [space_state], ah
        test    bl, 10h
        jz      @@skip_space
        xor     [byte ptr di + ui_tickbox.value], 1
        mov     [byte ptr @@to_redraw], 1
@@skip_space:
@@skip_space_check:

        test    [byte ptr @@to_redraw], 1
        jz      @@skip_redraw
        call    update_prac_window_components_from_its_values
        push    si
        call    draw_window
        add     sp, 2
@@skip_redraw:

        ; Check and respond to 'Z' key presses (start the game). We first wait
        ; for a release of 'Z', then detect its pressing.
        mov     ax, 0405h
        int     18h
        cmp     [key_z_up_once], 0
        je      @@z_hasnt_been_released
        and     ah, 02h
        jz      @@skip_z_press
        mov     [prac_menu_state], 0
        mov     [key_z_up_once], 0
        jmp     @@end_z_press
@@z_hasnt_been_released:
        and     ah, 02h
        jnz     @@skip_set_key_z_up_once
        mov     [key_z_up_once], 1
@@skip_set_key_z_up_once:
@@end_z_press:
@@skip_z_press:

@@return:
        ret
endp maintain_prac_menu_ui

; --------------------------------------------------------------------------
; Function: store_covered_tram
; Description: Store the TRAM space (text and attribute) covered by the
;              backspace menu.
; Input/Output: Nothing
; --------------------------------------------------------------------------
proc store_covered_tram near
        push    ds si di

        mov     ax, ds
        mov     es, ax
        mov     ax, TRAM_SEG
        mov     ds, ax
        assume  ds:nothing
        xor     si, si
        mov     di, offset bs_covered_tram
@@store_tram_loop:
        mov     cx, BS_MENU_WIDTH
        rep movsw
        add     si, 0A0h - 2 * BS_MENU_WIDTH
        cmp     si, (0A0h * BS_MENU_HEIGHT)
        jne     @@store_tram_loop
        mov     ax, TRAM_ATTR_SEG
        mov     ds, ax
        xor     si, si
        mov     di, offset bs_covered_tram_attr
@@store_tram_attr_loop:
        mov     cx, BS_MENU_WIDTH
        rep movsw
        add     si, 0A0h - 2 * BS_MENU_WIDTH
        cmp     si, (0A0h * BS_MENU_HEIGHT)
        jne     @@store_tram_attr_loop

        pop     di si ds
        assume  ds:cseg
        ret
endp store_covered_tram

; --------------------------------------------------------------------------
; Function: resstore_covered_tram
; Description: Restore the TRAM space (text and attribute) covered by the
;              backspace menu from data saved by store_covered_tram.
; Input/Output: Nothing
; --------------------------------------------------------------------------
proc restore_covered_tram near
        push    di si

        mov     ax, TRAM_SEG
        mov     es, ax
        xor     di, di
        mov     si, (offset bs_covered_tram)
@@restore_tram_loop:
        mov     cx, BS_MENU_WIDTH
        rep movsw
        add     di, 0A0h - (2 * BS_MENU_WIDTH)
        cmp     di, (0A0h * BS_MENU_HEIGHT)
        jne     @@restore_tram_loop
        mov     ax, TRAM_ATTR_SEG
        mov     es, ax
        xor     di, di
        mov     si, offset bs_covered_tram_attr
@@restore_tram_attr_loop:
        mov     cx, BS_MENU_WIDTH
        rep movsw
        add     di, 0A0h - (2 * BS_MENU_WIDTH)
        cmp     di, (0A0h * BS_MENU_HEIGHT)
        jne     @@restore_tram_attr_loop

        pop     si di
        ret
endp restore_covered_tram

; --------------------------------------------------------------------------
; Function: resstore_covered_tram
; Description: Restore the TRAM space (text and attribute) covered by the
;              backspace menu from data saved by store_covered_tram.
; Input/Output: Nothing
; --------------------------------------------------------------------------
proc show_bs_menu near
        cmp     [byte ptr bs_state + 1], 0
        je      @@return

        push    TEXT_WHITE BS_MENU_HEIGHT BS_MENU_WIDTH 0 0
        call    print_frame
        add     sp, 10

        mov     dx, 1
@@main_loop:
        mov     bx, offset fx_state - 1
        add     bx, dx
        add     bx, dx
        mov     cx, TEXT_WHITE
        test    [byte ptr bx], 1
        jz      @@set_text_white
        mov     cx, TEXT_GREEN
@@set_text_white:
        mov     bx, offset fx_text - 2
        add     bx, dx
        add     bx, dx
        push    dx
        push    cx dx 1 ds [word ptr bx]
        call    print_str
        add     sp, 10
        pop     dx
        inc     dx
        cmp     dx, FX_COUNT + 1
        jne     @@main_loop
@@return:
        ret
endp show_bs_menu

; --------------------------------------------------------------------------
; Function: show_practise_menu
; Description: Show the practise menu and get its input. Won't return after a
;              'Z' key is pressed.
; Input/Output: Nothing
; --------------------------------------------------------------------------
proc show_practise_menu near
        push    (offset practise_menu_window)
        call    init_window
        add     sp, 2

        ; Draw the background shadow
        movzx   ax, [byte ptr practise_menu_window.height]
        shl     ax, 4
        push    ax
        movzx   ax, [byte ptr practise_menu_window.width]
        push    ax
        movzx   ax, [byte ptr practise_menu_window.top_left_y]
        shl     al, 4
        push    ax
        movzx   ax, [byte ptr practise_menu_window.top_left_x]
        push    ax
        call    draw_background_shadow
        add     sp, 8

        mov     [word ptr prac_menu_state], 1
        mov     [byte ptr arrow_state], 0

        push    (offset playing_mode_slider) 0FFFFh
        push    (offset practise_menu_window)
        call    window_insert_component                         ; delayed sp+6
        push    (offset section_slider) (offset playing_mode_slider)
        push    (offset practise_menu_window)
        call    window_insert_component                         ; delayed sp+6
        push    (offset stage_slider) (offset section_slider)
        push    (offset practise_menu_window)
        call    window_insert_component                         ; delayed sp+6
        push    (offset life_slider) (offset stage_slider)
        push    (offset practise_menu_window)
        call    window_insert_component                         ; delayed sp+6
        add     sp, 24                                          ; sp+24
        push    (offset bomb_slider) (offset life_slider)
        push    (offset practise_menu_window)
        call    window_insert_component                         ; delayed sp+6
        push    (offset piv_slider) (offset bomb_slider)
        push    (offset practise_menu_window)
        call    window_insert_component                         ; delayed sp+6
        push    (offset rank_slider) (offset piv_slider)
        push    (offset practise_menu_window)
        call    window_insert_component                         ; delayed sp+6
        push    (offset lock_rank) (offset rank_slider)
        push    (offset practise_menu_window)
        call    window_insert_component                         ; delayed sp+6
        add     sp, 24                                          ; sp+24

        cmp     [byte ptr first_time_showing_prac_menu], 1
        je      @@skip_setting_do_link_only
        mov     [byte ptr do_link_only], 1
@@skip_setting_do_link_only:
        mov     [byte ptr first_time_showing_prac_menu], 0
        call    update_prac_window_components_from_its_values
        push    offset practise_menu_window
        call    draw_window
        add     sp, 2

@@wait_for_z_pressed_loop:
        xor     ax, ax
@@stall:                        ; stall for a while between two checks of memory
        inc     ax
        test    ax, 100h
        jnz     @@stall
        cmp     [word ptr prac_menu_state], 1
        je      @@wait_for_z_pressed_loop

        ret
endp show_practise_menu

; ============================================================================
;                                PRACTISE MENU UI
; ============================================================================
include "..\src\tui\tsrtuidt.asm"
include "..\src\tui\tsrtui.asm"

practise_menu_window    ui_window {     \
        top_left_x              = 38,   \
        top_left_y              = 6,    \
        width                   = 40,   \
        height                  = 19,   \
        default_slider_width    = 24    \
}

playing_mode_original_str       db 'Original', 0
playing_mode_custom_str         db 'Custom', 0
proc playing_mode_text_func near
arg @@in_lo:word, @@in_hi:word
        mov     ax, offset playing_mode_custom_str
        cmp     [@@in_lo], 0
        jne     @@skip_set_playing_mode_original
        mov     ax, offset playing_mode_original_str
@@skip_set_playing_mode_original:
        ret
endp playing_mode_text_func
playing_mode_label      db 'Mode', 0
playing_mode_slider     ui_slider {                             \
        value           = 0,                                    \
        min_value       = 0,                                    \
        max_value       = 1,                                    \
        label_off       = offset playing_mode_label,            \
        text_func_off   = offset cseg:playing_mode_text_func,   \
        window_off      = offset practise_menu_window           \
}
; TODO: Maybe compress this a little bit.
section_str_arr                 dw \
        (offset section_str_1_5), \
        (offset section_str_makai_6_10), (offset section_str_jigoku_6_10), \
        (offset section_str_makai_11_15), (offset section_str_jigoku_11_15), \
        (offset section_str_makai_16_20), (offset section_str_jigoku_16_20)
section_str_1_5                 db '1-5', 0
section_str_makai_6_10          db ' Makai 6-10', 0
section_str_jigoku_6_10         db 'Jigoku 6-10', 0
section_str_makai_11_15         db ' Makai 11-15', 0
section_str_jigoku_11_15        db 'Jigoku 11-15', 0
section_str_makai_16_20         db ' Makai 16-20', 0
section_str_jigoku_16_20        db 'Jigoku 16-20', 0
proc section_text_func near
arg @@in_lo:word, @@in_hi:word
        mov     bx, [@@in_lo]
        add     bx, bx
        mov     ax, [bx + (offset section_str_arr)]
        ret
endp section_text_func
section_label   db 'Section', 0
section_slider  ui_slider {                                     \
        value           = 0,                                    \
        min_value       = 0,                                    \
        max_value       = 6,                                    \
        label_off       = offset section_label,                 \
        text_func_off   = offset cseg:section_text_func,        \
        window_off      = offset practise_menu_window           \
}
real_stage      db 0
proc stage_text_func near
arg @@in_lo:word, @@in_hi:word
        ; Real stage number = (Route slider value + 1) / 2 * 5 + display value
        mov     ax, [word ptr section_slider.value]
        inc     ax
        sar     ax, 1
        imul    ax, 5
        add     ax, [@@in_lo]
        mov     [real_stage], al
        push    0 ax
        call    dword_to_dec
        add     sp, 4
        ret
endp stage_text_func
stage_slider_label      db 'Stage', 0
stage_slider    ui_slider {                             \
        value           = 1,                            \
        min_value       = 1,                            \
        max_value       = 5,                            \
        label_off       = offset stage_slider_label,    \
        text_func_off   = offset cseg:stage_text_func,  \
        window_off      = offset practise_menu_window   \
}
life_slider_label       db 'Life', 0
life_slider     ui_slider {                             \
        value           = 6,                            \
        min_value       = 0,                            \
        max_value       = 6,                            \
        label_off       = offset life_slider_label,     \
        text_func_off   = offset cseg:dword_to_dec,     \
        window_off      = offset practise_menu_window   \
}
bomb_slider_label       db 'Bomb', 0
bomb_slider     ui_slider {                             \
        value           = 5,                            \
        min_value       = 0,                            \
        max_value       = 5,                            \
        label_off       = offset bomb_slider_label,     \
        text_func_off   = offset cseg:dword_to_dec,     \
        window_off      = offset practise_menu_window   \
}
proc piv_param_to_raw near
arg @@input:word
        mov     bx, [@@input]
        cmp     bl, 15
        jne     @@not_65530
        mov     ax, 65530
        jmp     @@return
@@not_65530:
        mov     ax, 1000
        cmp     bl, 10
        jb      @@skip_tweaking_for_10k_or_above
        mov     ax, 10000
        sub     bl, 9
@@skip_tweaking_for_10k_or_above:
        imul    bx
@@return:
        ret
endp piv_param_to_raw
proc piv_text_func near
arg @@in_lo:word, @@in_hi:word
        push    [@@in_lo]
        call    piv_param_to_raw        ; delayed sp+2
        push    0 ax
        call    dword_to_dec            ; delayed sp+4
        add     sp, 6                   ; sp+6
        ret
endp piv_text_func
piv_slider_label        db 'PIV', 0
piv_slider     ui_slider {                              \
        value           = 1,                            \
        min_value       = 1,                            \
        max_value       = 15,                           \
        label_off       = offset piv_slider_label,      \
        text_func_off   = offset cseg:piv_text_func,    \
        window_off      = offset practise_menu_window   \
}
rank_slider_label       db 'Rank', 0
rank_slider     ui_slider {                             \
        value           = 20,                           \
        min_value       = -15,                          \
        max_value       = 20,                           \
        label_off       = offset rank_slider_label,     \
        text_func_off   = offset cseg:dword_to_dec,     \
        window_off      = offset practise_menu_window   \
}
lock_rank_label         db 'Lock Rank', 0
lock_rank       ui_tickbox {                            \
        label_off       = offset lock_rank_label,       \
        window_off      = offset practise_menu_window   \
}
form_slider_label       db 'Form', 0
phase_slider_label      db 'Phase', 0
phase_slider    ui_slider {                             \
        value           = 1,                            \
        min_value       = 1,                            \
        max_value       = 2,                            \
        label_off       = offset phase_slider_label,    \
        text_func_off   = offset cseg:dword_to_dec,     \
        window_off      = offset practise_menu_window   \
}
sariel_regular_phase_text       db 'Regular', 0
sariel_hidden_phase_text        db 'Hidden', 0
proc sariel_phase_text_func near
arg @@in_lo:word, @@in_hi:word
        mov     ax, (offset sariel_regular_phase_text)
        cmp     [word ptr @@in_lo], 2
        jne     @@skip_set_hidden
        mov     ax, (offset sariel_hidden_phase_text)
@@skip_set_hidden:
        ret
endp sariel_phase_text_func
sariel_phase_slider     ui_slider {                             \
        value           = 1,                                    \
        min_value       = 1,                                    \
        max_value       = 2,                                    \
        label_off       = offset phase_slider_label,            \
        text_func_off   = offset cseg:sariel_phase_text_func,   \
        window_off      = offset practise_menu_window           \
}
hp_slider_label         db 'HP', 0
hp_slider       ui_slider {                             \
        value           = 1,                            \
        min_value       = 1,                            \
        max_value       = 2,                            \
        label_off       = offset hp_slider_label,       \
        text_func_off   = offset cseg:dword_to_dec,     \
        window_off      = offset practise_menu_window   \
}
skip_opening_label      db 'Skip Opening Animation', 0
skip_opening    ui_tickbox {                            \
        value           = 1,                            \
        label_off       = offset skip_opening_label,    \
        window_off      = offset practise_menu_window   \
}
lock_form_label         db 'Lock Form', 0
lock_form       ui_tickbox {                            \
        label_off       = offset lock_form_label,       \
        window_off      = offset practise_menu_window   \
}

;                          Cannot pass this line -> |
; longest_attack_str    db '123456789012345678901234'
vanilla_attack          db 'Vanilla', 0
p2_attack_shingyoku_1   db 'Chasing', 0
p2_attack_shingyoku_2   db 'Random downwards', 0
p2_attack_shingyoku_3   db 'Crossing', 0
p2_attack_shingyoku_4   db 'Random sling', 0
p1_attack_elis_1        db 'Lasers', 0
p1_attack_elis_2        db 'Missles', 0
p1_attack_elis_3        db 'Pellets', 0
p1_attack_elis_4        db 'Teleport', 0
p2_attack_elis_1        db 'Rings', 0
p2_attack_elis_2        db 'Pellets from spheres', 0
p2_attack_elis_3        db 'Pellets from rifts', 0
p2_attack_elis_4        db 'Teleport', 0
p3b_attack_elis_1       db '5-way', 0   ; aiming for E/N/H, downward for L
p3b_attack_elis_2       db '2-way aiming', 0
p3b_attack_elis_3       db 'Rain', 0
p3b_attack_elis_4       db '2,3-way aiming', 0
p3g_attack_elis_1       db 'Symmetric', 0
p3g_attack_elis_2       db 'Rain', 0
p3g_attack_elis_3       db 'Aiming', 0
f1_attack_sariel_1      db 'Lasers', 0
f1_attack_sariel_2      db 'Pellets from vortices', 0
f1_attack_sariel_3      db 'Pellets from birds', 0
f2_attack_sariel_1      db 'Aiming bombs', 0
f2_attack_sariel_2      db 'Aiming pellets', 0
f3_attack_sariel_1      db 'Lasers', 0
f3_attack_sariel_2      db 'Rain & Lasers', 0
f3_attack_sariel_3      db 'Spiral', 0
f4_attack_sariel_1      db 'Pellets from birds', 0
f4_attack_sariel_2      db 'Spread', 0
f4_attack_sariel_3      db 'Rain', 0
p1_attack_mima_1        db 'Aimed pellets', 0
p1_attack_mima_2        db 'Aimed missles', 0
p1_attack_mima_3        db 'Static', 0
p1_attack_mima_4        db 'Chasing pellets', 0
p2_attack_mima_1        db 'Pillars', 0
p2_attack_mima_2        db 'Missles', 0
p2_attack_mima_3        db 'Slow spray', 0
p2_attack_mima_4        db 'Lasers', 0
p4_attack_kikuri_1      db 'Spiral', 0
p4_attack_kikuri_2      db 'Aiming lasers', 0
p4_attack_kikuri_3      db 'Rain', 0
p4_attack_kikuri_4      db 'Vertical lasers', 0
; P1 uses Attack 1~3, P2 uses 4~7, P3 uses 8~10, P4 uses them all
attack_kongara_1        db 'Crossing diamonds & rain', 0
attack_kongara_2        db 'Symmetric', 0
attack_kongara_3        db '2 snakes & spread', 0
attack_kongara_4        db 'Aiming rows', 0
attack_kongara_5        db 'Aiming spray', 0
attack_kongara_6        db '4 snakes', 0
attack_kongara_7        db 'Rain from the edges', 0
attack_kongara_8        db 'Rain from slash', 0
attack_kongara_9        db 'Lasers & 3-way', 0
attack_kongara_10       db 'Triangular slash', 0
attack_kongara_11       db 'Semicircle rain', 0
attack_kongara_12       db 'Aiming slash', 0
p1_cur_first_attack_str dw (offset p1_attack_elis_1)
p2_cur_first_attack_str dw (offset p2_attack_shingyoku_1)
p3_cur_first_attack_str dw (offset p3b_attack_elis_1)
p4_cur_first_attack_str dw (offset p3g_attack_elis_1)
; Returns 'Vanilla' if [@@val] is 0, the ([@@val]-1)-th string starting from
; @@first_str otherwise.
proc attack_text_func near
arg @@val:word, @@first_str:word
local @@last_str:word, @@remain:word
        push    si

        cmp     [byte ptr @@val], 0
        jne     @@not_0
        mov     ax, (offset vanilla_attack)
        jmp     @@return
@@not_0:
        mov     si, [@@first_str]
        mov     ax, [@@val]
        mov     [@@remain], ax
@@main_loop:
        mov     [@@last_str], si
        dec     [word ptr @@remain]
        cmp     [word ptr @@remain], 0
        jne     @@not_found_yet
        mov     ax, [@@last_str]
        jmp     @@return
@@not_found_yet:
        push    ds si
        call    string_length
        add     sp, 4
        add     si, ax
        inc     si
        jmp     @@main_loop

@@return:
        pop     si
        ret
endp attack_text_func
proc p1_text_func near
arg @@in_lo:word, @@in_hi:word
        push    [word ptr p1_cur_first_attack_str] [word ptr @@in_lo]
        call    attack_text_func
        add     sp, 4
        ret
endp p1_text_func
proc p2_text_func near
arg @@in_lo:word, @@in_hi:word
        push    [word ptr p2_cur_first_attack_str] [word ptr @@in_lo]
        call    attack_text_func
        add     sp, 4
        ret
endp p2_text_func
proc p3_text_func near
arg @@in_lo:word, @@in_hi:word
        push    [word ptr p3_cur_first_attack_str] [word ptr @@in_lo]
        call    attack_text_func
        add     sp, 4
        ret
endp p3_text_func
proc p4_text_func near
arg @@in_lo:word, @@in_hi:word
        push    [word ptr p4_cur_first_attack_str] [word ptr @@in_lo]
        call    attack_text_func
        add     sp, 4
        ret
endp p4_text_func
p1_attack_label         db 'P1 Atk', 0
form_1_attack_label     db 'F1 Atk', 0
p1_attack       ui_slider {                             \
        label_off       = offset p1_attack_label,       \
        text_func_off   = offset cseg:p1_text_func,     \
        window_off      = offset practise_menu_window   \
}
p2_attack_label         db 'P2 Atk', 0
form_2_attack_label     db 'F2 Atk', 0
p2_attack       ui_slider  {                            \
        label_off       = offset p2_attack_label,       \
        text_func_off   = offset cseg:p2_text_func,     \
        window_off      = offset practise_menu_window   \
}
p3_attack_label         db 'P3 Atk', 0
p3_bat_attack_label     db 'P3 (bat)', 0
form_3_attack_label     db 'F3 Atk', 0
p3_attack       ui_slider  {                            \
        label_off       = offset p3_attack_label,       \
        text_func_off   = offset cseg:p3_text_func,     \
        window_off      = offset practise_menu_window   \
}
p4_attack_label         db 'P4 Atk', 0
p3_girl_attack_label    db 'P3 (girl)', 0
form_4_attack_label     db 'F4 Atk', 0
p4_attack       ui_slider  {                            \
        label_off       = offset p4_attack_label,       \
        text_func_off   = offset cseg:p4_text_func,     \
        window_off      = offset practise_menu_window   \
}

; Initialize the component linked list of a window object, then print it onto
; the screen.
; Argument 1: The offset of the window object
proc init_window near
arg @@window_off:word
        ; Initialize the component linked list
        mov     bx, [@@window_off]
        xor     ax, ax
        dec     ax
        mov     [bx + ui_window.first_component_off], ax
        mov     [bx + ui_window.tail_component_off], ax
        mov     [bx + ui_window.cur_component_off], ax

        ; Print the frame onto the screen
        push    TEXT_WHITE
        movzx   ax, [byte ptr bx + ui_window.height]
        push    ax
        mov     al, [bx + ui_window.width]
        push    ax
        mov     al, [bx + ui_window.top_left_y]
        push    ax
        mov     al, [bx + ui_window.top_left_x]
        push    ax
        call    print_frame
        add     sp, 10
        ret
endp init_window

struc int18_47_argument_block_t
        3plane_drawing_mode     db 00h
        unused_1                db ?
        1plane_drawing_mode     db 00h
        rect_type               db ?
        unused_2                db 4 dup (?)
        start_x_coord           dw ?
        start_y_coord           dw ?
        unused_3                db 10 dup (?)
        end_x_coord             dw ?
        end_y_coord             dw ?
        line_style              dw 0FFFFh
        unused_4                db 6 dup (?)
        graphic_type            db 1
        working_area            db 20h dup (?)
ends int18_47_argument_block_t

int18_47_argument_block int18_47_argument_block_t {}

struc dos_parameter_list_t
        ax_val          dw 0
        bx_val          dw 0
        cx_val          dw 0
        dx_val          dw 0
        si_val          dw 0
        di_val          dw 0
        ds_val          dw 0
        es_val          dw 0
        reserved        dw 0
        computer_id     dw 0
        process_id      dw 0
ends dos_parameter_list_t
dos_parameter_list dos_parameter_list_t {}

; ------------------------------ Helper functions ----------------------------

; For some reason, Turbo Assembler refuses to take the following path as a
; relative path to the include path specified in the command option, so we'll
; have to make it relative to the build path.
include "..\src\asmutils\strcmpnc.asm"
include "..\src\asmutils\sprnthex.asm"
include "..\src\asmutils\tramprnt.asm"
include "..\src\asmutils\memcpy.asm"
include "..\src\asmutils\prntfrme.asm"
include "..\src\asmutils\strlen.asm"

label end_of_resident byte
; ===========================================================================
;                            NON-RESIDENT PART
; ===========================================================================

dos_version_low_message         db 'The version of DOS is too low. DOS 3+ is ',\
                                   'required.', 13, 10, '$'
successfully_installed          db 'Successfully installed thprac98.', 13, 10, \
                                   '$'
failed_to_install               db 'Failed to install thprac98: ', 13, 10, '$'
cannot_get_cef                  db 'Cannot get the address of Critical ', \
                                   'Error Flag. Error Code: '
cannot_get_cef_num              db '??h.', 13, 10, '$'
cannot_get_mux_id               db 'Cannot register in INT 2Fh.', 13, 10, '$'
already_installed               db 'Thprac98 has already been installed. ', \
                                   13, 10, '$'
failed_to_uninstall             db 'Failed to uninstall thprac98: ', 13, 10, '$'
successfully_uninstalled        db 'Successfully uninstalled thprac98.', 13, \
                                   10, '$'
not_installed                   db "Thprac98 hasn't been installed. ", 13, 10, \
                                   '$'
int_vector_hooked               db 'INT '
int_vector_hooked_num           db '??h is hooked by someone else.', 13, 10, '$'
cannot_find_mcb                 db "Can't find the MCB of the previous TSR ", \
                                   "in the MCB chain.", 13, 10, '$'
unknown_parameter               db 'Unknown paramter.', 13, 10, '$'
memory_used                     db 13, 10, 'Memory used: $'
memory_used_num_buffer          db 11 dup ('?')
memory_used2                    db ' bytes.', 13, 10, '$'

patch_cs_positions      dw 0FFFFh

COMMAND_PARAM_LEN_OFFSET        = 80h
COMMAND_PARAM_OFFSET            = 81h

include 'hookint.asm'   ; Hook Interrupts

; --------------------------------------------------------------------------
; Function: print_memory_used
; Description: Print the ammount of memory used by the TSR.
; Input/Output: Nothing
; --------------------------------------------------------------------------
proc print_memory_used near
        push    di

        ; Print "Memory used: "
        mov     ah, 09h
        mov     dx, (offset memory_used)
        int     21h

        ; DX:AX = ceil((offset end_of_resident + 0x100) / 16) * 16
        mov     ax, (offset end_of_resident + 10Fh)
        and     al, 0F0h
        xor     dx, dx

        ; Print DX:AX as decimal into the string. We want to make sure that
        ; DS:DI is a '$'-ended ASCII string reading as "xxx bytes.".
        mov     di, (offset memory_used2 - 1)
        test    ax, ax
        jnz     @@not_zero
        mov     [byte ptr di], '0'
        jmp     @@end_of_printing_dec
@@not_zero:
        mov     cx, 10
@@decimal_expand_loop:
        idiv    cx
        mov     [byte ptr di], dl
        add     [byte ptr di], '0'
        dec     di
        xor     dx, dx
        test    ax, ax
        jnz     @@decimal_expand_loop
@@end_of_printing_dec:
        inc     di

        ; Print "xxx bytes."
        mov     dx, di
        mov     ah, 09h
        int     21h

        pop     di
        ret
endp print_memory_used

; --------------------------------------------------------------------------
; Function: my_main
; Description: Our main function. We need this to use the local variables.
; Input:  Nothing
; Output: The value of AX:
;               00h: Success
;               1Xh: Installation failure
;                       11h: Cannot register in INT 2Fh
;                       12h: Thprac98 has already been installed
;                       13h: Cannot get the Critical Error Flag
;               2Xh: Uninstallation failure
;                       21h: Some interrupt has been hooked by someone else,
;                            cannot uninstall
;                       22h: Thprac98 hasn't been installed
;                       23h: Can't find the MCB of the previous TSR in the
;                            MCB chain
;               F1h: DOS version <3
;               FFh: Unknown parameter
;         The value of DX:
;               00h: Perform INT 21h/4Ch to exit (with an errorlevel of AX)
;               01h: Perform INT 21h/3100h to terminate and stay resident
; --------------------------------------------------------------------------
proc my_main near
local @@told_to_uninstall:byte, @@int_no_hooked:word
        ; Check if we're using DOS 3+
        mov     ah, 30h
        int     21h
        cmp     al, 3
        jae     @@using_dos_3_plus
        mov     dx, offset dos_version_low_message
        mov     ah, 09h
        int     21h
        mov     ax, 0F1h
        jmp     @@return
@@using_dos_3_plus:

        ; Check the parameter
        mov     [@@told_to_uninstall], 0
        mov     al, [cs:COMMAND_PARAM_LEN_OFFSET]
        test    al, al
        jz      @@end_of_parameter_check        ; param == "": to install
        mov     [@@told_to_uninstall], 1
        cmp     [byte ptr cs:COMMAND_PARAM_OFFSET + 1], '/'
        jne     @@unknown_parameter
        cmp     [byte ptr cs:COMMAND_PARAM_OFFSET + 2], 'U'
        je      @@end_of_parameter_check
        cmp     [byte ptr cs:COMMAND_PARAM_OFFSET + 2], 'u'
        je      @@end_of_parameter_check
@@unknown_parameter:  ; param[1] != '/' || (param[2] != 'U' && param[2] != 'u')
        mov     dx, offset unknown_parameter
        mov     ah, 09h
        int     21h
        mov     ax, 0FFh
        jmp     @@return
@@end_of_parameter_check:

        cmp     [@@told_to_uninstall], 1
        je      @@uninstall

        ; ----------- Install the TSR -----------

        ; Save the current segment
        mov     [stored_cseg], cs

        ; Get the address of two flags for DOS calls in TSR
        mov     ah, 34h
        int     21h             ; Get InDOS flag address in ES:BX
        mov     [word ptr indos_flag_addr], bx
        mov     [word ptr indos_flag_addr + 2], es
        push    ds              ; Save DS (used in INT 21h/5D06h to return)
        mov     ax, 5D06h
        int     21h             ; Get Critical Error Flag address in DS:SI
        jnc     @@successfully_get_critical_error_flag_addr
        pop     ds              ; Restore DS (branch 1)
        push    ax (offset cannot_get_cef_num)
        call    sprint_byte
        add     sp, 4
        mov     dx, offset failed_to_install
        mov     ah, 09h
        int     21h
        mov     dx, offset cannot_get_cef
        mov     ah, 09h
        int     21h
        mov     ax, 13h
        jmp     @@return
@@successfully_get_critical_error_flag_addr:
        mov     [word ptr cs:critical_error_flag_addr], si
        mov     [word ptr cs:critical_error_flag_addr + 2], ds
        pop     ds              ; Restore DS (branch 2)

        ; Set up some injected code that can only be determined in the runtime
        mov     bx, (offset patch_cs_positions)
@@set_cs_loop:
        cmp     [word ptr bx], 0FFFFh
        je      @@skip_set_cs_loop
        mov     si, [bx]
        mov     [si], cs
        add     bx, 2
        jmp     @@set_cs_loop
@@skip_set_cs_loop:

        ; Initialize the Keyboard BIOS
        mov     ah, 03h
        int     18h

        ; Hook the interrupts, and print an error message if an error occurs
        call    hook_interrupts
        test    ax, ax
        jz      @@hook_interrupt_success
        push    ax
        mov     dx, offset failed_to_install
        mov     ah, 09h
        int     21h
        pop     ax
        test    ax, 01h
        jne     @@skip_printing_cannot_get_mux_id
        push    ax
        mov     dx, offset cannot_get_mux_id
        mov     ah, 09h
        int     21h
        pop     ax
@@skip_printing_cannot_get_mux_id:
        test    ax, 02h
        jne     @@skip_printing_already_installed
        push    ax
        mov     dx, offset already_installed
        mov     ah, 09h
        int     21h
        pop     ax
@@skip_printing_already_installed:
        jmp     @@return
@@hook_interrupt_success:

        ; Release the environment block. We assume the INT 21h/49h call always
        ; success, since the environment MCB will always on the chain, if our
        ; .COM file is loaded by DOS.
        mov     ax, [es:ENV_SEG_OFF]
        mov     es, ax
        mov     ah, 49h
        int     21h

        ; Print 'Successfully installed'
        mov     dx, (offset successfully_installed)
        mov     ah, 09h
        int     21h

        ; Print 'Memory used: xxx byte'
        call    print_memory_used

        jmp     @@terminate_and_stay_resident

@@uninstall:
        ; ---------- Uninstall the TSR ----------

        call    uninstall_previous_tsr
        mov     [@@int_no_hooked], dx
        test    ax, ax
        jz      @@uninstall_previous_tsr_success
        push    ax
        mov     dx, offset failed_to_uninstall
        mov     ah, 09h
        int     21h
        pop     ax
        cmp     ax, 01h
        jne     @@skip_printing_int_vector_hooked
        push    ax
        push    [@@int_no_hooked] (offset int_vector_hooked_num)
        call    sprint_byte
        add     sp, 4
        mov     dx, offset int_vector_hooked
        mov     ah, 09h
        int     21h
        pop     ax
@@skip_printing_int_vector_hooked:
        cmp     ax, 02h
        jne     @@skip_printing_not_installed
        push    ax
        mov     dx, offset not_installed
        mov     ah, 09h
        int     21h
        pop     ax
@@skip_printing_not_installed:
        cmp     ax, 03h
        jne     @@skip_printing_cannot_find_mcb
        push    ax
        mov     dx, offset cannot_find_mcb
        mov     ah, 09h
        int     21h
        pop     ax
@@skip_printing_cannot_find_mcb:
        jmp     @@return
@@uninstall_previous_tsr_success:

        ; Print 'Successfully uninstalled'
        mov     dx, (offset successfully_uninstalled)
        mov     ah, 09h
        int     21h
        jmp     @@return_0

@@terminate_and_stay_resident:
        mov     dx, 01h
        jmp     @@return
@@return_0:
        xor     dx, dx
@@return:
        ret
endp my_main

; Return value:
real_start:
        call    my_main
        test    dx, dx
        jz      @@return_with_int21_4c

        ; Terminate and stay resident. The parameter to INT 21h/3100h (via DX)
        ; is the numbers of paragraph to stay resident. Adding the 100h bytes
        ; of PSP, we have DX = ceil(((offset end_of_resident) + 100h) / 16.0).
        mov     dx, offset end_of_resident + 10Fh
        shr     dx, 4
        mov     ax, 3100h
        int     21h

@@return_with_int21_4c:
        mov     ah, 4Ch
        int     21h
ends cseg
end start