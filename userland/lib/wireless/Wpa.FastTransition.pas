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

  The key derivations follow hostapd/wpa_supplicant's
  src/common/wpa_common.c (Copyright (c) 2002-2019, Jouni Malinen
  <j@w1.fi>), used under its BSD licence: redistribution and use in
  source and binary forms, with or without modification, are permitted
  provided that the copyright notice, this list of conditions and the
  disclaimer are retained, and that the names of the copyright holders
  are not used to endorse derived products without permission. THIS
  SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
  AND ANY EXPRESS OR IMPLIED WARRANTIES ARE DISCLAIMED.
}

{
  Fast BSS transition (802.11r, 802.11-2020 12.7.1.7 and 13): the FT key
  hierarchy - PMK-R0 from the XXKey (the PSK, SAE's PMK or the second
  half of the MSK) with the SSID, mobility domain and R0KH-ID; PMK-R1
  for each R1KH-ID; the PTK from PMK-R1 and both nonces - with PMKR0Name
  and PMKR1Name; the mobility domain element (MDE) and the fast BSS
  transition element (FTE) with its subelements; and the FTE's MIC over
  the station's and access point's addresses, the transaction number,
  RSNE, MDE and FTE (AES-128-CMAC with the KCK). For both sides: the
  wireless service's station and wifisim's access points.

  FT AKMs: 3 (FT over 802.1X), 4 (FT-PSK), 9 (FT-SAE).
}
unit Wpa.FastTransition;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Wpa.Keys;

const
  AkmFt8021X = 3;
  AkmFtPsk = 4;
  AkmFtSae = 9;

  ElementMobilityDomain = 54;
  ElementFastTransition = 55;
  ElementTimeoutInterval = 56;

  FtSubelementR1khId = 1;
  FtSubelementGtk = 2;
  FtSubelementR0khId = 3;
  FtSubelementIgtk = 4;

  { MDE's FT capability: over the DS. }
  FtCapabilityOverDs = $01;

  { Authentication algorithm number of FT. }
  AuthenticationFastTransition = 2;

type
  TPmkName = array[0..15] of Byte;

  TFtKeys = record
    PmkR0: array[0..31] of Byte;
    PmkR0Name: TPmkName;
    PmkR1: array[0..31] of Byte;
    PmkR1Name: TPmkName;
  end;

  TFtElement = record
    Valid: Boolean;
    MicControl: Word;
    Mic: array[0..15] of Byte;
    ANonce: TNonce;
    SNonce: TNonce;
    R1khId: TMacAddress;
    HasR1khId: Boolean;
    R0khId: string;
    { Wrapped (as sent) GTK and IGTK subelements, empty when absent. }
    Gtk: TBytes;
    Igtk: TBytes;
  end;

function IsFtAkm(Akm: LongWord): Boolean;
{ PMK-R0 and PMKR0Name (802.11-2020 12.7.1.7.3). XXKey is 32 bytes. }
procedure DerivePmkR0(XXKey: PByte; Ssid: PByte; SsidLength: Integer; MobilityDomain: Word; const R0khId: string;
  const S0khId: TMacAddress; out Keys: TFtKeys);
{ PMK-R1 and PMKR1Name from Keys.PmkR0 (12.7.1.7.4). }
procedure DerivePmkR1(var Keys: TFtKeys; const R1khId, S1khId: TMacAddress);
{ The PTK of FT (12.7.1.7.5): KDF(PMK-R1, "FT-PTK", SNonce || ANonce ||
  BSSID || STA-ADDR). }
procedure DeriveFtPtk(constref Keys: TFtKeys; Cipher: LongWord; const SNonce, ANonce: TNonce;
  const Bssid, StationAddress: TMacAddress; out Ptk: TPtk);

function BuildMobilityDomainElement(MobilityDomain: Word; Capability: Byte): TBytes;
function ParseMobilityDomainElement(Element: PByte; out MobilityDomain: Word; out Capability: Byte): Boolean;
{ An FTE with ElementCount (the MIC Control's count; 0 outside the MIC'd
  frames), the MIC (zero to fill in later), the nonces, R1KH-ID (when
  HasR1khId), R0KH-ID, and wrapped GTK/IGTK subelements. }
function BuildFtElement(constref Element: TFtElement; ElementCount: Byte): TBytes;
function ParseFtElement(Data: PByte; Length: Integer; out Element: TFtElement): Boolean;
{ The FTE's MIC (16 bytes): AES-128-CMAC(KCK, STA || AP || Sequence ||
  RSNE || MDE || FTE with a zero MIC [|| RSNXE]). }
