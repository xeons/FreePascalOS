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
  Drawing a desktop icon in its cell: the picture centred at the top (the
  icon theme's file of exactly that size, Controls.IconFiles, or the
  program's own picture; a shortcut's arrow over its corner), and the
  caption under it, wrapped to two lines and cut short with "..." -
  shown whole while the icon is selected.

  In the outlined look (Contour) a selected icon sits on a rounded,
  translucent box of the accent with a light edge, one under the pointer
  on a fainter one, the focused one has the edge alone; captions are
  light with a dark shadow so they read on any wallpaper. The bevelled
  looks tint the selected picture and put the caption on the selection
  colour. An icon being cut (or dragged) is drawn faded.
}
unit Desktop.IconPainting;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Drawing.Rectangles,
  Drawing.Canvas,
  Desktop.DesktopItems;

type
  TIconLook = record
    Selected: Boolean;
    Hot: Boolean;
    Focused: Boolean;
    { Cut to the clipboard. }
    Faded: Boolean;
    { Being renamed: the edit box is where the caption was. }
    CaptionHidden: Boolean;
  end;

{ The caption's lines Width pixels wide (at most MostLines; 0: all). }
function WrapCaption(const Caption: string; Width, MostLines: LongInt): TStringArray;
{ Where the picture and the caption go in Cell (pixels), the icon
  Size pixels across; Full: the caption's every line. }
function IconPictureBox(const Cell: TRectangle; Size: LongInt): TRectangle;
function IconCaptionBox(const Cell: TRectangle; Size: LongInt; const Caption: string; Full: Boolean): TRectangle;
procedure DrawDesktopItemPicture(const Canvas: TCanvas; const Item: TDesktopItem; const Box: TRectangle);
procedure PaintDesktopIcon(const Canvas: TCanvas; const Item: TDesktopItem; const Cell: TRectangle; Size: LongInt;
  const Look: TIconLook);

implementation

uses
  Drawing.Colors,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.Icons,
  Controls.IconTheme,
  Controls.OutlinedParts,
  Desktop.ProgramPictures,
  Desktop.Programs;

const
  { Logical units. }
  PictureTop = 4;
  CaptionGap = 4;
  CaptionSidePadding = 3;
  CaptionShadowAlpha = $C0;
  SelectedTint = $60284C82;
  Ellipsis = '...';

{ The longest start of Text (whole characters) that fits Width with
  Tail after it. }
function FittingStart(const Text, Tail: string; Width: LongInt; out Count: LongInt): string;
var
  Total: LongInt;
begin
  Total := CharacterCountOf(Text);
  Count := Total;
  while (Count > 1) and (TextWidth(ControlFace, CharactersOf(Text, 0, Count) + Tail) > Width) do
    Dec(Count);
  Result := CharactersOf(Text, 0, Count);
end;

function WrapCaption(const Caption: string; Width, MostLines: LongInt): TStringArray;
var
  Rest: string;
  Line: string;
  Count: LongInt;
  Space: LongInt;
  Last: Boolean;
begin
  Result := nil;
  Rest := Caption;
  while Rest <> '' do
  begin
    Last := (MostLines > 0) and (Length(Result) = MostLines - 1);
    if TextWidth(ControlFace, Rest) <= Width then
    begin
      Insert(Rest, Result, Length(Result));
      Break;
    end;
    if Last then
    begin
      Insert(FittingStart(Rest, Ellipsis, Width, Count) + Ellipsis, Result, Length(Result));
      Break;
    end;
    { Break after the last space that fits, else inside the word. }
    Line := FittingStart(Rest, '', Width, Count);
    Space := Length(Line);
    while (Space > 0) and (Line[Space] <> ' ') do
      Dec(Space);
    if (Space > 0) and (Length(Line) < Length(Rest)) then
      Line := Copy(Line, 1, Space);
    Insert(TrimRight(Line), Result, Length(Result));
    Rest := TrimLeft(Copy(Rest, Length(Line) + 1, Length(Rest)));
  end;
end;

function IconPictureBox(const Cell: TRectangle; Size: LongInt): TRectangle;
begin
  Result := MakeRectangle(Cell.Left + (RectangleWidth(Cell) - Size) div 2, Cell.Top + Scaled(PictureTop), Size, Size);
end;

function CaptionWidth(const Cell: TRectangle): LongInt;
begin
  Result := RectangleWidth(Cell) - 2 * Scaled(CaptionSidePadding);
end;

function IconCaptionBox(const Cell: TRectangle; Size: LongInt; const Caption: string; Full: Boolean): TRectangle;
var
  Lines: TStringArray;
  Widest: LongInt;
  Index: LongInt;
  Top: LongInt;
  MostLines: LongInt;
begin
  MostLines := 2;
  if Full then
    MostLines := 0;
  Lines := WrapCaption(Caption, CaptionWidth(Cell), MostLines);
  Widest := 0;
  for Index := 0 to High(Lines) do
    if TextWidth(ControlFace, Lines[Index]) > Widest then
      Widest := TextWidth(ControlFace, Lines[Index]);
  Inc(Widest, Scaled(4));
  if Length(Lines) = 0 then
    Widest := 0;
  Top := IconPictureBox(Cell, Size).Bottom + Scaled(CaptionGap);
  Result := MakeRectangle(Cell.Left + (RectangleWidth(Cell) - Widest) div 2, Top, Widest,
    Length(Lines) * TextHeight(ControlFace) + Scaled(2));
end;

procedure DrawDesktopItemPicture(const Canvas: TCanvas; const Item: TDesktopItem; const Box: TRectangle);
begin
  if Item.Kind = DesktopItemProgram then
  begin
    if (Item.ProgramIndex >= 0) and (Item.ProgramIndex < DesktopProgramCount) then
      DrawProgramPicture(Canvas, DesktopPrograms[Item.ProgramIndex], Box);
    Exit;
  end;
  if not DrawThemeIcon(Canvas, Item.IconName, Box) then
  begin
    if Item.Kind = DesktopItemFolder then
      DrawStockIcon(Canvas, StockIconFolder, Box)
    else if Item.Kind = DesktopItemComputer then
      DrawStockIcon(Canvas, StockIconComputer, Box)
    else if Item.Kind = DesktopItemHome then
      DrawStockIcon(Canvas, StockIconHome, Box)
    else
      DrawStockIcon(Canvas, StockIconFile, Box);
  end;
  if Item.IsLink then
    DrawIconOverlay(Canvas, OverlayLink, Box);
end;

procedure PaintDesktopIcon(const Canvas: TCanvas; const Item: TDesktopItem; const Cell: TRectangle; Size: LongInt;
  const Look: TIconLook);
var
  Picture: TRectangle;
  Caption: TRectangle;
  Around: TRectangle;
  Lines: TStringArray;
  Index: LongInt;
  Line: TRectangle;
  MostLines: LongInt;
  TextColor: LongWord;
  Alpha: LongInt;
begin
  Picture := IconPictureBox(Cell, Size);
  Caption := IconCaptionBox(Cell, Size, Item.Caption, Look.Selected);
  if Theme.OutlinedLook and (Look.Selected or Look.Hot or Look.Focused) then
  begin
    Around := Picture;
    if Caption.Left < Around.Left then
      Around.Left := Caption.Left;
    if Caption.Right > Around.Right then
      Around.Right := Caption.Right;
    Around.Bottom := Caption.Bottom;
    Around := InflateRectangle(Around, Scaled(3));
    if Look.Selected then
    begin
      FillRoundedBox(Canvas, Around, ControlRadius, WithAlpha(Theme.Accent, 120));
      DrawRoundedOutline(Canvas, Around, ControlRadius, OutlineWidth, WithAlpha(Theme.AccentSoft, 210));
    end
    else if Look.Hot then
    begin
      FillRoundedBox(Canvas, Around, ControlRadius, WithAlpha(Theme.Accent, 56));
      DrawRoundedOutline(Canvas, Around, ControlRadius, OutlineWidth, WithAlpha(Theme.AccentSoft, 120));
    end
    else
      DrawRoundedOutline(Canvas, Around, ControlRadius, OutlineWidth, WithAlpha(Theme.AccentSoft, 160));
  end;
  DrawDesktopItemPicture(Canvas, Item, Picture);
  if Look.Faded then
    FillRectangle(Canvas, Picture, WithAlpha(Theme.Desktop, 110));
  if Look.CaptionHidden then
    Exit;
  MostLines := 2;
  if Look.Selected then
    MostLines := 0;
  Lines := WrapCaption(Item.Caption, CaptionWidth(Cell), MostLines);
  if Look.Selected and not Theme.OutlinedLook then
  begin
    FillRectangle(Canvas, Picture, SelectedTint);
    FillRectangle(Canvas, Caption, Theme.Selection);
  end;
  Alpha := 255;
  if Look.Faded then
    Alpha := 150;
  for Index := 0 to High(Lines) do
  begin
    Line := MakeRectangle(Cell.Left, Caption.Top + Scaled(1) + Index * TextHeight(ControlFace), RectangleWidth(Cell),
      TextHeight(ControlFace));
    if Look.Selected and not Theme.OutlinedLook then
      DrawTextInBox(Canvas, ControlFace, Lines[Index], Line, AlignTextCenter, Theme.SelectionText)
    else
    begin
      DrawTextInBox(Canvas, ControlFace, Lines[Index], OffsetRectangle(Line, 1, 1), AlignTextCenter,
        WithAlpha(Theme.DesktopIconTextShadow, CaptionShadowAlpha * Alpha div 255));
      TextColor := Theme.DesktopIconText;
      DrawTextInBox(Canvas, ControlFace, Lines[Index], Line, AlignTextCenter, WithAlpha(TextColor, Alpha));
    end;
  end;
end;

end.
