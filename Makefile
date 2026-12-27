# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

# FreePascalOS build
#
#   make            Build the loader and kernel into an EFI system partition tree
#   make run        Boot it in QEMU with OVMF firmware and the test disk (log on stdio)
#   make debug      Like run, but wait for GDB on localhost:1234
#   make test       Boot headless with the test and system disks, run all self tests
#                   and the user mode tests (coretest), then type into the shell on
#                   the emulated keyboard and serial port, then boot the graphical
#                   session as it normally starts; report pass/fail
#   make aml-test   Run the kernel's AML interpreter on the host against captured
#                   QEMU DSDTs and compare what it finds with the expected output
#   make kernel-crypto-test  The kernel's AES (XTS, CTS-CBC), SHA-512, HMAC and HKDF, Ed25519 verification
#                   on the host against known answers
#   make file-system-image-test  The ext, FAT, exFAT and NTFS drivers on the host against
#                   disk images damaged on purpose and at random
#   make device-tree-test  Read a device tree laid out like the Raspberry Pi 5's (host)
#   make firmware-description-test  ACPI _DSD graphs and the sound machine tables (host)
#   make gem-descriptor-test  The Pi 5 Ethernet's (Cadence GEM) DMA descriptors (host)
#   make serial-port-test  The serial ports' rings, settings, UART divisors and line
#                   control, and settings as text (host)
#   make partition-test  The partitioning library: GPT and MBR written, read, damaged
#                   and repaired, editing and alignment, against sfdisk/sgdisk (host)
#   make nvme-queue-test      NVMe queue pairs: identifiers, phases, late completions (host)
#   make driver-ring-test     user-mode drivers: request rings, hostile peers, replay bus (host)
#   make usb-driver-replay-test  user-mode USB drivers on modelled devices and bus captures (host)
#   make i2c-driver-replay-test  SMBus emulation, the i801 and PIIX4 hosts, the I2C grant policy, at24, hid-sensor-hub (host)
#   make pci-driver-replay-test  the PCI config write policy, PCI manifests, virtio-rng, virtio-input, rtl8139test
#                         on modelled functions (host)
#   make rtsx-pci-replay-test  the Realtek PCI card reader against Linux's own accesses, its SD host on a modelled
#                         card (host)
#   make rtsx-pci-qemu-test  the card reader's driver on a modelled reader, its card a disk read and written (QEMU)
#   make user-mode-driver-test  user-mode drivers in QEMU: completion, cancel, deadlines, restart (QEMU)
#   make usb-user-mode-driver-test  user-mode USB drivers in QEMU: keyboard light, pads, usb-kbd, crashes (QEMU)
#   make usb-u3-driver-test  U3's drivers in QEMU: USB serial (FTDI), smart cards, printers, raw access (QEMU)
#   make i2c-user-mode-driver-test  user-mode I2C, GPIO, ACPI and HID sensor drivers: i801 SMBus, at24, crashes (QEMU)
#   make user-mode-pci-qemu-test  user-mode PCI drivers behind intel-iommu and amd-iommu: virtio-rng, virtio-input,
#                         rtl8139test's DMA, crashes, DMA faults, interrupt hangs (QEMU)
#   make usb-camera-test   usb-video in user and kernel mode on the virtual camera, isochronous OUT on usb-audio (QEMU)
#   make user-mode-u6-measurements  USB audio periods and USB bulk reads in both modes, the U6 figures (QEMU)
#   make iommu-test       IVRS and DMAR reading, device addresses, IOMMU page tables (host)
#   make dp-mst-test     DisplayPort MST: sideband CRCs and messages, PBN and slots (Linux's kunit
#                        cases), the topology manager against a model hub
#   make typec-dp-test   The Type-C alternate mode bus, the DisplayPort alternate mode driver and
#                        UCSI's alternate modes against model partners and a model PPM
#   make device-classes-test  The class devices' table, attributes, power supply words, hwmon names,
#                         light triggers, SCSI sense and SD registers (host)
#   make device-nodes-test  Driver matching and ranking, start order, waiting and link cycles; device tree
#                   compatible matching and fw_devlink links on QEMU virt's and the Pi 5's trees (host)
#   make device-nodes-qemu-test  driver.disable=, /dev/devices through devices, a PCIe hot plugged NVMe drive in QEMU
#   make driver-rebind-qemu-test  Drivers restarted, rebound, unbound and bound while in use; nothing left in the ledger
#   make module-loader-qemu-test  Driver modules loaded: signed, unsigned, refused (bad signature, unknown
#                   symbol, outside the KPI), usb-video by name, usb-audio on hot plug and at boot
#   make usb-nodes-qemu-test  USB devices and interfaces as nodes: bindings, driver.disable=audio, hot plug in QEMU
#   make ehci-qemu-test       EHCI in QEMU: usb-ehci and ICH9's with UHCI companions, a disk and a keyboard hot plugged
#   make dwc2-qemu-test       DWC2 on QEMU's raspi4b (AArch64): a hub, a keyboard and a USB stick the system boots from
#   make usb-net-qemu-test    QEMU's usb-net as CDC Ethernet and RNDIS on xHCI: DHCP and pings
#   make audio-registration-qemu-test  Sound inputs and outputs registered from three threads at once (QEMU)
#   make tco-watchdog-qemu-test        Intel TCO watchdog through lpc-ich and itco-wdt, armed and petted (QEMU)
#   make time-alarm-qemu-test  The ACPI time and alarm device as the clock and wake alarm (QEMU)
#   make capsule-loader-qemu-test  /dev/efi_capsule_loader's checks against OVMF's capsule services (QEMU)
#   make capsule-test         Capsule block descriptor lists and the ESRT's checks (host)
#   make virtio-balloon-qemu-test  virtio-balloon inflated and deflated by the monitor, its statistics (QEMU)
#   make usb-ledger-qemu-test  The resource ledger in checking mode: USB devices plugged in and out, nothing left
#   make iommu-qemu-test  The core boot test behind QEMU's Intel and AMD IOMMUs with DMA remapping, plus its self test
#   make virtio-iommu-qemu-test  The same behind QEMU's virtio-iommu-pci (VIOT)
#   make usb4-test            USB4: control packets, routes, DROM, paths, tunnels on a simulated domain (host)
#   make intel-idle-test     Intel per-model idle states (intel_idle tables) chosen (host)
#   make amd-zen-fixes-test  AMD Zen fixes chosen (generations, microcode tables) and the RDRAND check (host)
#   make acpi-table-test      ACPI table lengths and checksums checked before use (host)
#   make virtio-used-ring-test  Virtio used ring ids, lengths and queue sizes checked (host)
#   make virtio-devices-test  virtio-mmio's command line form and the virtio devices' messages (host)
#   make virtio-mmio-qemu-test  virtio-mmio on QEMU's microvm: ACPI (legacy and modern) and the command line
#   make fuse-client-test          the FUSE client and virtiofs against a scripted FUSE server (host)
#   make virtio-9p-qemu-test       9p over virtio: mount -t 9p on QEMU's -virtfs, cache modes, xattrs, mmio
#   make virtio-console-qemu-test  virtio-console: multiport ports and the console on PCI, the console on virtio-mmio
#   make virtio-sound-qemu-test  virtio-snd: playback heard by QEMU, capture, a restart, virtio-mmio
#   make graphics-logic-test  The graphics framework's range allocator, memory manager,
#                   timelines, scheduler, handle tables and KMS checks (host)
#   make amdgpu-logic-test  The AMD driver's IP discovery, ATOM tables, VFCT, firmware
#                   headers, page tables, rings and register fields (host)
#   make hdmi-audio-test   The Pi 5 HDMI audio's N/CTS, IEC 60958 frames and DMA blocks (host)
#   make hda-codec-test    HD Audio codecs, fix-ups, paths, jacks, HDMI ports and ELD on modelled codecs (host)
#   make display-audio-test  Intel's and AMD's display audio registers against Linux's sequences (host)
#   make audio-resampler-test The mixer's rate converter and volume curve, measured (host)
#   make audio-equalizer-test The output equalizer's fixed-point biquads and limiter, measured (host)
#   make camera-test       USB video: descriptors, probe/commit, controls, frame assembly, isochronous bookkeeping (host)
#   make acp-audio-test    The ACP 6.3 microphones' power, reset, ACPI, ring and sample decisions (host)
#   make acpi-device-test  Walk a DSDT laid out like the Raspberry Pi 4's (made by
#                   Python) for platform devices on the host: ids, resources,
#                   _CCA, _DMA, _DSD properties
#   make drawing-test  Check libdrawing and libfont on the host, pixel by pixel
#   make font-test  Check libfont's TrueType reading, rendering, hinting and glyph
#                   cache on the host against FreeType (fixtures made by Python)
#   make text-test  Check the multi-line edit box's plain logic on the host (undo,
#                   word wrap, search)
#   make arcade-test  Check the arcade games' logic (Stackwell, Shardfield) and
#                   their frame pacing, key states, score tables and sounds
#   make apps-test  Check the calculator's, image viewer's and volume control's
#                   plain logic on the host
#   make games-test  Check the card and board games' rules on the host (libcards,
#                   Solitaire, Checkers, Blackjack)
#   make mclauncher-test  Check the Minecraft launcher's version files, rules,
#                   command line and sign-in answers on the host (sample JSON)
#   make game-libraries-test  Check GLFW, OpenAL Soft and LWJGL's natives in the
#                   guest's graphical session (KVM)
#   make libretro-test  Run the libretro emulator cores on test content in the
#                   guest (scripts/test-libretro-cores.py, KVM)
#   make retroarch-test  Check RetroArch's menus, a test core's video, audio,
#                   keyboard and controller input in the graphical session (KVM)
#   make time-sync-test  timesync (on by default) against an SNTP server on the
#                   host, and a hardware clock in local time (QEMU's -rtc
#                   base=localtime) read and written right (KVM)
#   make git-test   The git, curl and openssl ports in the guest: a repository's
#                   commands, clones over paths, file://, http(s)://, dumb http,
#                   git:// (servers on the host) and the system's ssh (KVM)
#   make editors-test  Vim on the serial console and over ssh -t (resized), git's
#                   editor set to vim, UTF-8 text in vim and nano, the C.UTF-8
#                   locale, the shell's background lists (KVM)
#   make controls-test  Check libcontrols' layout arithmetic on the host (anchors,
#                   docking, flow and table panels, split containers), the Tab
#                   order, scroll ranges, edit filters, window frames and clicks
#   make system-panels-test  Check the processors' layout and diagram, the
#                   scheduler's words, kernel options edited in place and the
#                   task manager's columns on the host (libsystempanels), and
#                   the batteries' figures in words (Sys.BatteryFigures)
#   make processors-test  Drive the Control Panel's Power and Processors pages
#                   and the task manager's affinity dialog and Groups tab on two
#                   packages of SMT cores (KVM; not part of make test)
#   make battery-tray-test  Drive the taskbar's battery icon and pop-up with
#                   ACPI batteries given to QEMU (KVM; not part of make test)
#   make navigation-controls-test  Check the plain logic of libcontrols' tab
#                   strip, breadcrumb bar, command bar and transfer rates on the host
#   make shell-test  Check the taskbar's grouping, button layout, options and
#                   program menus, the Start menu's ranking, options, search
#                   and recent item lists, and the display server's virtual
#                   desktops, snapping and shaking on the host
#   make time-zone-test  Check the system library's time zone database on the
#                   host against the build machine's compiled zones (zic's)
#   make settings-test  Check the settings library on the host (files, escaping,
#                   layering, two writers, damaged files, the network's
#                   settings and state files)
#   make logging-test  Check the log's records, filters, journals (rotation,
#                   retention, torn records, index queries) and export on the host
#   make crypto-test  Check libcryptography's TLS algorithms on the host against
#                   published known answers
#   make compression-test  Check libcompression on the host against zlib's
#                   output (made by Python), and have Python's zlib
#                   decompress what it compresses
#   make archive-test  Check libarchive on the host: zip and tar files made by
#                   Python read, and the zips it writes checked by Python's zipfile
#   make formatting-test  Check libformatting (mkfs) on the host: ext4, FAT and
#                   exFAT images of several sizes checked by e2fsck, fsck.fat,
#                   fsck.exfat, debugfs and mtools; resize2fs to its bounds
#   make boot-entries-test  Check Sys.LoadOptions (bootentries) on the host: UEFI
#                   load options, device paths and BootOrder against the specification
#   make formatting-qemu-test  mkfs in the system, mounted by its drivers (KVM)
#   make install-test  setup installs on an empty disk and beside a kept partition (KVM)
#   make first-boot-test  a FIRST_BOOT=yes disk set up by the installer's first-boot
#                   mode, then the new user logs in (KVM)
#   make firmware-variables-qemu-test  bootentries in the system on OVMF: an entry
#                   made, kept by the firmware across a reboot and booted
#   make ports-test Check the ports tool (scripts/ports.py) on the host: port.toml and
#                   its schema, licences, dependencies, patches, packages, repositories,
#                   whole builds in a tree of its own (Python unittest)
#   make pkg-test   Check pkg's units on the host: install, upgrade, verify, remove and
#                   repositories over packages the ports tool made
#   make ports PORTS="NAME ..."  Build ports into packages (ports/README.md)
#   make ssh-test   Check libssh on the host: packet framing, the ciphers, the key
#                   exchange hash and keys, host keys and signatures against Python's
#                   and OpenSSL's answers, and the server against a client in memory
#   make web-ipc-test  Check libwebipc (the browser's process protocol) on the host:
#                   the wire format, messages in pieces, every typed payload
#   make web-script-test  Check libweb's script bindings on the host: scripts using
#                   the DOM, events, selectors, reflection, parsing with scripts,
#                   MutationObserver, encodings, URLs, the window, and wrapper
#                   lifetime with both collectors (bytes per wrapper)
#   make content-blocking-test  Check the content blocker on the host: filter parsing
#                   and matching (uBO's own cases), and uBO's 249134-request data
#                   test with timings when its data has been downloaded
#   make javascript-test  Run libjavascript on the host: scripts with their expected
#                   output, the embedding API, and a benchmark (time and peak bytes)
#   make test262    Run test262 (ECMAScript conformance) against libjavascript on the
#                   host (not part of make test): TEST262=checkout (default
#                   ~/Downloads/sources/test262), FILTER="built-ins/Array ...",
#                   TEST262_FLAGS=--list; fails on failures not in
#                   tools/Test262/expectations.txt. make test262-expectations
#                   rewrites that file from a whole run.
#   make library-fuzz  Fuzz the userland libraries' parsers on the host (not part of
#                   make test): FUZZ_TARGETS="image compression json xml svg pdf font
#                   archive wasm media protocols", FUZZ_ITERATIONS (20000 each),
#                   FUZZ_SEED; findings in build/tools/fuzz/<target>, each replayed
#                   with build/tools/fuzz/LibraryFuzz --replay <target> <file>
#   make tls-test   Check libtls on the host: certificates, chains, the RFC 8448
#                   handshake, and whole connections to OpenSSL's s_server
#   make wget-test  Check wget's URL, header and chunked decoding logic on the host
#   make quic-test  Check libquic on the host: RFC 9001 and RFC 9204 vectors, frames,
#                   whole QUIC and HTTP/3 connections over loopback UDP, libhttp's
#                   client finding the test server by Alt-Svc and falling back to
#                   TCP, and curl's HTTP/3 against the test server when it has it
#   make http-test  Check libhttp on the host: URLs, HPACK, HTTP/2, HTTP/1.1, the client
#   make network-protocol-test  Check the resolver's EDNS(0) and cache and the DHCP
#                   and DHCPv6 messages on the host
#   make netstat-test  Check the ports list parser and ss's filters on the host
#   make css-test   Check libcss on the host: tokenizer, parsing and serialization,
#                   selectors, the cascade, computed values, media queries, colors
#                   (against Python's conversions), memory and style sharing
#   make devices-test  Check libdevices on the host: a recorded made-up machine read
#                   into the device tree (PCI, USB, ACPI, I2C, interrupts, class
#                   devices), its views, filter, JSON, diff and placeholders, and the
#                   Framework 16's kernel log read as a boot log from elsewhere
#   make device-manager-test  Run devices --json and the Device Manager in QEMU and
#                   check QEMU's PCI, USB and ACPI devices in them
#   make json-test  Check libjson on the host: the parser, its options and limits, the
#                   document model, the writer, numbers, pull and push reading, JSON
#                   Pointer, Patch and Merge Patch, RTTI mapping; JSONTestSuite and the
#                   json-patch tests when downloaded into ~/Downloads/sources
#   make wasm-test  Check libwasm on the host: decoding and validation, each feature
#                   area of 2.0 and 3.0, traps, host functions, memory growth, the
#                   garbage collector and its protocol with an embedder's, exceptions
#                   across host functions, the interrupt hook, a sample module when
#                   WASM_SAMPLE names one, and the interpreter's speed
#   make wasm-spec-test  Run the WebAssembly 2.0 spec test suite against libwasm on the
#                   host with the 2.0 features (WASM_SPEC_DIRECTORY: the spec repository's
#                   test/core, downloaded into ~/Downloads/sources/wasm-spec; not part of
#                   make test)
#   make wasm-spec-test-3  The same with the 3.0 suite (WASM_SPEC3_DIRECTORY: test/ of the
#                   wg-3.0 tag, downloaded into ~/Downloads/sources/wasm-spec-3.0)
#   make svg-test   Check libsvg on the host: SVG documents drawn and probed pixel by
#                   pixel (shapes, strokes, paints, clips, masks, text, use, images)
#   make pdf-test   Check libpdf on the host: parsing, repair, every filter, decryption,
#                   font programs, CMaps, images, shadings, rendering probes, text
#                   extraction and fuzzing (generated files in tools/PdfTest)
#   make xml-test   Check libxml on the host: the reader, SAX, push parsing, the DOM,
#                   the writer and round trips, encodings, DTD defaults and validation,
#                   entity limits, Canonical XML (against libxml2's), XPath, and the W3C
#                   XML conformance suite when it is in XMLCONF_DIRECTORY
#                   (~/Downloads/sources/xmlconf/xmlconf; skipped when it is not)
#   make xml-test-expectations  Write the xmlconf tests libxml fails into
#                   tools/XmlTest/xmlconf-expectations.txt (not part of make test)
#   make image-test  Check libimage on the host against Pillow's decoding of fixtures
#                   made at build time (BMP, DIB, ICO, CUR, GIF, JPEG)
#   make decompression-test  Check the RAM disk's xz and gzip decoders on the host
#   make av1-test   Check libav1 on the host: streams from aomenc, SVT-AV1 and rav1e
#                   decoded frame for frame as aomdec does (one thread and four)
#   make media-test  Check libmedia on the host: WAV, FLAC, Ogg, Matroska/WebM, MP4
#   make video-test  Check libvideo's VP8 and VP9 decoders on the host (bit exact with libvpx)
#                   and MP3 files the host's ffmpeg, flac and lame made, decoded and
#                   compared with their decoding; Opus over the RFC 8251 test vectors
#   make served-system-image  The system image compressed for network boot
#                   (SYSTEM_IMAGE_COMPRESSION=xz, gzip or none)
#   make userland   Build the user mode libraries and programs
#   make system-disk  Build the ext4 system volume with /bin and /lib
#   make c-toolchain  Build the C/C++ cross toolchain and mlibc for ARCH
#                   (build/toolchain/<triplet>, sysroot build/sysroot/<arch>)
#   make openjdk-test  The openjdk port's JDK in the guest (scripts/test-openjdk.py;
#                   OPENJDK_IMAGE for another image than the port's)
#   make openjdk8-test  The openjdk8 port's Java 8 in the guest (the same script,
#                   JAVA_RELEASE=8; OPENJDK8_IMAGE for another image than the port's)
#   make fs-stress-test  fsstress on every writable format in the guest (AHCI, virtio-blk,
#                   NVMe), checked after remount, reboot and a crash, then by the host's
#                   fsck (FS_STRESS_ONLY, FS_STRESS_CONTROLLERS, FS_STRESS_SECONDS, FS_STRESS_SEED)
#   make c-test     Boot with the C test suite (/usr/bin/ctest) as the first
#                   program: stdio, threads, fork/exec, signals, sockets, C++
#   make docs-check  Check that docs/Architecture.md's section index is
#                   current (scripts/docs-index.py regenerates it)
#   make result-name-check  Find functions that read a constant named like
#                     themselves (their own name is their result there)
#   make unsigned-loop-check  Find for-loops with an unsigned counter whose bound
#                   can wrap when a count is zero (for I := 0 to Count - 1)
#   make kpi-check  Check that drivers (kernel/drivers/) use only the kernel
#                   programming interface (kernel/programming-interface.list):
#                   their uses clauses, and the kernel build's driver objects
#   make c-abi-check  Generate the C system call header (<freepascalos/abi.h>)
#                   from shared/Abi.SystemCalls.inc and check that it compiles and
#                   declares every name mlibc's sysdeps and the ports use
#   make c-abi-layout-test  Compare the records' layouts and the constants' values
#                   of the generated header (C) with the Pascal declarations
#   make c-header-example-test  Call a Pascal library from C through a header
#                   generated from its interface (tools/CHeaderTest)
#   make clang-toolchain  Build Clang and lld with the freepascalos targets
#                   (build/toolchain/llvm; optional, long)
#   make image      Build a GPT disk image that can be written to a USB stick
#   make version    Print the system's version (shared/SystemVersion.pas)
#   make release-images  The release files in dist/: the USB and installer images (xz)
#                   and SHA256SUMS
#   make installer-image  The installer image (build/ARCH/installer.img): a live
#                   system that installs FreePascalOS, for a USB stick
#   make installer-image-test  Boot the installer image as a USB disk beside an
#                   internal disk (live user, installer started, nothing written)
#   make font       Regenerate the console font include from a PSF font
#   make update-fonts  Refresh the outline fonts in userland/data/fonts from the
#                   build machine's font packages (scripts/fonts.list)
#   make clean      Remove all build output
#
#   make toolchain ARCH=arm64  Build the AArch64 cross compiler from the Free
#                   Pascal sources (build/toolchain/ppcrossa64)
#   make ARCH=arm64 Build the AArch64 loader and kernel (build/arm64/esp)
#   make run ARCH=arm64  Boot it in QEMU's virt machine (GICv2, Cortex-A72)
#   make arm64-test Tests of the AArch64 build: boot, coretest, the session
#                   (not in make test)
#   make pi-netboot-serve  Serve the AArch64 build to a network booted Pi 4
#   make pi-sd-image       An SD card image for the Pi 4 (flashed once)
#   make arm64-netboot-test  Network boot of the AArch64 build in QEMU
#   make ARCH=arm64 native  The native (device tree) boot image, build/arm64/native/fpos.img
#   make arm64-native-test  Native boot of fpos.img in QEMU (EL1 and EL2)
#   make pi5-sd-image      An SD card image for the Raspberry Pi 5 (native boot)
#   make pi5-eeprom-image  A Pi 5 bootloader recovery card: network boot (once)
#   make pi5-netboot-serve Serve the native build to a network booted Pi 5
#   (the RAM disk is served as build/arm64/system-disk.img.xz;
#   SYSTEM_IMAGE_COMPRESSION=gzip or none for the others)

ARCH ?= amd64

FPC ?= fpc
# Host test tools (build/tools) are built with range (-Cr) and overflow
# (-Co) checks and line information (-gl): a bad index or an overflow
# stops the test at its line instead of passing silently. Arithmetic
# that wraps on purpose (hashes, checksums, random generators, sequence
# numbers) says so locally with {$push}{$Q-}{$R-} ... {$pop}
# (docs/architecture/toolchain.md, "Checked builds").
# Host tools name each message's file with its full path (-vb), as the
# warning check needs (scripts/check-build-warnings.py), and look for
# the C compiler's start files (crtbeginS.o) where the installed C
# compiler keeps them: the tools that link the C library (cthreads)
# warn or fail to link when an fpc.cfg names an older GCC's directory.
HOST_C_START_FILES := $(dir $(shell $(CC) -print-file-name=crtbeginS.o 2> /dev/null))
HOST_TOOL_FLAGS := -vb $(if $(HOST_C_START_FILES),-Fl$(HOST_C_START_FILES))
HOST_TEST_FLAGS := -Cr -Co -gl $(HOST_TOOL_FLAGS)
# Host tools and tests are compiled through scripts/invalidate-stale-units.py
# --compile: FPC 3.2 does not recompile the users of an inline routine
# whose body changed (the inlined node tree is outside the .ppu's
# checksums), so the script removes them first, as for the kernel
# (docs/Building.md, "Incremental builds and inline routines").
# The loaders (UEFI, native) are compiled the same way.
INCREMENTAL_FPC := python3 -I scripts/invalidate-stale-units.py --compile
HOST_FPC := $(INCREMENTAL_FPC) $(FPC)
LD ?= ld
OBJCOPY ?= objcopy
OBJDUMP ?= objdump
NM ?= nm
ADDR2LINE ?= addr2line

# make CHECKED=1 ...: the checked build. The kernel and the userland are
# compiled with range (-Cr) and overflow (-Co) checks into a build
# directory of their own (build/amd64-checked), so their units never mix
# with the normal build's; release images stay unchecked. A failed check
# panics in the kernel (Kernel.RuntimeChecks: the error, the source file
# and line, the back trace) and is a runtime error with a back trace in
# a program (docs/architecture/toolchain.md, "Checked builds").
CHECKED ?=
ifeq ($(CHECKED),1)
  BUILD_DIRECTORY := build/$(ARCH)-checked
  RUNTIME_CHECK_FLAGS := -Cr -Co
  KERNEL_SYMBOL_CHECK_SITES = --check-sites --objdump $(OBJDUMP) --addr2line $(ADDR2LINE)
else
  BUILD_DIRECTORY := build/$(ARCH)
  RUNTIME_CHECK_FLAGS :=
  KERNEL_SYMBOL_CHECK_SITES :=
endif
ESP_DIRECTORY := $(BUILD_DIRECTORY)/esp

ifeq ($(ARCH),amd64)
  # Free Pascal with the FreePascalOS target (toolchain/fpc), built from
  # the compiler sources into the build tree (make toolchain); it
  # compiles the loader and the kernel for win64 and linux as the
  # installed compiler would, and the userland for x86_64-freepascalos.
  CROSS_COMPILER := build/toolchain/ppcx64
  CROSS_COMPILER_CPU := x86_64
  TARGET_FPC := $(CROSS_COMPILER)
  TARGET_AS := $(AS) --64
  LOADER_TARGET := -Twin64
  KERNEL_TARGET := -Tlinux
  EFI_BOOT_FILE := BOOTX64.EFI
else ifeq ($(ARCH),arm64)
  # Free Pascal's AArch64 cross compiler, built from the compiler sources
  # into the build tree (make toolchain ARCH=arm64), and GNU binutils for
  # AArch64 (aarch64-linux-gnu-*), which the compiler runs to assemble.
  CROSS_COMPILER := build/toolchain/ppcrossa64
  CROSS_COMPILER_CPU := aarch64
  CROSS_PREFIX ?= aarch64-linux-gnu-
  TARGET_FPC := $(CROSS_COMPILER) -XP$(CROSS_PREFIX)
  TARGET_AS := $(CROSS_PREFIX)as
  LD := $(CROSS_PREFIX)ld
  OBJCOPY := $(CROSS_PREFIX)objcopy
  OBJDUMP := $(CROSS_PREFIX)objdump
  NM := $(CROSS_PREFIX)nm
  ADDR2LINE := $(CROSS_PREFIX)addr2line
  # Both are compiled for linux (AAPCS64, which is also the UEFI calling
  # convention on AArch64); the loader is linked as a position
  # independent ELF and converted to a PE image (see boot/uefi/arm64).
  LOADER_TARGET := -Tlinux
  KERNEL_TARGET := -Tlinux
  EFI_BOOT_FILE := BOOTAA64.EFI
else
  $(error Architecture '$(ARCH)' is not supported yet)
endif

# -n      ignore the system wide fpc.cfg (it points at the hosted RTL)
# -O2     optimize
# -Si     support inline
# -vewn   show errors, warnings and notes
# -vb     with the full path of each message's file (the warning check,
#         scripts/check-build-warnings.py, tells our sources from others)
COMMON_FLAGS := -n -O2 -Si -vewnb

RTL_LOADER_DIRECTORY := $(BUILD_DIRECTORY)/rtl-loader
RTL_KERNEL_DIRECTORY := $(BUILD_DIRECTORY)/rtl-kernel
LOADER_OBJECT_DIRECTORY := $(BUILD_DIRECTORY)/loader
KERNEL_OBJECT_DIRECTORY := $(BUILD_DIRECTORY)/kernel

LOADER_UNIT_DIRECTORIES := \
	shared shared/$(ARCH) \
	boot/uefi boot/uefi/$(ARCH)

KERNEL_UNIT_DIRECTORIES := \
	shared shared/$(ARCH) \
	kernel \
	kernel/core kernel/core/$(ARCH) \
	kernel/memory kernel/memory/$(ARCH) \
	kernel/objects \
	kernel/modules \
	kernel/processes kernel/processes/$(ARCH) \
	kernel/firmware kernel/firmware/$(ARCH) \
	kernel/io \
	kernel/devices \
	kernel/input \
	kernel/graphics \
	kernel/iommu \
	kernel/relay \
	kernel/power \
	kernel/network \
	kernel/wireless \
	kernel/bluetooth \
	kernel/cryptography \
	kernel/drivers/storage \
	kernel/drivers/mmc \
	kernel/drivers/virtio \
	kernel/drivers/usb \
	kernel/drivers/usb4 \
	kernel/drivers/gamepads \
	kernel/drivers/bluetooth \
	kernel/drivers/sound \
	kernel/drivers/network \
	kernel/drivers/network/wireless \
	kernel/drivers/input \
	kernel/drivers/gpio \
	kernel/drivers/i2c \
	kernel/drivers/hid \
	kernel/drivers/serial \
	kernel/drivers/devices \
	kernel/drivers/bus \
	kernel/drivers/iommu \
	kernel/drivers/platform \
	kernel/drivers/tpm \
	kernel/drivers/mei \
	kernel/drivers/hwmon \
	kernel/drivers/graphics/intel \
	kernel/drivers/graphics/amd \
	kernel/drivers/graphics/vc4 \
	kernel/filesystems \
	kernel/runtime kernel/runtime/$(ARCH) \
	kernel/debug \
	hal/$(ARCH) \
	userland/lib/compression

# -WR     emit base relocations so the firmware can load the image anywhere
# -Xs     strip symbols
LOADER_FLAGS := $(COMMON_FLAGS) $(LOADER_TARGET) -WR -Xs \
	-Fu$(RTL_LOADER_DIRECTORY) $(addprefix -Fu,$(LOADER_UNIT_DIRECTORIES)) \
	-FU$(LOADER_OBJECT_DIRECTORY) -FE$(BUILD_DIRECTORY)

# What scripts/build-modules.py writes for the kernel's compile and link
# (the modules built in, the export table): below, "The kernel's modules".
MODULE_GENERATED_DIRECTORY := $(BUILD_DIRECTORY)/kernel-generated

# -g      debug information (for GDB through QEMU)
# -Cg-    no position independent code
# -Cn     compile only, the kernel is linked with ld below
# -OoNOSTACKFRAME  every routine keeps its frame pointer (RBP, X29), so
#         a panic can walk the frames for its back trace
KERNEL_FLAGS := $(COMMON_FLAGS) $(KERNEL_TARGET) -g -Cg- -Cn -OoNOSTACKFRAME $(RUNTIME_CHECK_FLAGS) \
	-Fu$(RTL_KERNEL_DIRECTORY) $(addprefix -Fu,$(KERNEL_UNIT_DIRECTORIES)) \
	-Fi$(MODULE_GENERATED_DIRECTORY) -FU$(KERNEL_OBJECT_DIRECTORY)

# The kernel's modules (kernel/modules.list, docs/architecture/
# module-loader.md). BUILTIN= names the modules built into the kernel
# image (BUILTIN=all: every one, one image as before phase 5); the others
# are built as signed .fmod files for /lib/modules/VERSION on the system
# volume (MODULE_DIRECTORY, which the system disk copies) and loaded when
# a device needs them; those of class boot (storage, USB, PS/2) also go
# to the ESP's \FreePascalOS\boot with the boot-set file, which the UEFI
# loader reads with the kernel (docs/architecture/boot-set.md).
# BUILTIN=ahci,usb-core builds those in for a development image (a
# module's libraries come with it). arm64 builds every module in: its
# relocations are checked on the host (make module-loader-host-test),
# not yet on a machine. The signing key is made on the first build unless
# MODULE_SIGNING_KEY names one (keep a release key outside the tree).
ifeq ($(ARCH),arm64)
BUILTIN ?= all
else
BUILTIN ?=
endif
MODULE_DIRECTORY := $(BUILD_DIRECTORY)/modules
MODULE_SIGNING_KEY ?= build/signing/module-signing.secret
KERNEL_EXPORTS := $(MODULE_GENERATED_DIRECTORY)/exports
SYSTEM_VERSION := $(shell sed -n "s/.*SystemVersionText = '\(.*\)';.*/\1/p" shared/SystemVersion.pas)

KERNEL_LINKER_SCRIPT := kernel/link/$(ARCH).ld

LOADER_EFI := $(BUILD_DIRECTORY)/$(EFI_BOOT_FILE)
KERNEL_ELF := $(BUILD_DIRECTORY)/kernel.elf

.PHONY: dp-mst-test typec-dp-test platform-drivers-test module-loader-host-test interrupt-handler-check tpm-test mei-test intel-idle-test amd-zen-fixes-test touchpad-test intel-touchpad-test touchpad-gesture-test laptop-platform-test library-fuzz unicode-test kernel-crypto-test runtime-text-test call-frame-info-test all loader kernel esp run debug test test-disk image font clean check-kernel imaging-controls-test icon-test apps-test arcade-test games-test mclauncher-test paint-test aml-test region-tree-test mapped-file-test frame-run-test clock-page-test capsule-test hpet-test mount-test scheduler-policy-test responsiveness-policy-test topology-test acpi-power-test sntp-test aslr-test acpi-device-test device-tree-test firmware-description-test gem-descriptor-test serial-port-test hdmi-audio-test hda-codec-test display-audio-test audio-resampler-test audio-equalizer-test usb-descriptor-test igc-test usb-audio-test camera-test acp-audio-test gamepad-report-test nvme-queue-test iommu-test device-nodes-test device-classes-test rtsx-usb-test memstick-legacy-test hardware-error-test hardware-errors-qemu-test usb4-test acpi-table-test virtio-used-ring-test graphics-logic-test intel-gpu-test tcp-test drawing-test font-test text-test chart-test settings-test logging-test files-test browser-test controls-test date-controls-test time-zone-test shell-test suspend-stress amdgpu-logic-test driver-ring-test usb-driver-replay-test i2c-driver-replay-test i2c-user-mode-driver-test user-mode-driver-test print-test usb-u3-driver-test hwreport-qemu-test \
	crypto-test tls-test wget-test http-test ipv6-test sharing-test network-protocol-test image-test compression-test archive-test partition-test formatting-test boot-entries-test keyboard-layout-test keyboard-layout-qemu-test installer-image installer-image-test formatting-qemu-test firmware-variables-qemu-test install-test first-boot-test decompression-test media-test video-test ssh-test netstat-test av1-test \
	ports-test pkg-test quic-test css-test json-test wasm-test wasm-spec-test wasm-spec-test-3 svg-test pdf-test xml-test xml-test-expectations web-test javascript-test test262 test262-expectations web-layout-test webrender web-load-test web-media-test web-script-test webbrowse wpt web-ipc-test content-blocking-test navigation-controls-test update-fonts system-panels-test processors-test battery-tray-test devices-test device-manager-test

all: esp

# --- Runtime library -------------------------------------------------------

# rtl/freestanding holds the System unit of the loader and the kernel,
# rtl/common the units both need. User programs get the Free Pascal RTL
# (rtl/fpc, built by userland/userland.mk).
# Arguments: output directory, System unit directory, compiler flags.
define build-rtl
	@mkdir -p $(1)
	$(TARGET_FPC) $(COMMON_FLAGS) $(3) -Firtl/common -Us -FU$(1) $(2)/system.pas
	$(TARGET_FPC) $(COMMON_FLAGS) $(3) -Fu$(1) -FU$(1) rtl/common/objpas.pas
	$(TARGET_FPC) $(COMMON_FLAGS) $(3) -Fu$(1) -FU$(1) rtl/common/sysinit.pas
	$(TARGET_FPC) $(COMMON_FLAGS) $(3) -Fu$(1) -FU$(1) rtl/common/fpintres.pas
endef

RTL_SOURCES := $(wildcard rtl/common/*) $(wildcard rtl/freestanding/*.pas)

$(RTL_LOADER_DIRECTORY)/system.ppu: $(RTL_SOURCES) | $(CROSS_COMPILER)
	$(call build-rtl,$(RTL_LOADER_DIRECTORY),rtl/freestanding,$(LOADER_TARGET))

$(RTL_KERNEL_DIRECTORY)/system.ppu: $(RTL_SOURCES) | $(CROSS_COMPILER)
	$(call build-rtl,$(RTL_KERNEL_DIRECTORY),rtl/freestanding,$(KERNEL_TARGET) -OoNOSTACKFRAME)

# --- Cross compiler ----------------------------------------------------------

# Built from the Free Pascal compiler sources and the FreePascalOS
# patches (toolchain/fpc) with the installed compiler; nothing is
# installed.
.PHONY: toolchain
toolchain: $(CROSS_COMPILER)

CROSS_COMPILER_SOURCES := scripts/build-cross-compiler.sh toolchain/fpc/prepare-source.sh \
	$(wildcard toolchain/fpc/patches/*.patch) $(shell find toolchain/fpc/compiler -type f 2>/dev/null)

$(CROSS_COMPILER): $(CROSS_COMPILER_SOURCES)
	scripts/build-cross-compiler.sh $(CROSS_COMPILER_CPU) $@

# --- Loader ----------------------------------------------------------------

loader: $(LOADER_EFI)

ifeq ($(ARCH),arm64)
# Free Pascal 3.2.2 cannot write AArch64 PE images: the loader is compiled
# for linux, linked as a position independent ELF that relocates itself
# (LoaderEntry.s), and converted to a PE image by objcopy.
LOADER_ELF := $(BUILD_DIRECTORY)/OsLoader.elf
LOADER_ASSEMBLY_OBJECTS := $(patsubst boot/uefi/$(ARCH)/%.s,$(LOADER_OBJECT_DIRECTORY)/%.o,\
	$(wildcard boot/uefi/$(ARCH)/*.s))

$(LOADER_OBJECT_DIRECTORY)/%.o: boot/uefi/$(ARCH)/%.s
	@mkdir -p $(LOADER_OBJECT_DIRECTORY)
	$(TARGET_AS) -o $@ $<

$(LOADER_EFI): $(RTL_LOADER_DIRECTORY)/system.ppu $(LOADER_ASSEMBLY_OBJECTS) FORCE
	@mkdir -p $(LOADER_OBJECT_DIRECTORY)
	$(INCREMENTAL_FPC) $(TARGET_FPC) $(COMMON_FLAGS) $(LOADER_TARGET) -Cn -Cg- \
		-Fu$(RTL_LOADER_DIRECTORY) $(addprefix -Fu,$(LOADER_UNIT_DIRECTORIES)) \
		-FU$(LOADER_OBJECT_DIRECTORY) -FE$(LOADER_OBJECT_DIRECTORY) boot/uefi/OsLoader.pas
	$(LD) -nostdlib -pie --no-dynamic-linker -z nocombreloc -z max-page-size=4096 \
		-T boot/uefi/$(ARCH)/loader.ld -o $(LOADER_ELF) \
		$(LOADER_OBJECT_DIRECTORY)/*.o $(RTL_LOADER_DIRECTORY)/system.o
	$(OBJCOPY) -j .text -j .data -j .dynamic -j .rela -j .reloc \
		-O pei-aarch64-little --subsystem efi-app $(LOADER_ELF) $@
else
$(LOADER_EFI): $(RTL_LOADER_DIRECTORY)/system.ppu FORCE
	@mkdir -p $(LOADER_OBJECT_DIRECTORY)
	$(INCREMENTAL_FPC) $(TARGET_FPC) $(LOADER_FLAGS) boot/uefi/OsLoader.pas
	$(OBJCOPY) --subsystem efi-app $(BUILD_DIRECTORY)/OsLoader.exe $@
endif

# --- Kernel ----------------------------------------------------------------

kernel: $(KERNEL_ELF)

# Code that cannot be written in Pascal: on x86-64 the 16-bit start-up
# code of the secondary processors, on AArch64 the exception vectors,
# the entry points and the system register accesses.
KERNEL_ASSEMBLY_OBJECTS := $(patsubst kernel/core/$(ARCH)/%.s,$(KERNEL_OBJECT_DIRECTORY)/%.o,\
	$(wildcard kernel/core/$(ARCH)/*.s))

$(KERNEL_OBJECT_DIRECTORY)/%.o: kernel/core/$(ARCH)/%.s
	@mkdir -p $(KERNEL_OBJECT_DIRECTORY)
	$(TARGET_AS) -o $@ $<

# The kernel's symbol table (scripts/make-kernel-symbols.py) for its back
# traces: the kernel is linked with an empty table, the table is made
# from that image's symbols, and the kernel is linked again with it. The
# table goes after the code, which does not move (the script checks).
KERNEL_SYMBOLS_DIRECTORY := $(BUILD_DIRECTORY)/kernel-symbols
KERNEL_UNSYMBOLIZED_ELF := $(KERNEL_SYMBOLS_DIRECTORY)/kernel-unsymbolized.elf
KERNEL_SYMBOL_SOURCES := $(KERNEL_UNIT_DIRECTORIES) rtl/freestanding rtl/common
# Compiler options are not part of what Free Pascal checks to decide
# whether a unit is up to date: when they change, every unit is compiled
# again.
KERNEL_FLAGS_STAMP := $(KERNEL_OBJECT_DIRECTORY)/flags.stamp

define link-kernel
	$(LD) -nostdlib -static --gc-sections -z max-page-size=4096 \
		-T $(KERNEL_LINKER_SCRIPT) -o $(1) \
		$(KERNEL_OBJECT_DIRECTORY)/*.o $(RTL_KERNEL_DIRECTORY)/system.o $(KERNEL_EXPORTS).o $(2)
endef

$(KERNEL_ELF): $(RTL_KERNEL_DIRECTORY)/system.ppu $(KERNEL_ASSEMBLY_OBJECTS) FORCE
	@mkdir -p $(KERNEL_OBJECT_DIRECTORY) $(KERNEL_SYMBOLS_DIRECTORY)
	@if [ "$$(cat $(KERNEL_FLAGS_STAMP) 2> /dev/null)" != "$(KERNEL_FLAGS)" ]; then \
		rm -f $(KERNEL_OBJECT_DIRECTORY)/*.ppu; echo "$(KERNEL_FLAGS)" > $(KERNEL_FLAGS_STAMP); fi
	@# FPC recompiles only the direct users of a changed interface: the
	@# indirect ones (and the users of inline routines) are removed here.
	@python3 scripts/invalidate-stale-units.py $(KERNEL_OBJECT_DIRECTORY) $(KERNEL_UNIT_DIRECTORIES) \
		> $(KERNEL_OBJECT_DIRECTORY)/invalidated.txt && cat $(KERNEL_OBJECT_DIRECTORY)/invalidated.txt
	@# Which modules are built in, the units the kernel carries for the
	@# others; then, the kernel compiled, the modules against its units and
	@# the export table its link takes (scripts/build-modules.py).
	python3 -I scripts/build-modules.py plan --arch $(ARCH) --builtin "$(BUILTIN)" \
		--generated $(MODULE_GENERATED_DIRECTORY) --kernel-objects $(KERNEL_OBJECT_DIRECTORY) \
		$(addprefix --unit-directory ,$(KERNEL_UNIT_DIRECTORIES))
	$(TARGET_FPC) $(KERNEL_FLAGS) kernel/Kernel.Startup.pas
	@# Units compiled in a cycle (Kernel.Threads and
	@# Kernel.Arch.ContextSwitch) can be left recording each other's old
	@# checksums, after many were removed and in a build from nothing
	@# alike; the kernel's link does not mind, but a module compiled
	@# against them would see them compile again. A second pass makes
	@# them agree (it recompiles only those, under a second when nothing
	@# else changed).
	@echo "$(TARGET_FPC) (second pass)"; $(TARGET_FPC) $(KERNEL_FLAGS) kernel/Kernel.Startup.pas
	python3 -I scripts/build-modules.py build --plan $(MODULE_GENERATED_DIRECTORY)/modules-plan.json \
		--fpc "$(TARGET_FPC)" --flags "$(KERNEL_FLAGS)" --kernel-objects $(KERNEL_OBJECT_DIRECTORY) \
		--rtl $(RTL_KERNEL_DIRECTORY) --output $(MODULE_DIRECTORY) --version $(SYSTEM_VERSION) \
		--key $(MODULE_SIGNING_KEY) --exports $(KERNEL_EXPORTS).s --nm $(NM) --ld $(LD) \
		--objcopy $(OBJCOPY) --as "$(TARGET_AS)"
	$(TARGET_AS) -o $(KERNEL_EXPORTS).o $(KERNEL_EXPORTS).s
	python3 scripts/make-kernel-symbols.py --empty $(KERNEL_SYMBOLS_DIRECTORY)/empty.s
	$(TARGET_AS) -o $(KERNEL_SYMBOLS_DIRECTORY)/empty.o $(KERNEL_SYMBOLS_DIRECTORY)/empty.s
	$(call link-kernel,$(KERNEL_UNSYMBOLIZED_ELF),$(KERNEL_SYMBOLS_DIRECTORY)/empty.o)
	python3 scripts/make-kernel-symbols.py --nm $(NM) $(addprefix --source ,$(KERNEL_SYMBOL_SOURCES)) \
		$(KERNEL_SYMBOL_CHECK_SITES) $(KERNEL_UNSYMBOLIZED_ELF) $(KERNEL_SYMBOLS_DIRECTORY)/symbols.s
	$(TARGET_AS) -o $(KERNEL_SYMBOLS_DIRECTORY)/symbols.o $(KERNEL_SYMBOLS_DIRECTORY)/symbols.s
	$(call link-kernel,$@,$(KERNEL_SYMBOLS_DIRECTORY)/symbols.o)
	python3 scripts/make-kernel-symbols.py --nm $(NM) --verify $(KERNEL_UNSYMBOLIZED_ELF) $@
	@$(MAKE) --no-print-directory check-kernel

# The kernel does not save floating point / SIMD registers on interrupts or
# context switches, so the compiler must never have used them (only the
# routines that save and restore a thread's registers at a switch may).
ifeq ($(ARCH),arm64)
KERNEL_SIMD_PATTERN := [[:space:],][qdsvbh][0-9]+([].,[:space:]]|$$)
KERNEL_FPU_ROUTINES := ArchSaveFpuState|ArchRestoreFpuState|ArchSuspendTestHoldFpuValues
else
KERNEL_SIMD_PATTERN := %(x|y|z)mm[0-9]
KERNEL_FPU_ROUTINES := ArchSaveFpuState|ArchRestoreFpuState|ArchInitializeFpuState
endif
KERNEL_DISASSEMBLY = $(OBJDUMP) -d $(KERNEL_ELF) | \
	awk '/^[0-9a-f]+ <($(KERNEL_FPU_ROUTINES))>:/ { skip = 1; next } /^[0-9a-f]+ <.*>:/ { skip = 0 } !skip' | cut -f3-

check-kernel:
	@if $(KERNEL_DISASSEMBLY) | grep -qE '$(KERNEL_SIMD_PATTERN)'; then \
		echo "error: kernel code uses floating point / SIMD registers, which the kernel does not preserve"; \
		$(KERNEL_DISASSEMBLY) | grep -E '$(KERNEL_SIMD_PATTERN)' | head; \
		exit 1; \
	fi

# --- Native boot image (AArch64) ---------------------------------------------

# build/arm64/native/fpos.img: what firmware that loads a Linux kernel
# directly and passes a device tree (a Raspberry Pi 5, QEMU -kernel)
# boots. A stub (boot/native/arm64) with the Linux arm64 Image header,
# linked as a self-relocating position independent ELF like the UEFI
# loader, carrying kernel.elf (without debug information) after it;
# objcopy makes it a flat binary.
NATIVE_DIRECTORY := build/arm64/native
NATIVE_OBJECT_DIRECTORY := build/arm64/native-objects
NATIVE_IMAGE := $(NATIVE_DIRECTORY)/fpos.img
NATIVE_ELF := $(NATIVE_OBJECT_DIRECTORY)/fpos.elf
NATIVE_STRIPPED_KERNEL := $(NATIVE_OBJECT_DIRECTORY)/kernel-stripped.elf
NATIVE_UNIT_DIRECTORIES := shared shared/arm64 boot/native/arm64

.PHONY: native
ifeq ($(ARCH),arm64)
native: $(NATIVE_IMAGE)

$(NATIVE_IMAGE): $(RTL_LOADER_DIRECTORY)/system.ppu $(KERNEL_ELF) FORCE
	@mkdir -p $(NATIVE_DIRECTORY) $(NATIVE_OBJECT_DIRECTORY)
	$(CROSS_PREFIX)strip --strip-all -o $(NATIVE_STRIPPED_KERNEL) $(KERNEL_ELF)
	$(TARGET_AS) -o $(NATIVE_OBJECT_DIRECTORY)/NativeEntry.o boot/native/arm64/NativeEntry.s
	$(TARGET_AS) -o $(NATIVE_OBJECT_DIRECTORY)/LoaderHandoff.o boot/uefi/arm64/LoaderHandoff.s
	$(TARGET_AS) -I $(NATIVE_OBJECT_DIRECTORY) -o $(NATIVE_OBJECT_DIRECTORY)/KernelPayload.o \
		boot/native/arm64/KernelPayload.s
	$(INCREMENTAL_FPC) $(TARGET_FPC) $(COMMON_FLAGS) $(LOADER_TARGET) -Cn -Cg- \
		-Fu$(RTL_LOADER_DIRECTORY) $(addprefix -Fu,$(NATIVE_UNIT_DIRECTORIES)) \
		-FU$(NATIVE_OBJECT_DIRECTORY) -FE$(NATIVE_OBJECT_DIRECTORY) boot/native/arm64/NativeBoot.pas
	$(LD) -nostdlib -pie --no-dynamic-linker -z nocombreloc -z max-page-size=4096 \
		-T boot/native/arm64/native.ld -o $(NATIVE_ELF) \
		$(NATIVE_OBJECT_DIRECTORY)/*.o $(RTL_LOADER_DIRECTORY)/system.o
	$(OBJCOPY) -O binary $(NATIVE_ELF) $@
else
native:
	@$(MAKE) --no-print-directory ARCH=arm64 native
endif

# --- EFI system partition --------------------------------------------------

esp: $(LOADER_EFI) $(KERNEL_ELF)
	@mkdir -p $(ESP_DIRECTORY)/EFI/BOOT $(ESP_DIRECTORY)/FreePascalOS
	cp $(LOADER_EFI) $(ESP_DIRECTORY)/EFI/BOOT/$(EFI_BOOT_FILE)
	cp $(KERNEL_ELF) $(ESP_DIRECTORY)/FreePascalOS/kernel.elf
	@# The boot set (docs/architecture/boot-set.md): the boot-set file and
	@# the boot class modules not built in, which the loader reads with
	@# the kernel; written by scripts/build-modules.py with the kernel.
	rm -rf $(ESP_DIRECTORY)/FreePascalOS/boot
	mkdir -p $(ESP_DIRECTORY)/FreePascalOS/boot
	cp $(MODULE_DIRECTORY)/boot/* $(ESP_DIRECTORY)/FreePascalOS/boot/

image: esp
	scripts/make-disk-image.sh $(ESP_DIRECTORY) $(BUILD_DIRECTORY)/FreePascalOS.img

TEST_DISK := $(BUILD_DIRECTORY)/test-disk.img
# Image flavours (docs/architecture/installer-image.md, "Flavours"):
# IMAGE_FLAVOR=minecraft makes the system disk and the installer image
# with ports/image-minecraft.list's ports besides ports/image.list's
# (Java 25 and 8, LWJGL 2 and 3.2), into files of their own
# (system-disk-minecraft.img, installer-minecraft.img, ports/
# image-root-minecraft): the default image and its ports stay as they
# are. Empty (the default): the default image.
IMAGE_FLAVORS := minecraft
IMAGE_FLAVOR ?=
ifneq ($(filter-out $(IMAGE_FLAVORS),$(IMAGE_FLAVOR)),)
  $(error IMAGE_FLAVOR=$(IMAGE_FLAVOR): the flavours are $(IMAGE_FLAVORS))
endif
IMAGE_FLAVOR_SUFFIX := $(if $(IMAGE_FLAVOR),-$(IMAGE_FLAVOR))
SYSTEM_DISK := $(BUILD_DIRECTORY)/system-disk$(IMAGE_FLAVOR_SUFFIX).img

# A USB stick for real PCs (docs/Building.md, "Real hardware"): one GPT
# disk with the EFI system partition (the loader, the kernel, the boot
# menu of boot/usb) and the system volume with room to spare for the
# boot logs and hardware reports. Written with dd or any image writer.
# USB_IMAGE_MIB sets its whole size (7400: an 8 GB stick), USB_ESP_MIB the ESP's size.
USB_IMAGE := $(BUILD_DIRECTORY)/usb.img

.PHONY: pdf-cmaps
# The predefined CMaps of Adobe's cmap-resources (BSD-3-Clause), downloaded
# into ~/Downloads/sources/cmap-resources (not into the repository); the
# userland build compiles them into the system disk's /lib/pdf/cmaps
# (tools/CMapCompile) when they are there.
pdf-cmaps:
	python3 -I -B scripts/fetch-cmaps.py

.PHONY: filter-lists
# The content blocker's default filter lists (those whose licences allow
# redistribution) and the Public Suffix List, downloaded from their
# official addresses into ~/Downloads/sources/filter-lists (not into the
# repository); the userland build compiles them into the system disk's
# /lib/contentblocking/default-filters.image when they are there.
filter-lists:
	python3 -I -B scripts/fetch-filter-lists.py

.PHONY: usb-image gpu-firmware wifi-firmware bluetooth-firmware ethernet-firmware
usb-image: esp $(SYSTEM_DISK)
	scripts/make-usb-image.sh $(ESP_DIRECTORY) $(SYSTEM_DISK) boot/usb $(USB_IMAGE)

# The installer image (docs/architecture/installer-image.md): a USB stick
# image that boots a live system (kernel option live: every write goes
# to memory, the machine's disks are not mounted) with the live user
# logged in and the installer started, a package cache of the system
# disk's ports and the boot files to install. scripts/test-installer-image.py
# boots it as a USB disk beside an internal disk (make installer-image-test).
INSTALLER_IMAGE := $(BUILD_DIRECTORY)/installer$(IMAGE_FLAVOR_SUFFIX).img

.PHONY: installer-image installer-image-test
# The live volume gets the graphics and Wi-Fi firmware and the kernel's
# modules (/lib/modules/VERSION) as the system disk does (LINUX_FIRMWARE,
# MODULE_DIRECTORY, userland/userland.mk), and the installed system from
# it.
installer-image: esp $(SYSTEM_DISK) $(MODULE_DIRECTORY)/modules.stamp
	LINUX_FIRMWARE_DIRECTORY="$(LINUX_FIRMWARE)" PORTS_IMAGE_ROOT="$(SYSTEM_DISK_PORTS_ROOT)" \
		KERNEL_MODULE_DIRECTORY="$(MODULE_DIRECTORY)/lib/modules" \
		scripts/make-installer-image.sh $(ESP_DIRECTORY) $(USER_BUILD_DIRECTORY) $(PORTS_BUILD_DIRECTORY) \
		$(INSTALLER_IMAGE)

installer-image-test: installer-image
	scripts/test-installer-image.py $(INSTALLER_IMAGE)

# The system's version (shared/SystemVersion.pas) and the release files
# made from it in dist/: the USB image compressed, with its checksum
# (scripts/make-release.sh; the GitHub release workflow publishes them).
SYSTEM_VERSION := $(shell sed -n "s/^  SystemVersionText = '\(.*\)';/\1/p" shared/SystemVersion.pas)

.PHONY: version release-images
version:
	@echo $(SYSTEM_VERSION)

release-images: usb-image installer-image
	scripts/make-release.sh $(SYSTEM_VERSION) $(USB_IMAGE) $(INSTALLER_IMAGE) dist

# Downloads the graphics firmware of scripts/gpu-firmware.list from
# linux-firmware into ~/Downloads/sources/linux-firmware (not into the
# repository); make system-disk then puts it in /lib/firmware.
gpu-firmware:
	scripts/fetch-gpu-firmware.sh

# The same download, which takes scripts/wifi-firmware.list (the Intel,
# Realtek and MediaTek Wi-Fi firmware) and scripts/wifi-firmware-test.list
# (older Intel ucode only the host tests read) along with the graphics
# list.
wifi-firmware:
	scripts/fetch-gpu-firmware.sh

# The same download, for scripts/bluetooth-firmware.list (Intel's ibt
# files).
bluetooth-firmware:
	scripts/fetch-gpu-firmware.sh

# The same download, for scripts/ethernet-firmware.list (Realtek's
# rtl_nic files for the RTL8168, RTL8125 and RTL8126 drivers).
ethernet-firmware:
	scripts/fetch-gpu-firmware.sh

# The system image as a network boot or the Raspberry Pi 5 is served it,
# the RAM disk: compressed (the Pi's firmware fetches it over TFTP at a
# few hundred KiB/s and gives up on a file after 60 s), which the kernel
# unpacks (Drivers.RamDiskDecompression). SYSTEM_IMAGE_COMPRESSION=xz
# (the default, the smallest), gzip, or none for the plain image.
SYSTEM_IMAGE_COMPRESSION ?= xz
XZ_SYSTEM_IMAGE_FLAGS := -6 -T0 --check=crc32
ifeq ($(SYSTEM_IMAGE_COMPRESSION),none)
SYSTEM_IMAGE_SUFFIX :=
else ifeq ($(SYSTEM_IMAGE_COMPRESSION),gzip)
SYSTEM_IMAGE_SUFFIX := .gz
else ifeq ($(SYSTEM_IMAGE_COMPRESSION),xz)
SYSTEM_IMAGE_SUFFIX := .xz
else
$(error SYSTEM_IMAGE_COMPRESSION must be xz, gzip or none)
endif
SERVED_SYSTEM_IMAGE := $(SYSTEM_DISK)$(SYSTEM_IMAGE_SUFFIX)
ARM64_SERVED_SYSTEM_IMAGE := build/arm64/system-disk.img$(SYSTEM_IMAGE_SUFFIX)

$(SYSTEM_DISK).xz: $(SYSTEM_DISK)
	xz $(XZ_SYSTEM_IMAGE_FLAGS) -c $< > $@.tmp
	@mv $@.tmp $@

$(SYSTEM_DISK).gz: $(SYSTEM_DISK)
	gzip -9 -n -c $< > $@.tmp
	@mv $@.tmp $@

.PHONY: served-system-image
served-system-image: $(SERVED_SYSTEM_IMAGE)

# make run and make debug boot a system disk of their own, so what is
# done there (files, passwords, logs in /var/log) stays from one run to
# the next but never reaches the built image the tests copy. It is made
# again from the built image whenever that is rebuilt.
RUN_SYSTEM_DISK := $(BUILD_DIRECTORY)/system-disk-interactive.img

$(RUN_SYSTEM_DISK): $(SYSTEM_DISK)
	cp $(SYSTEM_DISK) $@

# make run's machine memory (RUN_MEMORY=4G and so on; the tests keep their own).
RUN_MEMORY ?= 8G

ifeq ($(ARCH),arm64)
run: esp $(RUN_SYSTEM_DISK)
	MEMORY=$(RUN_MEMORY) scripts/run-qemu-arm64.sh $(ESP_DIRECTORY) $(RUN_SYSTEM_DISK)

debug: esp $(RUN_SYSTEM_DISK)
	MEMORY=$(RUN_MEMORY) scripts/run-qemu-arm64.sh $(ESP_DIRECTORY) --debug $(RUN_SYSTEM_DISK)
else
run: esp $(TEST_DISK) $(RUN_SYSTEM_DISK)
	MEMORY=$(RUN_MEMORY) scripts/run-qemu.sh $(ARCH) $(ESP_DIRECTORY) --copy $(TEST_DISK) $(RUN_SYSTEM_DISK)

debug: esp $(TEST_DISK) $(RUN_SYSTEM_DISK)
	MEMORY=$(RUN_MEMORY) scripts/run-qemu.sh $(ARCH) $(ESP_DIRECTORY) --debug --copy $(TEST_DISK) $(RUN_SYSTEM_DISK)
endif

# Tests of the AArch64 build in QEMU's virt machine: the kernel must
# reach the end of its start-up with every self test passed, with the
# firmware at EL1 and at EL2, on GICv2 and GICv3, and run the file system
# tests on an SD card (SDHCI); coretest must pass on GICv2 and GICv3
# (scripts/test-qemu-arm64-user.sh); a deliberate panic must show its
# back trace; and the graphical session must come up with a shell on the
# serial console (scripts/test-arm64-session.py). make test runs all but
# the GICv3 coretest and the session (arm64-test-if-available), when
# scripts/arm64-test-requirements.sh finds the tools.
.PHONY: arm64-test arm64-test-if-available
arm64-test:
	@$(MAKE) --no-print-directory ARCH=arm64 esp test-disk system-disk
	scripts/test-qemu-arm64.sh build/arm64/esp build/arm64/test-disk-sdsc.img
	scripts/test-qemu-arm64-user.sh build/arm64/esp build/arm64/test-disk.img build/arm64/system-disk.img
	GIC=3 scripts/test-qemu-arm64-user.sh build/arm64/esp build/arm64/test-disk.img build/arm64/system-disk.img
	scripts/test-panic-trace.sh arm64 build/arm64/esp
	scripts/test-arm64-session.py build/arm64/esp build/arm64/system-disk.img

arm64-test-if-available:
	@if scripts/arm64-test-requirements.sh; then \
		$(MAKE) --no-print-directory ARCH=arm64 esp test-disk system-disk && \
		scripts/test-qemu-arm64.sh build/arm64/esp build/arm64/test-disk-sdsc.img && \
		scripts/test-qemu-arm64-user.sh build/arm64/esp build/arm64/test-disk.img build/arm64/system-disk.img && \
		scripts/test-panic-trace.sh arm64 build/arm64/esp; \
	fi

# Network boot of the AArch64 build (docs/Architecture.md, "Trying it on
# a Raspberry Pi 4"). pi-netboot-serve builds, then serves the boot files
# and the system image over HTTP (TFTP=1: TFTP too, port 69 needs root;
# NETBOOT_PORT, NETBOOT_OPTIONS=file for the served options.txt).
# arm64-netboot-test boots QEMU from the network, over HTTP and TFTP.
# The system image is served compressed (SYSTEM_IMAGE_COMPRESSION, xz
# by default; none serves build/arm64/system-disk.img as it is).
# pi-sd-image writes build/arm64/pi-sd.img(.xz) to flash once: the Pi 4
# UEFI firmware (PI_FIRMWARE=zip, default the newest
# ~/Downloads/RPi4_UEFI_Firmware_v*.zip), the loader and an options.txt
# with netboot= and netlog= for SERVER (default this machine);
# PI_IMAGE=standalone adds the system volume instead of netboot=.
.PHONY: pi-netboot-serve arm64-netboot-test pi-sd-image arm64-native-test
# arm64-native-test boots build/arm64/native/fpos.img in QEMU without
# firmware (-kernel, -initrd, a device tree), at EL1 and at EL2, and
# checks netlog and the TCP debug shell over virtio-net
# (scripts/test-arm64-native.py).
arm64-native-test:
	@$(MAKE) --no-print-directory ARCH=arm64 native served-system-image
	scripts/test-arm64-native.py $(NATIVE_IMAGE) $(ARM64_SERVED_SYSTEM_IMAGE)

pi-netboot-serve:
	@$(MAKE) --no-print-directory ARCH=arm64 esp served-system-image
	scripts/netboot-serve.py --esp build/arm64/esp --system-image $(ARM64_SERVED_SYSTEM_IMAGE) \
		$(if $(NETBOOT_PORT),--port $(NETBOOT_PORT)) $(if $(NETBOOT_OPTIONS),--options-file $(NETBOOT_OPTIONS)) \
		$(if $(TFTP),--tftp)

arm64-netboot-test:
	@$(MAKE) --no-print-directory ARCH=arm64 esp served-system-image
	scripts/test-arm64-netboot.sh build/arm64/esp $(ARM64_SERVED_SYSTEM_IMAGE)

pi-sd-image:
	@$(MAKE) --no-print-directory ARCH=arm64 esp $(if $(filter standalone,$(PI_IMAGE)),system-disk)
	scripts/make-pi-sd-image.py --esp build/arm64/esp --output build/arm64/pi-sd.img \
		$(if $(PI_FIRMWARE),--firmware $(PI_FIRMWARE)) $(if $(SERVER),--server $(SERVER)) \
		$(if $(NETBOOT_PORT),--port $(NETBOOT_PORT)) $(if $(NETLOG),--netlog $(NETLOG)) \
		$(if $(filter standalone,$(PI_IMAGE)),--standalone --system-image build/arm64/system-disk.img)

# The Raspberry Pi 5, booted natively by its EEPROM bootloader with a
# device tree (docs/Architecture.md, "Trying it on a Raspberry Pi 5").
# pi5-sd-image writes build/arm64/pi5-sd.img(.xz): config.txt,
# cmdline.txt (netlog=SERVER, default this machine; PI5_OPTIONS=more),
# the device trees from PI5_FIRMWARE (default ~/Downloads/pi5/boot),
# build/arm64/native/fpos.img and the system image as system.img
# (compressed as SYSTEM_IMAGE_COMPRESSION says, xz by default: the
# firmware's TFTP is slow and gives up after 60 s). pi5-eeprom-image
# writes build/arm64/pi5-eeprom.img(.xz), a recovery card setting the
# EEPROM to boot from TFTP at SERVER first, then the SD card (the files
# from PI5_EEPROM, default ~/Downloads/pi5/eeprom). pi5-netboot-serve
# serves build/arm64/pi5-boot over TFTP (port 69: root, or
# net.ipv4.ip_unprivileged_port_start=69) and HTTP.
PI5_SD_IMAGE_ARGUMENTS = --system-image $(ARM64_SERVED_SYSTEM_IMAGE) \
	$(if $(PI5_FIRMWARE),--firmware-files $(PI5_FIRMWARE)) \
	$(if $(SERVER),--server $(SERVER)) $(if $(NETLOG),--netlog $(NETLOG)) \
	$(if $(PI5_OPTIONS),--options "$(PI5_OPTIONS)")
.PHONY: pi5-sd-image pi5-eeprom-image pi5-netboot-serve pi5-eeprom-test
pi5-sd-image:
	@$(MAKE) --no-print-directory ARCH=arm64 native served-system-image
	scripts/make-pi5-sd-image.py $(PI5_SD_IMAGE_ARGUMENTS)

pi5-eeprom-image:
	scripts/make-pi5-eeprom-image.py $(if $(PI5_EEPROM),--eeprom-files $(PI5_EEPROM)) \
		$(if $(SERVER),--server $(SERVER))

pi5-netboot-serve:
	@$(MAKE) --no-print-directory ARCH=arm64 native served-system-image
	scripts/make-pi5-sd-image.py --boot-files-only $(PI5_SD_IMAGE_ARGUMENTS)
	scripts/netboot-serve.py --pi5 build/arm64/pi5-boot $(if $(TFTP_PORT),--tftp-port $(TFTP_PORT)) \
		$(if $(NETBOOT_PORT),--port $(NETBOOT_PORT))

# The EEPROM configuration embedding, on a made-up image (no download).
pi5-eeprom-test:
	scripts/test-pi5-eeprom-image.py

$(TEST_DISK): scripts/make-test-disk.sh scripts/exfat-tool.py scripts/ntfs-tool.py scripts/hfsplus-tool.py \
		scripts/apfs-tool.py scripts/apple_compression.py
	scripts/make-test-disk.sh $@

test-disk: $(TEST_DISK)

test: module-loader-host-test touchpad-test intel-touchpad-test amd-zen-fixes-test touchpad-gesture-test docs-check interrupt-handler-check kpi-check unsigned-loop-check result-name-check incremental-inline-check unicode-test kernel-crypto-test runtime-text-test c-abi-check c-abi-layout-test c-header-example-test call-frame-info-test native-fpc-test fpc-packages-test aml-test region-tree-test mapped-file-test frame-run-test mount-test file-system-image-test fuse-client-test scheduler-policy-test responsiveness-policy-test clock-page-test capsule-test aslr-test acpi-device-test acpi-power-test sntp-test device-tree-test firmware-description-test gem-descriptor-test serial-port-test hdmi-audio-test hda-codec-test display-audio-test vc4-test audio-resampler-test audio-equalizer-test usb-descriptor-test igc-test usb-audio-test camera-test acp-audio-test gamepad-report-test nvme-queue-test iommu-test device-nodes-test device-classes-test typec-dp-test dp-mst-test rtsx-usb-test memstick-legacy-test usb4-test bluetooth-test acpi-table-test virtio-used-ring-test graphics-logic-test intel-gpu-test tcp-test pi5-eeprom-test drawing-test font-test text-test chart-test settings-test logging-test files-test browser-test controls-test date-controls-test time-zone-test system-panels-test shell-test apps-test arcade-test games-test mclauncher-test paint-test crypto-test tls-test wget-test http-test ipv6-test sharing-test network-protocol-test image-test compression-test archive-test partition-test formatting-test boot-entries-test keyboard-layout-test decompression-test media-test video-test ssh-test netstat-test av1-test amdgpu-logic-test wireless-test bluetooth-test driver-ring-test usb-driver-replay-test i2c-driver-replay-test \
		quic-test css-test json-test wasm-test svg-test pdf-test xml-test web-test javascript-test web-layout-test web-load-test web-script-test web-ipc-test content-blocking-test navigation-controls-test imaging-controls-test icon-test cache-policy-test ports-test pkg-test hpet-test laptop-platform-test clang-driver-test devices-test esp $(TEST_DISK) \
		$(SYSTEM_DISK)
	scripts/test-qemu.sh $(ARCH) $(ESP_DIRECTORY) $(TEST_DISK) $(SYSTEM_DISK)
	scripts/test-panic-trace.sh $(ARCH) $(ESP_DIRECTORY)
	scripts/test-memory-pressure.sh $(ARCH) $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-responsiveness.sh $(ARCH) $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-topology.sh $(ESP_DIRECTORY)
	scripts/test-input.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-usb-hubs.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-usb-storage-recovery.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-keyboard-layouts.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-interrupt-remapping.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	$(MAKE) iommu-qemu-test
	scripts/test-clock-sources.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-time-sync.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-session.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-virtio-gpu.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-presentation.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-ssh.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-wireless.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-sharing.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-logging.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-formatting.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-firmware-variables.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-install.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-lcl.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-media-player.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-game-libraries.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-git.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-editors.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-libretro-cores.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	scripts/test-retroarch.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
	$(MAKE) installer-image
	scripts/test-installer-image.py $(INSTALLER_IMAGE)
	$(MAKE) --no-print-directory first-boot-test
	@$(MAKE) --no-print-directory arm64-test-if-available

# The architecture notes' index (docs/Architecture.md) lists every section
# of docs/architecture/*.md; run scripts/docs-index.py after changing a
# heading.
.PHONY: docs-check
docs-check:
	@python3 -I scripts/docs-index.py --check

# Interrupt handlers make no call their level forbids (events, locks,
# logging, waits, the heap); see scripts/check-interrupt-handlers.py.
interrupt-handler-check:
	@python3 -I scripts/check-interrupt-handlers.py

# Drivers use only the kernel programming interface: the units and symbols
# kernel/programming-interface.list names, their own group's units and the
# library units (docs/architecture/driver-framework.md, "The kernel
# programming interface"); see scripts/check-kpi.py. The objects of the
# last kernel build are checked too (those older than their source are
# skipped).
.PHONY: kpi-check
kpi-check:
	@python3 -I scripts/check-kpi.py --objects $(KERNEL_OBJECT_DIRECTORY) --nm $(NM)

# For-loops whose counter is unsigned and whose bound goes below zero when a
# count is zero ("for Index := 0 to Count - 1" with a LongWord Index runs
# four billion times); see docs/architecture/toolchain.md, "Unsigned loop
# counters".
.PHONY: result-name-check
# Functions that read a constant named like themselves: inside a function
# its own name is its result, so the constant is hidden there
# (scripts/check-result-names.py).
result-name-check:
	@python3 -I scripts/check-result-names.py

# An incremental build recompiles the users of an inline routine whose
# body changed: two tiny units built twice with HOST_FPC
# (scripts/check-incremental-inline.py; HOST_FPC=fpc shows the failure).
.PHONY: incremental-inline-check
incremental-inline-check:
	@python3 -I scripts/check-incremental-inline.py build/tools/incremental-inline-check $(HOST_FPC) -O2 -Si $(HOST_TOOL_FLAGS)

.PHONY: unsigned-loop-check
unsigned-loop-check:
	@python3 -I scripts/check-unsigned-loops.py

# What the display server puts on a 2560x1600 firmware framebuffer: its
# passes counted and timed, and no surface a program shows drawn in while
# shown (Shardfield playing, dragged); also run by make test.
.PHONY: presentation-test
presentation-test: esp $(SYSTEM_DISK)
	scripts/test-presentation.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Links that download in the real browser: cross-site (another content
# process) and same-site attachments, redirects to them, undisplayable
# types and the download attribute; the tab stays on its page and Back
# skips no entry (not part of make test).
.PHONY: browser-downloads-qemu-test
browser-downloads-qemu-test: esp $(SYSTEM_DISK)
	scripts/qemu-browser-downloads.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Connection sharing end to end: a router system shares QEMU's user
# network with a client system on a second network (DHCP, DNS forwarding,
# translation, ping, HTTP); also run by make test.
.PHONY: sharing-qemu-test
sharing-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-sharing.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The wireless stack end to end on the simulated radio (simradio) with
# wifisim's access points: scan, open, WPA2, WPA3, transition, OWE and
# hidden networks with DHCP over wlan0, wrong passwords, roaming; also
# run by make test.
.PHONY: wireless-qemu-test
wireless-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-wireless.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Devices behind USB hubs on QEMU's xHCI: hubs in a chain five deep,
# a keyboard, tablet and mouse behind them, the system stick plugged in
# behind a hub while the first program waits for it (rootwait=), disks
# and a hub plugged in and out while the system runs, suspend to RAM;
# also run by make test.
.PHONY: usb-hub-qemu-test
usb-hub-qemu-test: esp $(TEST_DISK) $(SYSTEM_DISK)
	scripts/test-usb-hubs.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# A system stick behind a hub that loses its first two statuses (Bulk-Only
# reset recovery, then a reset of the device in place) and whose primary
# GPT entries are damaged (the backup used); also run by make test.
# USB Attached SCSI in QEMU: usb-uas disks on a SuperSpeed port (bulk
# streams) and on a high speed one (READ READY and WRITE READY), the file
# system tests on both, a rebind, a hot plug and the restart's
# uas_shutdown (scripts/test-uas.py).
.PHONY: uas-qemu-test
uas-qemu-test: esp $(TEST_DISK)
	scripts/test-uas.py $(ESP_DIRECTORY) $(BUILD_DIRECTORY)/test-disk-usb.img

.PHONY: usb-storage-recovery-test
usb-storage-recovery-test: esp $(SYSTEM_DISK)
	scripts/test-usb-storage-recovery.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The log service as the system starts it (text mode): the boot's kernel
# lines, the services' output, Security, a record written kept across a
# reboot; also run by make test.
.PHONY: logging-reboot-test
logging-reboot-test: esp $(SYSTEM_DISK)
	scripts/test-logging.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# LCL programs on the system's own controls: the lazarus port's samples
# (built for the freepascalos widget set) driven with keys and the
# pointer in the graphical session; also run by make test.
.PHONY: lcl-test
lcl-test: esp $(SYSTEM_DISK)
	scripts/test-lcl.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The openjdk port's JDK in the guest (on a second disk): java -version,
# threads, the epoll selector, java.net.http to the build machine,
# WatchService, ProcessBuilder, JNI, the file system provider, the
# collectors, C1 and C2, null checks and stack overflows (KVM; not part
# of make test: the JDK is a long build). OPENJDK_IMAGE: another JDK
# image than the port's stage.
.PHONY: openjdk-test
openjdk-test: esp $(SYSTEM_DISK)
	scripts/test-openjdk.py $(ESP_DIRECTORY) $(SYSTEM_DISK) $(OPENJDK_IMAGE)

.PHONY: openjdk8-test
openjdk8-test: esp $(SYSTEM_DISK)
	JAVA_RELEASE=8 scripts/test-openjdk.py $(ESP_DIRECTORY) $(SYSTEM_DISK) $(OPENJDK8_IMAGE)

# fsstress in the guest (scripts/test-fs-stress.py): a scratch disk per
# format (ext2, ext4 with and without the journal, FAT12/16/32, exFAT,
# NTFS) and a memory volume, stressed by threads and processes up to the
# formats' limits on AHCI, virtio-blk and NVMe, checked live, in full,
# after a remount and after a reboot, then by the build machine's fsck;
# and a crash run on ext4 killed hard, checked after the journal
# replayed (KVM; not part of make test: it takes over twenty minutes).
# FS_STRESS_ONLY=fs,...,crash  FS_STRESS_CONTROLLERS=ahci,ahci-fat32,virtio,nvme
# FS_STRESS_SECONDS (60)  FS_STRESS_SEED  FS_STRESS_CRASH_AFTER (20).
.PHONY: fs-stress-test
fs-stress-test: esp $(SYSTEM_DISK)
	scripts/test-fs-stress.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# GLFW and OpenAL Soft as games (LWJGL's) use them: glfwtest's contexts
# and a window driven with keys and the pointer, altest's sound heard on
# the output's monitor and captured; also run by make test.
.PHONY: game-libraries-test
game-libraries-test: esp $(SYSTEM_DISK)
	scripts/test-game-libraries.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The git, curl and openssl ports in the guest (text mode, KVM): git's
# commands on a repository (a conflict resolved, rebase, stash, hooks,
# submodules), clones by path and file://, clone, fetch and push over
# http, https (a test CA), dumb http and git:// from servers the script
# runs on the build machine, and over the system's ssh to the guest's
# own sshd; curl and openssl themselves. Skipped when the system disk
# has no git (no C toolchain); also run by make test.
.PHONY: time-sync-test
time-sync-test: esp $(SYSTEM_DISK)
	scripts/test-time-sync.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

.PHONY: git-test
git-test: esp $(SYSTEM_DISK)
	scripts/test-git.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Vim (ports/editors/vim) in the guest (text mode, KVM): vi typed into on
# the serial console (insert, search, dd, p, undo, :wq), git commit with
# core.editor=vim, a UTF-8 file shown by vim and nano, ctest's locale
# group (LANG=C.UTF-8), the shell's background lists, and vim over the
# system's ssh with its pseudo-terminal resized while it runs. Skipped
# when the system disk has no vim (no C toolchain); also run by make test.
.PHONY: editors-test
editors-test: esp $(SYSTEM_DISK)
	scripts/test-editors.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The libretro cores (ports/emulators) in the guest: the headless
# frontend tools/LibretroRunner runs each core of
# tools/LibretroRunner/cores.list on freely licensed test content
# (built by make-test-content.py or downloaded and checked), for a
# picture, sound, save states and the frame recorded in
# expected-frames.txt. Cores not on the system disk come from their
# ports' stages on a second disk; a core not built is skipped
# (LIBRETRO_TEST_ONLY=core,... runs some; LIBRETRO_TEST_RECORD=1 records
# the frames). Also run by make test.
.PHONY: libretro-test
libretro-test: esp $(SYSTEM_DISK)
	scripts/test-libretro-cores.py $(ESP_DIRECTORY) $(SYSTEM_DISK)
# RetroArch (ports/emulators/retroarch) in the graphical session: its
# menus drawn, the port's test core run on the glcore, gl and vulkan
# drivers, its tone heard on the output's monitor, keys and a virtual Xbox
# 360 controller reaching it, the core's rumble reaching the controller;
# also run by make test.
.PHONY: retroarch-test
retroarch-test: esp $(SYSTEM_DISK)
	scripts/test-retroarch.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The Media Player in the graphical session on clips the host's ffmpeg
# makes (scripts/make-media-clips.py into build/media-clips): pictures,
# sound, seeking, pausing, frame steps, full screen, the playlist,
# subtitles, a clean end; also run by make test.
# The crash dialog: programs going wrong on purpose (crashtest) on the
# desktop, the dialog's name, reason, back trace, Save report and
# Restart, a service's crash without a dialog, out of memory, the
# reports in /var/crash (scripts/test-crash-dialog.py).
.PHONY: crash-dialog-test
crash-dialog-test: esp $(SYSTEM_DISK)
	scripts/test-crash-dialog.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

.PHONY: media-player-test
media-player-test: esp $(SYSTEM_DISK)
	scripts/test-media-player.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The output equalizer through HD Audio recorded at 48 kHz: Flat bit for
# bit, presets and bands at their designed levels, the Control Panel's
# Sound page (scripts/test-audio-equalizer.py).
.PHONY: audio-equalizer-qemu-test
audio-equalizer-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-audio-equalizer.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# DMA remapping: the core boot test (every disk, network and sound
# driver, xHCI) behind QEMU's Intel IOMMU and then its AMD IOMMU, virtio
# devices through them (iommu_platform=on), with iommu=on and the self
# test on QEMU's edu device (DMA through device addresses, a bad DMA
# reported and fenced, strict and lazy invalidation measured). KVM:
# the core test's timing checks are unreliable under TCG on a busy host.
.PHONY: iommu-qemu-test
iommu-qemu-test: esp $(TEST_DISK) $(SYSTEM_DISK)
	for iommu in "intel-iommu,intremap=on,caching-mode=on" "amd-iommu,intremap=on,dma-remap=on"; do \
		echo "== behind $$iommu"; \
		ACCEL=$${ACCEL:-kvm} TEST_QEMU_MACHINE=q35,kernel-irqchip=split \
		TEST_QEMU_ARGUMENTS="-device $$iommu -device edu" \
		VIRTIO_DEVICE_OPTIONS=",iommu_platform=on,disable-legacy=on" \
		TEST_KERNEL_OPTIONS="iommu=on iommutest" \
		scripts/test-qemu.sh $(ARCH) $(ESP_DIRECTORY) $(TEST_DISK) $(SYSTEM_DISK) > $(BUILD_DIRECTORY)/iommu-qemu-test.log 2>&1; \
		status=$$?; tail -3 $(BUILD_DIRECTORY)/iommu-qemu-test.log; \
		grep -a '\[iommu\]' $(BUILD_DIRECTORY)/iommu-qemu-test.log; \
		[ $$status -eq 0 ] || { echo "TEST FAILED: behind $$iommu (log: $(BUILD_DIRECTORY)/iommu-qemu-test.log)"; exit 1; }; \
		grep -aq 'iommu\] self test: passed' $(BUILD_DIRECTORY)/iommu-qemu-test.log || { echo "TEST FAILED: the IOMMU self test did not pass behind $$iommu"; exit 1; }; \
		grep -aq 'iommu\] DMA remapping on' $(BUILD_DIRECTORY)/iommu-qemu-test.log || { echo "TEST FAILED: DMA remapping not on behind $$iommu"; exit 1; }; \
	done; echo "IOMMU QEMU TEST PASSED"

# The same behind QEMU's virtio-iommu-pci (found by the VIOT; no
# interrupt remapping): translated DMA for the disks and network cards
# and the edu self test's bad DMA reported through the event queue.
.PHONY: virtio-iommu-qemu-test
virtio-iommu-qemu-test: esp $(TEST_DISK) $(SYSTEM_DISK)
	ACCEL=$${ACCEL:-kvm} TEST_QEMU_MACHINE=q35 \
	TEST_QEMU_ARGUMENTS="-device virtio-iommu-pci -device edu" \
	VIRTIO_DEVICE_OPTIONS=",iommu_platform=on,disable-legacy=on" \
	TEST_KERNEL_OPTIONS="iommu=on iommutest" \
	scripts/test-qemu.sh $(ARCH) $(ESP_DIRECTORY) $(TEST_DISK) $(SYSTEM_DISK) > $(BUILD_DIRECTORY)/virtio-iommu-qemu-test.log 2>&1; \
	status=$$?; tail -3 $(BUILD_DIRECTORY)/virtio-iommu-qemu-test.log; \
	grep -a '\[iommu\]\|\[virtio-iommu\]' $(BUILD_DIRECTORY)/virtio-iommu-qemu-test.log; \
	[ $$status -eq 0 ] || { echo "TEST FAILED (log: $(BUILD_DIRECTORY)/virtio-iommu-qemu-test.log)"; exit 1; }; \
	grep -aq 'iommu\] self test: passed' $(BUILD_DIRECTORY)/virtio-iommu-qemu-test.log || { echo "TEST FAILED: the IOMMU self test did not pass"; exit 1; }; \
	grep -aq 'iommu\] DMA remapping on (virtio-iommu' $(BUILD_DIRECTORY)/virtio-iommu-qemu-test.log || { echo "TEST FAILED: DMA remapping not on"; exit 1; }; \
	echo "VIRTIO IOMMU QEMU TEST PASSED"

# Interrupt remapping behind QEMU's Intel and AMD IOMMUs (intremap=on):
# the console, a level triggered line, messages, and after suspend to RAM;
# also run by make test.
# User-mode drivers in QEMU (scripts/test-user-mode-drivers.py): the relay
# test device's driver in a confined host, drivertest's completion,
# cancel, deadlines, crash and restart, sandbox and latency, and a driver
# that hangs at its start marked failed.
.PHONY: user-mode-driver-test
user-mode-driver-test: esp $(SYSTEM_DISK)
	scripts/test-user-mode-drivers.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# User-mode USB drivers in QEMU (driver.test=usb,usb-virtual): the driver
# index from the packages' manifests, the virtual QMK keyboard and Xbox
# 360 pad driven by qmk-backlight and gamepad-vendor, QEMU's USB keyboard
# taken by usbtest (reads, crash-every, unplugged in flight, the ledger
# after), both packages crashing every 2 s and still working, drivers
# mode, and the interrupt to event latency in user and kernel mode.
.PHONY: usb-user-mode-driver-test
usb-user-mode-driver-test: esp $(SYSTEM_DISK)
	scripts/test-usb-user-mode-drivers.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The drivers new in U3 in QEMU (docs/architecture/
# driver-framework-user-mode-u3.md): usb-serial on QEMU's FTDI adapter
# (U3_TESTS= picks sections).
usb-u3-driver-test: esp $(SYSTEM_DISK)
	scripts/test-usb-u3-drivers.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# User-mode I2C, GPIO, ACPI and HID sensor drivers in QEMU
# (driver.test=i2c,gpio,hid-virtual; an SSDT of test devices compiled with
# iasl): the i801 SMBus host, i2ctest through every U4 grant, at24 on
# QEMU's i2c-ddc (reads alike while it crashes every 2 s, restart,
# unbind and bind), the virtual sensor hub through hid-sensor-hub in user
# mode and in kernel mode.
.PHONY: i2c-user-mode-driver-test
i2c-user-mode-driver-test: esp $(SYSTEM_DISK)
	python3 -I scripts/test-i2c-user-mode-drivers.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# User-mode PCI drivers in QEMU (U5, driver.test=pci): virtio-rng in user
# mode, virtio-input and the rtl8139test DMA driver behind intel-iommu and
# then amd-iommu (DMA in a domain of the function's own, MSI-X and INTx),
# crash-every, the host exiting, a DMA outside the domain and an interrupt
# left unacknowledged each restarting it, unbind with nothing left,
# suspend to idle; without an IOMMU DMA refused, then unconfined with
# driver.dma-without-iommu=unconfined (PCI_TESTS= picks machines).
.PHONY: user-mode-pci-qemu-test
user-mode-pci-qemu-test: esp $(SYSTEM_DISK)
	python3 -I scripts/test-user-mode-pci-drivers.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The card reader's block class end to end in QEMU: rtsxtest (the rtsx-pci
# driver on a modelled reader and SD card, bound to pci-testdev) publishes
# the card as a disk, which dd reads and writes (the rtsx machine of the
# script above).
.PHONY: rtsx-pci-qemu-test
rtsx-pci-qemu-test: esp $(SYSTEM_DISK)
	PCI_TESTS=rtsx python3 -I scripts/test-user-mode-pci-drivers.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The USB camera in QEMU (driver.test=usb,usb-virtual): usb-video in user
# mode on the relay's virtual UVC camera (frame rate, drops, processor
# time, ErrorNoSpace for 640x480, controls, crash-every while streaming),
# usbisotest's isochronous OUT transfers through the bus ring on QEMU's
# usb-audio and the ledger after its removal; then the same camera in
# kernel mode, with the latency of both paths.
.PHONY: usb-camera-test
usb-camera-test: esp $(SYSTEM_DISK)
	scripts/test-usb-camera-user-mode.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

.PHONY: user-mode-u6-measurements
user-mode-u6-measurements: esp $(SYSTEM_DISK)
	scripts/measure-user-mode-u6.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

.PHONY: interrupt-remapping-test
interrupt-remapping-test: esp $(SYSTEM_DISK)
	scripts/test-interrupt-remapping.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The device manager in QEMU: the [devices] list, driver.disable= (an
# RTL8139 left without its driver), /dev/devices through the devices
# command (tree, show, why, drivers, timeline), and an NVMe drive hot
# plugged into a PCI Express root port (QEMU's monitor) found by devices
# rescan, bound to nvme, its disk announced and devices events told
# (docs/architecture/device-nodes.md).
.PHONY: device-nodes-qemu-test
device-nodes-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-device-nodes.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Stop and start (migration phase 3, docs/architecture/stop-and-start.md):
# each converted driver restarted, rebound, unbound and bound while its
# device is in use (cards ping, disks read, sound plays, USB behind
# xHCI), nothing left in the ledger after each removal, the system
# volume's disk refused without --force, cycling under load, the PS/2
# keyboard typing across its port's restart, the ACPI drivers (power.aml:
# batteries, AC, thermal, lid, buttons, processors) and the refusals, a
# second COM port and an SD card. DRIVERS= picks parts
# (net,disk,audio,usb,refuse,cycle,input,acpi,serial,sdhci);
# TEST_KERNEL_OPTIONS=driver.check=all for checking mode.
.PHONY: module-loader-qemu-test
module-loader-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-module-loader.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The boot set (docs/architecture/boot-set.md): the system volume on
# AHCI, virtio-blk, NVMe, USB storage and an SD card with their drivers
# linked from the loader's copies; a boot module missing, one with a bad
# signature, one that is no module, and no boot-set file, each named.
.PHONY: boot-set-qemu-test
boot-set-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-boot-set.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The modules' match rules in kernel/modules.list, taken from their
# drivers' tables: boots, loads every module by name and writes the
# rules the loader says their index entries lack (docs/architecture/
# module-loader.md, "The module list"). Run after changing a driver's
# table; the kernel is built again with the index that has them.
.PHONY: module-rules
module-rules: esp $(SYSTEM_DISK)
	scripts/test-module-loader.py --collect-rules $(ESP_DIRECTORY) $(SYSTEM_DISK) kernel/modules.list

.PHONY: driver-rebind-qemu-test
driver-rebind-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-driver-rebind.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Recovery (docs/architecture/driver-framework-recovery.md): failures
# injected with driver.inject= - an NVMe request lost (the watchdog, the
# ladder's FLR restarts, disabled at the fourth), the simulated radio's
# firmware reporter (its own recovery, then the ladder), a USB stick's
# transfers timing out (a reset on its port), a fault in the recovery
# test module's start (unwound at its recovery point, started again).
.PHONY: recovery-qemu-test
recovery-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-recovery.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Module unload and swap (migration phase 7, docs/architecture/
# driver-framework-recovery.md, "As built (phase 7)"): reloads under
# load (the system volume's driver, virtio-net during a ping, USB audio
# while playing), the refusals, CYCLES (MODULE_CYCLES, 100) unloads and
# loads with the kernel's memory checked, suspend to idle, and the test
# driver's script: a swap that rolls back, a leak, a kept copy, a stop
# hanging in module code (fresh copy; unload refused, device disabled).
.PHONY: module-unload-qemu-test
module-unload-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-module-unload.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Control (migration phase 8, docs/architecture/driver-framework.md, "As
# built (phase 8)"): safe mode (the boot set and the safe modules only,
# the rest DEVICE-DISABLED/SAFE-MODE), the boot menu's Safe mode and
# Disable a driver... driven over the serial console, and last known
# good (a module hanging in its start, the machine stopped, the next
# boot naming it and leaving it out with driver.last-known-good=on).
.PHONY: control-qemu-test
control-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-control.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The same with supervisor protection keys on (pks=on; QEMU's TCG, which
# has PKS, KVM giving guests none): the kernel's data tagged, modules'
# calls into the kernel through their thunks, the test module's write
# into the kernel's data faulting on its key.
.PHONY: recovery-pks-qemu-test
recovery-pks-qemu-test: esp $(SYSTEM_DISK)
	PROTECTION_KEYS=1 scripts/test-recovery.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# HD Audio codecs as sub-nodes of their controller (docs/architecture/
# device-nodes.md): three QEMU codecs, each a node with the generic codec
# driver and its jacks as properties; the controller and one codec
# restarted while playing, the controller unbound and bound.
.PHONY: hdaudio-codecs-qemu-test
hdaudio-codecs-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-hdaudio-codecs.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Hardware error records in QEMU: AER errors injected at a device behind
# a PCI Express root port, machine checks from the monitor (corrected,
# action required in a program, fatal), the fatal record kept in the
# error record store (acpi-erst) and read back after the reset
# (docs/architecture/hardware-errors.md).
hardware-errors-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-hardware-errors.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The boot menu's hardware report (mode=report) from a USB stick image in
# QEMU, twice: the report folder, its files and the power off, then the
# stick nearly full (docs/hardware-reports.md).
hwreport-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-hwreport.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# USB devices and interfaces as device nodes in QEMU: the [devices]
# list's USB part, the tree below the xHCI function, a keyboard
# interface's candidates (hid by its fallback class rule, no gamepad),
# driver.disable=audio, and a USB disk and a keyboard plugged in and
# out through QEMU's monitor, their nodes bound and removed, with the
# events (docs/architecture/device-nodes.md, "USB").
.PHONY: usb-nodes-qemu-test
usb-nodes-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-usb-nodes.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

.PHONY: usb-net-qemu-test
# USB network devices in QEMU (docs/architecture/driver-framework-usb-
# class-drivers.md, "USB Ethernet"): usb-net's CDC Ethernet configuration
# (cdc_ether) and its RNDIS one (rndis_host, chosen by usbconfig=) on
# xHCI, each configured by DHCP and pinging the gateway.
usb-net-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-usb-net.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

.PHONY: dwc2-qemu-test
# DWC2 on QEMU's raspi4b (docs/architecture/driver-framework-status.md,
# "DWC2"): the native AArch64 image with the Pi 4 device tree, a hub, a
# keyboard and a USB stick holding the system disk; the boot from the
# stick, a file written and read, keys typed. PI4_FIRMWARE_ZIP is the Pi
# 4 UEFI firmware zip the device tree comes from.
PI4_FIRMWARE_ZIP ?= $(HOME)/Downloads/RPi4_UEFI_Firmware_v1.53.zip
dwc2-qemu-test:
	$(MAKE) ARCH=arm64 native system-disk
	scripts/test-dwc2.py build/arm64/native/fpos.img build/arm64/system-disk.img $(PI4_FIRMWARE_ZIP)

.PHONY: ehci-qemu-test
# EHCI in QEMU (docs/architecture/driver-framework-status.md, "The USB
# core and EHCI"): usb-ehci with a keyboard, a tablet and a USB disk, and
# ICH9's EHCI with UHCI companions, whose full speed mouse is handed to a
# companion; a disk and a keyboard plugged in and out.
ehci-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-ehci.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The resource ledger on USB unplug in QEMU, every driver in checking
# mode (driver.check=all): a keyboard, a mouse, a tablet, a USB disk, a
# USB audio device, a mouse behind a hub and a hub with a keyboard
# behind it plugged in and out CYCLES times (default 2), the check
# after each removal finding nothing left and no check failing;
# devices show's ledger and devices drivers' checking mode
# (docs/architecture/resource-ledger.md).
.PHONY: usb-ledger-qemu-test
usb-ledger-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-usb-ledger.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Sound registrations at once (docs/architecture/sound.md, "Registering
# and its lock"): three kernel threads register a codec's input, a
# headset's and an output together, round after round; /dev's names
# each once, in their ranks' order.
.PHONY: audio-registration-qemu-test
audio-registration-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-audio-registration.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Intel's TCO watchdog in QEMU: q35's ICH9 LPC bridge's TCO through
# lpc-ich and itco-wdt, armed by the watchdog option when its module
# loads, petted (no reset) for 25 s.
.PHONY: tco-watchdog-qemu-test
tco-watchdog-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-tco-watchdog.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

.PHONY: time-alarm-qemu-test
time-alarm-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-time-alarm.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

.PHONY: capsule-loader-qemu-test
capsule-loader-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-capsule-loader.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

.PHONY: virtio-balloon-qemu-test
virtio-balloon-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-virtio-balloon.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# virtio-mmio on QEMU's microvm (OVMF's MICROVM.4m.fd): the boot and
# system disks, the entropy source and the network card behind its
# transports, found by ACPI (LNRO0005; legacy version 1 and modern
# version 2) and by virtio_mmio.device= with ACPI off.
.PHONY: virtio-mmio-qemu-test
virtio-mmio-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-virtio-mmio.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# virtio-console: QEMU's virtio-serial-pci with a named port and a
# console, data both ways over Unix sockets, and virtio-serial-device on
# microvm without multiport.
.PHONY: virtio-console-qemu-test
virtio-console-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-virtio-console.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# 9p over virtio: QEMU's -virtfs on scratch folders under build/, the
# shell's file operations, a 6 MiB file both ways, the cache modes and
# extended attributes (the kernel's sharedfolder.selftest), and
# virtio-9p-device on microvm.
.PHONY: virtio-9p-qemu-test
virtio-9p-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-virtio-9p.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# virtio-snd: QEMU's virtio-sound-pci on its wav backend (the tones
# checked by check-audio.py), recording from a second card, a card QEMU
# refuses JACK_INFO for, and virtio-sound-device on microvm.
.PHONY: virtio-sound-qemu-test
virtio-sound-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-virtio-sound.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The device classes in QEMU (docs/architecture/device-classes.md): the
# ACPI batteries and thermal zones, a USB stick and an AHCI CD drive
# through the SCSI layer, an SD card through the card host class and
# virtio-rng as an entropy source, each shown by devices with its
# attributes.
.PHONY: device-classes-qemu-test
device-classes-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-device-classes.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# ACPI devices as device nodes in QEMU, with tools/AcpiPowerTest's
# batteries, thermal zones and laptop devices as an SSDT: the [devices]
# list's ACPI part (battery, ac, thermal, button, i8042, rtc-cmos, hpet,
# cros-ec-lpc, processor), a battery's binding and properties through
# devices, powerstat's batteries, and driver.disable=battery leaving
# them disabled (docs/architecture/device-nodes.md, "ACPI").
.PHONY: acpi-nodes-qemu-test
acpi-nodes-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-acpi-nodes.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The timers in several configurations (the HPET as the clock and the
# broadcast timer, by I/O APIC input, FSB message and legacy replacement,
# the watchdog's fallback, no HPET nor PIT, KVM), each with timetest,
# powerstat's checks and a suspend to RAM; also run by make test.
.PHONY: clock-sources-test
clock-sources-test: esp $(SYSTEM_DISK)
	scripts/test-clock-sources.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Running out of memory (a process ended with 137, the system alive) and
# discards reaching the disks (image files shrink) in a 256 MiB guest;
# also run by make test.
.PHONY: memory-pressure-test
memory-pressure-test: esp $(SYSTEM_DISK)
	scripts/test-memory-pressure.sh $(ARCH) $(ESP_DIRECTORY) $(SYSTEM_DISK)

# A program spinning 16 threads and one taking memory without end beside
# a 10 ms sleep loop whose lateness must stay bounded; the memory taker
# refused or ended, the system usable afterwards, a job's limit; in a
# 512 MiB guest with four processors; also run by make test.
.PHONY: responsiveness-test
responsiveness-test: esp $(SYSTEM_DISK)
	scripts/test-responsiveness.sh $(ARCH) $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Two packages of four cores with two threads each in two memory nodes:
# the processor layout the kernel finds must match QEMU's command line;
# also run by make test.
.PHONY: topology-test
topology-test: esp
	scripts/test-topology.sh $(ESP_DIRECTORY)

# Panics on purpose (the testpanic kernel option) and checks the back
# trace; also run by make test. Works for ARCH=arm64 too.
.PHONY: panic-trace-test
panic-trace-test: esp
	scripts/test-panic-trace.sh $(ARCH) $(ESP_DIRECTORY)

# Not part of make test: runtime power on QEMU (docs/architecture/
# driver-framework-runtime-power.md): a test driver's device behind a
# root port suspends after its delay to D3hot, the port to D3cold through
# the test SSDT's power resource; holds, the configuration restored, a
# failed resume's restart, Device Manager's view, no leaked holds, and
# suspend to idle with the standby constraint check (ACCEL=kvm for KVM).
.PHONY: runtime-power-test
runtime-power-test: esp $(SYSTEM_DISK)
	scripts/test-runtime-power.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Not part of make test: suspends to idle three times, woken by a timer,
# a key and the power button (ACCEL=kvm for KVM).
.PHONY: suspend-idle-test
suspend-idle-test: esp $(SYSTEM_DISK)
	scripts/test-suspend-idle.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# Not part of make test (it takes a minute a round under TCG): suspends
# and wakes the input test's machine ROUNDS times (ACCEL=kvm for KVM,
# POINTERS=1 to check the mouse and tablet after each wake, LOAD=1 to keep
# programs starting and ending across each suspend).
ROUNDS ?= 30
suspend-stress: esp $(TEST_DISK) $(SYSTEM_DISK)
	scripts/stress-suspend.py $(ESP_DIRECTORY) $(SYSTEM_DISK) $(ROUNDS)

include userland/userland.mk
include ports/ports.mk
# The C toolchain and runtime (make c-toolchain, c-runtime, c-test).
include toolchain/c-runtime.mk
# C headers generated from Pascal declarations (make c-abi-check, ...).
include toolchain/c-headers.mk

# --- Tools -----------------------------------------------------------------

FONT_SOURCE ?= /usr/share/kbd/consolefonts/ter-116n.psf.gz
FONT_TOOL := build/tools/PsfToPascal

$(FONT_TOOL): tools/PsfToPascal/PsfToPascal.pas
	@mkdir -p build/tools
	$(HOST_FPC) -O2 $(HOST_TOOL_FLAGS) -FEbuild/tools -FUbuild/tools $<

FONT_UNPACKED := build/tools/$(basename $(notdir $(FONT_SOURCE)))

# The AML interpreter (kernel/firmware) is plain Pascal: it builds for the
# host too, and runs there against tables captured from QEMU's machines.
AML_TEST := build/tools/AmlTest
AML_TEST_SOURCES := tools/AmlTest/AmlTest.pas $(wildcard kernel/firmware/Firmware.Aml*.pas) \
	$(wildcard kernel/firmware/Firmware.Acpi*.pas) shared/Runtime.Memory.pas
AML_TEST_MACHINES := q35 pc

$(AML_TEST): $(AML_TEST_SOURCES)
	@mkdir -p build/tools/aml-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/firmware -Fushared -FEbuild/tools -FUbuild/tools/aml-units $<

# Malformed tables (make-malformed.py): each must fail cleanly, none may
# crash, hang or write outside its blocks.
AML_MALFORMED := build/tools/aml-malformed

$(AML_MALFORMED)/CASES: tools/AmlTest/make-malformed.py
	python3 -I $< $(AML_MALFORMED)

aml-test: $(AML_TEST) $(AML_MALFORMED)/CASES
	@for machine in $(AML_TEST_MACHINES); do \
		$(AML_TEST) tools/AmlTest/qemu-$$machine-dsdt.aml > build/tools/aml-$$machine.out && \
		diff -u tools/AmlTest/qemu-$$machine.expected build/tools/aml-$$machine.out > /dev/null || \
		{ echo "AML TEST FAILED: $$machine (diff tools/AmlTest/qemu-$$machine.expected build/tools/aml-$$machine.out)"; exit 1; }; \
	done; echo "AML TEST PASSED: $(AML_TEST_MACHINES)"
	timeout 300 $(AML_TEST) --malformed $(AML_MALFORMED)

# The module loader's plain units (kernel/modules) on the host: relocations
# compared with GNU ld's link of the same objects, arm64's decoded, and the
# refusals (docs/architecture/module-loader.md, "Tests").
MODULE_LOADER_TEST := build/tools/ModuleLoaderTest

$(MODULE_LOADER_TEST): tools/ModuleLoaderTest/ModuleLoaderTest.pas $(wildcard kernel/modules/Modules.*.pas) \
		kernel/io/Io.MatchRuleText.pas shared/Elf64.pas
	@mkdir -p build/tools/module-loader-units
	$(FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/modules -Fukernel/io -Fushared -FEbuild/tools \
		-FUbuild/tools/module-loader-units $<

module-loader-host-test: $(MODULE_LOADER_TEST)
	python3 -I tools/ModuleLoaderTest/run-module-loader-test.py $(MODULE_LOADER_TEST) build/tools/module-loader-work \
		$(wildcard build/amd64/modules/lib/modules/*/*.fmod build/arm64/modules/lib/modules/*/*.fmod)

# The region tree of user address spaces (Processes.RegionTree) on the
# host, against a plain list doing the same the slow way.
REGION_TREE_TEST := build/tools/RegionTreeTest

$(REGION_TREE_TEST): tools/RegionTreeTest/RegionTreeTest.pas kernel/processes/Processes.RegionTree.pas \
		kernel/processes/Processes.UserRegions.pas kernel/processes/Processes.RegionEditing.pas
	@mkdir -p build/tools/region-tree-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/processes -FEbuild/tools -FUbuild/tools/region-tree-units $<

region-tree-test: $(REGION_TREE_TEST)
	$(REGION_TREE_TEST)

# The arithmetic of mapped files (page table entries, change and
# write-back ranges: Processes.MappedPageEntries, Processes.MappedFileRanges)
# on the host.
MAPPED_FILE_TEST := build/tools/MappedFileTest

$(MAPPED_FILE_TEST): tools/MappedFileTest/MappedFileTest.pas kernel/processes/Processes.MappedPageEntries.pas 		kernel/processes/Processes.MappedFileRanges.pas
	@mkdir -p build/tools/mapped-file-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/processes -FEbuild/tools -FUbuild/tools/mapped-file-units $<

mapped-file-test: $(MAPPED_FILE_TEST)
	$(MAPPED_FILE_TEST)

# The block cache's sizing, the batched discard ranges and the
# out-of-memory scores on the host.
CACHE_POLICY_TEST := build/tools/CachePolicyTest

$(CACHE_POLICY_TEST): tools/CachePolicyTest/CachePolicyTest.pas kernel/io/Io.BlockCacheSizing.pas \
		kernel/filesystems/FileSystem.DiscardRanges.pas kernel/processes/Processes.OutOfMemoryScores.pas
	@mkdir -p build/tools/cache-policy-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/io -Fukernel/filesystems -Fukernel/processes -FEbuild/tools \
		-FUbuild/tools/cache-policy-units $<

.PHONY: cache-policy-test
cache-policy-test: $(CACHE_POLICY_TEST)
	$(CACHE_POLICY_TEST)

# The scheduler's rules on the host: priority boosts and inheritance
# (Kernel.PriorityBoosts), processor sets, CPUID layouts of real
# processors, placement and fair share by capacity.
SCHEDULER_POLICY_TEST := build/tools/SchedulerPolicyTest

$(SCHEDULER_POLICY_TEST): tools/SchedulerPolicyTest/SchedulerPolicyTest.pas tools/SchedulerPolicyTest/TopologyChecks.pas \
		tools/SchedulerPolicyTest/PerformanceChecks.pas kernel/core/Kernel.PerformancePolicy.pas kernel/core/Kernel.VirtualTime.pas kernel/core/Kernel.ThreadQos.pas kernel/core/Kernel.RealTimePolicy.pas kernel/core/Kernel.TimerSlack.pas kernel/core/Kernel.GroupLimits.pas \
		kernel/core/Kernel.PriorityBoosts.pas kernel/core/Kernel.ProcessorSets.pas kernel/core/Kernel.CpuidTopology.pas \
		kernel/core/Kernel.TopologyDefinitions.pas kernel/core/Kernel.PlacementPolicy.pas kernel/core/Kernel.FairShare.pas
	@mkdir -p build/tools/scheduler-policy-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/core -Futools/SchedulerPolicyTest -FEbuild/tools -FUbuild/tools/scheduler-policy-units $<

scheduler-policy-test: $(SCHEDULER_POLICY_TEST)
	$(SCHEDULER_POLICY_TEST)

# What keeps the system usable whatever one program does, on the host:
# priority classes, fair share between processes (with a small
# simulation), the memory reserves, commit limit and commit pressure
# (with a simulation of the commit policy), the thrash guard.
RESPONSIVENESS_POLICY_TEST := build/tools/ResponsivenessPolicyTest

$(RESPONSIVENESS_POLICY_TEST): tools/ResponsivenessPolicyTest/ResponsivenessPolicyTest.pas \
		tools/ResponsivenessPolicyTest/CommitSimulation.pas \
		kernel/core/Kernel.PriorityBoosts.pas kernel/core/Kernel.PriorityClasses.pas kernel/core/Kernel.FairShare.pas \
		kernel/memory/Memory.Reserves.pas kernel/memory/Memory.ThrashGuard.pas shared/Abi.SystemCalls.inc
	@mkdir -p build/tools/responsiveness-policy-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Futools/ResponsivenessPolicyTest -Fukernel/core -Fukernel/memory -Fushared -FEbuild/tools \
		-FUbuild/tools/responsiveness-policy-units $<

.PHONY: responsiveness-policy-test
responsiveness-policy-test: $(RESPONSIVENESS_POLICY_TEST)
	$(RESPONSIVENESS_POLICY_TEST)

# The clock page's arithmetic (shared/ClockPageMath.inc: the kernel's and
# every program's) on the host.
CLOCK_PAGE_TEST := build/tools/ClockPageTest

$(CLOCK_PAGE_TEST): tools/ClockPageTest/ClockPageTest.pas shared/Runtime.ClockPage.pas shared/ClockPageMath.inc \
		shared/Abi.SystemCalls.inc
	@mkdir -p build/tools/clock-page-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fushared -FEbuild/tools -FUbuild/tools/clock-page-units $<

clock-page-test: $(CLOCK_PAGE_TEST)
	$(CLOCK_PAGE_TEST)

# Firmware updates' pure parts on the host: the block descriptor lists of
# UpdateCapsule and the ESRT's checks.
CAPSULE_TEST := build/tools/CapsuleTest

$(CAPSULE_TEST): tools/CapsuleLoaderTest/CapsuleTest.pas tools/CryptoTest/TestChecks.pas \
		shared/Boot.FirmwareResources.pas kernel/firmware/Firmware.CapsuleBlocks.pas
	@mkdir -p build/tools/capsule-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fushared -Fukernel/firmware -Futools/CryptoTest -FEbuild/tools \
		-FUbuild/tools/capsule-units $<

capsule-test: $(CAPSULE_TEST)
	$(CAPSULE_TEST)

# The x86-64 HAL's timer arithmetic on the host: the ACPI HPET table, the
# HPET's units and 32-bit wrap, CPUID 15h/16h and kvmclock frequencies and
# the clock watchdog's rule (Hal.HpetTable, Hal.HpetMath, Hal.TimerFrequencies),
# the calibration's bracketed samples and median (Hal.CalibrationSamples).
# A laptop's platform without the laptop: the ChromeOS EC's host commands
# and memory map, its LPC transport against a played controller, the
# backlight's levels, and motion sensors (a HID accelerometer, its mount
# matrix, the screen's orientation and the hinge angle)
# (tools/LaptopPlatformTest).
LAPTOP_PLATFORM_TEST := build/tools/LaptopPlatformTest

$(LAPTOP_PLATFORM_TEST): $(wildcard tools/LaptopPlatformTest/*.pas) \
		kernel/drivers/platform/Drivers.ChromeEcCommands.pas kernel/drivers/platform/Drivers.ChromeEcLpc.pas \
		kernel/drivers/platform/Drivers.ChromeEcCells.pas \
		kernel/drivers/platform/Drivers.ChromeEcPowerDelivery.pas kernel/drivers/platform/Drivers.AmdPmcMailbox.pas \
		kernel/drivers/hid/Drivers.HidFieldTable.pas kernel/drivers/hid/Drivers.HidSensors.pas \
		kernel/io/Io.SensorMountMatrix.pas kernel/io/Io.SwitchStates.pas shared/SensorOrientation.pas \
		userland/system/displayserver/Server.Rotation.pas userland/lib/drawing/Drawing.Rectangles.pas \
		kernel/drivers/usb/Drivers.QmkVia.pas kernel/power/Power.StandbyCalls.pas \
		shared/BacklightLevels.pas shared/AmbientBrightness.pas shared/Runtime.Memory.pas \
		kernel/drivers/platform/Drivers.MsiEcConfigurations.pas kernel/drivers/i2c/Drivers.AccelerometerChips.pas
	@mkdir -p build/tools/laptop-platform-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/platform -Fukernel/drivers/hid -Fukernel/drivers/usb -Fukernel/drivers/i2c -Fukernel/power -Fukernel/io \
		-Fushared -Futools/LaptopPlatformTest -Fuuserland/system/displayserver -Fuuserland/lib/drawing -FEbuild/tools \
		-FUbuild/tools/laptop-platform-units tools/LaptopPlatformTest/LaptopPlatformTest.pas

laptop-platform-test: $(LAPTOP_PLATFORM_TEST)
	$(LAPTOP_PLATFORM_TEST)

# The platform drivers' logic against played hardware: the Intel PMC
# core's tables, counters, LTRs, substates and views
# (tools/PlatformDriversTest).
PLATFORM_DRIVERS_TEST := build/tools/PlatformDriversTest

$(PLATFORM_DRIVERS_TEST): $(wildcard tools/PlatformDriversTest/*.pas) $(wildcard kernel/drivers/platform/Drivers.IntelPmc*.pas) $(wildcard kernel/drivers/platform/Drivers.AmdPmf*.pas) \
		$(wildcard kernel/drivers/hid/Drivers.AmdSfh*.pas) kernel/drivers/hid/Drivers.HidFieldTable.pas \
		kernel/drivers/hid/Drivers.HidSensors.pas kernel/io/Io.ViewText.pas shared/Runtime.Memory.pas
	@mkdir -p build/tools/platform-drivers-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/platform -Fukernel/drivers/hid -Fukernel/io -Fushared \
		-Futools/PlatformDriversTest -FEbuild/tools -FUbuild/tools/platform-drivers-units \
		tools/PlatformDriversTest/PlatformDriversTest.pas

platform-drivers-test: $(PLATFORM_DRIVERS_TEST)
	$(PLATFORM_DRIVERS_TEST)

# The TPM's commands, answers and command response buffer against a
# played device (docs/architecture/security-devices.md).
TPM_TEST := build/tools/TpmTest

TPM_TIS_TEST := build/tools/TpmTisTest

$(TPM_TEST): tools/TpmTest/TpmTest.pas kernel/firmware/Firmware.TpmCommands.pas \
		kernel/drivers/tpm/Drivers.TpmTransport.pas kernel/drivers/tpm/Drivers.TpmCrb.pas
	@mkdir -p build/tools/tpm-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/firmware -Fukernel/drivers/tpm -FEbuild/tools -FUbuild/tools/tpm-units \
		tools/TpmTest/TpmTest.pas

# The TIS FIFO against a played register file.
$(TPM_TIS_TEST): tools/TpmTest/TpmTisTest.pas tools/TpmTest/TpmTisChecks.inc kernel/firmware/Firmware.TpmCommands.pas \
		kernel/drivers/tpm/Drivers.TpmTransport.pas kernel/drivers/tpm/Drivers.TpmTis.pas
	@mkdir -p build/tools/tpm-tis-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/firmware -Fukernel/drivers/tpm -Fitools/TpmTest -FEbuild/tools \
		-FUbuild/tools/tpm-tis-units tools/TpmTest/TpmTisTest.pas

tpm-test: $(TPM_TEST) $(TPM_TIS_TEST)
	$(TPM_TEST)
	$(TPM_TIS_TEST)

# The ME interface's core against a played ME (docs/architecture/security-devices.md).
MEI_TEST := build/tools/MeiTest

$(MEI_TEST): tools/MeiTest/MeiTest.pas tools/MeiTest/MeiFirmware.inc tools/MeiTest/MeiChecks.inc tools/MeiTest/MeiQueueChecks.inc tools/MeiTest/MeiFileChecks.inc \
		$(wildcard kernel/drivers/mei/Drivers.Mei*.pas) shared/Runtime.Memory.pas
	@mkdir -p build/tools/mei-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fushared -Fukernel/drivers/mei -Fitools/MeiTest -FEbuild/tools \
		-FUbuild/tools/mei-units tools/MeiTest/MeiTest.pas

mei-test: $(MEI_TEST)
	$(MEI_TEST)

HPET_TEST := build/tools/HpetTest

$(HPET_TEST): tools/HpetTest/HpetTest.pas hal/amd64/Hal.HpetTable.pas hal/amd64/Hal.HpetMath.pas \
		hal/amd64/Hal.TimerFrequencies.pas hal/amd64/Hal.CalibrationSamples.pas
	@mkdir -p build/tools/hpet-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fuhal/amd64 -FEbuild/tools -FUbuild/tools/hpet-test-units $<

hpet-test: $(HPET_TEST)
	$(HPET_TEST)

# Intel's per-model idle states on the host (Linux intel_idle's tables):
# the model list, the states chosen for known models, CPUID 5's sub-state
# filter, the check against _CST, the start-up updates and the IRTL
# conversion (Kernel.Arch.IntelIdle*, tools/IntelIdleTest).
INTEL_IDLE_TEST := build/tools/IntelIdleTest

$(INTEL_IDLE_TEST): tools/IntelIdleTest/IntelIdleTest.pas $(wildcard kernel/core/amd64/Kernel.Arch.IntelIdle*.pas) \
		kernel/core/Kernel.IdleStateDefinitions.pas shared/Runtime.Memory.pas
	@mkdir -p build/tools/intel-idle-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/core -Fukernel/core/amd64 -Fushared -FEbuild/tools \
		-FUbuild/tools/intel-idle-units $<

intel-idle-test: $(INTEL_IDLE_TEST)
	$(INTEL_IDLE_TEST)

# AMD's Zen fixes on the host (Linux's init_amd_zen1 to init_amd_zen5):
# family, model and stepping from CPUID, the Zen generations, the
# Zenbleed and Zen 5 RDSEED microcode tables, the fixes planned for each
# processor and the RDRAND sanity check on canned values
# (Kernel.Arch.AmdZenModels, Kernel.Arch.HardwareRandomSamples,
# tools/AmdZenFixesTest).
AMD_ZEN_FIXES_TEST := build/tools/AmdZenFixesTest

$(AMD_ZEN_FIXES_TEST): tools/AmdZenFixesTest/AmdZenFixesTest.pas kernel/core/amd64/Kernel.Arch.AmdZenModels.pas \
		kernel/core/amd64/Kernel.Arch.HardwareRandomSamples.pas shared/Runtime.Memory.pas
	@mkdir -p build/tools/amd-zen-fixes-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/core/amd64 -Fushared -FEbuild/tools \
		-FUbuild/tools/amd-zen-fixes-units $<

amd-zen-fixes-test: $(AMD_ZEN_FIXES_TEST)
	$(AMD_ZEN_FIXES_TEST)

# The kernel's cryptography (kernel/cryptography: AES, XTS, CTS-CBC,
# SHA-512, HMAC, HKDF) on the host against known answers.
KERNEL_CRYPTO_TEST := build/tools/KernelCryptoTest

$(KERNEL_CRYPTO_TEST): tools/KernelCryptoTest/KernelCryptoTest.pas $(wildcard kernel/cryptography/*.pas) \
		shared/Runtime.Memory.pas
	@mkdir -p build/tools/kernel-crypto-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/cryptography -Fushared -FEbuild/tools -FUbuild/tools/kernel-crypto-units $<

kernel-crypto-test: $(KERNEL_CRYPTO_TEST)
	$(KERNEL_CRYPTO_TEST)

# The kernel's UTF-8 / UTF-16 conversions for file names (Runtime.Unicode)
# on the host: malformed UTF-8 (overlongs, surrogates, past U+10FFFF).
UNICODE_TEST := build/tools/UnicodeTest

$(UNICODE_TEST): tools/UnicodeTest/UnicodeTest.pas kernel/runtime/Runtime.Unicode.pas shared/Runtime.Text.pas
	@mkdir -p build/tools/unicode-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/runtime -Fushared -FEbuild/tools -FUbuild/tools/unicode-test-units $<

unicode-test: $(UNICODE_TEST)
	$(UNICODE_TEST)

# Two units of the user runtime library on the host, over the host's
# runtime with fpwidestring: the exact string comparisons
# (ExactStringCompare) and Masks. They are copied out of rtl/fpc first,
# since compiling them there would find the FreePascalOS System and
# SysUtils beside them.
RUNTIME_TEXT_TEST := build/tools/RuntimeTextTest
RUNTIME_TEXT_TEST_UNITS := build/tools/runtime-text-test-units

$(RUNTIME_TEXT_TEST): tools/RuntimeTextTest/RuntimeTextTest.pas rtl/fpc/unicodecasemapping.pp rtl/fpc/exactstringcompare.pp rtl/fpc/masks.pp
	@rm -rf $(RUNTIME_TEXT_TEST_UNITS)
	@mkdir -p $(RUNTIME_TEXT_TEST_UNITS)
	cp rtl/fpc/unicodecasemapping.pp rtl/fpc/exactstringcompare.pp rtl/fpc/masks.pp $(RUNTIME_TEXT_TEST_UNITS)/
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fu$(RUNTIME_TEXT_TEST_UNITS) -FEbuild/tools -FU$(RUNTIME_TEXT_TEST_UNITS) $<

runtime-text-test: $(RUNTIME_TEXT_TEST)
	$(RUNTIME_TEXT_TEST)

# The unwinder of the kernel's user back traces (Processes.CallFrame-
# Entries, .CallFrameRules) on the host, over .eh_frame, .eh_frame_hdr
# and .debug_frame fixtures tools/CallFrameInfoTest/make-cfi-fixtures.py
# writes (x86-64 and AArch64, Free Pascal's and the standard layout).
CALL_FRAME_INFO_TEST := build/tools/CallFrameInfoTest
CALL_FRAME_INFO_FIXTURES := build/tools/cfi-fixtures/memory.bin

$(CALL_FRAME_INFO_TEST): tools/CallFrameInfoTest/CallFrameInfoTest.pas \
		kernel/processes/Processes.CallFrameEntries.pas kernel/processes/Processes.CallFrameRules.pas \
		kernel/processes/Processes.SymbolNames.pas
	@mkdir -p build/tools/call-frame-info-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/processes -Fushared -FEbuild/tools -FUbuild/tools/call-frame-info-units $<

$(CALL_FRAME_INFO_FIXTURES): tools/CallFrameInfoTest/make-cfi-fixtures.py
	python3 -I $< $(dir $@)

call-frame-info-test: $(CALL_FRAME_INFO_TEST) $(CALL_FRAME_INFO_FIXTURES)
	$(CALL_FRAME_INFO_TEST) $(dir $(CALL_FRAME_INFO_FIXTURES))

# Mount options, owners of FAT and exFAT, the mount table and /etc/fstab
# (FileSystem.MountOptions, .OwnerMapping, .MountTable, Sys.MountTable)
# on the host.
MOUNT_TEST := build/tools/MountTest

$(MOUNT_TEST): tools/MountTest/MountTest.pas kernel/filesystems/FileSystem.MountOptions.pas \
		kernel/filesystems/FileSystem.OwnerMapping.pas kernel/filesystems/FileSystem.MountTable.pas \
		userland/lib/system/Sys.MountTable.pas
	@mkdir -p build/tools/mount-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/filesystems -Fuuserland/lib/system -FEbuild/tools \
		-FUbuild/tools/mount-test-units $<

mount-test: $(MOUNT_TEST)
	$(MOUNT_TEST)

# The kernel's ext2/3/4, FAT, exFAT, NTFS, HFS+ and APFS drivers on the host,
# against disk images damaged on purpose (made by make-images.py with mke2fs,
# mkfs.fat, mtools, mkfs.exfat, ntfs-3g, scripts/hfsplus-tool.py and
# scripts/apfs-tool.py) and copies damaged at random: they may refuse, mount
# read-only or report corruption, never crash, hang, leak or write outside
# their buffers. The kernel's block cache, heap,
# clock and mutexes are stood in for (tools/FileSystemImageTest/stubs).
FILE_SYSTEM_IMAGE_TEST := build/tools/FileSystemImageTest
FILE_SYSTEM_IMAGES := build/tools/fs-images
FILE_SYSTEM_FUZZ_ITERATIONS ?= 400

$(FILE_SYSTEM_IMAGE_TEST): tools/FileSystemImageTest/FileSystemImageTest.pas $(wildcard tools/FileSystemImageTest/*.pas) $(wildcard tools/FileSystemImageTest/stubs/*.pas) \
		$(wildcard kernel/filesystems/FileSystem.Ext*.pas) $(wildcard kernel/filesystems/FileSystem.Fat*.pas) \
		$(wildcard kernel/filesystems/FileSystem.Encryption*.pas) $(wildcard kernel/cryptography/*.pas) \
		$(wildcard kernel/filesystems/FileSystem.ExFat*.pas) $(wildcard kernel/filesystems/FileSystem.Ntfs*.pas) \
		$(wildcard kernel/filesystems/FileSystem.HfsPlus*.pas) kernel/filesystems/FileSystem.Decmpfs.pas \
		$(wildcard kernel/filesystems/FileSystem.Apfs*.pas) \
		$(wildcard kernel/runtime/Runtime.Apple*.pas) kernel/runtime/Runtime.Inflate.pas \
		kernel/runtime/Runtime.Lzvn.pas kernel/runtime/Runtime.Lzfse.pas \
		kernel/filesystems/FileSystem.Types.pas
	@mkdir -p build/tools/fs-image-units
	$(HOST_FPC) -O1 $(HOST_TEST_FLAGS) -Futools/FileSystemImageTest/stubs -Futools/FileSystemImageTest -Fukernel/filesystems \
		-Fukernel/runtime -Fukernel/cryptography -Fushared -FEbuild/tools -FUbuild/tools/fs-image-units $<

# The FUSE client and the virtiofs file system against a scripted FUSE
# server (docs/architecture/file-systems.md, "Shared folders (virtio-fs)").
FUSE_CLIENT_TEST := build/tools/FuseClientTest

$(FUSE_CLIENT_TEST): tools/FuseClientTest/FuseClientTest.pas $(wildcard tools/FuseClientTest/stubs/*.pas) \
		$(wildcard tools/FileSystemImageTest/stubs/*.pas) kernel/filesystems/FileSystem.Fuse.pas \
		kernel/filesystems/FileSystem.FuseClient.pas kernel/filesystems/FileSystem.FuseProtocol.pas \
		kernel/filesystems/FileSystem.TransportChannels.pas kernel/filesystems/FileSystem.Types.pas
	@mkdir -p build/tools/fuse-client-units
	$(HOST_FPC) -O1 $(HOST_TEST_FLAGS) -Futools/FuseClientTest/stubs -Futools/FileSystemImageTest/stubs \
		-Fukernel/filesystems -Fukernel/runtime -Fushared -FEbuild/tools -FUbuild/tools/fuse-client-units $<

.PHONY: fuse-client-test
fuse-client-test: $(FUSE_CLIENT_TEST)
	$(FUSE_CLIENT_TEST)

$(FILE_SYSTEM_IMAGES)/MANIFEST: tools/FileSystemImageTest/make-images.py tools/FileSystemImageTest/fscrypt_reference.py \
		scripts/ntfs-tool.py scripts/hfsplus-tool.py scripts/apple_compression.py scripts/apfs-tool.py
	python3 -I $< $(FILE_SYSTEM_IMAGES)

.PHONY: file-system-image-test
file-system-image-test: $(FILE_SYSTEM_IMAGE_TEST) $(FILE_SYSTEM_IMAGES)/MANIFEST
	$(FILE_SYSTEM_IMAGE_TEST) --hashes $(FILE_SYSTEM_IMAGES)/HASHES
	$(FILE_SYSTEM_IMAGE_TEST) $(FILE_SYSTEM_IMAGES)/MANIFEST
	@for image in ext2 ext4 ext4-plain ext4-htree-plain ext4-sparse-plain ext4-inline-plain ext4-fast-commits ext4-casefold ext4-bigalloc ext4-quota ext4-encrypted ext4-encrypted-foreign fat12 fat16 fat32 exfat ntfs ntfs-features hfsplus hfsx-journaled apfs apfs-unhashed; do \
		$(FILE_SYSTEM_IMAGE_TEST) --fuzz $(FILE_SYSTEM_IMAGES)/$$image.img $(FILE_SYSTEM_FUZZ_ITERATIONS) 1 || exit 1; \
	done

# The search for runs of free page frames (Memory.FrameRuns, behind
# contiguous physical allocations for DMA) on the host.
FRAME_RUN_TEST := build/tools/FrameRunTest

$(FRAME_RUN_TEST): tools/FrameRunTest/FrameRunTest.pas kernel/memory/Memory.FrameRuns.pas
	@mkdir -p build/tools/frame-run-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/memory -FEbuild/tools -FUbuild/tools/frame-run-units $<

frame-run-test: $(FRAME_RUN_TEST)
	$(FRAME_RUN_TEST)

# The kernel's random number core (ChaCha20, against RFC 8439) and the
# randomized address space layouts (Processes.AddressLayout) on the host.
ASLR_TEST := build/tools/AslrTest

$(ASLR_TEST): tools/AslrTest/AslrTest.pas kernel/core/Kernel.ChaCha20.pas kernel/processes/Processes.AddressLayout.pas
	@mkdir -p build/tools/aslr-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/core -Fukernel/processes -FEbuild/tools -FUbuild/tools/aslr-units $<

aslr-test: $(ASLR_TEST)
	$(ASLR_TEST)

# The platform device walk (kernel/firmware) on the host, over a table
# tools/AcpiDeviceTest/make-table.py assembles.
ACPI_DEVICE_TEST := build/tools/AcpiDeviceTest
ACPI_DEVICE_TABLE := build/tools/acpi-device-test.aml

$(ACPI_DEVICE_TEST): tools/AcpiDeviceTest/AcpiDeviceTest.pas $(AML_TEST_SOURCES)
	@mkdir -p build/tools/acpi-device-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/firmware -Fushared -FEbuild/tools -FUbuild/tools/acpi-device-units $<

$(ACPI_DEVICE_TABLE): tools/AcpiDeviceTest/make-table.py
	@mkdir -p build/tools
	python3 -I $< $@

acpi-device-test: $(ACPI_DEVICE_TEST) $(ACPI_DEVICE_TABLE)
	$(ACPI_DEVICE_TEST) $(ACPI_DEVICE_TABLE)

# Thermal zones, batteries and _CST (kernel/firmware) on the host, over a
# table tools/AcpiPowerTest/make-table.py assembles (with --ssdt, the
# same zones and batteries as an SSDT for QEMU's -acpitable).
ACPI_POWER_TEST := build/tools/AcpiPowerTest
ACPI_POWER_TABLE := build/tools/acpi-power-test.aml

$(ACPI_POWER_TEST): tools/AcpiPowerTest/AcpiPowerTest.pas tools/AcpiPowerTest/AcpiPowerDeviceTests.pas \
		tools/AcpiPowerTest/AcpiLaptopDeviceTests.pas tools/AcpiPowerTest/AcpiPlatformDriverTests.pas \
		kernel/firmware/Firmware.AcpiLpat.pas kernel/io/Io.SparseKeymaps.pas \
		kernel/drivers/platform/Drivers.AsusWmiKeys.pas kernel/drivers/platform/Drivers.AcerWmiKeys.pas \
		kernel/drivers/platform/Drivers.MsiWmiKeys.pas shared/BacklightLevels.pas $(AML_TEST_SOURCES)
	@mkdir -p build/tools/acpi-power-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/firmware -Fushared -Futools/AcpiPowerTest -FEbuild/tools -FUbuild/tools/acpi-power-units \
		-Fukernel/io -Fukernel/drivers/platform $<

$(ACPI_POWER_TABLE): tools/AcpiPowerTest/make-table.py
	@mkdir -p build/tools
	python3 -I $< $@

acpi-power-test: $(ACPI_POWER_TEST) $(ACPI_POWER_TABLE)
	$(ACPI_POWER_TEST) $(ACPI_POWER_TABLE)

# The timesync service's SNTP code (userland/system/timesync) on the host:
# packets, corrections, and requests over UDP to tools/SntpTest's small
# server on 127.0.0.1 (its clock 1234.5 s ahead, and a kiss of death).
SNTP_TEST := build/tools/SntpTest
SNTP_PORT_FILE := build/tools/sntp-test-ports

$(SNTP_TEST): tools/SntpTest/SntpTest.pas userland/system/timesync/TimeSync.Packets.pas userland/system/timesync/TimeSync.Corrections.pas
	@mkdir -p build/tools/sntp-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fuuserland/system/timesync -FEbuild/tools -FUbuild/tools/sntp-units $<

sntp-test: $(SNTP_TEST)
	@: > $(SNTP_PORT_FILE); \
	python3 -I tools/SntpTest/sntp-server.py $(SNTP_PORT_FILE) & server=$$!; \
	for attempt in $$(seq 50); do [ -s $(SNTP_PORT_FILE) ] && break; sleep 0.1; done; \
	$(SNTP_TEST) $(SNTP_PORT_FILE); status=$$?; kill $$server 2> /dev/null; exit $$status

# Descriptions from firmware on the host: ACPI's _DSD data nodes and
# graph (Firmware.AcpiDataNodes) over a namespace of the test's own, and
# the sound machine tables (Drivers.SoundMachines).
FIRMWARE_DESCRIPTION_TEST := build/tools/FirmwareDescriptionTest

$(FIRMWARE_DESCRIPTION_TEST): tools/FirmwareDescriptionTest/FirmwareDescriptionTest.pas \
		kernel/firmware/Firmware.AcpiDataNodes.pas kernel/drivers/sound/Drivers.SoundMachines.pas $(AML_TEST_SOURCES)
	@mkdir -p build/tools/firmware-description-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/firmware -Fushared -Fukernel/drivers/sound -FEbuild/tools \
		-FUbuild/tools/firmware-description-units $<

firmware-description-test: $(FIRMWARE_DESCRIPTION_TEST)
	$(FIRMWARE_DESCRIPTION_TEST)

# The device tree reading (shared/DeviceTree.*, kernel/firmware) on the
# host, over a tree in the Raspberry Pi 5's layout that
# tools/DeviceTreeTest/make-tree.py encodes.
DEVICE_TREE_TEST := build/tools/DeviceTreeTest
DEVICE_TREE_BLOB := build/tools/device-tree-test.dtb
DEVICE_TREE_TEST_SOURCES := tools/DeviceTreeTest/DeviceTreeTest.pas $(wildcard shared/DeviceTree.*.pas) \
	$(wildcard kernel/firmware/Firmware.DeviceTree*.pas)

$(DEVICE_TREE_TEST): $(DEVICE_TREE_TEST_SOURCES)
	@mkdir -p build/tools/device-tree-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/firmware -Fushared -FEbuild/tools -FUbuild/tools/device-tree-units $<

$(DEVICE_TREE_BLOB): tools/DeviceTreeTest/make-tree.py
	@mkdir -p build/tools
	python3 -I $< $@

device-tree-test: $(DEVICE_TREE_TEST) $(DEVICE_TREE_BLOB)
	$(DEVICE_TREE_TEST) $(DEVICE_TREE_BLOB)

# The Raspberry Pi 5 Ethernet's descriptors (Drivers.CadenceGem.Descriptors).
GEM_DESCRIPTOR_TEST := build/tools/GemDescriptorTest

$(GEM_DESCRIPTOR_TEST): tools/GemDescriptorTest/GemDescriptorTest.pas kernel/drivers/network/Drivers.CadenceGem.Descriptors.pas
	@mkdir -p build/tools/gem-descriptor-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/network -FEbuild/tools -FUbuild/tools/gem-descriptor-units $<

gem-descriptor-test: $(GEM_DESCRIPTOR_TEST)
	$(GEM_DESCRIPTOR_TEST)

# The serial ports' plain logic: the byte rings (Drivers.SerialRing), the
# settings' QWord (SerialLineSettings), the 16550's and PL011's divisors
# and line control (Drivers.UartFormats) and the settings as text
# (Sys.SerialSettingsText).
SERIAL_PORT_TEST := build/tools/SerialPortTest

$(SERIAL_PORT_TEST): tools/SerialPortTest/SerialPortTest.pas kernel/devices/Drivers.SerialRing.pas \
		kernel/drivers/serial/Drivers.UartFormats.pas shared/SerialLineSettings.pas shared/Abi.SystemCalls.pas \
		shared/Abi.SerialPorts.inc userland/lib/system/Sys.SerialSettingsText.pas
	@mkdir -p build/tools/serial-port-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/serial -Fukernel/devices -Fushared -Fishared -Fuuserland/lib/system -FEbuild/tools \
		-FUbuild/tools/serial-port-units $<

serial-port-test: $(SERIAL_PORT_TEST)
	$(SERIAL_PORT_TEST)

# The partitioning library (userland/lib/partitions, docs/Architecture.md,
# "Partition tables") on the host: GPT and MBR tables written, read back,
# damaged and repaired, edited; compared with sfdisk --dump and sgdisk -v
# when they are installed (skipped, and said so, when not).
PARTITION_TEST := build/tools/PartitionTest
PARTITION_TEST_SOURCES := tools/PartitionTest/PartitionTest.pas \
	$(filter-out %/Partitions.DiskSectors.pas %/Partitions.Contents.pas,$(wildcard userland/lib/partitions/*.pas)) \
	userland/lib/compression/Compression.CyclicRedundancy.pas

$(PARTITION_TEST): $(PARTITION_TEST_SOURCES)
	@mkdir -p build/tools/partition-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/PartitionTest -Fuuserland/lib/partitions -Fuuserland/lib/compression \
		-FUbuild/tools/partition-test-units -o$@ tools/PartitionTest/PartitionTest.pas

partition-test: $(PARTITION_TEST)
	PARTITION_TEST_DIRECTORY=build/tools/partition-test $(PARTITION_TEST)

# The graphics framework's pure logic (docs/Graphics.md): range allocator,
# memory manager, fences and timelines, scheduler, handle tables, KMS checks.
GRAPHICS_LOGIC_TEST := build/tools/GraphicsLogicTest
GRAPHICS_LOGIC_SOURCES := $(wildcard tools/GraphicsLogicTest/*.pas) kernel/graphics/Graphics.RangeAllocator.pas \
	kernel/graphics/Graphics.MemoryManager.pas kernel/graphics/Graphics.TimelinePoints.pas \
	kernel/graphics/Graphics.SchedulerQueues.pas kernel/graphics/Graphics.HandleTables.pas \
	kernel/graphics/Graphics.KmsState.pas kernel/graphics/Graphics.KmsChecks.pas \
	shared/Abi.Graphics.pas $(GRAPHICS_ABI_SOURCES)

$(GRAPHICS_LOGIC_TEST): $(GRAPHICS_LOGIC_SOURCES)
	@mkdir -p build/tools/graphics-logic-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Futools/GraphicsLogicTest -Fukernel/graphics -Fushared -FEbuild/tools \
		-FUbuild/tools/graphics-logic-units tools/GraphicsLogicTest/GraphicsLogicTest.pas

graphics-logic-test: $(GRAPHICS_LOGIC_TEST)
	$(GRAPHICS_LOGIC_TEST)

# The Intel GPU driver's pure logic (docs/architecture/intel-graphics.md):
# platforms, stolen memory, GTT entries, mode timings, the VBT parser, the
# engines' context layout and commands, the DMC firmware parser.
INTEL_GPU_TEST := build/tools/IntelGpuTest
INTEL_GPU_SOURCES := $(wildcard tools/IntelGpuTest/*.pas) $(wildcard kernel/drivers/graphics/intel/*.pas) \
	kernel/graphics/Drivers.Edid.pas kernel/graphics/Drivers.DisplayModes.pas \
	kernel/graphics/Drivers.EdidCta.pas kernel/graphics/Drivers.CeaModes.pas \
	kernel/graphics/Drivers.CeaModeTable.inc kernel/graphics/Drivers.HdmiInfoframes.pas \
	kernel/graphics/Graphics.DpMstMessages.pas kernel/graphics/Graphics.DpMstTopology.pas \
	kernel/graphics/Graphics.DpMstAtomic.pas kernel/graphics/Graphics.DpMstConnectors.pas \
	shared/Abi.Graphics.pas $(GRAPHICS_ABI_SOURCES)

$(INTEL_GPU_TEST): $(INTEL_GPU_SOURCES)
	@mkdir -p build/tools/intel-gpu-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Futools/IntelGpuTest -Fukernel/drivers/graphics/intel -Fukernel/graphics -Fushared \
		-FEbuild/tools -FUbuild/tools/intel-gpu-units tools/IntelGpuTest/IntelGpuTest.pas

# The DMC files of linux-firmware's download are parsed too when it is
# there, and a Gemini Lake laptop's VBT saved by a hardware report (an
# Asus E210MA's; firmware is never kept in the tree) when INTEL_ASUS_VBT
# names one that is there.
INTEL_ASUS_VBT ?= /tmp/claude-1000/s/374292512022/scratchpad/stick3/reports/report-20261224-081803-ASUSTeK-VivoBook-ASUSLaptop-E210MAB-E210MA/vbt-00-02.0.bin
intel-gpu-test: $(INTEL_GPU_TEST)
	$(INTEL_GPU_TEST) "$(LINUX_FIRMWARE)" "$(INTEL_ASUS_VBT)"
# The AMD driver's pure logic (docs/architecture/amd-graphics.md): IP
# discovery and the chip families (Navi 2x, 3x, 4x), ATOM tables and the
# VFCT, firmware names and headers (linux-firmware's own files when they
# are in ~/Downloads/sources/linux-firmware, or the folder given as the
# argument), VRAM's place, the display registers, page tables, the
# interrupt and command rings, register fields.
AMDGPU_LOGIC_TEST := build/tools/AmdGpuLogicTest
AMDGPU_LOGIC_SOURCES := $(wildcard tools/AmdGpuLogicTest/*.pas tools/AmdGpuLogicTest/*.inc) $(wildcard kernel/drivers/graphics/amd/AmdGpu.Discovery.pas \
	kernel/drivers/graphics/amd/AmdGpu.AtomTables.pas kernel/drivers/graphics/amd/AmdGpu.FirmwareFiles.pas \
	kernel/drivers/graphics/amd/AmdGpu.PageTables.pas kernel/drivers/graphics/amd/AmdGpu.InterruptRing.pas \
	kernel/drivers/graphics/amd/AmdGpu.RingBuffer.pas kernel/drivers/graphics/amd/AmdGpu.RegisterTypes.pas \
	kernel/drivers/graphics/amd/AmdGpu.ChipFamilies.pas kernel/drivers/graphics/amd/AmdGpu.FirmwareNames.pas \
	kernel/drivers/graphics/amd/AmdGpu.VramLocation.pas kernel/drivers/graphics/amd/AmdGpu.DisplayRegisters.pas \
	kernel/drivers/graphics/amd/AmdGpu.BusPath.pas kernel/drivers/graphics/amd/AmdGpu.DpMessages.pas \
	kernel/drivers/graphics/amd/AmdGpu.DmcubCommands.pas kernel/drivers/graphics/amd/AmdGpu.DisplayIoRegisters.pas \
	kernel/drivers/graphics/amd/AmdGpu.DdcEngine.pas kernel/drivers/graphics/amd/AmdGpu.DisplayObjects.pas \
	kernel/drivers/graphics/amd/AmdGpu.AtomInterpreter.pas kernel/drivers/graphics/amd/AmdGpu.UsbcDpAlt.pas \
	kernel/drivers/graphics/amd/AmdGpu.Reg.*.pas) shared/Runtime.Memory.pas

$(AMDGPU_LOGIC_TEST): $(AMDGPU_LOGIC_SOURCES)
	@mkdir -p build/tools/amdgpu-logic-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Futools/AmdGpuLogicTest -Fukernel/drivers/graphics/amd -Fushared -FEbuild/tools \
		-FUbuild/tools/amdgpu-logic-units tools/AmdGpuLogicTest/AmdGpuLogicTest.pas

amdgpu-logic-test: $(AMDGPU_LOGIC_TEST)
	$(AMDGPU_LOGIC_TEST)

# What a virtio device writes into a used ring, checked (Drivers.VirtioUsedRing).
VIRTIO_USED_RING_TEST := build/tools/VirtioUsedRingTest

$(VIRTIO_USED_RING_TEST): tools/VirtioUsedRingTest/VirtioUsedRingTest.pas kernel/drivers/virtio/Drivers.VirtioUsedRing.pas
	@mkdir -p build/tools/virtio-used-ring-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/virtio -FEbuild/tools -FUbuild/tools/virtio-used-ring-units $<

virtio-used-ring-test: $(VIRTIO_USED_RING_TEST)
	$(VIRTIO_USED_RING_TEST)

# The virtio devices' plain parts on the host: virtio-mmio's command line
# form (docs/architecture/driver-framework-status.md, "virtio devices").
VIRTIO_DEVICES_TEST := build/tools/VirtioDevicesTest

$(VIRTIO_DEVICES_TEST): tools/VirtioDevicesTest/VirtioDevicesTest.pas kernel/drivers/virtio/Drivers.VirtioMmioCommandLine.pas
	@mkdir -p build/tools/virtio-devices-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/virtio -FEbuild/tools -FUbuild/tools/virtio-devices-units $<

.PHONY: virtio-devices-test
virtio-devices-test: $(VIRTIO_DEVICES_TEST)
	$(VIRTIO_DEVICES_TEST)

# The Raspberry Pi 5's HDMI audio without the hardware: N/CTS against the
# HDMI table, the MAI's sample clock, IEC 60958 subframes, the audio
# InfoFrame (Drivers.HdmiAudio.Format) and the BCM2712 DMA's control
# blocks (Drivers.Bcm2712Dma.Blocks).
HDMI_AUDIO_TEST := build/tools/HdmiAudioTest

$(HDMI_AUDIO_TEST): tools/HdmiAudioTest/HdmiAudioTest.pas kernel/drivers/sound/Drivers.HdmiAudio.Format.pas \
		kernel/drivers/bus/Drivers.Bcm2712Dma.Blocks.pas
	@mkdir -p build/tools/hdmi-audio-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/sound -Fukernel/drivers/bus -FEbuild/tools -FUbuild/tools/hdmi-audio-units $<

hdmi-audio-test: $(HDMI_AUDIO_TEST)
	$(HDMI_AUDIO_TEST)

# The HD Audio codec drivers' logic on modelled codecs (the Framework
# 16's ALC295, an MSI ALC1220): identity, Linux's fix-ups, the path
# search, jacks and presence, the HDMI codecs' pin to port maps, ELD
# from EDID, the hardware report's codec dump and its text
# (tools/HdAudioTest).
HDA_CODEC_TEST := build/tools/HdAudioTest

$(HDA_CODEC_TEST): $(wildcard tools/HdAudioTest/*.pas) $(wildcard kernel/drivers/sound/Drivers.HdAudio.*.pas) \
		kernel/graphics/Graphics.Eld.pas kernel/io/Io.SubFunctionMatching.pas kernel/io/Io.DeviceMatching.pas \
		shared/Abi.Devices.inc shared/Abi.HardwareData.inc userland/lib/devices/HardwareReport.CodecText.pas
	@mkdir -p build/tools/hda-codec-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/sound -Fukernel/graphics -Fukernel/io -Fushared -Fishared \
		-Fukernel/runtime/$(HOST_RUNTIME_ARCH) -Futools/HdAudioTest -Fuuserland/lib/devices -FEbuild/tools \
		-FUbuild/tools/hda-codec-units tools/HdAudioTest/HdAudioTest.pas

hda-codec-test: $(HDA_CODEC_TEST)
	$(HDA_CODEC_TEST)

# The display's side of HDMI/DP audio (Drivers.IntelAudio, AmdGpu.Audio)
# on modelled registers: the writes compared with Linux's i915 and DC
# sequences.
DISPLAY_AUDIO_TEST := build/tools/DisplayAudioTest

$(DISPLAY_AUDIO_TEST): tools/DisplayAudioTest/DisplayAudioTest.pas kernel/drivers/graphics/intel/Drivers.IntelAudio.pas \
		kernel/drivers/graphics/amd/AmdGpu.Audio.pas kernel/graphics/Graphics.Eld.pas
	@mkdir -p build/tools/display-audio-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/graphics -Fukernel/drivers/graphics/intel \
		-Fukernel/drivers/graphics/amd -Fushared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) -FEbuild/tools \
		-FUbuild/tools/display-audio-units $<

display-audio-test: $(DISPLAY_AUDIO_TEST)
	$(DISPLAY_AUDIO_TEST)

# The Raspberry Pi 5's display (Drivers.Vc4Registers, Drivers.Vc4Program)
# against Linux's vc4 driver compiled on the host: every register value,
# and the writes of the PHY, HDMI timings, pixel valve, HVS start,
# channels, filter kernel, plane lists, allocators and commits next to
# Linux's own functions' in the same scenarios (tools/Vc4Test/make-vc4-values.py writes the expected side).
VC4_TEST := build/tools/Vc4Test
$(VC4_TEST): tools/Vc4Test/Vc4Test.pas tools/Vc4Test/Vc4Test.Linux.inc kernel/drivers/graphics/vc4/Drivers.Vc4Registers.pas \
		kernel/drivers/graphics/vc4/Drivers.Vc4Program.pas kernel/drivers/graphics/vc4/Drivers.Vc4Tables.inc \
		kernel/drivers/graphics/vc4/Drivers.Vc4Planes.pas
	@mkdir -p build/tools/vc4-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/graphics/vc4 -Fikernel/drivers/graphics/vc4 -Fushared -Fishared \
		-Futools/Vc4Test -Fitools/Vc4Test -FEbuild/tools -FUbuild/tools/vc4-test-units $<

.PHONY: vc4-test
vc4-test: $(VC4_TEST)
	$(VC4_TEST)

# The Pi 5's HDMI DDC buses (Drivers.BrcmstbI2c) against Linux's
# i2c-brcmstb.c in polling mode, drm_do_probe_ddc_edid and the SCDC
# helpers compiled on the host with a model of the controller, an E-DDC
# EEPROM and an SCDC sink: every register access and every result
# (tools/BrcmstbI2cTest/make-brcmstb-i2c-values.py writes the expected side).
BRCMSTB_I2C_TEST := build/tools/BrcmstbI2cTest
$(BRCMSTB_I2C_TEST): tools/BrcmstbI2cTest/BrcmstbI2cTest.pas tools/BrcmstbI2cTest/BrcmstbI2cTest.Linux.inc \
		kernel/drivers/i2c/Drivers.BrcmstbI2c.pas
	@mkdir -p build/tools/brcmstb-i2c-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/i2c -Fushared -Futools/BrcmstbI2cTest -Fitools/BrcmstbI2cTest \
		-FEbuild/tools -FUbuild/tools/brcmstb-i2c-test-units $<

.PHONY: brcmstb-i2c-test
brcmstb-i2c-test: $(BRCMSTB_I2C_TEST)
	$(BRCMSTB_I2C_TEST)

# The mixer's sample rate converter (band-limited interpolation) and the
# output volume curve (Io.AudioResampler, Io.AudioVolume): bit-exact at
# equal rates, the level of tones from 8 to 192 kHz into 48 kHz, images
# and aliases rejected, the filter's tail, the curve and amplifier steps.
AUDIO_RESAMPLER_TEST := build/tools/AudioResamplerTest

$(AUDIO_RESAMPLER_TEST): tools/AudioResamplerTest/AudioResamplerTest.pas kernel/io/Io.AudioResampler.pas \
		kernel/io/Io.AudioResamplerTable.inc kernel/io/Io.AudioVolume.pas kernel/io/Io.AudioVolumeCurve.inc
	@mkdir -p build/tools/audio-resampler-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/io -Fikernel/io -FEbuild/tools -FUbuild/tools/audio-resampler-units $<

audio-resampler-test: $(AUDIO_RESAMPLER_TEST)
	$(AUDIO_RESAMPLER_TEST)

# The output equalizer's fixed-point biquads (Io.AudioEqualizer) against
# their floating point design (libaudio's Audio.EqualizerDesign): every
# preset's response within 0.1 dB, Flat bit for bit, no overflow at full
# scale, the limiter's ceiling held.
AUDIO_EQUALIZER_TEST := build/tools/AudioEqualizerTest

$(AUDIO_EQUALIZER_TEST): tools/AudioEqualizerTest/AudioEqualizerTest.pas kernel/io/Io.AudioEqualizer.pas \
		userland/lib/audio/Audio.EqualizerDesign.pas userland/lib/audio/Audio.EqualizerPresets.pas \
		shared/Abi.SystemCalls.inc
	@mkdir -p build/tools/audio-equalizer-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/io -Fushared -Fuuserland/lib/audio -FEbuild/tools \
		-FUbuild/tools/audio-equalizer-units $<

audio-equalizer-test: $(AUDIO_EQUALIZER_TEST)
	$(AUDIO_EQUALIZER_TEST)

# USB configuration descriptors walked into interfaces, and HID report
# descriptors and reports routed by id (Drivers.UsbDescriptors,
# Drivers.HidReports), over a keyboard and mouse receiver's descriptors;
# hostile and fuzzed descriptors read from guarded buffers; the xHCI
# ring and transfer bookkeeping (Drivers.XhciTrbs, Drivers.XhciTransfers);
# hubs: route strings, translators, hub descriptors and port status
# (Drivers.UsbTopology, Drivers.UsbHubDescriptors), the controller's
# supported protocols (Drivers.XhciProtocols), USB mass storage's status
# checks and recovery ladder (Drivers.UsbStorageStatus), xHCI bulk
# streams' arithmetic (Drivers.XhciStreams) and USB Attached SCSI's
# setting, quirks and information units (Drivers.UasProtocol).
USB_DESCRIPTOR_TEST := build/tools/UsbDescriptorTest
# The host's runtime units (Runtime.Atomic: barriers) for host tests of
# kernel code that uses them.
HOST_RUNTIME_ARCH := $(if $(filter aarch64 arm64,$(shell uname -m)),arm64,amd64)

$(USB_DESCRIPTOR_TEST): tools/UsbDescriptorTest/UsbDescriptorTest.pas kernel/drivers/usb/Drivers.UsbDescriptors.pas \
		kernel/drivers/hid/Drivers.HidReports.pas kernel/drivers/usb/Drivers.XhciTrbs.pas \
		kernel/drivers/usb/Drivers.XhciTransfers.pas kernel/drivers/usb/Drivers.UsbTopology.pas \
		kernel/drivers/usb/Drivers.UsbHubDescriptors.pas kernel/drivers/usb/Drivers.XhciProtocols.pas \
		kernel/drivers/usb/Drivers.XhciContexts.pas kernel/drivers/usb/Drivers.XhciPortStatus.pas \
		kernel/drivers/hid/Drivers.HidControlReports.pas kernel/drivers/usb/Drivers.UsbStorageStatus.pas \
		kernel/drivers/usb/Drivers.XhciStreams.pas kernel/drivers/usb/Drivers.UasProtocol.pas \
		kernel/drivers/usb/Drivers.EhciRules.pas kernel/drivers/usb/Drivers.EhciIsochronous.pas kernel/drivers/hid/Drivers.SteelSeriesReports.pas \
		$(wildcard kernel/drivers/usb/Drivers.Dwc2*.pas) \
		kernel/drivers/gamepads/Drivers.SteelSeriesWheel.pas kernel/drivers/network/Drivers.UsbNetFraming.pas kernel/drivers/network/Drivers.Ax88179Rules.pas \
		$(wildcard kernel/drivers/network/Drivers.R8152*.pas) kernel/drivers/usb/Drivers.UsbVendorConfigurations.pas \
		kernel/cryptography/Cryptography.Sha256.pas $(wildcard tools/UsbDescriptorTest/r8152/*.trace) \
		shared/Abi.SystemCalls.inc shared/Runtime.Memory.pas $(wildcard tools/UsbDescriptorTest/*.pas)
	@mkdir -p build/tools/usb-descriptor-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/usb -Fukernel/drivers/hid -Fukernel/drivers/gamepads -Fukernel/drivers/network -Fukernel/cryptography -Fushared -Fishared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) \
		-Futools/UsbDescriptorTest -FEbuild/tools -FUbuild/tools/usb-descriptor-units $<

usb-descriptor-test: $(USB_DESCRIPTOR_TEST)
	$(USB_DESCRIPTOR_TEST)

# The USB audio driver's plain units (Drivers.UsbAudioFunction,
# Drivers.UsbAudioEndpoints, Drivers.UsbAudioMixer, Drivers.UsbAudioQuirks)
# against model UAC1, UAC2 and UAC3 devices.
USB_AUDIO_TEST := build/tools/UsbAudioTest

$(USB_AUDIO_TEST): tools/UsbAudioTest/UsbAudioTest.pas $(wildcard kernel/drivers/usb/Drivers.UsbAudio?*.pas) \
		kernel/drivers/usb/Drivers.UsbAudioQuirkTable.inc kernel/drivers/usb/Drivers.UsbTopology.pas shared/Runtime.Memory.pas
	@mkdir -p build/tools/usb-audio-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/usb -Fushared -Fishared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) \
		-FEbuild/tools -FUbuild/tools/usb-audio-units $<

usb-audio-test: $(USB_AUDIO_TEST)
	$(USB_AUDIO_TEST)

# The USB video class driver's pure parts (Drivers.UvcDescriptors,
# Drivers.UvcControls, Drivers.UvcPayload) and the xHCI isochronous
# bookkeeping (Drivers.XhciIsochronousTracking, Drivers.XhciContexts):
# a webcam's descriptors, probe and commit, controls, frame assembly from
# payloads, missed packets and burst fields.
CAMERA_TEST := build/tools/CameraTest

$(CAMERA_TEST): tools/CameraTest/CameraTest.pas kernel/drivers/usb/Drivers.UvcDescriptors.pas \
		kernel/drivers/usb/Drivers.UvcControls.pas kernel/drivers/usb/Drivers.UvcPayload.pas \
		kernel/drivers/usb/Drivers.UvcModes.pas kernel/drivers/usb/Relay.VirtualCameraModel.pas \
		kernel/io/Drivers.UsbFunctionInterfaces.pas \
		kernel/drivers/usb/Drivers.XhciIsochronousTracking.pas kernel/drivers/usb/Drivers.XhciContexts.pas \
		kernel/drivers/usb/Drivers.UsbIsochronous.pas \
		shared/Abi.SystemCalls.inc shared/Abi.Cameras.inc shared/Abi.Drivers.inc shared/Runtime.Memory.pas \
		$(wildcard tools/CameraTest/*.pas) $(wildcard userland/lib/drivers/usb-video/*.pas) \
		$(wildcard userland/lib/driver/*.pas)
	@mkdir -p build/tools/camera-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/usb -Fukernel/relay -Fukernel/io -Fushared -Fishared \
		-Fukernel/runtime/$(HOST_RUNTIME_ARCH) -Fuuserland/lib/driver -Fuuserland/lib/drivers/usb-video \
		-Futools/CameraTest -FEbuild/tools -FUbuild/tools/camera-units $<

camera-test: $(CAMERA_TEST)
	$(CAMERA_TEST)

# The ACP 6.3 microphone driver's decisions (Drivers.AcpPdmRules): power
# gating, soft reset, pin configurations and ACPI findings, page table
# entries, what of the ring is new or lost, samples made 16-bit.
ACP_AUDIO_TEST := build/tools/AcpAudioTest

$(ACP_AUDIO_TEST): tools/AcpAudioTest/AcpAudioTest.pas kernel/drivers/sound/Drivers.AcpPdmRules.pas
	@mkdir -p build/tools/acp-audio-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/sound -FEbuild/tools -FUbuild/tools/acp-audio-units $<

acp-audio-test: $(ACP_AUDIO_TEST)
	$(ACP_AUDIO_TEST)

# Game controllers' protocols (kernel/drivers/gamepads): generic HID
# joysticks and game pads, Xbox 360 (wired and wireless), Xbox One and
# Series (GIP), DualShock 3, DualShock 4 and DualSense, their reports read
# and the messages they are sent checked byte for byte.
GAMEPAD_REPORT_TEST := build/tools/GamepadReportTest

$(GAMEPAD_REPORT_TEST): tools/GamepadReportTest/GamepadReportTest.pas $(wildcard tools/GamepadReportTest/*.pas) \
		$(wildcard kernel/drivers/gamepads/*.pas) kernel/drivers/hid/Drivers.HidReports.pas \
		shared/Abi.SystemCalls.pas shared/Abi.Gamepads.inc shared/Runtime.Memory.pas
	@mkdir -p build/tools/gamepad-report-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/gamepads -Fukernel/drivers/usb -Fukernel/drivers/hid -Fushared -Fishared \
		-Futools/UsbDescriptorTest -Futools/GamepadReportTest -FEbuild/tools -FUbuild/tools/gamepad-report-units $<

gamepad-report-test: $(GAMEPAD_REPORT_TEST)
	$(GAMEPAD_REPORT_TEST)

# Touchpads' kernel side without the hardware: HID over I2C's descriptor
# and commands, precision touchpad report descriptors (one sending five
# fingers a report, one PixArt-like sending two a report in hybrid mode)
# read into layouts and their reports into frames, the AMD GPIO pin bits,
# the DesignWare I2C timing counts and how long its transfers wait, and
# how a legacy IRQ descriptor's interrupt is programmed.
TOUCHPAD_TEST := build/tools/TouchpadTest

$(TOUCHPAD_TEST): tools/TouchpadTest/TouchpadTest.pas $(wildcard tools/TouchpadTest/*.pas) \
		$(wildcard kernel/drivers/hid/Drivers.Hid*.pas) kernel/drivers/hid/Drivers.TouchpadFrames.pas \
		kernel/drivers/hid/Drivers.I2cHidProtocol.pas kernel/drivers/gpio/Drivers.AmdGpioPins.pas \
		kernel/drivers/i2c/Drivers.DesignWareI2cTiming.pas kernel/drivers/i2c/Drivers.DesignWareI2cWaiting.pas \
		kernel/firmware/Firmware.LegacyIrqOverrides.pas shared/Runtime.Memory.pas
	@mkdir -p build/tools/touchpad-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/hid -Fukernel/drivers/gpio -Fukernel/drivers/i2c -Fukernel/firmware -Fushared \
		-Fukernel/runtime/$(HOST_RUNTIME_ARCH) -Futools/TouchpadTest -FEbuild/tools -FUbuild/tools/touchpad-units $<

touchpad-test: $(TOUCHPAD_TEST)
	$(TOUCHPAD_TEST)

# An Intel laptop's touchpad platform (the MSI Raider GE76 12UE's): LPSS I2C
# clocks and DesignWare counts, the Intel GPIO layout (ACPI GPIO 332 to
# GPP_E12 and its registers), interrupt pad configuration, the ACPI
# companion's _ADR and ELAN's HID over I2C quirk.
INTEL_TOUCHPAD_TEST := build/tools/IntelTouchpadTest

$(INTEL_TOUCHPAD_TEST): tools/IntelTouchpadTest/IntelTouchpadTest.pas kernel/firmware/Firmware.AcpiPciAddress.pas \
		kernel/drivers/i2c/Drivers.IntelLpssPlatforms.pas kernel/drivers/i2c/Drivers.DesignWareI2cTiming.pas \
		kernel/drivers/gpio/Drivers.IntelGpioLayout.pas kernel/drivers/gpio/Drivers.IntelGpioPads.pas \
		kernel/drivers/hid/Drivers.I2cHidProtocol.pas shared/Runtime.Memory.pas
	@mkdir -p build/tools/intel-touchpad-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/firmware -Fukernel/drivers/hid -Fukernel/drivers/gpio -Fukernel/drivers/i2c -Fushared \
		-Fukernel/runtime/$(HOST_RUNTIME_ARCH) -FEbuild/tools -FUbuild/tools/intel-touchpad-units $<

intel-touchpad-test: $(INTEL_TOUCHPAD_TEST)
	$(INTEL_TOUCHPAD_TEST)

# The display server's touchpad engine (Server.TouchpadEngine and the
# units under it) played timed finger sequences: taps, tap-and-drag and
# drag lock, pointer motion and acceleration, scrolling and its kinetic
# tail, pinches, swipes and their shell keys, clicks, palms and typing.
TOUCHPAD_GESTURE_TEST := build/tools/TouchpadGestureTest

$(TOUCHPAD_GESTURE_TEST): tools/TouchpadGestureTest/TouchpadGestureTest.pas \
		$(wildcard userland/system/displayserver/Server.Touchpad*.pas) \
		userland/lib/windowing/Windowing.TouchpadOptions.pas shared/Abi.SystemCalls.pas shared/Abi.Touchpads.inc
	@mkdir -p build/tools/touchpad-gesture-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fuuserland/system/displayserver -Fuuserland/lib/windowing -Fushared -Fishared \
		-FEbuild/tools -FUbuild/tools/touchpad-gesture-units $<

touchpad-gesture-test: $(TOUCHPAD_GESTURE_TEST)
	$(TOUCHPAD_GESTURE_TEST)

# NVMe queue pairs with the controller played in memory: identifiers,
# phase wraps, and a late completion of a command given up dropped
# instead of taken for the next one's (Drivers.NvmeQueues).
NVME_QUEUE_TEST := build/tools/NvmeQueueTest

$(NVME_QUEUE_TEST): tools/NvmeQueueTest/NvmeQueueTest.pas kernel/drivers/storage/Drivers.NvmeQueues.pas \
		shared/Runtime.Memory.pas
	@mkdir -p build/tools/nvme-queue-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/storage -Fushared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) \
		-FEbuild/tools -FUbuild/tools/nvme-queue-units $<

nvme-queue-test: $(NVME_QUEUE_TEST)
	$(NVME_QUEUE_TEST)

# User-mode drivers' shared pieces on the host: the request rings with
# hostile peers, the header check, version negotiation and pool bounds,
# libdriver's recording and replay bus with the relay test driver, and
# that driver's request logic (DriverRings, userland/lib/driver).
DRIVER_RING_TEST := build/tools/DriverRingTest
DRIVER_RING_TEST_UNITS := build/tools/driver-ring-test-units
DRIVER_RING_TEST_SOURCES := tools/DriverRingTest/DriverRingTest.pas tools/CryptoTest/TestChecks.pas \
	shared/DriverRings.pas shared/Runtime.Memory.pas shared/Abi.SystemCalls.pas $(wildcard shared/Abi.*.inc) \
	userland/lib/driver/Driver.Bus.pas userland/lib/driver/Driver.Objects.pas \
	userland/lib/driver/Driver.Recording.pas userland/lib/driver/Driver.Replay.pas \
	userland/lib/drivers/relaytest/RelayTest.Driver.pas

$(DRIVER_RING_TEST): $(DRIVER_RING_TEST_SOURCES)
	@mkdir -p $(DRIVER_RING_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/CryptoTest -Fushared -Fishared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) \
		-Fuuserland/lib/driver -Fuuserland/lib/drivers/relaytest -FU$(DRIVER_RING_TEST_UNITS) -o$@ $<

driver-ring-test: $(DRIVER_RING_TEST)
	$(DRIVER_RING_TEST)

# The user-mode USB drivers on the host: the grant's transfer policy
# (Relay.UsbPolicy), the packages' manifests, qmk-backlight,
# gamepad-vendor and usbtest against modelled devices (the game
# controllers' states checked against the kernel's protocol units), and
# each run again on its recorded bus capture
# (tools/UsbDriverReplayTest/captures; `$(USB_DRIVER_REPLAY_TEST) --record`
# from the top folder writes them anew).
USB_DRIVER_REPLAY_TEST := build/tools/UsbDriverReplayTest
USB_DRIVER_REPLAY_TEST_UNITS := build/tools/usb-driver-replay-test-units
USB_DRIVER_REPLAY_TEST_SOURCES := tools/UsbDriverReplayTest/UsbDriverReplayTest.pas $(wildcard tools/UsbDriverReplayTest/*.pas) \
	tools/CryptoTest/TestChecks.pas tools/GamepadReportTest/GamepadReportSamples.pas kernel/relay/Relay.UsbPolicy.pas \
	kernel/io/Drivers.UsbFunctionInterfaces.pas \
	$(wildcard kernel/drivers/gamepads/*.pas) kernel/drivers/usb/Drivers.QmkVia.pas kernel/drivers/hid/Drivers.HidReports.pas \
	shared/Runtime.Memory.pas shared/Abi.SystemCalls.pas $(wildcard shared/Abi.*.inc) $(wildcard userland/lib/driver/*.pas) \
	$(wildcard userland/lib/drivers/*/*.pas) $(wildcard userland/lib/drivers/*/driver.toml) \
	userland/system/printservice/Print.Protocol.pas userland/system/fingerprintservice/Fingerprint.Messages.pas \
	userland/system/smartcardservice/Smartcard.Messages.pas $(wildcard tools/UsbDriverReplayTest/hoststubs/*.pas)

$(USB_DRIVER_REPLAY_TEST): $(USB_DRIVER_REPLAY_TEST_SOURCES)
	@mkdir -p $(USB_DRIVER_REPLAY_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/CryptoTest -Futools/GamepadReportTest -Futools/UsbDriverReplayTest \
		-Fushared -Fishared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) -Fukernel/relay -Fukernel/drivers/gamepads \
		-Fukernel/drivers/usb -Fukernel/io -Fukernel/drivers/hid -Fuuserland/lib/driver -Fuuserland/lib/drivers/qmk-backlight \
		-Fuuserland/lib/drivers/gamepad-vendor -Fuuserland/lib/drivers/usbtest -Fuuserland/lib/drivers/usbisotest \
		-Fuuserland/lib/drivers/usb-serial -Fuuserland/lib/drivers/usb-printer -Fuuserland/system/printservice \
		-Fuuserland/lib/drivers/goodix-fingerprint -Fuuserland/system/fingerprintservice \
		-Fuuserland/lib/drivers/usb-ccid -Fuuserland/system/smartcardservice -Futools/UsbDriverReplayTest/hoststubs -FU$(USB_DRIVER_REPLAY_TEST_UNITS) -o$@ $<

usb-driver-replay-test: $(USB_DRIVER_REPLAY_TEST)
	$(USB_DRIVER_REPLAY_TEST)

# The print service's protocol units on the host: IPP's encoding, PWG
# raster and URF, HTTP/1.1 over a byte transport, printer URIs, eSCL,
# scanned pages as PDF and DNS-SD's messages
# (docs/architecture/driver-framework-user-mode-u3.md).
PRINT_TEST := build/tools/PrintTest

$(PRINT_TEST): tools/PrintTest/PrintTest.pas tools/CryptoTest/TestChecks.pas userland/system/printservice/Ipp.Messages.pas \
		userland/system/printservice/Ipp.Http.pas userland/system/printservice/Pwg.Raster.pas \
		userland/system/printservice/Escl.Protocol.pas userland/system/printservice/Scan.Documents.pas \
		userland/system/printservice/Dnssd.Messages.pas
	@mkdir -p build/tools/print-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/CryptoTest -Fuuserland/system/printservice -Fushared -Fishared \
		-Fukernel/runtime/$(HOST_RUNTIME_ARCH) -FEbuild/tools -FUbuild/tools/print-test-units $<

print-test: $(PRINT_TEST)
	$(PRINT_TEST)

# The U4 user-mode drivers' pure parts on the host: SMBus emulation over
# I2C transfers, the i801 host's transactions on a modelled ICH9, the I2C
# grant policy, at24 on modelled EEPROMs (each access ladder, retries),
# the manifests' I2C keys and hid-sensor-hub on the Framework 16's sensor
# hub descriptor.
I2C_DRIVER_REPLAY_TEST := build/tools/I2cDriverReplayTest
I2C_DRIVER_REPLAY_TEST_UNITS := build/tools/i2c-driver-replay-test-units
I2C_DRIVER_REPLAY_TEST_SOURCES := tools/I2cDriverReplayTest/I2cDriverReplayTest.pas tools/CryptoTest/TestChecks.pas \
	tools/UsbDriverReplayTest/UsbDriverHarness.pas kernel/io/Io.I2cSmbus.pas kernel/relay/Relay.I2cPolicy.pas \
	kernel/drivers/i2c/Drivers.I801SmbusTransactions.pas kernel/drivers/i2c/Drivers.Piix4SmbusHost.pas \
	$(wildcard kernel/drivers/hid/Drivers.Hid*.pas) \
	shared/Runtime.Memory.pas shared/Abi.SystemCalls.pas $(wildcard shared/Abi.*.inc) $(wildcard userland/lib/driver/*.pas) \
	$(wildcard userland/lib/drivers/at24/*) $(wildcard userland/lib/drivers/hid-sensor-hub/*) \
	userland/lib/drivers/i2ctest/driver.toml

$(I2C_DRIVER_REPLAY_TEST): $(I2C_DRIVER_REPLAY_TEST_SOURCES)
	@mkdir -p $(I2C_DRIVER_REPLAY_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/CryptoTest -Futools/UsbDriverReplayTest -Fushared -Fishared \
		-Fukernel/runtime/$(HOST_RUNTIME_ARCH) -Fukernel/relay -Fukernel/io -Fukernel/drivers/i2c -Fukernel/drivers/hid \
		-Fukernel/drivers/usb -Fuuserland/lib/driver -Fuuserland/lib/drivers/at24 -Fuuserland/lib/drivers/hid-sensor-hub \
		-FU$(I2C_DRIVER_REPLAY_TEST_UNITS) -o$@ $<

i2c-driver-replay-test: $(I2C_DRIVER_REPLAY_TEST)
	$(I2C_DRIVER_REPLAY_TEST)

# U5's pure parts (docs/architecture/driver-framework-user-mode-u5.md):
# the PCI configuration write policy, the manifests' PCI keys, the
# modelled function's DMA and fencing, virtio-rng and virtio-input on
# modelled virtio PCI devices, rtl8139test on a modelled RTL8139.
PCI_DRIVER_REPLAY_TEST := build/tools/PciDriverReplayTest
PCI_DRIVER_REPLAY_TEST_UNITS := build/tools/pci-driver-replay-test-units
PCI_DRIVER_REPLAY_TEST_SOURCES := tools/PciDriverReplayTest/PciDriverReplayTest.pas tools/CryptoTest/TestChecks.pas \
	tools/UsbDriverReplayTest/UsbDriverHarness.pas kernel/relay/Relay.PciPolicy.pas \
	shared/Runtime.Memory.pas shared/Abi.SystemCalls.pas $(wildcard shared/Abi.*.inc) \
	$(wildcard userland/lib/driver/*.pas) $(wildcard userland/lib/drivers/virtio-rng/*) \
	$(wildcard userland/lib/drivers/virtio-input/*) $(wildcard userland/lib/drivers/rtl8139test/*)

$(PCI_DRIVER_REPLAY_TEST): $(PCI_DRIVER_REPLAY_TEST_SOURCES)
	@mkdir -p $(PCI_DRIVER_REPLAY_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/CryptoTest -Futools/UsbDriverReplayTest -Fushared -Fishared \
		-Fukernel/runtime/$(HOST_RUNTIME_ARCH) -Fukernel/relay -Fuuserland/lib/driver -Fuuserland/lib/drivers/virtio-rng \
		-Fuuserland/lib/drivers/virtio-input -Fuuserland/lib/drivers/rtl8139test \
		-FU$(PCI_DRIVER_REPLAY_TEST_UNITS) -o$@ $<

.PHONY: pci-driver-replay-test
pci-driver-replay-test: $(PCI_DRIVER_REPLAY_TEST)
	$(PCI_DRIVER_REPLAY_TEST)

# The Realtek PCI card reader in user mode (userland/lib/drivers/
# rtsx-pci): the PCR of every device of rtsx_pci_ids, with the model's
# registers zero and patterned, against Linux 7.3.7's own code's
# accesses (tools/RtsxPciReplayTest/expected, made by
# rtsx-pci-replay-golden), and the SD host with the MMC core and the
# block class on a modelled card.
RTSX_PCI_REPLAY_TEST := build/tools/RtsxPciReplayTest
RTSX_PCI_REPLAY_TEST_UNITS := build/tools/rtsx-pci-replay-test-units
RTSX_PCI_REPLAY_TEST_SOURCES := $(wildcard tools/RtsxPciReplayTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(wildcard userland/lib/drivers/rtsxtest/RtsxReaderModel.pas) \
	kernel/relay/Relay.PciPolicy.pas shared/Runtime.Memory.pas shared/Abi.SystemCalls.pas $(wildcard shared/Abi.*.inc) \
	$(wildcard userland/lib/driver/*.pas) $(wildcard userland/lib/drivers/rtsx-pci/*) \
	$(wildcard kernel/drivers/mmc/Drivers.Mmc.*.pas) kernel/io/Io.MmcCardRegisters.pas

$(RTSX_PCI_REPLAY_TEST): $(RTSX_PCI_REPLAY_TEST_SOURCES)
	@mkdir -p $(RTSX_PCI_REPLAY_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -dDRIVER_LIBRARY -Futools/CryptoTest -Futools/RtsxPciReplayTest \
		-Fushared -Fishared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) -Fukernel/relay -Fuuserland/lib/driver \
		-Fukernel/drivers/mmc -Fukernel/io -Fuuserland/lib/drivers/rtsx-pci -Fuuserland/lib/drivers/rtsxtest \
		-FU$(RTSX_PCI_REPLAY_TEST_UNITS) -o$@ tools/RtsxPciReplayTest/RtsxPciReplayTest.pas

.PHONY: rtsx-pci-replay-test
rtsx-pci-replay-test: $(RTSX_PCI_REPLAY_TEST)
	$(RTSX_PCI_REPLAY_TEST)

# The MMC core's SDIO (kernel/drivers/mmc/Drivers.Mmc.Sdio, the rescan's
# SDIO first) against a modelled card (tools/SdioTest/SdioCardModel):
# CMD5, the CCCR and CIS, high speed and the 4-bit bus, CMD52/CMD53 with
# sdio_io_rw_ext_helper's block and byte split, sdio_align_size, the
# interrupt claim and pending read.
SDIO_TEST := build/tools/SdioTest
SDIO_TEST_UNITS := build/tools/sdio-test-units
SDIO_TEST_SOURCES := $(wildcard tools/SdioTest/*.pas) tools/CryptoTest/TestChecks.pas shared/Runtime.Memory.pas \
	userland/lib/driver/Driver.MmcPlatform.pas $(wildcard kernel/drivers/mmc/Drivers.Mmc.*.pas) kernel/io/Io.MmcCardRegisters.pas

$(SDIO_TEST): $(SDIO_TEST_SOURCES)
	@mkdir -p $(SDIO_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -dDRIVER_LIBRARY -Futools/CryptoTest -Futools/SdioTest \
		-Fushared -Fishared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) -Fuuserland/lib/driver -Fukernel/drivers/mmc -Fukernel/io \
		-FU$(SDIO_TEST_UNITS) -o$@ tools/SdioTest/SdioTest.pas

.PHONY: sdio-test
sdio-test: $(SDIO_TEST)
	$(SDIO_TEST)

# brcmfmac's host test (tools/BroadcomWirelessTest): the port's constants
# against Linux 7.3.7's (WirelessTest.BroadcomLinux.inc, written by
# tools/WirelessTest/make-brcmfmac-layouts.py), the firmware names and
# NVRAM, and a modelled CYW43455 behind the SDIO test's card: probe,
# download, start, BCDC commands and escan events.
BRCMFMAC_TEST := build/tools/BroadcomWirelessTest
BRCMFMAC_TEST_UNITS := build/tools/brcmfmac-test-units
BRCMFMAC_TEST_SOURCES := $(wildcard tools/BroadcomWirelessTest/*.pas) tools/SdioTest/SdioCardModel.pas \
	tools/WirelessTest/WirelessTest.BroadcomLinux.inc $(wildcard kernel/drivers/network/wireless/BroadcomWireless.*.pas) \
	$(SDIO_TEST_SOURCES)

$(BRCMFMAC_TEST): $(BRCMFMAC_TEST_SOURCES)
	@mkdir -p $(BRCMFMAC_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -dDRIVER_LIBRARY -Futools/CryptoTest -Futools/SdioTest \
		-Fitools/WirelessTest -Fukernel/drivers/network/wireless -Fushared -Fishared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) \
		-Fuuserland/lib/driver -Fukernel/drivers/mmc -Fukernel/io -FU$(BRCMFMAC_TEST_UNITS) -o$@ \
		tools/BroadcomWirelessTest/BroadcomWirelessTest.pas

.PHONY: brcmfmac-test
brcmfmac-test: $(BRCMFMAC_TEST)
	$(BRCMFMAC_TEST)

# The golden logs: Linux 7.3.7's drivers/misc/cardreader built on the
# build machine over the harness's kernel stubs (LINUX_SOURCE= the
# unpacked linux-7.3.7 tree) and run through the same scenario, and
# drivers/mmc/host/rtsx_pci_sdmmc.c with them (expected/sdmmc-*.log).
HOST_CC ?= cc
RTSX_PCI_HARNESS := build/tools/rtsx-pci-linux-harness
RTSX_PCI_CHIPS := rts5209 rts5229 rtl8411 rts5227 rts5249 rts5260 rts5261 rts5228 rts5264
RTSX_PCI_IDS := 5209 5229 5289 5227 522a 5249 5287 5286 524a 525a 5260 5261 5228 5264

.PHONY: rtsx-pci-replay-golden
rtsx-pci-replay-golden:
	@test -n "$(LINUX_SOURCE)" || { echo "LINUX_SOURCE= the linux-7.3.7 tree"; exit 1; }
	@mkdir -p build/tools
	$(HOST_CC) -O1 -w -Itools/RtsxPciReplayTest/linux/stubs -idirafter $(LINUX_SOURCE)/include \
		-I$(LINUX_SOURCE)/drivers/misc/cardreader -o $(RTSX_PCI_HARNESS) tools/RtsxPciReplayTest/linux/harness.c \
		$(foreach chip,$(RTSX_PCI_CHIPS),$(LINUX_SOURCE)/drivers/misc/cardreader/$(chip).c)
	$(HOST_CC) -O1 -w -Itools/RtsxPciReplayTest/linux/stubs -idirafter $(LINUX_SOURCE)/include \
		-I$(LINUX_SOURCE)/drivers/misc/cardreader -I$(LINUX_SOURCE)/drivers/mmc/host -o $(RTSX_PCI_HARNESS)-sdmmc \
		tools/RtsxPciReplayTest/linux/harness-sdmmc.c \
		$(foreach chip,$(RTSX_PCI_CHIPS),$(LINUX_SOURCE)/drivers/misc/cardreader/$(chip).c)
	for id in $(RTSX_PCI_IDS); do for variant in zero pattern; do \
		$(RTSX_PCI_HARNESS) $$id $$variant tools/RtsxPciReplayTest/expected/$$id-$$variant.log || exit 1; \
	done; \
		$(RTSX_PCI_HARNESS)-sdmmc $$id tools/RtsxPciReplayTest/expected/sdmmc-$$id.log || exit 1; \
	done

# The Intel I225/I226 driver's pure units (kernel/drivers/network/
# Drivers.Igc.*): replayed against Linux 7.3.7's own hardware layer
# (tools/IgcTest/traces, made by igc-traces), and the adapter's
# registers, MSI-X, one frame sent and one received on a register file.
IGC_TEST := build/tools/IgcTest

$(IGC_TEST): tools/IgcTest/IgcTest.pas $(wildcard tools/IgcTest/traces/*.trace) tools/CryptoTest/TestChecks.pas \
		$(wildcard kernel/drivers/network/Drivers.Igc.*.pas) shared/Runtime.Memory.pas
	@mkdir -p build/tools/igc-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/CryptoTest -Fushared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) \
		-Fukernel/drivers/network -FUbuild/tools/igc-test-units -o$@ tools/IgcTest/IgcTest.pas

.PHONY: igc-test
igc-test: $(IGC_TEST)
	$(IGC_TEST)

# The traces: Linux 7.3.7's igc_mac.c, igc_phy.c, igc_nvm.c, igc_i225.c
# and igc_base.c compiled unchanged over tools/IgcLinuxTrace's model
# (LINUX_SOURCE= the unpacked linux-7.3.7 tree).
.PHONY: igc-traces
igc-traces:
	@test -n "$(LINUX_SOURCE)" || { echo "LINUX_SOURCE= the linux-7.3.7 tree"; exit 1; }
	sh tools/IgcLinuxTrace/make-traces.sh $(LINUX_SOURCE) build/tools/igc-linux-trace

# DMA remapping's pure parts: the IVRS reader on the Framework 16's own
# table and on made ones, the DMAR reader, the device address allocator
# and both IOMMU page table formats (docs/architecture/iommu.md).
IOMMU_TEST := build/tools/IommuTest

$(IOMMU_TEST): tools/IommuTest/IommuTest.pas tools/IommuTest/framework16-ivrs.dat kernel/firmware/Firmware.IvrsTable.pas \
		kernel/firmware/Firmware.DmarTable.pas kernel/io/Io.IovaAllocator.pas kernel/iommu/Iommu.PageTables.pas shared/Runtime.Memory.pas \
		kernel/firmware/Firmware.ViotTable.pas shared/DeviceTree.Blob.pas
	@mkdir -p build/tools/iommu-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/firmware -Fukernel/io -Fukernel/iommu -Fushared \
		-Fukernel/runtime/$(HOST_RUNTIME_ARCH) \
		-FEbuild/tools -FUbuild/tools/iommu-test-units $<

iommu-test: $(IOMMU_TEST)
	$(IOMMU_TEST)

# Hardware error decoding (docs/architecture/hardware-errors.md): Linux's
# machine check severity rules for Intel and AMD, SMCA bank types and the
# decoded records, corrected error storms, the log rate limit, CPER
# blocks and records, the APEI tables, PCIe AER and DPC status words.
HARDWARE_ERROR_TEST := build/tools/HardwareErrorTest

$(HARDWARE_ERROR_TEST): tools/HardwareErrorTest/HardwareErrorTest.pas kernel/core/amd64/Kernel.Arch.MachineCheckDecode.pas \
		kernel/core/amd64/Kernel.Arch.MachineCheckStorms.pas kernel/io/Io.HardwareErrorText.pas \
		kernel/io/Io.HardwareErrorRates.pas kernel/io/Io.PciErrorDecode.pas kernel/firmware/Firmware.CperRecords.pas \
		kernel/firmware/Firmware.ApeiTables.pas kernel/io/Io.TextBuffers.pas shared/Abi.HardwareErrors.inc
	@mkdir -p build/tools/hardware-error-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/io -Fukernel/firmware -Fukernel/core/amd64 -Fushared \
		-Fukernel/runtime/$(HOST_RUNTIME_ARCH) -FEbuild/tools -FUbuild/tools/hardware-error-test-units $<

hardware-error-test: $(HARDWARE_ERROR_TEST)
	$(HARDWARE_ERROR_TEST)

# The device manager's decisions: PCI and USB match rules and their ranks
# (USB: usb_device_id's fields, the vendor specific class rule, table order),
# candidate ranking (user choice, subsystem, vendor and device,
# compatible, class, fallback; disabled never wins), ACPI and I2C matching
# (Linux's id order, PRP0001 compatible strings, I2C names, _DEP rules),
# start order and what a node waits for (weak links too), the cycle
# check of dependency links (docs/architecture/driver-framework.md) and
# the resource ledger's table (docs/architecture/resource-ledger.md), and
# phase 3's device queue modes and fencing and the system sleep order
# (docs/architecture/stop-and-start.md).
DEVICE_NODES_TEST := build/tools/DeviceNodesTest

# The device tree checks run on QEMU virt's tree (dumped by QEMU) and the
# Raspberry Pi 5's (PI5_FIRMWARE, default ~/Downloads/pi5/boot); either
# is skipped when it is not there.
DEVICE_NODES_VIRT_DTB := build/tools/device-nodes-virt.dtb
DEVICE_NODES_PI5_DTB = $(or $(PI5_FIRMWARE),$(HOME)/Downloads/pi5/boot)/bcm2712-rpi-5-b.dtb

$(DEVICE_NODES_TEST): tools/DeviceNodesTest/DeviceNodesTest.pas tools/DeviceNodesTest/DeviceTreeNodeChecks.pas \
		tools/DeviceNodesTest/LedgerTableChecks.pas kernel/io/Io.LedgerTable.pas \
		tools/DeviceNodesTest/StopAndSleepChecks.pas kernel/io/Io.DeviceQueueRules.pas kernel/io/Io.DeviceSleepOrder.pas \
		tools/DeviceNodesTest/StopPlanChecks.pas kernel/io/Io.DeviceStopPlanning.pas \
		tools/DeviceNodesTest/AssemblyChecks.pas kernel/io/Io.SubFunctionMatching.pas kernel/io/Io.CompositeAssembly.pas \
		kernel/io/Io.DeviceMatching.pas kernel/io/Io.UsbMatching.pas kernel/io/Io.AcpiMatching.pas kernel/io/Io.DeviceStartPlanning.pas \
		kernel/io/Io.TextBuffers.pas kernel/io/Io.DeviceTreeMatching.pas kernel/io/Io.DeviceTreeLinks.pas \
		kernel/io/Io.DeviceTreePopulation.pas \
		kernel/firmware/Firmware.DeviceTreeSuppliers.pas kernel/firmware/Firmware.DeviceTreeInterrupts.pas \
		$(wildcard shared/DeviceTree.*.pas) shared/Abi.Devices.inc
	@mkdir -p build/tools/device-nodes-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/io -Fukernel/firmware -Fushared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) \
		-Futools/DeviceNodesTest -FEbuild/tools -FUbuild/tools/device-nodes-test-units $<

# DisplayPort MST (docs/architecture/displayport-mst.md).
DP_MST_TEST := build/tools/DpMstTest

$(DP_MST_TEST): tools/DpMstTest/DpMstTest.pas kernel/graphics/Graphics.DpMstMessages.pas \
		kernel/graphics/Graphics.DpMstTopology.pas kernel/graphics/Graphics.DpMstAtomic.pas \
		kernel/graphics/Graphics.DpMstConnectors.pas
	@mkdir -p build/tools/dp-mst-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/graphics -Fushared -Futools/DpMstTest -FEbuild/tools \
		-FUbuild/tools/dp-mst-test-units $<

dp-mst-test: $(DP_MST_TEST)
	$(DP_MST_TEST)

# The Type-C alternate modes and DisplayPort alternate mode
# (docs/architecture/usb-typec-displayport.md).
TYPEC_DP_TEST := build/tools/TypecDpTest

$(TYPEC_DP_TEST): tools/TypecDpTest/TypecDpTest.pas kernel/io/Io.UsbPdVdo.pas kernel/io/Io.TypecAltModes.pas \
		kernel/io/Io.TypecDisplayPort.pas kernel/io/Io.UcsiAltModes.pas
	@mkdir -p build/tools/typec-dp-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/io -Fushared -Futools/TypecDpTest -FEbuild/tools \
		-FUbuild/tools/typec-dp-test-units $<

typec-dp-test: $(TYPEC_DP_TEST)
	$(TYPEC_DP_TEST)

# The class device framework's decisions (docs/architecture/device-classes.md).
DEVICE_CLASSES_TEST := build/tools/DeviceClassesTest

$(DEVICE_CLASSES_TEST): tools/DeviceClassesTest/DeviceClassesTest.pas kernel/io/Io.ClassDeviceTable.pas \
		kernel/io/Io.ClassAttributes.pas kernel/io/Io.PowerSupplyProperties.pas kernel/io/Io.HardwareMonitorChannels.pas \
		kernel/io/Io.LightTriggerRules.pas kernel/io/Io.ScsiSense.pas kernel/io/Io.MmcCardRegisters.pas \
		kernel/io/Io.TypecStates.pas kernel/io/Io.UcsiProtocol.pas kernel/io/Io.LightColors.pas \
		kernel/io/Io.TextBuffers.pas shared/Abi.Devices.inc
	@mkdir -p build/tools/device-classes-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/io -Fushared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) \
		-Futools/DeviceClassesTest -FEbuild/tools -FUbuild/tools/device-classes-test-units $<

device-classes-test: $(DEVICE_CLASSES_TEST)
	$(DEVICE_CLASSES_TEST)

# The runtime power state machine (docs/architecture/
# driver-framework-runtime-power.md): use counts, idle delays, parents
# kept up by their children, suppliers, failures, deferred resumes.
RUNTIME_POWER_TEST := build/tools/RuntimePowerTest

$(RUNTIME_POWER_TEST): tools/RuntimePowerTest/RuntimePowerTest.pas kernel/io/Io.RuntimePowerEngine.pas \
		kernel/drivers/usb/Drivers.UsbPowerRules.pas kernel/drivers/usb/Drivers.UsbQuirks.pas \
		shared/Runtime.Memory.pas
	@mkdir -p build/tools/runtime-power-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/io -Fukernel/drivers/usb -Fushared -FEbuild/tools \
		-FUbuild/tools/runtime-power-test-units $<

.PHONY: runtime-power-host-test
runtime-power-host-test: $(RUNTIME_POWER_TEST)
	$(RUNTIME_POWER_TEST)

# Recovery's policies (docs/architecture/driver-framework-recovery.md):
# the ladder's budget, health reporters' counters as devlink's, and
# driver.inject='s reading.
RECOVERY_TEST := build/tools/RecoveryTest

$(RECOVERY_TEST): tools/RecoveryTest/RecoveryTest.pas kernel/io/Io.RecoveryPolicy.pas kernel/io/Io.HealthPolicy.pas \
		kernel/io/Io.FaultInjectionRules.pas
	@mkdir -p build/tools/recovery-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/io -Fushared -FEbuild/tools -FUbuild/tools/recovery-test-units $<

.PHONY: recovery-host-test
recovery-host-test: $(RECOVERY_TEST)
	$(RECOVERY_TEST)

# A module copy's lifetime (docs/architecture/driver-framework-recovery.md,
# "As built (phase 7)"): states, references, the unload and swap
# decision, the reference scan's classification.
MODULE_UNLOAD_TEST := build/tools/ModuleUnloadTest

$(MODULE_UNLOAD_TEST): tools/ModuleUnloadTest/ModuleUnloadTest.pas kernel/modules/Modules.Lifetime.pas
	@mkdir -p build/tools/module-unload-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/modules -FEbuild/tools -FUbuild/tools/module-unload-test-units $<

.PHONY: module-unload-host-test
module-unload-host-test: $(MODULE_UNLOAD_TEST)
	$(MODULE_UNLOAD_TEST)

# The legacy Memory Stick driver (ms_block) over a simulated stick: boot
# page and register encodings, the scan's map, reads with ECC states,
# writes, the cache, failures and power cuts.
MEMSTICK_LEGACY_TEST := build/tools/MemstickLegacyTest

$(MEMSTICK_LEGACY_TEST): $(wildcard tools/MemstickLegacyTest/*.pas tools/MemstickLegacyTest/*.inc tools/MemstickLegacyTest/stubs/*.pas) \
		$(wildcard kernel/drivers/mmc/Drivers.Memstick.*.pas) shared/Runtime.Memory.pas
	@mkdir -p build/tools/memstick-legacy-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Futools/MemstickLegacyTest/stubs -Fushared -Fukernel/drivers/mmc \
		-Fitools/MemstickLegacyTest -FEbuild/tools -FUbuild/tools/memstick-legacy-units \
		tools/MemstickLegacyTest/MemstickLegacyTest.pas

memstick-legacy-test: $(MEMSTICK_LEGACY_TEST)
	$(MEMSTICK_LEGACY_TEST)

# The Realtek USB card reader driver's pure parts (Drivers.RtsxUsb.Commands):
# the command buffer, endpoint 0 requests, card status, SSC clock, pull
# control tables, SD responses and tuning phases, against rtsx_usb's values.
RTSX_USB_TEST := build/tools/RtsxUsbTest

$(RTSX_USB_TEST): tools/RtsxUsbTest/RtsxUsbTest.pas kernel/drivers/storage/Drivers.RtsxUsb.Commands.pas \
		kernel/drivers/storage/Drivers.RtsxUsb.Registers.pas kernel/drivers/mmc/Drivers.Mmc.SdSwitch.pas \
		kernel/drivers/mmc/Drivers.Memstick.Protocol.pas kernel/drivers/storage/Drivers.Sdhci.Registers.pas
	@mkdir -p build/tools/rtsx-usb-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/storage -Fukernel/drivers/mmc -FEbuild/tools \
		-FUbuild/tools/rtsx-usb-test-units $<

rtsx-usb-test: $(RTSX_USB_TEST)
	$(RTSX_USB_TEST)

$(DEVICE_NODES_VIRT_DTB):
	@mkdir -p build/tools
	-qemu-system-aarch64 -machine virt,gic-version=3,dumpdtb=$@ -cpu cortex-a76 -m 1G -nographic > /dev/null 2>&1

device-nodes-test: $(DEVICE_NODES_TEST) $(DEVICE_NODES_VIRT_DTB)
	$(DEVICE_NODES_TEST) $(DEVICE_NODES_VIRT_DTB) $(DEVICE_NODES_PI5_DTB) $(VERBOSE_LINKS)

# The USB4 connection manager's logic: CRC-32C and control packet frames
# against independently computed vectors, route strings, capability
# lists, DROM images, the descriptor rings, HopID and path planning, and
# router setup and the PCIe/USB3/DisplayPort tunnel state machines
# against a simulated domain of three routers (kernel/drivers/usb4).
USB4_TEST := build/tools/Usb4Test

$(USB4_TEST): tools/Usb4Test/Usb4Test.pas $(wildcard kernel/drivers/usb4/Usb4.*.pas)
	@mkdir -p build/tools/usb4-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/drivers/usb4 -Fushared -Fukernel/runtime/$(HOST_RUNTIME_ARCH) \
		-FEbuild/tools -FUbuild/tools/usb4-units $<

usb4-test: $(USB4_TEST)
	$(USB4_TEST)

# ACPI tables refused before use when their length does not cover their
# header or their checksum fails; root table entry counts that cannot
# underflow (Firmware.AcpiTableChecks).
ACPI_TABLE_TEST := build/tools/AcpiTableTest

$(ACPI_TABLE_TEST): tools/AcpiTableTest/AcpiTableTest.pas kernel/firmware/Firmware.AcpiTableChecks.pas \
		kernel/firmware/Firmware.WdatTable.pas
	@mkdir -p build/tools/acpi-table-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/firmware -FEbuild/tools -FUbuild/tools/acpi-table-units $<

acpi-table-test: $(ACPI_TABLE_TEST)
	$(ACPI_TABLE_TEST)

# The kernel TCP's pure parts: options (MSS, window scale, SACK,
# timestamps) written and read, window scaling and buffer growth, the
# SACK scoreboard of RFC 6675 and the receiver's SACK blocks; SipHash and
# the keyed numbers (ISNs, ports, identifications), RFC 5961's checks and
# the token buckets.
TCP_TEST := build/tools/TcpTest
TCP_TEST_SOURCES := tools/TcpTest/TcpTest.pas kernel/network/Network.TcpSequences.pas \
	kernel/network/Network.TcpOptions.pas kernel/network/Network.TcpWindows.pas \
	kernel/network/Network.TcpScoreboard.pas kernel/network/Network.TcpReceivedBlocks.pas \
	kernel/network/Network.ByteOrder.pas shared/Runtime.Memory.pas kernel/network/Network.SipHash.pas \
	kernel/network/Network.KeyedNumbers.pas kernel/network/Network.TcpAcceptance.pas \
	kernel/network/Network.TokenBuckets.pas

$(TCP_TEST): $(TCP_TEST_SOURCES)
	@mkdir -p build/tools/tcp-test-units
	$(HOST_FPC) -O2 $(HOST_TEST_FLAGS) -Fukernel/network -Fushared -FEbuild/tools -FUbuild/tools/tcp-test-units $<

tcp-test: $(TCP_TEST)
	$(TCP_TEST)

font: $(FONT_TOOL)
	zcat -f $(FONT_SOURCE) > $(FONT_UNPACKED)
	$(FONT_TOOL) $(FONT_UNPACKED) kernel/debug/Debug.ConsoleFont.inc

# The fonts the host tests lay pages out with (their expected layouts
# were made with these): the base set of userland/data/fonts, DejaVu Sans and
# Sans Mono regular and bold.
BASE_FONTS_DIRECTORY := build/tools/base-fonts
BASE_FONTS_STAMP := $(BASE_FONTS_DIRECTORY)/.installed
$(BASE_FONTS_STAMP): $(OUTLINE_FONT_FILES) $(FONT_SCRIPTS)
	python3 -B scripts/install-fonts.py scripts/fonts.list $(OUTLINE_FONT_SOURCE) $(BASE_FONTS_DIRECTORY) --set base
	@touch $@

# The outline fonts in userland/data/fonts refreshed from the build machine's
# font packages, with their licences checked (scripts/update-fonts.py);
# run by hand, then look at what changed before committing it.
update-fonts:
	python3 -B scripts/update-fonts.py scripts/fonts.list $(OUTLINE_FONT_SOURCE)

# libdrawing and libfont are plain Pascal: they build for the host too,
# and are checked there pixel by pixel (with the system's fonts, Terminus
# and DejaVu Sans).
DRAWING_TEST := build/tools/DrawingTest
DRAWING_TEST_SOURCES := $(wildcard tools/DrawingTest/*.pas) $(wildcard userland/lib/drawing/*.pas) \
	$(filter-out %/Font.Files.pas,$(wildcard userland/lib/font/*.pas))

$(DRAWING_TEST): $(DRAWING_TEST_SOURCES)
	@mkdir -p build/tools/drawing-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/DrawingTest -Fuuserland/lib/drawing -Fuuserland/lib/font \
		-FUbuild/tools/drawing-test-units \
		-o$@ tools/DrawingTest/DrawingTest.pas

drawing-test: $(DRAWING_TEST) $(SYSTEM_FONTS_STAMP)
	@$(DRAWING_TEST) $(SYSTEM_FONT_DIRECTORY) $(DEJAVU_SANS_DIRECTORY) build/tools/drawing-sample.ppm \
		> build/tools/drawing-test.out || \
		{ grep FAIL build/tools/drawing-test.out; echo "DRAWING TEST FAILED (build/tools/drawing-test.out)"; exit 1; }
	@echo "DRAWING TEST PASSED: $$(tail -n 1 build/tools/drawing-test.out | cut -d ' ' -f 2-)"

# libfont's TrueType fonts on the host (with range checks), against
# FreeType: fixtures made at build time by tools/FontTest/make-font-fixtures.py
# (fonts put together byte by byte, broken copies, and what FreeType and
# HarfBuzz make of those and of DejaVu Sans; freetype-py, else the
# FreeType library through ctypes, and Pillow).
FONT_TEST := build/tools/FontTest
FONT_FIXTURES := build/tools/font-fixtures
FONT_FIXTURES_STAMP := $(FONT_FIXTURES)/.made
FONT_FIXTURE_SCRIPTS := tools/FontTest/make-font-fixtures.py tools/FontTest/freetypereference.py
FONT_TEST_SOURCES := $(wildcard tools/FontTest/*.pas) $(wildcard userland/lib/drawing/*.pas) \
	$(filter-out %/Font.Files.pas,$(wildcard userland/lib/font/*.pas)) userland/lib/web/Web.Text.Woff2.pas \
	$(wildcard userland/lib/image/*.pas) $(wildcard userland/lib/compression/*.pas)

$(FONT_TEST): $(FONT_TEST_SOURCES)
	@mkdir -p build/tools/font-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/FontTest -Fuuserland/lib/drawing -Fuuserland/lib/font -Fuuserland/lib/image \
		-Fuuserland/lib/compression -Fuuserland/lib/web -FUbuild/tools/font-test-units -o$@ tools/FontTest/FontTest.pas

$(FONT_FIXTURES_STAMP): $(FONT_FIXTURE_SCRIPTS) $(OUTLINE_FONT_FILES)
	@python3 -c 'import PIL' 2>/dev/null || { echo "Python 3 with Pillow (PIL) is needed for the font test's references (python-pillow)"; exit 1; }
	@rm -rf $(FONT_FIXTURES)
	python3 -B tools/FontTest/make-font-fixtures.py $(FONT_FIXTURES) userland/data/fonts
	@touch $@

font-test: $(FONT_TEST) $(FONT_FIXTURES_STAMP)
	@$(FONT_TEST) $(FONT_FIXTURES) > build/tools/font-test.out || \
		{ grep FAIL build/tools/font-test.out; echo "FONT TEST FAILED (build/tools/font-test.out)"; exit 1; }
	@echo "FONT TEST PASSED: $$(tail -n 1 build/tools/font-test.out | cut -d ' ' -f 2-)"

# The plain logic behind the multi-line edit box (positions, the undo
# history, word wrap, search) builds for the host too, and is checked
# there.
TEXT_TEST := build/tools/TextTest
TEXT_TEST_SOURCES := tools/TextTest/TextTest.pas userland/lib/controls/Controls.TextPositions.pas \
	userland/lib/controls/Controls.TextUndo.pas userland/lib/controls/Controls.TextWrap.pas \
	userland/lib/controls/Controls.TextSearch.pas userland/lib/font/Font.Utf8.pas

$(TEXT_TEST): $(TEXT_TEST_SOURCES)
	@mkdir -p build/tools/text-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/TextTest -Fuuserland/lib/controls -Fuuserland/lib/font \
		-FUbuild/tools/text-test-units -o$@ tools/TextTest/TextTest.pas

text-test: $(TEXT_TEST)
	@$(TEXT_TEST) > build/tools/text-test.out || \
		{ grep FAIL build/tools/text-test.out; echo "TEXT TEST FAILED (build/tools/text-test.out)"; exit 1; }
	@echo "TEXT TEST PASSED: $$(tail -n 1 build/tools/text-test.out | cut -d ' ' -f 2-)"

# The chart control's plain logic (nice ticks, ranges, formats, stacking,
# pie angles, what is under the pointer) and its drawing, which needs
# only libdrawing and libfont, build for the host too: checked there,
# charts drawn on surfaces and looked at pixel by pixel; a sample picture
# with DejaVu Sans is written to build/tools/chart-sample.ppm.
CHART_TEST := build/tools/ChartTest
CHART_TEST_SOURCES := $(wildcard tools/ChartTest/*.pas) $(wildcard userland/lib/controls/Controls.Chart?*.pas) \
	$(wildcard userland/lib/drawing/*.pas) $(filter-out %/Font.Files.pas,$(wildcard userland/lib/font/*.pas))

$(CHART_TEST): $(CHART_TEST_SOURCES)
	@mkdir -p build/tools/chart-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/ChartTest -Fuuserland/lib/controls -Fuuserland/lib/drawing \
		-Fuuserland/lib/font -FUbuild/tools/chart-test-units -o$@ tools/ChartTest/ChartTest.pas

chart-test: $(CHART_TEST)
	@$(CHART_TEST) $(DEJAVU_SANS_DIRECTORY) build/tools/chart-sample.ppm > build/tools/chart-test.out || \
		{ grep FAIL build/tools/chart-test.out; echo "CHART TEST FAILED (build/tools/chart-test.out)"; exit 1; }
	@echo "CHART TEST PASSED: $$(tail -n 1 build/tools/chart-test.out)"

# Paint's plain logic (zoom mapping, the geometry of dragging, file
# formats, the undo history) and its work on pixels (flood fill with a
# tolerance, shapes and strokes and their extents, the selection, the
# Image menu's transforms, the zoomed view) need only libimage and
# libdrawing, so they build for the host too and are checked there.
PAINT_TEST := build/tools/PaintTest
PAINT_TEST_SOURCES := $(wildcard tools/PaintTest/*.pas) $(wildcard userland/apps/paint/*.pas) \
	$(wildcard userland/lib/drawing/*.pas) $(wildcard userland/lib/image/*.pas) \
	$(wildcard userland/lib/compression/*.pas)

$(PAINT_TEST): $(PAINT_TEST_SOURCES)
	@mkdir -p build/tools/paint-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/PaintTest -Fuuserland/apps/paint -Fuuserland/lib/image -Fuuserland/lib/drawing \
		-Fuuserland/lib/compression -FUbuild/tools/paint-test-units -o$@ tools/PaintTest/PaintTest.pas

paint-test: $(PAINT_TEST)
	@$(PAINT_TEST) > build/tools/paint-test.out || \
		{ grep FAIL build/tools/paint-test.out; echo "PAINT TEST FAILED (build/tools/paint-test.out)"; exit 1; }
	@echo "PAINT TEST PASSED: $$(tail -n 1 build/tools/paint-test.out)"

# The file manager's plain logic (paths, numbered names, the history,
# the order and types of items, permissions, what a drop does, natural
# order, the search syntax, batch names, undo, conflicts, type
# associations, the trash's info files, grouping, WAV headers) and the
# libraries' file lists and typing to find a name build for the host
# too, and are checked there.
FILES_TEST := build/tools/FilesTest
FILES_TEST_SOURCES := tools/FilesTest/FilesTest.pas userland/lib/controls/Controls.DragData.pas \
	userland/lib/controls/Controls.FileLists.pas userland/lib/controls/Controls.Clipboard.pas \
	userland/lib/controls/Controls.TypeAhead.pas userland/lib/controls/Controls.TextPositions.pas \
	userland/lib/controls/Controls.FileNames.pas userland/apps/files/FileManager.Items.pas \
	userland/apps/files/FileManager.Paths.pas userland/apps/files/FileManager.ConflictNames.pas \
	userland/apps/files/FileManager.History.pas userland/apps/files/FileManager.FileTypes.pas \
	userland/apps/files/FileManager.ItemOrder.pas userland/apps/files/FileManager.Permissions.pas \
	userland/apps/files/FileManager.DropRules.pas userland/lib/font/Font.Utf8.pas tools/FilesTest/FilesTest.Explorer.pas \
	userland/lib/controls/Controls.NaturalOrder.pas userland/lib/coreutils/Util.TrashInfo.pas \
	userland/apps/files/FileManager.FileKinds.pas userland/apps/files/FileManager.CivilDates.pas \
	userland/apps/files/FileManager.SearchQuery.pas userland/apps/files/FileManager.BatchNames.pas \
	userland/lib/coreutils/Util.FileUndo.pas userland/apps/files/FileManager.ConflictPolicy.pas \
	userland/apps/files/FileManager.TypeAssociations.pas userland/lib/configuration/Configuration.ProgramInfo.pas \
	userland/apps/files/FileManager.Grouping.pas userland/apps/files/FileManager.AudioInfo.pas \
	userland/apps/files/FileManager.ArchiveSearch.pas tools/FilesTest/FilesTest.ArchiveSearch.pas \
	$(wildcard userland/lib/archive/*.pas)

$(FILES_TEST): $(FILES_TEST_SOURCES)
	@mkdir -p build/tools/files-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/FilesTest -Fuuserland/lib/controls -Fuuserland/lib/font -Fuuserland/apps/files \
		-Fuuserland/lib/configuration -Fiuserland/lib/configuration -Fuuserland/lib/coreutils \
		-Fuuserland/lib/archive -Fuuserland/lib/compression \
		-FUbuild/tools/files-test-units -o$@ tools/FilesTest/FilesTest.pas

files-test: $(FILES_TEST)
	@$(FILES_TEST) > build/tools/files-test.out || \
		{ grep FAIL build/tools/files-test.out; echo "FILES TEST FAILED (build/tools/files-test.out)"; exit 1; }
	@echo "FILES TEST PASSED: $$(tail -n 1 build/tools/files-test.out | cut -d ' ' -f 2-)"

# The browser's plain logic (addresses and keywords, the history's
# queries, bookmark folders and tags, the location bar's suggestions,
# the session file, the search engines) builds for the host too.
BROWSER_TEST := build/tools/BrowserTest
BROWSER_TEST_SOURCES := tools/BrowserTest/BrowserTest.pas userland/apps/browser/Browser.TextFiles.pas \
	userland/apps/browser/Browser.Addresses.pas userland/apps/browser/Browser.History.pas \
	userland/apps/browser/Browser.Bookmarks.pas userland/apps/browser/Browser.AwesomeBar.pas \
	userland/apps/browser/Browser.SessionStore.pas userland/apps/browser/Browser.SearchEngines.pas \
	userland/apps/browser/Browser.Keywords.pas userland/apps/browser/Browser.ConsoleLog.pas \
	userland/apps/browser/Browser.SourceColoring.pas userland/apps/browser/Browser.Passwords.pas

$(BROWSER_TEST): $(BROWSER_TEST_SOURCES)
	@mkdir -p build/tools/browser-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/BrowserTest -Fuuserland/apps/browser -FUbuild/tools/browser-test-units -o$@ \
		tools/BrowserTest/BrowserTest.pas

browser-test: $(BROWSER_TEST)
	@$(BROWSER_TEST) > build/tools/browser-test.out || \
		{ grep FAIL build/tools/browser-test.out; echo "BROWSER TEST FAILED (build/tools/browser-test.out)"; exit 1; }
	@echo "BROWSER TEST PASSED: $$(tail -n 1 build/tools/browser-test.out | cut -d ' ' -f 2-)"

# The plain logic behind the Control Panel's Power and Processors pages
# and the task manager's scheduling views: the processors' layout, the
# diagram's places, the words for policies, caps and levels, groups in
# tree order, kernel options edited in place, the task manager's columns;
# and the batteries' figures in words (the Power page, the taskbar's
# battery icon and pop-up: Sys.BatteryFigures).
SYSTEM_PANELS_TEST := build/tools/SystemPanelsTest
SYSTEM_PANELS_TEST_SOURCES := tools/SystemPanelsTest/SystemPanelsTest.pas \
	userland/lib/systempanels/SystemPanels.ProcessorLayout.pas \
	userland/lib/systempanels/SystemPanels.DiagramGeometry.pas \
	userland/lib/systempanels/SystemPanels.SchedulingText.pas userland/lib/coreutils/Util.KernelOptionText.pas \
	userland/apps/taskmanager/TaskManager.ProcessColumns.pas userland/lib/drawing/Drawing.Rectangles.pas \
	userland/lib/system/Sys.BatteryFigures.pas shared/Abi.SystemCalls.pas shared/Abi.SystemCalls.inc

$(SYSTEM_PANELS_TEST): $(SYSTEM_PANELS_TEST_SOURCES)
	@mkdir -p build/tools/system-panels-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/SystemPanelsTest -Fuuserland/lib/systempanels -Fuuserland/lib/coreutils \
		-Fuuserland/lib/drawing -Fuuserland/apps/taskmanager -Fushared -Fuuserland/lib/system \
		-FUbuild/tools/system-panels-test-units \
		-o$@ tools/SystemPanelsTest/SystemPanelsTest.pas

system-panels-test: $(SYSTEM_PANELS_TEST)
	@$(SYSTEM_PANELS_TEST) > build/tools/system-panels-test.out || \
		{ grep FAIL build/tools/system-panels-test.out; echo "SYSTEM PANELS TEST FAILED (build/tools/system-panels-test.out)"; exit 1; }
	@echo "SYSTEM PANELS TEST PASSED: $$(tail -n 1 build/tools/system-panels-test.out | cut -d ' ' -f 2-)"

# The Control Panel's Power and Processors pages and the task manager's
# affinity dialog and Groups tab on two packages of SMT cores in two
# nodes (scripts/test-processors.py; needs KVM, so not part of make test).
processors-test: esp $(SYSTEM_DISK)
	scripts/test-processors.py

# The taskbar's battery icon and pop-up, with tools/AcpiPowerTest's
# batteries given to QEMU as an SSDT: the icon and its tooltip, the
# pop-up's figures (health, cycles), its power mode switcher, Power
# settings..., screen dumps in each theme; and powerstat's batteries
# (scripts/test-battery-tray.py; needs KVM, so not part of make test).
battery-tray-test: esp $(SYSTEM_DISK)
	scripts/test-battery-tray.py

# The devices command and the Device Manager in QEMU: devices --json has
# QEMU's PCI functions (with the drivers that took them), its USB tablet
# and its ACPI devices; a recording reads back the same; the Device
# Manager opens, filters and shows a device (screen checks).
device-manager-test: esp $(SYSTEM_DISK)
	scripts/test-device-manager.py

# libcontrols' layout arithmetic (anchors, docking, constraints, flow and
# table arrangement, split containers, scrolling), the Tab order, scroll
# ranges, edit boxes' filters and libwindowing's frame geometry and click
# counting build for the host too, and are checked there.
CONTROLS_TEST := build/tools/ControlsTest
CONTROLS_TEST_SOURCES := tools/ControlsTest/ControlsTest.pas userland/lib/controls/Controls.LayoutRules.pas \
	userland/lib/controls/Controls.FlowArrangement.pas userland/lib/controls/Controls.TableArrangement.pas \
	userland/lib/controls/Controls.SplitRules.pas userland/lib/drawing/Drawing.Rectangles.pas \
	userland/lib/controls/Controls.TabOrdering.pas userland/lib/controls/Controls.ScrollInfo.pas \
	userland/lib/controls/Controls.TextFilters.pas userland/lib/windowing/Windowing.Protocol.pas \
	userland/lib/windowing/Windowing.WindowGeometry.pas userland/lib/windowing/Windowing.InputMetrics.pas \
	userland/lib/controls/Controls.Orientation.pas userland/lib/controls/Controls.BidiText.pas \
	userland/lib/controls/Controls.MdiArrangement.pas userland/lib/controls/Controls.FileNames.pas \
	userland/lib/controls/Controls.MenuPlacement.pas userland/lib/controls/Controls.FadeLevels.pas

$(CONTROLS_TEST): $(CONTROLS_TEST_SOURCES)
	@mkdir -p build/tools/controls-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/ControlsTest -Fuuserland/lib/controls -Fuuserland/lib/drawing \
		-Fuuserland/lib/windowing -FUbuild/tools/controls-test-units -o$@ tools/ControlsTest/ControlsTest.pas

controls-test: $(CONTROLS_TEST)
	@$(CONTROLS_TEST) > build/tools/controls-test.out || \
		{ grep FAIL build/tools/controls-test.out; echo "CONTROLS TEST FAILED (build/tools/controls-test.out)"; exit 1; }
	@echo "CONTROLS TEST PASSED: $$(tail -n 1 build/tools/controls-test.out | cut -d ' ' -f 2-)"

# The plain logic of the calculator (numbers, arithmetic, expressions,
# keys), the image viewer (zoom and pan, turning, the folder's images),
# the volume control (peak levels) and the Media Player (the key map,
# where the picture goes, the history, the streams' description) builds
# for the host too, and is checked there.
APPS_TEST := build/tools/AppsTest
APPS_TEST_SOURCES := $(wildcard tools/AppsTest/*.pas) $(wildcard userland/apps/calculator/Calculator.*.pas) \
	$(wildcard userland/apps/imageviewer/ImageViewer.*.pas) $(wildcard userland/apps/volumecontrol/VolumeControl.*.pas) \
	userland/lib/image/Image.FolderPictures.pas $(wildcard userland/apps/mediaplayer/MediaPlayer.*.pas)

$(APPS_TEST): $(APPS_TEST_SOURCES)
	@mkdir -p build/tools/apps-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/AppsTest -Fuuserland/apps/calculator -Fuuserland/apps/imageviewer \
		-Fuuserland/apps/volumecontrol -Fuuserland/lib/image -Fuuserland/apps/mediaplayer -Fuuserland/lib/media \
		-Fiuserland/lib/media -Fuuserland/lib/controls -Fushared -Fishared -FUbuild/tools/apps-test-units -o$@ \
		tools/AppsTest/AppsTest.pas

apps-test: $(APPS_TEST)
	@$(APPS_TEST) > build/tools/apps-test.out || \
		{ grep FAIL build/tools/apps-test.out; echo "APPS TEST FAILED (build/tools/apps-test.out)"; exit 1; }
	@echo "APPS TEST PASSED: $$(tail -n 1 build/tools/apps-test.out | cut -d ' ' -f 2-)"

# The plain logic of the arcade games - Stackwell's pieces, turning,
# rows and scoring, Shardfield's wrapping field, ship, rocks, collisions
# and waves - and what they added to the libraries (frame pacing, key
# states, score tables, synthesized sound effects) builds for the host
# too, and is checked there.
ARCADE_TEST := build/tools/ArcadeTest
ARCADE_TEST_SOURCES := $(wildcard tools/ArcadeTest/*.pas) $(wildcard userland/apps/stackwell/Stackwell.*.pas) \
	$(wildcard userland/apps/shardfield/Shardfield.*.pas) $(wildcard userland/apps/shardfield/Shardfield.*.inc) \
	userland/lib/controls/Controls.FramePacing.pas userland/lib/controls/Controls.KeyStates.pas \
	userland/lib/configuration/Configuration.ScoreTables.pas userland/lib/audio/Audio.SoundEffects.pas

$(ARCADE_TEST): $(ARCADE_TEST_SOURCES)
	@mkdir -p build/tools/arcade-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/ArcadeTest -Fuuserland/apps/stackwell -Fuuserland/apps/shardfield \
		-Fiuserland/apps/shardfield -Fuuserland/lib/controls -Fuuserland/lib/configuration -Fuuserland/lib/audio \
		-FUbuild/tools/arcade-test-units -o$@ tools/ArcadeTest/ArcadeTest.pas

arcade-test: $(ARCADE_TEST)
	@$(ARCADE_TEST) > build/tools/arcade-test.out || \
		{ grep FAIL build/tools/arcade-test.out; echo "ARCADE TEST FAILED (build/tools/arcade-test.out)"; exit 1; }
	@echo "ARCADE TEST PASSED: $$(tail -n 1 build/tools/arcade-test.out | cut -d ' ' -f 2-)"

# The rules of the card and board games (libcards' plain parts,
# Solitaire, Checkers, Blackjack) build for the host too, and are checked
# there.
GAMES_TEST := build/tools/GamesTest
GAMES_TEST_SOURCES := $(wildcard tools/GamesTest/*.pas) userland/lib/cards/Cards.Random.pas \
	userland/lib/cards/Cards.Deck.pas userland/lib/cards/Cards.PipLayout.pas userland/lib/cards/Cards.Geometry.pas \
	userland/apps/solitaire/Solitaire.Game.pas userland/apps/solitaire/Solitaire.Hints.pas \
	userland/apps/checkers/Checkers.Rules.pas userland/apps/checkers/Checkers.Search.pas \
	userland/apps/checkers/Checkers.Game.pas userland/apps/blackjack/Blackjack.Hands.pas \
	userland/apps/blackjack/Blackjack.Shoe.pas userland/apps/blackjack/Blackjack.Round.pas

$(GAMES_TEST): $(GAMES_TEST_SOURCES)
	@mkdir -p build/tools/games-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/GamesTest -Fuuserland/lib/cards -Fuuserland/apps/solitaire \
		-Fuuserland/apps/checkers -Fuuserland/apps/blackjack -FUbuild/tools/games-test-units -o$@ \
		tools/GamesTest/GamesTest.pas

games-test: $(GAMES_TEST)
	@$(GAMES_TEST) > build/tools/games-test.out || \
		{ grep FAIL build/tools/games-test.out; echo "GAMES TEST FAILED (build/tools/games-test.out)"; exit 1; }
	@echo "GAMES TEST PASSED: $$(tail -n 1 build/tools/games-test.out | cut -d ' ' -f 2-)"

# The Minecraft launcher's plain parts (rules, version files, asset
# indexes, the Java command line, the sign-in's requests and answers)
# build for the host too, and are checked there against sample answers
# written for the test (tools/McLauncherTest/samples).
MCLAUNCHER_TEST := build/tools/McLauncherTest
MCLAUNCHER_TEST_SOURCES := tools/McLauncherTest/McLauncherTest.pas $(wildcard tools/McLauncherTest/samples/*.json) \
	userland/apps/mclauncher/McLauncher.Rules.pas userland/apps/mclauncher/McLauncher.Paths.pas \
	userland/apps/mclauncher/McLauncher.Versions.pas userland/apps/mclauncher/McLauncher.Assets.pas \
	userland/apps/mclauncher/McLauncher.Arguments.pas userland/apps/mclauncher/McLauncher.Accounts.pas \
	$(wildcard userland/lib/json/*.pas) userland/lib/http/Url.FormEncoding.pas userland/lib/http/Url.PercentEncoding.pas

$(MCLAUNCHER_TEST): $(MCLAUNCHER_TEST_SOURCES)
	@mkdir -p build/tools/mclauncher-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/McLauncherTest -Fuuserland/apps/mclauncher -Fuuserland/lib/json \
		-Fuuserland/lib/http -FUbuild/tools/mclauncher-test-units -o$@ tools/McLauncherTest/McLauncherTest.pas

mclauncher-test: $(MCLAUNCHER_TEST)
	@$(MCLAUNCHER_TEST) tools/McLauncherTest/samples > build/tools/mclauncher-test.out || \
		{ grep FAIL build/tools/mclauncher-test.out; echo "MCLAUNCHER TEST FAILED (build/tools/mclauncher-test.out)"; exit 1; }
	@echo "MCLAUNCHER TEST PASSED: $$(tail -n 1 build/tools/mclauncher-test.out | cut -d ' ' -f 2-)"

# The date and number logic behind libcontrols' calendar, date and time
# picker and numeric up/down box (and where the calendar's parts go)
# builds for the host too, and is checked there.
DATE_CONTROLS_TEST := build/tools/DateControlsTest
DATE_CONTROLS_TEST_SOURCES := tools/DateControlsTest/DateControlsTest.pas \
	userland/lib/controls/Controls.CalendarDates.pas userland/lib/controls/Controls.CalendarLayout.pas \
	userland/lib/controls/Controls.DateFormats.pas userland/lib/controls/Controls.NumericValues.pas \
	userland/lib/drawing/Drawing.Rectangles.pas

$(DATE_CONTROLS_TEST): $(DATE_CONTROLS_TEST_SOURCES)
	@mkdir -p build/tools/date-controls-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/DateControlsTest -Fuuserland/lib/controls -Fuuserland/lib/drawing \
		-FUbuild/tools/date-controls-test-units -o$@ tools/DateControlsTest/DateControlsTest.pas

date-controls-test: $(DATE_CONTROLS_TEST)
	@$(DATE_CONTROLS_TEST) > build/tools/date-controls-test.out || \
		{ grep FAIL build/tools/date-controls-test.out; echo "DATE CONTROLS TEST FAILED (build/tools/date-controls-test.out)"; exit 1; }
	@echo "DATE CONTROLS TEST PASSED: $$(tail -n 1 build/tools/date-controls-test.out | cut -d ' ' -f 2-)"

# The system library's time zone database (Sys.ZoneRules reading
# tzdata.zi, Sys.ZoneTransitions working out a zone's changes, the
# built-in table of Sys.ZoneFallback) builds for the host too, and is
# checked there against every zone and link zic compiled on the build
# machine (TIME_ZONE_SOURCE, its TZif files) from 1800 to 2037, and
# past that against known dates; then a battery backed clock in local
# time (Sys.HardwareClockZone) across daylight saving's changes.
TIME_ZONE_TEST := build/tools/TimeZoneTest
TIME_ZONE_TEST_SOURCES := tools/TimeZoneTest/TimeZoneTest.pas shared/Runtime.Time.pas \
	userland/lib/system/Sys.ZoneRules.pas userland/lib/system/Sys.ZoneTransitions.pas \
	userland/lib/system/Sys.ZoneFallback.pas userland/lib/system/Sys.HardwareClockZone.pas

$(TIME_ZONE_TEST): $(TIME_ZONE_TEST_SOURCES)
	@mkdir -p build/tools/time-zone-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/TimeZoneTest -Fuuserland/lib/system -Fushared \
		-FUbuild/tools/time-zone-test-units -o$@ tools/TimeZoneTest/TimeZoneTest.pas

time-zone-test: $(TIME_ZONE_TEST)
	@$(TIME_ZONE_TEST) $(TIME_ZONE_SOURCE) > build/tools/time-zone-test.out || \
		{ grep FAIL build/tools/time-zone-test.out; echo "TIME ZONE TEST FAILED (build/tools/time-zone-test.out)"; exit 1; }
	@echo "TIME ZONE TEST PASSED: $$(tail -n 1 build/tools/time-zone-test.out | cut -d ' ' -f 2-)"

# The plain logic behind libcontrols' tab strip, breadcrumb bar, command
# bar and progress dialog (where their parts go, transfer rates and
# their texts) builds for the host too, and is checked there.
NAVIGATION_CONTROLS_TEST := build/tools/NavigationControlsTest
NAVIGATION_CONTROLS_TEST_SOURCES := tools/NavigationControlsTest/NavigationControlsTest.pas \
	userland/lib/controls/Controls.TransferRates.pas userland/lib/controls/Controls.TabStripLayout.pas \
	userland/lib/controls/Controls.BreadcrumbLayout.pas userland/lib/controls/Controls.CommandLayout.pas

$(NAVIGATION_CONTROLS_TEST): $(NAVIGATION_CONTROLS_TEST_SOURCES)
	@mkdir -p build/tools/navigation-controls-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/NavigationControlsTest -Fuuserland/lib/controls \
		-FUbuild/tools/navigation-controls-test-units -o$@ tools/NavigationControlsTest/NavigationControlsTest.pas

navigation-controls-test: $(NAVIGATION_CONTROLS_TEST)
	@$(NAVIGATION_CONTROLS_TEST) > build/tools/navigation-controls-test.out || \
		{ grep FAIL build/tools/navigation-controls-test.out; echo "NAVIGATION CONTROLS TEST FAILED (build/tools/navigation-controls-test.out)"; exit 1; }
	@echo "NAVIGATION CONTROLS TEST PASSED: $$(tail -n 1 build/tools/navigation-controls-test.out | cut -d ' ' -f 2-)"

# The settings library (libconfiguration) but for its files builds for
# the host too, and is checked there over a storage in memory.
SETTINGS_TEST := build/tools/SettingsTest
SETTINGS_TEST_SOURCES := $(wildcard tools/SettingsTest/*.pas) shared/Abi.SystemCalls.pas shared/Abi.SystemCalls.inc \
	shared/Abi.Networking.inc shared/Abi.EventDescriptors.inc shared/Abi.SerialPorts.inc shared/Abi.HardwareData.inc shared/Runtime.Memory.pas shared/Runtime.Text.pas \
	userland/lib/system/Sys.InternetAddresses.pas \
	$(filter-out %/Configuration.FileStorage.pas %/Configuration.Locations.pas %/Configuration.Contents.pas \
		%/Configuration.NetworkStatus.pas, $(wildcard userland/lib/configuration/*.pas))

$(SETTINGS_TEST): $(SETTINGS_TEST_SOURCES)
	@mkdir -p build/tools/settings-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/SettingsTest -Fuuserland/lib/configuration -Fuuserland/lib/system \
		-Fushared -Fishared -FUbuild/tools/settings-test-units -o$@ tools/SettingsTest/SettingsTest.pas

settings-test: $(SETTINGS_TEST)
	@$(SETTINGS_TEST) > build/tools/settings-test.out || \
		{ grep -A2 FAIL build/tools/settings-test.out; echo "SETTINGS TEST FAILED (build/tools/settings-test.out)"; exit 1; }
	@echo "SETTINGS TEST PASSED: $$(tail -n 1 build/tools/settings-test.out | cut -d ' ' -f 2-)"

# The log's records, filters, journals (segments, indexes, rotation,
# retention, torn and damaged frames) and export build for the host too,
# and are checked there (tools/LoggingTest).
LOGGING_TEST := build/tools/LoggingTest
LOGGING_TEST_SOURCES := tools/LoggingTest/LoggingTest.pas userland/lib/system/Sys.LogRecords.pas \
	userland/lib/system/Sys.LogEncoding.pas userland/lib/cryptography/Crypto.Checksums.pas \
	$(filter-out %/Logging.Client.pas %/Logging.Contents.pas %/Logging.TimeRanges.pas, $(wildcard userland/lib/logging/*.pas)) \
	$(wildcard userland/lib/json/*.pas)

$(LOGGING_TEST): $(LOGGING_TEST_SOURCES)
	@mkdir -p build/tools/logging-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/LoggingTest -Fuuserland/lib/logging -Fuuserland/lib/json \
		-Fuuserland/lib/cryptography -FUbuild/tools/logging-test-units -o$@ tools/LoggingTest/LoggingTest.pas \
		-Fuuserland/lib/system

logging-test: $(LOGGING_TEST)
	@$(LOGGING_TEST) build/tools/logging-test-work > build/tools/logging-test.out || \
		{ grep -A2 FAIL build/tools/logging-test.out; echo "LOGGING TEST FAILED (build/tools/logging-test.out)"; exit 1; }
	@echo "LOGGING TEST PASSED: $$(tail -n 1 build/tools/logging-test.out | cut -d ' ' -f 2-)"

# The plain logic of the desktop shell's taskbar (grouping and laying out
# buttons, its place, options and settings, arranging windows, programs'
# menus, the wallpaper's placement, settings and slideshow) and of the
# display server's window management (virtual desktops, snapping,
# shaking) builds for the host too, and is checked there; the
# settings in memory as the settings test keeps them.
SHELL_TEST := build/tools/ShellTest
SHELL_TEST_SOURCES := $(wildcard tools/ShellTest/*.pas) tools/SettingsTest/SettingsTest.MemoryStorage.pas \
	userland/system/displayserver/Server.DesktopRules.pas userland/system/displayserver/Server.SnapGeometry.pas \
	userland/system/displayserver/Server.ShakeDetector.pas userland/system/desktop/Desktop.TaskbarOptions.pas \
	userland/system/desktop/Desktop.TaskGroups.pas userland/system/desktop/Desktop.TaskLayout.pas \
	userland/system/desktop/Desktop.TaskbarGeometry.pas userland/system/desktop/Desktop.TaskbarMetrics.pas \
	userland/system/desktop/Desktop.WindowArrangement.pas \
	userland/system/desktop/Desktop.TaskbarOptionStore.pas userland/system/desktop/Desktop.ProgramMenuRows.pas \
	userland/system/desktop/Desktop.DesktopItems.pas userland/system/desktop/Desktop.IconArrangement.pas \
	userland/system/desktop/Desktop.DropRules.pas userland/lib/controls/Controls.NaturalOrder.pas \
	userland/lib/controls/Controls.DragData.pas userland/lib/controls/Controls.FileNames.pas \
	userland/system/desktop/Desktop.WallpaperPlacement.pas userland/system/desktop/Desktop.Slideshow.pas \
	userland/system/desktop/Desktop.StartMenuOptions.pas userland/system/desktop/Desktop.StartMenuOptionStore.pas \
	userland/system/desktop/Desktop.ProgramUsage.pas userland/system/desktop/Desktop.StartPins.pas \
	userland/system/desktop/Desktop.ProgramTree.pas userland/system/desktop/Desktop.StartSearchModel.pas \
	userland/system/desktop/Desktop.RecentItemLists.pas \
	userland/lib/image/Image.FolderPictures.pas userland/lib/drawing/Drawing.Rectangles.pas $(SETTINGS_TEST_SOURCES)

$(SHELL_TEST): $(SHELL_TEST_SOURCES)
	@mkdir -p build/tools/shell-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/ShellTest -Futools/SettingsTest -Fuuserland/system/displayserver \
		-Fuuserland/system/desktop -Fuuserland/lib/drawing -Fuuserland/lib/configuration -Fuuserland/lib/system \
		-Fuuserland/lib/image -Fuuserland/lib/controls -Fushared -Fishared -FUbuild/tools/shell-test-units -o$@ tools/ShellTest/ShellTest.pas

shell-test: $(SHELL_TEST)
	@$(SHELL_TEST) > build/tools/shell-test.out || \
		{ grep -A1 FAIL build/tools/shell-test.out; echo "SHELL TEST FAILED (build/tools/shell-test.out)"; exit 1; }
	@echo "SHELL TEST PASSED: $$(tail -n 1 build/tools/shell-test.out | cut -d ' ' -f 3-)"

# libcryptography's algorithms for TLS (all but Crypto.Random, which needs
# the kernel: the host's comes from tools/TlsTest) build for the host too,
# and are checked there against published known answers.
CRYPTO_TEST := build/tools/CryptoTest
CRYPTO_TEST_SOURCES := $(wildcard tools/CryptoTest/*.pas) tools/CryptoTest/CryptoTest.RsaVectors.inc \
	tools/TlsTest/Crypto.Random.pas \
	$(filter-out %/Crypto.Random.pas %/Crypto.Contents.pas %/Crypto.MlKemRandom.pas,$(wildcard userland/lib/cryptography/*.pas))
# ECDH and P-521 answers from Python's cryptography (OpenSSL).
CRYPTO_CURVE_VECTORS := build/tools/crypto-test-units/CryptoTest.CurveVectors.inc

$(CRYPTO_CURVE_VECTORS): tools/CryptoTest/make-curve-vectors.py
	@mkdir -p build/tools/crypto-test-units
	python3 -I tools/CryptoTest/make-curve-vectors.py > $@.tmp
	@mv $@.tmp $@

# SHA-3 and ML-KEM-768 answers from Python's hashlib and cryptography.
CRYPTO_POST_QUANTUM_VECTORS := build/tools/crypto-test-units/CryptoTest.PostQuantumVectors.inc

$(CRYPTO_POST_QUANTUM_VECTORS): tools/CryptoTest/make-post-quantum-vectors.py
	@mkdir -p build/tools/crypto-test-units
	@python3 -I -c 'from cryptography.hazmat.primitives.asymmetric import mlkem' 2>/dev/null || { echo "Python 3 with the cryptography package (with ML-KEM) is needed for the crypto test's vectors"; exit 1; }
	python3 -I tools/CryptoTest/make-post-quantum-vectors.py > $@.tmp
	@mv $@.tmp $@

$(CRYPTO_TEST): $(CRYPTO_TEST_SOURCES) $(CRYPTO_POST_QUANTUM_VECTORS) $(CRYPTO_CURVE_VECTORS)
	@mkdir -p build/tools/crypto-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/CryptoTest -Futools/TlsTest -Fuuserland/lib/cryptography -Fushared -Fishared \
		-Fibuild/tools/crypto-test-units -FUbuild/tools/crypto-test-units -o$@ tools/CryptoTest/CryptoTest.pas

crypto-test: $(CRYPTO_TEST)
	@$(CRYPTO_TEST) > build/tools/crypto-test.out || \
		{ grep -A2 FAIL build/tools/crypto-test.out; echo "CRYPTO TEST FAILED (build/tools/crypto-test.out)"; exit 1; }
	@echo "CRYPTO TEST PASSED: $$(tail -n 1 build/tools/crypto-test.out | cut -d ' ' -f 3-)"

# libcss builds for the host too and is checked there: tokenizer cases,
# round trips, selector matching through a test adapter, the cascade,
# computed values, media queries, shorthands, colors (the answers made by
# Python), and memory and sharing on a synthetic page.
CSS_TEST := build/tools/CssTest
CSS_TEST_UNITS := build/tools/css-test-units
CSS_COLOR_VECTORS := $(CSS_TEST_UNITS)/CssTest.ColorVectors.inc
CSS_TEST_SOURCES := $(wildcard tools/CssTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Css.Contents.pas,$(wildcard userland/lib/css/*.pas))

$(CSS_COLOR_VECTORS): tools/CssTest/make-color-vectors.py
	@mkdir -p $(CSS_TEST_UNITS)
	python3 -I tools/CssTest/make-color-vectors.py > $@.tmp
	@mv $@.tmp $@

$(CSS_TEST): $(CSS_TEST_SOURCES) $(CSS_COLOR_VECTORS)
	@mkdir -p $(CSS_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/CssTest -Futools/CryptoTest -Fuuserland/lib/css \
		-Fi$(CSS_TEST_UNITS) -FU$(CSS_TEST_UNITS) -o$@ tools/CssTest/CssTest.pas

css-test: $(CSS_TEST)
	@$(CSS_TEST) > build/tools/css-test.out || \
		{ grep -A2 FAIL build/tools/css-test.out; echo "CSS TEST FAILED (build/tools/css-test.out)"; exit 1; }
	@grep -a '^info' build/tools/css-test.out | sed 's/^info /  /'
	@echo "CSS TEST PASSED: $$(tail -n 1 build/tools/css-test.out | cut -d ' ' -f 3-)"

# libdevices builds for the host too (with stand-ins for the two system
# units the hardware report's decoders name) and is checked there: a
# made-up machine recorded as the kernel's hardware data (written into
# build/tools/devices-test-scratch, each run over the last), and the
# Framework 16's kernel log (its PCI, USB and I2C lines).
DEVICES_TEST := build/tools/DevicesTest
DEVICES_TEST_UNITS := build/tools/devices-test-units
DEVICES_TEST_SOURCES := $(wildcard tools/DevicesTest/*.pas tools/DevicesTest/stubs/*.pas) tools/CryptoTest/TestChecks.pas \
	$(wildcard userland/lib/devices/*.pas) $(filter-out %/Json.Contents.pas,$(wildcard userland/lib/json/*.pas)) \
	shared/Abi.SystemCalls.pas $(wildcard shared/Abi.*.inc) $(wildcard shared/Pending*.inc)

$(DEVICES_TEST): $(DEVICES_TEST_SOURCES)
	@mkdir -p $(DEVICES_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/DevicesTest -Futools/DevicesTest/stubs -Futools/CryptoTest \
		-Fuuserland/lib/devices -Fuuserland/lib/json -Fushared -Fishared -Fuuserland/lib/system -FU$(DEVICES_TEST_UNITS) -o$@ \
		tools/DevicesTest/DevicesTest.pas

devices-test: $(DEVICES_TEST)
	@$(DEVICES_TEST) tools/DevicesTest/fixtures build/tools/devices-test-scratch > build/tools/devices-test.out || \
		{ grep -A2 FAIL build/tools/devices-test.out; echo "DEVICES TEST FAILED (build/tools/devices-test.out)"; exit 1; }
	@echo "DEVICES TEST PASSED: $$(tail -n 1 build/tools/devices-test.out | cut -d ' ' -f 2-)"

# libjson builds for the host too and is checked there: the parser, its
# options and limits (a million levels deep without recursion), the
# document model, the writer, numbers, the pull reader and the push
# parser, damaged documents, JSON Pointer, Patch and Merge Patch, RTTI
# mapping. nst/JSONTestSuite's test_parsing files and the json-patch
# tests are run when they have been downloaded (into JSON_TEST_SUITE and
# JSON_PATCH_TESTS; never part of the tree), and skipped otherwise.
JSON_TEST := build/tools/JsonTest
JSON_TEST_UNITS := build/tools/json-test-units
JSON_TEST_SUITE ?= $(HOME)/Downloads/sources/JSONTestSuite/test_parsing
JSON_PATCH_TESTS ?= $(HOME)/Downloads/sources/json-patch-tests
JSON_TEST_SOURCES := $(wildcard tools/JsonTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Json.Contents.pas,$(wildcard userland/lib/json/*.pas))

$(JSON_TEST): $(JSON_TEST_SOURCES)
	@mkdir -p $(JSON_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/JsonTest -Futools/CryptoTest -Fuuserland/lib/json \
		-FU$(JSON_TEST_UNITS) -o$@ tools/JsonTest/JsonTest.pas

json-test: $(JSON_TEST)
	@$(JSON_TEST) $(JSON_TEST_SUITE) $(JSON_PATCH_TESTS) > build/tools/json-test.out || \
		{ grep -A2 FAIL build/tools/json-test.out; echo "JSON TEST FAILED (build/tools/json-test.out)"; exit 1; }
	@grep -a '^info' build/tools/json-test.out | grep -v 'JSONTestSuite i_' | sed 's/^info /  /'
	@echo "JSON TEST PASSED: $$(tail -n 1 build/tools/json-test.out | cut -d ' ' -f 3-)"

# libwasm on the host: small modules written in the text format (encoded by
# the spec runner's encoder in tools/WasmSpecTest) for every feature area,
# the embedder interface, and the interpreter's speed. WASM_SAMPLE may name
# a module built by a real toolchain to instantiate with stub imports.
WASM_TEST := build/tools/WasmTest
WASM_TEST_UNITS := build/tools/wasm-test-units
WASM_SAMPLE ?=
WASM_SOURCES := $(wildcard userland/lib/wasm/*.pas) $(wildcard userland/lib/wasm/*.inc)

$(WASM_TEST): $(wildcard tools/WasmTest/*.pas) $(wildcard tools/WasmSpecTest/*.pas) tools/CryptoTest/TestChecks.pas \
		$(WASM_SOURCES)
	@mkdir -p $(WASM_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/WasmTest -Futools/WasmSpecTest -Futools/CryptoTest -Fuuserland/lib/wasm \
		-Fiuserland/lib/wasm -FU$(WASM_TEST_UNITS) -o$@ tools/WasmTest/WasmTest.pas

wasm-test: $(WASM_TEST)
	@$(WASM_TEST) $(WASM_SAMPLE) > build/tools/wasm-test.out || \
		{ grep -A2 FAIL build/tools/wasm-test.out; echo "WASM TEST FAILED (build/tools/wasm-test.out)"; exit 1; }
	@grep -a '^info\|^perf' build/tools/wasm-test.out | sed 's/^info /  /'
	@echo "WASM TEST PASSED: $$(tail -n 1 build/tools/wasm-test.out | cut -d ' ' -f 3-)"

# The WebAssembly spec test suite (release 2.0, test/core and test/core/simd)
# against libwasm: tools/WasmSpecTest parses the .wast scripts (text format
# modules, assertions) and runs them. The suite is downloaded, never
# committed: git clone --branch wg-2.0 https://github.com/WebAssembly/spec
# into ~/Downloads/sources/wasm-spec.
WASM_SPEC_TEST := build/tools/WasmSpecTest
WASM_SPEC_TEST_UNITS := build/tools/wasm-spec-test-units
WASM_SPEC_DIRECTORY ?= $(HOME)/Downloads/sources/wasm-spec/test/core

$(WASM_SPEC_TEST): $(wildcard tools/WasmSpecTest/*.pas) $(WASM_SOURCES)
	@mkdir -p $(WASM_SPEC_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/WasmSpecTest -Fuuserland/lib/wasm -Fiuserland/lib/wasm \
		-FU$(WASM_SPEC_TEST_UNITS) -o$@ tools/WasmSpecTest/WasmSpecTest.pas

wasm-spec-test: $(WASM_SPEC_TEST)
	@test -d $(WASM_SPEC_DIRECTORY) || { echo "no spec tests in $(WASM_SPEC_DIRECTORY)"; exit 1; }
	@$(WASM_SPEC_TEST) --features=2.0 $(WASM_SPEC_DIRECTORY) > build/tools/wasm-spec-test.out || \
		{ grep -v ' 0 failed' build/tools/wasm-spec-test.out; echo "WASM SPEC TEST FAILED (build/tools/wasm-spec-test.out)"; exit 1; }
	@echo "WASM SPEC TEST PASSED: $$(tail -n 1 build/tools/wasm-spec-test.out)"

# The 3.0 suite (wg-3.0 tag of the same repository: test/core with its
# feature subdirectories, and test/legacy/exceptions), downloaded into
# ~/Downloads/sources/wasm-spec-3.0.
WASM_SPEC3_DIRECTORY ?= $(HOME)/Downloads/sources/wasm-spec-3.0/test

wasm-spec-test-3: $(WASM_SPEC_TEST)
	@test -d $(WASM_SPEC3_DIRECTORY)/core || { echo "no spec tests in $(WASM_SPEC3_DIRECTORY)"; exit 1; }
	@$(WASM_SPEC_TEST) $(WASM_SPEC3_DIRECTORY)/core $(WASM_SPEC3_DIRECTORY)/legacy/exceptions \
		> build/tools/wasm-spec-test-3.out || \
		{ grep -v ' 0 failed' build/tools/wasm-spec-test-3.out; echo "WASM SPEC TEST 3.0 FAILED (build/tools/wasm-spec-test-3.out)"; exit 1; }
	@echo "WASM SPEC TEST 3.0 PASSED: $$(tail -n 1 build/tools/wasm-spec-test-3.out)"

# libsvg on the host (with libcss, libdrawing, libfont and libimage): small
# SVG documents drawn and their pixels probed where each feature decides
# the colour, with DejaVu Sans from userland/data/fonts for text. SvgTest FONTS
# IN.svg OUT.png W H draws a file, for looking at.
SVG_TEST := build/tools/SvgTest
SVG_TEST_UNITS := build/tools/svg-test-units
SVG_TEST_SOURCES := tools/SvgTest/SvgTest.pas tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Svg.Contents.pas,$(wildcard userland/lib/svg/*.pas)) $(wildcard userland/lib/css/*.pas) \
	$(wildcard userland/lib/drawing/*.pas) $(wildcard userland/lib/font/*.pas) $(wildcard userland/lib/image/*.pas) \
	$(wildcard userland/lib/compression/*.pas)

$(SVG_TEST): $(SVG_TEST_SOURCES)
	@mkdir -p $(SVG_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/SvgTest -Futools/CryptoTest -Fuuserland/lib/svg -Fuuserland/lib/css \
		-Fuuserland/lib/font -Fuuserland/lib/drawing -Fuuserland/lib/image -Fuuserland/lib/compression \
		-FU$(SVG_TEST_UNITS) -o$@ tools/SvgTest/SvgTest.pas

svg-test: $(SVG_TEST)
	@$(SVG_TEST) userland/data/fonts > build/tools/svg-test.out || \
		{ grep FAIL build/tools/svg-test.out; echo "SVG TEST FAILED (build/tools/svg-test.out)"; exit 1; }
	@echo "SVG TEST PASSED: $$(tail -n 1 build/tools/svg-test.out | cut -d ' ' -f 3-)"

# libpdf on the host: the generated files in tools/PdfTest (parser, repair,
# filters, encryption, fonts, JBIG2, JPX, images, shadings, rendering, text)
# and fuzzing. The digest and cipher units are built first without range
# checks (their arithmetic wraps on purpose). PdfTest render FILE PAGE DPI
# OUT.ppm draws a page; scripts/compare-pdf-rendering.py scores it against
# pdftoppm.
PDF_TEST := build/tools/PdfTest
PDF_TEST_UNITS := build/tools/pdf-test-units
PDF_TEST_SOURCES := $(wildcard tools/PdfTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Pdf.Contents.pas,$(wildcard userland/lib/pdf/*.pas)) $(wildcard userland/lib/pdf/*.inc) \
	$(wildcard userland/lib/drawing/*.pas) $(wildcard userland/lib/font/*.pas) $(wildcard userland/lib/image/*.pas) \
	$(wildcard userland/lib/compression/*.pas) $(wildcard userland/lib/cryptography/*.pas)

$(PDF_TEST): $(PDF_TEST_SOURCES)
	@mkdir -p $(PDF_TEST_UNITS)
	@for unit in Crypto.Digests Crypto.Aes Crypto.Rc4; do \
		$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Fuuserland/lib/cryptography -Fushared -Fishared -FU$(PDF_TEST_UNITS) \
			userland/lib/cryptography/$$unit.pas > /dev/null || exit 1; done
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/PdfTest -Futools/CryptoTest -Fuuserland/lib/pdf -Fuuserland/lib/compression \
		-Fuuserland/lib/cryptography -Fuuserland/lib/image -Fuuserland/lib/font -Fuuserland/lib/drawing \
		-Fushared -Fishared -FU$(PDF_TEST_UNITS) -o$@ tools/PdfTest/PdfTest.pas

# The predefined CMaps are compiled for it from the same sources as the
# system disk's (CMAP_SOURCES in userland/userland.mk), and every one is
# compared with its text.
PDF_TEST_CMAPS := build/tools/pdf-test-cmaps

pdf-test: $(PDF_TEST) $(CMAP_COMPILER)
	@rm -rf $(PDF_TEST_CMAPS)
	$(if $(CMAP_SOURCES),@$(CMAP_COMPILER) $(PDF_TEST_CMAPS) $(CMAP_SOURCES) > /dev/null)
	@PDF_TEST_COMPILED_CMAPS=$(PDF_TEST_CMAPS) PDF_TEST_CMAP_SOURCES="$(CMAP_TEXT_SOURCES)" \
		$(PDF_TEST) tools/PdfTest/ userland/data/fonts > build/tools/pdf-test.out 2>&1 || \
		{ grep FAIL build/tools/pdf-test.out; echo "PDF TEST FAILED (build/tools/pdf-test.out)"; exit 1; }
	@echo "PDF TEST PASSED: $$(tail -n 1 build/tools/pdf-test.out | cut -d ' ' -f 3-)"

# libxml on the host (with range checks): the parsing interfaces, the
# DOM, the writer, encodings, DTDs, limits, Canonical XML (the C14N
# recommendation's examples, compared with libxml2's output kept in
# tools/XmlTest/c14n) and XPath; then the W3C XML conformance suite
# (xmlconf) when it is downloaded, its pass rates printed and its
# failures compared with tools/XmlTest/xmlconf-expectations.txt.
XML_TEST := build/tools/XmlTest
XML_TEST_UNITS := build/tools/xml-test-units
XMLCONF_DIRECTORY ?= $(HOME)/Downloads/sources/xmlconf/xmlconf
XML_TEST_SOURCES := $(wildcard tools/XmlTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Xml.Contents.pas,$(wildcard userland/lib/xml/*.pas))

$(XML_TEST): $(XML_TEST_SOURCES)
	@mkdir -p $(XML_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/XmlTest -Futools/CryptoTest -Fuuserland/lib/xml \
		-FU$(XML_TEST_UNITS) -o$@ tools/XmlTest/XmlTest.pas

xml-test: $(XML_TEST)
	@$(XML_TEST) $(XMLCONF_DIRECTORY) tools/XmlTest/xmlconf-expectations.txt > build/tools/xml-test.out || \
		{ grep -A2 FAIL build/tools/xml-test.out; echo "XML TEST FAILED (build/tools/xml-test.out)"; exit 1; }
	@grep -a '^xmlconf\|^skip' build/tools/xml-test.out | sed 's/^/  /'
	@echo "XML TEST PASSED: $$(tail -n 1 build/tools/xml-test.out | cut -d ' ' -f 3-)"

xml-test-expectations: $(XML_TEST)
	$(XML_TEST) --write-expectations $(XMLCONF_DIRECTORY) tools/XmlTest/xmlconf-expectations.txt

# libcompression builds for the host too, and is checked there against
# zlib's own output (made by Python's zlib when the test is built); what
# it compresses is then decompressed by Python's zlib and gzip. Its brotli
# and zstd decoders are checked over fixtures make-fixtures.py makes with
# the host's brotli and zstd programs.
COMPRESSION_TEST := build/tools/CompressionTest
COMPRESSION_TEST_UNITS := build/tools/compression-test-units
COMPRESSION_VECTORS := $(COMPRESSION_TEST_UNITS)/CompressionTest.Vectors.inc
COMPRESSION_SAMPLES := build/tools/compression-samples
COMPRESSION_FIXTURES := build/tools/compression-fixtures
COMPRESSION_TEST_SOURCES := $(wildcard tools/CompressionTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Compression.Contents.pas,$(wildcard userland/lib/compression/*.pas)) \
	$(wildcard userland/lib/compression/*.inc)

$(COMPRESSION_FIXTURES)/manifest.txt: tools/CompressionTest/make-fixtures.py
	python3 -I $< $(COMPRESSION_FIXTURES)

$(COMPRESSION_VECTORS): tools/CompressionTest/make-vectors.py
	@mkdir -p $(COMPRESSION_TEST_UNITS)
	python3 tools/CompressionTest/make-vectors.py > $@.tmp
	@mv $@.tmp $@

$(COMPRESSION_TEST): $(COMPRESSION_TEST_SOURCES) $(COMPRESSION_VECTORS)
	@mkdir -p $(COMPRESSION_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/CompressionTest -Futools/CryptoTest -Fuuserland/lib/compression \
		-Fi$(COMPRESSION_TEST_UNITS) -FU$(COMPRESSION_TEST_UNITS) -o$@ tools/CompressionTest/CompressionTest.pas

compression-test: $(COMPRESSION_TEST) $(COMPRESSION_FIXTURES)/manifest.txt
	@mkdir -p $(COMPRESSION_SAMPLES)
	@$(COMPRESSION_TEST) $(COMPRESSION_SAMPLES) $(COMPRESSION_FIXTURES) > build/tools/compression-test.out || \
		{ grep -A2 FAIL build/tools/compression-test.out; echo "COMPRESSION TEST FAILED (build/tools/compression-test.out)"; exit 1; }
	@python3 tools/CompressionTest/check-with-zlib.py $(COMPRESSION_SAMPLES) > build/tools/compression-zlib.out || \
		{ cat build/tools/compression-zlib.out; echo "COMPRESSION TEST FAILED (zlib refuses what it compressed)"; exit 1; }
	@echo "COMPRESSION TEST PASSED: $$(tail -n 1 build/tools/compression-test.out | cut -d ' ' -f 3-)"

# libav1 builds for the host too, and decodes the streams make-fixtures.py
# makes with the host's AV1 encoders (aomenc with each coding tool and
# format, SvtAv1EncApp, rav1e through ffmpeg): every frame must equal
# what libaom's reference decoder (aomdec) gives, sample for sample, on
# one thread and with tiles on four; damaged copies of them must be
# decoded or refused, nothing worse. The test also lists which coding
# tools the streams exercised (build/tools/av1-test.out). Its units are
# built from scratch each time (the library's units refer to each other
# in both directions, which incremental builds can get wrong).
AV1_TEST := build/tools/Av1Test
AV1_TEST_UNITS := build/tools/av1-test-units
AV1_FIXTURES := build/tools/av1-fixtures
AV1_TEST_SOURCES := $(wildcard tools/Av1Test/*.pas) $(filter-out %/Av1.Contents.pas,$(wildcard userland/lib/av1/*.pas)) \
	$(wildcard userland/lib/av1/*.inc) $(filter-out %/Media.Contents.pas,$(wildcard userland/lib/media/*.pas))

$(AV1_FIXTURES)/manifest.txt: tools/Av1Test/make-fixtures.py
	@for tool in ffmpeg aomenc aomdec; do command -v $$tool > /dev/null || \
		{ echo "$$tool is needed for the AV1 test's streams (ffmpeg, aom)"; exit 1; }; done
	python3 -I $< $(AV1_FIXTURES)

$(AV1_TEST): $(AV1_TEST_SOURCES)
	@rm -rf $(AV1_TEST_UNITS)
	@mkdir -p $(AV1_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -dAV1_TOOL_STATISTICS -Futools/Av1Test -Fuuserland/lib/av1 -Fiuserland/lib/av1 \
		-Fuuserland/lib/media -Fiuserland/lib/media		-FU$(AV1_TEST_UNITS) -o$@ tools/Av1Test/Av1Test.pas

av1-test: $(AV1_TEST) $(AV1_FIXTURES)/manifest.txt
	@$(AV1_TEST) $(AV1_FIXTURES) > build/tools/av1-test.out || \
		{ grep FAIL build/tools/av1-test.out; echo "AV1 TEST FAILED (build/tools/av1-test.out)"; exit 1; }
	@$(AV1_TEST) $(AV1_FIXTURES) --threads 4 > build/tools/av1-test-threads.out || \
		{ grep FAIL build/tools/av1-test-threads.out; echo "AV1 TEST FAILED with threads (build/tools/av1-test-threads.out)"; exit 1; }
	@$(AV1_TEST) $(AV1_FIXTURES) --fuzz 4 > build/tools/av1-test-fuzz.out || \
		{ grep FAIL build/tools/av1-test-fuzz.out; echo "AV1 TEST FAILED on damaged streams (build/tools/av1-test-fuzz.out)"; exit 1; }
	@echo "AV1 TEST PASSED: $$(tail -n 1 build/tools/av1-test.out)"

# libarchive builds for the host too (over libcompression): it reads the
# zip and tar files make-fixtures.py makes with Python's zipfile and
# tarfile, and the zips it writes are checked by check-written.py with
# Python's zipfile.
ARCHIVE_TEST := build/tools/ArchiveTest
ARCHIVE_TEST_UNITS := build/tools/archive-test-units
ARCHIVE_FIXTURES := build/tools/archive-fixtures
ARCHIVE_SAMPLES := build/tools/archive-samples
ARCHIVE_TEST_SOURCES := $(wildcard tools/ArchiveTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Archive.Contents.pas,$(wildcard userland/lib/archive/*.pas)) \
	$(filter-out %/Compression.Contents.pas,$(wildcard userland/lib/compression/*.pas)) \
	$(wildcard userland/lib/compression/*.inc)

$(ARCHIVE_FIXTURES)/manifest.txt: tools/ArchiveTest/make-fixtures.py
	python3 -I $< $(ARCHIVE_FIXTURES)

$(ARCHIVE_TEST): $(ARCHIVE_TEST_SOURCES)
	@mkdir -p $(ARCHIVE_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/ArchiveTest -Futools/CryptoTest -Fuuserland/lib/archive \
		-Fuuserland/lib/compression -FU$(ARCHIVE_TEST_UNITS) -o$@ tools/ArchiveTest/ArchiveTest.pas

archive-test: $(ARCHIVE_TEST) $(ARCHIVE_FIXTURES)/manifest.txt
	@$(ARCHIVE_TEST) $(ARCHIVE_FIXTURES) $(ARCHIVE_SAMPLES) build/tools/archive-work > build/tools/archive-test.out || \
		{ grep FAIL build/tools/archive-test.out; echo "ARCHIVE TEST FAILED (build/tools/archive-test.out)"; exit 1; }
	@python3 -I tools/ArchiveTest/check-written.py $(ARCHIVE_SAMPLES) > build/tools/archive-written.out || \
		{ cat build/tools/archive-written.out; echo "ARCHIVE TEST FAILED (Python's zipfile disagrees with what was written)"; exit 1; }
	@echo "ARCHIVE TEST PASSED: $$(tail -n 1 build/tools/archive-test.out | cut -d ' ' -f 3-); $$(tail -n 1 build/tools/archive-written.out)"

# libformatting (mkfs) builds for the host: check-images.py has it make
# ext4, FAT and exFAT images of several sizes and checks each with the
# other systems' own tools (e2fsck, fsck.fat, fsck.exfat, debugfs,
# mtools; resize2fs to the bounds it gives), none of them mounted.
FORMATTING_TEST := build/tools/FormattingTest
FORMATTING_TEST_UNITS := build/tools/formatting-test-units
FORMATTING_TEST_SOURCES := tools/FormattingTest/FormattingTest.pas \
	$(filter-out %/Formatting.Contents.pas %/Formatting.DiskTargets.pas,$(wildcard userland/lib/formatting/*.pas)) \
	userland/lib/partitions/Partitions.Sectors.pas userland/lib/partitions/Partitions.FileSystems.pas

$(FORMATTING_TEST): $(FORMATTING_TEST_SOURCES)
	@mkdir -p $(FORMATTING_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O1 $(HOST_TEST_FLAGS) -vew -Fuuserland/lib/formatting -Fuuserland/lib/partitions \
		-FU$(FORMATTING_TEST_UNITS) -o$@ \
		tools/FormattingTest/FormattingTest.pas

formatting-test: $(FORMATTING_TEST)
	@$(FORMATTING_TEST) units > build/tools/formatting-units.out || \
		{ grep FAIL build/tools/formatting-units.out; echo "FORMATTING TEST FAILED (build/tools/formatting-units.out)"; exit 1; }
	@python3 -I tools/FormattingTest/check-images.py $(FORMATTING_TEST) build/tools/formatting-images \
		> build/tools/formatting-test.out || \
		{ cat build/tools/formatting-test.out; echo "FORMATTING TEST FAILED"; exit 1; }
	@echo "FORMATTING TEST PASSED: $$(tail -n 1 build/tools/formatting-test.out)"

# The keyboard layout files of userland/data/keyboard/layouts and their
# tables (Sys.KeyboardLayoutFormat, Sys.KeyboardLayoutTables) on the
# host: every file parses and resolves, chosen keys type what they should
# through a model of the kernel's translation, the parser's refusals.
KEYBOARD_LAYOUT_TEST := build/tools/KeyboardLayoutTest
KEYBOARD_LAYOUT_TEST_UNITS := build/tools/keyboard-layout-units

$(KEYBOARD_LAYOUT_TEST): tools/KeyboardLayoutTest/KeyboardLayoutTest.pas userland/lib/system/Sys.KeyboardLayoutFormat.pas \
		userland/lib/system/Sys.KeyboardLayoutTables.pas userland/lib/system/Sys.KeyboardCompositionData.pas \
		shared/Abi.SystemCalls.pas shared/Abi.SystemCalls.inc shared/Abi.KeyboardLayouts.inc
	@mkdir -p $(KEYBOARD_LAYOUT_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O1 $(HOST_TEST_FLAGS) -vew -Fishared -Fushared -Fuuserland/lib/system -FU$(KEYBOARD_LAYOUT_TEST_UNITS) -o$@ $<


keyboard-layout-test: $(KEYBOARD_LAYOUT_TEST)
	@$(KEYBOARD_LAYOUT_TEST) userland/data/keyboard/layouts > build/tools/keyboard-layout-test.out || \
		{ grep FAIL build/tools/keyboard-layout-test.out; echo "KEYBOARD LAYOUT TEST FAILED"; exit 1; }
	@echo "KEYBOARD LAYOUT TEST PASSED"

# Sys.LoadOptions, the UEFI boot entries bootentries reads and writes,
# on the host.
BOOT_ENTRIES_TEST := build/tools/BootEntriesTest
BOOT_ENTRIES_TEST_UNITS := build/tools/boot-entries-units

$(BOOT_ENTRIES_TEST): tools/BootEntriesTest/BootEntriesTest.pas userland/lib/system/Sys.LoadOptions.pas \
		userland/lib/system/Sys.FirmwareGuids.pas
	@mkdir -p $(BOOT_ENTRIES_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O1 $(HOST_TEST_FLAGS) -vew -Fuuserland/lib/system -FU$(BOOT_ENTRIES_TEST_UNITS) -o$@ $<

boot-entries-test: $(BOOT_ENTRIES_TEST)
	@$(BOOT_ENTRIES_TEST) > build/tools/boot-entries-test.out || \
		{ grep FAIL build/tools/boot-entries-test.out; echo "BOOT ENTRIES TEST FAILED"; exit 1; }
	@echo "BOOT ENTRIES TEST PASSED"

# Keyboard layouts in the system (scripts/test-keyboard-layouts.py):
# keymap=de loads the German layout file at boot, keys typed through
# QEMU's PS/2 keyboard give German characters (dead keys, AltGr), Alt+Shift
# goes on to Russian, keyboard list/key/check.
keyboard-layout-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-keyboard-layouts.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# mkfs in the system: an image file and a blank disk made ext4, FAT32
# and exFAT, mounted by the system's own drivers, files written and read
# back; also run by make test.
formatting-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-formatting.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# UEFI variables in the system on OVMF with a writable variable store:
# bootentries lists the entries, makes one for the system's loader, the
# firmware keeps it across a reboot and boots it; also run by make test.
firmware-variables-qemu-test: esp $(SYSTEM_DISK)
	scripts/test-firmware-variables.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The installer end to end on OVMF: setup from an answers file installs
# the system on an empty disk (guided) and next to a kept data partition
# (manual), the host checks the disks (sfdisk, fsck.fat, e2fsck), the
# installed system starts from its own boot entry and the user logs in;
# also run by make test.
install-test: esp $(SYSTEM_DISK)
	scripts/test-install.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The first boot of a preinstalled system: a system disk with the
# first-boot marker (FIRST_BOOT=yes) boots in the graphical mode, the
# installer's first-boot mode is driven to the login window and the new
# user logs in (scripts/test-first-boot.py). The system disk is made
# again without the marker by the next make that needs it.
.PHONY: first-boot-test
first-boot-test: esp
	$(MAKE) --no-print-directory system-disk FIRST_BOOT=yes
	scripts/test-first-boot.py $(ESP_DIRECTORY) $(SYSTEM_DISK)

# The whole-buffer decoders the kernel unpacks a compressed RAM disk
# with (xz/LZMA2 and gzip, userland/lib/compression), on the host, over
# fixtures Python's lzma and gzip make at build time.
DECOMPRESSION_TEST := build/tools/DecompressionTest
DECOMPRESSION_TEST_UNITS := build/tools/decompression-test-units
DECOMPRESSION_FIXTURES := build/tools/decompression-fixtures
DECOMPRESSION_TEST_SOURCES := tools/DecompressionTest/DecompressionTest.pas tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Compression.Contents.pas,$(wildcard userland/lib/compression/*.pas))

$(DECOMPRESSION_FIXTURES)/manifest.txt: tools/DecompressionTest/make-fixtures.py
	python3 -I $< $(DECOMPRESSION_FIXTURES)

$(DECOMPRESSION_TEST): $(DECOMPRESSION_TEST_SOURCES)
	@mkdir -p $(DECOMPRESSION_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/DecompressionTest -Futools/CryptoTest -Fuuserland/lib/compression \
		-FU$(DECOMPRESSION_TEST_UNITS) -o$@ tools/DecompressionTest/DecompressionTest.pas

decompression-test: $(DECOMPRESSION_TEST) $(DECOMPRESSION_FIXTURES)/manifest.txt
	@$(DECOMPRESSION_TEST) $(DECOMPRESSION_FIXTURES) > build/tools/decompression-test.out || \
		{ grep FAIL build/tools/decompression-test.out; echo "DECOMPRESSION TEST FAILED (build/tools/decompression-test.out)"; exit 1; }
	@echo "DECOMPRESSION TEST PASSED: $$(tail -n 1 build/tools/decompression-test.out | cut -d ' ' -f 3-)"

# libmedia builds for the host too: its containers and audio decoders read
# files make-*-fixtures.py make with the host's ffmpeg, flac and lame
# (each script skips what the host cannot make), and what they decode is
# compared with those tools' own decoding (exactly for PCM and FLAC, by
# signal-to-noise ratio for the lossy codecs). The Opus decoder is also
# run over the RFC 6716 / RFC 8251 test vectors (their final range
# values exactly, their output by signal-to-noise ratio) when the archive
# is in OPUS_TEST_VECTORS (skipped without it).
MEDIA_TEST := build/tools/MediaTest
MEDIA_TEST_UNITS := build/tools/media-test-units
MEDIA_FIXTURES := build/tools/media-fixtures
MEDIA_FIXTURE_SCRIPTS := $(wildcard tools/MediaTest/make-*-fixtures.py) tools/MediaTest/fixturetools.py
MEDIA_TEST_SOURCES := $(wildcard tools/MediaTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Media.Contents.pas,$(wildcard userland/lib/media/*.pas)) $(wildcard userland/lib/media/*.inc)
OPUS_TEST_VECTORS ?= $(HOME)/Downloads/sources/opus_testvectors-rfc8251.tar.gz
OPUS_TEST_VECTORS_SHA256 := 6b26a22f9ba87b2b836906a9bb7afec5f8e54d49553b1200382520ee6fedfa55
OPUS_VECTOR_DIRECTORY := build/tools/opus-vectors

$(MEDIA_FIXTURES)/.made: $(MEDIA_FIXTURE_SCRIPTS)
	@rm -rf $(MEDIA_FIXTURES)
	@mkdir -p $(MEDIA_FIXTURES)
	@for script in $(filter %-fixtures.py,$(MEDIA_FIXTURE_SCRIPTS)); do \
		python3 -I $$script $(MEDIA_FIXTURES) || exit 1; done
	@touch $@

$(OPUS_VECTOR_DIRECTORY)/.unpacked:
	@rm -rf $(OPUS_VECTOR_DIRECTORY)
	@mkdir -p $(OPUS_VECTOR_DIRECTORY)
	@if [ -f "$(OPUS_TEST_VECTORS)" ] && \
		echo "$(OPUS_TEST_VECTORS_SHA256)  $(OPUS_TEST_VECTORS)" | sha256sum -c --status; then \
		tar xzf "$(OPUS_TEST_VECTORS)" -C $(OPUS_VECTOR_DIRECTORY); \
	else echo "Opus test vectors not found (or wrong checksum) in $(OPUS_TEST_VECTORS): skipped"; fi
	@touch $@

$(MEDIA_TEST): $(MEDIA_TEST_SOURCES)
	@mkdir -p $(MEDIA_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/MediaTest -Futools/CryptoTest -Fuuserland/lib/media -Fiuserland/lib/media \
		-FU$(MEDIA_TEST_UNITS) -o$@ tools/MediaTest/MediaTest.pas

media-test: $(MEDIA_TEST) $(MEDIA_FIXTURES)/.made $(OPUS_VECTOR_DIRECTORY)/.unpacked
	@$(MEDIA_TEST) $(MEDIA_FIXTURES) $(OPUS_VECTOR_DIRECTORY)/opus_newvectors > build/tools/media-test.out || \
		{ grep -A3 FAIL build/tools/media-test.out; echo "MEDIA TEST FAILED (build/tools/media-test.out)"; exit 1; }
	@echo "MEDIA TEST PASSED: $$(tail -n 1 build/tools/media-test.out | cut -d ' ' -f 3-)"

# libvideo builds for the host too (with libmedia): its VP8 and VP9
# decoders decode the streams make-vectors.py makes with the host's
# ffmpeg and vpxenc (every VP8 version, token partitions, alternate
# references; VP9 tiles, superframes, lossless, segmentation, every
# profile, bit depth and subsampling, scaled references), on one thread
# and on several, directly and from WebM and MP4 files through libmedia;
# every picture's MD5 must be vpxdec's. Damaged copies must be refused
# without a range or access error. The libvpx test vectors are decoded
# too when they are in VIDEO_CONFORMANCE_VECTORS (skipped otherwise).
VIDEO_TEST := build/tools/VideoTest
VIDEO_TEST_UNITS := build/tools/video-test-units
VIDEO_VECTORS := build/tools/video-vectors
VIDEO_CONFORMANCE := build/tools/video-conformance
VIDEO_CONFORMANCE_VECTORS ?= $(HOME)/Downloads/sources/libvpx-test-vectors
VIDEO_TEST_SOURCES := $(wildcard tools/VideoTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Video.Contents.pas,$(wildcard userland/lib/video/*.pas)) \
	$(filter-out %/Media.Contents.pas,$(wildcard userland/lib/media/*.pas))

$(VIDEO_TEST): $(VIDEO_TEST_SOURCES)
	@mkdir -p $(VIDEO_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/VideoTest -Futools/CryptoTest -Fuuserland/lib/video -Fuuserland/lib/media \
		-Fiuserland/lib/media -FU$(VIDEO_TEST_UNITS) -o$@ tools/VideoTest/VideoTest.pas

$(VIDEO_VECTORS)/.made: tools/VideoTest/make-vectors.py tools/VideoTest/scaling-encoder.c
	@rm -rf $(VIDEO_VECTORS)
	@mkdir -p $(VIDEO_VECTORS)
	python3 -I tools/VideoTest/make-vectors.py $(VIDEO_VECTORS)
	@touch $@

$(VIDEO_CONFORMANCE)/.prepared: tools/VideoTest/prepare-conformance.py
	@rm -rf $(VIDEO_CONFORMANCE)
	@mkdir -p $(VIDEO_CONFORMANCE)
	@python3 -I tools/VideoTest/prepare-conformance.py $(VIDEO_CONFORMANCE_VECTORS) $(VIDEO_CONFORMANCE)
	@touch $@

video-test: $(VIDEO_TEST) $(VIDEO_VECTORS)/.made $(VIDEO_CONFORMANCE)/.prepared
	@$(VIDEO_TEST) $(VIDEO_VECTORS) $(VIDEO_CONFORMANCE) > build/tools/video-test.out || \
		{ grep -A3 FAIL build/tools/video-test.out; echo "VIDEO TEST FAILED (build/tools/video-test.out)"; exit 1; }
	@echo "VIDEO TEST PASSED: $$(tail -n 1 build/tools/video-test.out | cut -d ' ' -f 2-)"

# libtls but for its socket, file and clock units builds for the host too
# (with a Crypto.Random of the host's), and is checked there; then its
# client connects to OpenSSL's s_server (skipped without openssl).
# LibraryFuzz: the parsers of the userland libraries over damaged copies
# of their test corpora, with range, overflow and stack checks and a
# heap with guard pages. The cryptography digests (and libcss, whose
# hashes wrap on purpose) are compiled first without overflow checks.
LIBRARY_FUZZ := build/tools/fuzz/LibraryFuzz
LIBRARY_FUZZ_UNITS := build/tools/fuzz/units
LIBRARY_FUZZ_LIBRARIES := image drawing compression archive json xml svg css font wasm pdf cryptography \
	media audio video av1 webmedia system tls http quic ssh
LIBRARY_FUZZ_SOURCES := $(wildcard tools/LibraryFuzz/*.pas) \
	$(foreach Library,$(LIBRARY_FUZZ_LIBRARIES),$(wildcard userland/lib/$(Library)/*.pas))
FUZZ_TARGETS ?= image compression json xml svg pdf font archive wasm media protocols
FUZZ_ITERATIONS ?= 20000
FUZZ_SEED ?= 1

$(LIBRARY_FUZZ): $(LIBRARY_FUZZ_SOURCES)
	@mkdir -p $(LIBRARY_FUZZ_UNITS)
	@for Unit in Crypto.Digests Crypto.Aes Crypto.Rc4; do \
		$(HOST_FPC) -Mobjfpc -O1 $(HOST_TEST_FLAGS) -g -vew -Fuuserland/lib/cryptography -Fushared -Fishared -FU$(LIBRARY_FUZZ_UNITS) \
			userland/lib/cryptography/$$Unit.pas > /dev/null || exit 1; done
	@for Source in userland/lib/css/*.pas; do \
		$(HOST_FPC) -Mobjfpc -O1 -g $(HOST_TEST_FLAGS) -vew -Fuuserland/lib/css -Fuuserland/lib/drawing -Fuuserland/lib/font \
			-Fuuserland/lib/image -Fuuserland/lib/compression -FU$(LIBRARY_FUZZ_UNITS) $$Source > /dev/null || exit 1; done
	$(HOST_FPC) -Mobjfpc -O1 -g $(HOST_TEST_FLAGS) -Ct -vew -Futools/LibraryFuzz -Futools/TlsTest \
		$(foreach Library,$(LIBRARY_FUZZ_LIBRARIES),-Fuuserland/lib/$(Library)) -Fushared -Fishared \
		-FU$(LIBRARY_FUZZ_UNITS) -o$@ tools/LibraryFuzz/LibraryFuzz.pas

library-fuzz: $(LIBRARY_FUZZ)
	@sh tools/LibraryFuzz/run-fuzz.sh $(LIBRARY_FUZZ) build/tools/fuzz $(FUZZ_ITERATIONS) $(FUZZ_SEED) $(FUZZ_TARGETS)

TLS_TEST := build/tools/TlsTest
TLS_TEST_SOURCES := $(wildcard tools/TlsTest/*.pas) $(wildcard tools/TlsTest/*.inc) \
	tools/CryptoTest/TestChecks.pas $(filter-out %/Crypto.Random.pas,$(wildcard userland/lib/cryptography/*.pas)) \
	$(filter-out %/Tls.SocketTransport.pas %/Tls.SystemTrust.pas %/Tls.Sessions.pas %/Tls.Contents.pas, \
		$(wildcard userland/lib/tls/*.pas))

# Certificate chains, OCSP responses and PRF outputs made by Python's
# cryptography package each time the test runs (the OCSP responses are
# current only for days).
TLS_FIXTURES := build/tools/tls-fixtures

$(TLS_TEST): $(TLS_TEST_SOURCES)
	@mkdir -p build/tools/tls-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/TlsTest -Futools/CryptoTest -Fuuserland/lib/tls -Fuuserland/lib/cryptography \
		-Fushared -Fishared -FUbuild/tools/tls-test-units -o$@ tools/TlsTest/TlsTest.pas

tls-test: $(TLS_TEST)
	@python3 -I -c 'from cryptography import x509' 2>/dev/null || { echo "Python 3 with the cryptography package is needed for the TLS test's fixtures"; exit 1; }
	@python3 -I tools/TlsTest/make-fixtures.py tools/TlsTest/certificates $(TLS_FIXTURES)
	@$(TLS_TEST) tools/TlsTest/certificates userland/data/etc/ssl/certs/ca-certificates.crt $(TLS_FIXTURES) > build/tools/tls-test.out || \
		{ grep -A2 FAIL build/tools/tls-test.out; echo "TLS TEST FAILED (build/tools/tls-test.out)"; exit 1; }
	@echo "TLS TEST PASSED: $$(tail -n 1 build/tools/tls-test.out | cut -d ' ' -f 3-)"
	@tools/TlsTest/run-interop.sh $(TLS_TEST) $(TLS_FIXTURES) > build/tools/tls-interop.out 2>&1 || \
		{ grep FAIL build/tools/tls-interop.out; echo "TLS INTEROP TEST FAILED (build/tools/tls-interop.out)"; exit 1; }
	@tail -n 1 build/tools/tls-interop.out

# The wireless stack's pure logic (docs/Architecture.md, "Wireless"):
# libcryptography's PBKDF2, AES key wrap and AES-CMAC, libwireless's
# keys, EAPOL-Key frames, 4-way handshakes, SAE (IEEE 802.11-2020 J.10)
# and OWE, the kernel's 802.11 units (channels, elements, frames, the BSS
# table, the regulatory table) and the Intel driver's firmware files
# (linux-firmware's, when they are in ~/Downloads/sources/linux-firmware
# or the folder LINUX_FIRMWARE names).
WIRELESS_TEST := build/tools/WirelessTest
WIRELESS_TEST_SOURCES := $(wildcard tools/WirelessTest/*.pas tools/WirelessTest/*.inc) tools/CryptoTest/TestChecks.pas \
	tools/TlsTest/Crypto.Random.pas $(wildcard userland/lib/wireless/*.pas) $(wildcard kernel/wireless/*.pas) \
	$(wildcard kernel/cryptography/*.pas) \
	kernel/wireless/Wireless.RegulatoryRules.inc $(wildcard kernel/drivers/network/wireless/IntelWireless.*.pas) \
	$(wildcard kernel/drivers/network/wireless/RealtekWireless.*.pas kernel/drivers/network/wireless/MediatekWireless.*.pas) \
	$(wildcard kernel/drivers/network/wireless/RealtekWirelessAc.*.pas kernel/drivers/network/wireless/RealtekWirelessAc.*.inc) \
	kernel/firmware/Firmware.SmbiosStrings.pas $(wildcard kernel/drivers/network/wireless/AtherosWireless.*.pas) \
	$(wildcard kernel/drivers/bus/Mhi.*.pas kernel/drivers/bus/Qualcomm.*.pas kernel/drivers/network/wireless/QualcommWireless.*.pas) \
	$(filter-out %/Crypto.Random.pas,$(wildcard userland/lib/cryptography/*.pas)) $(wildcard userland/lib/tls/*.pas)

$(WIRELESS_TEST): $(WIRELESS_TEST_SOURCES)
	@mkdir -p build/tools/wireless-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/WirelessTest -Futools/TlsTest -Futools/CryptoTest -Fuuserland/lib/cryptography \
		-Fuuserland/lib/wireless -Fuuserland/lib/tls -Fukernel/wireless -Fukernel/cryptography -Fikernel/wireless -Fukernel/drivers/network/wireless -Fukernel/firmware -Fushared \
		-Fukernel/drivers/bus -Fukernel/runtime/$(HOST_RUNTIME_ARCH) -Fishared -FUbuild/tools/wireless-test-units -o$@ tools/WirelessTest/WirelessTest.pas

.PHONY: wireless-test
wireless-test: $(WIRELESS_TEST)
	@$(WIRELESS_TEST) "$(LINUX_FIRMWARE)" > build/tools/wireless-test.out || \
		{ grep FAIL build/tools/wireless-test.out; echo "WIRELESS TEST FAILED (build/tools/wireless-test.out)"; exit 1; }
	@tail -n 1 build/tools/wireless-test.out

# The Bluetooth stack's host-testable parts (tools/BluetoothTest): HCI
# packets, L2CAP reassembly and fragmenting, the USB transport's packet
# streams, the security manager's functions against the Core
# specification's sample data, the Intel controllers' version answers,
# firmware names and Secure Send fragmenting (linux-firmware's ibt files
# too, when they are in LINUX_FIRMWARE), L2CAP signalling, SDP, AVDTP and
# the SBC encoder (round trip). scripts/check-sbc.sh decodes the encoder's
# stream with ffmpeg as well, where ffmpeg is installed.
BLUETOOTH_TEST := build/tools/BluetoothTest
BLUETOOTH_TEST_SOURCES := $(wildcard tools/BluetoothTest/*.pas) $(wildcard tools/BluetoothTest/stubs/*.pas) \
	tools/CryptoTest/TestChecks.pas \
	$(wildcard kernel/bluetooth/*.pas) $(wildcard kernel/drivers/bluetooth/*.pas) \
	$(wildcard userland/system/bluetoothservice/*.pas) \
	kernel/wireless/Wireless.Aes.pas $(wildcard kernel/cryptography/*.pas) shared/Runtime.Memory.pas

$(BLUETOOTH_TEST): $(BLUETOOTH_TEST_SOURCES)
	@mkdir -p build/tools/bluetooth-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/BluetoothTest -Futools/BluetoothTest/stubs -Futools/CryptoTest -Fukernel/bluetooth \
		-Fuuserland/system/bluetoothservice -Fukernel/drivers/bluetooth -Fukernel/wireless -Fukernel/cryptography -Fushared -Fishared \
		-FUbuild/tools/bluetooth-test-units -o$@ tools/BluetoothTest/BluetoothTest.pas

.PHONY: bluetooth-test bluetooth-sbc-check
bluetooth-test: $(BLUETOOTH_TEST)
	@$(BLUETOOTH_TEST) "$(LINUX_FIRMWARE)" > build/tools/bluetooth-test.out || \
		{ grep FAIL build/tools/bluetooth-test.out; echo "BLUETOOTH TEST FAILED (build/tools/bluetooth-test.out)"; exit 1; }
	@tail -n 1 build/tools/bluetooth-test.out

bluetooth-sbc-check: $(BLUETOOTH_TEST)
	scripts/check-sbc.sh $(BLUETOOTH_TEST)

# Regenerates kernel/wireless/Wireless.RegulatoryRules.inc from
# wireless-regdb's db.txt (~/Downloads/sources/wireless-regdb).
.PHONY: regulatory-table
regulatory-table:
	scripts/make-regulatory-table.py

# libssh builds for the host too (with TlsTest's Crypto.Random) and is
# checked there against known answers that Python and OpenSSL work out
# when the test is built, and against a small client in memory.
SSH_TEST := build/tools/SshTest
SSH_TEST_UNITS := build/tools/ssh-test-units
SSH_VECTORS := $(SSH_TEST_UNITS)/SshTest.Vectors.inc
SSH_CLIENT_VECTORS := $(SSH_TEST_UNITS)/SshTest.ClientVectors.inc
SSH_TEST_SOURCES := $(wildcard tools/SshTest/*.pas) tools/CryptoTest/TestChecks.pas tools/TlsTest/Crypto.Random.pas \
	$(filter-out %/Crypto.Random.pas %/Crypto.Contents.pas,$(wildcard userland/lib/cryptography/*.pas)) \
	$(filter-out %/Ssh.Contents.pas,$(wildcard userland/lib/ssh/*.pas)) userland/system/sshd/Sshd.Configuration.pas

$(SSH_VECTORS): tools/SshTest/make-vectors.py
	@mkdir -p $(SSH_TEST_UNITS)
	@python3 -c 'import cryptography' 2>/dev/null || { echo "Python 3 with the cryptography package is needed for the SSH test's vectors (python-cryptography)"; exit 1; }
	python3 tools/SshTest/make-vectors.py > $@.tmp
	@mv $@.tmp $@

# Certificates made with the host's ssh-keygen -s; the hybrid exchange
# with OpenSSL's ML-KEM.
$(SSH_CLIENT_VECTORS): tools/SshTest/make-client-vectors.py
	@mkdir -p $(SSH_TEST_UNITS)
	@command -v ssh-keygen >/dev/null || { echo "OpenSSH's ssh-keygen is needed for the SSH test's certificates"; exit 1; }
	python3 tools/SshTest/make-client-vectors.py $(SSH_TEST_UNITS)/keys > $@.tmp
	@mv $@.tmp $@

$(SSH_TEST): $(SSH_TEST_SOURCES) $(SSH_VECTORS) $(SSH_CLIENT_VECTORS)
	@mkdir -p $(SSH_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/SshTest -Futools/CryptoTest -Futools/TlsTest -Fuuserland/lib/ssh -Fuuserland/system/sshd \
		-Fuuserland/lib/cryptography -Fushared -Fishared -Fi$(SSH_TEST_UNITS) -FU$(SSH_TEST_UNITS) -o$@ tools/SshTest/SshTest.pas

ssh-test: $(SSH_TEST)
	@$(SSH_TEST) > build/tools/ssh-test.out || \
		{ grep -A2 FAIL build/tools/ssh-test.out; echo "SSH TEST FAILED (build/tools/ssh-test.out)"; exit 1; }
	@echo "SSH HOST TEST PASSED: $$(tail -n 1 build/tools/ssh-test.out | cut -d ' ' -f 3-)"

# libquic but for its socket and session units builds for the host too
# (with libtls and TlsTest's Crypto.Random) and is checked there: RFC
# 9001's packet protection vectors, frames, transport parameters, QPACK
# (RFC 9204 appendix B), HTTP/3 frames, and whole QUIC and HTTP/3
# connections over UDP on 127.0.0.1 and ::1 against a small server made
# for the test (threads: cthreads), and libhttp's client (built in, with
# libcompression and HttpTest's pipes) reaching it by Alt-Svc after an
# HTTP/1.1 response and falling back to TCP; then curl, when it has
# HTTP/3, fetches from that server. make-vectors.py works out the known answers
# with Python's cryptography and makes the server's certificate.
QUIC_TEST := build/tools/QuicTest
QUIC_TEST_UNITS := build/tools/quic-test-units
QUIC_VECTORS := $(QUIC_TEST_UNITS)/QuicTest.Generated.inc
QUIC_TEST_SOURCES := $(wildcard tools/QuicTest/*.pas) tools/CryptoTest/TestChecks.pas tools/TlsTest/Crypto.Random.pas \
	$(filter-out %/Crypto.Random.pas %/Crypto.Contents.pas,$(wildcard userland/lib/cryptography/*.pas)) \
	$(filter-out %/Tls.SocketTransport.pas %/Tls.SystemTrust.pas %/Tls.Sessions.pas %/Tls.Contents.pas, \
		$(wildcard userland/lib/tls/*.pas)) \
	$(filter-out %/Quic.UdpSockets.pas %/Quic.Sessions.pas %/Quic.Contents.pas %/Http3.SystemConnections.pas, \
		$(wildcard userland/lib/quic/*.pas)) \
	$(filter-out %/Http.SocketTransports.pas %/Http.SocketConnector.pas %/Http.Contents.pas, \
		$(wildcard userland/lib/http/*.pas)) \
	$(filter-out %/Compression.Contents.pas,$(wildcard userland/lib/compression/*.pas)) \
	tools/HttpTest/HttpTest.Pipes.pas

$(QUIC_VECTORS): tools/QuicTest/make-vectors.py
	@mkdir -p $(QUIC_TEST_UNITS)
	@python3 -I -c 'from cryptography import x509' 2>/dev/null || { echo "Python 3 with the cryptography package is needed for the QUIC test's vectors"; exit 1; }
	python3 -I tools/QuicTest/make-vectors.py $@.tmp
	@mv $@.tmp $@

$(QUIC_TEST): $(QUIC_TEST_SOURCES) $(QUIC_VECTORS)
	@mkdir -p $(QUIC_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/QuicTest -Futools/CryptoTest -Futools/TlsTest -Futools/HttpTest -Fuuserland/lib/quic \
		-Fuuserland/lib/http -Fuuserland/lib/compression -Fuuserland/lib/tls -Fuuserland/lib/cryptography -Fushared \
		-Fishared -Fi$(QUIC_TEST_UNITS) -FU$(QUIC_TEST_UNITS) -o$@ tools/QuicTest/QuicTest.pas

quic-test: $(QUIC_TEST)
	@$(QUIC_TEST) > build/tools/quic-test.out || \
		{ grep -A2 FAIL build/tools/quic-test.out; echo "QUIC TEST FAILED (build/tools/quic-test.out)"; exit 1; }
	@echo "QUIC TEST PASSED: $$(tail -n 1 build/tools/quic-test.out | cut -d ' ' -f 3-)"
	@tools/QuicTest/run-curl-interop.sh $(QUIC_TEST) build/tools/quic-interop > build/tools/quic-interop.out 2>&1 || \
		{ grep FAIL build/tools/quic-interop.out; echo "QUIC CURL INTEROP FAILED (build/tools/quic-interop.out)"; exit 1; }
	@tail -n 1 build/tools/quic-interop.out

# libweb on the host: the HTML parser against tree construction cases in
# the html5lib format (tools/WebTest/tree-construction/*.dat, written from
# the standard's algorithm), each also fed one byte at a time; encodings;
# DOM mutations, collections and lifetime; event dispatch; serialization
# round trips; and the parser's speed and bytes per node.
WEB_TEST := build/tools/WebTest
WEB_TEST_UNITS := build/tools/web-test-units
WEB_TEST_SOURCES := $(wildcard tools/WebTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Web.Contents.pas,$(wildcard userland/lib/web/*.pas)) $(wildcard userland/lib/web/*.inc)

$(WEB_TEST_UNITS)/.generated: userland/lib/web/make-tables.py $(wildcard userland/lib/web/data/*.txt)
	@mkdir -p $(WEB_TEST_UNITS)
	python3 -B userland/lib/web/make-tables.py $(WEB_TEST_UNITS)
	@touch $@

$(WEB_TEST): $(WEB_TEST_SOURCES) $(WEB_TEST_UNITS)/.generated
	@mkdir -p $(WEB_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/WebTest -Futools/CryptoTest -Fuuserland/lib/web -Fuuserland/lib/http -Fi$(WEB_TEST_UNITS) \
		-FU$(WEB_TEST_UNITS) -o$@ tools/WebTest/WebTest.pas

web-test: $(WEB_TEST)
	@$(WEB_TEST) tools/WebTest/tree-construction > build/tools/web-test.out || \
		{ grep -A14 FAIL build/tools/web-test.out | head -150; echo "WEB TEST FAILED (build/tools/web-test.out)"; exit 1; }
	@grep '^perf' build/tools/web-test.out || true
	@echo "WEB TEST PASSED: $$(tail -n 1 build/tools/web-test.out | cut -d ' ' -f 3-)"

# libwebipc, the browser's protocol between its processes: plain logic
# (the wire format, pieces, payloads), on the host.
WEB_IPC_TEST := build/tools/WebIpcTest
WEB_IPC_TEST_UNITS := build/tools/web-ipc-test-units
WEB_IPC_TEST_SOURCES := $(wildcard tools/WebIpcTest/*.pas) tools/CryptoTest/TestChecks.pas \
	userland/lib/webipc/WebIpc.Wire.pas userland/lib/webipc/WebIpc.Messages.pas userland/lib/webipc/WebIpc.Fragments.pas \
	userland/lib/webipc/WebIpc.ViewMessages.pas userland/lib/webipc/WebIpc.NetworkMessages.pas \
	userland/lib/webview/WebView.RemoteFrames.pas userland/lib/webview/WebView.PickerValues.pas userland/lib/web/Web.Paint.StickyAxis.pas \
	userland/lib/webview/WebView.PrintSettings.pas userland/lib/webview/WebView.PrintWire.pas \
	userland/lib/configuration/Configuration.PaperSizes.pas userland/lib/configuration/Configuration.PageRanges.pas \
	$(wildcard userland/lib/drawing/*.pas)

$(WEB_IPC_TEST): $(WEB_IPC_TEST_SOURCES)
	@mkdir -p $(WEB_IPC_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/WebIpcTest -Futools/CryptoTest -Fuuserland/lib/webipc -Fuuserland/lib/web \
		-Fuuserland/lib/drawing -Fuuserland/lib/webview -Fuuserland/lib/configuration -FU$(WEB_IPC_TEST_UNITS) -o$@ \
		tools/WebIpcTest/WebIpcTest.pas

web-ipc-test: $(WEB_IPC_TEST)
	@$(WEB_IPC_TEST) > build/tools/web-ipc-test.out || \
		{ grep FAIL build/tools/web-ipc-test.out; echo "WEB IPC TEST FAILED (build/tools/web-ipc-test.out)"; exit 1; }
	@echo "WEB IPC TEST PASSED: $$(tail -n 1 build/tools/web-ipc-test.out | cut -d ' ' -f 4-)"

# libweb's script bindings on the host, with libjavascript, libcss and
# libhttp's URL units: tools/WebScriptTest/scripts/*.js run in windows
# over their .html pages, then wrapper lifetime and bytes per wrapper.
WEB_SCRIPT_TEST := build/tools/WebScriptTest
WEB_SCRIPT_TEST_UNITS := build/tools/web-script-test-units
WEB_BINDING_SOURCES := userland/lib/web/make-bindings.py $(wildcard userland/lib/web/bindings/*.webidl) \
	$(wildcard userland/lib/web/platform/*.js)
WEB_SCRIPT_TEST_SOURCES := $(wildcard tools/WebScriptTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(filter-out %/Web.Contents.pas,$(wildcard userland/lib/web/*.pas)) $(wildcard userland/lib/web/*.inc) \
	$(filter-out %/Js.Contents.pas %/Js.SystemClock.pas,$(wildcard userland/lib/javascript/*.pas)) $(WASM_SOURCES) \
	$(filter-out %/Css.Contents.pas,$(wildcard userland/lib/css/*.pas)) $(wildcard userland/lib/http/*.pas) \
	$(wildcard userland/lib/tls/*.pas) tools/TlsTest/Crypto.Random.pas userland/lib/cryptography/Crypto.Digests.pas \
	$(wildcard userland/lib/drawing/*.pas) $(wildcard userland/lib/image/*.pas) $(wildcard userland/lib/font/*.pas) \
	$(wildcard userland/lib/compression/*.pas) $(wildcard userland/lib/svg/*.pas)

$(WEB_SCRIPT_TEST_UNITS)/.generated: userland/lib/web/make-tables.py $(wildcard userland/lib/web/data/*.txt) \
		$(WEB_BINDING_SOURCES)
	@mkdir -p $(WEB_SCRIPT_TEST_UNITS)
	python3 -B userland/lib/web/make-tables.py $(WEB_SCRIPT_TEST_UNITS)
	python3 -B userland/lib/web/make-bindings.py $(WEB_SCRIPT_TEST_UNITS)
	@touch $@

$(WEB_SCRIPT_TEST): $(WEB_SCRIPT_TEST_SOURCES) $(WEB_SCRIPT_TEST_UNITS)/.generated
	@mkdir -p $(WEB_SCRIPT_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/WebScriptTest -Futools/CryptoTest -Futools/TlsTest -Fuuserland/lib/cryptography -Fushared -Fishared \
		-Fuuserland/lib/web -Fuuserland/lib/javascript -Fuuserland/lib/wasm -Fiuserland/lib/wasm \
		-Fuuserland/lib/css -Fuuserland/lib/http -Fuuserland/lib/drawing -Fuuserland/lib/image -Fuuserland/lib/font \
		-Fuuserland/lib/compression -Fuuserland/lib/svg -Fuuserland/lib/tls \
		-Fi$(WEB_SCRIPT_TEST_UNITS) -FU$(WEB_SCRIPT_TEST_UNITS) -o$@ \
		tools/WebScriptTest/WebScriptTest.pas

web-script-test: $(WEB_SCRIPT_TEST)
	@$(WEB_SCRIPT_TEST) tools/WebScriptTest/scripts > build/tools/web-script-test.out || \
		{ grep -A3 FAIL build/tools/web-script-test.out | head -150; echo "WEB SCRIPT TEST FAILED (build/tools/web-script-test.out)"; exit 1; }
	@grep '^perf' build/tools/web-script-test.out || true
	@echo "WEB SCRIPT TEST PASSED: $$(tail -n 1 build/tools/web-script-test.out | cut -d ' ' -f 4-)"

# libcontentblocking on the host: the filter parser and matcher (with
# uBO's own cases), and uBO's request data test (249134 requests against
# its 2021 lists, compared with uBO's results, with timings) when that
# data is in ~/Downloads/sources/ublock-origin; see
# tools/ContentBlockingTest/ContentBlockingTest.RequestData.pas.
CONTENT_BLOCKING_TEST := build/tools/ContentBlockingTest
CONTENT_BLOCKING_TEST_UNITS := build/tools/content-blocking-test-units
CONTENT_BLOCKING_TEST_SOURCES := $(wildcard tools/ContentBlockingTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(wildcard userland/lib/contentblocking/*.pas) $(wildcard userland/lib/javascript/*.pas) \
	userland/lib/http/Http.PublicSuffixes.pas $(wildcard userland/lib/webview/WebView.Procedural*.pas) \
	userland/lib/webview/WebView.HtmlFilters.pas $(wildcard userland/lib/web/Web.Dom.XPath*.pas)

$(CONTENT_BLOCKING_TEST_UNITS)/.generated: userland/lib/web/make-tables.py $(wildcard userland/lib/web/data/*.txt)
	@mkdir -p $(CONTENT_BLOCKING_TEST_UNITS)
	python3 -B userland/lib/web/make-tables.py $(CONTENT_BLOCKING_TEST_UNITS)
	@touch $@

$(CONTENT_BLOCKING_TEST): $(CONTENT_BLOCKING_TEST_SOURCES) $(CONTENT_BLOCKING_TEST_UNITS)/.generated
	@mkdir -p $(CONTENT_BLOCKING_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/ContentBlockingTest -Futools/CryptoTest -Fuuserland/lib/contentblocking \
		-Fuuserland/lib/javascript -Fuuserland/lib/http -Fuuserland/lib/web -Fuuserland/lib/css \
		-Fuuserland/lib/webview -Fi$(CONTENT_BLOCKING_TEST_UNITS) -FU$(CONTENT_BLOCKING_TEST_UNITS) -o$@ \
		tools/ContentBlockingTest/ContentBlockingTest.pas

content-blocking-test: $(CONTENT_BLOCKING_TEST)
	@$(CONTENT_BLOCKING_TEST) > build/tools/content-blocking-test.out || \
		{ grep -A2 FAIL build/tools/content-blocking-test.out; \
		echo "CONTENT BLOCKING TEST FAILED (build/tools/content-blocking-test.out)"; exit 1; }
	@grep -E '^  (compiled|of which|[0-9]+ requests)' build/tools/content-blocking-test.out || true
	@echo "CONTENT BLOCKING TEST PASSED: $$(tail -n 1 build/tools/content-blocking-test.out | cut -d ' ' -f 4-)"

# libjavascript builds for the host too (but for its FreePascalOS clock)
# and runs every tools/JavaScriptTest/scripts/*.js against the output
# written at its end, checks the embedding API, then times the
# benchmarks and reports their peak bytes. JS_GC_STRESS=1 collects every
# 16 KiB.
JAVASCRIPT_TEST := build/tools/JavaScriptTest
JAVASCRIPT_TEST_UNITS := build/tools/javascript-test-units
JAVASCRIPT_TEST_SOURCES := tools/JavaScriptTest/JavaScriptTest.pas \
	$(filter-out %/Js.Contents.pas %/Js.SystemClock.pas,$(wildcard userland/lib/javascript/*.pas))

$(JAVASCRIPT_TEST): $(JAVASCRIPT_TEST_SOURCES)
	@mkdir -p $(JAVASCRIPT_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/JavaScriptTest -Fuuserland/lib/javascript \
		-FU$(JAVASCRIPT_TEST_UNITS) -o$@ tools/JavaScriptTest/JavaScriptTest.pas

javascript-test: $(JAVASCRIPT_TEST)
	@$(JAVASCRIPT_TEST) tools/JavaScriptTest/scripts tools/JavaScriptTest/benchmarks > build/tools/javascript-test.out || \
		{ grep -A3 FAIL build/tools/javascript-test.out; echo "JAVASCRIPT TEST FAILED (build/tools/javascript-test.out)"; exit 1; }
	@grep BENCH build/tools/javascript-test.out
	@echo "JAVASCRIPT TEST PASSED: $$(tail -n 1 build/tools/javascript-test.out | cut -d ' ' -f 2-)"

# test262 on the host: each test runs in a child process forked by
# build/tools/Test262 (half the cores, no more than fit in half the
# available memory; 10 s and 512 MB each), against the known failures of
# tools/Test262/expectations.txt and the features skipped in
# tools/Test262/skipped-features.txt. The checkout is downloaded by hand
# (git clone --depth 1 https://github.com/tc39/test262 into
# ~/Downloads/sources/test262) and never committed.
TEST262 ?= $(HOME)/Downloads/sources/test262
TEST262_TOOL := build/tools/Test262
TEST262_UNITS := build/tools/test262-units
TEST262_SOURCES := $(wildcard tools/Test262/*.pas) \
	$(filter-out %/Js.Contents.pas %/Js.SystemClock.pas,$(wildcard userland/lib/javascript/*.pas))

$(TEST262_TOOL): $(TEST262_SOURCES)
	@mkdir -p $(TEST262_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/Test262 -Fuuserland/lib/javascript \
		-FU$(TEST262_UNITS) -o$@ tools/Test262/Test262.pas

test262: $(TEST262_TOOL)
	$(TEST262_TOOL) $(TEST262_FLAGS) $(TEST262) $(FILTER)

test262-expectations: $(TEST262_TOOL)
	-$(TEST262_TOOL) --write-expectations tools/Test262/expectations.txt $(TEST262) > build/tools/test262.out
	@tail -n 2 build/tools/test262.out

# libweb's style, layout and painting on the host (with libcss, libfont,
# libdrawing and libimage): the reference pages of tools/WebTest/render
# laid out and their layout tree dumps compared with the .txt files
# beside them (with DejaVu Sans and Sans Mono, the base set of
# userland/data/fonts, in build/tools/base-fonts; the system font matching
# with all of userland/data/fonts and userland/data/etc/fonts.conf), incremental
# relayout after DOM changes against fresh layouts, hit testing,
# painting (known pixels, damaged rectangles), and the speed and memory
# of a large page ("perf" lines). make web-layout-update rewrites the
# expected dumps (look at what changed before committing them).
WEB_LAYOUT_TEST := build/tools/WebLayoutTest
WEB_LAYOUT_TEST_UNITS := build/tools/web-layout-test-units
WEB_RENDER_LIBRARY_SOURCES := $(wildcard userland/lib/web/*.pas) $(wildcard userland/lib/web/*.inc) \
	$(wildcard userland/lib/css/*.pas) $(wildcard userland/lib/font/*.pas) $(wildcard userland/lib/drawing/*.pas) \
	$(wildcard userland/lib/image/*.pas) $(wildcard userland/lib/compression/*.pas) $(wildcard userland/lib/svg/*.pas)
WEB_RENDER_UNIT_PATHS := -Fuuserland/lib/web -Fuuserland/lib/css -Fuuserland/lib/font -Fuuserland/lib/drawing \
	-Fuuserland/lib/image -Fuuserland/lib/compression -Fuuserland/lib/svg -Fuuserland/lib/http -Fuuserland/lib/cryptography -Futools/TlsTest -Fushared -Fishared
WEB_LAYOUT_TEST_SOURCES := $(wildcard tools/WebLayoutTest/*.pas) tools/CryptoTest/TestChecks.pas \
	$(WEB_RENDER_LIBRARY_SOURCES) userland/lib/webview/WebView.ViewportBacking.pas userland/lib/webview/WebView.DirtyAreas.pas \
	$(wildcard userland/lib/webview/WebView.Print*.pas) userland/lib/webview/WebView.PageRules.pas $(wildcard userland/lib/pdf/*.pas) \
	userland/lib/configuration/Configuration.PaperSizes.pas userland/lib/configuration/Configuration.PageRanges.pas

$(WEB_LAYOUT_TEST_UNITS)/.generated: userland/lib/web/make-tables.py $(wildcard userland/lib/web/data/*.txt)
	@mkdir -p $(WEB_LAYOUT_TEST_UNITS)
	python3 -B userland/lib/web/make-tables.py $(WEB_LAYOUT_TEST_UNITS)
	@touch $@

$(WEB_LAYOUT_TEST): $(WEB_LAYOUT_TEST_SOURCES) $(WEB_LAYOUT_TEST_UNITS)/.generated
	@mkdir -p $(WEB_LAYOUT_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/WebLayoutTest -Futools/CryptoTest $(WEB_RENDER_UNIT_PATHS) \
		-Fuuserland/lib/webview -Fuuserland/lib/pdf -Fuuserland/lib/configuration -Fi$(WEB_LAYOUT_TEST_UNITS) \
		-FU$(WEB_LAYOUT_TEST_UNITS) -o$@ tools/WebLayoutTest/WebLayoutTest.pas

web-layout-test: $(WEB_LAYOUT_TEST) $(BASE_FONTS_STAMP)
	@WEB_HOST_FONTS=userland/data/fonts $(WEB_LAYOUT_TEST) tools/WebTest/render $(BASE_FONTS_DIRECTORY) \
		> build/tools/web-layout-test.out || \
		{ grep -B3 -A3 FAIL build/tools/web-layout-test.out | head -80; echo "WEB LAYOUT TEST FAILED (build/tools/web-layout-test.out)"; exit 1; }
	@grep '^perf' build/tools/web-layout-test.out || true
	@echo "WEB LAYOUT TEST PASSED: $$(tail -n 1 build/tools/web-layout-test.out | cut -d ' ' -f 4-)"

web-layout-update: $(WEB_LAYOUT_TEST) $(BASE_FONTS_STAMP)
	$(WEB_LAYOUT_TEST) tools/WebTest/render $(BASE_FONTS_DIRECTORY) --update | tail -n 1

# webrender on the host: renders an HTML file to a PNG or prints its
# layout tree (build/tools/webrender -f userland/data/fonts [-l] PAGE.html [OUT.png]).
WEB_RENDER := build/tools/webrender
WEB_RENDER_UNITS := build/tools/webrender-units

$(WEB_RENDER): $(wildcard userland/commands/webrender/*.pas) $(WEB_RENDER_LIBRARY_SOURCES) \
		$(WEB_LAYOUT_TEST_UNITS)/.generated
	@mkdir -p $(WEB_RENDER_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Fuuserland/commands/webrender $(WEB_RENDER_UNIT_PATHS) -Fi$(WEB_LAYOUT_TEST_UNITS) \
		-FU$(WEB_RENDER_UNITS) -o$@ userland/commands/webrender/webrender.pas

webrender: $(WEB_RENDER)

# The IPv6 stack's pure parts on the host: SHA-256, RFC 7217 identifiers,
# RFC 6724 address selection, the destination cache, fragments; martian
# addresses on crafted headers and reassembly's overlap checks.
IPV6_TEST := build/tools/Ipv6Test
IPV6_TEST_SOURCES := tools/Ipv6Test/Ipv6Test.pas tools/CryptoTest/TestChecks.pas shared/AddressSelection.pas \
	kernel/cryptography/Cryptography.Sha256.pas kernel/network/Network.InterfaceIdentifiers.pas \
	kernel/network/Network.DestinationTable.pas kernel/network/Network.FragmentBuilder.pas \
	kernel/network/Network.InputFilter.pas kernel/network/Network.ReassemblyBlocks.pas \
	kernel/network/Network.Ipv6Headers.pas

$(IPV6_TEST): $(IPV6_TEST_SOURCES)
	@mkdir -p build/tools/ipv6-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/Ipv6Test -Futools/CryptoTest -Fukernel/network -Fukernel/cryptography -Fushared \
		-FUbuild/tools/ipv6-test-units -o$@ tools/Ipv6Test/Ipv6Test.pas

ipv6-test: $(IPV6_TEST)
	@$(IPV6_TEST) > build/tools/ipv6-test.out || \
		{ grep FAIL build/tools/ipv6-test.out; echo "IPV6 TEST FAILED (build/tools/ipv6-test.out)"; exit 1; }
	@echo "IPV6 TEST PASSED: $$(tail -n 1 build/tools/ipv6-test.out | cut -d ' ' -f 3-)"

# Connection sharing's pure parts on the host: incremental checksums,
# TCP following, the connection tracking table, outside ports, address
# translation (ICMP errors included), IPv4 fragments, forwarding rules.
SHARING_TEST := build/tools/SharingTest
SHARING_TEST_SOURCES := tools/SharingTest/SharingTest.pas tools/CryptoTest/TestChecks.pas \
	kernel/network/Network.ByteOrder.pas kernel/network/Network.Checksums.pas \
	kernel/network/Network.ChecksumAdjustment.pas kernel/network/Network.TcpTracking.pas \
	kernel/network/Network.ConnectionTracking.pas kernel/network/Network.TranslationPorts.pas \
	kernel/network/Network.AddressTranslation.pas kernel/network/Network.Ipv4FragmentBuilder.pas \
	kernel/network/Network.ForwardingRules.pas

$(SHARING_TEST): $(SHARING_TEST_SOURCES)
	@mkdir -p build/tools/sharing-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/SharingTest -Futools/CryptoTest -Fukernel/network \
		-FUbuild/tools/sharing-test-units -o$@ tools/SharingTest/SharingTest.pas

sharing-test: $(SHARING_TEST)
	@$(SHARING_TEST) > build/tools/sharing-test.out || \
		{ grep FAIL build/tools/sharing-test.out; echo "SHARING TEST FAILED (build/tools/sharing-test.out)"; exit 1; }
	@echo "SHARING TEST PASSED: $$(tail -n 1 build/tools/sharing-test.out | cut -d ' ' -f 3-)"

# wget's URLs, response heads, chunked decoding, cookies, authentication
# and recursion's pieces build for the host too (the HTTP ones from
# libhttp).
WGET_TEST := build/tools/WgetTest
WGET_TEST_SOURCES := $(wildcard tools/WgetTest/*.pas) tools/CryptoTest/TestChecks.pas $(wildcard userland/commands/wget/*.pas) \
	$(filter-out %/Crypto.Random.pas %/Crypto.Contents.pas,$(wildcard userland/lib/cryptography/*.pas)) \
	$(wildcard userland/lib/http/*.pas)

$(WGET_TEST): $(WGET_TEST_SOURCES)
	@mkdir -p build/tools/wget-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/WgetTest -Futools/CryptoTest -Fuuserland/commands/wget -Fuuserland/lib/http \
		-Fuuserland/lib/cryptography -Fushared -Fishared -FUbuild/tools/wget-test-units -o$@ tools/WgetTest/WgetTest.pas

wget-test: $(WGET_TEST)
	@$(WGET_TEST) > build/tools/wget-test.out || \
		{ grep FAIL build/tools/wget-test.out; echo "WGET TEST FAILED (build/tools/wget-test.out)"; exit 1; }
	@echo "WGET TEST PASSED: $$(tail -n 1 build/tools/wget-test.out | cut -d ' ' -f 3-)"

# libhttp but for its socket units builds for the host too (with
# TlsTest's Crypto.Random): the URL Standard, HPACK against RFC 7541's
# appendix C, HTTP/2 frames, HTTP/1.1 and HTTP/2 exchanges and the
# client against small servers over in-memory pipes; then HPACK and
# Huffman coding against libnghttp2 and an HTTPS + HTTP/2 exchange with
# scripts/test-web-server.py (each skipped when the host lacks it).
HTTP_TEST := build/tools/HttpTest
HTTP_TEST_UNITS := build/tools/http-test-units
HTTP_TEST_SOURCES := $(wildcard tools/HttpTest/*.pas) tools/CryptoTest/TestChecks.pas tools/TlsTest/Crypto.Random.pas \
	$(filter-out %/Http.SocketTransports.pas %/Http.SocketConnector.pas %/Http.Contents.pas, \
		$(wildcard userland/lib/http/*.pas)) \
	$(filter-out %/Compression.Contents.pas,$(wildcard userland/lib/compression/*.pas)) \
	$(filter-out %/Crypto.Random.pas %/Crypto.Contents.pas,$(wildcard userland/lib/cryptography/*.pas)) \
	$(filter-out %/Tls.SocketTransport.pas %/Tls.SystemTrust.pas %/Tls.Sessions.pas %/Tls.Contents.pas, \
		$(wildcard userland/lib/tls/*.pas))

$(HTTP_TEST): $(HTTP_TEST_SOURCES)
	@mkdir -p $(HTTP_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/HttpTest -Futools/CryptoTest -Futools/TlsTest -Fuuserland/lib/http \
		-Fuuserland/lib/compression -Fuuserland/lib/cryptography -Fuuserland/lib/tls -Fushared -Fishared \
		-FU$(HTTP_TEST_UNITS) -o$@ tools/HttpTest/HttpTest.pas

http-test: $(HTTP_TEST)
	@$(HTTP_TEST) > build/tools/http-test.out || \
		{ grep -A2 FAIL build/tools/http-test.out; echo "HTTP TEST FAILED (build/tools/http-test.out)"; exit 1; }
	@echo "HTTP TEST PASSED: $$(tail -n 1 build/tools/http-test.out | cut -d ' ' -f 3-)"
	@tools/HttpTest/run-interop.sh $(HTTP_TEST) build/tools/http-interop > build/tools/http-interop.out 2>&1 || \
		{ grep -B2 -A6 "FAIL\|exception" build/tools/http-interop.out; echo "HTTP INTEROP TEST FAILED (build/tools/http-interop.out)"; exit 1; }
	@tail -n 1 build/tools/http-interop.out

# libweb's loading side on the host (with libhttp, libcss, libimage and
# what they need): the event loop and timers, the fetch layer's rules
# (MIME types, data: URLs, sniffing, referrer policy, HSTS, CSP, mixed
# content, CORS), the fetcher, document loading, subresources and
# navigation against an in-process HTTP server over in-memory pipes.
WEB_LOAD_TEST := build/tools/WebLoadTest
WEB_LOAD_TEST_UNITS := build/tools/web-load-test-units
WEB_LOAD_TEST_SOURCES := $(wildcard tools/WebLoadTest/*.pas) tools/CryptoTest/TestChecks.pas tools/TlsTest/Crypto.Random.pas \
	tools/HttpTest/HttpTest.Pipes.pas tools/HttpTest/HttpTest.WebSocketServer.pas $(wildcard userland/lib/web/*.pas) $(wildcard userland/lib/web/*.inc) \
	$(wildcard userland/lib/http/*.pas) $(wildcard userland/lib/css/*.pas) $(wildcard userland/lib/image/*.pas) \
	$(wildcard userland/lib/drawing/*.pas) $(wildcard userland/lib/compression/*.pas) $(wildcard userland/lib/svg/*.pas) \
	$(wildcard userland/lib/cryptography/*.pas) $(wildcard userland/lib/tls/*.pas) $(wildcard userland/lib/font/*.pas) \
	$(filter-out %/Js.Contents.pas %/Js.SystemClock.pas,$(wildcard userland/lib/javascript/*.pas)) $(WASM_SOURCES) \
	tools/WebLoadTest/editing-fuzz.html tools/WebLoadTest/pointer-fuzz.html tools/WebLoadTest/wpt-workers.html tools/WebBrowse/WebBrowse.Input.pas tools/WebBrowse/WebBrowse.Pointer.pas $(wildcard userland/lib/webview/WebView.*.pas)

$(WEB_LOAD_TEST_UNITS)/.generated: userland/lib/web/make-tables.py $(wildcard userland/lib/web/data/*.txt) \
		$(WEB_BINDING_SOURCES)
	@mkdir -p $(WEB_LOAD_TEST_UNITS)
	python3 -B userland/lib/web/make-tables.py $(WEB_LOAD_TEST_UNITS)
	python3 -B userland/lib/web/make-bindings.py $(WEB_LOAD_TEST_UNITS)
	@touch $@

$(WEB_LOAD_TEST): $(WEB_LOAD_TEST_SOURCES) $(WEB_LOAD_TEST_UNITS)/.generated
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/WebLoadTest -Futools/CryptoTest -Futools/TlsTest -Futools/HttpTest \
		-Futools/WebBrowse -Fuuserland/lib/webview -Fuuserland/lib/windowing \
		-Fuuserland/lib/web -Fuuserland/lib/http -Fuuserland/lib/css -Fuuserland/lib/image -Fuuserland/lib/drawing \
		-Fuuserland/lib/compression -Fuuserland/lib/cryptography -Fuuserland/lib/tls -Fuuserland/lib/font \
		-Fuuserland/lib/javascript -Fuuserland/lib/wasm -Fiuserland/lib/wasm -Fuuserland/lib/svg -Fushared -Fishared \
		-Fi$(WEB_LOAD_TEST_UNITS) -FU$(WEB_LOAD_TEST_UNITS) -o$@ tools/WebLoadTest/WebLoadTest.pas

web-load-test: $(WEB_LOAD_TEST) $(BASE_FONTS_STAMP)
	@$(WEB_LOAD_TEST) > build/tools/web-load-test.out || \
		{ grep -A2 FAIL build/tools/web-load-test.out | head -100; echo "WEB LOAD TEST FAILED (build/tools/web-load-test.out)"; exit 1; }
	@echo "WEB LOAD TEST PASSED: $$(tail -n 1 build/tools/web-load-test.out | cut -d ' ' -f 4-)"

# Media playback in pages on the host (libweb's media elements over
# libwebmedia, libmedia, libvideo and libav1, silent) against WebLoadTest's
# server, with fixtures the host's ffmpeg makes (not part of make test).
WEB_MEDIA_TEST := build/tools/WebMediaTest
WEB_MEDIA_TEST_UNITS := build/tools/web-media-test-units
WEB_MEDIA_FIXTURES := build/tools/web-media-fixtures
WEB_MEDIA_TEST_SOURCES := $(wildcard tools/WebMediaTest/*.pas) $(wildcard userland/lib/webmedia/*.pas) \
	$(wildcard userland/lib/media/*.pas) $(wildcard userland/lib/video/*.pas) $(wildcard userland/lib/av1/*.pas) \
	$(wildcard userland/lib/av1/*.inc) $(WEB_LOAD_TEST_SOURCES)

$(WEB_MEDIA_FIXTURES)/.made: tools/WebMediaTest/make-fixtures.sh
	sh tools/WebMediaTest/make-fixtures.sh $(WEB_MEDIA_FIXTURES)

$(WEB_MEDIA_TEST): $(WEB_MEDIA_TEST_SOURCES) $(WEB_LOAD_TEST_UNITS)/.generated
	@mkdir -p $(WEB_MEDIA_TEST_UNITS)
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/WebMediaTest -Futools/WebLoadTest -Futools/CryptoTest -Futools/TlsTest \
		-Futools/HttpTest -Fuuserland/lib/webmedia -Fuuserland/lib/media -Fiuserland/lib/media -Fuuserland/lib/video \
		-Fuuserland/lib/av1 -Fiuserland/lib/av1 -Fuuserland/lib/windowing \
		-Fuuserland/lib/web -Fuuserland/lib/http -Fuuserland/lib/css -Fuuserland/lib/image -Fuuserland/lib/drawing \
		-Fuuserland/lib/compression -Fuuserland/lib/cryptography -Fuuserland/lib/tls -Fuuserland/lib/font \
		-Fuuserland/lib/javascript -Fuuserland/lib/wasm -Fiuserland/lib/wasm -Fuuserland/lib/svg -Fushared -Fishared \
		-Fi$(WEB_LOAD_TEST_UNITS) -FU$(WEB_MEDIA_TEST_UNITS) -o$@ tools/WebMediaTest/WebMediaTest.pas

web-media-test: $(WEB_MEDIA_TEST) $(WEB_MEDIA_FIXTURES)/.made $(BASE_FONTS_STAMP)
	@$(WEB_MEDIA_TEST) $(WEB_MEDIA_FIXTURES) > build/tools/web-media-test.out || \
		{ grep -A2 FAIL build/tools/web-media-test.out | head -100; echo "WEB MEDIA TEST FAILED (build/tools/web-media-test.out)"; exit 1; }
	@echo "WEB MEDIA TEST PASSED: $$(tail -n 1 build/tools/web-media-test.out | cut -d ' ' -f 4-)"

# webbrowse on the host (not part of make test): the real pipeline -
# TWebPage over libhttp and libtls on host sockets with the host's roots,
# the layout sink, page scripting, the event loop driven like the web
# view - loads a URL and writes a PNG, the layout tree, the DOM, console
# messages, the network log, phase times and peak memory, with a
# watchdog that says where a hung page thread is
# (build/tools/webbrowse -o page.png -n -p https://example.com/).
WEB_BROWSE := build/tools/webbrowse
WEB_BROWSE_UNITS := build/tools/webbrowse-units
WEB_BROWSE_SOURCES := $(wildcard tools/WebBrowse/*.pas) tools/TlsTest/Crypto.Random.pas $(WEB_LOAD_TEST_SOURCES) \
	$(wildcard userland/lib/webview/WebView.*.pas) $(wildcard userland/lib/contentblocking/*.pas) \
	$(wildcard userland/lib/webmedia/*.pas) $(wildcard userland/lib/media/*.pas) $(wildcard userland/lib/video/*.pas) \
	$(wildcard userland/lib/av1/*.pas) $(wildcard userland/lib/av1/*.inc)
# webbrowse and wptrun play media (WebBrowse.Media; Sys.Time from WebMediaTest).
WEB_BROWSE_MEDIA_PATHS := -Futools/WebMediaTest -Fuuserland/lib/webmedia -Fuuserland/lib/media -Fiuserland/lib/media -Fuuserland/lib/video \
	-Fuuserland/lib/av1 -Fiuserland/lib/av1

$(WEB_BROWSE_UNITS)/.generated: userland/lib/web/make-tables.py $(wildcard userland/lib/web/data/*.txt) \
		$(WEB_BINDING_SOURCES)
	@mkdir -p $(WEB_BROWSE_UNITS)
	python3 -B userland/lib/web/make-tables.py $(WEB_BROWSE_UNITS)
	python3 -B userland/lib/web/make-bindings.py $(WEB_BROWSE_UNITS)
	@touch $@

$(WEB_BROWSE): $(WEB_BROWSE_SOURCES) $(WEB_BROWSE_UNITS)/.generated
	$(HOST_FPC) -Mobjfpc -O2 -OoNOSTACKFRAME -gl $(WEB_BROWSE_FLAGS) $(HOST_TOOL_FLAGS) -vew -Futools/WebBrowse -Futools/TlsTest $(WEB_BROWSE_MEDIA_PATHS) \
		-Fuuserland/lib/web -Fuuserland/lib/http -Fuuserland/lib/css -Fuuserland/lib/image -Fuuserland/lib/drawing \
		-Fuuserland/lib/compression -Fuuserland/lib/cryptography -Fuuserland/lib/tls -Fuuserland/lib/font \
		-Fuuserland/lib/javascript -Fuuserland/lib/wasm -Fiuserland/lib/wasm -Fuuserland/lib/svg -Fuuserland/lib/webview \
		-Fuuserland/lib/windowing -Fuuserland/lib/contentblocking -Fushared -Fishared \
		-Fi$(WEB_BROWSE_UNITS) -FU$(WEB_BROWSE_UNITS) -o$@ tools/WebBrowse/WebBrowse.pas

webbrowse: $(WEB_BROWSE)

# web-platform-tests on the host (not part of make test): wptrun starts
# WPT's own server from a checkout (WPT_ROOT, ~/Downloads/sources/wpt)
# and runs each test in a webbrowse session of its own, several at once,
# with the real testharness.js; it reports pass rates per directory and
# what differs from tools/WptRun/expectations (make wpt WPT_TESTS=dom/nodes,
# WPT_FLAGS=--list or --update).
WPT_RUN := build/tools/wptrun
WPT_TESTS ?= @tools/WptRun/curated.txt
WPT_FLAGS ?=

$(WPT_RUN): $(wildcard tools/WptRun/*.pas) $(WEB_BROWSE_SOURCES) $(WEB_BROWSE_UNITS)/.generated
	$(HOST_FPC) -Mobjfpc -O2 -OoNOSTACKFRAME -gl $(WEB_BROWSE_FLAGS) $(HOST_TOOL_FLAGS) -vew -Futools/WptRun -Futools/WebBrowse -Futools/TlsTest $(WEB_BROWSE_MEDIA_PATHS) \
		-Fuuserland/lib/web -Fuuserland/lib/http -Fuuserland/lib/css -Fuuserland/lib/image -Fuuserland/lib/drawing \
		-Fuuserland/lib/compression -Fuuserland/lib/cryptography -Fuuserland/lib/tls -Fuuserland/lib/font \
		-Fuuserland/lib/javascript -Fuuserland/lib/wasm -Fiuserland/lib/wasm -Fuuserland/lib/svg -Fuuserland/lib/webview \
		-Fuuserland/lib/windowing -Fuuserland/lib/contentblocking -Fushared -Fishared \
		-Fi$(WEB_BROWSE_UNITS) -FU$(WEB_BROWSE_UNITS) -o$@ tools/WptRun/WptRun.pas

wpt: $(WPT_RUN) $(BASE_FONTS_STAMP)
	@$(WPT_RUN) $(WPT_FLAGS) $(WPT_TESTS)

# The resolver's EDNS(0) and cache of answers (libsystem) and the network
# service's DHCP and DHCPv6 messages build for the host too, with range
# checks, and are checked there (RFC examples among the fixtures).
NETWORK_PROTOCOL_TEST := build/tools/NetworkProtocolTest
NETWORK_PROTOCOL_TEST_SOURCES := $(wildcard tools/NetworkProtocolTest/*.pas) tools/CryptoTest/TestChecks.pas \
	userland/lib/system/Sys.DnsMessages.pas userland/lib/system/Sys.DnsNames.pas \
	userland/lib/system/Sys.DnsCache.pas userland/lib/system/Sys.InternetAddresses.pas \
	$(wildcard userland/system/network/NetworkService.Dhcp*Messages.pas) userland/system/network/NetworkService.DhcpOffers.pas \
	userland/system/network/NetworkService.DhcpAddressPool.pas

$(NETWORK_PROTOCOL_TEST): $(NETWORK_PROTOCOL_TEST_SOURCES)
	@mkdir -p build/tools/network-protocol-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/NetworkProtocolTest -Futools/CryptoTest -Fuuserland/lib/system \
		-Fuuserland/system/network -Fushared -Fishared -FUbuild/tools/network-protocol-test-units -o$@ \
		tools/NetworkProtocolTest/NetworkProtocolTest.pas

network-protocol-test: $(NETWORK_PROTOCOL_TEST)
	@$(NETWORK_PROTOCOL_TEST) > build/tools/network-protocol-test.out || \
		{ grep -A2 FAIL build/tools/network-protocol-test.out; echo "NETWORK PROTOCOL TEST FAILED (build/tools/network-protocol-test.out)"; exit 1; }
	@echo "NETWORK PROTOCOL TEST PASSED: $$(tail -n 1 build/tools/network-protocol-test.out | cut -d ' ' -f 4-)"
# netstat's ports list and ss's filters build for the host too.
NETSTAT_TEST := build/tools/NetstatTest
NETSTAT_TEST_SOURCES := tools/NetstatTest/NetstatTest.pas tools/CryptoTest/TestChecks.pas \
	userland/commands/netstat/Netstat.Services.pas userland/commands/ss/Ss.Filters.pas userland/lib/system/Sys.InternetAddresses.pas

$(NETSTAT_TEST): $(NETSTAT_TEST_SOURCES)
	@mkdir -p build/tools/netstat-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/NetstatTest -Futools/CryptoTest -Fuuserland/commands/netstat -Fuuserland/commands/ss \
		-Fuuserland/lib/system -Fushared -Fishared -FUbuild/tools/netstat-test-units -o$@ tools/NetstatTest/NetstatTest.pas

netstat-test: $(NETSTAT_TEST)
	@$(NETSTAT_TEST) userland/data/etc/ports > build/tools/netstat-test.out || \
		{ grep FAIL build/tools/netstat-test.out; echo "NETSTAT TEST FAILED (build/tools/netstat-test.out)"; exit 1; }
	@echo "NETSTAT TEST PASSED: $$(tail -n 1 build/tools/netstat-test.out | cut -d ' ' -f 2-)"

# libimage builds for the host too (with libdrawing), with range checks,
# and is checked there against fixtures made at build time with Pillow:
# files put together byte by byte for every BMP, ICO and GIF variant,
# JPEGs, PNGs and TIFFs of every kind, with Pillow's decoding as the
# reference. What the test writes (PNG, TIFF) is then read by Pillow
# (check-with-pillow.py) and must give the pixels it was written from.
IMAGE_TEST := build/tools/ImageTest
IMAGE_FIXTURES := build/tools/image-fixtures
IMAGE_FIXTURES_STAMP := $(IMAGE_FIXTURES)/.made
IMAGE_WRITTEN := build/tools/image-written
IMAGE_FIXTURE_SCRIPTS := tools/ImageTest/make-fixtures.py tools/ImageTest/make-jpeg-fixtures.py \
	tools/ImageTest/make-png-fixtures.py tools/ImageTest/make-tiff-fixtures.py tools/ImageTest/fixturecommon.py \
	tools/ImageTest/make-color-fixtures.py tools/ImageTest/make-webp-fixtures.py \
	tools/ImageTest/make-jxl-fixtures.py
IMAGE_TEST_SOURCES := $(wildcard tools/ImageTest/*.pas) $(filter-out %/Image.Contents.pas,$(wildcard userland/lib/image/*.pas)) \
	$(wildcard userland/lib/drawing/*.pas) $(filter-out %/Compression.Contents.pas,$(wildcard userland/lib/compression/*.pas))

$(IMAGE_TEST): $(IMAGE_TEST_SOURCES)
	@mkdir -p build/tools/image-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/ImageTest -Fuuserland/lib/image -Fuuserland/lib/drawing \
		-Fuuserland/lib/compression -FUbuild/tools/image-test-units -o$@ tools/ImageTest/ImageTest.pas

$(IMAGE_FIXTURES_STAMP): $(IMAGE_FIXTURE_SCRIPTS)
	@python3 -c 'import PIL' 2>/dev/null || { echo "Python 3 with Pillow (PIL) is needed for the image test's fixtures (python-pillow)"; exit 1; }
	@rm -rf $(IMAGE_FIXTURES)
	python3 -B tools/ImageTest/make-fixtures.py $(IMAGE_FIXTURES)
	python3 -B tools/ImageTest/make-jpeg-fixtures.py $(IMAGE_FIXTURES)
	python3 -B tools/ImageTest/make-png-fixtures.py $(IMAGE_FIXTURES)
	python3 -B tools/ImageTest/make-tiff-fixtures.py $(IMAGE_FIXTURES)
	python3 -B tools/ImageTest/make-color-fixtures.py $(IMAGE_FIXTURES)
	python3 -B tools/ImageTest/make-webp-fixtures.py $(IMAGE_FIXTURES)
	python3 -B tools/ImageTest/make-jxl-fixtures.py $(IMAGE_FIXTURES)
	@touch $@

image-test: $(IMAGE_TEST) $(IMAGE_FIXTURES_STAMP)
	@rm -rf $(IMAGE_WRITTEN)
	@mkdir -p $(IMAGE_WRITTEN)
	@$(IMAGE_TEST) $(IMAGE_FIXTURES) $(IMAGE_WRITTEN) > build/tools/image-test.out || \
		{ grep -A2 FAIL build/tools/image-test.out; echo "IMAGE TEST FAILED (build/tools/image-test.out)"; exit 1; }
	@python3 -B tools/ImageTest/check-with-pillow.py $(IMAGE_WRITTEN) > build/tools/image-pillow.out || \
		{ cat build/tools/image-pillow.out; echo "IMAGE TEST FAILED (Pillow reads what was written differently)"; exit 1; }
	@echo "IMAGE TEST PASSED: $$(tail -n 1 build/tools/image-test.out | cut -d ' ' -f 2-)"

# libcontrols' picture and timing logic builds for the host too (with
# libdrawing and libimage): an image list's choice of pixel size, a
# picture box's placement, the disabled and selected looks, the
# tooltips' timing against a clock of the test's own, the timers' queue.
IMAGING_CONTROLS_TEST := build/tools/ImagingControlsTest
IMAGING_CONTROLS_TEST_SOURCES := $(wildcard tools/ImagingControlsTest/*.pas) \
	userland/lib/controls/Controls.ImageSizes.pas userland/lib/controls/Controls.PictureGeometry.pas \
	userland/lib/controls/Controls.ImageEffects.pas userland/lib/controls/Controls.HintTiming.pas \
	userland/lib/controls/Controls.TimerQueue.pas $(wildcard userland/lib/drawing/*.pas) \
	$(filter-out %/Image.Contents.pas,$(wildcard userland/lib/image/*.pas))

$(IMAGING_CONTROLS_TEST): $(IMAGING_CONTROLS_TEST_SOURCES)
	@mkdir -p build/tools/imaging-controls-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/ImagingControlsTest -Fuuserland/lib/controls -Fuuserland/lib/image \
		-Fuuserland/lib/drawing -Fuuserland/lib/compression -FUbuild/tools/imaging-controls-test-units -o$@ \
		tools/ImagingControlsTest/ImagingControlsTest.pas

imaging-controls-test: $(IMAGING_CONTROLS_TEST)
	@$(IMAGING_CONTROLS_TEST) > build/tools/imaging-controls-test.out || \
		{ grep -A1 FAIL build/tools/imaging-controls-test.out; echo "IMAGING CONTROLS TEST FAILED (build/tools/imaging-controls-test.out)"; exit 1; }
	@tail -n 1 build/tools/imaging-controls-test.out

# The icon theme and the pointer's pictures as the build draws them
# (userland/data/icons): every file at every size, decoding with alpha, and
# libcontrols' lookup of the size for a logical size and scale
# (Controls.IconFiles), on the host with libimage.
ICON_TEST := build/tools/IconTest
ICON_TEST_SOURCES := $(wildcard tools/IconTest/*.pas) userland/lib/controls/Controls.IconFiles.pas \
	$(wildcard userland/lib/drawing/*.pas) $(filter-out %/Image.Contents.pas,$(wildcard userland/lib/image/*.pas))

$(ICON_TEST): $(ICON_TEST_SOURCES)
	@mkdir -p build/tools/icon-test-units
	$(HOST_FPC) -Mobjfpc -O2 $(HOST_TEST_FLAGS) -vew -Futools/IconTest -Fuuserland/lib/controls -Fuuserland/lib/image \
		-Fuuserland/lib/drawing -Fuuserland/lib/compression -FUbuild/tools/icon-test-units -o$@ \
		tools/IconTest/IconTest.pas

icon-test: $(ICON_TEST) $(ICONS_STAMP)
	@$(ICON_TEST) $(ICON_OUTPUT) $(POINTER_PICTURE_OUTPUT) > build/tools/icon-test.out || \
		{ grep -A3 FAIL build/tools/icon-test.out; echo "ICON TEST FAILED (build/tools/icon-test.out)"; exit 1; }
	@tail -n 1 build/tools/icon-test.out

clean:
	rm -rf build

FORCE:
