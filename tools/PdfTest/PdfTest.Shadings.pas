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
  Checks of libpdf's shadings (Pdf.Shadings): every shading type painted
  and compared with poppler's rendering, then mutated for crashes.

  The files of shadings/ (made by make-shading-pdfs.py) each paint one
  shading on a 100 x 100 pt page, with sh inside a clip or as a pattern
  fill; the page's /ShadingTest says which, with the matrix and the
  rectangle, so no content stream renderer is needed. Each is painted
  at 72 dpi onto white and compared with NAME.ppm, pdftoppm's rendering
  at 72 dpi, twice: the plain mean absolute difference of all channels
  of all pixels, and the same with each pixel compared with the closest
  of the reference's 3 x 3 pixels around it.

  The renderers legitimately differ in two ways. Poppler antialiases the
  edges of mesh triangles, patches and domains where libpdf takes whole
  pixels by their centres, and it samples meshes about half a pixel off
  from pixel centres, which on steep gradients moves colours by up to
  ten levels; interiors otherwise agree within a level or two. The plain
  mean measured 0.4 to 4.4 and the neighbourhood mean 0.003 to 0.75, so
  the limits are 6 and 1. Real mistakes go far beyond them: choosing
  the smaller root of the radial equation measured 20.8 / 17.8, a wrong
  type 4 flag rule 9.7 / 5.8.

  Then each shading is cloned and mutated, deterministically: numbers
  replaced by extreme ones, entries removed, stream bytes flipped and
  cut short; every variant is loaded and painted through matrices
  ordinary, singular, huge and mirrored. Nothing may crash or hang.

  Set SHADING_DUMP to a folder to have each rendering written there as
  NAME.ppm.
}
unit PdfTest.Shadings;

{$mode objfpc}
{$H+}

interface

procedure RunShadingChecks(const DataFolder: string);

implementation

uses
  SysUtils,
  Classes,
  Math,
  Pdf.Objects,
  Pdf.Document,
  Pdf.Geometry,
  Pdf.Raster,
  Pdf.Shadings,
  TestChecks;

const
  MeanDifferenceLimit = 6.0;
  NeighbourDifferenceLimit = 1.0;
  MutationsPerFile = 300;

  ShadingFiles: array[0..13] of string = ('type1-function', 'type1-sampled-pattern', 'type2-extend',
    'type2-function-array-pattern', 'type2-gray-stitched-cm', 'type3-extend', 'type3-inside', 'type3-shrinking',
    'type3-bbox-pattern', 'type4-free', 'type4-function-pattern', 'type5-lattice', 'type6-coons',
    'type7-tensor-pattern');

type
  TShadingCase = record
    Document: TPdfDocument;
    Shading: TPdfObject;
    PatternFill: Boolean;
    Matrix: TPdfMatrix;
    Clip: TPixelBox;
    Width: LongInt;
    Height: LongInt;
  end;

function ReadPpmToken(const Data: TBytes; var Position: LongInt): string;
begin
  Result := '';
  while Position < Length(Data) do
  begin
    if Chr(Data[Position]) = '#' then
      while (Position < Length(Data)) and (Data[Position] <> 10) do
        Inc(Position)
    else if Data[Position] in [9, 10, 13, 32] then
      Inc(Position)
    else
      Break;
  end;
  while (Position < Length(Data)) and not (Data[Position] in [9, 10, 13, 32]) do
  begin
    Result := Result + Chr(Data[Position]);
    Inc(Position);
  end;
end;

{ A binary PPM (P6, maximum 255): its size and RGB bytes. }
function ReadPpm(const Path: string; out Width, Height: LongInt; out Pixels: TBytes): Boolean;
var
  Stream: TFileStream;
  Data: TBytes;
  Position: LongInt;
begin
  Result := False;
  Width := 0;
  Height := 0;
  Pixels := nil;
  if not FileExists(Path) then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Data, Stream.Size);
    if Length(Data) > 0 then
      Stream.ReadBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
  Position := 0;
  if ReadPpmToken(Data, Position) <> 'P6' then
    Exit;
  Width := StrToIntDef(ReadPpmToken(Data, Position), 0);
  Height := StrToIntDef(ReadPpmToken(Data, Position), 0);
  if (ReadPpmToken(Data, Position) <> '255') or (Width <= 0) or (Height <= 0) then
    Exit;
  Inc(Position);
  if Length(Data) - Position < Width * Height * 3 then
    Exit;
  Pixels := Copy(Data, Position, Width * Height * 3);
  Result := True;
end;

procedure WritePpm(const Path: string; Raster: TPdfRaster);
var
  Stream: TFileStream;
  Header: string;
  Row: TBytes;
  X, Y: LongInt;
  Color: LongWord;
