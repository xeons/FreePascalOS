# The boot set (phase 6 of the driver framework)

<!-- summary: boot modules as built: the boot-set file and its folder on the ESP, the UEFI loader reading them into memory for the kernel, the kernel linking them before the buses make nodes with their entries at their start stages, library modules (usb-core, i8042), the load classes boot and system, what happens when a boot module is missing, damaged or refused, BUILTIN= for development images, the installer, the decisions taken where the design was silent, and the tests -->

This is phase 6 of the [driver framework](driver-framework.md) design
("Boot set: modules the boot loader loads", "Built in for development",
"Boot flow"), as built on the [module loader](module-loader.md) of
phase 5. The design says which drivers the boot set holds and that the
loader brings them; this note says how, and where the design left a
choice open, which way it went and why: as Linux does with an
initramfs and early module loading, or as NT does with its boot-start
drivers, whichever has the answer.

## The pieces

| Piece | Where |
|---|---|
| The boot modules and their classes | `kernel/modules.list` (class `boot`, `library`) |
| Library modules, dependencies, the closure | `scripts/kernel_modules.py`, `scripts/build-modules.py` |
| The boot-set file and its folder | `scripts/build-modules.py` (`write_boot_set`), the Makefile's `esp` target |
| What the kernel's build expects | generated `boot-set-modules.inc` (`ExpectedBootSetText`, `BuiltinModulesText`) |
| The loader | `boot/uefi/Loader.BootSet.pas` (called from `OsLoader.RunLoader`) |
| The hand-off | `shared/Boot.Information.pas` (version 9: `BootSetState`, `BootModules`, `MemoryRegionBootModules`) |
| Linking in the kernel | `kernel/modules/Modules.BootSet.pas` |
| Entries at their stages | `kernel/io/Io.DriverStartup.pas` (`DeferDriverStartup`, `DriverStageRegistration`) |
| Library modules at load | `kernel/modules/Modules.Loader.pas` |
| The fallback from `/lib/modules` | `kernel/modules/Modules.Requests.pas` |
| Tests | `make boot-set-qemu-test` |

## What is in it

    ahci         AHCI SATA controllers and their disks and optical drives
    virtio-blk   virtio block devices
    nvme         NVM Express controllers
    usb-core     xHCI (PCI, ACPI, dwc3), the USB bus, descriptors,
                 interfaces, power, the hub driver, the relay's USB side,
                 the USB hardware report: a library module
    sdhci        SD and eMMC hosts (PCI, ACPI, the device tree)
    usb-storage  USB mass storage (bulk-only)
    usb-hid      USB keyboards, mice and tablets
    i8042        the PS/2 keyboard and mouse ports: a library module

That is the design's list less what does not exist or is core: there is
no EHCI or DWC2 driver; the file systems are core (the design's open
question 2); a network boot's system volume is a RAM disk, so its card
needs no boot driver (below). The order is the file's and the
registration's: after the built-in drivers, SATA, virtio, NVMe, then
USB, SD cards last, so disks keep the numbers they had when all of
these were built in.

The modules are 816 KiB together (usb-core 437 KiB of it), against a
kernel of 16 MB: the "far smaller than the whole kernel" of the
design. One boot set, the generic one, is on every image, the
installed system's too (below, "Decisions").

## The build

`kernel/modules.list` gives each boot module `class boot`. The build
(`write_boot_set`) writes `build/ARCH/modules/boot/`: the boot-set
file and a copy of each boot module that is not built in. The `esp`
target replaces the ESP's `\FreePascalOS\boot\` with it. Each boot
module is in `/lib/modules/VERSION/` on the system volume too, with its
rules in the index.

The file:

    # comment lines
    interface 161E02D817282A8B
    module ahci
    module virtio-blk
    ...

`interface` is the kernel's interface version (informational: the
kernel checks each module's own manifest). Each `module NAME` is
`\FreePascalOS\boot\NAME.fmod`, read in the file's order; a library
module comes before the modules that depend on it.

