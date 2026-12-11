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
  The Start menu's left column: the rows of one of its views
  (Desktop.StartRows) on the program pane, and along its bottom All
  Programs (or Back, in All Programs; nothing while searching).

  The row under the pointer or chosen with the keys is highlighted (one
  of them: the last to move wins). A program with a recent item list
  has an arrow at its right; pointing at the arrow, or resting on the
  row (when the options say so: HoverOpens), opens the list
  (OnRowRested). A click chooses a row (OnRowChosen; on the arrow,
  OnArrow True), a right click asks for its context menu (OnRowMenu).
  A pinned program dragged along the pinned rows moves there, another
  program dragged among them is pinned there (OnPinDropped), while
  dragging is allowed (AllowDragging). Folders in All Programs show
  their programs inline, one step in. Rows that do not fit scroll with
  the wheel and the keys, a thin bar showing where.
}
unit Desktop.StartProgramPane;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Desktop.StartRows;

type
  TStartPaneRowEvent = procedure(Index: LongInt; OnArrow: Boolean) of object;
  TStartPaneMenuEvent = procedure(Index: LongInt; X, Y: LongInt) of object;
  TStartPaneDropEvent = procedure(const Command: string; Place: LongInt) of object;
  TStartPaneEvent = procedure of object;

  TStartProgramPane = class(TControl)
  private
    FRows: TStartRows;
    FView: TStartPaneView;
    FHot: LongInt;
    FArrowHot: Boolean;
    FBottomHot: Boolean;
    FBottomHighlighted: Boolean;
    FScroll: LongInt;
    FLargeIcons: Boolean;
    FAllowDragging: Boolean;
    FPressed: LongInt;
    FPressX: LongInt;
    FPressY: LongInt;
    FDragging: Boolean;
    FDropPlace: LongInt;
    FLeaveClearsHot: Boolean;
    FOnRowChosen: TStartPaneRowEvent;
    FOnRowMenu: TStartPaneMenuEvent;
    FOnRowHot: TStartPaneRowEvent;
    FOnBottomChosen: TStartPaneEvent;
    FOnPinDropped: TStartPaneDropEvent;
    function RowHeight(Index: LongInt): LongInt;
    function ContentHeight: LongInt;
    function ListHeight: LongInt;
    function BottomBox: TRectangle;
    function ArrowBox(Index: LongInt): TRectangle;
    function RowAt(Y: LongInt): LongInt;
    function DropPlaceAt(Y: LongInt): LongInt;
    procedure SetHotRow(Index: LongInt; Arrow: Boolean);
    procedure ScrollBy(Pixels: LongInt);
    procedure PaintRow(var Canvas: TCanvas; Index: LongInt; const Box: TRectangle);
    procedure PaintBottom(var Canvas: TCanvas);
    procedure PaintScrollMark(var Canvas: TCanvas);
    procedure PaintDropMark(var Canvas: TCanvas);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerLeave; override;
    procedure Wheel(Steps: LongInt); override;
  public
    constructor Create(AParent: TControl); override;
    procedure ShowRows(const Rows: TStartRows; View: TStartPaneView);
    { The rows' top (pane pixels) and box, for the places said. }
    function RowBox(Index: LongInt): TRectangle;
    function BottomCenter: TRectangle;
    { The keys: the next choosable row Step away (wrapping), and the row
      chosen now (-1: none). }
    procedure StepHot(Step: LongInt);
    procedure ChooseRow(Index: LongInt);
    procedure ScrollIntoView(Index: LongInt);
    { The rows' height the programs need with N rows (for the menu's
      size). }
    function MeasureRows(const Rows: TStartRows): LongInt;
    function BottomHeight: LongInt;
    property Rows: TStartRows read FRows;
    property View: TStartPaneView read FView;
    property HotIndex: LongInt read FHot;
    property LargeIcons: Boolean read FLargeIcons write FLargeIcons;
    property AllowDragging: Boolean read FAllowDragging write FAllowDragging;
    { The pointer leaving takes the highlight away (not while a recent
      item list of the row shows). }
    property LeaveClearsHot: Boolean read FLeaveClearsHot write FLeaveClearsHot;
    { All Programs tinted while it holds a new program. }
    property BottomHighlighted: Boolean read FBottomHighlighted write FBottomHighlighted;
    property OnRowChosen: TStartPaneRowEvent read FOnRowChosen write FOnRowChosen;
    property OnRowMenu: TStartPaneMenuEvent read FOnRowMenu write FOnRowMenu;
    { The highlighted row changed (-1: none), by the pointer or the keys;
      OnArrow when the pointer is on its arrow. }
    property OnRowHot: TStartPaneRowEvent read FOnRowHot write FOnRowHot;
    property OnBottomChosen: TStartPaneEvent read FOnBottomChosen write FOnBottomChosen;
    property OnPinDropped: TStartPaneDropEvent read FOnPinDropped write FOnPinDropped;
  end;

