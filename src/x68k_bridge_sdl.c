/* The Linux host of the C bridge: the SDL2 window, keys, joypad, mouse and sound, stdin for ARCL
 * and the POSIX file-system calls. The shared part is x68k_bridge.c.
 *
 * SDL2 has no menus, so keys and file drops stand in for the Win32 menu:
 *   F5 reset, F11 1x/2x scale, F12 or middle click capture/release the mouse, Esc quits,
 *   a disk image dropped on the window goes into FD0 (.hdf/.hds: the HDD).
 * Built with X68K_NO_SDL defined, it has no window and no sound and needs no SDL2: enough for
 * ARCL (--mcp --no-window), headless runs and the unit tests. */
#define _GNU_SOURCE
#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#include <strings.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>
#include <poll.h>
#include <dirent.h>
#include <limits.h>
#include <sys/stat.h>
#include "x68k_bridge_host.h"
#ifndef X68K_NO_SDL
#include <SDL2/SDL.h>
#endif

// ---------------------------------------------------------------
// stdin for ARCL, time, paths and directories (POSIX)
// ---------------------------------------------------------------

int c_io_poll_line(void *out_buf, int max_len, int wait_ms) {
    char *out = (char *)out_buf;
    char tmp[4096];
    int ready;
    if (!out || max_len < 2) return -1;
    ready = io_take_line(out, max_len);
    if (ready >= 0) return ready;
    if (g_io_eof) return -1;
    struct pollfd p = { .fd = 0, .events = POLLIN };
    if (poll(&p, 1, wait_ms > 0 ? wait_ms : 0) <= 0) return 0;
    ssize_t n = read(0, tmp, sizeof(tmp));
    if (n <= 0) {
        g_io_eof = 1;
        return -1;
    }
    io_acc_append(tmp, (int)n);
    ready = io_take_line(out, max_len);
    return ready >= 0 ? ready : 0;
}

int64_t c_host_local_seconds(void) {
    time_t now = time(NULL);
    struct tm local;
    if (!localtime_r(&now, &local)) return (int64_t)now;
    /* timegm reads the local fields as UTC: seconds of the local calendar. */
    return (int64_t)timegm(&local);
}

/* The absolute form of a path, like GetFullPathNameW: the file need not exist, and . and ..
 * are left as they are. */
int c_full_path(X68kByteView path_bytes, uint8_t *out, int cap) {
    char path[PATH_CAP];
    char cwd[PATH_MAX];
    int n;
    if (!out || cap < 1) return 0;
    bind_path(path_bytes.data, (int)path_bytes.len, path, PATH_CAP);
    if (!path[0]) return 0;
    if (path[0] == '/') n = snprintf((char *)out, (size_t)cap, "%s", path);
    else if (!getcwd(cwd, sizeof(cwd))) return 0;
    else n = snprintf((char *)out, (size_t)cap, "%s/%s", cwd, path);
    if (n <= 0 || n >= cap || n >= PATH_CAP) return 0;
    return n;
}

