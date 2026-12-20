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
  bluetooth: Bluetooth from the command line.

    bluetooth [status]            the adapter and the devices known
    bluetooth on | off            turn Bluetooth on or off
    bluetooth scan                look for devices (12 s), then list them
    bluetooth devices             the devices known (paired, found)
    bluetooth pair ADDRESS        pair (answers the questions here)
    bluetooth connect ADDRESS     connect a paired device
    bluetooth disconnect ADDRESS
    bluetooth remove ADDRESS      forget a paired device (administrator)
    bluetooth visible on | off    let other devices find this computer

  ADDRESS is written 8C:F8:C5:12:34:56, or the start of a device's name.
  Everything goes through the Bluetooth service (/bin/bluetoothservice).
}
program bluetooth;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Kernel,
  Sys.Time,
  Sys.BluetoothService,
  Util.Accounts,
  Util.Passwords;

const
  PairingTimeoutMilliseconds = 60000;

var
  Arguments: array of string;

procedure Fail(const Text: string);
begin
  WriteLn(StdErr, 'bluetooth: ', Text);
  Halt(1);
end;

function Ask(var Request: TBluetoothServiceRequest; out Reply: TBluetoothServiceReply): LongInt;
begin
  Result := AskBluetoothService(Request, Reply);
  if Result = ErrorNotFound then
  begin
    if Reply.State.Present = 0 then
      Fail('the Bluetooth service is not running, or there is no adapter (service start bluetooth)');
  end;
end;

function Status: TBluetoothServiceReply;
var
  Request: TBluetoothServiceRequest;
  Error: LongInt;
begin
  Request := NewBluetoothRequest(BluetoothRequestStatus);
  Error := Ask(Request, Result);
  if Error <> ErrorNone then
    Fail(ErrorMessage(Error));
end;

procedure Simple(Code, Value: LongWord);
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
  Error: LongInt;
begin
  Request := NewBluetoothRequest(Code);
  Request.Value := Value;
  Error := Ask(Request, Reply);
  if Error = ErrorBusy then
    Fail('the adapter is off or still starting');
  if Error <> ErrorNone then
    Fail(ErrorMessage(Error));
end;

procedure ListDevices(const Reply: TBluetoothServiceReply);
var
  Index: Integer;
  Device: TAbiBluetoothDevice;
  Signal: string;
begin
  if Reply.DeviceCount = 0 then
  begin
    WriteLn('No devices known. Try: bluetooth scan');
    Exit;
  end;
  for Index := 0 to Integer(Reply.DeviceCount) - 1 do
  begin
    Device := Reply.Devices[Index];
    Signal := '';
    if Device.Rssi <> 0 then
      Signal := Format(', %d dBm', [Device.Rssi]);
    if Device.AddressType = BluetoothAddressBrEdr then
      Signal := Signal + ', classic'
    else
      Signal := Signal + ', LE';
    WriteLn(Format('  %s  %-28s %s (%s%s)', [BluetoothAddressText(Device.Address), BluetoothDeviceName(Device),
      BluetoothDeviceKind(Device), BluetoothDeviceStateText(Device), Signal]));
  end;
end;

procedure ShowStatus;
var
  Reply: TBluetoothServiceReply;
begin
  Reply := Status;
  if Reply.State.Present = 0 then
  begin
    WriteLn('No Bluetooth adapter.');
    Exit;
  end;
  WriteLn('Adapter:  ', StrPas(@Reply.State.Adapter[0]));
  if Reply.State.Firmware[0] <> #0 then
    WriteLn('Firmware: ', StrPas(@Reply.State.Firmware[0]));
  WriteLn('Address:  ', BluetoothAddressText(Reply.State.Address));
  WriteLn('Name:     ', StrPas(@Reply.State.Name[0]));
  WriteLn('State:    ', BluetoothStateText(Reply.State));
  WriteLn('Devices:');
  ListDevices(Reply);
end;

