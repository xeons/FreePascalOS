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
  Virtio devices on PCI (virtio 1.0, "modern" devices), and the same
  devices behind the virtio-mmio transport (Linux's
  drivers/virtio/virtio_mmio.c, below).

  A virtio device describes its register areas through PCI vendor
  capabilities: the common configuration (features, status, queues),
  where to notify a queue, the interrupt status, and the device specific
  configuration. Each lies in one of the device's memory BARs.

  Starting a device: reset it, acknowledge it, agree on features (only
  ones both sides know, always including VIRTIO_F_VERSION_1), set up its
  queues, then tell it the driver is ready.

  Queues are "split" virtqueues: a descriptor table of buffers (device
  address, length, flags, next), an available ring where the driver puts
  the first descriptor of each request, and a used ring where the device
  puts what it has finished. Each part gets a page of its own (virtio
  1.0 places them independently). A driver either keeps one request in
  flight per queue, starting at descriptor 0 (SubmitVirtqueueChain,
  TakeVirtqueueCompletion: the block driver), or offers many chains at
  once and takes each finished one back by its head (OfferVirtqueueChain,
  NotifyVirtqueue, TakeVirtqueueUsedChain: the network driver).

  DMA (Io.Dma): the device's attributes are read when it is opened
  (Device.Dma); the queue parts are shared DMA memory and the device is
  given their device addresses. Drivers give it device addresses for
  their buffers too (AllocateDmaBuffer, or TranslateDmaAddress for
  memory found some other way) and bracket streaming buffers with the
  cache maintenance calls. VIRTIO_F_ACCESS_PLATFORM is accepted when
  offered: the driver does give translated addresses; a device that
  does not offer it goes around the IOMMU, so its group is given the
  identity domain (Io.DmaRemapping.RequestDirectDma). A used ring entry
  whose id is not a descriptor of the queue is skipped
  (Drivers.VirtioUsedRing); the lengths are the drivers' to clamp.

  Interrupts come by MSI-X: queue interrupts go through table entry 0,
  and configuration changes too if the driver asks for them (a network
  card's link).

  virtio-mmio (virtio 1.x section 4.2): one register block, found by
  the device tree ("virtio,mmio"), ACPI (LNRO0005) or the kernel
  option virtio_mmio.device= (Drivers.VirtioMmioBus, which makes a
  function sub-node "virtio-mmio.<kind>" for each device behind a
  transport, its interface a TVirtioMmioTransport). The same driver
  routines run on it: OpenVirtioNodeDevice opens either transport.
  Version 2 is the modern layout (each queue part's address in two
  32-bit halves, QueueReady); version 1, the legacy one, takes the
  guest's page size and one page frame number per queue, the parts in
  one block laid out as the legacy vring (descriptors, the available
  ring right after them, the used ring at the next page), and no
  VIRTIO_F_VERSION_1 (nor FEATURES_OK); version 3 waits for a reset to
  finish. Notifications are the queue's index written to QueueNotify
  (32 bits). One interrupt line, maybe shared: its handler reads
  InterruptStatus, acknowledges what it read and calls the driver's
  handler for queues (bit 0) and configuration changes (bit 1), as
  vm_interrupt does.
}
unit Drivers.VirtioPci;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Pci,
  Io.Dma,
  Kernel.Interrupts;

const
  VirtioVendorId = $1AF4;
  { Modern device ids are $1040 + the virtio device type. }
  VirtioModernDeviceIdBase = $1040;
  VirtioDeviceTypeNetwork = 1;
  VirtioDeviceTypeBlock = 2;
  VirtioDeviceTypeConsole = 3;
  VirtioDeviceTypeEntropy = 4;
  VirtioDeviceTypeBalloon = 5;
  VirtioDeviceType9p = 9;
  VirtioDeviceTypeGpu = 16;
  VirtioDeviceTypeInput = 18;
  VirtioDeviceTypeIommu = 23;
  VirtioDeviceTypeSound = 25;
  VirtioDeviceTypeFs = 26;

  VirtioTransportPci = 0;
  VirtioTransportMmio = 1;

  VirtioFeatureVersion1 = 32;
  { The device reaches memory the platform's way (translated, behind an
    IOMMU or bus windows). }
  VirtioFeatureAccessPlatform = 33;

  VirtqueueDescriptorNext = 1;
  VirtqueueDescriptorWrite = 2;

  MaximumQueueSize = 64;