int c_path_in_root(X68kByteView path_bytes, X68kByteView root_bytes, uint8_t *out, int cap) {
    char path[PATH_CAP], root[PATH_CAP], joined[PATH_CAP * 2], full[PATH_MAX + PATH_CAP], real_root[PATH_MAX], real[PATH_MAX];
    struct stat st;
    size_t rn, n;
    if (!out || cap < 1) return 0;
    bind_path(path_bytes.data, (int)path_bytes.len, path, PATH_CAP);
    bind_path(root_bytes.data, (int)root_bytes.len, root, PATH_CAP);
    if (!path[0] || !root[0] || !realpath(root, real_root) || stat(real_root, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;
    if (path[0] == '/') snprintf(joined, sizeof(joined), "%s", path);
    else snprintf(joined, sizeof(joined), "%s/%s", root, path);
    if (realpath(joined, real)) {
        snprintf(full, sizeof(full), "%s", real);
    } else {
        /* Not there yet: resolve its folder (links included) and keep the last name. A link that
         * leads nowhere is refused, since writing through it would create its target. */
        char *slash = strrchr(joined, '/');
        char name[PATH_CAP];
        if (!slash || lstat(joined, &st) == 0) return 0;
        snprintf(name, sizeof(name), "%s", slash + 1);
        if (slash == joined) slash[1] = 0;
        else *slash = 0;
        if (!name[0] || strcmp(name, ".") == 0 || strcmp(name, "..") == 0 || !realpath(joined, real)) return 0;
        snprintf(full, sizeof(full), "%s/%s", strcmp(real, "/") == 0 ? "" : real, name);
    }
    rn = strlen(real_root);
    if (rn == 1) rn = 0; /* "/" */
    if (strncmp(full, real_root, rn) != 0 || (full[rn] && full[rn] != '/')) return -1;
    n = strlen(full);
    if (n >= (size_t)cap || n >= PATH_CAP) return 0;
    memcpy(out, full, n + 1);
    return 1;
}

/* Settings files written by old Windows builds are in the ANSI code page. Linux paths are
 * UTF-8 already, so the text is kept as it is. */
int c_ansi_to_utf8(X68kByteView text, uint8_t *out, int cap) {
    if (!out || cap < 1 || text.len < 0 || text.len >= cap) return 0;
    if (text.len > 0) memcpy(out, text.data, (size_t)text.len);
    out[text.len] = 0;
    return (int)text.len;
}

int c_host_list_dir(X68kByteView path_bytes, char *out, int cap) {
    char path[PATH_CAP];
    int used = 0;
    int first = 1;
    DIR *d;
    struct dirent *e;
    bind_path(path_bytes.data, (int)path_bytes.len, path, PATH_CAP);
    if (!out || cap < 2) return 0;
    if (path[0] == 0) return 0;
    if (strstr(path, "..")) return -1;
    d = opendir(path);
    if (!d) return 0;
    out[0] = 0;
    while ((e = readdir(d)) != NULL) {
        char full[PATH_CAP * 2];
        char piece[PATH_CAP * 2 + 64];
        struct stat st;
        int pn = 0;
        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
        snprintf(full, sizeof(full), "%s/%s", path, e->d_name);
        if (stat(full, &st) != 0) continue;
        piece[pn++] = first ? '[' : ',';
        first = 0;
        pn += snprintf(piece + pn, sizeof(piece) - (size_t)pn, "{\"name\":\"");
        for (const char *c = e->d_name; *c && pn < (int)sizeof(piece) - 8; c++) {
            if (*c == '\\' || *c == '"') piece[pn++] = '\\';
            piece[pn++] = *c;
        }
        pn += snprintf(piece + pn, sizeof(piece) - (size_t)pn, "\",\"is_dir\":%s,\"size\":%llu}",
            S_ISDIR(st.st_mode) ? "true" : "false", (unsigned long long)st.st_size);
        if (used + pn + 2 >= cap) break;
        memcpy(out + used, piece, (size_t)pn);
        used += pn;
        out[used] = 0;
    }
    closedir(d);
    if (first) {
        memcpy(out, "[]", 3);
    } else if (used + 1 < cap) {
        out[used++] = ']';
        out[used] = 0;
    }
    return 1;
}

// ---------------------------------------------------------------
// Timing
// ---------------------------------------------------------------

static uint64_t mono_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000ull + (uint64_t)t.tv_nsec / 1000;
}

void win32_ui_sleep(int ms) {
    if (ms > 0) usleep((useconds_t)ms * 1000);
}

uint64_t win32_ui_get_ticks_ms(void) {
    return mono_us() / 1000;
}

uint64_t win32_ui_get_time_us(void) {
    return mono_us();
}

void win32_ui_wait_until_us(uint64_t target_us) {
    uint64_t now = mono_us();
    if (now >= target_us) return;
    // Safety clamp, as on Windows: never sleep longer than 30ms
    if (target_us - now > 30000) return;
    // Sleep to 200 us before the time on the same clock (an absolute wait does not add up
    // the time of a wakeup), then spin only for the rest. Sleeping to 1 ms before it spun
    // about 1 ms of every frame, some 5% of a host core at 55 Hz.
    if (target_us - now > 300) {
        uint64_t at = target_us - 200;
        struct timespec t = { (time_t)(at / 1000000ull), (long)((at % 1000000ull) * 1000) };
        while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &t, NULL) != 0) {
            if (mono_us() >= at) break; // interrupted by a signal past the time, or an error
        }
    }
    while (mono_us() < target_us) {}
}

