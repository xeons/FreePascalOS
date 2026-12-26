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
  /dev/bluetooth (Abi.Bluetooth.inc has its requests): root's alone and
  one open at a time, for the Bluetooth service. Reads take the stack's
  events (Bluetooth.UserEvents); requests turn the radio on and off,
  look for devices, pair, connect, answer pairing questions and give
  the stored bonds; and for the profiles the service runs
  (PendingBluetoothAbi.inc): the HID descriptors the kernel's HID host
  uses, and the hands-free state the voice link follows.
}
unit Bluetooth.Device;

{$mode objfpc}
{$pointermath on}

interface

{ Creates /dev/bluetooth (once). }
procedure CreateBluetoothDevice;
{ The radio switch's setter (Io.RadioSwitches): a soft block powers the
  controller off and keeps it off (hci_rfkill_set_block). }
function SetBluetoothRadioBlocked(Context: Pointer; Blocked: Boolean): LongInt;

implementation

uses
  Abi.SystemCalls,
  PendingBluetoothAbi,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Mutex,
  Kernel.Clock,
  Io.Manager,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.ControllerSetup,
  Bluetooth.Devices,
  Bluetooth.Connections,
  Bluetooth.Discovery,
  Bluetooth.Pairing,
  Bluetooth.Profiles,
  Bluetooth.ProfileDrivers,
  Bluetooth.HandsFree,
  Bluetooth.UserEvents,
  Debug.Output;

const
  OwnerOnly = $180;
  { How long turning off waits for the links to go. }
  PowerOffWaitMilliseconds = 2000;

var
  Created: Boolean;
  IsOpen: Boolean;

function OpenBluetooth(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  if IsOpen then
    Exit(ErrorBusy);
  IsOpen := True;
  ClearBluetoothEvents;
  { The reader starts with the state and every device paired. }
  PostBluetoothStateEvent;
  Request.OpenFile^.ReadyEvent := @BluetoothEventsReady;
  Result := ErrorNone;
end;

function CloseBluetooth(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Request.OpenFile^.ReadyEvent := nil;
  IsOpen := False;
  Result := ErrorNone;
end;

function ReadBluetooth(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Count: LongWord;
begin
  if Request.Length < SizeOf(TAbiBluetoothEvent) then
    Exit(ErrorInvalidArgument);
  Count := TakeBluetoothEvents(PAbiBluetoothEvent(Request.Buffer), Request.Length div SizeOf(TAbiBluetoothEvent));
  if Count = 0 then
    Exit(ErrorWouldBlock);
  Request.Information := Int64(Count) * SizeOf(TAbiBluetoothEvent);
  Result := ErrorNone;
end;

procedure CopyText(var Target: array of Char; Source: PChar);
var
  Index: Integer;
begin
  Index := 0;
  while (Index < High(Target)) and (Source[Index] <> #0) do
  begin
    Target[Index] := Source[Index];
    Inc(Index);
  end;
  Target[Index] := #0;
end;

function GetState(var Request: TIoRequest): LongInt;
var
  State: PAbiBluetoothState;
  Controller: PBluetoothController;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiBluetoothState)) then
    Exit(ErrorInvalidArgument);
  State := PAbiBluetoothState(Request.Buffer);
  ZeroMemory(@State^, SizeOf(TAbiBluetoothState));
  Controller := BluetoothController;
  Result := ErrorNone;
  if (Controller = nil) or Controller^.Gone then
    Exit;
  State^.Present := 1;
  State^.Powered := Ord(Controller^.Powered);
  State^.Scanning := Ord(IsScanning);
  State^.Discoverable := Ord(Controller^.Discoverable);
  State^.Setup := Controller^.Setup;
  Move(Controller^.Address[0], State^.Address[0], 6);
  State^.HciVersion := Controller^.HciVersion;
  State^.Manufacturer := Controller^.Manufacturer;
  State^.LmpSubversion := Controller^.LmpSubversion;
  CopyText(State^.Name, LocalName);
  CopyText(State^.Adapter, @Controller^.Adapter[0]);
  CopyText(State^.Firmware, @Controller^.Firmware[0]);
  CopyText(State^.Message, @Controller^.Message[0]);
end;

function ListDevices(var Request: TIoRequest): LongInt;
var
  List: PAbiBluetoothDeviceList;
  Index: Integer;
  Device: PKnownDevice;
  Entry: PAbiBluetoothDevice;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiBluetoothDeviceList)) then
    Exit(ErrorInvalidArgument);
  List := PAbiBluetoothDeviceList(Request.Buffer);
  ZeroMemory(@List^, SizeOf(TAbiBluetoothDeviceList));
  for Index := 0 to MaximumKnownDevices - 1 do
  begin
    Device := @KnownDevices[Index];
    if not Device^.InUse or (List^.Count >= BluetoothMaximumDevices) then
      Continue;
    if not IsPaired(Device) and ((Device^.Flags and (BluetoothDeviceFound or BluetoothDeviceConnected)) = 0) then
      Continue;
    Entry := @List^.Devices[List^.Count];
    Move(Device^.Address[0], Entry^.Address[0], 6);
    Entry^.AddressType := Device^.AddressType;
    Entry^.Flags := Device^.Flags;
    if IsPaired(Device) then
      Entry^.Flags := Entry^.Flags or BluetoothDevicePaired;
    Entry^.ClassOfDevice := Device^.ClassOfDevice;
    Entry^.Appearance := Device^.Appearance;
    Entry^.Rssi := Device^.Rssi;
    Move(Device^.Name[0], Entry^.Name[0], BluetoothNameLength);
    Inc(List^.Count);
  end;
  Result := ErrorNone;
