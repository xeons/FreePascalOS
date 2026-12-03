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
  Progress bars: how far along something is, as blocks filling a sunken
  well from the left (each block a gradient in the theme's colours). A
  marquee (Marquee) says only that something is going on: diagonal
  stripes that move along the well, on a timer of its own.
}
unit Controls.ProgressBar;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Drawing.Rectangles,
  Controls.Base,
  Controls.OrientedPainting,
  Controls.Timers;

type
  TProgressBar = class(TControl)
  private
    FMinimum: LongInt;
    FMaximum: LongInt;
    FPosition: LongInt;
    FMarquee: Boolean;
    FMarqueeTimer: TTimer;
    { Pixels: how far the stripes have moved. }
    FMarqueeOffset: LongInt;
    procedure SetPosition(Value: LongInt);
    procedure SetMaximum(Value: LongInt);
    procedure SetMarquee(Value: Boolean);
    procedure MarqueeTicked(Sender: TTimer);
    procedure PaintBlocks(const Canvas: TCanvas; const Well: TRectangle);
    procedure PaintStripes(const Canvas: TCanvas; const Well: TRectangle);
    procedure PaintOutlined(var Canvas: TCanvas; const Box: TRectangle);
    procedure PaintAlong(var Canvas: TCanvas; Length, Breadth: LongInt);
  private
    FVertical: Boolean;
    FReversed: Boolean;
    FShowsText: Boolean;
    procedure SetVertical(Value: Boolean);
    procedure SetReversed(Value: Boolean);
    procedure SetShowsText(Value: Boolean);
  protected
    procedure Paint(var Canvas: TCanvas); override;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    function PreferredSize: TSize; override;
    property Minimum: LongInt read FMinimum write FMinimum;
    property Maximum: LongInt read FMaximum write SetMaximum;
    property Position: LongInt read FPosition write SetPosition;
    { Moving stripes instead of blocks (Position is not shown). }
    property Marquee: Boolean read FMarquee write SetMarquee;
    { Standing upright, filling from the bottom up (from the top down if
      Reversed too); Reversed alone fills from the right. }
    property Vertical: Boolean read FVertical write SetVertical;
    property Reversed: Boolean read FReversed write SetReversed;
    { The percentage written across it. }
    property ShowsText: Boolean read FShowsText write SetShowsText;
  end;

implementation

uses
  SysUtils,
  Controls.Text,
  Controls.ControlLooks,
  Drawing.Colors,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.LayoutRules,
  Controls.Painting,
  Controls.OutlinedParts;