// ---------------------------------------------------------------
// Keys, joypad and mouse
// ---------------------------------------------------------------

/* Held host keys that also drive joy1 (active-low, as arcl_joypad): up 0x01, down 0x02,
   left 0x04, right 0x08, A 0x20 (Z / Space / Enter), B 0x40 (X). Opposite directions cancel. */
static uint8_t g_hold_up, g_hold_down, g_hold_left, g_hold_right, g_hold_a, g_hold_b;

void c_host_joy_reset(void) {
    g_hold_up = g_hold_down = g_hold_left = g_hold_right = g_hold_a = g_hold_b = 0;
}

/* Windows passes virtual-key codes here; SDL keys are handled in joy_key below. */
void c_host_key_joy(int vk, int down) {
    (void)vk;
    (void)down;
}

int c_host_joy_byte(void) {
    int j = 0xFF;
    if (g_hold_up && !g_hold_down) j &= ~0x01;
    if (g_hold_down && !g_hold_up) j &= ~0x02;
    if (g_hold_left && !g_hold_right) j &= ~0x04;
    if (g_hold_right && !g_hold_left) j &= ~0x08;
    if (g_hold_a) j &= ~0x20;
    if (g_hold_b) j &= ~0x40;
    return j;
}

/* The X68000 mouse on the SCC. While captured, motion is relative; host pixels per X68000
   count is g_mouse_div, and the remainder carries over. */
static bool g_mouse_captured = false;
static int32_t g_mouse_dx = 0, g_mouse_dy = 0;
static int32_t g_mouse_rest_x = 0, g_mouse_rest_y = 0;
static int g_mouse_buttons = 0;   // bit 0 left, bit 1 right
static int g_mouse_div = 2;

bool c_host_mouse(int32_t *dx, int32_t *dy, int32_t *buttons) {
    int32_t x = g_mouse_rest_x + g_mouse_dx, y = g_mouse_rest_y + g_mouse_dy;
    g_mouse_dx = g_mouse_dy = 0;
    *dx = x / g_mouse_div;
    *dy = y / g_mouse_div;
    g_mouse_rest_x = x - *dx * g_mouse_div;
    g_mouse_rest_y = y - *dy * g_mouse_div;
    *buttons = g_mouse_buttons;
    return g_mouse_captured;
}

/* No menu to tick on Linux. */
void host_cpu_clock_changed(void) {}
void host_run_ahead_changed(void) {}
void host_cpu_choice_changed(void) {}   /* no menu: the CPU comes from --cpu or the INI */
void host_mercury_changed(void) {}      /* no menu: --mercury or the INI */

#ifdef X68K_NO_SDL

// ---------------------------------------------------------------
// Without SDL2: no window and no sound
// ---------------------------------------------------------------

bool win32_ui_init(X68kByteView title, int w, int h, int scale) {
    (void)title; (void)w; (void)h; (void)scale;
    fprintf(stderr, "This build has no window (built with X68K_NO_SDL); use --no-window or --mcp.\n");
    return false;
}
uint32_t win32_ui_poll(void) { return g_keys; }
void win32_ui_render_fb(void) {}
bool win32_ui_is_open(void) { return false; }
void win32_ui_destroy(void) {}
void c_set_screen_mode(int32_t w, int32_t h) {
    if (w <= 0 || h <= 0) return;
    g_src_w = w;
    g_src_h = h;
}
int c_audio_init(void) { return 0; }
void c_audio_discard(void) {}
void c_audio_output(X68kSampleView frame) { (void)frame; }
void c_ui_warning(X68kByteView text) {
    fprintf(stderr, "warning: %.*s\n", (int)text.len, (const char *)text.data);
}
void c_startup_error(void) {}

#else

// ---------------------------------------------------------------
// SDL2 window
// ---------------------------------------------------------------

