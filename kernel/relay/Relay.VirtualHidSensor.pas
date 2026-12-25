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
  The virtual HID sensor hub of the tests (driver.test=hid-virtual): the
  Framework Laptop 16's sensor hub (\_SB.I2CA.ECSH: its 296-byte report
  descriptor, one ambient light sensor, report 3) made of kernel memory,
  as a "hid.sensor-hub" function sub-node of the device tree's root, so
  that the hid-sensor-hub driver (in either mode) runs anywhere.

  Its feature report (14 bytes after the id) is kept as written; while
  it says power full (power state 2) and all events (reporting state
  2), counted from 1 as Linux writes them, the hub sends an input report (sensor state ready, an illuminance
  that moves between 300 and 349 lux) every report interval (at least
  100 ms, 250 when none is set), from its own thread.

  After the light sensor a synthetic 3D accelerometer (report 4, an
  application collection laid out as a convertible's: reporting state
  and power state counted from 1, as Linux and Windows write them, a
  32-bit interval of 100 ms the hub keeps; input: the sensor state and
  three 16-bit axes in thousandths of g), while on (all events 2, D0 2),
  sends a reading with each light reading: the display upright (y about
  -1000), x and z moving a little.
}
unit Relay.VirtualHidSensor;

{$mode objfpc}

interface

procedure StartVirtualHidSensorIfAsked;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Kernel.LedgerOwners,
  Processes.Thread,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.SubFunctions,
  Io.SubFunctionMatching,
  Io.HidFunctions,
  Relay.Index,
  Debug.Output;

const
  ReportId = 3;
  FeatureBytes = 14;
  InputBytes = 4;
  AccelerometerReportId = 4;
  AccelerometerFeatureBytes = 6;
  AccelerometerInputBytes = 7;
  AccelerometerInterval = 100;
  MinimumInterval = 100;
  DefaultInterval = 250;
  HubDescriptor: array[0..295 + 183] of Byte = (
    $05, $20, $09, $41, $A1, $00, $85, $03, $05, $20, $0A, $09, $03, $15, $00, $25,
    $02, $75, $08, $95, $01, $A1, $02, $0A, $30, $08, $0A, $31, $08, $0A, $32, $08,
    $B1, $00, $C0, $0A, $16, $03, $15, $00, $25, $05, $75, $08, $95, $01, $A1, $02,
    $0A, $40, $08, $0A, $41, $08, $0A, $42, $08, $0A, $43, $08, $0A, $44, $08, $0A,
    $45, $08, $B1, $00, $C0, $0A, $19, $03, $15, $00, $25, $05, $75, $08, $95, $01,
    $A1, $02, $0A, $50, $08, $0A, $51, $08, $0A, $52, $08, $0A, $53, $08, $0A, $54,
    $08, $0A, $55, $08, $B1, $00, $C0, $0A, $01, $02, $15, $00, $25, $06, $75, $08,
    $95, $01, $A1, $02, $0A, $00, $08, $0A, $01, $08, $0A, $02, $08, $0A, $03, $08,
    $0A, $04, $08, $0A, $05, $08, $0A, $06, $08, $B1, $00, $C0, $0A, $0E, $03, $15,
    $00, $27, $FF, $FF, $FF, $FF, $75, $20, $95, $01, $55, $00, $B1, $02, $0A, $D1,
    $E4, $15, $00, $26, $10, $27, $75, $10, $95, $01, $55, $0E, $B1, $02, $0A, $D1,
    $24, $15, $00, $26, $FF, $FF, $75, $10, $95, $01, $55, $00, $B1, $02, $0A, $D1,
    $34, $15, $00, $26, $FF, $FF, $75, $10, $95, $01, $55, $00, $B1, $02, $05, $20,
    $0A, $01, $02, $15, $00, $25, $06, $75, $08, $95, $01, $A1, $02, $0A, $00, $08,
    $0A, $01, $08, $0A, $02, $08, $0A, $03, $08, $0A, $04, $08, $0A, $05, $08, $0A,
    $06, $08, $81, $00, $C0, $0A, $02, $02, $15, $00, $25, $05, $75, $08, $95, $01,
    $A1, $02, $0A, $10, $08, $0A, $11, $08, $0A, $12, $08, $0A, $13, $08, $0A, $14,
    $08, $0A, $15, $08, $81, $00, $C0, $0A, $D1, $04, $15, $00, $26, $FF, $FF, $55,
    $00, $75, $10, $95, $01, $81, $02, $C0,
    { The accelerometer. }
    $05, $20, $09, $73, $A1, $01, $85, $04,
    $0A, $16, $03, $15, $01, $25, $06, $75, $08, $95, $01, $A1, $02, $0A, $40, $08, $0A, $41, $08, $0A, $42,
    $08, $0A, $43, $08, $0A, $44, $08, $0A, $45, $08, $B1, $00, $C0,
    $0A, $19, $03, $15, $01, $25, $06, $75, $08, $95, $01, $A1, $02, $0A, $50, $08, $0A, $51, $08, $0A, $52,
    $08, $0A, $53, $08, $0A, $54, $08, $0A, $55, $08, $B1, $00, $C0,
    $0A, $0E, $03, $15, $00, $27, $FF, $FF, $FF, $FF, $75, $20, $95, $01, $55, $00, $B1, $02,
    $0A, $01, $02, $15, $00, $25, $06, $75, $08, $95, $01, $A1, $02, $0A, $00, $08, $0A, $01, $08, $0A, $02,
    $08, $0A, $03, $08, $0A, $04, $08, $0A, $05, $08, $0A, $06, $08, $81, $00, $C0,
    $0A, $53, $04, $16, $01, $80, $26, $FF, $7F, $75, $10, $95, $01, $55, $0D, $81, $02,
    $0A, $54, $04, $16, $01, $80, $26, $FF, $7F, $75, $10, $95, $01, $55, $0D, $81, $02,
    $0A, $55, $04, $16, $01, $80, $26, $FF, $7F, $75, $10, $95, $01, $55, $0D, $81, $02,
    $C0);

