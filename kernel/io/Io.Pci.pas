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
  PCI and PCI Express device enumeration.

  Configuration space is accessed through the memory mapped enhanced
  configuration mechanism (ECAM) described by the ACPI MCFG table. Every
  function has a 4 KiB configuration page at

    Base + (Bus - StartBus) * 1 MiB + Device * 32 KiB + Function * 4 KiB

  At startup every bus in the MCFG range is scanned one bus (1 MiB) at a
  time. Buses without devices are unmapped again; buses with devices stay
  mapped so drivers can reach their configuration space later.

  Without ACPI (a native boot) the device tree's ECAM host bridges give
  the same (Firmware.DeviceTreePci). Their memory windows may put a
  device's registers at another address for the processor than on the
  bus: PciReadBar gives the processor's (AddPciAddressTranslation).

  Host bridges whose configuration space is not ECAM (the Raspberry Pi
  5's BCM2712 PCIe, Drivers.BrcmPcie) bring the link up themselves and
  hand each function in with AddPciFunction, its configuration space
  already reachable at the pointer they give.
}
unit Io.Pci;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumPciDevices = 256;

  PciClassMassStorage = $01;
  PciSubclassSata = $06;
  PciInterfaceAhci = $01;
  PciSubclassNvm = $08;
  PciClassBridge = $06;

  PciConfigurationVendorId = $00;
  PciConfigurationDeviceId = $02;
  PciConfigurationCommand = $04;
  PciConfigurationStatus = $06;
  PciConfigurationRevision = $08;
  PciConfigurationHeaderType = $0E;
  PciConfigurationBar0 = $10;
  PciConfigurationInterruptLine = $3C;

  PciCommandIoSpace = $0001;
  PciCommandMemorySpace = $0002;
  PciCommandBusMaster = $0004;
  PciCommandInterruptDisable = $0400;

  PciCapabilityMessageInterrupts = $05;
  PciCapabilityExpress = $10;
  PciCapabilityExtendedMessageInterrupts = $11;
  { In the PCI Express capability: link control, whose two low bits
    enable the active state power management link states (L0s, L1). }
  PciExpressLinkControl = $10;
  PciExpressLinkControlAspmMask = $0003;

type
  TPciDevice = record
    Segment: Word;
    Bus: Byte;
    Device: Byte;
    FunctionNumber: Byte;
    VendorId: Word;
    DeviceId: Word;
    ClassCode: Byte;
    Subclass: Byte;
    ProgrammingInterface: Byte;
    Revision: Byte;
    HeaderType: Byte;
    Configuration: PByte;
    { Gone with the hot plugged bridge above it (USB4 unplug): no
      longer found, its configuration space no longer there. }
    Removed: Boolean;
  end;
  PPciDevice = ^TPciDevice;

  TPciBar = record
    PhysicalAddress: QWord;
    SizeInBytes: QWord;
    IsIoPort: Boolean;
    Is64Bit: Boolean;
  end;

procedure InitializePci;

function PciDeviceCount: Integer;
function PciDeviceAt(Index: Integer): PPciDevice;
{ Device's place in the list (PciDeviceAt's index), -1 if it is none of
  the list's. }
function PciDeviceIndexOf(Device: PPciDevice): Integer;

{ Finds the next device (starting at StartIndex) with the given class,
  subclass and programming interface. Returns its index or -1. }
{ The function at Segment, Bus, Device, FunctionNumber, or nil if there
  is none. }
function FindPciFunction(Segment: Word; Bus, Device, FunctionNumber: Byte): PPciDevice;
function FindPciDeviceByClass(ClassCode, Subclass, ProgrammingInterface: Byte;
  StartIndex: Integer): Integer;

function PciRead8(Device: PPciDevice; Offset: Word): Byte;
function PciRead16(Device: PPciDevice; Offset: Word): Word;
function PciRead32(Device: PPciDevice; Offset: Word): LongWord;
procedure PciWrite8(Device: PPciDevice; Offset: Word; Value: Byte);
procedure PciWrite16(Device: PPciDevice; Offset: Word; Value: Word);
procedure PciWrite32(Device: PPciDevice; Offset: Word; Value: LongWord);

{ Decodes base address register BarIndex (0..5; a bridge's type 1
  header has only 0 and 1, where a PCI Express port keeps its MSI-X
  table), including its size; PhysicalAddress is where the processor
  reaches it. }
function PciReadBar(Device: PPciDevice; BarIndex: Integer; out Bar: TPciBar): Boolean;

