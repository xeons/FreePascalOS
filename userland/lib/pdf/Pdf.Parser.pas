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
  The object parser (ISO 32000-1, 7.3 and 7.3.10): objects from the
  lexer's tokens, and indirect objects ("12 0 obj ... endobj") with their
  streams.

  "12 0 R" is recognised by looking two tokens ahead. Arrays and
  dictionaries nest at most MaximumNesting deep; deeper is a broken or
  hostile file and the inner part is dropped. A dictionary key without a
  value, a value without a key and stray keywords are skipped, as
  lenient readers do. A missing "endobj" is not an error.

  A stream's data starts after the "stream" keyword's end of line. Its
  length is the /Length entry (perhaps an indirect object, found through
  the caller's resolver) if "endstream" follows it; otherwise the data
  runs to the next "endstream" (a common breakage).
}
unit Pdf.Parser;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Objects,
  Pdf.Lexer;

const
  MaximumNesting = 200;

type
  { The value of a stream's /Length when it is an indirect object; -1 if
    it cannot be found. }
  TStreamLengthResolver = function(LengthObject: TPdfObject): Int64 of object;

  TPdfParser = record
    Lexer: TPdfLexer;
    Pending: array[0..2] of TPdfToken;
    PendingCount: LongInt;
  end;

procedure StartParser(out Parser: TPdfParser; Data: PByte; Length: SizeInt; Position: SizeInt = 0);
function ParserToken(var Parser: TPdfParser; out Token: TPdfToken): Boolean;
procedure PushBackToken(var Parser: TPdfParser; const Token: TPdfToken);
{ The next object; nil at the end or at a keyword that is no object (the
  keyword is then given back). }
function ParseObject(var Parser: TPdfParser; Depth: LongInt = 0): TPdfObject;
{ The object after a token already read. }
function ParseObjectFromToken(var Parser: TPdfParser; const Token: TPdfToken; Depth: LongInt): TPdfObject;