implementation

uses
  Abi.SystemCalls,
  Font.Faces,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.IconTheme,
  Controls.OutlinedParts,
  Desktop.StartMenuLook;

const
  { Logical units. }
  LargeProgramHeight = 38;
  SmallProgramHeight = 26;
  TreeRowHeight = 24;
  ResultHeight = 24;
  HeadingHeight = 24;
  SeparatorHeight = 9;
  BottomRowHeight = 32;
  RowInset = 4;
  ArrowWidth = 24;
  DepthIndent = 18;
  DragDistance = 6;
  WheelStep = 3;

constructor TStartProgramPane.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FHot := -1;
  FPressed := -1;
  FDropPlace := -1;
  FLargeIcons := True;
  FAllowDragging := True;
end;

procedure TStartProgramPane.ShowRows(const Rows: TStartRows; View: TStartPaneView);
begin
  FRows := Rows;
  FView := View;
  FHot := -1;
  FArrowHot := False;
  FScroll := 0;
  FDragging := False;
  FPressed := -1;
  Invalidate;
end;

function TStartProgramPane.BottomHeight: LongInt;
begin
  if FView = PaneViewSearch then
    Result := 0
  else
    Result := Scaled(BottomRowHeight + 2 * RowInset);
end;

function RowHeightFor(Kind: TStartRowKind; View: TStartPaneView; Large: Boolean): LongInt;
begin
  case Kind of
    StartRowSeparator:
      Result := SeparatorHeight;
    StartRowHeading, StartRowMessage:
      Result := HeadingHeight;
    StartRowResult, StartRowSeeMore:
      Result := ResultHeight;
    StartRowFolder:
      Result := TreeRowHeight;
  else
    if View = PaneViewAllPrograms then
      Result := TreeRowHeight
    else if Large then
      Result := LargeProgramHeight
    else
      Result := SmallProgramHeight;
  end;
end;

function TStartProgramPane.RowHeight(Index: LongInt): LongInt;
begin
  Result := Scaled(RowHeightFor(FRows[Index].Kind, FView, FLargeIcons));
end;

{ In pixels, summed as ContentHeight sums them: each row scaled on its
  own, so a fractional display scale's rounding does not leave the list
  a few pixels short (and scrolling). }
function TStartProgramPane.MeasureRows(const Rows: TStartRows): LongInt;
var
  Index: LongInt;
begin
  Result := 2 * Scaled(RowInset);
  for Index := 0 to High(Rows) do
    Inc(Result, Scaled(RowHeightFor(Rows[Index].Kind, PaneViewPrograms, FLargeIcons)));
end;

function TStartProgramPane.ContentHeight: LongInt;
var
  Index: LongInt;
begin
  Result := 2 * Scaled(RowInset);
  for Index := 0 to High(FRows) do
    Inc(Result, RowHeight(Index));
end;

{ The height the rows have (all but the bottom row). }
function TStartProgramPane.ListHeight: LongInt;
begin
  Result := RectangleHeight(PixelBounds) - BottomHeight;
end;

function TStartProgramPane.RowBox(Index: LongInt): TRectangle;
var
  Row: LongInt;
  Top: LongInt;