const
  { Logical units. }
  DefaultProgressWidth = 150;
  ProgressHeight = 18;
  { Logical units: a block and the gap after it; the stripes' period
    and width. Milliseconds between the stripes' steps. }
  BlockWidth = 8;
  BlockGap = 2;
  StripePeriod = 16;
  StripeWidth = 8;
  MarqueeInterval = 40;

{ As wide as it is (or a default), a block high. }
function TProgressBar.PreferredSize: TSize;
var
  Width: LongInt;
begin
  Width := RectangleWidth(Bounds);
  if Width <= 0 then
    Width := DefaultProgressWidth;
  Result := MakeSize(Width, ProgressHeight);
  if FVertical then
  begin
    Width := RectangleHeight(Bounds);
    if Width <= 0 then
      Width := DefaultProgressWidth;
    Result := MakeSize(ProgressHeight, Width);
  end;
end;

constructor TProgressBar.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FMaximum := 100;
end;

procedure TProgressBar.SetPosition(Value: LongInt);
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

procedure TProgressBar.SetMaximum(Value: LongInt);
begin
  FMaximum := Value;
  SetPosition(FPosition);
  Invalidate;
end;

destructor TProgressBar.Destroy;
begin
  FMarqueeTimer.Free;
  inherited Destroy;
end;

procedure TProgressBar.SetMarquee(Value: Boolean);
begin
  if FMarquee = Value then
    Exit;
  FMarquee := Value;
  if FMarqueeTimer = nil then
  begin
    FMarqueeTimer := TTimer.Create(Self);
    FMarqueeTimer.Enabled := False;
    FMarqueeTimer.Interval := MarqueeInterval;
    FMarqueeTimer.OnTimer := @MarqueeTicked;
  end;
  if Value then
    FMarqueeTimer.Start
  else
    FMarqueeTimer.Stop;
  Invalidate;
end;

procedure TProgressBar.MarqueeTicked(Sender: TTimer);
begin
  FMarqueeOffset := (FMarqueeOffset + Scaled(1)) mod Scaled(StripePeriod);
  Invalidate;
end;

procedure TProgressBar.PaintBlocks(const Canvas: TCanvas; const Well: TRectangle);
var
  Filled: LongInt;
  Width: LongInt;
  X: LongInt;
begin
  if FMaximum <= FMinimum then
    Exit;
  Filled := Int64(RectangleWidth(Well)) * (FPosition - FMinimum) div (FMaximum - FMinimum);
  X := 0;
  while X < Filled do
  begin
    Width := Scaled(BlockWidth);
    if X + Width > Filled then
      Width := Filled - X;
    FillVerticalGradient(Canvas, MakeRectangle(Well.Left + X, Well.Top, Width, RectangleHeight(Well)),
      Theme.ProgressBlockLight, Theme.ProgressBlock);
    X := X + Width + Scaled(BlockGap);
  end;
end;

{ Stripes leaning right: on each row they start a pixel further left
  than on the row above, and all move right with the offset. }
procedure TProgressBar.PaintStripes(const Canvas: TCanvas; const Well: TRectangle);
var
  Clipped: TCanvas;
  Period: LongInt;
  Width: LongInt;
  Y: LongInt;
  Start: LongInt;
begin
  Clipped := Canvas;
  NarrowCanvasClip(Clipped, Well);
  FillRectangle(Clipped, Well, Theme.MarqueeBackground);
  Period := Scaled(StripePeriod);
  Width := Scaled(StripeWidth);
  if Period <= 0 then
    Exit;
  for Y := Well.Top to Well.Bottom - 1 do
  begin
    { The first start at or left of Well.Left - Period. }
    Start := (FMarqueeOffset - (Y - Well.Top)) mod Period;
    if Start < 0 then
      Start := Start + Period;
    Start := Well.Left - 2 * Period + Start;
    while Start < Well.Right do
    begin
      DrawHorizontalLine(Clipped, Start, Start + Width, Y, Theme.MarqueeStripe);
      Start := Start + Period;
    end;
  end;
end;

{ The outlined look: a rounded trough with an outline, filled from the
  left with a rounded bar in the accent's gradient; a marquee's stripes
  run in its straight middle over the accent's tint. }
procedure TProgressBar.PaintOutlined(var Canvas: TCanvas; const Box: TRectangle);
var
  Radius: LongInt;
  Well: TRectangle;
  Filled: LongInt;
  Inner: LongInt;
begin
  Radius := RectangleHeight(Box) div 2;
  if Radius > ControlRadius then
    Radius := ControlRadius;
  DrawOutlinedBox(Canvas, Box, Radius, Theme.ProgressTrough, Theme.Outline);
  Well := InflateRectangle(Box, -Scaled(2));
  Inner := Radius - Scaled(2);
  if Inner < 1 then
    Inner := 1;
  if FMarquee then
  begin
    FillRoundedBox(Canvas, Well, Inner, Theme.MarqueeBackground);
    PaintStripes(Canvas, MakeRectangle(Well.Left + Inner, Well.Top, RectangleWidth(Well) - 2 * Inner,
      RectangleHeight(Well)));
    Exit;
  end;
  if FMaximum <= FMinimum then
    Exit;
  Filled := Int64(RectangleWidth(Well)) * (FPosition - FMinimum) div (FMaximum - FMinimum);
  if Filled <= 0 then
    Exit;
  FillRoundedGradient(Canvas, MakeRectangle(Well.Left, Well.Top, Filled, RectangleHeight(Well)), Inner,
    Theme.AccentHot, Theme.Accent);
end;

procedure TProgressBar.SetVertical(Value: Boolean);
begin
  FVertical := Value;
  Invalidate;
  if AutoSize and (Parent <> nil) then
    Parent.RequestLayout;
end;

procedure TProgressBar.SetReversed(Value: Boolean);
begin
  FReversed := Value;
  Invalidate;
end;

procedure TProgressBar.SetShowsText(Value: Boolean);
begin
  FShowsText := Value;
  Invalidate;
end;

procedure TProgressBar.Paint(var Canvas: TCanvas);
var
  Percent: LongInt;
begin
  PaintOriented(Canvas, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds), FVertical, FVertical xor FReversed,
    @PaintAlong);
  if not FShowsText or FMarquee then
    Exit;
  Percent := 0;
  if FMaximum > FMinimum then
    Percent := Int64(FPosition - FMinimum) * 100 div (FMaximum - FMinimum);
  DrawStyledTextInBox(Canvas, ControlFace, OwnFont.Styles, IntToStr(Percent) + '%', MakeRectangle(0, 0,
    RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)), AlignTextCenter, FaceTextColor);
end;

procedure TProgressBar.PaintAlong(var Canvas: TCanvas; Length, Breadth: LongInt);
var
  Box: TRectangle;
  Well: TRectangle;
begin
  Box := MakeRectangle(0, 0, Length, Breadth);
  if Theme.OutlinedLook then
  begin
    PaintOutlined(Canvas, Box);
    Exit;
  end;
  FillRectangle(Canvas, Box, Theme.ProgressTrough);
  DrawSunkenEdge(Canvas, Box);
  Well := InflateRectangle(Box, -Scaled(2));
  if FMarquee then
    PaintStripes(Canvas, Well)
  else
    PaintBlocks(Canvas, Well);
end;

end.
