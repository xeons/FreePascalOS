# Java games: GLFW, OpenAL, LWJGL and the Minecraft launcher

<!-- summary: The native side of Java games (Minecraft: Java Edition): GLFW's FreePascalOS platform, SDL 3's video and audio drivers, the Vulkan loader's window surfaces, OpenAL Soft's system sound backend, libffi's static trampolines, FreeType, shaderc and SPIRV-Cross, LWJGL 3.4.1's and 3.4.3's native libraries, the Minecraft launcher, and their tests -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md). The Java VM itself is the
OpenJDK port's (docs/architecture/openjdk.md).

## What a Java game needs from the system

Minecraft: Java Edition (and other LWJGL games) is a jar of Java code
over LWJGL, which reaches C libraries through JNI and libffi: GLFW for
the window, the OpenGL context and input; OpenGL itself (Mesa); OpenAL
for positional sound; stb for images and Vorbis; FreeType for text;
tinyfiledialogs for message boxes. The game's jars stay as Mojang ships
them; the system supplies every native library, built from source as
ports, and the launcher points LWJGL at them. Minecraft 26.1 and 26.2
use LWJGL 3.4.1 with GLFW; from 26.3 on the game uses Mojang's build of
LWJGL 3.4.3 ("3.4.3-mojang") with SDL 3 in GLFW's place, and with
shaderc, SPIRV-Cross, the Vulkan Memory Allocator and the Vulkan loader
for its renderer. Both are built, each release's natives in a folder of
its own. Minecraft 26.4.1's natives also include jemalloc (the launcher
selects the system allocator, so it is not ported) and no tinyfd.

## GLFW's platform

**The port** (`ports/graphics/glfw`, GLFW 3.4, zlib licence). GLFW
chooses a platform at `glfwInit`; the port adds one,
`GLFW_PLATFORM_FPOS` (0x00060006), in new files `src/fpos_*.c` over the
display server's C binding, `<freepascalos/windowing.h>`, and builds no
X11 or Wayland. `glfwGetVersionString` says "FreePascalOS".

- `fpos_init.c`: the connection, the platform table, the clipboard
  (text offered and given when asked; another program's read with a
  five-second wait), and a kernel event that `glfwPostEmptyEvent` sets
  so `glfwWaitEvents` (a wait on the connection's channel and that
  event) wakes.
- `fpos_window.c`: windows in pixels (the server's positions are
  logical units, 1/96 inch: converted with the display's scale),
  decorations and resizing as window flags, floating as TOPMOST,
  transparency as SURFACE_ALPHA, size limits, icons (RGBA to BGRA),
  iconify, maximize, attention, opacity; full screen sets the display's
  mode (`fpos_display_describe_mode` lists them) and asks the server for
  a full screen window, and restores both. OpenGL and OpenGL ES contexts
  come from Mesa's EGL (the native window is the `struct fpos_window`;
  `EGL_KHR_get_all_proc_addresses` gives every function), or OSMesa.
  Vulkan surfaces through `VK_FPOS_window_surface`.
- `fpos_events.c`: keys (scan code set 1, E0 keys plus 0x100) to GLFW
  keys and modifiers; characters; buttons, motion, the wheel, entering
  and leaving; focus, iconify, maximize, size, scale, close; drops of
  file lists (file:// URIs, %XX decoded) as `glfwSetDropCallback` paths.
  A broken connection closes every window.
- `fpos_pointer.c`: the pointer's shapes (GLFW's standard cursors onto the
  server's), pictures as cursors (`glfwCreateCursor`, up to 128 pixels),
  `glfwSetCursorPos` (moves the pointer), and the cursor modes:
  `GLFW_CURSOR_DISABLED` is the server's pointer lock (the pointer
  hidden and held, motion reported as deltas, `FPOS_POINTER_MOVE_LOCKED`),
  which GLFW adds into a virtual cursor position, as first-person games
  want; raw mouse motion is supported (the deltas are raw).
- `fpos_keys.c`: the scan code table, and key names from the keyboard
  layout: `glfwGetKeyName` asks the kernel what the key types at the plain
  level (`CallDescribeKeyCharacter`, 322; a German layout's Y key is
  named "z"), dead keys without their flag.