begin
  Top := Scaled(RowInset) - FScroll;
  for Row := 0 to Index - 1 do
    Inc(Top, RowHeight(Row));
  Result := MakeRectangle(Scaled(RowInset), Top, RectangleWidth(PixelBounds) - 2 * Scaled(RowInset),
    RowHeight(Index));
end;

function TStartProgramPane.BottomBox: TRectangle;
begin
  Result := MakeRectangle(Scaled(RowInset), ListHeight + Scaled(RowInset), RectangleWidth(PixelBounds) -
    2 * Scaled(RowInset), Scaled(BottomRowHeight));
end;

function TStartProgramPane.BottomCenter: TRectangle;
begin
  Result := BottomBox;
end;

function TStartProgramPane.ArrowBox(Index: LongInt): TRectangle;
var
  Box: TRectangle;
begin
  Box := RowBox(Index);
  Result := MakeRectangle(Box.Right - Scaled(ArrowWidth), Box.Top, Scaled(ArrowWidth), RectangleHeight(Box));
end;

function TStartProgramPane.RowAt(Y: LongInt): LongInt;
var
  Index: LongInt;
  Box: TRectangle;
begin
  if (Y < 0) or (Y >= ListHeight) then
    Exit(-1);
  for Index := 0 to High(FRows) do
  begin
    Box := RowBox(Index);
    if (Y >= Box.Top) and (Y < Box.Bottom) then
    begin
      if IsChoosableRow(FRows[Index].Kind) then
        Exit(Index);
      Exit(-1);
    end;
  end;
  Result := -1;
end;

{ Where among the pinned rows a drop at Y goes (0 to their count), or
  -1 below them. }
function TStartProgramPane.DropPlaceAt(Y: LongInt): LongInt;
var
  Index: LongInt;
  Box: TRectangle;
  Pinned: LongInt;
begin
  Pinned := PinnedRowCount(FRows);
  for Index := 0 to Pinned - 1 do
  begin
    Box := RowBox(Index);
    if Y < (Box.Top + Box.Bottom) div 2 then
      Exit(Index);
  end;
  if Pinned = 0 then
  begin
    { Nothing pinned yet: the top of the list takes the first. }
    if (Length(FRows) > 0) and (Y < RowBox(0).Bottom) then
      Exit(0);
    Exit(-1);
  end;
  Box := RowBox(Pinned - 1);
  if Y < Box.Bottom + Scaled(SeparatorHeight) then
    Exit(Pinned);
  Result := -1;
end;

procedure TStartProgramPane.SetHotRow(Index: LongInt; Arrow: Boolean);
begin
  if (Index >= 0) and not (FRows[Index].HasList and (FRows[Index].Kind = StartRowProgram)) then
    Arrow := False;
  if (Index = FHot) and (Arrow = FArrowHot) then
    Exit;
  FHot := Index;
  FArrowHot := Arrow;
  Invalidate;
  if Assigned(FOnRowHot) then
    FOnRowHot(Index, Arrow);
end;

procedure TStartProgramPane.ScrollBy(Pixels: LongInt);
var
  Most: LongInt;
begin
  Most := ContentHeight - ListHeight;
  if Most < 0 then
    Most := 0;
  FScroll := FScroll + Pixels;
  if FScroll > Most then
    FScroll := Most;
  if FScroll < 0 then
    FScroll := 0;
  Invalidate;
end;

procedure TStartProgramPane.ScrollIntoView(Index: LongInt);
var
  Box: TRectangle;
begin
  if (Index < 0) or (Index > High(FRows)) then
    Exit;
  Box := RowBox(Index);
  if Box.Top < 0 then
    ScrollBy(Box.Top - Scaled(RowInset))
  else if Box.Bottom > ListHeight then
    ScrollBy(Box.Bottom - ListHeight + Scaled(RowInset));
end;

procedure TStartProgramPane.StepHot(Step: LongInt);
var
  Next: LongInt;
  Tried: LongInt;
