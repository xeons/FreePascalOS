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
  TPdfCanvas: what is drawn on one page of a written PDF, as the page's
  content stream (ISO 32000-1, 8 and 9) and the resources it names.

  Coordinates are points. A top-down page (the default) has its origin
  at the top left with y growing downwards, as a layout's are: the
  canvas starts the content with the matrix that flips it, and places
  images and text upright in it. A bottom-up page uses PDF's own space.

  - Paths: MoveTo, LineTo, CurveTo (cubic), QuadraticTo, ClosePath and
    Rectangle, then Fill (non-zero or even-odd), Stroke, FillAndStroke,
    Clip or EndPath; the stroke's width, caps, joins, miter limit and
    dashes.
  - Colours are Drawing.Colors' $AARRGGBB: the alpha goes into an
    ExtGState (ca for filling, CA for stroking), shared between pages
    (TPdfGraphicsStates), set only when it changes.
  - SaveState and RestoreState (q, Q) keep the colours' alpha with the
    rest of the graphics state; Transform concatenates a matrix (cm).
  - DrawImage puts an image in a rectangle; ShowGlyphs shows glyphs of a
    font at their positions (TJ with the adjustments between the
    font's advances and the given positions).
  - AddLink makes a rectangle of the page a link to a URI (in page
    coordinates, whatever the current matrix).
}
unit Pdf.WriterCanvas;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Drawing.Colors,
  Pdf.WriterFile,
  Pdf.WriterFonts,
  Pdf.WriterImages;