procedure ComputeFtMic(constref Ptk: TPtk; const StationAddress, Bssid: TMacAddress; Sequence: Byte;
  const Rsne, Mde, Fte, Rsnxe: TBytes; Mic: PByte);
{ The GTK subelement (key info, key length, RSC, wrapped key) and the
  IGTK subelement; and back. }
function WrapFtGtk(constref Ptk: TPtk; KeyIndex: Integer; Gtk: PByte; GtkLength: Integer; Rsc: PByte): TBytes;
function UnwrapFtGtk(constref Ptk: TPtk; const Subelement: TBytes; out KeyIndex: Integer; Gtk: PByte;
  out GtkLength: Integer; Rsc: PByte): Boolean;
function WrapFtIgtk(constref Ptk: TPtk; KeyIndex: Integer; Ipn: PByte; Igtk: PByte; IgtkLength: Integer): TBytes;
function UnwrapFtIgtk(constref Ptk: TPtk; const Subelement: TBytes; out KeyIndex: Integer; Ipn: PByte; Igtk: PByte;
  out IgtkLength: Integer): Boolean;

implementation

uses
  Crypto.Digests,
  Crypto.AesCmac,
  Crypto.AesKeyWrap;

function IsFtAkm(Akm: LongWord): Boolean;
begin
  Result := Akm in [AkmFt8021X, AkmFtPsk, AkmFtSae];
end;

procedure DerivePmkR0(XXKey: PByte; Ssid: PByte; SsidLength: Integer; MobilityDomain: Word; const R0khId: string;
  const S0khId: TMacAddress; out Keys: TFtKeys);
var
  Data: array[0..1 + 32 + 2 + 1 + 48 + 6 - 1] of Byte;
  Position: Integer;
  KeyData: array[0..47] of Byte;
  Name: array[0..21] of Byte;
  Digest: TDigestOutput;
begin
  FillChar(Keys, SizeOf(Keys), 0);
  Position := 0;
  Data[Position] := SsidLength;
  Move(Ssid^, Data[1], SsidLength);
  Inc(Position, 1 + SsidLength);
  Data[Position] := MobilityDomain and $FF;
  Data[Position + 1] := MobilityDomain shr 8;
  Inc(Position, 2);
  Data[Position] := Length(R0khId);
  if R0khId <> '' then
    Move(R0khId[1], Data[Position + 1], Length(R0khId));
  Inc(Position, 1 + Length(R0khId));
  Move(S0khId[0], Data[Position], 6);
  Inc(Position, 6);
  KdfHash(32, XXKey, 32, 'FT-R0', @Data[0], Position, @KeyData[0], 8 * 48);
  Move(KeyData[0], Keys.PmkR0[0], 32);
  { PMKR0Name = Truncate-128(SHA-256("FT-R0N" || PMK-R0Name-Salt)). }
  Move(PChar('FT-R0N')^, Name[0], 6);
  Move(KeyData[32], Name[6], 16);
  ComputeDigest(DigestSha256, @Name[0], 22, Digest);
  Move(Digest[0], Keys.PmkR0Name[0], 16);
  FillChar(KeyData, SizeOf(KeyData), 0);
end;

