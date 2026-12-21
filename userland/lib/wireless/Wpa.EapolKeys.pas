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
  EAPOL-Key frames (802.11-2020 12.7.2): the EAPOL header, the RSN key
  descriptor (key information, replay counter, nonce, RSC, MIC, key
  data), the key data's KDEs (GTK, IGTK, PMKID) and elements, and the
  key data's AES key wrap under the KEK. Both directions: the station
  reads messages 1 and 3 and writes 2 and 4; the simulated access point
  the reverse.
}
unit Wpa.EapolKeys;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Wpa.Keys;

const
  EapolVersion2004 = 2;
  EapolTypeKey = 3;
  DescriptorTypeRsn = 2;

  KeyInfoVersionMask = $0007;
  KeyInfoPairwise = $0008;
  KeyInfoInstall = $0040;
  KeyInfoAck = $0080;
  KeyInfoMic = $0100;
  KeyInfoSecure = $0200;
  KeyInfoError = $0400;
  KeyInfoRequest = $0800;
  KeyInfoEncryptedData = $1000;

  { Offsets in a whole EAPOL frame (4-byte header first). }
  OffsetKeyInfo = 5;
  OffsetKeyLength = 7;
  OffsetReplay = 9;
  OffsetNonce = 17;
  OffsetIv = 49;
  OffsetRsc = 65;
  OffsetMic = 81;
  { With a 16-byte MIC (MicLength more or less otherwise). }
  OffsetKeyDataLength = 97;
  OffsetKeyData = 99;
  MaximumEapolBytes = 1500;

type
  TEapolKey = record
    Version: Byte;
    KeyInfo: Word;
    KeyLength: Word;
    ReplayCounter: QWord;
    Nonce: TNonce;
    Rsc: array[0..7] of Byte;
    { The MIC field's length (0: 16). }
    MicLength: Integer;
    Mic: array[0..31] of Byte;
    KeyDataLength: Integer;
    KeyData: array[0..1023] of Byte;
  end;

  TKeyDataContents = record
    HasGtk: Boolean;
    GtkIndex: Integer;
    GtkTransmit: Boolean;
    GtkLength: Integer;
    Gtk: array[0..31] of Byte;
    HasIgtk: Boolean;
    IgtkIndex: Integer;
    Ipn: array[0..5] of Byte;
    IgtkLength: Integer;
    Igtk: array[0..31] of Byte;
    { Beacon protection's key (key ID 6 or 7) and its BIPN. }
    HasBigtk: Boolean;
    BigtkIndex: Integer;
    Bipn: array[0..5] of Byte;
    BigtkLength: Integer;
    Bigtk: array[0..31] of Byte;
    HasPmkid: Boolean;
    Pmkid: TPmkid;
    { The RSN element (whole) and RSN extension the key data holds. }
    RsnLength: Integer;
    Rsn: array[0..63] of Byte;
    RsnExtensionLength: Integer;
    RsnExtension: array[0..15] of Byte;
  end;

{ Parses an EAPOL-Key frame whose MIC field has MicLength bytes; False
  if it is not one (or is short). }
function ParseEapolKey(Frame: PByte; Length: Integer; out Key: TEapolKey; MicLength: Integer = 16): Boolean;
{ Writes Key as a frame (MIC zero, Key.MicLength long) into Frame;
  returns the length. }
function BuildEapolKey(const Key: TEapolKey; Frame: PByte): Integer;
{ Computes and puts the MIC into a built frame. }
procedure SignEapolKey(Akm: LongWord; const Ptk: TPtk; Frame: PByte; Length: Integer);
{ Checks a received frame's MIC. }
function EapolMicIsValid(Akm: LongWord; const Ptk: TPtk; Frame: PByte; Length: Integer): Boolean;

{ Unwraps encrypted key data in place (Key.KeyData, KeyDataLength
  shrinks by 8). False if the check fails. }
function DecryptKeyData(const Ptk: TPtk; var Key: TEapolKey): Boolean;
{ Pads and wraps plain key data into Key. }
function EncryptKeyData(const Ptk: TPtk; Plain: PByte; PlainLength: Integer; var Key: TEapolKey): Boolean;
procedure ParseKeyData(Data: PByte; Length: Integer; out Contents: TKeyDataContents);

{ KDEs and elements for key data; each returns the bytes written. }
function PutGtkKde(Output: PByte; KeyIndex: Integer; Gtk: PByte; GtkLength: Integer): Integer;
function PutIgtkKde(Output: PByte; KeyIndex: Integer; Ipn: PByte; Igtk: PByte; IgtkLength: Integer): Integer;
function PutBigtkKde(Output: PByte; KeyIndex: Integer; Bipn: PByte; Bigtk: PByte; BigtkLength: Integer): Integer;
function PutPmkidKde(Output: PByte; const Pmkid: TPmkid): Integer;

implementation

uses
  Crypto.AesKeyWrap;

const
  RsnOui: array[0..2] of Byte = ($00, $0F, $AC);
  KdeGtk = 1;
  KdePmkid = 4;
  KdeIgtk = 9;
  KdeBigtk = 14;

function ReadBigWord(Bytes: PByte): Word;
begin
  Result := (Word(Bytes[0]) shl 8) or Bytes[1];
end;

procedure PutBigWord(Bytes: PByte; Value: Word);
begin
  Bytes[0] := Value shr 8;
  Bytes[1] := Value and $FF;
end;

function ParseEapolKey(Frame: PByte; Length: Integer; out Key: TEapolKey; MicLength: Integer): Boolean;
var
  BodyLength, Extra: Integer;
  Index: Integer;
begin
  Result := False;
  FillChar(Key, SizeOf(Key) - SizeOf(Key.KeyData), 0);
  if MicLength = 0 then
    MicLength := 16;
  Extra := MicLength - 16;
  Key.MicLength := MicLength;
  if (Length < OffsetKeyData + Extra) or (Frame[1] <> EapolTypeKey) or (Frame[4] <> DescriptorTypeRsn) then
    Exit;
  BodyLength := ReadBigWord(Frame + 2);
  if BodyLength + 4 > Length then
    Exit;
  Key.Version := Frame[0];
  Key.KeyInfo := ReadBigWord(Frame + OffsetKeyInfo);
  Key.KeyLength := ReadBigWord(Frame + OffsetKeyLength);
  Key.ReplayCounter := 0;
  for Index := 0 to 7 do
    Key.ReplayCounter := (Key.ReplayCounter shl 8) or Frame[OffsetReplay + Index];
  Move(Frame[OffsetNonce], Key.Nonce[0], NonceBytes);
  Move(Frame[OffsetRsc], Key.Rsc[0], 8);
  Move(Frame[OffsetMic], Key.Mic[0], MicLength);
  Key.KeyDataLength := ReadBigWord(Frame + OffsetKeyDataLength + Extra);
  if (Key.KeyDataLength > SizeOf(Key.KeyData)) or (OffsetKeyData + Extra + Key.KeyDataLength > BodyLength + 4) then
    Exit;
  Move(Frame[OffsetKeyData + Extra], Key.KeyData[0], Key.KeyDataLength);
  Result := True;
end;

function BuildEapolKey(const Key: TEapolKey; Frame: PByte): Integer;
var
  Index, Extra: Integer;
begin
  Extra := 0;
  if Key.MicLength > 16 then
    Extra := Key.MicLength - 16;
  Result := OffsetKeyData + Extra + Key.KeyDataLength;
  FillChar(Frame^, OffsetKeyData + Extra, 0);
  Frame[0] := Key.Version;
  if Frame[0] = 0 then
    Frame[0] := EapolVersion2004;
  Frame[1] := EapolTypeKey;
  PutBigWord(Frame + 2, Result - 4);
  Frame[4] := DescriptorTypeRsn;
  PutBigWord(Frame + OffsetKeyInfo, Key.KeyInfo);
  PutBigWord(Frame + OffsetKeyLength, Key.KeyLength);
  for Index := 0 to 7 do
    Frame[OffsetReplay + Index] := (Key.ReplayCounter shr (8 * (7 - Index))) and $FF;
  Move(Key.Nonce[0], Frame[OffsetNonce], NonceBytes);
  Move(Key.Rsc[0], Frame[OffsetRsc], 8);
  PutBigWord(Frame + OffsetKeyDataLength + Extra, Key.KeyDataLength);
  if Key.KeyDataLength > 0 then
    Move(Key.KeyData[0], Frame[OffsetKeyData + Extra], Key.KeyDataLength);
end;

function MicLengthOf(const Ptk: TPtk): Integer;
begin
  Result := Ptk.MicLength;
  if Result = 0 then
    Result := 16;
end;

procedure SignEapolKey(Akm: LongWord; const Ptk: TPtk; Frame: PByte; Length: Integer);
var
  Mic: array[0..31] of Byte;
begin
  FillChar(Frame[OffsetMic], MicLengthOf(Ptk), 0);
  ComputeEapolMic(Akm, @Ptk.Kck[0], Ptk.KckLength, Frame, Length, @Mic[0]);
  Move(Mic[0], Frame[OffsetMic], MicLengthOf(Ptk));
end;

function EapolMicIsValid(Akm: LongWord; const Ptk: TPtk; Frame: PByte; Length: Integer): Boolean;
var
  Copy: array[0..MaximumEapolBytes - 1] of Byte;
  Mic: array[0..31] of Byte;
  Index: Integer;
  Difference: Byte;
begin
  Result := False;
  { Over the EAPOL frame its header's length gives: bytes after it (a
    driver's padding) are not the authenticator's (wpa_supplicant cuts
    them off too). }
  if Length < 4 then
    Exit;
  if ReadBigWord(Frame + 2) + 4 > Length then
    Exit;
  Length := ReadBigWord(Frame + 2) + 4;
  if (Length > MaximumEapolBytes) or (Length < OffsetKeyData + MicLengthOf(Ptk) - 16) then
    Exit;
  Move(Frame^, Copy[0], Length);
  FillChar(Copy[OffsetMic], MicLengthOf(Ptk), 0);
  ComputeEapolMic(Akm, @Ptk.Kck[0], Ptk.KckLength, @Copy[0], Length, @Mic[0]);
  Difference := 0;
  for Index := 0 to MicLengthOf(Ptk) - 1 do
    Difference := Difference or (Mic[Index] xor Frame[OffsetMic + Index]);
  Result := Difference = 0;
end;

function DecryptKeyData(const Ptk: TPtk; var Key: TEapolKey): Boolean;
var
  Plain: array[0..1023] of Byte;
begin
  Result := False;
  if (Key.KeyDataLength < 24) or (Key.KeyDataLength mod 8 <> 0) then
    Exit;
  if not UnwrapAesKey(@Ptk.Kek[0], Ptk.KekLength, @Key.KeyData[0], Key.KeyDataLength, @Plain[0]) then
    Exit;
  Dec(Key.KeyDataLength, 8);
  Move(Plain[0], Key.KeyData[0], Key.KeyDataLength);
  FillChar(Plain, SizeOf(Plain), 0);
  Result := True;
end;

function EncryptKeyData(const Ptk: TPtk; Plain: PByte; PlainLength: Integer; var Key: TEapolKey): Boolean;
var
  Padded: array[0..1023] of Byte;
  Length: Integer;
begin
  Result := False;
  if PlainLength > 1000 then
    Exit;
  Move(Plain^, Padded[0], PlainLength);
  Length := PlainLength;
  { 12.7.2 j): pad with DD then zeros to a multiple of 8, at least 16. }
  if (Length < 16) or (Length mod 8 <> 0) then
  begin
    Padded[Length] := $DD;
    Inc(Length);
    while (Length < 16) or (Length mod 8 <> 0) do
    begin
      Padded[Length] := 0;
      Inc(Length);
    end;
  end;
  if not WrapAesKey(@Ptk.Kek[0], Ptk.KekLength, @Padded[0], Length, @Key.KeyData[0]) then
    Exit;
  Key.KeyDataLength := Length + 8;
  FillChar(Padded, SizeOf(Padded), 0);
  Result := True;
end;

procedure ParseKeyData(Data: PByte; Length: Integer; out Contents: TKeyDataContents);
var
  Position: Integer;
  Identifier, ElementLength: Integer;
  Body: PByte;
begin
  FillChar(Contents, SizeOf(Contents), 0);
  Position := 0;
  while Position + 2 <= Length do
  begin
    Identifier := Data[Position];
    ElementLength := Data[Position + 1];
    { Padding: DD with length 0, then zeros. }
    if (Identifier = $DD) and (ElementLength = 0) then
      Exit;
    if Position + 2 + ElementLength > Length then
      Exit;
    Body := Data + Position + 2;
    if Identifier = 48 then
    begin
      if ElementLength + 2 <= SizeOf(Contents.Rsn) then
      begin
        Contents.RsnLength := ElementLength + 2;
        Move(Data[Position], Contents.Rsn[0], ElementLength + 2);
      end;
    end
    else if Identifier = 244 then
    begin
      if ElementLength + 2 <= SizeOf(Contents.RsnExtension) then
      begin
        Contents.RsnExtensionLength := ElementLength + 2;
        Move(Data[Position], Contents.RsnExtension[0], ElementLength + 2);
      end;
    end
    else if (Identifier = $DD) and (ElementLength >= 4) and (Body[0] = RsnOui[0]) and (Body[1] = RsnOui[1]) and
      (Body[2] = RsnOui[2]) then
      case Body[3] of
        KdeGtk:
          if (ElementLength >= 6 + 16) and (ElementLength - 6 <= 32) then
          begin
            Contents.HasGtk := True;
            Contents.GtkIndex := Body[4] and 3;
            Contents.GtkTransmit := (Body[4] and 4) <> 0;
            Contents.GtkLength := ElementLength - 6;
            Move(Body[6], Contents.Gtk[0], Contents.GtkLength);
          end;
        KdeIgtk:
          if (ElementLength >= 12 + 16) and (ElementLength - 12 <= 32) then
          begin
            Contents.HasIgtk := True;
            Contents.IgtkIndex := Body[4] or (Body[5] shl 8);
            Move(Body[6], Contents.Ipn[0], 6);
            Contents.IgtkLength := ElementLength - 12;
            Move(Body[12], Contents.Igtk[0], Contents.IgtkLength);
          end;
        KdeBigtk:
          if (ElementLength >= 12 + 16) and (ElementLength - 12 <= 32) then
          begin
            Contents.HasBigtk := True;
            Contents.BigtkIndex := Body[4] or (Body[5] shl 8);
            Move(Body[6], Contents.Bipn[0], 6);
            Contents.BigtkLength := ElementLength - 12;
            Move(Body[12], Contents.Bigtk[0], Contents.BigtkLength);
          end;
        KdePmkid:
          if ElementLength >= 20 then
          begin
            Contents.HasPmkid := True;
            Move(Body[4], Contents.Pmkid[0], 16);
          end;
      end;
    Inc(Position, 2 + ElementLength);
  end;
end;

function PutKdeHeader(Output: PByte; Kind: Byte; BodyLength: Integer): Integer;
begin
  Output[0] := $DD;
  Output[1] := 4 + BodyLength;
  Move(RsnOui[0], Output[2], 3);
  Output[5] := Kind;
  Result := 6;
end;

function PutGtkKde(Output: PByte; KeyIndex: Integer; Gtk: PByte; GtkLength: Integer): Integer;
begin
  Result := PutKdeHeader(Output, KdeGtk, 2 + GtkLength);
  Output[6] := (KeyIndex and 3) or 4;
  Output[7] := 0;
  Move(Gtk^, Output[8], GtkLength);
  Inc(Result, 2 + GtkLength);
end;

function PutIgtkKde(Output: PByte; KeyIndex: Integer; Ipn: PByte; Igtk: PByte; IgtkLength: Integer): Integer;
begin
  Result := PutKdeHeader(Output, KdeIgtk, 8 + IgtkLength);
  Output[6] := KeyIndex and $FF;
  Output[7] := KeyIndex shr 8;
  Move(Ipn^, Output[8], 6);
  Move(Igtk^, Output[14], IgtkLength);
  Inc(Result, 8 + IgtkLength);
end;

function PutBigtkKde(Output: PByte; KeyIndex: Integer; Bipn: PByte; Bigtk: PByte; BigtkLength: Integer): Integer;
begin
  Result := PutKdeHeader(Output, KdeBigtk, 8 + BigtkLength);
  Output[6] := KeyIndex and $FF;
  Output[7] := KeyIndex shr 8;
  Move(Bipn^, Output[8], 6);
  Move(Bigtk^, Output[14], BigtkLength);
  Inc(Result, 8 + BigtkLength);
end;

function PutPmkidKde(Output: PByte; const Pmkid: TPmkid): Integer;
begin
  Result := PutKdeHeader(Output, KdePmkid, 16);
  Move(Pmkid[0], Output[6], 16);
  Inc(Result, 16);
end;

end.
