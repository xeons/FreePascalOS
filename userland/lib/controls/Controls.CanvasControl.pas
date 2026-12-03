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
  Canvas controls: a control whose content its program draws and runs
  entirely - a code editor, a grid, a tree a toolkit draws itself, a
  chart - with what the system gives such a control: scroll bars, a
  frame, the focus, a caret (TControl's), the pointer and the keys.

  Its content is its client area: inside the frame (Border: none, or a
  field's box that shows the focus as the edit boxes do) and the
  scroll bars shown. Painting erases it with the control's colour
  (OwnColor, or the window's face; ErasesBackground False leaves what
  was there, for content that covers all of it) and then calls
  PaintContent and OnPaintContent with a canvas whose origin is the
  content's top left and which is clipped to it (and to what needs
  painting). OnPaint still gets the whole control.

  Scrolling is the program's: it says what the content is like along
  each axis (SetScrollInfo: a range, a page and a position,
  Controls.ScrollInfo) and the bar shows it - when the content does not
  fit, or always, or never (ScrollBarShown) - and the user moving the
  bar is told (OnScroll, with what was done: a line, a page, the thumb
  tracked or let go, ScrollEnded) for the program to scroll its
  content and set the new position. The wheel scrolls the vertical bar
  (Shift or a sideways wheel the horizontal one) as a line action
  unless OnWheel handled it. ScrollContent moves the children by a
  distance in pixels (a toolkit scrolling a box of controls).

  It takes the focus when clicked (CanFocus); keys come through
  OnKeyDown, and those it does not take go to its parents as usual.
}
unit Controls.CanvasControl;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Windowing.Messages,
  Controls.ScrollInfo,
  Controls.Base,
  Controls.ScrollBar;

type
  TCanvasBorder = (CanvasBorderNone, CanvasBorderField);
  { When a scroll bar shows: while the content does not fit, always
    (greyed while it fits), or never (the program scrolls by other
    means). }
  TScrollBarShown = (ScrollBarWhenNeeded, ScrollBarAlways, ScrollBarNever);

  TCanvasControl = class(TControl)
  private
    FBars: array[TScrollAxis] of TScrollBar;
    FCorner: TControl;
    FInfo: array[TScrollAxis] of TScrollInfo;
    FShown: array[TScrollAxis] of TScrollBarShown;
    FErasesBackground: Boolean;
    FBorder: TCanvasBorder;
    FUpdatingBars: Boolean;
    FOnPaintContent: TPaintEvent;
    procedure SetBorder(Value: TCanvasBorder);
    procedure SetErasesBackground(Value: Boolean);
    function GetScrollBarShown(Axis: TScrollAxis): TScrollBarShown;
    procedure SetScrollBarShown(Axis: TScrollAxis; Value: TScrollBarShown);
    function BarIsShown(Axis: TScrollAxis): Boolean;
    function BorderWidth: LongInt;
    function MakeBar(Axis: TScrollAxis): TScrollBar;
    procedure BarScrolled(Sender: TControl; Axis: TScrollAxis; Action: TScrollAction; Position: LongInt);
    procedure ShowInfoOnBar(Axis: TScrollAxis);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    { Draws the content (Canvas: origin at its top left, clipped to it);
      the default calls OnPaintContent. }
    procedure PaintContent(var Canvas: TCanvas); virtual;
    function ClientPixelArea: TRectangle; override;
    procedure PlaceChildren(const Area: TRectangle); override;
    function CountsInExtent(Child: TControl): Boolean; override;
    procedure Wheel(Steps: LongInt); override;
    procedure HorizontalWheel(Steps: LongInt); override;
    procedure FocusChanged; override;
  public
    constructor Create(AParent: TControl); override;
    { Its scroll bars' notifications are its own. }
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    function GetScrollInfo(Axis: TScrollAxis; out Info: TScrollInfo): Boolean; override;
    function SetScrollInfo(Axis: TScrollAxis; const Info: TScrollInfo): Boolean; override;
    { Moves every child (but its scroll bars) DeltaX, DeltaY pixels and
      paints the content again. }
    procedure ScrollContent(DeltaX, DeltaY: LongInt);
    property Border: TCanvasBorder read FBorder write SetBorder;
    { Whether the content is filled with the control's colour before it
      is painted (True unless set). }
    property ErasesBackground: Boolean read FErasesBackground write SetErasesBackground;
    property ScrollBarShown[Axis: TScrollAxis]: TScrollBarShown read GetScrollBarShown write SetScrollBarShown;
    property OnPaintContent: TPaintEvent read FOnPaintContent write FOnPaintContent;
  end;

implementation

uses
  Drawing.Colors,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Abi.SystemCalls,
  Controls.Painting,
  Controls.OutlinedParts;

type
  { The square where the two bars meet. }
  TBarCorner = class(TControl)
  protected
    procedure Paint(var Canvas: TCanvas); override;
  end;

procedure TBarCorner.Paint(var Canvas: TCanvas);
begin
  FillRectangle(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)), Theme.Face);
