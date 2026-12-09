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

  The attribute numbers follow hostapd/wpa_supplicant's src/wps/wps_defs.h
  (Copyright (c) 2008-2024, Jouni Malinen <j@w1.fi> and contributors),
  used under its BSD licence: redistribution and use in source and
  binary forms, with or without modification, are permitted provided
  that the copyright notice, this list of conditions and the disclaimer
  are retained, and that the names of the copyright holders are not used
  to endorse derived products without permission. THIS SOFTWARE IS
  PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY
  EXPRESS OR IMPLIED WARRANTIES ARE DISCLAIMED.
}

{
  Wi-Fi Simple Configuration (WPS) attributes: a message is a run of
  attributes, each a 16-bit type, a 16-bit length (both big endian) and
  the value. The same attributes make the WSC information element
  (vendor specific, 00-50-F2 type 4) of beacons, probes, associations
  and P2P action frames.
}
unit Wpa.WscAttributes;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils;

const
  WscAttributeApChannel = $1001;
  WscAttributeAssociationState = $1002;
  WscAttributeAuthenticationType = $1003;
  WscAttributeAuthenticationTypeFlags = $1004;
  WscAttributeAuthenticator = $1005;
  WscAttributeConfigMethods = $1008;
  WscAttributeConfigurationError = $1009;
  WscAttributeConnectionTypeFlags = $100D;
  WscAttributeCredential = $100E;
  WscAttributeEncryptionType = $100F;
  WscAttributeEncryptionTypeFlags = $1010;
  WscAttributeDeviceName = $1011;
  WscAttributeDevicePasswordId = $1012;
  WscAttributeEnrolleeHash1 = $1014;
  WscAttributeEnrolleeHash2 = $1015;
  WscAttributeEnrolleeSecretNonce1 = $1016;
  WscAttributeEnrolleeSecretNonce2 = $1017;
  WscAttributeEncryptedSettings = $1018;
  WscAttributeEnrolleeNonce = $101A;
  WscAttributeKeyWrapAuthenticator = $101E;
  WscAttributeMacAddress = $1020;
  WscAttributeManufacturer = $1021;
  WscAttributeMessageType = $1022;
  WscAttributeModelName = $1023;
  WscAttributeModelNumber = $1024;
  WscAttributeNetworkIndex = $1026;
  WscAttributeNetworkKey = $1027;
  WscAttributeOsVersion = $102D;
  WscAttributePublicKey = $1032;
  WscAttributeRegistrarNonce = $1039;
  WscAttributeRequestType = $103A;
  WscAttributeResponseType = $103B;
  WscAttributeRfBands = $103C;
  WscAttributeRegistrarHash1 = $103D;
  WscAttributeRegistrarHash2 = $103E;
  WscAttributeRegistrarSecretNonce1 = $103F;
  WscAttributeRegistrarSecretNonce2 = $1040;
  WscAttributeSelectedRegistrar = $1041;
  WscAttributeSerialNumber = $1042;
  WscAttributeWpsState = $1044;
  WscAttributeSsid = $1045;
  WscAttributeUuidEnrollee = $1047;
  WscAttributeUuidRegistrar = $1048;
  WscAttributeVendorExtension = $1049;
  WscAttributeVersion = $104A;
  WscAttributeSelectedRegistrarConfigMethods = $1053;
  WscAttributePrimaryDeviceType = $1054;

  { Message types. }
  WscMessageBeacon = $01;
  WscMessageProbeRequest = $02;
  WscMessageProbeResponse = $03;
  WscMessageM1 = $04;
  WscMessageM2 = $05;
  WscMessageM2D = $06;
  WscMessageM3 = $07;
  WscMessageM4 = $08;
  WscMessageM5 = $09;
  WscMessageM6 = $0A;
  WscMessageM7 = $0B;
  WscMessageM8 = $0C;
  WscMessageAck = $0D;
  WscMessageNack = $0E;
  WscMessageDone = $0F;

  { Device password IDs. }
  WscPasswordDefaultPin = $0000;
  WscPasswordUserSpecified = $0001;
  WscPasswordPushButton = $0004;
  WscPasswordRegistrarSpecified = $0005;

  { Config methods. }
  WscConfigLabel = $0004;
  WscConfigDisplay = $0008;
  WscConfigPushButton = $0080;
  WscConfigKeypad = $0100;
  WscConfigVirtualPushButton = $0280;
  WscConfigVirtualDisplay = $2008;

  WscAuthenticationOpen = $0001;
  WscAuthenticationWpaPsk = $0002;
  WscAuthenticationWpa2Psk = $0020;
  WscEncryptionNone = $0001;
  WscEncryptionTkip = $0004;
  WscEncryptionAes = $0008;

  { Request types of probe requests. }
  WscRequestEnrolleeInfo = 0;
  WscRequestEnrolleeOpen8021X = 1;
  WscResponseRegistrar = 2;
  WscResponseAccessPoint = 3;

  WscStateNotConfigured = 1;
  WscStateConfigured = 2;

  { The Wi-Fi Alliance's vendor extension (00-37-2A) and its Version2
    sub-element. }
  WscVendorWfa = $00372A;
  WscVersion2 = $20;

  WscElementOui: array[0..3] of Byte = ($00, $50, $F2, $04);