type
  TVirtqueueDescriptor = packed record
    Address: QWord;
    Length: LongWord;
    Flags: Word;
    Next: Word;
  end;
  PVirtqueueDescriptor = ^TVirtqueueDescriptor;

  PVirtqueue = ^TVirtqueue;
  TVirtqueue = record
    Index: Word;
    Size: Word;
    Descriptors: PVirtqueueDescriptor;
    { flags, idx, ring[Size] }
    Available: PWord;
    { flags, idx, then (id: LongWord, length: LongWord) pairs }
    Used: PByte;
    NotifyAddress: PWord;
    { virtio-mmio: notified by a 32-bit write of the index to
      NotifyAddress (QueueNotify). }
    NotifiesBy32Bits: Boolean;
    { virtio-mmio version 1: the three parts in DescriptorsMemory, laid
      out as the legacy vring. }
    LegacyLayout: Boolean;
    LastSeenUsed: Word;
    DescriptorsMemory: TDmaBuffer;
    AvailableMemory: TDmaBuffer;
    UsedMemory: TDmaBuffer;
  end;

  PPVirtqueue = ^PVirtqueue;

  { What Drivers.VirtioMmioBus hands a virtio-mmio function sub-node:
    the register block, its interrupt (the platform device's first)
    and what the probe read. }
  PVirtioMmioTransport = ^TVirtioMmioTransport;
  TVirtioMmioTransport = record
    { A PPlatformDevice (Io.PlatformDevices): memory 0, interrupt 0,
      the DMA attributes. }
    Platform: Pointer;
    Base: QWord;
    Length: QWord;
    Version: LongWord;
    DeviceId: LongWord;
    VendorId: LongWord;
  end;

  PVirtioDevice = ^TVirtioDevice;
  TVirtioDevice = record
    { VirtioTransport*. }
    Transport: LongWord;
    Pci: PPciDevice;
    { virtio-mmio: the transport, its mapped registers and version. }
    MmioTransport: PVirtioMmioTransport;
    Mmio: PByte;
    MmioVersion: LongWord;
    { virtio-mmio: the driver's handler, which the line's handler calls
      after acknowledging. }
    InterruptHandler: TInterruptHandler;
    InterruptContext: Pointer;
    { What the device reaches by DMA and how (GetPciDmaAttributes). }
    Dma: TDmaAttributes;
    Common: PByte;
    NotifyBase: PByte;
    NotifyMultiplier: LongWord;
    InterruptStatus: PByte;
    DeviceConfiguration: PByte;
    UsesInterrupts: Boolean;
    { Configuration changes come by interrupt too. }
    ConfigurationChangesSignalled: Boolean;
    { The features agreed on (for resetting the device again). }
    AcceptedFeatures: QWord;
    { The register areas' mappings (CloseVirtioDevice unmaps them). }
    MappingCount: Integer;
    Mappings: array[0..3] of record
      Base: Pointer;
      Bytes: QWord;
    end;
  end;

{ Finds the register areas of a virtio PCI device and resets it.
  False if it is not a modern virtio device. }
function OpenVirtioDevice(Pci: PPciDevice; out Device: TVirtioDevice): Boolean;
{ The same for the device behind a virtio-mmio transport. }
function OpenVirtioMmioDevice(Transport: PVirtioMmioTransport; out Device: TVirtioDevice): Boolean;
{ Either: a PCI function's node, or a virtio-mmio function sub-node. }
function OpenVirtioNodeDevice(Node: Pointer; out Device: TVirtioDevice): Boolean;
{ A legacy device (virtio-mmio version 1): no VIRTIO_F_VERSION_1, so
  the drivers' legacy layouts (virtio-net's 10-byte header). }
function VirtioDeviceIsLegacy(constref Device: TVirtioDevice): Boolean;
{ Agrees on features: Wanted (bit numbers below 64) and'ed with what the
  device offers, plus VIRTIO_F_VERSION_1. Returns the accepted set, or
  False if the device refuses. }
function NegotiateVirtioFeatures(var Device: TVirtioDevice; Wanted: QWord; out Accepted: QWord): Boolean;
{ Sets up queue Index with up to MaximumQueueSize entries. }
function SetUpVirtqueue(var Device: TVirtioDevice; Index: Word; out Queue: TVirtqueue): Boolean;
{ Connects Handler to the device's queue interrupts (MSI-X); without
  MSI-X the driver polls. Call after the queues are set up. }
procedure ConnectVirtioInterrupt(var Device: TVirtioDevice; var Queue: TVirtqueue;
  Handler: TInterruptHandler; Context: Pointer);
{ The same for Count queues at once (Queues[0..Count-1]), and with
  WithConfigurationChanges for changes of the device's configuration
  too. }
procedure ConnectVirtioQueuesInterrupt(var Device: TVirtioDevice; Queues: PPVirtqueue; Count: Integer;
  WithConfigurationChanges: Boolean; Handler: TInterruptHandler; Context: Pointer);
{ Tells the device the driver is ready. }
procedure StartVirtioDevice(var Device: TVirtioDevice);
{ After waking from suspend to RAM reset the device: resets it, agrees
  on the same features, gives it Queue again (emptied) with its
  interrupt vector, and starts it. False if the device refuses. }
function RestartVirtioDevice(var Device: TVirtioDevice; var Queue: TVirtqueue): Boolean;
{ The same for Count queues (their descriptors emptied too: the driver
  writes them again). }
function RestartVirtioDeviceQueues(var Device: TVirtioDevice; Queues: PPVirtqueue; Count: Integer): Boolean;
procedure FailVirtioDevice(var Device: TVirtioDevice);

{ A driver's stop (docs/architecture/stop-and-start.md): resets the
  device (it stops using its queues and interrupting) and takes its
  message interrupt connected with Handler and Context away. }
procedure StopVirtioDevice(var Device: TVirtioDevice; Handler: TInterruptHandler; Context: Pointer);
{ A driver's removal: Queue's memory freed (the device reset first). }
procedure FreeVirtqueue(var Queue: TVirtqueue);
{ ... and the register areas unmapped. }
procedure CloseVirtioDevice(var Device: TVirtioDevice);

{ Makes the descriptor chain starting at descriptor 0 available and
  notifies the device. }
procedure SubmitVirtqueueChain(var Queue: TVirtqueue);
{ True if the device has finished a chain since the last call. }
function TakeVirtqueueCompletion(var Queue: TVirtqueue): Boolean;
{ Makes the chain starting at descriptor Head available, without telling
  the device yet. }
procedure OfferVirtqueueChain(var Queue: TVirtqueue; Head: Word);
{ Tells the device that chains were offered. }
procedure NotifyVirtqueue(var Queue: TVirtqueue);
{ The next chain the device finished: its head and the bytes it wrote
  into it. False if there is none. }
function TakeVirtqueueUsedChain(var Queue: TVirtqueue; out Head: Word; out Length: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Memory.DeviceMapping,
  Io.PciMessageInterrupts,
  Io.PlatformDevices,
  Io.NodeDma,
  Io.DmaRemapping,
  Io.DeviceNodes,
  Io.PciBus,
  Io.SubFunctions,
  Abi.SystemCalls,
  Kernel.Arch.TrapFrame,
  Drivers.VirtioUsedRing;

const
  PciConfigurationCapabilitiesPointer = $34;
  PciStatusHasCapabilities = $0010;
  CapabilityVendorSpecific = $09;
  MaximumCapabilities = 48;

  { Virtio capability: cfg_type at 3, bar at 4, offset at 8, length at 12. }
  CapabilityConfigurationType = 3;
  CapabilityBar = 4;
  CapabilityOffset = 8;
  CapabilityLength = 12;
  CapabilityNotifyMultiplier = 16;
  ConfigurationCommon = 1;
  ConfigurationNotify = 2;
  ConfigurationInterruptStatus = 3;
  ConfigurationDevice = 4;

  { Common configuration. }
  CommonDeviceFeatureSelect = 0;
  CommonDeviceFeature = 4;
  CommonDriverFeatureSelect = 8;
  CommonDriverFeature = 12;
  CommonConfigurationVector = 16;
  CommonDeviceStatus = 20;
  CommonQueueSelect = 22;
  CommonQueueSize = 24;
  CommonQueueVector = 26;
  CommonQueueEnable = 28;
  CommonQueueNotifyOffset = 30;
  CommonQueueDescriptors = 32;
  CommonQueueAvailable = 40;
  CommonQueueUsed = 48;

  StatusAcknowledge = 1;
  StatusDriver = 2;
  StatusDriverReady = 4;
  StatusFeaturesAccepted = 8;
  StatusFailed = 128;

  NoVector = $FFFF;

  { A reset (status written 0) must read back as 0 within this. }
  ResetTimeoutNanoseconds = 1000000000;

  { Each part of a queue (descriptors, available ring, used ring) gets
    this much; MaximumQueueSize entries of each fit. }
  QueuePartBytes = 4096;

  { virtio-mmio's registers (uapi/linux/virtio_mmio.h). }
  MmioMagicValue = $000;
  MmioVersion = $004;
  MmioDeviceId = $008;
  MmioVendorId = $00C;
  MmioDeviceFeatures = $010;
  MmioDeviceFeaturesSelect = $014;
  MmioDriverFeatures = $020;
  MmioDriverFeaturesSelect = $024;
  MmioGuestPageSize = $028;
  MmioQueueSelect = $030;
  MmioQueueNumberMaximum = $034;
  MmioQueueNumber = $038;
  MmioQueueAlign = $03C;
  MmioQueuePfn = $040;
  MmioQueueReady = $044;
  MmioQueueNotify = $050;
  MmioInterruptStatus = $060;
  MmioInterruptAcknowledge = $064;
  MmioStatus = $070;
  MmioQueueDescriptorsLow = $080;
  MmioQueueDescriptorsHigh = $084;
  MmioQueueAvailableLow = $090;
  MmioQueueAvailableHigh = $094;
  MmioQueueUsedLow = $0A0;
  MmioQueueUsedHigh = $0A4;
  MmioConfiguration = $100;
  MmioInterruptVring = 1 shl 0;
  MmioInterruptConfig = 1 shl 1;
  { 'v' | 'i' << 8 | 'r' << 16 | 't' << 24 }
  MmioMagic = $74726976;
  { VIRTIO_MMIO_VRING_ALIGN, and the guest page size a version 1
    device is told. }
  MmioPageSize = 4096;
  { A version 3 reset is polled every millisecond (vm_reset's fsleep),
    within ResetTimeoutNanoseconds. }
  MmioResetPollNanoseconds = 1000000;
  { The legacy vring of MaximumQueueSize entries: descriptors and the
    available ring in the first page, the used ring in the second. }
  LegacyRingBytes = 2 * MmioPageSize;

{ --- Register access ------------------------------------------------------ }

function Read8(Base: PByte; Offset: LongWord): Byte;
begin
  Result := PByte(Base + Offset)^;
  FullMemoryBarrier;
end;

procedure Write8(Base: PByte; Offset: LongWord; Value: Byte);
begin
  FullMemoryBarrier;
  PByte(Base + Offset)^ := Value;
end;

function Read16(Base: PByte; Offset: LongWord): Word;
begin
  Result := PWord(Base + Offset)^;
  FullMemoryBarrier;
end;

procedure Write16(Base: PByte; Offset: LongWord; Value: Word);
begin
  FullMemoryBarrier;
  PWord(Base + Offset)^ := Value;
end;

function Read32(Base: PByte; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Base + Offset)^;
  FullMemoryBarrier;
end;

procedure Write32(Base: PByte; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Base + Offset)^ := Value;
end;

procedure Write64(Base: PByte; Offset: LongWord; Value: QWord);
begin
  Write32(Base, Offset, LongWord(Value));
  Write32(Base, Offset + 4, LongWord(Value shr 32));
end;

{ --- Finding the register areas ------------------------------------------- }

{ Maps the area a virtio capability at CapabilityOffset describes (the
  mapping remembered for CloseVirtioDevice). }
function MapCapabilityArea(var Device: TVirtioDevice; Capability: Word): PByte;
var
  Pci: PPciDevice;
  Bar: TPciBar;
  Offset: LongWord;
  Length: LongWord;
  PageStart: QWord;
  WithinPage: QWord;
begin
  Result := nil;
  Pci := Device.Pci;
  if not PciReadBar(Pci, PciRead8(Pci, Capability + CapabilityBar), Bar) or Bar.IsIoPort then
    Exit;
  Offset := PciRead32(Pci, Capability + CapabilityOffset);
  Length := PciRead32(Pci, Capability + CapabilityLength);
  PageStart := (Bar.PhysicalAddress + Offset) and not QWord($FFF);
  WithinPage := (Bar.PhysicalAddress + Offset) and QWord($FFF);
  Result := PByte(MapDeviceMemory(PageStart, WithinPage + Length));
  if Result = nil then
    Exit;
  if Device.MappingCount <= High(Device.Mappings) then
  begin
    Device.Mappings[Device.MappingCount].Base := Result;
    Device.Mappings[Device.MappingCount].Bytes := WithinPage + Length;
    Inc(Device.MappingCount);
  end;
  Result := Result + WithinPage;
end;

{ Resets the device (a bounded wait for it to say so), then acknowledges
  it. False if the reset did not finish. }
function ReadStatus(var Device: TVirtioDevice): Byte;
begin
  if Device.Transport = VirtioTransportMmio then
    Result := Byte(Read32(Device.Mmio, MmioStatus) and $FF)
  else
    Result := Read8(Device.Common, CommonDeviceStatus);
end;

procedure WriteStatus(var Device: TVirtioDevice; Status: Byte);
begin
  if Device.Transport = VirtioTransportMmio then
    Write32(Device.Mmio, MmioStatus, Status)
  else
    Write8(Device.Common, CommonDeviceStatus, Status);
end;

{ vm_reset: status 0; only version 3 says when the reset is done. }
function ResetMmioDevice(var Device: TVirtioDevice): Boolean;
var
  Deadline: QWord;
  Waited: QWord;
begin
  Write32(Device.Mmio, MmioStatus, 0);
  Result := True;
  if Device.MmioVersion < 3 then
    Exit;
  Deadline := ClockNanoseconds + ResetTimeoutNanoseconds;
  while (Read32(Device.Mmio, MmioStatus) and $FF) <> 0 do
  begin
    if ClockNanoseconds > Deadline then
      Exit(False);
    Waited := ClockNanoseconds + MmioResetPollNanoseconds;
    while ClockNanoseconds < Waited do
      CpuRelax;
  end;
end;

function ResetAndAcknowledge(var Device: TVirtioDevice): Boolean;
var
  Deadline: QWord;
begin
  Result := False;
  if Device.Transport = VirtioTransportMmio then
  begin
    if not ResetMmioDevice(Device) then
      Exit;
    WriteStatus(Device, StatusAcknowledge);
    WriteStatus(Device, StatusAcknowledge or StatusDriver);
    Exit(True);
  end;
  Write8(Device.Common, CommonDeviceStatus, 0);
  Deadline := ClockNanoseconds + ResetTimeoutNanoseconds;
  while Read8(Device.Common, CommonDeviceStatus) <> 0 do
  begin
    if ClockNanoseconds > Deadline then
      Exit;
    CpuRelax;
  end;
  Write8(Device.Common, CommonDeviceStatus, StatusAcknowledge);
  Write8(Device.Common, CommonDeviceStatus, StatusAcknowledge or StatusDriver);
  Result := True;
end;

function OpenVirtioDevice(Pci: PPciDevice; out Device: TVirtioDevice): Boolean;
var
  Capability: Word;
  Steps: Integer;
begin
  FillMemory(@Device, SizeOf(Device), 0);
  Device.Pci := Pci;
  Result := False;
  if (Pci^.VendorId <> VirtioVendorId) or
     ((PciRead16(Pci, PciConfigurationStatus) and PciStatusHasCapabilities) = 0) then
    Exit;
  Capability := PciRead8(Pci, PciConfigurationCapabilitiesPointer) and $FC;
  Steps := 0;
  while (Capability <> 0) and (Steps < MaximumCapabilities) do
  begin
    if PciRead8(Pci, Capability) = CapabilityVendorSpecific then
    begin
      case PciRead8(Pci, Capability + CapabilityConfigurationType) of
        ConfigurationCommon:
          if Device.Common = nil then
            Device.Common := MapCapabilityArea(Device, Capability);
        ConfigurationNotify:
          if Device.NotifyBase = nil then
          begin
            Device.NotifyBase := MapCapabilityArea(Device, Capability);
            Device.NotifyMultiplier := PciRead32(Pci, Capability + CapabilityNotifyMultiplier);
          end;
        ConfigurationInterruptStatus:
          if Device.InterruptStatus = nil then
            Device.InterruptStatus := MapCapabilityArea(Device, Capability);
        ConfigurationDevice:
          if Device.DeviceConfiguration = nil then
            Device.DeviceConfiguration := MapCapabilityArea(Device, Capability);
      end;
    end;
    Capability := PciRead8(Pci, Capability + 1) and $FC;
    Inc(Steps);
  end;
  if (Device.Common = nil) or (Device.NotifyBase = nil) or (Device.DeviceConfiguration = nil) then
    Exit;

  GetPciFunctionDmaAttributes(Pci, Device.Dma);
  PciEnableDevice(Pci, True);
  Result := ResetAndAcknowledge(Device);
  { A device that does not offer VIRTIO_F_ACCESS_PLATFORM reaches
    memory by physical address, around the IOMMU (QEMU's without
    iommu_platform=on): its group sees physical memory. }
  if Result and DmaIsTranslated(Device.Dma) then
  begin
    Write32(Device.Common, CommonDeviceFeatureSelect, 1);
    if (Read32(Device.Common, CommonDeviceFeature) and (LongWord(1) shl (VirtioFeatureAccessPlatform - 32))) = 0 then
      RequestDirectDma(Pci, 'virtio device without ACCESS_PLATFORM goes around the IOMMU');
  end;
end;

function OpenVirtioMmioDevice(Transport: PVirtioMmioTransport; out Device: TVirtioDevice): Boolean;
var
  Platform: PPlatformDevice;
begin
  FillMemory(@Device, SizeOf(Device), 0);
  Result := False;
  if (Transport = nil) or (Transport^.Length < MmioConfiguration) then
    Exit;
  Device.Transport := VirtioTransportMmio;
  Device.MmioTransport := Transport;
  Device.Mmio := PByte(MapDeviceMemory(Transport^.Base, Transport^.Length));
  if Device.Mmio = nil then
    Exit;
  Device.Mappings[0].Base := Device.Mmio;
  Device.Mappings[0].Bytes := Transport^.Length;
  Device.MappingCount := 1;
  Device.MmioVersion := Read32(Device.Mmio, MmioVersion);
  if (Read32(Device.Mmio, MmioMagicValue) <> MmioMagic) or (Device.MmioVersion < 1) or
     (Device.MmioVersion > 3) then
    Exit;
  Device.DeviceConfiguration := Device.Mmio + MmioConfiguration;
  Platform := PPlatformDevice(Transport^.Platform);
  if Platform <> nil then
    Device.Dma := Platform^.Dma
  else
    SetDefaultDmaAttributes(Device.Dma);
  { virtio_mmio_probe: a legacy device is told the page size. }
  if Device.MmioVersion = 1 then
    Write32(Device.Mmio, MmioGuestPageSize, MmioPageSize);
  Result := ResetAndAcknowledge(Device);
end;

function OpenVirtioNodeDevice(Node: Pointer; out Device: TVirtioDevice): Boolean;
var
  Pci: PPciDevice;
begin
  Pci := PciOfNode(PDeviceNode(Node));
  if Pci <> nil then
    Exit(OpenVirtioDevice(Pci, Device));
  if (Node <> nil) and (PDeviceNode(Node)^.Bus = DeviceBusSubFunction) then
    Exit(OpenVirtioMmioDevice(PVirtioMmioTransport(SubFunctionInterface(PDeviceNode(Node))), Device));
  FillMemory(@Device, SizeOf(Device), 0);
  Result := False;
end;

function VirtioDeviceIsLegacy(constref Device: TVirtioDevice): Boolean;
begin
  Result := (Device.Transport = VirtioTransportMmio) and (Device.MmioVersion = 1);
end;

function NegotiateMmioFeatures(var Device: TVirtioDevice; Wanted: QWord; out Accepted: QWord): Boolean;
var
  Offered: QWord;
begin
  { vm_get_features: the high half first. }
  Write32(Device.Mmio, MmioDeviceFeaturesSelect, 1);
  Offered := QWord(Read32(Device.Mmio, MmioDeviceFeatures)) shl 32;
  Write32(Device.Mmio, MmioDeviceFeaturesSelect, 0);
  Offered := Offered or Read32(Device.Mmio, MmioDeviceFeatures);
  Accepted := Offered and (Wanted or (QWord(1) shl VirtioFeatureVersion1) or
    (QWord(1) shl VirtioFeatureAccessPlatform));
  Device.AcceptedFeatures := Accepted;
  { vm_finalize_features: no mixed devices. }
  if (Device.MmioVersion >= 2) and ((Accepted and (QWord(1) shl VirtioFeatureVersion1)) = 0) then
    Exit(False);
  Write32(Device.Mmio, MmioDriverFeaturesSelect, 1);
  Write32(Device.Mmio, MmioDriverFeatures, LongWord(Accepted shr 32));
  Write32(Device.Mmio, MmioDriverFeaturesSelect, 0);
  Write32(Device.Mmio, MmioDriverFeatures, LongWord(Accepted));
  { virtio_features_ok: a legacy device has no FEATURES_OK. }
  if (Accepted and (QWord(1) shl VirtioFeatureVersion1)) = 0 then
    Exit(True);
  WriteStatus(Device, ReadStatus(Device) or StatusFeaturesAccepted);
  Result := (ReadStatus(Device) and StatusFeaturesAccepted) <> 0;
end;

function NegotiateVirtioFeatures(var Device: TVirtioDevice; Wanted: QWord; out Accepted: QWord): Boolean;
var
  Offered: QWord;
begin
  if Device.Transport = VirtioTransportMmio then
    Exit(NegotiateMmioFeatures(Device, Wanted, Accepted));
  Write32(Device.Common, CommonDeviceFeatureSelect, 0);
  Offered := Read32(Device.Common, CommonDeviceFeature);
  Write32(Device.Common, CommonDeviceFeatureSelect, 1);
  Offered := Offered or (QWord(Read32(Device.Common, CommonDeviceFeature)) shl 32);
  Accepted := Offered and (Wanted or (QWord(1) shl VirtioFeatureVersion1) or
    (QWord(1) shl VirtioFeatureAccessPlatform));
  Result := (Accepted and (QWord(1) shl VirtioFeatureVersion1)) <> 0;
  if not Result then
    Exit;
  Write32(Device.Common, CommonDriverFeatureSelect, 0);
  Write32(Device.Common, CommonDriverFeature, LongWord(Accepted));
  Write32(Device.Common, CommonDriverFeatureSelect, 1);
  Write32(Device.Common, CommonDriverFeature, LongWord(Accepted shr 32));
  Write8(Device.Common, CommonDeviceStatus,
    Read8(Device.Common, CommonDeviceStatus) or StatusFeaturesAccepted);
  Result := (Read8(Device.Common, CommonDeviceStatus) and StatusFeaturesAccepted) <> 0;
  Device.AcceptedFeatures := Accepted;
end;

{ --- Queues --------------------------------------------------------------- }

{ One page of zeroed shared DMA memory for a part of a queue. }
function Min32(A, B: LongWord): LongWord;
begin
  if A < B then
    Result := A
  else
    Result := B;
end;

function AllocateQueuePage(var Device: TVirtioDevice; out Memory: TDmaBuffer): Pointer;
begin
  if not AllocateDmaBuffer(Device.Dma, QueuePartBytes, DmaShared, Memory) then
    Exit(nil);
  Result := Memory.Address;
end;

{ vm_setup_vq's activation: the size, then the legacy page frame
  number or the three parts' addresses and QueueReady. }
procedure ProgramMmioVirtqueue(var Device: TVirtioDevice; var Queue: TVirtqueue);
begin
  Write32(Device.Mmio, MmioQueueSelect, Queue.Index);
  Write32(Device.Mmio, MmioQueueNumber, Queue.Size);
  if Device.MmioVersion = 1 then
  begin
    Write32(Device.Mmio, MmioQueueAlign, MmioPageSize);
    Write32(Device.Mmio, MmioQueuePfn, LongWord(Queue.DescriptorsMemory.DeviceAddress div MmioPageSize));
  end
  else
  begin
    Write32(Device.Mmio, MmioQueueDescriptorsLow, LongWord(Queue.DescriptorsMemory.DeviceAddress));
    Write32(Device.Mmio, MmioQueueDescriptorsHigh, LongWord(Queue.DescriptorsMemory.DeviceAddress shr 32));
    Write32(Device.Mmio, MmioQueueAvailableLow, LongWord(Queue.AvailableMemory.DeviceAddress));
    Write32(Device.Mmio, MmioQueueAvailableHigh, LongWord(Queue.AvailableMemory.DeviceAddress shr 32));
    Write32(Device.Mmio, MmioQueueUsedLow, LongWord(Queue.UsedMemory.DeviceAddress));
    Write32(Device.Mmio, MmioQueueUsedHigh, LongWord(Queue.UsedMemory.DeviceAddress shr 32));
    Write32(Device.Mmio, MmioQueueReady, 1);
  end;
  Queue.NotifyAddress := PWord(Device.Mmio + MmioQueueNotify);
  Queue.NotifiesBy32Bits := True;
end;

{ vm_del_vq: the queue deselected (its page frame number or QueueReady
  0). }
procedure DisableMmioVirtqueue(var Device: TVirtioDevice; Index: Word);
begin
  Write32(Device.Mmio, MmioQueueSelect, Index);
  if Device.MmioVersion = 1 then
    Write32(Device.Mmio, MmioQueuePfn, 0)
  else
    Write32(Device.Mmio, MmioQueueReady, 0);
end;

{ Gives the device Queue's pages and enables it. }
procedure ProgramVirtqueue(var Device: TVirtioDevice; var Queue: TVirtqueue);
begin
  if Device.Transport = VirtioTransportMmio then
  begin
    ProgramMmioVirtqueue(Device, Queue);
    Exit;
  end;
  Write16(Device.Common, CommonQueueSelect, Queue.Index);
  Write16(Device.Common, CommonQueueSize, Queue.Size);
  Write16(Device.Common, CommonQueueVector, NoVector);
  Write64(Device.Common, CommonQueueDescriptors, Queue.DescriptorsMemory.DeviceAddress);
  Write64(Device.Common, CommonQueueAvailable, Queue.AvailableMemory.DeviceAddress);
  Write64(Device.Common, CommonQueueUsed, Queue.UsedMemory.DeviceAddress);
  Queue.NotifyAddress := PWord(Device.NotifyBase +
    QWord(Read16(Device.Common, CommonQueueNotifyOffset)) * Device.NotifyMultiplier);
  Write16(Device.Common, CommonQueueEnable, 1);
end;

{ The legacy vring (vring_init with VIRTIO_MMIO_VRING_ALIGN): the
  descriptors, the available ring right after them, the used ring at
  the next page; one block, whose first page's frame number the device
  is given. }
function AllocateLegacyRing(var Device: TVirtioDevice; var Queue: TVirtqueue): Boolean;
var
  Base: PByte;
begin
  Result := AllocateDmaBuffer(Device.Dma, LegacyRingBytes, DmaShared, Queue.DescriptorsMemory);
  if not Result then
    Exit;
  { A 32-bit page frame number (vm_setup_vq's "platform bug"). }
  if (Queue.DescriptorsMemory.DeviceAddress div MmioPageSize) > High(LongWord) then
  begin
    FreeDmaBuffer(Queue.DescriptorsMemory);
    Exit(False);
  end;
  Base := Queue.DescriptorsMemory.Address;
  FillMemory(Base, LegacyRingBytes, 0);
  Queue.Descriptors := PVirtqueueDescriptor(Base);
  Queue.Available := PWord(Base + QWord(Queue.Size) * SizeOf(TVirtqueueDescriptor));
  Queue.Used := Base + MmioPageSize;
  Queue.LegacyLayout := True;
end;

procedure FreeQueueMemory(var Queue: TVirtqueue);
begin
  FreeDmaBuffer(Queue.DescriptorsMemory);
  FreeDmaBuffer(Queue.AvailableMemory);
  FreeDmaBuffer(Queue.UsedMemory);
  Queue.Descriptors := nil;
  Queue.Available := nil;
  Queue.Used := nil;
end;

function SetUpVirtqueue(var Device: TVirtioDevice; Index: Word; out Queue: TVirtqueue): Boolean;
var
  Size: Word;
begin
  FillMemory(@Queue, SizeOf(Queue), 0);
  Result := False;
  if Device.Transport = VirtioTransportMmio then
  begin
    Write32(Device.Mmio, MmioQueueSelect, Index);
    { The queue must not be set up already. }
    if Device.MmioVersion = 1 then
      Size := Ord(Read32(Device.Mmio, MmioQueuePfn) = 0)
    else
      Size := Ord(Read32(Device.Mmio, MmioQueueReady) = 0);
    if Size = 0 then
      Exit;
    Size := Word(UsableQueueSize(Word(Min32(Read32(Device.Mmio, MmioQueueNumberMaximum), $FFFF)),
      MaximumQueueSize));
    if Size = 0 then
    begin
      DisableMmioVirtqueue(Device, Index);
      Exit;
    end;
    Queue.Index := Index;
    Queue.Size := Size;
    if Device.MmioVersion = 1 then
    begin
      if not AllocateLegacyRing(Device, Queue) then
      begin
        DisableMmioVirtqueue(Device, Index);
        Exit;
      end;
      ProgramVirtqueue(Device, Queue);
      Exit(True);
    end;
  end
  else
  begin
    Write16(Device.Common, CommonQueueSelect, Index);
    Size := UsableQueueSize(Read16(Device.Common, CommonQueueSize), MaximumQueueSize);
    if Size = 0 then
      Exit;
    Queue.Index := Index;
    Queue.Size := Size;
  end;
  Queue.Descriptors := PVirtqueueDescriptor(AllocateQueuePage(Device, Queue.DescriptorsMemory));
  Queue.Available := PWord(AllocateQueuePage(Device, Queue.AvailableMemory));
  Queue.Used := PByte(AllocateQueuePage(Device, Queue.UsedMemory));
  if (Queue.Descriptors = nil) or (Queue.Available = nil) or (Queue.Used = nil) then
  begin
    FreeQueueMemory(Queue);
    Exit;
  end;
  ProgramVirtqueue(Device, Queue);
  Result := True;
end;

{ vm_interrupt: read and acknowledge, then the driver's handler for
  used buffers or a configuration change (both through the one
  handler, as on PCI's shared MSI-X entry). A shared line that is not
  this device's leaves the status 0. }
procedure HandleMmioInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Device: PVirtioDevice;
  Status: LongWord;
begin
  Device := PVirtioDevice(Context);
  Status := Read32(Device^.Mmio, MmioInterruptStatus);
  Write32(Device^.Mmio, MmioInterruptAcknowledge, Status);
  if (Status and (MmioInterruptVring or MmioInterruptConfig)) = 0 then
    Exit;
  if Assigned(Device^.InterruptHandler) then
    Device^.InterruptHandler(Frame, Device^.InterruptContext);
end;

{ vm_find_vqs: the platform device's first interrupt, shared. }
procedure ConnectMmioInterrupt(var Device: TVirtioDevice; WithConfigurationChanges: Boolean;
  Handler: TInterruptHandler; Context: Pointer);
var
  Platform: PPlatformDevice;
begin
  Device.UsesInterrupts := False;
  Device.ConfigurationChangesSignalled := False;
  Platform := PPlatformDevice(Device.MmioTransport^.Platform);
  if (Platform = nil) or (Handler = nil) then
    Exit;
  Device.InterruptHandler := Handler;
  Device.InterruptContext := Context;
  if not ConnectPlatformInterrupt(Platform, 0, @HandleMmioInterrupt, @Device) then
  begin
    Device.InterruptHandler := nil;
    Exit;
  end;
  Device.UsesInterrupts := True;
  Device.ConfigurationChangesSignalled := WithConfigurationChanges;
end;

procedure ConnectVirtioInterrupt(var Device: TVirtioDevice; var Queue: TVirtqueue;
  Handler: TInterruptHandler; Context: Pointer);
begin
  if Device.Transport = VirtioTransportMmio then
  begin
    ConnectMmioInterrupt(Device, False, Handler, Context);
    Exit;
  end;
  Device.UsesInterrupts := False;
  if not ConnectPciExtendedMessageInterrupt(Device.Pci, Handler, Context) then
    Exit;
  Write16(Device.Common, CommonConfigurationVector, NoVector);
  Write16(Device.Common, CommonQueueSelect, Queue.Index);
  Write16(Device.Common, CommonQueueVector, 0);
  { The device says NoVector if it cannot use the entry. }
  Device.UsesInterrupts := Read16(Device.Common, CommonQueueVector) = 0;
end;

procedure ConnectVirtioQueuesInterrupt(var Device: TVirtioDevice; Queues: PPVirtqueue; Count: Integer;
  WithConfigurationChanges: Boolean; Handler: TInterruptHandler; Context: Pointer);
var
  Index: Integer;
begin
  if Device.Transport = VirtioTransportMmio then
  begin
    ConnectMmioInterrupt(Device, WithConfigurationChanges, Handler, Context);
    Exit;
  end;
  Device.UsesInterrupts := False;
  if not ConnectPciExtendedMessageInterrupt(Device.Pci, Handler, Context) then
    Exit;
  Device.UsesInterrupts := True;
  if WithConfigurationChanges then
    Write16(Device.Common, CommonConfigurationVector, 0)
  else
    Write16(Device.Common, CommonConfigurationVector, NoVector);
  Device.ConfigurationChangesSignalled := WithConfigurationChanges and
    (Read16(Device.Common, CommonConfigurationVector) = 0);
  for Index := 0 to Count - 1 do
  begin
    Write16(Device.Common, CommonQueueSelect, Queues[Index]^.Index);
    Write16(Device.Common, CommonQueueVector, 0);
    { The device says NoVector if it cannot use the entry. }
    if Read16(Device.Common, CommonQueueVector) <> 0 then
      Device.UsesInterrupts := False;
  end;
end;

procedure StartVirtioDevice(var Device: TVirtioDevice);
begin
  WriteStatus(Device, ReadStatus(Device) or StatusDriverReady);
end;

function RestartVirtioDevice(var Device: TVirtioDevice; var Queue: TVirtqueue): Boolean;
var
  Queues: array[0..0] of PVirtqueue;
begin
  Queues[0] := @Queue;
  Result := RestartVirtioDeviceQueues(Device, @Queues[0], 1);
end;

function RestartVirtioDeviceQueues(var Device: TVirtioDevice; Queues: PPVirtqueue; Count: Integer): Boolean;
var
  Accepted: QWord;
  Index: Integer;
  Queue: PVirtqueue;
begin
  Result := ResetAndAcknowledge(Device) and
    NegotiateVirtioFeatures(Device, Device.AcceptedFeatures, Accepted);
  if not Result then
    Exit;
  { virtio_mmio_restore: a legacy device is told the page size again. }
  if VirtioDeviceIsLegacy(Device) then
    Write32(Device.Mmio, MmioGuestPageSize, MmioPageSize);
  for Index := 0 to Count - 1 do
  begin
    Queue := Queues[Index];
    { Empty rings, counted from the start again. }
    if Queue^.LegacyLayout then
      FillMemory(Queue^.Descriptors, LegacyRingBytes, 0)
    else
    begin
      FillMemory(Queue^.Descriptors, QueuePartBytes, 0);
      FillMemory(Queue^.Available, QueuePartBytes, 0);
      FillMemory(Queue^.Used, QueuePartBytes, 0);
    end;
    Queue^.LastSeenUsed := 0;
    ProgramVirtqueue(Device, Queue^);
    if Device.UsesInterrupts and (Device.Transport = VirtioTransportPci) then
    begin
      Write16(Device.Common, CommonQueueSelect, Queue^.Index);
      Write16(Device.Common, CommonQueueVector, 0);
    end;
  end;
  if Device.Transport = VirtioTransportPci then
  begin
    if Device.UsesInterrupts and Device.ConfigurationChangesSignalled then
      Write16(Device.Common, CommonConfigurationVector, 0)
    else
      Write16(Device.Common, CommonConfigurationVector, NoVector);
  end;
  StartVirtioDevice(Device);
end;

procedure StopVirtioDevice(var Device: TVirtioDevice; Handler: TInterruptHandler; Context: Pointer);
var
  Deadline: QWord;
begin
  if Device.Transport = VirtioTransportMmio then
  begin
    { The reset deselects every queue (vm_del_vqs' QueueReady or page
      frame number 0 for each comes to the same; on a legacy device a
      page frame number 0 is itself a reset). }
    if Device.Mmio <> nil then
      ResetMmioDevice(Device);
    if Device.UsesInterrupts then
      DisconnectPlatformInterrupt(PPlatformDevice(Device.MmioTransport^.Platform), 0, @HandleMmioInterrupt,
        @Device);
    Device.UsesInterrupts := False;
    Device.InterruptHandler := nil;
    Exit;
  end;
  if Device.Common <> nil then
  begin
    { A reset: the device lets go of its queues and stops interrupting. }
    Write8(Device.Common, CommonDeviceStatus, 0);
    Deadline := ClockNanoseconds + ResetTimeoutNanoseconds;
    while (Read8(Device.Common, CommonDeviceStatus) <> 0) and (ClockNanoseconds <= Deadline) do
      CpuRelax;
  end;
  { Connected even when the device then refused the entry. }
  DisconnectPciMessageInterrupt(Device.Pci, Handler, Context);
  Device.UsesInterrupts := False;
end;

procedure FreeVirtqueue(var Queue: TVirtqueue);
begin
  FreeQueueMemory(Queue);
end;

procedure CloseVirtioDevice(var Device: TVirtioDevice);
var
  Index: Integer;
begin
  for Index := 0 to Device.MappingCount - 1 do
    UnmapDeviceMemory(Device.Mappings[Index].Base, Device.Mappings[Index].Bytes);
  Device.MappingCount := 0;
  Device.Mmio := nil;
  Device.Common := nil;
  Device.NotifyBase := nil;
  Device.InterruptStatus := nil;
  Device.DeviceConfiguration := nil;
end;

procedure FailVirtioDevice(var Device: TVirtioDevice);
begin
  if (Device.Common <> nil) or (Device.Mmio <> nil) then
    WriteStatus(Device, ReadStatus(Device) or StatusFailed);
end;

procedure OfferVirtqueueChain(var Queue: TVirtqueue; Head: Word);
var
  AvailableIndex: Word;
begin
  AvailableIndex := Queue.Available[1];
  Queue.Available[2 + (AvailableIndex mod Queue.Size)] := Head;
  { The descriptors and the ring entry before the index the device reads. }
  FullMemoryBarrier;
  Queue.Available[1] := Word(AvailableIndex + 1);
end;

procedure NotifyVirtqueue(var Queue: TVirtqueue);
begin
  FullMemoryBarrier;
  if Queue.NotifiesBy32Bits then
    PLongWord(Queue.NotifyAddress)^ := Queue.Index
  else
    Queue.NotifyAddress^ := Queue.Index;
end;

procedure SubmitVirtqueueChain(var Queue: TVirtqueue);
begin
  OfferVirtqueueChain(Queue, 0);
  NotifyVirtqueue(Queue);
end;

function TakeVirtqueueUsedChain(var Queue: TVirtqueue; out Head: Word; out Length: LongWord): Boolean;
var
  UsedIndex: Word;
  Entry: PByte;
  Id: LongWord;
begin
  Result := False;
  Head := 0;
  Length := 0;
  FullMemoryBarrier;
  UsedIndex := PWord(Queue.Used + 2)^;
  while UsedIndex <> Queue.LastSeenUsed do
  begin
    { The entry is read after the index that says it is there. }
    FullMemoryBarrier;
    Entry := Queue.Used + 4 + QWord(Queue.LastSeenUsed mod Queue.Size) * 8;
    Id := PLongWord(Entry)^;
    Length := PLongWord(Entry + 4)^;
    Queue.LastSeenUsed := Word(Queue.LastSeenUsed + 1);
    { An id that is not one of the queue's descriptors is skipped. }
    if UsedElementIsInRange(Id, Queue.Size) then
    begin
      Head := Word(Id);
      Exit(True);
    end;
  end;
  Length := 0;
end;

function TakeVirtqueueCompletion(var Queue: TVirtqueue): Boolean;
var
  UsedIndex: Word;
begin
  FullMemoryBarrier;
  UsedIndex := PWord(Queue.Used + 2)^;
  Result := UsedIndex <> Queue.LastSeenUsed;
  if Result then
    Queue.LastSeenUsed := UsedIndex;
end;

end.
