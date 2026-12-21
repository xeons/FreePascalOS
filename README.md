# FreePascalOS

A modern operating system written in Free Pascal (with inline assembly
where the hardware requires it), for 64-bit UEFI machines: x86-64 PCs
first, and AArch64 (QEMU's virt machine, the Raspberry Pi 4 and 5). The
kernel is layered in the style of Windows NT: a hardware abstraction
layer, a kernel core for scheduling and synchronization, and
executive-style subsystems (memory, objects, processes, I/O) on top. User
mode has its own desktop, libraries and programs, the Free Pascal and C
toolchains, and ports such as Lazarus, Mesa, Lua and SQLite.

- **Build and run it:** [docs/Building.md](docs/Building.md)
- **Use it:** [docs/Using.md](docs/Using.md)
- **How it works:** [docs/Architecture.md](docs/Architecture.md), an
  overview with an index of the topic notes in
  [docs/architecture/](docs/architecture/); also
  [docs/Graphics.md](docs/Graphics.md) (the GPU framework and drivers)
  and [docs/Lazarus.md](docs/Lazarus.md) (the LCL widget set and IDE port)
- **What is planned:** [TODO.md](TODO.md)

## Quick start

On an Arch based Linux system (other distributions: see
[Building.md](docs/Building.md#requirements)):

```
sudo pacman -S fpc fpc-src patch qemu-system-x86 edk2-ovmf mtools dosfstools \
    exfatprogs e2fsprogs ntfs-3g ntfsprogs python openssl terminus-font python-pillow freetype2 python-cairo
make -j8 && make userland && make system-disk
make run           # log in as user / user
```

## Screenshots

The desktop in the default theme, running in QEMU at 1280×800. They are
taken by `scripts/take-screenshots.py` from the plans in
[docs/screenshots/plans](docs/screenshots/plans), e.g.
`scripts/take-screenshots.py docs/screenshots/plans/sysinfo.json`.

| | |
|---|---|
| ![Tuxcat on Wikipedia](docs/screenshots/tuxcat-wikipedia.png) | ![Tuxcat running WebAssembly](docs/screenshots/tuxcat-webassembly.png) |
| Tuxcat, the web browser, on Wikipedia | Tuxcat running WebAssembly: a 394 byte module draws the Mandelbrot set ([source](docs/screenshots/pages)) |
| ![OpenGL gears and a Vulkan cube](docs/screenshots/gears-cube.png) | ![Lua and SQLite in the terminal](docs/screenshots/c-programs.png) |
| OpenGL gears and a Vulkan cube, rendered by the Mesa port | Ported C programs in the terminal: Lua and SQLite |
| ![A program that stopped responding](docs/screenshots/not-responding.png) | ![Files and the image viewer](docs/screenshots/files-viewer.png) |
| A program that stopped responding: End task or Wait, with the Task Manager | Files and the image viewer |
| ![A terminal running sysinfo](docs/screenshots/sysinfo.png) | ![Paint and the calculator](docs/screenshots/paint-calculator.png) |
| A terminal running `sysinfo` | Paint and the calculator |
| ![The Control Gallery](docs/screenshots/controls.png) | ![Doom with Freedoom](docs/screenshots/doom.png) |
| The Control Gallery: every control and common dialog, by category, with an event log | Doom (the doomgeneric port) playing Freedoom: Phase 1 |
| ![A taskbar button's thumbnail](docs/screenshots/taskbar-thumbnails.png) | ![The overview of the virtual desktops](docs/screenshots/taskbar-overview.png) |
| The taskbar: pinned programs, a button per window, a window's live thumbnail with its program's buttons, the desktop switcher | The overview (Super+Tab): the desktop's windows, and a tile for each virtual desktop to show, add, remove or drag a window onto |
| ![The Start menu with Notepad's recent items](docs/screenshots/start-menu.png) | ![The Start menu's search](docs/screenshots/start-menu-search.png) |
| The Start menu: pinned and most used programs, Notepad's recent item list, the places and the power button, on a translucent frame | The Start menu's search: programs, Control Panel pages and documents in groups, the top hit ready for Enter |
| ![The Log Viewer](docs/screenshots/logviewer.png) | ![The Control Panel's Processors page](docs/screenshots/control-panel-processors.png) |
| The Log Viewer: the channels of the system's log, the Security channel's log-ons and su, a record's details | The Control Panel's Processors page: two packages of two cores with two threads each, how busy each is |
| ![The task manager's Performance tab](docs/screenshots/task-manager-performance.png) | ![The task manager's scheduling columns](docs/screenshots/task-manager-scheduling.png) |
| The task manager's Performance tab: a graph per processor, grouped by package and core, and the processor's summary | The task manager's scheduling columns (priority class, QoS, policy, affinity, group, processor, switches) and a process's threads |
| ![The Control Panel's Power page](docs/screenshots/control-panel-power.png) | ![The Lazarus IDE](docs/screenshots/lazarus.png) |
| The Control Panel's Power page: the power profile, the battery, how the processors' clocks are driven | The Lazarus IDE (the port of Lazarus 4.8 on the system's own LCL widget set): the lclpaint sample's form in the designer, its source in SynEdit and the object inspector |
| ![The Wi-Fi pop-up](docs/screenshots/wifi-popup.png) | ![The Control Panel's Wi-Fi tab](docs/screenshots/wifi-control-panel.png) |
| The taskbar's Wi-Fi pop-up on the simulated radio (simradio, wifisim's access points): the networks with signal, security and band, the joined one first | The Control Panel's Network page, Wi-Fi tab: the networks found and the connection (WPA3 over SAE, an address by DHCP) |
| ![The Media Player](docs/screenshots/media-player.png) | ![The Media Player in the dark theme, full screen](docs/screenshots/media-player-full-screen-dark.png) |
| The Media Player: VP9 video and Opus sound from a WebM file, the playlist docked beside the video, the information panel under it (frames decoded, shown, dropped, the decoder's speed), the seek bar and the controls | The Media Player full screen in Contour's dark theme, the controls shown while the pointer moves |
| ![The battery pop-up](docs/screenshots/battery-popup.png) | ![The installer](docs/screenshots/installer.png) |
| The taskbar's battery pop-up on a laptop with two batteries: the charge, the power mode switcher, and each battery's capacity, health and charge cycles | The installer's first page: language, region, keyboard, disk, user and packages, then a summary before anything is written |
| ![The Open dialog](docs/screenshots/open-dialog.png) | ![RetroArch](docs/screenshots/retroarch.png) |
| Notepad's Open dialog, in the style of Windows XP's: the places bar, the folder chooser and the file types | RetroArch, ported, in its main menu |
| ![Solitaire](docs/screenshots/solitaire.png) | ![Checkers](docs/screenshots/checkers.png) |
| Solitaire | Checkers |
| ![Shardfield](docs/screenshots/shardfield.png) | ![Stackwell](docs/screenshots/stackwell.png) |
| Shardfield, an asteroid shooter | Stackwell, a falling-block puzzle |
| ![The Minecraft launcher](docs/screenshots/minecraft-launcher.png) | |
| The Minecraft launcher, which runs Minecraft Java Edition on the OpenJDK port | |

The gears, the cube, Doom and the C programs need the C toolchain (`make
c-toolchain`); without it `make system-disk` leaves those ports out.

## What it has

Each line links to the notes that describe it.

**Kernel**
- A UEFI loader (disk, HTTP or TFTP network boot) and a higher-half kernel
  with interrupt priority levels, spin locks and kernel memory protection
  ([boot](docs/architecture/boot.md), [kernel memory](docs/architecture/kernel-memory.md)).
- A preemptive scheduler on several processors: per-processor queues,
  hybrid processors, quality of service, real-time policies, group
  limits, isolation, priority inheritance
  ([scheduling](docs/architecture/scheduling.md)); clocks, timers, idle
  states, processor performance and suspend to RAM
  ([clock and power](docs/architecture/clock-power-processors.md),
  [ACPI](docs/architecture/interrupts-acpi.md)).
- Processes with their own address spaces, ASLR, shared libraries,
  threads, users and permissions, debugger support, and an object
  namespace ([processes](docs/architecture/processes.md),
  [process control](docs/architecture/process-control.md)).
- An NT-style I/O manager with AHCI, NVMe, virtio, USB (xHCI, mass
  storage, keyboards, mice) and SD card drivers
  ([I/O](docs/architecture/io.md)); FAT, exFAT and ext2/3/4 read-write,
  with ext3/ext4 journaling, and NTFS, APFS and HFS+ (read-only unless a
  setting or kernel option allows writing)
  ([file systems](docs/architecture/file-systems.md),
  [disks and partitions](docs/architecture/disks-partitioning.md)).
- USB4 and Thunderbolt ([USB4](docs/architecture/usb4-thunderbolt.md)),
  Bluetooth with Intel controllers, audio and input devices
  ([Bluetooth](docs/architecture/bluetooth.md)), webcams (UVC) and laptop
  microphones ([cameras](docs/architecture/cameras.md)), Xbox and
  PlayStation controllers ([game controllers](docs/architecture/game-controllers.md)).
- Laptop support: batteries and charge limits, suspend to idle and to RAM,
  precision touchpads with gestures, keyboard backlights, ambient light
  sensors and the embedded controller
  ([laptop platform](docs/architecture/laptop-platform.md),
  [touchpad](docs/architecture/touchpad.md),
  [real hardware](docs/architecture/real-hardware.md)).
- A TCP/IP stack (IPv4 and IPv6, TCP, UDP, DHCP, DNS, multicast,
  connection sharing) ([networking](docs/architecture/networking.md)), with
  Intel and Realtek Ethernet drivers
  ([network drivers](docs/architecture/network-drivers.md)) and Wi-Fi up to
  WPA3 and enterprise authentication on Intel AX210/AX211, Realtek and
  MediaTek cards ([wireless](docs/architecture/wireless.md)).
- A graphics framework with KMS and GEM, virtio-gpu, and Intel and AMD
  drivers in progress ([Graphics.md](docs/Graphics.md)); HD Audio and HDMI
  audio ([sound](docs/architecture/sound.md)).

**User mode**
- The Free Pascal runtime library on the system's own target, a native
  `fpc` on the system ([toolchain](docs/architecture/toolchain.md)), and a
  C and C++ toolchain (GCC or Clang with mlibc)
  ([C library](docs/architecture/c-library.md)).
- A service manager, sessions, settings, time zones and a system log
  ([services](docs/architecture/services-settings.md),
  [diagnostics](docs/architecture/diagnostics.md)).
- A shell, recreations of the GNU core utilities, and grep, sed, find,
  diff, less, ps, top, wget, ssh and the network tools
  ([userland](docs/architecture/userland.md)).
- Libraries for TLS 1.3, QUIC and HTTP/1.1-3, SSH, compression and
  archives, images, audio and video (FLAC, Opus, MP3, VP8, VP9, AV1),
  JSON, XML, CSS, SVG, PDF (parsing, encryption, fonts, JPEG 2000 and
  JBIG2, rendering, text), a JavaScript engine and a WebAssembly engine
  ([TLS, QUIC, HTTP](docs/architecture/tls-quic-http.md),
  [PDF](docs/architecture/pdf.md),
  [media](docs/architecture/media.md),
  [JavaScript and WebAssembly](docs/architecture/javascript-wasm.md)).
- A web engine and the Tuxcat browser, with a process per site
  ([web engine](docs/architecture/web-engine.md),
  [browser](docs/architecture/browser.md)).

**Desktop**
- A display server with a composited desktop, the Contour theme (light
  and dark, accent colours), a taskbar with grouping, thumbnails and
  virtual desktops, tray icons for the network, Wi-Fi, Bluetooth, sound
  and the battery (with a power mode switcher and battery health), and a
  Start menu with search, recent item lists and a classic style
  ([display](docs/architecture/display.md),
  [desktop shell](docs/architecture/desktop-shell.md),
  [controls](docs/architecture/controls.md),
  [applications](docs/architecture/applications.md)).
- Files, Notepad, Paint, a terminal, the Task Manager, the Log Viewer,
  the Control Panel, an image viewer, a PDF viewer, a calculator, the
  Media Player and an installer, with Windows XP style common dialogs
  ([applications](docs/architecture/applications.md),
  [installer](docs/architecture/installer.md)); games: solitaire,
  checkers, blackjack, Shardfield and Stackwell
  ([games](docs/architecture/games.md)); the Lazarus IDE on the system's
  own LCL widget set ([Lazarus.md](docs/Lazarus.md)).
- Ports built into packages with `pkg` to manage them: Mesa (OpenGL and
  Vulkan), Lua, SQLite, Doom, RetroArch with dozens of emulator cores,
  OpenJDK with LWJGL (and a Minecraft launcher) and more
  ([ports](docs/architecture/ports-packages.md), [ports/README.md](ports/README.md),
  [RetroArch](docs/architecture/retroarch.md),
  [OpenJDK](docs/architecture/openjdk.md),
  [Java games](docs/architecture/java-games.md)).

**Testing**
- Kernel self tests on every boot, about 500 user mode checks
  (`coretest`), whole-system tests driven through the emulated keyboard
  and mouse, and host tests of the libraries against reference
  implementations, all run by `make test`
  ([Building.md](docs/Building.md#testing)).
- GitHub Actions builds every push in an Arch Linux container and boots
  it under QEMU; a release run (started by hand) also builds the ports
  and publishes USB and installer images for the version in
  `shared/SystemVersion.pas` ([versions](docs/architecture/versions.md)).

## Source layout

```
boot/        The UEFI loader (uefi/), the native AArch64 boot (native/),
             the USB stick's boot menu (usb/)
hal/         The hardware abstraction layer, per architecture
kernel/      core/ (priority levels, locks, scheduler, clock, panic),
             memory/, objects/, processes/, io/, filesystems/, network/,
             wireless/, power/, firmware/ (ACPI), drivers/ (bus, storage,
             usb, input, serial, network, graphics, sound, virtio, ...),
             debug/, and the boot-time self tests (Kernel.*SelfTest)
shared/      Definitions the loader, kernel and userland share (the
             system call ABI, ELF, boot information, device trees)
rtl/         The runtime library's system units: freestanding/ for the
             loader and kernel, fpc/ for programs
userland/    lib/ (libsystem, libcontrols, libweb, ...: one folder per
             library), apps/ (desktop programs), system/ (services and
             session programs), commands/ (command line tools), tests/,
             data/ (files for /etc, fonts, icons, pointers)
toolchain/   The Free Pascal target patches (fpc/), the C toolchain and
             mlibc, the C headers made from Pascal declarations
ports/       The ports tree (port.toml files and patches)
tools/       Host programs: test drivers and converters
scripts/     Image builders, QEMU launchers, test runners, the ports tool
firmware/    Device firmware from linux-firmware, with its licences
docs/        The documentation
```

## License

FreePascalOS is licensed under the **GNU General Public License, version 3 (GPLv3)**, with additional permissions granted to designated components under the **FreePascalOS Platform Linking Exception (FPOS-PLE), Version 1.0**.

The exception permits independent applications targeting FreePascalOS to be developed and distributed under licensing terms of their choice, including proprietary, commercial, and open-source licenses. Applications may utilize system calls, public APIs, and statically or dynamically link against covered system libraries and runtime components without becoming subject to GPLv3 solely as a result of such use.

The additional permissions are specific to the FreePascalOS operating system environment, including supported forks, virtualized instances, and emulated environments. They do not extend to applications targeting other operating systems or to the incorporation of covered libraries into unrelated proprietary software.

FreePascalOS itself, its covered system components, and modifications to their implementations remain subject to GPLv3.

See [LICENSE](LICENSE) and [LICENSE.exception](LICENSE.exception) for the complete licensing terms.

## Licenses of included material

The console font in `kernel/debug/Debug.ConsoleFont.inc` is generated from
Terminus (ter-116n), distributed under the SIL Open Font License 1.1; the
license is in `kernel/debug/Debug.ConsoleFont.LICENSE`.

The system volume carries Terminus (`/lib/fonts/terminus`, SIL Open Font
License 1.1) and the outline fonts kept in `userland/data/fonts` (DejaVu,
Liberation, Noto, Source Sans 3, Cantarell, Roboto, Open Sans, Hack,
Inconsolata, the URW base 35 and Droid Sans Fallback, under the SIL OFL
1.1, the Bitstream Vera licence, MIT, AGPL 3.0 with URW's font exception
and Apache 2.0; `userland/data/fonts/MANIFEST` lists them), each family with
its licence and source in the same directory.

The browser's content blocker (`userland/lib/contentblocking`) translates
the filter engine of uBlock Origin (https://github.com/gorhill/uBlock,
Copyright (C) 2014-present Raymond Hill, GPLv3); the units derived from
it say so in their headers. The filter lists the system disk carries
(`/lib/contentblocking`, compiled at build time from a download, never
kept in the repository) are uBlock Origin's own lists (GPLv3), EasyList
and EasyPrivacy (GPLv3 or CC BY-SA 3.0, The EasyList authors) and the
Online Malicious URL Blocklist (CC0, Curben); each list's licence note
goes with it in `/lib/contentblocking/licences`. Lists whose terms do not
allow redistribution (Peter Lowe's, Dan Pollock's) are never bundled.

libpdf's predefined CMaps (`/lib/pdf/cmaps`, compiled at build time from
a download of Adobe's cmap-resources, https://github.com/adobe-type-tools/cmap-resources,
never kept in the repository) are Copyright 1990-2023 Adobe, under the
BSD 3-Clause licence, which goes with them as `/lib/pdf/cmaps/LICENSE`.
Built from poppler-data's copy instead, they carry its Adobe licence the
same way.

libweb's multi-byte encoding tables (`userland/lib/web/data/multi-byte-indexes.txt`,
written by `scripts/encoding-indexes.py` from the WHATWG Encoding
Standard's indexes, https://encoding.spec.whatwg.org/indexes.json) are
Copyright WHATWG (Apple, Google, Mozilla, Microsoft), under the BSD
3-Clause licence as incorporated into source code.

The `firmware/` folder holds firmware that devices load into themselves
(it runs on the device, not in FreePascalOS), copied unmodified from the
linux-firmware repository and laid out the same way: `firmware/WHENCE`
says which driver uses each file and under which licence, and the
vendors' licence files sit beside it (for now the Realtek Ethernet
firmware in `rtl_nic/`, under `LICENSE.r8169`). It is not covered by the
GNU General Public License; it is distributed alongside FreePascalOS
under its vendors' terms, and installed with its licences as
/lib/firmware.

The graphics firmware for the AMD and Intel graphics drivers (the files
`scripts/gpu-firmware.list` names: AMD's `amdgpu/` files for Navi 22 and
Navi 48, Intel's `i915/` DMC, GuC and HuC for Alder Lake-P and Tiger Lake)
is not in this repository. When it has been downloaded from linux-firmware
(`make gpu-firmware`), the system disk carries it unmodified in
`/lib/firmware`, with linux-firmware's licences for it, `LICENSE.amdgpu`
and `LICENSE.i915`, and a `WHENCE.gpu` saying where it came from; it is
distributed under those terms, not under the GNU General Public License.

libpdf's glyph name table (`userland/lib/pdf/Pdf.GlyphListData.inc`) is
generated from the Adobe Glyph List, Copyright 2002-2019 Adobe, under the
BSD 3-Clause licence printed at the top of that file; its encoding tables
(`Pdf.EncodingData.inc`) are the PDF standard's. Both are written by
`userland/lib/pdf/make-pdf-tables.py`.

`userland/data/etc/ssl/certs/ca-certificates.crt` is the Mozilla CA
certificate list (from NSS's certdata.txt, as packaged in
ca-certificates-mozilla), distributed under the Mozilla Public License
2.0; its README in the same directory says where it came from. It is
installed as /etc/ssl/certs/ca-certificates.crt.