end;

constructor TCanvasControl.Create(AParent: TControl);
var
  Axis: TScrollAxis;
begin
  inherited Create(AParent);
  CanFocus := True;
  FErasesBackground := True;
  for Axis := Low(TScrollAxis) to High(TScrollAxis) do
    FInfo[Axis] := MakeScrollInfo(0, 0, 0, 0);
end;

function TCanvasControl.MakeBar(Axis: TScrollAxis): TScrollBar;
begin
  if FBars[Axis] = nil then
  begin
    FBars[Axis] := TScrollBar.Create(Self);
    if Axis = AxisHorizontal then
      FBars[Axis].Kind := ScrollHorizontal;
    FBars[Axis].Visible := False;
    FBars[Axis].CanFocus := False;
    FBars[Axis].OnScroll := @BarScrolled;
  end;
  if FCorner = nil then
  begin
    FCorner := TBarCorner.Create(Self);
    FCorner.Visible := False;
  end;
  Result := FBars[Axis];
end;

function TCanvasControl.BorderWidth: LongInt;
begin
  if FBorder = CanvasBorderNone then
    Result := 0
  else if Theme.OutlinedLook then
    Result := FieldInset
  else
    Result := BevelWidth;
end;

function TCanvasControl.BarIsShown(Axis: TScrollAxis): Boolean;
begin
  case FShown[Axis] of
    ScrollBarAlways:
      Result := True;
    ScrollBarNever:
      Result := False;
  else
    Result := ScrollIsNeeded(FInfo[Axis]);
  end;
end;

function TCanvasControl.ClientPixelArea: TRectangle;
var
  Thickness: LongInt;
begin
  Result := inherited ClientPixelArea;
  Result := InflateRectangle(Result, -BorderWidth);
  Thickness := Scaled(Theme.ScrollBarWidth);
  if BarIsShown(AxisVertical) and ScrollBarOnLeft then
    Result.Left := Result.Left + Thickness
  else if BarIsShown(AxisVertical) then
    Result.Right := Result.Right - Thickness;
  if BarIsShown(AxisHorizontal) then
    Result.Bottom := Result.Bottom - Thickness;
  if Result.Right < Result.Left then
    Result.Right := Result.Left;
  if Result.Bottom < Result.Top then
    Result.Bottom := Result.Top;
end;

function TCanvasControl.CountsInExtent(Child: TControl): Boolean;
begin
  Result := (Child <> FBars[AxisVertical]) and (Child <> FBars[AxisHorizontal]) and (Child <> FCorner);
end;

{ The children where they go in the content; the scroll bars along its
  right and bottom edges, over everything. }
procedure TCanvasControl.PlaceChildren(const Area: TRectangle);
var
  Vertical: Boolean;
  Horizontal: Boolean;
  Thickness: LongInt;
