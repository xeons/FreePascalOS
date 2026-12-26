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
  brcmfmac's firmware protocol over the bus (Linux 7.3.7's brcmfmac/
  bcdc.c, fwil.c and fweh.c/fweh.h).

  BCDC: a dongle command is the 16-byte brcmf_proto_bcdc_dcmd (command,
  length, flags with the request id in the upper half, the interface
  in bits 12-15 and SET in bit 1; the status) and the data, at most
  BRCMF_TX_IOCTL_MAX_MSG_SIZE (1518) bytes in all; the answer is waited
  for by its id, older ids skipped twice at most (RETRIES), and the
  firmware's error is the status when ERROR is set. Data frames carry
  the 4-byte BCDC header (version 2 in the flags' high nibble, the
  priority, the interface, the data offset in words).

  fwil: commands with a 32-bit value, iovars ("name\0" then the data,
  BRCMF_C_GET_VAR 262 and BRCMF_C_SET_VAR 263) and the bsscfg iovars
  ("bsscfg:name\0", the bsscfg index, the data) for bsscfg 0 and up.

  fweh: an event is an Ethernet frame of type 0x886C with the Broadcom
  header (subtype 0x8001, OUI 00:10:18, user subtype 1) and the
  big-endian brcmf_event_msg_be (48 bytes), the event's data after it.
}
unit BroadcomWireless.Protocol;

{$mode objfpc}

interface

