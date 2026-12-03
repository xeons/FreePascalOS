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
  MDI: child windows inside a window's client area (a document window
  per open file, as some programs and toolkits have them).

  A TMdiArea is a control (usually filling its window's client area)
  whose TMdiChild children are windows of their own inside it: a frame
  with a title bar (their Text), minimize, maximize and close buttons,
  borders to drag to a new size, the title to drag them about. One is
  active (its title bar lit, ActiveChild, OnActiveChildChanged): the
  one clicked last, brought to the front. A child's controls go inside
  its frame (ContentPadding). Minimized, a child is only its title bar,
  lined up along the area's bottom (ArrangeIcons); maximized, it fills
  the area until restored (a double click on its title toggles it). The
  close button asks OnCloseRequested and frees the child unless it says
  no.

  The area arranges its children (Controls.MdiArrangement): tiled side
  by side or one under another (Tile), cascading (Cascade), the
  minimized ones along the bottom (ArrangeIcons); ActivateNext and
  ActivatePrevious go round them (Ctrl+F6, Ctrl+Shift+F6 too). Children
  are placed in pixels (TControl.PlaceAtPixels), as a toolkit places
  its forms.
}
unit Controls.MdiArea;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base;

type
  TMdiArea = class;
  TMdiChildState = (MdiNormal, MdiMinimized, MdiMaximized);
  TMdiCloseEvent = procedure(Sender: TControl; var CanClose: Boolean) of object;

  TMdiChild = class(TControl)
  private
    FState: TMdiChildState;
    FRestoreBounds: TRectangle;
    FDragKind: LongInt;
    FPressX: LongInt;
    FPressY: LongInt;
    FPressBounds: TRectangle;
    FPressedButton: LongInt;
    FOnCloseRequested: TMdiCloseEvent;
    function Area: TMdiArea;
    function TitleHeight: LongInt;
    function BorderWidth: LongInt;
    function ButtonBounds(Button: LongInt): TRectangle;
    function ButtonAt(X, Y: LongInt): LongInt;
    function EdgesAt(X, Y: LongInt): LongInt;
    procedure SetState(Value: TMdiChildState);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure DoubleClick(X, Y: LongInt; Button: LongWord); override;
    procedure TextChanged; override;
  public
    constructor Create(AParent: TControl); override;
    { Asks OnCloseRequested, and frees the child unless it says no. }
    procedure Close;
    procedure Minimize;
    procedure Maximize;
    procedure Restore;
    property State: TMdiChildState read FState write SetState;
    { Its place in the area while neither minimized nor maximized. }
    property RestoreBounds: TRectangle read FRestoreBounds;
    property OnCloseRequested: TMdiCloseEvent read FOnCloseRequested write FOnCloseRequested;
  end;

  TMdiArea = class(TControl)
  private
    FActiveChild: TMdiChild;
    FOnActiveChildChanged: TControlEvent;
    function AreaRectangle: TRectangle;
    procedure Place(Child: TMdiChild; const Where: TRectangle);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure Layout; override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
  public
    constructor Create(AParent: TControl); override;
    procedure ControlRemovedFromArea(Child: TMdiChild);
    { A new child window titled Caption at Bounds (pixels of the area;
      empty: cascaded after the others), made active. }
    function AddChild(const Caption: string; const Where: TRectangle): TMdiChild;
    function MdiChildCount: LongInt;
    function MdiChild(Index: LongInt): TMdiChild;
    procedure Activate(Child: TMdiChild);
    procedure ActivateNext;
    procedure ActivatePrevious;
    { Every child that is not minimized: in a grid, side by side first
      (Horizontal) or one under another. }
    procedure Tile(Horizontal: Boolean);
    procedure Cascade;
    { The minimized children along the bottom. }
    procedure ArrangeIcons;
    property ActiveChild: TMdiChild read FActiveChild;
    property OnActiveChildChanged: TControlEvent read FOnActiveChildChanged write FOnActiveChildChanged;
  end;

implementation

uses
  Abi.SystemCalls,
  Drawing.Colors,
  Windowing.Theme,
  Controls.LayoutRules,
  Windowing.Connection,
  Windowing.Protocol,
  Controls.Text,
  Controls.Keys,
  Controls.PartPainting,
  Controls.Painting,
  Controls.OutlinedParts,
  Controls.ControlLooks,
  Drawing.Bevels,
  Controls.MdiArrangement;

