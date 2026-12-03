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
  Characters as XML 1.0 (Fifth Edition) sees them, over UTF-8 strings:
  the Char, NameStartChar and NameChar productions, white space, names,
  NCNames, QNames and name tokens, UTF-8 encoding and decoding, and
  TXmlTextBuffer, a string that grows by doubling (text and values are
  put together with it, never with repeated concatenation).

  Every string the library hands out is UTF-8; the decoder
  (Xml.Encodings) has already refused bytes that are not, so the
  decoding here may assume well-formed UTF-8 and only guards against
  running off the end.
}
unit Xml.Characters;

{$mode objfpc}
{$H+}
{$modeswitch advancedrecords}

interface

const
  XmlNamespaceUri = 'http://www.w3.org/XML/1998/namespace';
  XmlnsNamespaceUri = 'http://www.w3.org/2000/xmlns/';

type
  TXmlTextBuffer = record
  private
    FData: string;
    FLength: Integer;
    procedure Grow(Needed: Integer);
  public
    procedure Clear;
    procedure Append(const Text: string); overload;
    procedure Append(Text: PChar; Count: Integer); overload;
    procedure AppendChar(Character: Char);
    procedure AppendCodePoint(CodePoint: LongWord);
    function ToString: string;
    property Length: Integer read FLength;
  end;

{ The Char production: what may appear in a document at all. }
function IsXmlCharacter(CodePoint: LongWord): Boolean; inline;
function IsNameStartCodePoint(CodePoint: LongWord): Boolean;
function IsNameCodePoint(CodePoint: LongWord): Boolean;
{ S: space, tab, line feed, carriage return. }
function IsXmlWhitespace(Character: Char): Boolean; inline;
function IsAllWhitespace(const Text: string): Boolean;

{ The code point at Text[Index] (well-formed UTF-8 assumed; a broken
  sequence reads as U+FFFD); Index moves past it. }
function DecodeUtf8(const Text: string; var Index: Integer): LongWord;
{ The length in bytes of the sequence starting with Lead (1 for a stray
  continuation byte). }
function Utf8SequenceLength(Lead: Char): Integer; inline;
function EncodeUtf8(CodePoint: LongWord): string;
{ The number of code points. }
function Utf8Length(const Text: string): Integer;

function IsValidName(const Text: string): Boolean;
function IsValidNmtoken(const Text: string): Boolean;
{ A name without colons (Namespaces in XML). }
function IsValidNCName(const Text: string): Boolean;
{ NCName or NCName:NCName. }
function IsValidQName(const Text: string): Boolean;
{ Names (or Nmtokens) separated by single spaces, as normalized
  IDREFS, ENTITIES and NMTOKENS values are. }
function IsValidNameList(const Text: string; Tokens: Boolean): Boolean;
procedure SplitQualifiedName(const QualifiedName: string; out Prefix, LocalName: string);
{ Leading and trailing spaces dropped and inner runs made one space
  (what non-CDATA attribute values get). }
function CollapseSpaces(const Text: string): string;
{ XML white space trimmed at both ends. }
function TrimXmlWhitespace(const Text: string): string;

implementation

procedure TXmlTextBuffer.Grow(Needed: Integer);
var
  Capacity: Integer;
begin
  Capacity := System.Length(FData);
  if Capacity < 64 then
    Capacity := 64;
  while Capacity < Needed do
    Capacity := Capacity * 2;
  SetLength(FData, Capacity);
end;

procedure TXmlTextBuffer.Clear;
begin
  FLength := 0;
end;

procedure TXmlTextBuffer.Append(const Text: string);
begin
  if Text <> '' then
    Append(PChar(Text), System.Length(Text));
end;

procedure TXmlTextBuffer.Append(Text: PChar; Count: Integer);
begin
  if Count <= 0 then
    Exit;
  if FLength + Count > System.Length(FData) then
    Grow(FLength + Count);
  Move(Text^, FData[FLength + 1], Count);
  Inc(FLength, Count);
end;

procedure TXmlTextBuffer.AppendChar(Character: Char);
begin
  if FLength + 1 > System.Length(FData) then
    Grow(FLength + 1);
  Inc(FLength);
  FData[FLength] := Character;