procedure DerivePmkR1(var Keys: TFtKeys; const R1khId, S1khId: TMacAddress);
var
  Data: array[0..11] of Byte;
  Name: array[0..6 + 16 + 12 - 1] of Byte;
  Digest: TDigestOutput;
begin
  Move(R1khId[0], Data[0], 6);
  Move(S1khId[0], Data[6], 6);
  KdfHash(32, @Keys.PmkR0[0], 32, 'FT-R1', @Data[0], 12, @Keys.PmkR1[0], 256);
  Move(PChar('FT-R1N')^, Name[0], 6);
  Move(Keys.PmkR0Name[0], Name[6], 16);
  Move(Data[0], Name[22], 12);
  ComputeDigest(DigestSha256, @Name[0], SizeOf(Name), Digest);
  Move(Digest[0], Keys.PmkR1Name[0], 16);
end;

procedure DeriveFtPtk(constref Keys: TFtKeys; Cipher: LongWord; const SNonce, ANonce: TNonce;
  const Bssid, StationAddress: TMacAddress; out Ptk: TPtk);
var
  Data: array[0..75] of Byte;
  Output: array[0..MaximumPtkBytes - 1] of Byte;
  Total: Integer;
begin
  FillChar(Ptk, SizeOf(Ptk), 0);
  Move(SNonce[0], Data[0], 32);
  Move(ANonce[0], Data[32], 32);
  Move(Bssid[0], Data[64], 6);
  Move(StationAddress[0], Data[70], 6);
  Ptk.KckLength := 16;
  Ptk.KekLength := 16;
  Ptk.MicLength := 16;
  Ptk.TkLength := CipherKeyLength(Cipher);
  if Ptk.TkLength = 0 then
    Ptk.TkLength := 16;
  Total := Ptk.KckLength + Ptk.KekLength + Ptk.TkLength;
  KdfHash(32, @Keys.PmkR1[0], 32, 'FT-PTK', @Data[0], 76, @Output[0], 8 * Total);
  Move(Output[0], Ptk.Kck[0], 16);
  Move(Output[16], Ptk.Kek[0], 16);
  Move(Output[32], Ptk.Tk[0], Ptk.TkLength);
  FillChar(Output, SizeOf(Output), 0);
end;

function BuildMobilityDomainElement(MobilityDomain: Word; Capability: Byte): TBytes;
begin
  Result := nil;
  SetLength(Result, 5);
  Result[0] := ElementMobilityDomain;
  Result[1] := 3;
  Result[2] := MobilityDomain and $FF;
  Result[3] := MobilityDomain shr 8;
  Result[4] := Capability;
end;

function ParseMobilityDomainElement(Element: PByte; out MobilityDomain: Word; out Capability: Byte): Boolean;
begin
  Result := (Element <> nil) and (Element[0] = ElementMobilityDomain) and (Element[1] >= 3);
  MobilityDomain := 0;
  Capability := 0;
  if Result then
  begin
    MobilityDomain := Element[2] or (Element[3] shl 8);
    Capability := Element[4];
  end;
end;

procedure AppendBytes(var Output: TBytes; Data: PByte; Count: Integer);
var
  Position: Integer;
begin
  Position := Length(Output);
  SetLength(Output, Position + Count);
  if Count > 0 then
    Move(Data^, Output[Position], Count);
end;

procedure AppendSubelement(var Output: TBytes; Identifier: Byte; Data: PByte; Count: Integer);
var
  Header: array[0..1] of Byte;
begin
  Header[0] := Identifier;
  Header[1] := Count;
  AppendBytes(Output, @Header[0], 2);
  AppendBytes(Output, Data, Count);
end;

function BuildFtElement(constref Element: TFtElement; ElementCount: Byte): TBytes;
var
  Body: TBytes;
  Control: array[0..1] of Byte;
