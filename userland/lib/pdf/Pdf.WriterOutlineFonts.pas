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
  A font written from glyph outlines (TPdfOutlineFont), for a font whose
  file is not at hand (a web font decoded in memory) or cannot be
  embedded: each glyph shown becomes a Type 3 glyph procedure, its
  outline as a path in 1000 units to the em filled with the text's
  colour (d1). A Type 3 font has single-byte codes, so the glyphs go
  into parts of 256, each its own font dictionary with its widths,
  Differences encoding and ToUnicode CMap.

  The outline is read when the glyph is first shown (Encode), so the
  TOutlineFont only needs to live while text is being added.
}
unit Pdf.WriterOutlineFonts;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Font.Outlines,
  Pdf.WriterFile,
  Pdf.WriterFonts;

type
  TOutlineFontPart = record
    FontObject: LongInt;
    Procedures: array of string;
    Widths: array of Double;
    Texts: array of string;
    Count: LongInt;
  end;

  TPdfOutlineFont = class(TPdfWriterFont)
  private
    FFont: TOutlineFont;
    FBuilder: TPdfFileBuilder;
    { Part * 256 + code + 1 of each glyph shown, 0 for the others. }
    FSlots: array of LongInt;
    FParts: array of TOutlineFontPart;
    function GlyphProcedure(Glyph: LongWord; out Width: Double): string;
  public
    constructor Create(Builder: TPdfFileBuilder; Font: TOutlineFont);
    function Encode(Glyph: LongWord; const Text: string; out Resource: LongInt; out Code: RawByteString;
      out Advance: Double): Boolean; override;
    procedure Finish(Builder: TPdfFileBuilder); override;
  end;

{ The outline as path operators (m, l, c, h), its points scaled by
  Scale; the bounding box of its points, scaled. }
function OutlinePath(constref Outline: TGlyphOutline; Scale: Double; out Left, Bottom, Right, Top: Double): string;

implementation

uses
  Pdf.WriterSyntax;

type
  TPathPoint = record
    X, Y: Double;
  end;

function PointOf(constref Point: TOutlinePoint; Scale: Double): TPathPoint;
begin
  Result.X := Point.X * Scale;
  Result.Y := Point.Y * Scale;
end;

function Midpoint(constref A, B: TPathPoint): TPathPoint;
begin
  Result.X := (A.X + B.X) / 2;
  Result.Y := (A.Y + B.Y) / 2;
end;

function Coordinates(constref Point: TPathPoint): string;
begin
  Result := PdfNumber(Point.X) + ' ' + PdfNumber(Point.Y);
end;

function OutlinePath(constref Outline: TGlyphOutline; Scale: Double; out Left, Bottom, Right, Top: Double): string;
var
  Contour, First, Last, Count, Index, Sequence: LongInt;
  Points: array of TOutlinePoint;
  Start, Current, Point, Next, Control1, Control2, Finish: TPathPoint;
  Kinds: array of Byte; { 0 on the curve, 1 quadratic control, 2 cubic control }
  Places: array of TPathPoint;

  procedure Take(constref Source: TOutlinePoint);
  begin
    Places[Sequence] := PointOf(Source, Scale);
    if Source.OnCurve then
      Kinds[Sequence] := 0
    else if Source.Cubic then
      Kinds[Sequence] := 2
    else
      Kinds[Sequence] := 1;
    Inc(Sequence);
  end;