end;

{ hci_update_scan_sync: only when powered, and only if it changes. }
procedure SetScanEnable(Controller: PBluetoothController);
var
  Value: Byte;
begin
  if not Controller^.Powered then
    Exit;
  Controller^.Init.Discoverable := Controller^.Discoverable;
  WriteScanEnableParameters(Controller^.Discoverable, Controller^.Init.Connectable, Value);
  if (Controller^.Init.PageScan = ((Value and 2) <> 0)) and (Controller^.Init.InquiryScan = ((Value and 1) <> 0)) then
    Exit;
  Controller^.Init.PageScan := (Value and 2) <> 0;
  Controller^.Init.InquiryScan := (Value and 1) <> 0;
  QueueCommand(OpWriteScanEnable, @Value, 1);
end;

{ As Linux's Set Powered: off disconnects every link (remote power off),
  stops scanning and closes the controller (the vendor's shutdown);
  on opens it again (the standard initialization, then what powering
  on writes). The controller's thread does the closing and opening. }
function SetPower(Controller: PBluetoothController; On: Boolean): LongInt;
var
  Index: Integer;
begin
  Result := ErrorNone;
  { rfkill: powering on a blocked controller is refused (-ERFKILL). }
  if On and Controller^.RadioBlocked then
    Exit(ErrorNotPermitted);
  if Controller^.Powered = On then
    Exit;
  if not On then
  begin
    StopScan;
    Controller^.Discoverable := False;
    for Index := 0 to MaximumConnections - 1 do
      if Connections[Index].InUse then
        DisconnectLink(@Connections[Index], HciRemotePowerOff);
    Controller^.Powered := False;
    Controller^.CloseDeadline := UptimeMilliseconds + PowerOffWaitMilliseconds;
    Controller^.NeedsOpen := False;
    Controller^.NeedsClose := True;
  end
  else
  begin
    Controller^.NeedsClose := False;
    Controller^.NeedsOpen := True;
  end;
  WakeController(Controller);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  if On then
    DebugWriteLine('turning on')
  else
    DebugWriteLine('turning off');
  DebugEndMessage;
  PostBluetoothStateEvent;
end;

function SetBluetoothRadioBlocked(Context: Pointer; Blocked: Boolean): LongInt;
var
  Controller: PBluetoothController;
begin
  Controller := PBluetoothController(Context);
  if (Controller = nil) or Controller^.Gone then
    Exit(ErrorNotFound);
  AcquireMutex(Controller^.Lock);
  Controller^.RadioBlocked := Blocked;
  Result := ErrorNone;
  if Controller^.Setup = BluetoothSetupReady then
    Result := SetPower(Controller, not Blocked);
  ReleaseMutex(Controller^.Lock);
end;

function DeviceOfRequest(var Request: TIoRequest): PKnownDevice;
var
  Address: TBluetoothAddress;
  Target: PAbiBluetoothAddressRequest;
begin
  Result := nil;
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiBluetoothAddressRequest)) then
    Exit;
  Target := PAbiBluetoothAddressRequest(Request.Buffer);
  Move(Target^.Address[0], Address[0], 6);
  Result := FindKnownDevice(Address, Target^.AddressType);