begin
  Body := nil;
  Control[0] := 0;
  Control[1] := ElementCount;
  AppendBytes(Body, @Control[0], 2);
  AppendBytes(Body, @Element.Mic[0], 16);
  AppendBytes(Body, @Element.ANonce[0], 32);
  AppendBytes(Body, @Element.SNonce[0], 32);
  if Element.HasR1khId then
    AppendSubelement(Body, FtSubelementR1khId, @Element.R1khId[0], 6);
  if Length(Element.Gtk) > 0 then
    AppendSubelement(Body, FtSubelementGtk, @Element.Gtk[0], Length(Element.Gtk));
  if Element.R0khId <> '' then
    AppendSubelement(Body, FtSubelementR0khId, @Element.R0khId[1], Length(Element.R0khId));
  if Length(Element.Igtk) > 0 then
    AppendSubelement(Body, FtSubelementIgtk, @Element.Igtk[0], Length(Element.Igtk));
  Result := nil;
  SetLength(Result, 2 + Length(Body));
  Result[0] := ElementFastTransition;
  Result[1] := Length(Body);
  Move(Body[0], Result[2], Length(Body));
end;

function ParseFtElement(Data: PByte; Length: Integer; out Element: TFtElement): Boolean;
var
  Position, Count: Integer;
begin
  Element := Default(TFtElement);
  Result := False;
  if (Data = nil) or (Length < 2 + 82) or (Data[0] <> ElementFastTransition) or (Data[1] + 2 > Length) or
    (Data[1] < 82) then
    Exit;
  Element.MicControl := Data[2] or (Data[3] shl 8);
  Move(Data[4], Element.Mic[0], 16);
  Move(Data[20], Element.ANonce[0], 32);
  Move(Data[52], Element.SNonce[0], 32);
  Position := 84;
  while Position + 2 <= Data[1] + 2 do
  begin
    Count := Data[Position + 1];
    if Position + 2 + Count > Data[1] + 2 then
      Exit;
    case Data[Position] of
      FtSubelementR1khId:
        if Count = 6 then
        begin
          Move(Data[Position + 2], Element.R1khId[0], 6);
          Element.HasR1khId := True;
        end;
      FtSubelementR0khId:
        SetString(Element.R0khId, PChar(@Data[Position + 2]), Count);
      FtSubelementGtk:
        begin
          SetLength(Element.Gtk, Count);
          Move(Data[Position + 2], Element.Gtk[0], Count);
        end;
      FtSubelementIgtk:
        begin
          SetLength(Element.Igtk, Count);
          Move(Data[Position + 2], Element.Igtk[0], Count);
        end;
    end;
    Inc(Position, 2 + Count);
  end;
  Element.Valid := True;
  Result := True;
end;

procedure ComputeFtMic(constref Ptk: TPtk; const StationAddress, Bssid: TMacAddress; Sequence: Byte;
  const Rsne, Mde, Fte, Rsnxe: TBytes; Mic: PByte);
var
  Data, Zeroed: TBytes;
begin
  Data := nil;
  AppendBytes(Data, @StationAddress[0], 6);
  AppendBytes(Data, @Bssid[0], 6);
  AppendBytes(Data, @Sequence, 1);
  if Length(Rsne) > 0 then
    AppendBytes(Data, @Rsne[0], Length(Rsne));
  if Length(Mde) > 0 then
    AppendBytes(Data, @Mde[0], Length(Mde));
  Zeroed := Copy(Fte, 0, Length(Fte));
  if Length(Zeroed) >= 20 then
    FillChar(Zeroed[4], 16, 0);
  if Length(Zeroed) > 0 then
    AppendBytes(Data, @Zeroed[0], Length(Zeroed));
  if Length(Rsnxe) > 0 then
    AppendBytes(Data, @Rsnxe[0], Length(Rsnxe));
  ComputeAesCmac(@Ptk.Kck[0], 16, @Data[0], Length(Data), Mic);
end;

{ GTK subelement: Key Info (2: key index), Key Length (1), RSC (8),
  Wrapped Key (the key padded to a multiple of 8, at least 16, wrapped
  with the KEK). }
