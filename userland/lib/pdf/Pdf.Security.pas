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
  The standard security handler (ISO 32000-1, 7.6.3; ISO 32000-2,
  7.6.4): decrypting files protected with RC4 or AES.

  Revisions 2 to 4 (V 1, 2 and 4) make the file key from the padded
  password, O, P, the first file identifier and, for revision 4 without
  encrypted metadata, four 0xFF bytes, through MD5 (fifty more rounds
  from revision 3); the user password checks against U (Algorithms 2, 4,
  5, 6) and the owner password decrypts O to the user password
  (Algorithm 7). Each object then has a key of its own: the file key,
  the object number and generation (and "sAlT" for AES) through MD5.

  Revisions 5 and 6 (V 5, AES-256) check the password's hash against
  U's or O's first 32 bytes and decrypt UE or OE with another hash to
  get the file key, used as it is for every object. Revision 6's hash
  is ISO 32000-2's Algorithm 2.B (SHA-256, -384 and -512 in rounds
  with AES-128); revision 5's, Adobe's extension level 3, is one
  SHA-256.

  V 4 and 5 name crypt filters (CF, StmF, StrF): V2 is RC4, AESV2 and
  AESV3 are AES in CBC mode with the initialisation vector first;
  Identity leaves data alone. Padding that is wrong is left on rather
  than refusing the data.

  Passwords are UTF-8; revisions 2 to 4 take them as Latin-1 (PDFDoc
  matches it for letters people type), 5 and 6 as UTF-8 cut to 127
  bytes (SASLprep is not applied).
}
unit Pdf.Security;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Objects;