begin
  inherited PlaceChildren(Area);
  Vertical := BarIsShown(AxisVertical);
  Horizontal := BarIsShown(AxisHorizontal);
  Thickness := Scaled(Theme.ScrollBarWidth);
  if FBars[AxisVertical] <> nil then
  begin
    if FBars[AxisVertical].Visible <> Vertical then
      FBars[AxisVertical].Visible := Vertical;
    if ScrollBarOnLeft then
      PlaceChild(FBars[AxisVertical], MakeRectangle(Area.Left - Thickness, Area.Top, Thickness, RectangleHeight(Area)))
    else
      PlaceChild(FBars[AxisVertical], MakeRectangle(Area.Right, Area.Top, Thickness, RectangleHeight(Area)));
    KeepChildOnTop(FBars[AxisVertical]);
  end;
  if FBars[AxisHorizontal] <> nil then
  begin
    if FBars[AxisHorizontal].Visible <> Horizontal then
      FBars[AxisHorizontal].Visible := Horizontal;
    PlaceChild(FBars[AxisHorizontal], MakeRectangle(Area.Left, Area.Bottom, RectangleWidth(Area), Thickness));
    KeepChildOnTop(FBars[AxisHorizontal]);
  end;
  if FCorner <> nil then
  begin
    if FCorner.Visible <> (Vertical and Horizontal) then
      FCorner.Visible := Vertical and Horizontal;
    PlaceChild(FCorner, MakeRectangle(Area.Right, Area.Bottom, Thickness, Thickness));
    KeepChildOnTop(FCorner);
  end;
end;

procedure TCanvasControl.ShowInfoOnBar(Axis: TScrollAxis);
var
  WasShown: Boolean;
begin
  WasShown := (FBars[Axis] <> nil) and FBars[Axis].Visible;
  if BarIsShown(Axis) or (FBars[Axis] <> nil) then
  begin
    MakeBar(Axis);
    FUpdatingBars := True;
    try
      FBars[Axis].SetScrollInfo(Axis, FInfo[Axis]);
    finally
      FUpdatingBars := False;
    end;
  end;
  if WasShown <> BarIsShown(Axis) then
    RequestLayout;
end;

function TCanvasControl.GetScrollInfo(Axis: TScrollAxis; out Info: TScrollInfo): Boolean;
begin
  Info := FInfo[Axis];
  if (FBars[Axis] <> nil) and (FBars[Axis].Position <> Info.Position) then
    Info.TrackPosition := FBars[Axis].Position;
  Result := True;
end;

function TCanvasControl.SetScrollInfo(Axis: TScrollAxis; const Info: TScrollInfo): Boolean;
begin
  FInfo[Axis] := MakeScrollInfo(Info.Minimum, Info.Maximum, Info.PageSize, Info.Position);
  ShowInfoOnBar(Axis);
  Result := True;
end;

function TCanvasControl.GetScrollBarShown(Axis: TScrollAxis): TScrollBarShown;
begin
  Result := FShown[Axis];
end;

procedure TCanvasControl.SetScrollBarShown(Axis: TScrollAxis; Value: TScrollBarShown);
begin
  if FShown[Axis] = Value then
    Exit;
  FShown[Axis] := Value;
  ShowInfoOnBar(Axis);
  RequestLayout;
  Invalidate;
end;

procedure TCanvasControl.BarScrolled(Sender: TControl; Axis: TScrollAxis; Action: TScrollAction; Position: LongInt);
begin
  if FUpdatingBars then
    Exit;
  if Action = ScrollThumbTrack then
    FInfo[Axis].TrackPosition := Position
  else
  begin
    FInfo[Axis].Position := Position;
    FInfo[Axis].TrackPosition := Position;
  end;
  UserScrolled(Axis, Action, Position);
end;

