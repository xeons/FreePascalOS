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
  A row of choices of which one is chosen (the battery pop-up's power
  mode: Performance, Balanced, Power saver), one segment each, side by
  side in one box. In the outlined look a rounded box with the chosen
  segment a rounded pill in the accent and the one under the pointer
  tinted; otherwise each segment a button, the chosen one pressed in
  with its text bold. A click or the arrow keys choose (OnChange).
}
unit Desktop.SegmentedChoice;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base;

type
  TSegmentedChoice = class(TControl)
  private
    FItems: array of string;
    FChosen: LongInt;
    FHot: LongInt;
    function SegmentAt(X: LongInt): LongInt;
    procedure SetChosen(Value: LongInt);
    procedure ChooseByUser(Index: LongInt);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerLeave; override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    function ShowsFocusRing: Boolean; override;
  public
    constructor Create(AParent: TControl); override;
    procedure AddItem(const Caption: string);
    function ItemCount: LongInt;
    { Segment Index in the control's own pixels. }
    function SegmentBounds(Index: LongInt): TRectangle;
    { -1: none. Setting it does not call OnChange. }
    property Chosen: LongInt read FChosen write SetChosen;
  end;

implementation

uses
  Drawing.Colors,
  Font.Faces,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.Keys,
  Controls.Painting,
  Controls.OutlinedParts;

constructor TSegmentedChoice.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FChosen := -1;
  FHot := -1;
  CanFocus := True;
end;

procedure TSegmentedChoice.AddItem(const Caption: string);
begin
  SetLength(FItems, Length(FItems) + 1);
  FItems[High(FItems)] := Caption;
  Invalidate;
end;

function TSegmentedChoice.ItemCount: LongInt;
begin
  Result := Length(FItems);
end;

function TSegmentedChoice.SegmentBounds(Index: LongInt): TRectangle;
var
  Width, Left, Right: LongInt;
begin
  Width := RectangleWidth(PixelBounds);
  if Length(FItems) = 0 then
    Exit(MakeRectangle(0, 0, Width, RectangleHeight(PixelBounds)));
  Left := Width * Index div Length(FItems);
  Right := Width * (Index + 1) div Length(FItems);
  Result := MakeRectangle(Left, 0, Right - Left, RectangleHeight(PixelBounds));
end;

function TSegmentedChoice.SegmentAt(X: LongInt): LongInt;
var
  Index: LongInt;
  Segment: TRectangle;
begin
  Result := -1;
  for Index := 0 to High(FItems) do
  begin
    Segment := SegmentBounds(Index);
    if (X >= Segment.Left) and (X < Segment.Right) then
      Exit(Index);
  end;
end;

procedure TSegmentedChoice.SetChosen(Value: LongInt);
begin
  if (Value < -1) or (Value > High(FItems)) then
    Value := -1;
  if Value = FChosen then
    Exit;
  FChosen := Value;
  Invalidate;
end;

procedure TSegmentedChoice.ChooseByUser(Index: LongInt);
begin
  if not Enabled or (Index < 0) or (Index > High(FItems)) or (Index = FChosen) then
    Exit;
  SetChosen(Index);
  Changed;
end;

procedure TSegmentedChoice.Paint(var Canvas: TCanvas);
var
  Box, Segment, Pill: TRectangle;
  Index, Inset: LongInt;
  TextColor: TColor;
  Face: PFontFace;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  if Theme.OutlinedLook then
    DrawOutlinedBox(Canvas, Box, ControlRadius, Theme.Field, Theme.Outline);
  Inset := Scaled(2);
  for Index := 0 to High(FItems) do
  begin
    Segment := SegmentBounds(Index);
    Face := ControlFace;
    if Theme.OutlinedLook then
    begin
      Pill := InflateRectangle(Segment, -Inset);
      if Index = FChosen then
      begin
        FillRoundedBox(Canvas, Pill, ControlRadius - Inset div 2, Theme.Accent);
        TextColor := Theme.AccentText;
      end
      else
      begin
        if (Index = FHot) and Enabled then
          FillRoundedBox(Canvas, Pill, ControlRadius - Inset div 2, Theme.AccentSoft);
        TextColor := Theme.FaceText;
      end;
    end
    else
    begin
      if Index = FChosen then
      begin
        FillRectangle(Canvas, Segment, MixColors(Theme.Face, ColorWhite, 128));
        DrawSunkenBevel(Canvas, Segment);
        Face := ControlBoldFace;
      end
      else
      begin
        FillRectangle(Canvas, Segment, Theme.Face);
        DrawRaisedBevel(Canvas, Segment);
      end;
      TextColor := Theme.FaceText;
    end;
    if not Enabled then
      TextColor := Theme.DisabledText;
    DrawTextInBox(Canvas, Face, FItems[Index], Segment, AlignTextCenter, TextColor);
    if Focused and not Theme.OutlinedLook and (Index = FChosen) then
      DrawThemeFocusFrame(Canvas, InflateRectangle(Segment, -Scaled(4)), Theme.FaceText);
  end;
end;

procedure TSegmentedChoice.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if CanFocus and Enabled then
    SetFocus;
  ChooseByUser(SegmentAt(X));
end;

procedure TSegmentedChoice.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Hot: LongInt;
begin
  Hot := SegmentAt(X);
  if Hot <> FHot then
  begin
    FHot := Hot;
    Invalidate;
  end;
end;

procedure TSegmentedChoice.PointerLeave;
begin
  if FHot <> -1 then
  begin
    FHot := -1;
    Invalidate;
  end;
end;

function TSegmentedChoice.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := True;
  case Code of
    KeyArrowLeft: ChooseByUser(FChosen - 1);
    KeyArrowRight: ChooseByUser(FChosen + 1);
  else
    Result := inherited KeyDown(Code, Character, Modifiers);
  end;
end;

function TSegmentedChoice.ShowsFocusRing: Boolean;
begin
  Result := Theme.OutlinedLook;
end;

end.