var
  Hub: THidFunction;
  Descriptor: array[0..High(HubDescriptor)] of Byte;
  Lock: TSpinLock;
  Feature: array[0..FeatureBytes - 1] of Byte;
  AccelerometerFeature: array[0..AccelerometerFeatureBytes - 1] of Byte;
  Sent: QWord;
  FeatureWrites: QWord;

function GetReport(Context: Pointer; Kind, Id: Byte; Buffer: PByte; Capacity: LongWord): LongWord;
var
  PreviousLevel: TPriorityLevel;
begin
  Result := 0;
  if (Kind = HidFunctionReportFeature) and (Id = AccelerometerReportId) and
     (Capacity >= AccelerometerFeatureBytes + 1) then
  begin
    Buffer[0] := AccelerometerReportId;
    PreviousLevel := AcquireSpinLock(Lock);
    CopyMemory(Buffer + 1, @AccelerometerFeature[0], AccelerometerFeatureBytes);
    ReleaseSpinLock(Lock, PreviousLevel);
    Exit(AccelerometerFeatureBytes + 1);
  end;
  if (Kind <> HidFunctionReportFeature) or (Id <> ReportId) or (Capacity < FeatureBytes + 1) then
    Exit;
  Buffer[0] := ReportId;
  PreviousLevel := AcquireSpinLock(Lock);
  CopyMemory(Buffer + 1, @Feature[0], FeatureBytes);
  ReleaseSpinLock(Lock, PreviousLevel);
  Result := FeatureBytes + 1;
end;

