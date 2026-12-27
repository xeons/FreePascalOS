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
  hid-sensor-hub with hid-sensor-als and hid-sensor-accel-3d. It shares
  the kernel build's descriptor parsing and sensor units
  (Drivers.HidFieldTable, Drivers.HidSensors). Over its HID grant it
  finds the hub's sensors: an ambient light sensor (turned on with a
  feature report: power full, all events, every 250 ms) and each 3D
  accelerometer or gravity vector (power full and all events, the
  hub's own interval kept, as Linux's _hid_sensor_power_state); it
  keeps input reads posted, and publishes each sensor into the sensors
  class (DriverControlSensorEvent reads: each sensor once, "als" with
  its illuminance channel or "accel_3d" with accel_x, accel_y and
  accel_z and in_accel_scale from the axes' unit and exponent, then
  each reading, named by its sensor: lux in thousandths, or the raw
  axes). A custom sensor (hid-sensor-custom's on Linux, no IIO device)
  is named in the log and left alone. Its stop turns the sensors off.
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
  LoggedReadings = 3;

type
  THubSensorKind = (HubSensorLight, HubSensorAccelerometer);

  THubSensor = record
    Kind: THubSensorKind;
    { Its IIO name, the readings' too. }
    Name: string;
    Light: TAmbientLightSensor;
    Accelerometer: TAccelerometerSensor;
    Readings: QWord;
    Logged: LongWord;
    TurnedOn: Boolean;
  end;

  THidSensorHubDriver = class(TDriver)
  private
    FHid: THidCollectionBus;
    FSensors: array of THubSensor;
    FEventReads: array of TDriverRequest;
    FEvents: array of TAbiDriverSensorEvent;
    FPublished: Boolean;
    FReadings: QWord;
    FUsesReportIds: Boolean;
    function SetPower(Index: LongInt; TurnOn: Boolean; out Feature: TBytes): LongInt;
    procedure FindSensors(const Table: THidFieldTable);
    procedure Publish(Index: LongInt; const Feature: TBytes);
    procedure Queue(const Event: TAbiDriverSensorEvent);
    procedure SendEvents;
    procedure TakeReport(const Report: TBytes; ReportTime: QWord);
    function GetLight: TAmbientLightSensor;
    function GetSensorCount: LongInt;
    function GetSensorAt(Index: LongInt): THubSensor;
  public
    Quiet: Boolean;
    function Name: string; override;
    function Version: string; override;
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; override;
    function StartDevice(out Classes: TClassDeviceList): LongInt; override;
    procedure StopDevice(Reason: LongWord); override;
    function Suspend: LongInt; override;
    procedure Resume; override;
    procedure StartRequest(const Request: TDriverRequest); override;
    procedure Cancel(RequestId: QWord); override;
    procedure ServeBus; override;
    property Readings: QWord read FReadings;
    { The light sensor (Found false: none). }
    property Sensor: TAmbientLightSensor read GetLight;
    property SensorCount: LongInt read GetSensorCount;
    property Sensors[Index: LongInt]: THubSensor read GetSensorAt;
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
  Result := '1.1.0';
end;

function THidSensorHubDriver.GetLight: TAmbientLightSensor;
var
  Index: LongInt;
begin
  for Index := 0 to High(FSensors) do
    if FSensors[Index].Kind = HubSensorLight then
      Exit(FSensors[Index].Light);
  Result := Default(TAmbientLightSensor);
end;

function THidSensorHubDriver.GetSensorCount: LongInt;
begin
  Result := Length(FSensors);
end;

function THidSensorHubDriver.GetSensorAt(Index: LongInt): THubSensor;
begin
  Result := FSensors[Index];
end;

function THidSensorHubDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  Result := inherited AddDevice(DeviceBus, Identifier, Generation, RestartRecord);
  if not (DeviceBus is THidCollectionBus) then
    Exit(ErrorInvalidArgument);
  FHid := THidCollectionBus(DeviceBus);
end;

{ The feature report of sensor Index read, changed to turn it on or off
  and written back; Feature: as the hub has it afterwards (its bytes
  after the id; empty if it would not say). }
function THidSensorHubDriver.SetPower(Index: LongInt; TurnOn: Boolean; out Feature: TBytes): LongInt;
var
  Report: TBytes;
  Body: array[0..FeatureCapacity - 1] of Byte;
  Length: LongWord;
  Start: LongWord;
  Position: LongInt;
  FeatureId: Byte;
  FeatureBytes: LongWord;
  Prepared: Boolean;
begin
  Feature := nil;
  Start := Ord(FUsesReportIds);
  if FSensors[Index].Kind = HubSensorLight then
  begin
    FeatureId := FSensors[Index].Light.ReportId;
    FeatureBytes := FSensors[Index].Light.FeatureBytes;
  end
  else
  begin
    FeatureId := FSensors[Index].Accelerometer.Common.FeatureId;
    FeatureBytes := FSensors[Index].Accelerometer.Common.FeatureBytes;
  end;
  FillChar(Body, SizeOf(Body), 0);
  Length := 0;
  if (FHid.GetReport(DriverHidReportFeature, FeatureId, FeatureCapacity + 1, Report) = ErrorNone) and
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
    Length := FeatureBytes;
    if (Length = 0) or (Length > FeatureCapacity) then
      Length := FeatureCapacity;
  end;
  if FSensors[Index].Kind = HubSensorLight then
    Prepared := PrepareSensorFeature(FSensors[Index].Light, @Body[0], Length, TurnOn, ReportIntervalMilliseconds)
  else
    Prepared := PrepareCommonFeature(FSensors[Index].Accelerometer.Common, @Body[0], Length, TurnOn, 0);
  if not Prepared then
    Exit(ErrorUnsupported);
  SetLength(Report, Start + Length);
  if FUsesReportIds then
    Report[0] := FeatureId;
  for Position := 0 to LongInt(Length) - 1 do
    Report[Start + LongWord(Position)] := Body[Position];
  Result := FHid.SetReport(DriverHidReportFeature, FeatureId, Report);
  if Result <> ErrorNone then
    Exit;
  { Read back: what the hub took. }
  if (FHid.GetReport(DriverHidReportFeature, FeatureId, FeatureCapacity + 1, Report) = ErrorNone) and
     (System.Length(Report) > LongInt(Start)) then
    Feature := Copy(Report, Start, System.Length(Report) - LongInt(Start));
end;

procedure THidSensorHubDriver.FindSensors(const Table: THidFieldTable);
var
  List: THidSensorCollections;
  Index: LongInt;
  Item: THubSensor;
  Count: LongInt;
  Other: LongInt;
begin
  FSensors := nil;
  Item := Default(THubSensor);
  if FindAmbientLightSensor(Table, Item.Light) then
  begin
    Item.Kind := HubSensorLight;
    Item.Name := 'als';
    SetLength(FSensors, 1);
    FSensors[0] := Item;
  end;
  ListHidSensorCollections(Table, List);
  for Index := 0 to List.Count - 1 do
  begin
    Item := Default(THubSensor);
    if FindAccelerometer(Table, List.Items[Index].Collection, Item.Accelerometer) then
    begin
      Item.Kind := HubSensorAccelerometer;
      Item.Name := StrPas(SensorIioName(Item.Accelerometer.Usage));
      { Two of a name (two accel_3d): the readings tell them apart. }
      Count := 0;
      for Other := 0 to High(FSensors) do
        if (FSensors[Other].Kind = HubSensorAccelerometer) and
           (FSensors[Other].Accelerometer.Usage = Item.Accelerometer.Usage) then
          Inc(Count);
      if Count > 0 then
        Item.Name := Item.Name + '-' + IntToStr(Count + 1);
      SetLength(FSensors, Length(FSensors) + 1);
      FSensors[High(FSensors)] := Item;
    end
    else if (List.Items[Index].Usage = SensorTypeOtherCustom) and not Quiet then
      WriteLn(StdErr, 'hid-sensor-hub: HID-SENSOR-2000e1 (collection ', List.Items[Index].Collection,
        '): a custom sensor, hid-sensor-custom''s on Linux (raw fields, no IIO device); not used');
  end;
end;

procedure THidSensorHubDriver.Publish(Index: LongInt; const Feature: TBytes);
var
  Event: TAbiDriverSensorEvent;
  Axis: LongInt;
  Scale: array[0..23] of Char;
  Interval: LongInt;
  Common: TSensorCommonFields;
begin
  Event := Default(TAbiDriverSensorEvent);
  Event.Size := SizeOf(Event);
  Event.Kind := DriverSensorEventPublished;
  SetText(Event.Name, FSensors[Index].Name);
  if FSensors[Index].Kind = HubSensorLight then
  begin
    Event.ChannelCount := 1;
    SetText(Event.Channels[0].Name, 'illuminance');
    SetText(Event.Channels[0].Scale, '0.001');
    Event.SamplingMilliHertz := 1000000 div ReportIntervalMilliseconds;
    Event.AmbientLight := 1;
  end
  else
  begin
    Common := FSensors[Index].Accelerometer.Common;
    FormatScaleNano(FSensors[Index].Accelerometer.ScaleWhole, FSensors[Index].Accelerometer.ScaleNano, @Scale[0],
      SizeOf(Scale));
    Event.ChannelCount := AccelerometerAxes;
    for Axis := 0 to AccelerometerAxes - 1 do
    begin
      SetText(Event.Channels[Axis].Name, StrPas(SensorAxisName(FSensors[Index].Accelerometer.Usage, Axis)));
      SetText(Event.Channels[Axis].Scale, StrPas(@Scale[0]));
    end;
    if Common.ReportInterval.Present and (Length(Feature) > 0) then
    begin
      Interval := ReadFieldValue(Common.ReportInterval.Field, @Feature[0], Length(Feature));
      if Interval > 0 then
        Event.SamplingMilliHertz := LongWord(1000000 div Interval);
    end;
  end;
  Queue(Event);
end;

function THidSensorHubDriver.StartDevice(out Classes: TClassDeviceList): LongInt;
var
  Description: TAbiGrantHidDescription;
  Descriptor: TBytes;
  Table: ^THidFieldTable;
  Built: Boolean;
  Index: LongInt;
  Feature: TBytes;
  Status: LongInt;
  Interval: LongInt;
  Common: TSensorCommonFields;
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
    Built := (Length(Descriptor) > 0) and BuildHidFieldTable(@Descriptor[0], Length(Descriptor), Table^);
    if Built then
    begin
      FUsesReportIds := Table^.UsesReportIds;
      FindSensors(Table^);
    end;
  finally
    Dispose(Table);
  end;
  if Length(FSensors) = 0 then
  begin
    WriteLn(StdErr, 'hid-sensor-hub: no ambient light sensor or accelerometer in the ', Length(Descriptor),
      '-byte descriptor');
    Exit(ErrorNoDevice);
  end;
  Result := ErrorUnsupported;
  for Index := 0 to High(FSensors) do
  begin
    Status := SetPower(Index, True, Feature);
    if FSensors[Index].Kind = HubSensorLight then
    begin
      if not Quiet then
        WriteLn(StdErr, 'hid-sensor-hub: ambient light sensor (report ', FSensors[Index].Light.ReportId, '), ',
          Length(Descriptor), '-byte descriptor: on (', Status, '), every ', ReportIntervalMilliseconds, ' ms');
    end
    else if not Quiet then
    begin
      Common := FSensors[Index].Accelerometer.Common;
      Interval := -1;
      if Common.ReportInterval.Present and (Length(Feature) > 0) then
        Interval := ReadFieldValue(Common.ReportInterval.Field, @Feature[0], Length(Feature));
      WriteLn(StdErr, 'hid-sensor-hub: ', FSensors[Index].Name, ' (report ', Common.ReportId, '), ',
        Length(Descriptor), '-byte descriptor: on (', Status, '), every ', Interval, ' ms, scale ',
        FSensors[Index].Accelerometer.ScaleWhole, '.', Format('%.9d', [FSensors[Index].Accelerometer.ScaleNano]));
    end;
    if Status <> ErrorNone then
      Continue;
    FSensors[Index].TurnedOn := True;
    Publish(Index, Feature);
    Result := ErrorNone;
  end;
  if Result <> ErrorNone then
    Exit;
  FHid.PostInputReads(PostedReads);
  FPublished := True;
  Classes.Count := 1;
  Classes.Classes[0] := DriverClassSensor;
end;

procedure THidSensorHubDriver.StopDevice(Reason: LongWord);
var
  Index: LongInt;
  Feature: TBytes;
begin
  if not FPublished then
    Exit;
  for Index := 0 to High(FSensors) do
    if FSensors[Index].TurnedOn then
      SetPower(Index, False, Feature);
end;

{ System suspend, as Linux's hid_sensor_suspend: each sensor turned on
  gets power off (D4) and no events (_hid_sensor_power_state(st,
  false)); the kernel build does the same in its PowerEvent. }
function THidSensorHubDriver.Suspend: LongInt;
var
  Index: LongInt;
  Count: LongInt;
  Feature: TBytes;
begin
  Result := ErrorNone;
  if not FPublished then
    Exit;
  Count := 0;
  for Index := 0 to High(FSensors) do
    if FSensors[Index].TurnedOn and (SetPower(Index, False, Feature) = ErrorNone) then
      Inc(Count);
  WriteLn(StdErr, 'hid-sensor-hub: system suspend: ', Count, ' sensors powered off (D4, no events)');
end;

{ hid_sensor_resume's work (hid_sensor_set_power_work): the sensors in
  use powered on again (full power, all events). }
procedure THidSensorHubDriver.Resume;
var
  Index: LongInt;
  Count: LongInt;
  Feature: TBytes;
begin
  if not FPublished then
    Exit;
  Count := 0;
  for Index := 0 to High(FSensors) do
    if FSensors[Index].TurnedOn and (SetPower(Index, True, Feature) = ErrorNone) then
      Inc(Count);
  WriteLn(StdErr, 'hid-sensor-hub: resume: ', Count, ' sensors powered on again (full power, all events)');
end;

procedure THidSensorHubDriver.Queue(const Event: TAbiDriverSensorEvent);
begin
  { A few kept: the latest readings matter (never a sensor's
    publishing). }
  if Length(FEvents) >= 16 then
    if FEvents[0].Kind = DriverSensorEventReading then
      Delete(FEvents, 0, 1)
    else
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
  Values: TAccelerationValues;
  Index: LongInt;
  Axis: LongInt;
  Id: Byte;
begin
  if Length(Report) = 0 then
    Exit;
  Data := @Report[0];
  DataLength := Length(Report);
  Id := 0;
  if FUsesReportIds then
  begin
    Id := Report[0];
    Data := @Report[1];
    DataLength := DataLength - 1;
  end;
  for Index := 0 to High(FSensors) do
  begin
    if not FSensors[Index].TurnedOn then
      Continue;
    Event := Default(TAbiDriverSensorEvent);
    Event.Size := SizeOf(Event);
    Event.Kind := DriverSensorEventReading;
    Event.ReportTime := ReportTime;
    SetText(Event.Name, FSensors[Index].Name);
    if FSensors[Index].Kind = HubSensorLight then
    begin
      if FUsesReportIds and (Id <> FSensors[Index].Light.ReportId) then
        Continue;
      { Whatever its state says, as Linux's als_capture_sample (AMD's
        sensor fusion hub's Ready reads as "not available"). }
      if not DecodeIlluminance(FSensors[Index].Light, Data, DataLength, MilliLux, State) then
        Exit;
      if (FSensors[Index].Logged < LoggedReadings) and not Quiet then
        WriteLn(StdErr, 'hid-sensor-hub: ', MilliLux div 1000, ' lux');
      Event.ChannelCount := 1;
      Event.AmbientLight := 1;
      Event.Mask := 1;
      Event.Values[0] := MilliLux;
    end
    else
    begin
      if FUsesReportIds and (Id <> FSensors[Index].Accelerometer.Common.ReportId) then
        Continue;
      { Whatever its state says, as Linux's accel_3d_capture_sample
        (a hub counting its states from 1 would read as "not
        available"). }
      if not DecodeAcceleration(FSensors[Index].Accelerometer, Data, DataLength, Values, State) then
        Exit;
      if (FSensors[Index].Logged < LoggedReadings) and not Quiet then
        WriteLn(StdErr, 'hid-sensor-hub: ', FSensors[Index].Name, ' x ', Values[0], ' y ', Values[1], ' z ',
          Values[2]);
      Event.ChannelCount := AccelerometerAxes;
      Event.Mask := (1 shl AccelerometerAxes) - 1;
      for Axis := 0 to AccelerometerAxes - 1 do
        Event.Values[Axis] := Values[Axis];
    end;
    Inc(FSensors[Index].Logged);
    Inc(FSensors[Index].Readings);
    Inc(FReadings);
    Queue(Event);
    Exit;
  end;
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
