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
  The hid-sensor-hub package's driver: the user-mode build of the
  dual-mode hid-sensor-hub (Drivers.HidSensorHub), Linux's
  hid-sensor-hub and hid-sensor-als. It shares the kernel build's
  descriptor parsing and sensor units (Drivers.HidFieldTable,
  Drivers.HidSensors). Over its HID grant it finds the ambient light
  sensor, turns it on (power full, all events, every 250 ms) with a
  feature report, keeps input reads posted, and publishes the sensor
  into the sensors class (DriverControlSensorEvent reads: the sensor
  once, "als" with its illuminance channel, then each reading in
  thousandths of a lux). Its stop turns the sensor off.
}
unit HidSensorHub.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.Objects,
  Driver.HidBus,
  Drivers.HidFieldTable,
  Drivers.HidSensors;

const
  ReportIntervalMilliseconds = 250;
  FeatureCapacity = 64;
  PostedReads = 4;

type
  THidSensorHubDriver = class(TDriver)
  private
    FHid: THidCollectionBus;
    FSensor: TAmbientLightSensor;
    FEventReads: array of TDriverRequest;
    FEvents: array of TAbiDriverSensorEvent;
    FPublished: Boolean;
    FReadings: QWord;
    FLogged: LongWord;
    function SetPower(TurnOn: Boolean): LongInt;
    procedure Queue(const Event: TAbiDriverSensorEvent);
    procedure SendEvents;
    procedure TakeReport(const Report: TBytes; ReportTime: QWord);
  public
    Quiet: Boolean;
    function Name: string; override;
    function Version: string; override;
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; override;
    function StartDevice(out Classes: TClassDeviceList): LongInt; override;
    procedure StopDevice(Reason: LongWord); override;
    procedure StartRequest(const Request: TDriverRequest); override;
    procedure Cancel(RequestId: QWord); override;
    procedure ServeBus; override;
    property Readings: QWord read FReadings;
    property Sensor: TAmbientLightSensor read FSensor;
  end;

implementation

procedure SetText(var Destination: array of Char; const Text: string);
var
  Index: LongInt;
begin
  for Index := 0 to High(Destination) do
    Destination[Index] := #0;
  for Index := 1 to Length(Text) do
    if Index <= High(Destination) then
      Destination[Index - 1] := Text[Index];
end;

function THidSensorHubDriver.Name: string;
begin
  Result := 'hid-sensor-hub';
end;

function THidSensorHubDriver.Version: string;
begin
  Result := '1.0.0';
end;

function THidSensorHubDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  Result := inherited AddDevice(DeviceBus, Identifier, Generation, RestartRecord);
  if not (DeviceBus is THidCollectionBus) then
    Exit(ErrorInvalidArgument);
  FHid := THidCollectionBus(DeviceBus);
end;

function THidSensorHubDriver.SetPower(TurnOn: Boolean): LongInt;
var
  Report: TBytes;
  Body: array[0..FeatureCapacity - 1] of Byte;
  Length: LongWord;
  Start: LongWord;
  Index: LongInt;
begin
  Start := Ord(FSensor.UsesReportIds);
  FillChar(Body, SizeOf(Body), 0);
  Length := 0;
  if (FHid.GetReport(DriverHidReportFeature, FSensor.ReportId, FeatureCapacity + 1, Report) = ErrorNone) and
     (System.Length(Report) > LongInt(Start)) then
  begin
    Length := System.Length(Report) - Start;
    if Length > FeatureCapacity then
      Length := FeatureCapacity;
    Move(Report[Start], Body[0], Length);
  end
  else
  begin
    { The hub would not say: built from nothing (as the kernel build). }
    Length := FSensor.FeatureBytes;
    if (Length = 0) or (Length > FeatureCapacity) then
      Length := FeatureCapacity;
  end;
  if not PrepareSensorFeature(FSensor, @Body[0], Length, TurnOn, ReportIntervalMilliseconds) then
    Exit(ErrorUnsupported);
  SetLength(Report, Start + Length);
  if FSensor.UsesReportIds then
    Report[0] := FSensor.ReportId;
  for Index := 0 to LongInt(Length) - 1 do
    Report[Start + LongWord(Index)] := Body[Index];
  Result := FHid.SetReport(DriverHidReportFeature, FSensor.ReportId, Report);
end;

function THidSensorHubDriver.StartDevice(out Classes: TClassDeviceList): LongInt;
var
  Description: TAbiGrantHidDescription;
  Descriptor: TBytes;
  Table: ^THidFieldTable;
  Found: Boolean;
  Event: TAbiDriverSensorEvent;