static SDL_Window *g_window = NULL;
static SDL_Renderer *g_renderer = NULL;
static SDL_Texture *g_texture = NULL;
static int g_tex_w = 0, g_tex_h = 0;
static bool g_is_open = false;
static SDL_AudioDeviceID g_audio_dev = 0;

/* SDL scancodes (key positions on a JIS keyboard) to X68000 key codes, as the Win32 VK table. */
static uint8_t sdl_to_x68k_code(SDL_Scancode s) {
    if (s >= SDL_SCANCODE_1 && s <= SDL_SCANCODE_9) return (uint8_t)(0x02 + (s - SDL_SCANCODE_1));
    switch (s) {
        case SDL_SCANCODE_0:            return 0x0B;
        case SDL_SCANCODE_Q: return 0x11; case SDL_SCANCODE_W: return 0x12; case SDL_SCANCODE_E: return 0x13;
        case SDL_SCANCODE_R: return 0x14; case SDL_SCANCODE_T: return 0x15; case SDL_SCANCODE_Y: return 0x16;
        case SDL_SCANCODE_U: return 0x17; case SDL_SCANCODE_I: return 0x18; case SDL_SCANCODE_O: return 0x19;
        case SDL_SCANCODE_P: return 0x1A;
        case SDL_SCANCODE_A: return 0x1E; case SDL_SCANCODE_S: return 0x1F; case SDL_SCANCODE_D: return 0x20;
        case SDL_SCANCODE_F: return 0x21; case SDL_SCANCODE_G: return 0x22; case SDL_SCANCODE_H: return 0x23;
        case SDL_SCANCODE_J: return 0x24; case SDL_SCANCODE_K: return 0x25; case SDL_SCANCODE_L: return 0x26;
        case SDL_SCANCODE_Z: return 0x2A; case SDL_SCANCODE_X: return 0x2B; case SDL_SCANCODE_C: return 0x2C;
        case SDL_SCANCODE_V: return 0x2D; case SDL_SCANCODE_B: return 0x2E; case SDL_SCANCODE_N: return 0x2F;
        case SDL_SCANCODE_M: return 0x30;
        case SDL_SCANCODE_ESCAPE:         return 0x01;
        case SDL_SCANCODE_MINUS:          return 0x0C;
        case SDL_SCANCODE_EQUALS:         return 0x0D; // ^
        case SDL_SCANCODE_INTERNATIONAL3: return 0x0E; // yen
        case SDL_SCANCODE_BACKSPACE:      return 0x0F;
        case SDL_SCANCODE_TAB:            return 0x10;
        case SDL_SCANCODE_LEFTBRACKET:    return 0x1B; // @
        case SDL_SCANCODE_RIGHTBRACKET:   return 0x1C; // [
        case SDL_SCANCODE_RETURN:         return 0x1D;
        case SDL_SCANCODE_SEMICOLON:      return 0x27; // ;
        case SDL_SCANCODE_APOSTROPHE:     return 0x28; // :
        case SDL_SCANCODE_BACKSLASH:      return 0x29; // ]
        case SDL_SCANCODE_NONUSHASH:      return 0x29; // ] on some keymaps
        case SDL_SCANCODE_COMMA:          return 0x31;
        case SDL_SCANCODE_PERIOD:         return 0x32;
        case SDL_SCANCODE_SLASH:          return 0x33;
        case SDL_SCANCODE_INTERNATIONAL1: return 0x34; // _ (ro)
        case SDL_SCANCODE_SPACE:          return 0x35;
        case SDL_SCANCODE_HOME:           return 0x36;
        case SDL_SCANCODE_DELETE:         return 0x37;
        case SDL_SCANCODE_LEFT:           return 0x3B;
        case SDL_SCANCODE_UP:             return 0x3C;
        case SDL_SCANCODE_RIGHT:          return 0x3D;
        case SDL_SCANCODE_DOWN:           return 0x3E;
        case SDL_SCANCODE_KP_DIVIDE:      return 0x40;
        case SDL_SCANCODE_KP_MULTIPLY:    return 0x41;
        case SDL_SCANCODE_KP_MINUS:       return 0x42;
        case SDL_SCANCODE_KP_7:           return 0x43;
        case SDL_SCANCODE_KP_8:           return 0x44;
        case SDL_SCANCODE_KP_9:           return 0x45;
        case SDL_SCANCODE_KP_PLUS:        return 0x46;
        case SDL_SCANCODE_KP_4:           return 0x47;
        case SDL_SCANCODE_KP_5:           return 0x48;
        case SDL_SCANCODE_KP_6:           return 0x49;
        case SDL_SCANCODE_KP_1:           return 0x4B;
        case SDL_SCANCODE_KP_2:           return 0x4C;
        case SDL_SCANCODE_KP_3:           return 0x4D;
        case SDL_SCANCODE_KP_ENTER:       return 0x4E;
        case SDL_SCANCODE_KP_0:           return 0x4F;
        case SDL_SCANCODE_KP_PERIOD:      return 0x51;
        case SDL_SCANCODE_F13:            return 0x55; // XF1
        case SDL_SCANCODE_F14:            return 0x56; // XF2
        case SDL_SCANCODE_F15:            return 0x57; // XF3
        case SDL_SCANCODE_F16:            return 0x58; // XF4
        case SDL_SCANCODE_F17:            return 0x59; // XF5
        case SDL_SCANCODE_LSHIFT: case SDL_SCANCODE_RSHIFT: return 0x70;
        case SDL_SCANCODE_LCTRL:  case SDL_SCANCODE_RCTRL:  return 0x71;
        case SDL_SCANCODE_F1:  return 0x63; case SDL_SCANCODE_F2:  return 0x64; case SDL_SCANCODE_F3: return 0x65;
        case SDL_SCANCODE_F4:  return 0x66; case SDL_SCANCODE_F6:  return 0x68; case SDL_SCANCODE_F7: return 0x69;
        case SDL_SCANCODE_F8:  return 0x6A; case SDL_SCANCODE_F9:  return 0x6B; case SDL_SCANCODE_F10: return 0x6C;
        default: return 0;
    }
}

