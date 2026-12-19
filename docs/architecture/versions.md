# Versions

The system's version is in one place, `shared/SystemVersion.pas`: the
kernel's start message, `uname -r`, the installer's check of the live
image and the release images' names (`make version`) all take it from
there.

## How the number moves

- **Minor (0.N.0): one a milestone.** A milestone is a new major
  capability of the whole system, the kind listed below, not a batch of
  fixes or a feature inside one that exists. The table is the record:
  the next milestone gets the next row and the next minor number.
- **Patch (0.N.P):** releases between milestones (fixes, smaller
  features).
- **1.0.0:** the first release that installs on, and has been checked
  against, real machines (the Framework Laptop 16 first). Before it,
  the interfaces between the kernel, the libraries and programs may
  still change without notice.

## Milestones

The version was first set at 0.7.0 (17 December 2026), then counted
again from the repository's first commit: 26 milestones, 0.26.0.

| Version | Since | Milestone |
|---|---|---|
| 0.1 | 13 Nov 2026 | UEFI loader and NT-style kernel for x86-64: objects, memory, interrupts |
| 0.2 | 14 Nov | User mode: processes, threads, ELF programs, the shell and core utilities |
| 0.3 | 14 Nov | Multiprocessor kernel: secondary processors, the scheduler, priority levels |
| 0.4 | 14 Nov | Sound: HD Audio and the mixer |
| 0.5 | 15 Nov | Graphical session: the display server, fonts, the controls library |
| 0.6 | 15 Nov | Applications: Control Panel, settings, common dialogs, the first programs |
| 0.7 | 15 Nov | Ports: the package system and recipes for outside software |
| 0.8 | 16 Nov | Networking: TCP/IP with IPv4 and IPv6, DHCP, DNS |
| 0.9 | 16 Nov | AArch64 and the Raspberry Pi 5 |
| 0.10 | 16 Nov | Web engine: HTML, CSS layout and painting |
| 0.11 | 17 Nov | Secure protocols: TLS 1.3, HTTP/1.1 to HTTP/3 (QUIC), SSH |
| 0.12 | 20 Nov | JavaScript engine (checked against test262) |
| 0.13 | 21 Nov | The browser: tabs, a renderer process per site |
| 0.14 | 24 Nov | POSIX kernel interfaces (fork, exec, signals) and the mlibc C library |
| 0.15 | 25 Nov | Media: royalty-free audio and video decoders (Vorbis, VP9, AV1 and more) |
| 0.16 | 26 Nov | WebAssembly |
| 0.17 | 1 Dec | Desktop shell: taskbar, virtual desktops, the theme |
| 0.18 | 2 Dec | Graphics drivers: the DRM-compatible framework, Intel and AMD drivers, Mesa |
| 0.19 | 2 Dec | Lazarus 4 and the LCL on the native controls |
| 0.20 | 5 Dec | Wi-Fi: Intel, MediaTek and Realtek drivers, WPA2/WPA3 |
| 0.21 | 17 Dec | Continuous integration and release images |
| 0.22 | 17 Dec | OpenJDK with LWJGL (GLFW, OpenAL) and the Minecraft launcher |
| 0.23 | 17 Dec | RetroArch, libretro cores, SDL 3, Vulkan and game controllers |
| 0.24 | 18 Dec | NTFS, APFS and HFS+ (read-only unless asked) |
| 0.25 | 19 Dec | The installer image: a live system that installs |
| 0.26 | 19 Dec | Real hardware: USB checked against Linux, the Framework Laptop 16's platform drivers |
