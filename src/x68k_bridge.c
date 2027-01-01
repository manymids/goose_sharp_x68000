/* The part of the C bridge that is the same on every host: the stdio line buffer for ARCL,
 * BIOS/RAM/SRAM memory, the machine's borrowed views, disk requests from the window, the key
 * FIFO and the clock and run-ahead settings. The window, input, sound and file-system calls of
 * one host are in x68k_bridge_win32.c (Windows) or x68k_bridge_sdl.c (Linux, SDL2). */
#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include "x68k_bridge_host.h"

static char g_io_acc[65536];
static int g_io_acc_len = 0;
int g_io_eof = 0;

void io_acc_append(const char *src, int n) {
    if (n <= 0) return;
    if (g_io_acc_len + n > (int)sizeof(g_io_acc)) {
        int drop = g_io_acc_len + n - (int)sizeof(g_io_acc);
        if (drop >= g_io_acc_len) {
            if (n > (int)sizeof(g_io_acc)) {
                src += n - (int)sizeof(g_io_acc);
                n = (int)sizeof(g_io_acc);
            }
            g_io_acc_len = 0;
        } else {
            memmove(g_io_acc, g_io_acc + drop, (size_t)(g_io_acc_len - drop));
            g_io_acc_len -= drop;
        }
    }
    memcpy(g_io_acc + g_io_acc_len, src, (size_t)n);
    g_io_acc_len += n;
}

/* Returns the line length, or -1 when no newline is buffered yet. */
int io_take_line(char *out, int max_len) {
    int i;
    for (i = 0; i < g_io_acc_len; i++) {
        int n;
        int rest;
        if (g_io_acc[i] != '\n') continue;
        n = i;
        if (n > 0 && g_io_acc[n - 1] == '\r') n--;
        if (n >= max_len) n = max_len - 1;
        memcpy(out, g_io_acc, (size_t)n);
        out[n] = '\0';
        rest = g_io_acc_len - (i + 1);
        if (rest > 0) memmove(g_io_acc, g_io_acc + i + 1, (size_t)rest);
        g_io_acc_len = rest;
        return n;
    }
    return -1;
}

