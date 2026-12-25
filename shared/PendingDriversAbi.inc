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
  PENDING ABI (user-mode drivers, stage U5: PCI grants): these additions
  belong in shared/Abi.Drivers.inc, where they change the toolchain's C
  headers and runtime, so they are applied there in the main tree. Until
  then the kernel (through the unit PendingDriversAbi), libdriver, the
  driver service, the drivers command and the test programs include
  this file. Once Abi.Drivers.inc has them, the commit marked
  "ABI-DEPENDENT" removes this file, the unit and their uses.

  Abi.Drivers.inc's own change, not here because it edits what is
  there: DriverProtocolMinor 5, with the version history's line for 1.5
  (the text of DriverProtocolMinorWithPci's comment below), and
  DriverProtocolMinorWithPci's uses become DriverProtocolMinor.

  1.5: PCI grants (U5). A PCI function's grant (DriverBusPciFunction):
  its description (ControlGrantPciDescribe), its configuration space
  read whole and written through the kernel's policy
  (ControlGrantPciReadConfig, ControlGrantPciWriteConfig), its memory
  BARs mapped (ControlGrantMapMemory) or read and written by call
  (ControlGrantReadMemory, ControlGrantWriteMemory), its I/O BARs by
  call (ControlGrantPortRead, ControlGrantPortWrite,
  ControlGrantPortScript), its interrupts (the message interrupt, MSI-X
  entry 0 or MSI, and the INTx line, as interrupt objects), decoding
  and bus mastering (ControlGrantEnableDevice, ControlGrantEnableDma),
  DMA buffers in the host's own IOMMU domain (ControlGrantAllocateDma,
  ControlGrantFreeDma), its reset (ControlGrantResetDevice); the
  random number, input and block classes (DriverClassRandom,
  DriverClassInput, DriverClassBlock); a PCI driver's grant policy in
  the driver index (DriverServiceRegisterPciPolicy); PCI matches.
}

