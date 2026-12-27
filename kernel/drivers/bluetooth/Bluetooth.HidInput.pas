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
  A Bluetooth HID device's reports into the same input stack USB HID
  devices feed: the report descriptor (from SDP for a BR/EDR device,
  the Report Map characteristic for an LE one) is parsed as the USB HID
  driver parses it (Drivers.HidReports, Drivers.HidControlReports), and
  each input report goes by its id to a keyboard, a pointer, control
  keys (volume, media) or, for a descriptor that is a game controller's
  and nothing else, to /dev/gamepads (Drivers.GamepadHosts, bus
  Bluetooth). Keyboard lights and a controller's rumble go back as
  output reports through the transport's Send routine (the HID control
  or interrupt channel, or the GATT Report characteristic).

  Reports come with their id first when the descriptor uses ids, as on
  USB. Called under the stack's lock, at passive level.
}
unit Bluetooth.HidInput;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HidReports,
  Drivers.HidControlReports,
  Drivers.UsbKeyboard,
  Drivers.UsbPointer,
  Drivers.UsbControlKeys,
  Drivers.GamepadHosts;

const
  HidReportInput = 1;
  HidReportOutput = 2;
  HidReportFeature = 3;

type
  { Sends a report (its id first when the descriptor uses ids) of type
    HidReport*. }
  TBluetoothHidSend = function(Context: Pointer; ReportType: Byte; Data: PByte; Length: LongWord): Boolean;

  PBluetoothHidInput = ^TBluetoothHidInput;
  TBluetoothHidInput = record
    Active: Boolean;
    Description: THidDescription;
    Controls: THidControlLayout;
    Keyboard: PUsbKeyboard;
    Pointer: PUsbPointer;
    ControlKeys: PUsbControlKeys;
    Lights: THidLightsLayout;
    { The game controller's host (allocated once, kept: the gamepad
      thread may still look at it after it stopped). }
    Gamepad: PGamepadHost;
    IsGamepad: Boolean;
    Send: TBluetoothHidSend;
    SendContext: Pointer;
    ReportsTaken: QWord;
  end;

{ Starts the device's consumers from its report descriptor; False if
  the descriptor is of no use (nothing parsed). Name for a game
  controller. }
function StartBluetoothHidInput(Input: PBluetoothHidInput; Descriptor: PByte; Length: LongWord;
  Vendor, Product, Version: Word; Name: PChar; Send: TBluetoothHidSend; Context: Pointer): Boolean;
procedure HandleBluetoothHidReport(Input: PBluetoothHidInput; Data: PByte; Length: LongWord);
{ The device went: held keys and buttons are let go. }
procedure StopBluetoothHidInput(Input: PBluetoothHidInput);
{ What the log says it became ("keyboard, pointer"). }
procedure WriteBluetoothHidUse(Input: PBluetoothHidInput);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Drivers.GamepadMessages,
  Drivers.GamepadProtocols,
  Debug.Output;

const
  MaximumLightsReport = 64;

function SendLights(Context: Pointer; Lights: Byte): Boolean;
var
  Input: PBluetoothHidInput;
  Report: array[0..MaximumLightsReport - 1] of Byte;
  Length: LongWord;
begin
  Input := PBluetoothHidInput(Context);
  Result := False;
  if not Input^.Active or not Assigned(Input^.Send) then
    Exit;
  Length := BuildLightsReport(Input^.Lights, Lights, @Report[0], SizeOf(Report));
  if Length > 0 then
    Result := Input^.Send(Input^.SendContext, HidReportOutput, @Report[0], Length);
end;

function SendGamepadMessage(Host: PGamepadHost; const Message: TGamepadMessage): Boolean;
var
  Input: PBluetoothHidInput;
begin
  Input := PBluetoothHidInput(Host^.Transport);
  Result := False;
  if not Input^.Active or not Assigned(Input^.Send) then
    Exit;
  case Message.Transport of
    GamepadSendInterrupt, GamepadSendOutputReport:
      Result := Input^.Send(Input^.SendContext, HidReportOutput, @Message.Data[0], Message.Length);
    GamepadSendFeatureReport:
      Result := Input^.Send(Input^.SendContext, HidReportFeature, @Message.Data[0], Message.Length);
  else
    { Asking for a feature report: nothing to ask over this transport. }
    Result := True;
  end;
end;

function StartGamepad(Input: PBluetoothHidInput; Descriptor: PByte; Length: LongWord; Vendor, Product,
  Version: Word; Name: PChar): Boolean;
var
  Device: TGamepadDevice;
