// CI only: an empty stand-in for the Rust staticlib horizon_xbox.lib. It lets the `shell` job
// compile and link the C++/WinRT shell in minutes while the real Rust build is still running,
// so C++ and manifest errors show up early. Never packaged.
#include "../src/horizon_xbox.h"

void horizon_xbox_init_window(void* w, uint32_t a, uint32_t b, double c) { (void)w; (void)a; (void)b; (void)c; }
void horizon_xbox_push_resize(uint32_t a, uint32_t b, double c) { (void)a; (void)b; (void)c; }
void horizon_xbox_push_focus(bool f) { (void)f; }
void horizon_xbox_push_suspend(void) {}
void horizon_xbox_push_resume(void) {}
void horizon_xbox_push_close(void) {}
void horizon_xbox_push_key(uint32_t k, bool p, bool r) { (void)k; (void)p; (void)r; }
void horizon_xbox_push_char(uint32_t c) { (void)c; }
void horizon_xbox_push_pointer_move(double x, double y) { (void)x; (void)y; }
void horizon_xbox_push_pointer_button(uint8_t b, bool p) { (void)b; (void)p; }
void horizon_xbox_push_pointer_wheel(float x, float y) { (void)x; (void)y; }
void horizon_xbox_update_gamepad(HorizonXboxGamepadReading r) { (void)r; }
void horizon_xbox_register_rumble_cb(HorizonXboxRumbleCallback cb) { (void)cb; }
void horizon_xbox_main(const char* home, const char* res) { (void)home; (void)res; }
