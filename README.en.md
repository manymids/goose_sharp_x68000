# Goose Sharp X68000

*[日本語版 README](README.md)*

A Sharp X68000 emulator for Windows and Linux, implementing the CPU, memory, peripherals, and video rendering in the Goose language. It supports a window (Win32 on Windows, SDL2 on Linux) as well as an ARCL MCP server that can be driven from external tools over stdio. Development is based on a port from `arcl_windows_x68k`.

Compatibility work is ongoing. Boot and save/restore have been verified with Chourenjin 68K and the floppy-less X68000 version of Doom, but correct operation is not guaranteed for all software or against real hardware. The BIOS, CG-ROM, OS, games, and disk images are not included.

## Distribution layout

This folder is a source-distribution layout. It does not include a prebuilt exe, BIOS, media images, or development test/measurement tools.

```text
goose_sharp_x68000/
  README.md
  README.en.md
  THIRD_PARTY_NOTICES.md
  .gitignore
  src/
    main.goose           Entry point for startup, GUI, and ARCL
    main.build            C sources and the libraries for each system
    m68k_*.goose          CPU, MMU, disassembler
    mcp_server.goose      ARCL MCP
    mcp_args.goose        Reading MCP tool arguments
    launch_args.goose     Parsing launch arguments
    x68k_ahead.goose      Running copies of the machine ahead (worker threads / showing the window ahead)
    x68k_config.goose     Loading/saving GUI settings (INI)
    x68k_output.goose     Writing screens and sound to files
    x68k_*.goose          Devices, rendering, save state, shared services
    test_core.goose/.build Unit tests of the core
    x68k_bridge.c/.h      The C shared by both systems (ARCL line buffer, BIOS/RAM, disk requests, key input)
    x68k_bridge_win32.c   Windows: Win32 window, menus, input, audio output, files
    x68k_bridge_sdl.c     Linux: SDL2 window, input, audio output; POSIX files
    x68k_bridge_host.h    Declarations shared by the three above
    x68k_config.h         The CPU clock list (for the C menu)
    x68k_path.h           Conversion between UTF-8 paths and Win32 wide strings (as they are on Linux)
```

The startup examples below assume you build the exe at the project root and run it with that root as the current directory. `src` is where the source lives and is not normally used as the working directory for running the emulator.

## First launch

These steps assume Windows x64 (for Linux, see "Building and running on Linux"). First, build `src/main.goose` using the steps described later to produce `arcl_windows_x68k_goose.exe` at the project root. If you have a separately distributed exe, you can use it with the same layout.

Place a `keropi` folder in the **current directory** at launch time. This is the reference point regardless of where the exe itself is located.

```text
goose_sharp_x68000/
  src/                         Distributed source
  arcl_windows_x68k_goose.exe   Created after building
  arcl_windows_x68k_goose.ini   Created when the GUI runs
  keropi/
    iplrom.dat     Required: 131,072 bytes (128 KiB)
    cgrom.dat      Required: 786,432 bytes (768 KiB)
    sram.dat       Optional: 16,384 bytes (16 KiB)
```

You are responsible for obtaining the ROM files and confirming you have the rights to use them. The emulator can start without `sram.dat`; it will be saved to the BIOS directory on normal exit. RAM is 12 MB by default and can be set from 1 to 12 MB with `--ram`; the RAM-size field inside SRAM is set to match.

Launch from PowerShell after moving into this folder.

```powershell
Set-Location C:\work\goose_sharp_x68000
.\arcl_windows_x68k_goose.exe
```

On first launch, **FD0, FD1, and the HDD are all unset**. The emulator does not search for or auto-insert images from a particular game or a neighboring project. Select an image from the GUI's disk menu. The default settings are 10 MHz, 1x display scale, and an initial display width of 768.

You can also specify an alternate BIOS directory or a boot disk directly.

```powershell
.\arcl_windows_x68k_goose.exe --system-dir C:\MyROMs\keropi C:\Disks\boot.xdf
.\arcl_windows_x68k_goose.exe --clock 16 C:\Disks\system.hdf
```

## GUI operation