end;

function HandleDeviceRequest(Controller: PBluetoothController; var Request: TIoRequest): LongInt;
var
  Device: PKnownDevice;
  Connection: PConnection;
begin
  Device := DeviceOfRequest(Request);
  if Device = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
  Connection := ConnectionForDevice(Device);
  case Request.ControlCode of
    ControlBluetoothPair, ControlBluetoothConnect:
      begin
        if not Controller^.Powered then
          Exit(ErrorBusy);
        if not ConnectDevice(Device, Request.ControlCode = ControlBluetoothPair) then
          Result := ErrorBusy;
      end;
    ControlBluetoothDisconnect:
      if Connection <> nil then
        DisconnectLink(Connection, HciRemoteUserTerminated);
    ControlBluetoothRemove:
      begin
        if Connection <> nil then
          DisconnectLink(Connection, HciRemoteUserTerminated);
        ForgetQuestionsFor(Device^.Address);
        ForgetDevice(Device);
      end;
  end;
end;

{ ControlBluetoothLoadHidDescriptor: kept with the device (the service
  gives it with the bonds) for the HID host. }
function LoadHidDescriptor(var Request: TIoRequest): LongInt;
var
  Descriptor: PAbiBluetoothHidDescriptor;
  Address: TBluetoothAddress;
  Device: PKnownDevice;
  Copy: PByte;
  Connection: PConnection;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiBluetoothHidDescriptor)) then
    Exit(ErrorInvalidArgument);
  Descriptor := PAbiBluetoothHidDescriptor(Request.Buffer);
  if (Descriptor^.Length = 0) or (Descriptor^.Length > BluetoothHidDescriptorMaximum) then
    Exit(ErrorInvalidArgument);
  Move(Descriptor^.Address[0], Address[0], 6);
  Device := FindOrAddKnownDevice(Address, Descriptor^.AddressType);
  if Device = nil then
    Exit(ErrorNoSpace);
  Copy := AllocateKernelMemory(Descriptor^.Length);
  if Copy = nil then
    Exit(ErrorOutOfMemory);
  CopyMemory(Copy, @Descriptor^.Data[0], Descriptor^.Length);
  if Device^.HidDescriptor <> nil then
    FreeKernelMemory(Device^.HidDescriptor);
  Device^.HidDescriptor := Copy;
  Device^.HidDescriptorLength := Descriptor^.Length;
  Device^.Flags := Device^.Flags or BluetoothDeviceIsHid;
  Connection := ConnectionForDevice(Device);
  if (Connection <> nil) and Assigned(HidProfile.DescriptorLoaded) then
    HidProfile.DescriptorLoaded(Connection);
  Result := ErrorNone;
end;

function ConnectHidRequest(var Request: TIoRequest): LongInt;
var
  Device: PKnownDevice;
  Connection: PConnection;
begin
  Device := DeviceOfRequest(Request);
  if Device = nil then
    Exit(ErrorNotFound);
  Connection := ConnectionForDevice(Device);
  if (Connection = nil) or not Assigned(HidProfile.ConnectClassic) then
    Exit(ErrorNotFound);
  HidProfile.ConnectClassic(Connection);
  Result := ErrorNone;
end;