begin
  Result := '';
  Left := 0;
  Bottom := 0;
  Right := 0;
  Top := 0;
  for Index := 0 to Outline.PointCount - 1 do
  begin
    Point := PointOf(Outline.Points[Index], Scale);
    if (Index = 0) or (Point.X < Left) then
      Left := Point.X;
    if (Index = 0) or (Point.X > Right) then
      Right := Point.X;
    if (Index = 0) or (Point.Y < Bottom) then
      Bottom := Point.Y;
    if (Index = 0) or (Point.Y > Top) then
      Top := Point.Y;
  end;
  First := 0;
  for Contour := 0 to Outline.ContourCount - 1 do
  begin
    Last := Outline.ContourEnds[Contour];
    Count := Last - First + 1;
    if (Count < 2) or (Last >= Outline.PointCount) then
    begin
      First := Last + 1;
      Continue;
    end;
    Points := Copy(Outline.Points, First, Count);
    First := Last + 1;
    { The walk starts on the curve and ends back at the start. }
    Kinds := nil;
    Places := nil;
    SetLength(Kinds, Count + 1);
    SetLength(Places, Count + 1);
    Sequence := 0;
    if Points[0].OnCurve then
    begin
      Start := PointOf(Points[0], Scale);
      for Index := 1 to Count - 1 do
        Take(Points[Index]);
    end
    else if Points[Count - 1].OnCurve then
    begin
      Start := PointOf(Points[Count - 1], Scale);
      for Index := 0 to Count - 2 do
        Take(Points[Index]);
    end
    else
    begin
      Start := Midpoint(PointOf(Points[0], Scale), PointOf(Points[Count - 1], Scale));
      for Index := 0 to Count - 1 do
        Take(Points[Index]);
    end;
    Places[Sequence] := Start;
    Kinds[Sequence] := 0;
    Inc(Sequence);
    Result := Result + Coordinates(Start) + ' m'#10;
    Current := Start;
    Index := 0;
    while Index < Sequence do
    begin
      Point := Places[Index];
      case Kinds[Index] of
        0:
          begin
            Result := Result + Coordinates(Point) + ' l'#10;
            Current := Point;
            Inc(Index);
          end;
        2:
          begin
            Control1 := Point;
            if Index + 2 < Sequence then
            begin
              Control2 := Places[Index + 1];
              Finish := Places[Index + 2];
            end
            else
            begin
              Control2 := Point;
              Finish := Start;
            end;
            Result := Result + Coordinates(Control1) + ' ' + Coordinates(Control2) + ' ' + Coordinates(Finish) +
              ' c'#10;
            Current := Finish;
            Inc(Index, 3);
          end;
      else
        begin
          Next := Places[Index + 1];
          if Kinds[Index + 1] = 0 then
            Inc(Index, 2)
          else
          begin
            Next := Midpoint(Point, Next);
            Inc(Index);
          end;
          { A quadratic curve as the cubic that draws the same. }
          Control1.X := Current.X + 2 / 3 * (Point.X - Current.X);
          Control1.Y := Current.Y + 2 / 3 * (Point.Y - Current.Y);
          Control2.X := Next.X + 2 / 3 * (Point.X - Next.X);
          Control2.Y := Next.Y + 2 / 3 * (Point.Y - Next.Y);
          Result := Result + Coordinates(Control1) + ' ' + Coordinates(Control2) + ' ' + Coordinates(Next) + ' c'#10;
          Current := Next;
        end;
      end;
    end;
    Result := Result + 'h'#10;
  end;
end;

constructor TPdfOutlineFont.Create(Builder: TPdfFileBuilder; Font: TOutlineFont);
begin
  inherited Create;
  FBuilder := Builder;
  FFont := Font;
  SetLength(FSlots, Font.GlyphCount);
end;

function TPdfOutlineFont.GlyphProcedure(Glyph: LongWord; out Width: Double): string;
var
  Outline: TGlyphOutline;
  Scale, Left, Bottom, Right, Top: Double;
  Path: string;
begin
  Scale := 1000 / FFont.UnitsPerEm;
  Width := FFont.AdvanceUnits(Glyph) * Scale;
  Path := '';
  Left := 0;
  Bottom := 0;
  Right := 0;
  Top := 0;
  if FFont.LoadOutline(Glyph, Outline) and (Outline.ContourCount > 0) then
    Path := OutlinePath(Outline, Scale, Left, Bottom, Right, Top);
  Result := PdfNumber(Width) + ' 0 ' + PdfNumber(Left) + ' ' + PdfNumber(Bottom) + ' ' + PdfNumber(Right) + ' ' +
    PdfNumber(Top) + ' d1'#10;
  if Path <> '' then
    Result := Result + Path + 'f'#10;
