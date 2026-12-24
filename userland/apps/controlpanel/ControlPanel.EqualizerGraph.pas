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
  The Sound page's equalizer graph: the response the equalizer has,
  20 Hz to 20 kHz across (a log scale) and -15 to +15 dB up, drawn from
  the coefficients the mixer will run (Audio.EqualizerDesign), with a
  handle for each band.

  Dragging a handle moves its band: across its frequency, up and down
  its gain (a low or high pass only moves across). The wheel over the
  graph changes the chosen band's Q (its width). A double click where
  there is no handle adds a peaking band there; Delete removes the
  chosen one. With the focus the arrows move the chosen band (Shift for
  larger steps) and + and - change its Q. Each
  change is announced (OnChange) as it is made, so what plays follows.
}
unit ControlPanel.EqualizerGraph;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Audio.EqualizerDesign;

type
  TEqualizerGraph = class(TControl)
  private
    FSettings: TEqualizerSettings;
    FChosen: Integer;
    FDragging: Boolean;
    FOnChange: TControlEvent;
    FOnChosen: TControlEvent;
    procedure SetSettings(const Value: TEqualizerSettings);
    function PlotArea: TRectangle;
    function XOfFrequency(Frequency: Double): Double;
    function FrequencyOfX(X: Double): Double;
    function YOfGain(Gain: Double): Double;
    function GainOfY(Y: Double): Double;
    function HandleGain(Index: Integer): Double;
    function HandleAt(X, Y: LongInt): Integer;
    procedure MoveChosen(X, Y: LongInt);
    procedure SettingsChanged;
    procedure Choose(Index: Integer);
    procedure PaintGrid(var Canvas: TCanvas; const Area: TRectangle);
    procedure PaintCurve(var Canvas: TCanvas; const Area: TRectangle);
    procedure PaintHandles(var Canvas: TCanvas);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerCaptureLost; override;
    procedure DoubleClick(X, Y: LongInt; Button: LongWord); override;
    procedure Wheel(Steps: LongInt); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
  public
    constructor Create(AParent: TControl); override;
    { Where band Index's handle is (pixels in the graph), for tests. }
    function HandlePoint(Index: Integer): TPoint;
    { The pixel of a frequency and gain, for tests. }
    function PointOf(Frequency, Gain: Double): TPoint;
    procedure RemoveChosen;
    property Settings: TEqualizerSettings read FSettings write SetSettings;
    { The band chosen (-1 none). }
    property Chosen: Integer read FChosen;
    property OnChange: TControlEvent read FOnChange write FOnChange;
    property OnChosen: TControlEvent read FOnChosen write FOnChosen;
  end;

{ "2.5 kHz", "100 Hz". }
function FrequencyText(Frequency: Double): string;
{ "Peaking, 2.5 kHz, +1.5 dB, Q 0.67". }
function BandText(const Band: TEqualizerBand): string;

implementation

uses
  SysUtils,
  Math,
  Abi.SystemCalls,
  Drawing.Colors,
  Drawing.Rasterizer,
  Drawing.SmoothLines,
  Drawing.SmoothShapes,
  Drawing.SmoothRoundedRectangles,
  Font.Faces,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Fonts,
  Controls.Text,
  Controls.Keys;

const
  GraphRange = 16.0;
  LowestFrequency = 20.0;
  HighestFrequency = 20000.0;
  { Logical units. }
  HandleRadius = 6;
  GrabRadius = 11;
  LeftLabels = 30;
  BottomLabels = 16;
  Inset = 8;

function FrequencyText(Frequency: Double): string;
begin
  if Frequency >= 1000 then
    Result := NumberText(Frequency / 1000, 1) + ' kHz'
  else
    Result := NumberText(Frequency, 0) + ' Hz';
end;

function GainText(Gain: Double): string;
begin
  Result := NumberText(Gain, 1);
  if Gain > 0.05 then
    Result := '+' + Result;
  Result := Result + ' dB';
end;

function BandText(const Band: TEqualizerBand): string;
begin
  Result := BandKindName(Band.Kind) + ', ' + FrequencyText(Band.Frequency);
  if BandHasGain(Band.Kind) then
    Result := Result + ', ' + GainText(Band.Gain);
  Result := Result + ', Q ' + NumberText(Band.Q, 2);
end;

constructor TEqualizerGraph.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FSettings := FlatEqualizer;
  FChosen := -1;
  CanFocus := True;
end;

procedure TEqualizerGraph.SetSettings(const Value: TEqualizerSettings);
begin
  FSettings := Value;
  if FChosen >= FSettings.BandCount then
    FChosen := -1;
  Invalidate;
end;

function TEqualizerGraph.PlotArea: TRectangle;
var
  Width, Height: LongInt;
begin
  Width := RectangleWidth(PixelBounds);
  Height := RectangleHeight(PixelBounds);
  Result := MakeRectangle(Scaled(LeftLabels), Scaled(Inset), Width - Scaled(LeftLabels) - Scaled(Inset),
    Height - Scaled(Inset) - Scaled(BottomLabels));
end;

function TEqualizerGraph.XOfFrequency(Frequency: Double): Double;
var
  Area: TRectangle;
begin
  Area := PlotArea;
  Result := Area.Left + RectangleWidth(Area) * Ln(Frequency / LowestFrequency) / Ln(HighestFrequency / LowestFrequency);
end;

function TEqualizerGraph.FrequencyOfX(X: Double): Double;
var
  Area: TRectangle;
begin
  Area := PlotArea;
  Result := LowestFrequency * Exp((X - Area.Left) / Max(1, RectangleWidth(Area)) *
    Ln(HighestFrequency / LowestFrequency));
end;

function TEqualizerGraph.YOfGain(Gain: Double): Double;
var
  Area: TRectangle;
begin
  Area := PlotArea;
  Gain := EnsureRange(Gain, -GraphRange, GraphRange);
  Result := Area.Top + RectangleHeight(Area) * (GraphRange - Gain) / (2 * GraphRange);
end;

function TEqualizerGraph.GainOfY(Y: Double): Double;
var
  Area: TRectangle;
begin
  Area := PlotArea;
  Result := GraphRange - (Y - Area.Top) / Max(1, RectangleHeight(Area)) * 2 * GraphRange;
end;

{ Where a band's handle sits up and down: its gain, or for a pass (which
  has none) the response there. }
