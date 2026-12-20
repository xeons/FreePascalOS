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
  L2CAP signalling commands (Core volume 3 part A, section 4): the
  layout of each, packed into and read from a signalling channel's
  frames. One frame on the BR/EDR signalling channel may carry several
  commands (TakeSignal walks them); the LE one carries one.

  Only what the stack uses: connection, configuration (basic mode, the
  MTU option), disconnection, echo, information and the LE connection
  parameter update. No state here (Bluetooth.L2cap has it), so the host
  tests check it.
}
unit Bluetooth.L2capSignals;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Packets;

const
  SignalCommandReject = $01;
  SignalConnectionRequest = $02;
  SignalConnectionResponse = $03;
  SignalConfigureRequest = $04;
  SignalConfigureResponse = $05;
  SignalDisconnectionRequest = $06;
  SignalDisconnectionResponse = $07;
  SignalEchoRequest = $08;
  SignalEchoResponse = $09;
  SignalInformationRequest = $0A;
  SignalInformationResponse = $0B;
  SignalConnectionParameterUpdateRequest = $12;
  SignalConnectionParameterUpdateResponse = $13;

  SignalHeaderLength = 4;

  ConnectionSuccess = $0000;
  ConnectionPending = $0001;
  ConnectionRefusedPsm = $0002;
  ConnectionRefusedSecurity = $0003;
  ConnectionRefusedResources = $0004;
  ConnectionStatusNone = $0000;
  ConnectionStatusAuthentication = $0001;

  ConfigureSuccess = $0000;
  ConfigureUnacceptable = $0001;
  ConfigureRejected = $0002;
  ConfigureUnknownOptions = $0003;

  OptionMtu = $01;
  OptionFlushTimeout = $02;
  OptionQualityOfService = $03;
  OptionRetransmission = $04;
  OptionHint = $80;

  RejectNotUnderstood = $0000;
  RejectInvalidChannel = $0002;

  InformationExtendedFeatures = $0002;
  InformationFixedChannels = $0003;

type
  TSignal = record
    Code: Byte;
    Identifier: Byte;
    Data: PByte;
    Length: Word;
  end;

  TConfigureOptions = record
    HasMtu: Boolean;
    Mtu: Word;
    { Mode of a retransmission and flow control option (0 basic). }
    HasRetransmission: Boolean;
    Mode: Byte;
    { An option that is not a hint and is not known. }
    HasUnknown: Boolean;
    UnknownType: Byte;
    { The whole option list is well formed. }
    WellFormed: Boolean;
  end;

{ The next command of a signalling frame; False at the end or if the
  rest is cut short. }
function TakeSignal(var Reader: TPacketReader; out Signal: TSignal): Boolean;
{ A command's header; its length is patched by EndSignal. Returns where
  the header starts. }
function BeginSignal(var Writer: TPacketWriter; Code, Identifier: Byte): LongWord;
procedure EndSignal(var Writer: TPacketWriter; Start: LongWord);

procedure PutConnectionRequest(var Writer: TPacketWriter; Identifier: Byte; Psm, SourceChannel: Word);
procedure PutConnectionResponse(var Writer: TPacketWriter; Identifier: Byte; DestinationChannel,
  SourceChannel, ResultCode, Status: Word);
{ A configure request with the MTU option (Mtu 0: none). }
procedure PutConfigureRequest(var Writer: TPacketWriter; Identifier: Byte; DestinationChannel, Mtu: Word);
procedure PutConfigureResponse(var Writer: TPacketWriter; Identifier: Byte; SourceChannel, ResultCode: Word;
  Options: PByte; OptionsLength: LongWord);
procedure PutDisconnectionRequest(var Writer: TPacketWriter; Identifier: Byte; DestinationChannel,
  SourceChannel: Word);
procedure PutDisconnectionResponse(var Writer: TPacketWriter; Identifier: Byte; DestinationChannel,
  SourceChannel: Word);
procedure PutCommandReject(var Writer: TPacketWriter; Identifier: Byte; Reason: Word);
{ Answers an information request: no extended features, the fixed
  channels signalling and (LE) none else. }
procedure PutInformationResponse(var Writer: TPacketWriter; Identifier: Byte; InformationType: Word);
procedure PutParameterUpdateResponse(var Writer: TPacketWriter; Identifier: Byte; ResultCode: Word);

procedure ParseConfigureOptions(Data: PByte; Length: LongWord; out Options: TConfigureOptions);

implementation

uses
  Runtime.Memory;

function TakeSignal(var Reader: TPacketReader; out Signal: TSignal): Boolean;
begin
  Result := False;
  Signal.Code := 0;
  Signal.Identifier := 0;
  Signal.Data := nil;
  Signal.Length := 0;
  if RemainingBytes(Reader) < SignalHeaderLength then
    Exit;
  Signal.Code := TakeByte(Reader);
  Signal.Identifier := TakeByte(Reader);
  Signal.Length := TakeWord(Reader);
  if RemainingBytes(Reader) < Signal.Length then
    Exit;
  Signal.Data := CurrentPointer(Reader);
  SkipBytes(Reader, Signal.Length);
  Result := True;
end;

function BeginSignal(var Writer: TPacketWriter; Code, Identifier: Byte): LongWord;
begin
  Result := Writer.Length;
  PutByte(Writer, Code);
  PutByte(Writer, Identifier);
  PutWord(Writer, 0);
end;

procedure EndSignal(var Writer: TPacketWriter; Start: LongWord);
begin
  PatchWord(Writer, Start + 2, Writer.Length - Start - SignalHeaderLength);
