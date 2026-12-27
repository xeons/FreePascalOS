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
  k10temp: the temperature of AMD's Zen processors (Linux's drivers/
  hwmon/k10temp.c, translated for families 17h, 19h and 1Ah), bound to
  the data fabric's function 3 (00:18.3) by Linux's table.

  The readings are System Management Network registers, reached through
  the root complex's index and data pair (00:00.0, configuration
  offsets 60h and 64h, amd_smn_read):
  - Tctl, ZEN_REPORTED_TEMP_CTRL (59800h): bits 31:21 in eighths of a
    degree, less 49 degrees when the range select bit (19) is set or
    both Tj select bits (17:16) are;
  - Tccd1..: the core complex dies' (59800h + the model's offset + 4 per
    die), bits 10:0 in eighths less 49 degrees, shown only for the dies
    whose valid bit (11) was set at start; the offsets and die counts
    by family and model as Linux has them.
  Tdie (the first Ryzen Threadrippers' offset table) is not translated:
  no target has one.
}
unit Drivers.K10Temp;

{$mode objfpc}

interface

procedure RegisterK10TempDriver;

implementation

{$ifdef CPUX86_64}
uses
  Abi.SystemCalls,
  Kernel.Arch.Cpu,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Io.Pci,
  Io.PciBus,
  Io.DeviceNodes,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.HardwareMonitorChannels,
  Io.HardwareMonitors,
  Memory.KernelHeap;

const
  VendorAmd = $1022;
  VendorHygon = $1D94;
  SmnIndex = $60;
  SmnData = $64;
  ReportedTemperatureControl = $00059800;
  CurrentTemperatureShift = 21;
  RangeSelect = $80000;
  TjSelectMask = $30000;
  CcdTemperatureValid = $800;
  CcdTemperatureMask = $7FF;
  MaximumCcds = 16;
  DeviceIds: array[0..18] of Word = (
    $1463, $15EB, $1493, $13F3, $144B, $1443, $1663, $1727,
    $1653, $14B0, $167C, $166D, $14E3, $14F3, $12FB,
    $12C3, $16FB, $12CB, $124B);
  { And 1AH_M70H, 1AH_M90H. }
  MoreDeviceIds: array[0..1] of Word = ($12BB, $127B);

type
  TK10Temp = record
    Monitor: PHardwareMonitor;
    CcdOffset: LongWord;
    CcdCount: LongInt;
    TctlChannel: LongInt;
    CcdChannels: array[0..MaximumCcds - 1] of LongInt;
  end;
  PK10Temp = ^TK10Temp;

var
  SmnLock: TSpinLock;
  Root: PPciDevice;
  Matches: array[0..Length(DeviceIds) + Length(MoreDeviceIds) + 1] of TDeviceMatch;
  Description: TDriverDescription;

