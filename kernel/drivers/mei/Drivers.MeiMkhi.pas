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
  The MEI bus's rescan and the MKHI fixup (Linux 7.3.7's bus.c and
  bus-fixup.c): every firmware client the enumeration found is looked
  at once; the fixed address MKHI client (55213584-9a29-4916-badf-
  0fb7ed682aeb) is connected to ask the firmware's version
  (GEN_GET_FW_VERSION) and to tell it the OS (FWCAPS
  SET_OS_VER_APP_RULE, an internal message), then disconnected. No
  client drivers bind on the bus here (the other fixups only decide
  which would), so the rescan does nothing else.
}
unit Drivers.MeiMkhi;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

const
  MkhiFixUuid: TMeiUuid = ($84, $35, $21, $55, $29, $9A, $16, $49, $BA, $DF, $0F, $B7, $ED, $68, $2A, $EB);
  MkhiGeneralGroup = $FF;
  MkhiGetFirmwareVersion = $02;
  MkhiCapabilitiesGroup = $03;
  MkhiSetOsVersionRule = 6;
  MkhiFeaturePtt = $10;
  MkhiOsTypeLinux = 2;
  MkhiSendMilliseconds = 4000;
  { The header and three version blocks. }
  MkhiVersionAnswerBytes = 4 + 8 * MeiFirmwareVersionBlocks;
  MkhiOsVersionBytes = 4 + 5 + 8;

{ The request: 4 bytes. }
procedure MkhiVersionRequest(out Request: array of Byte);
{ The answer's blocks into Device (Received bytes of Answer); False
  when not even one block came. }
function MkhiDecodeVersion(Device: PMeiDevice; Answer: PByte; Received: LongInt): Boolean;
procedure MkhiOsVersionRequest(out Request: array of Byte);

{ __mei_cl_recv for a blocking caller: the bytes read, or an error. }
function MeiReceive(Client: PMeiHostClient; Buffer: PByte; Length: LongWord; TimeoutMilliseconds: LongWord): LongInt;
{ mei_cl_bus_rescan's fixups; Client is a scratch host client. Takes
  the device lock. }
procedure MeiRescanBus(Device: PMeiDevice; Client: PMeiHostClient);

implementation

uses
  Runtime.Memory,
  Drivers.MeiClients,
  Drivers.MeiTransfers;

procedure MkhiVersionRequest(out Request: array of Byte);
begin
  ZeroMemory(@Request[0], 4);
  Request[0] := MkhiGeneralGroup;
  Request[1] := MkhiGetFirmwareVersion;
end;

procedure MkhiOsVersionRequest(out Request: array of Byte);
begin
  ZeroMemory(@Request[0], MkhiOsVersionBytes);
  Request[0] := MkhiCapabilitiesGroup;
  Request[1] := MkhiSetOsVersionRule;
  { struct mkhi_fwcaps: rule type 0, the feature, the length of what
    follows (struct mei_os_ver: build, reserved, os_type, major,
    minor, reserved). }
  Request[6] := MkhiFeaturePtt;
  Request[8] := 8;
  Request[13] := MkhiOsTypeLinux;
end;

function MkhiDecodeVersion(Device: PMeiDevice; Answer: PByte; Received: LongInt): Boolean;
var
  Index: Integer;
  Block: PByte;
begin
  if (Received < 0) or (Received < 4 + 8) then
    Exit(False);
  ZeroMemory(@Device^.FirmwareVersions, SizeOf(Device^.FirmwareVersions));
  Device^.FirmwareVersionCount := 0;
  for Index := 0 to MeiFirmwareVersionBlocks - 1 do
  begin
    if Received < 4 + 8 * (Index + 1) then
      Break;
    Block := Answer + 4 + 8 * Index;
    with Device^.FirmwareVersions[Index] do
    begin
      Minor := Block[0] or (Word(Block[1]) shl 8);
      Major := Block[2];
      Platform := Block[3];
      BuildNumber := Block[4] or (Word(Block[5]) shl 8);
      Hotfix := Block[6] or (Word(Block[7]) shl 8);
    end;
    Device^.FirmwareVersionCount := Index + 1;
  end;
  Device^.FirmwareVersionReceived := True;
  Result := True;
end;

