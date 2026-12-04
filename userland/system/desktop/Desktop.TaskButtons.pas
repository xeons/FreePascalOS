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
  A taskbar button: a pinned program, a program's windows together, or
  one window (Desktop.TaskBand decides which). It shows the window's
  icon (Desktop.TaskIcons) or the program's picture, and a caption when
  there is room: the window's title, or the program's name for several.

  The active window's button is pressed in on a lighter face, its
  caption bold; a minimized window's caption is drawn in the shadow
  colour; one asking for attention flashes in the selection colour
  (the band's timer turns FlashOn); several windows show the edges of
  further buttons behind; the progress tints the button from the left
  and an overlay sits on the icon's corner when the program asks
  (Desktop.TaskButtonPainting). The pointer over it lightens it. In
  the outlined look the buttons are rounded and flat: a pinned program's
  shows only under the pointer, a running window's has a quiet outlined
  face, the active window's the accent's pale tint and a short accent
  bar, and one asking for attention glows amber.

  What the pointer does is passed on with the modifiers held: a click
  (let go over it), a middle click, a right click (let go: the release
  does not choose from the menu it opens), a drag along the band
  (OnDragMove, then OnDragEnd) and a drag up away from it (OnDragUp,
  which opens the program's menu), and the pointer coming and going
  (OnHover, for the thumbnails).
}
unit Desktop.TaskButtons;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Colors,
  Drawing.Canvas,
  Controls.Base,
  Controls.OutlinedParts;

type
  TTaskButtonLook = record
    Caption: string;
    Captioned: Boolean;
    { The window whose icon it shows (0: the program's picture). }
    IconWindowId: LongWord;
    IconVersion: LongWord;
    { DesktopPrograms' index of its program, or -1. }
    ProgramIndex: LongInt;
    WindowCount: LongInt;
    Active: Boolean;
    Minimized: Boolean;
    Attention: Boolean;
    ProgressState: LongWord;
    ProgressValue: LongInt;
    OverlayName: string;
    { The icon's size, logical units (Desktop.TaskbarMetrics). }
    IconSize: LongInt;
  end;

  TTaskButton = class;
  TTaskButtonEvent = procedure(Sender: TTaskButton; Modifiers: LongWord) of object;
  TTaskButtonPointEvent = procedure(Sender: TTaskButton; X, Y: LongInt; Modifiers: LongWord) of object;
  TTaskButtonHoverEvent = procedure(Sender: TTaskButton; Hovering: Boolean) of object;

  TTaskButton = class(TControl)
  private
    FLook: TTaskButtonLook;
    FGroup: LongInt;
    FWindow: LongInt;
    FHeld: Boolean;
    FHot: Boolean;
    FDragging: Boolean;
    FPressX: LongInt;
    FPressY: LongInt;
    FFlashOn: Boolean;
    FPhase: LongInt;
    FOnActivate: TTaskButtonEvent;
    FOnMiddleClick: TTaskButtonEvent;
    FOnContextMenu: TTaskButtonPointEvent;
    FOnDragMove: TTaskButtonPointEvent;
    FOnDragEnd: TTaskButtonPointEvent;
    FOnDragUp: TTaskButtonEvent;
    FOnHover: TTaskButtonHoverEvent;
    function Contains(X, Y: LongInt): Boolean;
    procedure SetFlashOn(Value: Boolean);
    procedure SetPhase(Value: LongInt);
    function OutlinedStackCount: LongInt;
    function PartState: TPartState;
    function PaintBevelledFace(var Canvas: TCanvas; const Box: TRectangle; out TextColor: TColor;
      out Face: TColor): TRectangle;
    function PaintOutlinedFace(var Canvas: TCanvas; const Box: TRectangle; out TextColor: TColor;
      out Face: TColor): TRectangle;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerEnter; override;
    procedure PointerLeave; override;
  public
    { Takes what it is to show; drawn again if that changed. }
    procedure ShowLook(const Look: TTaskButtonLook);
    { Where the icon is drawn (its pixels). }
    function IconBox: TRectangle;
    property Look: TTaskButtonLook read FLook;
    { Its group, and its window's place in the group (-1: the group). }
    property Group: LongInt read FGroup write FGroup;
    property Window: LongInt read FWindow write FWindow;
    property FlashOn: Boolean read FFlashOn write SetFlashOn;
    { The unknown-length progress band's place, 0 to 99. }
    property Phase: LongInt read FPhase write SetPhase;
    property Dragging: Boolean read FDragging;
    property OnActivate: TTaskButtonEvent read FOnActivate write FOnActivate;
    property OnMiddleClick: TTaskButtonEvent read FOnMiddleClick write FOnMiddleClick;
    { X, Y: where the right button was let go (its pixels). }
    property OnContextMenu: TTaskButtonPointEvent read FOnContextMenu write FOnContextMenu;
    { X, Y: the pointer, in the button's pixels. }
    property OnDragMove: TTaskButtonPointEvent read FOnDragMove write FOnDragMove;
    property OnDragEnd: TTaskButtonPointEvent read FOnDragEnd write FOnDragEnd;
    property OnDragUp: TTaskButtonEvent read FOnDragUp write FOnDragUp;
    property OnHover: TTaskButtonHoverEvent read FOnHover write FOnHover;
  end;

implementation

uses
  Abi.SystemCalls,
  Drawing.Bevels,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Controls.Text,
  Desktop.Programs,
  Desktop.ProgramPictures,
  Desktop.TaskIcons,
  Desktop.TaskButtonPainting,
  Desktop.SmallPictures;

const
  { Logical units. }
  DefaultIconSize = 16;
  Spacing = 4;
  { A large icon's room before it in a captioned button. }
  LargeSpacing = 8;
  { How far the pointer goes before a press becomes a drag. }
  DragDistance = 6;

function TTaskButton.Contains(X, Y: LongInt): Boolean;
begin
  Result := (X >= 0) and (Y >= 0) and (X < RectangleWidth(PixelBounds)) and (Y < RectangleHeight(PixelBounds));
end;

function SameLook(const First, Second: TTaskButtonLook): Boolean;
begin
  Result := (First.Caption = Second.Caption) and (First.Captioned = Second.Captioned) and
    (First.IconWindowId = Second.IconWindowId) and (First.IconVersion = Second.IconVersion) and
    (First.ProgramIndex = Second.ProgramIndex) and (First.WindowCount = Second.WindowCount) and
    (First.Active = Second.Active) and (First.Minimized = Second.Minimized) and
    (First.Attention = Second.Attention) and (First.ProgressState = Second.ProgressState) and
    (First.ProgressValue = Second.ProgressValue) and (First.OverlayName = Second.OverlayName) and
    (First.IconSize = Second.IconSize);
end;

procedure TTaskButton.ShowLook(const Look: TTaskButtonLook);
begin
  if SameLook(Look, FLook) then
    Exit;
  FLook := Look;
  Text := Look.Caption;
  Hint := Look.Caption;
  ShowHint := True;
  Invalidate;
end;

procedure TTaskButton.SetFlashOn(Value: Boolean);
begin
  if Value = FFlashOn then
    Exit;
  FFlashOn := Value;
  Invalidate;
end;

procedure TTaskButton.SetPhase(Value: LongInt);
begin
  if Value = FPhase then
    Exit;
  FPhase := Value;
  if FLook.ProgressState = TaskbarProgressIndeterminate then
    Invalidate;
end;

function TTaskButton.IconBox: TRectangle;
var
  Before: LongInt;
  Shift: LongInt;
  Side: LongInt;
  Height: LongInt;
begin
  { Pressed in, the bevelled look moves what it shows a pixel; the
    outlined look stays flat. }
  Shift := 0;
  if (FLook.Active or FHeld) and not Theme.OutlinedLook then
    Shift := 1;
  Side := FLook.IconSize;
  if Side <= 0 then
    Side := DefaultIconSize;
  Before := Spacing;
  if Side > DefaultIconSize then
    Before := LargeSpacing;
  Side := Scaled(Side);
  Height := RectangleHeight(PixelBounds);
  if FLook.Captioned then
    Result := MakeRectangle(Scaled(Before) + Shift, (Height - Side) div 2 + Shift, Side, Side)
  else
    Result := MakeRectangle((RectangleWidth(StackedFaceBox(MakeRectangle(0, 0, RectangleWidth(PixelBounds), Height),
      OutlinedStackCount)) - Side) div 2 + Shift, (Height - Side) div 2 + Shift, Side, Side);
end;

{ The windows the outlined look shows as cards behind the button (none
  in the bevelled look, whose edges are drawn inside it). }
function TTaskButton.OutlinedStackCount: LongInt;
begin
  if Theme.OutlinedLook then
    Result := FLook.WindowCount
  else
    Result := 1;
end;

function TTaskButton.PartState: TPartState;
begin
  if FHeld then
    Result := PartStatePressed
  else if FHot then
    Result := PartStateHot
  else
    Result := PartStateNormal;
end;

{ The bevelled look: a raised button, pressed in on a lighter face for
  the active window, the selection colour while flashing. }
function TTaskButton.PaintBevelledFace(var Canvas: TCanvas; const Box: TRectangle; out TextColor: TColor;
  out Face: TColor): TRectangle;
begin
  TextColor := Theme.TaskbarText;
  if FLook.Active or FHeld then
    Face := Theme.TaskButtonActiveFace
  else if FHot then
    Face := MixColors(Theme.TaskbarFace, Theme.Highlight, 96)
  else
    Face := Theme.TaskbarFace;
  if FLook.Attention and FFlashOn then
  begin
    Face := Theme.Selection;
    TextColor := Theme.SelectionText;
  end;
  FillRectangle(Canvas, Box, Face);
  { The progress behind what the button shows, inside its edge. }
  DrawProgress(Canvas, InflateRectangle(Box, -Scaled(2)), Face, FLook.ProgressState, FLook.ProgressValue, FPhase);
  if FLook.Active or FHeld then
    DrawBevel(Canvas, Box, SunkenThemeBevel)
  else
    DrawBevel(Canvas, Box, RaisedThemeBevel);
  DrawStackEdges(Canvas, Box, FLook.WindowCount);
  Result := Box;
end;

{ The outlined look: a pinned program's button is flat until the pointer
  comes; a running window's is outlined on the taskbar's face; the active
  window's is checked (the accent's pale tint) with a short accent bar
  under the icon; one asking for attention glows amber; further
  windows are cards behind it. }
function TTaskButton.PaintOutlinedFace(var Canvas: TCanvas; const Box: TRectangle; out TextColor: TColor;
  out Face: TColor): TRectangle;
var
  Running: Boolean;
  Bar: TRectangle;
  Icon: TRectangle;
  BarLength: LongInt;
  BarThickness: LongInt;
begin
  TextColor := Theme.TaskbarText;
  Result := StackedFaceBox(Box, FLook.WindowCount);
  Running := (FLook.WindowCount > 0) or (FLook.IconWindowId <> 0);
  { A running window's face is the taskbar's own, set off by its outline. }
  Face := Theme.TaskbarFace;
  if FLook.Attention and FFlashOn then
  begin
    Face := MixColors(Theme.TaskbarFace, AttentionAmber, 110);
    DrawStackCards(Canvas, Box, FLook.WindowCount, Face);
    DrawOutlinedBox(Canvas, Result, ControlRadius, Face, AttentionAmber);
  end
  else if FLook.Active then
  begin
    Face := Theme.AccentSoft;
    DrawStackCards(Canvas, Box, FLook.WindowCount, Face);
    DrawOutlinedFlatPart(Canvas, Result, PartState, True);
  end
  else if Running and (PartState = PartStateNormal) then
  begin
    DrawStackCards(Canvas, Box, FLook.WindowCount, Face);
    DrawOutlinedBox(Canvas, Result, ControlRadius, Face, MixColors(Theme.Separator, Theme.Outline, 96));
  end
  else
  begin
    if Running then
      DrawStackCards(Canvas, Box, FLook.WindowCount, Face);
    DrawOutlinedFlatPart(Canvas, Result, PartState, False);
    if PartState = PartStateHot then
      Face := Theme.ButtonHotTop;
  end;
  { The progress inside the outline. }
  DrawProgress(Canvas, InflateRectangle(Result, -2 * OutlineWidth), Face, FLook.ProgressState, FLook.ProgressValue,
    FPhase);
  if FLook.Active and (FLook.ProgressState = TaskbarProgressNone) then
  begin
    { Under the icon, clear of the caption. }
    Icon := IconBox;
    BarThickness := Scaled(2);
    BarLength := RectangleWidth(Icon) * 3 div 4;
    Bar := MakeRectangle((Icon.Left + Icon.Right - BarLength) div 2, Result.Bottom - OutlineWidth - BarThickness,
      BarLength, BarThickness);
    FillRoundedBox(Canvas, Bar, BarThickness div 2, Theme.Accent);
  end;
end;

procedure TTaskButton.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  FaceBox: TRectangle;
  Shift: LongInt;
  Mark: TRectangle;
  Caption: TRectangle;
  TextColor: TColor;
  Face: TColor;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  if Theme.OutlinedLook then
    FaceBox := PaintOutlinedFace(Canvas, Box, TextColor, Face)
  else
    FaceBox := PaintBevelledFace(Canvas, Box, TextColor, Face);
  Mark := IconBox;
  Shift := Mark.Top - (RectangleHeight(Box) - RectangleHeight(Mark)) div 2;
  if FLook.IconWindowId <> 0 then
  begin
    if not DrawTaskIcon(Canvas, FLook.IconWindowId, Mark) then
      DrawTaskWindowMark(Canvas, Mark);
  end
  else if (FLook.ProgramIndex >= 0) and (FLook.ProgramIndex < DesktopProgramCount) then
    DrawProgramPicture(Canvas, DesktopPrograms[FLook.ProgramIndex], Mark)
  else
    DrawTaskWindowMark(Canvas, Mark);
  DrawOverlay(Canvas, Mark, FLook.OverlayName);
  if FLook.Captioned then
  begin
    Caption := MakeRectangle(Mark.Right + Scaled(Spacing), Shift,
      FaceBox.Right - Mark.Right - 2 * Scaled(Spacing), RectangleHeight(Box));
    if FLook.Minimized and not (FLook.Attention and FFlashOn) then
    begin
      if Theme.OutlinedLook then
        TextColor := MixColors(Theme.TaskbarText, Face, 110)
      else
        TextColor := Theme.Shadow;
    end;
    if FLook.Active then
      DrawTextInBox(Canvas, ControlBoldFace, FLook.Caption, Caption, AlignTextLeft, TextColor)
    else
      DrawTextInBox(Canvas, ControlFace, FLook.Caption, Caption, AlignTextLeft, TextColor);
  end;
end;

procedure TTaskButton.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if Button <> ButtonLeft then
    Exit;
  FHeld := True;
  FDragging := False;
  FPressX := X;
  FPressY := Y;
  Invalidate;
end;

procedure TTaskButton.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Distance: LongInt;
begin
  if not FHeld then
    Exit;
  Distance := Scaled(DragDistance);
  if FDragging then
  begin
    if Assigned(FOnDragMove) then
      FOnDragMove(Self, X, Y, HeldModifiers);
    Exit;
  end;
  { Up, away from the band: the program's menu. }
  if (FPressY - Y > 2 * Distance) and (Abs(X - FPressX) < FPressY - Y) and (Y < 0) then
  begin
    FHeld := False;
    Invalidate;
    if Assigned(FOnDragUp) then
      FOnDragUp(Self, HeldModifiers);
    Exit;
  end;
  if (Abs(X - FPressX) > Distance) or (Abs(Y - FPressY) > Distance) then
  begin
    FDragging := True;
    if Assigned(FOnDragMove) then
      FOnDragMove(Self, X, Y, HeldModifiers);
  end;
end;

procedure TTaskButton.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if Button = ButtonRight then
  begin
    if Contains(X, Y) and Assigned(FOnContextMenu) then
      FOnContextMenu(Self, X, Y, HeldModifiers);
    Exit;
  end;
  if Button = ButtonMiddle then
  begin
    if Contains(X, Y) and Assigned(FOnMiddleClick) then
      FOnMiddleClick(Self, HeldModifiers);
    Exit;
  end;
  if (Button <> ButtonLeft) or not FHeld then
    Exit;
  FHeld := False;
  Invalidate;
  if FDragging then
  begin
    FDragging := False;
    if Assigned(FOnDragEnd) then
      FOnDragEnd(Self, X, Y, HeldModifiers);
    Exit;
  end;
  if Contains(X, Y) and Assigned(FOnActivate) then
    FOnActivate(Self, HeldModifiers);
end;

procedure TTaskButton.PointerEnter;
begin
  FHot := True;
  Invalidate;
  if Assigned(FOnHover) then
    FOnHover(Self, True);
end;

procedure TTaskButton.PointerLeave;
begin
  FHot := False;
  Invalidate;
  if Assigned(FOnHover) then
    FOnHover(Self, False);
end;

end.