function VoiceRequest(var Request: TIoRequest): LongInt;
var
  Voice: PAbiBluetoothVoice;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiBluetoothVoice)) then
    Exit(ErrorInvalidArgument);
  Voice := PAbiBluetoothVoice(Request.Buffer);
  case Request.ControlCode of
    ControlBluetoothBindVoice:
      Result := BindVoice(Voice^);
    ControlBluetoothConnectVoice:
      Result := ConnectVoice(Voice^);
  else
    Result := DisconnectVoice(Voice^);
  end;
end;

function ControlBluetooth(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Controller: PBluetoothController;
begin
  Request.Information := 0;
  if Request.ControlCode = ControlBluetoothGetState then
  begin
    Controller := BluetoothController;
    if Controller <> nil then
      AcquireMutex(Controller^.Lock);
    Result := GetState(Request);
    if Controller <> nil then
      ReleaseMutex(Controller^.Lock);
    Exit;
  end;
  Controller := BluetoothController;
  if (Controller = nil) or Controller^.Gone then
    Exit(ErrorNotFound);
  AcquireMutex(Controller^.Lock);
  if (Controller^.Setup <> BluetoothSetupReady) and (Request.ControlCode <> ControlBluetoothLoadKey) and
     (Request.ControlCode <> ControlBluetoothListDevices) and
     (Request.ControlCode <> ControlBluetoothLoadHidDescriptor) then
  begin
    ReleaseMutex(Controller^.Lock);
    Exit(ErrorBusy);
  end;
  case Request.ControlCode of
    ControlBluetoothSetPower:
      Result := SetPower(Controller, Request.ControlArgument <> 0);
    ControlBluetoothScan:
      begin
        Result := ErrorNone;
        if not Controller^.Powered then
          Result := ErrorBusy
        else if Request.ControlArgument <> 0 then
          StartScan
        else
          StopScan;
      end;
    ControlBluetoothSetDiscoverable:
      begin
        Controller^.Discoverable := Request.ControlArgument <> 0;
        SetScanEnable(Controller);
        PostBluetoothStateEvent;
        Result := ErrorNone;
      end;
    ControlBluetoothListDevices:
      Result := ListDevices(Request);
    ControlBluetoothPair, ControlBluetoothConnect, ControlBluetoothDisconnect, ControlBluetoothRemove:
      Result := HandleDeviceRequest(Controller, Request);
    ControlBluetoothAnswer:
      if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiBluetoothAnswer)) then
        Result := ErrorInvalidArgument
      else if AnswerPairingQuestion(PAbiBluetoothAnswer(Request.Buffer)^) then
        Result := ErrorNone
      else
        Result := ErrorNotFound;
    ControlBluetoothLoadKey:
      if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiBluetoothKey)) then
        Result := ErrorInvalidArgument
      else if LoadDeviceKey(PAbiBluetoothKey(Request.Buffer)^) then
        Result := ErrorNone
      else
        Result := ErrorNoSpace;
    ControlBluetoothLoadHidDescriptor:
      Result := LoadHidDescriptor(Request);
    ControlBluetoothConnectHid:
      Result := ConnectHidRequest(Request);
    ControlBluetoothGetVoiceCodecs:
      begin
        Request.Information := VoiceCodecs;
        Result := ErrorNone;
      end;
    ControlBluetoothBindVoice, ControlBluetoothConnectVoice, ControlBluetoothDisconnectVoice:
      Result := VoiceRequest(Request);
  else
    Result := ErrorUnsupported;
  end;
  ReleaseMutex(Controller^.Lock);
end;

procedure CreateBluetoothDevice;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
begin
  if Created then
    Exit;
  Created := True;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenBluetooth;
  Dispatch[IoFunctionClose] := @CloseBluetooth;
  Dispatch[IoFunctionRead] := @ReadBluetooth;
  Dispatch[IoFunctionControl] := @ControlBluetooth;
  Driver := CreateDriver('bluetooth', Dispatch);
  if CreateDevice(Driver, 'bluetooth', DeviceKindCharacter, OwnerOnly, 0) = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWriteLine('could not create /dev/bluetooth');
    DebugEndMessage;
  end;
end;

end.
