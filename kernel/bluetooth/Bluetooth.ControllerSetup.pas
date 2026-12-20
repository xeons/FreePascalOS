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
  The standard part of bringing a controller up, after the vendor's
  (firmware): reset, read what it is and what it has, and set it the way
  the stack works.

    Reset; Read Local Version, Features, Supported Commands, BD_ADDR;
    Read Buffer Size and LE Read Buffer Size (ACL flow control);
    Set Event Mask (and the LE one); Secure Simple Pairing on, inquiry
    results with RSSI and extended data, LE host support, Secure
    Connections on BR/EDR; class of device "computer, laptop", the
    local name, role switch and sniff allowed by default; page scan on
    (bonded devices may connect), inquiry scan off (not discoverable).

  The log line when it is done:

    [bluetooth] ready: address 8C:F8:C5:xx:xx:xx, Bluetooth 5.3 (HCI 0Ch), Intel (2), ACL 1021x4, LE 251x6
}
unit Bluetooth.ControllerSetup;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Controller;

const
  LocalName = 'FreePascalOS';

{ False (Message says why) if a command the stack needs failed. }
function InitializeController(Controller: PBluetoothController): Boolean;
{ Page scan, and inquiry scan too when discoverable. }
procedure WriteScanEnableParameters(Discoverable, Connectable: Boolean; out Value: Byte);

implementation

uses
  Runtime.Memory,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  Debug.Output;

const
  SetupTimeout = 3000;
  ClassComputerLaptop = $00010C;

function Run(Controller: PBluetoothController; Opcode: Word; Parameters: PByte; Length: LongWord;
  Reply: PByte; Capacity: LongWord; out ReplyLength: LongWord): Boolean;
var
  Status: Byte;
begin
  Status := RunControllerCommand(Controller, Opcode, Parameters, Length, Reply, Capacity, ReplyLength, SetupTimeout);
  Result := (Status = HciSuccess) and (ReplyLength > 0);
  if not Result then
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWrite('command ');
    DebugWriteHex(Opcode, 4);
    if ReplyLength = 0 then
      DebugWriteLine(' was not answered')
    else
    begin
      DebugWrite(' failed, status ');
      DebugWriteHex(Status, 2);
      DebugWriteLine('');
    end;
    DebugEndMessage;
  end;
end;

{ A command whose failure the stack can live with. }
procedure TryCommand(Controller: PBluetoothController; Opcode: Word; Parameters: PByte; Length: LongWord);
var
  Reply: array[0..15] of Byte;
  ReplyLength: LongWord;
begin
  Run(Controller, Opcode, Parameters, Length, @Reply[0], SizeOf(Reply), ReplyLength);
end;

procedure WriteScanEnableParameters(Discoverable, Connectable: Boolean; out Value: Byte);
begin
  Value := 0;
  if Connectable then
    Value := Value or 2;
  if Discoverable then
    Value := Value or 1;
end;

procedure WriteReady(Controller: PBluetoothController);
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('ready: address ');
  for Index := 5 downto 0 do
  begin
    DebugWriteHex(Controller^.Address[Index], 2);
    if Index > 0 then
      DebugWrite(':');
  end;
  DebugWrite(', HCI version ');
  DebugWriteHex(Controller^.HciVersion, 2);
  DebugWrite('h, manufacturer ');
  DebugWriteDecimal(Controller^.Manufacturer);
  DebugWrite(', subversion ');
  DebugWriteHex(Controller^.LmpSubversion, 4);
  DebugWrite(', ACL ');
  DebugWriteDecimal(Controller^.AclMaximumLength);
  DebugWrite('x');
  DebugWriteDecimal(Controller^.AclTotal);
  if Controller^.SharedLeBuffers then
    DebugWriteLine(', LE shares them')
  else
  begin
    DebugWrite(', LE ');
    DebugWriteDecimal(Controller^.LeMaximumLength);
    DebugWrite('x');
    DebugWriteDecimal(Controller^.LeTotal);
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

function InitializeController(Controller: PBluetoothController): Boolean;
var
  Reply: array[0..255] of Byte;
  ReplyLength: LongWord;
  Parameters: array[0..247] of Byte;
  Name: PChar;
  Index: Integer;
