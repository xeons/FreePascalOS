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
  Talking to the Bluetooth service (userland/system/bluetooth), which
  holds /dev/bluetooth: it keeps the bonds (/etc/bluetooth/devices,
  readable by root only) and gives them to the kernel, and serves the
  port "bluetooth" for the bluetooth command, the Control Panel and the
  taskbar, one TBluetoothServiceRequest answered by one
  TBluetoothServiceReply.

  Every reply carries the adapter's state, the devices (paired, found
  or connected), the question pairing asks now (a number to compare, a
  passkey to type or show, a PIN), if any, and how the last pairing
  ended; clients that show them ask often (BluetoothRequestStatus).

  Who may ask: anyone at the machine may turn Bluetooth on or off, look
  for devices, pair, connect, disconnect and answer the pairing
  questions (as with the wireless service); removing a paired device
  needs root or an administrator's password (Authorization).
}
unit Sys.BluetoothService;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls;

const
  BluetoothServicePortName = 'bluetooth';

  { TBluetoothServiceRequest.Code. }
  BluetoothRequestStatus = 1;
  { Value: 1 on, 0 off. }
  BluetoothRequestPower = 2;
  { Value: 1 look for devices (about 12 s), 0 stop. }
  BluetoothRequestScan = 3;
  { Value: 1 visible to other devices, 0 not. }
  BluetoothRequestDiscoverable = 4;
  { Address, AddressType. }
  BluetoothRequestPair = 5;
  BluetoothRequestConnect = 6;
  BluetoothRequestDisconnect = 7;
  { Needs Authorization (unless root). }
  BluetoothRequestRemove = 8;
  { The answer to Reply.Question: Accept, Value (a passkey), Text (a
    PIN). }
  BluetoothRequestAnswer = 9;

  BluetoothServiceMaximumDevices = BluetoothMaximumDevices;

  { TBluetoothQuestion.Kind is a BluetoothEvent* (Confirm,
    PasskeyDisplay, PasskeyRequest, PinRequest); 0: none. }

type
  TBluetoothServiceRequest = record
    Code: LongWord;
    Value: LongWord;
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Accept: Byte;
    Text: array[0..15] of Char;
    Authorization: array[0..127] of Char;
  end;

  TBluetoothQuestion = record
    Kind: LongWord;
    { BluetoothEventJustWorks: nothing to compare, only yes or no. }
    Flags: LongWord;
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Reserved: Byte;
    { The six digits to compare or show. }
    Value: LongWord;
    { The process that asked to pair with the device, which answers;
      0 when the device began (the taskbar answers). }
    AskedBy: QWord;
    Name: array[0..BluetoothNameLength - 1] of Char;
  end;

  TBluetoothServiceReply = record
    Error: LongInt;
    State: TAbiBluetoothState;
    Question: TBluetoothQuestion;
    { Counts up each time a pairing ends; its device and HCI status (0:
      paired). }
    PairingSerial: LongWord;
    PairingStatus: LongWord;
    PairingAddress: TAbiBluetoothAddress;
    Reserved: Word;
    DeviceCount: LongWord;
    Devices: array[0..BluetoothServiceMaximumDevices - 1] of TAbiBluetoothDevice;
  end;

function NewBluetoothRequest(Code: LongWord): TBluetoothServiceRequest;
{ Sends Request and waits for the answer: ErrorNone, the service's
  refusal, or an error reaching it (ErrorNotFound: it does not run). }
function AskBluetoothService(var Request: TBluetoothServiceRequest; out Reply: TBluetoothServiceReply): LongInt;
procedure SetBluetoothText(var Field: array of Char; const Text: string);
{ "8C:F8:C5:12:34:56" (most significant first, as people write it). }
function BluetoothAddressText(const Address: TAbiBluetoothAddress): string;
function ParseBluetoothAddress(const Text: string; out Address: TAbiBluetoothAddress): Boolean;
function SameAddress(const First, Second: TAbiBluetoothAddress): Boolean;
function BluetoothDeviceName(const Device: TAbiBluetoothDevice): string;
{ "keyboard", "mouse", "headphones", ... from the class of device or
  appearance. }
