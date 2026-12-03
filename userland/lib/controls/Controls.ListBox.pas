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
  { How high item Index is (pixels; Height starts as the list's
    ItemHeight). }
  TListMeasureItemEvent = procedure(Sender: TListBox; Index: LongInt; var Height: LongInt) of object;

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
    FOnMeasureItem: TListMeasureItemEvent;
    { Item heights in pixels while OnMeasureItem is set (measured again
      when the items, the scale or the font change). }
    FHeights: array of LongInt;
    FHeightsValid: Boolean;
    FHeightsScale: LongWord;
    FColumns: LongInt;
    FHorizontalExtent: LongInt;
    { The bar along the bottom: the columns' (with Columns), or the
      items' width beyond the list's (HorizontalExtent). }
    FSideBar: TScrollBar;
    { Pixels the items are scrolled to the left (HorizontalExtent). }
    FScrollLeft: LongInt;
    procedure SetOnMeasureItem(Value: TListMeasureItemEvent);
    procedure SetColumns(Value: LongInt);
    procedure SetHorizontalExtent(Value: LongInt);
    procedure MeasureItems;
    function InnerArea: TRectangle;
    function RowsPerColumn: LongInt;
    function ColumnWidth: LongInt;
    function ColumnCount: LongInt;
    function ExtentPixels: LongInt;
    function LastTopIndex: LongInt;
    procedure SideBarMoved;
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
    { Measured heights are asked for again in the new font. }
    procedure LooksChanged; override;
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
    { Item Index's height in pixels: ItemHeight, or what OnMeasureItem
      said. }
    function ItemHeightOf(Index: LongInt): LongInt;
    { The heights OnMeasureItem gave are to be asked for again (the
      program changed them). }
    procedure ItemHeightsChanged;
    function VisibleCount: LongInt;
    { The item at (X, Y) of its pixels (-1 for none); ItemAt looks down
      the first column. }
    function ItemAt(Y: LongInt): LongInt;
    function ItemAtPoint(X, Y: LongInt): LongInt;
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
    { Set, every item has a height of its own (asked for once, and again
      after ItemHeightsChanged); unset, every item is ItemHeight high. }
    property OnMeasureItem: TListMeasureItemEvent read FOnMeasureItem write SetOnMeasureItem;
    { 0 (the default): one column, scrolled up and down. More: that many
      columns across the list, the items running down each and on into
      the next, scrolled sideways a column at a time. }
    property Columns: LongInt read FColumns write SetColumns;
    { Logical units the items are wide (0, the default: the list's
      width): wider than the list, a bar along the bottom scrolls them
      sideways. One column only. }
    property HorizontalExtent: LongInt read FHorizontalExtent write SetHorizontalExtent;
  end;

const
  NotifyActivated = 3;
  DoubleClickMilliseconds = 500;

implementation

uses
  Math,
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
  FSideBar := TScrollBar.Create(Self);
  FSideBar.ReportsToParent := True;
  FSideBar.Kind := ScrollHorizontal;
  FSideBar.Visible := False;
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

