# RetroArch

<!-- summary: The RetroArch port (1.22.2): its FreePascalOS drivers (EGL and Vulkan context drivers on display server windows, keyboard and mouse input, the /dev/gamepads joypad driver, /dev/audio, the frontend's folders), the assets shipped, libOpenGL from Mesa, the test core and make retroarch-test -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## The port

`ports/emulators/retroarch` builds RetroArch 1.22.2 (GPL-3.0-or-later)
with its own configure script cross (`--host=x86_64-freepascalos`; the
patched `qb/qb.system.sh` names the system `FreePascalOS`, which turns on
`HAVE_FPOS`). Built in: OpenGL (the `gl`, `glcore` and `gl1` video
drivers), Vulkan, GLSL and slang shaders (RetroArch's own glslang and
SPIRV-Cross), networking with its mbedTLS (netplay, the online updater,
RetroAchievements), threads, zlib, FLAC, 7-Zip, the menus ozone, xmb,
rgui and glui. Turned off: X11, Wayland, KMS, SDL, Qt, FFmpeg, udev and
the Linux devices, and the core downloader and core info updater
(`--disable-update_cores`, `--disable-update_core_info`: cores come as
ports) and the assets updater (`--disable-update_assets`: the assets are
the package's).

Installed: `/usr/local/bin/retroarch`, `/usr/local/etc/retroarch.cfg`
(the global defaults; the user's own is `~/.config/retroarch/retroarch.cfg`),
the assets in `/usr/local/share/retroarch/assets` (from
retroarch-assets 1.22.0, CC-BY-4.0: ozone, xmb's monochrome theme, glui,
rgui, pkg with its fonts: Inter, M+, DejaVu, Droid Sans Fallback, Spoqa
Han Sans; the menu sounds are left out, being CC BY-NC), the Start menu
entry (`/usr/local/app/retroarch/program.info`, Games, the icon
`app-retroarch` drawn in `userland/data/icons/iconkit/gamelaunchers.py`)
and the test core.

**Desktop OpenGL's library.** RetroArch's GL drivers call OpenGL 1.1's
functions directly (only later ones go through `eglGetProcAddress`), so
they need a library that exports them. The system has no GLX; the Mesa
port builds `libOpenGL.so.0` (a patch adding
`src/mesa/glapi/openglapi`, made from the GLES 2 library's build: GL
1.0 to 4.5's entry points, as libglvnd's libOpenGL exports them,
dispatched through Mesa's shared glapi to whatever context EGL made
current), with a pkg-config file `opengl`. RetroArch's configure already
links `-lOpenGL` when GLX is off (`--disable-glx`). Any program that
links desktop OpenGL and makes its contexts with EGL can use it; the
same build makes `libGL.so.1` (pkg-config `gl`) over the same dispatch,
with the extensions' function names too, for programs and libretro
cores that link `-lGL` (docs/architecture/c-library.md).

## The drivers

All in the port's patches (new files, GPL-3.0-or-later as RetroArch):

- **Window** (`gfx/common/fpos_common.c`): one display server window
  through `<freepascalos/windowing.h>`, shared by both context drivers:
  created centred, resizable, its title, full screen
  (`FPOS_MANAGE_FULL_SCREEN`, and the display's mode changed when the
  full screen size asked for differs, put back on leaving), the screen's
  size and DPI for the menus' scaling, the pointer shown, hidden or
  locked. Its events are pumped every frame: keys (scan code set 1,
  extended keys +100h) through `input_keyboard_event` with their
  characters and modifiers (the menus and cores' keyboard callbacks
  both see them), pointer motion, buttons and the wheel, resizes
  (`fpos_window_set_surface`), focus (keys let go when it is lost), and
  closing. The menus and cores read the keys' state once a frame (the
  input driver's poll): a key pressed and let go between two polls
  stays down until one poll has shown it (`key_held`, `key_shown`), so
  a tap shorter than a frame is not lost (QEMU's `sendkey` holds a key
  10 ms: at 60 frames a second about half of them vanished before).
- **`freepascalos`** context driver (`gfx/drivers_context/fpos_ctx.c`):
  EGL on the window (Mesa's FreePascalOS platform), OpenGL 3.2 core or
  compatibility contexts (`gl`, `glcore`, `gl1`), swap intervals.
- **`vk_freepascalos`** context driver
  (`gfx/drivers_context/fpos_vk_ctx.c`): Vulkan through the loader and
  `VK_FPOS_window_surface` (`vkCreateWindowSurfaceFPOS`, added to
  `gfx/common/vulkan_common.c` as `VULKAN_WSI_FPOS`); the swap chain
  remade on resize. Lavapipe in QEMU; ANV on Intel graphics.
- **`freepascalos`** video driver (`gfx/drivers/fpos_gfx.c`), for cores
  that draw in software: the core's frame (RGB565 or XRGB8888, turned by
  the core's rotation) goes as it is to the top left of the window's
  surface, and the display server stretches it over the viewport as it
  composes (`fpos_window_set_surface_scaling`, display.md "Scaled
  surfaces"): nearest, or bilinear with `video_smooth`; the viewport
  kept to the core's aspect ratio or to whole multiples as the settings
  say, the rest of the window black. A Mega Drive frame is 320x224: one
  copy of 280 KB a frame and one scaling, where OpenGL through llvmpipe
  clears and draws the whole window (4 million pixels full screen at
  2560x1600) on eight threads and copies it to the surface, which the
  server then copies again. The menu is RGUI (other menus need
  OpenGL or Vulkan; RetroArch switches to RGUI itself), its picture
  (`set_texture_frame`, RGBA4444) laid over the frame by its alpha.
  Frames are paced to 60 a second with vsync on (the swap interval
  honoured), as Mesa's EGL on the system does. No shaders, overlays or
  on-screen notifications. It is the default when Mesa has no hardware
  driver for the machine: `config_get_default_video` asks
  `fpos_default_video_driver`, which opens an EGL display once and reads
  `eglGetDisplayDriverName` ("swrast": `freepascalos`, else `gl`; EGL
  says "swrast" too for a GPU whose screen fails Mesa's draw check,
  intel-graphics.md "Presenting GPU frames", so a GPU that draws nothing
  gets the software driver, not a blank `gl` window). The choice, and
  which of Mesa's drivers an OpenGL context draws with (`retroarch:
  OpenGL through EGL on Mesa's iris, 960x720`), are also printed on the
  standard error, which the session's log keeps without `--verbose`; a
  configuration that names a driver keeps it (a `retroarch.cfg` saved
  before this driver says `gl`: change Settings > Drivers > Video or
  delete the line). Cores that render with OpenGL or Vulkan switch to
  `glcore` or `vulkan` themselves (`driver_switch_enable`). It hands
  over the `freepascalos` input driver itself, so it starts the joypad
  driver too (`input_driver_init_joypads`, as the context driver does:
  RetroArch only does it for input drivers it starts); without one the
  menu's input read a NULL joypad driver on its first frame.
- **`freepascalos`** input driver (`input/drivers/fpos_input.c`): the
  keyboard (`rarch_key_map_fpos` in `input/input_keymaps.c` turns scan
  codes into RetroArch's keys, so the keyboard layout does not move
  bindings; typed characters come from the layout), the mouse (relative
  motion, absolute position, five buttons, both wheels), pointer and
  light gun devices from the pointer; grabbing the mouse is the server's
  pointer lock.
- **`freepascalos`** joypad driver (`input/drivers_joypad/fpos_joypad.c`):
  `/dev/gamepads` (docs/architecture/game-controllers.md), read every
  poll. Controllers keep their slot as their pad number. Standard-layout
  pads connect under the name "FreePascalOS Gamepad" with the pad's own
  name as display name, matched by the built-in profile in
  `input/input_autodetect_builtin.c` (South is RetroPad B, East A, West
  Y, North X, Guide the menu, triggers L2/R2 as axes 4 and 5), so every
  Xbox and PlayStation pad works without configuration; raw HID pads
  connect by name, vendor and product, for autoconfig profiles in
  `~/.config/retroarch/autoconfig` or bindings made in the menu. Rumble
  (strong = low frequency motor), and the sensor interface (the
  DualShock 4's and DualSense's accelerometer and gyroscope).
- **`freepascalos`** audio driver (`audio/drivers/fpos_audio.c`):
  `/dev/audio` (the default output, followed when it changes), float
  stereo at the rate RetroArch asks
  (dynamic rate control works on what `GET_QUEUED` says), the device
  queue sized to the latency setting; pause and resume.
- **`freepascalos`** frontend driver (`frontend/drivers/platform_fpos.c`):
  the folders (below), the system's name and version, the processor's
  model, the memory, the power state (the batteries' charge and whether
  charging), restarting RetroArch, the user's language from `LANG`.

Each driver is the first choice of its kind (`configuration.c`; the
video driver as above).

**Folders.** Cores in `/usr/local/lib/libretro` (where core ports
install them, `*_libretro.so`) and the user's own in
`~/.config/retroarch/cores` (both listed); core information in
`/usr/local/share/libretro/info` (the port `libretro-core-info`), or the
user's `info` folder without it; assets and filters from
`/usr/local/share/retroarch`. Everything the user or the online updater
writes is in `~/.config/retroarch` (`$XDG_CONFIG_HOME` honoured):
shaders, databases, cheats, overlays, autoconfig profiles, remaps and
configurations, playlists, saves, states, the system (BIOS) folder,
screenshots, thumbnails, logs. Shaders are not shipped (their licences
vary file by file): Online Updater > Update Slang Shaders (or GLSL)
downloads them into the user's shader folder over HTTPS; a port that
installs shaders into `/usr/local/share/retroarch/shaders` appears in
that folder as `system`. The file browser starts in the user's home.

## The test core

`files/testcore/testcore.c` (GPL-3.0-or-later), installed as
`/usr/local/lib/retroarch/testcore_libretro.so`, outside the core
folder so the menus do not offer it: 320x240 XRGB8888 colour bars with a
moving square and a bar for each held button, a 440 Hz tone at 48 kHz,
and log lines (through RetroArch's log, `[testcore] ...`) for the
content loaded (path, size, checksum), frames, joypad buttons and stick
crossings, keys from its keyboard callback, and rumble (on while B is
held). It loads any file ending in `.fptest`, `.txt` or `.bin`.

`make retroarch-test` (`scripts/test-retroarch.py`, KVM, the graphical
session, the firmware's framebuffer alone at 2560x1600 as on a laptop
whose graphics the kernel does not drive): a first start as from the
desktop (a home with no `retroarch.cfg`, no content, every driver the
default) running past its first frames with the joypad driver started
and the menu drawn; the same with a GPU that starts and draws nothing
(`FPOS_EGL_TEST_GPU_DROPS_DRAWS=1`): EGL's warning that it refused it,
"swrast" and `freepascalos` chosen, the menu drawn, and the test core's
colour bars on `gl`; the four menus drawn on `glcore` (screen dumps checked for a
menu where the desktop was) and the keyboard moving through ozone; the
test core on `glcore`, `gl` and `vulkan` with its colour bars on the
screen; on the default driver (with no setting: `freepascalos`, Mesa
being software in QEMU) its colour bars on the screen, its frames at 50
to 66 a second over 20 s (the core logs every 60th frame) and RetroArch's
processor time under 6 ms a frame (`ps -o cputimems`; about 1 ms under
KVM), the display server's printed; its tone recorded from `/dev/audiomonitor` and measured at
440 Hz; keys reaching it as RetroPad buttons and through its keyboard
callback; a virtual Xbox 360 pad (`gamepads inject`, as root through
`su`) configured by the built-in profile, its buttons and stick reaching
the core and the core's rumble reaching the pad; `sdltest gamepad` and
`glfwtest gamepad`. Screen dumps stay in `build/amd64/retroarch-test`.

## Not there yet

A microphone driver, the DSP and video filter plugins (not built), a
real refresh rate (60 Hz is assumed, as the display server does not say
one), RetroArch's LED driver for the pads' lights (player lights follow the slot instead).
See TODO.md, "RetroArch and emulation".
