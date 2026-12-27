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

  The device items (the Device Manager's, libdevices: the PCI devices'
  summaries with the driver that took each, the USB devices with their
  descriptors and drivers, the platform devices, the I2C devices, the
  interrupt sources) anyone; in them the physical addresses of register
  ranges are given to root only (zero for others, the sizes stay), as
  the design of /dev/devices has it.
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
  { Index: the PCI function's place in the list (as for
    HardwareDataPciFunction). A TAbiPciDevice: what anyone may know of
    it, decoded from its configuration space, and the built-in driver
    that took it. }
  HardwareDataPciDevice = 15;
  { Index: from 0, every USB device the host controllers set up, each
    controller's in slot order. A TAbiUsbDevice. ErrorNotFound past the
    last; a device plugged in or out between two reads moves the
    others (UsbDevice.Generation says when that happened). }
  HardwareDataUsbDevice = 16;
  { Index: as HardwareDataUsbDevice. The device's configuration
    descriptor with its interfaces, endpoints and class descriptors,
    as the device sent it. }
  HardwareDataUsbConfiguration = 17;
  { Index: from 0, the platform devices: the ACPI namespace's devices
    with a _HID (present ones), or the device tree's nodes. A
    TAbiPlatformDevice. }
  HardwareDataPlatformDevice = 18;
  { Index: from 0, every I2C connection (I2cSerialBus) of a platform
    device: the devices the firmware says are on an I2C bus. A
    TAbiI2cDevice. }
  HardwareDataI2cDevice = 19;
  { Index: from 0, the interrupt vectors in use: device interrupts
    (ISA IRQs, global system interrupts, message interrupts) and the
    clock's and the processors' own. A TAbiInterruptSource. }
  HardwareDataInterruptSource = 20;
  { Index: from 0, every codec of every HD Audio controller (the
    controllers in the order they started, each one's codecs by
    address). What the codec answers now to the read-only verbs of a
    codec dump (Linux's /proc/asound/card*/codec#*): a
    TAbiHdAudioCodecDump, then its EntryCount TAbiHdAudioVerbAnswer.
    The codec is asked afresh at each read, so read it whole at once
    (a buffer of HdAudioCodecDumpMaximumBytes): a shorter buffer gets
    the first part, the result is the whole size. Root only. }
  HardwareDataHdAudioCodec = 21;
  { Index: a GET_DESCRIPTOR request sent now to the device the
    HardwareDataUsbDevice list has at bits 0-7; bits 8-15 the
    descriptor type, 16-23 its index, 24-31 the request type's
    recipient bits (UsbDescriptorFromDevice, UsbDescriptorFromInterface,
    UsbDescriptorFromHubClass), 32-47 wIndex (a string's language, a
    HID report descriptor's interface), 48-63 wLength (0: 255). Gives
    the bytes the device answered (at most UsbDescriptorMaximumBytes).
    Only device, configuration, string, BOS, HID, HID report and hub
    descriptors are asked for (ErrorInvalidArgument otherwise), never
    of a device whose transfers are failing. Root only. }
  HardwareDataUsbDescriptor = 22;
  { Index: from 0. What drivers kept of what their devices said when
    they were set up (NVMe and ATA identify data, SD card registers,
    I2C HID descriptors) and the firmware files they asked for: a
    TAbiDriverRecord, then its Length bytes. Root only. }
  HardwareDataDriverRecord = 23;

  HardwareLogLineCapacity = 112;
  { HardwareDataHdAudioCodec. }
  HdAudioCodecDumpMaximumEntries = 8192;
  HdAudioCodecDumpMaximumBytes = 16 + HdAudioCodecDumpMaximumEntries * 16;
  { TAbiHdAudioCodecDump.Flags: the dump was cut at
    HdAudioCodecDumpMaximumEntries. }
  HdAudioCodecDumpTruncated = 1;
  { HardwareDataUsbDescriptor's recipient bits (bmRequestType without
    the direction). }
  UsbDescriptorFromDevice = $00;
  UsbDescriptorFromInterface = $01;
  UsbDescriptorFromHubClass = $20;
  UsbDescriptorMaximumBytes = 4096;
  { TAbiDriverRecord.Kind. }
  DriverRecordNvmeController = 1;
  DriverRecordNvmeNamespace = 2;
  DriverRecordAtaIdentify = 3;
  DriverRecordAtapiIdentify = 4;
  DriverRecordSdCid = 5;
  DriverRecordSdCsd = 6;
  DriverRecordSdScr = 7;
  DriverRecordI2cHidDescriptor = 8;
  DriverRecordI2cHidReportDescriptor = 9;
  { Text: the names asked for, one a line, then a line "found: NAME"
    or "missing". }
  DriverRecordFirmwareRequest = 10;
  DriverRecordOwnerCapacity = 64;
  DriverRecordNameCapacity = 32;
  { TAbiUsb4Domain.State. }
  Usb4DomainStarting = 0;
  Usb4DomainRunning = 1;
  { The firmware's own connection manager keeps the domain. }
  Usb4DomainLeftToFirmware = 2;
  Usb4DomainFailed = 3;
  { The usb4=off kernel option. }
  Usb4DomainDisabled = 4;
  { Its host interface's driver stopped (Device Manager). }
  Usb4DomainStopped = 5;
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

  { TAbiPciDevice. }
  PciDriverNameCapacity = 24;
  PciSummaryCapabilities = 24;
  { TAbiPciDevice.BarFlags. }
  PciBarPresent = 1;
  PciBarIsIoPort = 2;
  PciBarIs64Bit = 4;
  PciBarPrefetchable = 8;
  { TAbiPciDevice.InterruptFlags. }
  PciInterruptMessageEnabled = 1;
  PciInterruptExtendedMessageEnabled = 2;
  PciInterruptLineDisabled = 4;
  { TAbiPciDevice.Flags. }
  PciDeviceRemoved = 1;
  PciDeviceExpress = 2;

  { TAbiUsbDevice. }
  UsbReportInterfaces = 16;
  UsbDriverNameCapacity = 16;
  UsbLocationCapacity = 32;

  { TAbiPlatformDevice. }
  PlatformReportIdCapacity = 48;
  PlatformReportPathCapacity = 64;
  PlatformReportCompatibleIds = 4;
  PlatformReportRanges = 8;
  PlatformReportInterrupts = 8;
  PlatformReportGpios = 4;
  { TAbiPlatformDevice.Flags. }
  PlatformDeviceFromDeviceTree = 1;
  { TAbiPlatformInterrupt.Flags (and TAbiInterruptSource.Flags). }
  InterruptLevelTriggered = 1;
  InterruptActiveLow = 2;
  InterruptShared = 4;
  InterruptIsaIrq = 8;
  { TAbiPlatformGpio.Flags. }
  PlatformGpioInterrupt = 1;
  PlatformGpioWakeCapable = 2;

  { TAbiI2cDevice.Flags. }
  I2cTenBitAddress = 1;
  I2cControllerInitiated = 2;
  { An I2C bus driver runs the controller the device is on. }
  I2cBusHasDriver = 4;

  { TAbiInterruptSource.Kind. }
  InterruptSourceIsaIrq = 1;
  InterruptSourceGlobal = 2;
  InterruptSourceMessage = 3;
  { The kernel's own: the clock, the processors' messages. }
  InterruptSourceSystem = 4;
  InterruptSourceOwners = 8;
  InterruptOwnerNameCapacity = 16;
  { TAbiInterruptOwner.Kind. }
  InterruptOwnerUnknown = 0;
  { Segment and Id: the PCI function (bus shl 8 or device shl 3 or function). }
  InterruptOwnerPci = 1;
  { Id: the platform device's index (HardwareDataPlatformDevice). }
  InterruptOwnerPlatform = 2;
  { Name says who. }
  InterruptOwnerNamed = 3;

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

  { A PCI function as anyone may see it (HardwareDataPciDevice). }
  TAbiPciDevice = record
    Segment: Word;
    Bus: Byte;
    Device: Byte;
    FunctionNumber: Byte;
    { 0 a device, 1 a PCI-to-PCI bridge, 2 a CardBus bridge. }
    HeaderType: Byte;
    { PciDevice* flags. }
    Flags: Word;
    VendorId: Word;
    DeviceId: Word;
    SubsystemVendorId: Word;
    SubsystemId: Word;
    ClassCode: Byte;
    Subclass: Byte;
    ProgrammingInterface: Byte;
    Revision: Byte;
    { A bridge's: the buses behind it. }
    SecondaryBus: Byte;
    SubordinateBus: Byte;
    { 1-4 for INTA-INTD, 0 for none. }
    InterruptPin: Byte;
    { PciInterrupt* flags. }
    InterruptFlags: Byte;
    Command: Word;
    Status: Word;
    { PCI Express: the link as it runs and as it could (speed: 1 for
      2.5 GT/s, 2 for 5, 3 for 8, 4 for 16, 5 for 32, 6 for 64), the
      device/port type (PCIe capability bits 7:4); 0 without. }
    LinkSpeed: Byte;
    LinkWidth: Byte;
    MaximumLinkSpeed: Byte;
    MaximumLinkWidth: Byte;
    ExpressType: Byte;
    CapabilityCount: Byte;
    ExtendedCapabilityCount: Byte;
    Reserved: Byte;
    { The standard capabilities' IDs, then the extended ones', in list
      order (as many as fit). }
    CapabilityIds: array[0..PciSummaryCapabilities - 1] of Byte;
    ExtendedCapabilityIds: array[0..PciSummaryCapabilities - 1] of Word;
    { PciBar* flags; a 64-bit BAR's at its first index, the next 0. }
    BarFlags: array[0..PciBarCount - 1] of LongWord;
    BarSizes: array[0..PciBarCount - 1] of QWord;
    { Root only (zero for others). }
    BarAddresses: array[0..PciBarCount - 1] of QWord;
    ExpansionRomSize: QWord;
    { The built-in driver that took it ("nvme", "xhci"); empty: none. }
    Driver: array[0..PciDriverNameCapacity - 1] of Char;
  end;
  PAbiPciDevice = ^TAbiPciDevice;

  { A USB device (HardwareDataUsbDevice). }
  TAbiUsbDevice = record
    { The controller's number in locations ("Port 1-3.2": 1), from 1. }
    Controller: LongWord;
    SlotId: LongWord;
    RootPort: LongWord;
    { 0 on a root port; behind hubs, the route string (four bits a
      hub's port, the first hub's lowest). }
    Depth: LongWord;
    RouteString: LongWord;
    { The hub it is on (its slot; 0 on a root port) and that hub's port. }
    ParentSlot: LongWord;
    ParentPort: LongWord;
    { 1 full, 2 low, 3 high, 4 super, 5 super plus. }
    Speed: LongWord;
    { A hub's ports (0 for other devices). }
    HubPortCount: LongWord;
    ConfigurationLength: LongWord;
    ConfigurationValue: LongWord;
    InterfaceCount: LongWord;
    { The controller's PCI function (Segment $FFFF: not on PCI). }
    ControllerSegment: Word;
    ControllerBus: Byte;
    ControllerDevice: Byte;
    ControllerFunction: Byte;
    Reserved: array[0..2] of Byte;
    { Counts plugging in and out of every device: a list read whole with
      the same value throughout did not change under the reader. }
    Generation: QWord;
    DeviceDescriptor: array[0..17] of Byte;
    Reserved2: array[0..1] of Byte;
    { "Port 1-3.2" }
    Location: array[0..UsbLocationCapacity - 1] of Char;
    InterfaceNumbers: array[0..UsbReportInterfaces - 1] of Byte;
    { The class driver that took each interface (empty: none). }
    InterfaceDrivers: array[0..UsbReportInterfaces - 1, 0..UsbDriverNameCapacity - 1] of Char;
  end;
  PAbiUsbDevice = ^TAbiUsbDevice;

  TAbiPlatformRange = record
    { Root only (zero for others). }
    Start: QWord;
    Length: QWord;
  end;

  TAbiPlatformInterrupt = record
    Number: LongWord;
    { Interrupt* flags. }
    Flags: LongWord;
  end;

  TAbiPlatformGpio = record
    { PlatformGpio* flags. }
    Flags: LongWord;
    PinCount: LongWord;
    FirstPin: LongWord;
    Reserved: LongWord;
    { The GPIO controller's path ("\_SB.GPIO"). }
    Controller: array[0..PlatformReportPathCapacity - 1] of Char;
  end;

  { A platform device (HardwareDataPlatformDevice): from the ACPI
    namespace (_HID, _CID, _UID, _STA, _CRS) or the device tree. }
  TAbiPlatformDevice = record
    { "\_SB_.PCI0.GP17.XHC0", or the device tree path. }
    Path: array[0..PlatformReportPathCapacity - 1] of Char;
    HardwareId: array[0..PlatformReportIdCapacity - 1] of Char;
    CompatibleIds: array[0..PlatformReportCompatibleIds - 1, 0..PlatformReportIdCapacity - 1] of Char;
    CompatibleIdCount: LongWord;
    { _STA (15 when it has none). }
    Status: LongWord;
    UniqueId: QWord;
    { PlatformDevice* flags. }
    Flags: LongWord;
    Segment: LongWord;
    MemoryCount: LongWord;
    IoCount: LongWord;
    InterruptCount: LongWord;
    GpioCount: LongWord;
    SerialBusCount: LongWord;
    Reserved: LongWord;
    Memory: array[0..PlatformReportRanges - 1] of TAbiPlatformRange;
    Io: array[0..PlatformReportRanges - 1] of TAbiPlatformRange;
    Interrupts: array[0..PlatformReportInterrupts - 1] of TAbiPlatformInterrupt;
    Gpios: array[0..PlatformReportGpios - 1] of TAbiPlatformGpio;
    { The driver that took it ("i2c-hid"); empty: none. }
    Driver: array[0..PciDriverNameCapacity - 1] of Char;
  end;
  PAbiPlatformDevice = ^TAbiPlatformDevice;

  { A device on an I2C bus, as the firmware describes it
    (HardwareDataI2cDevice). }
  TAbiI2cDevice = record
    { The platform device's index (HardwareDataPlatformDevice). }
    PlatformIndex: LongWord;
    Address: LongWord;
    { Hertz. }
    Speed: LongWord;
    { I2c* flags. }
    Flags: LongWord;
    DevicePath: array[0..PlatformReportPathCapacity - 1] of Char;
    HardwareId: array[0..PlatformReportIdCapacity - 1] of Char;
    { The controller's path, as the connection names it. }
    Controller: array[0..PlatformReportPathCapacity - 1] of Char;
    DeviceDriver: array[0..PciDriverNameCapacity - 1] of Char;
  end;
  PAbiI2cDevice = ^TAbiI2cDevice;

  TAbiInterruptOwner = record
    { InterruptOwner*. }
    Kind: LongWord;
    Segment: LongWord;
    Id: LongWord;
    Name: array[0..InterruptOwnerNameCapacity - 1] of Char;
  end;

  { A vector in use (HardwareDataInterruptSource). }
  TAbiInterruptSource = record
    Vector: LongWord;
    { InterruptSource*. }
    Kind: LongWord;
    { The ISA IRQ, the global system interrupt, or for a message
      interrupt the requester (bus shl 8 or device shl 3 or function). }
    Number: LongWord;
    { The processor it goes to (its index). }
    TargetProcessor: LongWord;
    { Interrupt* flags. }
    Flags: LongWord;
    OwnerCount: LongWord;
    { How often it came, since start. }
    Count: QWord;
    { Who connected it (several for a shared line). }
    Owners: array[0..InterruptSourceOwners - 1] of TAbiInterruptOwner;
  end;
  PAbiInterruptSource = ^TAbiInterruptSource;

  { A codec dump (HardwareDataHdAudioCodec): whose codec, and how many
    answers follow. }
  TAbiHdAudioCodecDump = record
    { The controller's PCI function. }
    Segment: LongWord;
    Bus: LongWord;
    Device: LongWord;
    FunctionNumber: LongWord;
    { The codec's address on the link (0-14). }
    Address: LongWord;
    EntryCount: LongWord;
    { HdAudioCodecDump* flags. }
    Flags: LongWord;
    Reserved: LongWord;
  end;
  PAbiHdAudioCodecDump = ^TAbiHdAudioCodecDump;

  { A verb sent and the codec's answer. }
  TAbiHdAudioVerbAnswer = record
    { The command word as sent: address (bits 28-31), node (20-27), verb
      and payload (0-19: a twelve-bit verb with an eight-bit payload, or
      a four-bit verb with a sixteen-bit one). }
    Command: LongWord;
    Response: LongWord;
    { 0 when the codec did not answer (Response is then 0). }
    Answered: LongWord;
    Reserved: LongWord;
  end;
  PAbiHdAudioVerbAnswer = ^TAbiHdAudioVerbAnswer;

  { A driver's record (HardwareDataDriverRecord), its Length bytes
    after it. }
  TAbiDriverRecord = record
    { DriverRecord*. }
    Kind: LongWord;
    Length: LongWord;
    { Where the device is ("PCI 0000:01:00.0", "\_SB_.I2CD.TPAD"). }
    Owner: array[0..DriverRecordOwnerCapacity - 1] of Char;
    { Which of its parts ("namespace 1", "port 2"); may be empty. }
    Name: array[0..DriverRecordNameCapacity - 1] of Char;
  end;
  PAbiDriverRecord = ^TAbiDriverRecord;
