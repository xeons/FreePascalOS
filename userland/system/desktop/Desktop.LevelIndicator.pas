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
  The level shown for a moment when a key changes the volume or the
  brightness: a small card above the middle of the taskbar with what
  changed ("Volume", "Brightness"), the level as a bar and in percent,
  or "Muted"; or a state without a bar ("Airplane mode", "On"). Another
  change while it shows moves its bar and keeps it longer; it goes by
  itself (ShownMilliseconds) and never takes the keyboard. Its going is
  told (OnGone): what the keys changed is kept then, once.

  It says "level NAME N" (or "level NAME muted", "level NAME: STATE")
  as it shows.
}
unit Desktop.LevelIndicator;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base,
  Controls.Window;

type
  TLevelGoneEvent = procedure of object;

  TLevelIndicator = class(TControlWindow)
  private
    FCaption: string;
    FPercent: LongInt;
    FMuted: Boolean;
    FState: string;
    FOnGone: TLevelGoneEvent;
    procedure PaintLevel(Sender: TControl; var Canvas: TCanvas);
    procedure Place;
    procedure Reveal;
  protected
    procedure TimerFired(TimerId: LongWord); override;
  public
    constructor CreateIndicator(AOwner: TControlWindow);
    { Shows Caption at Percent (0-100), or muted. }
    procedure ShowLevel(const Caption: string; Percent: LongInt; Muted: Boolean);
    { Shows Caption with State in words, no bar. }
    procedure ShowState(const Caption, State: string);
    property OnGone: TLevelGoneEvent read FOnGone write FOnGone;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Drawing.Colors,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.OutlinedParts,
  Desktop.FlyoutPainting,
  Desktop.TaskbarPlace,
  Desktop.Report;

const
  { Logical units. }
  IndicatorWidth = 240;
  IndicatorHeight = 64;
  Padding = 12;
  LineHeight = 18;
  BarHeight = 8;
  GoneTimer = 1;
  ShownMilliseconds = 1500;

constructor TLevelIndicator.CreateIndicator(AOwner: TControlWindow);
begin
  inherited Create('Level', 0, 0, IndicatorWidth, IndicatorHeight,
    WindowTopmost or WindowNoActivate or WindowPopupShape, AOwner);
  Root.OnPaint := @PaintLevel;
end;

{ Above (or beside) the middle of the taskbar. }
procedure TLevelIndicator.Place;
var
  Anchor: TRectangle;
  Left: LongInt;
  Top: LongInt;
begin
  Anchor := MakeRectangle(TaskbarBounds.Left + (TaskbarBounds.Right - TaskbarBounds.Left) div 2,
    TaskbarBounds.Top + (TaskbarBounds.Bottom - TaskbarBounds.Top) div 2, 1, 1);
  PlaceNextToTaskbar(Anchor, IndicatorWidth, IndicatorHeight, Left, Top);
  MoveTo(Left, Top);
end;

procedure TLevelIndicator.ShowLevel(const Caption: string; Percent: LongInt; Muted: Boolean);
begin
  if Percent < 0 then
    Percent := 0;
  if Percent > 100 then
    Percent := 100;
  FCaption := Caption;
  FPercent := Percent;
  FMuted := Muted;
  FState := '';
  if Muted then
    Say('level ' + LowerCase(Caption) + ' muted')
  else
    Say(Format('level %s %d', [LowerCase(Caption), Percent]));
  Reveal;
end;

procedure TLevelIndicator.ShowState(const Caption, State: string);
begin
  FCaption := Caption;
  FState := State;
  Say('level ' + LowerCase(Caption) + ': ' + LowerCase(State));
  Reveal;
end;

procedure TLevelIndicator.Reveal;
begin
  if not Visible then
  begin
    Place;
    Show;
  end;
  Root.Invalidate;
  StopTimer(GoneTimer);
  StartTimer(GoneTimer, ShownMilliseconds);
end;

procedure TLevelIndicator.PaintLevel(Sender: TControl; var Canvas: TCanvas);
var
  Box: TRectangle;
  Bar: TRectangle;
  Filled: TRectangle;
  Face: TColor;
  TextColor: TColor;
  Value: string;
begin
  Box := MakeRectangle(0, 0, PixelWidth, PixelHeight);
  if Theme.OutlinedLook then
  begin
    Face := Theme.Menu;
    TextColor := Theme.MenuText;
  end
  else
  begin
    Face := Theme.Tooltip;
    TextColor := Theme.TooltipText;
  end;
  FillRectangle(Canvas, Box, Face);
  if not Theme.OutlinedLook then
    DrawRectangleOutline(Canvas, Box, TextColor);
  if FState <> '' then
    Value := FState
  else if FMuted then
    Value := 'Muted'
  else
    Value := IntToStr(FPercent) + '%';
  DrawTextInBox(Canvas, ControlBoldFace, FCaption, MakeRectangle(Scaled(Padding), Scaled(Padding),
    PixelWidth div 2, Scaled(LineHeight)), AlignTextLeft, TextColor);
  DrawTextInBox(Canvas, ControlFace, Value, MakeRectangle(PixelWidth div 2, Scaled(Padding),
    PixelWidth div 2 - Scaled(Padding), Scaled(LineHeight)), AlignTextRight, TextColor);
  if FState <> '' then
  begin
    DrawFlyoutOutline(Canvas, Box);
    Exit;
  end;
  Bar := MakeRectangle(Scaled(Padding), PixelHeight - Scaled(Padding) - Scaled(BarHeight),
    PixelWidth - 2 * Scaled(Padding), Scaled(BarHeight));
  FillRoundedBox(Canvas, Bar, Scaled(BarHeight) div 2, MixColors(Face, TextColor, 48));
  if not FMuted and (FPercent > 0) then
  begin
    Filled := Bar;
    Filled.Right := Bar.Left + (Bar.Right - Bar.Left) * FPercent div 100;
    FillRoundedBox(Canvas, Filled, Scaled(BarHeight) div 2, Theme.Accent);
  end;
  DrawFlyoutOutline(Canvas, Box);
end;

procedure TLevelIndicator.TimerFired(TimerId: LongWord);
begin
  if TimerId <> GoneTimer then
    Exit;
  StopTimer(GoneTimer);
  Hide;
  if Assigned(FOnGone) then
    FOnGone();
end;

end.
