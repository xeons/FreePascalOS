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
  /dev/uhid (PendingBluetoothAbi.inc has its requests): HID devices
  whose transport is a process, as Linux's drivers/hid/uhid.c. The
  Bluetooth service makes one for each HID over GATT keyboard or mouse
  (BlueZ's hog-lib.c does the same through uhid) and for AVRCP's media
  keys. Each open is one device:

  - ControlUserHidCreate (UHID_CREATE2): the report descriptor is
    parsed by the kernel's HID core as for USB and classic Bluetooth
    HID (Bluetooth.HidInput: keyboards, pointers, control keys, game
    controllers); the reader gets UHID_START.
  - Writes are input reports (UHID_INPUT2), the report id first when
    the descriptor uses ids.
  - Output and feature reports the kernel sends (keyboard lights,
    rumble) are read as UHID_OUTPUT events (16 wait at most).
  - Closing the open destroys the device (UHID_DESTROY): its keys and
    buttons are let go.

  The device records are kept once made (the keyboard lights' and the
  gamepads' threads may look at one after it went), reused when idle.
  The HID core is called without this device's lock held (it may send
  a report back from within, the lights of a Caps Lock press).
}
unit Drivers.UserHid;

{$mode objfpc}
{$pointermath on}

interface

{ Creates /dev/uhid (once). }
procedure CreateUserHidDevice;

implementation

uses
  Abi.SystemCalls,
  PendingBluetoothAbi,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.Mutex,
  Io.Manager,
  Bluetooth.HidInput,
  Bluetooth.FrameQueue,
  Drivers.GamepadHosts,
  Debug.Output;

const
  OwnerOnly = $180;
  MaximumDevices = 8;
  OutputFrames = 16;
  OutputBytes = 256;

type
  PUserDevice = ^TUserDevice;
  TUserDevice = record
    InUse: Boolean;
    Created: Boolean;
    Input: TBluetoothHidInput;
    Name: array[0..127] of Char;
    Ready: TEvent;
    StartPending: Boolean;
    { Output reports for the reader: the report type, then the report. }
    Outputs: TFrameQueue;
    OutputStorage: array[0..OutputFrames * (OutputBytes + 2) - 1] of Byte;
  end;

var
  Created: Boolean;
  DeviceLock: TMutex;
  Devices: array[0..MaximumDevices - 1] of PUserDevice;

procedure UpdateReady(Device: PUserDevice);
begin
  if Device^.StartPending or (Device^.Outputs.Count > 0) then
    SignalEvent(Device^.Ready)
  else
    ResetEvent(Device^.Ready);
end;

function DeviceIsIdle(Device: PUserDevice): Boolean;
begin
  Result := not Device^.InUse and not Device^.Input.Active and
    ((Device^.Input.Gamepad = nil) or HostIsIdle(Device^.Input.Gamepad));
end;

function TakeDevice: PUserDevice;
var
  Index: Integer;
  Gamepad: PGamepadHost;
begin
  Result := nil;
  for Index := 0 to MaximumDevices - 1 do
  begin
    if Devices[Index] = nil then
    begin
      Devices[Index] := PUserDevice(AllocateZeroedKernelMemory(SizeOf(TUserDevice)));
      Result := Devices[Index];
      Break;
    end;
    if DeviceIsIdle(Devices[Index]) then
    begin
      Result := Devices[Index];
      Gamepad := Result^.Input.Gamepad;
      ZeroMemory(Result, SizeOf(TUserDevice));
      Result^.Input.Gamepad := Gamepad;
      Break;
    end;
  end;
  if Result = nil then
    Exit;
  Result^.InUse := True;
  InitializeEvent(Result^.Ready, EventKindNotification, False);
  StartFrameQueue(Result^.Outputs, @Result^.OutputStorage[0], OutputFrames, OutputBytes);
end;

