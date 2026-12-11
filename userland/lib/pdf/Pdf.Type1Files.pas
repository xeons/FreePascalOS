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
  The parts of a Type 1 font file (Adobe Type 1 Font Format, chapter
  7): the clear text up to "eexec", then the private part, encrypted.

  A PDF says how long each part is (Length1, Length2), often wrongly,
  so the parts are found here by looking: PFB segment headers (128,
  then 1 for text, 2 for binary, 3 for the end, and a 32-bit little-
  endian length) are taken off; the clear text ends at "eexec"; the
  encrypted part after it is binary or, when its first four bytes are
  hexadecimal digits, hexadecimal. It is decrypted with r = 55665
  (and its first four bytes dropped); charstrings are decrypted the
  same way with r = 4330.

  TPostScriptScanner reads PostScript tokens from either part: names
  (with their slash), numbers and other words, brackets and braces,
  strings and hexadecimal strings (skipped whole), comments skipped.
  The binary data of RD and -| is read past by its length.
}
unit Pdf.Type1Files;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  EexecKey = 55665;
  CharStringKey = 4330;

type
  TPostScriptScanner = record
    Data: TBytes;
    Position: LongInt;
  end;

{ The clear text and the decrypted private part of a Type 1 program;
  False if no encrypted part can be found. Length1 is used only when
  there is no "eexec" to find. }
function SplitType1Program(const Data: TBytes; Length1: LongInt; out ClearText: TBytes;
  out PrivatePart: TBytes): Boolean;
{ Count bytes of Data from Start, decrypted with Key, the first Skip
  dropped (none left if Skip is beyond them; Skip < 0: not encrypted). }
function DecryptType1(const Data: TBytes; Start, Count: LongInt; Key: Word; Skip: LongInt): TBytes;

procedure StartScanner(out Scanner: TPostScriptScanner; const Data: TBytes);
{ The next token, '' at the end. }
function NextToken(var Scanner: TPostScriptScanner): string;
{ The next token as a number; False (Value 0) if it is not one. }
function NextNumber(var Scanner: TPostScriptScanner; out Value: Double): Boolean;
function TokenNumber(const Token: string; out Value: Double): Boolean;

implementation

const
  MaximumTokenLength = 255;
  MaximumStringNesting = 1000;

function IsWhiteSpace(Value: Byte): Boolean;
begin
  Result := Value in [0, 9, 10, 12, 13, 32];
end;

function IsDelimiter(Value: Byte): Boolean;
begin
  Result := Chr(Value) in ['(', ')', '<', '>', '[', ']', '{', '}', '/', '%'];
end;

function HexValue(Value: Byte): LongInt;
begin
  case Chr(Value) of
    '0'..'9': Result := Value - Ord('0');
    'a'..'f': Result := Value - Ord('a') + 10;
    'A'..'F': Result := Value - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function DecryptType1(const Data: TBytes; Start, Count: LongInt; Key: Word; Skip: LongInt): TBytes;
var
  Index: LongInt;
  Cipher: Byte;
  R: Word;
begin
  Result := nil;
  if (Start < 0) or (Count <= 0) or (Start > Length(Data)) then
    Exit;
  if Count > Length(Data) - Start then
    Count := Length(Data) - Start;
  if Skip < 0 then
  begin
    SetLength(Result, Count);
    Move(Data[Start], Result[0], Count);
    Exit;
  end;
  if Skip >= Count then
    Exit;
  SetLength(Result, Count - Skip);
  R := Key;
  for Index := 0 to Count - 1 do
  begin
    Cipher := Data[Start + Index];
    if Index >= Skip then
      Result[Index - Skip] := Cipher xor (R shr 8);
    R := Word((Cipher + R) * 52845 + 22719);
  end;
end;

{ The program without PFB segment headers, and where its first binary
  segment starts (-1 if none). Data that is not PFB stays as it is. }
function JoinSegments(const Data: TBytes; out BinaryStart: LongInt): TBytes;
var
  Position: LongInt;
  Kind: Byte;
  Size: QWord;
  Joined: LongInt;
