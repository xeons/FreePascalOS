# Boot sequence

<!-- summary: UEFI boot, the boot menu, network boot -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Boot sequence

1. **Firmware** loads `\EFI\BOOT\BOOTX64.EFI` (the loader;
   `BOOTAA64.EFI` on AArch64, see "The AArch64 port").
2. **Loader** (`boot/uefi/OsLoader.pas`):
   - records the GOP framebuffer, the ACPI RSDP and the SMBIOS entry
     point,
   - reads `\FreePascalOS\options.txt` and `\FreePascalOS\kernel.elf`
     (or fetches them, and the system image, from a server: see
     "Network boot"), shows the boot menu if the boot volume has one
     (see "The boot menu") and copies the kernel's segments into one
     physically contiguous block,
   - reads the boot set: `\FreePascalOS\boot\boot-set` and the
     driver modules it names (storage, USB, PS/2), which the kernel
     links before it has a disk; a missing or damaged one is named on
     the screen (see [boot-set.md](boot-set.md)),
   - allocates the boot information record and a 64 KiB boot stack,
   - builds page tables: the physical memory window (never executable),
     an identity mapping of the same range, and the kernel image (4 KiB
     pages, per-segment permissions: see "Kernel memory protection"),
   - captures the memory map into the boot information record and exits
     boot services,
   - loads CR3, switches to the boot stack and jumps to the kernel.
3. **Kernel phase 0** (`KernelEntryPoint`, interrupts disabled): debug
   output, processor tables, memory management, object and process managers,
   HAL, scheduler. The boot code becomes the idle thread.