begin
  if Length(FRows) = 0 then
    Exit;
  Next := FHot;
  if Next < 0 then
  begin
    if Step > 0 then
      Next := -1
    else
      Next := Length(FRows);
  end;
  for Tried := 1 to Length(FRows) do
  begin
    Next := Next + Step;
    if Next < 0 then
      Next := High(FRows)
    else if Next > High(FRows) then
      Next := 0;
    if IsChoosableRow(FRows[Next].Kind) then
    begin
      SetHotRow(Next, False);
      ScrollIntoView(Next);
      Exit;
    end;
  end;
end;

procedure TStartProgramPane.ChooseRow(Index: LongInt);
begin
  if (Index >= 0) and (Index <= High(FRows)) and not IsChoosableRow(FRows[Index].Kind) then
    Index := -1;
  SetHotRow(Index, False);
  if Index >= 0 then
    ScrollIntoView(Index);
end;

{ --- Painting --------------------------------------------------------------------- }

procedure DrawRowIcon(var Canvas: TCanvas; const Row: TStartRow; const Box: TRectangle);
begin
  if (Row.IconName <> '') and DrawThemeIcon(Canvas, Row.IconName, Box) then
    Exit;
  if Row.FallbackIcon <> '' then
    DrawThemeIcon(Canvas, Row.FallbackIcon, Box);
end;

type
  TChevronDirection = (ChevronRight, ChevronLeft);

{ A small triangle pointing right or left, centred in Box. }
procedure DrawChevron(var Canvas: TCanvas; const Box: TRectangle; Direction: TChevronDirection; Color: TColor);
var
  Size: LongInt;
  Step: LongInt;
  X: LongInt;
  Y: LongInt;
begin
  Size := Scaled(4);
  X := (Box.Left + Box.Right) div 2;
  Y := (Box.Top + Box.Bottom) div 2;
  for Step := 0 to Size - 1 do
    if Direction = ChevronRight then
      FillRectangle(Canvas, MakeRectangle(X - Size div 2 + Step, Y - Size + Step + 1, 1, 2 * (Size - Step) - 1),
        Color)
    else
      FillRectangle(Canvas, MakeRectangle(X + Size div 2 - Step, Y - Size + Step + 1, 1, 2 * (Size - Step) - 1),
        Color);
end;

procedure TStartProgramPane.PaintRow(var Canvas: TCanvas; Index: LongInt; const Box: TRectangle);
var
  Row: TStartRow;
  TextColor: TColor;
  IconSide: LongInt;
  IconBox: TRectangle;
  TextBox: TRectangle;
  Indent: LongInt;
  Face: PFontFace;
  Arrow: TRectangle;
begin
  Row := FRows[Index];
  case Row.Kind of
    StartRowSeparator:
      begin
        DrawPaneSeparator(Canvas, Box.Left + Scaled(6), Box.Right - Scaled(6), (Box.Top + Box.Bottom) div 2);
        Exit;
      end;
    StartRowHeading:
      begin
        DrawTextInBox(Canvas, ControlBoldFace, Row.Caption, MakeRectangle(Box.Left + Scaled(6), Box.Top,
          RectangleWidth(Box) - Scaled(12), RectangleHeight(Box)), AlignTextLeft, PaneQuietTextColor);
        DrawPaneSeparator(Canvas, Box.Left + Scaled(6) + TextWidth(ControlBoldFace, Row.Caption) + Scaled(8),
          Box.Right - Scaled(6), (Box.Top + Box.Bottom) div 2);
        Exit;
      end;
    StartRowMessage:
      begin
        DrawTextInBox(Canvas, ControlFace, Row.Caption, MakeRectangle(Box.Left + Scaled(10), Box.Top,
          RectangleWidth(Box) - Scaled(20), RectangleHeight(Box)), AlignTextLeft, PaneQuietTextColor);
        Exit;
      end;
  end;
  TextColor := PaneTextColor;
  if Row.Highlighted then
    PaintNewProgram(Canvas, Box);
  if Index = FHot then
    TextColor := PaintProgramHot(Canvas, Box);
  Indent := Scaled(6 + Row.Depth * DepthIndent);
  if (FView <> PaneViewAllPrograms) and (Row.Kind = StartRowProgram) and FLargeIcons then
    IconSide := Scaled(32)
  else
    IconSide := Scaled(16);
  IconBox := MakeRectangle(Box.Left + Indent, Box.Top + (RectangleHeight(Box) - IconSide) div 2, IconSide, IconSide);
  DrawRowIcon(Canvas, Row, IconBox);
  TextBox := MakeRectangle(IconBox.Right + Scaled(8), Box.Top, Box.Right - IconBox.Right - Scaled(8), RectangleHeight(Box));
  if Row.HasList then
    TextBox.Right := TextBox.Right - Scaled(ArrowWidth);
  Face := ControlFace;
  if (Row.Kind = StartRowSeeMore) then
    Face := ControlBoldFace;
  DrawTextInBox(Canvas, Face, Row.Caption, TextBox, AlignTextLeft, TextColor);
  if Row.HasList and (Row.Kind = StartRowProgram) then
  begin
    Arrow := ArrowBox(Index);
    if Index = FHot then
    begin
      { The split between the row and its arrow. }
      FillRectangle(Canvas, MakeRectangle(Arrow.Left, Arrow.Top + Scaled(4), OutlineWidth,
        RectangleHeight(Arrow) - Scaled(8)), WithAlpha(TextColor, 70));
      if FArrowHot then
        FillRoundedBox(Canvas, InflateRectangle(Arrow, -Scaled(2)), ControlRadius, WithAlpha(TextColor, 36));
    end;
    DrawChevron(Canvas, Arrow, ChevronRight, TextColor);
  end;