begin
  BinaryStart := -1;
  if (Length(Data) < 6) or (Data[0] <> 128) or not (Data[1] in [1, 2]) then
    Exit(Data);
  SetLength(Result, Length(Data));
  Joined := 0;
  Position := 0;
  while (Position + 2 <= Length(Data)) and (Data[Position] = 128) do
  begin
    Kind := Data[Position + 1];
    if (Kind = 3) or (Position + 6 > Length(Data)) then
      Break;
    Size := QWord(Data[Position + 2]) or (QWord(Data[Position + 3]) shl 8) or (QWord(Data[Position + 4]) shl 16) or
      (QWord(Data[Position + 5]) shl 24);
    Inc(Position, 6);
    if Size > QWord(Length(Data) - Position) then
      Size := Length(Data) - Position;
    if (Kind = 2) and (BinaryStart < 0) then
      BinaryStart := Joined;
    if Size > 0 then
      Move(Data[Position], Result[Joined], Size);
    Inc(Joined, Size);
    Inc(Position, Size);
  end;
  SetLength(Result, Joined);
end;

{ Where "eexec" ends in Data, -1 if it is not there. }
function FindEexec(const Data: TBytes): LongInt;
const
  Keyword = 'eexec';
var
  Index: LongInt;
  Step: LongInt;
  Matches: Boolean;
begin
  for Index := 0 to Length(Data) - Length(Keyword) do
  begin
    Matches := True;
    for Step := 1 to Length(Keyword) do
      if Data[Index + Step - 1] <> Ord(Keyword[Step]) then
      begin
        Matches := False;
        Break;
      end;
    if Matches and ((Index = 0) or IsWhiteSpace(Data[Index - 1]) or IsDelimiter(Data[Index - 1])) then
      Exit(Index + Length(Keyword));
  end;
  Result := -1;
end;

{ The encrypted bytes from Start: binary as it is, or hexadecimal
  decoded up to the first character that is neither. }
function EncryptedBytes(const Data: TBytes; Start: LongInt): TBytes;
var
  Index: LongInt;
  Count: LongInt;
  High: LongInt;
  Digit: LongInt;
  IsHex: Boolean;
begin
  Result := nil;
  if Start >= Length(Data) then
    Exit;
  IsHex := Length(Data) - Start >= 4;
  for Index := Start to Start + 3 do
    if IsHex and (HexValue(Data[Index]) < 0) then
      IsHex := False;
  if not IsHex then
  begin
    SetLength(Result, Length(Data) - Start);
    Move(Data[Start], Result[0], Length(Result));
    Exit;
  end;
  SetLength(Result, (Length(Data) - Start) div 2 + 1);
  Count := 0;
  High := -1;
  for Index := Start to Length(Data) - 1 do
  begin
    Digit := HexValue(Data[Index]);
    if Digit < 0 then
    begin
      if IsWhiteSpace(Data[Index]) then
        Continue;
      Break;
    end;
    if High < 0 then
      High := Digit
    else
    begin
      Result[Count] := High * 16 + Digit;
      Inc(Count);
      High := -1;
    end;
  end;
  SetLength(Result, Count);
end;

function SplitType1Program(const Data: TBytes; Length1: LongInt; out ClearText: TBytes;
  out PrivatePart: TBytes): Boolean;
var
  Joined: TBytes;
  BinaryStart: LongInt;
  ClearEnd: LongInt;
  Start: LongInt;
  Encrypted: TBytes;
begin
  ClearText := nil;
  PrivatePart := nil;
  Result := False;
  Joined := JoinSegments(Data, BinaryStart);
  ClearEnd := FindEexec(Joined);
  if ClearEnd >= 0 then
  begin
    Start := ClearEnd;
    while (Start < Length(Joined)) and IsWhiteSpace(Joined[Start]) and (Start <> BinaryStart) do
      Inc(Start);
  end
  else if BinaryStart > 0 then
  begin
    ClearEnd := BinaryStart;
    Start := BinaryStart;
  end
  else if (Length1 > 0) and (Length1 < Length(Joined)) then
  begin
    ClearEnd := Length1;
    Start := Length1;
  end
  else
    Exit;
  SetLength(ClearText, ClearEnd);
  if ClearEnd > 0 then
    Move(Joined[0], ClearText[0], ClearEnd);
  Encrypted := EncryptedBytes(Joined, Start);
  PrivatePart := DecryptType1(Encrypted, 0, Length(Encrypted), EexecKey, 4);
  Result := Length(PrivatePart) > 0;
end;

procedure StartScanner(out Scanner: TPostScriptScanner; const Data: TBytes);
begin
  Scanner.Data := Data;
  Scanner.Position := 0;
end;

procedure SkipString(var Scanner: TPostScriptScanner);
var
  Depth: LongInt;
  Value: Byte;