{ An address, or the start of a known device's name. }
procedure FindDevice(const Text: string; out Address: TAbiBluetoothAddress; out AddressType: Byte);
var
  Reply: TBluetoothServiceReply;
  Index, Found: Integer;
begin
  Reply := Status;
  Found := -1;
  if ParseBluetoothAddress(Text, Address) then
  begin
    for Index := 0 to Integer(Reply.DeviceCount) - 1 do
      if SameAddress(Reply.Devices[Index].Address, Address) then
        Found := Index;
    if Found < 0 then
      Fail(Text + ' is not known: scan first (bluetooth scan)');
  end
  else
  begin
    for Index := 0 to Integer(Reply.DeviceCount) - 1 do
      if Pos(LowerCase(Text), LowerCase(BluetoothDeviceName(Reply.Devices[Index]))) = 1 then
      begin
        if Found >= 0 then
          Fail('more than one device is called "' + Text + '": give the address');
        Found := Index;
      end;
    if Found < 0 then
      Fail('no device called "' + Text + '"');
  end;
  Address := Reply.Devices[Found].Address;
  AddressType := Reply.Devices[Found].AddressType;
end;

function AddressRequest(Code: LongWord; const Text: string): TBluetoothServiceRequest;
begin
  Result := NewBluetoothRequest(Code);
  FindDevice(Text, Result.Address, Result.AddressType);
end;

procedure Scan;
var
  Reply: TBluetoothServiceReply;
  Deadline: QWord;
begin
  Simple(BluetoothRequestScan, 1);
  WriteLn('Looking for devices (put them in pairing mode)...');
  Deadline := UptimeMilliseconds + 14000;
  repeat
    KernelSleep(1000);
    Reply := Status;
  until (Reply.State.Scanning = 0) or (UptimeMilliseconds > Deadline);
  ListDevices(Reply);
end;

{ Answers the question the pairing asks, on the terminal. }
procedure AnswerQuestion(const Question: TBluetoothQuestion);
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
  Line: string;
  Passkey: LongInt;
begin
  Request := NewBluetoothRequest(BluetoothRequestAnswer);
  Request.Address := Question.Address;
  Request.AddressType := Question.AddressType;
  WriteLn(BluetoothQuestionText(Question));
  case Question.Kind of
    BluetoothEventConfirm:
      begin
        Write('Pair? [y/N] ');
        ReadLn(Line);
        if (Line <> '') and (UpCase(Line[1]) = 'Y') then
          Request.Accept := 1;
      end;
    BluetoothEventPasskeyRequest:
      begin
        Write('Passkey: ');
        ReadLn(Line);
        if TryStrToInt(Trim(Line), Passkey) and (Passkey >= 0) and (Passkey <= 999999) then
        begin
          Request.Accept := 1;
          Request.Value := Passkey;
        end;
      end;
    BluetoothEventPinRequest:
      begin
        Write('PIN: ');
        ReadLn(Line);
        Line := Trim(Line);
        if Line <> '' then
        begin
          Request.Accept := 1;
          SetBluetoothText(Request.Text, Line);
        end;
      end;
    BluetoothEventPasskeyDisplay:
      Exit;
  end;
  AskBluetoothService(Request, Reply);
end;

procedure Pair(const Text: string);
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
  Error: LongInt;
  Serial, Shown: LongWord;
  Deadline: QWord;
  Address: TAbiBluetoothAddress;
begin
  Request := AddressRequest(BluetoothRequestPair, Text);
  Address := Request.Address;
  Serial := Status.PairingSerial;
  Error := Ask(Request, Reply);
  if Error = ErrorBusy then
    Fail('the adapter is off or busy connecting');
  if Error <> ErrorNone then
    Fail(ErrorMessage(Error));
  WriteLn('Pairing with ', Text, '...');
  Shown := 0;
  Deadline := UptimeMilliseconds + PairingTimeoutMilliseconds;
  repeat
    KernelSleep(300);
    Reply := Status;
    if (Reply.Question.Kind <> 0) and SameAddress(Reply.Question.Address, Address) and
       ((Reply.Question.Kind <> Shown) or (Reply.Question.Kind <> BluetoothEventPasskeyDisplay)) then
    begin
      if Reply.Question.Kind = BluetoothEventPasskeyDisplay then
      begin
        if Shown <> BluetoothEventPasskeyDisplay then
          WriteLn(BluetoothQuestionText(Reply.Question));
      end
      else
        AnswerQuestion(Reply.Question);
      Shown := Reply.Question.Kind;
    end;
    if (Reply.PairingSerial <> Serial) and SameAddress(Reply.PairingAddress, Address) then
    begin
      if Reply.PairingStatus = 0 then
      begin
        WriteLn('Paired.');
        Exit;
      end;
      Fail('pairing failed: ' + BluetoothStatusText(Reply.PairingStatus));
    end;
  until UptimeMilliseconds > Deadline;
  Fail('pairing timed out');
end;

procedure DeviceCommand(Code: LongWord; const Text: string; NeedsAdministrator: Boolean);
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
  Error: LongInt;
  Typed: PChar;
begin
  Request := AddressRequest(Code, Text);
  if NeedsAdministrator and (CurrentUserId <> 0) then
  begin
    Typed := ReadPassword('Administrator password: ');
    if Typed <> nil then
      SetBluetoothText(Request.Authorization, StrPas(Typed));
    ForgetPassword(Typed);
  end;
  Error := Ask(Request, Reply);
  if Error = ErrorBusy then
    Fail('the adapter is off or busy connecting');
  if Error <> ErrorNone then
    Fail(ErrorMessage(Error));
end;

procedure Usage;
begin
  WriteLn('usage: bluetooth [status | on | off | scan | devices | visible on|off]');
  WriteLn('       bluetooth pair | connect | disconnect | remove ADDRESS-OR-NAME');
  Halt(2);
end;

function OnOff(const Text: string): LongWord;
begin
  if Text = 'on' then
    Result := 1
  else if Text = 'off' then
    Result := 0
  else
  begin
    Usage;
    Result := 0;
  end;
end;

var
  Index: Integer;
  Command: string;

begin
  Arguments := nil;
  for Index := 1 to ParamCount do
  begin
    SetLength(Arguments, Length(Arguments) + 1);
    Arguments[High(Arguments)] := ParamStr(Index);
  end;
  if Length(Arguments) = 0 then
    Command := 'status'
  else
    Command := Arguments[0];
  if (Command = 'status') then
    ShowStatus
  else if (Command = 'on') or (Command = 'off') then
    Simple(BluetoothRequestPower, OnOff(Command))
  else if Command = 'scan' then
    Scan
  else if Command = 'devices' then
    ListDevices(Status)
  else if (Command = 'visible') and (Length(Arguments) = 2) then
    Simple(BluetoothRequestDiscoverable, OnOff(Arguments[1]))
  else if Length(Arguments) = 2 then
  begin
    if Command = 'pair' then
      Pair(Arguments[1])
    else if Command = 'connect' then
      DeviceCommand(BluetoothRequestConnect, Arguments[1], False)
    else if Command = 'disconnect' then
      DeviceCommand(BluetoothRequestDisconnect, Arguments[1], False)
    else if Command = 'remove' then
      DeviceCommand(BluetoothRequestRemove, Arguments[1], True)
    else
      Usage;
  end
  else
    Usage;
end.
