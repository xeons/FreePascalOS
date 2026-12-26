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
  /dev/devices: the device manager's device (Abi.Devices.inc;
  docs/architecture/driver-framework-device-manager.md, "Kernel: the
  devices device"). Anyone may open it and ask; each open has its own
  event queue (Io.DeviceEvents), read with read() and waited on like
  any other handle. Actions are root's: so far the rescan of the hot
  plug ports.
}
unit Io.DevicesDevice;

{$mode objfpc}

interface

{ Makes /dev/devices. }
procedure InitializeDevicesDevice;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Debug.Output,
  Modules.Unload,
  Modules.Requests,
  Io.Manager,
  Io.Requester,
  Io.DeviceEvents,
  Io.DeviceQueries,
  Io.PciHotplug,
  Io.DeviceStopping,
  Io.DeviceRecovery,
  Io.HealthReporters,
  Io.ClassDevices,
  Io.DevicePowerQueries,
  PendingManagerAbi,
  Io.DeviceTrace;

const
  EveryoneReadWrite = $1B6; { rw-rw-rw- }

function OpenDevices(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Reader: PDeviceEventReader;
begin
  Reader := OpenDeviceEventReader;
  if Reader = nil then
    Exit(ErrorOutOfMemory);
  Request.OpenFile^.Context := Reader;
  Request.OpenFile^.ReadyEvent := @Reader^.Ready;
  Result := ErrorNone;
end;

function CloseDevices(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Request.OpenFile^.ReadyEvent := nil;
  CloseDeviceEventReader(PDeviceEventReader(Request.OpenFile^.Context));
  Request.OpenFile^.Context := nil;
  Result := ErrorNone;
end;

function ReadDevices(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Count: LongInt;
begin
  if Request.Length < SizeOf(TAbiDeviceEvent) then
    Exit(ErrorInvalidArgument);
  Count := TakeDeviceEvents(PDeviceEventReader(Request.OpenFile^.Context), PAbiDeviceEvent(Request.Buffer),
    LongInt(Request.Length div SizeOf(TAbiDeviceEvent)));
  if Count = 0 then
    Exit(ErrorWouldBlock);
  Request.Information := Int64(Count) * SizeOf(TAbiDeviceEvent);
  Result := ErrorNone;
end;

function RecordIs(constref Request: TIoRequest; Size: QWord): Boolean;
begin
  Result := (Request.Buffer <> nil) and (Request.Length = Size);
end;

function Rescan: LongInt;
begin
  if not RequesterIsAdministrator then
    Exit(-ErrorNotPermitted);
  Result := RescanPciHotplugPorts;
  Inc(Result, RescanForDrivers);
end;

function ControlDevices(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Answer: LongInt;
begin
  Request.Information := 0;
  Result := ErrorNone;
  case Request.ControlCode of
    ControlDevicesGetSnapshotInfo:
      if RecordIs(Request, SizeOf(TAbiDevicesSnapshotInfo)) then
        FillSnapshotInfo(PAbiDevicesSnapshotInfo(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesListNodes:
      if RecordIs(Request, SizeOf(TAbiDevicesNodeList)) then
        ListDeviceNodes(PAbiDevicesNodeList(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesDescribeNode:
      Result := DescribeDeviceNode(Request.Buffer, Request.Length, RequesterIsAdministrator);
    ControlDevicesListDrivers:
      if RecordIs(Request, SizeOf(TAbiDevicesDriverList)) then
        ListDeviceDrivers(PAbiDevicesDriverList(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesDescribeDriver:
      if RecordIs(Request, SizeOf(TAbiDeviceDriverMatches)) then
        Result := DescribeDeviceDriver(PAbiDeviceDriverMatches(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesReadEvents:
      if RecordIs(Request, SizeOf(TAbiDevicesEventPage)) then
        ReadDeviceTimeline(PAbiDevicesEventPage(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesSetEventFilter:
      if RecordIs(Request, SizeOf(TAbiDevicesEventFilter)) then
        SetDeviceEventFilter(PDeviceEventReader(Request.OpenFile^.Context), PAbiDevicesEventFilter(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesAction:
      if not RecordIs(Request, SizeOf(TAbiDeviceAction)) then
        Result := ErrorInvalidArgument
      else if PAbiDeviceAction(Request.Buffer)^.Action = DeviceActionPowerPolicy then
        Result := RunPowerPolicyAction(PAbiDeviceAction(Request.Buffer)^, RequesterIsAdministrator)
      else if PAbiDeviceAction(Request.Buffer)^.Action = DeviceActionTrace then
        Result := RunTraceAction(PAbiDeviceAction(Request.Buffer)^, RequesterIsAdministrator)
      else if PAbiDeviceAction(Request.Buffer)^.Action = DeviceActionReset then
        Result := RunDeviceResetAction(PAbiDeviceAction(Request.Buffer)^, RequesterIsAdministrator)
      else
        Result := RunDeviceAction(PAbiDeviceAction(Request.Buffer)^, RequesterIsAdministrator);
    ControlDevicesListHealthReporters:
      if RecordIs(Request, SizeOf(TAbiHealthReporterList)) then
        ListHealthReportersForUser(PAbiHealthReporterList(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesHealthAction:
      if RecordIs(Request, SizeOf(TAbiHealthAction)) then
        Result := RunHealthActionForUser(PAbiHealthAction(Request.Buffer)^, RequesterIsAdministrator)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesListClassDevices:
      if RecordIs(Request, SizeOf(TAbiClassDeviceList)) then
        ListClassDevices(PAbiClassDeviceList(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesDescribeClassDevice:
      if RecordIs(Request, SizeOf(TAbiClassDeviceAttributes)) then
        Result := DescribeClassDevice(PAbiClassDeviceAttributes(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesSetClassAttribute:
      if RecordIs(Request, SizeOf(TAbiClassAttributeWrite)) then
        Result := SetClassDeviceAttribute(PAbiClassAttributeWrite(Request.Buffer)^, RequesterIsAdministrator)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesModuleAction:
      if RecordIs(Request, SizeOf(TAbiModuleAction)) then
        Result := RunModuleAction(PAbiModuleAction(Request.Buffer)^, RequesterIsAdministrator)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesListModules:
      if RecordIs(Request, SizeOf(TAbiModuleList)) then
        ListModuleCopies(PAbiModuleList(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlDevicesRescan:
      begin
        Answer := Rescan;
        if Answer < 0 then
          Result := -Answer
        else
          Request.Information := Answer;
      end;
  else
    Result := ErrorUnsupported;
  end;
end;

procedure InitializeDevicesDevice;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenDevices;
  Dispatch[IoFunctionClose] := @CloseDevices;
  Dispatch[IoFunctionRead] := @ReadDevices;
  Dispatch[IoFunctionControl] := @ControlDevices;
  Driver := CreateDriver('devices', Dispatch);
  if (Driver = nil) or (CreateDevice(Driver, 'devices', DeviceKindCharacter, EveryoneReadWrite, 0) = nil) then
  begin
    DebugBeginMessage;
    DebugWriteTag('devices');
    DebugWriteLine('could not create /dev/devices');
    DebugEndMessage;
  end;
end;

end.
