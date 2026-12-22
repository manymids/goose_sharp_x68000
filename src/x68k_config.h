#ifndef X68K_CONFIG_H
#define X68K_CONFIG_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

#define X68K_CPU_CLOCK_LIST 10, 16, 25, 33, 50, 66, 75, 100, 150, 200, 250
#define X68K_CPU_CLOCK_COUNT 11
/* The GUI settings themselves (the INI file) live in x68k_config.goose. */
#ifdef __cplusplus
}
#endif
#endif
