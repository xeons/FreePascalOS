# Firmware variables

<!-- summary: UEFI runtime services after boot (1:1 address space, serialized calls), CallFirmwareVariable, Sys.FirmwareVariables, Sys.LoadOptions, bootentries, capsules (/dev/efi_capsule_loader) and the ESRT (/dev/esrt) -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Runtime services after boot

The loader never calls `SetVirtualAddressMap`: the firmware's runtime
services keep their physical addresses and the kernel calls them through
a 1:1 mapping. This was chosen over a virtual address map because it needs
nothing from the loader at `ExitBootServices` time beyond what it already
records, works the same on x86-64 and AArch64, and keeps the firmware's
pages out of every process's address space: a map would have to be fixed
once for the whole boot and placed somewhere in the kernel's half.

What the loader passes (boot information version 8, `Boot.Information`):

- `FirmwareRuntimeServices`, the physical address of the
  `EFI_RUNTIME_SERVICES` table (zero on a device tree boot);
- `FirmwareRuntimeRanges`, up to 64: every memory map descriptor with
  `EFI_MEMORY_RUNTIME` (`NoteRuntimeRange` in `Loader.MemoryMap`), with
  its kind (runtime code, runtime data, device registers such as the
  variable store's flash) and its caching attributes. Runtime code and
  data stay out of the kernel's free memory as before
  (`MemoryRegionFirmwareRuntime`).

`Firmware.UefiRuntime` (initialized after `KeepBootFacts` in
`Kernel.Startup`) checks the table's signature, then builds an address
space of its own (`CreateAddressSpaceRoot`): the kernel's upper half and,
in the lower half, each runtime range at its own address
(`MapSupervisorPageInAddressSpace`: no user access; code read-only and
executable, data writable and not executable, device ranges uncached;
write-combining or uncached memory as the descriptor says). On AArch64
those pages are not global, so they belong to that space's ASID only. It
logs `[uefi] runtime services at ..., N runtime ranges mapped 1:1 ...;
services supported 3FFFh, revision 00020046h` (the mask is the
firmware's `EFI_RT_PROPERTIES_TABLE`'s, which the loader passes since
boot information version 10, all fourteen services without one; a
service outside it is never called, as Linux's
`efi_rt_services_supported`).

A call (`CallUefiGetVariable`, `CallUefiGetNextVariableName`,
`CallUefiSetVariable`):

1. takes one mutex (firmware calls are never concurrent);
2. raises to `DispatchLevel` (the thread stays on its processor) and
   switches to the firmware's address space (on AArch64 that takes the
   ASID lock, so it is done before interrupts are masked);
3. disables interrupts, saves the thread's floating point state and loads
   the clean state the firmware expects (x87 control word 037Fh, MXCSR
   1F80h; FPCR zero on AArch64);
4. calls the service: on x86-64 through procedural types declared
   `ms_abi_default` (`Firmware.Arch.UefiCallTypes`), on AArch64 with the
   kernel's own AAPCS64 convention;
5. undoes it all in reverse.