{ The items' area: inside the bevel, less the bars shown. }
function TListBox.InnerArea: TRectangle;
begin
  Result := MakeRectangle(BevelWidth, BevelWidth, RectangleWidth(PixelBounds) - 2 * BevelWidth,
    RectangleHeight(PixelBounds) - 2 * BevelWidth);
  if FScrollBar.Visible then
    if ScrollBarOnLeft then
      Result.Left := Result.Left + RectangleWidth(FScrollBar.PixelBounds)
    else
      Result.Right := Result.Right - RectangleWidth(FScrollBar.PixelBounds);
  if FSideBar.Visible then
    Result.Bottom := Result.Bottom - RectangleHeight(FSideBar.PixelBounds);
end;

procedure TListBox.MeasureItems;
var
  Index, Height: LongInt;
begin
  if FHeightsValid and (FHeightsScale = DisplayScale) and (Length(FHeights) = FItems.Count) then
    Exit;
  SetLength(FHeights, FItems.Count);
  for Index := 0 to FItems.Count - 1 do
  begin
    Height := ItemHeight;
    FOnMeasureItem(Self, Index, Height);
    if Height < 1 then
      Height := 1;
    FHeights[Index] := Height;
  end;
  FHeightsValid := True;
  FHeightsScale := DisplayScale;
end;

function TListBox.ItemHeightOf(Index: LongInt): LongInt;
begin
  if not Assigned(FOnMeasureItem) or (Index < 0) or (Index >= FItems.Count) then
    Exit(ItemHeight);
  MeasureItems;
  Result := FHeights[Index];
end;

procedure TListBox.LooksChanged;
begin
  FHeightsValid := False;
  inherited LooksChanged;
end;

procedure TListBox.ItemHeightsChanged;
begin
  FHeightsValid := False;
  RequestLayout;
  Invalidate;
end;

procedure TListBox.SetOnMeasureItem(Value: TListMeasureItemEvent);
begin
  FOnMeasureItem := Value;
  ItemHeightsChanged;
end;

procedure TListBox.SetColumns(Value: LongInt);
begin
  if Value < 0 then
    Value := 0;
  if Value = FColumns then
    Exit;
  FColumns := Value;
  FTopIndex := 0;
  FScrollLeft := 0;
  RequestLayout;
  Invalidate;
end;

procedure TListBox.SetHorizontalExtent(Value: LongInt);
begin
  if Value < 0 then
    Value := 0;
  if Value = FHorizontalExtent then
    Exit;
  FHorizontalExtent := Value;
  FScrollLeft := 0;
  RequestLayout;
  Invalidate;
end;

function TListBox.RowsPerColumn: LongInt;
begin
  Result := RectangleHeight(InnerArea) div ItemHeight;
  if Result < 1 then
    Result := 1;
end;

function TListBox.ColumnWidth: LongInt;
begin
  Result := RectangleWidth(InnerArea) div FColumns;
  if Result < 1 then
    Result := 1;
end;

{ Columns the items fill (with Columns). }
function TListBox.ColumnCount: LongInt;
begin
  Result := (FItems.Count + RowsPerColumn - 1) div RowsPerColumn;
end;

function TListBox.ExtentPixels: LongInt;
begin
  Result := Scaled(FHorizontalExtent);
end;

function TListBox.VisibleCount: LongInt;
var
  Index, Room: LongInt;
begin
  if FColumns > 0 then
    Exit(RowsPerColumn * FColumns);
  if not Assigned(FOnMeasureItem) then
  begin
    Result := RectangleHeight(InnerArea) div ItemHeight;
    if Result < 1 then
      Result := 1;
    Exit;
  end;
  { The whole items from the top one down. }
  Result := 0;
  Room := RectangleHeight(InnerArea);
  Index := FTopIndex;
  while (Index < FItems.Count) and (ItemHeightOf(Index) <= Room) do
  begin
    Dec(Room, ItemHeightOf(Index));
    Inc(Result);
    Inc(Index);
  end;
  if Result < 1 then
    Result := 1;
end;

{ The highest top index that still fills the list: the last item at
  the bottom. }
function TListBox.LastTopIndex: LongInt;
var
  Room: LongInt;
begin
  if FColumns > 0 then
  begin
    Result := (ColumnCount - FColumns) * RowsPerColumn;
    if Result < 0 then
      Result := 0;
    Exit;
  end;
  if not Assigned(FOnMeasureItem) then
  begin
    Result := FItems.Count - RectangleHeight(InnerArea) div ItemHeight;
    if Result < 0 then
      Result := 0;
    Exit;
  end;
  Result := FItems.Count;
  Room := RectangleHeight(InnerArea);
  while (Result > 0) and (ItemHeightOf(Result - 1) <= Room) do
  begin
    Dec(Result);
    Dec(Room, ItemHeightOf(Result));
  end;
end;

function TListBox.ItemAt(Y: LongInt): LongInt;
begin
  Result := ItemAtPoint(InnerArea.Left + 1, Y);
end;

function TListBox.ItemAtPoint(X, Y: LongInt): LongInt;
var
  Inner: TRectangle;
  Column, Row, Top: LongInt;
begin
  Result := -1;
  Inner := InnerArea;
  if (Y < Inner.Top) or (Y >= Inner.Bottom) then
    Exit;
  if FColumns > 0 then
  begin
    if (X < Inner.Left) or (X >= Inner.Right) then
      Exit;
    Column := (X - Inner.Left) div ColumnWidth;
    Row := (Y - Inner.Top) div ItemHeight;
    if Row >= RowsPerColumn then
      Exit;
    Result := FTopIndex + Column * RowsPerColumn + Row;
  end
  else if Assigned(FOnMeasureItem) then
  begin
    Top := Inner.Top;
    Result := FTopIndex;
    while (Result < FItems.Count) and (Y >= Top + ItemHeightOf(Result)) do
    begin
      Inc(Top, ItemHeightOf(Result));
      Inc(Result);
    end;
  end
  else
    Result := FTopIndex + (Y - Inner.Top) div ItemHeight;
  if (Result < 0) or (Result >= FItems.Count) then
    Result := -1;
end;

procedure TListBox.Layout;
var
  Width, Side: LongInt;
begin
  Width := Scaled(Theme.ScrollBarWidth);
  { Which bars are wanted decides where they go (UpdateScrollBar), so
    once to decide and once to place. }
  UpdateScrollBar;
  if FSideBar.Visible then
    Side := Width
  else
    Side := 0;
  { The scroll bar inside the bevel, along the right (the left with
    ScrollBarOnLeft; a right-to-left list mirrors its children, so the
    place given is the other one then). }
  if ScrollBarOnLeft xor RightToLeft then
    FScrollBar.AssignBounds(Unscaled(BevelWidth), Unscaled(BevelWidth), Unscaled(Width),
      Unscaled(RectangleHeight(PixelBounds) - 2 * BevelWidth - Side))
  else
    FScrollBar.AssignBounds(Unscaled(RectangleWidth(PixelBounds) - BevelWidth - Width), Unscaled(BevelWidth),
      Unscaled(Width), Unscaled(RectangleHeight(PixelBounds) - 2 * BevelWidth - Side));
  { The bottom bar inside the bevel, below the items. }
  FSideBar.AssignBounds(Unscaled(BevelWidth), Unscaled(RectangleHeight(PixelBounds) - BevelWidth - Width),
    Unscaled(RectangleWidth(PixelBounds) - 2 * BevelWidth), Unscaled(Width));
  UpdateScrollBar;
  inherited Layout;
end;

procedure TListBox.UpdateScrollBar;
var
  Needed, SideNeeded: Boolean;
  Room: LongInt;
begin
  if FColumns > 0 then
  begin
    { Columns scroll sideways; there is no vertical bar. }
    if FScrollBar.Visible then
      FScrollBar.Visible := False;
    SideNeeded := ColumnCount > FColumns;
    if FSideBar.Visible <> SideNeeded then
      FSideBar.Visible := SideNeeded;
    FSideBar.SetRange(0, ColumnCount, FColumns);
    FSideBar.Position := FTopIndex div RowsPerColumn;
    Exit;
  end;
  Room := RectangleWidth(PixelBounds) - 2 * BevelWidth;
  if FScrollBar.Visible then
    Dec(Room, RectangleWidth(FScrollBar.PixelBounds));
  SideNeeded := (FHorizontalExtent > 0) and (ExtentPixels > Room);
  if FSideBar.Visible <> SideNeeded then
    FSideBar.Visible := SideNeeded;
  if SideNeeded then
  begin
    FSideBar.SetRange(0, ExtentPixels, Room);
    if FScrollLeft > ExtentPixels - Room then
      FScrollLeft := ExtentPixels - Room;
    FSideBar.Position := FScrollLeft;
  end
  else
    FScrollLeft := 0;
  Needed := LastTopIndex > 0;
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
  Inner: TRectangle;
  Offset, Column, Row, Top, Step, Width: LongInt;
begin
  Inner := InnerArea;
  if FColumns > 0 then
  begin
    Offset := Index - FTopIndex;
    { Floor division: items before the top lie in columns to the left. }
    if Offset >= 0 then
      Column := Offset div RowsPerColumn
    else
      Column := -((-Offset + RowsPerColumn - 1) div RowsPerColumn);
    Row := Offset - Column * RowsPerColumn;
    Exit(MakeRectangle(Inner.Left + Column * ColumnWidth, Inner.Top + Row * ItemHeight, ColumnWidth, ItemHeight));
  end;
  Width := RectangleWidth(Inner);
  if (FHorizontalExtent > 0) and (ExtentPixels > Width) then
    Width := ExtentPixels;
  if Assigned(FOnMeasureItem) then
  begin
    Top := Inner.Top;
    if Index >= FTopIndex then
    begin
      for Step := FTopIndex to Index - 1 do
        Inc(Top, ItemHeightOf(Step));
    end
    else
      for Step := Index to FTopIndex - 1 do
        Dec(Top, ItemHeightOf(Step));
    Exit(MakeRectangle(Inner.Left - FScrollLeft, Top, Width, ItemHeightOf(Index)));
  end;
  Result := MakeRectangle(Inner.Left - FScrollLeft, Inner.Top + (Index - FTopIndex) * ItemHeight, Width, ItemHeight);
end;

procedure TListBox.ItemsChanged(Sender: TObject);
begin
  FHeightsValid := False;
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

procedure TListBox.SideBarMoved;
begin
  if FColumns > 0 then
    SetTopIndex(FSideBar.Position * RowsPerColumn)
  else if FSideBar.Position <> FScrollLeft then
  begin
    FScrollLeft := FSideBar.Position;
    Invalidate;
  end;
end;

procedure TListBox.ReceiveMessage(var Message: TPostedMessage);
begin
  if (Message.Code = MessageNotify) and (TControl(Message.Parameter1) = FSideBar) then
  begin
    if Message.Parameter2 = NotifyChanged then
      SideBarMoved;
    Exit;
  end;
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
  if Axis = AxisHorizontal then
    Result := FSideBar.Visible and FSideBar.GetScrollInfo(Axis, Info)
  else
    Result := (FColumns = 0) and FScrollBar.GetScrollInfo(Axis, Info);
end;

function TListBox.SetScrollInfo(Axis: TScrollAxis; const Info: TScrollInfo): Boolean;
begin
  Result := Axis = AxisVertical;
  if Result then
    TopIndex := Info.Position;
end;

procedure TListBox.SetTopIndex(Value: LongInt);
begin
  if Value > LastTopIndex then
    Value := LastTopIndex;
  if Value < 0 then
    Value := 0;
  { With columns the top is the first item of a column. }
  if FColumns > 0 then
    Value := Value - Value mod RowsPerColumn;
  if Value = FTopIndex then
    Exit;
  FTopIndex := Value;
  if FColumns > 0 then
    FSideBar.Position := Value div RowsPerColumn
  else
    FScrollBar.Position := Value;
  Invalidate;
end;

procedure TListBox.EnsureVisible(Index: LongInt);
var
  Top: LongInt;
begin
  if Index < FTopIndex then
    SetTopIndex(Index)
  else if FColumns > 0 then
  begin
    if Index >= FTopIndex + VisibleCount then
      SetTopIndex((Index div RowsPerColumn - FColumns + 1) * RowsPerColumn);
  end
  else if Assigned(FOnMeasureItem) then
  begin
    { Down until the item's bottom is inside. }
    Top := FTopIndex;
    while (Top < Index) and (ItemRectangle(Index).Bottom > InnerArea.Bottom) do
    begin
      Inc(Top);
      FTopIndex := Top;
    end;
    FScrollBar.Position := FTopIndex;
    Invalidate;
  end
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
  Box, Inner: TRectangle;
  Clipped: TCanvas;
  Index: LongInt;
  Row: TRectangle;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  DrawFieldBox(Canvas, Box, FieldColor, Focused, Enabled);
  Inner := InnerArea;
  Clipped := Canvas;
  NarrowCanvasClip(Clipped, Inner);
  for Index := FTopIndex to FItems.Count - 1 do
  begin
    Row := ItemRectangle(Index);
    if (Row.Top >= Inner.Bottom) or (Row.Left >= Inner.Right) then
      Break;
    PaintItem(Clipped, Index, Row);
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
  Index := ItemAtPoint(X, Y);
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
  if FColumns > 0 then
    SetTopIndex(FTopIndex - Steps * RowsPerColumn)
  else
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
      KeyArrowLeft:
        if FColumns > 0 then
          MoveFocusTo(FItemIndex - RowsPerColumn, Modifiers)
        else
          Result := False;
      KeyArrowRight:
        if FColumns > 0 then
          MoveFocusTo(FItemIndex + RowsPerColumn, Modifiers)
        else
          Result := False;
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
    KeyArrowLeft:
      if FColumns > 0 then
        ItemIndex := Max(FItemIndex - RowsPerColumn, 0)
      else
        Result := False;
    KeyArrowRight:
      if FColumns > 0 then
        ItemIndex := Min(FItemIndex + RowsPerColumn, FItems.Count - 1)
      else
        Result := False;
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