const
  { bcdc.c. }
  BcdcDcmdError = $01;
  BcdcDcmdSet = $02;
  BcdcDcmdInterfaceMask = $F000;
  BcdcDcmdInterfaceShift = 12;
  BcdcDcmdIdMask = $FFFF0000;
  BcdcDcmdIdShift = 16;
  BcdcDcmdHeaderBytes = 16;
  BcdcHeaderBytes = 4;
  BcdcProtocolVersion = 2;
  BcdcFlagVersionMask = $F0;
  BcdcFlagVersionShift = 4;
  BcdcPriorityMask = $7;
  BcdcFlag2InterfaceMask = $0F;
  BcdcRetries = 2;
  { core.h. }
  TransmitIoctlMaximumBytes = 1514 + 4;
  DcmdSmallBytes = 256;
  DcmdMediumBytes = 1536;
  DcmdMaximumBytes = 8192;

  { fwil.h. }
  CommandGetVersion = 1;
  CommandUp = 2;
  CommandDown = 3;
  CommandSetInfrastructure = 20;
  CommandGetBssid = 23;
  CommandSetSsid = 26;
  CommandSetKey = 45;
  CommandSetPassiveScan = 49;
  CommandDisassociate = 52;
  CommandSetRoamTrigger = 55;
  CommandSetCountry = 84;
  CommandSetPowerManagement = 86;
  CommandGetRevisionInformation = 98;
  CommandSetScanChannelTime = 185;
  CommandSetScanUnassociatedTime = 187;
  CommandGetVariable = 262;
  CommandSetVariable = 263;

  { fweh.h. }
  EthernetTypeLinkControl = $886C;
  BcmilcpSubtypeVendorLong = 32769;
  BcmilcpBcmSubtypeEvent = 1;
  EventMessageBytes = 48;
  EventHeaderBytes = 14 + 10 + EventMessageBytes;
  EventSetSsid = 0;
  EventAuthentication = 3;
  EventDeauthentication = 5;
  EventDeauthenticationIndication = 6;
  EventAssociation = 7;
  EventDisassociation = 11;
  EventDisassociationIndication = 12;
  EventLink = 16;
  EventPskSupplicant = 46;
  EventInterface = 54;
  EventEscanResult = 69;
  EventStatusSuccess = 0;
  EventStatusFail = 1;
  EventStatusNoNetworks = 3;
  EventStatusAbort = 4;
  EventStatusPartial = 8;
  EventMessageLink = $01;
  { cyw/core.c: the CYW firmware's event count. }
  CypressEventCount = 197;
  CypressEventMaskBytes = (CypressEventCount + 7) div 8;

type
  { The bus a protocol talks through: brcmf_bus_txctl and rxctl. }
  TProtocolSendControl = function(Context: Pointer; Frame: PByte; Length: LongWord): LongInt;
  TProtocolReceiveControl = function(Context: Pointer; Buffer: PByte; Capacity: LongWord): LongInt;
  TProtocolLock = procedure(Context: Pointer);

  TBroadcomProtocol = record
    Context: Pointer;
    SendControl: TProtocolSendControl;
    ReceiveControl: TProtocolReceiveControl;
    { Optional: held around each command (send and answer). }
    Lock: TProtocolLock;
    Unlock: TProtocolLock;
    RequestId: Word;
    { The firmware's error of the last command (BCME_*: negative). }
    FirmwareError: LongInt;
    Message: array[0..BcdcDcmdHeaderBytes + DcmdMaximumBytes - 1] of Byte;
  end;
  PBroadcomProtocol = ^TBroadcomProtocol;

  TBroadcomEvent = record
    Code: LongWord;
    Status: LongWord;
    Reason: LongWord;
    AuthenticationType: LongWord;
    Flags: Word;
    DataLength: LongWord;
    Address: array[0..5] of Byte;
    InterfaceIndex: Byte;
    BsscfgIndex: Byte;
    Data: PByte;
  end;

{ The command's answer copied into Buffer (Length bytes at most): 0, a
  bus errno, or the firmware's error (below 0, FirmwareError set). }
function QueryCommand(Protocol: PBroadcomProtocol; Command: LongWord; Buffer: Pointer; Length: LongWord): LongInt;
function SetCommand(Protocol: PBroadcomProtocol; Command: LongWord; Buffer: Pointer; Length: LongWord): LongInt;
function SetCommandInteger(Protocol: PBroadcomProtocol; Command: LongWord; Value: LongInt): LongInt;
function GetVariable(Protocol: PBroadcomProtocol; Name: PChar; Buffer: Pointer; Length: LongWord): LongInt;
function SetVariable(Protocol: PBroadcomProtocol; Name: PChar; Buffer: Pointer; Length: LongWord): LongInt;
function SetVariableInteger(Protocol: PBroadcomProtocol; Name: PChar; Value: LongInt): LongInt;
function GetVariableInteger(Protocol: PBroadcomProtocol; Name: PChar; out Value: LongInt): LongInt;
{ brcmf_fil_bsscfg_data_set for bsscfg 0 (the plain iovar, as fwil.c
  sends for index 0). }
function SetBsscfgVariable(Protocol: PBroadcomProtocol; Name: PChar; Buffer: Pointer; Length: LongWord): LongInt;
function SetBsscfgInteger(Protocol: PBroadcomProtocol; Name: PChar; Value: LongInt): LongInt;
{ The BCDC header taken off a received data frame: the payload's offset
  (below 0: not a BCDC frame). }
function PullBcdcHeader(Frame: PByte; Length: Integer; out InterfaceIndex: Integer): Integer;
{ The BCDC header put before Ethernet frame bytes (4 bytes at Header). }
procedure PushBcdcHeader(Header: PByte; InterfaceIndex: Integer; Priority: Byte);
{ brcmf_fweh_process_skb's checks and brcmf_fweh_process_event's
  parse of an Ethernet frame. }
function ParseEvent(Frame: PByte; Length: Integer; out Event: TBroadcomEvent): Boolean;

implementation

uses
  Runtime.Memory;

procedure PutLe32(Bytes: PByte; Value: LongWord); inline;
begin
  Bytes[0] := Value and $FF;
  Bytes[1] := (Value shr 8) and $FF;
  Bytes[2] := (Value shr 16) and $FF;
  Bytes[3] := Value shr 24;
end;

function GetLe32(Bytes: PByte): LongWord; inline;
begin
  Result := Bytes[0] or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or (LongWord(Bytes[3]) shl 24);
end;

function GetBe32(Bytes: PByte): LongWord; inline;
begin
  Result := (LongWord(Bytes[0]) shl 24) or (LongWord(Bytes[1]) shl 16) or (LongWord(Bytes[2]) shl 8) or Bytes[3];
end;

function GetBe16(Bytes: PByte): Word; inline;
begin
  Result := (Word(Bytes[0]) shl 8) or Bytes[1];
end;

{ brcmf_proto_bcdc_msg. }
function SendMessage(Protocol: PBroadcomProtocol; Command: LongWord; Buffer: Pointer; Length: LongWord;
  IsSet: Boolean): LongInt;
var
  Flags, Total: LongWord;
begin
  ZeroMemory(@Protocol^.Message[0], BcdcDcmdHeaderBytes);
  PutLe32(@Protocol^.Message[0], Command);
  PutLe32(@Protocol^.Message[4], Length);
  Inc(Protocol^.RequestId);
  Flags := LongWord(Protocol^.RequestId) shl BcdcDcmdIdShift;
  if IsSet then
    Flags := Flags or BcdcDcmdSet;
  Flags := Flags and not LongWord(BcdcDcmdInterfaceMask);
  PutLe32(@Protocol^.Message[8], Flags);
  if Length > DcmdMaximumBytes then
    Length := DcmdMaximumBytes;
  if Buffer <> nil then
    MoveMemory(@Protocol^.Message[BcdcDcmdHeaderBytes], Buffer, Length);
  Total := Length + BcdcDcmdHeaderBytes;
  if Total > TransmitIoctlMaximumBytes then
    Total := TransmitIoctlMaximumBytes;
  Result := Protocol^.SendControl(Protocol^.Context, @Protocol^.Message[0], Total);
end;

{ brcmf_proto_bcdc_cmplt: answers read until the id matches. }
function ReceiveCompletion(Protocol: PBroadcomProtocol; Id: Word; Length: LongWord): LongInt;
begin
  Inc(Length, BcdcDcmdHeaderBytes);
  if Length > SizeOf(Protocol^.Message) then
    Length := SizeOf(Protocol^.Message);
  repeat
    Result := Protocol^.ReceiveControl(Protocol^.Context, @Protocol^.Message[0], Length);
    if Result < 0 then
      Exit;
  until Word(GetLe32(@Protocol^.Message[8]) shr BcdcDcmdIdShift) = Id;
end;

function RunCommandLocked(Protocol: PBroadcomProtocol; Command: LongWord; Buffer: Pointer; Length: LongWord;
  IsSet: Boolean): LongInt;
var
  Flags: LongWord;
  Id: Word;
  Retries: Integer;
  Answer: LongInt;
begin
  Protocol^.FirmwareError := 0;
  Result := SendMessage(Protocol, Command, Buffer, Length, IsSet);
  if Result < 0 then
    Exit;
  Retries := 0;
  repeat
    Answer := ReceiveCompletion(Protocol, Protocol^.RequestId, Length);
    if Answer < 0 then
      Exit(Answer);
    Flags := GetLe32(@Protocol^.Message[8]);
    Id := (Flags and BcdcDcmdIdMask) shr BcdcDcmdIdShift;
    Inc(Retries);
  until IsSet or (Id >= Protocol^.RequestId) or (Retries >= BcdcRetries);
  if Id <> Protocol^.RequestId then
    Exit(-22);
  if not IsSet and (Buffer <> nil) then
  begin
    Answer := Answer - BcdcDcmdHeaderBytes;
    if Answer < LongInt(Length) then
    begin
      if Answer < 0 then
        Answer := 0;
      Length := Answer;
    end;
    MoveMemory(Buffer, @Protocol^.Message[BcdcDcmdHeaderBytes], Length);
  end;
  Result := 0;
  if (Flags and BcdcDcmdError) <> 0 then
  begin
    Protocol^.FirmwareError := LongInt(GetLe32(@Protocol^.Message[12]));
    { brcmf_fil_cmd_data: a firmware error is -EBADE to the caller. }
    Result := -52;
  end;
end;

function RunCommand(Protocol: PBroadcomProtocol; Command: LongWord; Buffer: Pointer; Length: LongWord;
  IsSet: Boolean): LongInt;
begin
  if Assigned(Protocol^.Lock) then
    Protocol^.Lock(Protocol^.Context);
  Result := RunCommandLocked(Protocol, Command, Buffer, Length, IsSet);
  if Assigned(Protocol^.Unlock) then
    Protocol^.Unlock(Protocol^.Context);
end;

function QueryCommand(Protocol: PBroadcomProtocol; Command: LongWord; Buffer: Pointer; Length: LongWord): LongInt;
begin
  Result := RunCommand(Protocol, Command, Buffer, Length, False);
end;

function SetCommand(Protocol: PBroadcomProtocol; Command: LongWord; Buffer: Pointer; Length: LongWord): LongInt;
begin
  Result := RunCommand(Protocol, Command, Buffer, Length, True);
end;

function SetCommandInteger(Protocol: PBroadcomProtocol; Command: LongWord; Value: LongInt): LongInt;
var
  Bytes: array[0..3] of Byte;
begin
  PutLe32(@Bytes[0], LongWord(Value));
  Result := SetCommand(Protocol, Command, @Bytes[0], 4);
end;

{ brcmf_create_iovar: "name\0" then the data; 0 if it does not fit. }
function BuildIovar(Name: PChar; Data: Pointer; DataLength: LongWord; Buffer: PByte; Capacity: LongWord): LongWord;
var
  NameLength: LongWord;
begin
  NameLength := 0;
  while Name[NameLength] <> #0 do
    Inc(NameLength);
  Inc(NameLength);
  if NameLength + DataLength > Capacity then
    Exit(0);
  MoveMemory(Buffer, Name, NameLength);
  if (Data <> nil) and (DataLength > 0) then
    MoveMemory(@Buffer[NameLength], Data, DataLength);
  Result := NameLength + DataLength;
end;

function GetVariable(Protocol: PBroadcomProtocol; Name: PChar; Buffer: Pointer; Length: LongWord): LongInt;
var
  Request: array[0..DcmdMaximumBytes - 1] of Byte;
  Used: LongWord;
begin
  if Length > SizeOf(Request) then
    Exit(-1);
  ZeroMemory(@Request[0], SizeOf(Request));
  Used := BuildIovar(Name, nil, 0, @Request[0], SizeOf(Request));
  if Used = 0 then
    Exit(-1);
  { The answer comes in the same buffer: as long as the larger of the
    two (brcmf_fil_iovar_data_get sends buflen). }
  if Length < Used then
    Length := Used;
  Result := QueryCommand(Protocol, CommandGetVariable, @Request[0], Length);
  if Result = 0 then
    MoveMemory(Buffer, @Request[0], Length);
end;

function SetVariable(Protocol: PBroadcomProtocol; Name: PChar; Buffer: Pointer; Length: LongWord): LongInt;
var
  Request: array[0..DcmdMaximumBytes - 1] of Byte;
  Used: LongWord;
begin
  Used := BuildIovar(Name, Buffer, Length, @Request[0], SizeOf(Request));
  if Used = 0 then
    Exit(-1);
  Result := SetCommand(Protocol, CommandSetVariable, @Request[0], Used);
end;

function SetVariableInteger(Protocol: PBroadcomProtocol; Name: PChar; Value: LongInt): LongInt;
var
  Bytes: array[0..3] of Byte;
begin
  PutLe32(@Bytes[0], LongWord(Value));
  Result := SetVariable(Protocol, Name, @Bytes[0], 4);
end;

function GetVariableInteger(Protocol: PBroadcomProtocol; Name: PChar; out Value: LongInt): LongInt;
var
  Bytes: array[0..3] of Byte;
begin
  { brcmf_fil_iovar_int_get sends the value's current contents. }
  ZeroMemory(@Bytes, SizeOf(Bytes));
  Result := GetVariable(Protocol, Name, @Bytes[0], 4);
  Value := LongInt(GetLe32(@Bytes[0]));
end;

function SetBsscfgVariable(Protocol: PBroadcomProtocol; Name: PChar; Buffer: Pointer; Length: LongWord): LongInt;
begin
  { brcmf_create_bsscfg: for bsscfg index 0 the plain iovar. }
  Result := SetVariable(Protocol, Name, Buffer, Length);
end;

function SetBsscfgInteger(Protocol: PBroadcomProtocol; Name: PChar; Value: LongInt): LongInt;
begin
  Result := SetVariableInteger(Protocol, Name, Value);
end;

function PullBcdcHeader(Frame: PByte; Length: Integer; out InterfaceIndex: Integer): Integer;
begin
  InterfaceIndex := 0;
  if Length <= BcdcHeaderBytes then
    Exit(-1);
  if ((Frame[0] and BcdcFlagVersionMask) shr BcdcFlagVersionShift) <> BcdcProtocolVersion then
    Exit(-1);
  InterfaceIndex := Frame[2] and BcdcFlag2InterfaceMask;
  Result := BcdcHeaderBytes + Frame[3] * 4;
  if Result >= Length then
    Result := -1;
end;

procedure PushBcdcHeader(Header: PByte; InterfaceIndex: Integer; Priority: Byte);
begin
  Header[0] := BcdcProtocolVersion shl BcdcFlagVersionShift;
  Header[1] := Priority and BcdcPriorityMask;
  Header[2] := InterfaceIndex and BcdcFlag2InterfaceMask;
  Header[3] := 0;
end;

function ParseEvent(Frame: PByte; Length: Integer; out Event: TBroadcomEvent): Boolean;
var
  Message: PByte;
begin
  Result := False;
  ZeroMemory(@Event, SizeOf(Event));
  if Length < EventHeaderBytes then
    Exit;
  if GetBe16(Frame + 12) <> EthernetTypeLinkControl then
    Exit;
  { brcm_ethhdr: subtype, length, version, OUI, user subtype. }
  if GetBe16(Frame + 14) <> BcmilcpSubtypeVendorLong then
    Exit;
  if (Frame[19] <> $00) or (Frame[20] <> $10) or (Frame[21] <> $18) then
    Exit;
  if GetBe16(Frame + 22) <> BcmilcpBcmSubtypeEvent then
    Exit;
  Message := Frame + 24;
  Event.Flags := GetBe16(Message + 2);
  Event.Code := GetBe32(Message + 4);
  Event.Status := GetBe32(Message + 8);
  Event.Reason := GetBe32(Message + 12);
  Event.AuthenticationType := GetBe32(Message + 16);
  Event.DataLength := GetBe32(Message + 20);
  MoveMemory(@Event.Address[0], @Message[24], 6);
  Event.InterfaceIndex := Message[46];
  Event.BsscfgIndex := Message[47];
  if (Event.DataLength > DcmdMaximumBytes) or (Integer(Event.DataLength) + EventHeaderBytes > Length) then
    Exit;
  Event.Data := Frame + EventHeaderBytes;
  Result := True;
end;

end.