function TEqualizerGraph.HandleGain(Index: Integer): Double;
var
  Band: TEqualizerBand;
begin
  Band := FSettings.Bands[Index];
  if BandHasGain(Band.Kind) then
    Result := Band.Gain
  else
    Result := BiquadResponse(DesignBiquad(Band, EqualizerSampleRate), Band.Frequency, EqualizerSampleRate);
end;

function TEqualizerGraph.PointOf(Frequency, Gain: Double): TPoint;
begin
  Result.X := Round(XOfFrequency(Frequency));
  Result.Y := Round(YOfGain(Gain));
end;

function TEqualizerGraph.HandlePoint(Index: Integer): TPoint;
begin
  Result := PointOf(FSettings.Bands[Index].Frequency, HandleGain(Index));
end;

function TEqualizerGraph.HandleAt(X, Y: LongInt): Integer;
var
  Index: Integer;
  Point: TPoint;
  Distance, Best: Double;
begin
  Result := -1;
  Best := Scaled(GrabRadius);
  for Index := 0 to FSettings.BandCount - 1 do
  begin
    Point := HandlePoint(Index);
    Distance := Hypot(Point.X - X, Point.Y - Y);
    if Distance <= Best then
    begin
      Best := Distance;
      Result := Index;
    end;
  end;
end;

procedure TEqualizerGraph.SettingsChanged;
begin
  Invalidate;
  if Assigned(FOnChange) then
    FOnChange(Self);
end;

procedure TEqualizerGraph.Choose(Index: Integer);
begin
  if Index = FChosen then
    Exit;
  FChosen := Index;
  Invalidate;
  if Assigned(FOnChosen) then
    FOnChosen(Self);
end;

procedure TEqualizerGraph.MoveChosen(X, Y: LongInt);
var
  Band: TEqualizerBand;
begin
  if (FChosen < 0) or (FChosen >= FSettings.BandCount) then
    Exit;
  Band := FSettings.Bands[FChosen];
  Band.Frequency := FrequencyOfX(X);
  { Round numbers: 3 significant digits. }
  if Band.Frequency >= 1000 then
    Band.Frequency := Round(Band.Frequency / 10) * 10
  else if Band.Frequency >= 100 then
    Band.Frequency := Round(Band.Frequency);
  if BandHasGain(Band.Kind) then
    Band.Gain := Round(GainOfY(Y) * 2) / 2;
  FSettings.Bands[FChosen] := LimitedBand(Band);
  SettingsChanged;
end;

procedure TEqualizerGraph.RemoveChosen;
begin
  if FChosen < 0 then
    Exit;
  RemoveBand(FSettings, FChosen);
  FChosen := -1;
  SettingsChanged;
  if Assigned(FOnChosen) then
    FOnChosen(Self);
end;

