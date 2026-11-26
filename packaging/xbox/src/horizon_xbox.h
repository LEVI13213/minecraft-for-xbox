// The C ABI of the Rust staticlib `horizon_xbox` (crates/horizon-client/src/xbox_main.rs).
// Keep every signature and the struct layout in step with that file.
#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Mirrors `XboxGamepadReading` (game/xbox_input.rs), #[repr(C)].
//
// `buttons` uses Horizon's own bit order (1 << Button):
//   A=0 B=1 X=2 Y=3, LB=4 RB=5, (6 and 7 stay clear: the triggers are analog),
//   View=8 Menu=9, left stick click=10, right stick click=11,
//   D-pad up=12 down=13 left=14 right=15.
// Sticks run -1..1 with +1 up; triggers 0..1.
typedef struct HorizonXboxGamepadReading {
    uint8_t connected;
    uint8_t pad[3];
    uint32_t buttons;
    float left_x;
    float left_y;
    float right_x;
    float right_y;
    float left_trigger;
    float right_trigger;
} HorizonXboxGamepadReading;

// Motors 0..1: left (low frequency), right (high frequency), left trigger, right trigger.
typedef void (*HorizonXboxRumbleCallback)(float, float, float, float);

void horizon_xbox_init_window(void* core_window, uint32_t width, uint32_t height, double scale_factor);
void horizon_xbox_push_resize(uint32_t width, uint32_t height, double scale_factor);
void horizon_xbox_push_focus(bool focused);
void horizon_xbox_push_suspend(void);
void horizon_xbox_push_resume(void);
void horizon_xbox_push_close(void);
void horizon_xbox_push_key(uint32_t virtual_key, bool pressed, bool repeat);
void horizon_xbox_push_char(uint32_t codepoint);
void horizon_xbox_push_pointer_move(double x, double y);
void horizon_xbox_push_pointer_button(uint8_t button, bool pressed);
void horizon_xbox_push_pointer_wheel(float delta_x, float delta_y);
void horizon_xbox_update_gamepad(HorizonXboxGamepadReading reading);
void horizon_xbox_register_rumble_cb(HorizonXboxRumbleCallback cb);
// Runs the whole game; returns when it ends. Both paths are UTF-8, the second may be empty.
void horizon_xbox_main(const char* home_utf8, const char* bundled_resources_utf8);

#ifdef __cplusplus
}
#endif