The build also writes `boot-set-modules.inc` for the kernel: the boot
set it made (`ExpectedBootSetText`) and the modules built in
(`BuiltinModulesText`), so the kernel can tell a boot set that lost a
module from one that never had it.

## Library modules

xHCI is not a leaf: every USB class driver calls its transfers, and the
xHCI driver itself calls the hub driver. The boot set could not hold
xHCI as a plain module while the class drivers outside it are modules
too, so library modules, which phase 5 left for later, are built now:

- **In the list**: `library SET...` names the `[library]` sets of
  `kernel/programming-interface.list` the module carries (usb-core:
  `usb-core` and `usb-relay`; i8042: `i8042`). Its units are then not
  in the kernel (`interface-units.inc` leaves them out). A unit another
  module uses must still be in one of its library sets (`make
  kpi-check`: `Drivers.UsbPower` joined `usb-core`'s set for the HID
  driver's remote wakeup).
- **The closure** (`scripts/kernel_modules.py`): library modules are
  traversed first; a module's traversal stops at units another module
  owns; using one makes it depend on that module (which must be a
  library module). Cycles are errors. The manifest says `library` and
  `depends NAME`. `usb-storage`, `usb-hid`, `usb-video`, `usb-audio`,
  `bluetooth-usb`, `rtsx-usb`, `usb-gamepads`, `qmk-backlight` and two
  test modules depend on `usb-core`; `asus-wmi` and `acer-wmi` on
  `i8042`.
- **The build** compiles a dependent against its library modules'
  units and allows the undefined symbols they define.
- **At load** (`Modules.Loader`): a module's `depends` must be loaded
  and be library modules, or it is refused (`a library module it
  depends on is not loaded`). Undefined symbols resolve against the
  kernel's export table, then against the dependencies. A library
  module's exports are every global or weak symbol it defines in a kept
  section, at its final address, hashed as the export table is and
  sorted (two with one hash refuse the module). No `.fpos.exports`
  section: the symbol table already says it, as Linux's `__ksymtab`
  is what `EXPORT_SYMBOL` leaves in the object. `Modules.Requests`
  loads a module's dependencies before it, as `modprobe` does from
  `modules.dep`.
- **`BUILTIN=`** pulls in what a built-in module depends on
  (`BUILTIN=usb-storage` builds `usb-core` in too, said in the build's
  output), as Kconfig's `select`.

## The loader

`LoadBootSet` (`Loader.BootSet`), after the kernel image is loaded:

1. reads `\FreePascalOS\boot\boot-set` (from the server first on a
   network boot, `FreePascalOS/boot/boot-set`, and the boot volume's
   when the server has none);
2. reads each module named into pages of its own memory type
   (`LoaderMemoryTypeBootModules`), which the memory map hands over as
   `MemoryRegionBootModules`;
3. checks only that each is an ELF relocatable object of this machine;
4. lists every module in the boot information, read or not, with why
   not: missing, unreadable, no module, no memory;
5. prints `Boot set: 8 of 8 modules read, 816 KiB`, and any problem in
   red with its firmware status; with a problem it waits 3 seconds, so
   the line can be read before the kernel's console takes the screen.

No boot-set file is said in red too (`the kernel starts with its
built-in drivers only`): a kernel with every driver built in still has
a file, an empty one, so a missing file is a damaged boot volume.

On arm64 the boot module regions are cleaned to the point of coherency
before the caches go off for the hand-off, like the kernel and the RAM
disk. A native boot (the Pi 5's firmware, no UEFI loader) zeroes the
boot information: no boot set, which the arm64 default (`BUILTIN=all`)
does not need.

## The kernel

`RecordBootSet` (phase 0, beside the RAM disk) copies the loader's list
and the boot module regions. `LinkBootSet` runs at the start of
`Io.Startup.InitializeBuses`, before the first start stage (the input
devices', which PS/2 starts in) and before any bus makes a node:

- each module the loader read is linked by the module loader as any
  module (`LoadBootSetModule`): the ELF checks, **the signature**, the
  manifest and interface version, the relocations; its log line ends
  `from the boot set`;
- **its entries wait for their stages**: a module linked before an
  entry's stage has run registers the entry with `Io.DriverStartup`
  (`DeferDriverStartup`), checking and registering in one step under
  its lock; a module loaded later (every one from `/lib/modules`) has
  them called at once, as before. The `register` entries run at the
  new `DriverStageRegistration`, right after `RegisterBuiltinDrivers`,
  so a boot module's drivers register where the built-in ones were and
  bind as the buses make their nodes; the platform xHCI and SD hosts
  start at `io-system-started`, the port watchers at `threads`, as
  their built-in calls did. This is Linux's split: a built-in driver's
  initcall runs at its level, a module's init at load;
- what does not link is said, each with why (`[bootset] ahci: not on
  the boot volume (\FreePascalOS\boot\ahci.fmod)`, `refused: the
  signature does not verify`, `built into this kernel`, `disabled by
  driver.disable=`), and the modules the build expected that the file
  did not name; then a summary: `linked 8 of the 8 modules the loader
  passed in 30 ms`;
- the files' pages go back to the page allocator (the linked modules
  are copies in the module area).

`driver.builtin-only` links none; `driver.disable=NAME` skips that
module (and its node says Disabled, as in phase 5).

### When a boot module is missing or refused

- **The boot pass falls back to `/lib/modules`.** A boot module the
  boot set did not bring is loaded from the system volume when one of
  its devices is there (class `boot` modules are demand modules at the
  boot pass), or always when no rule names it (`i8042`, which has no
  node). A damaged USB driver on the ESP therefore costs nothing once
  the system volume is reachable without it, as udev loads what the
  initramfs lacked once the root is mounted.
- **When there is no system volume**, the storage summary
  (`Processes.SystemVolumeWait`, after `rootwait=`) is followed by the
  boot set's problems again (`WriteBootSetProblems`): the screen then
  says which driver is missing (`[bootset] ahci: not on the boot
  volume`) under the disks it saw, and the kernel keeps waiting for a
  volume rather than stopping, as before. Nothing hangs silently.
- **A bad signature is always refused**, as for any module; an
  unsigned boot module links with a warning unless
  `driver.require-signature` is set.

## The installer and the installed system

`make-usb-image.sh`, `make-disk-image.sh` and `make-installer-image.sh`
copy the ESP directory whole, so every image has `\FreePascalOS\boot`.
The installer's live system keeps the ESP's files in
`/var/cache/installer/esp`, and `Installation.BootFiles` copies the
whole `\FreePascalOS` folder (but `options.txt`, `menu.txt` and the
reports) to the new ESP: the installed system has the same boot set.
`make install-test` checks the installed ESP has the boot-set file and
every module it names, and boots the installed system (from virtio-blk)
with them; `make installer-image-test` checks the live image carries
them.

## Built in for development

`make BUILTIN=ahci,usb-storage` builds those (and `usb-core`, which
`usb-storage` depends on) into the kernel; the boot set then holds the
rest. `BUILTIN=all` builds every module in, the boot set empty (arm64's
default). Built-in boot modules are left out of the file, and the
kernel says `built into this kernel` if a stale file names one.
`make boot-set-qemu-test` passes on such an image with
`scripts/test-boot-set.py --storage-only` (the failure boots assume
`ahci` and `usb-hid` are boot modules).

## Decisions

Where the design was silent or left a choice:

- **One generic boot set everywhere, the installed system too** (open
  question 1). The installer copies the live image's set rather than
  writing one per machine: 816 KiB is little on a 256 MiB ESP, a disk
  moved to another machine (or its controller switched from RAID to
  AHCI) still boots, and nothing has to guess the machine's storage
  path. Linux's distributions ship a generic initramfs too unless told
  to make a host-only one (`dracut --hostonly`). A per-machine set stays
  possible: the file is a list, the kernel links what it names.
- **Classes `boot` and `system`.** `boot` is the boot set; the old
  always-loaded class (the Framework EC, AMD's PMC: drivers with no
  node of their own) is now `system`, as NT's `SERVICE_SYSTEM_START`
  next to `SERVICE_BOOT_START`.
- **The loader does not verify signatures.** One verifier, the kernel's
  module loader, checks boot modules as any module; the loader only
  sees that a file is a module of this machine, to name a wrong file
  early. Linux's boot loaders leave the initramfs's modules to the
  kernel as well (Secure Boot's chain covers the kernel; the kernel
  covers its modules).
- **The loader reads the modules; it does not link them.** Linking
  needs the kernel's export table and its memory, so the loader only
  hands over the files, as a Linux boot loader hands over an initramfs
  and unlike NT's loader, which links boot-start drivers itself.
- **Linked before the first stage, registered at their own.** The boot
  set links at the start of `InitializeBuses`, the kernel's equivalent
  of the initcalls of built-in drivers, and each entry runs at the
  stage its built-in call had; a boot module behaves as when it was
  built in.
- **What the build expected is in the kernel.** The kernel knows its
  own boot set, so a missing file or line is named (Linux cannot say
  which module an initramfs lacked).
- **A missing boot module is not fatal.** The boot goes on; the module
  falls back to the system volume's copy when the volume is reachable,
  and is named under the storage summary when it is not.
- **Network boot.** The loader fetches the boot set from the server
  like the kernel, falling back to the boot volume's; the network card
  needs no boot module because the system volume is the RAM disk the
  loader fetched. The design's "network card drivers when booting from
  the network" has nothing to do yet.
- **mmc-core, virtio-pci, hid-core stay in the kernel** as library
  units: they serve drivers on both sides (the Wi-Fi SDIO path, virtio's
  other devices, I2C and Bluetooth HID), and moving them into library
  modules buys nothing for the boot set.

## Left for later

- A per-machine boot set written by the installer, with the generic one
  as a boot menu fallback (the design's proposal for question 1).
- The boot set on arm64 hardware: arm64 builds every module in until a
  board has loaded one (phase 5); `BUILTIN=` on arm64 builds the boot
  set (zero warnings) but no arm64 machine has linked it.
- Replacing a boot module while running is phase 7 (unload).

## Tests

`make boot-set-qemu-test` (`scripts/test-boot-set.py`, QEMU q35 with
KVM when there, 10 boots, 44 checks):

- the system volume on AHCI, virtio-blk, NVMe, a USB stick and an SD
  card (SDHCI 3.00): the loader read the whole set, the kernel linked
  every module from the loader's copies with its signature verified,
  the system volume is on that disk, the shell starts, no boot module
  is loaded again from the system volume; on AHCI the USB keyboard's
  driver and PS/2 are from the boot set;
- `ahci.fmod` removed, the system disk on AHCI (`rootwait=2`): the
  loader and the kernel name it with its path, no system volume, and
  the storage summary names it again;
- `usb-hid.fmod` removed: named, then loaded from `/lib/modules` by the
  boot pass for the USB keyboard, the shell starts;
- `usb-storage.fmod` with a damaged signature and a USB stick attached:
  refused naming the signature, the system volume's copy loads for the
  stick;
- `sdhci.fmod` overwritten with text: the loader says it is no module,
  the kernel names it, the other seven link;
- no boot-set file: the loader says so, the kernel names the eight
  modules its build expected, and under the storage summary `ahci:
  missing`.

`make module-loader-qemu-test` (36 checks) checks the boot set linked
from the boot set beside the boot pass's modules, and that nothing else
loaded; `make module-rules` collects the boot modules' rules from their
link-time check like any module's.
