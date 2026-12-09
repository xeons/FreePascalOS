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
  DHCP messages from the server's side (RFC 2131, RFC 2132): reading
  what a client sends and building the answers of the small server on
  shared interfaces.

  Read from a client's message (a BOOTREQUEST over Ethernet with the
  magic cookie): the transaction id, flags, ciaddr, the hardware
  address, the message type (53), the address asked for (50), the
  server it answers (54), its client identifier (61) and host name (12).
  An answer (BOOTREPLY) carries the transaction id, flags and hardware
  address back, yiaddr and siaddr, then the message type, the server
  identifier (54), and for an offer or acknowledgment the lease (51),
  renewal (58) and rebinding (59) times, the subnet mask (1), the router
  (3) and the DNS servers (6), and a domain name (15) if there is one.
}
unit NetworkService.DhcpServerMessages;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Sys.InternetAddresses,
  NetworkService.DhcpMessages;

type
  { What a client sent. }
  TDhcpClientMessage = record
    Kind: Byte;
    TransactionId: LongWord;
    Flags: Word;
    ClientAddress: TInternetAddress;
    HardwareAddress: TEthernetAddress;
    HasRequestedAddress: Boolean;
    RequestedAddress: TInternetAddress;
    HasServerIdentifier: Boolean;
    ServerIdentifier: TInternetAddress;
    HostName: string;
  end;

  { What the server answers. }
  TDhcpServerAnswer = record
    Kind: Byte;
    TransactionId: LongWord;
    Flags: Word;
    HardwareAddress: TEthernetAddress;
    ClientAddress: TInternetAddress;
    YourAddress: TInternetAddress;
    ServerIdentifier: TInternetAddress;
    { Offers and acknowledgments only. }
    LeaseSeconds: LongWord;
    PrefixLength: LongWord;
    Router: TInternetAddress;
    DnsServers: TInternetAddressArray;
    DomainName: string;
  end;