{ The HID core sends a report (Bluetooth.HidInput's transport). }
function SendReport(Context: Pointer; ReportType: Byte; Data: PByte; Length: LongWord): Boolean;
var
  Device: PUserDevice;
  Frame: array[0..OutputBytes - 1] of Byte;
begin
  Device := PUserDevice(Context);
  Result := False;
  if Length + 1 > OutputBytes then
    Exit;
  AcquireMutex(DeviceLock);
  if Device^.InUse and Device^.Created then
  begin
    if ReportType = HidReportFeature then
      Frame[0] := UserHidFeatureReport
    else
      Frame[0] := UserHidOutputReport;
    if Length > 0 then
      CopyMemory(@Frame[1], Data, Length);
    Result := PutFrame(Device^.Outputs, @Frame[0], Length + 1);
    UpdateReady(Device);
  end;
  ReleaseMutex(DeviceLock);
end;

function CreateFromRequest(Device: PUserDevice; const Create: TAbiUserHidCreate): LongInt;
var
  Index: Integer;
begin
  if Device^.Created then
    Exit(ErrorExists);
  if (Create.DescriptorLength = 0) or (Create.DescriptorLength > BluetoothHidDescriptorMaximum) then
    Exit(ErrorInvalidArgument);
  Index := 0;
  while (Index < High(Device^.Name)) and (Create.Name[Index] <> #0) do
  begin
    Device^.Name[Index] := Create.Name[Index];
    Inc(Index);
  end;
  Device^.Name[Index] := #0;
  if not StartBluetoothHidInput(@Device^.Input, @Create.Descriptor[0], Create.DescriptorLength,
     Word(Create.Vendor), Word(Create.Product), Word(Create.Version), @Device^.Name[0], @SendReport, Device) then
    Exit(ErrorUnsupported);
  AcquireMutex(DeviceLock);
  Device^.Created := True;
  Device^.StartPending := True;
  UpdateReady(Device);
  ReleaseMutex(DeviceLock);
  DebugBeginMessage;
  DebugWriteTag('uhid');
  DebugWrite('''');
  DebugWrite(@Device^.Name[0]);
  DebugWrite(''': ');
  WriteBluetoothHidUse(@Device^.Input);
  DebugWriteLine('');
  DebugEndMessage;
  Result := ErrorNone;
end;

function OpenUserHid(Object_: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Device: PUserDevice;
begin
  AcquireMutex(DeviceLock);
  Device := TakeDevice;
  ReleaseMutex(DeviceLock);
  if Device = nil then
    Exit(ErrorNoSpace);
  Request.OpenFile^.Context := Device;
  Request.OpenFile^.ReadyEvent := @Device^.Ready;
  Result := ErrorNone;
end;

function CloseUserHid(Object_: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Device: PUserDevice;
  WasCreated: Boolean;
begin
  Device := PUserDevice(Request.OpenFile^.Context);
  Request.OpenFile^.ReadyEvent := nil;
  Request.OpenFile^.Context := nil;
  if Device = nil then
    Exit(ErrorNone);
  AcquireMutex(DeviceLock);
  WasCreated := Device^.Created;
  Device^.Created := False;
  ReleaseMutex(DeviceLock);
  if WasCreated then
    StopBluetoothHidInput(@Device^.Input);
  AcquireMutex(DeviceLock);
  Device^.InUse := False;
  ReleaseMutex(DeviceLock);
  Result := ErrorNone;
end;

function ReadUserHid(Object_: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Device: PUserDevice;
  Event: PAbiUserHidEvent;
  Frame: array[0..OutputBytes - 1] of Byte;
  Length: LongInt;
begin
  Device := PUserDevice(Request.OpenFile^.Context);
  Request.Information := 0;
  if (Device = nil) or (Request.Buffer = nil) or (Request.Length < SizeOf(TAbiUserHidEvent)) then
    Exit(ErrorInvalidArgument);
  Event := PAbiUserHidEvent(Request.Buffer);
  AcquireMutex(DeviceLock);
  Result := ErrorWouldBlock;
  if Device^.StartPending then
  begin
    ZeroMemory(Event, SizeOf(TAbiUserHidEvent));
    Event^.Kind := UserHidEventStart;
    { uhid_hid_start's dev_flags: the report types that carry ids. }
    if Device^.Input.Description.UsesReportIds then
      PQWord(@Event^.Data[0])^ := UserHidNumberedFeatureReports or UserHidNumberedOutputReports or
        UserHidNumberedInputReports;
    Event^.Size := SizeOf(QWord);
    Device^.StartPending := False;
    Result := ErrorNone;
  end
  else
  begin
    Length := TakeFrame(Device^.Outputs, @Frame[0], SizeOf(Frame));
    if Length > 0 then
    begin
      ZeroMemory(Event, SizeOf(TAbiUserHidEvent));
      Event^.Kind := UserHidEventOutput;
      Event^.ReportType := Frame[0];
      Event^.Size := Word(Length - 1);
      CopyMemory(@Event^.Data[0], @Frame[1], Length - 1);
      Result := ErrorNone;
    end;
  end;
  if Result = ErrorNone then
    Request.Information := SizeOf(TAbiUserHidEvent);
  UpdateReady(Device);
  ReleaseMutex(DeviceLock);
end;

function WriteUserHid(Object_: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Device: PUserDevice;
begin
  Device := PUserDevice(Request.OpenFile^.Context);
  Request.Information := 0;
  if (Device = nil) or (Request.Length = 0) or (Request.Length > UserHidDataMaximum) then
    Exit(ErrorInvalidArgument);
  { Created changes only through this open's own requests. }
  if not Device^.Created then
    Exit(ErrorInvalidArgument);
  HandleBluetoothHidReport(@Device^.Input, PByte(Request.Buffer), Request.Length);
  Request.Information := Request.Length;
  Result := ErrorNone;
end;

function ControlUserHid(Object_: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Device: PUserDevice;
begin
  Device := PUserDevice(Request.OpenFile^.Context);
  Request.Information := 0;
  if Device = nil then
    Exit(ErrorInvalidArgument);
  if Request.ControlCode <> ControlUserHidCreate then
    Exit(ErrorUnsupported);
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiUserHidCreate)) then
    Exit(ErrorInvalidArgument);
  Result := CreateFromRequest(Device, PAbiUserHidCreate(Request.Buffer)^);
end;

procedure CreateUserHidDevice;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
begin
  if Created then
    Exit;
  Created := True;
  InitializeMutex(DeviceLock);
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenUserHid;
  Dispatch[IoFunctionClose] := @CloseUserHid;
  Dispatch[IoFunctionRead] := @ReadUserHid;
  Dispatch[IoFunctionWrite] := @WriteUserHid;
  Dispatch[IoFunctionControl] := @ControlUserHid;
  Driver := CreateDriver('uhid', Dispatch);
  if CreateDevice(Driver, 'uhid', DeviceKindCharacter, OwnerOnly, 0) = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('uhid');
    DebugWriteLine('could not create /dev/uhid');
    DebugEndMessage;
  end;
end;

end.