function SetReport(Context: Pointer; Kind, Id: Byte; Buffer: PByte; Length: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Count: LongWord;
begin
  Result := False;
  if (Kind = HidFunctionReportFeature) and (Id = AccelerometerReportId) and (Length >= 2) and
     (Buffer[0] = AccelerometerReportId) then
  begin
    Count := Length - 1;
    if Count > AccelerometerFeatureBytes then
      Count := AccelerometerFeatureBytes;
    PreviousLevel := AcquireSpinLock(Lock);
    CopyMemory(@AccelerometerFeature[0], Buffer + 1, Count);
    Inc(FeatureWrites);
    ReleaseSpinLock(Lock, PreviousLevel);
    Exit(True);
  end;
  if (Kind <> HidFunctionReportFeature) or (Id <> ReportId) or (Length < 2) or (Buffer[0] <> ReportId) then
    Exit;
  Count := Length - 1;
  if Count > FeatureBytes then
    Count := FeatureBytes;
  PreviousLevel := AcquireSpinLock(Lock);
  CopyMemory(@Feature[0], Buffer + 1, Count);
  { The hub says ready once it is powered. }
  if Feature[2] = 2 then
    Feature[3] := 1;
  Inc(FeatureWrites);
  ReleaseSpinLock(Lock, PreviousLevel);
  Result := True;
end;

procedure PutAxis(Report: PByte; Value: SmallInt);
begin
  Report[0] := Byte(Word(Value) and $FF);
  Report[1] := Byte(Word(Value) shr 8);
end;

procedure SendAcceleration;
var
  Report: array[0..AccelerometerInputBytes] of Byte;
begin
  Report[0] := AccelerometerReportId;
  Report[1] := 1;
  PutAxis(@Report[2], SmallInt(LongInt(Sent mod 21) - 10));
  PutAxis(@Report[4], SmallInt(-1000 + LongInt(Sent mod 7)));
  PutAxis(@Report[6], SmallInt(20 + LongInt(Sent mod 5)));
  DeliverHidInput(@Hub, @Report[0], AccelerometerInputBytes + 1);
end;

procedure HubThread(Context: Pointer);
var
  Report: array[0..InputBytes] of Byte;
  PreviousLevel: TPriorityLevel;
  Reporting: Boolean;
  AccelerometerOn: Boolean;
  Interval: LongWord;
  Lux: LongWord;
begin
  repeat
    PreviousLevel := AcquireSpinLock(Lock);
    AccelerometerOn := (AccelerometerFeature[0] = 2) and (AccelerometerFeature[1] = 2);
    Reporting := (Feature[1] = 2) and (Feature[2] = 2);
    Interval := LongWord(Feature[4]) or (LongWord(Feature[5]) shl 8) or (LongWord(Feature[6]) shl 16) or
      (LongWord(Feature[7]) shl 24);
    ReleaseSpinLock(Lock, PreviousLevel);
    if Interval = 0 then
      Interval := DefaultInterval
    else if Interval < MinimumInterval then
      Interval := MinimumInterval;
    if Reporting then
    begin
      Lux := 300 + LongWord(Sent mod 50);
      Report[0] := ReportId;
      Report[1] := 1;
      Report[2] := 0;
      Report[3] := Byte(Lux);
      Report[4] := Byte(Lux shr 8);
      Inc(Sent);
      DeliverHidInput(@Hub, @Report[0], InputBytes + 1);
    end;
    if AccelerometerOn then
    begin
      if not Reporting then
        Inc(Sent);
      SendAcceleration;
    end;
    SleepMilliseconds(Interval);
  until False;
end;

procedure StartVirtualHidSensorIfAsked;
var
  Identity: TSubFunctionIdentity;
  NameText: PChar;
  Index: LongInt;
  PreviousOwner: TLedgerOwner;
begin
  if not DriverTestOptionHas('hid-virtual') then
    Exit;
  for Index := 0 to High(HubDescriptor) do
    Descriptor[Index] := HubDescriptor[Index];
  FillMemory(@Feature[0], SizeOf(Feature), 0);
  FillMemory(@AccelerometerFeature[0], SizeOf(AccelerometerFeature), 0);
  { No events (1), D4 (6), the hub's interval. }
  AccelerometerFeature[0] := 1;
  AccelerometerFeature[1] := 6;
  AccelerometerFeature[2] := AccelerometerInterval;
  InitializeSpinLock(Lock);
  FillMemory(@Hub, SizeOf(Hub), 0);
  InitializeHidFunction(Hub);
  Hub.GetReport := @GetReport;
  Hub.SetReport := @SetReport;
  Hub.BusType := HidBusVirtual;
  Hub.Vendor := $32AC;
  Hub.Product := $001B;
  Hub.Descriptor := @Descriptor[0];
  Hub.DescriptorLength := SizeOf(Descriptor);
  Hub.NumberedReports := True;
  Hub.Application := ($20 shl 16) or 1;
  Hub.MaximumInput := AccelerometerInputBytes + 1;
  AddHidFunctionReportId(Hub, ReportId);
  AddHidFunctionReportId(Hub, AccelerometerReportId);
  CopyText(@Hub.Location[0], 'virtual-sensor-hub', SizeOf(Hub.Location));
  FillMemory(@Identity, SizeOf(Identity), 0);
  NameText := HidSensorHubFunction;
  CopyText(@Identity.Name[0], NameText, SizeOf(Identity.Name));
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  if CreateSystemThread(@HubThread, nil, 10, 'VirtualSensorHub', False, 64 * 1024) = nil then
  begin
    LeaveLedgerOwner(PreviousOwner);
    Exit;
  end;
  LeaveLedgerOwner(PreviousOwner);
  if CreateSubFunctionNode(DeviceTreeRoot, 'virtual-sensor-hub', Identity, 'Virtual HID sensor hub', @Hub) = nil then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWriteLine('the virtual HID sensor hub (driver.test=hid-virtual): an ambient light sensor, report 3, '
    + 'and an accelerometer, report 4');
  DebugEndMessage;
  { Made after the boot's binding pass: offered, then started (as a hot
    plugged device). }
  BindDevices;
end;

end.
