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
  List boxes: a list of lines to choose one from.

  A sunken field with the items one under another, the chosen one
  highlighted, and a vertical scroll bar at the right when they do not
  all fit. The arrows, Page Up and Down, Home and End move the choice; a
  click chooses, a double click (or Enter) activates (OnActivate,
  NotifyActivated); the wheel scrolls. A new choice is announced
  (OnChange, NotifyChanged).

  For a toolkit's list box: several items chosen at once (MultiSelect:
  a click toggles one; with ExtendedSelect a click chooses one, Ctrl
  and a click toggle, Shift and a click or an arrow choose a range,
  Selected, SelectedCount, SelectRange, SelectAll, ClearSelection;
  ItemIndex is then the item with the focus), lines of a height of its
  own (FixedItemHeight), items the program draws (OnDrawItem, with
  whether each is chosen, focused, enabled), and each item's place
  (ItemRectangle). The choices are kept by place: a list whose items
  change count keeps them for the places still there.
}
unit Controls.ListBox;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Drawing.Rectangles,
  Drawing.Canvas,
  Windowing.Messages,
  Controls.Base,
  Controls.ScrollBar;

type
  TListBox = class;

  TListItemDrawState = (ItemDrawSelected, ItemDrawFocused, ItemDrawDisabled);
  TListItemDrawStates = set of TListItemDrawState;
  { Draws item Index in Row (Canvas: the list's, clipped to its items);
    State: chosen, focused, the list disabled. }
  TListDrawItemEvent = procedure(Sender: TListBox; var Canvas: TCanvas; Index: LongInt; const Row: TRectangle;
    State: TListItemDrawStates) of object;

  TListBox = class(TControl)
  private
    FItems: TStringList;
    FItemIndex: LongInt;
    FTopIndex: LongInt;
    FScrollBar: TScrollBar;
    FLastClickTime: QWord;
    FLastClickIndex: LongInt;
    FOnActivate: TControlEvent;
    FMultiSelect: Boolean;
    FExtendedSelect: Boolean;
    FChosen: array of Boolean;
    FAnchor: LongInt;
    FFixedItemHeight: LongInt;
    FOnDrawItem: TListDrawItemEvent;
    procedure SetMultiSelect(Value: Boolean);
    procedure SetFixedItemHeight(Value: LongInt);
    function GetSelected(Index: LongInt): Boolean;
    procedure SetSelected(Index: LongInt; Value: Boolean);
    function GetSelectedCount: LongInt;
    procedure KeepChoicesInStep;
    procedure ChooseOnly(Index: LongInt);
    procedure ChooseByPointer(Index: LongInt);
    procedure MoveFocusTo(Index: LongInt; Modifiers: LongWord);
    procedure ItemsChanged(Sender: TObject);
    procedure ScrollBarMoved;
    procedure SetItemIndex(Value: LongInt);
    procedure SetTopIndex(Value: LongInt);
    procedure UpdateScrollBar;
    procedure EnsureVisible(Index: LongInt);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure Wheel(Steps: LongInt); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure Layout; override;
    procedure Activate; virtual;
    { Draws item Index in Row (pixels, the full width of a line); the
      default draws its text after ItemIndent, highlighted when it is
      the choice, with the focus frame. }
    procedure PaintItem(var Canvas: TCanvas; Index: LongInt; const Row: TRectangle); virtual;
    { Pixels left free before each item's text (for a check box, say). }
    function ItemIndent: LongInt; virtual;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    { Its scroll bar's notifications are its own business; the rest go
      to OnNotify as usual. }
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    { The vertical bar's range (the lines), page and position; a new
      position given scrolls there (the range is the content's own). }
    function GetScrollInfo(Axis: TScrollAxis; out Info: TScrollInfo): Boolean; override;
    function SetScrollInfo(Axis: TScrollAxis; const Info: TScrollInfo): Boolean; override;
    { Pixels, and how many whole lines fit. }
    function ItemHeight: LongInt; virtual;
    function VisibleCount: LongInt;
    function ItemAt(Y: LongInt): LongInt;
    property Items: TStringList read FItems;
    { -1: none. }
    property ItemIndex: LongInt read FItemIndex write SetItemIndex;
    property TopIndex: LongInt read FTopIndex write SetTopIndex;
    property OnActivate: TControlEvent read FOnActivate write FOnActivate;
    { Item Index's line (this control's pixels, as scrolled now). }
    function ItemRectangle(Index: LongInt): TRectangle;
    { Chooses (or not) the items First to Last; clears every choice. }
    procedure SelectRange(First, Last: LongInt; Value: Boolean = True);
    procedure SelectAll;
    procedure ClearSelection;
    { Several items may be chosen (False unless set). }
    property MultiSelect: Boolean read FMultiSelect write SetMultiSelect;
    { With MultiSelect: clicks choose as file lists do (Ctrl and Shift). }
    property ExtendedSelect: Boolean read FExtendedSelect write FExtendedSelect;
    { Whether item Index is chosen (with MultiSelect; otherwise whether
      it is ItemIndex). }
    property Selected[Index: LongInt]: Boolean read GetSelected write SetSelected;
    property SelectedCount: LongInt read GetSelectedCount;
    { Logical units a line is high (0, the default: from the font). }
    property FixedItemHeight: LongInt read FFixedItemHeight write SetFixedItemHeight;
    { Set, the program draws every item instead of the list. }
    property OnDrawItem: TListDrawItemEvent read FOnDrawItem write FOnDrawItem;
  end;

const
  NotifyActivated = 3;
  DoubleClickMilliseconds = 500;

implementation

uses
  Controls.ControlLooks,
  Abi.SystemCalls,
  Sys.Time,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Controls.Keys,
  Controls.Text,
  Controls.Painting,
  Controls.OutlinedParts;

constructor TListBox.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FItems := TStringList.Create;
  FItems.OnChange := @ItemsChanged;
  FItemIndex := -1;
  FLastClickIndex := -1;
  FScrollBar := TScrollBar.Create(Self);
  FScrollBar.ReportsToParent := True;
  FScrollBar.Kind := ScrollVertical;
  FScrollBar.Visible := False;
end;

destructor TListBox.Destroy;
begin
  FItems.Free;
  inherited Destroy;
end;

function TListBox.ItemHeight: LongInt;
begin
  if FFixedItemHeight > 0 then
    Exit(Scaled(FFixedItemHeight));
  Result := TextHeight(ControlFace) + Scaled(2);
  if Result < 1 then
    Result := 1;
end;

function TListBox.VisibleCount: LongInt;
begin
  Result := (RectangleHeight(PixelBounds) - 2 * BevelWidth) div ItemHeight;
  if Result < 1 then
    Result := 1;
end;

function TListBox.ItemAt(Y: LongInt): LongInt;
begin
  Result := FTopIndex + (Y - BevelWidth) div ItemHeight;
  if (Y < BevelWidth) or (Result >= FItems.Count) then
    Result := -1;
end;

procedure TListBox.Layout;
var
  Width: LongInt;
begin
  Width := Scaled(Theme.ScrollBarWidth);
  { The scroll bar inside the bevel, along the right (the left with
    ScrollBarOnLeft; a right-to-left list mirrors its children, so the
    place given is the other one then). }
  if ScrollBarOnLeft xor RightToLeft then
    FScrollBar.AssignBounds(Unscaled(BevelWidth), Unscaled(BevelWidth), Unscaled(Width),
      Unscaled(RectangleHeight(PixelBounds) - 2 * BevelWidth))
  else
    FScrollBar.AssignBounds(Unscaled(RectangleWidth(PixelBounds) - BevelWidth - Width), Unscaled(BevelWidth),
      Unscaled(Width), Unscaled(RectangleHeight(PixelBounds) - 2 * BevelWidth));
  UpdateScrollBar;
  inherited Layout;
end;

procedure TListBox.UpdateScrollBar;
var
  Needed: Boolean;
begin
  Needed := FItems.Count > VisibleCount;
  FScrollBar.SetRange(0, FItems.Count, VisibleCount);
  FScrollBar.Position := FTopIndex;
  if FScrollBar.Visible <> Needed then
    FScrollBar.Visible := Needed;
end;

procedure TListBox.SetFixedItemHeight(Value: LongInt);
begin
  if Value < 0 then
    Value := 0;
  FFixedItemHeight := Value;
  RequestLayout;
  Invalidate;
end;

procedure TListBox.SetMultiSelect(Value: Boolean);
begin
  if FMultiSelect = Value then
    Exit;
  FMultiSelect := Value;
  ClearSelection;
  if Value and (FItemIndex >= 0) then
    SetSelected(FItemIndex, True);
end;

{ The choices as many as the items. }
procedure TListBox.KeepChoicesInStep;
begin
  if Length(FChosen) <> FItems.Count then
    SetLength(FChosen, FItems.Count);
end;

function TListBox.GetSelected(Index: LongInt): Boolean;
begin
  if not FMultiSelect then
    Exit(Index = FItemIndex);
  KeepChoicesInStep;
  Result := (Index >= 0) and (Index < Length(FChosen)) and FChosen[Index];
end;

procedure TListBox.SetSelected(Index: LongInt; Value: Boolean);
begin
  if not FMultiSelect then
  begin
    if Value then
      ItemIndex := Index
    else if Index = FItemIndex then
      ItemIndex := -1;
    Exit;
  end;
  KeepChoicesInStep;
  if (Index < 0) or (Index >= Length(FChosen)) or (FChosen[Index] = Value) then
    Exit;
  FChosen[Index] := Value;
  Invalidate;
  Changed;
end;

function TListBox.GetSelectedCount: LongInt;
var
  Index: LongInt;
begin
  if not FMultiSelect then
  begin
    if FItemIndex >= 0 then
      Exit(1);
    Exit(0);
  end;
  KeepChoicesInStep;
  Result := 0;
  for Index := 0 to High(FChosen) do
    if FChosen[Index] then
      Inc(Result);
end;

procedure TListBox.SelectRange(First, Last: LongInt; Value: Boolean);
var
  Index: LongInt;
  Swap: LongInt;
  Any: Boolean;
begin
  if not FMultiSelect then
  begin
    if Value then
      ItemIndex := Last;
    Exit;
  end;
  KeepChoicesInStep;
  if First > Last then
  begin
    Swap := First;
    First := Last;
    Last := Swap;
  end;
  if First < 0 then
    First := 0;
  if Last > High(FChosen) then
    Last := High(FChosen);
  Any := False;
  for Index := First to Last do
    if FChosen[Index] <> Value then
    begin
      FChosen[Index] := Value;
      Any := True;
    end;
  if not Any then
    Exit;
  Invalidate;
  Changed;
end;

procedure TListBox.SelectAll;
begin
  SelectRange(0, FItems.Count - 1, True);
end;

procedure TListBox.ClearSelection;
var
  Index: LongInt;
  Any: Boolean;
begin
  Any := False;
  for Index := 0 to High(FChosen) do
    if FChosen[Index] then
    begin
      FChosen[Index] := False;
      Any := True;
    end;
  if Any then
  begin
    Invalidate;
    Changed;
  end;
end;

{ Index alone chosen, the focus and the range's anchor on it. }
procedure TListBox.ChooseOnly(Index: LongInt);
var
  Position: LongInt;
begin
  KeepChoicesInStep;
  for Position := 0 to High(FChosen) do
    FChosen[Position] := Position = Index;
  FAnchor := Index;
  FItemIndex := -2;
  ItemIndex := Index;
  Invalidate;
end;

{ A click on item Index with the modifiers held now. }
procedure TListBox.ChooseByPointer(Index: LongInt);
var
  Modifiers: LongWord;
begin
  Modifiers := HeldModifiers;
  if not FExtendedSelect then
  begin
    ItemIndex := Index;
    SetSelected(Index, not GetSelected(Index));
    FAnchor := Index;
  end
  else if (Modifiers and ModifierShift) <> 0 then
  begin
    ClearSelection;
    SelectRange(FAnchor, Index, True);
    ItemIndex := Index;
  end
  else if (Modifiers and ModifierControl) <> 0 then
  begin
    ItemIndex := Index;
    SetSelected(Index, not GetSelected(Index));
    FAnchor := Index;
  end
  else
    ChooseOnly(Index);
end;

{ The arrows and their kin with several items chosen: the focus moves,
  and with ExtendedSelect the choice follows it (a range with Shift). }
procedure TListBox.MoveFocusTo(Index: LongInt; Modifiers: LongWord);
begin
  if Index >= FItems.Count then
    Index := FItems.Count - 1;
  if Index < 0 then
    Index := 0;
  if not FExtendedSelect then
  begin
    ItemIndex := Index;
    Exit;
  end;
  if (Modifiers and ModifierShift) <> 0 then
  begin
    ClearSelection;
    SelectRange(FAnchor, Index, True);
    ItemIndex := Index;
  end
  else
    ChooseOnly(Index);
end;

function TListBox.ItemRectangle(Index: LongInt): TRectangle;
var
  Left: LongInt;
  Right: LongInt;
begin
  Left := BevelWidth;
  Right := RectangleWidth(PixelBounds) - BevelWidth;
  if FScrollBar.Visible and ScrollBarOnLeft then
    Left := Left + RectangleWidth(FScrollBar.PixelBounds)
  else if FScrollBar.Visible then
    Right := Right - RectangleWidth(FScrollBar.PixelBounds);
  Result := MakeRectangle(Left, BevelWidth + (Index - FTopIndex) * ItemHeight, Right - Left, ItemHeight);
end;

procedure TListBox.ItemsChanged(Sender: TObject);
begin
  KeepChoicesInStep;
  if FItemIndex >= FItems.Count then
    FItemIndex := FItems.Count - 1;
  SetTopIndex(FTopIndex);
  UpdateScrollBar;
  Invalidate;
end;

procedure TListBox.ScrollBarMoved;
begin
  if FScrollBar.Position <> FTopIndex then
  begin
    FTopIndex := FScrollBar.Position;
    Invalidate;
  end;
end;

procedure TListBox.ReceiveMessage(var Message: TPostedMessage);
begin
  if (Message.Code = MessageNotify) and (TControl(Message.Parameter1) = FScrollBar) then
  begin
    if Message.Parameter2 = NotifyChanged then
      ScrollBarMoved;
    Exit;
  end;
  inherited ReceiveMessage(Message);
end;

function TListBox.GetScrollInfo(Axis: TScrollAxis; out Info: TScrollInfo): Boolean;
begin
  Result := (Axis = AxisVertical) and FScrollBar.GetScrollInfo(Axis, Info);
end;

function TListBox.SetScrollInfo(Axis: TScrollAxis; const Info: TScrollInfo): Boolean;
begin
  Result := Axis = AxisVertical;
  if Result then
    TopIndex := Info.Position;
end;

procedure TListBox.SetTopIndex(Value: LongInt);
begin
  if Value > FItems.Count - VisibleCount then
    Value := FItems.Count - VisibleCount;
  if Value < 0 then
    Value := 0;
  if Value = FTopIndex then
    Exit;
  FTopIndex := Value;
  FScrollBar.Position := Value;
  Invalidate;
end;

procedure TListBox.EnsureVisible(Index: LongInt);
begin
  if Index < FTopIndex then
    SetTopIndex(Index)
  else if Index >= FTopIndex + VisibleCount then
    SetTopIndex(Index - VisibleCount + 1);
end;

procedure TListBox.SetItemIndex(Value: LongInt);
begin
  if Value >= FItems.Count then
    Value := FItems.Count - 1;
  if Value < -1 then
    Value := -1;
  if Value = FItemIndex then
    Exit;
  FItemIndex := Value;
  if Value >= 0 then
    EnsureVisible(Value);
  Invalidate;
  Changed;
end;

procedure TListBox.Activate;
begin
  if Assigned(FOnActivate) then
    FOnActivate(Self);
  Notify(NotifyActivated);
end;

procedure TListBox.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Inner: TCanvas;
  Index: LongInt;
  Row: TRectangle;
  Right: LongInt;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  DrawFieldBox(Canvas, Box, FieldColor, Focused, Enabled);
  Row := ItemRectangle(FTopIndex);
  Inner := Canvas;
  NarrowCanvasClip(Inner, MakeRectangle(Row.Left, BevelWidth, RectangleWidth(Row), RectangleHeight(Box) - 2 * BevelWidth));
  for Index := FTopIndex to FItems.Count - 1 do
  begin
    Row := ItemRectangle(Index);
    if Row.Top >= RectangleHeight(Box) then
      Break;
    PaintItem(Inner, Index, Row);
  end;
end;

function TListBox.ItemIndent: LongInt;
begin
  Result := 0;
end;

procedure TListBox.PaintItem(var Canvas: TCanvas; Index: LongInt; const Row: TRectangle);
var
  TextRow: TRectangle;
  TextBox: TRectangle;
  State: TListItemDrawStates;
begin
  if Assigned(FOnDrawItem) then
  begin
    State := [];
    if GetSelected(Index) then
      Include(State, ItemDrawSelected);
    if Focused and (Index = FItemIndex) then
      Include(State, ItemDrawFocused);
    if not Enabled then
      Include(State, ItemDrawDisabled);
    FOnDrawItem(Self, Canvas, Index, Row, State);
    Exit;
  end;
  if FMultiSelect then
  begin
    TextRow := Row;
    TextRow.Left := TextRow.Left + ItemIndent;
    TextBox := InflateRectangle(TextRow, -Scaled(2));
    if Theme.OutlinedLook then
      TextBox.Left := TextBox.Left + Scaled(4);
    if GetSelected(Index) then
    begin
      DrawItemSelection(Canvas, TextRow);
      DrawStyledTextInBox(Canvas, ControlFace, OwnFont.Styles, ReadingText(FItems[Index]), TextBox, MirroredAlignment(AlignTextLeft),
        SelectedItemTextColor);
    end
    else
      DrawStyledTextInBox(Canvas, ControlFace, OwnFont.Styles, ReadingText(FItems[Index]), TextBox, MirroredAlignment(AlignTextLeft), FieldTextColor);
    if Focused and (Index = FItemIndex) then
      DrawItemFocus(Canvas, TextRow, FieldTextColor);
    Exit;
  end;
  TextRow := Row;
  TextRow.Left := TextRow.Left + ItemIndent;
  { The text clear of the outlined look's rounded selection inside the row. }
  TextBox := InflateRectangle(TextRow, -Scaled(2));
  if Theme.OutlinedLook then
    TextBox.Left := TextBox.Left + Scaled(4);
  if Index = FItemIndex then
  begin
    DrawItemSelection(Canvas, TextRow);
    DrawStyledTextInBox(Canvas, ControlFace, OwnFont.Styles, ReadingText(FItems[Index]), TextBox, MirroredAlignment(AlignTextLeft), SelectedItemTextColor);
    if Focused then
      DrawItemFocus(Canvas, TextRow, SelectedItemTextColor);
  end
  else
    DrawStyledTextInBox(Canvas, ControlFace, OwnFont.Styles, ReadingText(FItems[Index]), TextBox, MirroredAlignment(AlignTextLeft), FieldTextColor);
end;

procedure TListBox.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Index: LongInt;
  Now: QWord;
begin
  if Button <> ButtonLeft then
    Exit;
  Index := ItemAt(Y);
  if Index < 0 then
    Exit;
  Now := UptimeMilliseconds;
  if FMultiSelect then
    ChooseByPointer(Index)
  else
    ItemIndex := Index;
  if (Index = FLastClickIndex) and (Now - FLastClickTime <= DoubleClickMilliseconds) then
  begin
    FLastClickIndex := -1;
    Activate;
    Exit;
  end;
  FLastClickIndex := Index;
  FLastClickTime := Now;
end;

procedure TListBox.Wheel(Steps: LongInt);
begin
  SetTopIndex(FTopIndex - Steps * 3);
end;

function TListBox.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  Result := True;
  if FMultiSelect then
  begin
    case Code of
      KeyArrowUp: MoveFocusTo(FItemIndex - 1, Modifiers);
      KeyArrowDown: MoveFocusTo(FItemIndex + 1, Modifiers);
      KeyPageUp: MoveFocusTo(FItemIndex - VisibleCount, Modifiers);
      KeyPageDown: MoveFocusTo(FItemIndex + VisibleCount, Modifiers);
      KeyHome: MoveFocusTo(0, Modifiers);
      KeyEnd: MoveFocusTo(FItems.Count - 1, Modifiers);
      KeySpace:
        if FItemIndex >= 0 then
          SetSelected(FItemIndex, not GetSelected(FItemIndex));
    else
      if IsEnterKey(Code) and (FItemIndex >= 0) then
        Activate
      else
        Result := False;
    end;
    Exit;
  end;
  case Code of
    KeyArrowUp: ItemIndex := FItemIndex - 1;
    KeyArrowDown: ItemIndex := FItemIndex + 1;
    KeyPageUp: ItemIndex := FItemIndex - VisibleCount;
    KeyPageDown: ItemIndex := FItemIndex + VisibleCount;
    KeyHome: ItemIndex := 0;
    KeyEnd: ItemIndex := FItems.Count - 1;
  else
    if IsEnterKey(Code) and (FItemIndex >= 0) then
      Activate
    else
      Result := False;
  end;
  if (ItemIndex < 0) and (FItems.Count > 0) and ((Code = KeyArrowUp) or (Code = KeyPageUp)) then
    ItemIndex := 0;
end;

end.
