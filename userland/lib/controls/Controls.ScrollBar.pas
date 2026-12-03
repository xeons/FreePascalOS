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
  Scroll bars: a value between Minimum and Maximum - PageSize, shown as
  a thumb in a track between two arrow buttons.

  The arrows move by one step, a click in the track by a page, dragging
  the thumb anywhere in between; the wheel over it steps too. Each
  change is announced (OnChange, NotifyChanged). What the user did is
  told too, whether or not the position changed (OnScroll, with a
  Controls.ScrollInfo action: a line or a page either way, the thumb
  tracked, then let go, ScrollEnded once the button is let go); a
  change the program makes is not. GetScrollInfo and SetScrollInfo
  read and give its range, page and position.

  In the outlined look it is slim: a rounded rail, a rounded outlined
  thumb (tinted with the accent while dragged) and small chevrons for
  arrows, nothing drawn in its corners, so it sits inside a rounded
  field without covering its edge.
}
unit Controls.ScrollBar;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.ScrollInfo,
  Controls.Base;

type
  TScrollBarKind = (ScrollVertical, ScrollHorizontal);

  TScrollBar = class(TControl)
  private
    FKind: TScrollBarKind;
    FMinimum: LongInt;
    FMaximum: LongInt;
    FPageSize: LongInt;
    FPosition: LongInt;
    FStep: LongInt;
    FDragging: Boolean;
    FDragOffset: LongInt;
    { A press is moving it (an arrow, the track, the thumb). }
    FPressing: Boolean;
    FReportsToParent: Boolean;
    procedure Report(Action: TScrollAction);
    procedure SetPosition(Value: LongInt);
    procedure UserMove(Value: LongInt; Action: TScrollAction);
    function BarAxis: TScrollAxis;
    function Length: LongInt;
    function Breadth: LongInt;
    function ArrowLength: LongInt;
    function TrackLength: LongInt;
    function ThumbLength: LongInt;
    function ThumbStart: LongInt;
    { Along the bar, from the top (or left), in pixels. }
    function Along(X, Y: LongInt): LongInt;
    function SpanRectangle(Start, Size: LongInt): TRectangle;
    procedure DrawArrow(const Canvas: TCanvas; const Box: TRectangle; Backward: Boolean);
    procedure PaintOutlined(var Canvas: TCanvas);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure Wheel(Steps: LongInt); override;
  public
    constructor Create(AParent: TControl); override;
    procedure SetRange(Minimum, Maximum, PageSize: LongInt);
    { Any axis: its own range, page and position. }
    function GetScrollInfo(Axis: TScrollAxis; out Info: TScrollInfo): Boolean; override;
    function SetScrollInfo(Axis: TScrollAxis; const Info: TScrollInfo): Boolean; override;
    property Kind: TScrollBarKind read FKind write FKind;
    { The bar is part of its parent (a list's, a text view's): what the
      user does with it is told on the parent's OnScroll too. }
    property ReportsToParent: Boolean read FReportsToParent write FReportsToParent;
    property Minimum: LongInt read FMinimum;
    property Maximum: LongInt read FMaximum;
    property PageSize: LongInt read FPageSize;
    property Step: LongInt read FStep write FStep;
    property Position: LongInt read FPosition write SetPosition;
  end;

implementation

uses
  Abi.SystemCalls,
  Drawing.Colors,
  Drawing.Bevels,
  Drawing.Shapes,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Buttons,
  Controls.Painting,
  Controls.OutlinedParts,
  Controls.PartPainting;

constructor TScrollBar.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FMaximum := 100;
  FPageSize := 10;
  FStep := 1;
end;

procedure TScrollBar.SetRange(Minimum, Maximum, PageSize: LongInt);
begin
  FMinimum := Minimum;
  FMaximum := Maximum;
  if PageSize < 1 then
    PageSize := 1;
  FPageSize := PageSize;
  SetPosition(FPosition);
  Invalidate;
end;

procedure TScrollBar.SetPosition(Value: LongInt);
var
  Highest: LongInt;
begin
  Highest := FMaximum - FPageSize;
  if Value > Highest then
    Value := Highest;
  if Value < FMinimum then
    Value := FMinimum;
  if Value = FPosition then
    Exit;
  FPosition := Value;
  Invalidate;
  Changed;
end;

function TScrollBar.Length: LongInt;
begin
  if FKind = ScrollVertical then
    Result := RectangleHeight(PixelBounds)
  else
    Result := RectangleWidth(PixelBounds);
end;

function TScrollBar.Breadth: LongInt;
begin
  if FKind = ScrollVertical then
    Result := RectangleWidth(PixelBounds)
  else
    Result := RectangleHeight(PixelBounds);
end;

function TScrollBar.ArrowLength: LongInt;
begin
  Result := Breadth;
  if 2 * Result > Length then
    Result := Length div 2;
end;

function TScrollBar.TrackLength: LongInt;
begin
  Result := Length - 2 * ArrowLength;
end;

function TScrollBar.ThumbLength: LongInt;
var
  Range: LongInt;
begin
  Range := FMaximum - FMinimum;
  if Range <= 0 then
    Exit(TrackLength);
  Result := Int64(TrackLength) * FPageSize div Range;
  if Result < Scaled(8) then
    Result := Scaled(8);
  if Result > TrackLength then
    Result := TrackLength;
end;

function TScrollBar.ThumbStart: LongInt;
var
  Room: LongInt;
begin
  Room := FMaximum - FMinimum - FPageSize;
  Result := ArrowLength;
  if Room > 0 then
    Result := Result + Int64(TrackLength - ThumbLength) * (FPosition - FMinimum) div Room;
end;

function TScrollBar.Along(X, Y: LongInt): LongInt;
begin
  if FKind = ScrollVertical then
    Result := Y
  else
    Result := X;
end;

function TScrollBar.SpanRectangle(Start, Size: LongInt): TRectangle;
begin
  if FKind = ScrollVertical then
    Result := MakeRectangle(0, Start, Breadth, Size)
  else
    Result := MakeRectangle(Start, 0, Size, Breadth);
end;

procedure TScrollBar.DrawArrow(const Canvas: TCanvas; const Box: TRectangle; Backward: Boolean);
var
  Points: array[0..2] of TPoint;
  CentreX: LongInt;
  CentreY: LongInt;
  Size: LongInt;
begin
  DrawButtonFace(Canvas, Box, False, False);
  CentreX := Box.Left + RectangleWidth(Box) div 2;
  CentreY := Box.Top + RectangleHeight(Box) div 2;
  Size := RectangleWidth(Box) div 4;
  if FKind = ScrollVertical then
  begin
    if Backward then
    begin
      Points[0] := MakePoint(CentreX - Size, CentreY + Size div 2);
      Points[1] := MakePoint(CentreX + Size, CentreY + Size div 2);
      Points[2] := MakePoint(CentreX, CentreY - Size div 2 - 1);
    end
    else
    begin
      Points[0] := MakePoint(CentreX - Size, CentreY - Size div 2);
      Points[1] := MakePoint(CentreX + Size, CentreY - Size div 2);
      Points[2] := MakePoint(CentreX, CentreY + Size div 2 + 1);
    end;
  end
  else if Backward then
  begin
    Points[0] := MakePoint(CentreX + Size div 2, CentreY - Size);
    Points[1] := MakePoint(CentreX + Size div 2, CentreY + Size);
    Points[2] := MakePoint(CentreX - Size div 2 - 1, CentreY);
  end
  else
  begin
    Points[0] := MakePoint(CentreX - Size div 2, CentreY - Size);
    Points[1] := MakePoint(CentreX - Size div 2, CentreY + Size);
    Points[2] := MakePoint(CentreX + Size div 2 + 1, CentreY);
  end;
  FillPolygon(Canvas, Points, Theme.FaceText);
end;

procedure TScrollBar.PaintOutlined(var Canvas: TCanvas);
const
  Directions: array[TScrollBarKind, Boolean] of TArrowDirection = ((ArrowDown, ArrowUp), (ArrowRight, ArrowLeft));
var
  Margin: LongInt;
  Rail: TRectangle;
  Thumb: TRectangle;
  Arrow: LongInt;
  GlyphColor: TColor;
begin
  Margin := Scaled(2);
  Arrow := ArrowLength;
  GlyphColor := Theme.Outline;
  if not Enabled then
    GlyphColor := Theme.OutlineDisabled;
  { The rail along the track, between the arrows. }
  Rail := InflateRectangle(SpanRectangle(Arrow, TrackLength), -Margin);
  if FKind = ScrollVertical then
    Rail := MakeRectangle(Rail.Left, Rail.Top - Margin, RectangleWidth(Rail), RectangleHeight(Rail) + 2 * Margin)
  else
    Rail := MakeRectangle(Rail.Left - Margin, Rail.Top, RectangleWidth(Rail) + 2 * Margin, RectangleHeight(Rail));
  FillRoundedBox(Canvas, Rail, (Breadth - 2 * Margin) div 2, Theme.ScrollTrack);
  DrawChevronGlyph(Canvas, SpanRectangle(0, Arrow), Directions[FKind, True], Breadth div 3, GlyphColor);
  DrawChevronGlyph(Canvas, SpanRectangle(Length - Arrow, Arrow), Directions[FKind, False], Breadth div 3, GlyphColor);
  if not Enabled or (FMaximum - FMinimum <= FPageSize) then
    Exit;
  Thumb := InflateRectangle(SpanRectangle(ThumbStart, ThumbLength), -Margin);
  if FKind = ScrollVertical then
    Thumb := MakeRectangle(Thumb.Left, Thumb.Top - Margin, RectangleWidth(Thumb), RectangleHeight(Thumb) + 2 * Margin)
  else
    Thumb := MakeRectangle(Thumb.Left - Margin, Thumb.Top, RectangleWidth(Thumb) + 2 * Margin, RectangleHeight(Thumb));
  if FDragging then
    DrawOutlinedBox(Canvas, Thumb, (Breadth - 2 * Margin) div 2, Theme.AccentSoft, Theme.Accent)
  else
    DrawOutlinedBox(Canvas, Thumb, (Breadth - 2 * Margin) div 2, Theme.ButtonBottom, Theme.Outline);
end;

procedure TScrollBar.Paint(var Canvas: TCanvas);
begin
  if Theme.OutlinedLook then
  begin
    PaintOutlined(Canvas);
    Exit;
  end;
  { The track: lighter than the face. }
  FillRectangle(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)),
    Theme.ScrollTrack);
  DrawArrow(Canvas, SpanRectangle(0, ArrowLength), True);
  DrawArrow(Canvas, SpanRectangle(Length - ArrowLength, ArrowLength), False);
  if Enabled and (FMaximum - FMinimum > FPageSize) then
    DrawButtonFace(Canvas, SpanRectangle(ThumbStart, ThumbLength), False, False);
