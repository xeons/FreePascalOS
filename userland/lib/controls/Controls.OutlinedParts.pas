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
  The pieces of the outlined look (a theme with Theme.OutlinedLook, such
  as Contour): rounded boxes with a crisp outline, OutlineWidth pixels
  (one line up to 150%, two from 175%, so it scales with the display
  but stays on whole pixels: only the corners are anti-aliased), filled
  flat or with a vertical gradient; the button family's faces (plain:
  a neutral gradient whose edge and foot take the accent under the
  pointer; primary: the accent's gradient; held: darker, with a shade
  along the top inside, as if pressed in; disabled: flat and quiet);
  fields (white, outlined, the outline turning the accent and doubling
  when focused); the focus ring (FocusRingWidth logical units of the
  accent, FocusRingGap outside what has the focus); checked marks and
  separators. Every colour and size comes from the theme.
}
unit Controls.OutlinedParts;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas;

type
  { How a part looks: as it is, under the pointer, held down, or
    disabled. }
  TPartState = (PartStateNormal, PartStateHot, PartStatePressed, PartStateDisabled);
  { A plain button, or the primary (default) one in the accent. }
  TButtonEmphasis = (EmphasisPlain, EmphasisPrimary);

{ Pixels: an outline's width (BevelLine), the controls' corner radius,
  a menu's or pop-up's. }
function OutlineWidth: LongInt;
function ControlRadius: LongInt;
function MenuRadius: LongInt;
{ Pixels: how far a focus ring reaches outside its control. }
function FocusRingReach: LongInt;

{ A rounded box in Box filled with Color, or a gradient from Top to
  Bottom. }
procedure FillRoundedBox(const Canvas: TCanvas; const Box: TRectangle; Radius: LongInt; Color: TColor);
procedure FillRoundedGradient(const Canvas: TCanvas; const Box: TRectangle; Radius: LongInt; Top, Bottom: TColor);
{ The outline of a rounded box, Width pixels inside Box. }
procedure DrawRoundedOutline(const Canvas: TCanvas; const Box: TRectangle; Radius, Width: LongInt; Color: TColor);
{ A rounded box filled with Fill and outlined with Edge (OutlineWidth). }
procedure DrawOutlinedBox(const Canvas: TCanvas; const Box: TRectangle; Radius: LongInt; Fill, Edge: TColor);

{ A button's face in Box: the button family (push buttons, toolbar and
  title buttons, combo boxes' and spin buttons' arrows). }
procedure DrawOutlinedButton(const Canvas: TCanvas; const Box: TRectangle; State: TPartState;
  Emphasis: TButtonEmphasis);
{ The same with its own radius (0: square, as a part of something else). }
procedure DrawOutlinedButtonRadius(const Canvas: TCanvas; const Box: TRectangle; State: TPartState;
  Emphasis: TButtonEmphasis; Radius: LongInt);
{ A flat part's face (a toolbar button, a tab strip's button): nothing
  as it is, a soft rounded face under the pointer, a deeper one held
  down, and the accent's tint when Checked. }
procedure DrawOutlinedFlatPart(const Canvas: TCanvas; const Box: TRectangle; State: TPartState; Checked: Boolean);
{ The text and glyph colour on such a face. }
function ButtonTextColor(State: TPartState; Emphasis: TButtonEmphasis): TColor;

{ A field (edit box, list, tree, grid, memo) in Box: filled with Fill,
  outlined, the outline the accent's and two lines thick when Focused,
  quiet when not Enabled. }
procedure DrawOutlinedField(const Canvas: TCanvas; const Box: TRectangle; Fill: TColor; Focused, Enabled: Boolean);
{ A field's box in any theme: in the outlined look DrawOutlinedField,
  otherwise filled with Fill and a sunken bevel round it. }
procedure DrawFieldBox(const Canvas: TCanvas; const Box: TRectangle; Fill: TColor; Focused, Enabled: Boolean);
{ What a field keeps clear inside its edge (pixels). }
function FieldInset: LongInt;
{ A group's or panel's frame: Separator-coloured, rounded. }
procedure DrawOutlinedGroupFrame(const Canvas: TCanvas; const Box: TRectangle);

