/*
 * Minimal SDL2-compatible shim for the vendored NC3000 core.
 *
 * The reference emulator uses SDL2 only for GUI window titles, keyboard
 * scancodes and audio output.  Boxes drives the core through its own API
 * (matrix key injection + CopyLcdBuffer) and AVAudioEngine, so those SDL
 * entry points are replaced by no-ops here.  This keeps the core free of
 * any SDL dependency and buildable on iOS.
 *
 * This shim is part of the GPL-3.0 vendored core (see ../README.md).
 */
#ifndef NC3_SDL_SHIM_H
#define NC3_SDL_SHIM_H

#include <stdint.h>
#include <stddef.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint8_t  Uint8;
typedef int16_t  Sint16;
typedef uint16_t Uint16;
typedef int32_t  Sint32;
typedef uint32_t Uint32;

typedef struct SDL_Window SDL_Window;

/* --- audio ---------------------------------------------------------------- */
#define AUDIO_S16LSB 0x8010

typedef void (*SDL_AudioCallback)(void* userdata, Uint8* stream, int len);

typedef struct SDL_AudioSpec {
    int freq;
    Uint16 format;
    Uint8 channels;
    Uint8 silence;
    Uint16 samples;
    Uint16 padding;
    Uint32 size;
    SDL_AudioCallback callback;
    void* userdata;
} SDL_AudioSpec;

typedef Uint32 SDL_AudioDeviceID;

static inline SDL_AudioDeviceID SDL_OpenAudioDevice(const char* device, int iscapture,
                                                    const SDL_AudioSpec* desired,
                                                    SDL_AudioSpec* obtained, int allowed_changes) {
    (void)device; (void)iscapture; (void)allowed_changes;
    if (obtained && desired) *obtained = *desired;
    return 0;  /* no device: the core's audio dump / DSP callbacks still run */
}
static inline void SDL_CloseAudioDevice(SDL_AudioDeviceID dev) { (void)dev; }
static inline void SDL_PauseAudioDevice(SDL_AudioDeviceID dev, int pause_on) { (void)dev; (void)pause_on; }
static inline void SDL_LockAudioDevice(SDL_AudioDeviceID dev) { (void)dev; }
static inline void SDL_UnlockAudioDevice(SDL_AudioDeviceID dev) { (void)dev; }
static inline int  SDL_QueueAudio(SDL_AudioDeviceID dev, const void* data, Uint32 len) { (void)dev; (void)data; (void)len; return 0; }
static inline const char* SDL_GetError(void) { return "SDL shim: audio disabled"; }

/* --- misc ------------------------------------------------------------------ */
static inline Uint32 SDL_GetTicks64(void) { return 0; }
static inline Uint32 SDL_GetTicks(void) { return 0; }
static inline void SDL_StartTextInput(void) {}
static inline void SDL_StopTextInput(void) {}
static inline void SDL_SetWindowTitle(SDL_Window* window, const char* title) { (void)window; (void)title; }
#define SDL_memmem memmem
static inline void* SDL_memset(void* s, int c, size_t n) { return memset(s, c, n); }

/* --- keycodes (used only by the GUI input handlers) ------------------------ */
typedef int SDL_Keycode;
#define SDLK_UP        1
#define SDLK_DOWN      2
#define SDLK_LEFT      3
#define SDLK_RIGHT     4
#define SDLK_ESCAPE    5
#define SDLK_RETURN    6
#define SDLK_SPACE     7
#define SDLK_TAB       8
#define SDLK_BACKSPACE 9
#define SDLK_HOME      10
#define SDLK_END       11
#define SDLK_PAGEUP    12
#define SDLK_INSERT    13
#define SDLK_LCTRL     14
#define SDLK_RCTRL     15
#define SDLK_LSHIFT    16
#define SDLK_RSHIFT    17
#define SDLK_LALT      18
#define SDLK_F1        19
#define SDLK_F2        20
#define SDLK_F3        21
#define SDLK_F4        22
#define SDLK_F5        23
#define SDLK_F6        24
#define SDLK_F7        25
#define SDLK_F8        26
#define SDLK_F9        27
#define SDLK_F10       28
#define SDLK_F11       29
#define SDLK_F12       30
#define SDLK_KP_ENTER  31
#define SDLK_BACKQUOTE 32
#define SDLK_MINUS     33
#define SDLK_EQUALS    34
#define SDLK_LEFTBRACKET 35
#define SDLK_RIGHTBRACKET 36
#define SDLK_BACKSLASH 37
#define SDLK_SEMICOLON 38
#define SDLK_QUOTE     39
#define SDLK_COMMA     40
#define SDLK_PERIOD    41
#define SDLK_SLASH     42
#define SDLK_0 50
#define SDLK_1 51
#define SDLK_2 52
#define SDLK_3 53
#define SDLK_4 54
#define SDLK_5 55
#define SDLK_6 56
#define SDLK_7 57
#define SDLK_8 58
#define SDLK_9 59
#define SDLK_a 60
#define SDLK_b 61
#define SDLK_c 62
#define SDLK_d 63
#define SDLK_e 64
#define SDLK_f 65
#define SDLK_g 66
#define SDLK_h 67
#define SDLK_i 68
#define SDLK_j 69
#define SDLK_k 70
#define SDLK_l 71
#define SDLK_m 72
#define SDLK_n 73
#define SDLK_o 74
#define SDLK_p 75
#define SDLK_q 76
#define SDLK_r 77
#define SDLK_s 78
#define SDLK_t 79
#define SDLK_u 80
#define SDLK_v 81
#define SDLK_w 82
#define SDLK_x 83
#define SDLK_y 84
#define SDLK_z 85

#ifdef __cplusplus
}
#endif
#endif /* NC3_SDL_SHIM_H */
