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
  EAP (RFC 3748) and its carriage over 802.1X (EAPOL, IEEE 802.1X-2010):
  packets, the EAPOL frames around them, and the framing EAP-TLS, PEAP
  and TTLS share for TLS records (RFC 5216 section 3.1: the flags L, M
  and S, the total length on the first fragment, fragments acknowledged
  with empty messages), with reassembly; and TTLS's AVPs (RFC 5281
  section 10). Written after wpa_supplicant's eap_tls_common.c (BSD).
}
unit Wpa.Eap;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils;

const
  EapRequest = 1;
  EapResponse = 2;
  EapSuccess = 3;
  EapFailure = 4;

  EapTypeIdentity = 1;
  EapTypeNotification = 2;
  EapTypeNak = 3;
  EapTypeTls = 13;
  EapTypeTtls = 21;
  EapTypePeap = 25;
  EapTypeMsChapV2 = 26;
  EapTypeExtensions = 33;

  EapolVersion = 2;
  EapolPacket = 0;
  EapolStart = 1;
  EapolLogoff = 2;
  EapolKey = 3;

  EapTlsFlagLength = $80;
  EapTlsFlagMore = $40;
  EapTlsFlagStart = $20;
  EapTlsVersionMask = $07;

  { What goes in one EAP message's TLS data (fragments beyond). }
  EapTlsFragmentBytes = 1000;

  { TTLS AVP codes (RFC 5281, RFC 2865, RFC 2548 with vendor 311). }
  AvpUserName = 1;
  AvpUserPassword = 2;
  AvpEapMessage = 79;
  AvpMsChapChallenge = 11;
  AvpMsChap2Response = 25;
  AvpMsChap2Success = 26;
  AvpMicrosoftVendor = 311;
  AvpFlagVendor = $80;
  AvpFlagMandatory = $40;

type
  TEapPacket = record
    Code: Byte;
    Identifier: Byte;
    { 0 for Success and Failure. }
    EapType: Byte;
    { After the type. }
    Data: TBytes;
  end;

  { Reassembly of fragmented TLS data, and the fragments to send. }
  TEapTlsFraming = record
    Incoming: TBytes;
    Expected: Integer;
    Outgoing: TBytes;
    OutgoingPosition: Integer;
  end;

  TAvp = record
    Code: LongWord;
    Vendor: LongWord;
    Data: TBytes;
  end;
  TAvpArray = array of TAvp;

function ParseEapPacket(Data: PByte; Length: Integer; out Packet: TEapPacket): Boolean;
function BuildEapPacket(Code, Identifier, EapType: Byte; const Data: TBytes): TBytes;
function BuildEapSuccessOrFailure(Code, Identifier: Byte): TBytes;
{ An EAPOL frame (version, type, length, body). }
function BuildEapolFrame(PacketType: Byte; const Body: TBytes): TBytes;
{ The EAP packet of an EAPOL frame; False for another type. }
function TakeEapFromEapol(Data: PByte; Length: Integer; out Packet: TBytes): Boolean;

{ Received TLS data (an EAP-TLS/PEAP/TTLS message's data, flags
  first): True once a whole message is together (in Framing.Incoming),
  False while fragments are still to come (they are acknowledged with
  an empty message). Fails (Bad) on a malformed one. }
function TakeTlsFragment(var Framing: TEapTlsFraming; const Data: TBytes; out Flags: Byte; out Bad: Boolean): Boolean;
{ Queues TLS data to send. }
procedure QueueTlsData(var Framing: TEapTlsFraming; const Data: TBytes);
{ The next message's data (flags, [length], fragment); Version goes in
  the flags (PEAP). With nothing queued: an empty acknowledgement. }
function NextTlsFragment(var Framing: TEapTlsFraming; Version: Byte; Start: Boolean = False): TBytes;
function TlsDataPending(constref Framing: TEapTlsFraming): Boolean;

procedure AddAvp(var Output: TBytes; Code, Vendor: LongWord; const Data: TBytes);
function ParseAvps(const Data: TBytes; out Avps: TAvpArray): Boolean;
function FindAvp(const Avps: TAvpArray; Code, Vendor: LongWord; out Avp: TAvp): Boolean;
function TextBytes(const Text: string): TBytes;
function BytesText(const Bytes: TBytes): string;

implementation

function ParseEapPacket(Data: PByte; Length: Integer; out Packet: TEapPacket): Boolean;
var
  Total: Integer;
begin
  Packet := Default(TEapPacket);
  Result := False;
  if Length < 4 then
    Exit;
  Total := (Data[2] shl 8) or Data[3];
  if (Total < 4) or (Total > Length) then
    Exit;
  Packet.Code := Data[0];
  Packet.Identifier := Data[1];
  if Packet.Code in [EapRequest, EapResponse] then
  begin
    if Total < 5 then
      Exit;
    Packet.EapType := Data[4];
    SetLength(Packet.Data, Total - 5);
    if Total > 5 then
      Move(Data[5], Packet.Data[0], Total - 5);
  end;
  Result := True;
end;

function BuildEapPacket(Code, Identifier, EapType: Byte; const Data: TBytes): TBytes;
var
  Total: Integer;
begin
  Total := 5 + Length(Data);
  Result := nil;
  SetLength(Result, Total);
  Result[0] := Code;
  Result[1] := Identifier;
  Result[2] := Total shr 8;
  Result[3] := Total and $FF;
  Result[4] := EapType;
  if Length(Data) > 0 then
    Move(Data[0], Result[5], Length(Data));
end;

function BuildEapSuccessOrFailure(Code, Identifier: Byte): TBytes;
begin
  Result := nil;
  SetLength(Result, 4);
  Result[0] := Code;
  Result[1] := Identifier;
  Result[2] := 0;
  Result[3] := 4;
end;

function BuildEapolFrame(PacketType: Byte; const Body: TBytes): TBytes;
begin
  Result := nil;
  SetLength(Result, 4 + Length(Body));
  Result[0] := EapolVersion;
  Result[1] := PacketType;
  Result[2] := Length(Body) shr 8;
  Result[3] := Length(Body) and $FF;
  if Length(Body) > 0 then
    Move(Body[0], Result[4], Length(Body));
end;

function TakeEapFromEapol(Data: PByte; Length: Integer; out Packet: TBytes): Boolean;
var
  BodyLength: Integer;
begin
  Packet := nil;
  Result := False;
  if (Length < 4) or (Data[1] <> EapolPacket) then
    Exit;
  BodyLength := (Data[2] shl 8) or Data[3];
  if 4 + BodyLength > Length then
    Exit;
  SetLength(Packet, BodyLength);
  if BodyLength > 0 then
    Move(Data[4], Packet[0], BodyLength);
  Result := True;
end;

function TakeTlsFragment(var Framing: TEapTlsFraming; const Data: TBytes; out Flags: Byte; out Bad: Boolean): Boolean;
var
  Position, Count, Old: Integer;
begin
  Result := False;
  Bad := False;
  Flags := 0;
  if Length(Data) < 1 then
  begin
    Bad := True;
    Exit;
  end;
  Flags := Data[0];
  Position := 1;
  if (Flags and EapTlsFlagLength) <> 0 then
  begin
    if Length(Data) < 5 then
    begin
      Bad := True;
      Exit;
    end;
    if Length(Framing.Incoming) = 0 then
      Framing.Expected := (Data[1] shl 24) or (Data[2] shl 16) or (Data[3] shl 8) or Data[4];
    Position := 5;
  end;
  Count := Length(Data) - Position;
  Old := Length(Framing.Incoming);
  SetLength(Framing.Incoming, Old + Count);
  if Count > 0 then
    Move(Data[Position], Framing.Incoming[Old], Count);
  if (Framing.Expected > 0) and (Length(Framing.Incoming) > Framing.Expected) then
  begin
    Bad := True;
    Exit;
  end;
  Result := (Flags and EapTlsFlagMore) = 0;
end;

procedure QueueTlsData(var Framing: TEapTlsFraming; const Data: TBytes);
var
  Old: Integer;
begin
  if Framing.OutgoingPosition >= Length(Framing.Outgoing) then
  begin
    Framing.Outgoing := nil;
    Framing.OutgoingPosition := 0;
  end;
  Old := Length(Framing.Outgoing);
  SetLength(Framing.Outgoing, Old + Length(Data));
  if Length(Data) > 0 then
    Move(Data[0], Framing.Outgoing[Old], Length(Data));
end;

function TlsDataPending(constref Framing: TEapTlsFraming): Boolean;
begin
  Result := Framing.OutgoingPosition < Length(Framing.Outgoing);
end;

function NextTlsFragment(var Framing: TEapTlsFraming; Version: Byte; Start: Boolean): TBytes;
var
  Remaining, Count, Total, Position: Integer;
  Flags: Byte;
begin
  Remaining := Length(Framing.Outgoing) - Framing.OutgoingPosition;
  Flags := Version and EapTlsVersionMask;
  if Start then
    Flags := Flags or EapTlsFlagStart;
  if Remaining <= 0 then
  begin
    Result := nil;
    SetLength(Result, 1);
    Result[0] := Flags;
    Exit;
  end;
  Count := Remaining;
  if Count > EapTlsFragmentBytes then
    Count := EapTlsFragmentBytes;
  Position := 1;
  if Framing.OutgoingPosition = 0 then
  begin
    { The first fragment of a message carries its whole length. }
    Flags := Flags or EapTlsFlagLength;
    Position := 5;
  end;
  if Count < Remaining then
    Flags := Flags or EapTlsFlagMore;
  SetLength(Result, Position + Count);
  Result[0] := Flags;
  if Position = 5 then
  begin
    Total := Length(Framing.Outgoing);
    Result[1] := Byte(Total shr 24);
    Result[2] := Byte(Total shr 16);
    Result[3] := Byte(Total shr 8);
    Result[4] := Byte(Total);
  end;
  Move(Framing.Outgoing[Framing.OutgoingPosition], Result[Position], Count);
  Inc(Framing.OutgoingPosition, Count);
end;

procedure AddAvp(var Output: TBytes; Code, Vendor: LongWord; const Data: TBytes);
var
  Header, Total, Padded, Position: Integer;
  Flags: Byte;
begin
  Header := 8;
  Flags := AvpFlagMandatory;
  if Vendor <> 0 then
  begin
    Header := 12;
    Flags := Flags or AvpFlagVendor;
  end;
  Total := Header + Length(Data);
  Padded := (Total + 3) and not 3;
  Position := Length(Output);
  SetLength(Output, Position + Padded);
  FillChar(Output[Position], Padded, 0);
  Output[Position] := Byte(Code shr 24);
  Output[Position + 1] := Byte(Code shr 16);
  Output[Position + 2] := Byte(Code shr 8);
  Output[Position + 3] := Byte(Code);
  Output[Position + 4] := Flags;
  Output[Position + 5] := Byte(Total shr 16);
  Output[Position + 6] := Byte(Total shr 8);
  Output[Position + 7] := Byte(Total);
  if Vendor <> 0 then
  begin
    Output[Position + 8] := Byte(Vendor shr 24);
    Output[Position + 9] := Byte(Vendor shr 16);
    Output[Position + 10] := Byte(Vendor shr 8);
    Output[Position + 11] := Byte(Vendor);
  end;
  if Length(Data) > 0 then
    Move(Data[0], Output[Position + Header], Length(Data));
end;

function ParseAvps(const Data: TBytes; out Avps: TAvpArray): Boolean;
var
  Position, Total, Header: Integer;
  Avp: TAvp;
begin
  Avps := nil;
  Result := False;
  Position := 0;
  while Position + 8 <= Length(Data) do
  begin
    Avp := Default(TAvp);
    Avp.Code := (LongWord(Data[Position]) shl 24) or (Data[Position + 1] shl 16) or (Data[Position + 2] shl 8) or
      Data[Position + 3];
    Total := (Data[Position + 5] shl 16) or (Data[Position + 6] shl 8) or Data[Position + 7];
    Header := 8;
    if (Data[Position + 4] and AvpFlagVendor) <> 0 then
    begin
      if Position + 12 > Length(Data) then
        Exit;
      Avp.Vendor := (LongWord(Data[Position + 8]) shl 24) or (Data[Position + 9] shl 16) or
        (Data[Position + 10] shl 8) or Data[Position + 11];
      Header := 12;
    end;
    if (Total < Header) or (Position + Total > Length(Data)) then
      Exit;
    SetLength(Avp.Data, Total - Header);
    if Total > Header then
      Move(Data[Position + Header], Avp.Data[0], Total - Header);
    SetLength(Avps, Length(Avps) + 1);
    Avps[High(Avps)] := Avp;
    Inc(Position, (Total + 3) and not 3);
  end;
  Result := True;
end;

function FindAvp(const Avps: TAvpArray; Code, Vendor: LongWord; out Avp: TAvp): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Avps) do
    if (Avps[Index].Code = Code) and (Avps[Index].Vendor = Vendor) then
    begin
      Avp := Avps[Index];
      Exit(True);
    end;
  Avp := Default(TAvp);
  Result := False;
end;

function TextBytes(const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  if Text <> '' then
    Move(Text[1], Result[0], Length(Text));
end;

function BytesText(const Bytes: TBytes): string;
begin
  SetLength(Result, Length(Bytes));
  if Length(Bytes) > 0 then
    Move(Bytes[0], Result[1], Length(Bytes));
end;

end.