const
  { The version a relay and a host speak with PCI grants (U5). }
  DriverProtocolMinorWithPci = 5;

  { TAbiDriverAddDevice.BusKind (1.5): one PCI function whose registers,
    interrupts and DMA the driver drives itself, through the kernel's
    checks (ControlGrantPci*, ControlGrantMapMemory, ControlGrantPort*,
    ControlGrantEnable*, ControlGrant*Dma, ControlGrantResetDevice).
    Its description's resources are by place: 0 to 5 its BARs (Kind 0
    for a BAR it does not have and the upper half of a 64-bit one),
    GrantPciMessageResource its message interrupt (MSI-X table entry 0,
    else MSI; Kind 0 without either) and GrantPciLineResource its INTx
    line (level triggered: masked with the command register's interrupt
    disable bit until acknowledged; Kind 0 if it has none). }
  DriverBusPciFunction = 4;
  GrantPciMessageResource = 6;
  GrantPciLineResource = 7;
  GrantPciBarCount = 6;

  { TAbiRelayStatus.GrantKinds and TAbiDeviceBinding.GrantKinds (1.5). }
  DriverGrantPci = $0080;
  DriverGrantDma = $0100;
  DriverGrantPorts = $0200;

  { TAbiGrantResource.Flags of a PCI BAR (1.5). }
  GrantResourcePrefetchable = $04;
  GrantResource64Bit = $08;

  { Classes (1.5). }
  { A hardware random number generator: the relay registers an entropy
    source (Io.EntropySources) whose reads are DriverControlRandomFill
    reads the driver fills with random bytes. }
  DriverClassRandom = 9;
  { Input (keys, buttons, relative and absolute pointers, wheels): the
    driver says what it is and hands events up with input reports
    (DriverControlInputEvent reads the relay keeps posted); the relay
    feeds them to the kernel's input (Io.InputEvents) as a keyboard and
    a pointing device of their own. }
  DriverClassInput = 10;
  { A block device (a disk: an SD card): the driver publishes it with a
    block event (DriverControlBlockEvent: its block size, count, a
    medium's identity), and answers reads and writes at byte offsets
    (Offset, whole blocks, at most a pool slot each: the relay splits
    the block layer's requests) and flushes (DriverControlBlockFlush).
    Requests outstanding when the driver fails are sent again to the
    next instance. }
  DriverClassBlock = 11;

  { Class requests (1.5). }
  { A random number read: fill the buffer (Value: the bytes given). }
  DriverControlRandomFill = 1240;
  { An input report (TAbiDriverInputReport), completed when the driver
    has something to say. }
  DriverControlInputEvent = 1241;
  { A block event (TAbiDriverBlockEvent): the disk published, its
    medium gone or changed. }
  DriverControlBlockEvent = 1242;
  { Writes so far on the medium for good (a control request without a
    buffer). }
  DriverControlBlockFlush = 1243;

  { TAbiDriverInputReport.Kind. }
  { Published: what the device has (InputCapability*), its name and
    its absolute axes' ranges. }
  DriverInputPublished = 1;
  { Events: Count events, then the device's report ends (Linux's
    EV_SYN/SYN_REPORT, which is not sent itself). }
  DriverInputEvents = 2;
  { TAbiDriverInputReport.Capabilities. }
  DriverInputKeys = $0001;
  DriverInputRelative = $0002;
  DriverInputAbsolute = $0004;
  DriverInputButtons = $0008;
  DriverInputWheel = $0010;
  DriverInputNameLength = 64;
  DriverInputMaximumEvents = 32;
  { TAbiDriverInputEventItem.Kind, Linux's event types (EV_KEY, EV_REL,
    EV_ABS); Code is Linux's code (KEY_*, BTN_*, REL_*, ABS_*). }
  DriverInputEventKey = 1;
  DriverInputEventRelative = 2;
  DriverInputEventAbsolute = 3;

  { TAbiDriverBlockEvent.Kind. }
  DriverBlockPublished = 1;
  { The medium went (a card taken out): requests fail with ErrorNoDevice
    until a medium is published again. }
  DriverBlockMediumGone = 2;
  { TAbiDriverBlockEvent.Flags. }
  DriverBlockReadOnly = $0001;
  DriverBlockRemovable = $0002;
  DriverBlockModelLength = 40;

  { --- PCI grant calls (1.5) ------------------------------------------ }

  { TAbiGrantPciDescription out. }
  ControlGrantPciDescribe = 1160;
  { TAbiGrantPciConfig: Width bytes (1, 2, 4) at Offset of the
    function's configuration space, aligned. Reads: anywhere in it.
    Writes: as the kernel's policy allows (PCI grant policy below);
    refused ones fail with ErrorAccessDenied. }
  ControlGrantPciReadConfig = 1161;
  ControlGrantPciWriteConfig = 1162;
  { TAbiGrantMapMemory: maps Length bytes from Offset (whole pages) of
    a memory BAR into the caller, uncached or write-combining; Address
    out. A BAR that shares a page with another function's registers is
    not mappable (ControlGrantReadMemory and ControlGrantWriteMemory
    reach it), nor are the pages of its MSI-X table and pending bits
    (ErrorAccessDenied). The mapping is redirected to a page of nothing
    when the device is fenced. }
  ControlGrantMapMemory = 1163;
  { TAbiGrantMemoryAccess on an I/O BAR (a ports resource): Width bytes
    at Offset within it. }
  ControlGrantPortRead = 1164;
  ControlGrantPortWrite = 1165;
  { TAbiGrantPortScript: up to GrantPortScriptMaximum steps run by the
    kernel in one call (reads, writes, waits for bits), each checked
    against its resource. }
  ControlGrantPortScript = 1166;
  { TAbiGrantPciEnable: memory and I/O decoding (GrantEnableMemory,
    GrantEnablePorts; the bits clear turn them off). }
  ControlGrantEnableDevice = 1167;
  { TAbiGrantPciEnable: bus mastering on (GrantEnableBusMaster) or off.
    Refused until the grant has DMA (a translated domain of its own,
    or unconfined DMA where the setting allows it). }
  ControlGrantEnableDma = 1168;
  { TAbiGrantDmaBuffer: Bytes (whole pages, at most
    GrantDmaMaximumBytes a buffer, GrantDmaMaximumTotal in all) of
    zeroed memory the device reaches at DeviceAddress (out); the handle
    of a section of it is returned, which the host maps. The pages are
    the relay's: they stay mapped for the device until
    ControlGrantFreeDma, or the device is reset after the host ends. }
  ControlGrantAllocateDma = 1169;
  { TAbiGrantDmaBuffer: the buffer at DeviceAddress unmapped for the
    device (the IOMMU's caches invalidated) and given back. }
  ControlGrantFreeDma = 1170;
  { TAbiGrantPciReset: the function reset (its strongest method the
    kernel knows; Method out, PciResetMethod*), its configuration
    restored; bus mastering is off after it. }
  ControlGrantResetDevice = 1171;

  { TAbiGrantPciDescription.MessageKind. }
  GrantPciMessageNone = 0;
  GrantPciMessageMsi = 1;
  GrantPciMessageMsix = 2;
  { TAbiGrantPciDescription.DmaMode. }
  { The grant has no DMA (the driver's policy did not ask, or it was
    refused: DmaRefusal says why). }
  GrantDmaNone = 0;
  { Buffers in an IOMMU domain of the host's own (translated; nothing
    else is reachable). }
  GrantDmaTranslated = 1;
  { No IOMMU translates the function's DMA: device addresses are bus
    addresses of the relay's pages; the device is not DMA-isolated
    (Drivers/DmaWithoutIommu, driver.dma-without-iommu=unconfined). }
  GrantDmaUnconfined = 2;
  { TAbiGrantPciDescription.DmaRefusal. }
  GrantDmaRefusedNotAsked = 1;
  GrantDmaRefusedNoIommu = 2;
  GrantDmaRefusedNoInterruptRemapping = 3;
  GrantDmaRefusedSharedGroup = 4;
  GrantDmaRefusedNoDomain = 5;
  { TAbiGrantPciDescription.Flags. }
  GrantPciExpress = $0001;
  GrantPciCanReset = $0002;

  { TAbiGrantMapMemory.Flags. }
  GrantMapWriteCombining = $0001;
  { TAbiGrantPciEnable.Flags. }
  GrantEnableMemory = $0001;
  GrantEnablePorts = $0002;
  GrantEnableBusMaster = $0001;
  { TAbiGrantDmaBuffer.Flags. }
  { The device only reads it. }
  GrantDmaDeviceReadOnly = $0001;
  { Below 4 GiB (a 32-bit DMA engine; also the default when the
    function's DMA attributes limit it). }
  GrantDma32Bit = $0002;
  GrantDmaMaximumBytes = 4 * 1024 * 1024;
  GrantDmaMaximumTotal = 16 * 1024 * 1024;
  GrantDmaMaximumBuffers = 64;

  { TAbiGrantPortStep.Kind. }
  GrantPortStepRead = 1;
  GrantPortStepWrite = 2;
  { Read until (value and Mask) = Value, or the script's time-out. }
  GrantPortStepWaitFor = 3;
  GrantPortScriptMaximum = 32;
  GrantPortScriptMaximumMicroseconds = 10000;

  { TAbiGrantPciReset.Method: as Io.PciReset's TPciResetMethod, plus 1. }
  GrantPciResetNone = 0;

  { --- PCI grant policy (the driver index) ---------------------------- }

  { Service to kernel, after the driver's DriverServiceRegisterDriver: a
    PCI driver's grant policy from its manifest's [grant]
    (TAbiDriverServicePciPolicy). }
  DriverServiceRegisterPciPolicy = 6;

  { TAbiDriverServicePciPolicy.Rights. }
  { The grant may have DMA. }
  DriverPciRightDma = $0001;
  { It may reach I/O BARs. }
  DriverPciRightPorts = $0002;
  { It may change the PCIe link's ASPM and clock request bits (Link
    Control bits 0, 1 and 8). }
  DriverPciRightAspm = $0004;
  { It may turn the device's LTR mechanism on (Device Control 2 bit 10). }
  DriverPciRightLtr = $0008;
  DriverPciRightsKnown = $000F;
  DriverPciMaximumConfigRanges = 8;

type
  TAbiGrantPciDescription = record
    Size: LongWord;
    Flags: LongWord;
    VendorId: Word;
    DeviceId: Word;
    SubsystemVendorId: Word;
    SubsystemId: Word;
    ClassCode: Byte;
    Subclass: Byte;
    ProgrammingInterface: Byte;
    Revision: Byte;
    Segment: Word;
    Bus: Byte;
    Device: Byte;
    FunctionNumber: Byte;
    Reserved0: array[0..2] of Byte;
    { 256 or 4096. }
    ConfigurationBytes: LongWord;
    { GrantPciMessage*; MSI-X's table and pending bits (BAR, offset,
      bytes). }
    MessageKind: LongWord;
    MsixTableBar: LongWord;
    MsixTableOffset: LongWord;
    MsixTableBytes: LongWord;
    MsixPendingBar: LongWord;
    MsixPendingOffset: LongWord;
    MsixPendingBytes: LongWord;
    { GrantDma*; GrantDmaRefused* when none. }
    DmaMode: LongWord;
    DmaRefusal: LongWord;
    { The first device address the function cannot put out (0: none). }
    DmaAddressLimit: QWord;
    { The reset methods it has (bit N: Io.PciReset's method N). }
    ResetMethods: LongWord;
    Reserved1: LongWord;
  end;
  PAbiGrantPciDescription = ^TAbiGrantPciDescription;

  TAbiGrantPciConfig = record
    Size: LongWord;
    Width: LongWord;
    Offset: LongWord;
    Reserved: LongWord;
    Value: QWord;
  end;

  TAbiGrantMapMemory = record
    Size: LongWord;
    Index: LongWord;
    Offset: QWord;
    Length: QWord;
    Flags: LongWord;
    Reserved: LongWord;
    Address: QWord;
  end;

  TAbiGrantPortStep = record
    { GrantPortStep*. }
    Kind: Byte;
    Width: Byte;
    { The ports resource (a BAR's place). }
    Index: Byte;
    Reserved: Byte;
    Offset: LongWord;
    Value: LongWord;
    Mask: LongWord;
  end;

  TAbiGrantPortScript = record
    Size: LongWord;
    Count: LongWord;
    { How long a wait step may take in all (at most
      GrantPortScriptMaximumMicroseconds). }
    TimeoutMicroseconds: LongWord;
    { Out: the step that failed (its wait timed out), Count if none. }
    Failed: LongWord;
    Steps: array[0..GrantPortScriptMaximum - 1] of TAbiGrantPortStep;
    { Out: each read step's value. }
    Results: array[0..GrantPortScriptMaximum - 1] of LongWord;
  end;

  TAbiGrantPciEnable = record
    Size: LongWord;
    Flags: LongWord;
  end;

  TAbiGrantDmaBuffer = record
    Size: LongWord;
    Flags: LongWord;
    Bytes: QWord;
    DeviceAddress: QWord;
  end;

  TAbiGrantPciReset = record
    Size: LongWord;
    Method: LongWord;
  end;

  TAbiDriverInputAxis = record
    Minimum: LongInt;
    Maximum: LongInt;
  end;

  TAbiDriverInputEventItem = record
    { DriverInputEvent*. }
    Kind: Word;
    Code: Word;
    Value: LongInt;
  end;

  { An input report (DriverControlInputEvent), in the pool. }
  TAbiDriverInputReport = record
    Size: LongWord;
    { DriverInput*. }
    Kind: LongWord;
    ReportTime: QWord;
    { Published. }
    Capabilities: LongWord;
    Reserved: LongWord;
    Name: array[0..DriverInputNameLength - 1] of Char;
    { ABS_X and ABS_Y's ranges. }
    AxisX: TAbiDriverInputAxis;
    AxisY: TAbiDriverInputAxis;
    { Events. }
    Count: LongWord;
    Reserved2: LongWord;
    Events: array[0..DriverInputMaximumEvents - 1] of TAbiDriverInputEventItem;
  end;
  PAbiDriverInputReport = ^TAbiDriverInputReport;

  { A block event (DriverControlBlockEvent), in the pool. }
  TAbiDriverBlockEvent = record
    Size: LongWord;
    { DriverBlock*. }
    Kind: LongWord;
    BlockBytes: LongWord;
    { DriverBlock* flags. }
    Flags: LongWord;
    BlockCount: QWord;
    { A removable medium's identity (an SD card's CID folded), 0 if
      none. }
    MediumIdentity: QWord;
    Model: array[0..DriverBlockModelLength - 1] of Char;
  end;
  PAbiDriverBlockEvent = ^TAbiDriverBlockEvent;

  TAbiDriverPciConfigRange = record
    First: Word;
    Last: Word;
  end;

  TAbiDriverServicePciPolicy = record
    Header: TAbiDriverMessageHeader;
    Name: array[0..DriverNameLength - 1] of Char;
    { DriverPciRight*. }
    Rights: LongWord;
    RangeCount: LongWord;
    { Configuration space ranges the driver may write (vendor-specific
      registers), each within 0x40 to 0xFFF. }
    Ranges: array[0..DriverPciMaximumConfigRanges - 1] of TAbiDriverPciConfigRange;
  end;
  PAbiDriverServicePciPolicy = ^TAbiDriverServicePciPolicy;