4. **Kernel phase 1** (a system thread): starts the drivers and the
   system threads, runs the self tests (and the debug shell with
   `kshell`), then starts the first user program and waits for it.
   A failed self test stops the system with a panic naming the check,
   except the timing checks (`CheckTiming`: how late a sleep, timer or
   wake-up was, a timer's measured rate, tick and slice counts): on a
   real machine a firmware's management interrupt or a driver busy at
   start can delay those, so they log a `timing warning` and the boot
   goes on, as Linux warns instead of halting. `selftest.strict`, and
   `test-exit` (every automated test run), make them failures again.
   A wake-up that never comes (a sleep over a second late, a thread
   that never runs) is always a failure.
5. **The first program** is the service manager (`/bin/servicemanager`),
   unless `init=` names another (the tests' `init=/bin/coretest`; a
   system volume without the manager gets `/bin/sh`). It starts the
   services of the boot mode: in graphical mode (the default) the
   display server, then the session (the login window, then the user's
   desktop) and a login on the serial console; in text mode
   (`mode=text`) a login on the console. See "Startup, services and
   sessions".

`options.txt` is the place for kernel options that last: the system
settings service edits its words in place for the Control Panel's
Processors page (`isolcpus=`, `realtimelimit=`; `Util.BootOptions`, see
"The Control Panel"), on the writable boot volume the system mounts
under `/volumes`; a Raspberry Pi started by its firmware has
`cmdline.txt` instead, edited the same way.

The loader tags its own allocations with OS-reserved UEFI memory types
(`0x80000001`-`0x80000004`), so the memory map tells the kernel exactly which
pages hold the kernel image, boot data, page tables and the RAM disk.

The boot data pages hold the boot information record (with the memory
map), the boot stack and, after a native boot, a copy of the device tree.
Once phase 1 has run the self tests, everything start-up needed from the
record has been copied or used (options, memory map, firmware tables,
framebuffer, RAM disk; the AArch64 clock copies the firmware's time at
its first reading), so `Memory.BootDataReclaim` gives the boot data pages
back to the page allocator - all but the boot stack, which is the boot
processor's idle thread's for good, and the device tree, which the
drivers keep using (`[memory] Boot data given back: 16 KiB (kept: boot
stack 64 KiB)`). The boot information must not be used after that.

### The boot menu

`\FreePascalOS\menu.txt` on the boot volume, when there is one, is a menu
of kernel options the loader shows before loading the kernel
(`Loader.BootMenu`): for a machine whose options cannot be edited where it
stands - a PC booted from a USB stick while a new graphics driver is
tried, which needs a way back to the firmware's framebuffer. Each line is
`TITLE | OPTIONS`; the options of the choice taken are added to the
command line (`Loader.Options.AppendOptions`), after options.txt's (or
the network boot server's). A line without `|` is a setting: `timeout =
SECONDS`, how long the first choice waits (5 by default; 0 starts it at
once without showing the menu). Blank lines and `#` lines are ignored; at
most 9 choices. The menu is printed on the firmware's console with a
countdown; keys come from its simple text input (`Uefi.TextInput`,
polled every 50 ms): 1-9 take that choice, Enter the first, any other key
stops the countdown. Keys pressed before the menu showed are dropped. The
USB stick (`make usb-image`) carries `boot/usb/menu.txt`: see "Trying
drivers on a real PC".

### Network boot

The loader can take everything but itself from a server, so a rebuild
on the development machine takes effect at the next reset of the board
(the Raspberry Pi 4 workflow, see "Trying it on a Raspberry Pi 4"; the
Pi 5 boots natively over TFTP from its EEPROM bootloader instead, see
"Trying it on a Raspberry Pi 5"). It boots from the network
(`Loader.NetworkBoot`)

- when the firmware loaded it by HTTP boot (its device path ends in the
  URI it came from),
- when the firmware loaded it by PXE (the PXE client holds the DHCP
  answer: the server's address and the boot file's name),
- when `options.txt` on its boot volume says `netboot=URL`, with URL
  `http://host[:port]/path/` or `tftp://a.b.c.d/path/` - the usual setup:
  the loader on the SD card, nothing to change on the network's DHCP
  server.

The base URL is the directory holding `EFI/` and `FreePascalOS/` (for a
boot file `.../EFI/BOOT/BOOTAA64.EFI` the part before `EFI/`). From it
the loader reads `FreePascalOS/options.txt` (if the server has one it
replaces the boot volume's options), `FreePascalOS/kernel.elf` and
`FreePascalOS/system.img`, and puts `netboot=<base URL>` first on the
kernel command line. If the network or the kernel cannot be had it falls
back to the boot volume; without a system image the kernel uses its
disks as usual.

Everything goes through the firmware's network stack, so it works before
any driver of ours does (the Pi's GENET driver is untested):

- **The interface** (`Loader.NetworkInterface`): the handle with
  EFI_IP4_CONFIG2_PROTOCOL the loader came from, else the first. The
  firmware binds its network stack only to devices it boots from, so the
  loader connects the drivers to the network cards, or to every device,
  when there is none. Without an address the loader sets the interface's
  policy to DHCP (the firmware keeps that setting) and waits up to 30
  seconds. edk2's network drivers since 2024 also need EFI_RNG_PROTOCOL
  (the Pi has its RNG; QEMU's virt machine needs `-device
  virtio-rng-pci`).
- **HTTP** (`Loader.HttpTransfer`, EFI_HTTP_PROTOCOL): a fresh child of
  the interface's HTTP service binding for each file, GET, the headers
  first (no body) so the size is known from Content-Length, then the body
  straight into its memory, polling the client until each piece is done
  (20 seconds without progress is an error). A host name works where the
  firmware's DNS does; an address is safer.
- **TFTP** (`Loader.TftpTransfer`, the PXE client's Mtftp): the size with
  the `tsize` option, then the file in 1468-byte blocks. The PXE client
  is started with the interface's address (`SetStationIp`) rather than
  its own DHCP, which ignores offers that name no boot file - what a
  home router sends. Without a gateway the server must be on the same
  network; the port is always 69.

The system image is read into pages of the loader's memory type
`0x80000004`, reported as `MemoryRegionRamDisk`, and handed over in
`TBootInformation.RamDiskPhysicalBase`/`RamDiskSizeInBytes` (since boot
information version 5; both zero otherwise, so x86-64 and disk boots are
unchanged). The kernel never gives those pages away (they count as
driver memory) and `Drivers.RamDisk` offers them as the block device
`ramdisk0`: writable, its changes lost at reset. Its partition is scanned
like any disk's, and the system volume is an FPOSROOT volume on the RAM
disk in preference to one on a disk (`Processes.Paths`), unless `root=`
names another, or `rootpartition=GUID` names the GPT partition (an
installed system's options.txt does: docs/architecture/installer.md). The image is the whole 64 MiB system disk; the Pi in ACPI
mode has 3 GiB, of which the firmware gives the image any free range.

**Waiting for the system volume.** When there is none yet, the first program waits for one
(`Processes.SystemVolumeWait`): up to `rootwait=SECONDS` (30 by default;
0 under `test-exit` unless given), saying once that it waits and looking
again whenever a volume is mounted (`FileSystem.Volumes.
WaitForVolumeArrival`) or every 250 ms, since a USB stick may come late
(port power, link training, hubs). If none comes it writes the storage
it saw - every block device and volume with its label, then each xHCI
controller with its ports that have something on them (connected,
enabled, power, speed, link state, the device), from
`Drivers.Xhci.WriteUsbPortSummary` - so a photograph of the screen says
why.

**A compressed RAM disk.** The image is served compressed: a Raspberry
Pi 5's EEPROM bootloader fetches it over TFTP at about 230 KB/s and gives
up on a file after 60 s (`TFTP_FILE_TIMEOUT`), which cut the plain
64 MiB image off at 14 MB. Of its 64 MiB only 24 MiB are not zero (ext4
leaves its free blocks zero, mke2fs writes a fresh sparse file), and
those are the files themselves. `make served-system-image` writes
`build/<arch>/system-disk.img.xz` (`xz -6 -T0 --check=crc32`: 4.9 MB,
about 21 s at that speed; `xz -9` saves 70 KB more, gzip -9 makes
7.6 MB, about 33 s). `SYSTEM_IMAGE_COMPRESSION=gzip` serves
`system-disk.img.gz`, `none` the plain image; the network boot targets,
the Pi 5 boot files and the native and network boot tests take it.
Neither loader looks inside: the UEFI loader fetches the file into its
RAM disk pages and the Pi's firmware passes the initramfs on untouched,
so the kernel gets the compressed bytes.

`Drivers.RamDiskDecompression`, called by `Drivers.RamDisk` in phase 1
(MMU and caches on; the native stub runs with the data cache off, which
would make it many times slower), tells the format by its magic
(`Compression.MemoryImages`: xz `FD 37 7A 58 5A 00`, gzip `1F 8B`; zstd
`28 B5 2F FD` is recognized and refused), takes the decompressed size
from the format (the xz index, read from the footer back; gzip's ISIZE
trailer, or `ramdisksize=MIB` for an image over 4 GiB), allocates that
many physically contiguous pages, decompresses into them and frees the
pages of the boot memory map's `MemoryRegionRamDisk` region. It logs
`[ramdisk] xz image: compressed 4.7 MiB -> 64.0 MiB in N ms, checksum
verified; 4776 KiB of the compressed copy freed` (1.5 s in QEMU's
emulated Cortex-A76); a damaged image is reported and no RAM disk is offered (the
disks' system volume is used instead). The same path serves the UEFI
network boot (x86-64 and AArch64) and the device tree initrd.

The decoders are the freestanding part of libcompression
(`userland/lib/compression`, on the kernel's unit path; no heap, no
strings, the caller's 40 KiB workspace): `Compression.XzDecoder` (stream
header and footer, index, block headers, each block's CRC-32 or CRC-64;
LZMA2 as the only filter, no BCJ, no SHA-256), `Compression.Lzma2Decoder`
(chunks: stored, LZMA with state, property and dictionary resets),
`Compression.LzmaDecoder` and `Compression.RangeDecoder` (the LZMA
decoder over a flat output that is its own dictionary, every distance
and length checked), `Compression.GzipDecoder` and
`Compression.BufferInflate` (deflate into a flat buffer, sharing the
streaming decoder's Huffman tables, `Compression.HuffmanDecoding`), and
`Compression.CyclicRedundancy` (CRC-32, also behind
`Compression.Checksums`, and CRC-64). On the host they decode the 64 MiB
xz image in about 0.4 s (`-Cr`), xz's own tool in 0.17 s.
`make decompression-test` (in `make test`) checks them over fixtures
Python's lzma and gzip write at build time
(`tools/DecompressionTest/make-fixtures.py`): random, disk-like, text,
tiny and empty data, several blocks with and without sizes in their
headers, stream padding, truncated streams, damaged checks and data,
junk after a gzip member, a BCJ filter, an SHA-256 check and a zstd
frame.

`scripts/netboot-serve.py` (`make pi-netboot-serve`) serves a build:
`EFI/` and `FreePascalOS/` from the ESP directory (names matched without
regard to case, as on FAT), `FreePascalOS/system.img` from the
compressed system disk image and `FreePascalOS/options.txt` from `NETBOOT_OPTIONS=file`
(else the ESP's, if any). It reads each file at each request, so it
never needs restarting; HTTP/1.0 with Content-Length on port 8000 (no
root), and with `TFTP=1` a built-in TFTP server (`blksize`, `tsize`,
block numbers wrapping past 65535) on port 69, which needs root. It
prints the machine's addresses and the `netboot=` line to use.
`make arm64-netboot-test` (`scripts/test-arm64-netboot.sh`, not in
`make test`) boots QEMU's virt machine at EL2 with a boot volume holding
only the loader and `options.txt`, once over HTTP from netboot-serve.py
and once over TFTP from QEMU's own server, and checks that the kernel,
the served options and the system image came over the network, that the
system volume is `/ramdisk0p1` and that user mode ran. The firmware's
own PXE or HTTP boot of the loader is not tested: QEMU's edk2 offers no
network boot option on the virt machine.