| Menu / Key | Action |
|---|---|
| File → Reset / F5 | Resets the machine; in the GUI, execution resumes |
| File → Pause / Resume / Pause key | Pause and resume (also with ARCL when the window is open) |
| File → Save Screenshot | Saves the screen as `x68k_<frame>.png` in the working directory |
| FD0 → Open / Eject | Insert/eject the boot floppy. A successful insert triggers a reset |
| FD1 → Open / Eject | Insert/eject the second floppy |
| HDD → Open / Eject | Insert/eject the SASI HDD. A successful insert ejects both floppies and triggers a reset |
| View → 1x / 2x Scale | Window display scale |
| View → Initial Screen | Initial display size setting, 768×512 / 512×512 |
| Clock | Change the CPU clock |
| CPU → 68000 / 68030 / 68040 / 68060 / 060turbo | Pick the machine: X68000 (68000), X68030 (68030), the X68030 with a 68040 and its FPU, the X68030 with a 68060 (experimental), or 060turbo (a 68060 with its FPU, MMU and local memory, experimental). Switching is like turning the power off and on: the machine resets and runs again (see [CPU menu](#cpu-menu-windows)) |
| Esc / Alt+F4 | Quit the GUI |

The actual on-screen resolution can change after boot depending on the guest's CRTC settings. Initial Screen only controls the initial display size; it does not lock the guest's video mode.

In addition to keyboard input, the arrow keys plus `Z` / `X` and Space / Enter are mapped to port 1 joypad input.

The mouse becomes the X68000 mouse (on the SCC) once captured: middle-click in the window, or choose Mouse > Capture Mouse. While captured the cursor is hidden and the left and right buttons reach the machine. Middle-click again, or move the focus away from the window, to release it. The Mouse menu sets the speed: Slow (1/4), Normal (1/2, the default) or Fast (1/1). The SCC handles the mouse only; RS-232C is not supported.

### CPU menu (Windows)

The CPU menu offers the same five machines as `--cpu`. Without `iplrom30.dat` (128 KB) and `rom30.dat` in the BIOS folder, 68030, 68040, 68060 and 060turbo are grey and can't be picked. 060turbo also needs `iplrom60.dat`; without it, picking 060turbo warns and does not switch. While ARCL (`--mcp`) has a window open, all five are grey.

Switching is treated like turning the power off and on.

- The current machine's SRAM is written back, the IPL ROM, SRAM (`sram.dat` for the X68000, `sram030.dat` for the X68030) and ROM30 of the picked machine are loaded, and the machine resets and runs again. A running program does not carry on.
- The clock goes back to the `--cpu` default (10 MHz for the X68000, 25 MHz for the X68030). The Clock menu can change it afterwards.
- Floppies and the HDD stay inserted. The X68000's SASI takes images up to 40 MB, so a larger HDD image is ejected, with a warning, when switching to the X68000.
- If the emulator was started with `--ext-mem`, the expansion RAM is there only while the machine is an X68030.
- The pick is saved as `cpu` in the INI file, and the next window launch without `--cpu` starts that machine. If the X68030 ROMs are gone by then, it starts the X68000.

## Save states (State menu)

The State menu's Save Slot 1-3 writes the machine state to `state1.x68s` .. `state3.x68s` in the working directory, and Load Slot 1-3 reads it back. They are files, so they survive exiting. A file saved by another version of the emulator is refused with a warning that names the file's version and this build's version.

## Saving GUI settings and priority order

By default, the GUI reads `arcl_windows_x68k_goose.ini` from the current directory. Settings are saved when you change the clock, display, or disks from the menu, and on normal exit.

The saved items are the BIOS directory, the FD0/FD1/HDD selections, the clock speed, the scale, the initial display width, the run-ahead frame count, and the machine picked in the CPU menu. Ejecting a disk is also saved. If a disk has been moved or deleted and can no longer be loaded, the emulator warns and starts without that media.

For the regular GUI, the priority order is **explicit launch arguments → saved GUI settings → defaults**.

- Specifying a disk as an argument ignores all saved media and boots with only that disk.
- `--no-disk` ignores all saved media and boots with nothing inserted.
- `--clock` / `--system-dir` / `--scale` / `--mode` / `--run-ahead` / `--cpu` each take priority over the corresponding saved value. Launching with `--cpu` does not change `cpu` in the INI file.
- The settings last used in the regular GUI are saved for the next GUI launch.
- **ARCL (`--mcp`) and headless mode (`--no-window`) neither read nor write GUI settings.** Launch arguments and ARCL operations take priority and are not affected by whatever clock or disk was last used in the GUI.

Example configuration. The file is UTF-8, and paths that are saved automatically are absolute (a file written in ANSI by an earlier version is converted when it is read). Relative paths you edit by hand are resolved against the current directory at launch time. The BIOS location can be changed either through this field or via `--system-dir`.

```ini
[gui]
version=1
clock_mhz=10
scale=1
screen_width=768
run_ahead=0
cpu=68000
bios_dir=.\keropi
fd0=
fd1=
hdd=
```

To reset to defaults, quit the application and move the INI file aside under a different name. Settings are saved by writing to a temporary file and then replacing the existing one; if the write fails, the existing settings are left intact. Use a current directory you have write permission to.

## Supported features

| Item | Implementation / Scope |
|---|---|
| CPU / RAM | Motorola 68000 (the X68030's 68030 with `--cpu 68030`; the X68030 with a 68040 and its FPU with `--cpu 68040`; the X68030 with a 68060 with `--cpu 68060`; a 68060 with its FPU, MMU and local memory with `--cpu 060turbo`), RAM 1 to 12 MB (default 12 MB). The X68030 takes 16 MB of expansion RAM with `--ext-mem` |
| Clock | 10 / 16 / 25 / 33 / 50 / 66 / 75 / 100 / 150 / 200 / 250 MHz |
| Video | TVRAM/GVRAM, CRTC, palette, sprites, BG, plane compositing |
| Peripherals | MFP, FDC, DMAC, SASI, RTC (RP5C15) |
| Floppy | FD0/FD1, raw `.2HD` / `.xdf`, DIM, D88. `.img` / `.bin` can also be selected as raw images |
| HDD | SASI, `.hdf` / `.hds`, up to 40 MiB. `.img` can also be selected from the GUI's HDD menu. On the X68030, internal SCSI ID 0, up to 1 GiB |
| Audio | YM2151 / ADPCM mixing, Mercury Unit (with `--mercury`), Win32 waveOut (Windows) / SDL2 (Linux) output |
| Screenshots | BMP / PNG output |
| Save states | In-process regular slots, named snapshots, and rewind |
| Extensions (arcl_windows_x68k compatible) | Sylvia (native sprites, `$EB7000`), Olivia (native 3D, `$EB5000`), Mercury Unit (PCM and YMF288, `$ECC000`, with `--mercury`) |

For disk arguments on the command line, `.hdf` / `.hds` are treated as an HDD, and everything else as a floppy. Writes the guest performs to a disk are kept in memory and are not written back to the original image file. GUI settings only remember the media selection; the file itself is re-read from disk the next time the emulator starts.

## Sylvia and Olivia (native sprites and native 3D)

Two of arcl_windows_x68k's extension devices sit at the same addresses here. They are specified in arcl_windows_x68k's `Sylvia_Sprite_Engine_Spec.md` and `Olivia_Polygon_Engine_Spec.md`. Both are drawn over the screen at the end of each frame, Olivia's 3D first (behind) and Sylvia's sprites on top. Their state is part of saved states and of run-ahead.

### Sylvia (native sprites)

This is the same device as arcl_windows_x68k's native sprites at `$EB7000`-`$EB7FFF`. A game copies RGB565 pictures from RAM into slots (256 of them, each up to 512x512) and queues them with a position, scale (8.8), rotation, flips, alpha and a blend mode (normal, add, subtract, multiply). At the end of each frame the queue is drawn in Z order over the whole screen. Once the game uses CONTROL `$40` (PRESENT), the last presented frame is drawn until the next one. The register layout is summarised at the top of [src/x68k_sylvia.goose](src/x68k_sylvia.goose). The slots and queues are part of a saved state.

It was checked pixel by pixel against arcl_windows_x68k's C code given the same register writes (rotation, scaling, flips, alpha, blending, PRESENT and STATUS reads included). There is one difference. When the game itself writes `$20` (draw the queue) to CONTROL, the queue at that moment is kept and drawn at the end of the frame, so replacing or deleting a picture later in the same frame changes what is drawn. arcl (px68k) draws it at once, and whether it stays depends on which scan lines are redrawn afterwards.

### Olivia (native 3D, N3D)

This is the polygon engine at `$EB5000`-`$EB5FFF`. A game loads models (vertices and faces) from RAM, sets up 16 matrices (Q16.16), the projection, a light and fog, and queues models, lists of draw items, and screen-space polygons and lines. The queue is drawn at the end of the frame with a 24-bit Z buffer. Point transformation (`$20`) writes its results to RAM. The L3 tool `x68k_n3d` shows the polygon and pixel counts of the last frame drawn, the viewport, projection, light, fog, view matrix and loaded models.

It was given the same command sequences as arcl_windows_x68k's C code in 260 scenarios (models, matrices, projection, light, fog, primitives, draw items, point transformation, PRESENT and more), and the screens, registers and RAM results match. There are three differences:

- When the game itself writes `$42` (draw) to CMD, the frame is drawn at the end of the frame, as with Sylvia, so POLY_COUNT and PIXEL_COUNT also change at the end of the frame.
- TIME_US (the time latched by `$43`) advances each frame by that frame's actual length. arcl advances it by a fixed frame rate per display mode.
- Drawing with or storing an out-of-range matrix slot (16 or more) uses an uninitialised matrix in arcl. Here it uses a zero matrix.

## Mercury Unit

With `--mercury`, the same Mercury Unit as in arcl_windows_x68k sits at `$ECC000`-`$ECDFFF`. arcl always has it; here it is off by default, and those addresses give a bus error as before. With it on:

- **PCM:** 16-bit values written to `$ECC080` (or `$ECC000`) are played. Mono or stereo, left/right mute and the rate (16-48 kHz) come from `$ECC091` or from the MU4 command (`$ECC090`), and the samples are dropped or repeated to fit 44.1 kHz. The volume is arcl's default (13).
- **FM:** a YMF288 (6 FM and 3 SSG voices) at `$ECC0C1`-`$ECC0C7`. Its timer interrupt is level 4, with the vector written to `$ECC0B1`. The rhythm section is silent; arcl cannot load its rhythm samples either.
- **DMA:** like arcl, channel 2 always answers an external request (OCR low bits 2) and sends the rest at once. Bit 0 of channel 2's CSR changes on every read, as in arcl.
- **State:** it is part of saved states and of run-ahead. A state saved with a different Mercury Unit setting is refused.

The same writes, elapsed time and mixing were fed to arcl's C code (fmgen's YMF288 and `mercury.c`) in 3,000 scenarios; the output samples (left and right), register reads, interrupts and vectors all match. The differences:

- When SSG-type envelope shape 8 is set after the key-on, arcl can read past the start of its table (the value is undefined). Here the first table entry is used.
- MU4's EXPCL / EXREQ timing table is not ported. Its effect cannot be read from outside in arcl either, so the sound and the readable values are the same.
- The FM timers advance once per scanline, as the YM2151's do. arcl advances them about every 200 cycles, so an interrupt can come up to one line (about 64 µs) later.
- A machine reset returns it to the power-on state. arcl initializes it once, when the program starts.

## X68030 (`--cpu 68030`)

With `--cpu 68030` the emulator starts as an X68030. The CPU is the 68030 integer unit, a MC68EC030 without a PMMU as in the real machine, matched instruction by instruction against the Musashi build (MAME version, 68030 mode) that arcl_windows_x68k uses for the X68030 (the comparison tools are in [tools/m30/](tools/m30/README.md)).

- **ROMs:** the IPL ROM is `iplrom30.dat` (`iplrom.dat` if it is missing). `$FC0000`-`$FDFFFF` holds `rom30.dat` (its first 8 KB is the internal SCSI ROM); when that ROM is missing from it, `scsiinrom.dat` is laid over the start. With neither, the IPL ROM is mirrored there. `$FA0000`-`$FAFFFF` mirrors the IPL ROM from `$FF0000`. As in arcl, the machine type `$DC` is written at `$FFFFFF` of the loaded IPL ROM. arcl also writes the main RAM size at `$FF09F8`, but that is the default SRAM boot address the IPL copies into a blank SRAM, so goose leaves it alone, as XEiJ does. The SRAM file is `sram030.dat`.
- **Clock:** 25 MHz when launched with `--cpu 68030` and no `--clock` (when the X68030 comes from `cpu` in the INI file, the INI clock is used). arcl defaults to 10 MHz, so pass `--clock 10` to compare the two under the same conditions.
- **Expansion RAM:** `--ext-mem` adds 16 MB at `$01000000` (TS-6BE16). Only then are addresses decoded with 32 bits; outside the expansion RAM they wrap to 24 bits.
- **Bus:** addresses below `$C00000` past the main RAM size give a bus error, and so do the I/O addresses in `$E80000`-`$EFFFFF` that no device answers (the 68000's table: the even byte of an 8-bit port, the external SCSI ROM at `$EA0000`, the MIDI board at `$EAFA00` and so on). This is as in XEiJ and unlike arcl, where they all read 0 and software that looks for a board by its bus error takes the board for present and hangs. A word access to an 8-bit port reaches the odd byte only, as on the 68000. TVRAM stays closed until bits 4-7 of CRTC R21 are set: reads give 0 and writes are dropped, except during the IPL's text setup, where the access is an address error. `$E8E00B` reads `$DC`.
- **Internal SCSI:** the SPC (MB89352) at `$E96020`-`$E9603F` is ported from arcl's `spc030.c`. The HDD image is a disk with 512-byte sectors at SCSI ID 0; selecting any other ID times out. It interrupts at level 1 with vector `$6C` and uses DMAC channel 1. There is no SASI at `$E96000`-`$E9601F`.
- **FDC:** as in arcl, after a reset the drives answer ready even with no disk (bit 6 of OPM register `$1B` switches this).
- **FPU and MMU:** neither (as XEiJ with `-copro0=0`). FPU (cpid 1) and other coprocessor instructions take the F-line exception, and the IPL writes "no FPU" at `$000CBD`. PMOVE to an MMU register changes nothing and reads 0, and addresses are not translated (`$000CBE` says no MMU). arcl skips FPU instructions and has a PMMU, so this differs from arcl.
- **State:** the 68030 and PMMU state and the expansion RAM are part of saved states and of run-ahead. A state saved on a different machine (68000 / X68030) or with a different expansion RAM setting is refused.
- **Debugger:** `arcl_registers` and the other tools show the registers in the 68000's form (SSP is whichever of ISP and MSP is in use). The disassembler is the 68000 one.

The differences from arcl (the same with `--cpu 68040`):

- Word and long accesses at odd addresses are split into bytes, as on the real machine. arcl returns 0 for such reads and drops such writes.
- Writes to ROM are dropped. arcl changes the ROM contents.
- arcl delays an MFP interrupt when the handler its vector points to is not ready yet; that workaround is not ported.
- SCSI writes go to the image every 512 bytes. arcl writes everything once the whole transfer has arrived, so only a write that is cut short ends differently. A write past the end of the image is a write error (arcl grows the image file).
- The only SCSI HDD is ID 0. arcl can put images on IDs 0-7.

### 68040 (`--cpu 68040`)

As in arcl, `--cpu 68040` is the X68030 machine with its CPU replaced by a 68040. The ROMs, devices, system port (`$E8E00B` still reads `$DC`), default clock (25 MHz) and `--ext-mem` are those of the X68030. The CPU is matched instruction by instruction against arcl's Musashi in 68040 mode.

- **Integer unit:** the instruction table is the 68030's, plus the 68040's MOVE16, CINV, CPUSH and PFLUSH; PMOVE takes the F-line exception. MOVEC reads and writes the 68040 registers (TC, ITT0/1, DTT0/1, URP, SRP, MMUSR), and CAAR is an illegal instruction. Cycle counts are Musashi's 68040 table.
- **MMU:** as in Musashi, addresses are translated whenever bit 15 of TC or the enable bit of an ITT/DTT is set (three-level tables with 4K/8K pages, no ATC). A failed table walk is not an exception: the address is used as is.
- **Exceptions:** a bus error stacks Musashi's 7-word frame (the 68000's shape); an address error stacks format A.
- **FPU:** Musashi's FPU (a subset of the 68881/68882) is ported: FMOVE (integer, single, double, extended and packed decimal), FINT, FINTRZ, FSQRT, FABS, FNEG, FGETEXP, FADD, FSUB, FMUL, FDIV, FSMUL and FSDIV (both kept at extended precision), FREM, FCMP, FTST, FMOVECR, FMOVE/FMOVEM of the control registers, FMOVEM (only the modes Musashi handles), FScc (Dn and (d16,An)), FBcc, and FSAVE/FRESTORE (an IDLE frame). Other instructions and addressing modes take the F-line exception, as in Musashi. Extended-precision arithmetic is rewritten from the IEEE 754 and MC68040 specifications in `src/m40_softfloat.goose` (80-bit extended precision). The rounding mode changes only when FPCR is written with FMOVE, and only the condition codes of FPSR change. Packed decimal goes through a double (17 digits), as in Musashi.
- **State:** the FPU and the 68040 MMU registers are part of saved states (state version 16). A 68030 state and a 68040 state do not load into each other.

Where the 68040 differs from arcl:

- arcl (Musashi's SoftFloat) may never finish FDIV or FSQRT of an unnormal (a nonzero exponent with the integer bit clear). This emulator normalizes it first and runs a fixed number of steps, so it does not hang.
- With a digit of 10-15 in a packed decimal, or with a negative k-factor and a large exponent, arcl's result is undefined (it reads past the end of a C string). This emulator reads past the end as 0.

### 68060 (`--cpu 68060`, `--cpu 060turbo`, experimental)

There are two 68060 setups. Both are the X68030 machine (its ROMs and devices, the system port `$E8E00B` still reading `$DC`, the 25 MHz default clock) with the CPU replaced by a 68060, built as the 68040 core plus the 68060's differences. They are matched instruction by instruction, by random tests, against the 68060 of windows_x68k_mcp, a px68k-based emulator that extends Musashi 4.60 to the 68060 (GPL-2.0-or-later; see [tools/m30/](tools/m30/README.md)).

| | `--cpu 68060` | `--cpu 060turbo` |
|---|---|---|
| FPU | none (a 68060 without an FPU, PCR `$04310102`) | yes (PCR `$04300100`) |
| MMU | none (writing TC does not translate) | yes |
| Memory | as the X68030; `--ext-mem` works | the board's local memory (from `$10000000`, `--local-mem 16\|32\|64\|128`, default 16 MB); no `--ext-mem` |
| IPL ROM | `iplrom30.dat` | `iplrom60.dat` (required; it does not fall back to `iplrom30.dat`) |

- **Integer unit:** instructions the 68060 lacks (MOVEP, CAS2, CHK2/CMP2, 64-bit MULx.L and DIVx.L, misaligned CAS) take the unimplemented integer instruction exception (vector 61), for an ISP (the software package in `060turbo.sys` and the like) to emulate. MOVEC handles the 68060 registers (SFC, DFC, CACR, TC, ITT0/1, DTT0/1, BUSCR, USP, VBR, URP, SRP, PCR); MSP, CAAR and MMUSR are illegal. SR has no M and no T0 (there is no MSP), and only T1 tracing. HALT and PULSE are there.
- **FPU (060turbo):** runs the instructions the 68060 has (FMOVE, FMOVEM, arithmetic, FSQRT, FINT/FINTRZ, FCMP, FTST, FBcc, FSAVE/FRESTORE and so on). Instructions it lacks (FSIN and the other transcendental functions, FMOVECR, packed decimal, FScc/FDBcc/FTRAPcc) take the unimplemented FP instruction exception, and data it does not handle, such as denormals, takes the unsupported data type exception (vector 55), for an FPSP to handle. Results follow the reference's SoftFloat in its 68K setting: the same rounding, NaNs and exception flags. On the plain 68060, FPU instructions take vector 11 with a format 4 frame.
- **MMU (060turbo):** a port of the reference's 68060 MMU (table walk; ATCs for instructions and data, 16 sets of 4 each; transparent translation; PFLUSH; PLPAR/PLPAW). A failure is a format 4 access error (vector 2, with the FSLW), and the instruction restarts from its start.
- **Local memory (060turbo):** addresses are taken as 29 bits (`$30000000` is the same memory). DMA does not see it, and a reset does not clear it. A 256 KB `iplrom60.dat` goes at `$FC0000` (its first half where ROM30 is); a 128 KB one goes at `$FE0000`, with ROM30 from `rom30.dat`.
- **Cycle counts:** from the tables in section 10 of the MC68060 User's Manual (M68060UM/AD Rev.1, 1994). They follow that section's assumptions (one instruction issued at a time, cache and ATC hits, aligned operands): superscalar pairing and the branch cache are not modelled, so timings tend to be slower than the real chip and are a guide only.
- **Exceptions:** address errors use format 2. On the plain 68060 bus errors use the 68040 form, as the reference does; on 060turbo they are format 4 access errors.
- **State:** the 68060 registers (PCR, BUSCR) and the FPU's internal state are a fourth record in saved states, and 060turbo's local memory goes in the expansion RAM section (the state version stays 16; ATCs are not saved and start empty after loading). 68060 and 060turbo states do not load on each other or on another CPU.
- **INI and menu:** the Windows CPU menu has 060turbo (without `iplrom60.dat` it warns and does not switch). In the INI file, `cpu=60060` means 060turbo.

Checked with the X68030 ROMs: two commercial software disks that run on the 68030 boot and run with `--cpu 68060`. For 060turbo there is no real `iplrom60.dat` here, so only a test setup with the X68030 ROMs under the name `iplrom60.dat` was tried: the same two disks run, and local memory survives a save and load. A real `iplrom60.dat`, `060turbo.sys` and Human68k have not been tried.

## ARCL MCP

Launch it from an stdio-capable MCP client as follows. It starts paused. Use `arcl_run` to execute a specified number of frames, or `arcl_resume` to continue running.

```powershell
.\arcl_windows_x68k_goose.exe --mcp --no-window --system-dir C:\work\goose_sharp_x68000\keropi
```

Example client registration. Change `command` and `--system-dir` to absolute paths for your environment. Specifying media is optional.

```json
{
  "mcpServers": {
    "x68000": {
      "command": "C:\\work\\goose_sharp_x68000\\arcl_windows_x68k_goose.exe",
      "args": ["--mcp", "--no-window", "--system-dir", "C:\\work\\goose_sharp_x68000\\keropi"]
    }
  }
}
```

Stdin/stdout use newline-delimited JSON-RPC, and diagnostics are written to stderr. If you drop `--no-window`, you can use the ARCL connection together with the on-screen display. In that case the GUI settings file is still not used.

The layers exposed by default are L0 and L1. To use debugging, device observation, snapshots, etc., pass `--mcp-layers all`, or a list such as `l0,l1,l2`. The basic execution-control and regular save tools are available regardless of the layer setting.

| Category | Main tools |
|---|---|
| Execution control | `arcl_status`, `arcl_run`, `arcl_pause`, `arcl_resume`, `arcl_reset` |
| Input / Display (L0) | `arcl_key`, `arcl_type`, `arcl_joypad`, `arcl_mouse`, `arcl_clear_input`, `arcl_input_state`, `arcl_input_macro`, `arcl_screenshot` |
| Console (L1) | `arcl_console_read`, `arcl_command`, `arcl_mount` |
| Debugging (L2) | `arcl_registers`, `arcl_read_mem`, `arcl_write_mem`, `arcl_step`, `arcl_breakpoint`, `arcl_disasm`, `x68k_run_ahead` |
| Device observation (L3) | `arcl_video`, `arcl_irq`, `arcl_dma`, `arcl_vram`, `x68k_opm`, `x68k_n3d` |
| Save state | `arcl_save_state`, `arcl_load_state` (named slots kept as files, or `path`), `arcl_snapshot` / `arcl_rewind` (L4, in memory) |

### ARCL common spec v0.6 (unified profile)

The server follows chapter 12 of `arcl_common_spec.md` (v0.6); `arcl_status` returns `arcl_spec: "0.6"`. In short:

- **Replies.** Success: `content` holds image blocks (if any) and one text block with the payload JSON, and `structuredContent` holds the same payload. A tool failure is `isError: true` with `{"error": {"code", "message"}, ...}`; codes are `bad_argument`, `unknown_key`, `layer_disabled`, `limit_exceeded`, `unsupported`, `not_found`, `path_denied`, `busy`, `internal`. Every reply, errors included, carries `machine` (`"x68k"`), `frame`, `state` and `running`.
- **Protocol errors.** An unknown tool, a tool whose layer is not enabled, and an argument of the wrong type (e.g. `"frames": "3"`) are JSON-RPC `-32602`. A line that is not JSON gets `-32700` with `id: null`, and the server carries on with the next line.
- **Addresses.** A JSON integer, or a hex string with `0x`, `$` or a trailing `h` (`"0x2000"`, `"$2000"`, `"2000h"`). A bare string such as `"2000"` is `bad_argument` (it used to be read as decimal, or as hex when it had a-f). Output addresses are `"0x"` + lower-case hex. Bytes are `data` (lower-case hex) for both `arcl_read_mem` and `arcl_write_mem` (`data_hex` still works for writing).
- **Save states.** `slot` is a name (`[A-Za-z0-9_-]`, 1-64 characters) kept as `<slot>.x68s` in the state folder (`--arcl-state-dir DIR`; default `arcl-state` beside the executable). It survives the process; the same name is overwritten. Or give `path` (inside an `--arcl-allow-root` folder) instead. The reply has `slot` and `path`. The old integer slots 0-9 are read as the names `"0"`-`"9"` (and are now files too); with no argument the name is `"0"`. Loading holds the keys, joypad and mouse buttons again that were held when the state was saved (`arcl_snapshot` and `arcl_rewind` do the same).
- **Limits.** `frames` above its limit (`arcl_run` 36000; `tap`, `arcl_type`, `arcl_audio_record` and `x68k_run_ahead` 3600) is `limit_exceeded`; below 1 it is `bad_argument`.
- **Host files.** The tools that take a `path` (`arcl_screenshot`, `arcl_audio_record`, `arcl_save_state` / `arcl_load_state`, `arcl_mount`, `arcl_host_dir`, `x68k_run_ahead`) can only touch the folders given with `--arcl-allow-root DIR` (repeatable); anything else is `path_denied`. Without the option that is the working directory only. Relative paths start at the first folder, and the `path` in the reply is absolute.
- **Input.** Key and button names are case-insensitive and replies use lower case (`enter` → `return`, `esc` → `escape`, `del` → `delete`, `ins` → `insert`, `bs` → `backspace`). A `tap` of `arcl_key`, `arcl_joypad` and `arcl_mouse` advances exactly `frames` frames. `arcl_mouse` has `action: tap`; `arcl_type` replies `typed` and `dropped` (characters with no key are skipped).
- **`arcl_input_macro`.** Steps are `{"tool": "arcl_key", "args": {...}}` (the old `{"op": "key", ...}` still works). All steps are checked first; the reply has `steps_completed`, `frames_used`, `results` (each step's reply) and, on failure, `failed_step` and `error`.
- **Renamed.** `arcl_run_ahead` is not a common verb, so it is listed as `x68k_run_ahead`; the old name can still be called.

A state file is about 16 MB plus the size of the inserted FD/HDD images (about 56 MB with a 40 MB HDD). It contains the media, so loading one needs no disk image. It can be read only by the build that wrote it. A damaged file, or one from another version, is refused with a reason and leaves the machine untouched.

### `arcl_screenshot`

The picture is an MCP image block (`{"type":"image","mimeType":"image/png","data":...}`). It also works right after `arcl_load_state` (the frame is redrawn from VRAM).

| Argument | Meaning |
|---|---|
| `x` `y` `w` `h` | The area to crop. Give all four; leave them out for the whole screen |
| `scale` | Integer magnification (1 to 16). Nearest neighbour only, so no colors are made up. Up to 480,000 pixels after scaling |
| `grid` | Draws magenta lines every `grid` dots of the source screen (needs `scale` 2 or more). `true` is 8 dots |
| `path` | Writes a file: PNG if it ends in `.png`, otherwise BMP |
| `inline` | Returns the PNG as an image block. Default `true`; `false` returns no picture |

The payload has `source_width` / `source_height` (the source screen), `x` `y` `w` `h` `scale`, `width` / `height` (the output size) and `path`. The `image_png_base64` field of v0.5 is gone (the image block replaces it). Without `path`, no file is written. An `arcl_screenshot` step of `arcl_input_macro` puts its image block in the macro's reply.

### `arcl_run` and `arcl_breakpoint`

Besides `frames` (default 1), `arcl_run` takes `until_break` (L2) and `text_match` (L1), as in `arcl_windows_x68k`. With `until_break: true` it stops when a breakpoint fires, and with `text_match` when that text newly appears on the console after the call (text already on screen does not count); `stop_reason` is then `breakpoint` (with what fired in `break`: `id` `type` `pc` `address` `size` `value` `is_write` and a one-sentence `description`; for a read or write, `address` / `size` / `value` are the whole access and `hit_address` the first byte inside the watched range; the same object is also under the old name `breakpoint`) or `text_match` (with the line in `matched_line`). Without `until_break`, breakpoints don't stop anything (`arcl_resume` and the GUI don't stop either).

`arcl_breakpoint` holds up to 8 breakpoints and watchpoints.

| `action` | Meaning |
|---|---|
| `add` | `type` (`exec` / `read` / `write` / `access`), `address`, `length` (default 1). Returns an `id` |
| `remove` | `id` set to the id that `add` returned (`bp_id` still works) |
| `clear` / `list` | Remove all / list them |

`exec` stops before the instruction at an address in the range runs; `read` / `write` / `access` stop after the instruction during which the CPU or DMA touched the range (instruction fetches don't count). `arcl_windows_x68k` can only stop between frames; this version stops at the instruction, and when it stops mid-frame, the next `arcl_run` carries on from there. Without `action`, it adds an `exec` at `address` (default: the PC), this version's original form. Copies made by `x68k_run_ahead` stop at breakpoints even without `until_break`. Saving and restoring state leaves the table alone.

### `arcl_mouse`, `arcl_input_state`, `arcl_audio_record`

- `arcl_mouse` takes `action` `move` with `dx` `dy` (does not advance time), `press` / `release` with `button` `left` or `right`, or `tap` (press, advance `frames`, release). Without `action` it still takes this version's original form (`dx` `dy`, and `left` / `right` set to 0 or 1).
- `arcl_input_state` returns every held key by its `arcl_key` name, and the mouse buttons and the motion not yet delivered. `arcl_clear_input` also releases the mouse buttons and drops that motion.
- `arcl_audio_record` takes `frames` (1-3600): it records while advancing that many frames and returns `frames_used` `peak` `rms` `silent` `first_sound_sample` (`null` when silent) `rate` `samples`, and `path` when given (WAV). The old `action` `start` / `stop` / `status` form still works: its `stop` also returns `seconds` and `rms`, and with `inline: true` puts the WAV, base64-encoded, in `audio_wav_base64` (up to 2 MB, about 12 seconds; longer recordings return `inline_omitted`, so use `path`).

### Key names for `arcl_key`

| Kind | Names |
|---|---|
| Alphanumeric | `a`-`z`, `0`-`9` |
| Basic | `space`, `return` (`enter`), `tab`, `backspace` (`bs`), `escape` (`esc`) |
| Cursor | `up`, `down`, `left`, `right` |
| Modifiers | `shift` (`lshift`), `ctrl`, `opt1`, `opt2` |
| Function | `f1`-`f10`, `xf1`-`xf5` |
| Editing | `home`, `delete` (`del`), `insert` (`ins`), `rollup`, `rolldown`, `undo`, `clr` |
| Mode | `caps`, `kana`, `romaji`, `code`, `hiragana`, `zenkaku` |
| Other | `help`, `break`, `copy` |
| Symbols | `minus`, `caret` (`equal`), `backslash` (`yen`), `at`, `leftbracket`, `rightbracket`, `semicolon`, `colon`, `comma`, `period`, `slash`, `underscore` |

Names are case-insensitive; replies and `arcl_input_state` use the first name of each row. `f12` and `scrolllock` are bound to emulator functions, so they are refused with an error instead of being sent. The X68000 has no `=` key: `equal` is the `^` key right of `-`. Characters can be entered with `arcl_type`, which covers every printable ASCII character.

### `x68k_run_ahead`

(Called `arcl_run_ahead` up to v0.5; that name still works but is not listed.) Runs copies of the machine ahead on worker threads and returns only the results. The machine itself (registers, memory, screen, sound, frame number) does not change. With `variants`, copies holding different inputs run in parallel.

| Argument | Meaning |
|---|---|
| `frames` | Frames to run (1-3600, required) |
| `keys` | Key names to hold (the same names as `arcl_key`, up to 8) |
| `buttons` | Joypad 1 buttons to hold (`up` `down` `left` `right` `a` `b`) |
| `path` | Where to save the screen after the run. PNG if it ends in `.png`, otherwise BMP |
| `variants` | An array of 1-8 objects with the `keys` / `buttons` / `path` above, each run on its own thread at the same time |

Each entry of `results` gives the frame number after the run, PC, SR, the data and address registers, the screen size, the number of pixels that differ from the screen the machine is showing now (`changed_pixels`, `null` if the size differs), the loudest sample during the run (`audio_peak`) and where the screen was saved. A copy that hits the breakpoint stops there with `hit_break` set to `true`.

```json
{"frames":240,"variants":[{"path":"stay.png"},{"buttons":["a"],"path":"fire.png"},{"keys":["space"],"path":"space.png"}]}
```

Each copy takes a copy of the machine state (about 3 MB), the RAM (12 MB by default) and the inserted disk images (a few to a dozen ms per copy).

### `arcl_disasm`

Disassembles 68000 instructions in Motorola syntax.

| Argument | Meaning |
|---|---|
| `address` | Start address. Defaults to the current PC |
| `count` | Number of instructions (1-256, default 8) |

In the response, `address` / `opcode` / `text` / `length` describe the first instruction, and `instructions` lists the address, bytes, text and length of each one.

```json
{"address":"0x00ff0010","opcode":"0x46fc","text":"MOVE #$2700,SR","length":4,
 "instructions":[{"address":"0x00ff0010","bytes":"46fc2700","text":"MOVE #$2700,SR"},
                 {"address":"0x00ff0014","bytes":"4ff900002000","text":"LEA ($00002000).L,A7"}]}
```

- Relative branches and PC-relative operands show the absolute target address.
- Forms the 68000 does not have, and line A / line F words (IOCS / DOS calls), are shown as `DC.W $ff09`. Call names are not decoded.
- Reading has no side effects: disassembling an I/O register address does not disturb the device. The same holds for `arcl_read_mem`.

Check the exact set of exposed tools and their arguments via `tools/list` on the connection. `arcl_save_state` writes a file (named slot or `path`), so a state can be resumed after the process has exited. Named snapshots (`arcl_snapshot`, up to 32; `action` `save`/`load`/`delete`/`list` and `name`, with the older `create`/`restore`/`snapshot_name` still accepted) and rewind (8 entries) are in-memory only.

A successful restore pauses execution and invalidates stale host input and pending audio playback. The saved MFP queue and joypad values are restored as part of the machine state. `arcl_screenshot` right after a restore redraws the frame from the restored VRAM. States resume at a frame boundary, so a state saved while stopped mid-frame at a breakpoint restarts that frame from its start when restored.

## Command line

```text
arcl_windows_x68k_goose.exe [options] [disk-image]
```

| Option | Meaning |
|---|---|
| `--system-dir PATH` | BIOS directory. Default is `<current directory>\keropi` |
| `--clock MHZ` | CPU clock. Default is 10 |
| `--scale 1\|2` | Initial window scale |
| `--mode 512\|768` | Initial display width. `512x512` / `768x512` can also be specified |
| `--run-ahead N` | Show the window N frames ahead (0-4) to cut the delay from input to screen. Default 0 (off). Also switchable from the Run-Ahead menu. The value is an upper limit: when frames would fall behind real time (at high clocks, for example) it is lowered automatically |
| `--no-disk` | Ignore saved media and boot empty |
| `--mcp` | Enable the ARCL MCP server. GUI settings are not used |
| `--mcp-layers LIST` | Layers to expose. e.g. `all`, `l0,l1,l2` |
| `--arcl-state-dir DIR` | Folder of the ARCL named save slots. Default `arcl-state` beside the executable |
| `--arcl-allow-root DIR` | Folder that ARCL `path` arguments may read and write. Repeatable (up to 8). Default is the working directory |
| `--no-window` | Don't open a window. GUI settings are not used |
| `--frames N` | End regular execution after N frames. Not used with ARCL |
| `--dump-frame PATH` | Destination for the BMP screenshot during regular execution. The `.bmp` extension is recommended |
| `--dump-after-frames N` | Frame at which the screenshot is taken. Default is 1200 |
| `--ram N` | Main RAM in MB (1 to 12). Default is 12. `arcl_windows_x68k` defaults to 2, so pass `--ram 2` to compare the two under the same conditions |
| `--mercury` | Attach the Mercury Unit (PCM and YMF288 at `$ECC000`). `arcl_windows_x68k` always has it, so pass it to compare the two under the same conditions |
| `--cpu 68000\|68030\|68040\|68060\|060turbo` | Machine. Default 68000. 68030 is the X68030; 68040 is the X68030 with a 68040 and its FPU; 68060 is the X68030 with a 68060, experimental; 060turbo is a 68060 with its FPU, MMU and local memory, experimental, and needs `iplrom60.dat` (see [X68030](#x68030---cpu-68030) and [68060](#68060---cpu-68060---cpu-060turbo-experimental)) |
| `--local-mem 16\|32\|64\|128` | 060turbo's local memory in MB (from `$10000000`; default 16) |
| `--ext-mem` | Attach the X68030's expansion RAM (16 MB at `$01000000`; 68030, 68040 or 68060, not 060turbo) |
| `--help` / `-h` | Show help and exit |

Example of running headlessly for a fixed number of frames and saving a screenshot. When using `--no-window` outside of ARCL, you need either `--frames` or `--dump-frame`.

```powershell
.\arcl_windows_x68k_goose.exe --no-window --system-dir .\keropi `
  --frames 1200 --dump-frame screen.bmp .\Disks\boot.xdf
```

## Building from source

You need the Goose compiler and standard library, plus an MSVC C/C++ build environment and the Windows SDK. The Goose compiler itself is not included in this source distribution. Run the build from a development PowerShell (or similar) where MSVC commands are available, from the **project root**.

```powershell
Set-Location C:\work\goose_sharp_x68000
goose build .\src\main.goose -o .\arcl_windows_x68k_goose.exe
```

Use a different output name for debug builds.

```powershell
goose build .\src\main.goose --debug -o .\arcl_windows_x68k_goose_debug.exe
```

Goose uses [src/main.build](src/main.build), located in the same folder as the source. The relative paths in `c_sources` and `c_include` assume this layout, so keep the files under `src` together. The C part is `src/x68k_bridge.c`, shared by both systems, plus `src/x68k_bridge_win32.c` (Win32) on Windows or `src/x68k_bridge_sdl.c` (SDL2 and POSIX) on Linux; it handles the window, input, audio playback, file dialog, directory listing and path conversion. The machine (CPU, peripherals, sound chips), writing screens and sound to files, and the GUI settings (INI) are Goose.

Using `-o` to output the exe at the project root also keeps the locations of `keropi` and the INI file clear at runtime. Even if you place the exe inside `src`, the reference point for the BIOS and INI files is the current directory at launch time, not the exe's own location.

This public-distribution layout does not include `tools/architecture/build.ps1` from the original development tree. Use the Goose commands above instead.

## Building and running on Linux

It also builds on Linux x64 (glibc 2.35 or later: Ubuntu 22.04, Debian 12 or later). It has been checked on Ubuntu 24.04. You need the Goose compiler (the Linux release, `brew install goose-lang`, or a build from source), gcc or clang, and the SDL2 development package.

```sh
sudo apt install build-essential libsdl2-dev
cd ~/work/goose_sharp_x68000
goose build src/main.goose -o ./arcl_windows_x68k_goose
./arcl_windows_x68k_goose
```

The executable has the Windows name without `.exe`. Where the BIOS goes (`keropi` in the working directory, or `--system-dir`), the INI file, the launch arguments and ARCL MCP are the same as on Windows. To register it with an MCP client, set `command` to the absolute path of the Linux executable.

The Linux window (SDL2) has no menus. For now, these keys and dropping a file stand in for them.

| Key / action | Effect |
|---|---|
| F5 | Reset |
| F11 | Switch the display scale between 1x and 2x |
| Pause | Pause and resume |
| PrintScreen | Saves the screen as `x68k_<frame>.png` in the working directory |
| F12 / middle click | Capture and release the mouse |
| Esc / closing the window | Quit |
| Dropping a disk image on the window | Insert it into FD0 and reset (`.hdf` / `.hds` go to the HDD) |

FD1, the clock, the CPU, the initial screen, run-ahead, the state slots and the mouse speed can't be changed from the Linux window. Set them with launch arguments (`--clock`, `--cpu`, `--mode`, `--run-ahead` and so on) or in the INI file (`cpu=68030` and so on for the CPU). Keys are mapped to the X68000 keys by their position on a Japanese keyboard.

A build that never opens a window (ARCL and `--no-window` only) needs no SDL2. Replace the line `c_libs_linux = ["SDL2"];` in `src/main.build` with `c_defines_linux = ["X68K_NO_SDL"];` and build. The unit tests are built this way, so they run without SDL2.

```sh
goose build src/test_core.goose -o ./test_core
./test_core
```

## Implementation and verification scope

| Location | Responsibility |
|---|---|
| [src/main.goose](src/main.goose) / [src/launch_args.goose](src/launch_args.goose) | Startup, GUI/ARCL event loop / parsing launch arguments |
| `src/m68k_*` | CPU instructions, MMU |
| `src/m30_*` | The 68030 and 68040 integer units and MMUs, the X68030 bus (checked against Musashi with [tools/m30/](tools/m30/README.md)) |
| `src/m60_*` | What the 68060 does differently from the 68040 (opcode table, unimplemented-instruction exceptions, MOVEC, RTE, tracing, cycle counts), and 060turbo's FPU (`m60_fpu.goose`) and MMU (`m60_mmu.goose`) |
| `src/m40_*` | The 68040 FPU, 80-bit extended-precision arithmetic (rewritten from the specifications), packed decimal conversion |
| `src/x68k_mfp/fdc/dmac/sasi/rtc.goose` | Peripherals (rewritten from the datasheets) |
| [src/x68k_dma_bus.goose](src/x68k_dma_bus.goose) | DMAC channel 1-3 transfers (through the MMU; the channel 0 FDC transfer lives in the MMU) |
| [src/x68k_adpcm.goose](src/x68k_adpcm.goose) / [src/x68k_opm.goose](src/x68k_opm.goose) | ADPCM (MSM6258, rewritten from the datasheet) / FM synthesis (YM2151, ported from ymfm, BSD-3-Clause) |
| [src/x68k_disk.goose](src/x68k_disk.goose) | FD (XDF, D88, DIM) and HDD images |
| [src/x68k_ppu.goose](src/x68k_ppu.goose) | Scanline processing and rendering composition (rewritten from the hardware specifications) |
| [src/x68k_emu.goose](src/x68k_emu.goose) | Frame progression and shared reset logic |
| [src/x68k_state.goose](src/x68k_state.goose) | Shared save logic for regular saves, snapshots, and rewind, including the copies of RAM and the disk images |
| [src/x68k_session.goose](src/x68k_session.goose) / [src/x68k_input.goose](src/x68k_input.goose) | Shared execution control and input handling across frontends |
| [src/x68k_sylvia.goose](src/x68k_sylvia.goose) / [src/x68k_olivia.goose](src/x68k_olivia.goose) | Sylvia (native sprites, `$EB7000`) / Olivia (native 3D, `$EB5000`) |
| [src/x68k_mercury.goose](src/x68k_mercury.goose) / [src/x68k_ymf288.goose](src/x68k_ymf288.goose) | Mercury Unit (PCM and MU4, `$ECC000`, rewritten from the specifications) / its FM+SSG chip (YMF288, rewritten on the ymfm tables) |
| [src/x68k_break.goose](src/x68k_break.goose) | The breakpoint and watchpoint table |
| [src/mcp_server.goose](src/mcp_server.goose) / [src/mcp_args.goose](src/mcp_args.goose) | JSON-RPC parsing, exposed tools, responses / reading tool arguments |
| [src/x68k_config.goose](src/x68k_config.goose) | GUI INI handling. Independent of machine save states |
| [src/x68k_ahead.goose](src/x68k_ahead.goose) | Running ahead (copies on worker threads / the screen shown ahead in the window) |
| [src/x68k_output.goose](src/x68k_output.goose) | Writing screens (BMP, PNG) and sound (WAV) to files, audio recording |
| `src/x68k_bridge.c` / `src/x68k_bridge_win32.c` / `src/x68k_bridge_sdl.c` | Shared part / Win32 / SDL2 and POSIX (window, input, audio device, file dialog) |

In the original development tree, release/debug CPU, device, save, lifecycle-management, and configuration tests have been run, along with confirming boot and save/restore for Chourenjin 68K and Doom. For configuration, separation from ARCL, CLI priority, the initial empty boot, and retaining the existing INI on a failed write have also been verified.

**This public-distribution layout does not include `test_*.goose`, the corresponding test `.build` files, `tools/architecture/`, or the development `ARCHITECTURE_*.md` files.** The verification described above was performed in the original development tree; it does not mean the same automated tests can be re-run from this folder alone.

A unit test of the core that needs neither BIOS nor disk images is included as [src/test_core.goose](src/test_core.goose). It checks CPU flag computation and instruction execution, exceptions, the key map used for typing, the FDC command tables, DMAC registers the RTC calendar arithmetic, the disassembler's output, breakpoints, the drawing and state round trip of Sylvia and Olivia, the Mercury Unit's PCM, DMA and interrupt, the X68030 bus and internal SCSI, the 68040 FPU, the 68060's exceptions, MOVEC and cycle counts, and 060turbo's FPU, MMU and local memory.

```powershell
goose build .\src\test_core.goose -o .\test_core.exe
.\test_core.exe
```

It prints `582 / 582 checks passed` when everything passes, and reports each failure and exits with status 1 otherwise. Building with `--debug` also enables the overflow and range checks.

## Troubleshooting and known limitations

- If the BIOS can't be found, check the current directory, the location of `keropi`, and the file names/sizes. Specifying an absolute path with `--system-dir` can also help narrow down the issue. There is no automatic fallback to ROMs from another project or next to the exe.
- If the GUI starts with an unintended disk, either launch with `--no-disk` or move the INI file aside after quitting. ARCL does not read the INI.
- If no audio device is available, the emulator warns and runs silently.
- Paths are handled as UTF-8, so non-ASCII names open, but their length is limited by Win32 `MAX_PATH` (260 characters), and Linux keeps the same limit.
- `arcl_screenshot`'s `path` gets PNG when it ends in `.png` and BMP otherwise (`arcl_windows_x68k` always writes PNG).
- `arcl_console_read` reads half-width characters only; kanji and kana come back as `?`.
- The emulator assumes a single registered machine instance. Core sharing across multiple instances, RS-232C, and full compatibility with every VRAM mode/piece of software are unsupported or unverified.
- CPU tracing (the T bit in SR) takes a trace exception after each instruction. When the instruction itself enters an exception, such as TRAP, no trace exception follows, unlike the real CPU.

When reporting a bug, please include the build type, operating system and environment, launch arguments, image format, reproduction steps, and logs or screenshots. There's no need to attach the BIOS or the game itself.

## License and provenance

This project is distributed under the **GNU General Public License, version 2 or (at your option) any later version (GPL-2.0-or-later)** (version 2 is in [LICENSE](LICENSE)). All previously non-commercial / GPL-incompatible components (Keropi/px68k peripheral & PPU code, FMGEN, and SoftFloat Release 2b) have been removed and replaced with Goose code rewritten from the specifications, or BSD-3-Clause (`ymfm`, [COPYING.ymfm](COPYING.ymfm)) / MIT (`Musashi`, [COPYING.musashi](COPYING.musashi)) code, plus BSD-3-Clause parts of MAME ([COPYING.mame](COPYING.mame)). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for details and [COMPAT_REPORT.md](COMPAT_REPORT.md) for compatibility verification results. Note the distinction between the Goose compiler's own license and this emulator's license.

Rights to the BIOS, CG-ROM, OS, games, and disk images belong to their respective rights holders. The source distribution does not include this actual data, nor any personal SRAM or configuration files.