{ False if it is not a client's DHCP message over Ethernet, or damaged. }
function ParseDhcpClientMessage(Data: PByte; Length: LongWord; out Message: TDhcpClientMessage): Boolean;
function BuildDhcpServerAnswer(constref Answer: TDhcpServerAnswer; Buffer: PByte; Capacity: LongWord;
  out Length: LongWord): Boolean;

implementation

const
  OperationRequest = 1;
  OperationReply = 2;
  HardwareTypeEthernet = 1;
  MagicCookieOffset = 236;
  OptionsOffset = 240;
  OptionPad = 0;
  OptionSubnetMask = 1;
  OptionRouter = 3;
  OptionDnsServers = 6;
  OptionHostName = 12;
  OptionDomainName = 15;
  OptionRequestedAddress = 50;
  OptionLeaseTime = 51;
  OptionMessageType = 53;
  OptionServerIdentifier = 54;
  OptionRenewalTime = 58;
  OptionRebindingTime = 59;
  OptionEnd = 255;
  MagicCookie: array[0..3] of Byte = (99, 130, 83, 99);

function ReadWord(Data: PByte): Word;
begin
  Result := (Word(Data[0]) shl 8) or Data[1];
end;

function ReadLongWord(Data: PByte): LongWord;
begin
  Result := (LongWord(Data[0]) shl 24) or (LongWord(Data[1]) shl 16) or (LongWord(Data[2]) shl 8) or Data[3];
end;

function ReadAddress(Data: PByte): TInternetAddress;
begin
  Result := Ipv4Address(Data[0], Data[1], Data[2], Data[3]);
end;

function ParseDhcpClientMessage(Data: PByte; Length: LongWord; out Message: TDhcpClientMessage): Boolean;
var
  Position: LongWord;
  Code: Byte;
  OptionLength: LongWord;
  Index: LongWord;
begin
  Message.Kind := 0;
  Message.TransactionId := 0;
  Message.Flags := 0;
  Message.ClientAddress := AnyIpv4Address;
  FillChar(Message.HardwareAddress, SizeOf(Message.HardwareAddress), 0);
  Message.HasRequestedAddress := False;
  Message.RequestedAddress := AnyIpv4Address;
  Message.HasServerIdentifier := False;
  Message.ServerIdentifier := AnyIpv4Address;
  Message.HostName := '';
  if (Length < OptionsOffset) or (Data[0] <> OperationRequest) or (Data[1] <> HardwareTypeEthernet) or
     (Data[2] <> 6) then
    Exit(False);
  for Index := 0 to 3 do
    if Data[MagicCookieOffset + Index] <> MagicCookie[Index] then
      Exit(False);
  Message.TransactionId := ReadLongWord(Data + 4);
  Message.Flags := ReadWord(Data + 10);
  Message.ClientAddress := ReadAddress(Data + 12);
  Move(Data[28], Message.HardwareAddress[0], 6);
  Position := OptionsOffset;
  while Position < Length do
  begin
    Code := Data[Position];
    if Code = OptionEnd then
      Break;
    if Code = OptionPad then
    begin
      Inc(Position);
      Continue;
    end;
    if Position + 1 >= Length then
      Exit(False);
    OptionLength := Data[Position + 1];
    if Position + 2 + OptionLength > Length then
      Exit(False);
    case Code of
      OptionMessageType:
        if OptionLength >= 1 then
          Message.Kind := Data[Position + 2];
      OptionRequestedAddress:
        if OptionLength = 4 then
        begin
          Message.HasRequestedAddress := True;
          Message.RequestedAddress := ReadAddress(Data + Position + 2);
        end;
      OptionServerIdentifier:
        if OptionLength = 4 then
        begin
          Message.HasServerIdentifier := True;
          Message.ServerIdentifier := ReadAddress(Data + Position + 2);
        end;
      OptionHostName:
        begin
          SetLength(Message.HostName, OptionLength);
          if OptionLength > 0 then
            Move(Data[Position + 2], Message.HostName[1], OptionLength);
        end;
    end;
    Position := Position + 2 + OptionLength;
  end;
  Result := Message.Kind in [DhcpDiscover, DhcpRequest, DhcpDecline, DhcpRelease];
end;

type
  TAnswerWriter = record
    Buffer: PByte;
    Capacity: LongWord;
    Position: LongWord;
    Overflowed: Boolean;
  end;

procedure PutByte(var Writer: TAnswerWriter; Value: Byte);
begin
  if Writer.Position >= Writer.Capacity then
  begin
    Writer.Overflowed := True;
    Exit;
  end;
  Writer.Buffer[Writer.Position] := Value;
  Inc(Writer.Position);
end;

procedure PutLongWord(var Writer: TAnswerWriter; Value: LongWord);
begin
  PutByte(Writer, Byte(Value shr 24));
  PutByte(Writer, Byte(Value shr 16));
  PutByte(Writer, Byte(Value shr 8));
  PutByte(Writer, Byte(Value));
end;

procedure PutAddress(var Writer: TAnswerWriter; constref Address: TInternetAddress);
var
  Index: Integer;
begin
  for Index := 0 to 3 do
    PutByte(Writer, Address.Bytes[Index]);
end;

procedure PutLongWordOption(var Writer: TAnswerWriter; Code: Byte; Value: LongWord);
begin
  PutByte(Writer, Code);
  PutByte(Writer, 4);
  PutLongWord(Writer, Value);
end;

procedure PutAddressOption(var Writer: TAnswerWriter; Code: Byte; constref Address: TInternetAddress);
begin
  PutByte(Writer, Code);
  PutByte(Writer, 4);
  PutAddress(Writer, Address);
end;

function MaskOf(PrefixLength: LongWord): LongWord;
begin
  if PrefixLength = 0 then
    Result := 0
  else if PrefixLength >= 32 then
    Result := $FFFFFFFF
  else
    Result := LongWord($FFFFFFFF shl (32 - PrefixLength));
end;

function BuildDhcpServerAnswer(constref Answer: TDhcpServerAnswer; Buffer: PByte; Capacity: LongWord;
  out Length: LongWord): Boolean;
var
  Writer: TAnswerWriter;
  Index: Integer;
  Count: Integer;
  Full: Boolean;
begin
  Length := 0;
  if Capacity < OptionsOffset + 3 then
    Exit(False);
  FillChar(Buffer^, OptionsOffset, 0);
  Buffer[0] := OperationReply;
  Buffer[1] := HardwareTypeEthernet;
  Buffer[2] := 6;
  Buffer[4] := Byte(Answer.TransactionId shr 24);
  Buffer[5] := Byte(Answer.TransactionId shr 16);
  Buffer[6] := Byte(Answer.TransactionId shr 8);
  Buffer[7] := Byte(Answer.TransactionId);
  Buffer[10] := Byte(Answer.Flags shr 8);
  Buffer[11] := Byte(Answer.Flags);
  Move(Answer.ClientAddress.Bytes[0], Buffer[12], 4);
  Move(Answer.YourAddress.Bytes[0], Buffer[16], 4);
  if Answer.Kind <> DhcpNegativeAcknowledge then
    Move(Answer.ServerIdentifier.Bytes[0], Buffer[20], 4);
  Move(Answer.HardwareAddress[0], Buffer[28], 6);
  Move(MagicCookie[0], Buffer[MagicCookieOffset], 4);
  Writer.Buffer := Buffer;
  Writer.Capacity := Capacity;
  Writer.Position := OptionsOffset;
  Writer.Overflowed := False;
  PutByte(Writer, OptionMessageType);
  PutByte(Writer, 1);
  PutByte(Writer, Answer.Kind);
  PutAddressOption(Writer, OptionServerIdentifier, Answer.ServerIdentifier);
  Full := Answer.Kind in [DhcpOffer, DhcpAcknowledge];
  if Full then
  begin
    PutLongWordOption(Writer, OptionLeaseTime, Answer.LeaseSeconds);
    if Answer.LeaseSeconds <> InfiniteLease then
    begin
      PutLongWordOption(Writer, OptionRenewalTime, Answer.LeaseSeconds div 2);
      PutLongWordOption(Writer, OptionRebindingTime, (Answer.LeaseSeconds div 8) * 7);
    end;
    PutLongWordOption(Writer, OptionSubnetMask, MaskOf(Answer.PrefixLength));
    PutAddressOption(Writer, OptionRouter, Answer.Router);
    Count := System.Length(Answer.DnsServers);
    if Count > MaximumDhcpAddresses then
      Count := MaximumDhcpAddresses;
    if Count > 0 then
    begin
      PutByte(Writer, OptionDnsServers);
      PutByte(Writer, Byte(Count * 4));
      for Index := 0 to Count - 1 do
        PutAddress(Writer, Answer.DnsServers[Index]);
    end;
    if (Answer.DomainName <> '') and (System.Length(Answer.DomainName) <= 255) then
    begin
      PutByte(Writer, OptionDomainName);
      PutByte(Writer, Byte(System.Length(Answer.DomainName)));
      for Index := 1 to System.Length(Answer.DomainName) do
        PutByte(Writer, Ord(Answer.DomainName[Index]));
    end;
  end;
  PutByte(Writer, OptionEnd);
  { BOOTP's minimum of 300 bytes, which some clients still want. }
  while Writer.Position < 300 do
    PutByte(Writer, OptionPad);
  if Writer.Overflowed then
    Exit(False);
  Length := Writer.Position;
  Result := True;
end;

end.