type
  TWscAttribute = record
    AttributeType: Word;
    Value: TBytes;
  end;
  TWscAttributes = array of TWscAttribute;

{ Appending attributes to a message. }
procedure AddWscAttribute(var Message: TBytes; AttributeType: Word; Value: PByte; Count: Integer);
procedure AddWscBytes(var Message: TBytes; AttributeType: Word; const Value: TBytes);
procedure AddWscByte(var Message: TBytes; AttributeType: Word; Value: Byte);
procedure AddWscWord(var Message: TBytes; AttributeType: Word; Value: Word);
procedure AddWscText(var Message: TBytes; AttributeType: Word; const Value: string);
{ Version 0x10 (kept for compatibility) and the vendor extension's Version2. }
procedure AddWscVersion(var Message: TBytes);
procedure AddWscVersion2(var Message: TBytes);

{ False if an attribute runs past the end. }
function ParseWscAttributes(Data: PByte; Count: Integer; out Attributes: TWscAttributes): Boolean;
function ParseWscBytes(const Data: TBytes; out Attributes: TWscAttributes): Boolean;
function FindWscAttribute(const Attributes: TWscAttributes; AttributeType: Word; out Value: TBytes): Boolean;
function WscAttributeWord(const Attributes: TWscAttributes; AttributeType: Word; Default: Word): Word;
function WscAttributeByte(const Attributes: TWscAttributes; AttributeType: Word; Default: Byte): Byte;
function WscAttributeText(const Attributes: TWscAttributes; AttributeType: Word): string;

{ A WSC information element (or several, 251 bytes of attributes each)
  around Attributes. }
function BuildWscElements(const Attributes: TBytes): TBytes;
{ The attributes of the WSC elements among Elements (concatenated);
  False if there is none. }
function WscAttributesOfElements(Elements: PByte; Count: Integer; out Attributes: TBytes): Boolean;

implementation

procedure AddWscAttribute(var Message: TBytes; AttributeType: Word; Value: PByte; Count: Integer);
var
  Position: Integer;
begin
  Position := Length(Message);
  SetLength(Message, Position + 4 + Count);
  Message[Position] := AttributeType shr 8;
  Message[Position + 1] := AttributeType and $FF;
  Message[Position + 2] := Count shr 8;
  Message[Position + 3] := Count and $FF;
  if Count > 0 then
    Move(Value^, Message[Position + 4], Count);
end;

procedure AddWscBytes(var Message: TBytes; AttributeType: Word; const Value: TBytes);
begin
  if Length(Value) > 0 then
    AddWscAttribute(Message, AttributeType, @Value[0], Length(Value))
  else
    AddWscAttribute(Message, AttributeType, nil, 0);
end;

procedure AddWscByte(var Message: TBytes; AttributeType: Word; Value: Byte);
begin
  AddWscAttribute(Message, AttributeType, @Value, 1);
end;

procedure AddWscWord(var Message: TBytes; AttributeType: Word; Value: Word);
var
  Bytes: array[0..1] of Byte;
begin
  Bytes[0] := Value shr 8;
  Bytes[1] := Value and $FF;
  AddWscAttribute(Message, AttributeType, @Bytes[0], 2);
end;

procedure AddWscText(var Message: TBytes; AttributeType: Word; const Value: string);
begin
  AddWscAttribute(Message, AttributeType, PByte(PChar(Value)), Length(Value));
end;

procedure AddWscVersion(var Message: TBytes);
begin
  AddWscByte(Message, WscAttributeVersion, $10);
end;

procedure AddWscVersion2(var Message: TBytes);
const
  Extension: array[0..5] of Byte = ($00, $37, $2A, $00, $01, WscVersion2);
begin
  AddWscAttribute(Message, WscAttributeVendorExtension, @Extension[0], SizeOf(Extension));
end;

function ParseWscAttributes(Data: PByte; Count: Integer; out Attributes: TWscAttributes): Boolean;
var
  Position, ValueLength: Integer;
begin
  Attributes := nil;
  Position := 0;
  while Position + 4 <= Count do
  begin
    ValueLength := (Data[Position + 2] shl 8) or Data[Position + 3];
    if Position + 4 + ValueLength > Count then
      Exit(False);
    SetLength(Attributes, Length(Attributes) + 1);
    Attributes[High(Attributes)].AttributeType := (Data[Position] shl 8) or Data[Position + 1];
    SetLength(Attributes[High(Attributes)].Value, ValueLength);
    if ValueLength > 0 then
      Move(Data[Position + 4], Attributes[High(Attributes)].Value[0], ValueLength);
    Inc(Position, 4 + ValueLength);
  end;
  Result := Position = Count;
end;

function ParseWscBytes(const Data: TBytes; out Attributes: TWscAttributes): Boolean;
begin
  if Length(Data) = 0 then
  begin
    Attributes := nil;
    Exit(True);
  end;
  Result := ParseWscAttributes(@Data[0], Length(Data), Attributes);
end;

function FindWscAttribute(const Attributes: TWscAttributes; AttributeType: Word; out Value: TBytes): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Attributes) do
    if Attributes[Index].AttributeType = AttributeType then
    begin
      Value := Attributes[Index].Value;
      Exit(True);
    end;
  Value := nil;
  Result := False;
