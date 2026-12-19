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
  The sizes of every PCI function's BARs and expansion ROM, measured
  once at start for the hardware report (CallReadHardwareData).

  A BAR's size is found by writing all ones to it and reading back
  which bits stuck (Io.Pci's PciReadBar), with the function's decoding
  off meanwhile. That is only harmless while nothing uses the device:
  later, the firmware's framebuffer on the graphics card would vanish
  for the moment it takes. So the sizes are measured here, right after
  the buses are scanned and before any driver starts (Io.Startup), the
  way Linux does at boot, and the report reads them from here.

  Functions a host bridge driver adds later (AddPciFunction) are
  measured too when this runs after it; bridges' own windows are not
  BARs and are left out.
}
unit Io.PciSizes;

{$mode objfpc}

interface

uses
  Io.Pci;

const
  PciBarSlots = 6;

{ Measures the BARs and ROM of every function found so far. }
procedure RecordPciSizes;

{ The size of BAR BarIndex (0-5) of function DeviceIndex (its place in
  Io.Pci's list), 0 when none or not measured; a 64-bit BAR's size is at
  its first index. }
function RecordedPciBarSize(DeviceIndex, BarIndex: Integer): QWord;
{ The size the function's expansion ROM BAR decodes, 0 when it has none. }
function RecordedPciRomSize(DeviceIndex: Integer): QWord;

{ BAR BarIndex of function DeviceIndex as PciReadBar gives it, but with
  the size measured at start: nothing is written to the function, so
  its decoding stays on (a driver of a device in use reads its BARs
  this way). False when the BAR is unassigned or was not measured. }
function ReadRecordedPciBar(DeviceIndex, BarIndex: Integer; out Bar: TPciBar): Boolean;

implementation

uses
  Runtime.Memory;

const
  HeaderTypeMask = $7F;
  HeaderTypeNormal = 0;
  HeaderTypeBridge = 1;
  RomBarOffsetNormal = $30;
  RomBarOffsetBridge = $38;
  RomAddressMask = $FFFFF800;
  RomEnable = $1;
  BarIoSpace = $1;
  BarTypeMask = $6;
  BarType64Bit = $4;

type
  TRecordedSizes = record
    Bars: array[0..PciBarSlots - 1] of QWord;
    Rom: QWord;
  end;

var
  Sizes: array[0..MaximumPciDevices - 1] of TRecordedSizes;
  RecordedCount: Integer;

function RomBarOffset(Device: PPciDevice): Word;
begin
  case Device^.HeaderType and HeaderTypeMask of
    HeaderTypeNormal: Result := RomBarOffsetNormal;
    HeaderTypeBridge: Result := RomBarOffsetBridge;
  else
    Result := 0;
  end;
end;

{ The ROM BAR holds an address in bits 11-31 and an enable bit; writing
  the address bits all ones (with the enable bit off) shows the size. }
function MeasureRom(Device: PPciDevice): QWord;
var
  Offset: Word;
  Original: LongWord;
  Probed: LongWord;
  OriginalCommand: Word;
begin
  Result := 0;
  Offset := RomBarOffset(Device);
  if Offset = 0 then
    Exit;
  Original := PciRead32(Device, Offset);
  OriginalCommand := PciRead16(Device, PciConfigurationCommand);
  PciWrite16(Device, PciConfigurationCommand, OriginalCommand and not PciCommandMemorySpace);
  PciWrite32(Device, Offset, RomAddressMask);
  Probed := PciRead32(Device, Offset) and RomAddressMask;
  PciWrite32(Device, Offset, Original);
  PciWrite16(Device, PciConfigurationCommand, OriginalCommand);
  if Probed <> 0 then
    Result := QWord(LongWord(not Probed) + 1);
end;

procedure MeasureFunction(DeviceIndex: Integer);
var
  Device: PPciDevice;
  BarIndex: Integer;
  Bar: TPciBar;
begin
  Device := PciDeviceAt(DeviceIndex);
  ZeroMemory(@Sizes[DeviceIndex], SizeOf(TRecordedSizes));
  if (Device^.HeaderType and HeaderTypeMask) = HeaderTypeNormal then
  begin
    BarIndex := 0;
    while BarIndex < PciBarSlots do
    begin
      if PciReadBar(Device, BarIndex, Bar) then
        Sizes[DeviceIndex].Bars[BarIndex] := Bar.SizeInBytes;
      if Bar.Is64Bit then
        Inc(BarIndex);
      Inc(BarIndex);
    end;
  end;
  Sizes[DeviceIndex].Rom := MeasureRom(Device);
end;

procedure RecordPciSizes;
var
  DeviceIndex: Integer;
begin
  for DeviceIndex := RecordedCount to PciDeviceCount - 1 do
    MeasureFunction(DeviceIndex);
  RecordedCount := PciDeviceCount;
end;

function RecordedPciBarSize(DeviceIndex, BarIndex: Integer): QWord;
begin
  Result := 0;
  if (DeviceIndex >= 0) and (DeviceIndex < RecordedCount) and (BarIndex >= 0) and (BarIndex < PciBarSlots) then
    Result := Sizes[DeviceIndex].Bars[BarIndex];
end;

function RecordedPciRomSize(DeviceIndex: Integer): QWord;
begin
  Result := 0;
  if (DeviceIndex >= 0) and (DeviceIndex < RecordedCount) then
    Result := Sizes[DeviceIndex].Rom;
end;

function ReadRecordedPciBar(DeviceIndex, BarIndex: Integer; out Bar: TPciBar): Boolean;
var
  Device: PPciDevice;
  Low: LongWord;
  High: LongWord;
begin
  Bar.PhysicalAddress := 0;
  Bar.SizeInBytes := RecordedPciBarSize(DeviceIndex, BarIndex);
  Bar.IsIoPort := False;
  Bar.Is64Bit := False;
  Result := False;
  if Bar.SizeInBytes = 0 then
    Exit;
  Device := PciDeviceAt(DeviceIndex);
  Low := PciRead32(Device, PciConfigurationBar0 + Word(BarIndex) * 4);
  Bar.IsIoPort := (Low and BarIoSpace) <> 0;
  if Bar.IsIoPort then
  begin
    Bar.PhysicalAddress := Low and $FFFFFFFC;
    Exit(True);
  end;
  Bar.Is64Bit := (Low and BarTypeMask) = BarType64Bit;
  High := 0;
  if Bar.Is64Bit and (BarIndex < PciBarSlots - 1) then
    High := PciRead32(Device, PciConfigurationBar0 + Word(BarIndex + 1) * 4);
  Bar.PhysicalAddress := TranslateBusAddress(Device^.Segment, (QWord(High) shl 32) or (Low and $FFFFFFF0));
  Result := Bar.PhysicalAddress <> 0;
end;

end.