- `fpos_monitor.c`: displays and their modes, positions and work areas,
  content scale; gamma ramps are not available.

Joysticks and gamepads: `fpos_joystick.c` over `/dev/gamepads`
(docs/architecture/game-controllers.md), standard-layout pads with a
mapping of their own, others by GLFW's database.

Not there: gamma, mouse passthrough, the
frame size (the server draws frames and does not say their size), a
pointer confined to a window without hiding it (`GLFW_CURSOR_CAPTURED`
captures the pointer, close to it), a real refresh rate (60 Hz is
reported).

**Swap intervals.** `glfwSwapInterval` is EGL's; Mesa's platform paces
frames to N sixtieths of a second (docs/architecture/c-library.md,
"Windows for EGL"), as there is no vblank event yet.

**glfwtest** (`ports/graphics/glfwdemos`). `info` (the platform, displays,
modes, key names and scan codes), `triangle` and `es` (an OpenGL 3.2 core
and an OpenGL ES 3.0 context drawing a triangle that is read back,
intervals 1 and 0 timed, a resize) and `input` (a window that prints
every event, with keys for the disabled cursor, the hidden cursor, the
clipboard, full screen and pictures).

## OpenAL Soft's backend

**The port** (`ports/audio/openal-soft`, 1.25.2, LGPL-2.0-or-later). A
backend of its own, `alc/backends/freepascalos.cpp`, and every other one
turned off. Playback: "System Audio" opens `/dev/audio` (the default
output's alias: the kernel moves the stream when the default changes)
or a named `/dev/audioN`; the
mixer's format is set with `SET_FORMAT` (8, 16, 32-bit or float, up to
7.1, 8 to 192 kHz), and a thread keeps the stream's queue a few periods
ahead (`GET_QUEUED`), rendering a period whenever there is room; start
unpauses, stop discards what is queued; the clock latency is the queue
plus the device's (`GET_LATENCY`). Capture: "System Audio Input"
(`/dev/audioin`) or a named input or output monitor
(`/dev/audiomonitorN`), read only as much as is there, so stopping never
blocks. HRTF uses the built-in data set.