procedure TCanvasControl.ReceiveMessage(var Message: TPostedMessage);
begin
  if (Message.Code = MessageNotify) and ((TControl(Message.Parameter1) = FBars[AxisVertical]) or
     (TControl(Message.Parameter1) = FBars[AxisHorizontal])) then
    Exit;
  inherited ReceiveMessage(Message);
end;

{ The wheel moves a bar as its own wheel does (a line action each way),
  if there is a bar to move. }
procedure TCanvasControl.Wheel(Steps: LongInt);
var
  Axis: TScrollAxis;
begin
  Axis := AxisVertical;
  if ((HeldModifiers and ModifierShift) <> 0) or not ScrollIsNeeded(FInfo[AxisVertical]) then
    Axis := AxisHorizontal;
  if not ScrollIsNeeded(FInfo[Axis]) then
  begin
    inherited Wheel(Steps);
    Exit;
  end;
  MakeBar(Axis);
  FBars[Axis].HandleWheelAt(FBars[Axis].PixelBounds.Left, FBars[Axis].PixelBounds.Top, Steps, False, 0);
end;

procedure TCanvasControl.HorizontalWheel(Steps: LongInt);
begin
  if not ScrollIsNeeded(FInfo[AxisHorizontal]) then
  begin
    inherited HorizontalWheel(Steps);
    Exit;
  end;
  MakeBar(AxisHorizontal);
  { Positive is to the right: forward along the bar. }
  FBars[AxisHorizontal].HandleWheelAt(0, 0, -Steps, False, 0);
end;

procedure TCanvasControl.ScrollContent(DeltaX, DeltaY: LongInt);
var
  Index: LongInt;
  Child: TControl;
begin
  for Index := 0 to ChildCount - 1 do
  begin
    Child := Children[Index];
    if not CountsInExtent(Child) or (Child.Align <> AlignNone) then
      Continue;
    if Child.PixelPlaced then
      Child.PlaceAtPixels(Child.PlacedPixels.Left + DeltaX, Child.PlacedPixels.Top + DeltaY,
        RectangleWidth(Child.PlacedPixels), RectangleHeight(Child.PlacedPixels))
    else
      Child.SetBounds(Child.Bounds.Left + Unscaled(DeltaX), Child.Bounds.Top + Unscaled(DeltaY),
        RectangleWidth(Child.Bounds), RectangleHeight(Child.Bounds));
  end;
  Invalidate;
end;

procedure TCanvasControl.SetBorder(Value: TCanvasBorder);
begin
  if FBorder = Value then
    Exit;
  FBorder := Value;
  RequestLayout;
  Invalidate;
end;

procedure TCanvasControl.SetErasesBackground(Value: Boolean);
begin
  FErasesBackground := Value;
end;

procedure TCanvasControl.FocusChanged;
begin
  { A field's frame shows the focus. }
  inherited FocusChanged;
end;

procedure TCanvasControl.Paint(var Canvas: TCanvas);
var
  Whole: TRectangle;
  Content: TRectangle;
  Inner: TCanvas;
begin
  Whole := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  Content := ClientArea;
  if FBorder = CanvasBorderField then
    DrawFieldBox(Canvas, Whole, FieldColor, Focused, Enabled);
  if FErasesBackground then
  begin
    if FBorder = CanvasBorderField then
      FillRectangle(Canvas, Content, FieldColor)
    else if AlphaOf(FaceColor) <> 0 then
      FillRectangle(Canvas, Content, FaceColor);
  end;
  Inner := Canvas;
  NarrowCanvasClip(Inner, Content);
  if Inner.Clip.Count = 0 then
    Exit;
  SetCanvasOrigin(Inner, Canvas.OriginX + Content.Left, Canvas.OriginY + Content.Top);
  PaintContent(Inner);
end;

procedure TCanvasControl.PaintContent(var Canvas: TCanvas);
begin
  if Assigned(FOnPaintContent) then
    FOnPaintContent(Self, Canvas);
end;

end.