end;

function WscAttributeWord(const Attributes: TWscAttributes; AttributeType: Word; Default: Word): Word;
var
  Value: TBytes;
begin
  if FindWscAttribute(Attributes, AttributeType, Value) and (Length(Value) = 2) then
    Result := (Value[0] shl 8) or Value[1]
  else
    Result := Default;
end;

function WscAttributeByte(const Attributes: TWscAttributes; AttributeType: Word; Default: Byte): Byte;
var
  Value: TBytes;
begin
  if FindWscAttribute(Attributes, AttributeType, Value) and (Length(Value) = 1) then
    Result := Value[0]
  else
    Result := Default;
end;

function WscAttributeText(const Attributes: TWscAttributes; AttributeType: Word): string;
var
  Value: TBytes;
begin
  Result := '';
  if FindWscAttribute(Attributes, AttributeType, Value) and (Length(Value) > 0) then
    SetString(Result, PChar(@Value[0]), Length(Value));
end;

function BuildWscElements(const Attributes: TBytes): TBytes;
var
  Position, Piece, Output: Integer;
begin
  Result := nil;
  Position := 0;
  repeat
    Piece := Length(Attributes) - Position;
    if Piece > 251 then
      Piece := 251;
    Output := Length(Result);
    SetLength(Result, Output + 6 + Piece);
    Result[Output] := 221;
    Result[Output + 1] := 4 + Piece;
    Move(WscElementOui[0], Result[Output + 2], 4);
    if Piece > 0 then
      Move(Attributes[Position], Result[Output + 6], Piece);
    Inc(Position, Piece);
  until Position >= Length(Attributes);
end;

function WscAttributesOfElements(Elements: PByte; Count: Integer; out Attributes: TBytes): Boolean;
var
  Position, ElementLength, Output: Integer;
begin
  Attributes := nil;
  Result := False;
  Position := 0;
  while Position + 2 <= Count do
  begin
    ElementLength := Elements[Position + 1];
    if Position + 2 + ElementLength > Count then
      Break;
    if (Elements[Position] = 221) and (ElementLength >= 4) and
      (CompareByte(Elements[Position + 2], WscElementOui[0], 4) = 0) then
    begin
      Output := Length(Attributes);
      SetLength(Attributes, Output + ElementLength - 4);
      if ElementLength > 4 then
        Move(Elements[Position + 6], Attributes[Output], ElementLength - 4);
      Result := True;
    end;
    Inc(Position, 2 + ElementLength);
  end;
end;

end.