begin
  Stream := TFileStream.Create(Path, fmCreate);
  try
    Header := Format('P6'#10'%d %d'#10'255'#10, [Raster.Width, Raster.Height]);
    Stream.WriteBuffer(Header[1], Length(Header));
    SetLength(Row, Raster.Width * 3);
    for Y := 0 to Raster.Height - 1 do
    begin
      for X := 0 to Raster.Width - 1 do
      begin
        Color := Raster.Pixels[Y * Raster.Width + X];
        Row[3 * X] := (Color shr 16) and $FF;
        Row[3 * X + 1] := (Color shr 8) and $FF;
        Row[3 * X + 2] := Color and $FF;
      end;
      Stream.WriteBuffer(Row[0], Length(Row));
    end;
  finally
    Stream.Free;
  end;
end;

function NumberAt(Document: TPdfDocument; Values: TPdfObject; Index: LongInt): Double;
begin
  Result := Document.ArrayNumber(Values, Index, 0);
end;

{ The shading of the file's page and what its content does with it. }
function OpenCase(const Path: string; out Test: TShadingCase): Boolean;
var
  Page: TPdfPage;
  Description, Values, Shadings: TPdfObject;
begin
  Result := False;
  FillChar(Test, SizeOf(Test), 0);
  Test.Document := TPdfDocument.Create;
  if (Test.Document.OpenFile(Path) <> OpenSucceeded) or (Test.Document.PageCount < 1) then
    Exit;
  Page := Test.Document.Pages[0];
  Test.Width := Round(RectangleWidth(Page.MediaBox));
  Test.Height := Round(RectangleHeight(Page.MediaBox));
  Shadings := Test.Document.GetDictionary(Page.Resources, 'Shading');
  Test.Shading := Test.Document.Get(Shadings, 'Sh0');
  Description := Test.Document.GetDictionary(Page.Dictionary, 'ShadingTest');
  if (Test.Shading = nil) or (Description = nil) then
    Exit;
  Test.PatternFill := Test.Document.GetName(Description, 'Mode') = 'Pattern';
  Test.Matrix := Test.Document.GetMatrix(Description, 'Matrix');
  Values := Test.Document.GetArray(Description, 'Clip');
  if (Values = nil) or (Values.Count < 4) then
    Exit;
  { Default user space to pixels: y flipped, one pixel a point. }
  Test.Clip := PixelBox(Round(NumberAt(Test.Document, Values, 0)), Test.Height -
    Round(NumberAt(Test.Document, Values, 3)), Round(NumberAt(Test.Document, Values, 2)),
    Test.Height - Round(NumberAt(Test.Document, Values, 1)));
  Result := True;
end;

function PageToPixels(const Test: TShadingCase): TPdfMatrix;
begin
  Result := PdfMatrix(1, 0, 0, -1, 0, Test.Height);
end;

function RenderCase(const Test: TShadingCase; ShadingObject: TPdfObject; const Matrix: TPdfMatrix): TPdfRaster;
var
  Shading: TPdfShading;
begin
  Result := TPdfRaster.Create(Test.Width, Test.Height, $FFFFFFFF);
  Shading := LoadShading(Test.Document, ShadingObject, nil);
  try
    if Shading <> nil then
      PaintShading(PaintTarget(Result, nil, nil, 255, BlendNormal), Shading, Matrix, Test.Clip, nil,
        Test.PatternFill);
  finally
    Shading.Free;
  end;
end;

function PixelDifference(Color: LongWord; const Reference: TBytes; Index: LongInt): LongInt;
begin
  Result := Abs(LongInt((Color shr 16) and $FF) - Reference[3 * Index]) +
    Abs(LongInt((Color shr 8) and $FF) - Reference[3 * Index + 1]) +
    Abs(LongInt(Color and $FF) - Reference[3 * Index + 2]);
end;

{ The mean absolute difference of all channels; with Neighbourhood, each
  pixel is compared with the closest of the reference's 3 x 3 pixels
  around it instead (forgiving edges and half-pixel shifts). }
function MeanDifference(Raster: TPdfRaster; const Reference: TBytes; Neighbourhood: Boolean): Double;
var
  X, Y, NeighbourX, NeighbourY, Best, Difference: LongInt;
  Color: LongWord;
  Total: Int64;
begin
  Total := 0;
  for Y := 0 to Raster.Height - 1 do
    for X := 0 to Raster.Width - 1 do
    begin
      Color := Raster.Pixels[Y * Raster.Width + X];
      Best := PixelDifference(Color, Reference, Y * Raster.Width + X);
      if Neighbourhood then
        for NeighbourY := Max(0, Y - 1) to Min(Raster.Height - 1, Y + 1) do
          for NeighbourX := Max(0, X - 1) to Min(Raster.Width - 1, X + 1) do
          begin
            Difference := PixelDifference(Color, Reference, NeighbourY * Raster.Width + NeighbourX);
            if Difference < Best then
              Best := Difference;
          end;
      Inc(Total, Best);
    end;
  Result := Total / (3.0 * Raster.Width * Raster.Height);
end;

procedure CompareWithReference(const Folder, Name: string);
var
  Test: TShadingCase;
  Raster: TPdfRaster;
  Reference: TBytes;
  Width, Height: LongInt;
  Difference, NeighbourDifference: Double;
  DumpFolder: string;
begin
  if not OpenCase(Folder + Name + '.pdf', Test) then
  begin
    Check(False, 'shading ' + Name + ' opens');
    Test.Document.Free;
    Exit;
  end;
  Raster := RenderCase(Test, Test.Shading, MultiplyMatrices(Test.Matrix, PageToPixels(Test)));
  try
    DumpFolder := GetEnvironmentVariable('SHADING_DUMP');
    if DumpFolder <> '' then
      WritePpm(IncludeTrailingPathDelimiter(DumpFolder) + Name + '.ppm', Raster);
    if not ReadPpm(Folder + Name + '.ppm', Width, Height, Reference) or (Width <> Raster.Width) or
      (Height <> Raster.Height) then
    begin
      Check(False, 'shading ' + Name + ' reference readable');
      Exit;
    end;
    Difference := MeanDifference(Raster, Reference, False);
    NeighbourDifference := MeanDifference(Raster, Reference, True);
    Check((Difference < MeanDifferenceLimit) and (NeighbourDifference < NeighbourDifferenceLimit),
      Format('shading %s matches pdftoppm (mean difference %.3f, against neighbours %.3f)',
      [Name, Difference, NeighbourDifference]));
  finally
    Raster.Free;
    Test.Document.Free;
  end;
end;

{ Painting large and through a coverage mask: the shading scaled 15
  times onto 1500 x 1500 pixels with a mask over a box inside, the mask
  empty on odd rows; nothing may change outside the box or where the
  mask is empty, and the time is printed. }
procedure CheckLargeMaskedPaint(const Folder, Name: string);
const
  Scale = 15;
  BoxLeft = 100;
  BoxTop = 200;
  BoxRight = 1400;
  BoxBottom = 1300;
var
  Test: TShadingCase;
  Raster: TPdfRaster;
  Shading: TPdfShading;
  Mask: TBytes;
  Matrix: TPdfMatrix;
  X, Y, BoxWidth: LongInt;
  Clean: Boolean;
  Started: QWord;
begin
  if not OpenCase(Folder + Name + '.pdf', Test) then
  begin
    Test.Document.Free;
    Exit;
  end;
  BoxWidth := BoxRight - BoxLeft;
  SetLength(Mask, BoxWidth * (BoxBottom - BoxTop));
  for Y := 0 to BoxBottom - BoxTop - 1 do
    for X := 0 to BoxWidth - 1 do
      Mask[Y * BoxWidth + X] := 255 * Ord(not Odd(Y));
  Raster := TPdfRaster.Create(Test.Width * Scale, Test.Height * Scale, $FFFFFFFF);
  Shading := LoadShading(Test.Document, Test.Shading, nil);
  try
    Matrix := MultiplyMatrices(Test.Matrix, PdfMatrix(Scale, 0, 0, -Scale, 0, Test.Height * Scale));
    Started := GetTickCount64;
    PaintShading(PaintTarget(Raster, nil, nil, 255, BlendNormal), Shading, Matrix,
      PixelBox(BoxLeft, BoxTop, BoxRight, BoxBottom), @Mask[0], Test.PatternFill);
    Clean := True;
    for Y := 0 to Raster.Height - 1 do
      for X := 0 to Raster.Width - 1 do
        if ((X < BoxLeft) or (X >= BoxRight) or (Y < BoxTop) or (Y >= BoxBottom) or Odd(Y - BoxTop)) and
          (Raster.Pixels[Y * Raster.Width + X] <> $FFFFFFFF) then
          Clean := False;
    Check((Shading <> nil) and Clean, Format('shading %s painted large stays inside its mask (%d ms)',
      [Name, GetTickCount64 - Started]));
  finally
    Shading.Free;
    Raster.Free;
    Test.Document.Free;
  end;
end;

{ Mutation }

function ExtremeNumber: Double;
begin
  case Random(12) of
    0: Result := 0;
    1: Result := -1;
    2: Result := 1e30;
    3: Result := -1e30;
    4: Result := 2147483648.0;
    5: Result := 1e-30;
    6: Result := Random(100000);
    7: Result := -Random(1000) / 7;
    8: Result := 33;
    9: Result := 64;
    10: Result := 1e9;
  else
    Result := Random * 4 - 2;
  end;
end;

{ Inside functions (Gentle) numbers stay small: Pdf.Functions is checked
  by its own tests, and these checks are about the shadings. }
procedure MutateObject(Value: TPdfObject; Depth: LongInt; Gentle: Boolean);
var
  Index: LongInt;
  Removed: TPdfObject;
  InsideFunction: Boolean;
begin
  if (Value = nil) or (Depth > 8) then
    Exit;
  case Value.Kind of
    PdfNumber:
      if Random(6) = 0 then
      begin
        if Gentle then
          Value.NumberValue := Random(9) - 2
        else
          Value.NumberValue := ExtremeNumber;
        Value.IsInteger := Frac(Value.NumberValue) = 0;
      end;
    PdfBoolean:
      if Random(4) = 0 then
        Value.BooleanValue := not Value.BooleanValue;
    PdfArray, PdfDictionary, PdfStream:
      begin
        for Index := 0 to Value.Count - 1 do
        begin
          InsideFunction := Gentle or ((Value.Kind <> PdfArray) and ((Value.Keys[Index] = 'Function') or
            (Value.Keys[Index] = 'Functions')));
          MutateObject(Value[Index], Depth + 1, InsideFunction);
        end;
        if (Value.Kind <> PdfArray) and (Value.Count > 0) and (Random(10) = 0) then
        begin
          Removed := Value.Extract(Value.Keys[Random(Value.Count)]);
          Removed.Free;
        end;
      end;
  end;
end;

procedure MutateStreamBytes(Document: TPdfDocument; Stream: TPdfObject);
var
  Data: TBytes;
  Index, Count: LongInt;
begin
  if Stream.Kind <> PdfStream then
    Exit;
  Data := Document.StreamData(Stream);
  if Length(Data) > 0 then
  begin
    Count := 1 + Random(8);
    for Index := 1 to Count do
      Data[Random(Length(Data))] := Random(256);
    if Random(3) = 0 then
      SetLength(Data, Random(Length(Data) + 1));
  end;
  Stream.StreamBytes := Data;
  Stream.HasOwnBytes := True;
end;

function MutationMatrix(const Base: TPdfMatrix): TPdfMatrix;
begin
  case Random(8) of
    0: Result := PdfMatrix(0, 0, 0, 0, 0, 0);
    1: Result := PdfMatrix(1e8, 0, 0, -1e8, 0, 100);
    2: Result := PdfMatrix(1e-6, 0, 0, -1e-6, 50, 50);
    3: Result := PdfMatrix(-3, 1, 0.5, 2, 120, -40);
    4: Result := PdfMatrix(1, 1, 1, 1, 0, 0);
  else
    Result := Base;
  end;
end;

procedure RunMutations(const Folder, Name: string);
var
  Test: TShadingCase;
  Mutant: TPdfObject;
  Original: TPdfObject;
  Attempt: LongInt;
  Raster: TPdfRaster;
  Base: TPdfMatrix;
begin
  if not OpenCase(Folder + Name + '.pdf', Test) then
  begin
    Test.Document.Free;
    Exit;
  end;
  try
    Original := Test.Document.Resolve(Test.Shading);
    Base := MultiplyMatrices(Test.Matrix, PageToPixels(Test));
    for Attempt := 1 to MutationsPerFile do
    begin
      Mutant := Original.Clone;
      try
        MutateObject(Mutant, 0, False);
        if Random(2) = 0 then
          MutateStreamBytes(Test.Document, Mutant);
        Raster := RenderCase(Test, Mutant, MutationMatrix(Base));
        Raster.Free;
      finally
        Mutant.Free;
      end;
    end;
  finally
    Test.Document.Free;
  end;
  Check(True, 'shading ' + Name + ' survives mutations');
end;

procedure RunShadingChecks(const DataFolder: string);
var
  Folder: string;
  Index: LongInt;
begin
  Folder := IncludeTrailingPathDelimiter(DataFolder) + 'shadings' + PathDelim;
  for Index := 0 to High(ShadingFiles) do
    CompareWithReference(Folder, ShadingFiles[Index]);
  for Index := 0 to High(ShadingFiles) do
    CheckLargeMaskedPaint(Folder, ShadingFiles[Index]);
  RandSeed := 20261210;
  for Index := 0 to High(ShadingFiles) do
    RunMutations(Folder, ShadingFiles[Index]);
end;

end.
