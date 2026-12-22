#ifndef REN2IOS_VENDOR_SDL3_H
#define REN2IOS_VENDOR_SDL3_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint8_t Uint8;
typedef uint16_t Uint16;
typedef int32_t Sint32;
typedef uint32_t Uint32;
typedef uint64_t Uint64;

typedef struct SDL_Window SDL_Window;
typedef Uint32 SDL_WindowID;
typedef Uint32 SDL_KeyboardID;
typedef int SDL_Scancode;
typedef Uint32 SDL_Keycode;
typedef Uint16 SDL_Keymod;

#define SDL_EVENT_KEY_DOWN 0x300u
#define SDL_EVENT_KEY_UP   0x301u

#define SDL_KMOD_NONE   0x0000u
#define SDL_KMOD_LSHIFT 0x0001u
#define SDL_KMOD_LCTRL  0x0040u

typedef struct SDL_KeyboardEvent {
    Uint32 type;
    Uint32 reserved;
    Uint64 timestamp;
    SDL_WindowID windowID;
    SDL_KeyboardID which;
    SDL_Scancode scancode;
    SDL_Keycode key;
    SDL_Keymod mod;
    Uint16 raw;
    bool down;
    bool repeat;
} SDL_KeyboardEvent;

typedef union SDL_Event {
    Uint32 type;
    SDL_KeyboardEvent key;
    Uint8 padding[128];
} SDL_Event;

SDL_Window *SDL_GetKeyboardFocus(void);
SDL_Window **SDL_GetWindows(int *count);
SDL_WindowID SDL_GetWindowID(SDL_Window *window);
bool SDL_StartTextInput(SDL_Window *window);
bool SDL_StopTextInput(SDL_Window *window);
bool SDL_TextInputActive(SDL_Window *window);
bool SDL_ScreenKeyboardShown(SDL_Window *window);
bool SDL_PushEvent(SDL_Event *event);
void SDL_free(void *mem);

#ifdef __cplusplus
}
#endif

#endif