**altest** (`ports/audio/aldemos`). `info` (devices, EFX), `play F S`
and `move F S` (a looping tone, the source's offset polled), `capture DEV
S` (frames, peak, frequency by zero crossings).

## SDL 3's drivers

**The port** (`ports/devel/sdl3`, SDL 3.4.14, zlib licence) adds a video
driver and an audio driver, named `freepascalos`, chosen before the dummy
and offscreen ones. Built with them: the OpenGL, OpenGL ES 2 and Vulkan
renderers and the GPU API's Vulkan backend, and a joystick driver,
`freepascalos`, over `/dev/gamepads` (docs/architecture/game-controllers.md):
gamepads with rumble, trigger rumble, LEDs, touch pads and motion sensors.

**Video** (`src/video/freepascalos`). Like GLFW's platform it is a client
of the display server through windowing.h:

- `SDL_fposvideo.c`: the driver, the displays (the screen's mode and
  its modes), the event pump (the window's events turned into SDL's).
- `SDL_fposwindow.c`: windows (title, size, position, minimum and
  maximum, resizable, borderless, hidden, minimize, maximize, restore,
  raise, always on top, opacity, icon, flash, keyboard and mouse grabs),
  full screen (exclusive with mode changes, or desktop), the display
  server's dimensions sent back as SDL expects
  (`VIDEO_DEVICE_CAPS_SENDS_FULLSCREEN_DIMENSIONS`), and a framebuffer
  for SDL's software renderer.
- `SDL_fposkeyboard.c`: scancodes from the system's key codes, the
  keymap from the layout (`CallDescribeKeyCharacter`), text input events
  from the window's characters.
- `SDL_fposmouse.c`: cursors (system shapes and colour ones), relative
  mode through the display server's pointer lock, warping, the global
  pointer state.
- `SDL_fposclipboard.c`: text through the system clipboard.
- `SDL_fposopengles.c`: OpenGL and OpenGL ES contexts through SDL's EGL
  code on Mesa's EGL (`libEGL.so.1`, the window as the native window).
- `SDL_fposvulkan.c`: `VK_FPOS_window_surface` for the window, loading
  the system's `libvulkan.so.1`.

**Audio** (`src/audio/freepascalos/SDL_fposaudio.c`). Playback devices
are the system's outputs (`/dev/audio`, which follows the default output);
recording devices are `/dev/audioin` and each output's monitor
(`/dev/audiomonitorN`). SDL's formats map to U8, S16LE, S32LE and F32LE
at 8 to 192 kHz with up to eight channels; the device thread waits on the
queue's fill and records only what is queued.

**sdltest** (`ports/devel/sdldemos`): `info`, `gl` and `es` (contexts
read back), `render` (SDL's renderer), `vulkan` (an instance, the
window's surface, its presentation support and its extent), `input`
(keys, text, buttons, wheel and relative motion, the clipboard, full
screen) and `play` and `capture` (tones checked as altest's are).

## The Vulkan loader

**The port** (`ports/graphics/vulkan-loader`, Vulkan-Loader and
Vulkan-Headers 1.4.363, Apache-2.0) builds `libvulkan.so.1`, which finds
Mesa's ICDs (`/usr/local/share/vulkan/icd.d`). The system's window
surfaces are a WSI platform of the loader as QNX's screen surfaces are:
the extension `VK_FPOS_window_surface` (`vulkan_freepascalos.h`,
`VkWindowSurfaceCreateInfoFPOS` with the `struct fpos_window` of
windowing.h), the ICD surface `VkIcdSurfaceFreePascalOS` (platform 16),
`vkCreateWindowSurfaceFPOS` and the presentation support query in the
loader's tables, so each driver makes its own surface for the window.
LWJGL's `lwjgl-vulkan` has no natives: it loads the loader.

## shaderc and SPIRV-Cross

Minecraft 26.3's renderer compiles its GLSL to SPIR-V with shaderc and
turns it into the GLSL or other languages a backend needs with
SPIRV-Cross. **shaderc** (`ports/graphics/shaderc`, 2026.3, Apache-2.0)
is built with the glslang, SPIRV-Tools and SPIRV-Headers commits its
DEPS names (as extra sources) and installs `libshaderc_shared.so.1` and
`glslc`. **SPIRV-Cross** (`ports/graphics/spirv-cross`, the commit of
Minecraft 26.4's natives, Apache-2.0) installs the C API library,
`libspirv-cross-c-shared.so.0`.

## libffi and FreeType

**libffi** (`ports/devel/libffi`, 3.8.3, MIT): built static and position
independent, as LWJGL links it into `liblwjgl.so`. Closures (C function
pointers that land in Java code) need executable code per closure, and
the system lets no page be writable and executable at once. libffi's
static trampolines do it: a table of trampoline code in the library's
own text, mapped again read-execute from the file it was loaded from
next to a writable page of parameters, so the closure itself is plain
memory. Linux finds the file in `/proc/self/maps`; the port's `tramp.c`
finds it with `dl_iterate_phdr` (the loaded object holding the table,
and the table's file offset from the segment), and falls back to a
temporary file as on Linux. 3.8 adds call plans
(`ffi_call_plan_alloc`, ...), which LWJGL 3.4.3 calls through.

**FreeType** (`ports/graphics/freetype`, 2.14.1, FTL or GPL-2.0-or-later):
the shared library, with FreeType's own zlib, no bzip2, PNG, HarfBuzz or
Brotli; LWJGL's FreeType binding loads it. FTL is on the licence
allowlist (ports/licenses.txt) after reading it: binaries say they are
based in part on the FreeType Team's work, which the package's
description and licence files do.

## LWJGL's native libraries

**The port** (`ports/devel/lwjgl`, 3.4.1, BSD-3-Clause) builds what
LWJGL's Ant build builds for Linux, without Ant and a JDK:
`files/build-natives.sh` compiles the same sources with the same flags
and version script (`*org_lwjgl_*` and `JNI_On*` exported, nothing else),
against OpenJDK 25's `jni.h` and `jni_md.h` (two files fetched as
sources, used to compile only), and links:

- `liblwjgl.so`: core (memory, the dynamic linker, JNI helpers, the
  C library's functions, libffi calls and upcalls) with the system's
  `libffi.a`; its Linux parts (`org.lwjgl.system.linux`: dlopen, mmap,
  pthread, ...) with two patches: `process_vm_readv`/`writev` fail with
  ENOSYS, `gettid` is the C library's. liburing (io_uring) is left out:
  its Java classes find no native methods and nothing loads them unasked.
- `liblwjgl_opengl.so`, `liblwjgl_stb.so`, `liblwjgl_tinyfd.so`
  (tinyfiledialogs looks for zenity and the like; without them it asks on
  the console).

They go into `/usr/local/lib/lwjgl/3.4.1`, with links named as LWJGL
loads them to the system's GLFW, OpenAL Soft and FreeType.

**LWJGL 3.4.3** (`ports/devel/lwjgl343`) is built the same way, with C++
added for `liblwjgl_vma.so` (the Vulkan Memory Allocator, compiled with
LWJGL's settings: Vulkan functions passed in, Vulkan 1.4). Its natives
(core, OpenGL, stb, tinyfd, VMA) go into `/usr/local/lib/lwjgl/3.4.3`
with links by the names LWJGL loads its bundled libraries by
(`libSDL3.so`, `libshaderc.so`, `libspirv-cross.so`, and GLFW, OpenAL
Soft and FreeType as for 3.4.1). The SDL, shaderc and SPIRV-Cross
bindings have no natives of their own: LWJGL finds their functions in
those libraries and calls them through `liblwjgl.so`. Mojang's
`3.4.3-mojang` jars are 3.4.3's classes; the natives' JNI names are the
same.

A game uses a release's natives with:

    -Dos.name=Linux                       LWJGL knows no other Unix
    -Dorg.lwjgl.librarypath=/usr/local/lib/lwjgl/RELEASE
    -Dorg.lwjgl.opengl.contextAPI=EGL     GL functions from Mesa's EGL
    -Dorg.lwjgl.system.allocator=system   the C library's malloc
    -Dio.netty.transport.noNative=true    Netty without its Linux natives

**lwjgltest** (`ports/devel/lwjgldemos`) checks the libraries without a
Java VM, calling each JNI function by its exported name with what the VM
would pass: `core` loads GLFW through LWJGL's `dlopen` and names its file,
calls `glfwGetVersionString` with libffi, makes a closure that GLFW calls
back as its error callback, sorts with `qsort` and a closure comparator,
makes two thousand closures at once (several pages of trampolines) and
calls each, allocates through `LibCStdlib`, writes and reads back a PNG
with stb (after `LibSTB.setupMalloc`, as LWJGL's static initializer does)
and reads tinyfd's version; `gl` makes a GLFW window with an OpenGL 3.2
core context and calls `glGetString`, `glGetIntegerv`, `glClearColor`,
`glClear` and `glReadPixels` through `liblwjgl_opengl.so` with a JNIEnv
whose `reserved3` holds the context's functions, as LWJGL's
`ThreadLocalUtil` arranges. `-v 3.4.3` uses 3.4.3's folder and adds
`sdl` (`SDL_Init`, the video driver's name, an OpenGL window and its
context through LWJGL's `JNI.invoke*` functions, as the generated SDL
classes call them, and the same GL checks through
`SDL_GL_GetProcAddress`), `shaderc` (a vertex shader compiled to SPIR-V,
then back to GLSL by SPIRV-Cross) and `vma` (an instance and device of
the loader's first physical device, `vmaCreateAllocator` and a mapped
64 KiB buffer through `liblwjgl_vma.so`'s JNI functions).

## LWJGL 2's FreePascalOS platform

LWJGL 2 (`ports/devel/lwjgl2`, the 2.9.4 nightly of 2015-02-09, commit
e4b098c5) chooses its platform by `os.name`; it knows `FreePascalOS`
(`LWJGLUtil.PLATFORM_FREEPASCALOS`, `getPlatformName()` is
`freepascalos`, tested before Linux) and has its own implementation of
it (`files/src`, copied over the tree; the few changes to LWJGL's
classes are patches):

- `FreePascalOSDisplay` is Display and the input of Keyboard and Mouse:
  one window of the display server (`FreePascalOSWindowing`, JNI over
  `windowing.h`) whose client area is a surface of the mode's size. A
  resizable window gets a new surface when the user resizes it
  (Display.wasResized); full screen sets one of the server's display
  modes and asks for a full screen window; close, activation,
  minimizing and exposure become isCloseRequested, isActive, isVisible
  and isDirty; icons are given as ARGB pictures, cursors as pointer
  pictures (not animated). Gamma ramps, Pbuffers and Displays in AWT
  canvases are not available.
- Keys are the server's scan codes (set 1, 0x100 for E0 keys), which
  are LWJGL's (DirectInput's) key codes with 0x80 for E0 keys; typed
  characters come with the key. Buttons 1, 2, 3 (left, right, middle)
  are LWJGL's 0, 1, 2; a wheel notch is 120; y goes up from the bottom.
  A grabbed mouse is the server's pointer lock (hidden and held, motion
  as deltas), taken again when the window is activated; keys held are
  released when it loses the keyboard.
- OpenGL is Mesa's EGL (`FreePascalOSPeerInfo`,
  `FreePascalOSContextImplementation`): a config of the pixel format,
  a window surface, a desktop OpenGL context with ContextAttribs'
  version, profile and flags translated to EGL's; functions by name
  from `libGL.so.1`, then `eglGetProcAddress`.
- OpenAL is OpenAL Soft (`libopenal.so.1`, linked into the folder).
  Sys: alerts on the error stream, URLs opened with `browser`, no
  clipboard.

There is no Ant on the build machine: `files/build-java.sh` runs LWJGL's
generator (an annotation processor) over the templates with Temurin 8
and compiles and packs `lwjgl.jar` and `lwjgl_util.jar`, and
`files/build-natives.sh` compiles `liblwjgl64.so` as
`platform_build/linux_ant` would (the common and generated OpenAL and
OpenGL sources, Linux's OpenAL loader, `src/native/freepascalos` in
place of the X11 and GLX code; OpenCL, OpenGL ES and the AWT surface lock
left out).

## The Minecraft launcher

**mclauncher** (`userland/apps/mclauncher`, Games in the Start menu)
signs in, gets a game version ready and starts it. Nothing of the game
is in the system: everything comes from Mojang's servers for the player
who owns it.

**Signing in** (`McLauncher.Accounts`, `McLauncher.SignIn`). Microsoft's
device authorization grant: the launcher asks
`login.microsoftonline.com/consumers/oauth2/v2.0/devicecode` for a code
(scope `XboxLive.signin offline_access`), shows it with the page to enter
it at (Copy Code, and Open Page starts the browser), and asks the token
endpoint every few seconds until the player has signed in there - the
password is never typed into the launcher. Then Xbox Live
(`user.auth.xboxlive.com`, RPS ticket `d=TOKEN`), XSTS
(`xsts.auth.xboxlive.com`, relying party `rp://api.minecraftservices.com/`;
its refusals, such as an account without an Xbox profile or a child's,
explained), Minecraft's `login_with_xbox` (`XBL3.0 x=HASH;TOKEN`), the
entitlements (the game must be owned) and the profile (name and id).
The client id is an Azure application allowed to use Minecraft's
services, from the settings (`MinecraftLauncher/ClientId`); none is built
in. Only the refresh token is kept (`MinecraftLauncher/RefreshToken` in
the user's settings, which are the user's alone, 0600), replaced by the
new one each sign-in gives, deleted by Sign Out; the access tokens are
made again for every game.