function WrapFtGtk(constref Ptk: TPtk; KeyIndex: Integer; Gtk: PByte; GtkLength: Integer; Rsc: PByte): TBytes;
var
  Plain: array[0..39] of Byte;
  PlainLength: Integer;
begin
  FillChar(Plain, SizeOf(Plain), 0);
  Move(Gtk^, Plain[0], GtkLength);
  PlainLength := GtkLength;
  if (PlainLength < 16) or (PlainLength mod 8 <> 0) then
  begin
    Plain[PlainLength] := $DD;
    PlainLength := ((PlainLength + 1 + 7) div 8) * 8;
    if PlainLength < 16 then
      PlainLength := 16;
  end;
  Result := nil;
  SetLength(Result, 11 + PlainLength + 8);
  FillChar(Result[0], Length(Result), 0);
  Result[0] := KeyIndex and 3;
  Result[1] := 0;
  Result[2] := GtkLength;
  if Rsc <> nil then
    Move(Rsc^, Result[3], 8);
  WrapAesKey(@Ptk.Kek[0], Ptk.KekLength, @Plain[0], PlainLength, @Result[11]);
  FillChar(Plain, SizeOf(Plain), 0);
end;

function UnwrapFtGtk(constref Ptk: TPtk; const Subelement: TBytes; out KeyIndex: Integer; Gtk: PByte;
  out GtkLength: Integer; Rsc: PByte): Boolean;
var
  Plain: array[0..63] of Byte;
  WrappedLength: Integer;
begin
  Result := False;
  KeyIndex := 0;
  GtkLength := 0;
  if Length(Subelement) < 11 + 24 then
    Exit;
  WrappedLength := Length(Subelement) - 11;
  if (WrappedLength mod 8 <> 0) or (WrappedLength - 8 > SizeOf(Plain)) then
    Exit;
  if not UnwrapAesKey(@Ptk.Kek[0], Ptk.KekLength, @Subelement[11], WrappedLength, @Plain[0]) then
    Exit;
  KeyIndex := Subelement[0] and 3;
  GtkLength := Subelement[2];
  if (GtkLength = 0) or (GtkLength > 32) or (GtkLength > WrappedLength - 8) then
    Exit;
  Move(Plain[0], Gtk^, GtkLength);
  if Rsc <> nil then
    Move(Subelement[3], Rsc^, 8);
  FillChar(Plain, SizeOf(Plain), 0);
  Result := True;
end;

{ IGTK subelement: Key ID (2), IPN (6), Key Length (1), Wrapped Key. }
function WrapFtIgtk(constref Ptk: TPtk; KeyIndex: Integer; Ipn: PByte; Igtk: PByte; IgtkLength: Integer): TBytes;
begin
  Result := nil;
  SetLength(Result, 9 + IgtkLength + 8);
  Result[0] := KeyIndex and $FF;
  Result[1] := KeyIndex shr 8;
  Move(Ipn^, Result[2], 6);
  Result[8] := IgtkLength;
  WrapAesKey(@Ptk.Kek[0], Ptk.KekLength, Igtk, IgtkLength, @Result[9]);
end;

function UnwrapFtIgtk(constref Ptk: TPtk; const Subelement: TBytes; out KeyIndex: Integer; Ipn: PByte; Igtk: PByte;
  out IgtkLength: Integer): Boolean;
begin
  Result := False;
  KeyIndex := 0;
  IgtkLength := 0;
  if Length(Subelement) < 9 + 24 then
    Exit;
  IgtkLength := Subelement[8];
  if (IgtkLength <> Length(Subelement) - 9 - 8) or (IgtkLength > 32) then
    Exit;
  KeyIndex := Subelement[0] or (Subelement[1] shl 8);
  Move(Subelement[2], Ipn^, 6);
  Result := UnwrapAesKey(@Ptk.Kek[0], Ptk.KekLength, @Subelement[9], IgtkLength + 8, Igtk);
end;

end.