end;

procedure TScrollBar.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Point: LongInt;
begin
  if Button <> ButtonLeft then
    Exit;
  Point := Along(X, Y);
  FPressing := True;
  if Point < ArrowLength then
    UserMove(FPosition - FStep, ScrollLineBack)
  else if Point >= Length - ArrowLength then
    UserMove(FPosition + FStep, ScrollLineForward)
  else if Point < ThumbStart then
    UserMove(FPosition - FPageSize, ScrollPageBack)
  else if Point >= ThumbStart + ThumbLength then
    UserMove(FPosition + FPageSize, ScrollPageForward)
  else
  begin
    FDragging := True;
    FDragOffset := Point - ThumbStart;
    Invalidate;
  end;
end;

procedure TScrollBar.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Room: LongInt;
  Travel: LongInt;
begin
  if not FDragging then
    Exit;
  Travel := TrackLength - ThumbLength;
  Room := FMaximum - FMinimum - FPageSize;
  if Travel <= 0 then
    Exit;
  UserMove(FMinimum + Int64(Along(X, Y) - FDragOffset - ArrowLength) * Room div Travel, ScrollThumbTrack);
end;

procedure TScrollBar.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if FDragging then
  begin
    Invalidate;
    Report(ScrollThumbPosition);
  end;
  FDragging := False;
  if FPressing then
    Report(ScrollEnded);
  FPressing := False;