static void joy_key(SDL_Scancode s, int down) {
    switch (s) {
        case SDL_SCANCODE_UP:    g_hold_up = (uint8_t)down; break;
        case SDL_SCANCODE_DOWN:  g_hold_down = (uint8_t)down; break;
        case SDL_SCANCODE_LEFT:  g_hold_left = (uint8_t)down; break;
        case SDL_SCANCODE_RIGHT: g_hold_right = (uint8_t)down; break;
        case SDL_SCANCODE_Z: case SDL_SCANCODE_SPACE: case SDL_SCANCODE_RETURN: g_hold_a = (uint8_t)down; break;
        case SDL_SCANCODE_X:     g_hold_b = (uint8_t)down; break;
        default: break;
    }
}

static void mouse_set_capture(bool on) {
    if (on == g_mouse_captured) return;
    g_mouse_captured = on;
    g_mouse_dx = g_mouse_dy = 0;
    g_mouse_buttons = 0;
    SDL_SetRelativeMouseMode(on ? SDL_TRUE : SDL_FALSE);
}

static void window_fit(void) {
    int w = g_src_w, h = g_src_h;
    if (w == 256 && h == 256) {
        w = 512;
        h = 512;
    }
    if (g_window) SDL_SetWindowSize(g_window, w * g_scale, h * g_scale);
}

void c_set_screen_mode(int32_t w, int32_t h) {
    if (w <= 0 || h <= 0) return;
    if (g_src_w == w && g_src_h == h && g_window) return;
    g_src_w = w;
    g_src_h = h;
    window_fit();
}

/* 44.1 kHz stereo 16-bit, as on Windows. At most about 0.2 s is kept queued. */
static bool sdl_audio_init(void) {
    SDL_AudioSpec want, got;
    if (g_audio_dev) return true;
    if (SDL_InitSubSystem(SDL_INIT_AUDIO) != 0) return false;
    memset(&want, 0, sizeof(want));
    want.freq = 44100;
    want.format = AUDIO_S16SYS;
    want.channels = 2;
    want.samples = 1024;
    g_audio_dev = SDL_OpenAudioDevice(NULL, 0, &want, &got, 0);
    if (!g_audio_dev) return false;
    SDL_PauseAudioDevice(g_audio_dev, 0);
    return true;
}

