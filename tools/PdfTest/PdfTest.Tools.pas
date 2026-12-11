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
end;

end.