{ The focus ring around Box (it is drawn FocusRingGap outside it,
  FocusRingWidth thick), its corners Radius plus the gap. }
procedure DrawFocusRing(const Canvas: TCanvas; const Box: TRectangle; Radius: LongInt);
{ A focused item's frame inside a list (Box is the item); OnSelection:
  it is on the selection's colour. }
procedure DrawItemFocusFrame(const Canvas: TCanvas; const Box: TRectangle; OnSelection: Boolean);

{ The focus frame of an item (a row, a cell, a day) or a small part: in
  the outlined look a thin rounded frame in the accent (on the
  selection, in its text colour: Color is Theme.SelectionText),
  otherwise the dotted frame in Color. }
procedure DrawThemeFocusFrame(const Canvas: TCanvas; const Box: TRectangle; Color: TColor);
{ An item's selection (a list's or tree's row, a cell, a caption): in
  the outlined look a rounded box of the accent's pale tint a little
  inside Box (ItemSelectionBox), its text in the field's colour;
  otherwise Box filled with the selection colour, its text in the
  selection's. SelectedItemTextColor is that text colour. }
function ItemSelectionBox(const Box: TRectangle): TRectangle;
{ The box to give DrawItemSelection and DrawItemFocus for a caption that
  fits its text closely (a tree node's, an icon's name): so much larger
  in the outlined look that the selection's box is the caption's own. }
function ItemCaptionBox(const TextBox: TRectangle): TRectangle;
procedure DrawItemSelection(const Canvas: TCanvas; const Box: TRectangle);
function SelectedItemTextColor: TColor;
{ The item under the pointer, tinted: rounded inside Box in the outlined
  look, Box itself otherwise; Tint is how far towards the selection
  colour the bevelled look goes (0 to 255). }
procedure DrawItemHot(const Canvas: TCanvas; const Box: TRectangle; Tint: Byte);
{ The focused item's frame round Box: in the outlined look the accent's
  rounded outline on the selection's box, otherwise the dotted frame in
  TextColor (the item's text colour). }
procedure DrawItemFocus(const Canvas: TCanvas; const Box: TRectangle; TextColor: TColor);

{ A separator line, OutlineWidth thick, from (Left, Top) across to Right,
  or down to Bottom. }
procedure DrawSeparatorHorizontal(const Canvas: TCanvas; Left, Right, Top: LongInt);
procedure DrawSeparatorVertical(const Canvas: TCanvas; Left, Top, Bottom: LongInt);

{ A check box's box in Box: outlined field when unchecked, the accent
  filled (with AccentText for the mark the caller draws) when checked;
  returns the mark's colour. }
function DrawOutlinedCheckBox(const Canvas: TCanvas; const Box: TRectangle; Checked, Hot, Enabled: Boolean): TColor;

implementation

uses
  Drawing.Bevels,
  Drawing.SmoothRoundedRectangles,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Painting;

function OutlineWidth: LongInt;
begin
  Result := BevelLine;
end;

function ControlRadius: LongInt;
begin
  Result := Scaled(Theme.ControlRadius);
end;

function MenuRadius: LongInt;
begin
  Result := Scaled(Theme.MenuRadius);
end;

function FocusRingReach: LongInt;
begin
  Result := Scaled(Theme.FocusRingGap) + Scaled(Theme.FocusRingWidth);
end;

procedure FillRoundedBox(const Canvas: TCanvas; const Box: TRectangle; Radius: LongInt; Color: TColor);
begin
  if Radius <= 0 then
    FillRectangle(Canvas, Box, Color)
  else
    FillSmoothRoundedRectangle(Canvas, Box, Radius, Color);
end;

procedure FillRoundedGradient(const Canvas: TCanvas; const Box: TRectangle; Radius: LongInt; Top, Bottom: TColor);
begin
  if Radius <= 0 then
    FillVerticalGradient(Canvas, Box, Top, Bottom)
  else
    FillSmoothRoundedRectangleGradient(Canvas, Box, Radius, Top, Bottom);
end;

procedure DrawRoundedOutline(const Canvas: TCanvas; const Box: TRectangle; Radius, Width: LongInt; Color: TColor);
begin
  if Radius <= 0 then
    DrawThickOutline(Canvas, Box, Width, Color)
  else
    DrawSmoothRoundedRectangleOutline(Canvas, Box, Radius, Width, Color);
end;

procedure DrawOutlinedBox(const Canvas: TCanvas; const Box: TRectangle; Radius: LongInt; Fill, Edge: TColor);
begin
  { The fill stays inside the outline's middle, so its anti-aliased
    corner does not show outside the outline's. }
  FillRoundedBox(Canvas, InflateRectangle(Box, -1), Radius - 1, Fill);
  DrawRoundedOutline(Canvas, Box, Radius, OutlineWidth, Edge);
end;

function ButtonTextColor(State: TPartState; Emphasis: TButtonEmphasis): TColor;
begin
  if State = PartStateDisabled then
    Result := Theme.DisabledText
  else if Emphasis = EmphasisPrimary then
    Result := Theme.AccentText
  else
    Result := Theme.FaceText;
end;

procedure DrawOutlinedButtonRadius(const Canvas: TCanvas; const Box: TRectangle; State: TPartState;
  Emphasis: TButtonEmphasis; Radius: LongInt);
var
  Top: TColor;
  Bottom: TColor;
  Edge: TColor;
  Line: LongInt;
  Inside: TRectangle;
begin
  Line := OutlineWidth;
  if Emphasis = EmphasisPrimary then
    case State of
      PartStateHot:
        begin
          Top := Theme.AccentHot;
          Bottom := Theme.Accent;
          Edge := Theme.AccentPressed;
        end;
      PartStatePressed:
        begin
          Top := Theme.AccentPressed;
          Bottom := MixColors(Theme.AccentPressed, Theme.Accent, 128);
          Edge := MixColors(Theme.AccentPressed, $FF000000, 40);
        end;
      PartStateDisabled:
        begin
          Top := MixColors(Theme.DisabledFace, Theme.Accent, 40);
          Bottom := Top;
          Edge := MixColors(Theme.OutlineDisabled, Theme.Accent, 60);
        end;
    else
      begin
        Top := Theme.AccentTop;
        Bottom := Theme.AccentBottom;
        Edge := Theme.AccentPressed;
      end;
    end
  else
    case State of
      PartStateHot:
        begin
          Top := Theme.ButtonHotTop;
          Bottom := Theme.ButtonHotBottom;
          Edge := Theme.OutlineHot;
        end;
      PartStatePressed:
        begin
          Top := Theme.ButtonPressedTop;
          Bottom := Theme.ButtonPressedBottom;
          Edge := Theme.OutlineHot;
        end;
      PartStateDisabled:
        begin
          Top := Theme.DisabledFace;
          Bottom := Theme.DisabledFace;
          Edge := Theme.OutlineDisabled;
        end;
    else
      begin
        Top := Theme.ButtonTop;
        Bottom := Theme.ButtonBottom;
        Edge := Theme.Outline;
      end;
    end;
  Inside := InflateRectangle(Box, -Line);
  FillRoundedGradient(Canvas, InflateRectangle(Box, -1), Radius - 1, Top, Bottom);
  if State = PartStatePressed then
    { Pressed in: a shade along the top inside the outline. }
    FillRectangle(Canvas, MakeRectangle(Inside.Left + Radius div 2, Inside.Top, RectangleWidth(Inside) - Radius,
      Line), FadeColor($FF000000, $22))
  else if (State <> PartStateDisabled) and (RectangleHeight(Inside) > 4 * Line) then
    { A sheen along the top inside the outline. }
    FillRectangle(Canvas, MakeRectangle(Inside.Left + Radius div 2, Inside.Top, RectangleWidth(Inside) - Radius,
      Line), FadeColor($FFFFFFFF, $70));
  DrawRoundedOutline(Canvas, Box, Radius, Line, Edge);
end;

procedure DrawOutlinedButton(const Canvas: TCanvas; const Box: TRectangle; State: TPartState;
  Emphasis: TButtonEmphasis);
begin
  DrawOutlinedButtonRadius(Canvas, Box, State, Emphasis, ControlRadius);
end;

procedure DrawOutlinedFlatPart(const Canvas: TCanvas; const Box: TRectangle; State: TPartState; Checked: Boolean);
begin
  if Checked then
  begin
    if State = PartStatePressed then
      DrawOutlinedBox(Canvas, Box, ControlRadius, MixColors(Theme.AccentSoft, Theme.Accent, 40), Theme.Accent)
    else
      DrawOutlinedBox(Canvas, Box, ControlRadius, Theme.AccentSoft, MixColors(Theme.Outline, Theme.Accent, 160));
    Exit;
  end;
  case State of
    PartStateHot: DrawOutlinedButton(Canvas, Box, PartStateHot, EmphasisPlain);
    PartStatePressed: DrawOutlinedButton(Canvas, Box, PartStatePressed, EmphasisPlain);
  end;
end;

procedure DrawFieldBox(const Canvas: TCanvas; const Box: TRectangle; Fill: TColor; Focused, Enabled: Boolean);
begin
  if Theme.OutlinedLook then
    DrawOutlinedField(Canvas, Box, Fill, Focused, Enabled)
  else
  begin
    FillRectangle(Canvas, Box, Fill);
    DrawSunkenBevel(Canvas, Box);
  end;
end;

function FieldInset: LongInt;
begin
  Result := 2 * OutlineWidth;
end;

procedure DrawOutlinedField(const Canvas: TCanvas; const Box: TRectangle; Fill: TColor; Focused, Enabled: Boolean);
var
  Edge: TColor;
  Width: LongInt;
begin
  Width := OutlineWidth;
  if not Enabled then
  begin
    Edge := Theme.OutlineDisabled;
    if Fill = Theme.Field then
      Fill := Theme.DisabledFace;
  end
  else if Focused then
  begin
    Edge := Theme.Accent;
    Width := 2 * OutlineWidth;
  end
  else
    Edge := Theme.Outline;
  FillRoundedBox(Canvas, InflateRectangle(Box, -1), ControlRadius - 1, Fill);
  DrawRoundedOutline(Canvas, Box, ControlRadius, Width, Edge);
end;

procedure DrawOutlinedGroupFrame(const Canvas: TCanvas; const Box: TRectangle);
begin
  DrawRoundedOutline(Canvas, Box, ControlRadius + Scaled(1), OutlineWidth, Theme.Separator);
end;

procedure DrawFocusRing(const Canvas: TCanvas; const Box: TRectangle; Radius: LongInt);
begin
  DrawRoundedOutline(Canvas, InflateRectangle(Box, FocusRingReach), Radius + FocusRingReach,
    Scaled(Theme.FocusRingWidth), Theme.FocusRing);
end;

procedure DrawItemFocusFrame(const Canvas: TCanvas; const Box: TRectangle; OnSelection: Boolean);
var
  Color: TColor;
begin
  if OnSelection then
    Color := FadeColor(Theme.SelectionText, $C0)
  else
    Color := Theme.Accent;
  DrawRoundedOutline(Canvas, Box, Scaled(3), OutlineWidth, Color);
end;

procedure DrawThemeFocusFrame(const Canvas: TCanvas; const Box: TRectangle; Color: TColor);
begin
  if Theme.OutlinedLook then
    DrawItemFocusFrame(Canvas, Box, Color = Theme.SelectionText)
  else
    DrawFocusFrame(Canvas, Box, Color);
end;

function ItemSelectionBox(const Box: TRectangle): TRectangle;
begin
  Result := Box;
  if not Theme.OutlinedLook then
    Exit;
  if RectangleWidth(Result) > 4 * Scaled(2) then
  begin
    Result.Left := Result.Left + Scaled(2);
    Result.Right := Result.Right - Scaled(2);
  end;
  if RectangleHeight(Result) > Scaled(12) then
  begin
    Result.Top := Result.Top + Scaled(1);
    Result.Bottom := Result.Bottom - Scaled(1);
  end;
end;

function ItemCaptionBox(const TextBox: TRectangle): TRectangle;
begin
  Result := TextBox;
  if not Theme.OutlinedLook then
    Exit;
  Result.Left := Result.Left - Scaled(2);
  Result.Right := Result.Right + Scaled(2);
  if RectangleHeight(Result) + 2 * Scaled(1) > Scaled(12) then
  begin
    Result.Top := Result.Top - Scaled(1);
    Result.Bottom := Result.Bottom + Scaled(1);
  end;
end;

procedure DrawItemSelection(const Canvas: TCanvas; const Box: TRectangle);
begin
  if Theme.OutlinedLook then
    FillRoundedBox(Canvas, ItemSelectionBox(Box), Scaled(4), Theme.AccentSoft)
  else
    FillRectangle(Canvas, Box, Theme.Selection);
end;

function SelectedItemTextColor: TColor;
begin
  if Theme.OutlinedLook then
    Result := Theme.FieldText
  else
    Result := Theme.SelectionText;
end;

procedure DrawItemHot(const Canvas: TCanvas; const Box: TRectangle; Tint: Byte);
begin
  if Theme.OutlinedLook then
    FillRoundedBox(Canvas, ItemSelectionBox(Box), Scaled(4), MixColors(Theme.Field, Theme.AccentSoft, 150))
  else
    FillRectangle(Canvas, Box, MixColors(Theme.Field, Theme.Selection, Tint));
end;

procedure DrawItemFocus(const Canvas: TCanvas; const Box: TRectangle; TextColor: TColor);
begin
  if Theme.OutlinedLook then
    DrawRoundedOutline(Canvas, ItemSelectionBox(Box), Scaled(4), OutlineWidth, Theme.Accent)
  else
    DrawFocusFrame(Canvas, Box, TextColor);
end;

procedure DrawSeparatorHorizontal(const Canvas: TCanvas; Left, Right, Top: LongInt);
begin
  FillRectangle(Canvas, MakeRectangle(Left, Top, Right - Left, OutlineWidth), Theme.Separator);
end;

procedure DrawSeparatorVertical(const Canvas: TCanvas; Left, Top, Bottom: LongInt);
begin
  FillRectangle(Canvas, MakeRectangle(Left, Top, OutlineWidth, Bottom - Top), Theme.Separator);
end;

function DrawOutlinedCheckBox(const Canvas: TCanvas; const Box: TRectangle; Checked, Hot, Enabled: Boolean): TColor;
var
  Radius: LongInt;
  Fill: TColor;
  Edge: TColor;
begin
  Radius := Scaled(3);
  if Checked then
  begin
    if not Enabled then
    begin
      Fill := MixColors(Theme.DisabledFace, Theme.Accent, 60);
      Edge := Fill;
      Result := Theme.Field;
    end
    else
    begin
      if Hot then
        Fill := Theme.AccentHot
      else
        Fill := Theme.Accent;
      Edge := Theme.AccentPressed;
      Result := Theme.AccentText;
    end;
  end
  else
  begin
    if not Enabled then
    begin
      Fill := Theme.DisabledFace;
      Edge := Theme.OutlineDisabled;
      Result := Theme.DisabledText;
    end
    else
    begin
      Fill := Theme.Field;
      if Hot then
        Edge := Theme.OutlineHot
      else
        Edge := Theme.Outline;
      Result := Theme.FieldText;
    end;
  end;
  DrawOutlinedBox(Canvas, Box, Radius, Fill, Edge);
end;

end.