int c_audio_init(void) {
    return sdl_audio_init() ? 1 : 0;
}

void c_audio_discard(void) {
    if (g_audio_dev) SDL_ClearQueuedAudio(g_audio_dev);
}

void c_audio_output(X68kSampleView frame) {
    if (!g_audio_dev || !frame.data || frame.len <= 0) return;
    if (SDL_GetQueuedAudioSize(g_audio_dev) > 44100 * 4 / 5) return;
    SDL_QueueAudio(g_audio_dev, frame.data, (Uint32)(frame.len * (int64_t)sizeof(int16_t)));
}

bool win32_ui_init(X68kByteView title_bytes, int w, int h, int scale) {
    char title[256];
    bind_path(title_bytes.data, (int)title_bytes.len, title, (int)sizeof(title));
    if (g_window) return true;
    g_src_w = (w > 0 ? w : 512);
    g_src_h = (h > 0 ? h : 512);
    g_scale = (scale >= 1 && scale <= 4 ? scale : 1);
    if (SDL_InitSubSystem(SDL_INIT_VIDEO | SDL_INIT_EVENTS) != 0) {
        fprintf(stderr, "SDL: %s\n", SDL_GetError());
        return false;
    }
    g_window = SDL_CreateWindow(title[0] ? title : "Sharp X68000 Emulator (Goose Native)",
        SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, g_src_w * g_scale, g_src_h * g_scale, 0);
    if (!g_window) {
        fprintf(stderr, "SDL: %s\n", SDL_GetError());
        return false;
    }
    g_renderer = SDL_CreateRenderer(g_window, -1, 0);
    if (!g_renderer) {
        fprintf(stderr, "SDL: %s\n", SDL_GetError());
        SDL_DestroyWindow(g_window);
        g_window = NULL;
        return false;
    }
    window_fit();
    sdl_audio_init();
    g_is_open = true;
    return true;
}

static int has_suffix(const char *s, const char *suffix) {
    size_t n = strlen(s), m = strlen(suffix);
    return n >= m && strcasecmp(s + n - m, suffix) == 0;
}

uint32_t win32_ui_poll(void) {
    SDL_Event e;
    while (SDL_PollEvent(&e)) {
        switch (e.type) {
            case SDL_QUIT:
                g_is_open = false;
                break;
            case SDL_WINDOWEVENT:
                if (e.window.event == SDL_WINDOWEVENT_FOCUS_LOST) {
                    c_host_joy_reset();
                    mouse_set_capture(false);
                }
                break;
            case SDL_KEYDOWN:
            case SDL_KEYUP: {
                int down = e.type == SDL_KEYDOWN;
                SDL_Scancode s = e.key.keysym.scancode;
                if (s == SDL_SCANCODE_F5) { if (down) g_pending_cmd = 3; break; }   // reset
                if (s == SDL_SCANCODE_PAUSE) { if (down && !e.key.repeat) g_pending_cmd = 4; break; }       // pause / resume
                if (s == SDL_SCANCODE_PRINTSCREEN) { if (down && !e.key.repeat) g_pending_cmd = 5; break; } // PNG screenshot
                if (s == SDL_SCANCODE_F11) {                                           // scale
                    if (down && !e.key.repeat) {
                        g_scale = g_scale == 1 ? 2 : 1;
                        window_fit();
                        g_settings_changed = 1;
                    }
                    break;
                }
                if (s == SDL_SCANCODE_F12) { if (down && !e.key.repeat) mouse_set_capture(!g_mouse_captured); break; }
                uint8_t sc = sdl_to_x68k_code(s);
                if (sc != 0) push_scancode(down ? sc : (uint8_t)(sc | 0x80));
                if (!e.key.repeat) joy_key(s, down);
                if (s == SDL_SCANCODE_ESCAPE) {
                    if (down) g_keys |= 1u << 8;
                    else g_keys &= ~(1u << 8);
                }
                break;
            }
            case SDL_MOUSEMOTION:
                if (g_mouse_captured) {
                    g_mouse_dx += e.motion.xrel;
                    g_mouse_dy += e.motion.yrel;
                }
                break;
            case SDL_MOUSEBUTTONDOWN:
                if (e.button.button == SDL_BUTTON_MIDDLE) mouse_set_capture(!g_mouse_captured);
                else if (g_mouse_captured && e.button.button == SDL_BUTTON_LEFT) g_mouse_buttons |= 1;
                else if (g_mouse_captured && e.button.button == SDL_BUTTON_RIGHT) g_mouse_buttons |= 2;
                break;
            case SDL_MOUSEBUTTONUP:
                if (e.button.button == SDL_BUTTON_LEFT) g_mouse_buttons &= ~1;
                if (e.button.button == SDL_BUTTON_RIGHT) g_mouse_buttons &= ~2;
                break;
            case SDL_DROPFILE:
                if (e.drop.file) {
                    int hdd = has_suffix(e.drop.file, ".hdf") || has_suffix(e.drop.file, ".hds");
                    media_request(hdd ? MEDIA_HDD_INSERT : MEDIA_FD0_INSERT, e.drop.file);
                    g_settings_changed = 1;
                    SDL_free(e.drop.file);
                }
                break;
            default:
                break;
        }
    }
    // SOCD cleaner, as on Windows
    uint32_t cleaned = g_keys;
    if ((cleaned & 0x03) == 0x03) cleaned &= ~0x03;
    if ((cleaned & 0x0C) == 0x0C) cleaned &= ~0x0C;
    return cleaned;
}