function BluetoothDeviceKind(const Device: TAbiBluetoothDevice): string;
{ "connected", "paired", "found". }
function BluetoothDeviceStateText(const Device: TAbiBluetoothDevice): string;
function BluetoothStatusText(Status: LongWord): string;
function BluetoothStateText(const State: TAbiBluetoothState): string;
{ The question in words, for a dialog or the terminal. }
function BluetoothQuestionText(const Question: TBluetoothQuestion): string;
function QuestionName(const Question: TBluetoothQuestion): string;

implementation

uses
  SysUtils,
  Sys.Errors,
  Sys.Objects;

const
  ReplyTimeoutMilliseconds = 10000;

function NewBluetoothRequest(Code: LongWord): TBluetoothServiceRequest;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Code := Code;
end;

function AskBluetoothService(var Request: TBluetoothServiceRequest; out Reply: TBluetoothServiceReply): LongInt;
var
  Channel: Int64;
  ReplyLength: QWord;
begin
  FillChar(Reply, SizeOf(Reply), 0);
  Channel := ConnectPort(BluetoothServicePortName);
  if Channel < 0 then
    Result := ErrorCodeOf(Channel)
  else
  begin
    Result := CallChannel(Channel, @Request, SizeOf(Request), @Reply, SizeOf(Reply), ReplyLength,
      ReplyTimeoutMilliseconds);
    CloseHandle(Channel);
    if (Result = ErrorNone) and (ReplyLength < SizeOf(LongInt)) then
      Result := ErrorIo
    else if Result = ErrorNone then
      Result := Reply.Error;
  end;
  FillChar(Request.Authorization, SizeOf(Request.Authorization), 0);
end;

procedure SetBluetoothText(var Field: array of Char; const Text: string);
var
  Count: Integer;
begin
  Count := Length(Text);
  if Count > High(Field) then
    Count := High(Field);
  FillChar(Field[0], Length(Field), 0);
  if Count > 0 then
    Move(Text[1], Field[0], Count);
end;

function BluetoothAddressText(const Address: TAbiBluetoothAddress): string;
begin
  Result := Format('%.2X:%.2X:%.2X:%.2X:%.2X:%.2X', [Address[5], Address[4], Address[3], Address[2], Address[1],
    Address[0]]);
end;

function ParseBluetoothAddress(const Text: string; out Address: TAbiBluetoothAddress): Boolean;
var
  Parts: TStringArray;
  Index, Value: Integer;
begin
  FillChar(Address, SizeOf(Address), 0);
  Parts := Text.Split([':', '-']);
  Result := Length(Parts) = 6;
  if not Result then
    Exit;
  for Index := 0 to 5 do
  begin
    if (Length(Parts[Index]) <> 2) or not TryStrToInt('$' + Parts[Index], Value) then
      Exit(False);
    Address[5 - Index] := Value;
  end;
end;

function SameAddress(const First, Second: TAbiBluetoothAddress): Boolean;
begin
  Result := CompareMem(@First[0], @Second[0], 6);
end;

function BluetoothDeviceName(const Device: TAbiBluetoothDevice): string;
begin
  Result := StrPas(@Device.Name[0]);
  if Result = '' then
    Result := BluetoothAddressText(Device.Address);
end;

function BluetoothDeviceKind(const Device: TAbiBluetoothDevice): string;
var
  Major, Minor: LongWord;