**Getting a version ready** (`McLauncher.Versions`, `McLauncher.Rules`,
`McLauncher.Assets`, `McLauncher.GameFiles`, `McLauncher.Web`). The
version list (`piston-meta.mojang.com/mc/game/version_manifest_v2.json`),
the version's file (checked against the list's SHA-1), the client jar,
the libraries, the asset index and every asset
(`resources.download.minecraft.net/HH/HASH`) and the logging
configuration go into `~/.minecraft` in the layout every launcher shares
(`McLauncher.Paths`). Every download lands as `NAME.part`, its SHA-1
worked out as it arrives, and is renamed only when SHA-1 and size match;
a file already there is kept when they match (assets by size: their name
is their hash). Rules are evaluated with the system as `freepascalos`, so
Linux's, Windows' and macOS' native jars are left out (and any
`natives-*` classifier, and old-style `natives`); Maven names and paths
with `..`, absolute paths or control characters are refused. The
version's LWJGL is `org.lwjgl:lwjgl`'s version (or LWJGL 2's
`org.lwjgl.lwjgl:lwjgl`), a suffix such as Mojang's `-mojang` dropped to
name the release; a version on a release the system has no natives of
(`SystemLwjglReleases`: 2.9.4 for every 2.9 release, 3.2.2 for every
3.2 release, 3.4.1, and 3.4.3 with SDL 3), or on SDL 3 with a release
without it, is refused with the reason before anything big is fetched.
Old asset indexes want the assets under their names too: `"virtual":
true` (the `legacy` index of 1.6 and 1.7.2) gets them copied to
`assets/virtual/INDEX/NAME`, `"map_to_resources": true` (pre-1.6) to the
game folder's `resources/NAME`, and `game_assets` points there. Versions made from another
(`inheritsFrom`, modded) are not supported.

