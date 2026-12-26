{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}

{
  Boot information contract between the OS loader and the kernel.

  The loader fills in one TBootInformation record and passes its address
  to the kernel entry point. The loader and kernel are compiled for
  different compiler targets (PE/Win64 and ELF/SysV), so every field uses an
  explicitly sized type and enumerations are expressed as constants to keep
  the record layout identical on both sides.

  Unless a field name says otherwise, addresses in this record are
  physical addresses.
}
unit Boot.Information;

{$mode objfpc}

interface

const
  { 'FPOSBOOT' in little endian ASCII. }
  BootInformationSignature = QWord($544F4F42534F5046);
  BootInformationVersion = 10;

  MaximumMemoryRegions = 512;
  { The firmware's runtime ranges (its runtime services' code, data and
    devices) the kernel maps to call them. }
  MaximumFirmwareRuntimeRanges = 64;
  FirmwareRangeCode = 1;
  FirmwareRangeData = 2;
  { Device registers (the variable store's flash, a clock). }
  FirmwareRangeDevice = 3;

  { Kinds of physical memory reported to the kernel. }
  MemoryRegionUsable = 1;
  MemoryRegionReserved = 2;
  MemoryRegionAcpiReclaimable = 3;
  MemoryRegionAcpiNonVolatile = 4;
  MemoryRegionFirmwareRuntime = 5;
  MemoryRegionKernelImage = 6;
  MemoryRegionBootData = 7;
  MemoryRegionBootPageTables = 8;
  MemoryRegionUnusable = 9;
  { The RAM disk image (RamDiskPhysicalBase): RAM the kernel must keep. }
  MemoryRegionRamDisk = 10;
  { The boot set's module files (BootModules): RAM the kernel keeps
    until it has linked them (Modules.BootSet), then gives back. }
  MemoryRegionBootModules = 11;

  { The boot set (docs/architecture/boot-set.md): the modules the loader
    read from \FreePascalOS\boot\ as \FreePascalOS\boot\boot-set
    lists them, for the kernel to link before the system volume is
    mounted (since version 9). }
  MaximumBootModules = 32;
  BootModuleNameLength = 48;
  { BootSetState: what became of the boot-set file. Not found (zero): no
    file, or a native boot, which has none. }
  BootSetNotFound = 0;
  BootSetRead = 1;
  { The file is there but could not be read (or is too large). }
  BootSetUnreadable = 2;
  { More modules than MaximumBootModules: the first ones were read. }
  BootSetTooManyModules = 3;
  { BootSetKind (since version 10): the build's set, every storage and
    input module (boot-set.generic on an installed system), or a set
    written for this machine (a "machine" line): the build's modules it
    leaves out are not missing. }
  BootSetKindGeneric = 0;
  BootSetKindMachine = 1;
  BootSetFileNameLength = 32;
  { TBootModule.State: what the loader did with one module. }
  BootModuleRead = 1;
  { No file \FreePascalOS\boot\NAME.fmod (FirmwareStatus says why). }
  BootModuleMissing = 2;
  BootModuleUnreadable = 3;
  { The file is no ELF relocatable object of this machine. }
  BootModuleNotModule = 4;
  BootModuleNoMemory = 5;

  PixelFormatRedGreenBlue = 1;
  PixelFormatBlueGreenRed = 2;
  { 16 bits per pixel: red in bits 15-11, green 10-5, blue 4-0 (a
    Raspberry Pi firmware's simple-framebuffer, r5g6b5). The others are
    32 bits per pixel. }
  PixelFormatRedGreenBlue565 = 3;

  PageSize = 4096;

  { The display's EDID (its base block): what the firmware read. }
  EdidBlockSize = 128;
  { Room for the kernel command line, including the terminating zero
    (a Raspberry Pi's firmware puts a few hundred characters of its own
    before the options of cmdline.txt). }
  CommandLineCapacity = 1024;

type
  TMemoryRegion = record
    PhysicalStart: QWord;
    PageCount: QWord;
    Kind: LongWord;
    Padding: LongWord;
  end;
  PMemoryRegion = ^TMemoryRegion;

  TFramebufferInformation = record
    PhysicalBase: QWord;
    SizeInBytes: QWord;
    Width: LongWord;
    Height: LongWord;
    PixelsPerScanLine: LongWord;
    PixelFormat: LongWord;
    { The display's EDID base block, if the firmware offered it
      (HasEdid): its physical size gives the display's DPI. }
    HasEdid: LongWord;
    Padding: LongWord;
    Edid: array[0..EdidBlockSize - 1] of Byte;
  end;

  { A range of memory the firmware's runtime services use: a UEFI memory
    map descriptor with the runtime attribute. }
  TFirmwareRuntimeRange = record
    PhysicalStart: QWord;
    PageCount: QWord;
    Kind: LongWord;
    { The descriptor's caching attributes (EFI_MEMORY_UC, WC, WT, WB:
      bits 0-3). }
    Caching: LongWord;
  end;
  PFirmwareRuntimeRange = ^TFirmwareRuntimeRange;

  TKernelImageInformation = record
    PhysicalBase: QWord;
    VirtualBase: QWord;
    SizeInBytes: QWord;
  end;

  { One module of the boot set: its name and, when State is
    BootModuleRead, its file in MemoryRegionBootModules pages. }
  TBootModule = record
    Name: array[0..BootModuleNameLength - 1] of Char;
    PhysicalBase: QWord;
    SizeInBytes: QWord;
    State: LongWord;
    { The firmware's status for a file it could not read (its low 32
      bits; EFI_NOT_FOUND is 14), else zero. }
    FirmwareStatus: LongWord;
  end;
  PBootModule = ^TBootModule;

  TBootInformation = record
    Signature: QWord;
    Version: LongWord;
    Padding: LongWord;

    KernelImage: TKernelImageInformation;
    Framebuffer: TFramebufferInformation;

    { Virtual address at which the loader mapped all of physical memory. }
    PhysicalMemoryWindowBase: QWord;

    { Physical address of the top level page table the kernel starts on. }
    PageTableRoot: QWord;

    { Boot stack the kernel entry point runs on. }
    BootStackPhysicalBase: QWord;
    BootStackSizeInBytes: QWord;

    { Physical address of the ACPI RSDP structure, or zero if absent. }
    AcpiRootPointer: QWord;

    { Options for the kernel, read by the loader from the optional file
      \FreePascalOS\options.txt (a native boot: the device tree's
      /chosen bootargs). Words are separated by spaces. }
    CommandLine: array[0..CommandLineCapacity - 1] of Char;

    { The time of day the firmware told the loader (its GetTime runtime
      service), in seconds since 1970-01-01 UTC; zero if it did not. For
      machines whose clock the kernel cannot read (AArch64). }
    FirmwareTime: Int64;

    { A disk image the loader read into memory - the system volume of a
      network boot - which the kernel offers as a writable RAM disk
      (Drivers.RamDisk); both zero if there is none. Its pages are a
      MemoryRegionRamDisk region of the memory map. }
    RamDiskPhysicalBase: QWord;
    RamDiskSizeInBytes: QWord;

    { The flattened device tree a native boot (boot/native) was given,
      copied into boot data pages (they stay the kernel's); both zero on
      a UEFI boot, which describes the machine with ACPI
      (AcpiRootPointer) instead. }
    DeviceTreePhysicalBase: QWord;
    DeviceTreeSizeInBytes: QWord;

    { Physical address of the firmware's SMBIOS entry point ("_SM3_" or
      "_SM_"), or zero: the machine's and the board's maker and model,
      for the hardware report (since version 7). }
    SmbiosEntryPoint: QWord;

    { Physical address of the firmware's runtime services table, or zero
      (a native boot; since version 8). The services are called at
      their physical addresses (SetVirtualAddressMap is never called),
      the ranges below mapped 1:1 while they run
      (Firmware.UefiRuntime). }
    FirmwareRuntimeServices: QWord;
    FirmwareRuntimeRangeCount: QWord;
    FirmwareRuntimeRanges: array[0..MaximumFirmwareRuntimeRanges - 1] of TFirmwareRuntimeRange;
    { The runtime services the firmware supports (since version 10):
      its EFI_RT_PROPERTIES_TABLE's mask, RuntimeSupportedAll without
      one (Boot.FirmwareResources); zero on a native boot. }
    FirmwareRuntimeSupported: LongWord;

    { The firmware's ESRT (since version 10): EsrtState is what the
      loader found (an EsrtState of Boot.FirmwareResources), EsrtDetail
      the value for its message; EsrtOriginal the table's address,
      EsrtCopy its copy in boot data pages and EsrtSize the copy's size
      (EsrtStateCopied only). }
    EsrtState: LongWord;
    EsrtDetail: QWord;
    EsrtOriginal: QWord;
    EsrtCopy: QWord;
    EsrtSize: QWord;

    { The boot set (since version 9): BootSetState says whether the
      loader found \FreePascalOS\boot\boot-set; BootModules holds each
      module it names, in its order, read or not. }
    BootSetState: LongWord;
    BootModuleCount: LongWord;
    { BootSetKind*, and the file read ("boot-set", "boot-set.generic"):
      since version 10; the boot menu's bootset=NAME reads
      boot-set.NAME. }
    BootSetKind: LongWord;
    BootSetReserved: LongWord;
    BootSetFileName: array[0..BootSetFileNameLength - 1] of Char;
    BootModules: array[0..MaximumBootModules - 1] of TBootModule;

    MemoryRegionCount: QWord;
    MemoryRegions: array[0..MaximumMemoryRegions - 1] of TMemoryRegion;
  end;
  PBootInformation = ^TBootInformation;

implementation

end.