function ReadSmn(Address: LongWord; out Value: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  Value := 0;
  if Root = nil then
    Exit(False);
  PreviousLevel := AcquireSpinLock(SmnLock);
  PciWrite32(Root, SmnIndex, Address);
  Value := PciRead32(Root, SmnData);
  ReleaseSpinLock(SmnLock, PreviousLevel);
  Result := True;
end;

function TctlMilliCelsius(Value: LongWord): Int64;
begin
  Result := Int64(Value shr CurrentTemperatureShift) * 125;
  if (Value and RangeSelect <> 0) or (Value and TjSelectMask = TjSelectMask) then
    Dec(Result, 49000);
end;

procedure ChooseCcds(var Sensor: TK10Temp);
var
  Cpuid: TCpuidResult;
  Family: LongWord;
  Model: LongWord;
begin
  ExecuteCpuid(1, 0, Cpuid);
  Family := (Cpuid.Eax shr 8) and $F;
  Model := (Cpuid.Eax shr 4) and $F;
  if Family = $F then
  begin
    Inc(Family, (Cpuid.Eax shr 20) and $FF);
    Model := Model or (((Cpuid.Eax shr 16) and $F) shl 4);
  end;
  Sensor.CcdCount := 0;
  case Family of
    $17, $18:
      case Model of
        $01, $08, $11, $18: begin Sensor.CcdOffset := $154; Sensor.CcdCount := 4; end;
        $31, $47, $60, $68, $71: begin Sensor.CcdOffset := $154; Sensor.CcdCount := 8; end;
        $A0..$AF: begin Sensor.CcdOffset := $300; Sensor.CcdCount := 8; end;
      end;
    $19:
      case Model of
        $00..$01, $08, $21, $50..$5F: begin Sensor.CcdOffset := $154; Sensor.CcdCount := 8; end;
        $40..$4F: begin Sensor.CcdOffset := $300; Sensor.CcdCount := 8; end;
        $60..$7F: begin Sensor.CcdOffset := $308; Sensor.CcdCount := 8; end;
        $10..$1F, $A0..$AF: begin Sensor.CcdOffset := $300; Sensor.CcdCount := 12; end;
      end;
    $1A:
      case Model of
        $00..$1F: begin Sensor.CcdOffset := $1F0; Sensor.CcdCount := 16; end;
        $40..$4F: begin Sensor.CcdOffset := $308; Sensor.CcdCount := 8; end;
      end;
  end;
end;

function CcdAddress(constref Sensor: TK10Temp; Ccd: LongInt): LongWord;
begin
  Result := ReportedTemperatureControl + Sensor.CcdOffset + LongWord(Ccd) * 4;
end;

procedure Refresh(Monitor: PHardwareMonitor);
var
  Sensor: PK10Temp;
  Value: LongWord;
  Ccd: LongInt;
begin
  Sensor := PK10Temp(Monitor^.Context);
  if ReadSmn(ReportedTemperatureControl, Value) then
    SetHwmonReading(Monitor, Sensor^.TctlChannel, TctlMilliCelsius(Value), True);
  for Ccd := 0 to Sensor^.CcdCount - 1 do
    if (Sensor^.CcdChannels[Ccd] >= 0) and ReadSmn(CcdAddress(Sensor^, Ccd), Value) then
      SetHwmonReading(Monitor, Sensor^.CcdChannels[Ccd], Int64(Value and CcdTemperatureMask) * 125 - 49000, True);
end;

function StartK10Temp(Node: PDeviceNode): TDeviceStartStatus;
var
  Sensor: PK10Temp;
  Ccd: LongInt;
  Value: LongWord;
  Label_: array[0..7] of Char;
begin
  InitializeSpinLock(SmnLock);
  Root := FindPciFunction(0, 0, 0, 0);
  if Root = nil then
  begin
    SetNodeReason(Node, 'no root complex at 00:00.0 to read the sensors through');
    Exit(DeviceStartFailed);
  end;
  Sensor := PK10Temp(AllocateZeroedKernelMemory(SizeOf(TK10Temp)));
  if Sensor = nil then
    Exit(DeviceStartFailed);
  ChooseCcds(Sensor^);
  Sensor^.Monitor := RegisterHardwareMonitor(Node, 'k10temp', @Refresh, Sensor);
  if Sensor^.Monitor = nil then
  begin
    FreeKernelMemory(Sensor);
    Exit(DeviceStartFailed);
  end;
  Sensor^.TctlChannel := AddHwmonSensor(Sensor^.Monitor, HwmonTemperature, 'Tctl');
  for Ccd := 0 to Sensor^.CcdCount - 1 do
  begin
    Sensor^.CcdChannels[Ccd] := -1;
    if ReadSmn(CcdAddress(Sensor^, Ccd), Value) and (Value and CcdTemperatureValid <> 0) then
    begin
      Label_ := 'Tccd';
      if Ccd + 1 >= 10 then
      begin
        Label_[4] := '1';
        Label_[5] := Char(Ord('0') + (Ccd + 1) mod 10);
        Label_[6] := #0;
      end
      else
      begin
        Label_[4] := Char(Ord('1') + Ccd);
        Label_[5] := #0;
      end;
      Sensor^.CcdChannels[Ccd] := AddHwmonSensor(Sensor^.Monitor, HwmonTemperature, @Label_[0]);
    end;
  end;
  Refresh(Sensor^.Monitor);
  Node^.DriverContext := Sensor;
  Result := DeviceStartOk;
end;

function StopK10Temp(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Sensor: PK10Temp;
begin
  Sensor := PK10Temp(Node^.DriverContext);
  if Sensor <> nil then
  begin
    UnregisterHardwareMonitor(Sensor^.Monitor);
    FreeKernelMemory(Sensor);
  end;
  Node^.DriverContext := nil;
  Result := True;
end;

procedure RemoveK10Temp(Node: PDeviceNode);
begin
  if Node^.DriverContext <> nil then
    StopK10Temp(Node, DeviceStopUnbind);
end;

procedure RegisterK10TempDriver;
var
  Index: LongInt;
  Count: LongInt;
begin
  Count := 0;
  for Index := 0 to High(DeviceIds) do
  begin
    Matches[Count] := PciDeviceMatch(VendorAmd, DeviceIds[Index], nil);
    Inc(Count);
  end;
  for Index := 0 to High(MoreDeviceIds) do
  begin
    Matches[Count] := PciDeviceMatch(VendorAmd, MoreDeviceIds[Index], nil);
    Inc(Count);
  end;
  Matches[Count] := PciDeviceMatch(VendorHygon, $1463, nil);
  Inc(Count);
  Matches[Count] := EndOfMatches;
  RegisterPciDriver(Description, 'k10temp', @Matches[0], DeviceServiceBuses, @StartK10Temp);
  Description.StopDevice := @StopK10Temp;
  Description.RemoveDevice := @RemoveK10Temp;
end;
{$else}
procedure RegisterK10TempDriver;
begin
end;
{$endif}

end.
