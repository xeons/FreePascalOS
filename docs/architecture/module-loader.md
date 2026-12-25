# The module loader (phase 5 of the driver framework)

<!-- summary: driver modules as built: the module list, .fmod files (ELF relocatable, manifest, entries, Ed25519 signature), the export table and interface version, the module area, linking at load, demand loading from /lib/modules and its index, /dev/modules and drivers modules/load, the decisions taken where the design was silent, and the tests -->

This is phase 5 of the [driver framework](driver-framework.md) design
("Modules", "Boot flow", "Security"), as built. The design says what a
module is; this note says how the build makes one, how the kernel
links it, and where the design left a choice open, which way it went
and why (in Linux's direction wherever Linux has one:
`kernel/module/main.c`, `kernel/module/signing.c`, `scripts/mod/`,
`modprobe`).

## The pieces

| Piece | Where |
|---|---|
| The module list | `kernel/modules.list` |
| Module closure, ownership, built-in defines | `scripts/kernel_modules.py` |
| The build: plan, compile, link, strip, manifest, entries, signature, index, export table | `scripts/build-modules.py` |
| ELF checks | `kernel/modules/Modules.ElfImage.pas` |
| Section layout | `kernel/modules/Modules.Layout.pas` |
| Symbols and relocations (amd64, arm64) | `kernel/modules/Modules.Relocation.pas` |
| Manifest and index text | `kernel/modules/Modules.Manifest.pas`, rules through `kernel/io/Io.MatchRuleText.pas` |
| The export table | `kernel/modules/Modules.ExportTable.pas` (generated `build/ARCH/kernel-generated/exports.s`) |
| The module area | `kernel/modules/Modules.Area.pas` |
| Signature verification | `kernel/cryptography/Cryptography.Ed25519.pas` (with `Cryptography.Curve25519Field`, `Cryptography.Sha512`) |
| Loading | `kernel/modules/Modules.Loader.pas` |
| Demand loading, `/dev/modules` | `kernel/modules/Modules.Requests.pas` |
| The command | `drivers modules`, `drivers load NAME` (`userland/commands/administration/drivers.pas`) |
| Tests | `make module-loader-host-test`, `make module-loader-qemu-test`, `make kernel-crypto-test` |

## The module list

`kernel/modules.list` names each module:

    module usb-audio
    description USB audio class devices
    arch amd64
    roots Drivers.UsbAudio
    entry usb-drivers Drivers.UsbAudio RegisterUsbAudioDriver
    rule usb usb:ic01isc01

- **roots**: the units the module is built from. The module is its
  roots and every driver unit they reach without crossing a library
  unit (`[library]` sets in `kernel/programming-interface.list`). A
  unit two modules reach is an error: it must become a library. This
  makes phase 4's groups exact: `kpi-check`'s groups are now the
  modules (`module usb-audio`), the rest still directories.
