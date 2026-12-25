# Building FreePascalOS

This covers building the system, running it in QEMU, testing it, the
optional pieces (C toolchain, ports, firmware, AArch64) and putting it on
real hardware. Every `make` target is also listed, briefly, at the top of
the [Makefile](../Makefile).

- [Quick start](#quick-start)
- [Requirements](#requirements)
- [What the build makes](#what-the-build-makes)
- [Running in QEMU](#running-in-qemu)
- [Testing](#testing)
- [Optional pieces](#optional-pieces)
- [AArch64 and the Raspberry Pi](#aarch64-and-the-raspberry-pi)
- [Real hardware](#real-hardware)
- [Continuous integration and releases](#continuous-integration-and-releases)
- [Make variables](#make-variables)
- [Troubleshooting](#troubleshooting)

## Quick start

On an Arch based Linux system:

```
sudo pacman -S fpc fpc-src patch qemu-system-x86 edk2-ovmf mtools dosfstools \
    exfatprogs e2fsprogs ntfs-3g ntfsprogs python openssl terminus-font python-pillow freetype2 python-cairo
make -j8           # the compiler for the system's own target, the loader, the kernel
make userland      # the libraries and programs
make system-disk   # the system volume
make run           # boot it in QEMU
```

The first `make` builds the Free Pascal compiler for the
`x86_64-freepascalos` target from the installed compiler sources (a few
seconds); nothing is installed outside `build/`. `make run` opens a QEMU
window with the graphical session; the terminal it was started in shows
the kernel log and then a text login on the serial port. Log in as
`user` / `user` (or `root` / `root`). [Using.md](Using.md) describes the
running system.

## Requirements

Needed for the build:

| What | Why |
|------|-----|
| Free Pascal 3.2.2 (`fpc`, the x86-64 compiler) | builds the system's own compiler, then compiles everything |
| Free Pascal's sources (`fpc-src`, in `/usr/lib/fpc/src`) | the system's compiler and runtime library are built from them; set `FPC_SOURCE` if they are elsewhere (Debian's and Ubuntu's `fpc-source`: `FPC_SOURCE=/usr/share/fpcsrc/3.2.2`) |
| GNU `patch` | applies `toolchain/fpc/` to the compiler sources |
| GNU binutils (`ld`, `objcopy`, `objdump`, `nm`) | links the loader and kernel |
| Python 3 with Pillow, FreeType (`freetype2` or `freetype-py`) and cairo (`python-cairo`) | the disk builders, test fixtures, and the icons and pointers drawn when the system disk is built |
| Terminus (`terminus-font`) | the console font; the outline fonts come with the source (`userland/data/fonts`) |
| `sfdisk`, mtools, dosfstools, exfatprogs, e2fsprogs, ntfs-3g and ntfsprogs (`mkntfs`, `ntfsls`; Arch splits them from ntfs-3g) | the disk images (system, test, USB) |

Needed to run and test it:

| What | Why |
|------|-----|
| QEMU (`qemu-system-x86_64`) and OVMF (`edk2-ovmf`) | `make run`, `make test` |
| OpenSSL (`openssl`) and Python's ssl module | the HTTPS test servers on the host |
| A host C and C++ compiler (GCC or Clang) | the host checks of the C headers made from Pascal declarations; with Clang the AArch64 side is compiled too |
| KVM (`/dev/kvm`) | optional; `ACCEL=kvm` makes runs and tests much faster |

Some host tests compare against reference tools or downloaded test
suites and skip those checks when they are missing: `ffmpeg`, `flac` and
`lame` (media), `aomenc`/SVT-AV1/rav1e streams (AV1), `curl` with HTTP/3
(QUIC), and the suites under `~/Downloads/sources` (test262,
JSONTestSuite, the WebAssembly and XML conformance suites, the Opus and
VP8/VP9 test vectors).

## What the build makes

Everything goes into `build/` (`build/amd64/` or `build/arm64/` per
architecture, `build/toolchain/` for compilers); `make clean` removes it.

| Target | Makes | Notes |
|--------|-------|-------|
| `make` | `build/amd64/esp/`: the EFI loader (`EFI/BOOT/BOOTX64.EFI`) and the kernel | first builds `build/toolchain/ppcx64`, the system's compiler |
| `make userland` | `build/amd64/user/`: the libraries, programs, services and apps | sources in `userland/` (see the README's source layout) |
| `make system-disk` | `build/amd64/system-disk.img`: the ext4 system volume (`/bin`, `/app`, `/lib`, `/etc`, `/home`, ...) | also builds and installs the ports in `ports/image.list` that this machine can build |
| `make test-disk` | `build/amd64/test-disk.img`: a disk with a partition of every supported file system | used by `make run` and the tests |
| `make image` | `build/amd64/FreePascalOS.img`: a GPT disk with one EFI partition | the loader and kernel only |
| `make usb-image` | `build/amd64/usb.img`: a bootable stick for real PCs | boot menu, system volume, room for logs; see [Real hardware](#real-hardware) |
| `make installer-image` | `build/amd64/installer.img`: the installer image, a stick that runs a live system | writes only to memory, leaves the machine's disks alone, starts the installer; see [Installer image](architecture/installer-image.md) |
| `make system-disk FIRST_BOOT=yes` | the system disk with the first-boot marker | the system asks for the language, time zone, keyboard, first user, computer name and network at its first boot |

`make -j8` (or more) parallelizes the kernel and host tools;
`make userland` parallelizes itself. Incremental builds work: units whose
sources or included files changed are recompiled, along with the units
that use them (`scripts/invalidate-stale-units.py`), and the system disk
is rebuilt when anything on it changed. The ports are rebuilt when a
library they link against changes.

### Incremental builds and inline routines

Free Pascal 3.2 (the host `fpc` and `build/toolchain/ppcx64` alike)
recompiles a unit only when a unit it uses changed its checksums, and
the node tree of an inline routine, the body other units copy in, is
written into the `.ppu` with every checksum turned off
(`tprocdef.ppuwrite` in the compiler's `symdef.pas`). A change to an
inline body alone therefore leaves every unit that inlined it with the
old body: after the WMI-TLV header order changed in
`AtherosWireless.WmiCommands`' `PutTlv`, `AtherosWireless.WmiPeerCommands`
kept building tag-first headers in the wireless test until all of its
units were rebuilt. No compiler option or `.ppu` field tracks this.

So no compile reaches the compiler without `scripts/invalidate-stale-units.py`
first: it hashes each unit's interface (and the whole unit when it
declares inline routines) with its include files and removes the
compiled users of a changed one, directly or not, before the compiler
runs. The kernel calls it with its unit folders; the loaders and every
host tool and test compile through `HOST_FPC` / `INCREMENTAL_FPC`
(`invalidate-stale-units.py --compile COMPILER OPTIONS...`), which takes
the folders from the run's own `-FU`, `-Fu` and `-Fi` options. The
userland libraries, programs, apps and driver modules empty their unit
folders before each compile and need nothing more. A new host tool's
recipe uses `$(HOST_FPC)`, not `fpc`.

`make incremental-inline-check` (part of `make test`) builds two tiny
units with `HOST_FPC`, changes only the inline body and builds again;
`make incremental-inline-check HOST_FPC=fpc` shows the compiler alone
keeping the old body. The compiler also compares file times in whole
seconds: a source saved within the second of its last compile can be
missed (a build run right after an edit by a script).

## Running in QEMU

```
make run                      # the graphical session (8 GB of memory)
ACCEL=kvm make run            # with KVM: much faster
make run PROCESSORS=4 RUN_MEMORY=4G
make debug                    # the same, waiting for GDB on localhost:1234
```

`make run` boots a copy of the system disk of its own
(`build/amd64/system-disk-interactive.img`), so files, passwords and logs
made in it stay from one run to the next but never reach the image the
tests use; it is made again whenever `make system-disk` rebuilds the
image. The test disk is a fresh copy each time.

For `make debug`, attach with `gdb build/amd64/kernel.elf` and `target
remote localhost:1234`; the kernel is built with debug information and
frame pointers.

Kernel options (boot mode, automatic login, logging, drivers to leave
out, ...) go in `\FreePascalOS\options.txt` on the EFI partition; see
[Using.md](Using.md#kernel-options).

## Testing

```
ACCEL=kvm make test      # everything, with KVM
make test                # everything, under QEMU's emulator (TCG): slower, but it
                         # finds timing bugs KVM hides
make -k test             # go on after a failure, to see every failing part
make media-test          # one part (each part's target is listed in the Makefile)
make fs-stress-test      # not part of make test: every file system format under
                         # load on AHCI, virtio-blk and NVMe, a reboot, a crash,
                         # then the host's fsck (FS_STRESS_ONLY, FS_STRESS_SECONDS,
                         # FS_STRESS_SEED; docs/architecture/file-systems.md)
make keyboard-layout-test        # the layout files read and resolved on the host
make keyboard-layout-qemu-test   # keys sent to QEMU in several layouts
make installer-image-test        # the installer image booted from a USB disk:
                                 # live session, memory-only writes, text mode,
                                 # first-boot setup
```

`make test` runs, in order:

1. `make docs-check` and the host tests: the libraries' logic built for
   Linux and checked against reference implementations or known answers
   (cryptography, TLS against OpenSSL, compression against zlib, images
   against Pillow, fonts against FreeType, media against ffmpeg, the
   JavaScript, WebAssembly, CSS, XML and web engines, the wireless
   stack, the GPU drivers' logic, and more).
2. The system in QEMU: the kernel's self tests on every boot, then
   `coretest`, which drives the shell and every utility through about 485
   checks (file systems, networking, debugging, scheduling, packages, C
   programs, ...); after it, the file system partitions it wrote are
   checked with each format's own `fsck`.
3. Whole-system tests driven over the serial port and the emulated
   keyboard and mouse: input, the graphical session, the panic trace,
   interrupt remapping, clock sources, virtio-gpu, SSH, Wi-Fi on the
   simulated radio, connection sharing, logging, the Lazarus IDE (LCL),
   the Media Player, and more.
4. The AArch64 build, when its tools are installed (`arm64-test`).

Each part prints a line such as `TEST PASSED`, `MEDIA TEST PASSED: 806
passed, 0 failed` or `test-media-player: every check passed`; a failure
prints `FAIL` lines with what was expected and what came instead. The
full run takes hours (far fewer with KVM), so while working on one area
run its own target. Logs of the QEMU runs are kept in `build/amd64/`
(`test-serial.log`, `test-panic-*.log`, and a folder per graphical test
such as `session-test/`).

## Optional pieces

### Firmware

```
make gpu-firmware     # AMD (Navi 22, Navi 48) and Intel (Alder Lake-P, Tiger Lake) graphics
make wifi-firmware    # the Intel, Realtek, MediaTek and Qualcomm Wi-Fi firmware
make bluetooth-firmware  # Intel's Bluetooth firmware
make ethernet-firmware   # Realtek's rtl_nic Ethernet firmware
```

Each runs the same download, which takes every list in `scripts/`, from
linux-firmware into `~/Downloads/sources/linux-firmware`, never into the
repository; `make system-disk` and `make usb-image` then put the files,
with their licences, in `/lib/firmware`. No firmware is in the
repository, as in Linux's own tree.

### PDF CMaps and filter lists

```
make pdf-cmaps        # Adobe's predefined CJK CMaps (cmap-resources, BSD-3-Clause)
make filter-lists     # the content blocker's default filter lists
```

Both download into `~/Downloads/sources` (`cmap-resources`,
`filter-lists`), never into the repository; `make userland` compiles
them for the system disk. The CMaps become compact binary files in
`/lib/pdf/cmaps` (tools/CMapCompile, about 1 MB for 7 MB of text, with
the CID to Unicode maps text extraction needs and Adobe's licence);
without the download the build uses poppler-data's
`/usr/share/poppler/cMap` when the build machine has it, and otherwise
leaves the folder out, so that only Identity-H and -V and CMaps embedded
in documents work. `make pdf-test` compares every compiled CMap with its
text.

### The C and C++ toolchain

```
make c-toolchain                  # binutils, GCC, mlibc, libstdc++ (about six minutes)
make c-toolchain ARCH=arm64
make clang-toolchain              # Clang and lld (about half an hour, 4 GiB; JOBS= limits it)
```

Needs curl, GNU make, Meson, Ninja and CMake (`pacman -S cmake ninja
meson`). The sources are downloaded into `~/Downloads/sources` and
checked against pinned checksums. The toolchain lands in
`build/toolchain/x86_64-freepascalos/` and the sysroot in
`build/sysroot/amd64/`. Without it, the C ports (Mesa, Lua, SQLite,
Doom, ...) are skipped and `make system-disk` leaves them out. Some
ports also run tools on the build machine (their port.toml's `host`
and `host_python` dependencies): Mesa needs `llvm-config`, Clang,
SPIRV-Tools, `glslangValidator` and Python's yaml and packaging modules
(`pacman -S llvm clang spirv-tools glslang python-yaml python-packaging`)
and mupen64plus-next `nasm`; a port whose tools are missing is skipped,
and so are the ports built on it. See
[architecture/c-library.md](architecture/c-library.md).

### Ports and packages

```
make port-lazarus                 # one port's package
make ports PORTS="lua sqlite3"    # several
make ports-lint                   # check every port without building
```

Packages go into `build/amd64/ports/packages/`; the ones listed in
`ports/image.list` (Lazarus, Mesa's demos, Lua, SQLite, Doom, ...) are
installed on the system disk by `make system-disk`. Port sources are
downloaded into `~/Downloads/sources`. [ports/README.md](../ports/README.md)
describes the port files and adding a port.

## AArch64 and the Raspberry Pi

Also needed: GNU binutils for AArch64 (`aarch64-linux-gnu-*`;
`CROSS_PREFIX` names another prefix), and QEMU for AArch64 with the edk2
firmware: `pacman -S aarch64-linux-gnu-binutils qemu-system-aarch64
edk2-aarch64`.

```
make ARCH=arm64                   # the cross compiler (first time), loader and kernel
make userland system-disk ARCH=arm64
make run ARCH=arm64               # QEMU's virt machine (Cortex-A72, GICv2)
make arm64-test                   # boot tests, coretest and the session (also run by make test)
```

For the boards:

| Target | What |
|--------|------|
| `make pi-sd-image` | an SD card for the Raspberry Pi 4 with UEFI firmware, flashed once |
| `make pi-netboot-serve` | serve the build to a Pi 4 that boots from the network |
| `make ARCH=arm64 native` | the native (device tree) boot image, `build/arm64/native/fpos.img` |
| `make pi5-sd-image` | an SD card for the Raspberry Pi 5 (native boot) |
| `make pi5-eeprom-image` | a Pi 5 bootloader card that switches it to network boot (once) |
| `make pi5-netboot-serve` | serve the native build to a Pi 5 that boots from the network |

Network boot avoids reflashing the card for every build. The steps, and
what the drivers log, are in
[architecture/aarch64.md](architecture/aarch64.md) ("Trying it on a
Raspberry Pi 4", "Trying it on a Raspberry Pi 5").

## Real hardware

`make usb-image` builds `build/amd64/usb.img` (7400 MiB, so any stick
of 8 GB or more): the EFI partition with the loader, the kernel and a
boot menu, and the system volume filling the rest, with about 6 GB to
spare for logs, reports and packages. `USB_IMAGE_MIB=3600` makes one
for a 4 GB stick. It boots on UEFI PCs from about 2012 on.

1. **Firmware settings.** Turn **Secure Boot off**: the loader is not
   signed. The boot mode must be UEFI (not legacy or CSM only); some
   machines also need booting from USB allowed.
2. **Write the stick** (everything on it is lost). Find its device with
   `lsblk`, then
   ```
   sudo dd if=build/amd64/usb.img of=/dev/sdX bs=4M conv=fsync status=progress
   ```
   or use any image writer (GNOME Disks' "Restore Disk Image",
   balenaEtcher, Rufus in DD mode).
3. **Boot it** from the firmware's boot menu (F12, F11, F8 or Esc at
   power on, depending on the maker).
4. **Choose** in the boot menu (8 seconds; keys 1-9, Enter for the first):
   - *Start FreePascalOS*: the usual graphical start;
   - *Safe graphics*: no native graphics driver, only the firmware's
     framebuffer (`gpu=safe`), the fallback when a driver leaves the
     screen dark;
   - *Text mode, safe graphics*: a login on the screen;
   - *Write a hardware report onto this stick, then power off*;
   - native graphics with only the AMD or only the Intel driver, the AMD
     driver in probe-only mode, and the kernel debug shell.

   The menu is `\FreePascalOS\menu.txt` on the stick's FAT partition,
   editable on any computer: each line is a title, `|` and kernel options.
   Options for every choice go in `\FreePascalOS\options.txt`.
5. **Bring the results back.** Every boot writes its kernel log to
   `/var/log/boot-N.log` on the stick's system volume (the last 10;
   `boot-latest.log` is the newest), flushed every second, so a boot
   that hangs leaves its log for the next. The hardware report (the menu
   choice, or `su -c hwreport`) goes into
   `FreePascalOS/reports/report-DATE-TIME-MACHINE/` on the FAT partition: PCI
   devices, ACPI tables, video BIOS, EDID, memory map, processor, display
   path and the kernel log.

To watch a machine live, send its kernel log over the network: add
`netlog=ADDRESS` (the other machine's IPv4 address) to a menu line or
options.txt and run `scripts/netlog.py --output machine.log` there (UDP
port 5140). That needs a wired Ethernet card with a driver: Intel
e1000/e1000e/I219 or Realtek RTL8168/8111/8125 (USB Ethernet is not
supported yet). The SSH server and `netshell=PORT` (the kernel debug
shell over TCP) work over the same network.

Boot options, logs and the per-driver notes are in
[architecture/real-hardware.md](architecture/real-hardware.md); the GPU
drivers' staged bring-up is in [Graphics.md](Graphics.md).

## Continuous integration and releases

GitHub Actions builds the system in an Arch Linux container, with the
same steps a developer's machine takes (`scripts/ci/`):

| Workflow | When | What |
|----------|------|------|
| Build (`.github/workflows/build.yml`) | every push to `master`, every pull request, or by hand | the loader, kernel, userland, system and test disks; then a boot under QEMU (KVM) running coretest; the USB image is kept a week as the run's artifact |
| Release (`.github/workflows/release.yml`) | by hand only: Actions, Release, Run workflow | the same with everything a release carries (the C toolchain and C ports, Wi-Fi and graphics firmware, the content blocker's lists, the PDF CMaps); and a live boot of the installer image; then a **draft** release `vX.Y.Z` with `FreePascalOS-X.Y.Z-amd64-usb.img.xz`, `FreePascalOS-X.Y.Z-amd64-installer.img.xz` and `SHA256SUMS` |

The full `make test` takes hours and stays on developers' machines; run
it before a release. The same container build runs locally, with docker
or podman:

```
scripts/ci/run-container.sh check      # what the Build workflow does
scripts/ci/run-container.sh release    # what the Release workflow builds
```

### Versions

The version is kept in one place, `shared/SystemVersion.pas`: the
kernel prints it when it starts, `uname -r` reports it, `make version`
prints it and the release files are named after it. Versions follow
semantic versioning; 1.0 is kept for the first release that installs on,
and has been checked against, real machines.

To make a release:

1. Raise the version in `shared/SystemVersion.pas` and run
   `ACCEL=kvm make test` (and `make test` under TCG).
2. Push, then run the Release workflow on `master`. It refuses a version
   that already has a release or tag.
3. Look the draft over on GitHub (notes, the image), then publish it;
   publishing makes the `vX.Y.Z` tag.

`make release-images` makes the same files in `dist/` locally.

## Make variables

| Variable | Default | Meaning |
|----------|---------|---------|
| `ARCH` | `amd64` | `amd64` or `arm64` |
| `ACCEL` | (TCG) | `kvm` runs QEMU with KVM |
| `PROCESSORS` | `4` | the emulated processor count |
| `RUN_MEMORY` | `8G` | `make run`'s memory (the tests choose their own) |
| `FPC_SOURCE` | `/usr/lib/fpc/src` | Free Pascal's sources |
| `CROSS_PREFIX` | `aarch64-linux-gnu-` | the AArch64 binutils |
| `JOBS` | all processors | parallel jobs for the toolchain builds |
| `PORTS` | | the ports `make ports` builds |
| `SYSTEM_IMAGE_COMPRESSION` | `xz` | how a network-booted system image is served (`xz`, `gzip`, `none`) |
| `USB_IMAGE_MIB` | `7400` | the USB image's whole size (fits an 8 GB stick); its system volume takes what the EFI partition leaves |
| `CMAP_RESOURCES` | `~/Downloads/sources/cmap-resources` | where `make pdf-cmaps` puts Adobe's CMaps |
| `POPPLER_CMAPS` | `/usr/share/poppler/cMap` | the CMaps used when there is no download |

## Troubleshooting

- **"The Free Pascal sources are needed in ... (set FPC_SOURCE)"**: the
  compiler sources are not in `/usr/lib/fpc/src`; install `fpc-src` or
  point `FPC_SOURCE` at them.
- **Strange errors after switching branches**: stale compiled units.
  `make clean` and build again (the first build after a clean takes a
  few minutes).
- **`make run` shows nothing in the window**: wait for the kernel log to
  finish on the terminal; without KVM the graphical session takes a while
  to start. `mode=text` in options.txt gives a text login instead.
- **The host runs out of memory**: `/tmp` on many systems is in RAM; the
  build and tests keep their files in `build/`, but each QEMU instance
  takes `RUN_MEMORY` (8 GB by default).
- **A real PC skips the stick**: Secure Boot is on, or the stick was
  written as a partition (`/dev/sdX1`) instead of the whole device.