void c_io_write_line(const void *data, int len) {
    fwrite(data, 1, len, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

void bind_path(const uint8_t *p, int len, char *dst, int cap) {
    int n;
    if (!dst || cap < 1) return;
    if (len < 0) len = 0;
    if (!p) len = 0;
    n = len;
    if (n >= cap) n = cap - 1;
    if (n > 0) memcpy(dst, p, (size_t)n);
    dst[n] = 0;
}

// Reads up to max_len bytes from the start of a file.
static int c_file_read(const uint8_t *path, int path_len, void *out_buf, int max_len) {
    char pbuf[PATH_CAP];
    bind_path(path, path_len, pbuf, PATH_CAP);
    if (pbuf[0] == 0 || !out_buf || max_len <= 0) return 0;
    FILE *fp = path_fopen(pbuf, PATH_MODE("rb"));
    if (!fp) return 0;
    size_t n = fread(out_buf, 1, (size_t)max_len, fp);
    fclose(fp);
    return (int)n;
}

// Memory Buffer management
#define RAM_MAX    (12 * 1024 * 1024)  // px68k accepts 1..12 MB
static int32_t g_ram_bytes = 2 * 1024 * 1024;
static int32_t *g_ram_limit_slot = NULL;
static int g_mem_ready = 0;
static uint64_t g_machine_epoch = 0;
static uint64_t g_machine_epoch_next = 0;
static int g_init_fail_after = -1;

static void *host_calloc(size_t n, size_t size) {
    if (g_init_fail_after == 0) { g_init_fail_after = -1; return NULL; }
    if (g_init_fail_after > 0) g_init_fail_after--;
    return calloc(n, size);
}
static char g_sys_dir[PATH_CAP];
/* X68030: the IPL ROM is iplrom30.dat (iplrom.dat as a fallback, as arcl_windows_x68k does) and the
 * SRAM image is sram030.dat. */
static int g_machine030 = 0;
void c_set_machine030(int on) { g_machine030 = on != 0; }
static const char *sram_file_name(void) { return g_machine030 ? "sram030.dat" : "sram.dat"; }
#define CGROM_SIZE (768 * 1024)        // 768KB
#define IPL_SIZE   (128 * 1024)        // 128KB
#define SRAM_SIZE  (16 * 1024)         // 16KB
#define FB_MAX_W   768
#define FB_MAX_H   512
#define FB_MAX_PIXELS (FB_MAX_W * FB_MAX_H)

static uint8_t *g_ram = NULL;
static int g_ram_bound = 0;
static uint8_t *g_cgrom = NULL;
static int g_cgrom_bound = 0;
static uint8_t *g_iplrom = NULL;
static int g_ipl_bound = 0;
static uint8_t *g_sram = NULL;
static int g_sram_bound = 0;
uint32_t *g_fb = NULL;
static int g_fb_bound = 0;
int g_src_w = 768; // Default to 768x512 standard X68000 mode
int g_src_h = 512;


// Helper to find and load ROM file with multiple candidate directories
static int load_rom_file(const char *filename, const char *sys_dir, void *buf, int size) {
    char path[PATH_CAP];
    // 1. Try directly in sys_dir
    if (sys_dir && strlen(sys_dir) > 0) {
        snprintf(path, sizeof(path), "%s/%s", sys_dir, filename);
        if (c_file_read((const uint8_t *)path, (int)strlen(path), buf, size) == size) return 1;

        // 2. Try sys_dir/keropi
        snprintf(path, sizeof(path), "%s/keropi/%s", sys_dir, filename);
        if (c_file_read((const uint8_t *)path, (int)strlen(path), buf, size) == size) return 1;
    }


    return 0;
}

static void stamp_sram_ram_size(void) {
    if (!g_sram) return;
    uint32_t ram = (uint32_t)g_ram_bytes;
    g_sram[8]  = (uint8_t)(ram >> 24);
    g_sram[9]  = (uint8_t)(ram >> 16);
    g_sram[10] = (uint8_t)(ram >> 8);
    g_sram[11] = (uint8_t)ram;
}

/* X68030: like arcl_windows_x68k (WinX68k_PatchX68030AfterROM), write the machine type $DC at $FFFFFF
   of the loaded IPL ROM. arcl also writes the main RAM size at $FF09F8, but in the X68030 IPL ROM that
   is the default SRAM boot address ($ED0010, $00ED0100) of the table the IPL copies into a blank SRAM,
   so goose leaves it alone, as XEiJ does. The RAM size of a blank SRAM is set when the IPL writes it
   (mmu::write_sram). */
static void stamp_ipl30(void) {
    if (!g_machine030 || !g_iplrom) return;
    g_iplrom[0x1FFFF] = 0xDC;
}

int c_mem_set_ram_mb(int32_t mb) {
    if (mb < 1 || mb > 12) return 0;
    int32_t bytes = mb * 1024 * 1024;
    if (g_ram_bound) {
        if (bytes > g_ram_bytes && g_ram) {
            memset(g_ram + g_ram_bytes, 0, (size_t)(bytes - g_ram_bytes));
        }
    } else if (g_ram && g_ram_bytes != bytes) {
        uint8_t *n = (uint8_t *)realloc(g_ram, (size_t)bytes);
        if (!n) return 0;
        if (bytes > g_ram_bytes) memset(n + g_ram_bytes, 0, (size_t)(bytes - g_ram_bytes));
        g_ram = n;
    }
    g_ram_bytes = bytes;
    if (g_ram_limit_slot) *g_ram_limit_slot = g_ram_bytes;
    stamp_sram_ram_size();
    if (g_mem_ready) stamp_ipl30();
    return 1;
}

int x68k_mem_init(X68kByteView sys_bytes) {
    char sys_dir[PATH_CAP];
    if (g_mem_ready) return 0; // Explicit destroy before a new host session.
    bind_path(sys_bytes.data, (int)sys_bytes.len, sys_dir, PATH_CAP);
    g_sys_dir[0] = '\0';
    if (sys_dir[0]) {
        strncpy(g_sys_dir, sys_dir, PATH_CAP - 1);
        g_sys_dir[PATH_CAP - 1] = '\0';
    }
    if (!g_ram) g_ram = (uint8_t *)host_calloc(1, (size_t)g_ram_bytes);
    if (!g_cgrom) g_cgrom = (uint8_t *)host_calloc(1, CGROM_SIZE);
    if (!g_iplrom) g_iplrom = (uint8_t *)host_calloc(1, IPL_SIZE);
    if (!g_sram) g_sram = (uint8_t *)host_calloc(1, SRAM_SIZE);
    if (!g_fb) g_fb = (uint32_t *)host_calloc(1, FB_MAX_PIXELS * sizeof(uint32_t));

    if (!g_ram || !g_cgrom || !g_iplrom || !g_sram || !g_fb) {
        x68k_mem_destroy();
        return 0;
    }

    // Load ROMs with fallback search
    int ipl_ok = g_machine030 ? load_rom_file("iplrom30.dat", sys_dir, g_iplrom, IPL_SIZE) : 0;
    if (!ipl_ok) ipl_ok = load_rom_file("iplrom.dat", sys_dir, g_iplrom, IPL_SIZE);
    int cg_ok = load_rom_file("cgrom.dat", sys_dir, g_cgrom, CGROM_SIZE);
    if (sys_dir[0] && (!ipl_ok || !cg_ok)) {
        x68k_mem_destroy();
        return 0;
    }
    load_rom_file(sram_file_name(), sys_dir, g_sram, SRAM_SIZE);
    stamp_sram_ram_size();
    if (ipl_ok) stamp_ipl30();

    g_mem_ready = 1;
    return 1;
}



// Only the GUI writes sram.dat back. ARCL and headless runs leave it alone so that they replay identically.
static int g_sram_persist = 1;
void c_sram_set_persist(int enabled) { g_sram_persist = enabled != 0; }

static void save_sram_file(void) {
    if (!g_sram_persist) return;
    char path[PATH_CAP];
    FILE *f;
    if (!g_mem_ready || !g_sram || !g_sys_dir[0]) return;
    snprintf(path, sizeof(path), "%s" PATH_SEP "%s", g_sys_dir, sram_file_name());
    f = path_fopen(path, PATH_MODE("wb"));
    if (!f) return;
    fwrite(g_sram, 1, SRAM_SIZE, f);
    fclose(f);
}

/* Switch the machine while running (the window's CPU menu): write back the old machine's SRAM, then
 * load the IPL ROM and SRAM of the other one into the same buffers. The frontend resets afterwards. */
int c_mem_switch_machine(int on030) {
    int ipl_ok;
    if (!g_mem_ready || !g_iplrom || !g_sram) return 0;
    save_sram_file();
    g_machine030 = on030 != 0;
    ipl_ok = g_machine030 ? load_rom_file("iplrom30.dat", g_sys_dir, g_iplrom, IPL_SIZE) : 0;
    if (!ipl_ok) ipl_ok = load_rom_file("iplrom.dat", g_sys_dir, g_iplrom, IPL_SIZE);
    memset(g_sram, 0, SRAM_SIZE);
    load_rom_file(sram_file_name(), g_sys_dir, g_sram, SRAM_SIZE);
    stamp_sram_ram_size();
    if (ipl_ok) stamp_ipl30();
    return ipl_ok;
}

void x68k_mem_destroy(void) {
    save_sram_file();
    // Stop publications before dropping any borrowed array or scalar view.
    g_ram_limit_slot = NULL;
    g_machine_epoch = 0;
    g_mem_ready = 0;
    if (!g_ram_bound && g_ram) free(g_ram);
    g_ram = NULL;
    g_ram_bound = 0;
    if (!g_cgrom_bound && g_cgrom) free(g_cgrom);
    g_cgrom = NULL;
    g_cgrom_bound = 0;
    if (!g_ipl_bound && g_iplrom) free(g_iplrom);
    g_iplrom = NULL;
    g_ipl_bound = 0;
    if (!g_sram_bound && g_sram) free(g_sram);
    g_sram = NULL;
    g_sram_bound = 0;
    if (!g_fb_bound && g_fb) free(g_fb);
    g_fb = NULL;
    g_fb_bound = 0;


    g_sys_dir[0] = 0;
}

int32_t c_ram_size(void) {
    return g_ram_bytes;
}

void c_ram_limit_bind(int32_t *slot) {
    g_ram_limit_slot = slot;
    if (slot) *slot = g_ram_bytes;
}

void c_ram_bind(uint8_t *ram) {
    if (!ram) return;
    if (!g_ram_bound) {
        free(g_ram);
        g_ram_bound = 1;
    }
    g_ram = ram;
}

void c_ipl_bind(uint8_t *ipl) {
    if (!ipl) return;
    if (!g_ipl_bound) {
        if (g_iplrom && g_iplrom != ipl)
            memcpy(ipl, g_iplrom, IPL_SIZE);
        free(g_iplrom);
        g_ipl_bound = 1;
    }
    g_iplrom = ipl;
}

void c_cgrom_bind(uint8_t *cgrom) {
    if (!cgrom) return;
    if (!g_cgrom_bound) {
        if (g_cgrom && g_cgrom != cgrom)
            memcpy(cgrom, g_cgrom, CGROM_SIZE);
        free(g_cgrom);
        g_cgrom_bound = 1;
    }
    g_cgrom = cgrom;
}

void c_sram_bind(uint8_t *sram) {
    if (!sram) return;
    if (!g_sram_bound) {
        if (g_sram && g_sram != sram)
            memcpy(sram, g_sram, SRAM_SIZE);
        free(g_sram);
        g_sram_bound = 1;
    }
    g_sram = sram;
}

uint8_t *c_ram_base(void) {
    return g_ram;
}

void c_fb_bind(uint32_t *fb) {
    if (!fb) return;
    if (!g_fb_bound) {
        free(g_fb);
        g_fb_bound = 1;
    }
    g_fb = fb;
}

void c_line_zero(uint16_t *grp, uint8_t *mix, uint16_t *sp, uint16_t *sp2, uint16_t *bg, uint8_t *tr) {
    if (!grp || !mix || !sp || !sp2 || !bg || !tr) return;
    memset(grp, 0, 1024 * sizeof(uint16_t));
    memset(mix, 0, 1024);
    memset(sp, 0, 1024 * sizeof(uint16_t));
    memset(sp2, 0, 1024 * sizeof(uint16_t));
    memset(bg, 0, 1040 * sizeof(uint16_t));
    memset(tr, 0, 1040);
}

int g_scale = 1;
uint32_t g_keys = 0;
int g_pending_cmd = 0;

/* The settings live in x68k_config.goose. The menu only notes that one changed, and which initial
 * screen width it chose; the frontend loop collects that once per frame and saves the file. */
int g_settings_changed = 0;
int g_menu_width = 0;

int c_gui_take_settings_changes(int32_t *width) {
    int changed = g_settings_changed;
    if (width) *width = g_menu_width;
    g_settings_changed = 0;
    g_menu_width = 0;
    return changed;
}

int c_get_scale(void) { return g_scale; }

/* A disk the user picked from the menu. The images belong to the Goose side, so the menu
 * only records the request and the frontend loop collects it once per frame. */
static int g_media_request = MEDIA_NONE;
static char g_media_path[PATH_CAP];

void media_request(int kind, const char *path) {
    g_media_request = kind;
    strncpy(g_media_path, path ? path : "", PATH_CAP - 1);
    g_media_path[PATH_CAP - 1] = '\0';
}

int c_gui_take_media_request(uint8_t *path, int cap, int32_t *path_len) {
    int kind = g_media_request;
    int n = (int)strlen(g_media_path);
    g_media_request = MEDIA_NONE;
    if (!path || !path_len || n >= cap) return MEDIA_NONE;
    memcpy(path, g_media_path, (size_t)n + 1);
    *path_len = n;
    return kind;
}

uint64_t c_machine_epoch(void) { return g_machine_epoch; }

static uint64_t machine_bind_views(const X68kHostViews *v) {
    if (!g_mem_ready || !v) return 0;
#define VIEW_OK(field, count) (v->field.data && v->field.len == (int64_t)(count))
    if (!VIEW_OK(ram, 12582912) || !VIEW_OK(ipl, IPL_SIZE) || !VIEW_OK(cgrom, CGROM_SIZE) ||
        !VIEW_OK(sram, SRAM_SIZE) || !VIEW_OK(fb, FB_MAX_PIXELS) || !v->ram_limit) return 0;
#undef VIEW_OK
    // All validation precedes registration. No allocation or callbacks here.
    if (!g_ram_bound) {
        memset(v->ram.data, 0, (size_t)v->ram.len);
        if (g_ram && g_ram != v->ram.data) memcpy(v->ram.data, g_ram, (size_t)g_ram_bytes);
    }
    c_ram_bind(v->ram.data); c_ram_limit_bind(v->ram_limit);
    c_ipl_bind(v->ipl.data); c_cgrom_bind(v->cgrom.data); c_sram_bind(v->sram.data);
    c_fb_bind(v->fb.data);
    if (++g_machine_epoch_next == 0) ++g_machine_epoch_next;
    g_machine_epoch = g_machine_epoch_next;
    return g_machine_epoch;
}

uint64_t c_machine_bind(X68kByteView ram, X68kByteView ipl, X68kByteView cgrom, X68kByteView sram,
    X68kPixelView fb, int32_t *ram_limit) {
    X68kHostViews views = {ram, ipl, cgrom, sram, fb, ram_limit};
    return machine_bind_views(&views);
}

int32_t c_get_screen_width(void) {
    return g_src_w;
}

int32_t c_get_screen_height(void) {
    return g_src_h;
}

// Keyboard input FIFO
#define KEY_BUF_SIZE 256

static uint8_t g_scancode_fifo[KEY_BUF_SIZE];
static int g_scan_head = 0;
static int g_scan_tail = 0;

void push_scancode(uint8_t sc) {
    int next = (g_scan_head + 1) % KEY_BUF_SIZE;
    if (next != g_scan_tail) {
        g_scancode_fifo[g_scan_head] = sc;
        g_scan_head = next;
    }
}

int win32_ui_get_key_scancode(void) {
    if (g_scan_head == g_scan_tail) return -1;
    uint8_t sc = g_scancode_fifo[g_scan_tail];
    g_scan_tail = (g_scan_tail + 1) % KEY_BUF_SIZE;
    return (int)sc;
}

void scancode_fifo_clear(void) {
    g_scan_head = g_scan_tail = 0;
}

const int k_cpu_clocks[] = { X68K_CPU_CLOCK_LIST };
int g_cpu_mhz = 10;

int cpu_clock_index(int mhz) {
    int i;
    for (i = 0; i < (int)(sizeof(k_cpu_clocks) / sizeof(k_cpu_clocks[0])); i++) {
        if (k_cpu_clocks[i] == mhz) return i;
    }
    return -1;
}

int c_set_cpu_mhz(int mhz) {
    if (cpu_clock_index(mhz) < 0) return 0;
    g_cpu_mhz = mhz;
    host_cpu_clock_changed();
    return 1;
}

int c_get_cpu_mhz(void) {
    return g_cpu_mhz;
}

int c_cpu_mhz_ok(int mhz) {
    return cpu_clock_index(mhz) >= 0;
}

/* Run-ahead: how many frames ahead the window shows (0 = off). The menu sets it; the frontend
 * loop reads it every frame and x68k_config.goose saves it. */
int g_run_ahead = 0;

int c_set_run_ahead(int frames) {
    if (frames < 0 || frames > 4) return 0;
    g_run_ahead = frames;
    host_run_ahead_changed();
    return 1;
}

int c_get_run_ahead(void) {
    return g_run_ahead;
}

/* CPU menu: 0 = 68000 (X68000), 1 = 68030, 2 = 68040, 3 = 68060 (1-3 on the X68030). The frontend tells the
 * host what is running and whether the X68030 ROMs are there; a pick waits for the frontend. */
int g_cpu_choice = 0;
int g_cpu30_ok = 0;
int g_cpu_switchable = 0;
static int g_cpu_request = -1;

void c_set_cpu_choice(int choice, int rom30_ok, int switchable) {
    g_cpu_choice = choice;
    g_cpu30_ok = rom30_ok != 0;
    g_cpu_switchable = switchable != 0;
    g_cpu_request = -1;
    host_cpu_choice_changed();
}

void cpu_choice_request(int choice) {
    if (!g_cpu_switchable || choice < 0 || choice > 3 || choice == g_cpu_choice) return;
    if (choice != 0 && !g_cpu30_ok) return;
    g_cpu_request = choice;
}

int c_take_cpu_request(void) {
    int r = g_cpu_request;
    g_cpu_request = -1;
    return r;
}

/* Mercury Unit menu: the frontend tells the host whether the unit is attached and whether it may be
 * changed now; a pick waits for the frontend. */
int g_mercury_on = 0;
int g_mercury_switchable = 0;
static int g_mercury_request = -1;

void c_set_mercury_menu(int on, int switchable) {
    g_mercury_on = on != 0;
    g_mercury_switchable = switchable != 0;
    g_mercury_request = -1;
    host_mercury_changed();
}

void mercury_toggle_request(void) {
    if (g_mercury_switchable) g_mercury_request = !g_mercury_on;
}

int c_take_mercury_request(void) {
    int r = g_mercury_request;
    g_mercury_request = -1;
    return r;
}

int win32_ui_get_command(void) {
    int cmd = g_pending_cmd;
    g_pending_cmd = 0;
    return cmd;
}

void c_machine_reset_devices(void) {
    c_host_input_discard();
    c_audio_discard();
}

void c_host_input_discard(void) {
    c_host_joy_reset();
    scancode_fifo_clear();
    g_keys = 0;
    g_pending_cmd = 0;
}
