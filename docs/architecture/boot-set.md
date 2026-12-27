# The boot set (phase 6 of the driver framework)

<!-- summary: boot modules as built: the boot-set file and its folder on the ESP, the UEFI loader reading them into memory for the kernel, the kernel linking them before the buses make nodes with their entries at their start stages, library modules (usb-core, i8042), the load classes boot and system, what happens when a boot module is missing, damaged or refused, BUILTIN= for development images, the installer and this machine's boot set (written at install from the devices, kept up to date by the driver service, the generic set the boot menu's second choice), the decisions taken where the design was silent, and the tests -->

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
| The hand-off | `shared/Boot.Information.pas` (version 9: `BootSetState`, `BootModules`, `MemoryRegionBootModules`; version 10: `BootSetKind`, `BootSetFileName`) |
| This machine's set | `userland/lib/devices/Devices.BootSets.pas`, `Installation.BootFiles`, `DriverService.BootSet`, `devices drivers boot-set` |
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
no DWC2 driver (EHCI is part of `usb-core`, so a USB disk on an EHCI
port is a boot volume too); the file systems are core (the design's open
question 2); a network boot's system volume is a RAM disk, so its card
needs no boot driver (below). The order is the file's and the
registration's: after the built-in drivers, SATA, virtio, NVMe, then
USB, SD cards last, so disks keep the numbers they had when all of
these were built in.

The modules are 816 KiB together (usb-core 437 KiB of it), against a
kernel of 16 MB: the "far smaller than the whole kernel" of the
design. The generic boot set is on every image; an installed system
boots a set of its own, written from its devices, with the generic one
kept beside it as the boot menu's second choice (below, "This
machine's boot set").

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

