#include "SDLKeyBridge.h"
#include "Ren2iOSEntryBridge.h"
#include <string.h>

#if REN2IOS_SDL_MAJOR == 3
#include <SDL3/SDL.h>

static Uint32 ren2ios_active_window_id(void) {
    SDL_Window *win = SDL_GetKeyboardFocus();
    if (win) {
        return SDL_GetWindowID(win);
    }
    int count = 0;
    SDL_Window **wins = SDL_GetWindows(&count);
    Uint32 wid = 0;
    if (wins && count > 0 && wins[0]) {
        wid = SDL_GetWindowID(wins[0]);
    }
    if (wins) {
        SDL_free(wins);
    }
    return wid;
}

void ren2ios_sdl_send_key(int scancode, int keycode, int modifiers, int is_down) {
    SDL_Event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = is_down ? SDL_EVENT_KEY_DOWN : SDL_EVENT_KEY_UP;
    ev.key.type = ev.type;
    ev.key.windowID = ren2ios_active_window_id();
    ev.key.scancode = (SDL_Scancode)scancode;
    ev.key.key = (SDL_Keycode)keycode;
    ev.key.mod = (SDL_Keymod)modifiers;
    ev.key.down = is_down ? true : false;
    ev.key.repeat = false;
    SDL_PushEvent(&ev);
}

static SDL_Window *ren2ios_primary_window(void) {
    SDL_Window *win = SDL_GetKeyboardFocus();
    if (win) {
        return win;
    }
    int count = 0;
    SDL_Window **wins = SDL_GetWindows(&count);
    SDL_Window *first = (wins && count > 0) ? wins[0] : NULL;
    if (wins) {
        SDL_free(wins);
    }
    return first;
}

void ren2ios_sdl_show_system_keyboard(void) {
    ren2ios_ensure_game_window_key();
    ren2ios_set_keyboard_suppressed(0);
    SDL_Window *win = ren2ios_primary_window();
    if (!win) {
        return;
    }
    if (SDL_TextInputActive(win)) {
        // Clear any stale active state (e.g., if iOS keyboard was dismissed externally) so StartTextInput actually focuses UITextField.
        SDL_StopTextInput(win);
    }
    SDL_StartTextInput(win);
}

void ren2ios_sdl_hide_system_keyboard(void) {
    ren2ios_set_host_dismissing(1);
    ren2ios_set_keyboard_suppressed(1);
    SDL_Window *win = SDL_GetKeyboardFocus();
    if (win) {
        SDL_StopTextInput(win);
    }
    int count = 0;
    SDL_Window **wins = SDL_GetWindows(&count);
    if (wins) {
        for (int i = 0; i < count; ++i) {
            if (wins[i]) {
                SDL_StopTextInput(wins[i]);
            }
        }
        SDL_free(wins);
    }
    ren2ios_force_end_editing();
    ren2ios_set_host_dismissing(0);
}

int ren2ios_sdl_is_system_keyboard_active(void) {
    SDL_Window *win = SDL_GetKeyboardFocus();
    if (win && SDL_TextInputActive(win)) {
        return 1;
    }
    int count = 0;
    SDL_Window **wins = SDL_GetWindows(&count);
    int active = 0;
    if (wins) {
        for (int i = 0; i < count; ++i) {
            if (wins[i] && SDL_TextInputActive(wins[i])) {
                active = 1;
                break;
            }
        }
        SDL_free(wins);
    }
    return active;
}

#else
#include <SDL.h>

static Uint32 ren2ios_active_window_id(void) {
    SDL_Window *win = SDL_GetKeyboardFocus();
    return win ? SDL_GetWindowID(win) : 0;
}

void ren2ios_sdl_send_key(int scancode, int keycode, int modifiers, int is_down) {
    SDL_Event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = is_down ? SDL_KEYDOWN : SDL_KEYUP;
    ev.key.type = ev.type;
    ev.key.windowID = ren2ios_active_window_id();
    ev.key.state = is_down ? SDL_PRESSED : SDL_RELEASED;
    ev.key.repeat = 0;
    ev.key.keysym.scancode = (SDL_Scancode)scancode;
    ev.key.keysym.sym = (SDL_Keycode)keycode;
    ev.key.keysym.mod = (Uint16)modifiers;
    SDL_PushEvent(&ev);
}

void ren2ios_sdl_show_system_keyboard(void) {
    ren2ios_ensure_game_window_key();
    ren2ios_set_keyboard_suppressed(0);
    if (SDL_IsTextInputActive()) {
        SDL_StopTextInput();
    }
    SDL_StartTextInput();
}

void ren2ios_sdl_hide_system_keyboard(void) {
    ren2ios_set_host_dismissing(1);
    ren2ios_set_keyboard_suppressed(1);
    SDL_StopTextInput();
    ren2ios_force_end_editing();
    ren2ios_set_host_dismissing(0);
}

int ren2ios_sdl_is_system_keyboard_active(void) {
    return SDL_IsTextInputActive() ? 1 : 0;
}

#endif
