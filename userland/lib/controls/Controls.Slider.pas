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
  Sliders: a value from Minimum to Maximum, chosen by moving a thumb
  along a groove (a volume, the mouse's speed).

  A press on the groove puts the thumb there and drags it while the
  button is held; the arrow keys move it by one, Page Up and Page Down
  by PageStep, Home and End to the ends; the wheel steps too. Tick marks
  under the groove show the steps (every TickStep; none if 0), and any
  ticks added at values of their own (AddTick). Each
  change is announced (OnChange, NotifyChanged); Tracking tells whether
  the thumb is being dragged, so a program can wait for it to be let go
  before doing something slow, which OnRelease tells.

  It may stand upright (Vertical: its minimum at the top) and run the
  other way (Reversed: the minimum at the right, or at the bottom); it
  is then painted as it would lie left to right and turned
  (Controls.OrientedPainting). A range of values may be marked along the
  groove (SelectionStart, SelectionEnd: a toolkit's selection range).
}
unit Controls.Slider;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.OrientedPainting;

type
  TSlider = class(TControl)
  private
    FMinimum: LongInt;
    FMaximum: LongInt;
    FPosition: LongInt;
    FPageStep: LongInt;
    FTickStep: LongInt;
    FTracking: Boolean;
    FOnRelease: TControlEvent;
    FVertical: Boolean;
    FReversed: Boolean;
    FSelectionStart: LongInt;
    FSelectionEnd: LongInt;
    FTicks: array of LongInt;
    procedure SetVertical(Value: Boolean);
    { Draws a tick at Value (Outlined: the outlined look's). }
    procedure PaintTick(const Canvas: TCanvas; Value: LongInt; Outlined: Boolean);
    procedure PaintTicks(const Canvas: TCanvas; Outlined: Boolean);
    procedure SetReversed(Value: Boolean);
    procedure SetSelectionStart(Value: LongInt);
    procedure SetSelectionEnd(Value: LongInt);
    function LengthPixels: LongInt;
    function BreadthPixels: LongInt;
    { Where (X, Y) of the control falls along the groove. }
    function Along(X, Y: LongInt): LongInt;
    procedure PaintAlong(var Canvas: TCanvas; Length, Breadth: LongInt);
    procedure PaintSelection(const Canvas: TCanvas);
    procedure SetPosition(Value: LongInt);
    function ThumbWidth: LongInt;
    function ThumbHeight: LongInt;
    { The pixels the thumb's middle travels between. }
    function TrackStart: LongInt;
    function TrackLength: LongInt;
    function ThumbMiddle: LongInt;
    function GrooveTop: LongInt;
    function PositionAt(X: LongInt): LongInt;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PaintOutlined(var Canvas: TCanvas);
    function KnobBounds: TRectangle;
    function ShowsFocusRing: Boolean; override;
    function FocusRingBounds: TRectangle; override;
    function FocusRingRadius: LongInt; override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure Wheel(Steps: LongInt); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure FocusChanged; override;
  public
    constructor Create(AParent: TControl); override;
    function PreferredSize: TSize; override;
    procedure SetRange(Minimum, Maximum: LongInt);
    { The thumb's middle at Value, in the control's pixels: where a click
      sets that value. }
    function PixelOfValue(Value: LongInt): LongInt;
    property Minimum: LongInt read FMinimum;
    property Maximum: LongInt read FMaximum;
    property Position: LongInt read FPosition write SetPosition;
    property PageStep: LongInt read FPageStep write FPageStep;
    property TickStep: LongInt read FTickStep write FTickStep;
    property Tracking: Boolean read FTracking;
    property OnRelease: TControlEvent read FOnRelease write FOnRelease;
    property Vertical: Boolean read FVertical write SetVertical;
    property Reversed: Boolean read FReversed write SetReversed;
    { A range marked along the groove (none while they are equal). }
    property SelectionStart: LongInt read FSelectionStart write SetSelectionStart;
    property SelectionEnd: LongInt read FSelectionEnd write SetSelectionEnd;
    { A tick mark at Value besides those of TickStep (none unless added),
      and taking them all away again. }
    procedure AddTick(Value: LongInt);
    procedure ClearTicks;
  end;

implementation

uses
  Abi.SystemCalls,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Keys,
  Controls.Buttons,
  Controls.LayoutRules,
  Controls.Painting,
  Controls.OutlinedParts,
  Drawing.SmoothShapes,
  Drawing.Colors,
  Controls.Orientation;

const
  { Logical units. }
  ThumbLogicalWidth = 11;
  ThumbLogicalHeight = 20;
  GrooveLogicalHeight = 4;
  TickLogicalLength = 4;

constructor TSlider.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FMaximum := 100;
  FPageStep := 10;
  FTickStep := 10;
end;

const
  DefaultSliderWidth = 150;

{ As wide as it is (or a default); the thumb, and the ticks under it. }
function TSlider.PreferredSize: TSize;
var
  Width: LongInt;
begin
  Width := RectangleWidth(Bounds);
  if Width <= 0 then
    Width := DefaultSliderWidth;
  Result := MakeSize(Width, ThumbLogicalHeight + 2 + TickLogicalLength + 2);
  if FVertical then
  begin
    Width := RectangleHeight(Bounds);
    if Width <= 0 then
      Width := DefaultSliderWidth;
    Result := MakeSize(ThumbLogicalHeight + 2 + TickLogicalLength + 2, Width);
  end;
end;

procedure TSlider.PaintTick(const Canvas: TCanvas; Value: LongInt; Outlined: Boolean);
var
  TickTop: LongInt;
begin
  TickTop := ThumbHeight + Scaled(2);
  if Outlined then
    FillRectangle(Canvas, MakeRectangle(PixelOfValue(Value), TickTop, OutlineWidth, Scaled(TickLogicalLength)),
      Theme.Outline)
  else
    FillRectangle(Canvas, MakeRectangle(PixelOfValue(Value), TickTop, 1, Scaled(TickLogicalLength)), Theme.Shadow);
end;

{ Every TickStep from the minimum, and the ticks added. }
procedure TSlider.PaintTicks(const Canvas: TCanvas; Outlined: Boolean);
var
  Value: LongInt;
  Index: LongInt;
begin
  if FMaximum <= FMinimum then
    Exit;
  if FTickStep > 0 then
  begin
    Value := FMinimum;
    while Value <= FMaximum do
    begin
      PaintTick(Canvas, Value, Outlined);
      Value := Value + FTickStep;
    end;
  end;
  for Index := 0 to High(FTicks) do
    if (FTicks[Index] >= FMinimum) and (FTicks[Index] <= FMaximum) then
      PaintTick(Canvas, FTicks[Index], Outlined);
end;

procedure TSlider.AddTick(Value: LongInt);
begin
  SetLength(FTicks, Length(FTicks) + 1);
  FTicks[High(FTicks)] := Value;
  Invalidate;
end;

procedure TSlider.ClearTicks;
begin
  if FTicks = nil then
    Exit;
  FTicks := nil;
  Invalidate;
end;

procedure TSlider.SetVertical(Value: Boolean);
begin
  if FVertical = Value then
    Exit;
  FVertical := Value;
  Invalidate;
  if AutoSize and (Parent <> nil) then
    Parent.RequestLayout;
end;

procedure TSlider.SetReversed(Value: Boolean);
begin
  FReversed := Value;
  Invalidate;
end;

procedure TSlider.SetSelectionStart(Value: LongInt);
begin
  FSelectionStart := Value;
  Invalidate;
end;

procedure TSlider.SetSelectionEnd(Value: LongInt);
begin
  FSelectionEnd := Value;
  Invalidate;
end;

function TSlider.LengthPixels: LongInt;
begin
  if FVertical then
    Result := RectangleHeight(PixelBounds)
  else
    Result := RectangleWidth(PixelBounds);
end;

function TSlider.BreadthPixels: LongInt;
begin
  if FVertical then
    Result := RectangleWidth(PixelBounds)
  else
    Result := RectangleHeight(PixelBounds);
end;

function TSlider.Along(X, Y: LongInt): LongInt;
begin
  Result := PaintingPoint(X, Y, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds), FVertical, FReversed).X;
end;

{ The selection range: a band of the accent's tint along the groove. }
procedure TSlider.PaintSelection(const Canvas: TCanvas);
var
  First: LongInt;
  Last: LongInt;
begin
  if FSelectionEnd <= FSelectionStart then
    Exit;
  First := PixelOfValue(FSelectionStart);
  Last := PixelOfValue(FSelectionEnd);
  FillRectangle(Canvas, MakeRectangle(First, GrooveTop - Scaled(2), Last - First, Scaled(GrooveLogicalHeight + 4)),
    Theme.AccentSoft);
end;

procedure TSlider.SetRange(Minimum, Maximum: LongInt);
begin
  if Maximum < Minimum then
    Maximum := Minimum;
  FMinimum := Minimum;
  FMaximum := Maximum;
  SetPosition(FPosition);
  Invalidate;
end;

procedure TSlider.SetPosition(Value: LongInt);
begin
  if Value < FMinimum then
    Value := FMinimum;
  if Value > FMaximum then
    Value := FMaximum;
  if Value = FPosition then
    Exit;
  FPosition := Value;
  Invalidate;
  Changed;
end;

function TSlider.ThumbWidth: LongInt;
begin
  Result := Scaled(ThumbLogicalWidth);
end;

function TSlider.ThumbHeight: LongInt;
begin
  Result := Scaled(ThumbLogicalHeight);
  if Result > BreadthPixels then
    Result := BreadthPixels;
end;

function TSlider.TrackStart: LongInt;
begin
  Result := ThumbWidth div 2 + Scaled(2);
end;

function TSlider.TrackLength: LongInt;
begin
  Result := LengthPixels - 2 * TrackStart;
  if Result < 1 then
    Result := 1;
end;

function TSlider.PixelOfValue(Value: LongInt): LongInt;
begin
  Result := TrackStart;
  if FMaximum > FMinimum then
    Result := Result + Int64(TrackLength) * (Value - FMinimum) div (FMaximum - FMinimum);
end;

function TSlider.ThumbMiddle: LongInt;
begin
  Result := PixelOfValue(FPosition);
end;

function TSlider.GrooveTop: LongInt;
begin
  Result := ThumbHeight div 2 - Scaled(GrooveLogicalHeight) div 2;
end;

function TSlider.PositionAt(X: LongInt): LongInt;
begin
  if FMaximum = FMinimum then
    Exit(FMinimum);
  { To the nearest value. }
  Result := FMinimum + (Int64(X - TrackStart) * (FMaximum - FMinimum) * 2 + TrackLength) div (2 * TrackLength);
end;

{ The outlined look: a slim rounded groove, the accent along it up to a
  round knob (white, edged in the accent; the accent's tint while
  dragged). }
procedure TSlider.PaintOutlined(var Canvas: TCanvas);
var
  Groove: TRectangle;
  Knob: TRectangle;
  Height: LongInt;
  Fill: TColor;
  Edge: TColor;
begin
  Height := Scaled(GrooveLogicalHeight);
  Groove := MakeRectangle(TrackStart - Scaled(2), GrooveTop, TrackLength + Scaled(4), Height);
  DrawOutlinedBox(Canvas, Groove, Height div 2 + 1, Theme.ScrollTrack, Theme.Outline);
  if Enabled then
    FillRoundedBox(Canvas, MakeRectangle(Groove.Left, Groove.Top, ThumbMiddle - Groove.Left, Height), Height div 2 + 1,
      Theme.Accent);
  PaintTicks(Canvas, True);
  Knob := KnobBounds;
  if not Enabled then
  begin
    Fill := Theme.DisabledFace;
    Edge := Theme.OutlineDisabled;
  end
  else if FTracking then
  begin
    Fill := Theme.AccentSoft;
    Edge := Theme.AccentPressed;
  end
  else
  begin
    Fill := Theme.Field;
    Edge := Theme.Accent;
  end;
  FillSmoothEllipse(Canvas, Knob, Edge);
  FillSmoothEllipse(Canvas, InflateRectangle(Knob, -2 * OutlineWidth), Fill);
end;

function TSlider.KnobBounds: TRectangle;
var
  Size: LongInt;
begin
  Size := Scaled(14);
  Result := MakeRectangle(ThumbMiddle - Size div 2, ThumbHeight div 2 - Size div 2, Size, Size);
end;

function TSlider.ShowsFocusRing: Boolean;
begin
  Result := True;
end;

function TSlider.FocusRingBounds: TRectangle;
begin
  Result := ControlRectangle(KnobBounds, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds), FVertical,
    FReversed);
end;

function TSlider.FocusRingRadius: LongInt;
begin
  Result := Scaled(7);
end;

procedure TSlider.Paint(var Canvas: TCanvas);
begin
  PaintOriented(Canvas, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds), FVertical, FReversed, @PaintAlong);
end;

procedure TSlider.PaintAlong(var Canvas: TCanvas; Length, Breadth: LongInt);
var
  Groove: TRectangle;
  Thumb: TRectangle;
begin
  PaintSelection(Canvas);
  if Theme.OutlinedLook then
  begin
    PaintOutlined(Canvas);
    Exit;
  end;
  Groove := MakeRectangle(TrackStart - Scaled(2), GrooveTop, TrackLength + Scaled(4), Scaled(GrooveLogicalHeight));
  FillRectangle(Canvas, Groove, Theme.Field);
  DrawSunkenBevel(Canvas, Groove);
  PaintTicks(Canvas, False);
  Thumb := MakeRectangle(ThumbMiddle - ThumbWidth div 2, 0, ThumbWidth, ThumbHeight);
  DrawButtonFace(Canvas, Thumb, False, False);
  if Focused then
    DrawFocusFrame(Canvas, InflateRectangle(Thumb, -Scaled(3)), Theme.FaceText);
end;

procedure TSlider.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if (Button <> ButtonLeft) or not Enabled then
    Exit;
  SetFocus;
  FTracking := True;
  Position := PositionAt(Along(X, Y));
  Invalidate;
end;

procedure TSlider.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
  if FTracking then
    Position := PositionAt(Along(X, Y));
end;

procedure TSlider.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if not FTracking then
    Exit;
  FTracking := False;
  Invalidate;
  if Assigned(FOnRelease) then
    FOnRelease(Self);
end;

procedure TSlider.Wheel(Steps: LongInt);
begin
  Position := FPosition + Steps;
  if Assigned(FOnRelease) then
    FOnRelease(Self);
end;

function TSlider.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := True;
  case Code of
    KeyArrowLeft, KeyArrowDown: Position := FPosition - 1;
    KeyArrowRight, KeyArrowUp: Position := FPosition + 1;
    KeyPageUp: Position := FPosition + FPageStep;
    KeyPageDown: Position := FPosition - FPageStep;
    KeyHome: Position := FMinimum;
    KeyEnd: Position := FMaximum;
  else
    Exit(False);
  end;
  if Assigned(FOnRelease) then
    FOnRelease(Self);
end;

procedure TSlider.FocusChanged;
begin
  inherited FocusChanged;
  Invalidate;
end;

end.
