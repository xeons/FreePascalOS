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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  What the machine is made of, as the kernel found it: for the hardware
  report (hwreport) a driver developer reads. Included at the end of
  Abi.SystemCalls.inc.

  CallReadHardwareData (Kind, Index, BufferAddress, Capacity, Offset)
  copies the bytes of one item, from Offset on and at most Capacity of
  them, into the buffer, and returns the item's whole size (so a caller
  with too small a buffer, or reading a large item in pieces, knows how
  much there is). ErrorNotFound when there is no item Index of that kind
  (the end of a list), ErrorInvalidArgument for an unknown kind. Items
  are records (HardwareDataKernelLogLine, HardwareDataPciFunction,
  HardwareDataMemoryRegion, HardwareDataFirmwareFramebuffer,
  HardwareDataDisplay, HardwareDataSmbios) or raw bytes as the firmware
  or the device holds them (HardwareDataAcpiTable,
  HardwareDataPciExpansionRom, HardwareDataGraphicsOpRegion,
  HardwareDataAmdGpuDiscovery), or text (HardwareDataAmdGpuRegisters).

  Nothing is changed by reading: the PCI functions' BAR sizes were
  measured when the kernel found the devices, before any driver used
  them. Only the expansion ROM is touched, its decoding switched on
  for the copy and off again, and only when the firmware gave it an
  address; and an AMD GPU's register window, whose address registers
  (MM_INDEX) are written to read its VRAM.

  Who may read: the kernel log, the memory map, the displays and the
  USB4 domains, routers and tunnels anyone (they are in the kernel log
  anyway); the PCI configuration spaces,
  the ACPI tables, SMBIOS, the expansion ROMs, the OpRegions and the
  AMD GPUs' items root only (ErrorNotPermitted).
}

