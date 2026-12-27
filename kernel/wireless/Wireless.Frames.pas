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
  Building and taking apart 802.11 frames (802.11-2020 9.3): the
  management frames a station sends (probe request, authentication,
  association and reassociation request, deauthentication,
  disassociation, SA query response), the data frames that carry
  Ethernet frames (a QoS data frame to the access point with an LLC/SNAP
  header, RFC 1042), and the reverse, including A-MSDU subframes.

  Pure: works on buffers the caller gives (at least
  MaximumWirelessFrameBytes for a frame), so the host tests use it.
}
unit Wireless.Frames;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Definitions;

type
  { What the station puts in an association request beside the
    caller's elements (the RSN element...): its rates and capabilities
    for the band, built from what the driver can do. }
  TAssociationContent = record
    Capability: Word;
    ListenInterval: Word;
    SsidLength: Integer;
    Ssid: array[0..31] of Char;
    RateCount: Integer;
    Rates: array[0..15] of Byte;
    { Whole elements (identifier and length included), or length 0. }
    HtCapabilitiesLength: Integer;
    HtCapabilities: array[0..27] of Byte;
    VhtCapabilitiesLength: Integer;
    VhtCapabilities: array[0..13] of Byte;
    HeCapabilitiesLength: Integer;
    HeCapabilities: array[0..63] of Byte;
    He6GhzCapabilitiesLength: Integer;
    He6GhzCapabilities: array[0..4] of Byte;
    ExtendedCapabilitiesLength: Integer;
    ExtendedCapabilities: array[0..11] of Byte;
    { Vendor elements that go last (WMM's information element). }
    TrailingLength: Integer;
    Trailing: array[0..15] of Byte;
  end;

{ The bytes of the header of an 802.11 frame (24, 26 with QoS control,
  30 for four addresses, plus 4 for an HT control field); 0 if Length is
  too short for it. }
function FrameHeaderLength(Frame: PByte; Length: Integer): Integer;
function FrameKind(Frame: PByte): Byte;
function FrameFlags(Frame: PByte): Byte;
function FrameAddress(Frame: PByte; Which: Integer): PWirelessAddress;
function FrameSequenceNumber(Frame: PByte): Word;

procedure BuildManagementHeader(Frame: PByte; Subtype: Byte; const Destination, Source, Bssid: TWirelessAddress;
  Sequence: Word);

{ Each returns the frame's length. }
function BuildProbeRequest(Frame: PByte; const Source: TWirelessAddress; Ssid: PChar; SsidLength: Integer;
  Rates: PByte; RateCount: Integer; Extra: PByte; ExtraLength: Integer; Sequence: Word): Integer;
function BuildAuthentication(Frame: PByte; const Bssid, Source: TWirelessAddress; Algorithm, Transaction,
  Status: Word; Body: PByte; BodyLength: Integer; Sequence: Word): Integer;
{ An association request, or with Reassociation a reassociation request
  naming CurrentBssid. Extra: the caller's elements (RSN and so on). }
function BuildAssociationRequest(Frame: PByte; const Bssid, Source: TWirelessAddress; Reassociation: Boolean;
  const CurrentBssid: TWirelessAddress; const Content: TAssociationContent; Extra: PByte; ExtraLength: Integer;
  Sequence: Word): Integer;
{ Deauthentication or disassociation (Subtype). }
function BuildLeaveFrame(Frame: PByte; Subtype: Byte; const Bssid, Source: TWirelessAddress; Reason: Word;
  Sequence: Word): Integer;
function BuildSaQueryResponse(Frame: PByte; const Bssid, Source: TWirelessAddress; Transaction: Word;
  Sequence: Word): Integer;

{ An access point's data frame (from the DS) for an Ethernet frame. }
function EthernetToApData(Ethernet: PByte; EthernetLength: Integer; const Bssid: TWirelessAddress; Frame: PByte;
  Sequence: Word): Integer;

{ An Ethernet frame (destination, source, type, payload) as a QoS data
  frame to the access point (to DS) with an LLC/SNAP header: returns the
  frame's length, 0 if it does not fit. Tid: the traffic identifier. }
function EthernetToData(Ethernet: PByte; EthernetLength: Integer; const Bssid: TWirelessAddress; Tid: Byte;
  Frame: PByte; Sequence: Word): Integer;

type
  { Called for each Ethernet frame a data frame carries. }
  TEthernetFrameRoutine = procedure(Context: Pointer; Ethernet: PByte; Length: Integer);

{ The Ethernet frames of a data frame from the access point (from DS):
  one, or each subframe of an A-MSDU. SecurityHeader: bytes after the
  802.11 header to skip (an IV left in place), Trailer: bytes at the end
  to drop (a MIC). Scratch must hold MaximumWirelessFrameBytes. Returns
  how many frames were handed on. }
function DataToEthernet(Frame: PByte; Length: Integer; SecurityHeader, Trailer: Integer; Scratch: PByte;
  Routine: TEthernetFrameRoutine; Context: Pointer): Integer;

{ The EtherType of a (non-A-MSDU) data frame's payload, 0 if it has no
  LLC/SNAP header. }
function DataEthernetType(Frame: PByte; Length: Integer; SecurityHeader: Integer): Word;

{ mac80211's ieee80211_drop_unencrypted for a data frame past the port:
  dropped when it came without protection although there is a key for
  it (KeyForIt), unless the hardware decrypted it (RX_FLAG_DECRYPTED: a
  driver that strips the CCMP header takes the Protected bit with it, as
  ath10k does for the frames its firmware reorders). }
function UnprotectedDataRefused(FrameProtected, HardwareDecrypted, KeyForIt: Boolean): Boolean;

implementation

uses
  Runtime.Memory;

const
  RfcSnapHeader: array[0..5] of Byte = ($AA, $AA, $03, $00, $00, $00);
  { 802.1H bridge tunnel, for AppleTalk ARP and IPX. }
  BridgeTunnelHeader: array[0..5] of Byte = ($AA, $AA, $03, $00, $00, $F8);
  QosAmsduPresent = $80;

function FrameKind(Frame: PByte): Byte;
begin
  Result := Frame[0] and (FrameTypeMask or FrameSubtypeMask);
end;

function FrameFlags(Frame: PByte): Byte;
begin
  Result := Frame[1];
end;

function FrameAddress(Frame: PByte; Which: Integer): PWirelessAddress;
begin
  case Which of
    1: Result := PWirelessAddress(Frame + 4);
    2: Result := PWirelessAddress(Frame + 10);
    3: Result := PWirelessAddress(Frame + 16);
  else
    Result := PWirelessAddress(Frame + 24);
  end;
end;

function FrameSequenceNumber(Frame: PByte): Word;
begin
  Result := (Frame[22] or (Word(Frame[23]) shl 8)) shr 4;
end;

function FrameHeaderLength(Frame: PByte; Length: Integer): Integer;
var
  Kind: Byte;
begin
  if Length < ManagementHeaderBytes then
    Exit(0);
  Kind := Frame[0] and FrameTypeMask;
  Result := ManagementHeaderBytes;
  if Kind = FrameTypeData then
  begin
    if (Frame[1] and (FrameFlagToDs or FrameFlagFromDs)) = (FrameFlagToDs or FrameFlagFromDs) then
      Inc(Result, 6);
    if (Frame[0] and $80) <> 0 then
    begin
      Inc(Result, QosControlBytes);
      if (Frame[1] and FrameFlagOrder) <> 0 then
        Inc(Result, 4);
    end;
  end
  else if (Kind = FrameTypeManagement) and ((Frame[1] and FrameFlagOrder) <> 0) then
    Inc(Result, 4);
  if Result > Length then
    Result := 0;
end;

procedure PutWord(Bytes: PByte; Value: Word);
begin
  Bytes[0] := Value and $FF;
  Bytes[1] := Value shr 8;
end;

procedure BuildManagementHeader(Frame: PByte; Subtype: Byte; const Destination, Source, Bssid: TWirelessAddress;
  Sequence: Word);
begin
  Frame[0] := FrameTypeManagement or Subtype;
  Frame[1] := 0;
  PutWord(Frame + 2, 0);
  CopyMemory(Frame + 4, @Destination[0], 6);
  CopyMemory(Frame + 10, @Source[0], 6);
  CopyMemory(Frame + 16, @Bssid[0], 6);
  PutWord(Frame + 22, (Sequence and $0FFF) shl 4);
end;

function PutElement(Bytes: PByte; Identifier: Byte; Body: PByte; Length: Integer): Integer;
begin
  Bytes[0] := Identifier;
  Bytes[1] := Length;
  if Length > 0 then
    CopyMemory(Bytes + 2, Body, Length);
  Result := Length + 2;
end;

{ Supported rates (up to 8) and extended supported rates (the rest). }
function PutRates(Bytes: PByte; Rates: PByte; Count: Integer): Integer;
var
  First: Integer;
begin
  First := Count;
  if First > 8 then
    First := 8;
  Result := PutElement(Bytes, ElementSupportedRates, Rates, First);
  if Count > 8 then
    Inc(Result, PutElement(Bytes + Result, ElementExtendedRates, Rates + 8, Count - 8));
end;

function BuildProbeRequest(Frame: PByte; const Source: TWirelessAddress; Ssid: PChar; SsidLength: Integer;
  Rates: PByte; RateCount: Integer; Extra: PByte; ExtraLength: Integer; Sequence: Word): Integer;
begin
  BuildManagementHeader(Frame, FrameProbeRequest, BroadcastAddress, Source, BroadcastAddress, Sequence);
  Result := ManagementHeaderBytes;
  Inc(Result, PutElement(Frame + Result, ElementSsid, PByte(Ssid), SsidLength));
  Inc(Result, PutRates(Frame + Result, Rates, RateCount));
  if ExtraLength > 0 then
  begin
    CopyMemory(Frame + Result, Extra, ExtraLength);
    Inc(Result, ExtraLength);
  end;
end;

function BuildAuthentication(Frame: PByte; const Bssid, Source: TWirelessAddress; Algorithm, Transaction,
  Status: Word; Body: PByte; BodyLength: Integer; Sequence: Word): Integer;
begin
  BuildManagementHeader(Frame, FrameAuthentication, Bssid, Source, Bssid, Sequence);
  PutWord(Frame + 24, Algorithm);
  PutWord(Frame + 26, Transaction);
  PutWord(Frame + 28, Status);
  Result := 30;
  if BodyLength > 0 then
  begin
    CopyMemory(Frame + Result, Body, BodyLength);
    Inc(Result, BodyLength);
  end;
end;

function BuildAssociationRequest(Frame: PByte; const Bssid, Source: TWirelessAddress; Reassociation: Boolean;
  const CurrentBssid: TWirelessAddress; const Content: TAssociationContent; Extra: PByte; ExtraLength: Integer;
  Sequence: Word): Integer;
var
  Subtype: Byte;
begin
  if Reassociation then
    Subtype := FrameReassociationRequest
  else
    Subtype := FrameAssociationRequest;
  BuildManagementHeader(Frame, Subtype, Bssid, Source, Bssid, Sequence);
  PutWord(Frame + 24, Content.Capability);
  PutWord(Frame + 26, Content.ListenInterval);
  Result := 28;
  if Reassociation then
  begin
    CopyMemory(Frame + Result, @CurrentBssid[0], 6);
    Inc(Result, 6);
  end;
  Inc(Result, PutElement(Frame + Result, ElementSsid, @Content.Ssid[0], Content.SsidLength));
  Inc(Result, PutRates(Frame + Result, @Content.Rates[0], Content.RateCount));
  { The caller's elements (RSN, RSN extension, OWE) come in the order of
    9.3.3.6 next to the capabilities: RSN before HT. }
  if ExtraLength > 0 then
  begin
    CopyMemory(Frame + Result, Extra, ExtraLength);
    Inc(Result, ExtraLength);
  end;
  if Content.HtCapabilitiesLength > 0 then
  begin
    CopyMemory(Frame + Result, @Content.HtCapabilities[0], Content.HtCapabilitiesLength);
    Inc(Result, Content.HtCapabilitiesLength);
  end;
  if Content.ExtendedCapabilitiesLength > 0 then
  begin
    CopyMemory(Frame + Result, @Content.ExtendedCapabilities[0], Content.ExtendedCapabilitiesLength);
    Inc(Result, Content.ExtendedCapabilitiesLength);
  end;
  if Content.VhtCapabilitiesLength > 0 then
  begin
    CopyMemory(Frame + Result, @Content.VhtCapabilities[0], Content.VhtCapabilitiesLength);
    Inc(Result, Content.VhtCapabilitiesLength);
  end;
  if Content.HeCapabilitiesLength > 0 then
  begin
    CopyMemory(Frame + Result, @Content.HeCapabilities[0], Content.HeCapabilitiesLength);
    Inc(Result, Content.HeCapabilitiesLength);
  end;
  if Content.He6GhzCapabilitiesLength > 0 then
  begin
    CopyMemory(Frame + Result, @Content.He6GhzCapabilities[0], Content.He6GhzCapabilitiesLength);
    Inc(Result, Content.He6GhzCapabilitiesLength);
  end;
  if Content.TrailingLength > 0 then
  begin
    CopyMemory(Frame + Result, @Content.Trailing[0], Content.TrailingLength);
    Inc(Result, Content.TrailingLength);
  end;
end;

function BuildLeaveFrame(Frame: PByte; Subtype: Byte; const Bssid, Source: TWirelessAddress; Reason: Word;
  Sequence: Word): Integer;
begin
  BuildManagementHeader(Frame, Subtype, Bssid, Source, Bssid, Sequence);
  PutWord(Frame + 24, Reason);
  Result := 26;
end;

function BuildSaQueryResponse(Frame: PByte; const Bssid, Source: TWirelessAddress; Transaction: Word;
  Sequence: Word): Integer;
begin
  BuildManagementHeader(Frame, FrameAction, Bssid, Source, Bssid, Sequence);
  Frame[24] := ActionCategorySaQuery;
  Frame[25] := SaQueryResponse;
  PutWord(Frame + 26, Transaction);
  Result := 28;
end;

function EthernetToData(Ethernet: PByte; EthernetLength: Integer; const Bssid: TWirelessAddress; Tid: Byte;
  Frame: PByte; Sequence: Word): Integer;
var
  PayloadLength: Integer;
begin
  Result := 0;
  if EthernetLength < 14 then
    Exit;
  PayloadLength := EthernetLength - 14;
  if 26 + LlcSnapBytes + PayloadLength > MaximumWirelessFrameBytes then
    Exit;
  Frame[0] := FrameQosData;
  Frame[1] := FrameFlagToDs;
  PutWord(Frame + 2, 0);
  { Address 1: the access point; 2: us (the source); 3: the destination. }
  CopyMemory(Frame + 4, @Bssid[0], 6);
  CopyMemory(Frame + 10, Ethernet + 6, 6);
  CopyMemory(Frame + 16, Ethernet, 6);
  PutWord(Frame + 22, (Sequence and $0FFF) shl 4);
  PutWord(Frame + 24, Tid and $0F);
  CopyMemory(Frame + 26, @RfcSnapHeader[0], 6);
  Frame[32] := Ethernet[12];
  Frame[33] := Ethernet[13];
  if PayloadLength > 0 then
    CopyMemory(Frame + 34, Ethernet + 14, PayloadLength);
  Result := 34 + PayloadLength;
end;

function EthernetToApData(Ethernet: PByte; EthernetLength: Integer; const Bssid: TWirelessAddress; Frame: PByte;
  Sequence: Word): Integer;
var
  PayloadLength: Integer;
begin
  Result := 0;
  if EthernetLength < 14 then
    Exit;
  PayloadLength := EthernetLength - 14;
  if 26 + LlcSnapBytes + PayloadLength > MaximumWirelessFrameBytes then
    Exit;
  Frame[0] := FrameQosData;
  Frame[1] := FrameFlagFromDs;
  PutWord(Frame + 2, 0);
  { Address 1: the destination; 2: the access point; 3: the source. }
  CopyMemory(Frame + 4, Ethernet, 6);
  CopyMemory(Frame + 10, @Bssid[0], 6);
  CopyMemory(Frame + 16, Ethernet + 6, 6);
  PutWord(Frame + 22, (Sequence and $0FFF) shl 4);
  PutWord(Frame + 24, 0);
  CopyMemory(Frame + 26, @RfcSnapHeader[0], 6);
  Frame[32] := Ethernet[12];
  Frame[33] := Ethernet[13];
  if PayloadLength > 0 then
    CopyMemory(Frame + 34, Ethernet + 14, PayloadLength);
  Result := 34 + PayloadLength;
end;

function HasSnapHeader(Payload: PByte; Length: Integer): Boolean;
begin
  Result := (Length >= LlcSnapBytes) and
    (MemoryIsEqual(Payload, @RfcSnapHeader[0], 6) or MemoryIsEqual(Payload, @BridgeTunnelHeader[0], 6));
end;

function DataEthernetType(Frame: PByte; Length: Integer; SecurityHeader: Integer): Word;
var
  HeaderLength: Integer;
  Payload: PByte;
begin
  Result := 0;
  HeaderLength := FrameHeaderLength(Frame, Length);
  if HeaderLength = 0 then
    Exit;
  Payload := Frame + HeaderLength + SecurityHeader;
  if HasSnapHeader(Payload, Length - HeaderLength - SecurityHeader) then
    Result := (Word(Payload[6]) shl 8) or Payload[7];
end;

function UnprotectedDataRefused(FrameProtected, HardwareDecrypted, KeyForIt: Boolean): Boolean;
begin
  Result := not HardwareDecrypted and not FrameProtected and KeyForIt;
end;

{ Destination and source, then the payload (with or without its SNAP
  header) as one Ethernet frame. }
function EmitFrame(Destination, Source: PByte; Payload: PByte; Length: Integer; Scratch: PByte;
  Routine: TEthernetFrameRoutine; Context: Pointer): Boolean;
var
  EthernetLength: Integer;
begin
  Result := False;
  CopyMemory(Scratch, Destination, 6);
  CopyMemory(Scratch + 6, Source, 6);
  if HasSnapHeader(Payload, Length) then
  begin
    EthernetLength := 12 + Length - 6;
    if EthernetLength > 1514 then
      Exit;
    CopyMemory(Scratch + 12, Payload + 6, Length - 6);
  end
  else
  begin
    { Not SNAP: an 802.3 length field, then the LLC payload as it is. }
    EthernetLength := 14 + Length;
    if EthernetLength > 1514 then
      Exit;
    Scratch[12] := Length shr 8;
    Scratch[13] := Length and $FF;
    CopyMemory(Scratch + 14, Payload, Length);
  end;
  Routine(Context, Scratch, EthernetLength);
  Result := True;
end;

function DataToEthernet(Frame: PByte; Length: Integer; SecurityHeader, Trailer: Integer; Scratch: PByte;
  Routine: TEthernetFrameRoutine; Context: Pointer): Integer;
var
  HeaderLength: Integer;
  Payload: PByte;
  PayloadLength: Integer;
  Destination, Source: PByte;
  IsAmsdu: Boolean;
  Position: Integer;
  SubframeLength: Integer;
begin
  Result := 0;
  HeaderLength := FrameHeaderLength(Frame, Length);
  if (HeaderLength = 0) or ((Frame[0] and FrameTypeMask) <> FrameTypeData) then
    Exit;
  { Null data frames carry nothing. }
  if (Frame[0] and $40) <> 0 then
    Exit;
  Payload := Frame + HeaderLength + SecurityHeader;
  PayloadLength := Length - HeaderLength - SecurityHeader - Trailer;
  if PayloadLength <= 0 then
    Exit;
  case Frame[1] and (FrameFlagToDs or FrameFlagFromDs) of
    FrameFlagFromDs:
      begin
        Destination := Frame + 4;
        Source := Frame + 16;
      end;
    0:
      begin
        Destination := Frame + 4;
        Source := Frame + 10;
      end;
    FrameFlagToDs:
      begin
        { What an access point receives (the simulator's). }
        Destination := Frame + 16;
        Source := Frame + 10;
      end;
  else
    Destination := Frame + 16;
    Source := Frame + 24;
  end;
  IsAmsdu := ((Frame[0] and $80) <> 0) and ((Frame[HeaderLength - QosControlBytes] and QosAmsduPresent) <> 0);
  if ((Frame[1] and FrameFlagOrder) <> 0) and ((Frame[0] and $80) <> 0) then
    IsAmsdu := ((Frame[HeaderLength - QosControlBytes - 4] and QosAmsduPresent) <> 0);
  if not IsAmsdu then
  begin
    if EmitFrame(Destination, Source, Payload, PayloadLength, Scratch, Routine, Context) then
      Result := 1;
    Exit;
  end;
  { A-MSDU subframes: destination, source, length (big endian), the
    payload, padding to four bytes (none after the last). }
  Position := 0;
  while Position + 14 <= PayloadLength do
  begin
    SubframeLength := (Word(Payload[Position + 12]) shl 8) or Payload[Position + 13];
    if Position + 14 + SubframeLength > PayloadLength then
      Exit;
    if EmitFrame(Payload + Position, Payload + Position + 6, Payload + Position + 14, SubframeLength, Scratch,
      Routine, Context) then
      Inc(Result);
    Inc(Position, (14 + SubframeLength + 3) and not 3);
  end;
end;

end.