procedure TEqualizerGraph.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  inherited PointerDown(X, Y, Button);
  if not Enabled then
    Exit;
  Choose(HandleAt(X, Y));
  FDragging := FChosen >= 0;
  if FDragging then
    SetCapture(True);
end;

procedure TEqualizerGraph.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
  inherited PointerMove(X, Y, Buttons);
  if FDragging then
    MoveChosen(X, Y);
end;

procedure TEqualizerGraph.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  inherited PointerUp(X, Y, Button);
  if FDragging then
  begin
    FDragging := False;
    SetCapture(False);
  end;
end;

procedure TEqualizerGraph.PointerCaptureLost;
begin
  inherited PointerCaptureLost;
  FDragging := False;
end;

procedure TEqualizerGraph.DoubleClick(X, Y: LongInt; Button: LongWord);
var
  Band: TEqualizerBand;
begin
  inherited DoubleClick(X, Y, Button);
  if not Enabled or (HandleAt(X, Y) >= 0) then
    Exit;
  Band := MakeBand(BandPeaking, FrequencyOfX(X), Round(GainOfY(Y) * 2) / 2, 1.0);
  if not AddBand(FSettings, Band) then
    Exit;
  FChosen := FSettings.BandCount - 1;
  SettingsChanged;
  if Assigned(FOnChosen) then
    FOnChosen(Self);
end;

procedure TEqualizerGraph.Wheel(Steps: LongInt);
var
  Band: TEqualizerBand;
begin
  if not Enabled or (FChosen < 0) then
  begin
    inherited Wheel(Steps);
    Exit;
  end;
  Band := FSettings.Bands[FChosen];
  Band.Q := Round(Band.Q * Power(1.12, Steps) * 100) / 100;
  FSettings.Bands[FChosen] := LimitedBand(Band);
  SettingsChanged;
end;

function TEqualizerGraph.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
var
  Band: TEqualizerBand;
  Large: Boolean;
begin
  Result := False;
  if not Enabled or (FSettings.BandCount = 0) then
    Exit;
  if FChosen < 0 then
  begin
    if (Code = KeyArrowLeft) or (Code = KeyArrowRight) then
    begin
      Choose(0);
      Exit(True);
    end;
    Exit;
  end;
  Large := (Modifiers and ModifierShift) <> 0;
  Band := FSettings.Bands[FChosen];
  case Code of
    KeyArrowLeft: Band.Frequency := Band.Frequency / Power(2, IfThen(Large, 1 / 3, 1 / 12));
    KeyArrowRight: Band.Frequency := Band.Frequency * Power(2, IfThen(Large, 1 / 3, 1 / 12));
    KeyArrowUp: Band.Gain := Band.Gain + IfThen(Large, 3, 0.5);
    KeyArrowDown: Band.Gain := Band.Gain - IfThen(Large, 3, 0.5);
    KeyEquals, KeyNumpadPlus: Band.Q := Band.Q * 1.12;
    KeyMinus, KeyNumpadMinus: Band.Q := Band.Q / 1.12;
    KeyDelete:
      begin
        RemoveChosen;
        Exit(True);
      end;
  else
    Exit(False);
  end;
  FSettings.Bands[FChosen] := LimitedBand(Band);
  SettingsChanged;
  Result := True;
end;

{ --- Painting ------------------------------------------------------------------ }

procedure TEqualizerGraph.PaintGrid(var Canvas: TCanvas; const Area: TRectangle);
const
  Lines: array[0..8] of Double = (20, 50, 100, 200, 500, 1000, 2000, 5000, 10000);
  Labelled: array[0..4] of Double = (100, 1000, 10000, 50, 5000);
  Gains: array[0..4] of Double = (-12, -6, 0, 6, 12);
var
  Face: PFontFace;
  Index: Integer;
  X, Y: LongInt;
  GridColor, ZeroColor, LabelColor: TColor;
  Caption: string;