const
  { Index: the sequence number of the line wanted (from 1). Gives that
    line, or the oldest one still kept after it, as a
    TAbiKernelLogLine (its Sequence says which). ErrorNotFound past the
    newest line. }
  HardwareDataKernelLogLine = 1;
  { Index: the function's place in the kernel's list (from 0). A
    TAbiPciFunction. }
  HardwareDataPciFunction = 2;
  { Index: the PCI function's place in the list. The image its
    expansion ROM BAR shows (Size: what the BAR decodes; the images in
    it say their own lengths). ErrorNotFound when the function has no
    ROM, the firmware gave it no address, or it does not start with
    the 55h AAh signature. }
  HardwareDataPciExpansionRom = 3;
  { Index: from 0, the tables the root table (XSDT or RSDT) lists, in
    its order, then the DSDT and the FACS the FADT points at. The
    table's bytes, its header included (the FACS has a header of its
    own, without a checksum). }
  HardwareDataAcpiTable = 4;
  { Index: from 0. A TAbiMemoryRegion: the firmware's memory map as the
    loader handed it over (MemoryRegion* kinds, Boot.Information). }
  HardwareDataMemoryRegion = 5;
  { Index: 0. A TAbiFirmwareFramebuffer: what the firmware's graphics
    output (GOP) had set up when the loader started the kernel. }
  HardwareDataFirmwareFramebuffer = 6;
  { Index: the display's number (/dev/display is 0). A
    TAbiDisplayDescription. }
  HardwareDataDisplay = 7;
  { Index: the PCI function's place in the list. An Intel graphics
    device's OpRegion (the memory its ASLS register names, with the
    video BIOS tables, VBT): 8 KiB, ErrorNotFound for any other device
    or when ASLS names no OpRegion. }
  HardwareDataGraphicsOpRegion = 8;
  { Index: 0. A TAbiSmbiosTables: the SMBIOS entry point and the
    structure table it names (the machine's and the board's maker,
    model, firmware version). ErrorNotFound when the firmware has none. }
  HardwareDataSmbios = 9;
  { Index: the PCI function's place in the list. An AMD GPU's IP
    discovery binary (the chip's blocks, versions and register bases),
    read out of its VRAM through the MM_INDEX register window: raw bytes,
    ErrorNotFound for any other device or when it cannot be read. }
  HardwareDataAmdGpuDiscovery = 10;
  { Index: the PCI function's place in the list. An AMD GPU's registers
    the AMD driver reads first (memory size, the firmware's mailboxes,
    VRAM's place, the display pipes the GOP lit), as text lines. }
  HardwareDataAmdGpuRegisters = 11;
  { Index: the USB4 domain's number (a host interface, from 0). A
    TAbiUsb4Domain. Anyone may read the USB4 items. }
  HardwareDataUsb4Domain = 12;
  { Index: from 0, every domain's routers (the host router first). A
    TAbiUsb4Router. }
  HardwareDataUsb4Router = 13;
  { Index: from 0, every domain's tunnels. A TAbiUsb4Tunnel. }
  HardwareDataUsb4Tunnel = 14;

  HardwareLogLineCapacity = 112;
  { TAbiUsb4Domain.State. }
  Usb4DomainStarting = 0;
  Usb4DomainRunning = 1;
  { The firmware's own connection manager keeps the domain. }
  Usb4DomainLeftToFirmware = 2;
  Usb4DomainFailed = 3;
  { The usb4=off kernel option. }
  Usb4DomainDisabled = 4;
  { TAbiUsb4Domain.Handover. }
  Usb4HandoverNoAcpi = 0;
  Usb4HandoverNoOsc = 1;
  Usb4HandoverRefused = 2;
  Usb4HandoverUsb4OscFailed = 3;
  Usb4HandoverGranted = 4;
  { TAbiUsb4Tunnel.Kind. }
  Usb4TunnelPcie = 0;
  Usb4TunnelUsb3 = 1;
  Usb4TunnelDisplayPort = 2;
  { TAbiUsb4Tunnel.State. }
  Usb4TunnelPlanned = 0;
  Usb4TunnelWaitingForDisplay = 1;
  Usb4TunnelActive = 2;
  Usb4TunnelFailed = 3;
  Usb4TunnelInactive = 4;
  { TAbiKernelLogLine.Origin. }
  KernelLogOriginKernel = 0;
  KernelLogOriginConsole = 1;
  PciConfigurationSpaceBytes = 4096;
  PciBarCount = 6;
  HardwareEdidBytes = 128;
  DisplayDriverNameCapacity = 16;
  SmbiosEntryPointCapacity = 32;

type
  TAbiKernelLogLine = record
    Sequence: LongWord;
    Length: Word;
    { 1 when this is the rest of the line before (too long for one). }
    Continued: Byte;
    { KernelLogOriginKernel: the kernel's own message;
      KernelLogOriginConsole: what a program wrote to the console. }
    Origin: Byte;
    UptimeNanoseconds: QWord;
    Text: array[0..HardwareLogLineCapacity - 1] of Char;
  end;
  PAbiKernelLogLine = ^TAbiKernelLogLine;

  TAbiPciFunction = record
    Segment: Word;
    Bus: Byte;
    Device: Byte;
    FunctionNumber: Byte;
    Reserved: array[0..2] of Byte;
    { 256 for conventional PCI, 4096 with PCI Express's extended space. }
    ConfigurationBytes: LongWord;
    Reserved2: LongWord;
    { Each BAR's size as measured at start (0: none, or not measured);
      the address, type and flags are in the configuration space. A
      64-bit BAR's size is at its first index, the next is 0. }
    BarSizes: array[0..PciBarCount - 1] of QWord;
    ExpansionRomSize: QWord;
    Configuration: array[0..PciConfigurationSpaceBytes - 1] of Byte;
  end;
  PAbiPciFunction = ^TAbiPciFunction;

  TAbiMemoryRegion = record
    PhysicalStart: QWord;
    PageCount: QWord;
    Kind: LongWord;
    Reserved: LongWord;
  end;
  PAbiMemoryRegion = ^TAbiMemoryRegion;

  TAbiFirmwareFramebuffer = record
    PhysicalBase: QWord;
    SizeInBytes: QWord;
    Width: LongWord;
    Height: LongWord;
    PixelsPerScanLine: LongWord;
    { PixelFormat* of Boot.Information: 1 red-green-blue, 2
      blue-green-red, 3 r5g6b5; 0 when there was no framebuffer. }
    PixelFormat: LongWord;
    { 1 when the firmware gave the display's EDID (its base block). }
    HasEdid: LongWord;
    Reserved: LongWord;
    Edid: array[0..HardwareEdidBytes - 1] of Byte;
  end;
  PAbiFirmwareFramebuffer = ^TAbiFirmwareFramebuffer;

  TAbiDisplayDescription = record
    { Who drives it: "firmware" (the GOP framebuffer as it was left),
      "bochs", "virtio-gpu", ... }
    DriverName: array[0..DisplayDriverNameCapacity - 1] of Char;
    FramebufferPhysical: QWord;
    FramebufferBytes: QWord;
    Width: LongWord;
    Height: LongWord;
    Pitch: QWord;
    { DisplayFormat*. }
    PixelFormat: LongWord;
    { DisplayCapability*. }
    Capabilities: LongWord;
    MaximumWidth: LongWord;
    MaximumHeight: LongWord;
    WidthMillimetres: LongWord;
    HeightMillimetres: LongWord;
    Dpi: LongWord;
    HasEdid: LongWord;
    Edid: array[0..HardwareEdidBytes - 1] of Byte;
  end;
  PAbiDisplayDescription = ^TAbiDisplayDescription;

  { The header of HardwareDataSmbios; the structure table follows it
    (TableLength bytes). }
  TAbiSmbiosTables = record
    { The entry point as the firmware wrote it: "_SM_" (SMBIOS 2, 31
      bytes) or "_SM3_" (SMBIOS 3, 24 bytes). }
    EntryPoint: array[0..SmbiosEntryPointCapacity - 1] of Byte;
    EntryPointLength: LongWord;
    TableLength: LongWord;
    TablePhysical: QWord;
  end;
  PAbiSmbiosTables = ^TAbiSmbiosTables;

  { A USB4 domain: its host interface and connection manager. }
  TAbiUsb4Domain = record
    Domain: LongWord;
    { Usb4DomainState*. }
    State: LongWord;
    PciSegment: LongWord;
    PciBus: LongWord;
    PciDevice: LongWord;
    PciFunction: LongWord;
    VendorId: LongWord;
    DeviceId: LongWord;
    InterfaceVersion: LongWord;
    HopCount: LongWord;
    RingSize: LongWord;
    FrameBytes: LongWord;
    { Usb4Handover*, and the tunneling controls the firmware gave
      (bit 0 USB3, 1 DisplayPort, 2 PCIe, 3 inter-domain). }
    Handover: LongWord;
    GrantedControls: LongWord;
    { Usb4TunnelPolicy* in effect. }
    Policy: LongWord;
    RouterCount: LongWord;
    TunnelCount: LongWord;
    Reserved: LongWord;
    Interrupts: QWord;
    FramesSent: QWord;
    FramesReceived: QWord;
    FramesDamaged: QWord;
    Requests: QWord;
    Retries: QWord;
    Failures: QWord;
    { 'MSI-X', 'MSI' or 'polling'. }
    InterruptKind: array[0..15] of Char;
    { How the host interface was powered ("force power", "D0"). }
    PowerText: array[0..31] of Char;
    { Why it stopped, when State is Usb4DomainFailed or ...LeftToFirmware. }
    StatusText: array[0..95] of Char;
  end;
  PAbiUsb4Domain = ^TAbiUsb4Domain;

  TAbiUsb4Router = record
    Domain: LongWord;
    Depth: LongWord;
    Route: QWord;
    Uid: QWord;
    VendorId: LongWord;
    DeviceId: LongWord;
    { 1 or 2; 0 for a Thunderbolt 3 router. }
    Usb4Version: LongWord;
    { Of the link to the router above (0 for the host router). }
    LinkGeneration: LongWord;
    LinkLanes: LongWord;
    LinkGigabitsPerLane: LongWord;
    UpstreamAdapter: LongWord;
    AdapterCount: LongWord;
    { 1 when the PCIe tunnel is allowed (policy Always, or approved). }
    PcieApproved: LongWord;
    { 1 when it has a PCIe adapter waiting for approval. }
    PciePending: LongWord;
    DromVendorId: LongWord;
    DromProductId: LongWord;
    VendorName: array[0..47] of Char;
    DeviceName: array[0..47] of Char;
  end;
  PAbiUsb4Router = ^TAbiUsb4Router;

  TAbiUsb4Tunnel = record
    Domain: LongWord;
    { Usb4Tunnel* kind and state. }
    Kind: LongWord;
    State: LongWord;
    SourceAdapter: LongWord;
    SourceRoute: QWord;
    TargetRoute: QWord;
    TargetAdapter: LongWord;
    { Mb/s taken (USB3: allocated; DisplayPort: the stream). }
    BandwidthDown: LongWord;
    BandwidthUp: LongWord;
    { DisplayPort: Mb/s per lane and lanes agreed. }
    DpRate: LongWord;
    DpLanes: LongWord;
    Reserved: LongWord;
    { What went wrong, or is awaited. }
    Note: array[0..79] of Char;
  end;
  PAbiUsb4Tunnel = ^TAbiUsb4Tunnel;
