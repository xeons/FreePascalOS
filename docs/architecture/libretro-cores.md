# libretro cores

<!-- summary: Emulators as libretro cores (ports/emulators): where they install, how they are built from upstream's Makefiles, the licence policy (open licences on the system disk, non-commercial ones never), the recompilers' memory policy, and the headless test frontend libretro-run with its freely licensed test content -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The frontend that plays
them (RetroArch) is a port of its own; this file is about the cores.

## Layout

A libretro core is a shared library exporting the `retro_*` functions
of `libretro.h`; a frontend loads it, hands it a game (the content) and
calls `retro_run` once a frame, taking pictures, sound and input
through callbacks. On FreePascalOS:

    /usr/local/lib/libretro/NAME_libretro.so    the cores
    /usr/local/share/libretro/info/NAME_libretro.info
                                                what each core is, its
                                                extensions and firmware
                                                (libretro-core-info)

Each core is a port in `ports/emulators/<port>` with a run dependency on
`libretro-core-info`. Firmware (BIOS files) is never shipped: the user
puts it in the frontend's system folder.

## Building

There are no releases for most cores: a port pins a commit's archive,
versioned `0.0.DATE` of that commit. Most are built with upstream's
libretro Makefile, `platform=unix`, through
`ports/helpers/libretro-core.sh` (`${PORTS}/helpers` in a port's steps):

    sh ${PORTS}/helpers/libretro-core.sh build ${SYSROOT} ${JOBS} DIR [MAKE ARGS]
    sh ${PORTS}/helpers/libretro-core.sh install ${STAGE}${PREFIX} CORE...

`build` runs make in `DIR` with the cross compilers (`--sysroot` of the
port's sysroot), `STRIP=true` (the package step strips); `install` puts
the cores in `lib/libretro`. A port that uses a helper is built again
when the helper changes (its fingerprint includes `ports/helpers`).
mGBA is built with its CMake (`BUILD_LIBRETRO`, `SKIP_LIBRARY`).

Upstream's Makefiles look at the build machine (`uname`) to decide what
the target has: on a Linux build machine they turn on Linux's physical
CD-ROM code or memfd mirrors. The ports switch those off with make
arguments (`HAVE_CDROM=0`, `LIGHTREC_CUSTOM_MAP=0`,
`HAVE_PHYSICAL_CDROM=0`), which is what the Makefiles do for the BSDs.
OpenGL renderers stay off (`HAVE_HW=0`, `DISABLE_OPENGL=1`) until the
frontend's OpenGL contexts are tested; the cores' software renderers
are used.

What the cores needed from the system was added there, not patched
around:

- the large file names (`fopen64`, `fseeko64`, ...) without mlibc's
  Linux option, and `NULL` as `__null` in C++ (Mesen, bsnes; mlibc
  patches 0015 and 0016);
- `libgcc.a` in shared libraries and `__cpu_indicator_init` exported
  (`__builtin_cpu_supports` in PCSX ReARMed; GCC patch 0002);
- `mkdir` of `/volumes` or a volume's root says EEXIST, so `mkdir -p`
  through them works (the runner's folders);
- POSIX shared memory: `shm_open` makes files in `/dev/shm`, which
  `/etc/fstab` mounts as a memory volume; a name under `/dev` that is
  no device is looked up in the file system, so the folder is reached
  (melonDS mirrors the DS's memory through two views of one object).

The portability patches are small: bsnes's `nall` is told FreePascalOS
offers what it uses on Linux; melonDS reads the faulting pc from the
`ucontext` as on Linux (the layout is Linux's) and takes the GNU
`strerror_r` as with glibc; Beetle PSX does not include
`<sys/syscall.h>` (there are no Linux system call numbers: its memory
mirrors come from `shm_open`). The runner calls `retro_init` before
setting the video, audio and input callbacks, as RetroArch does (Mesen
needs that order).

## Recompilers and the memory policy

A process may not have memory that is writable and executable at once,
nor make anonymous memory executable, unless it asks
(`FPOS_CALL_SET_MEMORY_POLICY`). The cores with recompilers ask, through
`<freepascalos/memory-policy.h>`, just before they allocate their code
buffer:

| Core | Recompiler | Call |
|---|---|---|
| BlastEm | 68000 to x86-64 | `fpos_allow_writable_code` in `alloc_code` |
| PCSX ReARMed | Lightrec (GNU Lightning) | `fpos_allow_writable_code` in `lightrec_plugin_init` |
| Beetle PSX | Lightrec | `fpos_allow_writable_code` before the code buffer is mapped |
| DOSBox Pure | dynrec (x86 to x86-64) | `fpos_allow_writable_code` before the cache is made executable |
| melonDS | ARM to x86-64 | `fpos_allow_writable_code` before the code area is made executable |

Writable code (not only dynamic code) is asked for because all of them
patch their code while it runs (block linking).

## Licences

A core's port keeps its own licence (GPL-2.0, GPL-3.0, MPL-2.0, Zlib,
MIT, ...; all on `ports/licenses.txt`). Only open-licensed cores may be
on the system disk (`ports/image.list`). Cores under non-commercial
licences (Snes9x, Genesis Plus GX, PicoDrive, FinalBurn Neo, MAME
2003-Plus, ...) are not ported yet; when they are, they are packages
only, marked with their real licence, and never in `image.list` or a
release image (TODO.md, "RetroArch and emulation").

## The test frontend: libretro-run

`tools/LibretroRunner` is a small libretro frontend in C with no window:

    libretro-run CORE [CONTENT] [-n FRAMES] [-i SCRIPT] [-o KEY=VALUE]
                 [-s SYSTEM] [-S SAVES] [-f FRAME.ppm] [--info]
                 [--state-check] [-v]

It loads the core, answers its environment calls (folders, core options
in all three versions with `-o` overrides, pixel formats, input
descriptors, the frame time and audio callbacks, logging), runs the
frames with the joypad script (`FRAME:BUTTON[+BUTTON]:COUNT,...`), and
prints `libretro-run: KEY: VALUE` lines: the last frame's size, an
FNV-1a hash of it as XRGB8888, how many colours it has and whether it is
a picture or one colour; the sound's frames, hash and peak; with
`--state-check`, whether a state saved, run on and loaded back gives the
same frame. Cores that render with OpenGL get a context from EGL
(surfaceless, Mesa) and a framebuffer object it reads back.

`scripts/test-libretro-cores.py` (`make libretro-test`, part of
`make test`) builds libretro-run for the guest, puts it, the test
content and the cores that are only packages (from their ports'
stages) on a second disk, boots the system in text mode and runs each
line of `tools/LibretroRunner/cores.list`: the core must run, show a
picture, play sound and restore states where the line asks, and its
last frame must match `tools/LibretroRunner/expected-frames.txt`
(`LIBRETRO_TEST_RECORD=1` records new frames; `LIBRETRO_TEST_ONLY`
picks cores). A core not built or content not downloaded is skipped.

The test content is freely licensed and never a commercial game or
firmware:

- `content/make-test-content.py` writes small programs for each console
  as machine code (an Atari 2600 and 7800 cartridge, a PC Engine
  HuCard, a Super NES LoROM, a Genesis cartridge, WonderSwan and Neo Geo
  Pocket cartridges, a Nintendo DS cartridge started directly, a DOS
  `.com` and a PlayStation PS-X EXE), each drawing colours and most
  playing a tone;
- `content/downloads.list` names downloaded test programs with their
  SHA-256 (the 240p Test Suite's NES, Game Boy and Game Boy Advance
  versions, GPL-2.0-or-later), fetched into `~/Downloads/sources`;
- Freedoom (the system disk's `freedoom` package) for PrBoom.

Cores that cannot run without firmware nobody may ship (Handy, Beetle
Lynx, Beetle PSX, Beetle Saturn) or have no test content yet (Beetle
VB) are only loaded (`--info`).

## The cores

| Core (port) | Systems | Licence | On the system disk | Tested in the guest |
|---|---|---|---|---|
| FCEUmm (fceumm) | NES, Famicom | GPL-2.0-or-later | yes | 240p suite, state |
| Nestopia UE (nestopia) | NES, Famicom | GPL-2.0-or-later | yes | 240p suite, state |
| Mesen (mesen) | NES, Famicom | GPL-3.0-or-later | yes | 240p suite, state |
| Gambatte (gambatte) | Game Boy, Color | GPL-2.0-only | yes | 240p suite, state |
| SameBoy (sameboy) | Game Boy, Color | MIT | yes | 240p suite, state |
| mGBA (mgba) | Game Boy Advance | MPL-2.0 | yes | 240p suite, state |
| bsnes (bsnes) | Super NES | GPL-3.0-only AND ISC | yes | HDMA gradient, state |
| BlastEm (blastem) | Genesis | GPL-3.0-or-later | yes (x86-64) | colours, tone, state |
| Beetle PCE Fast (beetle-pce-fast) | PC Engine | GPL-2.0-or-later | yes | colours, tone, state |
| Beetle SuperGrafx (beetle-supergrafx) | SuperGrafx, PC Engine | GPL-2.0-or-later | yes | colours, tone, state |
| Beetle PCE (beetle-pce) | PC Engine, SuperGrafx | GPL-2.0-or-later | no (package) | colours, tone, state |
| Stella (stella) | Atari 2600 | GPL-2.0-or-later | yes | colour bars, tone, state |
| ProSystem (prosystem) | Atari 7800 | GPL-2.0-or-later | yes | colours, tone |
| Handy (handy) | Lynx | Zlib | yes | loaded |
| Beetle Lynx (beetle-lynx) | Lynx | GPL-2.0-or-later AND Zlib | no (package) | loaded |
| Beetle NeoPop (beetle-ngp) | Neo Geo Pocket | GPL-2.0-or-later | yes | colours, state |
| Beetle Cygne (beetle-wswan) | WonderSwan | GPL-2.0-or-later | yes | colours, state |
| Beetle VB (beetle-vb) | Virtual Boy | GPL-2.0-or-later | yes | loaded |
| PCSX ReARMed (pcsx-rearmed) | PlayStation | GPL-2.0-or-later | yes | GPU bands, Lightrec |
| Beetle PSX (beetle-psx) | PlayStation | GPL-2.0-or-later | no (package) | loaded |
| Beetle Saturn (beetle-saturn) | Saturn | GPL-2.0-or-later | no (package) | loaded |
| melonDS (melonds) | Nintendo DS | GPL-3.0-or-later | yes | gradient, state, recompiler |
| DOSBox Pure (dosbox-pure) | DOS | GPL-2.0-or-later | yes | mode 13h, speaker, state, dynrec |
| PrBoom (prboom) | Doom | GPL-2.0-or-later | yes | Freedoom's demo, sound |

The cores on the system disk take about 65 MiB.