begin
  Result := False;
  if not StartGamepadDevice(Device, GamepadProtocolHid, GamepadBusBluetooth, Vendor, Product, Version, Name,
    Descriptor, Length) then
    Exit;
  if Input^.Gamepad = nil then
    Input^.Gamepad := PGamepadHost(AllocateZeroedKernelMemory(SizeOf(TGamepadHost)))
  else if not HostIsIdle(Input^.Gamepad) then
    Exit;
  if Input^.Gamepad = nil then
    Exit;
  Result := StartGamepadHost(Input^.Gamepad, Device, @SendGamepadMessage, Input);
end;

function StartBluetoothHidInput(Input: PBluetoothHidInput; Descriptor: PByte; Length: LongWord;
  Vendor, Product, Version: Word; Name: PChar; Send: TBluetoothHidSend; Context: Pointer): Boolean;
var
  Parsed: Boolean;
begin
  Input^.Keyboard := nil;
  Input^.Pointer := nil;
  Input^.ControlKeys := nil;
  Input^.IsGamepad := False;
  Input^.Send := Send;
  Input^.SendContext := Context;
  ZeroMemory(@Input^.Description, SizeOf(Input^.Description));
  ZeroMemory(@Input^.Controls, SizeOf(Input^.Controls));
  Parsed := ParseHidDescription(Descriptor, Length, Input^.Description);
  ParseHidControls(Descriptor, Length, Input^.Controls);
  Input^.Active := True;
  if Parsed and Input^.Description.HasKeyboard then
    Input^.Keyboard := CreateUsbKeyboard;
  if Parsed and Input^.Description.HasPointer then
    Input^.Pointer := CreateUsbPointer(Input^.Description.PointerLayout);
  if Input^.Controls.FieldCount > 0 then
    Input^.ControlKeys := CreateUsbControlKeys(Input^.Controls);
  if (Input^.Keyboard = nil) and (Input^.Pointer = nil) then
    Input^.IsGamepad := StartGamepad(Input, Descriptor, Length, Vendor, Product, Version, Name);
  if (Input^.Keyboard <> nil) and Input^.Description.HasLights then
  begin
    Input^.Lights := Input^.Description.LightsLayout;
    SetUsbKeyboardLightsRoutine(Input^.Keyboard, @SendLights, Input);
  end;
  Result := (Input^.Keyboard <> nil) or (Input^.Pointer <> nil) or (Input^.ControlKeys <> nil) or Input^.IsGamepad;
  if not Result then
    Input^.Active := False;
end;

procedure HandleBluetoothHidReport(Input: PBluetoothHidInput; Data: PByte; Length: LongWord);
var
  Targets: THidReportTargets;
  Boot: TBootKeyboardReport;
begin
  if not Input^.Active or (Length = 0) then
    Exit;
  Inc(Input^.ReportsTaken);
  if Input^.IsGamepad then
  begin
    TakeHostReport(Input^.Gamepad, Data, Length);
    Exit;
  end;
  Targets := HidReportTargets(Input^.Description, Data, Length);
  if (HidTargetKeyboard in Targets) and (Input^.Keyboard <> nil) and
     ReadKeyboardAsBoot(Input^.Description.KeyboardLayout, Data, Length, Boot) then
    HandleUsbKeyboardReport(Input^.Keyboard, Boot);
  if (HidTargetPointer in Targets) and (Input^.Pointer <> nil) then
    HandleUsbPointerReport(Input^.Pointer, Data, Length);
  if Input^.ControlKeys <> nil then
    HandleUsbControlReport(Input^.ControlKeys, Data, Length);
end;

procedure StopBluetoothHidInput(Input: PBluetoothHidInput);
begin
  if not Input^.Active then
    Exit;
  Input^.Active := False;
  if Input^.Keyboard <> nil then
    StopUsbKeyboard(Input^.Keyboard);
  if Input^.Pointer <> nil then
    StopUsbPointer(Input^.Pointer);
  if Input^.ControlKeys <> nil then
    StopUsbControlKeys(Input^.ControlKeys);
  if Input^.IsGamepad then
    StopGamepadHost(Input^.Gamepad);
  Input^.Keyboard := nil;
  Input^.Pointer := nil;
  Input^.ControlKeys := nil;
  Input^.IsGamepad := False;
end;

procedure WriteBluetoothHidUse(Input: PBluetoothHidInput);
var
  Any: Boolean;
begin
  Any := False;
  if Input^.Keyboard <> nil then
  begin
    DebugWrite('keyboard');
    Any := True;
  end;
  if Input^.Pointer <> nil then
  begin
    if Any then
      DebugWrite(', ');
    DebugWrite('pointer');
    Any := True;
  end;
  if Input^.ControlKeys <> nil then
  begin
    if Any then
      DebugWrite(', ');
    DebugWrite('control keys');
    Any := True;
  end;
  if Input^.IsGamepad then
  begin
    if Any then
      DebugWrite(', ');
    DebugWrite('game controller');
    Any := True;
  end;
  if not Any then
    DebugWrite('nothing usable');
end;

end.