end;

procedure TStartProgramPane.PaintBottom(var Canvas: TCanvas);
var
  Box: TRectangle;
  TextColor: TColor;
  Mark: TRectangle;
  Caption: string;
begin
  if FView = PaneViewSearch then
    Exit;
  Box := BottomBox;
  DrawPaneSeparator(Canvas, Box.Left + Scaled(6), Box.Right - Scaled(6), Box.Top - Scaled(RowInset) div 2);
  TextColor := PaneTextColor;
  if FBottomHighlighted and (FView = PaneViewPrograms) then
    PaintNewProgram(Canvas, Box);
  if FBottomHot then
    TextColor := PaintProgramHot(Canvas, Box);
  Mark := MakeRectangle(Box.Left + Scaled(8), Box.Top, Scaled(16), RectangleHeight(Box));
  if FView = PaneViewAllPrograms then
  begin
    Caption := 'Back';
    DrawChevron(Canvas, Mark, ChevronLeft, TextColor);
  end
  else
  begin
    Caption := 'All Programs';
    DrawChevron(Canvas, Mark, ChevronRight, TextColor);
  end;
  DrawTextInBox(Canvas, ControlBoldFace, Caption, MakeRectangle(Mark.Right + Scaled(8), Box.Top,
    RectangleWidth(Box) - Scaled(40), RectangleHeight(Box)), AlignTextLeft, TextColor);
end;

procedure TStartProgramPane.PaintScrollMark(var Canvas: TCanvas);
var
  Content: LongInt;
  Shown: LongInt;
  Thumb: LongInt;
  Top: LongInt;
begin
  Content := ContentHeight;
  Shown := ListHeight;
  if (Content <= Shown) or (Shown <= 0) then
    Exit;
  Thumb := Shown * Shown div Content;
  if Thumb < Scaled(16) then
    Thumb := Scaled(16);
  Top := FScroll * (Shown - Thumb) div (Content - Shown);
  FillRoundedBox(Canvas, MakeRectangle(RectangleWidth(PixelBounds) - Scaled(4), Top + Scaled(2), Scaled(3),
    Thumb - Scaled(4)), Scaled(1), WithAlpha(PaneTextColor, 90));
end;

procedure TStartProgramPane.PaintDropMark(var Canvas: TCanvas);
var
  Y: LongInt;
begin
  if not FDragging or (FDropPlace < 0) then
    Exit;
  if (FDropPlace < Length(FRows)) and (FDropPlace < PinnedRowCount(FRows)) then
    Y := RowBox(FDropPlace).Top
  else if PinnedRowCount(FRows) > 0 then
    Y := RowBox(PinnedRowCount(FRows) - 1).Bottom
  else
    Y := Scaled(RowInset);
  FillRectangle(Canvas, MakeRectangle(Scaled(RowInset + 4), Y - Scaled(1), RectangleWidth(PixelBounds) -
    2 * Scaled(RowInset + 4), Scaled(2)), Theme.Accent);