begin
  Result := '';
  if Device.AddressType = BluetoothAddressBrEdr then
  begin
    Major := (Device.ClassOfDevice shr 8) and $1F;
    Minor := (Device.ClassOfDevice shr 2) and $3F;
    case Major of
      $01: Result := 'computer';
      $02: Result := 'phone';
      $04:
        case Minor of
          $01, $06: Result := 'headset';
          $05: Result := 'speaker';
          $08: Result := 'car audio';
        else
          Result := 'headphones';
        end;
      $05:
        case Minor shr 4 of
          1: Result := 'keyboard';
          2: Result := 'mouse';
          3: Result := 'keyboard and mouse';
        else
          if (Minor and $0F) in [1, 2] then
            Result := 'game controller'
          else
            Result := 'input device';
        end;
    end;
  end
  else
    case Device.Appearance shr 6 of
      $0F:
        case Device.Appearance and $3F of
          1: Result := 'keyboard';
          2: Result := 'mouse';
          3, 4: Result := 'game controller';
          5: Result := 'tablet';
        else
          Result := 'input device';
        end;
      $01: Result := 'phone';
      $02: Result := 'computer';
      $25: Result := 'headphones';
    end;
  if Result = '' then
  begin
    if (Device.Flags and BluetoothDeviceIsHid) <> 0 then
      Result := 'input device'
    else if (Device.Flags and BluetoothDeviceIsAudio) <> 0 then
      Result := 'audio device'
    else
      Result := 'device';
  end;
end;

function BluetoothDeviceStateText(const Device: TAbiBluetoothDevice): string;
begin
  if (Device.Flags and BluetoothDeviceConnected) <> 0 then
  begin
    Result := 'connected';
    if (Device.Flags and BluetoothDeviceAudioActive) <> 0 then
      Result := 'connected, playing audio'
    else if (Device.Flags and BluetoothDeviceHidActive) <> 0 then
      Result := 'connected, in use';
  end
  else if (Device.Flags and BluetoothDevicePaired) <> 0 then
    Result := 'paired'
  else
    Result := 'found';
end;

function BluetoothStatusText(Status: LongWord): string;
begin
  case Status of
    $00: Result := 'done';
    $04: Result := 'the device did not answer (is it on and in pairing mode?)';
    $05: Result := 'authentication failed (the numbers or PIN did not match)';
    $06: Result := 'the device forgot the pairing: pair again';
    $08: Result := 'the connection timed out';
    $0E, $0F: Result := 'the device refused';
    $13, $16: Result := 'the connection was closed';
    $18: Result := 'pairing is not allowed';
    $3E: Result := 'the connection could not be made';
  else
    Result := Format('error %.2Xh', [Status]);
  end;
end;

function BluetoothStateText(const State: TAbiBluetoothState): string;
begin
  if State.Present = 0 then
    Exit('no Bluetooth adapter');
  case State.Setup of
    { Being set up (the firmware, then the controller's
      initialization): the kernel's text says which part. }
    BluetoothSetupFirmware:
      if State.Message[0] = #0 then
        Exit('starting')
      else
        Exit(StrPas(@State.Message[0]));
    BluetoothSetupFailed: Exit('not working: ' + StrPas(@State.Message[0]));
    BluetoothSetupNone: Exit('not ready');
  end;
  if State.Powered = 0 then
    Result := 'off'
  else if State.Scanning <> 0 then
    Result := 'on, looking for devices'
  else
    Result := 'on';
  if (State.Powered <> 0) and (State.Discoverable <> 0) then
    Result := Result + ', visible to other devices';
end;

function QuestionName(const Question: TBluetoothQuestion): string;
begin
  Result := StrPas(@Question.Name[0]);
  if Result = '' then
    Result := BluetoothAddressText(Question.Address);
end;

function BluetoothQuestionText(const Question: TBluetoothQuestion): string;
begin
  case Question.Kind of
    BluetoothEventConfirm:
      if (Question.Flags and BluetoothEventJustWorks) <> 0 then
        Result := Format('Pair with %s?', [QuestionName(Question)])
      else
        Result := Format('Does %s show %.6d? Pair if the numbers match.', [QuestionName(Question), Question.Value]);
    BluetoothEventPasskeyDisplay:
      Result := Format('Type %.6d on %s, then press Enter on it.', [Question.Value, QuestionName(Question)]);
    BluetoothEventPasskeyRequest:
      Result := Format('Type the six-digit passkey %s shows.', [QuestionName(Question)]);
    BluetoothEventPinRequest:
      Result := Format('Type the PIN of %s (often 0000).', [QuestionName(Question)]);
  else
    Result := '';
  end;
end;

end.