type
  TPdfLineCap = (LineCapButt, LineCapRound, LineCapSquare);
  TPdfLineJoin = (LineJoinMiter, LineJoinRound, LineJoinBevel);

  { A glyph to show: its id in the font, its pen position from the
    start of the run (points, along the baseline), and the text it
    stands for (UTF-8; '' for a glyph that only continues a character
    shown by the one before). }
  TPdfGlyph = record
    Glyph: LongWord;
    X: Double;
    Text: string;
  end;

  { The ExtGState objects for each pair of fill and stroke alpha. }
  TPdfGraphicsStates = class
  private
    FKeys: array of LongWord;
    FObjects: array of LongInt;
  public
    function ObjectFor(Builder: TPdfFileBuilder; FillAlpha, StrokeAlpha: Byte): LongInt;
  end;

  TPdfLink = record
    Left, Bottom, Right, Top: Double;
    Uri: string;
  end;
  TPdfLinks = array of TPdfLink;
  TObjectNumbers = array of LongInt;

  TPdfCanvas = class
  private
    FBuilder: TPdfFileBuilder;
    FStates: TPdfGraphicsStates;
    FWidth, FHeight: Double;
    FTopDown: Boolean;
    FContent: RawByteString;
    FUsed: SizeInt;
    FFontObjects, FImageObjects, FStateObjects: TObjectNumbers;
    FFillAlpha, FStrokeAlpha: Byte;
    FSavedAlpha: array of Word;
    FCurrentX, FCurrentY: Double;
    FLinks: TPdfLinks;
    procedure Emit(const Text: RawByteString);
    procedure NoteResource(Kind: Integer; Number: LongInt);
    procedure SetAlpha(FillAlpha, StrokeAlpha: Byte);
    function GetContent: RawByteString;
  public
    constructor Create(Builder: TPdfFileBuilder; States: TPdfGraphicsStates; Width, Height: Double;
      TopDown: Boolean);
    procedure SaveState;
    procedure RestoreState;
    procedure Transform(A, B, C, D, E, F: Double);
    procedure SetFillColor(Color: TColor);
    procedure SetStrokeColor(Color: TColor);
    procedure SetLineWidth(Width: Double);
    procedure SetLineCap(Cap: TPdfLineCap);
    procedure SetLineJoin(Join: TPdfLineJoin);
    procedure SetMiterLimit(Limit: Double);
    { No lengths: solid lines. }
    procedure SetDash(const Lengths: array of Double; Phase: Double);
    procedure MoveTo(X, Y: Double);
    procedure LineTo(X, Y: Double);
    procedure CurveTo(X1, Y1, X2, Y2, X3, Y3: Double);
    procedure QuadraticTo(ControlX, ControlY, X, Y: Double);
    procedure ClosePath;
    procedure Rectangle(X, Y, Width, Height: Double);
    procedure Fill(EvenOdd: Boolean = False);
    procedure Stroke;
    procedure FillAndStroke(EvenOdd: Boolean = False);
    { Intersects the clip with the path, which is then dropped. }
    procedure Clip(EvenOdd: Boolean = False);
    procedure EndPath;
    procedure ClipRectangle(X, Y, Width, Height: Double);
    procedure FillRectangle(X, Y, Width, Height: Double; Color: TColor);
    { Image in the rectangle whose top left corner (top-down; bottom
      left bottom-up) is X, Y. }
    procedure DrawImage(Image: TPdfImage; X, Y, Width, Height: Double);
    { Glyphs of Font at Size points, the run starting at X on the
      baseline Y, filled with Color. }
    procedure ShowGlyphs(Font: TPdfWriterFont; Size, X, Y: Double; const Glyphs: array of TPdfGlyph; Color: TColor);
    procedure AddLink(X, Y, Width, Height: Double; const Uri: string);
    { The page's /Resources dictionary. }
    function ResourcesDictionary: string;
    property Content: RawByteString read GetContent;
    property Width: Double read FWidth;
    property Height: Double read FHeight;
    property TopDown: Boolean read FTopDown;
    property Links: TPdfLinks read FLinks;
  end;

implementation

uses
  Pdf.WriterSyntax;

const
  ResourceFont = 0;
  ResourceImage = 1;
  ResourceState = 2;

function TPdfGraphicsStates.ObjectFor(Builder: TPdfFileBuilder; FillAlpha, StrokeAlpha: Byte): LongInt;
var
  Key: LongWord;
  Index: LongInt;
begin
  Key := LongWord(FillAlpha) shl 8 or StrokeAlpha;
  for Index := 0 to High(FKeys) do
    if FKeys[Index] = Key then
      Exit(FObjects[Index]);
  Result := Builder.AddObject('<< /Type /ExtGState /ca ' + PdfNumber(FillAlpha / 255) + ' /CA ' +
    PdfNumber(StrokeAlpha / 255) + ' >>');
  SetLength(FKeys, Length(FKeys) + 1);
  SetLength(FObjects, Length(FObjects) + 1);
  FKeys[High(FKeys)] := Key;
  FObjects[High(FObjects)] := Result;
end;

constructor TPdfCanvas.Create(Builder: TPdfFileBuilder; States: TPdfGraphicsStates; Width, Height: Double;
  TopDown: Boolean);
begin
  inherited Create;
  FBuilder := Builder;
  FStates := States;
  FWidth := Width;
  FHeight := Height;
  FTopDown := TopDown;
  FFillAlpha := 255;
  FStrokeAlpha := 255;
  if TopDown then
    Emit('1 0 0 -1 0 ' + PdfNumber(Height) + ' cm'#10);
end;

procedure TPdfCanvas.Emit(const Text: RawByteString);
begin
  if Text = '' then
    Exit;
  if FUsed + Length(Text) > Length(FContent) then
    SetLength(FContent, (FUsed + Length(Text)) * 2 + 256);
  Move(Text[1], FContent[FUsed + 1], Length(Text));
  Inc(FUsed, Length(Text));
end;

function TPdfCanvas.GetContent: RawByteString;
begin
  Result := Copy(FContent, 1, FUsed);
end;

procedure TPdfCanvas.NoteResource(Kind: Integer; Number: LongInt);

  procedure AddTo(var List: TObjectNumbers);
  var
    Index: LongInt;
  begin
    for Index := 0 to High(List) do
      if List[Index] = Number then
        Exit;
    SetLength(List, Length(List) + 1);
    List[High(List)] := Number;
  end;

begin
  case Kind of
    ResourceFont: AddTo(FFontObjects);
    ResourceImage: AddTo(FImageObjects);
  else
    AddTo(FStateObjects);
  end;
end;

procedure TPdfCanvas.SetAlpha(FillAlpha, StrokeAlpha: Byte);
var
  Number: LongInt;
begin
  if (FillAlpha = FFillAlpha) and (StrokeAlpha = FStrokeAlpha) then
    Exit;
  Number := FStates.ObjectFor(FBuilder, FillAlpha, StrokeAlpha);
  NoteResource(ResourceState, Number);
  Emit('/GS' + IntToStr(Number) + ' gs'#10);
  FFillAlpha := FillAlpha;
  FStrokeAlpha := StrokeAlpha;
end;

function ColorComponents(Color: TColor): string;
begin
  Result := PdfNumber(RedOf(Color) / 255) + ' ' + PdfNumber(GreenOf(Color) / 255) + ' ' +
    PdfNumber(BlueOf(Color) / 255);
end;

procedure TPdfCanvas.SaveState;
begin
  SetLength(FSavedAlpha, Length(FSavedAlpha) + 1);
  FSavedAlpha[High(FSavedAlpha)] := Word(FFillAlpha) shl 8 or FStrokeAlpha;
  Emit('q'#10);
end;

procedure TPdfCanvas.RestoreState;
begin
  if Length(FSavedAlpha) = 0 then
    Exit;
  FFillAlpha := FSavedAlpha[High(FSavedAlpha)] shr 8;
  FStrokeAlpha := FSavedAlpha[High(FSavedAlpha)] and $FF;
  SetLength(FSavedAlpha, Length(FSavedAlpha) - 1);
  Emit('Q'#10);
end;

procedure TPdfCanvas.Transform(A, B, C, D, E, F: Double);
begin
  Emit(PdfNumber(A) + ' ' + PdfNumber(B) + ' ' + PdfNumber(C) + ' ' + PdfNumber(D) + ' ' + PdfNumber(E) + ' ' +
    PdfNumber(F) + ' cm'#10);
end;

procedure TPdfCanvas.SetFillColor(Color: TColor);
begin
  SetAlpha(AlphaOf(Color), FStrokeAlpha);
  Emit(ColorComponents(Color) + ' rg'#10);
end;

procedure TPdfCanvas.SetStrokeColor(Color: TColor);
begin
  SetAlpha(FFillAlpha, AlphaOf(Color));
  Emit(ColorComponents(Color) + ' RG'#10);
end;

procedure TPdfCanvas.SetLineWidth(Width: Double);
begin
  Emit(PdfNumber(Width) + ' w'#10);
end;

procedure TPdfCanvas.SetLineCap(Cap: TPdfLineCap);
begin
  Emit(IntToStr(Ord(Cap)) + ' J'#10);
end;

procedure TPdfCanvas.SetLineJoin(Join: TPdfLineJoin);
begin
  Emit(IntToStr(Ord(Join)) + ' j'#10);
end;

procedure TPdfCanvas.SetMiterLimit(Limit: Double);
begin
  if Limit < 1 then
    Limit := 1;
  Emit(PdfNumber(Limit) + ' M'#10);
end;

procedure TPdfCanvas.SetDash(const Lengths: array of Double; Phase: Double);
var
  Index: LongInt;
  Text: string;
begin
  Text := '[';
  for Index := 0 to High(Lengths) do
  begin
    if Index > 0 then
      Text := Text + ' ';
    Text := Text + PdfNumber(Lengths[Index]);
  end;
  Emit(Text + '] ' + PdfNumber(Phase) + ' d'#10);
end;

procedure TPdfCanvas.MoveTo(X, Y: Double);
begin
  Emit(PdfNumber(X) + ' ' + PdfNumber(Y) + ' m'#10);
  FCurrentX := X;
  FCurrentY := Y;
end;

procedure TPdfCanvas.LineTo(X, Y: Double);
begin
  Emit(PdfNumber(X) + ' ' + PdfNumber(Y) + ' l'#10);
  FCurrentX := X;
  FCurrentY := Y;
end;

procedure TPdfCanvas.CurveTo(X1, Y1, X2, Y2, X3, Y3: Double);
begin
  Emit(PdfNumber(X1) + ' ' + PdfNumber(Y1) + ' ' + PdfNumber(X2) + ' ' + PdfNumber(Y2) + ' ' + PdfNumber(X3) + ' ' +
    PdfNumber(Y3) + ' c'#10);
  FCurrentX := X3;
  FCurrentY := Y3;
end;

procedure TPdfCanvas.QuadraticTo(ControlX, ControlY, X, Y: Double);
begin
  CurveTo(FCurrentX + 2 / 3 * (ControlX - FCurrentX), FCurrentY + 2 / 3 * (ControlY - FCurrentY),
    X + 2 / 3 * (ControlX - X), Y + 2 / 3 * (ControlY - Y), X, Y);
end;

procedure TPdfCanvas.ClosePath;
begin
  Emit('h'#10);
end;

procedure TPdfCanvas.Rectangle(X, Y, Width, Height: Double);
begin
  Emit(PdfNumber(X) + ' ' + PdfNumber(Y) + ' ' + PdfNumber(Width) + ' ' + PdfNumber(Height) + ' re'#10);
  FCurrentX := X;
  FCurrentY := Y;
end;

procedure TPdfCanvas.Fill(EvenOdd: Boolean);
begin
  if EvenOdd then
    Emit('f*'#10)
  else
    Emit('f'#10);
end;

procedure TPdfCanvas.Stroke;
begin
  Emit('S'#10);
end;

procedure TPdfCanvas.FillAndStroke(EvenOdd: Boolean);
begin
  if EvenOdd then
    Emit('B*'#10)
  else
    Emit('B'#10);
end;

procedure TPdfCanvas.Clip(EvenOdd: Boolean);
begin
  if EvenOdd then
    Emit('W* n'#10)
  else
    Emit('W n'#10);
end;

procedure TPdfCanvas.EndPath;
begin
  Emit('n'#10);
end;

procedure TPdfCanvas.ClipRectangle(X, Y, Width, Height: Double);
begin
  Rectangle(X, Y, Width, Height);
  Clip;
end;

procedure TPdfCanvas.FillRectangle(X, Y, Width, Height: Double; Color: TColor);
begin
  SetFillColor(Color);
  Rectangle(X, Y, Width, Height);
  Fill;
end;

procedure TPdfCanvas.DrawImage(Image: TPdfImage; X, Y, Width, Height: Double);
begin
  if Image = nil then
    Exit;
  NoteResource(ResourceImage, Image.ObjectNumber);
  { The image fills the unit square, its first row at the top. }
  if FTopDown then
    Emit('q ' + PdfNumber(Width) + ' 0 0 ' + PdfNumber(-Height) + ' ' + PdfNumber(X) + ' ' + PdfNumber(Y + Height) +
      ' cm /Im' + IntToStr(Image.ObjectNumber) + ' Do Q'#10)
  else
    Emit('q ' + PdfNumber(Width) + ' 0 0 ' + PdfNumber(Height) + ' ' + PdfNumber(X) + ' ' + PdfNumber(Y) +
      ' cm /Im' + IntToStr(Image.ObjectNumber) + ' Do Q'#10);
end;

procedure TPdfCanvas.ShowGlyphs(Font: TPdfWriterFont; Size, X, Y: Double; const Glyphs: array of TPdfGlyph;
  Color: TColor);
var
  Index, Resource, CurrentResource: LongInt;
  Code, Pending: RawByteString;
  Advance, Pen, Adjustment: Double;
  Open: Boolean;
  Flip: string;

  procedure FlushCodes;
  begin
    if Pending <> '' then
      Emit(PdfHexString(Pending));
    Pending := '';
  end;

  procedure CloseArray;
  begin
    FlushCodes;
    if Open then
      Emit('] TJ'#10);
    Open := False;
  end;

begin
  if (Font = nil) or (Length(Glyphs) = 0) or (Size <= 0) then
    Exit;
  SetFillColor(Color);
  if FTopDown then
    Flip := '-1'
  else
    Flip := '1';
  Emit('BT'#10);
  CurrentResource := 0;
  Open := False;
  Pending := '';
  Pen := 0;
  for Index := 0 to High(Glyphs) do
  begin
    if not Font.Encode(Glyphs[Index].Glyph, Glyphs[Index].Text, Resource, Code, Advance) then
      Continue;
    if Resource <> CurrentResource then
    begin
      CloseArray;
      NoteResource(ResourceFont, Resource);
      Emit('/F' + IntToStr(Resource) + ' ' + PdfNumber(Size) + ' Tf'#10);
      Emit('1 0 0 ' + Flip + ' ' + PdfNumber(X + Glyphs[Index].X) + ' ' + PdfNumber(Y) + ' Tm'#10'[');
      CurrentResource := Resource;
      Open := True;
      Pen := Glyphs[Index].X;
    end;
    { TJ's numbers move the pen back by thousandths of the font size. }
    Adjustment := (Pen - Glyphs[Index].X) * 1000 / Size;
    if Abs(Adjustment) >= 0.05 then
    begin
      FlushCodes;
      Emit(' ' + PdfNumber(Adjustment) + ' ');
    end;
    Pending := Pending + Code;
    Pen := Glyphs[Index].X + Advance * Size;
  end;
  CloseArray;
  Emit('ET'#10);
end;

procedure TPdfCanvas.AddLink(X, Y, Width, Height: Double; const Uri: string);
var
  Link: TPdfLink;
begin
  Link.Left := X;
  Link.Right := X + Width;
  if FTopDown then
  begin
    Link.Top := FHeight - Y;
    Link.Bottom := FHeight - Y - Height;
  end
  else
  begin
    Link.Bottom := Y;
    Link.Top := Y + Height;
  end;
  Link.Uri := Uri;
  SetLength(FLinks, Length(FLinks) + 1);
  FLinks[High(FLinks)] := Link;
end;

function TPdfCanvas.ResourcesDictionary: string;

  function Section(const Key, Prefix: string; const List: array of LongInt): string;
  var
    Index: LongInt;
  begin
    Result := '';
    if Length(List) = 0 then
      Exit;
    Result := ' /' + Key + ' <<';
    for Index := 0 to High(List) do
      Result := Result + ' /' + Prefix + IntToStr(List[Index]) + ' ' + PdfReference(List[Index]);
    Result := Result + ' >>';
  end;

begin
  Result := '<< /ProcSet [/PDF /Text /ImageB /ImageC]' + Section('Font', 'F', FFontObjects) +
    Section('XObject', 'Im', FImageObjects) + Section('ExtGState', 'GS', FStateObjects) + ' >>';
end;

end.
