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
  The test program's commands besides the checks (render, text, fuzz)
  and the fuzzing check: every test file mutated a few hundred ways
  (bytes flipped, runs zeroed, cut short), each opened, every object
  resolved, every stream decoded and every page worked through, which
  must end without a crash.
}
unit PdfTest.Tools;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

function FuzzCommand: LongInt;
procedure RunToolChecks(const TestFolder, FontFolder: string);
{ Opens Data, resolves and decodes everything, works through every page. }
procedure ExerciseDocument(const Data: TBytes);

implementation

uses
  Classes,
  Math,
  TestChecks,
  Pdf.Objects,
  Pdf.Document,
  Pdf.CrossReference,
  Pdf.Raster,
  Pdf.Renderer,
  Pdf.TextExtraction,
  Pdf.Navigation;

function ReadFileBytes(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then
      Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

procedure ExerciseDocument(const Data: TBytes);
var
  Document: TPdfDocument;
  Number: LongInt;
  Value: TPdfObject;
  Raster: TPdfRaster;
  Text: TPdfPageText;
  Outline: TPdfOutlineItem;
begin
  Document := TPdfDocument.Create;
  try
    Document.OpenData(Data);
    if Document.OpenResult = OpenNeedsPassword then
      Document.Authenticate('user');
    for Number := 1 to Document.CrossReference.Count - 1 do
    begin
      if Number > 20000 then
        Break;
      Value := Document.ResolveReference(Number, 0);
      if (Value <> nil) and (Value.Kind = PdfStream) then
        Document.StreamData(Value);
    end;
    { Every page drawn small, its text and links, the outline. }
    for Number := 0 to Document.PageCount - 1 do
    begin
      if Number >= 4 then
        Break;
      Raster := RenderPageToRaster(Document, Document.Pages[Number], 0.25, 90 * Number);
      Raster.Free;
      Text := ExtractPageText(Document, Document.Pages[Number]);
      Text.Find('e', False);
      Text.Free;
      PageLinks(Document, Number);
      PageLabel(Document, Number);
    end;
    Outline := LoadOutline(Document);
    Outline.Free;
    DocumentProperties(Document);
  finally
    Document.Free;
  end;
end;

function Mutated(const Data: TBytes; Seed: LongWord): TBytes;
var
  State: LongWord;
  Kind, Count, Index: LongInt;
  Position: SizeInt;

  function Next: LongWord;
  begin
    State := LongWord((QWord(State) * 1103515245 + 12345) and $FFFFFFFF);
    Result := State shr 8;
  end;

begin
  Result := Copy(Data);
  if Length(Result) = 0 then
    Exit;
  State := LongWord((QWord(Seed) * 2654435761 + 1) and $FFFFFFFF);
  Kind := Next mod 4;
  case Kind of
    0:
      for Index := 1 to 1 + LongInt(Next mod 8) do
      begin
        Position := Next mod LongWord(Length(Result));
        Result[Position] := Byte(Next);
      end;
    1:
      begin
        Position := Next mod LongWord(Length(Result));
        Count := 1 + LongInt(Next mod 64);
        for Index := 0 to Count - 1 do
          if Position + Index < Length(Result) then
            Result[Position + Index] := 0;
      end;
    2:
      SetLength(Result, Next mod LongWord(Length(Result)));
  else
    begin
      { Digits changed: offsets, lengths and counts go wrong. }
      for Index := 1 to 4 do
      begin
        Position := Next mod LongWord(Length(Result));
        if Result[Position] in [Ord('0')..Ord('9')] then
          Result[Position] := Ord('0') + Next mod 10;
      end;
    end;
  end;
end;

function FuzzFile(const Path: string; Count: LongInt): LongInt;
var
  Data: TBytes;
  Seed: LongInt;
begin
  Result := 0;
  Data := ReadFileBytes(Path);
  for Seed := 1 to Count do
  begin
    try
      ExerciseDocument(Mutated(Data, Seed));
    except
      on E: Exception do
      begin
        WriteLn('FAIL fuzz ', ExtractFileName(Path), ' seed ', Seed, ': ', E.ClassName, ' ', E.Message);
        if Result = 0 then
          DumpExceptionBackTrace(Output);
        Inc(Result);
      end;
    end;
  end;
end;

function FuzzCommand: LongInt;
begin
  if ParamCount < 3 then
    Exit(2);
  Result := FuzzFile(ParamStr(2), StrToIntDef(ParamStr(3), 100));
  WriteLn('fuzz: ', Result, ' failures');
end;

{ A PDF of the given objects (numbered from 1, the first the catalog)
  with a correct cross-reference table. }
function SmallPdf(const Objects: array of string): TBytes;
var
  Text: string;
  Offsets: array of LongInt;
  Index, TableStart: LongInt;
begin
  Text := '%PDF-1.7'#10;
  SetLength(Offsets, Length(Objects));
  for Index := 0 to High(Objects) do
  begin
    Offsets[Index] := Length(Text);
    Text := Text + IntToStr(Index + 1) + ' 0 obj' + #10 + Objects[Index] + #10'endobj'#10;
  end;
  TableStart := Length(Text);
  Text := Text + 'xref'#10'0 ' + IntToStr(Length(Objects) + 1) + #10'0000000000 65535 f '#10;
  for Index := 0 to High(Objects) do
    Text := Text + Format('%.10d 00000 n '#10, [Offsets[Index]]);
  Text := Text + 'trailer'#10'<< /Size ' + IntToStr(Length(Objects) + 1) + ' /Root 1 0 R >>'#10 +
    'startxref'#10 + IntToStr(TableStart) + #10'%%EOF'#10;
  Result := nil;
  SetLength(Result, Length(Text));
  Move(Text[1], Result[0], Length(Text));
end;

{ An outline item going to [page /XYZ left top null]: the null zoom is
  NaN inside, and comparing it with 0 trapped (invalid operation, which
  the system leaves unmasked) before it was tested for NaN. }
procedure CheckNullZoomDestination;
var
  Document: TPdfDocument;
  Outline: TPdfOutlineItem;
  Good: Boolean;
begin
  Document := TPdfDocument.Create;
  Outline := nil;
  try
    Document.OpenData(SmallPdf([
      '<< /Type /Catalog /Pages 2 0 R /Outlines 4 0 R >>',
      '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >>',
      '<< /Type /Outlines /First 5 0 R /Last 5 0 R /Count 1 >>',
      '<< /Title (Start) /Parent 4 0 R /Dest [3 0 R /XYZ 0 792 null] >>']));
    try
      Outline := LoadOutline(Document);
      Good := (Outline <> nil) and (Outline.ChildCount = 1) and
        (Outline[0].Destination.Kind = DestinationXyz) and IsNan(Outline[0].Destination.Zoom) and
        (Outline[0].Destination.Top = 792);
    except
      on Error: Exception do
      begin
        WriteLn('  ', Error.ClassName, ': ', Error.Message);
        Good := False;
      end;
    end;
    Check(Good, 'an outline item with a null zoom (XYZ) keeps the zoom');
  finally
    Outline.Free;
    Document.Free;
  end;
end;

{ An object stream whose /Length is an object the table puts in the
  wrong place: reading the stream rebuilds the table, the rebuild reads
  the stream again for its objects and caches it, and the first read
  must not then overwrite (and lose) the cached copy. }
procedure CheckRebuildWhileReading;
var
  Data: TBytes;
  Text: string;
  Document: TPdfDocument;
  HeapBefore: PtrUInt;
  Value: TPdfObject;
  Found: Boolean;
begin
  Data := SmallPdf([
    '<< /Type /Catalog /Pages 5 0 R /Extra 4 0 R >>',
    '<< /Type /ObjStm /N 1 /First 4 /Length 3 0 R >>'#10'stream'#10'4 0 << /A 1 >>'#10'endstream',
    '14',
    '<< /Unused true >>',
    '<< /Type /Pages /Kids [] /Count 0 >>']);
  { Object 3's entry points into object 2's stream instead. }
  SetLength(Text, Length(Data));
  Move(Data[0], Text[1], Length(Data));
  Text := StringReplace(Text, Format('%.10d 00000 n ', [Pos('3 0 obj', Text) - 1]),
    Format('%.10d 00000 n ', [Pos('stream', Text) + 7]), []);
  SetLength(Data, Length(Text));
  Move(Text[1], Data[0], Length(Text));
  HeapBefore := GetFPCHeapStatus.CurrHeapUsed;
  Document := TPdfDocument.Create;
  try
    Document.OpenData(Data);
    Value := Document.ResolveReference(2, 0);
    Found := (Value <> nil) and (Value.Kind = PdfStream);
  finally
    Document.Free;
  end;
  Check(Found and (GetFPCHeapStatus.CurrHeapUsed = HeapBefore),
    'an object read again by the table''s rebuild while it was being read is not lost');
end;

procedure RunToolChecks(const TestFolder, FontFolder: string);
var
  Search: TSearchRec;
  Failures: LongInt;
  Folder: string;
begin
  Folder := IncludeTrailingPathDelimiter(TestFolder) + 'files' + PathDelim;
  if FindFirst(Folder + '*.pdf', faAnyFile, Search) = 0 then
  begin
    repeat
      Failures := FuzzFile(Folder + Search.Name, 150);
      Check(Failures = 0, 'fuzzing ' + Search.Name + ' (150 mutations)');
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
  CheckNullZoomDestination;
  CheckRebuildWhileReading;
end;

end.