- **entry STAGE UNIT ROUTINE**: what `Io.BuiltinDrivers` would call,
  and when: `register` (with the drivers' registration) or one of
  `Io.DriverStartup`'s stages (`modules-loaded` among them). A module
  loaded after its stage ran
  (every one loaded from disk) has its entries called at load, in
  order, after its units' initialization.
- **class**: `demand` (the default: loaded when a device matches a
  rule), `boot` (loaded by the boot pass whatever the devices) or
  `disabled` (only by name).
- **rule BUS TEXT [device]**: the module's drivers' match rules, as
  `FormatMatchRule` writes them (`usb:ic01isc01`, `pci:v8086d2725`,
  `acpi:PNP0C14`, `hdaudio:v10EC`), with `device` for a USB device
  driver's rule (it matches the device, not its interfaces). They are
  not written by hand: `make module-rules` boots the system, loads every
  module by name and writes the rules the loader says the index lacks
  (below, "Loading"), so the drivers' own tables are the source, as
  Linux's `modpost` makes `modules.alias` from the `MODULE_DEVICE_TABLE`s.
  Free Pascal's tables are mostly built at registration, not static
  data in the object, so they are read from the running drivers rather
  than from the files.
- **firmware**, **depends**: carried into the manifest (no module
  depends on another yet: libraries are in the kernel, below).
- **arch**: the architectures the module exists on.
- **test unsigned | bad-signature | unknown-symbol | outside-kpi**: the
  loader's test modules, built broken on purpose.

`Io.BuiltinDrivers` stays the one place naming drivers. Each module's
uses and registration lines there sit under `{$ifdef BUILTIN_NAME}`
(`BUILTIN_USB_AUDIO`), from `builtin-modules.inc`, which the build
writes.

### The modules

On amd64 there are 36 modules (and the loader's five test modules),
loaded from `/lib/modules`; on arm64 every one is built in.

| Subject | Modules |
|---|---|
| Ethernet | `e1000`, `rtl8139`, `rtl8168`, `rtl8125`, `virtio-net` |
| Wi-Fi | `iwlwifi`, `rtw88`, `rtw89`, `mt76`, `ath10k` |
| Bluetooth | `bluetooth-usb` |
| Sound | `hd-audio` (the controller, the codec drivers and its hardware report reader), `ac97`, `usb-audio` |
| Displays and GPUs | `bochs`, `virtio-gpu`, `amdgpu` (with its report reader) |
| Cameras, card readers | `usb-video`, `rtsx-usb` |
| Security | `tpm-crb`, `tpm-tis`, `mei` |
| Laptop platform | `acpi-wmi`, `asus-wmi`, `wmi-bmof`, `acer-wmi`, `acer-wireless`, `intel-vbtn`, `soc-button-array`, `ucsi-acpi` |
| Thermal and sensors | `acpi-fan`, `int3400`, `int3403`, `proc-thermal`, `k10temp` |
| SMBus | `i801` |

The libraries they share became library units of the KPI list:
`realtek-gigabit` (the r8169 family's common part), `wireless-helpers`
(byte helpers and MediaTek's block-ack, reorder and message units,
which rtw88 uses too), `tpm-core`, `wmi-core`, `int340x`, and virtio's
used ring joined `virtio-pci`.

Still built in on amd64, and why:

- **the boot set** (phase 6): storage (AHCI, NVMe, virtio-blk, SDHCI),
  USB (xHCI, hub, mass storage, HID) and the PS/2 keyboard, which the
  system volume and the first input need;
- **drivers whose order against another matters**: `usb-gamepads` and
  `qmk-backlight` must be registered before `hid` (among equal ranks
  the earlier registered wins), and AMD's `acp-pdm` after HD Audio (so
  the codec's input stays `/dev/audioin`); a module registers when it
  loads, so these wait for ranking that does not depend on
  registration order;
- **Intel's GPU driver**, which takes the firmware's pipes over in the
  console step (`DriverFlagConsoleOnly`) rather than a framebuffer in a
  BAR; a late takeover of the pipes the firmware lit is still to be
  written. Bochs's display, whose BAR holds the firmware's framebuffer,
  takes the console's display over when its module loads (below);
- **I2C, GPIO and the touchpad** (`designware-i2c`, `intel-lpss-i2c`,
  `amd-gpio`, `intel-gpio`, `i2c-hid`, `hid-sensor-hub`): demand
  drivers in the design, but the I2C and GPIO controllers' nodes make
  their children as they start, and the user-mode I2C and GPIO grants
  (U4) are tested against them at boot; they move with the boot set's
  work on supplier links;
- **the platform's core** (the ACPI drivers of `Io.AcpiCoreDrivers`,
  the embedded controllers, AMD's PMC, the Framework platform, USB4,
  the watchdogs, RNGs, serial ports, the device tree's platform
  drivers): the core in the design, or called through the platform's
  operations tables before any volume is there;
- **test drivers** (the runtime power test, the IOMMU self test, the
  GPIO simulator, the simulated radio, the virtual gamepads, the USB
  isochronous test binding), which the tests start at boot.

## The build

`BUILTIN=` (a list of module names, or `all`) says which modules are
built into the kernel; the default is none on amd64 and all on arm64
(below). For each kernel build, `scripts/build-modules.py`:

1. **plan**, before the kernel compiles: writes `builtin-modules.inc`;
   writes `interface-units.inc`, the KPI and library units the kernel
   must carry for its modules whether or not a built-in driver uses
   them (so every KPI symbol exists to export); and removes stale
   objects of units that are now in a module from the kernel's object
   directory.
2. the kernel's units compile (a second pass after many units were
   invalidated: units in a cycle can be left recording each other's
   old checksums, which the kernel's link does not mind but a module
   compiled against them would);
3. **build**: the interface version and the export table; then each
   module not built in:
   - compiled against the kernel's `.ppu` files through a generated
     root unit (`FposModuleRoots`, in a folder of its own: compiled
     where they lie, the roots would have the kernel's units beside
     them compiled again); the compile must produce exactly the
     module's units;
   - its units linked with `ld -r`, with a generated object holding
     `.fpos.init`;
   - stripped (`--strip-debug --strip-unneeded`), so only the symbols
     relocations need are left;
   - its undefined symbols checked against the export table (a module
     using something the kernel does not export fails the build, as
     `modpost` does);
   - `.fpos.manifest` added and `.fpos.signature` filled;
   - installed into `build/ARCH/modules/lib/modules/VERSION/` with
     `modules.index`.

`make system-disk` copies that folder to `/lib/modules/VERSION/` (the
version is `shared/SystemVersion.pas`'s).

### The file

A `.fmod` is an ELF relocatable object of the target (`ET_REL`), with:

- the units' code and data sections (FPC's per-routine sections);
- `.fpos.init` (allocated, relocated with the rest): `"FINI"`, version
  1, a count, then records of {kind, stage, routine address}: 1 a
  unit's initialization (`INIT$_$UNIT`), 2 its finalization (kept for
  unload, phase 7), 3 an entry (its stage's index);
- `.fpos.manifest` (not allocated): the module's index entry, text;
- `.fpos.signature` (not allocated, 80 bytes): `"FSIG"`, version 1,
  algorithm 1 (Ed25519), two reserved bytes, the key's id (8 bytes:
  the start of SHA-256 of the public key), the 64-byte signature.

