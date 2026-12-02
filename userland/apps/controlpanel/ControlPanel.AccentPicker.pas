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
  The accent's swatches, for the Appearance page: a round swatch for
  each preset (Windowing.Accents) and, after them, one for a colour of
  the user's own (shown once one is chosen, from the colour dialog).
  The chosen one has a ring around it; a click chooses a swatch, as do
  the arrow keys, Home and End while it has the focus. Each choice is
  announced (OnChange). The swatch under the pointer names its preset
  in a hint.
}
unit ControlPanel.AccentPicker;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base;

type
  TAccentPicker = class(TControl)
  private
    FAccent: TColor;
    { The user's own colour, when it is none of the presets. }
    FCustom: TColor;
    FHasCustom: Boolean;
    function SwatchCount: LongInt;
    function SwatchColor(Index: LongInt): TColor;
    function SwatchBounds(Index: LongInt): TRectangle;
    function ChosenIndex: LongInt;
    function SwatchAt(X, Y: LongInt): LongInt;
    procedure Choose(Index: LongInt);
    procedure SetAccent(Value: TColor);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    function ShowsFocusRing: Boolean; override;
    function FocusRingBounds: TRectangle; override;
    function FocusRingRadius: LongInt; override;
  public
    constructor Create(AParent: TControl); override;
    function HintAt(X, Y: LongInt; out Area: TRectangle): string; override;
    { The accent chosen (a preset's colour, or one of the user's own). }
    property Accent: TColor read FAccent write SetAccent;
  end;

{ Logical units: the width the swatches take with room for a custom one. }
function AccentPickerWidth: LongInt;

implementation

uses
  Abi.SystemCalls,
  Drawing.SmoothShapes,
  Windowing.Theme,
  Windowing.Accents,
  Windowing.Connection,
  Controls.Keys;

const
  { Logical units: a swatch and the gap after it. }
  SwatchSize = 22;
  SwatchGap = 8;

function AccentPickerWidth: LongInt;
begin
  Result := (AccentPresetCount + 1) * (SwatchSize + SwatchGap);
end;

constructor TAccentPicker.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  ShowHint := True;
  FAccent := DefaultAccent;
end;

function TAccentPicker.SwatchCount: LongInt;
begin
  Result := AccentPresetCount;
  if FHasCustom then
    Inc(Result);
end;

function TAccentPicker.SwatchColor(Index: LongInt): TColor;
begin
  if Index < AccentPresetCount then
    Result := AccentPresets[Index].Color
  else
    Result := FCustom;
end;

function TAccentPicker.SwatchBounds(Index: LongInt): TRectangle;
var
  Size: LongInt;
begin
  Size := Scaled(SwatchSize);
  Result := MakeRectangle(Scaled(4) + Index * Scaled(SwatchSize + SwatchGap),
    (RectangleHeight(PixelBounds) - Size) div 2, Size, Size);
end;

function TAccentPicker.ChosenIndex: LongInt;
begin
  Result := AccentPresetIndex(FAccent);
  if (Result < 0) and FHasCustom then
    Result := AccentPresetCount;
end;

function TAccentPicker.SwatchAt(X, Y: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to SwatchCount - 1 do
    if RectangleContainsPoint(InflateRectangle(SwatchBounds(Index), Scaled(SwatchGap) div 2), X, Y) then
      Exit(Index);
  Result := -1;
end;

procedure TAccentPicker.SetAccent(Value: TColor);
begin
  Value := Value or $FF000000;
  if AccentPresetIndex(Value) < 0 then
  begin
    FCustom := Value;
    FHasCustom := True;
  end;
  FAccent := Value;
  Invalidate;
end;

procedure TAccentPicker.Choose(Index: LongInt);
begin
  if (Index < 0) or (Index >= SwatchCount) or (Index = ChosenIndex) then
    Exit;
  FAccent := SwatchColor(Index);
  Invalidate;
  Changed;
end;

procedure TAccentPicker.Paint(var Canvas: TCanvas);
var
  Index: LongInt;
  Swatch: TRectangle;
  Ring: LongInt;
begin
  Ring := Scaled(2);
  for Index := 0 to SwatchCount - 1 do
  begin
    Swatch := SwatchBounds(Index);
    if Index = ChosenIndex then
    begin
      { The chosen one: a ring of its own colour round a gap. }
      FillSmoothEllipse(Canvas, InflateRectangle(Swatch, Ring + Scaled(1)), SwatchColor(Index));
      FillSmoothEllipse(Canvas, InflateRectangle(Swatch, Scaled(1)), Theme.Face);
      FillSmoothEllipse(Canvas, InflateRectangle(Swatch, -Scaled(1)), SwatchColor(Index));
    end
    else
    begin
      { A thin darker edge keeps light colours visible on the face. }
      FillSmoothEllipse(Canvas, Swatch, MixColors(SwatchColor(Index), $FF000000, 50));
      FillSmoothEllipse(Canvas, InflateRectangle(Swatch, -1), SwatchColor(Index));
    end;
  end;
end;

procedure TAccentPicker.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if Button = ButtonLeft then
  begin
    SetFocus;
    Choose(SwatchAt(X, Y));
  end;
end;

function TAccentPicker.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := True;
  case Code of
    KeyArrowLeft: Choose(ChosenIndex - 1);
    KeyArrowRight: Choose(ChosenIndex + 1);
    KeyHome: Choose(0);
    KeyEnd: Choose(SwatchCount - 1);
  else
    Result := False;
  end;
end;

function TAccentPicker.ShowsFocusRing: Boolean;
begin
  Result := ChosenIndex >= 0;
end;

function TAccentPicker.FocusRingBounds: TRectangle;
begin
  Result := InflateRectangle(SwatchBounds(ChosenIndex), Scaled(3));
end;

function TAccentPicker.FocusRingRadius: LongInt;
begin
  Result := RectangleWidth(FocusRingBounds) div 2;
end;

function TAccentPicker.HintAt(X, Y: LongInt; out Area: TRectangle): string;
var
  Index: LongInt;
begin
  Index := SwatchAt(X, Y);
  Area := MakeRectangle(0, 0, 0, 0);
  if Index >= 0 then
    Area := SwatchBounds(Index);
  if (Index >= 0) and (Index < AccentPresetCount) then
    Result := AccentPresets[Index].DisplayName
  else if Index >= 0 then
    Result := 'Your colour (' + AccentToText(FCustom) + ')'
  else
    Result := '';
end;

end.