end;

procedure TXmlTextBuffer.AppendCodePoint(CodePoint: LongWord);
begin
  if CodePoint < $80 then
    AppendChar(Chr(CodePoint))
  else
    Append(EncodeUtf8(CodePoint));
end;

function TXmlTextBuffer.ToString: string;
begin
  Result := Copy(FData, 1, FLength);
end;

function IsXmlCharacter(CodePoint: LongWord): Boolean;
begin
  if CodePoint < $20 then
    Result := (CodePoint = 9) or (CodePoint = 10) or (CodePoint = 13)
  else
    Result := (CodePoint <= $D7FF) or ((CodePoint >= $E000) and (CodePoint <= $FFFD)) or
      ((CodePoint >= $10000) and (CodePoint <= $10FFFF));
end;

function IsNameStartCodePoint(CodePoint: LongWord): Boolean;
begin
  if CodePoint < $80 then
    Result := Chr(CodePoint) in ['A'..'Z', 'a'..'z', '_', ':']
  else
    Result := ((CodePoint >= $C0) and (CodePoint <= $D6)) or ((CodePoint >= $D8) and (CodePoint <= $F6)) or
      ((CodePoint >= $F8) and (CodePoint <= $2FF)) or ((CodePoint >= $370) and (CodePoint <= $37D)) or
      ((CodePoint >= $37F) and (CodePoint <= $1FFF)) or ((CodePoint >= $200C) and (CodePoint <= $200D)) or
      ((CodePoint >= $2070) and (CodePoint <= $218F)) or ((CodePoint >= $2C00) and (CodePoint <= $2FEF)) or
      ((CodePoint >= $3001) and (CodePoint <= $D7FF)) or ((CodePoint >= $F900) and (CodePoint <= $FDCF)) or
      ((CodePoint >= $FDF0) and (CodePoint <= $FFFD)) or ((CodePoint >= $10000) and (CodePoint <= $EFFFF));
end;

function IsNameCodePoint(CodePoint: LongWord): Boolean;
begin
  if CodePoint < $80 then
    Result := Chr(CodePoint) in ['A'..'Z', 'a'..'z', '_', ':', '0'..'9', '-', '.']
  else
    Result := IsNameStartCodePoint(CodePoint) or (CodePoint = $B7) or
      ((CodePoint >= $300) and (CodePoint <= $36F)) or ((CodePoint >= $203F) and (CodePoint <= $2040));
end;