The signature covers **the whole file with the 80 signature bytes
zeroed**. Linux appends its signature after the module; keeping it in
a section means the file stays a valid ELF object any tool reads, and
the loader finds it the same way as the other sections. `.fpos.exports`
is not used: there are no library modules yet.

### Manifest and index

Both are lines of words (`Modules.Manifest`): `interface HEX`,
`module NAME`, `file NAME.fmod`, `class`, `depends`, `firmware`,
`rule BUS TEXT [device]`, `description ...`, `#` comments.
`modules.index` is every module's entry after one `interface` line;
a module's manifest is its own entry. Rules are read back by
`ParseMatchRule` (`Io.MatchRuleText`), the inverse of
`FormatMatchRule`, so the index and the drivers' tables are one
language. `make module-loader-host-test` round-trips every rule kind.

### Signing keys

The build signs with `build/signing/module-signing.secret` (Ed25519,
made on the first build, its public half beside it) or with the file
`MODULE_SIGNING_KEY=` names. The public key and its id are part of the
export table, so the kernel trusts the key of the build it came from,
as Linux's `certs/signing_key.pem` built into `vmlinux` (and as Linux,
a key the build made itself unless one is given).

## The export table

Every symbol `kpi-check` allows a module (whole KPI units, the
routines and variables a partial unit lists, their RTTI and init
tables, the library units, the runtime's helpers): 29,954 on amd64.
`Modules.ExportTable` reads it from `KERNEL_EXPORT_TABLE` in
`.rodata`:

    "KEXP", version 1, interface version (64 bits), count,
    public key (32 bytes), key id (8 bytes),
    entries sorted by hash: FNV-1a 64 of the name, address

**Hashes, not names.** Free Pascal's names carry the unit, the
routine and every parameter's type: the names would be 960 KB, the
hashes are 460 KB. The build refuses two names with one hash, and
checks each module's undefined symbols by name against the table it
writes, so a lookup by hash is exact for every module the build made.
A foreign module with a name that is not exported but hashes like one
would link to the wrong symbol: such a module is unsigned, or signed
by another key, and is refused under `driver.require-signature`.

**The interface version** is Linux's `vermagic`: the first 64 bits of
SHA-256 over `Unit:interface CRC:indirect CRC` of every KPI and
library unit's `.ppu` (and `system`, `objpas`). A module whose
manifest says another version is refused. Changing a KPI unit's
interface changes it; changing an implementation does not.

## The module area

`0xFFFFFFFFC0000000` to `0xFFFFFFFFFF000000`, above the kernel image
(`0xFFFFFFFF80000000`) and within 2 GB of all of it, so FPC's `PC32`
calls and `32S` addresses reach the kernel (the design's requirement;
Linux's `MODULES_VADDR` on x86-64 is the same place). Blocks are
whole pages, first fit from a list of free ranges (`Modules.Area`).

A block is mapped read-write, not executable, from fresh zeroed pages
(the kernel's general pages, so a refused module's are freed again),
filled and relocated, then each region gets its final protection
(`module_enable_rodata_ro`, `module_enable_x`):

| Region | Contents | Protection |
|---|---|---|
| code | executable sections, then the arm64 veneers | read, execute |
| read-only data | read-only allocated sections, then arm64's address table | read |
| data | writable sections, then NOBITS (`.bss`) | read, write, not executable |

Regions start on page boundaries, so no page is both writable and
executable (W^X), and nothing is writable after relocation but data.

## Loading

`LoadModuleFromMemory` (`Modules.Loader`), one load at a time (the
loader's mutex, `module_mutex`), in `load_module`'s order:

1. the file is an ELF relocatable object of this machine, with sane
   section and symbol tables (`elf_validity_cache_copy`'s checks);
2. the signature: no signature, or a key the kernel does not have,
   loads with a log line unless `driver.require-signature` is set; a
   signature that does not verify is **always** refused (Linux: a
   module with a bad signature is rejected even when signatures are
   not enforced, `-EKEYREJECTED`);
3. the manifest: present, one module, the name asked for, this
   kernel's interface version;
4. the layout (`layout_and_allocate`) and the block, the allocated
   sections copied, NOBITS left zero;
5. the symbols (`simplify_symbols`): every undefined one from the
   export table, weak undefined ones to 0, common symbols refused (FPC
   makes none; Linux refuses them too). An unknown symbol is refused
   naming it; when its unit has no exported symbol at all, the line
   names the unit as outside the KPI (`unit PROCESSES.INIT is not in
   the KPI`);
6. the relocations (`apply_relocations`), each checked for range as
   Linux's `apply_relocate_add` does (amd64: 64, PC32, PLT32, 32, 32S,
   PC64; arm64: the ABS, PREL, MOVW, ADR, LDST, CALL26/JUMP26 and GOT
   families, calls out of range through veneers, GOT references through
   a table of the module's own);
7. `.fpos.init` checked (every routine inside the module's code);
8. the protections;
9. the module is listed, then its units' initialization runs, then its
   entries.

A failure at any step frees the block and everything else the load
took: nothing half-loaded stays. After the entries, every driver the
module registered is checked against its manifest: a rule the index
does not have is logged (`driver audio has rule usb ..., which its
index entry does not have`), because the index would then never load
the module for such a device (Linux's `modpost` makes the aliases from
the tables, so it cannot drift; here the list is written by hand and
checked at load instead).

Modules are not unloaded: their drivers stop and start as the device
manager says, their code stays. Unload, with rundown and the grace
period, is phase 7.

### The console's display

The console step (`Drivers.Displays`) starts the driver whose device
holds the firmware's framebuffer before the firmware's display is
registered, so that driver's display is display 0. A module loads
after that step, when display 0 is already the firmware's framebuffer
without a driver. So a driver registering a display on the firmware
display's memory takes that display over (`RegisterDisplay`, through
the display hold's reattach: `display: taken over from the firmware by
its driver`) instead of making a second display on the same memory,
which is what Linux's aperture helpers do for a DRM driver loaded after
`efifb` or `simpledrm`. Bochs does this.

## Demand loading

`Modules.Requests` plays udev and `modprobe`:

- **The boot pass**, once the system volume is chosen and before the
  first program starts (`Processes.Init`, udev's coldplug before the
  login): `/lib/modules/VERSION/modules.index` is read, every `boot`
  module loaded, then every node is looked up and the `demand` modules
  whose rules match it loaded. The nodes left without a driver that a
  new driver matches are offered again (`OfferNodeToNewDrivers`) and
  bound; their `[devices]` lines are written again, since the boot
  list was written before the modules were there.
- **Later devices**: the device manager tells an offer hook each node
  a bus offers (after its own matching). The hook only queues the
  node's id (a spin lock and an event: buses offer with their own
  locks held), and the `ModuleRequests` thread looks it up the same
  way. A USB device plugged in brings its class driver's module.
- **Matching** builds a driver description from the index rule and
  asks the device manager whether it matches the node, exactly as
  binding will (`DriverMatchesNode`). Like modaliases, the index may
  load a module whose driver then declines; it never misses one whose
  rule matches.
- A module is loaded once; one that fails is marked failed and not
  tried again for every device (`drivers load` tries again).
- Registering a driver once binding has started takes the binding
  lock, so a module's entry can register while buses bind
  (`RegisterDeviceDriver`).

- **By name** (Linux's `request_module`): `RequestModule` (a KPI
  routine) loads the index's module now, for what needs a driver no
  device brought. The `modules-loaded` start stage runs after the boot
  pass, before the first program, for such callers: the tests' virtual
  camera (`driver.test=usb-virtual`) has no node and asks for
  `usb-video` there.

Options: `driver.builtin-only` (no module is loaded), `safemode`
(none by demand: the built-in drivers only, as the design's safe
mode), `driver.disable=NAMES` (these modules are never loaded; their
drivers' names in the same option still disable the drivers, and a
node a disabled driver would have bound says so as before),
`driver.require-signature`.

## /dev/modules and the drivers command

Reading `/dev/modules` lists the loaded modules (name, address, size,
signed or not, how many drivers) and then the index's others
(`available`, `failed`, `disabled`, with their class and rule count).
Writing `load NAME` loads the index's module by name; it needs root
(the device is `rw-r--r--`). `drivers modules` and `drivers load NAME`
are the command's side.

## What is built in, and why

- **Libraries stay in the kernel.** The design has library modules
  (`.fpos.exports`) for units several drivers share. Every library
  unit is carried by the kernel instead (`interface-units.inc`) and
  exported with the KPI. Loading libraries as modules needs module to
  module symbol resolution and dependency order, which only pays once
  the libraries themselves are worth leaving out of the image; the
  manifest's `depends` is there for it.
- **arm64 builds every module in** (`BUILTIN=all`). Its relocations,
  veneers and GOT slots are checked by the host test (decoded
  instruction by instruction), but no arm64 machine has loaded a
  module yet; the Pi boots with the drivers in its image until one
  has.
- **The boot set** (storage and USB as boot modules the loader passes)
  is phase 6: today the drivers the system volume needs are built in,
  so `/lib/modules` can be read at all.

## Tests

- `make module-loader-host-test` (host): the amd64 link of sample
  objects compared byte for byte with GNU ld's at the same base, the
  arm64 link decoded instruction by instruction, refusals (out of
  range, unknown symbols, common symbols, bad sections, 16 malformed
  ELF variants), index parsing and 10 bad indexes, 35 rule round trips
  and 6 invalid rules; with the built modules present it also links
  each `.fmod` and compares it with GNU ld's (250 checks).
- `make kernel-crypto-test` (host): Ed25519 verification on RFC
  8032's tests 1 to 3 and altered signatures, keys and messages, and S
  equal to L.
- `make module-loader-qemu-test` (QEMU, two boots, 33 checks): the
  loader up, the index read, the boot pass loading `bochs`, `e1000` and
  `i801` for q35's devices and nothing else, the network configured;
  `module-test` linked in
  the module area, signature verified, its entry reading its relocated
  data; a second load not loading; the unsigned module loading with a
  warning; the bad signature, the unknown symbol and the unit outside
  the KPI refused with their lines; `usb-video` loading with its
  driver; a USB audio device plugged in through the monitor bringing
  `usb-audio` by its rule and binding; then, with
  `driver.require-signature` and the audio device there from the
  start, `usb-audio` loaded by the boot pass (coldplug) and its node's
  `[devices]` line saying it started, and the unsigned module refused;
  in both boots no driver registered a rule its index entry lacks.
- `make module-rules` is no test but the rules' source: it boots,
  loads every module by name and writes the rules the loader names into
  `kernel/modules.list`.