function ReadArrived(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := PMeiHostClient(Context)^.ReadCompleted or not MeiClientIsConnected(PMeiHostClient(Context));
end;

function MeiReceive(Client: PMeiHostClient; Buffer: PByte; Length: LongWord; TimeoutMilliseconds: LongWord): LongInt;
var
  Device: PMeiDevice;
begin
  Device := Client^.Device;
  if not (Device^.State in [MeiStateEnabled, MeiStatePoweringDown]) then
    Exit(MeiErrorNoDevice);
  if not Client^.ReadCompleted then
  begin
    Result := MeiStartRead(Client);
    if (Result <> 0) and (Result <> MeiErrorBusy) then
      Exit;
    if not MeiWaitUntil(Device, @ReadArrived, Client, TimeoutMilliseconds) then
      Exit(MeiErrorTimerExpired);
    if not MeiClientIsConnected(Client) then
      Exit(MeiErrorNoDevice);
    if not Client^.ReadCompleted then
      Exit(0);
  end;
  Result := Client^.ReadStatus;
  if Result = 0 then
  begin
    if Length > Client^.ReadLength then
      Length := Client^.ReadLength;
    CopyMemory(Buffer, @Client^.ReadBuffer[0], Length);
    Result := Length;
  end;
  Client^.ReadCompleted := False;
  Client^.ReadStatus := 0;
  Client^.ReadLength := 0;
end;

procedure SayVersion(Device: PMeiDevice; Index: Integer);
var
  Line: array[0..79] of Char;
  Position: Integer;
begin
  Position := 0;
  MeiAppendText(Line, Position, 'FW version');
  MeiAppendDecimal(Line, Position, Index);
  MeiAppendText(Line, Position, ' ');
  with Device^.FirmwareVersions[Index] do
  begin
    MeiAppendDecimal(Line, Position, Platform);
    MeiAppendText(Line, Position, ':');
    MeiAppendDecimal(Line, Position, Major);
    MeiAppendText(Line, Position, '.');
    MeiAppendDecimal(Line, Position, Minor);
    MeiAppendText(Line, Position, '.');
    MeiAppendDecimal(Line, Position, Hotfix);
    MeiAppendText(Line, Position, '.');
    MeiAppendDecimal(Line, Position, BuildNumber);
  end;
  MeiSay(Device, @Line[0]);
end;

{ mei_fwver. }
function ReadFirmwareVersion(Client: PMeiHostClient): LongInt;
var
  Device: PMeiDevice;
  Request: array[0..3] of Byte;
  Answer: array[0..MkhiVersionAnswerBytes - 1] of Byte;
  Received, Index: Integer;
begin
  Device := Client^.Device;
  MkhiVersionRequest(Request);
  Result := MeiWriteClient(Client, @Request[0], 4, False, MkhiSendMilliseconds);
  if Result < 0 then
  begin
    MeiSayNumber(Device, 'Could not send ReqFWVersion cmd ret = ', Result);
    Exit;
  end;
  ZeroMemory(@Answer, SizeOf(Answer));
  Received := MeiReceive(Client, @Answer[0], SizeOf(Answer), MeiMkhiReceiveMilliseconds);
  if not MkhiDecodeVersion(Device, @Answer[0], Received) then
  begin
    MeiSayNumber(Device, 'Could not read FW version ret = ', Received);
    Exit(MeiErrorIo);
  end;
  for Index := 0 to Device^.FirmwareVersionCount - 1 do
    SayVersion(Device, Index);
  Result := 0;
end;

function TellOsVersion(Client: PMeiHostClient): LongInt;
var
  Request: array[0..MkhiOsVersionBytes - 1] of Byte;
begin
  MkhiOsVersionRequest(Request);
  Result := MeiWriteClient(Client, @Request[0], MkhiOsVersionBytes, True, MkhiSendMilliseconds);
end;

{ mei_mkhi_fix, with mei_cldev_enable and mei_cldev_disable. }
procedure FixMkhi(Device: PMeiDevice; MeClient: PMeiMeClient; Client: PMeiHostClient);
var
  Status: LongInt;
begin
  if not Device^.FirmwareVersionSupported and not Device^.FeatureOsVersion then
    Exit;
  MeiInitializeClient(Client, Device);
  Status := MeiLinkClient(Client);
  if Status <> 0 then
    Exit;
  if not MeClient^.Active then
  begin
    MeiSay(Device, 'me client is not active');
    MeiUnlinkClient(Client);
    Exit;
  end;
  Status := MeiConnectClient(Client, MeClient);
  if Status < 0 then
  begin
    MeiUnlinkClient(Client);
    Exit;
  end;
  if Device^.FirmwareVersionSupported then
  begin
    Status := ReadFirmwareVersion(Client);
    if Status < 0 then
      MeiSayNumber(Device, 'FW version command failed ', Status);
  end;
  if Device^.FeatureOsVersion then
  begin
    Status := TellOsVersion(Client);
    if Status < 0 then
      MeiSayNumber(Device, 'OS version command failed ', Status);
  end;
  if MeiClientIsConnected(Client) then
    MeiDisconnectClient(Client);
  MeiUnlinkClient(Client);
end;

procedure MeiRescanBus(Device: PMeiDevice; Client: PMeiHostClient);
var
  Order: array[0..MeiClientsMaximum - 1] of Byte;
  Count, Index: Integer;
  MeClient: PMeiMeClient;
begin
  Device^.Lock(Device);
  Count := Device^.MeClientCount;
  CopyMemory(@Order[0], @Device^.MeClientOrder[0], Count);
  for Index := 0 to Count - 1 do
  begin
    MeClient := @Device^.MeClients[Order[Index]];
    if not MeClient^.Active or MeClient^.BusAdded then
      Continue;
    MeClient^.BusAdded := True;
    if MeiUuidEqual(MeClient^.Properties.ProtocolName, MkhiFixUuid) then
      FixMkhi(Device, MeClient, Client);
  end;
  Device^.Unlock(Device);
end;

end.