begin
  Face := TextFace;
  GridColor := MixColors(Theme.Field, Theme.FieldText, 22);
  ZeroColor := MixColors(Theme.Field, Theme.FieldText, 70);
  LabelColor := MixColors(Theme.Face, Theme.FaceText, 160);
  for Index := 0 to High(Lines) do
  begin
    X := Round(XOfFrequency(Lines[Index]));
    FillRectangle(Canvas, MakeRectangle(X, Area.Top, 1, RectangleHeight(Area)), GridColor);
  end;
  for Index := 0 to High(Labelled) do
  begin
    X := Round(XOfFrequency(Labelled[Index]));
    Caption := FrequencyText(Labelled[Index]);
    DrawTextInBox(Canvas, Face, Caption, MakeRectangle(X - Scaled(30), Area.Bottom + Scaled(1), Scaled(60),
      Scaled(BottomLabels)), AlignTextCenter, LabelColor);
  end;
  for Index := 0 to High(Gains) do
  begin
    Y := Round(YOfGain(Gains[Index]));
    if Gains[Index] = 0 then
      FillRectangle(Canvas, MakeRectangle(Area.Left, Y, RectangleWidth(Area), 1), ZeroColor)
    else
      FillRectangle(Canvas, MakeRectangle(Area.Left, Y, RectangleWidth(Area), 1), GridColor);
    Caption := NumberText(Gains[Index], 0);
    if Gains[Index] > 0 then
      Caption := '+' + Caption;
    DrawTextInBox(Canvas, Face, Caption, MakeRectangle(0, Y - Scaled(8), Scaled(LeftLabels) - Scaled(4), Scaled(16)),
      AlignTextRight, LabelColor);
  end;
end;

procedure TEqualizerGraph.PaintCurve(var Canvas: TCanvas; const Area: TRectangle);
var
  Points: array of TPrecisePoint;
  Fill: array of TPrecisePoint;
  Count, Index: Integer;
  X, ZeroY: Double;
  Response: Double;
  CurveColor: TColor;
begin
  Count := RectangleWidth(Area) div 2 + 1;
  if Count < 2 then
    Exit;
  Points := nil;
  SetLength(Points, Count);
  for Index := 0 to Count - 1 do
  begin
    X := Area.Left + Index * RectangleWidth(Area) / (Count - 1);
    Response := EqualizerResponse(FSettings, FrequencyOfX(X));
    Points[Index].X := X;
    Points[Index].Y := YOfGain(Response);
  end;
  ZeroY := YOfGain(0);
  Fill := nil;
  SetLength(Fill, Count + 2);
  for Index := 0 to Count - 1 do
    Fill[Index] := Points[Index];
  Fill[Count].X := Points[Count - 1].X;
  Fill[Count].Y := ZeroY;
  Fill[Count + 1].X := Points[0].X;
  Fill[Count + 1].Y := ZeroY;
  if Enabled and FSettings.Enabled then
    CurveColor := Theme.Accent
  else
    CurveColor := Theme.DisabledText;
  FillSmoothPolygon(Canvas, Fill, WithAlpha(CurveColor, 48));
  DrawSmoothPolyline(Canvas, Points, Scaled(2), CurveColor);
end;

procedure TEqualizerGraph.PaintHandles(var Canvas: TCanvas);
var
  Index: Integer;
  Point: TPoint;
  Radius: LongInt;
  Box: TRectangle;
  Edge, Inside: TColor;
begin
  Radius := Scaled(HandleRadius);
  for Index := 0 to FSettings.BandCount - 1 do
  begin
    Point := HandlePoint(Index);
    Box := MakeRectangle(Point.X - Radius, Point.Y - Radius, 2 * Radius, 2 * Radius);
    if Enabled and FSettings.Enabled then
      Edge := Theme.Accent
    else
      Edge := Theme.DisabledText;
    if Index = FChosen then
      Inside := Edge
    else
      Inside := Theme.Field;
    FillSmoothEllipse(Canvas, Box, Inside);
    DrawSmoothEllipseOutline(Canvas, Box, Scaled(2), Edge);
    if (Index = FChosen) and Focused then
    begin
      Box := MakeRectangle(Point.X - Radius - Scaled(3), Point.Y - Radius - Scaled(3), 2 * Radius + Scaled(6),
        2 * Radius + Scaled(6));
      DrawSmoothEllipseOutline(Canvas, Box, 1, Theme.FaceText);
    end;
  end;
end;

procedure TEqualizerGraph.Paint(var Canvas: TCanvas);
var
  Area, Field: TRectangle;
  Radius: LongInt;
begin
  Area := PlotArea;
  Radius := Scaled(Theme.ControlRadius);
  FillRectangle(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)), FaceColor);
  Field := MakeRectangle(Area.Left - Scaled(2), Area.Top - Scaled(2), RectangleWidth(Area) + Scaled(4),
    RectangleHeight(Area) + Scaled(4));
  FillSmoothRoundedRectangle(Canvas, Field, Radius, Theme.Field);
  PaintGrid(Canvas, Area);
  PaintCurve(Canvas, Area);
  PaintHandles(Canvas);
  if Theme.OutlinedLook then
    DrawSmoothRoundedRectangleOutline(Canvas, Field, Radius, 1, Theme.Outline)
  else
    DrawSmoothRoundedRectangleOutline(Canvas, Field, Radius, 1, Theme.Shadow);
end;

end.