const
  { Logical units. }
  ChildBorder = 4;
  ChildTitle = 24;
  ChildButton = 20;
  MinimizedWidth = 180;
  MinimumChildWidth = 120;
  MinimumChildHeight = 60;
  { What a press on a child takes hold of. }
  DragNothing = 0;
  DragMove = 1;
  { (Sizing: a set of edges, these bits shifted.) }
  EdgeLeft = 2;
  EdgeTop = 4;
  EdgeRight = 8;
  EdgeBottom = 16;
  { The title buttons, right to left. }
  ButtonNone = -1;
  ButtonClose = 0;
  ButtonMaximize = 1;
  ButtonMinimize = 2;

{ How far each cascaded child is from the one before: a title bar. }
function TitleBarStep: LongInt;
begin
  Result := Scaled(ChildTitle + ChildBorder);
end;

{ --- TMdiChild ---------------------------------------------------------------- }

constructor TMdiChild.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := False;
  FPressedButton := ButtonNone;
  ContentPadding := MakeSpacing(ChildBorder, ChildBorder + ChildTitle, ChildBorder, ChildBorder);
end;

function TMdiChild.Area: TMdiArea;
begin
  if Parent is TMdiArea then
    Result := TMdiArea(Parent)
  else
    Result := nil;
end;

function TMdiChild.TitleHeight: LongInt;
begin
  Result := Scaled(ChildTitle);
end;

function TMdiChild.BorderWidth: LongInt;
begin
  Result := Scaled(ChildBorder);
end;

function TMdiChild.ButtonBounds(Button: LongInt): TRectangle;
var
  Size: LongInt;
begin
  Size := Scaled(ChildButton);
  Result := MakeRectangle(RectangleWidth(PixelBounds) - BorderWidth - (Button + 1) * (Size + Scaled(2)),
    BorderWidth + (TitleHeight - Size) div 2, Size, Size);
end;

function TMdiChild.ButtonAt(X, Y: LongInt): LongInt;
var
  Button: LongInt;
begin
  for Button := ButtonClose to ButtonMinimize do
    if RectangleContainsPoint(ButtonBounds(Button), X, Y) then
      Exit(Button);
  Result := ButtonNone;
end;

function TMdiChild.EdgesAt(X, Y: LongInt): LongInt;
var
  Grip: LongInt;
begin
  Result := 0;
  if FState <> MdiNormal then
    Exit;
  Grip := BorderWidth + Scaled(2);
  if X < Grip then
    Result := Result or EdgeLeft;
  if X >= RectangleWidth(PixelBounds) - Grip then
    Result := Result or EdgeRight;
  if Y < Grip then
    Result := Result or EdgeTop;
  if Y >= RectangleHeight(PixelBounds) - Grip then
    Result := Result or EdgeBottom;
end;

procedure TMdiChild.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Bar: TRectangle;
  Active: Boolean;
  TextColor: TColor;
  Button: LongInt;
  Glyph: TRectangle;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  Active := (Area <> nil) and (Area.ActiveChild = Self);
  FillRectangle(Canvas, Box, FaceColor);
  if Theme.OutlinedLook then
    DrawRectangleOutline(Canvas, Box, Theme.Outline)
  else
    DrawRaisedBevel(Canvas, Box);
  Bar := MakeRectangle(BorderWidth, BorderWidth, RectangleWidth(Box) - 2 * BorderWidth, TitleHeight);
  if Active then
  begin
    FillHorizontalGradient(Canvas, Bar, Theme.ActiveTitleStart, Theme.ActiveTitleEnd);
    TextColor := Theme.ActiveTitleText;
  end
  else
  begin
    FillHorizontalGradient(Canvas, Bar, Theme.InactiveTitleStart, Theme.InactiveTitleEnd);
    TextColor := Theme.InactiveTitleText;
  end;
  DrawTextInBox(Canvas, ControlBoldFace, Text, MakeRectangle(Bar.Left + Scaled(6), Bar.Top,
    ButtonBounds(ButtonMinimize).Left - Bar.Left - Scaled(8), TitleHeight), AlignTextLeft, TextColor);
  for Button := ButtonClose to ButtonMinimize do
  begin
    Glyph := ButtonBounds(Button);
    if Button = FPressedButton then
      FillRectangle(Canvas, Glyph, FadeColor(TextColor, 60));
    case Button of
      ButtonClose:
        DrawCrossGlyph(Canvas, Glyph, Scaled(8), TextColor);
      ButtonMaximize:
        if FState = MdiMaximized then
        begin
          DrawRectangleOutline(Canvas, MakeRectangle(Glyph.Left + Scaled(7), Glyph.Top + Scaled(5), Scaled(8), Scaled(8)),
            TextColor);
          DrawRectangleOutline(Canvas, MakeRectangle(Glyph.Left + Scaled(5), Glyph.Top + Scaled(7), Scaled(8), Scaled(8)),
            TextColor);
        end
        else
          DrawRectangleOutline(Canvas, InflateRectangle(Glyph, -Scaled(5)), TextColor);
    else
      FillRectangle(Canvas, MakeRectangle(Glyph.Left + Scaled(5), Glyph.Bottom - Scaled(7), RectangleWidth(Glyph) -
        Scaled(10), Scaled(2)), TextColor);
    end;
  end;
