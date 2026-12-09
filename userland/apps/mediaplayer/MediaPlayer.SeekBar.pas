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
  The seek bar across the window under the video: the groove filled up
  to the playback position, with a knob there. Clicking puts playback
  where was clicked, dragging follows the pointer, and while the pointer
  rests over the bar a tooltip shows the time under it. Contour draws it
  as its sliders are drawn (an outlined groove, the accent, a ringed
  knob), the classic themes sunken with a raised thumb.
}
unit MediaPlayer.SeekBar;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base;

type
  TSeekEvent = procedure(Sender: TControl; Time: Int64; Final: Boolean) of object;

  TSeekBar = class(TControl)
  private
    FDuration: Int64;
    FPosition: Int64;
    FDragging: Boolean;
    FHoverX: LongInt;
    FOnSeek: TSeekEvent;
    procedure SetDuration(Value: Int64);
    procedure SetPosition(Value: Int64);
    function TrackLeft: LongInt;
    function TrackLength: LongInt;
    function TimeAt(X: LongInt): Int64;
    procedure ShowTimeAt(X: LongInt);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerLeave; override;
  public
    constructor Create(AParent: TControl); override;
    function PreferredSize: TSize; override;
    { Microseconds; below 0 or 0: not known (the bar is empty and does
      nothing). }
    property Duration: Int64 read FDuration write SetDuration;
    property Position: Int64 read FPosition write SetPosition;
    property Dragging: Boolean read FDragging;
    property OnSeek: TSeekEvent read FOnSeek write FOnSeek;
  end;

implementation

uses
  Drawing.Rectangles,
  Drawing.SmoothShapes,
  Windowing.Windows,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Painting,
  Controls.OutlinedParts,
  Controls.Tooltips,
  Media.TimeText,
  Media.SeekPositions;

const
  BarHeight = 20;
  KnobSize = 14;
  GrooveHeight = 6;

constructor TSeekBar.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FHoverX := -1;
  Align := AlignTop;
  SetBounds(0, 0, 200, BarHeight);
end;

function TSeekBar.PreferredSize: TSize;
begin
  Result.Width := 200;
  Result.Height := BarHeight;
end;

procedure TSeekBar.SetDuration(Value: Int64);
begin
  if Value = FDuration then
    Exit;
  FDuration := Value;
  Invalidate;
end;

procedure TSeekBar.SetPosition(Value: Int64);
begin
  if FDragging or (Value = FPosition) then
    Exit;
  { Repainted only when the knob moves a pixel or more. }
  if OffsetOfTime(Value, FDuration, TrackLength) <> OffsetOfTime(FPosition, FDuration, TrackLength) then
    Invalidate;
  FPosition := Value;
end;

function TSeekBar.TrackLeft: LongInt;
begin
  Result := Scaled(KnobSize div 2 + 4);
end;

function TSeekBar.TrackLength: LongInt;
begin
  Result := RectangleWidth(PixelBounds) - 2 * TrackLeft;
  if Result < 1 then
    Result := 1;
end;

function TSeekBar.TimeAt(X: LongInt): Int64;
begin
  Result := TimeAtOffset(X - TrackLeft, TrackLength, FDuration);
end;

procedure TSeekBar.Paint(var Canvas: TCanvas);
var
  Width, Height, Middle, Knob, KnobPixels: LongInt;
  Groove, KnobBox: TRectangle;
begin
  Width := RectangleWidth(PixelBounds);
  Height := RectangleHeight(PixelBounds);
  FillRectangle(Canvas, MakeRectangle(0, 0, Width, Height), Theme.Face);
  Middle := Height div 2;
  Groove := MakeRectangle(TrackLeft - Scaled(2), Middle - Scaled(GrooveHeight) div 2, TrackLength + Scaled(4),
    Scaled(GrooveHeight));
  Knob := TrackLeft + OffsetOfTime(FPosition, FDuration, TrackLength);
  KnobPixels := Scaled(KnobSize);
  KnobBox := MakeRectangle(Knob - KnobPixels div 2, Middle - KnobPixels div 2, KnobPixels, KnobPixels);
  if Theme.OutlinedLook then
  begin
    DrawOutlinedBox(Canvas, Groove, RectangleHeight(Groove) div 2 + 1, Theme.ScrollTrack, Theme.Outline);
    if FDuration > 0 then
    begin
      FillRoundedBox(Canvas, MakeRectangle(Groove.Left, Groove.Top, Knob - Groove.Left, RectangleHeight(Groove)),
        RectangleHeight(Groove) div 2 + 1, Theme.Accent);
      FillSmoothEllipse(Canvas, KnobBox, Theme.Accent);
      FillSmoothEllipse(Canvas, InflateRectangle(KnobBox, -Scaled(3)), Theme.Field);
    end;
    Exit;
  end;
  FillRectangle(Canvas, Groove, Theme.Field);
  if FDuration > 0 then
    FillRectangle(Canvas, MakeRectangle(Groove.Left, Groove.Top, Knob - Groove.Left, RectangleHeight(Groove)),
      Theme.Selection);
  DrawSunkenBevel(Canvas, Groove);
  if FDuration > 0 then
  begin
    KnobBox := MakeRectangle(Knob - Scaled(5), Middle - Scaled(8), Scaled(10), Scaled(16));
    FillRectangle(Canvas, KnobBox, Theme.Face);
    DrawRaisedBevel(Canvas, KnobBox);
  end;
end;

procedure TSeekBar.ShowTimeAt(X: LongInt);
var
  Window: TWindow;
  Point: TPoint;
begin
  if (FDuration <= 0) or (Host = nil) or not (Host.OwnerWindow is TWindow) then
    Exit;
  Window := TWindow(Host.OwnerWindow);
  Point := ControlToWindow(MakePoint(X, 0));
  ShowTooltipNear(Window, FormatPlaybackTime(TimeAt(X), TimesNeedHours(FDuration)),
    Window.ScreenLeft + Unscaled(Point.X), Window.ScreenTop + Unscaled(Point.Y) - 2,
    Window.ScreenTop + Unscaled(Point.Y + RectangleHeight(PixelBounds)) + 2);
end;

procedure TSeekBar.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if (Button <> 1) or (FDuration <= 0) then
    Exit;
  FDragging := True;
  FPosition := TimeAt(X);
  Invalidate;
  if Assigned(FOnSeek) then
    FOnSeek(Self, FPosition, False);
end;

procedure TSeekBar.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
  if X <> FHoverX then
  begin
    FHoverX := X;
    ShowTimeAt(X);
  end;
  if not FDragging then
    Exit;
  FPosition := TimeAt(X);
  Invalidate;
  if Assigned(FOnSeek) then
    FOnSeek(Self, FPosition, False);
end;

procedure TSeekBar.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if not FDragging then
    Exit;
  FDragging := False;
  FPosition := TimeAt(X);
  Invalidate;
  if Assigned(FOnSeek) then
    FOnSeek(Self, FPosition, True);
end;

procedure TSeekBar.PointerLeave;
begin
  FHoverX := -1;
  HideTooltip;
end;

end.