**Starting the game** (`McLauncher.Arguments`, `McLauncher.Launching`).
`java -Xmx -Xms`, the system's LWJGL options (above, with the folder
of the version's release), the version's VM
arguments, the logging argument, the main class and the game's
arguments, with their placeholders filled (`auth_player_name`,
`auth_uuid`, `auth_access_token`, `auth_xuid`, `user_type` msa,
`classpath`, `natives_directory`, ...; an unknown one is left as it is;
features such as demo mode and custom resolution off). Versions before
1.13 give their arguments as one string (`minecraftArguments`), and get
the VM arguments every launcher gave them (`-Djava.library.path`, `-cp`).
The heap is 2048 MB (setting `MemoryMegabytes`).

**Which Java** (`McLauncher.Runtimes`). A version asks for a release
(`javaVersion.majorVersion`; old files say nothing and are Java 8's:
1.16.5 and older say 8, 1.17 says 16, 1.18 to 1.20.4 17, later 21 and
25). The JDKs are found by the release files of `/usr/local/lib/jvm/*`
(openjdk.md, "Several JDKs: the layout"). The launcher takes the path
set for that release (`MinecraftLauncher/Java8`, `Java25`, ...), else
for a release after 8 the path in `MinecraftLauncher/Java` when the user
set one (the one setting before there were two JDKs), else for Java 8 a
Java 8 (exactly: LWJGL 2's games do not run on a newer one) and for
later releases the oldest JDK of that release or newer (Java 25 runs the
games made for 16, 17 and 21). Without one it says which package is
missing (openjdk8 or openjdk). The choice and its reason, and the LWJGL
natives used, are printed (`java ...`, `lwjgl ...`) and written to
`launcher.log` before the command. `mclauncher --runtimes` prints the JDKs it finds
(`runtime Java N VERSION HOME`) and ends.

**LWJGL 2** (Minecraft 1.12.2 and older). LWJGL 2 is not only natives:
its Java side has a platform of its own (Display, Keyboard, Mouse). The
lwjgl2 port's jars, built from the 2.9.4 nightly Mojang ships with a
FreePascalOS platform (below), replace Mojang's `lwjgl` and `lwjgl_util`
on the class path for every 2.9 release (1.7.10's 2.9.1 included; its
API is the same); jinput's jar stays (its natives are not needed: games
that do not use Controllers never load them). No `-Dos.name`: this LWJGL
knows `FreePascalOS`; `-Dorg.lwjgl.librarypath=/usr/local/lib/lwjgl/2.9.4`.