{ Memory of Segment's buses at [BusStart, BusStart + Size) is at
  PhysicalStart for the processor (a host bridge's window). }
procedure AddPciAddressTranslation(Segment: Word; BusStart, Size, PhysicalStart: QWord);
{ Where the processor reaches bus address BusAddress of Segment (the
  same address where no host window moves it). }
function TranslateBusAddress(Segment: Word; BusAddress: QWord): QWord;

{ For host bridge drivers without ECAM: records a function whose
  configuration space the driver made reachable at Configuration (4 KiB,
  staying mapped). Returns the entry, or nil if the list is full. }
function AddPciFunction(Segment: Word; Bus, Device, FunctionNumber: Byte; Configuration: PByte): PPciDevice;

procedure PciEnableDevice(Device: PPciDevice; EnableBusMastering: Boolean);

{ The offset of capability CapabilityId (PciCapability*) in Device's
  configuration space, or 0 if it has none. }
function FindPciCapability(Device: PPciDevice; CapabilityId: Byte): Word;
{ The offset of extended capability Id (PciExtendedCapability*) of a
  PCI Express function, or 0 if it has none. }
function FindPciExtendedCapability(Device: PPciDevice; Id: Word): Word;

type
  { A function's first 256 bytes of configuration space, kept across a
    reset (PCIe error recovery, Io.PciErrorRecovery). }
  TPciSavedConfiguration = array[0..63] of LongWord;

procedure SavePciFunctionConfiguration(Device: PPciDevice; out Saved: TPciSavedConfiguration);
{ As after suspend to RAM: everything after the identification and
  command/status words, then the command register. }
procedure RestorePciFunctionConfiguration(Device: PPciDevice; constref Saved: TPciSavedConfiguration);

{ After boot, for buses a hot plugged link brought (Io.PciHotplug): maps
  the configuration space of Bus and records the functions on it not
  known yet (or known but removed) into Found; returns how many. 0 when
  the bus has none or no configuration mechanism covers it. }
function ScanPciBusAfterBoot(Segment: Word; Bus: Byte; var Found: array of PPciDevice): Integer;
{ Marks the functions on buses [FirstBus, LastBus] removed. }
procedure MarkPciBusesRemoved(Segment: Word; FirstBus, LastBus: Byte);

procedure WritePciSummary;
{ Keeps every function's configuration space across suspend to RAM
  (waking resets the devices: their BARs, command register and
  capabilities are written back). }
procedure RegisterPciPowerHandler;
{ Suspend to idle: Device goes to D3hot once its driver suspended it
  (the platform stage, last), and back to D0 before its configuration
  is restored. Drivers whose hardware is quiet and set up again on
  resume ask for it. }
procedure AllowPciLowPowerInIdle(Device: PPciDevice);

implementation

uses
  Io.PowerManagement,
  Kernel.Scheduler,
  Memory.Layout,
  Memory.DeviceMapping,
  Firmware.Acpi,
  Firmware.DeviceTreePci,
  Debug.Output;

const
  BytesPerBus = QWord(1) shl 20;
  BytesPerDevice = QWord(1) shl 15;
  BytesPerFunction = QWord(1) shl 12;
  DevicesPerBus = 32;
  FunctionsPerDevice = 8;
  InvalidVendorId = $FFFF;
  HeaderTypeMultiFunction = $80;
  HeaderTypeMask = $7F;

  BarIoSpace = $1;
  BarTypeMask = $6;
  BarType64Bit = $4;

type
  TMcfgAllocation = packed record
    BaseAddress: QWord;
    Segment: Word;
    StartBus: Byte;
    EndBus: Byte;
    Reserved: LongWord;
  end;
  PMcfgAllocation = ^TMcfgAllocation;

const
  MaximumAddressTranslations = 16;

type
  TAddressTranslation = record
    Segment: Word;
    BusStart: QWord;
    Size: QWord;
    PhysicalStart: QWord;
  end;

var
  Devices: array[0..MaximumPciDevices - 1] of TPciDevice;
  DeviceCount: Integer;
  ConfigurationMechanismFound: Boolean;
  Translations: array[0..MaximumAddressTranslations - 1] of TAddressTranslation;
  TranslationCount: Integer = 0;

procedure AddPciAddressTranslation(Segment: Word; BusStart, Size, PhysicalStart: QWord);
var
  Index: Integer;
begin
  if (TranslationCount >= MaximumAddressTranslations) or (BusStart = PhysicalStart) then
    Exit;
  { Its host started again: the same windows. }
  for Index := 0 to TranslationCount - 1 do
    if (Translations[Index].Segment = Segment) and (Translations[Index].BusStart = BusStart) and
       (Translations[Index].Size = Size) and (Translations[Index].PhysicalStart = PhysicalStart) then
      Exit;
  Translations[TranslationCount].Segment := Segment;
  Translations[TranslationCount].BusStart := BusStart;
  Translations[TranslationCount].Size := Size;
  Translations[TranslationCount].PhysicalStart := PhysicalStart;
  Inc(TranslationCount);
end;

function TranslateBusAddress(Segment: Word; BusAddress: QWord): QWord;
var
  Index: Integer;
begin
  for Index := 0 to TranslationCount - 1 do
    if (Translations[Index].Segment = Segment) and (BusAddress >= Translations[Index].BusStart) and
       (BusAddress - Translations[Index].BusStart < Translations[Index].Size) then
      Exit(BusAddress - Translations[Index].BusStart + Translations[Index].PhysicalStart);
  Result := BusAddress;
end;

function PciDeviceCount: Integer;
begin
  Result := DeviceCount;
end;

function PciDeviceAt(Index: Integer): PPciDevice;
begin
  Result := @Devices[Index];
end;

function PciDeviceIndexOf(Device: PPciDevice): Integer;
begin
  if (Device = nil) or (PtrUInt(Device) < PtrUInt(@Devices[0])) or
     (PtrUInt(Device) >= PtrUInt(@Devices[0]) + PtrUInt(DeviceCount) * SizeOf(TPciDevice)) then
    Exit(-1);
  Result := Integer((PtrUInt(Device) - PtrUInt(@Devices[0])) div SizeOf(TPciDevice));
end;

function PciRead8(Device: PPciDevice; Offset: Word): Byte;
begin
  Result := PByte(Device^.Configuration + Offset)^;
end;

function PciRead16(Device: PPciDevice; Offset: Word): Word;
begin
  Result := PWord(Device^.Configuration + Offset)^;
end;

function PciRead32(Device: PPciDevice; Offset: Word): LongWord;
begin
  Result := PLongWord(Device^.Configuration + Offset)^;
end;

procedure PciWrite8(Device: PPciDevice; Offset: Word; Value: Byte);
begin
  PByte(Device^.Configuration + Offset)^ := Value;
end;

procedure PciWrite16(Device: PPciDevice; Offset: Word; Value: Word);
begin
  PWord(Device^.Configuration + Offset)^ := Value;
end;

procedure PciWrite32(Device: PPciDevice; Offset: Word; Value: LongWord);
begin
  PLongWord(Device^.Configuration + Offset)^ := Value;
end;

procedure RecordFunction(Segment: Word; Bus, Device, FunctionNumber: Byte; Configuration: PByte);
var
  Entry: PPciDevice;
begin
  if DeviceCount >= MaximumPciDevices then
    Exit;

  Entry := @Devices[DeviceCount];
  Entry^.Segment := Segment;
  Entry^.Bus := Bus;
  Entry^.Device := Device;
  Entry^.FunctionNumber := FunctionNumber;
  Entry^.Configuration := Configuration;
  Entry^.VendorId := PWord(Configuration + PciConfigurationVendorId)^;
  Entry^.DeviceId := PWord(Configuration + PciConfigurationDeviceId)^;
  Entry^.Revision := Configuration[PciConfigurationRevision];
  Entry^.ProgrammingInterface := Configuration[PciConfigurationRevision + 1];
  Entry^.Subclass := Configuration[PciConfigurationRevision + 2];
  Entry^.ClassCode := Configuration[PciConfigurationRevision + 3];
  Entry^.HeaderType := Configuration[PciConfigurationHeaderType] and HeaderTypeMask;
  Entry^.Removed := False;
  Inc(DeviceCount);
end;

function AddPciFunction(Segment: Word; Bus, Device, FunctionNumber: Byte; Configuration: PByte): PPciDevice;
begin
  Result := nil;
  if DeviceCount >= MaximumPciDevices then
    Exit;
  ConfigurationMechanismFound := True;
  RecordFunction(Segment, Bus, Device, FunctionNumber, Configuration);
  Result := @Devices[DeviceCount - 1];
end;

{ Scans one bus. Returns True if any function was found (the mapping is
  then kept). }
function ScanBus(BusBase: PByte; Segment: Word; Bus: Byte): Boolean;
var
  Device: Integer;
  FunctionNumber: Integer;
  FunctionCount: Integer;
  Configuration: PByte;
begin
  Result := False;
  for Device := 0 to DevicesPerBus - 1 do
  begin
    Configuration := BusBase + QWord(Device) * BytesPerDevice;
    if PWord(Configuration)^ = InvalidVendorId then
      Continue;

    if (Configuration[PciConfigurationHeaderType] and HeaderTypeMultiFunction) <> 0 then
      FunctionCount := FunctionsPerDevice
    else
      FunctionCount := 1;

    for FunctionNumber := 0 to FunctionCount - 1 do
    begin
      Configuration := BusBase + QWord(Device) * BytesPerDevice +
        QWord(FunctionNumber) * BytesPerFunction;
      if PWord(Configuration)^ = InvalidVendorId then
        Continue;
      RecordFunction(Segment, Bus, Byte(Device), Byte(FunctionNumber), Configuration);
      Result := True;
    end;
  end;
end;

procedure ScanAllocation(Allocation: PMcfgAllocation);
var
  Bus: Integer;
  BusPhysical: QWord;
  BusBase: PByte;
begin
  for Bus := Allocation^.StartBus to Allocation^.EndBus do
  begin
    BusPhysical := Allocation^.BaseAddress + QWord(Bus - Allocation^.StartBus) * BytesPerBus;
    BusBase := PByte(MapDeviceMemory(BusPhysical, BytesPerBus));
    if BusBase = nil then
      Exit;
    if not ScanBus(BusBase, Allocation^.Segment, Byte(Bus)) then
      UnmapDeviceMemory(BusBase, BytesPerBus);
  end;
end;

{ The ECAM host bridges of a device tree, as MCFG allocations. }
procedure ScanDeviceTreeHosts;
var
  Index: Integer;
  Host: TDeviceTreePciHost;
  Allocation: TMcfgAllocation;
  WindowIndex: Integer;
begin
  for Index := 0 to DeviceTreePciHostCount - 1 do
  begin
    if not GetDeviceTreePciHost(Index, Host) then
      Continue;
    ConfigurationMechanismFound := True;
    for WindowIndex := 0 to Host.WindowCount - 1 do
      if Host.Windows[WindowIndex].Space >= 2 then
        AddPciAddressTranslation(Host.Segment, Host.Windows[WindowIndex].BusAddress,
          Host.Windows[WindowIndex].Size, Host.Windows[WindowIndex].PhysicalAddress);
    Allocation.BaseAddress := Host.ConfigurationBase;
    Allocation.Segment := Host.Segment;
    Allocation.StartBus := Host.StartBus;
    Allocation.EndBus := Host.EndBus;
    Allocation.Reserved := 0;
    ScanAllocation(@Allocation);
  end;
end;

procedure InitializePci;
const
  McfgReservedBytes = 8;
var
  Table: PAcpiTableHeader;
  Allocation: PMcfgAllocation;
  AllocationCount: LongWord;
  AllocationIndex: LongWord;
begin
  DeviceCount := 0;
  ConfigurationMechanismFound := False;

  Table := FindAcpiTable('MCFG', 0);
  if Table = nil then
  begin
    ScanDeviceTreeHosts;
    Exit;
  end;
  ConfigurationMechanismFound := True;

  { A table too short for its own fixed part has no allocations (the
    subtraction would wrap). }
  AllocationCount := 0;
  if Table^.Length >= SizeOf(TAcpiTableHeader) + McfgReservedBytes then
    AllocationCount := (Table^.Length - SizeOf(TAcpiTableHeader) - McfgReservedBytes) div
      SizeOf(TMcfgAllocation);
  Allocation := PMcfgAllocation(PByte(Table) + SizeOf(TAcpiTableHeader) + McfgReservedBytes);

  AllocationIndex := 0;
  while AllocationIndex < AllocationCount do
  begin
    ScanAllocation(Allocation);
    Inc(Allocation);
    Inc(AllocationIndex);
  end;
end;

function FindPciFunction(Segment: Word; Bus, Device, FunctionNumber: Byte): PPciDevice;
var
  Index: Integer;
begin
  for Index := 0 to DeviceCount - 1 do
  begin
    Result := @Devices[Index];
    if (Result^.Segment = Segment) and (Result^.Bus = Bus) and (Result^.Device = Device) and
       (Result^.FunctionNumber = FunctionNumber) and not Result^.Removed then
      Exit;
  end;
  Result := nil;
end;

function FindPciDeviceByClass(ClassCode, Subclass, ProgrammingInterface: Byte;
  StartIndex: Integer): Integer;
var
  Index: Integer;
begin
  for Index := StartIndex to DeviceCount - 1 do
  begin
    if (Devices[Index].ClassCode = ClassCode) and (Devices[Index].Subclass = Subclass) and
       (Devices[Index].ProgrammingInterface = ProgrammingInterface) and not Devices[Index].Removed then
      Exit(Index);
  end;
  Result := -1;
end;

{ The physical address of Bus's configuration space (ECAM), from the
  MCFG table or the device tree's host bridges. }
function FindBusConfiguration(Segment: Word; Bus: Byte; out Physical: QWord): Boolean;
const
  McfgReservedBytes = 8;
var
  Table: PAcpiTableHeader;
  Allocation: PMcfgAllocation;
  AllocationCount: LongWord;
  AllocationIndex: LongWord;
  Index: Integer;
  Host: TDeviceTreePciHost;
begin
  Result := False;
  Physical := 0;
  Table := FindAcpiTable('MCFG', 0);
  if Table <> nil then
  begin
    AllocationCount := 0;
    if Table^.Length >= SizeOf(TAcpiTableHeader) + McfgReservedBytes then
      AllocationCount := (Table^.Length - SizeOf(TAcpiTableHeader) - McfgReservedBytes) div
        SizeOf(TMcfgAllocation);
    Allocation := PMcfgAllocation(PByte(Table) + SizeOf(TAcpiTableHeader) + McfgReservedBytes);
    for AllocationIndex := 1 to AllocationCount do
    begin
      if (Allocation^.Segment = Segment) and (Bus >= Allocation^.StartBus) and (Bus <= Allocation^.EndBus) then
      begin
        Physical := Allocation^.BaseAddress + QWord(Bus - Allocation^.StartBus) * BytesPerBus;
        Exit(True);
      end;
      Inc(Allocation);
    end;
    Exit;
  end;
  for Index := 0 to DeviceTreePciHostCount - 1 do
    if GetDeviceTreePciHost(Index, Host) and (Host.Segment = Segment) and (Bus >= Host.StartBus) and
       (Bus <= Host.EndBus) then
    begin
      Physical := Host.ConfigurationBase + QWord(Bus - Host.StartBus) * BytesPerBus;
      Exit(True);
    end;
end;

function FindRemovedFunction(Segment: Word; Bus, Device, FunctionNumber: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to DeviceCount - 1 do
    if Devices[Index].Removed and (Devices[Index].Segment = Segment) and (Devices[Index].Bus = Bus) and
       (Devices[Index].Device = Device) and (Devices[Index].FunctionNumber = FunctionNumber) then
      Exit(Index);
  Result := -1;
end;

function ScanPciBusAfterBoot(Segment: Word; Bus: Byte; var Found: array of PPciDevice): Integer;
var
  Physical: QWord;
  BusBase: PByte;
  Device: Integer;
  FunctionNumber: Integer;
  FunctionCount: Integer;
  Configuration: PByte;
  Slot: Integer;
  Saved: Integer;
begin
  Result := 0;
  if not FindBusConfiguration(Segment, Bus, Physical) then
    Exit;
  BusBase := PByte(MapDeviceMemory(Physical, BytesPerBus));
  if BusBase = nil then
    Exit;
  for Device := 0 to DevicesPerBus - 1 do
  begin
    Configuration := BusBase + QWord(Device) * BytesPerDevice;
    if PWord(Configuration)^ = InvalidVendorId then
      Continue;
    if (Configuration[PciConfigurationHeaderType] and HeaderTypeMultiFunction) <> 0 then
      FunctionCount := FunctionsPerDevice
    else
      FunctionCount := 1;
    for FunctionNumber := 0 to FunctionCount - 1 do
    begin
      Configuration := BusBase + QWord(Device) * BytesPerDevice + QWord(FunctionNumber) * BytesPerFunction;
      if (PWord(Configuration)^ = InvalidVendorId) or
         (FindPciFunction(Segment, Bus, Byte(Device), Byte(FunctionNumber)) <> nil) then
        Continue;
      if Result > High(Found) then
        Exit;
      { A fresh record: a driver that had the function before it was
        unplugged may still hold the old one (its power handler checks
        Removed). Only a full table reuses the old record. }
      if DeviceCount < MaximumPciDevices then
      begin
        Slot := DeviceCount;
        RecordFunction(Segment, Bus, Byte(Device), Byte(FunctionNumber), Configuration);
      end
      else
      begin
        Slot := FindRemovedFunction(Segment, Bus, Byte(Device), Byte(FunctionNumber));
        if Slot < 0 then
          Exit;
        Saved := DeviceCount;
        DeviceCount := Slot;
        RecordFunction(Segment, Bus, Byte(Device), Byte(FunctionNumber), Configuration);
        DeviceCount := Saved;
        Devices[Slot].Removed := False;
      end;
      Found[Result] := @Devices[Slot];
      Inc(Result);
    end;
  end;
  { The mapping stays: the functions' configuration spaces are in it. }
end;

procedure MarkPciBusesRemoved(Segment: Word; FirstBus, LastBus: Byte);
var
  Index: Integer;
begin
  for Index := 0 to DeviceCount - 1 do
    if (Devices[Index].Segment = Segment) and (Devices[Index].Bus >= FirstBus) and
       (Devices[Index].Bus <= LastBus) then
      Devices[Index].Removed := True;
end;

function PciReadBar(Device: PPciDevice; BarIndex: Integer; out Bar: TPciBar): Boolean;
var
  Offset: Word;
  OriginalLow: LongWord;
  OriginalHigh: LongWord;
  SizeLow: LongWord;
  SizeHigh: LongWord;
  OriginalCommand: Word;
  SizeMask: QWord;
begin
  Bar.PhysicalAddress := 0;
  Bar.SizeInBytes := 0;
  Bar.IsIoPort := False;
  Bar.Is64Bit := False;
  Result := False;
  if (BarIndex < 0) or (BarIndex > 5) or (Device^.HeaderType > 1) or
     ((Device^.HeaderType = 1) and (BarIndex > 1)) then
    Exit;

  Offset := PciConfigurationBar0 + Word(BarIndex) * 4;
  OriginalLow := PciRead32(Device, Offset);
  Bar.IsIoPort := (OriginalLow and BarIoSpace) <> 0;
  Bar.Is64Bit := (not Bar.IsIoPort) and ((OriginalLow and BarTypeMask) = BarType64Bit);

  { Turn decoding off while the BAR temporarily holds all ones. }
  OriginalCommand := PciRead16(Device, PciConfigurationCommand);
  PciWrite16(Device, PciConfigurationCommand,
    OriginalCommand and not (PciCommandIoSpace or PciCommandMemorySpace));

  PciWrite32(Device, Offset, $FFFFFFFF);
  SizeLow := PciRead32(Device, Offset);
  PciWrite32(Device, Offset, OriginalLow);

  OriginalHigh := 0;
  SizeHigh := $FFFFFFFF;
  if Bar.Is64Bit then
  begin
    OriginalHigh := PciRead32(Device, Offset + 4);
    PciWrite32(Device, Offset + 4, $FFFFFFFF);
    SizeHigh := PciRead32(Device, Offset + 4);
    PciWrite32(Device, Offset + 4, OriginalHigh);
  end;

  PciWrite16(Device, PciConfigurationCommand, OriginalCommand);

  if Bar.IsIoPort then
  begin
    Bar.PhysicalAddress := OriginalLow and $FFFFFFFC;
    SizeMask := QWord($FFFF0000) or (SizeLow and $FFFFFFFC);
    SizeMask := SizeMask or QWord($FFFFFFFF00000000);
  end
  else
  begin
    Bar.PhysicalAddress := (QWord(OriginalHigh) shl 32) or (OriginalLow and $FFFFFFF0);
    { Bus address 0 is a real place where a host's window starts there
      (the Pi 5's RP1 has its peripherals at bus address 0); with no
      window holding it, it stays 0, unassigned. }
    Bar.PhysicalAddress := TranslateBusAddress(Device^.Segment, Bar.PhysicalAddress);
    SizeMask := (QWord(SizeHigh) shl 32) or (SizeLow and $FFFFFFF0);
    { A 32-bit BAR the device does not implement reads back as zeros:
      no size (the all-ones high half is only assumed). }
    if not Bar.Is64Bit and ((SizeLow and $FFFFFFF0) = 0) then
      Exit;
  end;

  if SizeMask = 0 then
    Exit;
  Bar.SizeInBytes := (not SizeMask) + 1;
  Result := Bar.SizeInBytes <> 0;
end;

procedure PciEnableDevice(Device: PPciDevice; EnableBusMastering: Boolean);
var
  Command: Word;
begin
  Command := PciRead16(Device, PciConfigurationCommand);
  Command := Command or PciCommandMemorySpace or PciCommandIoSpace;
  if EnableBusMastering then
    Command := Command or PciCommandBusMaster;
  PciWrite16(Device, PciConfigurationCommand, Command);
end;

const
  PciConfigurationCapabilitiesPointer = $34;
  PciStatusHasCapabilities = $0010;
  MaximumCapabilities = 48;

function FindPciCapability(Device: PPciDevice; CapabilityId: Byte): Word;
var
  Offset: Word;
  Steps: Integer;
begin
  Result := 0;
  if (PciRead16(Device, PciConfigurationStatus) and PciStatusHasCapabilities) = 0 then
    Exit;
  Offset := PciRead8(Device, PciConfigurationCapabilitiesPointer) and $FC;
  Steps := 0;
  { The list is linked through the second byte of each entry; the step
    limit guards against a broken, circular list. }
  while (Offset <> 0) and (Steps < MaximumCapabilities) do
  begin
    if PciRead8(Device, Offset) = CapabilityId then
      Exit(Offset);
    Offset := PciRead8(Device, Offset + 1) and $FC;
    Inc(Steps);
  end;
end;

function ClassDescription(Device: PPciDevice): PChar;
begin
  case Device^.ClassCode of
    $00: Result := 'unclassified';
    $01:
      case Device^.Subclass of
        $01: Result := 'IDE controller';
        $06: Result := 'SATA controller';
        $08: Result := 'NVMe controller';
      else
        Result := 'storage controller';
      end;
    $02: Result := 'network controller';
    $03: Result := 'display controller';
    $04: Result := 'multimedia controller';
    $05: Result := 'memory controller';
    $06:
      case Device^.Subclass of
        $00: Result := 'host bridge';
        $01: Result := 'ISA bridge';
        $04: Result := 'PCI bridge';
      else
        Result := 'bridge';
      end;
    $0C:
      case Device^.Subclass of
        $03: Result := 'USB controller';
        $05: Result := 'SMBus controller';
      else
        Result := 'serial bus controller';
      end;
  else
    Result := 'other device';
  end;
end;

procedure WritePciSummary;
var
  Index: Integer;
  Device: PPciDevice;
begin
  DebugBeginMessage;
  if not ConfigurationMechanismFound then
  begin
    DebugWriteTag('pci');
    DebugWriteLine('No MCFG table or ECAM host bridge, PCI devices are not available');
    DebugEndMessage;
    Exit;
  end;

  for Index := 0 to DeviceCount - 1 do
  begin
    Device := @Devices[Index];
    DebugWriteTag('pci');
    DebugWriteHex(Device^.Bus, 2);
    DebugWrite(':');
    DebugWriteHex(Device^.Device, 2);
    DebugWrite('.');
    DebugWriteHex(Device^.FunctionNumber, 1);
    DebugWrite(' ');
    DebugWriteHex(Device^.VendorId, 4);
    DebugWrite(':');
    DebugWriteHex(Device^.DeviceId, 4);
    DebugWrite(' ');
    DebugWriteLine(ClassDescription(Device));
  end;
  DebugEndMessage;
end;

{ --- Suspend to RAM ------------------------------------------------------ }

const
  { The standard header and the capabilities after it. }
  SavedConfigurationBytes = 256;
  CommandRegister = $04;

var
  SavedConfiguration: array[0..MaximumPciDevices - 1, 0..SavedConfigurationBytes div 4 - 1] of LongWord;

const
  PciCapabilityPowerManagement = $01;
  PowerControlStatusOffset = 4;
  PowerStateMask = $0003;
  PowerStateD3Hot = $0003;
  { PCI Power Management 1.2: D3hot to D0 takes 10 ms. }
  PowerUpMilliseconds = 10;

var
  LowPowerInIdle: array[0..MaximumPciDevices - 1] of Boolean;

procedure AllowPciLowPowerInIdle(Device: PPciDevice);
var
  Index: Integer;
begin
  for Index := 0 to DeviceCount - 1 do
    if @Devices[Index] = Device then
      LowPowerInIdle[Index] := True;
end;

function PowerControlOf(Index: Integer): Word;
begin
  Result := FindPciCapability(@Devices[Index], PciCapabilityPowerManagement);
  if Result <> 0 then
    Result := Result + PowerControlStatusOffset;
end;

{ The functions allowed to D3hot, after their configuration was saved. }
procedure EnterLowPower;
var
  Index: Integer;
  Control: Word;
  Count: Integer;
begin
  Count := 0;
  for Index := 0 to DeviceCount - 1 do
  begin
    if not LowPowerInIdle[Index] or Devices[Index].Removed then
      Continue;
    Control := PowerControlOf(Index);
    if Control = 0 then
      Continue;
    PciWrite16(@Devices[Index], Control,
      (PciRead16(@Devices[Index], Control) and not PowerStateMask) or PowerStateD3Hot);
    Inc(Count);
  end;
  if Count > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('pci');
    DebugWriteDecimal(Count);
    DebugWriteLine(' functions put in D3hot for suspend to idle');
    DebugEndMessage;
  end;
end;

{ Every function not in D0 brought back (it kept its power: suspend to
  idle, or firmware that left it so), with the time D3hot asks. }
procedure LeaveLowPower;
var
  Index: Integer;
  Control: Word;
  Woken: Boolean;
begin
  Woken := False;
  for Index := 0 to DeviceCount - 1 do
  begin
    if not LowPowerInIdle[Index] or Devices[Index].Removed then
      Continue;
    Control := PowerControlOf(Index);
    if (Control = 0) or ((PciRead16(@Devices[Index], Control) and PowerStateMask) = 0) then
      Continue;
    PciWrite16(@Devices[Index], Control, PciRead16(@Devices[Index], Control) and not PowerStateMask);
    Woken := True;
  end;
  if Woken then
    SleepMilliseconds(PowerUpMilliseconds);
end;

procedure SaveConfigurations(Context: Pointer);
var
  Index: Integer;
  Slot: Integer;
begin
  for Index := 0 to DeviceCount - 1 do
    for Slot := 0 to SavedConfigurationBytes div 4 - 1 do
      SavedConfiguration[Index, Slot] := PLongWord(Devices[Index].Configuration + Slot * 4)^;
  if SuspendingToIdle then
    EnterLowPower;
end;

procedure RestoreConfigurations(Context: Pointer);
var
  Index: Integer;
  Slot: Integer;
begin
  LeaveLowPower;
  for Index := 0 to DeviceCount - 1 do
  begin
    { Hot plugged and gone (Io.PciHotplug). }
    if Devices[Index].Removed then
      Continue;
    { Everything after the identification and command/status words
      (BARs, bus numbers of bridges, interrupt line, capabilities); then
      the command register, which turns decoding and bus mastering on. }
    for Slot := 3 to SavedConfigurationBytes div 4 - 1 do
      PLongWord(Devices[Index].Configuration + Slot * 4)^ := SavedConfiguration[Index, Slot];
    PWord(Devices[Index].Configuration + CommandRegister)^ := Word(SavedConfiguration[Index, 1]);
  end;
end;

function FindPciExtendedCapability(Device: PPciDevice; Id: Word): Word;
const
  ExtendedCapabilityStart = $100;
var
  Offset: Word;
  Header: LongWord;
  Steps: Integer;
begin
  Result := 0;
  if (Device = nil) or (Device^.Configuration = nil) or Device^.Removed or
     (FindPciCapability(Device, PciCapabilityExpress) = 0) then
    Exit;
  Offset := ExtendedCapabilityStart;
  Steps := 0;
  while (Offset >= ExtendedCapabilityStart) and (Steps < 64) do
  begin
    Header := PciRead32(Device, Offset);
    if (Header = 0) or (Header = $FFFFFFFF) then
      Exit;
    if (Header and $FFFF) = Id then
      Exit(Offset);
    Offset := (Header shr 20) and $FFC;
    Inc(Steps);
  end;
end;

procedure SavePciFunctionConfiguration(Device: PPciDevice; out Saved: TPciSavedConfiguration);
var
  Slot: Integer;
begin
  for Slot := 0 to High(Saved) do
    Saved[Slot] := PLongWord(Device^.Configuration + Slot * 4)^;
end;

procedure RestorePciFunctionConfiguration(Device: PPciDevice; constref Saved: TPciSavedConfiguration);
var
  Slot: Integer;
begin
  for Slot := 3 to High(Saved) do
    PLongWord(Device^.Configuration + Slot * 4)^ := Saved[Slot];
  PWord(Device^.Configuration + CommandRegister)^ := Word(Saved[1]);
end;

procedure RegisterPciPowerHandler;
begin
  RegisterPowerHandler('PCI configuration', PowerStagePlatform, @SaveConfigurations, @RestoreConfigurations, nil);
end;

end.
