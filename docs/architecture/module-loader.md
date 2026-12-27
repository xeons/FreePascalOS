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
  order, after its units' initialization; a boot set module, linked
  before the stages, has each called at its stage ([boot-set.md](boot-set.md)).
- **class**: `demand` (the default: loaded when a device matches a
  rule), `boot` (the boot set: also on the ESP, read by the UEFI loader
  and linked before the system volume is there; at the boot pass one
  the boot set did not bring loads as a demand module,
  [boot-set.md](boot-set.md)), `system` (loaded by the boot pass
  whatever the devices; `boot` before phase 6) or `disabled` (only by
  name).
- **library SET...**: a library module, carrying those `[library]`
  sets of `kernel/programming-interface.list` instead of the kernel;
  the modules using its units depend on it and link against its
  symbols (`usb-core`, `i8042`; [boot-set.md](boot-set.md), "Library
  modules").
- **safe**: loaded in safe mode too (the kernel option `safemode`:
  the boot set and these only): the input drivers outside the boot set
  and what they need (i2c-hid, designware-i2c, intel-lpss-i2c,
  amd-gpio, intel-gpio). Carried into the manifest as `safe`
  (driver-framework.md, "As built (phase 8)").
- **rule BUS TEXT [device]**: the module's drivers' match rules, as
  `FormatMatchRule` writes them (`usb:ic01isc01`, `pci:v8086d2725`,
  `acpi:PNP0C14`, `hdaudio:v10EC`, `sdio:v02D0dA9BF` for an SDIO
  card's function node), with `device` for a USB device
  driver's rule (it matches the device, not its interfaces). They are
  not written by hand: `make module-rules` boots the system, loads every
  module by name and writes the rules the loader says the index lacks
  (below, "Loading"), so the drivers' own tables are the source, as
  Linux's `modpost` makes `modules.alias` from the `MODULE_DEVICE_TABLE`s.
  Free Pascal's tables are mostly built at registration, not static
  data in the object, so they are read from the running drivers rather
  than from the files.
- **firmware**: carried into the manifest. **depends** is not written
  in the list: the build finds it (a module using a library module's
  units) and writes it into the manifest and the index.
- **arch**: the architectures the module exists on.
- **test unsigned | bad-signature | unknown-symbol | outside-kpi**: the
  loader's test modules, built broken on purpose.

`Io.BuiltinDrivers` stays the one place naming drivers. Each module's
uses and registration lines there sit under `{$ifdef BUILTIN_NAME}`
(`BUILTIN_USB_AUDIO`), from `builtin-modules.inc`, which the build
writes.

### The modules

On amd64 there are 50 modules (and the loader's five test modules),
loaded from `/lib/modules`, and since phase 6 the boot set's eight
(below) and two test drivers' (`runtime-power-test`, `usb-iso-test`);
on arm64 every one of its modules is built in
(three are amd64's only: `intel-gpu`, `framework-platform`, `amd-pmc`;
three arm64's only: `iproc-rng200`, `hdmi-audio`, `cadence-gem`).

| Subject | Modules |
|---|---|
| Ethernet | `e1000`, `rtl8139`, `rtl8168`, `rtl8125`, `virtio-net` |
| Wi-Fi | `iwlwifi`, `rtw88`, `rtw89`, `mt76`, `ath10k` |
| Bluetooth | `bluetooth-usb` |
| Sound | `hd-audio` (the controller, the codec drivers and its hardware report reader), `ac97`, `usb-audio` |
| Displays and GPUs | `bochs`, `virtio-gpu`, `amdgpu` (with its report reader), `intel-gpu` |
| Input | `usb-gamepads`, `qmk-backlight`, `acp-pdm` (AMD's digital microphones) |
| I2C, GPIO, touchpads, sensors | `amd-gpio`, `intel-gpio`, `designware-i2c`, `intel-lpss-i2c`, `i2c-hid`, `hid-sensor-hub` |
| Platform | `framework-platform` (the Framework laptops' EC, its cells, `framework_laptop`), `amd-pmc`, `usb4`, `virtio-rng`; arm64: `iproc-rng200`, `hdmi-audio`, `cadence-gem` |
| Cameras, card readers | `usb-video`, `rtsx-usb` |
| Security | `tpm-crb`, `tpm-tis`, `mei` |
| Laptop platform | `acpi-wmi`, `asus-wmi`, `wmi-bmof`, `acer-wmi`, `acer-wireless`, `intel-vbtn`, `soc-button-array`, `ucsi-acpi` |
| Thermal and sensors | `acpi-fan`, `int3400`, `int3403`, `proc-thermal`, `k10temp` |
| SMBus | `i801` |

The libraries they share became library units of the KPI list:
`realtek-gigabit` (the r8169 family's common part), `wireless-helpers`
(byte helpers and MediaTek's block-ack, reorder and message units,
which rtw88 uses too), `tpm-core`, `wmi-core`, `int340x`,
`designware-i2c-core` (the DesignWare controller's core, which the ACPI
platform driver and `intel-lpss-pci` register controllers with, as
Linux's `i2c-designware-core`), `hid-sensor-core`, `qmk-via`,
`ethernet-phy` (GENET and the Cadence GEM), and virtio's used ring
joined `virtio-pci`.

Still built in on amd64, and why:

- **the boot set** was until phase 6: storage (AHCI, NVMe,
  virtio-blk, SDHCI), USB (xHCI with the hub, mass storage, HID) and
  PS/2 are boot modules now, which the UEFI loader reads from the ESP
  ([boot-set.md](boot-set.md));
- **what the design puts in the core** (`driver-framework.md`, "Core:
  always in the kernel image"): "the ACPI embedded controller's
  operation region handler, which AML needs before most of the
  namespace can be evaluated" (`Io.AcpiCoreDrivers` with the EC, AC,
  battery, buttons, lid, LPS0 and the other ACPI core devices); "the
  firmware framebuffer console and the serial debug port, so a failure
  before any driver is loaded can still be seen" (the serial ports'
  discovery is the same unit as the console's UART, so the ports for
  programs stay with it); "the hardware watchdog's feeder and the
  critical-temperature shutdown path, which must not depend on anything
  that can be restarting" (the i6300ESB and BCM2835 watchdog drivers,
  which the feeder drives from the watchdog stage);
- **arm64's buses and clocks the Pi's boot needs** (built in there in
  any case): the device tree's platform bus, RP1, the PCIe host, the
  VideoCore mailbox, the DMA controller, RP1's fan and PWM (the board
  clocks unit drives the fan) and GENET (started at the I/O stage by a
  function the kernel calls);
- **test drivers** (the IOMMU self test, the GPIO simulator, the
  simulated radio, the virtual gamepads), which the tests start at
  boot; the runtime power test and the USB isochronous test binding
  became demand modules in phase 6 (they use the USB stack's units,
  now `usb-core`'s), their rules written by hand since they register
  nothing without `driver.test=`.

**Ranking does not depend on registration order.** A module registers
when it loads, so the driver chosen for a node must not depend on who
registered first. As Linux's buses decide: among rules of one rank a
rule with conditions beats one without, a USB rule naming the vendor
beats a class rule (an id match over a class match), and only rules
alike in everything fall to the order. The HID driver's rule is the
generic fallback (`hid-generic`): a node it holds is bound again when a
module brings a driver whose rule outranks it (`Modules.Requests`, as
`__hid_bus_driver_added` reprobes what `hid-generic` holds). Sound's
input names are given by a rule (`Io.AudioInput`: the codec's input
first, then digital microphones, then a headset), not by who
registered first; an input that arrives earlier in that order moves
the others along.

**The platform thread's providers** (`framework-platform`, `amd-pmc`)
have no node of their own to match (Linux loads them by DMI and ACPI
aliases): they are `system` class modules (`boot` before phase 6), loaded in every boot pass,
each finding out whether its machine is there. The platform thread
starts a controller or idle device registered after its own start
(`Power.PlatformProviders.SetProviderAddedHook`).

**Intel's GPU** loads after the console step, as i915 does after
`efifb`: when one of its BARs holds the firmware framebuffer it holds
the firmware's display for its node
(`Drivers.DisplayHolds.RemoveConflictingFirmwareDisplay`, Linux's
`aperture_remove_conflicting_pci_devices`), then reads back the state
the firmware left in the pipes (`intel_modeset_setup_hw_state`) and
takes the lit pipe over as after a restart, the console moved onto it.
If the takeover fails the firmware's framebuffer is the console's
display again; a GPU whose BARs do not hold the firmware framebuffer
is left to the firmware.

**Controllers that make children** (an I2C bus's devices, a sensor
hub's collections) are modules too: the boot pass loads until nothing
more loads (at most eight rounds), so the nodes a controller makes as
its module's driver starts have their modules loaded and are bound
before the first program, as Linux's deferred probe and udev's
coldplug settle.

Regions start on page boundaries, so no page is both writable and
executable (W^X), and nothing is writable after relocation but data.

## Loading

`LoadModuleFromMemory` (`Modules.Loader`), one load at a time (the
loader's mutex, `module_mutex`), in `load_module`'s order but for the
first two steps:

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
   sections copied, NOBITS left zero. The block's addresses are taken
   next fit in the module area (`Modules.Area.TakeRange`: from where
   the last block ended, from the area's start again once its end is
   reached), so a freed copy's addresses are not given to another copy
   until the area wraps around. With first fit a later copy was placed
   over a freed one, and a stale value of the freed copy (a return
   address after `HandleNvmeInterrupt`'s `QueueDeferredCall`, left in a
   4096-byte heap block that was given out again without clearing) fell
   into the new copy's data and kept it at its unload
   (recovery-pks-qemu-test, once in several runs);
5. the symbols (`simplify_symbols`): every undefined one from the
   export table, then from the library modules its manifest depends on
   (which must be loaded), weak undefined ones to 0, common symbols refused (FPC
   makes none; Linux refuses them too). An unknown symbol is refused
   naming it; when its unit has no exported symbol at all, the line
   names the unit as outside the KPI (`unit PROCESSES.INIT is not in
   the KPI`);
6. the relocations (`apply_relocations`), each checked for range as
   Linux's `apply_relocate_add` does (amd64: 64, PC32, PLT32, 32, 32S,
   PC64; arm64: the ABS and PREL data forms, ADR and ADRP, the LDST and
   ADD low 12 bits, CALL26/JUMP26, CONDBR19, TSTBR14, LD_PREL_LO19 and
   the GOT pair, calls out of range through veneers, GOT references
   through a table of the module's own; no MOVW form, which Free Pascal
   and GNU as do not make here: refused by type);
7. `.fpos.init` checked (every routine inside the module's code);
8. the protections;
9. a library module's exports collected (its defined global symbols,
   sorted by name hash), its symbol table read (`add_kallsyms`), the
   module listed, then its units' initialization runs, then its
   entries (or, for a boot set module, each at its start stage).

Where it differs from Linux, and why:

- **The ELF checks come before the signature.** Linux checks the
  signature first, on the bare file length, so that nothing parses a
  file before it is verified. Here the signature is a section, so the
  section table is read to find it: `OpenModuleImage` bounds-checks
  every header, table and string before anything is used (the host
  test feeds it 20 malformed variants), and nothing else of the file is
  read before the signature verifies. Since an unsigned module loads by
  default, these checks are the only guard for any file, not only for
  the signature's search.
- **The entries run under the loader's mutex** (and the index lock of
  `Modules.Requests`, which loads hold too). Linux runs a module's init
  after dropping `module_mutex` (the module is `COMING`). Both mutexes
  are recursive, so an entry may call `RequestModule` on its own thread;
  devices it makes are only queued for the requests thread. The one
  circle is the binding lock: an entry takes it to register its
  drivers, so a driver's start (which runs under it) must not wait for
  the index or loader lock. `RequestModule` refuses there with a log
  line (`DeviceBindingIsHeldHere`); no caller does it.
- **An arm64 call with an addend that needs a veneer is refused**
  (Linux makes a PLT entry per symbol and addend); FPC and GNU as make
  calls with no addend.
- **amd64 refuses a field that is not zero** before writing it, as
  Linux's `apply_relocate_add` does ("existing value is nonzero"): RELA
  keeps the addend in the record, so a nonzero field is a relocation
  applied twice or a file that is not what its relocations say.

A failure at any step frees the block and everything else the load
took: nothing half-loaded stays. After the entries, every driver the
module registered is checked against its manifest: a rule the index
does not have is logged (`driver audio has rule usb ..., which its
index entry does not have`), because the index would then never load
the module for such a device (Linux's `modpost` makes the aliases from
the tables, so it cannot drift; here the list is written by hand and
checked at load instead).

Modules are unloaded and swapped since phase 7 (`drivers unload`,
`drivers reload`, `drivers rollback`; each load is a copy with a copy
number and its file's hash, its references and a state): its devices
are let go or moved, its unit finalizations run in reverse, a grace
period passes, the stacks and the kernel's memory are scanned for
pointers into it, and then its heap arena, block, thunks and tables
are given back, or the copy is kept and reported
([driver-framework-recovery.md](driver-framework-recovery.md), "As
built (phase 7)").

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
  login): `/lib/modules/VERSION/modules.index` is read, every `system`
  module loaded (and every `boot` module no rule names that the boot
  set did not bring), then every node is looked up and the `demand`
  and `boot` modules whose rules match it loaded, each after the
  library modules it depends on. The nodes left without a driver that a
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
- **The best driver whatever the load order.** Modules load one at a
  time, each with its devices bound before the next (phase 8's last
  known good), so a node that several of the pass's modules match
  waits until the last of them has been loaded or has failed
  (`NodeAwaitsWantedModule`), and is then bound by the best ranked of
  their drivers. Before, QEMU's USB audio device went to the generic
  `usb-audio`, whose module happened to load first, and its
  vendor-specific test driver `usb-iso-test` had to take it from a
  started driver afterwards. udev loads every module a modalias names
  before Linux binds, and Linux's driver core never takes a bound
  device back for a later driver; ranking here is NT's (the best
  ranked driver of all candidates), so the choice is made before the
  first start.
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
node a disabled module would have bound says so as before: a disabled
stand-in description with the module's index rules registers for it,
so the node is Disabled naming the module, as with a built-in driver),
`driver.require-signature`.

## /dev/modules and the drivers command

Reading `/dev/modules` lists the loaded modules (name, address, size,
signed or not, how many drivers) and then the index's others
(`available`, `failed`, `disabled`, with their class and rule count).
Writing `load NAME` loads the index's module by name; it needs root
(the device is `rw-r--r--`). `drivers modules` and `drivers load NAME`
are the command's side.

## What is built in, and why

- **Libraries stay in the kernel but two.** The design has library
  modules for units several drivers share. Phase 6 built them for the
  boot set (`usb-core`, `i8042`: [boot-set.md](boot-set.md), "Library
  modules"); every other library unit is carried by the kernel
  (`interface-units.inc`) and exported with the KPI.
- **arm64 builds every module in** (`BUILTIN=all`). Its relocations,
  veneers and GOT slots are checked by the host test (decoded
  instruction by instruction), but **loading on real arm64 hardware is
  untested**: no arm64 machine, QEMU's or the Pi 5, has loaded a
  module yet. The Pi boots with the drivers in its image until one has.
  `ARCH=arm64 BUILTIN=` builds the 50 modules with no warning and
  `kpi-check` finds no violation; the host test links each and decodes
  every relocated field (64673 checks), and that kernel passes QEMU
  virt's boot test (EL1, EL2, `max`, GICv3) with its loader up and its
  export table read. It loads no module there: modules come from the
  system volume, and an arm64 system disk needs its C runtime (mlibc),
  which the review did not build.
- **The boot set** (storage, USB and PS/2 as boot modules the loader
  passes) is phase 6: [boot-set.md](boot-set.md).

## Tests

- `make module-loader-host-test` (host): the amd64 link of sample
  objects (`tools/ModuleLoaderTest/sample-*.s`) compared byte for byte
  with GNU ld's at the same base, the arm64 link decoded instruction by
  instruction (every type the loader applies), refusals (out of
  range, unknown symbols, common symbols, bad sections, 20 malformed
  ELF variants), index parsing and 10 bad indexes, 35 rule round trips
  and 6 invalid rules; with the built modules present it also links
  each amd64 `.fmod` and compares it with GNU ld's, and links each
  arm64 one (built with `ARCH=arm64 BUILTIN=`) and decodes every
  relocated field (13605 checks with amd64's modules, 78278 with both).
- `make kernel-crypto-test` (host): Ed25519 verification on RFC
  8032's tests 1 to 3 and altered signatures, keys and messages, S
  equal to L, and keys that are no canonical encoding or of small
  order.
- `make module-loader-qemu-test` (QEMU, two boots, 36 checks): the
  loader up, the index read, the boot pass loading `bochs`, `e1000` and
  `i801` for q35's devices and the system class modules
  (`framework-platform`, `amd-pmc`), the boot set linked from the
  loader's copies, and nothing else, the network
  configured; `module-test` linked in the module area, signature
  verified, its entry reading its relocated data, its back trace naming
  its two routines with the module; a second load not loading; the unsigned module loading with a
  warning; the bad signature, the unknown symbol and the unit outside
  the KPI refused with their lines; `usb-video` loading with its
  driver; a USB audio device plugged in through the monitor bringing
  `usb-audio` by its rule and binding; then, with
  `driver.require-signature` and the audio device there from the
  start, `usb-audio` loaded by the boot pass (coldplug) and its node's
  `[devices]` line saying it started, and the unsigned module refused;
  in both boots no driver registered a rule its index entry lacks.
- `make module-rules` is no test but the rules' source: it boots,
  loads every module by name and writes the rules the loader names
  (those of the boot pass's modules too) into `kernel/modules.list`.

## The review against Linux (after phase 5)

A second pass compared the loader with Linux 7.3.7 line by line
(`kernel/module/main.c`, `strict_rwx.c`, `signing.c`,
`arch/x86/kernel/module.c`, `arch/arm64/kernel/module.c` and
`module-plts.c`, `drivers/hid/hid-core.c`). What it changed:

- **Out of bounds reads from a crafted file** (`Modules.ElfImage`): the
  symbol table's string table could be section 0, whose offset and
  size are never checked against the file; the null symbol's name was
  not checked; a section of type NULL had "bytes" at an unchecked
  offset, and a NOBITS or NULL `.fpos.signature` or `.fpos.manifest`
  was copied from nil. Section 0 must now be the null section with no
  size and no address (`elf_validity_cache_sechdrs`), names are checked
  from symbol 0 (`elf_validity_cache_strtab`), and NULL sections have no
  bytes.
- **A section both writable and executable** is refused
  (`module_enforce_rwx_sections`); it had been placed with the code.
- **arm64 ABS16 and ABS32** take an unsigned value only, as
  `reloc_data` checks `RELOC_OP_ABS`.
- **Ed25519**: the key must be a canonical encoding (RFC 8032 5.1.3)
  and not of small order (the neutral element as the key verified
  `R = B, S = 1` for any message). The key is the kernel's own, so this
  guards against a damaged export table, not a forger.
- **Demand loading**: a queue overflow was lost (the thread read the
  flag only from its last take); a failed index read is given back.
- **The host test's samples** were never committed (`*.s` is ignored);
  they are, and the arm64 sample has every type the loader applies.
- **A build from nothing** failed at the first module (`Kernel.Threads`
  compiled again): the kernel's second compile pass runs always.
- **Sound inputs** give their ring's pages back when the input cannot be
  made.

Where it matches: the header and section table checks with their
overflow (`RangeInside` is `validate_section_offset`), one symbol table
with a string table ending in a zero, symbols' sections, the x86-64
types and their overflow checks (PC32 checked too, which Linux leaves
out) and the nonzero field refusal, the arm64 types with Linux's ranges,
common symbols refused, weak undefined ones 0, W^X (the block read-write
and not executable until relocated, then code read and execute,
read-only data read only; no page both at any time), a bad signature
refused even when signatures are not required and a missing or unknown
key loaded as unsigned (`module_sig_check` without `MODULE_SIG_FORCE`),
every failure freeing the block and the load's tables, a failed module
not tried again for each device, the HID fallback's rebind
(`__hid_bus_driver_added`), Intel's late takeover
(`aperture_remove_conflicting_pci_devices`, with the firmware's display
given back when the takeover fails, which Linux cannot), and the lock
free lookup of module routines for back traces (a module counts only
once its record and table are complete; nothing is unloaded).

Deliberate differences, kept:

- **Relocation offsets are bounds-checked** against their section
  (Linux trusts a signed module's); so are `.fpos.init`'s routines.
- **No `.init` sections**: Free Pascal makes none, so nothing is freed
  after the entries (Linux's `do_free_init`).
- **The export table keeps hashes, not names**: a name with another
  name's hash would bind to that exported symbol. A module can only
  reach exported addresses that way, and a module is kernel code
  anyway; the build compares names (`modpost`), so a collision there is
  refused.
- **Veneers only for symbols the module does not define**, and none
  for a call with an addend (Linux's PLTs take both); no erratum 843419
  veneers (Cortex-A53 r0p0 to r0p4; the Pi 5 has Cortex-A76).
- **Ed25519 without the cofactor** (RFC 8032 5.1.7 allows either; R is
  compared as bytes, so a non-canonical R never verifies).
- **The gamepad driver's class rule** (`usb:ic03isc00`) outranks the
  HID fallback on every HID interface that is not a boot interface, so
  loading `usb-gamepads` rebinds such interfaces (a keyboard's media
  keys, a mouse's extra interface) once: the driver declines anything
  without a joystick or game pad collection and HID takes it back. The
  same holds for `qmk-backlight` (`usb:v32ACic03`) on the Framework
  keyboards, which needs the raw HID collection (usage page FF60h).
  Neither can keep a keyboard or a mouse.

The one gap the review left open, sound inputs registering without a
lock (a headset's from Bluetooth's thread and a codec's from a driver's
start clashing while the names move along), is closed: outputs and
inputs register under one lock, as Linux's `sound_mutex` (sound.md,
"Registering and its lock").

## Module symbols in back traces

The build writes each module's `.fpos.symbols`: its code symbols (read
from the object before `--strip-unneeded`, demangled as the kernel's
own table is), each by section index and offset, the final section
indices filled in once the file is final and before it is signed. The
loader reads it, before the module's first routine runs, into a table
sorted by the addresses its sections were placed at. `Debug.KernelSymbols`
asks the loader for an address outside the kernel's image with no lock
and no allocation, so it works in a panic: the stack walk follows
frames through module code, and every back trace (the panic's, the
ledger's, `WriteCurrentStackTrace`, Linux's `dump_stack`, which is in
the KPI) writes `Unit.Routine+0x1C [module]` as Linux's
`%pS` does.