end;

procedure TMdiChild.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if Area <> nil then
    Area.Activate(Self);
  if Button <> ButtonLeft then
    Exit;
  FPressX := X + PixelBounds.Left;
  FPressY := Y + PixelBounds.Top;
  FPressBounds := PixelBounds;
  FPressedButton := ButtonAt(X, Y);
  FDragKind := DragNothing;
  if FPressedButton <> ButtonNone then
  begin
    Invalidate;
    Exit;
  end;
  FDragKind := EdgesAt(X, Y);
  if (FDragKind = 0) and (Y < BorderWidth + TitleHeight) and (FState <> MdiMaximized) then
    FDragKind := DragMove;
end;

procedure TMdiChild.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  DeltaX: LongInt;
  DeltaY: LongInt;
  Moved: TRectangle;
  AreaBox: TRectangle;
begin
  if (FDragKind = DragNothing) or (Area = nil) then
  begin
    { The pointer's shape over the borders shows they can be dragged. }
    case EdgesAt(X, Y) of
      EdgeLeft, EdgeRight: PointerShape := PointerResizeHorizontal;
      EdgeTop, EdgeBottom: PointerShape := PointerResizeVertical;
      EdgeLeft or EdgeTop, EdgeRight or EdgeBottom: PointerShape := PointerResizeDiagonalDown;
      EdgeRight or EdgeTop, EdgeLeft or EdgeBottom: PointerShape := PointerResizeDiagonalUp;
    else
      PointerShape := PointerArrow;
    end;
    Exit;
  end;
  DeltaX := X + PixelBounds.Left - FPressX;
  DeltaY := Y + PixelBounds.Top - FPressY;
  Moved := FPressBounds;
  if FDragKind = DragMove then
    Moved := OffsetRectangle(Moved, DeltaX, DeltaY)
  else
  begin
    if (FDragKind and EdgeLeft) <> 0 then
      Moved.Left := Moved.Left + DeltaX;
    if (FDragKind and EdgeRight) <> 0 then
      Moved.Right := Moved.Right + DeltaX;
    if (FDragKind and EdgeTop) <> 0 then
      Moved.Top := Moved.Top + DeltaY;
    if (FDragKind and EdgeBottom) <> 0 then
      Moved.Bottom := Moved.Bottom + DeltaY;
    if RectangleWidth(Moved) < Scaled(MinimumChildWidth) then
      if (FDragKind and EdgeLeft) <> 0 then
        Moved.Left := Moved.Right - Scaled(MinimumChildWidth)
      else
        Moved.Right := Moved.Left + Scaled(MinimumChildWidth);
    if RectangleHeight(Moved) < Scaled(MinimumChildHeight) then
      if (FDragKind and EdgeTop) <> 0 then
        Moved.Top := Moved.Bottom - Scaled(MinimumChildHeight)
      else
        Moved.Bottom := Moved.Top + Scaled(MinimumChildHeight);
  end;
  { Its title stays within the area, so it can always be taken again. }
  AreaBox := Area.PixelBounds;
  if Moved.Top < AreaBox.Top then
    Moved := OffsetRectangle(Moved, 0, AreaBox.Top - Moved.Top);
  if Moved.Top > AreaBox.Bottom - TitleHeight then
    Moved := OffsetRectangle(Moved, 0, AreaBox.Bottom - TitleHeight - Moved.Top);
  Area.Place(Self, OffsetRectangle(Moved, -AreaBox.Left, -AreaBox.Top));
  if FState = MdiNormal then
    FRestoreBounds := OffsetRectangle(Moved, -AreaBox.Left, -AreaBox.Top);
end;

procedure TMdiChild.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Pressed: LongInt;
begin
  FDragKind := DragNothing;
  Pressed := FPressedButton;
  FPressedButton := ButtonNone;
  if Pressed = ButtonNone then
    Exit;
  Invalidate;
  if ButtonAt(X, Y) <> Pressed then
    Exit;
  case Pressed of
    ButtonClose: Close;
    ButtonMaximize:
      if FState = MdiMaximized then
        Restore
      else
        Maximize;
    ButtonMinimize:
      if FState = MdiMinimized then
        Restore
      else
        Minimize;
  end;
end;

procedure TMdiChild.DoubleClick(X, Y: LongInt; Button: LongWord);
begin
  if (Button <> ButtonLeft) or (Y >= BorderWidth + TitleHeight) or (ButtonAt(X, Y) <> ButtonNone) then
    Exit;
  if FState = MdiNormal then
    Maximize
  else
    Restore;
end;

procedure TMdiChild.TextChanged;
begin
  inherited TextChanged;
  Invalidate;
end;

procedure TMdiChild.Close;
var
  CanClose: Boolean;
begin
  CanClose := True;
  if Assigned(FOnCloseRequested) then
    FOnCloseRequested(Self, CanClose);
  if not CanClose then
    Exit;
  if Area <> nil then
    Area.ControlRemovedFromArea(Self);
  Free;
end;

procedure TMdiChild.SetState(Value: TMdiChildState);
var
  Child: LongInt;
begin
  if FState = Value then
    Exit;
  if FState = MdiNormal then
    FRestoreBounds := OffsetRectangle(PixelBounds, -Parent.PixelBounds.Left, -Parent.PixelBounds.Top);
  FState := Value;
  { A minimized child shows nothing of its own controls. }
  for Child := 0 to ChildCount - 1 do
    Children[Child].Visible := Value <> MdiMinimized;
  if Area <> nil then
  begin
    case Value of
      MdiNormal: Area.Place(Self, FRestoreBounds);
      MdiMaximized: Area.Place(Self, Area.AreaRectangle);
    else
      Area.ArrangeIcons;
    end;
    Area.Invalidate;
  end;
end;

procedure TMdiChild.Minimize;
begin
  SetState(MdiMinimized);
end;

procedure TMdiChild.Maximize;
begin
  SetState(MdiMaximized);
end;

procedure TMdiChild.Restore;
begin
  SetState(MdiNormal);
end;

{ --- TMdiArea ------------------------------------------------------------------ }

constructor TMdiArea.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  StopsAtTab := False;
end;

function TMdiArea.AreaRectangle: TRectangle;
begin
  Result := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
end;

procedure TMdiArea.Place(Child: TMdiChild; const Where: TRectangle);
begin
  Child.PlaceAtPixels(Where.Left, Where.Top, RectangleWidth(Where), RectangleHeight(Where));
end;

procedure TMdiArea.Paint(var Canvas: TCanvas);
begin
  FillRectangle(Canvas, AreaRectangle, ResolveColor(OwnColor, MixColors(Theme.Face, Theme.Shadow, 80)));
end;

procedure TMdiArea.Layout;
var
  Index: LongInt;
begin
  { A maximized child follows the area's size. }
  for Index := 0 to MdiChildCount - 1 do
    if MdiChild(Index).State = MdiMaximized then
      Place(MdiChild(Index), AreaRectangle);
  inherited Layout;
end;

function TMdiArea.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := (Code = KeyF6) and ((Modifiers and ModifierControl) <> 0);
  if not Result then
    Exit;
  if (Modifiers and ModifierShift) <> 0 then
    ActivatePrevious
  else
    ActivateNext;
end;

function TMdiArea.MdiChildCount: LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to ChildCount - 1 do
    if Children[Index] is TMdiChild then
      Inc(Result);
end;

function TMdiArea.MdiChild(Index: LongInt): TMdiChild;
var
  Position: LongInt;
begin
  for Position := 0 to ChildCount - 1 do
    if Children[Position] is TMdiChild then
    begin
      if Index = 0 then
        Exit(TMdiChild(Children[Position]));
      Dec(Index);
    end;
  Result := nil;
end;

function TMdiArea.AddChild(const Caption: string; const Where: TRectangle): TMdiChild;
var
  Places: TMdiRectangles;
begin
  Result := TMdiChild.Create(Self);
  Result.Text := Caption;
  if RectangleIsEmpty(Where) then
  begin
    Places := CascadeRectangles(AreaRectangle, MdiChildCount, TitleBarStep, Scaled(MinimumChildWidth),
      Scaled(MinimumChildHeight));
    Place(Result, Places[High(Places)]);
    Result.FRestoreBounds := Places[High(Places)];
  end
  else
  begin
    Place(Result, Where);
    Result.FRestoreBounds := Where;
  end;
  Activate(Result);
end;

procedure TMdiArea.ControlRemovedFromArea(Child: TMdiChild);
begin
  if FActiveChild <> Child then
    Exit;
  FActiveChild := nil;
  { The topmost of the others is active now. }
  if MdiChildCount > 1 then
    if MdiChild(MdiChildCount - 1) <> Child then
      Activate(MdiChild(MdiChildCount - 1))
    else
      Activate(MdiChild(MdiChildCount - 2));
end;

procedure TMdiArea.Activate(Child: TMdiChild);
var
  Previous: TMdiChild;
begin
  if (Child = nil) or (Child.Parent <> Self) then
    Exit;
  Child.BringToFront;
  if Child = FActiveChild then
    Exit;
  Previous := FActiveChild;
  FActiveChild := Child;
  if Previous <> nil then
    Previous.Invalidate;
  Child.Invalidate;
  if Assigned(FOnActiveChildChanged) then
    FOnActiveChildChanged(Self);
end;

{ The children in the order they were made (the front one last). }
procedure TMdiArea.ActivateNext;
begin
  { The back one comes to the front. }
  if MdiChildCount > 1 then
    Activate(MdiChild(0));
end;

procedure TMdiArea.ActivatePrevious;
begin
  if (MdiChildCount > 1) and (FActiveChild <> nil) then
  begin
    { The active one goes to the back; the next becomes active. }
    FActiveChild.SendToBack;
    Activate(MdiChild(MdiChildCount - 1));
  end;
end;

procedure TMdiArea.Tile(Horizontal: Boolean);
var
  Shown: array of TMdiChild;
  Places: TMdiRectangles;
  Index: LongInt;
begin
  Shown := nil;
  for Index := 0 to MdiChildCount - 1 do
    if MdiChild(Index).State <> MdiMinimized then
    begin
      if MdiChild(Index).State = MdiMaximized then
        MdiChild(Index).FState := MdiNormal;
      Insert(MdiChild(Index), Shown, Length(Shown));
    end;
  Places := TileRectangles(AreaRectangle, Length(Shown), Horizontal);
  for Index := 0 to High(Shown) do
  begin
    Place(Shown[Index], Places[Index]);
    Shown[Index].FRestoreBounds := Places[Index];
  end;
  Invalidate;
end;

procedure TMdiArea.Cascade;
var
  Shown: array of TMdiChild;
  Places: TMdiRectangles;
  Index: LongInt;
begin
  Shown := nil;
  for Index := 0 to MdiChildCount - 1 do
    if MdiChild(Index).State <> MdiMinimized then
    begin
      if MdiChild(Index).State = MdiMaximized then
        MdiChild(Index).FState := MdiNormal;
      Insert(MdiChild(Index), Shown, Length(Shown));
    end;
  Places := CascadeRectangles(AreaRectangle, Length(Shown), TitleBarStep, Scaled(MinimumChildWidth),
    Scaled(MinimumChildHeight));
  for Index := 0 to High(Shown) do
  begin
    Place(Shown[Index], Places[Index]);
    Shown[Index].FRestoreBounds := Places[Index];
  end;
  Invalidate;
end;

procedure TMdiArea.ArrangeIcons;
var
  Minimized: array of TMdiChild;
  Places: TMdiRectangles;
  Index: LongInt;
begin
  Minimized := nil;
  for Index := 0 to MdiChildCount - 1 do
    if MdiChild(Index).State = MdiMinimized then
      Insert(MdiChild(Index), Minimized, Length(Minimized));
  Places := IconRectangles(AreaRectangle, Length(Minimized), Scaled(MinimizedWidth),
    Scaled(ChildTitle + 2 * ChildBorder));
  for Index := 0 to High(Minimized) do
    Place(Minimized[Index], Places[Index]);
  Invalidate;
end;

end.
