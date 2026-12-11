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
  Rendering checks: pixels probed on the generated graphics test pages,
  and the render command (PdfTest render FILE PAGE DPI OUTPUT.ppm
  [FONTFOLDER]) that compare-pdf-rendering.py uses against pdftoppm.
}
unit PdfTest.Rendering;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

function RenderCommand: LongInt;
function TextCommand: LongInt;
procedure RunRenderingChecks(const TestFolder, FontFolder: string);
procedure WritePortablePixmap(const Path: string; Width, Height: LongInt; const Pixels: array of LongWord);

implementation

uses
  Classes,
  TestChecks,
  Pdf.Document,
  Pdf.Raster,
  Pdf.Renderer,
  Pdf.TextExtraction,
  Pdf.FontSubstitution;

procedure WritePortablePixmap(const Path: string; Width, Height: LongInt; const Pixels: array of LongWord);
var
  Stream: TFileStream;
  Header: string;
  Row: array of Byte;
  X, Y: LongInt;
  Pixel, Alpha: LongWord;
begin
  Stream := TFileStream.Create(Path, fmCreate);
  try
    Header := Format('P6'#10'%d %d'#10'255'#10, [Width, Height]);
    Stream.WriteBuffer(Header[1], Length(Header));
    SetLength(Row, Width * 3);
    for Y := 0 to Height - 1 do
    begin
      for X := 0 to Width - 1 do
      begin
        Pixel := Pixels[Y * Width + X];
        { Premultiplied over white. }
        Alpha := 255 - (Pixel shr 24);
        Row[X * 3] := ((Pixel shr 16) and $FF) + Alpha;
        Row[X * 3 + 1] := ((Pixel shr 8) and $FF) + Alpha;
        Row[X * 3 + 2] := (Pixel and $FF) + Alpha;
      end;
      Stream.WriteBuffer(Row[0], Length(Row));
    end;
  finally
    Stream.Free;
  end;
end;

function RenderCommand: LongInt;
var
  Document: TPdfDocument;
  Raster: TPdfRaster;
  PageIndex: LongInt;
  Started: QWord;
begin
  Result := 1;
  if ParamCount < 5 then
  begin
    WriteLn('usage: PdfTest render FILE PAGE DPI OUTPUT.ppm [FONTFOLDER]');
    Exit(2);
  end;
  if ParamCount >= 6 then
    FontDirectory := ParamStr(6);
  Document := TPdfDocument.Create;
  try
    if Document.OpenFile(ParamStr(2)) <> OpenSucceeded then
    begin
      WriteLn('render: cannot open ', ParamStr(2));
      Exit;
    end;
    PageIndex := StrToIntDef(ParamStr(3), 1) - 1;
    if (PageIndex < 0) or (PageIndex >= Document.PageCount) then
    begin
      WriteLn('render: no page ', ParamStr(3));
      Exit;
    end;
    Started := GetTickCount64;
    Raster := RenderPageToRaster(Document, Document.Pages[PageIndex], StrToFloatDef(ParamStr(4), 72) / 72, 0);
    if Raster = nil then
      Exit;
    try
      WritePortablePixmap(ParamStr(5), Raster.Width, Raster.Height, Raster.Pixels);
      WriteLn('render: ', Raster.Width, 'x', Raster.Height, ' in ', GetTickCount64 - Started, ' ms');
    finally
      Raster.Free;
    end;
    Result := 0;
  finally
    Document.Free;
  end;
end;

function TextCommand: LongInt;
var
  Document: TPdfDocument;
  Text: TPdfPageText;
  Index: LongInt;
begin
  Result := 1;
  if ParamCount < 2 then
    Exit(2);
  if ParamCount >= 3 then
    FontDirectory := ParamStr(3);
  Document := TPdfDocument.Create;
  try
    if Document.OpenFile(ParamStr(2)) <> OpenSucceeded then
      Exit;
    for Index := 0 to Document.PageCount - 1 do
    begin
      Text := ExtractPageText(Document, Document.Pages[Index]);
      try
        WriteLn(Text.Text);
        WriteLn(#12);
      finally
        Text.Free;
      end;
    end;
    Result := 0;
  finally
    Document.Free;
  end;
end;

procedure CheckTextExtraction(const TestFolder: string);
var
  Document: TPdfDocument;
  Text: TPdfPageText;
  Matches: TTextMatches;
begin
  Document := TPdfDocument.Create;
  try
    Check(Document.OpenFile(TestFolder + 'files/text.pdf') = OpenSucceeded, 'text.pdf opens');
    if Document.PageCount < 1 then
      Exit;
    Text := ExtractPageText(Document, Document.Pages[0]);
    try
      Check(Text.Text = 'Hello World'#10'Second line'#10'Gap here', 'extracted text');
      if Text.Text <> 'Hello World'#10'Second line'#10'Gap here' then
        WriteLn('  extracted: "', Text.Text, '"');
      Matches := Text.Find('second LINE', False);
      Check((Length(Matches) = 1) and (Matches[0].First = 12) and (Matches[0].Last = 22), 'find ignoring case');
      Check(Length(Text.Find('second LINE', True)) = 0, 'find matching case');
      { "H" at 20 points from the left, its baseline 150 up: y down is 50. }
      Check((Abs(Text[0].Quad[0].X - 20) < 0.01) and (Abs(Text[0].Quad[0].Y - 50 - 0.22 * 24) < 0.01),
        'first glyph placed');
      Check(Text.CharacterAt(21, 45, 1) = 0, 'character at a point');
    finally
      Text.Free;
    end;
  finally
    Document.Free;
  end;
end;

function PixelAt(Raster: TPdfRaster; X, Y: LongInt): LongWord;
begin
  Result := Raster.Pixels[Y * Raster.Width + X] and $FFFFFF;
end;

function Near(Color, Expected: LongWord; Tolerance: LongInt): Boolean;
var
  Shift: LongInt;
begin
  Result := True;
  Shift := 0;
  while Shift <= 16 do
  begin
    if Abs(LongInt((Color shr Shift) and $FF) - LongInt((Expected shr Shift) and $FF)) > Tolerance then
      Exit(False);
    Inc(Shift, 8);
  end;
end;

procedure CheckPixel(Raster: TPdfRaster; X, Y: LongInt; Expected: LongWord; const Name: string);
var
  Color: LongWord;
begin
  Color := PixelAt(Raster, X, Y);
  Check(Near(Color, Expected, 6), Name);
  if not Near(Color, Expected, 6) then
    WriteLn('  ', Name, ': pixel at ', X, ',', Y, ' is ', IntToHex(Color, 6), ', expected ', IntToHex(Expected, 6));
end;

procedure RunRenderingChecks(const TestFolder, FontFolder: string);
var
  Document: TPdfDocument;
  Raster: TPdfRaster;
begin
  FontDirectory := FontFolder;
  CheckTextExtraction(TestFolder);
  Document := TPdfDocument.Create;
  try
    Check(Document.OpenFile(TestFolder + 'files/graphics.pdf') = OpenSucceeded, 'graphics.pdf opens');
    if Document.PageCount < 2 then
      Exit;
    { Page 1 at 1 pixel a point: device y is 200 - page y. }
    Raster := RenderPageToRaster(Document, Document.Pages[0], 1, 0);
    try
      Check((Raster.Width = 200) and (Raster.Height = 200), 'page size at 72 dpi');
      CheckPixel(Raster, 50, 150, $FF0000, 'filled red rectangle');
      CheckPixel(Raster, 190, 10, $FFFFFF, 'white outside the shapes');
      CheckPixel(Raster, 150, 180, $0000FF, 'blue stroke');
      CheckPixel(Raster, 10, 70, $808080, 'even-odd fill');
      CheckPixel(Raster, 40, 40, $FFFFFF, 'even-odd hole');
      CheckPixel(Raster, 150, 50, $EC008C, 'CMYK magenta');
    finally
      Raster.Free;
    end;
    Raster := RenderPageToRaster(Document, Document.Pages[1], 1, 0);
    try
      CheckPixel(Raster, 125, 75, $00FF00, 'translated green square');
      CheckPixel(Raster, 25, 175, $FF0000, 'clipped red inside the clip');
      CheckPixel(Raster, 75, 125, $FFFFFF, 'clipped red outside the clip');
      CheckPixel(Raster, 150, 150, $8080FF, 'half transparent blue');
    finally
      Raster.Free;
    end;
    Raster := RenderPageToRaster(Document, Document.Pages[0], 2, 90);
    try
      Check((Raster.Width = 400) and (Raster.Height = 400), 'rotated page size at 144 dpi');
      { Turned a quarter clockwise: page (50, 50) lands at (100, 100). }
      CheckPixel(Raster, 100, 100, $FF0000, 'rotated red rectangle');
    finally
      Raster.Free;
    end;
  finally
    Document.Free;
  end;
end;

end.