begin
  Depth := 1;
  while (Scanner.Position < Length(Scanner.Data)) and (Depth > 0) do
  begin
    Value := Scanner.Data[Scanner.Position];
    Inc(Scanner.Position);
    case Chr(Value) of
      '\': Inc(Scanner.Position);
      '(': if Depth < MaximumStringNesting then Inc(Depth);
      ')': Dec(Depth);
    end;
  end;
end;

function NextToken(var Scanner: TPostScriptScanner): string;
var
  Value: Byte;
  Start: LongInt;
  Count: LongInt;
begin
  Result := '';
  while Scanner.Position < Length(Scanner.Data) do
  begin
    Value := Scanner.Data[Scanner.Position];
    if IsWhiteSpace(Value) then
      Inc(Scanner.Position)
    else if Value = Ord('%') then
    begin
      while (Scanner.Position < Length(Scanner.Data)) and not (Scanner.Data[Scanner.Position] in [10, 13]) do
        Inc(Scanner.Position);
    end
    else
      Break;
  end;
  if Scanner.Position >= Length(Scanner.Data) then
    Exit;
  Value := Scanner.Data[Scanner.Position];
  Inc(Scanner.Position);
  case Chr(Value) of
    '[', ']', '{', '}', ')':
      Exit(Chr(Value));
    '(':
      begin
        SkipString(Scanner);
        Exit('()');
      end;
    '<':
      begin
        if (Scanner.Position < Length(Scanner.Data)) and (Scanner.Data[Scanner.Position] = Ord('<')) then
        begin
          Inc(Scanner.Position);
          Exit('<<');
        end;
        while (Scanner.Position < Length(Scanner.Data)) and (Scanner.Data[Scanner.Position] <> Ord('>')) do
          Inc(Scanner.Position);
        Inc(Scanner.Position);
        Exit('<>');
      end;
    '>':
      begin
        if (Scanner.Position < Length(Scanner.Data)) and (Scanner.Data[Scanner.Position] = Ord('>')) then
          Inc(Scanner.Position);
        Exit('>>');
      end;
  end;
  { A name (its slash and the regular characters after it) or a word. }
  Start := Scanner.Position - 1;
  if Value = Ord('/') then
    while (Scanner.Position < Length(Scanner.Data)) and (Scanner.Data[Scanner.Position] = Ord('/')) do
      Inc(Scanner.Position);
  while (Scanner.Position < Length(Scanner.Data)) and not IsWhiteSpace(Scanner.Data[Scanner.Position]) and
        not IsDelimiter(Scanner.Data[Scanner.Position]) do
    Inc(Scanner.Position);
  Count := Scanner.Position - Start;
  if Count > MaximumTokenLength then
    Count := MaximumTokenLength;
  SetLength(Result, Count);
  Move(Scanner.Data[Start], Result[1], Count);
end;

function TokenNumber(const Token: string; out Value: Double): Boolean;
var
  Code: LongInt;
  Marker: LongInt;
  Base: LongInt;
  Digits: string;
  Whole: Int64;
  Index: LongInt;
  Digit: LongInt;
begin
  Value := 0;
  Result := False;
  if (Token = '') or not (Token[1] in ['0'..'9', '+', '-', '.']) then
    Exit;
  { A radix number (16#FF). }
  Marker := Pos('#', Token);
  if Marker > 0 then
  begin
    Val(Copy(Token, 1, Marker - 1), Base, Code);
    if (Code <> 0) or (Base < 2) or (Base > 36) then
      Exit;
    Digits := UpperCase(Copy(Token, Marker + 1, Length(Token)));
    if (Digits = '') or (Length(Digits) > 16) then
      Exit;
    Whole := 0;
    for Index := 1 to Length(Digits) do
    begin
      case Digits[Index] of
        '0'..'9': Digit := Ord(Digits[Index]) - Ord('0');
        'A'..'Z': Digit := Ord(Digits[Index]) - Ord('A') + 10;
      else
        Exit;
      end;
      if Digit >= Base then
        Exit;
      Whole := (Whole * Base + Digit) and $FFFFFFFF;
    end;
    Value := Whole;
    Exit(True);
  end;
  Val(Token, Value, Code);
  Result := (Code = 0) and (Abs(Value) < 1E30);
  if not Result then
    Value := 0;
end;

function NextNumber(var Scanner: TPostScriptScanner; out Value: Double): Boolean;
begin
  Result := TokenNumber(NextToken(Scanner), Value);
end;

end.
