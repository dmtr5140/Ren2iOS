#ifndef REN2IOS_SDL_KEY_BRIDGE_H
#define REN2IOS_SDL_KEY_BRIDGE_H

#ifdef __cplusplus
extern "C" {
#endif

void ren2ios_sdl_send_key(int scancode, int keycode, int modifiers, int is_down);
void ren2ios_sdl_show_system_keyboard(void);

#ifdef __cplusplus
}
#endif

#endif
