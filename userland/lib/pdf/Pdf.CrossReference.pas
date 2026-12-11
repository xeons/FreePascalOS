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
  The cross-reference (ISO 32000-1, 7.5.4 to 7.5.8): where each object
  is, from the file's xref tables or xref streams, and the trailer.

  Reading starts at the offset after the last "startxref" and follows
  /Prev back through every incremental update (each section visited
  once, so a loop of /Prev ends), and /XRefStm in hybrid files. The
  newest section's entry for an object wins; the trailer is the newest
  one, with keys only older ones have added. Linearized files need
  nothing special: their first-page section's /Prev leads to the rest.

  Repair (Rebuild) is for files whose cross-reference is missing or
  wrong: every "N G obj" in the file is found (the last one of a number
  wins, as an update would), every "trailer" dictionary is read (later
  ones win), and the objects inside object streams are added for
  numbers not found otherwise. Without a trailer naming a /Root, the
  document looks for a catalog itself.

  Object numbers are limited to MaximumObjectNumber, and the entry table
  grows only as entries are read, so a claimed /Size costs nothing.
}
unit Pdf.CrossReference;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Objects;

const
  MaximumObjectNumber = 8 * 1024 * 1024;

type
  TCrossReferenceKind = (EntryUnset, EntryFree, EntryInFile, EntryCompressed);

  TCrossReferenceEntry = record
    Kind: TCrossReferenceKind;
    { The offset in the file, or the object stream's number. }
    Offset: Int64;
    { The generation, or the index in the object stream. }
    Generation: LongInt;
  end;

  TCrossReference = class
  private
    FEntries: array of TCrossReferenceEntry;
    FCount: LongInt;
    FTrailer: TPdfObject;
    FData: PByte;
    FLength: SizeInt;
    FObjectStreams: array of LongInt;
    procedure Grow(Number: LongInt);
    procedure SetEntry(Number: LongInt; Kind: TCrossReferenceKind; Offset: Int64; Generation: LongInt;
      Override: Boolean);
    procedure MergeTrailer(Dictionary: TPdfObject; Newer: Boolean);
    function ReadTable(var Position: SizeInt): TPdfObject;
    function ReadStream(Position: SizeInt): TPdfObject;
    function ReadSection(Offset: Int64; var Visited: array of Int64; var VisitedCount: LongInt): Boolean;
  public
    constructor Create(Data: PByte; Length: SizeInt);
    destructor Destroy; override;
    { Reads the cross-reference from startxref; False if it is unusable. }
    function Load: Boolean;
    { Rebuilds everything by scanning the file. }
    procedure Rebuild;
    procedure Clear;
    function Entry(Number: LongInt): TCrossReferenceEntry;
    { Registers an object found inside an object stream during repair. }
    procedure AddCompressedEntry(Number, StreamNumber, Index: LongInt);
    property Count: LongInt read FCount;
    property Trailer: TPdfObject read FTrailer;
    { Object streams found by Rebuild (their numbers). }
    function ObjectStreamCount: LongInt;
    function ObjectStreamNumber(Index: LongInt): LongInt;
  end;

implementation

uses
  Pdf.Lexer,
  Pdf.Parser,
  Pdf.Filters;

constructor TCrossReference.Create(Data: PByte; Length: SizeInt);
begin
  inherited Create;
  FData := Data;
  FLength := Length;
  FTrailer := TPdfObject.Create(PdfDictionary);
end;

destructor TCrossReference.Destroy;
begin
  FTrailer.Free;
  inherited Destroy;
end;

procedure TCrossReference.Clear;
begin
  FEntries := nil;
  FCount := 0;
  FObjectStreams := nil;
  FTrailer.Free;
  FTrailer := TPdfObject.Create(PdfDictionary);
end;

procedure TCrossReference.Grow(Number: LongInt);
var
  NewSize, Index: LongInt;
begin
  if Number < FCount then
    Exit;
  if Number >= Length(FEntries) then
  begin
    NewSize := Length(FEntries) * 2;
    if NewSize < 1024 then
      NewSize := 1024;
    if NewSize <= Number then
      NewSize := Number + 1;
    SetLength(FEntries, NewSize);
  end;
  for Index := FCount to Number do
    FEntries[Index].Kind := EntryUnset;
  FCount := Number + 1;
end;

procedure TCrossReference.SetEntry(Number: LongInt; Kind: TCrossReferenceKind; Offset: Int64; Generation: LongInt;
  Override: Boolean);
begin
  if (Number < 0) or (Number > MaximumObjectNumber) then
    Exit;
  Grow(Number);
  if not Override and (FEntries[Number].Kind <> EntryUnset) then
    Exit;
  FEntries[Number].Kind := Kind;
  FEntries[Number].Offset := Offset;
  FEntries[Number].Generation := Generation;
end;

procedure TCrossReference.AddCompressedEntry(Number, StreamNumber, Index: LongInt);
begin
  SetEntry(Number, EntryCompressed, StreamNumber, Index, False);
end;

function TCrossReference.Entry(Number: LongInt): TCrossReferenceEntry;
begin
  if (Number >= 0) and (Number < FCount) then
    Result := FEntries[Number]
  else
  begin
    Result.Kind := EntryUnset;
    Result.Offset := 0;
    Result.Generation := 0;
  end;
end;

function TCrossReference.ObjectStreamCount: LongInt;
begin
  Result := Length(FObjectStreams);
end;

function TCrossReference.ObjectStreamNumber(Index: LongInt): LongInt;
begin
  Result := FObjectStreams[Index];
end;

procedure TCrossReference.MergeTrailer(Dictionary: TPdfObject; Newer: Boolean);
var
  Index: LongInt;
  Key: string;
begin
  if (Dictionary = nil) or not Dictionary.IsDictionaryLike then
    Exit;
  for Index := 0 to Dictionary.Count - 1 do
  begin
    Key := Dictionary.Keys[Index];
    if (Key = 'Prev') or (Key = 'XRefStm') or (Key = 'Filter') or (Key = 'DecodeParms') or (Key = 'W') or
      (Key = 'Index') or (Key = 'Length') or (Key = 'Type') then
      Continue;
    if Newer or not FTrailer.Has(Key) then
      FTrailer.SetValue(Key, Dictionary[Index].Clone);
  end;
end;

{ An xref table at Position (after the keyword) and its trailer. }
function TCrossReference.ReadTable(var Position: SizeInt): TPdfObject;
var
  Parser: TPdfParser;
  Token, Second, Third: TPdfToken;
  Start, EntryCount, Index: Int64;
  Offset: Int64;
  Generation: LongInt;
begin
  Result := nil;
  StartParser(Parser, FData, FLength, Position);
  while ParserToken(Parser, Token) do
  begin
    if (Token.Kind = TokenKeyword) and (Token.Text = 'trailer') then
    begin
      Result := ParseObject(Parser);
      if (Result <> nil) and (Result.Kind <> PdfDictionary) then
        FreeAndNil(Result);
      Break;
    end;
    if Token.Kind <> TokenInteger then
      Break;
    Start := Token.IntegerValue;
    if not ParserToken(Parser, Second) or (Second.Kind <> TokenInteger) then
      Break;
    EntryCount := Second.IntegerValue;
    if (Start < 0) or (EntryCount < 0) or (Start + EntryCount > MaximumObjectNumber + 1) then
      Break;
    Index := 0;
    while Index < EntryCount do
    begin
      if not ParserToken(Parser, Token) or (Token.Kind <> TokenInteger) then
      begin
        PushBackToken(Parser, Token);
        Break;
      end;
      if not ParserToken(Parser, Second) or (Second.Kind <> TokenInteger) or not ParserToken(Parser, Third) or
        (Third.Kind <> TokenKeyword) then
        Break;
      Offset := Token.IntegerValue;
      Generation := Second.IntegerValue;
      if (Third.Text = 'n') and (Offset > 0) then
        SetEntry(Start + Index, EntryInFile, Offset, Generation, False)
      else
        SetEntry(Start + Index, EntryFree, 0, Generation, False);
      Inc(Index);
    end;
  end;
  Position := Parser.Lexer.Position;
end;

function TCrossReference.ReadStream(Position: SizeInt): TPdfObject;
var
  Stream, WidthsObject, IndexObject: TPdfObject;
  Number, Generation: LongInt;
  Raw: TBytes;
  Decoded: TFilterResult;
  Context: TFilterContext;
  Widths: array[0..2] of LongInt;
  RowSize, Field, Byte, Pair: LongInt;
  Start, EntryCount, Item: Int64;
  Values: array[0..2] of Int64;
  Position2: SizeInt;
begin
  Result := nil;
  Stream := ParseIndirectObject(FData, FLength, Position, nil, Number, Generation);
  if Stream = nil then
    Exit;
  if Stream.Kind <> PdfStream then
  begin
    Stream.Free;
    Exit;
  end;
  WidthsObject := Stream.Find('W');
  if (WidthsObject = nil) or (WidthsObject.Kind <> PdfArray) or (WidthsObject.Count < 3) then
  begin
    Stream.Free;
    Exit;
  end;
  for Field := 0 to 2 do
  begin
    Widths[Field] := WidthsObject[Field].IntegerValue;
    if (Widths[Field] < 0) or (Widths[Field] > 8) then
    begin
      Stream.Free;
      Exit;
    end;
  end;
  RowSize := Widths[0] + Widths[1] + Widths[2];
  if RowSize = 0 then
  begin
    Stream.Free;
    Exit;
  end;
  SetLength(Raw, Stream.StreamLength);
  if Stream.StreamLength > 0 then
    Move(FData[Stream.StreamOffset], Raw[0], Stream.StreamLength);
  Context.Resolve := nil;
  Context.StreamData := nil;
  Context.HeightHint := 0;
  Decoded := DecodeFilters(Raw, Stream, Context);
  IndexObject := Stream.Find('Index');
  Position2 := 0;
  Pair := 0;
  repeat
    if (IndexObject <> nil) and (IndexObject.Kind = PdfArray) then
    begin
      if Pair * 2 + 1 >= IndexObject.Count then
        Break;
      Start := IndexObject[Pair * 2].IntegerValue;
      EntryCount := IndexObject[Pair * 2 + 1].IntegerValue;
    end
    else
    begin
      if Pair > 0 then
        Break;
      Start := 0;
      if Stream.Find('Size') <> nil then
        EntryCount := Stream.Find('Size').IntegerValue
      else
        EntryCount := 0;
    end;
    Inc(Pair);
    if (Start < 0) or (EntryCount < 0) or (Start > MaximumObjectNumber) then
      Break;
    Item := 0;
    while (Item < EntryCount) and (Position2 + RowSize <= Length(Decoded.Data)) do
    begin
      for Field := 0 to 2 do
      begin
        Values[Field] := 0;
        for Byte := 1 to Widths[Field] do
        begin
          Values[Field] := (Values[Field] shl 8) or Decoded.Data[Position2];
          Inc(Position2);
        end;
      end;
      if Widths[0] = 0 then
        Values[0] := 1;
      case Values[0] of
        0: SetEntry(Start + Item, EntryFree, 0, Values[2], False);
        1: if Values[1] > 0 then
             SetEntry(Start + Item, EntryInFile, Values[1], Values[2], False);
        2: if Values[1] <= MaximumObjectNumber then
             SetEntry(Start + Item, EntryCompressed, Values[1], Values[2], False);
      end;
      Inc(Item);
    end;
  until False;
  { The stream's dictionary is the trailer; its own entries go. }
  Stream.Kind := PdfDictionary;
  Result := Stream;
end;

function TCrossReference.ReadSection(Offset: Int64; var Visited: array of Int64; var VisitedCount: LongInt): Boolean;
var
  Position: SizeInt;
  Keyword: RawByteString;
  Dictionary, Value: TPdfObject;
  Index: LongInt;
  PreviousOffset, StreamOffset: Int64;
begin
  Result := False;
  if (Offset <= 0) or (Offset >= FLength) or (VisitedCount > High(Visited)) then
    Exit;
  for Index := 0 to VisitedCount - 1 do
    if Visited[Index] = Offset then
      Exit(True);
  Visited[VisitedCount] := Offset;
  Inc(VisitedCount);
  Position := Offset;
  while (Position < FLength) and IsWhiteSpace(FData[Position]) do
    Inc(Position);
  Keyword := KeywordAt(FData, FLength, Position);
  if Keyword = 'xref' then
  begin
    Inc(Position, 4);
    Dictionary := ReadTable(Position);
  end
  else
    Dictionary := ReadStream(Position);
  if Dictionary = nil then
    Exit;
  try
    MergeTrailer(Dictionary, VisitedCount = 1);
    Result := True;
    { A hybrid file's xref stream fills what the table leaves out. }
    Value := Dictionary.Find('XRefStm');
    if (Value <> nil) and (Value.Kind = PdfNumber) then
    begin
      StreamOffset := Value.IntegerValue;
      ReadSection(StreamOffset, Visited, VisitedCount);
    end;
    Value := Dictionary.Find('Prev');
    if (Value <> nil) and (Value.Kind = PdfNumber) then
    begin
      PreviousOffset := Value.IntegerValue;
      ReadSection(PreviousOffset, Visited, VisitedCount);
    end;
  finally
    Dictionary.Free;
  end;
end;

function TCrossReference.Load: Boolean;
var
  Position, SearchStart: SizeInt;
  Lexer: TPdfLexer;
  Token: TPdfToken;
  Visited: array[0..1023] of Int64;
  VisitedCount: LongInt;
begin
  Result := False;
  Clear;
  SearchStart := FLength - 64 * 1024;
  if SearchStart < 0 then
    SearchStart := 0;
  Position := -1;
  { The last "startxref" in the file's tail. }
  while True do
  begin
    SearchStart := FindBytes(FData, SearchStart, FLength, 'startxref');
    if SearchStart < 0 then
      Break;
    Position := SearchStart;
    Inc(SearchStart, 9);
  end;
  if Position < 0 then
    Exit;
  StartLexer(Lexer, FData, FLength, Position + 9);
  if not NextToken(Lexer, Token) or (Token.Kind <> TokenInteger) then
    Exit;
  VisitedCount := 0;
  if not ReadSection(Token.IntegerValue, Visited, VisitedCount) then
    Exit;
  Result := (FCount > 0) and FTrailer.Has('Root');
end;

procedure TCrossReference.Rebuild;
var
  Position, Walk, NumberStart, NumberEnd, GenerationStart: SizeInt;
  Number, Generation: Int64;
  Parser: TPdfParser;
  Dictionary, TypeObject: TPdfObject;
  Offset: SizeInt;
  ObjectNumber, ObjectGeneration: LongInt;
  Found: TPdfObject;

  function ReadDecimal(Start, Finish: SizeInt): Int64;
  var
    Index: SizeInt;
  begin
    Result := 0;
    for Index := Start to Finish - 1 do
      if Result < MaximumObjectNumber * 16 then
        Result := Result * 10 + FData[Index] - Ord('0');
  end;

begin
  Clear;
  Position := 0;
  while True do
  begin
    Position := FindBytes(FData, Position, FLength, 'obj');
    if Position < 0 then
      Break;
    { "obj" must end a keyword: not "endobj", not "objective". }
    if ((Position + 3 < FLength) and IsRegularCharacter(FData[Position + 3])) or
      ((Position > 0) and IsRegularCharacter(FData[Position - 1])) then
    begin
      Inc(Position, 3);
      Continue;
    end;
    Walk := Position - 1;
    while (Walk >= 0) and IsWhiteSpace(FData[Walk]) do
      Dec(Walk);
    GenerationStart := Walk;
    while (GenerationStart >= 0) and (FData[GenerationStart] in [Ord('0')..Ord('9')]) do
      Dec(GenerationStart);
    if (GenerationStart = Walk) or (Walk - GenerationStart > 5) then
    begin
      Inc(Position, 3);
      Continue;
    end;
    Generation := ReadDecimal(GenerationStart + 1, Walk + 1);
    Walk := GenerationStart;
    if (Walk < 0) or not IsWhiteSpace(FData[Walk]) then
    begin
      Inc(Position, 3);
      Continue;
    end;
    while (Walk >= 0) and IsWhiteSpace(FData[Walk]) do
      Dec(Walk);
    NumberEnd := Walk + 1;
    NumberStart := Walk;
    while (NumberStart >= 0) and (FData[NumberStart] in [Ord('0')..Ord('9')]) do
      Dec(NumberStart);
    Inc(NumberStart);
    if (NumberStart >= NumberEnd) or (NumberEnd - NumberStart > 8) or
      ((NumberStart > 0) and IsRegularCharacter(FData[NumberStart - 1])) then
    begin
      Inc(Position, 3);
      Continue;
    end;
    Number := ReadDecimal(NumberStart, NumberEnd);
    if (Number > 0) and (Number <= MaximumObjectNumber) and (Generation <= 65535) then
    begin
      SetEntry(Number, EntryInFile, NumberStart, Generation, True);
      { Object streams, for the objects inside them. }
      Offset := FindBytes(FData, Position + 3, Position + 200, '/ObjStm');
      if (Offset >= 0) then
      begin
        SetLength(FObjectStreams, Length(FObjectStreams) + 1);
        FObjectStreams[High(FObjectStreams)] := Number;
      end;
    end;
    Inc(Position, 3);
  end;
  { Trailers, oldest first so that later ones win. }
  Position := 0;
  while True do
  begin
    Position := FindBytes(FData, Position, FLength, 'trailer');
    if Position < 0 then
      Break;
    StartParser(Parser, FData, FLength, Position + 7);
    Dictionary := ParseObject(Parser);
    if (Dictionary <> nil) and (Dictionary.Kind = PdfDictionary) then
      MergeTrailer(Dictionary, True);
    Dictionary.Free;
    Inc(Position, 7);
  end;
  { Cross-reference streams carry trailers too. }
  if not FTrailer.Has('Root') then
  begin
    Position := 0;
    while True do
    begin
      Position := FindBytes(FData, Position, FLength, '/XRef');
      if Position < 0 then
        Break;
      Walk := Position;
      Inc(Position, 5);
      if (Position < FLength) and IsRegularCharacter(FData[Position]) then
        Continue;
      { Back to the start of its object. }
      Walk := Walk - 1;
      while (Walk > 0) and (Position - Walk < 4096) do
      begin
        if (FData[Walk] = Ord('o')) and (Walk + 3 <= FLength) and (CompareByte(FData[Walk], PAnsiChar('obj')^, 3) = 0)
        then
          Break;
        Dec(Walk);
      end;
      Found := nil;
      for Number := 1 to FCount - 1 do
        if (FEntries[Number].Kind = EntryInFile) and (FEntries[Number].Offset < Walk) and
          (Walk - FEntries[Number].Offset < 32) then
        begin
          Found := ParseIndirectObject(FData, FLength, FEntries[Number].Offset, nil, ObjectNumber, ObjectGeneration);
          Break;
        end;
      if Found <> nil then
      begin
        TypeObject := Found.Find('Type');
        if (TypeObject <> nil) and TypeObject.IsName('XRef') then
          MergeTrailer(Found, True);
        Found.Free;
      end;
    end;
  end;
end;

end.
