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

  Written after hostapd/wpa_supplicant's src/wps/wps_enrollee.c and
  wps_registrar.c (Copyright (c) 2008-2024, Jouni Malinen <j@w1.fi> and
  contributors), used under their BSD licence: redistribution and use in
  source and binary forms, with or without modification, are permitted
  provided that the copyright notice, this list of conditions and the
  disclaimer are retained, and that the names of the copyright holders
  are not used to endorse derived products without permission. THIS
  SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
  AND ANY EXPRESS OR IMPLIED WARRANTIES ARE DISCLAIMED.
}

{
  The WPS registration protocol (Wi-Fi Simple Configuration 2.0, section
  8), messages M1 to M8, as the enrollee (the device that joins) and as
  the registrar (the access point or P2P group owner that hands out the
  network's credential):

    E -> R  M1: nonce N1, the enrollee's public key and description
    R -> E  M2: nonce N2, the registrar's public key       (keys derived)
    E -> R  M3: E-Hash1, E-Hash2 (commitments to both halves of the PIN)
    R -> E  M4: R-Hash1, R-Hash2, {R-S1}       (E checks the first half)
    E -> R  M5: {E-S1}                          (R checks the first half)
    R -> E  M6: {R-S2}                         (E checks the second half)
    E -> R  M7: {E-S2}                         (R checks the second half)
    R -> E  M8: {the credential: SSID, authentication, key}
    E -> R  WSC_Done

  Each message from M2 on ends with an Authenticator over the previous
  message and itself; {} is the Encrypted Settings. A side that finds
  the other did not know the PIN sends WSC_NACK.
}
unit Wpa.WpsRegistration;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Wpa.Keys,
  Wpa.WscAttributes,
  Wpa.WpsKeys;

const
  { Configuration errors (in WSC_NACK). }
  WscErrorNone = 0;
  WscErrorDecryptionCrc = 2;
  WscErrorMessageTimeout = 16;
  WscErrorDevicePasswordAuthentication = 18;

type
  TWpsDeviceInfo = record
    Uuid: array[0..15] of Byte;
    Name: string;
    Manufacturer: string;
    ModelName: string;
    ModelNumber: string;
    SerialNumber: string;
    { Category (2 bytes), OUI (4), subcategory (2). }
    PrimaryDeviceType: array[0..7] of Byte;
    ConfigMethods: Word;
    RfBands: Byte;
  end;

  { A network's credential (M8). }
  TWpsCredential = record
    Ssid: string;
    AuthenticationType: Word;
    EncryptionType: Word;
    NetworkKey: string;
  end;

  TWpsOutcome = (WpsContinue, WpsSucceeded, WpsFailed);

  TWpsSession = class
  protected
    FInfo: TWpsDeviceInfo;
    FPassword: string;
    FPasswordId: Word;
    FPair: TWpsKeyPair;
    FKeys: TWpsSessionKeys;
    FEnrolleeNonce: TWpsNonce;
    FRegistrarNonce: TWpsNonce;
    FEnrolleePublic: TWpsPublicKey;
    FRegistrarPublic: TWpsPublicKey;
    FEnrolleeAddress: TMacAddress;
    FFirstSecret, FSecondSecret: TWpsNonce;
    FPeerHash1, FPeerHash2: TWpsHash;
    { The last message received and sent (for the Authenticators). }
    FLastSent: TBytes;
    FLastReceived: TBytes;
    FFailure: string;
    FConfigurationError: Word;
    FPeerName: string;
    function AuthenticatorValid(const Message: TBytes): Boolean;
    procedure FinishMessage(var Message: TBytes);
    function BuildNack(Error: Word): TBytes;
    function Fail(const Why: string; out Reply: TBytes; Error: Word = WscErrorNone): TWpsOutcome;
    procedure AddDeviceAttributes(var Message: TBytes);
    function TakeSecret(const Attributes: TWscAttributes; AttributeType: Word; out Secret: TWpsNonce): Boolean;
  public
    constructor Create(const Info: TWpsDeviceInfo; const Password: string; PasswordId: Word);
    destructor Destroy; override;
    { Why the protocol failed. }
    property Failure: string read FFailure;
    property ConfigurationError: Word read FConfigurationError;
    { The other side's device name (from M1 or M2). }
    property PeerName: string read FPeerName;
  end;

  TWpsEnrollee = class(TWpsSession)
  private
    FState: Integer;
    FCredential: TWpsCredential;
  public
    constructor Create(const Info: TWpsDeviceInfo; const Address: TMacAddress; const Password: string;
      PasswordId: Word);
    function BuildM1: TBytes;
    { A message from the registrar; Reply: the next message (M3, M5, M7,
      WSC_Done or WSC_NACK). WpsSucceeded once M8 gave the credential. }
    function HandleMessage(const Message: TBytes; out Reply: TBytes): TWpsOutcome;
    property Credential: TWpsCredential read FCredential;
  end;

  TWpsRegistrar = class(TWpsSession)
  private
    FState: Integer;
    FCredential: TWpsCredential;
  public
    constructor Create(const Info: TWpsDeviceInfo; const Password: string; PasswordId: Word;
      const Credential: TWpsCredential);
    { A message from the enrollee; Reply: M2, M4, M6, M8 or WSC_NACK.
      WpsSucceeded on WSC_Done. }
    function HandleMessage(const Message: TBytes; out Reply: TBytes): TWpsOutcome;
    property EnrolleeAddress: TMacAddress read FEnrolleeAddress;
  end;

{ A UUID made from the device's address (stable across boots). }
procedure MakeWpsUuid(const Address: TMacAddress; out Uuid: array of Byte);
{ This system's description in WPS (a computer, "FreePascalOS"). }
function DefaultWpsDeviceInfo(const Address: TMacAddress; const Name: string): TWpsDeviceInfo;
{ The message type of a WSC message (0 if none). }
function WscMessageType(const Message: TBytes): Byte;
{ The credential of a credential attribute's value. }
function ParseWpsCredential(const Value: TBytes; out Credential: TWpsCredential): Boolean;

implementation

uses
  Crypto.Digests,
  Crypto.Random;

const
  EnrolleeAwaitingM2 = 0;
  EnrolleeAwaitingM4 = 1;
  EnrolleeAwaitingM6 = 2;
  EnrolleeAwaitingM8 = 3;
  EnrolleeDone = 4;

  RegistrarAwaitingM1 = 0;
  RegistrarAwaitingM3 = 1;
  RegistrarAwaitingM5 = 2;
  RegistrarAwaitingM7 = 3;
  RegistrarAwaitingDone = 4;
  RegistrarDone = 5;

procedure MakeWpsUuid(const Address: TMacAddress; out Uuid: array of Byte);
var
  Digest: TDigestOutput;
  Name: array[0..15] of Byte;
const
  Prefix: array[0..9] of Byte = (Ord('F'), Ord('P'), Ord('O'), Ord('S'), Ord('-'), Ord('W'), Ord('P'), Ord('S'),
    Ord('-'), Ord('1'));
begin
  Move(Prefix[0], Name[0], 10);
  Move(Address[0], Name[10], 6);
  ComputeDigest(DigestSha256, @Name[0], 16, Digest);
  Move(Digest[0], Uuid[0], 16);
  { Version 5 (name based), RFC 4122 variant. }
  Uuid[6] := (Uuid[6] and $0F) or $50;
  Uuid[8] := (Uuid[8] and $3F) or $80;
end;

function DefaultWpsDeviceInfo(const Address: TMacAddress; const Name: string): TWpsDeviceInfo;
const
  { Computer (1), Wi-Fi Alliance OUI 00-50-F2-04, PC (1). }
  Computer: array[0..7] of Byte = ($00, $01, $00, $50, $F2, $04, $00, $01);
begin
  Result := Default(TWpsDeviceInfo);
  MakeWpsUuid(Address, Result.Uuid);
  Result.Name := Name;
  Result.Manufacturer := 'FreePascalOS';
  Result.ModelName := 'FreePascalOS';
  Result.ModelNumber := '1';
  Result.SerialNumber := '1';
  Move(Computer[0], Result.PrimaryDeviceType[0], 8);
  Result.ConfigMethods := WscConfigDisplay or WscConfigKeypad or WscConfigVirtualPushButton;
  Result.RfBands := 1;
end;

function WscMessageType(const Message: TBytes): Byte;
var
  Attributes: TWscAttributes;
begin
  if not ParseWscBytes(Message, Attributes) then
    Exit(0);
  Result := WscAttributeByte(Attributes, WscAttributeMessageType, 0);
end;

function ParseWpsCredential(const Value: TBytes; out Credential: TWpsCredential): Boolean;
var
  Attributes: TWscAttributes;
  Bytes: TBytes;
begin
  Credential := Default(TWpsCredential);
  if not ParseWscBytes(Value, Attributes) or not FindWscAttribute(Attributes, WscAttributeSsid, Bytes) then
    Exit(False);
  Credential.Ssid := WscAttributeText(Attributes, WscAttributeSsid);
  Credential.AuthenticationType := WscAttributeWord(Attributes, WscAttributeAuthenticationType, 0);
  Credential.EncryptionType := WscAttributeWord(Attributes, WscAttributeEncryptionType, 0);
  Credential.NetworkKey := WscAttributeText(Attributes, WscAttributeNetworkKey);
  { A passphrase may come with a trailing NUL. }
  while (Credential.NetworkKey <> '') and (Credential.NetworkKey[Length(Credential.NetworkKey)] = #0) do
    SetLength(Credential.NetworkKey, Length(Credential.NetworkKey) - 1);
  Result := (Credential.Ssid <> '') and (Length(Credential.Ssid) <= 32);
end;

{ --- The common part ------------------------------------------------------ }

constructor TWpsSession.Create(const Info: TWpsDeviceInfo; const Password: string; PasswordId: Word);
begin
  inherited Create;
  FInfo := Info;
  FPassword := Password;
  FPasswordId := PasswordId;
end;

destructor TWpsSession.Destroy;
begin
  FillChar(FPair, SizeOf(FPair), 0);
  FillChar(FKeys, SizeOf(FKeys), 0);
  FillChar(FFirstSecret, SizeOf(FFirstSecret), 0);
  FillChar(FSecondSecret, SizeOf(FSecondSecret), 0);
  inherited Destroy;
end;

function TWpsSession.AuthenticatorValid(const Message: TBytes): Boolean;
var
  Expected: array[0..WpsAuthenticatorBytes - 1] of Byte;
  Body: TBytes;
  Position: Integer;
begin
  Position := Length(Message) - 4 - WpsAuthenticatorBytes;
  if (Position < 0) or (Message[Position] <> $10) or (Message[Position + 1] <> $05) or (Message[Position + 2] <> 0) or
    (Message[Position + 3] <> WpsAuthenticatorBytes) then
    Exit(False);
  Body := Copy(Message, 0, Position);
  ComputeWpsAuthenticator(FKeys, FLastSent, Body, @Expected[0]);
  Result := CompareByte(Expected[0], Message[Position + 4], WpsAuthenticatorBytes) = 0;
end;

procedure TWpsSession.FinishMessage(var Message: TBytes);
var
  Authenticator: array[0..WpsAuthenticatorBytes - 1] of Byte;
begin
  ComputeWpsAuthenticator(FKeys, FLastReceived, Message, @Authenticator[0]);
  AddWscAttribute(Message, WscAttributeAuthenticator, @Authenticator[0], WpsAuthenticatorBytes);
end;

function TWpsSession.BuildNack(Error: Word): TBytes;
begin
  Result := nil;
  AddWscVersion(Result);
  AddWscByte(Result, WscAttributeMessageType, WscMessageNack);
  AddWscAttribute(Result, WscAttributeEnrolleeNonce, @FEnrolleeNonce[0], WpsNonceBytes);
  AddWscAttribute(Result, WscAttributeRegistrarNonce, @FRegistrarNonce[0], WpsNonceBytes);
  AddWscWord(Result, WscAttributeConfigurationError, Error);
  AddWscVersion2(Result);
end;

function TWpsSession.Fail(const Why: string; out Reply: TBytes; Error: Word): TWpsOutcome;
begin
  FFailure := Why;
  if FConfigurationError = 0 then
    FConfigurationError := Error;
  Reply := BuildNack(Error);
  Result := WpsFailed;
end;

procedure TWpsSession.AddDeviceAttributes(var Message: TBytes);
begin
  AddWscWord(Message, WscAttributeAuthenticationTypeFlags, WscAuthenticationOpen or WscAuthenticationWpa2Psk);
  AddWscWord(Message, WscAttributeEncryptionTypeFlags, WscEncryptionNone or WscEncryptionAes);
  AddWscByte(Message, WscAttributeConnectionTypeFlags, 1);
  AddWscWord(Message, WscAttributeConfigMethods, FInfo.ConfigMethods);
end;

function TWpsSession.TakeSecret(const Attributes: TWscAttributes; AttributeType: Word; out Secret: TWpsNonce): Boolean;
var
  Encrypted, Settings: TBytes;
  Inner: TWscAttributes;
  Value: TBytes;
begin
  FillChar(Secret, SizeOf(Secret), 0);
  Result := FindWscAttribute(Attributes, WscAttributeEncryptedSettings, Encrypted) and
    DecryptWpsSettings(FKeys, Encrypted, Settings) and ParseWscBytes(Settings, Inner) and
    FindWscAttribute(Inner, AttributeType, Value) and (Length(Value) = WpsNonceBytes);
  if Result then
    Move(Value[0], Secret[0], WpsNonceBytes);
end;

{ --- The enrollee ------------------------------------------------------- }

constructor TWpsEnrollee.Create(const Info: TWpsDeviceInfo; const Address: TMacAddress; const Password: string;
  PasswordId: Word);
begin
  inherited Create(Info, Password, PasswordId);
  FEnrolleeAddress := Address;
end;

function TWpsEnrollee.BuildM1: TBytes;
var
  OsVersion: array[0..3] of Byte = ($80, 0, 0, 1);
begin
  RandomBytes(@FEnrolleeNonce[0], WpsNonceBytes);
  GenerateWpsKeyPair(FPair);
  FEnrolleePublic := FPair.PublicKey;
  Result := nil;
  AddWscVersion(Result);
  AddWscByte(Result, WscAttributeMessageType, WscMessageM1);
  AddWscAttribute(Result, WscAttributeUuidEnrollee, @FInfo.Uuid[0], 16);
  AddWscAttribute(Result, WscAttributeMacAddress, @FEnrolleeAddress[0], 6);
  AddWscAttribute(Result, WscAttributeEnrolleeNonce, @FEnrolleeNonce[0], WpsNonceBytes);
  AddWscAttribute(Result, WscAttributePublicKey, @FEnrolleePublic[0], WpsPublicKeyBytes);
  AddDeviceAttributes(Result);
  AddWscByte(Result, WscAttributeWpsState, WscStateNotConfigured);
  AddWscText(Result, WscAttributeManufacturer, FInfo.Manufacturer);
  AddWscText(Result, WscAttributeModelName, FInfo.ModelName);
  AddWscText(Result, WscAttributeModelNumber, FInfo.ModelNumber);
  AddWscText(Result, WscAttributeSerialNumber, FInfo.SerialNumber);
  AddWscAttribute(Result, WscAttributePrimaryDeviceType, @FInfo.PrimaryDeviceType[0], 8);
  AddWscText(Result, WscAttributeDeviceName, FInfo.Name);
  AddWscByte(Result, WscAttributeRfBands, FInfo.RfBands);
  AddWscWord(Result, WscAttributeAssociationState, 0);
  AddWscWord(Result, WscAttributeDevicePasswordId, FPasswordId);
  AddWscWord(Result, WscAttributeConfigurationError, 0);
  AddWscAttribute(Result, WscAttributeOsVersion, @OsVersion[0], 4);
  AddWscVersion2(Result);
  FLastSent := Result;
  FState := EnrolleeAwaitingM2;
end;

function TWpsEnrollee.HandleMessage(const Message: TBytes; out Reply: TBytes): TWpsOutcome;
var
  Attributes, Inner: TWscAttributes;
  Value, Encrypted, Settings, Inside: TBytes;
  Kind: Byte;
  Shared: TWpsPublicKey;
  Hash: TWpsHash;
  PeerSecret: TWpsNonce;
begin
  Reply := nil;
  if not ParseWscBytes(Message, Attributes) then
    Exit(Fail('a malformed message', Reply));
  Kind := WscAttributeByte(Attributes, WscAttributeMessageType, 0);
  if Kind = WscMessageNack then
  begin
    FConfigurationError := WscAttributeWord(Attributes, WscAttributeConfigurationError, 0);
    FFailure := Format('the registrar refused (configuration error %d)', [FConfigurationError]);
    Exit(WpsFailed);
  end;
  if Kind = WscMessageM2D then
  begin
    FFailure := 'the registrar has no password for us (M2D)';
    Reply := BuildNack(WscErrorNone);
    Exit(WpsFailed);
  end;
  { Every message names our nonce. }
  if not FindWscAttribute(Attributes, WscAttributeEnrolleeNonce, Value) or (Length(Value) <> WpsNonceBytes) or
    (CompareByte(Value[0], FEnrolleeNonce[0], WpsNonceBytes) <> 0) then
    Exit(Fail('a message for another enrollee', Reply));
  case FState of
    EnrolleeAwaitingM2:
      begin
        if Kind <> WscMessageM2 then
          Exit(Fail(Format('message %d where M2 was expected', [Kind]), Reply));
        if not FindWscAttribute(Attributes, WscAttributeRegistrarNonce, Value) or (Length(Value) <> WpsNonceBytes) then
          Exit(Fail('M2 without the registrar''s nonce', Reply));
        Move(Value[0], FRegistrarNonce[0], WpsNonceBytes);
        if not FindWscAttribute(Attributes, WscAttributePublicKey, Value) or (Length(Value) <> WpsPublicKeyBytes) then
          Exit(Fail('M2 without a public key', Reply));
        Move(Value[0], FRegistrarPublic[0], WpsPublicKeyBytes);
        FPeerName := WscAttributeText(Attributes, WscAttributeDeviceName);
        if not ComputeWpsSharedSecret(FPair, @FRegistrarPublic[0], Shared) then
          Exit(Fail('the registrar''s public key is not valid', Reply));
        DeriveWpsSessionKeys(Shared, FEnrolleeNonce, FEnrolleeAddress, FRegistrarNonce, FKeys);
        FillChar(Shared, SizeOf(Shared), 0);
        if not AuthenticatorValid(Message) then
          Exit(Fail('M2''s authenticator does not check', Reply));
        DeriveWpsPsks(FKeys, FPassword);
        FLastReceived := Message;
        RandomBytes(@FFirstSecret[0], WpsNonceBytes);
        RandomBytes(@FSecondSecret[0], WpsNonceBytes);
        AddWscVersion(Reply);
        AddWscByte(Reply, WscAttributeMessageType, WscMessageM3);
        AddWscAttribute(Reply, WscAttributeRegistrarNonce, @FRegistrarNonce[0], WpsNonceBytes);
        ComputeWpsHash(FKeys, @FFirstSecret[0], @FKeys.Psk1[0], FEnrolleePublic, FRegistrarPublic, Hash);
        AddWscAttribute(Reply, WscAttributeEnrolleeHash1, @Hash[0], WpsHashBytes);
        ComputeWpsHash(FKeys, @FSecondSecret[0], @FKeys.Psk2[0], FEnrolleePublic, FRegistrarPublic, Hash);
        AddWscAttribute(Reply, WscAttributeEnrolleeHash2, @Hash[0], WpsHashBytes);
        AddWscVersion2(Reply);
        FinishMessage(Reply);
        FState := EnrolleeAwaitingM4;
      end;
    EnrolleeAwaitingM4, EnrolleeAwaitingM6:
      begin
        if ((FState = EnrolleeAwaitingM4) and (Kind <> WscMessageM4)) or
          ((FState = EnrolleeAwaitingM6) and (Kind <> WscMessageM6)) then
          Exit(Fail(Format('message %d out of order', [Kind]), Reply));
        if not AuthenticatorValid(Message) then
          Exit(Fail('the registrar''s authenticator does not check', Reply));
        if FState = EnrolleeAwaitingM4 then
        begin
          if not FindWscAttribute(Attributes, WscAttributeRegistrarHash1, Value) or (Length(Value) <> WpsHashBytes) then
            Exit(Fail('M4 without R-Hash1', Reply));
          Move(Value[0], FPeerHash1[0], WpsHashBytes);
          if not FindWscAttribute(Attributes, WscAttributeRegistrarHash2, Value) or (Length(Value) <> WpsHashBytes) then
            Exit(Fail('M4 without R-Hash2', Reply));
          Move(Value[0], FPeerHash2[0], WpsHashBytes);
          if not TakeSecret(Attributes, WscAttributeRegistrarSecretNonce1, PeerSecret) then
            Exit(Fail('M4''s encrypted settings do not decrypt', Reply, WscErrorDecryptionCrc));
          ComputeWpsHash(FKeys, @PeerSecret[0], @FKeys.Psk1[0], FEnrolleePublic, FRegistrarPublic, Hash);
          if CompareByte(Hash[0], FPeerHash1[0], WpsHashBytes) <> 0 then
            Exit(Fail('the registrar does not know the PIN (R-Hash1)', Reply, WscErrorDevicePasswordAuthentication));
        end
        else
        begin
          if not TakeSecret(Attributes, WscAttributeRegistrarSecretNonce2, PeerSecret) then
            Exit(Fail('M6''s encrypted settings do not decrypt', Reply, WscErrorDecryptionCrc));
          ComputeWpsHash(FKeys, @PeerSecret[0], @FKeys.Psk2[0], FEnrolleePublic, FRegistrarPublic, Hash);
          if CompareByte(Hash[0], FPeerHash2[0], WpsHashBytes) <> 0 then
            Exit(Fail('the registrar does not know the PIN (R-Hash2)', Reply, WscErrorDevicePasswordAuthentication));
        end;
        FLastReceived := Message;
        Inside := nil;
        AddWscVersion(Reply);
        if FState = EnrolleeAwaitingM4 then
        begin
          AddWscByte(Reply, WscAttributeMessageType, WscMessageM5);
          AddWscAttribute(Inside, WscAttributeEnrolleeSecretNonce1, @FFirstSecret[0], WpsNonceBytes);
        end
        else
        begin
          AddWscByte(Reply, WscAttributeMessageType, WscMessageM7);
          AddWscAttribute(Inside, WscAttributeEnrolleeSecretNonce2, @FSecondSecret[0], WpsNonceBytes);
        end;
        AddWscAttribute(Reply, WscAttributeRegistrarNonce, @FRegistrarNonce[0], WpsNonceBytes);
        AddWscBytes(Reply, WscAttributeEncryptedSettings, EncryptWpsSettings(FKeys, Inside));
        AddWscVersion2(Reply);
        FinishMessage(Reply);
        if FState = EnrolleeAwaitingM4 then
          FState := EnrolleeAwaitingM6
        else
          FState := EnrolleeAwaitingM8;
      end;
    EnrolleeAwaitingM8:
      begin
        if Kind <> WscMessageM8 then
          Exit(Fail(Format('message %d where M8 was expected', [Kind]), Reply));
        if not AuthenticatorValid(Message) then
          Exit(Fail('M8''s authenticator does not check', Reply));
        if not FindWscAttribute(Attributes, WscAttributeEncryptedSettings, Encrypted) or
          not DecryptWpsSettings(FKeys, Encrypted, Settings) or not ParseWscBytes(Settings, Inner) then
          Exit(Fail('M8''s encrypted settings do not decrypt', Reply, WscErrorDecryptionCrc));
        if not FindWscAttribute(Inner, WscAttributeCredential, Value) or not ParseWpsCredential(Value, FCredential) then
          Exit(Fail('M8 carries no credential', Reply));
        FLastReceived := Message;
        AddWscVersion(Reply);
        AddWscByte(Reply, WscAttributeMessageType, WscMessageDone);
        AddWscAttribute(Reply, WscAttributeEnrolleeNonce, @FEnrolleeNonce[0], WpsNonceBytes);
        AddWscAttribute(Reply, WscAttributeRegistrarNonce, @FRegistrarNonce[0], WpsNonceBytes);
        AddWscVersion2(Reply);
        FState := EnrolleeDone;
        Exit(WpsSucceeded);
      end;
  else
    Exit(Fail('a message after the end', Reply));
  end;
  FLastSent := Reply;
  Result := WpsContinue;
end;

{ --- The registrar ------------------------------------------------------ }

constructor TWpsRegistrar.Create(const Info: TWpsDeviceInfo; const Password: string; PasswordId: Word;
  const Credential: TWpsCredential);
begin
  inherited Create(Info, Password, PasswordId);
  FCredential := Credential;
end;

function TWpsRegistrar.HandleMessage(const Message: TBytes; out Reply: TBytes): TWpsOutcome;
var
  Attributes: TWscAttributes;
  Value, Inside, CredentialBytes: TBytes;
  Kind: Byte;
  Shared: TWpsPublicKey;
  Hash: TWpsHash;
  PeerSecret: TWpsNonce;
  OsVersion: array[0..3] of Byte = ($80, 0, 0, 1);
begin
  Reply := nil;
  if not ParseWscBytes(Message, Attributes) then
    Exit(Fail('a malformed message', Reply));
  Kind := WscAttributeByte(Attributes, WscAttributeMessageType, 0);
  if Kind = WscMessageNack then
  begin
    FConfigurationError := WscAttributeWord(Attributes, WscAttributeConfigurationError, 0);
    FFailure := Format('the enrollee refused (configuration error %d)', [FConfigurationError]);
    Exit(WpsFailed);
  end;
  if FState <> RegistrarAwaitingM1 then
    if not FindWscAttribute(Attributes, WscAttributeRegistrarNonce, Value) or (Length(Value) <> WpsNonceBytes) or
      (CompareByte(Value[0], FRegistrarNonce[0], WpsNonceBytes) <> 0) then
      Exit(Fail('a message for another registrar', Reply));
  case FState of
    RegistrarAwaitingM1:
      begin
        if Kind <> WscMessageM1 then
          Exit(Fail(Format('message %d where M1 was expected', [Kind]), Reply));
        if not FindWscAttribute(Attributes, WscAttributeEnrolleeNonce, Value) or (Length(Value) <> WpsNonceBytes) then
          Exit(Fail('M1 without the enrollee''s nonce', Reply));
        Move(Value[0], FEnrolleeNonce[0], WpsNonceBytes);
        if not FindWscAttribute(Attributes, WscAttributeMacAddress, Value) or (Length(Value) <> 6) then
          Exit(Fail('M1 without the enrollee''s address', Reply));
        Move(Value[0], FEnrolleeAddress[0], 6);
        if not FindWscAttribute(Attributes, WscAttributePublicKey, Value) or (Length(Value) <> WpsPublicKeyBytes) then
          Exit(Fail('M1 without a public key', Reply));
        Move(Value[0], FEnrolleePublic[0], WpsPublicKeyBytes);
        FPeerName := WscAttributeText(Attributes, WscAttributeDeviceName);
        RandomBytes(@FRegistrarNonce[0], WpsNonceBytes);
        GenerateWpsKeyPair(FPair);
        FRegistrarPublic := FPair.PublicKey;
        if not ComputeWpsSharedSecret(FPair, @FEnrolleePublic[0], Shared) then
          Exit(Fail('the enrollee''s public key is not valid', Reply));
        DeriveWpsSessionKeys(Shared, FEnrolleeNonce, FEnrolleeAddress, FRegistrarNonce, FKeys);
        FillChar(Shared, SizeOf(Shared), 0);
        DeriveWpsPsks(FKeys, FPassword);
        FLastReceived := Message;
        AddWscVersion(Reply);
        AddWscByte(Reply, WscAttributeMessageType, WscMessageM2);
        AddWscAttribute(Reply, WscAttributeEnrolleeNonce, @FEnrolleeNonce[0], WpsNonceBytes);
        AddWscAttribute(Reply, WscAttributeRegistrarNonce, @FRegistrarNonce[0], WpsNonceBytes);
        AddWscAttribute(Reply, WscAttributeUuidRegistrar, @FInfo.Uuid[0], 16);
        AddWscAttribute(Reply, WscAttributePublicKey, @FRegistrarPublic[0], WpsPublicKeyBytes);
        AddDeviceAttributes(Reply);
        AddWscText(Reply, WscAttributeManufacturer, FInfo.Manufacturer);
        AddWscText(Reply, WscAttributeModelName, FInfo.ModelName);
        AddWscText(Reply, WscAttributeModelNumber, FInfo.ModelNumber);
        AddWscText(Reply, WscAttributeSerialNumber, FInfo.SerialNumber);
        AddWscAttribute(Reply, WscAttributePrimaryDeviceType, @FInfo.PrimaryDeviceType[0], 8);
        AddWscText(Reply, WscAttributeDeviceName, FInfo.Name);
        AddWscByte(Reply, WscAttributeRfBands, FInfo.RfBands);
        AddWscWord(Reply, WscAttributeAssociationState, 0);
        AddWscWord(Reply, WscAttributeConfigurationError, 0);
        AddWscWord(Reply, WscAttributeDevicePasswordId, FPasswordId);
        AddWscAttribute(Reply, WscAttributeOsVersion, @OsVersion[0], 4);
        AddWscVersion2(Reply);
        FinishMessage(Reply);
        FState := RegistrarAwaitingM3;
      end;
    RegistrarAwaitingM3:
      begin
        if Kind <> WscMessageM3 then
          Exit(Fail(Format('message %d where M3 was expected', [Kind]), Reply));
        if not AuthenticatorValid(Message) then
          Exit(Fail('M3''s authenticator does not check', Reply));
        if not FindWscAttribute(Attributes, WscAttributeEnrolleeHash1, Value) or (Length(Value) <> WpsHashBytes) then
          Exit(Fail('M3 without E-Hash1', Reply));
        Move(Value[0], FPeerHash1[0], WpsHashBytes);
        if not FindWscAttribute(Attributes, WscAttributeEnrolleeHash2, Value) or (Length(Value) <> WpsHashBytes) then
          Exit(Fail('M3 without E-Hash2', Reply));
        Move(Value[0], FPeerHash2[0], WpsHashBytes);
        FLastReceived := Message;
        RandomBytes(@FFirstSecret[0], WpsNonceBytes);
        RandomBytes(@FSecondSecret[0], WpsNonceBytes);
        AddWscVersion(Reply);
        AddWscByte(Reply, WscAttributeMessageType, WscMessageM4);
        AddWscAttribute(Reply, WscAttributeEnrolleeNonce, @FEnrolleeNonce[0], WpsNonceBytes);
        ComputeWpsHash(FKeys, @FFirstSecret[0], @FKeys.Psk1[0], FEnrolleePublic, FRegistrarPublic, Hash);
        AddWscAttribute(Reply, WscAttributeRegistrarHash1, @Hash[0], WpsHashBytes);
        ComputeWpsHash(FKeys, @FSecondSecret[0], @FKeys.Psk2[0], FEnrolleePublic, FRegistrarPublic, Hash);
        AddWscAttribute(Reply, WscAttributeRegistrarHash2, @Hash[0], WpsHashBytes);
        Inside := nil;
        AddWscAttribute(Inside, WscAttributeRegistrarSecretNonce1, @FFirstSecret[0], WpsNonceBytes);
        AddWscBytes(Reply, WscAttributeEncryptedSettings, EncryptWpsSettings(FKeys, Inside));
        AddWscVersion2(Reply);
        FinishMessage(Reply);
        FState := RegistrarAwaitingM5;
      end;
    RegistrarAwaitingM5, RegistrarAwaitingM7:
      begin
        if ((FState = RegistrarAwaitingM5) and (Kind <> WscMessageM5)) or
          ((FState = RegistrarAwaitingM7) and (Kind <> WscMessageM7)) then
          Exit(Fail(Format('message %d out of order', [Kind]), Reply));
        if not AuthenticatorValid(Message) then
          Exit(Fail('the enrollee''s authenticator does not check', Reply));
        if FState = RegistrarAwaitingM5 then
        begin
          if not TakeSecret(Attributes, WscAttributeEnrolleeSecretNonce1, PeerSecret) then
            Exit(Fail('M5''s encrypted settings do not decrypt', Reply, WscErrorDecryptionCrc));
          ComputeWpsHash(FKeys, @PeerSecret[0], @FKeys.Psk1[0], FEnrolleePublic, FRegistrarPublic, Hash);
          if CompareByte(Hash[0], FPeerHash1[0], WpsHashBytes) <> 0 then
            Exit(Fail('the enrollee does not know the PIN (E-Hash1)', Reply, WscErrorDevicePasswordAuthentication));
        end
        else
        begin
          if not TakeSecret(Attributes, WscAttributeEnrolleeSecretNonce2, PeerSecret) then
            Exit(Fail('M7''s encrypted settings do not decrypt', Reply, WscErrorDecryptionCrc));
          ComputeWpsHash(FKeys, @PeerSecret[0], @FKeys.Psk2[0], FEnrolleePublic, FRegistrarPublic, Hash);
          if CompareByte(Hash[0], FPeerHash2[0], WpsHashBytes) <> 0 then
            Exit(Fail('the enrollee does not know the PIN (E-Hash2)', Reply, WscErrorDevicePasswordAuthentication));
        end;
        FLastReceived := Message;
        AddWscVersion(Reply);
        Inside := nil;
        if FState = RegistrarAwaitingM5 then
        begin
          AddWscByte(Reply, WscAttributeMessageType, WscMessageM6);
          AddWscAttribute(Inside, WscAttributeRegistrarSecretNonce2, @FSecondSecret[0], WpsNonceBytes);
        end
        else
        begin
          AddWscByte(Reply, WscAttributeMessageType, WscMessageM8);
          CredentialBytes := nil;
          AddWscByte(CredentialBytes, WscAttributeNetworkIndex, 1);
          AddWscText(CredentialBytes, WscAttributeSsid, FCredential.Ssid);
          AddWscWord(CredentialBytes, WscAttributeAuthenticationType, FCredential.AuthenticationType);
          AddWscWord(CredentialBytes, WscAttributeEncryptionType, FCredential.EncryptionType);
          AddWscText(CredentialBytes, WscAttributeNetworkKey, FCredential.NetworkKey);
          AddWscAttribute(CredentialBytes, WscAttributeMacAddress, @FEnrolleeAddress[0], 6);
          AddWscBytes(Inside, WscAttributeCredential, CredentialBytes);
          FillChar(CredentialBytes[0], Length(CredentialBytes), 0);
        end;
        AddWscAttribute(Reply, WscAttributeEnrolleeNonce, @FEnrolleeNonce[0], WpsNonceBytes);
        AddWscBytes(Reply, WscAttributeEncryptedSettings, EncryptWpsSettings(FKeys, Inside));
        AddWscVersion2(Reply);
        FinishMessage(Reply);
        if FState = RegistrarAwaitingM5 then
          FState := RegistrarAwaitingM7
        else
          FState := RegistrarAwaitingDone;
      end;
    RegistrarAwaitingDone:
      begin
        if Kind <> WscMessageDone then
          Exit(Fail(Format('message %d where WSC_Done was expected', [Kind]), Reply));
        FState := RegistrarDone;
        Exit(WpsSucceeded);
      end;
  else
    Exit(Fail('a message after the end', Reply));
  end;
  FLastSent := Reply;
  Result := WpsContinue;
end;

end.
