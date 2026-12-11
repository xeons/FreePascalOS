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
  The Start menu's power button: a split button, its action (the
  options' power button action: Shut down, Restart, Sleep, Lock or Log
  off) on the left and an arrow on the right that opens the menu of the
  others (OnArrow). Either half can be highlighted from the keys
  (Focus).
}
unit Desktop.StartPowerButton;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Desktop.StartMenuOptions;

type
  TPowerButtonPart = (PowerPartNone, PowerPartAction, PowerPartArrow);

  TStartPowerButton = class(TControl)
  private
    FAction: TPowerAction;
    FHot: TPowerButtonPart;
    FFocus: TPowerButtonPart;
    FPressed: TPowerButtonPart;
    FOnAction: TControlEvent;
    FOnArrow: TControlEvent;
    function PartAt(X, Y: LongInt): TPowerButtonPart;
    procedure SetAction(Value: TPowerAction);
    procedure SetFocusPart(Value: TPowerButtonPart);
    procedure PaintPart(var Canvas: TCanvas; Part: TPowerButtonPart; const Box: TRectangle; out TextColor: TColor);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerLeave; override;
  public
    constructor Create(AParent: TControl); override;
    { Its width for its caption (logical units). }
    function PreferredWidth: LongInt;
    function ActionBox: TRectangle;
    function ArrowBox: TRectangle;
    property Action: TPowerAction read FAction write SetAction;
    property Focus: TPowerButtonPart read FFocus write SetFocusPart;
    property OnAction: TControlEvent read FOnAction write FOnAction;
    property OnArrow: TControlEvent read FOnArrow write FOnArrow;
  end;

implementation

uses
  Abi.SystemCalls,
  Windowing.Theme,
  Windowing.Connection,
  Drawing.Bevels,
  Controls.Text,
  Controls.Painting,
  Controls.OutlinedParts,
  Desktop.StartMenuLook;

const
  { Logical units. }
  ArrowPart = 22;
  CaptionPadding = 14;

constructor TStartPowerButton.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FAction := PowerShutDown;
end;

function TStartPowerButton.PreferredWidth: LongInt;
begin
  Result := Unscaled(TextWidth(ControlFace, PowerActionCaptions[FAction])) + 2 * CaptionPadding + ArrowPart;
end;

function TStartPowerButton.ActionBox: TRectangle;
begin
  Result := MakeRectangle(0, 0, RectangleWidth(PixelBounds) - Scaled(ArrowPart), RectangleHeight(PixelBounds));
end;

function TStartPowerButton.ArrowBox: TRectangle;
begin
  Result := MakeRectangle(RectangleWidth(PixelBounds) - Scaled(ArrowPart), 0, Scaled(ArrowPart),
    RectangleHeight(PixelBounds));
end;

function TStartPowerButton.PartAt(X, Y: LongInt): TPowerButtonPart;
begin
  if RectangleContainsPoint(ActionBox, X, Y) then
    Result := PowerPartAction
  else if RectangleContainsPoint(ArrowBox, X, Y) then
    Result := PowerPartArrow
  else
    Result := PowerPartNone;
end;

procedure TStartPowerButton.SetAction(Value: TPowerAction);
begin
  FAction := Value;
  Invalidate;
end;

procedure TStartPowerButton.SetFocusPart(Value: TPowerButtonPart);
begin
  FFocus := Value;
  Invalidate;
end;

{ One half's face: plain on the frame, lit when pointed at or chosen
  with the keys, pressed while held. }
procedure TStartPowerButton.PaintPart(var Canvas: TCanvas; Part: TPowerButtonPart; const Box: TRectangle;
  out TextColor: TColor);
var
  Lit: Boolean;
begin
  Lit := (FHot = Part) or (FFocus = Part);
  TextColor := FrameTextColor;
  if GlassFrame then
  begin
    if FPressed = Part then
      FillRoundedBox(Canvas, Box, ControlRadius, WithAlpha(Theme.Accent, 200))
    else if Lit then
      FillRoundedBox(Canvas, Box, ControlRadius, WithAlpha(Theme.Accent, 130))
    else
      FillRoundedBox(Canvas, Box, ControlRadius, WithAlpha(FrameTextColor, 28));
    DrawRoundedOutline(Canvas, Box, ControlRadius, OutlineWidth, WithAlpha(FrameTextColor, 90));
    if FPressed = Part then
      TextColor := Theme.MenuSelectionText;
  end
  else
  begin
    FillRectangle(Canvas, Box, Theme.Face);
    if FPressed = Part then
      DrawBevel(Canvas, Box, SunkenThemeBevel)
    else
      DrawBevel(Canvas, Box, RaisedThemeBevel);
    TextColor := Theme.FaceText;
    if Lit then
      FillRectangle(Canvas, InflateRectangle(Box, -Scaled(3)), WithAlpha(Theme.MenuSelection, 60));
  end;
end;

procedure TStartPowerButton.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  TextColor: TColor;
  Size: LongInt;
  Step: LongInt;
  X: LongInt;
  Y: LongInt;
begin
  Box := ActionBox;
  Box.Right := Box.Right - Scaled(1);
  PaintPart(Canvas, PowerPartAction, Box, TextColor);
  DrawTextInBox(Canvas, ControlFace, PowerActionCaptions[FAction], Box, AlignTextCenter, TextColor);
  Box := ArrowBox;
  PaintPart(Canvas, PowerPartArrow, Box, TextColor);
  Size := Scaled(4);
  X := (Box.Left + Box.Right) div 2;
  Y := (Box.Top + Box.Bottom) div 2;
  for Step := 0 to Size - 1 do
    FillRectangle(Canvas, MakeRectangle(X - Size div 2 + Step, Y - Size + Step + 1, 1, 2 * (Size - Step) - 1),
      TextColor);
end;

procedure TStartPowerButton.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if Button <> ButtonLeft then
    Exit;
  FPressed := PartAt(X, Y);
  Invalidate;
end;

procedure TStartPowerButton.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Hot: TPowerButtonPart;
begin
  Hot := PartAt(X, Y);
  if Hot = FHot then
    Exit;
  FHot := Hot;
  Invalidate;
end;

procedure TStartPowerButton.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Pressed: TPowerButtonPart;
begin
  Pressed := FPressed;
  FPressed := PowerPartNone;
  Invalidate;
  if (Button <> ButtonLeft) or (PartAt(X, Y) <> Pressed) then
    Exit;
  if (Pressed = PowerPartAction) and Assigned(FOnAction) then
    FOnAction(Self)
  else if (Pressed = PowerPartArrow) and Assigned(FOnArrow) then
    FOnArrow(Self);
end;

procedure TStartPowerButton.PointerLeave;
begin
  FHot := PowerPartNone;
  FPressed := PowerPartNone;
  Invalidate;
end;

end.