end;

procedure TScrollBar.Wheel(Steps: LongInt);
begin
  if Steps > 0 then
    UserMove(FPosition - Steps * 3 * FStep, ScrollLineBack)
  else
    UserMove(FPosition - Steps * 3 * FStep, ScrollLineForward);
end;

function TScrollBar.BarAxis: TScrollAxis;
begin
  if FKind = ScrollHorizontal then
    Result := AxisHorizontal
  else
    Result := AxisVertical;
end;

{ The user moved it: the position changes (if it can), and OnScroll
  hears what was done either way. }
procedure TScrollBar.UserMove(Value: LongInt; Action: TScrollAction);
begin
  Position := Value;
  Report(Action);
end;

procedure TScrollBar.Report(Action: TScrollAction);
begin
  UserScrolled(BarAxis, Action, FPosition);
  if FReportsToParent and (Parent <> nil) then
    Parent.HandleUserScrolled(BarAxis, Action, FPosition);
end;

function TScrollBar.GetScrollInfo(Axis: TScrollAxis; out Info: TScrollInfo): Boolean;
begin
  Info := MakeScrollInfo(FMinimum, FMaximum, FPageSize, FPosition);
  Result := True;
end;

function TScrollBar.SetScrollInfo(Axis: TScrollAxis; const Info: TScrollInfo): Boolean;
begin
  SetRange(Info.Minimum, Info.Maximum, Info.PageSize);
  Position := Info.Position;
  Result := True;
end;

end.