void win32_ui_render_fb(void) {
    if (!g_renderer || !g_fb) return;
    if (!g_texture || g_tex_w != g_src_w || g_tex_h != g_src_h) {
        if (g_texture) SDL_DestroyTexture(g_texture);
        /* The framebuffer is 0x00RRGGBB per pixel, as the Win32 32-bit DIB. */
        g_texture = SDL_CreateTexture(g_renderer, SDL_PIXELFORMAT_ARGB8888, SDL_TEXTUREACCESS_STREAMING,
            g_src_w, g_src_h);
        if (!g_texture) return;
        g_tex_w = g_src_w;
        g_tex_h = g_src_h;
    }
    SDL_UpdateTexture(g_texture, NULL, g_fb, g_src_w * (int)sizeof(uint32_t));
    SDL_RenderClear(g_renderer);
    SDL_RenderCopy(g_renderer, g_texture, NULL, NULL);
    SDL_RenderPresent(g_renderer);
}

bool win32_ui_is_open(void) {
    return g_is_open;
}

/* Close whatever is open: the audio device and the window. Safe to call when neither was
 * opened (headless and windowless ARCL runs end here too). */
void win32_ui_destroy(void) {
    if (g_audio_dev) {
        SDL_CloseAudioDevice(g_audio_dev);
        g_audio_dev = 0;
    }
    if (g_texture) { SDL_DestroyTexture(g_texture); g_texture = NULL; }
    if (g_renderer) { SDL_DestroyRenderer(g_renderer); g_renderer = NULL; }
    if (g_window) { SDL_DestroyWindow(g_window); g_window = NULL; }
    g_mouse_captured = false;
    g_is_open = false;
    SDL_Quit();
}

// A warning box for a failed menu action (the text is UTF-8 from Goose).
void c_ui_warning(X68kByteView text) {
    char buf[512];
    int n = (int)(text.len < (int64_t)sizeof(buf) - 1 ? text.len : (int64_t)sizeof(buf) - 1);
    memcpy(buf, text.data, (size_t)n);
    buf[n] = 0;
    fprintf(stderr, "warning: %s\n", buf);
    if (g_window) SDL_ShowSimpleMessageBox(SDL_MESSAGEBOX_WARNING, "Goose X68000", buf, g_window);
}

void c_startup_error(void) {
    SDL_ShowSimpleMessageBox(SDL_MESSAGEBOX_ERROR, "Goose X68000 - BIOS setup",
        "Could not load the X68000 BIOS.\nPlace iplrom.dat (128 KiB) and cgrom.dat (768 KiB) in ./keropi\n"
        "relative to the working directory, or pass --system-dir PATH.\nSee README.md for setup.", NULL);
}

#endif
