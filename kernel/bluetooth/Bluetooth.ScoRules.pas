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
  Synchronous (SCO and eSCO) links as Linux's hci_conn.c and
  hci_event.c set them up: the packet types the controller allows
  (hdev->esco_type and the SCO part of hdev->pkt_type, from its
  features), the parameter tables tried in turn (esco_param_cvsd S3,
  S2, S1, D1, D0 with an eSCO capable remote, sco_param_cvsd D1, D0
  without; esco_param_msbc T2, T1 for transparent data; the entries
  that need 2-EV3 skipped when the remote has no EDR eSCO 2 Mb/s), the
  statuses after which the next entry is tried, and the bytes of Setup
  Synchronous Connection (0428h), Enhanced Setup Synchronous Connection
  (043Dh, when the controller lists it) and Accept Synchronous
  Connection Request (0429h). In the packet type the EDR bits (2-EV3
  and up) mean "may not be used".

  Pure: Bluetooth.Sco sends what is built here.
}
unit Bluetooth.ScoRules;

{$mode objfpc}
{$pointermath on}

interface

const
  EscoHv1 = $0001;
  EscoHv2 = $0002;
  EscoHv3 = $0004;
  EscoEv3 = $0008;
  EscoEv4 = $0010;
  EscoEv5 = $0020;
  Esco2Ev3 = $0040;
  Esco3Ev3 = $0080;
  Esco2Ev5 = $0100;
  Esco3Ev5 = $0200;
  ScoEscoMask = EscoHv1 or EscoHv2 or EscoHv3;
  EdrEscoMask = Esco2Ev3 or Esco3Ev3 or Esco2Ev5 or Esco3Ev5;
  { The SCO packet types of the ACL packet type field. }
  HciHv1 = $0020;
  HciHv2 = $0040;
  HciHv3 = $0080;
  ScoPacketTypeMask = HciHv1 or HciHv2 or HciHv3;

  AirModeCvsd = $02;
  AirModeTransparent = $03;
  { Input coding linear, 2's complement, 16 bits; air coding CVSD. }
  VoiceSettingCvsd = $0060;
  { Transparent data (the host codes mSBC). }
  VoiceSettingTransparent = $0003;
  ScoBandwidth = $00001F40;

  OpSetupSynchronousConnection = $0428;
  OpAcceptSynchronousConnection = $0429;
  OpRejectSynchronousConnection = $042A;
  OpEnhancedSetupSynchronousConnection = $043D;
  EventSynchronousConnectionComplete = $2C;
  EventSynchronousConnectionChanged = $2D;
  LinkTypeSco = $00;
  LinkTypeEsco = $02;
  SetupSynchronousLength = 17;
  EnhancedSetupSynchronousLength = 59;
  AcceptSynchronousLength = 21;
  { Linux's answer when nothing takes the link: rejected, bad address. }
  ScoRejectReason = $0F;

type
  TScoCodec = (ScoCodecCvsd, ScoCodecTransparent);

  TScoParameters = record
    PacketType: Word;
    MaximumLatency: Word;
    Retransmission: Byte;
  end;

  { An outgoing link's attempts (conn->attempt): 0 before the first. }
  TScoAttempt = record
    Codec: TScoCodec;
    RemoteEsco: Boolean;
    RemoteEsco2M: Boolean;
    Attempt: Integer;
  end;

{ hdev->esco_type from the controller's features page 0. }
function LocalEscoTypes(Features: PByte): Word;
{ hdev->pkt_type's SCO part (HV1 always). }
function LocalScoPacketTypes(Features: PByte): Word;
{ The remote's page 0 features: eSCO link and EDR eSCO 2 Mb/s. }
function RemoteHasEsco(Features: PByte): Boolean;
function RemoteHasEsco2M(Features: PByte): Boolean;
procedure StartScoAttempt(out Attempt: TScoAttempt; Codec: TScoCodec; RemoteFeatures: PByte);
{ The next entry to try; False when none is left. }
function NextScoParameters(var Attempt: TScoAttempt; out Parameters: TScoParameters): Boolean;
{ A Synchronous Connection Complete status after which Linux tries the
  next entry. }
function IsScoRetryStatus(Status: Byte): Boolean;
procedure BuildSetupSynchronous(Handle: Word; VoiceSetting: Word; const Parameters: TScoParameters;
  Output: PByte);
procedure BuildEnhancedSetupSynchronous(Handle: Word; Codec: TScoCodec; const Parameters: TScoParameters;
  Output: PByte);
{ enhanced_sync_conn_capable: the supported commands' octet 29 lists
  Enhanced Setup Synchronous Connection (bit 3) and the controller's
  quirks do not have it broken (BluetoothQuirkBrokenEnhancedSetupSync's
  value is BrokenEnhancedQuirk). }
function EnhancedSetupUsable(CommandsOctet29: Byte; Quirks, BrokenEnhancedQuirk: LongWord): Boolean;
{ The packet type an incoming link is accepted with (hci_conn_add):
  eSCO requests esco_type without the EDR bits; SCO requests the SCO
  and EDR bits of esco_type if the controller does eSCO, else the SCO
  part of pkt_type. }
function IncomingPacketType(LinkType: Byte; LocalFeatures: PByte): Word;
{ Accept Synchronous Connection Request as sco_conn_defer_accept
  builds it for VoiceSetting. }
procedure BuildAcceptSynchronous(Address: PByte; PacketType, VoiceSetting: Word; Output: PByte);

implementation

const
  { Features page 0 bits (byte, mask). }
  FeatureByteHv = 1;
  FeatureHv2 = $10;
  FeatureHv3 = $20;
  FeatureByteEsco = 3;
  FeatureEsco = $80;
  FeatureByteEv = 4;
  FeatureEv4 = $01;
  FeatureEv5 = $02;
  FeatureByteEdrEsco = 5;
  FeatureEsco2M = $20;
  FeatureEsco3M = $40;
  FeatureEsco3Slot = $80;
  FeatureByteTransparent = 2;

  EscoCvsd: array[0..4] of TScoParameters = (
    (PacketType: EdrEscoMask and not Esco2Ev3; MaximumLatency: $000A; Retransmission: $01),
    (PacketType: EdrEscoMask and not Esco2Ev3; MaximumLatency: $0007; Retransmission: $01),
    (PacketType: EdrEscoMask or EscoEv3; MaximumLatency: $0007; Retransmission: $01),
    (PacketType: EdrEscoMask or EscoHv3; MaximumLatency: $FFFF; Retransmission: $01),
    (PacketType: EdrEscoMask or EscoHv1; MaximumLatency: $FFFF; Retransmission: $01));
  ScoCvsd: array[0..1] of TScoParameters = (
    (PacketType: EdrEscoMask or EscoHv3; MaximumLatency: $FFFF; Retransmission: $FF),
    (PacketType: EdrEscoMask or EscoHv1; MaximumLatency: $FFFF; Retransmission: $FF));
  EscoMsbc: array[0..1] of TScoParameters = (
    (PacketType: EdrEscoMask and not Esco2Ev3; MaximumLatency: $000D; Retransmission: $02),
    (PacketType: EdrEscoMask or EscoEv3; MaximumLatency: $0008; Retransmission: $02));

function LocalEscoTypes(Features: PByte): Word;
begin
  Result := EscoHv1;
  if (Features[FeatureByteHv] and FeatureHv2) <> 0 then
    Result := Result or EscoHv2;
  if (Features[FeatureByteHv] and FeatureHv3) <> 0 then
    Result := Result or EscoHv3;
  if (Features[FeatureByteEsco] and FeatureEsco) <> 0 then
    Result := Result or EscoEv3;
  if (Features[FeatureByteEv] and FeatureEv4) <> 0 then
    Result := Result or EscoEv4;
  if (Features[FeatureByteEv] and FeatureEv5) <> 0 then
    Result := Result or EscoEv5;
  if (Features[FeatureByteEdrEsco] and FeatureEsco2M) <> 0 then
    Result := Result or Esco2Ev3;
  if (Features[FeatureByteEdrEsco] and FeatureEsco3M) <> 0 then
    Result := Result or Esco3Ev3;
  if (Features[FeatureByteEdrEsco] and FeatureEsco3Slot) <> 0 then
    Result := Result or Esco2Ev5 or Esco3Ev5;
end;

function LocalScoPacketTypes(Features: PByte): Word;
begin
  Result := HciHv1;
  if (Features[FeatureByteHv] and FeatureHv2) <> 0 then
    Result := Result or HciHv2;
  if (Features[FeatureByteHv] and FeatureHv3) <> 0 then
    Result := Result or HciHv3;
end;

function RemoteHasEsco(Features: PByte): Boolean;
begin
  Result := (Features[FeatureByteEsco] and FeatureEsco) <> 0;
end;

function RemoteHasEsco2M(Features: PByte): Boolean;
begin
  Result := (Features[FeatureByteEdrEsco] and FeatureEsco2M) <> 0;
end;

procedure StartScoAttempt(out Attempt: TScoAttempt; Codec: TScoCodec; RemoteFeatures: PByte);
begin
  Attempt.Codec := Codec;
  Attempt.RemoteEsco := RemoteHasEsco(RemoteFeatures);
  Attempt.RemoteEsco2M := RemoteHasEsco2M(RemoteFeatures);
  Attempt.Attempt := 0;
end;

{ find_next_esco_param: from the current attempt on, the first entry
  the remote can do (one that leaves 2-EV3 out needs EDR eSCO 2M). }
function FindNext(var Attempt: TScoAttempt; const Table: array of TScoParameters;
  out Parameters: TScoParameters): Boolean;
begin
  while Attempt.Attempt <= Length(Table) do
  begin
    if Attempt.RemoteEsco2M or ((Table[Attempt.Attempt - 1].PacketType and Esco2Ev3) <> 0) then
      Break;
    Inc(Attempt.Attempt);
  end;
  Result := Attempt.Attempt <= Length(Table);
  if Result then
    Parameters := Table[Attempt.Attempt - 1]
  else
  begin
    Parameters.PacketType := 0;
    Parameters.MaximumLatency := 0;
    Parameters.Retransmission := 0;
  end;
end;

function NextScoParameters(var Attempt: TScoAttempt; out Parameters: TScoParameters): Boolean;
begin
  Inc(Attempt.Attempt);
  if Attempt.Codec = ScoCodecTransparent then
    Result := FindNext(Attempt, EscoMsbc, Parameters)
  else if Attempt.RemoteEsco then
    Result := FindNext(Attempt, EscoCvsd, Parameters)
  else
  begin
    Result := Attempt.Attempt <= Length(ScoCvsd);
    if Result then
      Parameters := ScoCvsd[Attempt.Attempt - 1]
    else
    begin
      Parameters.PacketType := 0;
      Parameters.MaximumLatency := 0;
      Parameters.Retransmission := 0;
    end;
  end;
end;

function IsScoRetryStatus(Status: Byte): Boolean;
begin
  Result := Status in [$10, $0D, $11, $1C, $1A, $1E, $1F, $20];
end;

procedure PutWordAt(Output: PByte; Value: Word);
begin
  Output[0] := Byte(Value);
  Output[1] := Byte(Value shr 8);
end;

procedure PutLongAt(Output: PByte; Value: LongWord);
begin
  Output[0] := Byte(Value);
  Output[1] := Byte(Value shr 8);
  Output[2] := Byte(Value shr 16);
  Output[3] := Byte(Value shr 24);
end;

procedure BuildSetupSynchronous(Handle: Word; VoiceSetting: Word; const Parameters: TScoParameters;
  Output: PByte);
begin
  PutWordAt(Output, Handle);
  PutLongAt(Output + 2, ScoBandwidth);
  PutLongAt(Output + 6, ScoBandwidth);
  PutWordAt(Output + 10, Parameters.MaximumLatency);
  PutWordAt(Output + 12, VoiceSetting);
  Output[14] := Parameters.Retransmission;
  PutWordAt(Output + 15, Parameters.PacketType);
end;

{ A coding format: its id, then company and vendor codec ids (0). }
procedure PutFormat(Output: PByte; Id: Byte);
var
  Index: Integer;
begin
  Output[0] := Id;
  for Index := 1 to 4 do
    Output[Index] := 0;
end;

procedure BuildEnhancedSetupSynchronous(Handle: Word; Codec: TScoCodec; const Parameters: TScoParameters;
  Output: PByte);
var
  AirFormat, HostFormat: Byte;
  HostBandwidth: LongWord;
  TransportUnit: Byte;
begin
  if Codec = ScoCodecTransparent then
  begin
    { Linux's BT_CODEC_TRANSPARENT: the bytes go through as they are. }
    AirFormat := $03;
    HostFormat := $03;
    HostBandwidth := $1F40;
    TransportUnit := 1;
  end
  else
  begin
    { CVSD in the air, 16-bit linear PCM to the host. }
    AirFormat := $02;
    HostFormat := $04;
    HostBandwidth := 16000;
    TransportUnit := 16;
  end;
  PutWordAt(Output, Handle);
  PutLongAt(Output + 2, ScoBandwidth);
  PutLongAt(Output + 6, ScoBandwidth);
  PutFormat(Output + 10, AirFormat);
  PutFormat(Output + 15, AirFormat);
  PutWordAt(Output + 20, 60);
  PutWordAt(Output + 22, 60);
  PutLongAt(Output + 24, HostBandwidth);
  PutLongAt(Output + 28, HostBandwidth);
  PutFormat(Output + 32, HostFormat);
  PutFormat(Output + 37, HostFormat);
  PutWordAt(Output + 42, 16);
  PutWordAt(Output + 44, 16);
  { 2's complement, MSB position 0, data path 0 (HCI). }
  Output[46] := 2;
  Output[47] := 2;
  Output[48] := 0;
  Output[49] := 0;
  Output[50] := 0;
  Output[51] := 0;
  Output[52] := TransportUnit;
  Output[53] := TransportUnit;
  PutWordAt(Output + 54, Parameters.MaximumLatency);
  PutWordAt(Output + 56, Parameters.PacketType);
  Output[58] := Parameters.Retransmission;
end;

function IncomingPacketType(LinkType: Byte; LocalFeatures: PByte): Word;
var
  EscoTypes: Word;
begin
  EscoTypes := LocalEscoTypes(LocalFeatures);
  if LinkType = LinkTypeEsco then
    Result := EscoTypes and not EdrEscoMask
  else if (LocalFeatures[FeatureByteEsco] and FeatureEsco) <> 0 then
    Result := (EscoTypes and ScoEscoMask) or (EscoTypes and EdrEscoMask)
  else
    Result := LocalScoPacketTypes(LocalFeatures) and ScoPacketTypeMask;
end;

procedure BuildAcceptSynchronous(Address: PByte; PacketType, VoiceSetting: Word; Output: PByte);
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    Output[Index] := Address[Index];
  PutLongAt(Output + 6, ScoBandwidth);
  PutLongAt(Output + 10, ScoBandwidth);
  if (VoiceSetting and 3) = AirModeTransparent then
  begin
    if (PacketType and Esco2Ev3) <> 0 then
      PutWordAt(Output + 14, $0008)
    else
      PutWordAt(Output + 14, $000D);
    PutWordAt(Output + 16, VoiceSetting);
    Output[18] := $02;
  end
  else
  begin
    PutWordAt(Output + 14, $FFFF);
    PutWordAt(Output + 16, VoiceSetting);
    Output[18] := $FF;
  end;
  PutWordAt(Output + 19, PacketType);
end;

function EnhancedSetupUsable(CommandsOctet29: Byte; Quirks, BrokenEnhancedQuirk: LongWord): Boolean;
begin
  Result := ((CommandsOctet29 and $08) <> 0) and ((Quirks and BrokenEnhancedQuirk) = 0);
end;

end.