type
  TPdfCryptMethod = (CryptIdentity, CryptRc4, CryptAes128, CryptAes256, CryptUnknown);

  TPdfResolver = function(Value: TPdfObject): TPdfObject of object;

  TPdfSecurityHandler = class
  private
    FVersion: LongInt;
    FRevision: LongInt;
    FKeyLength: LongInt;
    FOwnerEntry: RawByteString;
    FUserEntry: RawByteString;
    FOwnerKeyEntry: RawByteString;
    FUserKeyEntry: RawByteString;
    FPermissions: LongInt;
    FFileIdentifier: RawByteString;
    FEncryptMetadata: Boolean;
    FStreamMethod: TPdfCryptMethod;
    FStringMethod: TPdfCryptMethod;
    FSupported: Boolean;
    FAuthenticated: Boolean;
    FOwnerAuthenticated: Boolean;
    FFileKey: RawByteString;
    FCryptFilters: TPdfObject;
    FResolve: TPdfResolver;
    function MethodOfFilter(const Name: string): TPdfCryptMethod;
    function FileKeyFromPassword(const PaddedPassword: RawByteString): RawByteString;
    function CheckUserPassword(const Password: RawByteString): Boolean;
    function CheckOwnerPassword(const Password: RawByteString): Boolean;
    function CheckModernPassword(const Password: RawByteString; Owner: Boolean): Boolean;
    function ObjectKey(Number, Generation: LongInt; Method: TPdfCryptMethod): RawByteString;
    function Decrypt(const Data: RawByteString; Number, Generation: LongInt; Method: TPdfCryptMethod): RawByteString;
  public
    constructor Create(Encrypt: TPdfObject; const FileIdentifier: RawByteString; Resolve: TPdfResolver);
    { Tries Password as the user and as the owner password. }
    function Authenticate(const Password: string): Boolean;
    procedure DecryptString(var Bytes: RawByteString; Number, Generation: LongInt);
    { FilterName: a stream's own /Crypt filter name, '' for the default. }
    function DecryptStream(const Data: TBytes; Number, Generation: LongInt; const FilterName: string): TBytes;
    property Supported: Boolean read FSupported;
    property Authenticated: Boolean read FAuthenticated;
    property OwnerAuthenticated: Boolean read FOwnerAuthenticated;
    property EncryptMetadata: Boolean read FEncryptMetadata;
    property Permissions: LongInt read FPermissions;
    property Revision: LongInt read FRevision;
    property StreamMethod: TPdfCryptMethod read FStreamMethod;
  end;

implementation

uses
  Crypto.Digests,
  Crypto.Aes,
  Crypto.Rc4;

const
  PasswordPadding: array[0..31] of Byte = ($28, $BF, $4E, $5E, $4E, $75, $8A, $41, $64, $00, $4E, $56, $FF, $FA,
    $01, $08, $2E, $2E, $00, $B6, $D0, $68, $3E, $80, $2F, $0C, $A9, $FE, $64, $53, $69, $7A);

function Digest(Algorithm: TDigestAlgorithm; const Data: RawByteString): RawByteString;
var
  Output: TDigestOutput;
begin
  ComputeDigest(Algorithm, PByte(PAnsiChar(Data)), Length(Data), Output);
  SetString(Result, PAnsiChar(@Output[0]), DigestSize(Algorithm));
end;

function Rc4(const Key, Data: RawByteString): RawByteString;
var
  State: TRc4State;
begin
  Result := Data;
  if Data = '' then
    Exit;
  UniqueString(Result);
  StartRc4(State, PByte(PAnsiChar(Key)), Length(Key));
  ApplyRc4(State, PByte(PAnsiChar(Data)), PByte(PAnsiChar(Result)), Length(Data));
end;

function PadPassword(const Password: RawByteString): RawByteString;
var
  Index: LongInt;
begin
  Result := Copy(Password, 1, 32);
  Index := 0;
  while Length(Result) < 32 do
  begin
    Result := Result + AnsiChar(PasswordPadding[Index]);
    Inc(Index);
  end;
end;

function PaddingText: RawByteString;
begin
  SetString(Result, PAnsiChar(@PasswordPadding[0]), 32);
end;

function LittleEndian32(Value: LongInt): RawByteString;
begin
  Result := AnsiChar(Value and $FF) + AnsiChar((Value shr 8) and $FF) + AnsiChar((Value shr 16) and $FF) +
    AnsiChar((Value shr 24) and $FF);
end;

{ AES in CBC mode without padding (the caller strips it): Data's first
  block is the IV unless one is given. }
function AesCbcDecrypt(const Key, Data: RawByteString; const InitialVector: RawByteString): RawByteString;
var
  AesKey: TAesKey;
  Previous, Block, Plain: array[0..15] of Byte;
  Position, Start, Index, OutputLength: SizeInt;
begin
  Result := '';
  if not ExpandAesKey(AesKey, PByte(PAnsiChar(Key)), Length(Key)) then
    Exit;
  if InitialVector <> '' then
  begin
    Move(InitialVector[1], Previous[0], 16);
    Start := 1;
  end
  else
  begin
    if Length(Data) < 16 then
      Exit;
    Move(Data[1], Previous[0], 16);
    Start := 17;
  end;
  OutputLength := ((Length(Data) - Start + 1) div 16) * 16;
  SetLength(Result, OutputLength);
  Position := Start;
  while Position + 15 <= Length(Data) do
  begin
    Move(Data[Position], Block[0], 16);
    DecryptAesBlock(AesKey, @Block[0], @Plain[0]);
    for Index := 0 to 15 do
      Result[Position - Start + 1 + Index] := AnsiChar(Plain[Index] xor Previous[Index]);
    Previous := Block;
    Inc(Position, 16);
  end;
  WipeAesKey(AesKey);
end;

function StripPadding(const Data: RawByteString): RawByteString;
var
  PadLength, Index: LongInt;
begin
  Result := Data;
  if Data = '' then
    Exit;
  PadLength := Ord(Data[Length(Data)]);
  if (PadLength < 1) or (PadLength > 16) or (PadLength > Length(Data)) then
    Exit;
  for Index := Length(Data) - PadLength + 1 to Length(Data) do
    if Ord(Data[Index]) <> PadLength then
      Exit;
  SetLength(Result, Length(Data) - PadLength);
end;

function AesCbcEncryptNoPadding(const Key, InitialVector, Data: RawByteString): RawByteString;
var
  AesKey: TAesKey;
  Vector: TAesBlock;
  Output: RawByteString;
  Written: QWord;
begin
  Result := '';
  if not ExpandAesKey(AesKey, PByte(PAnsiChar(Key)), Length(Key)) then
    Exit;
  Move(InitialVector[1], Vector[0], 16);
  SetLength(Output, Length(Data) + 16);
  Written := EncryptAesCbc(AesKey, Vector, PByte(PAnsiChar(Data)), Length(Data), PByte(PAnsiChar(Output)));
  if Written >= QWord(Length(Data)) then
    Result := Copy(Output, 1, Length(Data));
  WipeAesKey(AesKey);
end;

{ ISO 32000-2's Algorithm 2.B. }
function HardenedHash(const Password, Salt, UserData: RawByteString): RawByteString;
var
  Key, Block, Encrypted: RawByteString;
  Round, Index, Sum: LongInt;
begin
  Key := Digest(DigestSha256, Password + Salt + UserData);
  Round := 0;
  repeat
    Block := '';
    for Index := 1 to 64 do
      Block := Block + Password + Key + UserData;
    Encrypted := AesCbcEncryptNoPadding(Copy(Key, 1, 16), Copy(Key, 17, 16), Block);
    if Length(Encrypted) < 16 then
      Exit(Copy(Key, 1, 32));
    Sum := 0;
    for Index := 1 to 16 do
      Inc(Sum, Ord(Encrypted[Index]));
    case Sum mod 3 of
      0: Key := Digest(DigestSha256, Encrypted);
      1: Key := Digest(DigestSha384, Encrypted);
    else
      Key := Digest(DigestSha512, Encrypted);
    end;
    Inc(Round);
  until (Round >= 64) and (Ord(Encrypted[Length(Encrypted)]) <= Round - 32);
  Result := Copy(Key, 1, 32);
end;

function Utf8ToLatin1(const Text: string): RawByteString;
var
  Wide: UnicodeString;
  Index: LongInt;
begin
  Wide := UTF8Decode(Text);
  SetLength(Result, Length(Wide));
  for Index := 1 to Length(Wide) do
    if Ord(Wide[Index]) < 256 then
      Result[Index] := AnsiChar(Ord(Wide[Index]))
    else
      Result[Index] := '?';
end;

constructor TPdfSecurityHandler.Create(Encrypt: TPdfObject; const FileIdentifier: RawByteString;
  Resolve: TPdfResolver);

  function Entry(const Key: string): TPdfObject;
  begin
    Result := Resolve(Encrypt.Find(Key));
  end;

  function NumberEntry(const Key: string; Default: LongInt): LongInt;
  var
    Value: TPdfObject;
  begin
    Value := Entry(Key);
    if (Value <> nil) and (Value.Kind = PdfNumber) then
      Result := Value.IntegerValue
    else
      Result := Default;
  end;

  function StringEntry(const Key: string): RawByteString;
  var
    Value: TPdfObject;
  begin
    Value := Entry(Key);
    if (Value <> nil) and (Value.Kind = PdfString) then
      Result := Value.Text
    else
      Result := '';
  end;

var
  Value: TPdfObject;
  FilterName: TPdfObject;
begin
  inherited Create;
  FResolve := Resolve;
  FFileIdentifier := FileIdentifier;
  FEncryptMetadata := True;
  FStreamMethod := CryptRc4;
  FStringMethod := CryptRc4;
  Value := Entry('Filter');
  if (Value = nil) or not Value.IsName('Standard') then
    Exit;
  FVersion := NumberEntry('V', 0);
  FRevision := NumberEntry('R', 0);
  FKeyLength := NumberEntry('Length', 40);
  if FKeyLength < 40 then
    FKeyLength := FKeyLength * 8;
  if (FKeyLength < 40) or (FKeyLength > 128) then
    FKeyLength := 128;
  FOwnerEntry := StringEntry('O');
  FUserEntry := StringEntry('U');
  FOwnerKeyEntry := StringEntry('OE');
  FUserKeyEntry := StringEntry('UE');
  FPermissions := NumberEntry('P', -1);
  Value := Entry('EncryptMetadata');
  if (Value <> nil) and (Value.Kind = PdfBoolean) then
    FEncryptMetadata := Value.BooleanValue;
  if FVersion in [1, 2] then
  begin
    if FVersion = 1 then
      FKeyLength := 40;
  end
  else if FVersion in [4, 5] then
  begin
    FCryptFilters := Entry('CF');
    FilterName := Entry('StmF');
    if (FilterName <> nil) and (FilterName.Kind = PdfName) then
      FStreamMethod := MethodOfFilter(FilterName.Text)
    else
      FStreamMethod := CryptIdentity;
    FilterName := Entry('StrF');
    if (FilterName <> nil) and (FilterName.Kind = PdfName) then
      FStringMethod := MethodOfFilter(FilterName.Text)
    else
      FStringMethod := CryptIdentity;
    if FVersion = 4 then
      FKeyLength := 128;
  end
  else
    Exit;
  if (FStreamMethod = CryptUnknown) or (FStringMethod = CryptUnknown) then
    Exit;
  if FRevision >= 5 then
    FSupported := (Length(FUserEntry) >= 48) and (Length(FOwnerEntry) >= 48) and (Length(FUserKeyEntry) >= 32)
  else
    FSupported := (FRevision >= 2) and (Length(FOwnerEntry) >= 32) and (Length(FUserEntry) >= 16);
end;

function TPdfSecurityHandler.MethodOfFilter(const Name: string): TPdfCryptMethod;
var
  Filter, Method: TPdfObject;
begin
  if Name = 'Identity' then
    Exit(CryptIdentity);
  Result := CryptUnknown;
  if (FCryptFilters = nil) or not FCryptFilters.IsDictionaryLike then
    Exit;
  Filter := FResolve(FCryptFilters.Find(Name));
  if (Filter = nil) or not Filter.IsDictionaryLike then
    Exit;
  Method := FResolve(Filter.Find('CFM'));
  if (Method = nil) or Method.IsName('None') then
    Result := CryptIdentity
  else if Method.IsName('V2') then
    Result := CryptRc4
  else if Method.IsName('AESV2') then
    Result := CryptAes128
  else if Method.IsName('AESV3') then
    Result := CryptAes256;
end;

function TPdfSecurityHandler.FileKeyFromPassword(const PaddedPassword: RawByteString): RawByteString;
var
  Input, Hash: RawByteString;
  ByteCount, Round: LongInt;
begin
  ByteCount := FKeyLength div 8;
  if FRevision = 2 then
    ByteCount := 5;
  Input := PaddedPassword + Copy(FOwnerEntry, 1, 32) + LittleEndian32(FPermissions) + FFileIdentifier;
  if (FRevision >= 4) and not FEncryptMetadata then
    Input := Input + #$FF#$FF#$FF#$FF;
  Hash := Digest(DigestMd5, Input);
  if FRevision >= 3 then
    for Round := 1 to 50 do
      Hash := Digest(DigestMd5, Copy(Hash, 1, ByteCount));
  Result := Copy(Hash, 1, ByteCount);
end;

function XorKey(const Key: RawByteString; Value: LongInt): RawByteString;
var
  Index: LongInt;
begin
  Result := Key;
  UniqueString(Result);
  for Index := 1 to Length(Result) do
    Result[Index] := AnsiChar(Ord(Result[Index]) xor Value);
end;

function TPdfSecurityHandler.CheckUserPassword(const Password: RawByteString): Boolean;
var
  Key, Check: RawByteString;
  Round: LongInt;
begin
  Key := FileKeyFromPassword(PadPassword(Password));
  if FRevision = 2 then
    Result := Rc4(Key, PaddingText) = Copy(FUserEntry, 1, 32)
  else
  begin
    Check := Rc4(Key, Digest(DigestMd5, PaddingText + FFileIdentifier));
    for Round := 1 to 19 do
      Check := Rc4(XorKey(Key, Round), Check);
    Result := Copy(Check, 1, 16) = Copy(FUserEntry, 1, 16);
  end;
  if Result then
    FFileKey := Key;
end;

function TPdfSecurityHandler.CheckOwnerPassword(const Password: RawByteString): Boolean;
var
  Hash, Key, UserPassword: RawByteString;
  ByteCount, Round: LongInt;
begin
  ByteCount := FKeyLength div 8;
  if FRevision = 2 then
    ByteCount := 5;
  Hash := Digest(DigestMd5, PadPassword(Password));
  if FRevision >= 3 then
    for Round := 1 to 50 do
      Hash := Digest(DigestMd5, Hash);
  Key := Copy(Hash, 1, ByteCount);
  if FRevision = 2 then
    UserPassword := Rc4(Key, Copy(FOwnerEntry, 1, 32))
  else
  begin
    UserPassword := Copy(FOwnerEntry, 1, 32);
    for Round := 19 downto 0 do
      UserPassword := Rc4(XorKey(Key, Round), UserPassword);
  end;
  Result := CheckUserPassword(UserPassword);
end;

function TPdfSecurityHandler.CheckModernPassword(const Password: RawByteString; Owner: Boolean): Boolean;
var
  Entry, KeyEntry, UserData, Hash, IntermediateKey, ZeroVector: RawByteString;
begin
  if Owner then
  begin
    Entry := FOwnerEntry;
    KeyEntry := FOwnerKeyEntry;
    UserData := Copy(FUserEntry, 1, 48);
  end
  else
  begin
    Entry := FUserEntry;
    KeyEntry := FUserKeyEntry;
    UserData := '';
  end;
  if (Length(Entry) < 48) or (Length(KeyEntry) < 32) then
    Exit(False);
  if FRevision = 5 then
    Hash := Digest(DigestSha256, Password + Copy(Entry, 33, 8) + UserData)
  else
    Hash := HardenedHash(Password, Copy(Entry, 33, 8), UserData);
  Result := Copy(Hash, 1, 32) = Copy(Entry, 1, 32);
  if not Result then
    Exit;
  if FRevision = 5 then
    IntermediateKey := Digest(DigestSha256, Password + Copy(Entry, 41, 8) + UserData)
  else
    IntermediateKey := HardenedHash(Password, Copy(Entry, 41, 8), UserData);
  SetLength(ZeroVector, 16);
  FillChar(ZeroVector[1], 16, 0);
  FFileKey := AesCbcDecrypt(IntermediateKey, Copy(KeyEntry, 1, 32), ZeroVector);
  Result := Length(FFileKey) = 32;
end;

function TPdfSecurityHandler.Authenticate(const Password: string): Boolean;
var
  Bytes: RawByteString;
begin
  Result := False;
  if not FSupported then
    Exit;
  if FRevision >= 5 then
  begin
    Bytes := Copy(Password, 1, 127);
    if CheckModernPassword(Bytes, True) then
      FOwnerAuthenticated := True
    else if not CheckModernPassword(Bytes, False) then
      Exit;
  end
  else
  begin
    Bytes := Utf8ToLatin1(Password);
    if CheckOwnerPassword(Bytes) then
      FOwnerAuthenticated := True
    else if not CheckUserPassword(Bytes) then
      Exit;
  end;
  FAuthenticated := True;
  Result := True;
end;

function TPdfSecurityHandler.ObjectKey(Number, Generation: LongInt; Method: TPdfCryptMethod): RawByteString;
var
  Input: RawByteString;
  ByteCount: LongInt;
begin
  if Method = CryptAes256 then
    Exit(FFileKey);
  Input := FFileKey + AnsiChar(Number and $FF) + AnsiChar((Number shr 8) and $FF) +
    AnsiChar((Number shr 16) and $FF) + AnsiChar(Generation and $FF) + AnsiChar((Generation shr 8) and $FF);
  if Method = CryptAes128 then
    Input := Input + 'sAlT';
  ByteCount := Length(FFileKey) + 5;
  if ByteCount > 16 then
    ByteCount := 16;
  Result := Copy(Digest(DigestMd5, Input), 1, ByteCount);
end;

function TPdfSecurityHandler.Decrypt(const Data: RawByteString; Number, Generation: LongInt;
  Method: TPdfCryptMethod): RawByteString;
begin
  case Method of
    CryptRc4:
      Result := Rc4(ObjectKey(Number, Generation, Method), Data);
    CryptAes128, CryptAes256:
      Result := StripPadding(AesCbcDecrypt(ObjectKey(Number, Generation, Method), Data, ''));
  else
    Result := Data;
  end;
end;

procedure TPdfSecurityHandler.DecryptString(var Bytes: RawByteString; Number, Generation: LongInt);
begin
  if FAuthenticated and (Bytes <> '') then
    Bytes := Decrypt(Bytes, Number, Generation, FStringMethod);
end;

function TPdfSecurityHandler.DecryptStream(const Data: TBytes; Number, Generation: LongInt;
  const FilterName: string): TBytes;
var
  Method: TPdfCryptMethod;
  Text: RawByteString;
begin
  Result := Data;
  if not FAuthenticated or (Length(Data) = 0) then
    Exit;
  Method := FStreamMethod;
  if FilterName <> '' then
    Method := MethodOfFilter(FilterName);
  if Method in [CryptIdentity, CryptUnknown] then
    Exit;
  SetString(Text, PAnsiChar(@Data[0]), Length(Data));
  Text := Decrypt(Text, Number, Generation, Method);
  SetLength(Result, Length(Text));
  if Length(Text) > 0 then
    Move(Text[1], Result[0], Length(Text));
end;

end.