end;

function TPdfOutlineFont.Encode(Glyph: LongWord; const Text: string; out Resource: LongInt;
  out Code: RawByteString; out Advance: Double): Boolean;
var
  Slot, PartIndex: LongInt;
  Width: Double;
begin
  Result := False;
  Resource := 0;
  Code := '';
  Advance := 0;
  if (FFont.UnitsPerEm <= 0) or (Length(FSlots) = 0) then
    Exit;
  if Glyph >= LongWord(Length(FSlots)) then
    Glyph := 0;
  Slot := FSlots[Glyph];
  if Slot = 0 then
  begin
    PartIndex := High(FParts);
    if (PartIndex < 0) or (FParts[PartIndex].Count = 256) then
    begin
      SetLength(FParts, Length(FParts) + 1);
      PartIndex := High(FParts);
      FParts[PartIndex] := Default(TOutlineFontPart);
      FParts[PartIndex].FontObject := FBuilder.ReserveObject;
      SetLength(FParts[PartIndex].Procedures, 256);
      SetLength(FParts[PartIndex].Widths, 256);
      SetLength(FParts[PartIndex].Texts, 256);
    end;
    Slot := FParts[PartIndex].Count;
    FParts[PartIndex].Procedures[Slot] := GlyphProcedure(Glyph, Width);
    FParts[PartIndex].Widths[Slot] := Width;
    FParts[PartIndex].Texts[Slot] := Text;
    Inc(FParts[PartIndex].Count);
    Slot := PartIndex * 256 + Slot + 1;
    FSlots[Glyph] := Slot;
  end;
  PartIndex := (Slot - 1) div 256;
  if (FParts[PartIndex].Texts[(Slot - 1) mod 256] = '') and (Text <> '') then
    FParts[PartIndex].Texts[(Slot - 1) mod 256] := Text;
  Resource := FParts[PartIndex].FontObject;
  Code := Chr((Slot - 1) mod 256);
  Advance := FParts[PartIndex].Widths[(Slot - 1) mod 256] / 1000;
  Result := True;
end;

procedure TPdfOutlineFont.Finish(Builder: TPdfFileBuilder);
var
  PartIndex, Code: LongInt;
  ProcedureList, Differences, WidthList: string;
  Codes: array of LongWord;
  UnicodeObject: LongInt;
begin
  for PartIndex := 0 to High(FParts) do
  begin
    ProcedureList := '';
    Differences := '0';
    WidthList := '';
    Codes := nil;
    SetLength(Codes, FParts[PartIndex].Count);
    for Code := 0 to FParts[PartIndex].Count - 1 do
    begin
      ProcedureList := ProcedureList + '/g' + IntToStr(Code) + ' ' +
        PdfReference(Builder.AddStream('', FParts[PartIndex].Procedures[Code])) + ' ';
      Differences := Differences + ' /g' + IntToStr(Code);
      WidthList := WidthList + PdfNumber(FParts[PartIndex].Widths[Code]) + ' ';
      Codes[Code] := Code;
    end;
    UnicodeObject := Builder.AddStream('', BuildToUnicodeCMap(1, Codes,
      Copy(FParts[PartIndex].Texts, 0, FParts[PartIndex].Count)));
    Builder.SetObject(FParts[PartIndex].FontObject, '<< /Type /Font /Subtype /Type3 /FontBBox [0 0 0 0]' +
      ' /FontMatrix [0.001 0 0 0.001 0 0] /CharProcs << ' + ProcedureList + '>> /Encoding << /Type /Encoding' +
      ' /Differences [' + Differences + '] >> /FirstChar 0 /LastChar ' + IntToStr(FParts[PartIndex].Count - 1) +
      ' /Widths [' + Trim(WidthList) + '] /Resources << >> /ToUnicode ' + PdfReference(UnicodeObject) + ' >>');
  end;
end;

end.
