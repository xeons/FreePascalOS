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
  The 4-way handshake and the group key handshake (802.11-2020 12.7.6,
  12.7.7), both sides.

  Station (the wireless service): message 1 brings the ANonce - a fresh
  SNonce, the PTK, and message 2 with our RSN element; message 3 must
  carry the same ANonce, a valid MIC, a newer replay counter and the
  access point's RSN element exactly as its beacon had it (a downgrade
  otherwise); its key data (unwrapped with the KEK) gives the GTK and
  IGTK; message 4 answers, then the keys are installed. A group message
  1 later brings a new GTK.

  Access point (the simulator's): message 1, message 2 checked (MIC, our
  association request's RSN element), message 3 with the GTK (and
  IGTK) wrapped, message 4 checked.
}
unit Wpa.Handshake;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Wpa.Keys,
  Wpa.EapolKeys,
  Wpa.FastTransition;

type
  THandshakeConfiguration = record
    Akm: LongWord;
    PairwiseCipher: LongWord;
    GroupCipher: LongWord;
    PmkLength: Integer;
    Pmk: array[0..63] of Byte;
    AuthenticatorAddress: TMacAddress;
    SupplicantAddress: TMacAddress;
    { The station's RSN element (and RSN extension) as sent in the
      association request: message 2 carries it; the access point
      compares. }
    StationRsnLength: Integer;
    StationRsn: array[0..255] of Byte;
    { The access point's RSN element from its beacon: message 3 must
      match (the station checks; the access point sends it). }
    AccessPointRsnLength: Integer;
    AccessPointRsn: array[0..127] of Byte;
    { The IGTK's cipher (0: BIP-CMAC-128). }
    GroupManagementCipher: LongWord;
    { FT initial mobility domain association (802.11-2020 13.4): the PTK
      comes from PMK-R1 (FtKeys); StationRsn carries RSNE (with
      PMKR1Name), MDE and FTE for message 2, and the access point sends
      AccessPointFtData (MDE, FTE, timeout interval) after its RSNE in
      message 3; the RSNEs are compared without their PMKID lists. }
    Ft: Boolean;
    FtKeys: TFtKeys;
    AccessPointFtDataLength: Integer;
    AccessPointFtData: array[0..255] of Byte;
  end;

  { What handling a frame asks the caller to do, in this order. }
  THandshakeActions = record
    ReplyLength: Integer;
    Reply: array[0..MaximumEapolBytes - 1] of Byte;
    InstallPairwise: Boolean;
    InstallGroup: Boolean;
    GroupIndex: Integer;
    GroupLength: Integer;
    Group: array[0..31] of Byte;
    GroupSequence: array[0..5] of Byte;
    InstallManagementGroup: Boolean;
    ManagementGroupIndex: Integer;
    ManagementGroupLength: Integer;
    ManagementGroup: array[0..31] of Byte;
    ManagementGroupSequence: array[0..5] of Byte;
    InstallBeaconGroup: Boolean;
    BeaconGroupIndex: Integer;
    BeaconGroupLength: Integer;
    BeaconGroup: array[0..31] of Byte;
    BeaconGroupSequence: array[0..5] of Byte;
    Completed: Boolean;
    { Not empty: the frame was refused (why, for the log). }
    Failure: string;
  end;

  TStationHandshake = record
    Configuration: THandshakeConfiguration;
    HaveReplay: Boolean;
    LastReplay: QWord;
    ANonce: TNonce;
    SNonce: TNonce;
    HaveSNonce: Boolean;
    Ptk: TPtk;
    PtkReady: Boolean;
    Done: Boolean;
  end;

  TAccessPointHandshake = record
    Configuration: THandshakeConfiguration;
    Replay: QWord;
    ANonce: TNonce;
    Ptk: TPtk;
    WaitingFor: Integer;
    GroupIndex: Integer;
    GroupLength: Integer;
    Group: array[0..31] of Byte;
    HasManagementGroup: Boolean;
    ManagementGroup: array[0..31] of Byte;
    { Beacon protection: the BIGTK (key ID 6) sent in message 3 to a
      station that said it does it. }
    HasBeaconGroup: Boolean;
    BeaconGroup: array[0..31] of Byte;
    Done: Boolean;
  end;

procedure BeginStationHandshake(out Handshake: TStationHandshake; const Configuration: THandshakeConfiguration);
procedure HandleStationFrame(var Handshake: TStationHandshake; Frame: PByte; Length: Integer;
  out Actions: THandshakeActions);

procedure BeginAccessPointHandshake(out Handshake: TAccessPointHandshake; const Configuration: THandshakeConfiguration;
  GroupIndex: Integer; Group: PByte; GroupLength: Integer; ManagementGroup: PByte);
{ Message 1 into Actions.Reply. }
{ Sends the BIGTK too (after BeginAccessPointHandshake). }
procedure SetAccessPointBeaconKey(var Handshake: TAccessPointHandshake; BeaconGroup: PByte);
procedure StartAccessPointHandshake(var Handshake: TAccessPointHandshake; out Actions: THandshakeActions);
procedure HandleAccessPointFrame(var Handshake: TAccessPointHandshake; Frame: PByte; Length: Integer;
  out Actions: THandshakeActions);

implementation

uses
  Crypto.Random,
  Wpa.RsnElements;

procedure ClearActions(out Actions: THandshakeActions);
begin
  FillChar(Actions, SizeOf(Actions) - SizeOf(Actions.Failure), 0);
  Actions.Failure := '';
end;

function SameBytes(First, Second: PByte; Count: Integer): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

{ The RSN element in a run of elements (the first one). }
function FindRsn(Elements: PByte; Length: Integer; out Offset, ElementLength: Integer): Boolean;
var
  Position: Integer;
begin
  Position := 0;
  while Position + 2 <= Length do
  begin
    if Elements[Position] = 48 then
    begin
      Offset := Position;
      ElementLength := Elements[Position + 1] + 2;
      Exit(Position + ElementLength <= Length);
    end;
    Inc(Position, 2 + Elements[Position + 1]);
  end;
  Result := False;
end;

{ Two RSN elements the same; with FT, the PMKID lists (PMKR1Name) aside. }
function RsnMatches(First: PByte; FirstLength: Integer; Second: PByte; SecondLength: Integer; Ft: Boolean): Boolean;
var
  A, B: TRsnElement;
begin
  if not Ft then
    Exit((FirstLength = SecondLength) and SameBytes(First, Second, FirstLength));
  A := ParseRsnElement(First, FirstLength);
  B := ParseRsnElement(Second, SecondLength);
  Result := A.Valid and B.Valid and (A.GroupCipher = B.GroupCipher) and (A.PairwiseCiphers = B.PairwiseCiphers) and
    (A.KeyManagement = B.KeyManagement) and (A.Capabilities = B.Capabilities);
end;

{ --- The station ------------------------------------------------------- }

procedure BeginStationHandshake(out Handshake: TStationHandshake; const Configuration: THandshakeConfiguration);
begin
  FillChar(Handshake, SizeOf(Handshake), 0);
  Handshake.Configuration := Configuration;
end;

procedure SendStationReply(var Handshake: TStationHandshake; const Received: TEapolKey; KeyInfo: Word;
  KeyData: PByte; KeyDataLength: Integer; WithNonce: Boolean; var Actions: THandshakeActions);
var
  Key: TEapolKey;
begin
  FillChar(Key, SizeOf(Key), 0);
  Key.Version := Received.Version;
  Key.KeyInfo := KeyInfo or (Received.KeyInfo and KeyInfoVersionMask);
  Key.ReplayCounter := Received.ReplayCounter;
  Key.MicLength := Received.MicLength;
  if WithNonce then
    Key.Nonce := Handshake.SNonce;
  Key.KeyDataLength := KeyDataLength;
  if KeyDataLength > 0 then
    Move(KeyData^, Key.KeyData[0], KeyDataLength);
  Actions.ReplyLength := BuildEapolKey(Key, @Actions.Reply[0]);
  SignEapolKey(Handshake.Configuration.Akm, Handshake.Ptk, @Actions.Reply[0], Actions.ReplyLength);
end;

procedure HandleMessage1(var Handshake: TStationHandshake; const Key: TEapolKey; var Actions: THandshakeActions);
var
  Configuration: ^THandshakeConfiguration;
begin
  Configuration := @Handshake.Configuration;
  { A new ANonce starts over; the same one keeps the SNonce (a
    retransmitted message 1). }
  if not Handshake.HaveSNonce or not SameBytes(@Key.Nonce[0], @Handshake.ANonce[0], NonceBytes) then
  begin
    RandomBytes(@Handshake.SNonce[0], NonceBytes);
    Handshake.HaveSNonce := True;
  end;
  Handshake.ANonce := Key.Nonce;
  if Configuration^.Ft then
    DeriveFtPtk(Configuration^.FtKeys, Configuration^.PairwiseCipher, Handshake.SNonce, Handshake.ANonce,
      Configuration^.AuthenticatorAddress, Configuration^.SupplicantAddress, Handshake.Ptk)
  else
    DerivePtk(Configuration^.Akm, Configuration^.PairwiseCipher, @Configuration^.Pmk[0], Configuration^.PmkLength,
      Configuration^.AuthenticatorAddress, Configuration^.SupplicantAddress, Handshake.ANonce, Handshake.SNonce,
      Handshake.Ptk);
  Handshake.PtkReady := True;
  SendStationReply(Handshake, Key, KeyInfoPairwise or KeyInfoMic, @Configuration^.StationRsn[0],
    Configuration^.StationRsnLength, True, Actions);
end;

procedure TakeGroupKeys(const Contents: TKeyDataContents; const Key: TEapolKey; var Actions: THandshakeActions);
begin
  if Contents.HasGtk then
  begin
    Actions.InstallGroup := True;
    Actions.GroupIndex := Contents.GtkIndex;
    Actions.GroupLength := Contents.GtkLength;
    Move(Contents.Gtk[0], Actions.Group[0], Contents.GtkLength);
    Move(Key.Rsc[0], Actions.GroupSequence[0], 6);
  end;
  if Contents.HasIgtk then
  begin
    Actions.InstallManagementGroup := True;
    Actions.ManagementGroupIndex := Contents.IgtkIndex;
    Actions.ManagementGroupLength := Contents.IgtkLength;
    Move(Contents.Igtk[0], Actions.ManagementGroup[0], Contents.IgtkLength);
    Move(Contents.Ipn[0], Actions.ManagementGroupSequence[0], 6);
  end;
  if Contents.HasBigtk then
  begin
    Actions.InstallBeaconGroup := True;
    Actions.BeaconGroupIndex := Contents.BigtkIndex;
    Actions.BeaconGroupLength := Contents.BigtkLength;
    Move(Contents.Bigtk[0], Actions.BeaconGroup[0], Contents.BigtkLength);
    Move(Contents.Bipn[0], Actions.BeaconGroupSequence[0], 6);
  end;
end;

procedure HandleMessage3(var Handshake: TStationHandshake; var Key: TEapolKey; Frame: PByte; Length: Integer;
  var Actions: THandshakeActions);
var
  Contents: TKeyDataContents;
  Configuration: ^THandshakeConfiguration;
  Offset, ElementLength: Integer;
begin
  Configuration := @Handshake.Configuration;
  if not Handshake.PtkReady then
  begin
    Actions.Failure := 'message 3 before message 1';
    Exit;
  end;
  if not SameBytes(@Key.Nonce[0], @Handshake.ANonce[0], NonceBytes) then
  begin
    Actions.Failure := 'message 3 has another ANonce than message 1';
    Exit;
  end;
  if not EapolMicIsValid(Configuration^.Akm, Handshake.Ptk, Frame, Length) then
  begin
    Actions.Failure := 'message 3 has a bad MIC (wrong password?)';
    Exit;
  end;
  if (Key.KeyInfo and KeyInfoEncryptedData) = 0 then
  begin
    Actions.Failure := 'message 3 key data is not encrypted';
    Exit;
  end;
  if not DecryptKeyData(Handshake.Ptk, Key) then
  begin
    Actions.Failure := 'message 3 key data does not unwrap';
    Exit;
  end;
  ParseKeyData(@Key.KeyData[0], Key.KeyDataLength, Contents);
  if (Configuration^.AccessPointRsnLength > 0) and FindRsn(@Configuration^.AccessPointRsn[0],
    Configuration^.AccessPointRsnLength, Offset, ElementLength) then
    if not RsnMatches(@Contents.Rsn[0], Contents.RsnLength, @Configuration^.AccessPointRsn[Offset], ElementLength,
      Configuration^.Ft) then
    begin
      Actions.Failure := 'message 3 RSN element differs from the beacon''s';
      Exit;
    end;
  if not Contents.HasGtk then
  begin
    Actions.Failure := 'message 3 has no GTK';
    Exit;
  end;
  SendStationReply(Handshake, Key, KeyInfoPairwise or KeyInfoMic or KeyInfoSecure, nil, 0, False, Actions);
  Actions.InstallPairwise := True;
  TakeGroupKeys(Contents, Key, Actions);
  Actions.Completed := True;
  Handshake.Done := True;
  FillChar(Contents, SizeOf(Contents), 0);
end;

procedure HandleGroupMessage1(var Handshake: TStationHandshake; var Key: TEapolKey; Frame: PByte; Length: Integer;
  var Actions: THandshakeActions);
var
  Contents: TKeyDataContents;
begin
  if not Handshake.Done or not EapolMicIsValid(Handshake.Configuration.Akm, Handshake.Ptk, Frame, Length) then
  begin
    Actions.Failure := 'group message with a bad MIC';
    Exit;
  end;
  if not DecryptKeyData(Handshake.Ptk, Key) then
  begin
    Actions.Failure := 'group key data does not unwrap';
    Exit;
  end;
  ParseKeyData(@Key.KeyData[0], Key.KeyDataLength, Contents);
  SendStationReply(Handshake, Key, KeyInfoMic or KeyInfoSecure, nil, 0, False, Actions);
  TakeGroupKeys(Contents, Key, Actions);
end;

procedure HandleStationFrame(var Handshake: TStationHandshake; Frame: PByte; Length: Integer;
  out Actions: THandshakeActions);
var
  Key: TEapolKey;
begin
  ClearActions(Actions);
  if not ParseEapolKey(Frame, Length, Key, EapolMicLength(Handshake.Configuration.Akm,
    Handshake.Configuration.PmkLength)) then
  begin
    Actions.Failure := 'not an EAPOL-Key frame';
    Exit;
  end;
  if (Key.KeyInfo and KeyInfoAck) = 0 then
  begin
    Actions.Failure := 'a frame without Ack';
    Exit;
  end;
  if Handshake.HaveReplay and (Key.ReplayCounter <= Handshake.LastReplay) and
    ((Key.KeyInfo and KeyInfoMic) <> 0) then
  begin
    Actions.Failure := 'an old replay counter';
    Exit;
  end;
  if (Key.KeyInfo and KeyInfoPairwise) <> 0 then
  begin
    if (Key.KeyInfo and KeyInfoMic) = 0 then
      HandleMessage1(Handshake, Key, Actions)
    else
      HandleMessage3(Handshake, Key, Frame, Length, Actions);
  end
  else
    HandleGroupMessage1(Handshake, Key, Frame, Length, Actions);
  if Actions.Failure = '' then
  begin
    { Message 1's counter is not authenticated; it only sets the floor
      for the protected ones that follow. }
    if (Key.KeyInfo and KeyInfoMic) <> 0 then
    begin
      Handshake.HaveReplay := True;
      Handshake.LastReplay := Key.ReplayCounter;
    end;
  end;
end;

{ --- The access point ------------------------------------------------- }

function ManagementKeyLength(const Configuration: THandshakeConfiguration): Integer;
begin
  Result := ManagementCipherKeyLength(Configuration.GroupManagementCipher);
  if Result = 0 then
    Result := 16;
end;

procedure BeginAccessPointHandshake(out Handshake: TAccessPointHandshake; const Configuration: THandshakeConfiguration;
  GroupIndex: Integer; Group: PByte; GroupLength: Integer; ManagementGroup: PByte);
begin
  FillChar(Handshake, SizeOf(Handshake), 0);
  Handshake.Configuration := Configuration;
  Handshake.GroupIndex := GroupIndex;
  Handshake.GroupLength := GroupLength;
  Move(Group^, Handshake.Group[0], GroupLength);
  if ManagementGroup <> nil then
  begin
    Handshake.HasManagementGroup := True;
    Move(ManagementGroup^, Handshake.ManagementGroup[0], ManagementKeyLength(Configuration));
  end;
end;

procedure SetAccessPointBeaconKey(var Handshake: TAccessPointHandshake; BeaconGroup: PByte);
begin
  Handshake.HasBeaconGroup := BeaconGroup <> nil;
  if BeaconGroup <> nil then
    Move(BeaconGroup^, Handshake.BeaconGroup[0], ManagementKeyLength(Handshake.Configuration));
end;

procedure StartAccessPointHandshake(var Handshake: TAccessPointHandshake; out Actions: THandshakeActions);
var
  Key: TEapolKey;
begin
  ClearActions(Actions);
  RandomBytes(@Handshake.ANonce[0], NonceBytes);
  Inc(Handshake.Replay);
  FillChar(Key, SizeOf(Key), 0);
  Key.Version := EapolVersion2004;
  Key.KeyInfo := KeyDescriptorVersion(Handshake.Configuration.Akm) or KeyInfoPairwise or KeyInfoAck;
  Key.KeyLength := CipherKeyLength(Handshake.Configuration.PairwiseCipher);
  Key.ReplayCounter := Handshake.Replay;
  Key.Nonce := Handshake.ANonce;
  Key.MicLength := EapolMicLength(Handshake.Configuration.Akm, Handshake.Configuration.PmkLength);
  Actions.ReplyLength := BuildEapolKey(Key, @Actions.Reply[0]);
  Handshake.WaitingFor := 2;
end;

procedure HandleAccessPointFrame(var Handshake: TAccessPointHandshake; Frame: PByte; Length: Integer;
  out Actions: THandshakeActions);
var
  Received, Key: TEapolKey;
  Configuration: ^THandshakeConfiguration;
  Plain: array[0..511] of Byte;
  PlainLength: Integer;
  Ipn: array[0..5] of Byte;
  Offset, ElementLength, StationOffset, StationLength: Integer;
begin
  ClearActions(Actions);
  Configuration := @Handshake.Configuration;
  if not ParseEapolKey(Frame, Length, Received, EapolMicLength(Configuration^.Akm, Configuration^.PmkLength)) or
    (Received.ReplayCounter <> Handshake.Replay) then
  begin
    Actions.Failure := 'not the frame expected';
    Exit;
  end;
  case Handshake.WaitingFor of
    2:
      begin
        if Configuration^.Ft then
          DeriveFtPtk(Configuration^.FtKeys, Configuration^.PairwiseCipher, Received.Nonce, Handshake.ANonce,
            Configuration^.AuthenticatorAddress, Configuration^.SupplicantAddress, Handshake.Ptk)
        else
          DerivePtk(Configuration^.Akm, Configuration^.PairwiseCipher, @Configuration^.Pmk[0],
            Configuration^.PmkLength, Configuration^.AuthenticatorAddress, Configuration^.SupplicantAddress,
            Handshake.ANonce, Received.Nonce, Handshake.Ptk);
        if not EapolMicIsValid(Configuration^.Akm, Handshake.Ptk, Frame, Length) then
        begin
          Actions.Failure := 'message 2 has a bad MIC (the station has another password)';
          Exit;
        end;
        if FindRsn(@Configuration^.StationRsn[0], Configuration^.StationRsnLength, StationOffset, StationLength) then
          if not FindRsn(@Received.KeyData[0], Received.KeyDataLength, Offset, ElementLength) or
            not RsnMatches(@Received.KeyData[Offset], ElementLength, @Configuration^.StationRsn[StationOffset],
            StationLength, Configuration^.Ft) then
          begin
            Actions.Failure := 'message 2 RSN element differs from the association request''s';
            Exit;
          end;
        PlainLength := 0;
        if FindRsn(@Configuration^.AccessPointRsn[0], Configuration^.AccessPointRsnLength, Offset, ElementLength) then
        begin
          Move(Configuration^.AccessPointRsn[Offset], Plain[0], ElementLength);
          PlainLength := ElementLength;
        end;
        if Configuration^.Ft and (Configuration^.AccessPointFtDataLength > 0) then
        begin
          Move(Configuration^.AccessPointFtData[0], Plain[PlainLength], Configuration^.AccessPointFtDataLength);
          Inc(PlainLength, Configuration^.AccessPointFtDataLength);
        end;
        Inc(PlainLength, PutGtkKde(@Plain[PlainLength], Handshake.GroupIndex, @Handshake.Group[0],
          Handshake.GroupLength));
        if Handshake.HasManagementGroup then
        begin
          FillChar(Ipn, SizeOf(Ipn), 0);
          Inc(PlainLength, PutIgtkKde(@Plain[PlainLength], 4, @Ipn[0], @Handshake.ManagementGroup[0],
            ManagementKeyLength(Configuration^)));
        end;
        if Handshake.HasBeaconGroup then
        begin
          FillChar(Ipn, SizeOf(Ipn), 0);
          Inc(PlainLength, PutBigtkKde(@Plain[PlainLength], 6, @Ipn[0], @Handshake.BeaconGroup[0],
            ManagementKeyLength(Configuration^)));
        end;
        Inc(Handshake.Replay);
        FillChar(Key, SizeOf(Key), 0);
        Key.Version := EapolVersion2004;
        Key.KeyInfo := KeyDescriptorVersion(Configuration^.Akm) or KeyInfoPairwise or KeyInfoInstall or KeyInfoAck or
          KeyInfoMic or KeyInfoSecure or KeyInfoEncryptedData;
        Key.KeyLength := CipherKeyLength(Configuration^.PairwiseCipher);
        Key.ReplayCounter := Handshake.Replay;
        Key.Nonce := Handshake.ANonce;
        Key.MicLength := Received.MicLength;
        if not EncryptKeyData(Handshake.Ptk, @Plain[0], PlainLength, Key) then
        begin
          Actions.Failure := 'key data could not be wrapped';
          Exit;
        end;
        Actions.ReplyLength := BuildEapolKey(Key, @Actions.Reply[0]);
        SignEapolKey(Configuration^.Akm, Handshake.Ptk, @Actions.Reply[0], Actions.ReplyLength);
        Handshake.WaitingFor := 4;
        FillChar(Plain, SizeOf(Plain), 0);
      end;
    4:
      begin
        if not EapolMicIsValid(Configuration^.Akm, Handshake.Ptk, Frame, Length) then
        begin
          Actions.Failure := 'message 4 has a bad MIC';
          Exit;
        end;
        Actions.InstallPairwise := True;
        Actions.Completed := True;
        Handshake.Done := True;
        Handshake.WaitingFor := 0;
      end;
  else
    Actions.Failure := 'no handshake runs';
  end;
end;

end.