end;

procedure TStartProgramPane.Paint(var Canvas: TCanvas);
var
  Index: LongInt;
  Box: TRectangle;
  List: TCanvas;
begin
  PaintProgramPane(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)));
  List := Canvas;
  NarrowCanvasClip(List, MakeRectangle(0, Scaled(1), RectangleWidth(PixelBounds), ListHeight - Scaled(1)));
  for Index := 0 to High(FRows) do
  begin
    Box := RowBox(Index);
    if Box.Bottom < 0 then
      Continue;
    if Box.Top > ListHeight then
      Break;
    PaintRow(List, Index, Box);
  end;
  PaintScrollMark(List);
  PaintDropMark(List);
  PaintBottom(Canvas);
end;

{ --- The pointer ------------------------------------------------------------------ }

procedure TStartProgramPane.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  FPressed := -1;
  FDragging := False;
  if Button <> ButtonLeft then
    Exit;
  FPressed := RowAt(Y);
  FPressX := X;
  FPressY := Y;
end;

procedure TStartProgramPane.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Index: LongInt;
  BottomHot: Boolean;
  Place: LongInt;
begin
  if (FPressed >= 0) and FAllowDragging and (FView = PaneViewPrograms) and
     (FRows[FPressed].Kind = StartRowProgram) and ((Buttons and 1) <> 0) then
  begin
    if not FDragging and ((Abs(X - FPressX) > Scaled(DragDistance)) or (Abs(Y - FPressY) > Scaled(DragDistance))) then
      FDragging := True;
    if FDragging then
    begin
      Place := DropPlaceAt(Y);
      if Place <> FDropPlace then
      begin
        FDropPlace := Place;
        Invalidate;
      end;
      Exit;
    end;
  end;
  BottomHot := RectangleContainsPoint(BottomBox, X, Y) and (FView <> PaneViewSearch);
  if BottomHot <> FBottomHot then
  begin
    FBottomHot := BottomHot;
    Invalidate;
  end;
  Index := RowAt(Y);
  SetHotRow(Index, (Index >= 0) and RectangleContainsPoint(ArrowBox(Index), X, Y));
end;

procedure TStartProgramPane.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Index: LongInt;
  Command: string;
begin
  if FDragging then
  begin
    FDragging := False;
    Command := FRows[FPressed].Command;
    FPressed := -1;
    Invalidate;
    if (FDropPlace >= 0) and Assigned(FOnPinDropped) then
      FOnPinDropped(Command, FDropPlace);
    FDropPlace := -1;
    Exit;
  end;
  FPressed := -1;
  if (FView <> PaneViewSearch) and RectangleContainsPoint(BottomBox, X, Y) then
  begin
    if (Button = ButtonLeft) and Assigned(FOnBottomChosen) then
      FOnBottomChosen();
    Exit;
  end;
  Index := RowAt(Y);
  if Index < 0 then
    Exit;
  if Button = ButtonRight then
  begin
    SetHotRow(Index, False);
    if Assigned(FOnRowMenu) then
      FOnRowMenu(Index, X, Y);
    Exit;
  end;
  if (Button = ButtonLeft) and Assigned(FOnRowChosen) then
    FOnRowChosen(Index, RectangleContainsPoint(ArrowBox(Index), X, Y) and FRows[Index].HasList);
end;

procedure TStartProgramPane.PointerLeave;
begin
  if FBottomHot then
  begin
    FBottomHot := False;
    Invalidate;
  end;
  { The row stays highlighted while its recent item list shows (the
    pointer went over to it), and in the search (the top hit). }
  if not FDragging and FLeaveClearsHot and (FView <> PaneViewSearch) then
    SetHotRow(-1, False);
end;

procedure TStartProgramPane.Wheel(Steps: LongInt);
begin
  ScrollBy(-Steps * WheelStep * Scaled(TreeRowHeight));
end;

end.