begin
  Classes := Default(TClassDeviceList);
  Result := FHid.DescribeHid(Description);
  if Result <> ErrorNone then
    Exit;
  Result := FHid.ReadDescriptor(Descriptor);
  if Result <> ErrorNone then
    Exit;
  New(Table);
  try
    Found := (Length(Descriptor) > 0) and BuildHidFieldTable(@Descriptor[0], Length(Descriptor), Table^) and
      FindAmbientLightSensor(Table^, FSensor);
  finally
    Dispose(Table);
  end;
  if not Found then
  begin
    WriteLn(StdErr, 'hid-sensor-hub: no ambient light sensor in the ', Length(Descriptor), '-byte descriptor');
    Exit(ErrorNoDevice);
  end;
  Result := SetPower(True);
  if not Quiet then
    WriteLn(StdErr, 'hid-sensor-hub: ambient light sensor (report ', FSensor.ReportId, '), ',
      Length(Descriptor), '-byte descriptor: on (', Result, '), every ', ReportIntervalMilliseconds, ' ms');
  if Result <> ErrorNone then
    Exit;
  FHid.PostInputReads(PostedReads);
  Event := Default(TAbiDriverSensorEvent);
  Event.Size := SizeOf(Event);
  Event.Kind := DriverSensorEventPublished;
  SetText(Event.Name, 'als');
  Event.ChannelCount := 1;
  SetText(Event.Channels[0].Name, 'illuminance');
  SetText(Event.Channels[0].Scale, '0.001');
  Event.SamplingMilliHertz := 1000000 div ReportIntervalMilliseconds;
  Event.AmbientLight := 1;
  Queue(Event);
  FPublished := True;
  Classes.Count := 1;
  Classes.Classes[0] := DriverClassSensor;
end;

procedure THidSensorHubDriver.StopDevice(Reason: LongWord);
begin
  if FPublished then
    SetPower(False);
end;

procedure THidSensorHubDriver.Queue(const Event: TAbiDriverSensorEvent);
begin
  { A few kept: the latest readings matter. }
  if Length(FEvents) >= 16 then
    Delete(FEvents, 1, 1);
  SetLength(FEvents, Length(FEvents) + 1);
  FEvents[High(FEvents)] := Event;
  SendEvents;
end;

procedure THidSensorHubDriver.SendEvents;
var
  Request: TDriverRequest;
begin
  while (Length(FEventReads) > 0) and (Length(FEvents) > 0) do
  begin
    Request := FEventReads[0];
    Delete(FEventReads, 0, 1);
    Move(FEvents[0], Request.Data^, SizeOf(TAbiDriverSensorEvent));
    if FCompleter <> nil then
      FCompleter.CompleteWithTime(Request, ErrorNone, SizeOf(TAbiDriverSensorEvent), FEvents[0].ReportTime)
    else
      Complete(Request, ErrorNone, SizeOf(TAbiDriverSensorEvent));
    Delete(FEvents, 0, 1);
  end;
end;

procedure THidSensorHubDriver.TakeReport(const Report: TBytes; ReportTime: QWord);
var
  Data: PByte;
  DataLength: LongWord;
  MilliLux: LongWord;
  State: Word;
  Event: TAbiDriverSensorEvent;
begin
  if Length(Report) = 0 then
    Exit;
  Data := @Report[0];
  DataLength := Length(Report);
  if FSensor.UsesReportIds then
  begin
    if Report[0] <> FSensor.ReportId then
      Exit;
    Data := @Report[1];
    DataLength := DataLength - 1;
  end;
  if not DecodeIlluminance(FSensor, Data, DataLength, MilliLux, State) then
    Exit;
  if (State <> SensorStateReady) and (State <> SensorStateUndefined) then
    Exit;
  Inc(FReadings);
  if (FLogged < 3) and not Quiet then
  begin
    Inc(FLogged);
    WriteLn(StdErr, 'hid-sensor-hub: ', MilliLux div 1000, ' lux');
  end;
  Event := Default(TAbiDriverSensorEvent);
  Event.Size := SizeOf(Event);
  Event.Kind := DriverSensorEventReading;
  Event.ReportTime := ReportTime;
  Event.ChannelCount := 1;
  Event.AmbientLight := 1;
  Event.Mask := 1;
  Event.Values[0] := MilliLux;
  Queue(Event);
end;

procedure THidSensorHubDriver.StartRequest(const Request: TDriverRequest);
begin
  if (Request.Entry.Operation = DriverRequestRead) and (Request.Entry.Code = DriverControlSensorEvent) then
  begin
    if (Request.Data = nil) or (Request.Entry.BufferLength < SizeOf(TAbiDriverSensorEvent)) then
    begin
      Complete(Request, ErrorInvalidArgument, 0);
      Exit;
    end;
    SetLength(FEventReads, Length(FEventReads) + 1);
    FEventReads[High(FEventReads)] := Request;
    SendEvents;
    Exit;
  end;
  Complete(Request, ErrorUnsupported, 0);
end;

procedure THidSensorHubDriver.Cancel(RequestId: QWord);
var
  Index: LongInt;
begin
  for Index := 0 to High(FEventReads) do
    if FEventReads[Index].Entry.RequestId = RequestId then
    begin
      Complete(FEventReads[Index], ErrorInterrupted, 0);
      Delete(FEventReads, Index, 1);
      Exit;
    end;
end;

procedure THidSensorHubDriver.ServeBus;
var
  Report: TBytes;
  ReportTime: QWord;
begin
  while FHid.TakeInput(Report, ReportTime) do
    TakeReport(Report, ReportTime);
end;

end.
