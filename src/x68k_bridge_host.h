#ifndef X68K_BRIDGE_HOST_H
#define X68K_BRIDGE_HOST_H
/* Shared between x68k_bridge.c, the part of the bridge that is the same on every host, and the
 * one host file built with it: x68k_bridge_win32.c on Windows, x68k_bridge_sdl.c on Linux. */
#include <stdint.h>
#include <stdbool.h>
#include "x68k_bridge.h"
#include "x68k_path.h"

/* The stdin line buffer for ARCL. The host reads stdin and appends; the shared part hands out lines. */
extern int g_io_eof;
void io_acc_append(const char *src, int n);
int io_take_line(char *out, int max_len);   /* the line length, or -1 when no full line is buffered */

/* A Goose slice as a terminated C string, cut to fit. */
void bind_path(const uint8_t *p, int len, char *dst, int cap);

/* The machine's screen as the host draws it. */
extern uint32_t *g_fb;
extern int g_src_w, g_src_h;

/* Window state that the frontend loop collects once per frame. */
extern int g_scale;
extern uint32_t g_keys;              /* bit 8: Esc held */
extern int g_pending_cmd;            /* 3 reset, 4 pause/resume, 5 screenshot, 11-13 save slot, 21-23 load slot */
extern int g_settings_changed;
extern int g_menu_width;

/* A disk the user picked in the window. */
enum { MEDIA_NONE = 0, MEDIA_FD0_INSERT, MEDIA_FD0_EJECT, MEDIA_FD1_INSERT, MEDIA_FD1_EJECT,
       MEDIA_HDD_INSERT, MEDIA_HDD_EJECT };
void media_request(int kind, const char *path);

/* X68000 key codes from the keyboard (bit 7 set on release). */
void push_scancode(uint8_t sc);
void scancode_fifo_clear(void);

/* CPU clock and run-ahead settings. */
extern const int k_cpu_clocks[];
extern int g_cpu_mhz;
extern int g_run_ahead;
int cpu_clock_index(int mhz);

/* CPU menu (0 = 68000, 1 = 68030, 2 = 68040, 3 = 68060): what runs, whether the X68030 ROMs are there, whether
 * the menu may switch now. A pick goes through cpu_choice_request. */
extern int g_cpu_choice;
extern int g_cpu30_ok;
extern int g_cpu_switchable;
void cpu_choice_request(int choice);

/* Each host defines these: they show a changed setting in the host's menu, if it has one. */
void host_cpu_clock_changed(void);
void host_run_ahead_changed(void);
void host_cpu_choice_changed(void);

/* The Mercury Unit menu item. A pick goes through mercury_toggle_request. */
extern int g_mercury_on;
extern int g_mercury_switchable;
void mercury_toggle_request(void);
void host_mercury_changed(void);

#endif