Every pointer the firmware sees is to kernel memory (the kernel's half is
in the firmware's address space too); user buffers are copied first.

Without runtime services (a device tree boot, as on the Raspberry Pi's
native boot, a table that fails its signature, ranges that cannot be
mapped) `UefiRuntimeIsAvailable` is False and every request fails with
`ErrorUnsupported`.

## Capsules and the ESRT

Linux 7.3.7's `drivers/firmware/efi/capsule-loader.c`, `capsule.c`,
`esrt.c`, `reboot.c` (`efi_reboot`) and x86's
`native_machine_emergency_restart` (a pending capsule forces the EFI
reset), read before and compared after. Only the kernel's side: the
updater that would fetch and stage capsules is on hold (the main note,
question 13).

- **The loader** (`Loader.FirmwareResources`, boot information version
  10) passes the runtime services' mask and the ESRT
  (`EFI_SYSTEM_RESOURCE_TABLE_GUID`), checked as `efi_esrt_init` checks
  it (`Boot.FirmwareResources.CheckEsrtHeader`: its memory map entry
  must be runtime memory, boot services data, runtime services data,
  ACPI reclaimable or NVS; version 1; at most 128 entries; header and
  entries inside the entry) and copied into boot data pages, since boot
  services data is free memory once the kernel runs (Linux reserves it
  instead). `Firmware.SystemResources` gives the check's message as
  Linux words it (`[esrt] Reserving ESRT space from ... to ...`, or why
  not) and keeps the copy.
- **`/dev/esrt`** (root's, `r--------`, only with an ESRT): the table as
  `key=value` lines named like Linux's files under
  `/sys/firmware/efi/esrt` (`fw_resource_count`, `fw_resource_count_max`,
  `fw_resource_version`, then `entries/entryN/fw_class` as a lower case
  GUID, `fw_type`, `fw_version`, `lowest_supported_fw_version`,
  `capsule_flags` as `0x...`, `last_attempt_version`,
  `last_attempt_status`).
- **`/dev/efi_capsule_loader`** (root's, `rw-------`, with runtime
  services): an open collects one capsule (`TCapsuleInfo`, Linux's
  `struct capsule_info`) a page at a time. Once its first 28 bytes are
  there, the header's image size is the capsule's size: 0 is refused
  ("invalid capsule size"), and `QueryCapsuleCapabilities` is asked about
  the GUID and flags ("capsule not supported": only
  `PERSIST_ACROSS_RESET` and `POPULATE_SYSTEM_TABLE` may be set; the
  firmware gives the reset it needs and the largest size). The last byte
  sends it (`Firmware.Capsules.UpdateCapsule`): the pages are mapped
  together (`MapPhysicalPageList`, Linux's `vmap`), the block descriptor
  lists are built (`Firmware.CapsuleBlocks`: 255 descriptors and a
  continuation per page, cleaned from the cache on AArch64) and
  `UpdateCapsule` is called, unless an earlier capsule needs another
  reset or the shutdown has begun (`StopCapsules`, Linux's reboot
  notifier). A capsule the firmware takes keeps its pages and lists
  ("Successfully uploaded capsule file with reboot type 'RESET_COLD'",
  or "Successfully processed capsule file" for one the firmware ran at
  once). Bytes past the header's size, a failed update, or closing
  early free the pages; later writes on that open fail with EIO. Linux
  takes a page's worth per write; here one write takes all it can.
  Firmware errors map as `efi_status_to_err`.
- **The restart**: with a capsule pending, `ResetMachine` says "EFI
  capsule is pending, forcing EFI reboot." and calls `ResetSystem` with
  the capsule's reset (cold unless it needs another, which is said)
  before the FADT's reset register or the HAL's ways.

Differences: `UpdateCapsule` runs, like every runtime call here, with
interrupts disabled (Linux uses its runtime work queue); a capsule the
firmware processes at once (no `PERSIST_ACROSS_RESET`) holds the
processor while it does. Linux's Quark X1000 header quirk is not here.

Tests: `make capsule-test` (host: the block lists across two pages of
descriptors with a short last page, the ESRT checks' every branch) and
`make capsule-loader-qemu-test` (`scripts/test-capsule-loader.py`:
OVMF has the capsule services but accepts no capsule, so every capsule
that reaches it is refused: the device's mode, no `/dev/esrt` without an
ESRT, a capsule closed early, an image size of 0, flags the kernel
refuses, an unknown capsule with and without `PERSIST_ACROSS_RESET`, no
capsule pending at power off). A capsule the firmware takes, the ESRT's
text and the forced reset are for real machines (the Framework 16's
firmware takes capsules; flashing waits for the updater).

## CallFirmwareVariable

System call 331 (`Abi.FirmwareVariables.inc`), root only
(`ErrorNotPermitted` otherwise), one `TAbiFirmwareVariableRequest`:
`Operation` (`FirmwareVariableGet`, `Set`, `Next`), `Attributes`, the
vendor GUID (16 bytes as the firmware stores them), the name (UTF-16
ending in a zero, at most 1024 bytes) and the data (at most 64 KiB).
`Processes.FirmwareVariableCalls` copies them in, calls the firmware and
copies back; on `ErrorOverflow` the sizes come back so the caller can
grow its buffer. The firmware's status becomes an error: not found,
overflow (buffer too small), read-only (write protected), no space (out
of resources), I/O (device error), access denied (security violation),
unsupported, invalid argument. Deleting is a `Set` with no data.

## Userland

- `Sys.FirmwareGuids`: `TFirmwareGuid`, the global variable GUID
  (8BE4DF61-93CA-11D2-AA0D-00E098032B8C), text and back.
- `Sys.FirmwareVariables`: `GetFirmwareVariable` (grows its buffer),
  `SetFirmwareVariable`, `DeleteFirmwareVariable`, `NextFirmwareVariable`
  (walks every name), `FirmwareVariablesAvailable`.
- `Sys.LoadOptions` (host-compiled by `make boot-entries-test`):
  `EFI_LOAD_OPTION` parsed and built (attributes, description, the device
  path list, optional data), a hard drive media path for a file on a GPT
  partition (`HD(number,GPT,guid,start,size)/\EFI\...`), device paths as
  the firmware's usual text (HD, file, PciRoot, Pci, NVMe, Sata, USB, MAC,
  IPv4, Uri, Fv, FvFile; others as `Path(type,subtype,hex)`), `BootOrder`,
  `Boot####` names. A load option is refused unless its device path list
  is nodes that fill it exactly, the last one an end node.
- `Sys.BootEntries`: the entries as a whole: `ReadBootOrder`,
  `WriteBootOrder`, `ListBootEntryNumbers`, and `CreateBootEntry` (a
  `Boot####` for a file on a GPT partition, the first free number or a
  given one, first or last in BootOrder), which `bootentries create` and
  the installer (`Installation.BootEntry`) both use.

## bootentries

`userland/commands/bootentries`:

    bootentries [list] [-v]
    bootentries create -d DESCRIPTION -p PARTITION -f FILE [-n NUMBER] [--last]
    bootentries delete NUMBER
    bootentries order NUMBER[,NUMBER]...
    bootentries next NUMBER
    bootentries activate|deactivate NUMBER

`list` shows BootCurrent, BootNext, Timeout, BootOrder and every entry
(those in BootOrder first, `*` when active). `create` reads the
partition's entry from the disk's GPT (`BootEntries.Partitions`: the
partition's number, first sector, sector count and GUID; 512 and 4096
byte sectors), takes the first free number unless `-n` gives one, writes
`Boot####` non-volatile with boot service and runtime access, and puts
it first in BootOrder (`--last`: last). `delete` takes it out of
BootOrder too.

The installer makes its boot entry with the same `CreateBootEntry`
(docs/architecture/installer.md).

## Tests

- `make boot-entries-test`: a load option built for a file on a GPT
  partition matches the specification's layout byte for byte, parses
  back, prints as the firmware prints it; malformed options are refused;
  BootOrder and names round-trip.
- `make firmware-variables-qemu-test` (`scripts/test-firmware-variables.py`,
  KVM, OVMF with a writable copy of its variable store): the system boots
  from a GPT disk image whose ESP has the loader twice; bootentries lists
  the firmware's entries, an ordinary user is refused, an entry for
  `\EFI\FPOSTEST\LOADER.EFI` is created first in BootOrder; after
  `reboot` the firmware still has it and BootCurrent is that entry (the
  firmware booted it); order, deactivate and delete do what they say, and
  after another reboot the entry is gone.
- AArch64 (edk2 `QEMU_EFI`, `init=/bin/bootentries`) lists the
  firmware's entries the same way; there is no scripted AArch64 test yet.
