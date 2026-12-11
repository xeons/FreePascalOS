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
  A page's text with where each character is (ISO 32000-1, 9.10).

  The page is run without painting and its glyphs collected in content
  order. A glyph starts a new line when it leaves the baseline of the
  one before (by more than half its height across the writing
  direction) or jumps back; a space goes between glyphs further apart
  than a fifth of the text height, unless one is shown already.

  Places are in page units with the origin at the top left of the crop
  box, y down, before any rotation the viewer applies (the matrix of
  PageMatrix at scale 1 and rotation 0, so /Rotate is included).
  Synthetic spaces and line ends have the box of the gap or of the line
  end.
}
unit Pdf.TextExtraction;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.Document,
  Pdf.Geometry,
  Pdf.Fonts,
  Pdf.Renderer;

type
  TTextCharacter = record
    { UTF-8; '' never, ' ' for spaces, #10 for line ends. }
    Text: string;
    Quad: TGlyphQuad;
    { Shown by the page (False for spaces and line ends put in). }
    Shown: Boolean;
  end;

  TTextMatch = record
    { Character indices, First to Last inclusive. }
    First: LongInt;
    Last: LongInt;
  end;
  TTextMatches = array of TTextMatch;

  TPdfPageText = class
  private
    FCharacters: array of TTextCharacter;
    FCount: LongInt;
    FLastDirectionX, FLastDirectionY, FLastHeight: Double;
    FHaveLast: Boolean;
    procedure Add(const Text: string; const Quad: TGlyphQuad; Shown: Boolean);
    procedure GlyphShown(Sender: TObject; const Glyph: TPdfGlyph; const Quad: TGlyphQuad; FontSize: Double);
    function GetCharacter(Index: LongInt): TTextCharacter;
  public
    { The whole text, UTF-8, lines ending in #10. }
    function Text: string;
    { The text of characters First to Last. }
    function TextBetween(First, Last: LongInt): string;
    { Every place Query occurs (case ignored for ASCII and Latin-1 letters
      unless MatchCase). }
    function Find(const Query: string; MatchCase: Boolean): TTextMatches;
    { The character nearest to a point (within Slack units), -1 if none. }
    function CharacterAt(X, Y, Slack: Double): LongInt;
    property Count: LongInt read FCount;
    property Characters[Index: LongInt]: TTextCharacter read GetCharacter; default;
  end;

function ExtractPageText(Document: TPdfDocument; Page: TPdfPage; Fonts: TPdfFontCache = nil;
  Cancel: PBoolean = nil): TPdfPageText;

implementation

uses
  Math;

function TPdfPageText.GetCharacter(Index: LongInt): TTextCharacter;
begin
  Result := FCharacters[Index];
end;

procedure TPdfPageText.Add(const Text: string; const Quad: TGlyphQuad; Shown: Boolean);
begin
  if FCount >= 4000000 then
    Exit;
  if FCount >= Length(FCharacters) then
    SetLength(FCharacters, Max(64, 2 * Length(FCharacters)));
  FCharacters[FCount].Text := Text;
  FCharacters[FCount].Quad := Quad;
  FCharacters[FCount].Shown := Shown;
  Inc(FCount);
end;

procedure TPdfPageText.GlyphShown(Sender: TObject; const Glyph: TPdfGlyph; const Quad: TGlyphQuad; FontSize: Double);
var
  DirectionX, DirectionY, Length_, Height, Across, Along: Double;
  Previous: TGlyphQuad;
  Gap: TGlyphQuad;
  GlyphText: string;
  Index: LongInt;
begin
  GlyphText := Glyph.Text;
  if GlyphText = '' then
    Exit;
  { Control characters other than tab count as nothing. }
  for Index := 1 to System.Length(GlyphText) do
    if (GlyphText[Index] < ' ') and (GlyphText[Index] <> #9) then
      GlyphText[Index] := ' ';
  DirectionX := Quad[1].X - Quad[0].X;
  DirectionY := Quad[1].Y - Quad[0].Y;
  Length_ := Hypot(DirectionX, DirectionY);
  Height := Hypot(Quad[3].X - Quad[0].X, Quad[3].Y - Quad[0].Y);
  if (Length_ < 1E-6) and FHaveLast then
  begin
    DirectionX := FLastDirectionX;
    DirectionY := FLastDirectionY;
  end
  else if Length_ >= 1E-6 then
  begin
    DirectionX := DirectionX / Length_;
    DirectionY := DirectionY / Length_;
  end
  else
  begin
    DirectionX := 1;
    DirectionY := 0;
  end;
  if Height < 1E-6 then
    Height := Max(FontSize, 1E-3);
  if FHaveLast and (FCount > 0) then
  begin
    Previous := FCharacters[FCount - 1].Quad;
    { Where this glyph starts, seen from the end of the last one. }
    Along := (Quad[0].X - Previous[1].X) * DirectionX + (Quad[0].Y - Previous[1].Y) * DirectionY;
    Across := (Quad[0].X - Previous[1].X) * -DirectionY + (Quad[0].Y - Previous[1].Y) * DirectionX;
    if (Abs(Across) > 0.5 * Max(Height, FLastHeight)) or (Along < -Max(Height, FLastHeight)) or
      (Abs(DirectionX * FLastDirectionX + DirectionY * FLastDirectionY) < 0.9) then
    begin
      Gap[0] := Previous[1];
      Gap[1] := Previous[1];
      Gap[2] := Previous[2];
      Gap[3] := Previous[2];
      if FCharacters[FCount - 1].Text <> #10 then
        Add(#10, Gap, False);
    end
    else if (Along > 0.2 * Height) and (FCharacters[FCount - 1].Text <> ' ') and (GlyphText <> ' ') then
    begin
      Gap[0] := Previous[1];
      Gap[1] := Quad[0];
      Gap[2] := Quad[3];
      Gap[3] := Previous[2];
      Add(' ', Gap, False);
    end;
  end;
  Add(GlyphText, Quad, True);
  FLastDirectionX := DirectionX;
  FLastDirectionY := DirectionY;
  FLastHeight := Height;
  FHaveLast := True;
end;

function TPdfPageText.Text: string;
begin
  Result := TextBetween(0, FCount - 1);
end;

function TPdfPageText.TextBetween(First, Last: LongInt): string;
var
  Index: LongInt;
begin
  Result := '';
  if First < 0 then
    First := 0;
  if Last >= FCount then
    Last := FCount - 1;
  for Index := First to Last do
    Result := Result + FCharacters[Index].Text;
end;

function FoldCase(const Text: string): string;
var
  Index: LongInt;
begin
  Result := Text;
  for Index := 1 to Length(Result) do
    if Result[Index] in ['A'..'Z'] then
      Result[Index] := Chr(Ord(Result[Index]) + 32);
  { Latin-1 capitals (UTF-8 C3 80 to C3 9E, but not the multiplication sign). }
  for Index := 1 to Length(Result) - 1 do
    if (Result[Index] = #$C3) and (Result[Index + 1] >= #$80) and (Result[Index + 1] <= #$9E) and
      (Result[Index + 1] <> #$97) then
      Result[Index + 1] := Chr(Ord(Result[Index + 1]) + 32);
end;

function TPdfPageText.Find(const Query: string; MatchCase: Boolean): TTextMatches;
var
  Haystack, Needle, Part: string;
  Starts: array of LongInt;
  Index, Position, Found, MatchCount, Character: LongInt;
begin
  Result := nil;
  if (Query = '') or (FCount = 0) then
    Exit;
  { The text with each character's byte start. }
  SetLength(Starts, FCount + 1);
  Haystack := '';
  for Index := 0 to FCount - 1 do
  begin
    Starts[Index] := Length(Haystack) + 1;
    Part := FCharacters[Index].Text;
    if Part = #10 then
      Part := ' ';
    Haystack := Haystack + Part;
  end;
  Starts[FCount] := Length(Haystack) + 1;
  Needle := Query;
  if not MatchCase then
  begin
    Haystack := FoldCase(Haystack);
    Needle := FoldCase(Needle);
  end;
  MatchCount := 0;
  Position := 1;
  Character := 0;
  while MatchCount < 100000 do
  begin
    Found := Pos(Needle, Copy(Haystack, Position, MaxInt));
    if Found = 0 then
      Break;
    Found := Found + Position - 1;
    while (Character < FCount) and (Starts[Character + 1] <= Found) do
      Inc(Character);
    SetLength(Result, MatchCount + 1);
    Result[MatchCount].First := Character;
    Index := Character;
    while (Index < FCount) and (Starts[Index + 1] <= Found + Length(Needle) - 1) do
      Inc(Index);
    Result[MatchCount].Last := Index;
    Inc(MatchCount);
    Position := Found + Max(1, Length(Needle));
  end;
end;

function TPdfPageText.CharacterAt(X, Y, Slack: Double): LongInt;
var
  Index: LongInt;
  Distance, Best, Left, Right, Top, Bottom: Double;
  Corner: LongInt;
begin
  Result := -1;
  Best := Slack;
  for Index := 0 to FCount - 1 do
  begin
    Left := FCharacters[Index].Quad[0].X;
    Right := Left;
    Top := FCharacters[Index].Quad[0].Y;
    Bottom := Top;
    for Corner := 1 to 3 do
    begin
      Left := Min(Left, FCharacters[Index].Quad[Corner].X);
      Right := Max(Right, FCharacters[Index].Quad[Corner].X);
      Top := Min(Top, FCharacters[Index].Quad[Corner].Y);
      Bottom := Max(Bottom, FCharacters[Index].Quad[Corner].Y);
    end;
    Distance := Hypot(Max(0, Max(Left - X, X - Right)), Max(0, Max(Top - Y, Y - Bottom)));
    if Distance < Best then
    begin
      Best := Distance;
      Result := Index;
      if Distance = 0 then
        Exit;
    end;
  end;
end;

function ExtractPageText(Document: TPdfDocument; Page: TPdfPage; Fonts: TPdfFontCache;
  Cancel: PBoolean): TPdfPageText;
var
  Renderer: TPdfRenderer;
  Width, Height: LongInt;
begin
  Result := TPdfPageText.Create;
  Renderer := TPdfRenderer.Create(Document, Fonts);
  try
    Renderer.Cancel := Cancel;
    Renderer.OnGlyph := @Result.GlyphShown;
    Renderer.ScanPage(Page, PageMatrix(Page, 1, 0, Width, Height));
  finally
    Renderer.Free;
  end;
  SetLength(Result.FCharacters, Result.FCount);
end;

end.
