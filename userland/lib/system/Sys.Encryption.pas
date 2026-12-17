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
  Encrypted folders from user mode (CallEncryptionRequest,
  Abi.Encryption.inc): adding and removing master keys (root), a key's
  status, and folders' policies; key identifiers as hexadecimal text.
}
unit Sys.Encryption;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls;

type
  TEncryptionKeyIdentifier = array[0..EncryptionKeyIdentifierSize - 1] of Byte;
  TEncryptionPolicy = TAbiEncryptionPolicy;

{ Key: 16 to 64 bytes. The results are Error* codes. }
function AddEncryptionKey(const Key: array of Byte; out Identifier: TEncryptionKeyIdentifier): LongInt;
function RemoveEncryptionKey(const Identifier: TEncryptionKeyIdentifier): LongInt;
function GetEncryptionKeyStatus(const Identifier: TEncryptionKeyIdentifier; out Present: Boolean): LongInt;
function SetEncryptionPolicy(const Path: string; const Policy: TEncryptionPolicy): LongInt;
function GetEncryptionPolicy(const Path: string; out Policy: TEncryptionPolicy): LongInt;

{ A version 2 policy (AES-256-XTS, AES-256-CTS) for the key, names
  padded to Padding bytes (4, 8, 16 or 32). }
function MakeEncryptionPolicy(const Identifier: TEncryptionKeyIdentifier; Padding: Integer = 32): TEncryptionPolicy;
function KeyIdentifierText(const Identifier: TEncryptionKeyIdentifier): string;
{ False unless Text is 32 hexadecimal digits. }
function ParseKeyIdentifier(const Text: string; out Identifier: TEncryptionKeyIdentifier): Boolean;

implementation

uses
  SysUtils,
  Sys.Errors;

function EncryptionRequest(Operation: LongWord; Path: PChar; Address: Pointer): Int64;
begin
  Result := SystemCall(CallEncryptionRequest, Operation, QWord(Path), QWord(Address), 0, 0, 0);
end;

function AddEncryptionKey(const Key: array of Byte; out Identifier: TEncryptionKeyIdentifier): LongInt;
var
  Request: TAbiEncryptionKey;
begin
  FillChar(Identifier, SizeOf(Identifier), 0);
  if (Length(Key) < EncryptionMinimumKeySize) or (Length(Key) > EncryptionMaximumKeySize) then
    Exit(ErrorInvalidArgument);
  FillChar(Request, SizeOf(Request), 0);
  Request.KeySize := Length(Key);
  Move(Key[0], Request.Key[0], Length(Key));
  Result := ErrorCodeOf(EncryptionRequest(EncryptionAddKey, nil, @Request));
  if Result = ErrorNone then
    Move(Request.Identifier, Identifier, SizeOf(Identifier));
  FillChar(Request, SizeOf(Request), 0);
end;

function RemoveEncryptionKey(const Identifier: TEncryptionKeyIdentifier): LongInt;
begin
  Result := ErrorCodeOf(EncryptionRequest(EncryptionRemoveKey, nil, @Identifier));
end;

function GetEncryptionKeyStatus(const Identifier: TEncryptionKeyIdentifier; out Present: Boolean): LongInt;
var
  CallResult: Int64;
begin
  CallResult := EncryptionRequest(EncryptionGetKeyStatus, nil, @Identifier);
  Result := ErrorCodeOf(CallResult);
  Present := (Result = ErrorNone) and (CallResult = EncryptionKeyPresent);
end;

function SetEncryptionPolicy(const Path: string; const Policy: TEncryptionPolicy): LongInt;
begin
  Result := ErrorCodeOf(EncryptionRequest(EncryptionSetPolicy, PChar(Path), @Policy));
end;

function GetEncryptionPolicy(const Path: string; out Policy: TEncryptionPolicy): LongInt;
begin
  FillChar(Policy, SizeOf(Policy), 0);
  Result := ErrorCodeOf(EncryptionRequest(EncryptionGetPolicy, PChar(Path), @Policy));
end;

function MakeEncryptionPolicy(const Identifier: TEncryptionKeyIdentifier; Padding: Integer): TEncryptionPolicy;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Version := EncryptionPolicyVersion2;
  Result.ContentsMode := EncryptionContentsAes256Xts;
  Result.NamesMode := EncryptionNamesAes256Cts;
  case Padding of
    4: Result.Flags := EncryptionPadding4;
    8: Result.Flags := EncryptionPadding8;
    16: Result.Flags := EncryptionPadding16;
  else
    Result.Flags := EncryptionPadding32;
  end;
  Move(Identifier, Result.KeyIdentifier, SizeOf(Identifier));
end;

function KeyIdentifierText(const Identifier: TEncryptionKeyIdentifier): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Identifier) do
    Result := Result + LowerCase(IntToHex(Identifier[Index], 2));
end;

function ParseKeyIdentifier(const Text: string; out Identifier: TEncryptionKeyIdentifier): Boolean;
var
  Index: Integer;
  Value: Integer;
begin
  FillChar(Identifier, SizeOf(Identifier), 0);
  if Length(Text) <> 2 * Length(Identifier) then
    Exit(False);
  for Index := 1 to Length(Text) do
    if not (Text[Index] in ['0'..'9', 'a'..'f', 'A'..'F']) then
      Exit(False);
  for Index := 0 to High(Identifier) do
  begin
    if not TryStrToInt('$' + Copy(Text, 2 * Index + 1, 2), Value) then
      Exit(False);
    Identifier[Index] := Byte(Value);
  end;
  Result := True;
end;

end.