end;

procedure PutConnectionRequest(var Writer: TPacketWriter; Identifier: Byte; Psm, SourceChannel: Word);
var
  Start: LongWord;
begin
  Start := BeginSignal(Writer, SignalConnectionRequest, Identifier);
  PutWord(Writer, Psm);
  PutWord(Writer, SourceChannel);
  EndSignal(Writer, Start);
end;

procedure PutConnectionResponse(var Writer: TPacketWriter; Identifier: Byte; DestinationChannel,
  SourceChannel, ResultCode, Status: Word);
var
  Start: LongWord;
begin
  Start := BeginSignal(Writer, SignalConnectionResponse, Identifier);
  PutWord(Writer, DestinationChannel);
  PutWord(Writer, SourceChannel);
  PutWord(Writer, ResultCode);
  PutWord(Writer, Status);
  EndSignal(Writer, Start);
end;

procedure PutConfigureRequest(var Writer: TPacketWriter; Identifier: Byte; DestinationChannel, Mtu: Word);
var
  Start: LongWord;
begin
  Start := BeginSignal(Writer, SignalConfigureRequest, Identifier);
  PutWord(Writer, DestinationChannel);
  PutWord(Writer, 0);
  if Mtu <> 0 then
  begin
    PutByte(Writer, OptionMtu);
    PutByte(Writer, 2);
    PutWord(Writer, Mtu);
  end;
  EndSignal(Writer, Start);
end;

procedure PutConfigureResponse(var Writer: TPacketWriter; Identifier: Byte; SourceChannel, ResultCode: Word;
  Options: PByte; OptionsLength: LongWord);
var
  Start: LongWord;
begin
  Start := BeginSignal(Writer, SignalConfigureResponse, Identifier);
  PutWord(Writer, SourceChannel);
  PutWord(Writer, 0);
  PutWord(Writer, ResultCode);
  if OptionsLength > 0 then
    PutBytes(Writer, Options, OptionsLength);
  EndSignal(Writer, Start);
end;

procedure PutDisconnectionRequest(var Writer: TPacketWriter; Identifier: Byte; DestinationChannel,
  SourceChannel: Word);
var
  Start: LongWord;
begin
  Start := BeginSignal(Writer, SignalDisconnectionRequest, Identifier);
  PutWord(Writer, DestinationChannel);
  PutWord(Writer, SourceChannel);
  EndSignal(Writer, Start);
end;

procedure PutDisconnectionResponse(var Writer: TPacketWriter; Identifier: Byte; DestinationChannel,
  SourceChannel: Word);
var
  Start: LongWord;
begin
  Start := BeginSignal(Writer, SignalDisconnectionResponse, Identifier);
  PutWord(Writer, DestinationChannel);
  PutWord(Writer, SourceChannel);
  EndSignal(Writer, Start);
end;

procedure PutCommandReject(var Writer: TPacketWriter; Identifier: Byte; Reason: Word);
var
  Start: LongWord;
begin
  Start := BeginSignal(Writer, SignalCommandReject, Identifier);
  PutWord(Writer, Reason);
  EndSignal(Writer, Start);
end;

procedure PutInformationResponse(var Writer: TPacketWriter; Identifier: Byte; InformationType: Word);
var
  Start: LongWord;
begin
  Start := BeginSignal(Writer, SignalInformationResponse, Identifier);
  PutWord(Writer, InformationType);
  case InformationType of
    InformationExtendedFeatures:
      begin
        PutWord(Writer, 0);
        { Fixed channels supported (bit 7). }
        PutLongWord(Writer, $00000080);
      end;
    InformationFixedChannels:
      begin
        PutWord(Writer, 0);
        { The signalling channel (bit 1). }
        PutQWord(Writer, $0000000000000002);
      end;
  else
    PutWord(Writer, 1);
  end;
  EndSignal(Writer, Start);
end;

procedure PutParameterUpdateResponse(var Writer: TPacketWriter; Identifier: Byte; ResultCode: Word);
var
  Start: LongWord;
begin
  Start := BeginSignal(Writer, SignalConnectionParameterUpdateResponse, Identifier);
  PutWord(Writer, ResultCode);
  EndSignal(Writer, Start);
end;

procedure ParseConfigureOptions(Data: PByte; Length: LongWord; out Options: TConfigureOptions);
var
  Offset: LongWord;
  OptionType, OptionLength: Byte;
begin
  ZeroMemory(@Options, SizeOf(Options));
  Options.WellFormed := True;
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    OptionType := Data[Offset];
    OptionLength := Data[Offset + 1];
    if Offset + 2 + OptionLength > Length then
    begin
      Options.WellFormed := False;
      Exit;
    end;
    case OptionType and $7F of
      OptionMtu:
        if OptionLength >= 2 then
        begin
          Options.HasMtu := True;
          Options.Mtu := ReadWordAt(@Data[Offset + 2]);
        end;
      OptionFlushTimeout, OptionQualityOfService:
        ;
      OptionRetransmission:
        if OptionLength >= 1 then
        begin
          Options.HasRetransmission := True;
          Options.Mode := Data[Offset + 2];
        end;
    else
      if (OptionType and OptionHint) = 0 then
      begin
        Options.HasUnknown := True;
        Options.UnknownType := OptionType;
      end;
    end;
    Inc(Offset, 2 + OptionLength);
  end;
  if Offset <> Length then
    Options.WellFormed := False;
end;

end.
