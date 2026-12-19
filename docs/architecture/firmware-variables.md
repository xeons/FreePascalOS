# Firmware variables

<!-- summary: UEFI runtime services after boot (1:1 address space, serialized calls), CallFirmwareVariable, Sys.FirmwareVariables, Sys.LoadOptions, bootentries -->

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
logs `[uefi] runtime services at ..., N runtime ranges mapped 1:1`.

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