begin
  Result := False;
  if not Run(Controller, OpReset, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) then
  begin
    SetControllerText(Controller^.Message, 'the controller did not answer Reset');
    Exit;
  end;
  if Run(Controller, OpReadLocalVersion, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) and (ReplyLength >= 9) then
  begin
    Controller^.HciVersion := Reply[1];
    Controller^.HciRevision := ReadWordAt(@Reply[2]);
    Controller^.LmpVersion := Reply[4];
    Controller^.Manufacturer := ReadWordAt(@Reply[5]);
    Controller^.LmpSubversion := ReadWordAt(@Reply[7]);
  end;
  if Run(Controller, OpReadLocalFeatures, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) and (ReplyLength >= 9) then
    Move(Reply[1], Controller^.Features[0], 8);
  if Run(Controller, OpReadLocalCommands, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) and (ReplyLength >= 65) then
    Move(Reply[1], Controller^.Commands64[0], 64);
  if not Run(Controller, OpReadBdAddr, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) or (ReplyLength < 7) then
  begin
    SetControllerText(Controller^.Message, 'the controller has no address');
    Exit;
  end;
  Move(Reply[1], Controller^.Address[0], 6);
  if not Run(Controller, OpReadBufferSize, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) or (ReplyLength < 8) then
  begin
    SetControllerText(Controller^.Message, 'the controller did not give its buffer sizes');
    Exit;
  end;
  Controller^.AclMaximumLength := ReadWordAt(@Reply[1]);
  Controller^.AclTotal := ReadWordAt(@Reply[4]);
  Controller^.AclCredits := Controller^.AclTotal;
  Controller^.SharedLeBuffers := True;
  if Run(Controller, OpLeReadBufferSize, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) and (ReplyLength >= 4) and
     (ReadWordAt(@Reply[1]) > 0) and (Reply[3] > 0) then
  begin
    Controller^.SharedLeBuffers := False;
    Controller^.LeMaximumLength := ReadWordAt(@Reply[1]);
    Controller^.LeTotal := Reply[3];
    Controller^.LeCredits := Controller^.LeTotal;
  end;
  ZeroMemory(@Controller^.InFlight, SizeOf(Controller^.InFlight));
  { Every BR/EDR event the stack handles, and LE meta events. }
  WriteLongWordAt(@Parameters[0], $FFFBFFFF);
  WriteLongWordAt(@Parameters[4], $3DBFF807);
  TryCommand(Controller, OpSetEventMask, @Parameters[0], 8);
  { LE: connection complete, advertising report, connection update,
    remote features, long term key request, parameter request, the
    P-256 key and DHKey, enhanced connection complete. }
  ZeroMemory(@Parameters[0], 8);
  Parameters[0] := $FF;
  Parameters[1] := $01;
  TryCommand(Controller, OpLeSetEventMask, @Parameters[0], 8);
  Parameters[0] := 1;
  TryCommand(Controller, OpWriteSimplePairingMode, @Parameters[0], 1);
  Parameters[0] := 2;
  TryCommand(Controller, OpWriteInquiryMode, @Parameters[0], 1);
  Parameters[0] := 1;
  Parameters[1] := 0;
  TryCommand(Controller, OpWriteLeHostSupported, @Parameters[0], 2);
  Parameters[0] := 1;
  TryCommand(Controller, OpWriteSecureConnectionsHostSupport, @Parameters[0], 1);
  Parameters[0] := ClassComputerLaptop and $FF;
  Parameters[1] := (ClassComputerLaptop shr 8) and $FF;
  Parameters[2] := (ClassComputerLaptop shr 16) and $FF;
  TryCommand(Controller, OpWriteClassOfDevice, @Parameters[0], 3);
  ZeroMemory(@Parameters, SizeOf(Parameters));
  Name := LocalName;
  Index := 0;
  while Name[Index] <> #0 do
  begin
    Parameters[Index] := Byte(Name[Index]);
    Inc(Index);
  end;
  TryCommand(Controller, OpWriteLocalName, @Parameters[0], 248);
  { Role switch and sniff mode. }
  WriteWordAt(@Parameters[0], $0005);
  TryCommand(Controller, OpWriteDefaultLinkPolicy, @Parameters[0], 2);
  { Page timeout 5.12 s. }
  WriteWordAt(@Parameters[0], $2000);
  TryCommand(Controller, OpWritePageTimeout, @Parameters[0], 2);
  WriteScanEnableParameters(False, True, Parameters[0]);
  TryCommand(Controller, OpWriteScanEnable, @Parameters[0], 1);
  Controller^.Powered := True;
  Controller^.Discoverable := False;
  WriteReady(Controller);
  Result := True;
end;

end.
