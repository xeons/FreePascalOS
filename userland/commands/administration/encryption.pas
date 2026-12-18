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
  encryption - keys and policies of encrypted folders

  encryption add-key [-x HEX | FILE]
  encryption remove-key IDENTIFIER
  encryption key-status IDENTIFIER
  encryption set-policy [-p PADDING] FOLDER IDENTIFIER
  encryption get-policy PATH

  add-key gives the kernel a master key of 16 to 64 bytes (64 for the
  AES-256-XTS contents every policy here uses): the bytes of FILE, of
  standard input without one, or the hexadecimal digits after -x. It
  prints the key's identifier, which policies name. Adding and removing
  keys is for root. set-policy makes an empty folder encrypted with the
  key (present already), names padded to PADDING bytes (4, 8, 16 or 32,
  the default); what is created in it is encrypted with it too.
  Without its key a folder's names show in an encoded form and nothing
  in it can be read or made.
}
program encryption;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Encryption,
  Sys.Streams,
  Util.CommandLine;

const
  Usage = 'Usage: encryption COMMAND ARGUMENT...'#10 +
    'Manage the keys and policies of encrypted folders.'#10 +
    #10 +
    '  add-key [-x HEX | FILE]           add a master key (16 to 64 bytes) and print its identifier'#10 +
    '  remove-key IDENTIFIER             remove a master key'#10 +
    '  key-status IDENTIFIER             tell whether a key is present'#10 +
    '  set-policy [-p PADDING] FOLDER IDENTIFIER'#10 +
    '                                    encrypt an empty folder with a key'#10 +
    '  get-policy PATH                   print the policy of a folder or file'#10 +
    #10 +
    '  -x, --hex HEX        the key as hexadecimal digits'#10 +
    '  -p, --padding BYTES  pad names to 4, 8, 16 or 32 bytes (32)'#10;

  OptionHex = 1;
  OptionPadding = 2;

var
  CommandLine: TCommandLine;
  HexKey: string;
  Padding: Integer;

procedure Fail(const Text: string);
begin
  PrintErrorStringLine('encryption: ' + Text);
  CommandLine.Free;
  Halt(1);
end;

procedure Check(Error: LongInt; const What: string);
begin
  if Error <> ErrorNone then
    Fail(What + ': ' + ErrorMessage(Error));
end;

function Operand(Index: Integer): string;
begin
  if Index >= CommandLine.OperandCount then
    Fail('missing argument'#10 + Usage);
  Result := CommandLine.Operands[Index];
end;

function IdentifierOperand(Index: Integer): TEncryptionKeyIdentifier;
begin
  if not ParseKeyIdentifier(Operand(Index), Result) then
    Fail(Operand(Index) + ': not a key identifier (32 hexadecimal digits)');
end;

function ReadKeyBytes: TBytes;
var
  Stream: TStream;
  Count: Integer;
  Index: Integer;
begin
  Result := nil;
  if HexKey <> '' then
  begin
    if Odd(Length(HexKey)) then
      Fail('the key has an odd number of hexadecimal digits');
    SetLength(Result, Length(HexKey) div 2);
    for Index := 0 to High(Result) do
      if not TryStrToInt('$' + Copy(HexKey, 2 * Index + 1, 2), Count) then
        Fail('the key is not hexadecimal')
      else
        Result[Index] := Byte(Count);
    Exit;
  end;
  if CommandLine.OperandCount > 1 then
    Stream := TFileStream.Create(Operand(1), fmOpenRead)
  else
    Stream := THandleStream.Create(0);
  try
    SetLength(Result, EncryptionMaximumKeySize + 1);
    Count := 0;
    repeat
      Index := Stream.Read(Result[Count], Length(Result) - Count);
      Inc(Count, Index);
    until (Index <= 0) or (Count >= Length(Result));
  finally
    Stream.Free;
  end;
  SetLength(Result, Count);
end;

procedure AddKey;
var
  Key: TBytes;
  Identifier: TEncryptionKeyIdentifier;
  Error: LongInt;
begin
  Key := ReadKeyBytes;
  if (Length(Key) < EncryptionMinimumKeySize) or (Length(Key) > EncryptionMaximumKeySize) then
    Fail(Format('a key has 16 to 64 bytes, not %d', [Length(Key)]));
  Error := AddEncryptionKey(Key, Identifier);
  FillChar(Key[0], Length(Key), 0);
  Check(Error, 'adding the key');
  PrintStringLine(KeyIdentifierText(Identifier));
end;

procedure ShowPolicy(const Path: string);
var
  Policy: TEncryptionPolicy;
begin
  Check(GetEncryptionPolicy(Path, Policy), Path);
  PrintStringLine(Format('version %d, contents mode %d, names mode %d, names padded to %d bytes',
    [Policy.Version, Policy.ContentsMode, Policy.NamesMode, 4 shl (Policy.Flags and 3)]));
  PrintStringLine('key ' + KeyIdentifierText(Policy.KeyIdentifier));
end;

var
  Code: Integer;
  Value: string;
  Command: string;
  Present: Boolean;
begin
  HexKey := '';
  Padding := 32;
  CommandLine := TCommandLine.Create([CommandOption('x', 'hex', True, OptionHex),
    CommandOption('p', 'padding', True, OptionPadding)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionHex: HexKey := Value;
      OptionPadding:
        if not TryStrToInt(Value, Padding) or not (Padding in [4, 8, 16, 32]) then
          Fail('padding is 4, 8, 16 or 32 bytes');
    end;
  if CommandLine.OperandCount = 0 then
  begin
    PrintErrorString(Usage);
    Halt(1);
  end;
  Command := CommandLine.Operands[0];
  if Command = 'add-key' then
    AddKey
  else if Command = 'remove-key' then
    Check(RemoveEncryptionKey(IdentifierOperand(1)), 'removing the key')
  else if Command = 'key-status' then
  begin
    Check(GetEncryptionKeyStatus(IdentifierOperand(1), Present), 'the key''s status');
    if Present then
      PrintStringLine('present')
    else
      PrintStringLine('absent');
  end
  else if Command = 'set-policy' then
    Check(SetEncryptionPolicy(Operand(1), MakeEncryptionPolicy(IdentifierOperand(2), Padding)), Operand(1))
  else if Command = 'get-policy' then
    ShowPolicy(Operand(1))
  else
    Fail('unknown command ' + Command + #10 + Usage);
  CommandLine.Free;
end.