**LWJGL 3.2** (Minecraft 1.14 to 1.18, 3.2.1 or 3.2.2). Mojang's jars on
the lwjgl322 port's natives (`/usr/local/lib/lwjgl/3.2.2`), with the
options of LWJGL 3 (`-Dos.name=Linux`, the system allocator). 3.2's core
calls C through dyncall, which the port compiles in (dyncall 1.0, the
release whose headers LWJGL 3.2.2 carries); its callback thunks are in
writable and executable pages, which the Java VM's processes may map.
OpenGL's functions are looked up by name in Mesa's `libGL.so.1` (3.2 has
no EGL path; it looks for `glXGetProcAddress`, finds none and falls back
to the library's symbols). LWJGL prints "Incompatible Java and native
library versions" for each library: the jar carries the SHA-1 of
LWJGL's own Linux build, which these natives are not; it goes on.
Minecraft 1.13 (LWJGL 3.1.6) and 1.19 to 1.21 (3.3.x) have no natives
yet (TODO.md). It runs in the game folder in a process group of its
own, its output appended to `launcher.log` there after a line with the
command (the access token hidden).

**The window** (`McLauncher.MainWindow`, `McLauncher.Worker`). The work
is done by a thread (`TLauncherWorker`) the window looks at five times a
second; it lists the versions at once (no account needed), signs in,
and plays. The program prints what happens a line at a time
(`mclauncher.pas`), for tests.

**Tests.** `make mclauncher-test` (`tools/McLauncherTest`) checks the
plain units on the host against sample answers written for the test
(`tools/McLauncherTest/samples`: a version list, versions old and new
(1.7.10, 1.12.2 and 1.16.5 among them: their Java, LWJGL, class path and
arguments), the runtime choice over release files, an asset index and
old indexes' layouts, and Microsoft's, Xbox Live's and Minecraft's answers in
their documented shapes). In the guest the launcher lists Mojang's
versions over HTTPS (below); signing in and playing need a Microsoft
account that owns the game and a working JDK, and have not been run.

## The guest test

`make game-libraries-test` (`scripts/test-game-libraries.py`, also run by
`make test`) boots the system in its graphical session under KVM with a
USB tablet and mouse, HD Audio and a network card, and from the serial
console runs glfwtest (`info`, `triangle`, `es`, then `input` driven with
QEMU's keys, the tablet's clicks and wheel and the mouse's relative
motion under the pointer lock, full screen and back, the clipboard),
altest (a tone played through OpenAL recorded from the output's monitor
and measured by `soundinfo`; a tone from `tone` captured through
OpenAL), sdltest (`info`, `gl`, `es`, `render`, `vulkan`; `input` as
glfwtest's; `play` and `capture` as altest's), lwjgltest (`core`, `gl`,
and with `-v 3.4.3` `core`, `sdl`, `shaderc`, `vma`) and the launcher
(its window lists the versions, or says why not without a network).
With the openjdk8 and lwjgl2 ports' stages built (`LEGACY_JDK` and
`LWJGL2_STAGE` name others) it puts them on a second disk with
`tools/OpenJdkTest/java8/Lwjgl2Check.java` compiled by Java 8's javac,
and checks LWJGL 2 on Java 8: Display.create's OpenGL context on the
`freepascalos` platform, a frame read back with glReadPixels and seen in
QEMU's screen dump, a click (button 0, y from the bottom), keys (A,
right Control as an extended key, Up) through Keyboard, and an OpenAL
tone heard at 440 Hz on the monitor. With the lwjgl322 stage and LWJGL
3.2.2's jars from Maven Central (`LWJGL322_JARS`, default
`~/Downloads/sources`) `Lwjgl3Check.java` checks LWJGL 3.2 on Java 8: a
GLFW window's OpenGL 3.2 core context through LWJGL's own function
provider, a frame read back, a key through a dyncall closure, OpenAL's
device. Without them those two are skipped.
`GAME_TESTS` takes groups separated by commas: `glfw_contexts`,
`glfw_input`, `openal`, `sdl_contexts`, `sdl_input`, `sdl_audio`, `lwjgl`,
`launcher`, `lwjgl2`, `lwjgl322`.
