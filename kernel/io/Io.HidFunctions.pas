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
  A HID device's top-level collections handed to another driver (U4):
  the transport's driver (i2c-hid; the virtual sensor hub of the tests)
  keeps the device and makes a function sub-node (Io.SubFunctions) for
  a collection it does not use itself, its interface a THidFunction:
  the report descriptor, the report ids the collection has, GET_REPORT
  and SET_REPORT (Linux's hid_hw_raw_request), and the input reports of
  those ids handed to the sub-node's driver (its sink). Linux's
  hid-sensor-hub is such a driver of the sensor collections; here the
  dual-mode hid-sensor-hub (Drivers.HidSensorHub) in kernel mode, or
  its relay's HID grant (Relay.HidCollections) in user mode.

  The sink is called from the transport's thread (passive level), never
  while a lock is held; SetHidInputSink(nil) returns once no call of the
  old sink runs any more.
}
unit Io.HidFunctions;

{$mode objfpc}

interface

uses
  Kernel.SpinLock;

const
  { The sub-function of a HID device's sensor collections. }
  HidSensorHubFunction = 'hid.sensor-hub';
  HidFunctionMaximumDescriptor = 4096;
  { HID's bus numbers (TAbiGrantHidDescription.BusType). }
  HidBusUsb = 3;
  HidBusBluetooth = 5;
  HidBusI2c = $18;
  HidBusVirtual = 6;
  { Report kinds, as DriverHidReport*. }
  HidFunctionReportInput = 1;
  HidFunctionReportOutput = 2;
  HidFunctionReportFeature = 3;

type
  { An input report, its id first when the device numbers its reports. }
  THidInputSink = procedure(Context: Pointer; Report: PByte; Length: LongWord);
  { GET_REPORT into Buffer: the report's length (its id first when
    numbered), 0 if it failed. Passive level. }
  THidGetReport = function(Context: Pointer; Kind, Id: Byte; Buffer: PByte; Capacity: LongWord): LongWord;
  THidSetReport = function(Context: Pointer; Kind, Id: Byte; Buffer: PByte; Length: LongWord): Boolean;
  { The transport's device sleeps (Waking False) or woke: the
    collection's driver puts its sensors off and on again. }
  THidPowerEvent = procedure(Context: Pointer; Waking: Boolean);

  PHidFunction = ^THidFunction;
  THidFunction = record
    Context: Pointer;
    GetReport: THidGetReport;
    SetReport: THidSetReport;
    BusType: Word;
    Vendor: Word;
    Product: Word;
    Version: Word;
    Descriptor: PByte;
    DescriptorLength: LongWord;
    NumberedReports: Boolean;
    { The collection's usage (page in the high 16 bits). }
    Application: LongWord;
    MaximumInput: LongWord;
    { Bit N of byte N div 8: report id N is the collection's. }
    ReportIds: array[0..31] of Byte;
    Location: array[0..31] of Char;
    { A sensor hub's: its accelerometer's mount matrix as its firmware
      gives it (IIO's text, Io.SensorMountMatrix; '' none) and
      from where ("acpi ROTM", "acpi mount-matrix"). }
    FirmwareMountMatrix: array[0..47] of Char;
    FirmwareMountMatrixSource: array[0..23] of Char;
    { The sink, its callers in flight. }
    Lock: TSpinLock;
    Sink: THidInputSink;
    SinkContext: Pointer;
    InFlight: LongInt;
    { Set by the collection's driver (nil: none). }
    PowerEvent: THidPowerEvent;
    PowerContext: Pointer;
    Delivered: QWord;
    Dropped: QWord;
  end;

{ Ready to hand down (the descriptor stays the caller's). }
procedure InitializeHidFunction(var Fn: THidFunction);
procedure AddHidFunctionReportId(var Fn: THidFunction; Id: Byte);
function HidFunctionHasReportId(constref Fn: THidFunction; Id: Byte): Boolean;
{ Whether Report (id first when numbered) is one of the collection's. }
function HidFunctionTakesReport(constref Fn: THidFunction; Report: PByte; Length: LongWord): Boolean;
{ The transport's: an input report for the collection's driver (dropped
  without a sink). Passive level, no lock held. }
procedure DeliverHidInput(Fn: PHidFunction; Report: PByte; Length: LongWord);
{ The collection's driver: its sink (nil: none). Passive level. }
procedure SetHidInputSink(Fn: PHidFunction; Sink: THidInputSink; Context: Pointer);
{ The transport's: its device sleeps or woke (on its thread). }
procedure TellHidFunctionPower(Fn: PHidFunction; Waking: Boolean);

implementation

uses
  Kernel.PriorityLevel,
  Kernel.Scheduler;

procedure InitializeHidFunction(var Fn: THidFunction);
var
  Index: LongInt;
begin
  for Index := 0 to High(Fn.ReportIds) do
    Fn.ReportIds[Index] := 0;
  InitializeSpinLock(Fn.Lock);
  Fn.Sink := nil;
  Fn.SinkContext := nil;
  Fn.InFlight := 0;
  Fn.PowerEvent := nil;
  Fn.PowerContext := nil;
  Fn.Delivered := 0;
  Fn.Dropped := 0;
  Fn.FirmwareMountMatrix[0] := #0;
  Fn.FirmwareMountMatrixSource[0] := #0;
end;

procedure AddHidFunctionReportId(var Fn: THidFunction; Id: Byte);
begin
  Fn.ReportIds[Id shr 3] := Fn.ReportIds[Id shr 3] or (1 shl (Id and 7));
end;

function HidFunctionHasReportId(constref Fn: THidFunction; Id: Byte): Boolean;
begin
  Result := (Fn.ReportIds[Id shr 3] and (1 shl (Id and 7))) <> 0;
end;

function HidFunctionTakesReport(constref Fn: THidFunction; Report: PByte; Length: LongWord): Boolean;
begin
  if Length = 0 then
    Exit(False);
  if Fn.NumberedReports then
    Result := HidFunctionHasReportId(Fn, Report[0])
  else
    Result := HidFunctionHasReportId(Fn, 0);
end;

procedure DeliverHidInput(Fn: PHidFunction; Report: PByte; Length: LongWord);
var
  PreviousLevel: TPriorityLevel;
  Sink: THidInputSink;
  Context: Pointer;
begin
  PreviousLevel := AcquireSpinLock(Fn^.Lock);
  Sink := Fn^.Sink;
  Context := Fn^.SinkContext;
  if Assigned(Sink) then
  begin
    Inc(Fn^.InFlight);
    Inc(Fn^.Delivered);
  end
  else
    Inc(Fn^.Dropped);
  ReleaseSpinLock(Fn^.Lock, PreviousLevel);
  if not Assigned(Sink) then
    Exit;
  Sink(Context, Report, Length);
  PreviousLevel := AcquireSpinLock(Fn^.Lock);
  Dec(Fn^.InFlight);
  ReleaseSpinLock(Fn^.Lock, PreviousLevel);
end;

procedure SetHidInputSink(Fn: PHidFunction; Sink: THidInputSink; Context: Pointer);
var
  PreviousLevel: TPriorityLevel;
  Busy: Boolean;
begin
  PreviousLevel := AcquireSpinLock(Fn^.Lock);
  Fn^.Sink := Sink;
  Fn^.SinkContext := Context;
  ReleaseSpinLock(Fn^.Lock, PreviousLevel);
  { The old sink's calls end before it is let go. }
  repeat
    PreviousLevel := AcquireSpinLock(Fn^.Lock);
    Busy := Fn^.InFlight > 0;
    ReleaseSpinLock(Fn^.Lock, PreviousLevel);
    if Busy then
      SleepMilliseconds(1);
  until not Busy;
end;

procedure TellHidFunctionPower(Fn: PHidFunction; Waking: Boolean);
begin
  if (Fn <> nil) and Assigned(Fn^.PowerEvent) then
    Fn^.PowerEvent(Fn^.PowerContext, Waking);
end;

end.