{ The indirect object at Offset: its number and generation, the object
  (a stream with its data's place). nil if there is none. }
function ParseIndirectObject(Data: PByte; Length: SizeInt; Offset: SizeInt; Resolver: TStreamLengthResolver;
  out Number, Generation: LongInt): TPdfObject;

{ Where the next "endstream" starts from Start, or -1. }
function FindEndStream(Data: PByte; Length, Start: SizeInt): SizeInt;
{ Searches for Pattern in Data from Start to Finish; -1 if absent. }
function FindBytes(Data: PByte; Start, Finish: SizeInt; const Pattern: RawByteString): SizeInt;

implementation

procedure StartParser(out Parser: TPdfParser; Data: PByte; Length: SizeInt; Position: SizeInt);
begin
  StartLexer(Parser.Lexer, Data, Length, Position);
  Parser.PendingCount := 0;
end;

function ParserToken(var Parser: TPdfParser; out Token: TPdfToken): Boolean;
begin
  if Parser.PendingCount > 0 then
  begin
    Dec(Parser.PendingCount);
    Token := Parser.Pending[Parser.PendingCount];
    Result := Token.Kind <> TokenEnd;
  end
  else
    Result := NextToken(Parser.Lexer, Token);
end;

procedure PushBackToken(var Parser: TPdfParser; const Token: TPdfToken);
begin
  if Parser.PendingCount <= High(Parser.Pending) then
  begin
    Parser.Pending[Parser.PendingCount] := Token;
    Inc(Parser.PendingCount);
  end;
end;

function NumberObject(const Token: TPdfToken): TPdfObject;
begin
  Result := TPdfObject.Create(PdfNumber);
  Result.NumberValue := Token.Number;
  Result.IsInteger := Token.Kind = TokenInteger;
end;

function ParseArray(var Parser: TPdfParser; Depth: LongInt): TPdfObject;
var
  Token: TPdfToken;
  Item: TPdfObject;
begin
  Result := TPdfObject.Create(PdfArray);
  while ParserToken(Parser, Token) do
  begin
    if Token.Kind = TokenArrayClose then
      Exit;
    if Token.Kind = TokenDictionaryClose then
      Continue;
    if (Token.Kind = TokenKeyword) and ((Token.Text = 'endobj') or (Token.Text = 'stream') or
      (Token.Text = 'endstream') or (Token.Text = 'obj')) then
    begin
      PushBackToken(Parser, Token);
      Exit;
    end;
    Item := ParseObjectFromToken(Parser, Token, Depth + 1);
    if Item <> nil then
    begin
      if Result.Count < 16 * 1024 * 1024 then
        Result.Add(Item)
      else
        Item.Free;
    end;
  end;
end;

function ParseDictionary(var Parser: TPdfParser; Depth: LongInt): TPdfObject;
var
  Token: TPdfToken;
  Key: string;
  Value: TPdfObject;
begin
  Result := TPdfObject.Create(PdfDictionary);
  while ParserToken(Parser, Token) do
  begin
    if Token.Kind = TokenDictionaryClose then
      Exit;
    if Token.Kind <> TokenName then
    begin
      if (Token.Kind = TokenKeyword) and ((Token.Text = 'endobj') or (Token.Text = 'stream') or
        (Token.Text = 'endstream') or (Token.Text = 'obj') or (Token.Text = 'trailer') or
        (Token.Text = 'xref') or (Token.Text = 'startxref')) then
      begin
        PushBackToken(Parser, Token);
        Exit;
      end;
      { A value without a key: parse and drop it. }
      ParseObjectFromToken(Parser, Token, Depth + 1).Free;
      Continue;
    end;
    Key := Token.Text;
    if not ParserToken(Parser, Token) then
      Exit;
    if Token.Kind = TokenDictionaryClose then
      Exit;
    Value := ParseObjectFromToken(Parser, Token, Depth + 1);
    if Value = nil then
    begin
      { A keyword where a value should be: the key has no value. }
      if ParserToken(Parser, Token) then
        if (Token.Kind = TokenKeyword) and ((Token.Text = 'endobj') or (Token.Text = 'stream')) then
        begin
          PushBackToken(Parser, Token);
          Exit;
        end
        else
          PushBackToken(Parser, Token);
      Continue;
    end;
    if Value.Kind = PdfNull then
    begin
      { A null value is the same as no entry. }
      Value.Free;
      Continue;
    end;
    Result.SetValue(Key, Value);
  end;
end;

function ParseObjectFromToken(var Parser: TPdfParser; const Token: TPdfToken; Depth: LongInt): TPdfObject;
var
  Second, Third: TPdfToken;
begin
  Result := nil;
  if Depth > MaximumNesting then
  begin
    { Too deep: skip what this token opens without building it. }
    if Token.Kind in [TokenArrayOpen, TokenDictionaryOpen] then
      Exit(MakeNull);
  end;
  case Token.Kind of
    TokenInteger:
      begin
        if (Token.IntegerValue >= 0) and (Token.IntegerValue <= High(LongInt)) and ParserToken(Parser, Second) then
        begin
          if (Second.Kind = TokenInteger) and (Second.IntegerValue >= 0) and (Second.IntegerValue <= 65535) and
            ParserToken(Parser, Third) then
          begin
            if (Third.Kind = TokenKeyword) and (Third.Text = 'R') then
              Exit(MakeReference(Token.IntegerValue, Second.IntegerValue));
            PushBackToken(Parser, Third);
          end;
          PushBackToken(Parser, Second);
        end;
        Result := NumberObject(Token);
      end;
    TokenReal:
      Result := NumberObject(Token);
    TokenString, TokenHexString:
      begin
        Result := MakeString(Token.Text);
        Result.IsHexString := Token.Kind = TokenHexString;
      end;
    TokenName:
      Result := MakeName(Token.Text);
    TokenArrayOpen:
      if Depth > MaximumNesting then
        Result := MakeNull
      else
        Result := ParseArray(Parser, Depth);
    TokenDictionaryOpen:
      if Depth > MaximumNesting then
        Result := MakeNull
      else
        Result := ParseDictionary(Parser, Depth);
    TokenKeyword:
      if Token.Text = 'true' then
        Result := MakeBoolean(True)
      else if Token.Text = 'false' then
        Result := MakeBoolean(False)
      else if Token.Text = 'null' then
        Result := MakeNull
      else
        Result := nil;
  else
    Result := nil;
  end;
end;

function ParseObject(var Parser: TPdfParser; Depth: LongInt): TPdfObject;
var
  Token: TPdfToken;
begin
  Result := nil;
  if not ParserToken(Parser, Token) then
    Exit;
  Result := ParseObjectFromToken(Parser, Token, Depth);
  if (Result = nil) and (Token.Kind = TokenKeyword) then
    PushBackToken(Parser, Token);
end;

function FindBytes(Data: PByte; Start, Finish: SizeInt; const Pattern: RawByteString): SizeInt;
var
  Position, PatternLength, Index: SizeInt;
  First: Byte;
  Matched: Boolean;
begin
  Result := -1;
  PatternLength := Length(Pattern);
  if (PatternLength = 0) or (Start < 0) then
    Exit;
  First := Byte(Pattern[1]);
  Position := Start;
  while Position + PatternLength <= Finish do
  begin
    if Data[Position] = First then
    begin
      Matched := True;
      for Index := 2 to PatternLength do
        if Data[Position + Index - 1] <> Byte(Pattern[Index]) then
        begin
          Matched := False;
          Break;
        end;
      if Matched then
        Exit(Position);
    end;
    Inc(Position);
  end;
end;

function FindEndStream(Data: PByte; Length, Start: SizeInt): SizeInt;
begin
  Result := FindBytes(Data, Start, Length, 'endstream');
end;

function EndStreamFollows(Data: PByte; Length, Position: SizeInt): Boolean;
begin
  while (Position < Length) and IsWhiteSpace(Data[Position]) do
    Inc(Position);
  Result := (Position + 9 <= Length) and (CompareByte(Data[Position], PAnsiChar('endstream')^, 9) = 0);
end;

function ParseIndirectObject(Data: PByte; Length: SizeInt; Offset: SizeInt; Resolver: TStreamLengthResolver;
  out Number, Generation: LongInt): TPdfObject;
var
  Parser: TPdfParser;
  Token: TPdfToken;
  Value, LengthObject: TPdfObject;
  DataStart, DeclaredLength, EndPosition: Int64;
begin
  Result := nil;
  Number := 0;
  Generation := 0;
  if (Offset < 0) or (Offset >= Length) then
    Exit;
  StartParser(Parser, Data, Length, Offset);
  if not ParserToken(Parser, Token) or (Token.Kind <> TokenInteger) or (Token.IntegerValue < 0) or
    (Token.IntegerValue > High(LongInt)) then
    Exit;
  Number := Token.IntegerValue;
  if not ParserToken(Parser, Token) or (Token.Kind <> TokenInteger) or (Token.IntegerValue < 0) or
    (Token.IntegerValue > 65535) then
    Exit;
  Generation := Token.IntegerValue;
  if not ParserToken(Parser, Token) or (Token.Kind <> TokenKeyword) or (Token.Text <> 'obj') then
    Exit;
  Value := ParseObject(Parser, 0);
  if Value = nil then
    Value := MakeNull;
  Value.ObjectNumber := Number;
  Value.ObjectGeneration := Generation;
  Result := Value;
  if Value.Kind <> PdfDictionary then
    Exit;
  if not ParserToken(Parser, Token) or (Token.Kind <> TokenKeyword) or (Token.Text <> 'stream') then
    Exit;
  { The data starts after the end of line following "stream". }
  DataStart := Parser.Lexer.Position;
  if (DataStart < Length) and (Data[DataStart] = 13) then
    Inc(DataStart);
  if (DataStart < Length) and (Data[DataStart] = 10) then
    Inc(DataStart);
  DeclaredLength := -1;
  LengthObject := Value.Find('Length');
  if LengthObject <> nil then
  begin
    if LengthObject.Kind = PdfNumber then
      DeclaredLength := LengthObject.IntegerValue
    else if (LengthObject.Kind = PdfReference) and Assigned(Resolver) then
      DeclaredLength := Resolver(LengthObject);
  end;
  if (DeclaredLength < 0) or (DeclaredLength > Length - DataStart) or
    not EndStreamFollows(Data, Length, DataStart + DeclaredLength) then
  begin
    EndPosition := FindEndStream(Data, Length, DataStart);
    if EndPosition < 0 then
      EndPosition := Length
    else
    begin
      { The end of line before "endstream" is not data. }
      if (EndPosition > DataStart) and (Data[EndPosition - 1] = 10) then
        Dec(EndPosition);
      if (EndPosition > DataStart) and (Data[EndPosition - 1] = 13) then
        Dec(EndPosition);
    end;
    DeclaredLength := EndPosition - DataStart;
  end;
  Value.Kind := PdfStream;
  Value.StreamOffset := DataStart;
  Value.StreamLength := DeclaredLength;
end;

end.
