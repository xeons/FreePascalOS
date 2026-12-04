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
  The Start button at the taskbar's left end: the desktop's mark and a
  bold caption on a raised button, pressed in while its menu is open.
  A press opens the menu at once (OnClick), as a menu bar's heading
  does, so the release lands on the open menu's owner and chooses
  nothing. In the outlined look it is a rounded square in the accent's
  gradient (lighter under the pointer, darker while its menu is open)
  with the mark drawn in one colour, the text colour on the accent;
  without a caption the square stands in the middle of the button's
  room (the taskbar gives it Desktop.TaskbarMetrics' StartLength).
}
unit Desktop.StartButton;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base;

type
  TStartButton = class(TControl)
  private
    FDown: Boolean;
    FHot: Boolean;
    FMarkSize: LongInt;
    procedure SetDown(Value: Boolean);
    procedure PaintOutlined(var Canvas: TCanvas; const Box: TRectangle);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerEnter; override;
    procedure PointerLeave; override;
  public
    { The width it wants (logical units). }
    function PreferredWidth: LongInt;
    { Drawn pressed in (its menu is open). }
    property Down: Boolean read FDown write SetDown;
    { The mark's size without a caption (logical units; 0: the usual). }
    property MarkSize: LongInt read FMarkSize write FMarkSize;
  end;

implementation

uses
  Abi.SystemCalls,
  Drawing.Colors,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.OutlinedParts,
  Desktop.SmallPictures;

const
  { Logical units. }
  MarkSize = 16;
  Spacing = 4;
  { Around the square of a button without a caption. }
  SquareMargin = 3;

function TStartButton.PreferredWidth: LongInt;
begin
  Result := Spacing + MarkSize + Spacing + Unscaled(TextWidth(ControlBoldFace, Text)) + 2 * Spacing;
  if Theme.OutlinedLook then
    Inc(Result, 2 * Spacing);
end;

procedure TStartButton.SetDown(Value: Boolean);
begin
  if FDown = Value then
    Exit;
  FDown := Value;
  Invalidate;
end;

procedure TStartButton.PaintOutlined(var Canvas: TCanvas; const Box: TRectangle);
var
  State: TPartState;
  Side: LongInt;
  Glyph: LongInt;
  Square: TRectangle;
  Mark: TRectangle;
  Caption: TRectangle;
  Color: TColor;
begin
  if FDown then
    State := PartStatePressed
  else if FHot then
    State := PartStateHot
  else
    State := PartStateNormal;
  Color := ButtonTextColor(State, EmphasisPrimary);
  if Text = '' then
  begin
    Side := RectangleWidth(Box);
    if RectangleHeight(Box) < Side then
      Side := RectangleHeight(Box);
    Side := Side - 2 * Scaled(SquareMargin);
    Square := MakeRectangle(Box.Left + (RectangleWidth(Box) - Side) div 2,
      Box.Top + (RectangleHeight(Box) - Side) div 2, Side, Side);
    DrawOutlinedButton(Canvas, Square, State, EmphasisPrimary);
    Glyph := Scaled(MarkSize);
    if FMarkSize > 0 then
      Glyph := Scaled(FMarkSize);
    Mark := MakeRectangle(Square.Left + (Side - Glyph) div 2, Square.Top + (Side - Glyph) div 2, Glyph, Glyph);
    DrawStartGlyph(Canvas, Mark, Color);
    Exit;
  end;
  DrawOutlinedButton(Canvas, Box, State, EmphasisPrimary);
  Mark := MakeRectangle(Scaled(Spacing + 2), (RectangleHeight(Box) - Scaled(MarkSize)) div 2, Scaled(MarkSize),
      Scaled(MarkSize));
  DrawStartGlyph(Canvas, Mark, Color);
  Caption := MakeRectangle(Mark.Right + Scaled(Spacing), 0, RectangleWidth(Box) - Mark.Right - Scaled(Spacing),
    RectangleHeight(Box));
  DrawTextInBox(Canvas, ControlBoldFace, Text, Caption, AlignTextLeft, Color);
end;

procedure TStartButton.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Shift: LongInt;
  Mark: TRectangle;
  Caption: TRectangle;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  if Theme.OutlinedLook then
  begin
    PaintOutlined(Canvas, Box);
    Exit;
  end;
  { The theme's gold (lighter at the top; held down, the other way
    round) or the plain face. }
  if not Theme.TintedStartButton then
    FillRectangle(Canvas, Box, Theme.Face)
  else if FDown then
    FillVerticalGradient(Canvas, Box, Theme.StartButtonEnd, Theme.StartButtonStart)
  else
    FillVerticalGradient(Canvas, Box, Theme.StartButtonStart, Theme.StartButtonEnd);
  Shift := 0;
  if FDown then
  begin
    DrawBevel(Canvas, Box, SunkenThemeBevel);
    Shift := 1;
  end
  else
    DrawBevel(Canvas, Box, RaisedThemeBevel);
  Mark := MakeRectangle(Scaled(Spacing) + Shift, (RectangleHeight(Box) - Scaled(MarkSize)) div 2 + Shift,
    Scaled(MarkSize), Scaled(MarkSize));
  DrawStartMark(Canvas, Mark);
  Caption := MakeRectangle(Mark.Right + Scaled(Spacing), Shift, RectangleWidth(Box) - Mark.Right - Scaled(Spacing),
    RectangleHeight(Box));
  DrawTextInBox(Canvas, ControlBoldFace, Text, Caption, AlignTextLeft, Theme.StartButtonText);
end;

procedure TStartButton.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if Button = ButtonLeft then
    Click;
end;

procedure TStartButton.PointerEnter;
begin
  FHot := True;
  Invalidate;
end;

procedure TStartButton.PointerLeave;
begin
  FHot := False;
  Invalidate;
end;

end.
