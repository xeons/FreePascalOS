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
  The JSON scanner: text in, tokens out, the grammar checked as they
  come. It keeps the containers it is inside on a stack of its own
  rather than recursing, so nesting costs a byte per level and is
  capped by MaxDepth whatever the text.

  Text may come whole or in pieces. Given pieces, a token cut off at the
  end of what is there is not an error: Next answers jtNeedInput and
  leaves the token's first byte unread, to be scanned again once more
  is appended (or MarkFinal says nothing more comes). Nothing a token
  needs is taken until all of it is there, so stopping costs nothing.
  The pull reader, the push parser and the tree parser are all built
  on this.
}
unit Json.Scanner;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Json.Errors,
  Json.Options,
  Json.Numbers;

type
  TJsonTokenKind = (
    jtNone,
    jtBeginObject, jtEndObject,
    jtBeginArray, jtEndArray,
    { An object's key; the value's token follows. }
    jtKey,
    jtString, jtNumber, jtTrue, jtFalse, jtNull,
    { Everything read: one value (or, line-delimited, any number). }
    jtEndOfInput,
    { The text so far ends inside a token: append more, or MarkFinal. }
    jtNeedInput);

  TJsonScanState = (
    ssDocumentStart,   { a top-level value }
    ssValue,           { a value: after a colon }
    ssArrayFirst,      { a value or ]: after [ }
    ssArrayNext,       { a value: after a comma in an array }
    ssObjectFirst,     { a key or the end: after the object's start }
    ssObjectNext,      { a key: after a comma in an object }
    ssColon,           { the colon after a key }
    ssAfterValue,      { a comma or the end of the container }
    ssDocumentEnd);    { nothing more (or, line-delimited, a new line) }

  TJsonScanner = class
  private
    FOptions: TJsonReaderOptions;
    FBuffer: string;
    FCount: SizeInt;
    FPosition: SizeInt;
    FBaseOffset: Int64;
    FFinal: Boolean;
    FLine: Integer;
    FColumn: Integer;
    FAfterCarriageReturn: Boolean;
    FContainers: array of Byte;
    FDepth: Integer;
    FState: TJsonScanState;
    FTopLevelValues: Int64;
    FToken: TJsonTokenKind;
    FTokenPosition: TJsonTextPosition;
    FStringValue: string;
    FNumber: TJsonNumberData;
    function Bytes: PByte; inline;
    function CurrentPosition: TJsonTextPosition;
    function PositionAt(Index: SizeInt): TJsonTextPosition;
    procedure Fail(const Reason: string);
    procedure FailAt(Index: SizeInt; const Reason: string);
    procedure FailUnexpected(Index: SizeInt);
    procedure Advance(Count: SizeInt);
    procedure NewLine(IsCarriageReturn: Boolean);
    function SkipByteOrderMark: Boolean;
    function SkipLineComment: Boolean;
    function SkipBlockComment: Boolean;
    function SkipSpace: Boolean;
    function ScanString(out Text: string; out Finish: SizeInt): Boolean;
    function ScanNumber(out Finish: SizeInt): Boolean;
    function ScanWord(const Word: string): Boolean;
    function Expecting: string;
    procedure EnterContainer(IsObject: Boolean);
    procedure LeaveContainer(IsObject: Boolean);
    procedure ValueDone;
    function AcceptsValue: Boolean;
    function InsideObject: Boolean;
  public
    constructor Create(const Options: TJsonReaderOptions);
    { The whole text at once: no more will come. }
    procedure SetText(const Text: string);
    procedure Append(Data: Pointer; Count: SizeInt); overload;
    procedure Append(const Text: string); overload;
    { No more text: what is cut off now is an error. }
    procedure MarkFinal;
    { Forgets the bytes already scanned (a feeder calls it between
      pieces so that the buffer holds only what is not read yet). }
    procedure DropScanned;
    { The next token; raises EJsonParseError where the text breaks the
      grammar or a limit. After jtEndOfInput it keeps answering that. }
    function Next: TJsonTokenKind;
    property Options: TJsonReaderOptions read FOptions;
    property Token: TJsonTokenKind read FToken;
    { The decoded text of a jtKey or jtString token. }
    property StringValue: string read FStringValue;
    { The value of a jtNumber token, its text kept. }
    property Number: TJsonNumberData read FNumber;
    { Where the current token starts. }
    property TokenPosition: TJsonTextPosition read FTokenPosition;
    { Containers open after the current token: 1 after the first [. }
    property Depth: Integer read FDepth;
    property State: TJsonScanState read FState;
    { Top-level values completed so far. }
    property TopLevelValues: Int64 read FTopLevelValues;
    { Bytes appended but not yet scanned. }
    function UnscannedBytes: SizeInt;
    property IsFinal: Boolean read FFinal;
  end;

function JsonTokenKindName(Kind: TJsonTokenKind): string;

implementation

uses
  Json.Utf8,
  Json.TextBuffers;

const
  ContainerArray = 0;
  ContainerObject = 1;

function JsonTokenKindName(Kind: TJsonTokenKind): string;
begin
  case Kind of
    jtNone: Result := 'none';
    jtBeginObject: Result := 'begin object';
    jtEndObject: Result := 'end object';
    jtBeginArray: Result := 'begin array';
    jtEndArray: Result := 'end array';
    jtKey: Result := 'key';
    jtString: Result := 'string';
    jtNumber: Result := 'number';
    jtTrue: Result := 'true';
    jtFalse: Result := 'false';
    jtNull: Result := 'null';
    jtEndOfInput: Result := 'end of input';
    jtNeedInput: Result := 'need input';
  else
    Result := '?';
  end;
end;

function HexValue(Character: Byte): Integer; inline;
begin
  case Character of
    Ord('0')..Ord('9'): Result := Character - Ord('0');
    Ord('a')..Ord('f'): Result := Character - Ord('a') + 10;
    Ord('A')..Ord('F'): Result := Character - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

{ A byte as the error message shows it. }
function ByteDescription(Value: Byte): string;
begin
  if (Value >= 32) and (Value < 127) then
    Result := '''' + Chr(Value) + ''''
  else
    Result := 'byte 0x' + IntToHex(Value, 2);
end;

constructor TJsonScanner.Create(const Options: TJsonReaderOptions);
begin
  inherited Create;
  FOptions := Options;
  if FOptions.MaxDepth < 1 then
    FOptions.MaxDepth := 1;
  if FOptions.MaxStringLength < 0 then
    FOptions.MaxStringLength := 0;
  FLine := 1;
  FColumn := 1;
  FState := ssDocumentStart;
  FToken := jtNone;
  SetLength(FContainers, 16);
end;

function TJsonScanner.Bytes: PByte;
begin
  Result := PByte(Pointer(FBuffer));
end;

procedure TJsonScanner.SetText(const Text: string);
begin
  if Length(Text) > FOptions.MaxDocumentSize then
    raise EJsonParseError.CreateAt(JsonTextPosition(1, 1, FOptions.MaxDocumentSize),
      Format('the text is longer than %d bytes', [FOptions.MaxDocumentSize]));
  FBuffer := Text;
  FCount := Length(Text);
  FPosition := 0;
  FBaseOffset := 0;
  FFinal := True;
end;

procedure TJsonScanner.Append(Data: Pointer; Count: SizeInt);
var
  Capacity: SizeInt;
begin
  if Count <= 0 then
    Exit;
  if FFinal then
    raise EJsonError.Create('text appended after the end was marked');
  if FBaseOffset + FCount + Count > FOptions.MaxDocumentSize then
    raise EJsonParseError.CreateAt(JsonTextPosition(FLine, FColumn, FOptions.MaxDocumentSize),
      Format('the text is longer than %d bytes', [FOptions.MaxDocumentSize]));
  if FCount + Count > Length(FBuffer) then
  begin
    Capacity := Length(FBuffer) * 2;
    if Capacity < FCount + Count then
      Capacity := FCount + Count;
    if Capacity < 256 then
      Capacity := 256;
    SetLength(FBuffer, Capacity);
  end;
  Move(Data^, FBuffer[FCount + 1], Count);
  Inc(FCount, Count);
end;

procedure TJsonScanner.Append(const Text: string);
begin
  if Text <> '' then
    Append(@Text[1], Length(Text));
end;

procedure TJsonScanner.MarkFinal;
begin
  FFinal := True;
end;

procedure TJsonScanner.DropScanned;
begin
  if FPosition = 0 then
    Exit;
  if FPosition < FCount then
    Move(FBuffer[FPosition + 1], FBuffer[1], FCount - FPosition);
  Dec(FCount, FPosition);
  Inc(FBaseOffset, FPosition);
  FPosition := 0;
  { A buffer that grew for one long token shrinks back. }
  if (Length(FBuffer) > 65536) and (FCount < Length(FBuffer) div 4) then
    SetLength(FBuffer, FCount * 2 + 256);
end;

function TJsonScanner.UnscannedBytes: SizeInt;
begin
  Result := FCount - FPosition;
end;

function TJsonScanner.CurrentPosition: TJsonTextPosition;
begin
  Result := JsonTextPosition(FLine, FColumn, FBaseOffset + FPosition);
end;

{ The position of byte Index, at or after FPosition on the same line
  (inside a token, where there are no line breaks). }
function TJsonScanner.PositionAt(Index: SizeInt): TJsonTextPosition;
var
  Scan: SizeInt;
  Column: Integer;
begin
  Column := FColumn;
  Scan := FPosition;
  while (Scan < Index) and (Scan < FCount) do
  begin
    if (Bytes[Scan] and $C0) <> $80 then
      Inc(Column);
    Inc(Scan);
  end;
  Result := JsonTextPosition(FLine, Column, FBaseOffset + Index);
end;

procedure TJsonScanner.Fail(const Reason: string);
begin
  raise EJsonParseError.CreateAt(CurrentPosition, Reason);
end;

procedure TJsonScanner.FailAt(Index: SizeInt; const Reason: string);
begin
  raise EJsonParseError.CreateAt(PositionAt(Index), Reason);
end;

procedure TJsonScanner.FailUnexpected(Index: SizeInt);
begin
  FailAt(Index, Format('unexpected %s: expected %s', [ByteDescription(Bytes[Index]), Expecting]));
end;

{ Moves past Count bytes of one line, counting characters. }
procedure TJsonScanner.Advance(Count: SizeInt);
var
  Index: SizeInt;
begin
  for Index := FPosition to FPosition + Count - 1 do
    if (Bytes[Index] and $C0) <> $80 then
      Inc(FColumn);
  Inc(FPosition, Count);
  FAfterCarriageReturn := False;
end;

{ Past a line break: CR, LF or CR LF (the LF of which adds no line).
  Line-delimited text may break lines only between values. }
procedure TJsonScanner.NewLine(IsCarriageReturn: Boolean);
begin
  if FOptions.LineDelimited then
  begin
    if FState = ssDocumentEnd then
      FState := ssDocumentStart
    else if FState <> ssDocumentStart then
      Fail('a value of line-delimited JSON may not span lines');
  end;
  if IsCarriageReturn or not FAfterCarriageReturn then
  begin
    Inc(FLine);
    FColumn := 1;
  end;
  FAfterCarriageReturn := IsCarriageReturn;
  Inc(FPosition);
end;

{ The UTF-8 byte order mark, allowed at the very start. False when the
  text so far is a beginning of one and more is needed. }
function TJsonScanner.SkipByteOrderMark: Boolean;
const
  Mark: array[0..2] of Byte = ($EF, $BB, $BF);
var
  Index: Integer;
begin
  Result := True;
  if FBaseOffset + FPosition <> 0 then
    Exit;
  for Index := 0 to 2 do
  begin
    if FPosition + Index >= FCount then
      Exit(FFinal);
    if Bytes[FPosition + Index] <> Mark[Index] then
      Exit;
  end;
  Inc(FPosition, 3);
end;

{ // to the end of the line (not taking the line break). False when the
  comment runs to the end of what is there and more may come. }
function TJsonScanner.SkipLineComment: Boolean;
var
  Scan: SizeInt;
  Step: Integer;
  CodePoint: LongWord;
begin
  Scan := FPosition + 2;
  while Scan < FCount do
  begin
    if Bytes[Scan] in [10, 13] then
      Break;
    if Bytes[Scan] >= $80 then
    begin
      Step := DecodeUtf8Sequence(Bytes + Scan, FCount - Scan, CodePoint);
      if (Step = Utf8CutShort) and not FFinal then
        Exit(False);
      if Step <= 0 then
        FailAt(Scan, 'invalid UTF-8 in a comment');
      Inc(Scan, Step);
    end
    else
      Inc(Scan);
  end;
  if (Scan >= FCount) and not FFinal then
    Exit(False);
  Advance(Scan - FPosition);
  Result := True;
end;

{ /* to */, lines counted. False when the end is not there yet. }
function TJsonScanner.SkipBlockComment: Boolean;
var
  Scan: SizeInt;
  Step: Integer;
  CodePoint: LongWord;
begin
  Scan := FPosition + 2;
  { Checked whole before anything is taken, so that stopping for more
    text leaves the comment unread. }
  while True do
  begin
    if Scan + 1 >= FCount then
    begin
      if not FFinal then
        Exit(False);
      Fail('a comment is not closed');
    end;
    if (Bytes[Scan] = Ord('*')) and (Bytes[Scan + 1] = Ord('/')) then
      Break;
    if Bytes[Scan] >= $80 then
    begin
      Step := DecodeUtf8Sequence(Bytes + Scan, FCount - Scan, CodePoint);
      if (Step = Utf8CutShort) and not FFinal then
        Exit(False);
      if Step <= 0 then
        FailAt(Scan, 'invalid UTF-8 in a comment');
      Inc(Scan, Step);
    end
    else
      Inc(Scan);
  end;
  Advance(2);
  while FPosition < Scan do
    case Bytes[FPosition] of
      10: NewLine(False);
      13: NewLine(True);
    else
      Advance(1);
    end;
  Advance(2);
  Result := True;
end;

{ White space and, when allowed, comments. False when what is there
  ends inside a comment (or a byte order mark) and more may come. }
function TJsonScanner.SkipSpace: Boolean;
begin
  if not SkipByteOrderMark then
    Exit(False);
  while FPosition < FCount do
    case Bytes[FPosition] of
      Ord(' '), 9:
        begin
          Inc(FPosition);
          Inc(FColumn);
          FAfterCarriageReturn := False;
        end;
      10: NewLine(False);
      13: NewLine(True);
      Ord('/'):
        begin
          if not FOptions.AllowComments then
            Exit(True);
          if FPosition + 1 >= FCount then
          begin
            if FFinal then
              Exit(True);
            Exit(False);
          end;
          case Bytes[FPosition + 1] of
            Ord('/'):
              if not SkipLineComment then
                Exit(False);
            Ord('*'):
              if not SkipBlockComment then
                Exit(False);
          else
            Exit(True);
          end;
        end;
    else
      Exit(True);
    end;
  Result := True;
end;

{ A string from the quote at FPosition: its decoded text and the index
  just past its closing quote. False when it is cut off and more may
  come. Nothing is taken. }
function TJsonScanner.ScanString(out Text: string; out Finish: SizeInt): Boolean;
var
  Scan, PlainStart: SizeInt;
  Decoded: TJsonTextBuffer;
  Character: Byte;
  Step, Digit, Index: Integer;
  CodePoint, Second: LongWord;
  Escaped: Boolean;

  procedure TakePlain(UpTo: SizeInt);
  begin
    if UpTo > PlainStart then
      Decoded.AppendBytes(Bytes + PlainStart, UpTo - PlainStart);
  end;

  procedure CheckLength;
  begin
    if Decoded.Count + (Scan - PlainStart) > FOptions.MaxStringLength then
      FailAt(Scan, Format('a string is longer than %d bytes', [FOptions.MaxStringLength]));
  end;

  { Four hex digits at Scan + 2 (after \u); -1 when not all there yet. }
  function ReadHex(At: SizeInt; out Value: LongWord): Boolean;
  var
    Position: Integer;
  begin
    Value := 0;
    Result := False;
    for Position := 0 to 3 do
    begin
      if At + Position >= FCount then
        Exit;
      Digit := HexValue(Bytes[At + Position]);
      if Digit < 0 then
        FailAt(At + Position, 'a \u escape needs four hexadecimal digits');
      Value := (Value shl 4) or LongWord(Digit);
    end;
    Result := True;
  end;

  function CutOff: Boolean;
  begin
    if not FFinal then
      Exit(True);
    FailAt(FPosition, 'a string is not closed');
    Result := False;
  end;

begin
  Text := '';
  Finish := FPosition;
  Result := False;
  Decoded.Clear;
  Escaped := False;
  Scan := FPosition + 1;
  PlainStart := Scan;
  while True do
  begin
    if Scan >= FCount then
    begin
      if CutOff then
        Exit;
    end;
    Character := Bytes[Scan];
    if Character = Ord('"') then
      Break;
    if Character < $20 then
      FailAt(Scan, 'a control character in a string must be escaped');
    if Character = Ord('\') then
    begin
      CheckLength;
      Escaped := True;
      TakePlain(Scan);
      if Scan + 1 >= FCount then
      begin
        if CutOff then
          Exit;
      end;
      case Chr(Bytes[Scan + 1]) of
        '"': Decoded.AppendChar('"');
        '\': Decoded.AppendChar('\');
        '/': Decoded.AppendChar('/');
        'b': Decoded.AppendChar(#8);
        'f': Decoded.AppendChar(#12);
        'n': Decoded.AppendChar(#10);
        'r': Decoded.AppendChar(#13);
        't': Decoded.AppendChar(#9);
        'u':
          begin
            if not ReadHex(Scan + 2, CodePoint) then
            begin
              if CutOff then
                Exit;
            end;
            Inc(Scan, 6);
            if (CodePoint >= $D800) and (CodePoint <= $DBFF) then
            begin
              { A high surrogate wants \u and a low one right after. }
              Second := 0;
              if (Scan + 1 < FCount) and (Bytes[Scan] = Ord('\')) and (Bytes[Scan + 1] = Ord('u')) then
              begin
                if not ReadHex(Scan + 2, Second) then
                begin
                  if CutOff then
                    Exit;
                end;
              end
              else if (Scan + 1 >= FCount) and not FFinal then
                { Not known yet whether the low half follows. }
                Exit;
              if (Second >= $DC00) and (Second <= $DFFF) then
              begin
                CodePoint := $10000 + ((CodePoint - $D800) shl 10) + (Second - $DC00);
                Inc(Scan, 6);
              end
              else if FOptions.ReplaceLoneSurrogates then
                CodePoint := ReplacementCharacter
              else
                FailAt(Scan - 6, 'a \u escape of a high surrogate without its low surrogate');
            end
            else if (CodePoint >= $DC00) and (CodePoint <= $DFFF) then
            begin
              if FOptions.ReplaceLoneSurrogates then
                CodePoint := ReplacementCharacter
              else
                FailAt(Scan - 6, 'a \u escape of a low surrogate without its high surrogate');
            end;
            Decoded.Append(EncodeUtf8(CodePoint));
            PlainStart := Scan;
            Continue;
          end;
      else
        FailAt(Scan, Format('invalid escape \%s', [Chr(Bytes[Scan + 1])]));
      end;
      Inc(Scan, 2);
      PlainStart := Scan;
      Continue;
    end;
    if Character >= $80 then
    begin
      Step := DecodeUtf8Sequence(Bytes + Scan, FCount - Scan, CodePoint);
      if Step = Utf8CutShort then
      begin
        if not FFinal then
          Exit;
        Step := Utf8Malformed;
      end;
      if Step = Utf8Malformed then
        FailAt(Scan, 'invalid UTF-8 in a string');
      Inc(Scan, Step);
    end
    else
      Inc(Scan);
    if (Scan - PlainStart) and 4095 = 0 then
      CheckLength;
  end;
  CheckLength;
  if Escaped then
  begin
    TakePlain(Scan);
    Text := Decoded.Text;
  end
  else
  begin
    SetLength(Text, Scan - PlainStart);
    for Index := 0 to Scan - PlainStart - 1 do
      Text[Index + 1] := Chr(Bytes[PlainStart + Index]);
  end;
  Finish := Scan + 1;
  Result := True;
end;

{ A number from FPosition (checked against the grammar, leading zeros
  refused): the index just past it. False when it may go on past what
  is there. }
function TJsonScanner.ScanNumber(out Finish: SizeInt): Boolean;
var
  Scan: SizeInt;

  function DigitsFrom(var At: SizeInt): SizeInt;
  begin
    Result := 0;
    while (At < FCount) and (Bytes[At] >= Ord('0')) and (Bytes[At] <= Ord('9')) do
    begin
      Inc(At);
      Inc(Result);
    end;
  end;

  function AtEnd: Boolean; inline;
  begin
    Result := Scan >= FCount;
  end;

begin
  Finish := FPosition;
  Result := False;
  Scan := FPosition;
  if Bytes[Scan] = Ord('-') then
  begin
    Inc(Scan);
    if AtEnd then
    begin
      if not FFinal then
        Exit;
      FailAt(Scan - 1, 'a minus sign without digits');
    end;
    if FOptions.AllowNonFiniteNumbers and (Bytes[Scan] = Ord('I')) then
    begin
      if not ScanWord('-Infinity') then
        Exit;
      Finish := FPosition + 9;
      Exit(True);
    end;
  end;
  if Bytes[Scan] = Ord('0') then
  begin
    Inc(Scan);
    if not AtEnd and (Bytes[Scan] >= Ord('0')) and (Bytes[Scan] <= Ord('9')) then
      FailAt(Scan - 1, 'a number may not start with a zero followed by more digits');
  end
  else if DigitsFrom(Scan) = 0 then
    FailAt(Scan, 'a minus sign without digits');
  if not AtEnd and (Bytes[Scan] = Ord('.')) then
  begin
    Inc(Scan);
    if DigitsFrom(Scan) = 0 then
    begin
      if AtEnd and not FFinal then
        Exit;
      FailAt(Scan, 'a decimal point without digits after it');
    end;
  end;
  if not AtEnd and (Bytes[Scan] in [Ord('e'), Ord('E')]) then
  begin
    Inc(Scan);
    if not AtEnd and (Bytes[Scan] in [Ord('+'), Ord('-')]) then
      Inc(Scan);
    if DigitsFrom(Scan) = 0 then
    begin
      if AtEnd and not FFinal then
        Exit;
      FailAt(Scan, 'an exponent without digits');
    end;
  end;
  if AtEnd and not FFinal then
    Exit;
  if Scan - FPosition > FOptions.MaxStringLength then
    FailAt(FPosition, Format('a number is longer than %d bytes', [FOptions.MaxStringLength]));
  Finish := Scan;
  Result := True;
end;

{ Word (true, false, null, NaN, Infinity, -Infinity) at FPosition; False
  when only a beginning of it is there and more may come. }
function TJsonScanner.ScanWord(const Word: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Word) do
  begin
    if FPosition + Index - 1 >= FCount then
    begin
      if FFinal then
        FailAt(FPosition, Format('expected %s', [Word]));
      Exit(False);
    end;
    if Bytes[FPosition + Index - 1] <> Ord(Word[Index]) then
    begin
      if Index = 1 then
        FailUnexpected(FPosition);
      FailAt(FPosition, Format('expected %s', [Word]));
    end;
  end;
  Result := True;
end;

function TJsonScanner.Expecting: string;
begin
  case FState of
    ssDocumentStart, ssValue, ssArrayNext: Result := 'a value';
    ssArrayFirst: Result := 'a value or '']''';
    ssObjectFirst: Result := 'a key (a string) or ''}''';
    ssObjectNext: Result := 'a key (a string)';
    ssColon: Result := ''':''';
    ssAfterValue:
      if InsideObject then
        Result := ''','' or ''}'''
      else
        Result := ''','' or '']''';
    ssDocumentEnd:
      if FOptions.LineDelimited then
        Result := 'a new line before the next value'
      else
        Result := 'the end of the text after the value';
  else
    Result := '?';
  end;
end;

function TJsonScanner.InsideObject: Boolean;
begin
  Result := (FDepth > 0) and (FContainers[FDepth - 1] = ContainerObject);
end;

function TJsonScanner.AcceptsValue: Boolean;
begin
  Result := FState in [ssDocumentStart, ssValue, ssArrayFirst, ssArrayNext];
end;

procedure TJsonScanner.EnterContainer(IsObject: Boolean);
begin
  if FDepth >= FOptions.MaxDepth then
    Fail(Format('nested deeper than %d', [FOptions.MaxDepth]));
  if FDepth >= Length(FContainers) then
    SetLength(FContainers, Length(FContainers) * 2);
  if IsObject then
    FContainers[FDepth] := ContainerObject
  else
    FContainers[FDepth] := ContainerArray;
  Inc(FDepth);
  if IsObject then
    FState := ssObjectFirst
  else
    FState := ssArrayFirst;
end;

procedure TJsonScanner.LeaveContainer(IsObject: Boolean);
var
  Allowed: Boolean;
begin
  if IsObject then
    Allowed := (FState = ssObjectFirst) or ((FState = ssAfterValue) and InsideObject) or
      ((FState = ssObjectNext) and FOptions.AllowTrailingCommas)
  else
    Allowed := (FState = ssArrayFirst) or ((FState = ssAfterValue) and not InsideObject) or
      ((FState = ssArrayNext) and FOptions.AllowTrailingCommas);
  if not Allowed then
  begin
    if (FState in [ssObjectNext, ssArrayNext]) then
      Fail('a comma before the end of a container');
    FailUnexpected(FPosition);
  end;
  Dec(FDepth);
  ValueDone;
end;

procedure TJsonScanner.ValueDone;
begin
  if FDepth = 0 then
  begin
    FState := ssDocumentEnd;
    Inc(FTopLevelValues);
  end
  else
    FState := ssAfterValue;
end;

function TJsonScanner.Next: TJsonTokenKind;
var
  Character: Byte;
  Finish: SizeInt;
  Text, NumberText: string;
  Index: SizeInt;
begin
  if FToken = jtEndOfInput then
    Exit(jtEndOfInput);
  FStringValue := '';
  while True do
  begin
    if not SkipSpace then
    begin
      FToken := jtNeedInput;
      Exit(jtNeedInput);
    end;
    if FPosition >= FCount then
    begin
      if not FFinal then
      begin
        FToken := jtNeedInput;
        Exit(jtNeedInput);
      end;
      if (FState = ssDocumentEnd) or ((FState = ssDocumentStart) and FOptions.LineDelimited) then
      begin
        FTokenPosition := CurrentPosition;
        FToken := jtEndOfInput;
        Exit(jtEndOfInput);
      end;
      if FState = ssDocumentStart then
        Fail('no value: the text is empty');
      Fail(Format('the text ends where %s was expected', [Expecting]));
    end;
    FTokenPosition := CurrentPosition;
    Character := Bytes[FPosition];
    case Chr(Character) of
      '{', '[':
        begin
          if not AcceptsValue then
            FailUnexpected(FPosition);
          EnterContainer(Character = Ord('{'));
          Advance(1);
          if Character = Ord('{') then
            FToken := jtBeginObject
          else
            FToken := jtBeginArray;
          Exit(FToken);
        end;
      '}', ']':
        begin
          LeaveContainer(Character = Ord('}'));
          Advance(1);
          if Character = Ord('}') then
            FToken := jtEndObject
          else
            FToken := jtEndArray;
          Exit(FToken);
        end;
      ',':
        begin
          if FState <> ssAfterValue then
            FailUnexpected(FPosition);
          if InsideObject then
            FState := ssObjectNext
          else
            FState := ssArrayNext;
          Advance(1);
        end;
      ':':
        begin
          if FState <> ssColon then
            FailUnexpected(FPosition);
          FState := ssValue;
          Advance(1);
        end;
      '"':
        begin
          if not (AcceptsValue or (FState in [ssObjectFirst, ssObjectNext])) then
            FailUnexpected(FPosition);
          if not ScanString(Text, Finish) then
          begin
            FToken := jtNeedInput;
            Exit(jtNeedInput);
          end;
          FStringValue := Text;
          if FState in [ssObjectFirst, ssObjectNext] then
          begin
            FState := ssColon;
            FToken := jtKey;
          end
          else
          begin
            ValueDone;
            FToken := jtString;
          end;
          Advance(Finish - FPosition);
          Exit(FToken);
        end;
      '-', '0'..'9':
        begin
          if not AcceptsValue then
            FailUnexpected(FPosition);
          if not ScanNumber(Finish) then
          begin
            FToken := jtNeedInput;
            Exit(jtNeedInput);
          end;
          SetLength(NumberText, Finish - FPosition);
          for Index := 0 to Finish - FPosition - 1 do
            NumberText[Index + 1] := Chr(Bytes[FPosition + Index]);
          JsonNumberFromText(NumberText, FNumber);
          ValueDone;
          Advance(Finish - FPosition);
          FToken := jtNumber;
          Exit(jtNumber);
        end;
      't', 'f', 'n', 'N', 'I':
        begin
          if not AcceptsValue then
            FailUnexpected(FPosition);
          case Chr(Character) of
            't': Text := 'true';
            'f': Text := 'false';
            'n': Text := 'null';
            'N': Text := 'NaN';
          else
            Text := 'Infinity';
          end;
          if (Character in [Ord('N'), Ord('I')]) and not FOptions.AllowNonFiniteNumbers then
            FailUnexpected(FPosition);
          if not ScanWord(Text) then
          begin
            FToken := jtNeedInput;
            Exit(jtNeedInput);
          end;
          case Chr(Character) of
            't': FToken := jtTrue;
            'f': FToken := jtFalse;
            'n': FToken := jtNull;
          else
            begin
              JsonNumberFromText(Text, FNumber);
              FToken := jtNumber;
            end;
          end;
          ValueDone;
          Advance(Length(Text));
          Exit(FToken);
        end;
    else
      FailUnexpected(FPosition);
    end;
  end;
end;

end.