With a set written for this machine (below) the build's other boot
modules are *left out*, not missing: one line names them (`[bootset]
left out of this machine's boot set: virtio-blk nvme ...`), they count
as no problem, and the summary says `this machine's boot set, 6 of the
build's left out`; a module read from another file than `boot-set`
is named after the time (`(boot-set.generic)`).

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
reports) to the new ESP, then writes this machine's boot set over the
copied one, which stays as `boot-set.generic` (below, "This machine's
boot set").
`make install-test` checks the installed ESP has this machine's
boot-set file, the generic one and every module they name, and boots the installed system (from virtio-blk)
with them; `make installer-image-test` checks the live image carries
them.

## This machine's boot set

The design's answer to its open question 1, as built: the installer
writes a boot set for the machine it runs on, from the devices the live
system drives (the disk it installs to among them), and keeps the
generic one beside it:

    \FreePascalOS\boot\boot-set          this machine's: a "machine"
                                        line, then its modules
    \FreePascalOS\boot\boot-set.generic  the build's, as the medium had it
    \FreePascalOS\menu.txt               timeout = 0: the first choice
                                        at once; the second, "with the
                                        generic boot set", adds
                                        bootset=generic

`Devices.BootSets` chooses: a boot module of the generic set stays when
one of its drivers drives a device here (the device manager's module
list, each copy's `Nodes`), when it has no rules in `modules.index`
(`i8042`: no device of its own to judge it by), or when a module that
stays depends on it (`usb-core` for `usb-hid`); the rest are left out,
and the file says which and why each stays (`# ahci: drives 1
device`). On a q35 machine installing onto virtio-blk from an AHCI
medium without USB that is `ahci virtio-blk i8042`.

The loader reads `boot-set` as before; a `machine` line marks the set
(`BootSetKind`), and its line says so: `Boot set: this machine's, 3 of
3 modules read`. The kernel option `bootset=NAME` reads
`boot-set.NAME` instead (`Boot set: \FreePascalOS\boot\boot-set.generic
(bootset=)`), and `boot-set` when there is no such file (said in red);
the boot menu's second choice is that option. A module the set left out
that a device turns out to need is loaded from `/lib/modules` by the
boot pass, as any missing boot module; the disk the system volume is
on is the one that has to be in the set, and the generic choice covers
a disk moved to another machine or a controller switched to another
mode.

**After driver changes.** The driver service (`DriverService.BootSet`,
on its boot record thread) reads the module list at each look; when the
modules driving devices change (a module loaded from `/lib/modules` for
a disk controller or a USB keyboard the set left out, `drivers load`, a
swap or reload), it writes the set again with what drives devices now
added (`driverservice: this machine's boot set now has usb-core
usb-hid`). It only adds: a module the set had stays though it drives
nothing this boot (a disk unplugged for one boot keeps its driver); a
module the generic set no longer names is dropped. An image that was
never installed keeps the generic set: only a set with a `machine` line
is touched. The module files are not rewritten: both sets use the
ESP's `NAME.fmod`, which the installer copied.

`devices drivers boot-set` (and `drivers boot-set`) shows the boot
volume's set, the generic one and what this machine's would hold now;
`drivers boot-set machine` writes this machine's now (an image made
with `make-usb-image.sh` and installed by hand), `drivers boot-set
generic` makes the generic one the boot set again (root).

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

- **A boot set for the machine, the generic one beside it** (open
  question 1, the design's proposal). At first the installer copied the
  live image's set; it now writes one from the machine's devices, as
  `dracut --hostonly` makes a host-only initramfs from the running
  system, and keeps the generic set as the boot menu's second choice,
  as distributions keep a generic "rescue" initramfs entry. A disk
  moved to another machine, or a controller switched from RAID to AHCI,
  boots with that choice. Chosen by the devices each module drives (the
  device manager's list), not by guessing the storage path: every
  storage and input module that drives something stays, which is the
  disk's controller and the keyboard's.
- **The set grows, never shrinks, after the installation.** The driver
  service adds what comes to drive devices and keeps what the set had,
  so an absent device costs at most a module's link time; removing a
  module would turn one boot with a disk unplugged into a boot without
  its driver.
- **No new boot information beyond the kind and the file name**
  (version 10): the loader tells the kernel the set is the machine's,
  so the build's other modules are not reported missing; the rest of
  the hand-off is as before.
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
- **arm64 hardware builds everything in.** arm64 builds every module
  in (`BUILTIN=all`, an empty boot set) and stays so: its boards boot
  from one SD card or disk whose controller is known per board, the
  device tree names it, and no arm64 machine needs a choice of storage
  drivers at boot; `BUILTIN=` on arm64 still builds the boot set (zero
  warnings) for when a board needs one.
- **mmc-core, virtio-pci, hid-core stay in the kernel** as library
  units: they serve drivers on both sides (the Wi-Fi SDIO path, virtio's
  other devices, I2C and Bluetooth HID), and moving them into library
  modules buys nothing for the boot set.

## Review (after)

A second pass after phase 6, by a reviewer who had not built it,
against UEFI, Linux 7.3.7 (`init/initramfs.c`, `kernel/module/main.c`'s
`resolve_symbol`, `depmod` and `modules.dep`, udev's coldplug) and the
user's laptops.

### What matches

- **The loader against UEFI.** Each file is opened, sized with
  `GetInfo` and read with one `Read` whose byte count must be the
  file's (a short read is an error, as for the kernel); a missing file
  is `EFI_NOT_FOUND` (named as missing), a file too large for memory is
  `EFI_OUT_OF_RESOURCES` (named as no memory), the boot-set file is
  refused above 64 KiB. The pages are `AllocatePages` of the
  OS-defined type `0x80000005`, which the final memory map hands over
  as `MemoryRegionBootModules`, like the kernel's and the RAM disk's
  types; a file that is no module goes back to the firmware at once.
  The parser of the boot-set file reads only within the file, takes
  names of `a-z 0-9 -` shorter than 48 bytes, and at most 32 modules
  (the rest named); a module's path is built in a bounded buffer. A
  network boot asks the server first and falls back to the boot volume
  only on `EFI_NOT_FOUND` (HTTP 404, a TFTP error), as for the kernel.
- **The kernel side.** The boot information's version must be 9 (else
  the kernel panics naming the incompatible loader). Every module the
  loader read goes through the module loader's full checks, signature
  included, so the loader's lack of one is covered. The files' pages
  are freed once, after the link, only within the memory map's boot
  module ranges and only while they are still `PageUsageGeneral`; the
  link order is the file's, which the build writes with each library
  before its dependents (`ordered_by_dependencies`). Each entry runs at
  the stage of its built-in call: `register` at the new registration
  stage after `RegisterBuiltinDrivers`, PS/2 at `input`, the USB class
  drivers at `usb-drivers`, the platform hosts at `io-system-started`,
  the port watchers at `threads` (a controller bound later starts its
  watcher itself, `WatchersMayRun`). A missing storage module is said
  by the loader (red, 3 s), by the kernel at the link, and again under
  the storage summary when no volume comes; the kernel keeps waiting
  for a volume, as before, rather than hanging silently.
- **Dependencies.** The build finds a module's `depends` from the units
  it uses (modpost's way), refuses a dependency on a module that is no
  library and circles between libraries, and lets a dependent's
  undefined symbols be only the kernel's exports or its dependencies'
  (a symbol reached through a library's library fails the build). At
  load, the kernel's table is searched first, then the dependencies in
  the manifest's order; a dependency not loaded or not a library
  refuses the module. `Modules.Requests` loads the dependencies first,
  as `modprobe` does from `modules.dep`, and `BUILTIN=` builds a
  module's libraries in with it.
- **Linux's initramfs.** `populate_rootfs` unpacks the initramfs the
  boot loader handed over, and its `/init` (udev) coldplugs the devices
  there (`udevadm trigger`), loading what it has; after `switch_root`
  the real root's udev coldplugs again and loads what the initramfs
  lacked. The boot set and the boot pass are the same two steps: the
  linked set, then the index's rules for every node. `request_module`
  (a `modprobe` by alias) is `RequestModule`.
- **The game controllers' hosts (8caaa883).** Set up once: the built-in
  virtual controllers' entry at the input stage calls
  `InitializeGamepadHosts` first, on the start-up thread, before any
  module can load; the USB transport's later call returns at once (an
  `AtomicExchange` on a flag). No other caller.
- **Interrupt level and Free Pascal.** The new code runs on the start-up
  or module thread; `DeferDriverStartup`'s spin lock covers only the
  check and the table, never a call; loops are signed or `while`
  loops, no function reads a constant of its name.

### What was wrong, fixed

- **The Raspberry Pi 4 SD card had no boot set**
  (`make-pi-sd-image.py`): the UEFI loader said the boot volume had lost
  its boot set and waited 3 s at every standalone boot (arm64 builds
  every module in, so its file names none, but a missing file is a
  damaged volume). The card now carries `FreePascalOS/boot`.
- **A stage the start-up passes over never ran its modules' entries.**
  The watchdog stage is skipped when a watchdog is there already; it
  stayed "not run", so `DeferDriverStartup` took every module's entry
  for it, the boot set's and every later module's, for a stage that
  never came. `PassDriverStartup` now marks it run and calls the
  modules' entries (not the built-in routines), as a module's init
  always runs. No module has such an entry today.
- **The kernel took the loader's base and size on trust.** A module
  whose file is not inside the memory map's boot module ranges is not
  linked (`not linked: the loader did not put it in boot module
  memory`), and `LinkBootSet` runs once (a second call would have read
  the pages it gave back).
- **Messages.** A boot-set file longer than the loader takes counts as
  read (the modules past the limit were said to be missing because "the
  loader read no boot set"); an unreadable file on a kernel with every
  boot module built in no longer lists an empty set as missing; and
  with no system volume the storage summary now lists the modules
  `driver.builtin-only` or `driver.disable=` kept out too, which
  explain a missing disk as well as a missing file (they were left out,
  so `driver.builtin-only` on a default image waited for a volume with
  no reason given).
- **Tests added**: `usb-core.fmod` removed (its dependents refused for
  it, the boot pass loads it from `/lib/modules`, then them, in that
  order) and `driver.builtin-only` (nothing linked, the storage summary
  says why).

### Differences kept

- **Resolution only against the declared dependencies.** Linux's
  `resolve_symbol` searches every loaded module's exports and refuses a
  module exporting a symbol another already exports
  (`verify_exported_symbols`). Here a dependent sees only the kernel and
  its `depends`, and symbols are unit-qualified Pascal names whose
  units the build gives one module each, so two modules cannot export
  one symbol; only a hash collision inside one library is checked (the
  kernel's table is hash-only too, 64-bit FNV-1a).
- **No reference counts on libraries yet**: Linux's `ref_module` keeps
  a library loaded while a dependent is; nothing unloads before phase 7.
- **The kernel does not reorder the boot-set file.** The build writes
  each library first; a hand-written file in the wrong order refuses the
  dependents, which then fall back to `/lib/modules` (where
  `Modules.Requests` orders them).
- **One generic set, and a missing boot module not fatal**, are safe:
  every storage path of the user's machines is in the set (below), the
  fallback covers what is not needed for the system volume, and what is
  needed is named on the screen. Linux's generic initramfs (dracut
  without `--hostonly`) makes the same choice; with `--hostonly` a
  moved disk does not boot, which the generic set avoids.
- **`driver.builtin-only` links no boot module**, as the design's table
  says ("no modules at all"): on an image without `BUILTIN=` it leaves
  no storage driver. It is a diagnosis option, now explained on the
  screen; `safemode` keeps the boot set.
- **arm64's order**: with `BUILTIN=` on arm64 the boot set registers
  AHCI before virtio-blk, where the built-in table registers virtio-blk
  first; volumes are found by UUID, and arm64 builds everything in.
- **A disabled library**: `driver.disable=usb-core` makes its
  dependents "refused" at the link and "not there" at the boot pass;
  the wording names the library either way.

### The laptops' boot paths

| Machine | System volume | Boot set modules it needs | Input before the volume |
|---|---|---|---|
| Acer Spin SP111-31 (Apollo Lake) | eMMC on SDHCI 8086:5ACC (or the USB stick on xHCI 5AA8) | `sdhci` (the PCI slot table names 5ACC; `mmc-core` is in the kernel), or `usb-core` + `usb-storage` | PS/2 keyboard: `i8042` (ACPI PNP0303 nodes bound by the built-in ACPI core drivers, the hooks from the module at the registration stage); the touchscreen and the sensor hub are I2C, demand modules from the volume |
| Asus E210MA (Gemini Lake) | eMMC on SDHCI 8086:31CC, or the stick | `sdhci`, or `usb-core` + `usb-storage` | PS/2 keyboard (`i8042`; `asus-wmi` depends on it and loads from the volume); the I2C touchpad is a demand module |
| Framework Laptop 16 (AMD) | NVMe, or the stick | `nvme`, or `usb-core` + `usb-storage` | the keyboard and numpad modules are USB HID (`usb-hid`); a plain USB device on a USB4 port needs no connection manager, so `usb4` (a demand module) is only needed for a stick behind a USB4 dock |
| MSI Raider GE76 12UE (Alder Lake) | two Samsung NVMe drives (144D:A80C, A808), VMD off | `nvme` | the SteelSeries keyboard is USB HID (`usb-hid`) |

**Intel VMD and RST** have no driver: with VMD switched on in the
firmware (RST mode), the NVMe drives sit behind the VMD device
(8086:467F on Alder Lake) and no driver sees them, as before phase 6.
The GE76 as tested (Linux's `lspci` on it) has VMD off. A VMD driver
would have to be a boot module, as Linux's `vmd` must be in the
initramfs.

None of these needs I2C HID before the system volume: nothing asks for
input before the volume is mounted, and the touch devices load with the
boot pass.

## Left for later

- Nothing of the design's: arm64 hardware is decided above, and a
  boot module is replaced while running as any module is, by phase 7's
  swap (`drivers reload`; the system volume's driver is refused, as for
  any module).

## Tests

`make boot-set-qemu-test` (`scripts/test-boot-set.py`, QEMU q35 with
KVM when there, 15 boots, 60 checks):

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
- `driver.builtin-only` (`rootwait=2`): nothing linked, no system
  volume, and the storage summary says the option kept `ahci` out;
- `usb-core.fmod` removed, a USB keyboard and stick: `usb-storage` and
  `usb-hid` refused for the library they depend on, the boot pass loads
  `usb-core` from `/lib/modules`, then both;
- `usb-storage.fmod` with a damaged signature and a USB stick attached:
  refused naming the signature, the system volume's copy loads for the
  stick;
- `sdhci.fmod` overwritten with text: the loader says it is no module,
  the kernel names it, the other seven link;
- no boot-set file: the loader says so, the kernel names the eight
  modules its build expected, and under the storage summary `ahci:
  missing`.

Also: this machine's set (ahci and i8042, the generic one as
`boot-set.generic`): the loader reads it as the machine's, the kernel
links both and leaves the other six out without a problem, the USB
keyboard's `usb-core` and `usb-hid` load from `/lib/modules`, the driver
service adds them to the set and says so, `drivers boot-set` shows both
sets, `drivers boot-set generic` puts the generic one back;
`bootset=generic` reads `boot-set.generic` and links all eight;
`bootset=nosuch` is said and `boot-set` read. `make install-test`
checks the installed ESP's set is the machine's (`ahci`, `virtio-blk`,
no NVMe, SD or USB storage), `boot-set.generic` and every module it
names, `menu.txt`'s two choices, and that the installed system boots
the machine's set with nothing missing.

`make module-loader-qemu-test` (36 checks) checks the boot set linked
from the boot set beside the boot pass's modules, and that nothing else
loaded; `make module-rules` collects the boot modules' rules from their
link-time check like any module's.
