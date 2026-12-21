#ifndef REN2IOS_VENDOR_SDL2_H
#define REN2IOS_VENDOR_SDL2_H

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
typedef int SDL_Scancode;
typedef Sint32 SDL_Keycode;

#define SDL_KEYDOWN 0x300u
#define SDL_KEYUP   0x301u

#define SDL_RELEASED 0
#define SDL_PRESSED  1

#define KMOD_NONE   0x0000u
#define KMOD_LSHIFT 0x0001u
#define KMOD_LCTRL  0x0040u

typedef struct SDL_Keysym {
    SDL_Scancode scancode;
    SDL_Keycode sym;
    Uint16 mod;
    Uint32 unused;
} SDL_Keysym;

typedef struct SDL_KeyboardEvent {
    Uint32 type;
    Uint32 timestamp;
    Uint32 windowID;
    Uint8 state;
    Uint8 repeat;
    Uint8 padding2;
    Uint8 padding3;
    SDL_Keysym keysym;
} SDL_KeyboardEvent;

typedef union SDL_Event {
    Uint32 type;
    SDL_KeyboardEvent key;
    Uint8 padding[56];
} SDL_Event;

typedef int SDL_bool;

SDL_Window *SDL_GetKeyboardFocus(void);
Uint32 SDL_GetWindowID(SDL_Window *window);
void SDL_StartTextInput(void);
void SDL_StopTextInput(void);
SDL_bool SDL_IsTextInputActive(void);
int SDL_PushEvent(SDL_Event *event);

#ifdef __cplusplus
}
#endif

#endif