function IsXmlWhitespace(Character: Char): Boolean;
begin
  Result := (Character = ' ') or (Character = #10) or (Character = #9) or (Character = #13);
end;

function IsAllWhitespace(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    if not IsXmlWhitespace(Text[Index]) then
      Exit(False);
  Result := True;
end;

function Utf8SequenceLength(Lead: Char): Integer;
begin
  case Ord(Lead) of
    $00..$7F: Result := 1;
    $C0..$DF: Result := 2;
    $E0..$EF: Result := 3;
    $F0..$F7: Result := 4;
  else
    Result := 1;
  end;
end;

function DecodeUtf8(const Text: string; var Index: Integer): LongWord;
var
  Count, Step: Integer;
begin
  Result := Ord(Text[Index]);
  if Result < $80 then
  begin
    Inc(Index);
    Exit;
  end;
  Count := Utf8SequenceLength(Text[Index]);
  if (Count = 1) or (Index + Count - 1 > Length(Text)) then
  begin
    Inc(Index);
    Exit($FFFD);
  end;
  case Count of
    2: Result := Result and $1F;
    3: Result := Result and $0F;
  else
    Result := Result and $07;
  end;
  for Step := 1 to Count - 1 do
    Result := (Result shl 6) or (Ord(Text[Index + Step]) and $3F);
  Inc(Index, Count);
end;

function EncodeUtf8(CodePoint: LongWord): string;
begin
  if CodePoint < $80 then
    Result := Chr(CodePoint)
  else if CodePoint < $800 then
    Result := Chr($C0 or (CodePoint shr 6)) + Chr($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
    Result := Chr($E0 or (CodePoint shr 12)) + Chr($80 or ((CodePoint shr 6) and $3F)) +
      Chr($80 or (CodePoint and $3F))
  else
    Result := Chr($F0 or (CodePoint shr 18)) + Chr($80 or ((CodePoint shr 12) and $3F)) +
      Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F));
end;

function Utf8Length(const Text: string): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 1 to Length(Text) do
    if (Ord(Text[Index]) and $C0) <> $80 then
      Inc(Result);
end;

function IsNameLike(const Text: string; Tokens, AllowColon: Boolean): Boolean;
var
  Index: Integer;
  CodePoint: LongWord;
  First: Boolean;
begin
  if Text = '' then
    Exit(False);
  Index := 1;
  First := True;
  while Index <= Length(Text) do
  begin
    CodePoint := DecodeUtf8(Text, Index);
    if (CodePoint = Ord(':')) and not AllowColon then
      Exit(False);
    if First and not Tokens then
    begin
      if not IsNameStartCodePoint(CodePoint) then
        Exit(False);
    end
    else if not IsNameCodePoint(CodePoint) then
      Exit(False);
    First := False;
  end;
  Result := True;
end;

function IsValidName(const Text: string): Boolean;
begin
  Result := IsNameLike(Text, False, True);
end;

function IsValidNmtoken(const Text: string): Boolean;
begin
  Result := IsNameLike(Text, True, True);
end;

function IsValidNCName(const Text: string): Boolean;
begin
  Result := IsNameLike(Text, False, False);
end;

function IsValidQName(const Text: string): Boolean;
var
  Colon: Integer;
begin
  Colon := Pos(':', Text);
  if Colon = 0 then
    Result := IsValidNCName(Text)
  else
    Result := IsValidNCName(Copy(Text, 1, Colon - 1)) and IsValidNCName(Copy(Text, Colon + 1, MaxInt));
end;

function IsValidNameList(const Text: string; Tokens: Boolean): Boolean;
var
  Start, Index: Integer;
  Part: string;
begin
  if Text = '' then
    Exit(False);
  Start := 1;
  for Index := 1 to Length(Text) + 1 do
    if (Index > Length(Text)) or (Text[Index] = ' ') then
    begin
      Part := Copy(Text, Start, Index - Start);
      if Tokens then
      begin
        if not IsValidNmtoken(Part) then
          Exit(False);
      end
      else if not IsValidName(Part) then
        Exit(False);
      Start := Index + 1;
    end;
  Result := True;
end;

procedure SplitQualifiedName(const QualifiedName: string; out Prefix, LocalName: string);
var
  Colon: Integer;
begin
  Colon := Pos(':', QualifiedName);
  if Colon > 0 then
  begin
    Prefix := Copy(QualifiedName, 1, Colon - 1);
    LocalName := Copy(QualifiedName, Colon + 1, MaxInt);
  end
  else
  begin
    Prefix := '';
    LocalName := QualifiedName;
  end;
end;

function CollapseSpaces(const Text: string): string;
var
  Buffer: TXmlTextBuffer;
  Index: Integer;
  PendingSpace: Boolean;
begin
  if (Text = '') or ((Text[1] <> ' ') and (Text[Length(Text)] <> ' ') and (Pos('  ', Text) = 0)) then
    Exit(Text);
  Buffer.Clear;
  PendingSpace := False;
  for Index := 1 to Length(Text) do
    if Text[Index] = ' ' then
      PendingSpace := Buffer.Length > 0
    else
    begin
      if PendingSpace then
        Buffer.AppendChar(' ');
      PendingSpace := False;
      Buffer.AppendChar(Text[Index]);
    end;
  Result := Buffer.ToString;
end;

function TrimXmlWhitespace(const Text: string): string;
var
  First, Last: Integer;
begin
  First := 1;
  Last := Length(Text);
  while (First <= Last) and IsXmlWhitespace(Text[First]) do
    Inc(First);
  while (Last >= First) and IsXmlWhitespace(Text[Last]) do
    Dec(Last);
  Result := Copy(Text, First, Last - First + 1);
end;

end.
