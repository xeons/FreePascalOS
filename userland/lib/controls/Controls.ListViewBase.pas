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
  The parts of a list view that hold and show its items: the columns,
  the items (Controls.ListItems), the view they are shown in, scrolling,
  and painting. Choosing items (selection, sorting, the pointer and the
  keys) is TListView's (Controls.ListView), built on this.

  Every view is a grid of cells (Controls.ListViewLayout); this works
  out the grid for the view and the control's size: one row per line in
  details, cells as wide as the widest name in the list and small icon
  views, cells of a fixed size for large icons. A scroll bar shows when
  the lines do not fit: down the side, or along the bottom in the list
  view, which grows across.

  In details, columns wider together than the list scroll sideways: a
  scroll bar along the bottom (and the sideways wheel) moves the header
  and the rows together (ScrollLeft), so every column can be reached.

  The item under a drag that a drop would go to (DropTarget) is shown
  highlighted like a selected one; details rows show the items' small
  icons too if IconsInDetails.
}
unit Controls.ListViewBase;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Drawing.Rectangles,
  Drawing.Canvas,
  Windowing.Messages,
  Controls.Base,
  Controls.Text,
  Controls.ScrollBar,
  Controls.ListItems,
  Controls.ListViewPainting,
  Controls.ListViewLayout;

type
  TListViewMode = (ViewDetails, ViewList, ViewSmallIcons, ViewLargeIcons);
  TPixelWidths = Controls.ListViewLayout.TColumnWidths;
  TListViewBase = class;

  TListViewItemDrawState = (ListItemDrawSelected, ListItemDrawFocused, ListItemDrawDropTarget, ListItemDrawDisabled);
  TListViewItemDrawStates = set of TListViewItemDrawState;
  { Draws item Index in Cell (any view; Canvas clipped to the items). }
  TListViewDrawItemEvent = procedure(Sender: TListViewBase; var Canvas: TCanvas; Index: LongInt; const Cell: TRectangle;
    State: TListViewItemDrawStates) of object;
  { Fills Item (its cells, pictures, check) for row Index of a list
    whose items are the program's (OwnerData). }
  TListViewRequestItemEvent = procedure(Sender: TListViewBase; Index: LongInt; Item: TListItem) of object;
  TListViewItemEvent = procedure(Sender: TListViewBase; Index: LongInt) of object;

  TListViewBase = class(TListItemOwner)
  protected
    FCaptions: TStringList;
    FWidths: array of LongInt;
    { The column that takes the width left over (-1: none). }
    FSpringColumn: LongInt;
    FNumericColumns: array of Boolean;
    FItems: TList;
    FViewMode: TListViewMode;
    { The item with the focus, and where a Shift range starts. }
    FItemIndex: LongInt;
    FAnchor: LongInt;
    FFirstLine: LongInt;
    FScrollBar: TScrollBar;
    { Details: the bar along the bottom when the columns are wider than
      the list, and how far they are scrolled (logical units). }
    FColumnsBar: TScrollBar;
    FScrollLeft: LongInt;
    FSortColumn: LongInt;
    FSortAscending: Boolean;
    FDropTarget: LongInt;
    FIconsInDetails: Boolean;
    { The item being renamed in place (-1: none): its name is left to
      the edit box over it. }
    FEditIndex: LongInt;
    FOwnerData: Boolean;
    FRequesting: Boolean;
    { Rows of the program's list made and kept now. }
    FCachedCount: LongInt;
    FCheckboxes: Boolean;
    FShowColumnHeaders: Boolean;
    FGridLines: Boolean;
    FAlignments: TColumnAlignments;
    FOnDrawItem: TListViewDrawItemEvent;
    FOnRequestItem: TListViewRequestItemEvent;
    FOnItemChecked: TListViewItemEvent;
    procedure SetOwnerData(Value: Boolean);
    procedure SetVirtualCount(Value: LongInt);
    procedure SetCheckboxes(Value: Boolean);
    procedure SetShowColumnHeaders(Value: Boolean);
    procedure SetGridLines(Value: Boolean);
    function GetColumnAlignment(Column: LongInt): THorizontalAlignment;
    procedure SetColumnAlignment(Column: LongInt; Value: THorizontalAlignment);
    function GetColumnCaption(Column: LongInt): string;
    procedure SetColumnCaption(Column: LongInt; const Value: string);
    { The item of Row if it has been made (an item of a program's list
      is made when first needed); nil otherwise. }
    function CachedItem(Row: LongInt): TListItem;
    { Pixels a check box takes before an item's content. }
    function CheckRoom: LongInt;
    procedure ToggleItemCheck(Index: LongInt);
    procedure TrimItemCache(FirstShown, LastShown: LongInt);
    procedure SetDropTarget(Value: LongInt);
    procedure SetIconsInDetails(Value: Boolean);
    function HeaderHeight: LongInt;
    function RowHeight: LongInt;
    function ShowsHeader: Boolean;
    function ColumnLeft(Column: LongInt): LongInt;
    { The column whose right edge is at X (within a grip), or -1. }
    function ColumnEdgeAt(X: LongInt): LongInt;
    function ColumnAt(X: LongInt): LongInt;
    function PixelWidths: TPixelWidths;
    procedure SetSpringColumn(Value: LongInt);
    { Pixels: the columns' own widths together, and how far they are
      scrolled sideways now. }
    function ColumnsWidth: LongInt;
    function ScrollLeftPixels: LongInt;
    function ItemArea(WithScrollBar: Boolean): TRectangle;
    function MakeGrid(WithScrollBar: Boolean): TListViewGrid;
    { The grid as shown now. }
    function Grid: TListViewGrid;
    function NeedsScrollBar: Boolean;
    function GetItem(Row: LongInt): TListItem;
    function GetCell(Row, Column: LongInt): string;
    procedure SetCell(Row, Column: LongInt; const Value: string);
    function GetRowCount: LongInt;
    function GetSelected(Row: LongInt): Boolean;
    function GetColumnNumeric(Column: LongInt): Boolean;
    procedure SetColumnNumeric(Column: LongInt; Value: Boolean);
    procedure SetViewMode(Value: TListViewMode);
    procedure SetFirstLine(Value: LongInt);
    procedure UpdateScrollBar;
    procedure EnsureVisible(Index: LongInt);
    procedure ItemChanged(Item: TListItem; SelectionChanged: Boolean); override;
    procedure PaintGridLines(const Canvas: TCanvas; const Shown: TListViewGrid; const Widths: TPixelWidths);
    procedure Paint(var Canvas: TCanvas); override;
    procedure Wheel(Steps: LongInt); override;
    procedure Layout; override;
    procedure HorizontalWheel(Steps: LongInt); override;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    { The vertical bar's range (the lines), page and position; a new
      position given scrolls there (the range is the content's own). }
    function GetScrollInfo(Axis: TScrollAxis; out Info: TScrollInfo): Boolean; override;
    function SetScrollInfo(Axis: TScrollAxis; const Info: TScrollInfo): Boolean; override;
    { Width in logical units. }
    procedure AddColumn(const Caption: string; Width: LongInt);
    { A column at Position among the others (at the end past them), and
      column Column taken away; the rows' cells stay where they are (a
      toolkit keeps its own columns' order). }
    procedure InsertColumn(Position: LongInt; const Caption: string; Width: LongInt);
    procedure DeleteColumn(Column: LongInt);
    { Column's width, logical units. }
    procedure SetColumnWidth(Column, Width: LongInt);
    { A row with these texts (the first column's first); its index. }
    function AddRow(const Texts: array of string): LongInt;
    { The same at Position among the rows (at the end past them). }
    function InsertRow(Position: LongInt; const Texts: array of string): LongInt;
    procedure DeleteRow(Index: LongInt);
    procedure Clear;
    function ColumnCount: LongInt;
    { Logical units. }
    function ColumnWidth(Column: LongInt): LongInt;
    function SelectedCount: LongInt;
    { The middle of row Index (as shown now) and of the header, in this
      control's pixels (details). }
    function RowMiddle(Index: LongInt): LongInt;
    function HeaderMiddle: LongInt;
    { Item Index's cell as shown now, and its icon (icon views). }
    function ItemBounds(Index: LongInt): TRectangle;
    function IconBounds(Index: LongInt): TRectangle;
    { Where item Index's name is as shown now (what an edit box renaming
      it covers). }
    function CaptionBounds(Index: LongInt): TRectangle;
    { The item at (X, Y) of this control's pixels, or -1. }
    function ItemAt(X, Y: LongInt): LongInt;
    property Items[Row: LongInt]: TListItem read GetItem;
    property Cells[Row, Column: LongInt]: string read GetCell write SetCell;
    property RowCount: LongInt read GetRowCount;
    property ViewMode: TListViewMode read FViewMode write SetViewMode;
    { -1 if the items are not sorted by a column. }
    property SortColumn: LongInt read FSortColumn;
    property SortAscending: Boolean read FSortAscending;
    { Shows the header's sort arrow on Column (-1: none), up for
      Ascending, without sorting: for a program that sorts the rows
      itself. }
    procedure SetSortIndicator(Column: LongInt; Ascending: Boolean);
    { Whether sorting by the column (a header click) compares numbers. }
    property ColumnNumeric[Column: LongInt]: Boolean read GetColumnNumeric write SetColumnNumeric;
    { The item shown as where a drop would go (-1: none). }
    property DropTarget: LongInt read FDropTarget write SetDropTarget;
    property IconsInDetails: Boolean read FIconsInDetails write SetIconsInDetails;
    { The items are the program's (a virtual list): VirtualCount rows,
      each made when first needed and filled by OnRequestItem
      (RefreshItems asks again). AddRow and sorting are not for such a
      list. }
    property OwnerData: Boolean read FOwnerData write SetOwnerData;
    property VirtualCount: LongInt read GetRowCount write SetVirtualCount;
    { Asks OnRequestItem again for the rows First to Last that were
      made. }
    procedure RefreshItems(First, Last: LongInt);
    { A check box before each item (details, list and small icons): a
      click on it or Space toggles the item's Checked (OnItemChecked). }
    property Checkboxes: Boolean read FCheckboxes write SetCheckboxes;
    { Where item Index's check box is (this control's pixels, as shown
      now). }
    function CheckBoxBounds(Index: LongInt): TRectangle;
    { The details view's header shows (True unless set). }
    property ShowColumnHeaders: Boolean read FShowColumnHeaders write SetShowColumnHeaders;
    { Lines between the details view's rows and columns. }
    property GridLines: Boolean read FGridLines write SetGridLines;
    property ColumnAlignment[Column: LongInt]: THorizontalAlignment read GetColumnAlignment write SetColumnAlignment;
    property ColumnCaption[Column: LongInt]: string read GetColumnCaption write SetColumnCaption;
    { In details, the column (a name, a message) that takes the width
      the others leave over, so the columns fill the list however wide
      it is; it is never narrower than its own width (ColumnWidth, which
      dragging its edge changes). -1 (the default): none. }
    property SpringColumn: LongInt read FSpringColumn write SetSpringColumn;
    { Details: how far the columns are scrolled sideways (logical units;
      kept within what is past the list's width). }
    procedure SetScrollLeft(Value: LongInt);
    property ScrollLeft: LongInt read FScrollLeft write SetScrollLeft;
    { A column's width as shown now (logical units): the spring column's
      with what it took. }
    function ShownColumnWidth(Column: LongInt): LongInt;
    { The first row shown (details and list), and how many show. }
    function TopIndex: LongInt;
    function VisibleRowCount: LongInt;
    property OnDrawItem: TListViewDrawItemEvent read FOnDrawItem write FOnDrawItem;
    property OnRequestItem: TListViewRequestItemEvent read FOnRequestItem write FOnRequestItem;
    property OnItemChecked: TListViewItemEvent read FOnItemChecked write FOnItemChecked;
  end;

implementation

uses
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Icons,
  Controls.CheckMarks,
  Controls.Painting,
  Controls.OutlinedParts;

const
  EdgeGrip = 3;
  { Logical units the columns move for each sideways wheel step. }
  ColumnsWheelStep = 40;
  { A list of the program's lets go of the rows it made once it keeps
    more than this, but for those this near the ones shown. }
  OwnerDataCacheLimit = 2048;
  OwnerDataCacheMargin = 256;

constructor TListViewBase.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FCaptions := TStringList.Create;
  FItems := TList.Create;
  FItemIndex := -1;
  FAnchor := -1;
  FSortColumn := -1;
  FSpringColumn := -1;
  FSortAscending := True;
  FDropTarget := -1;
  FEditIndex := -1;
  FShowColumnHeaders := True;
  FScrollBar := TScrollBar.Create(Self);
  FScrollBar.ReportsToParent := True;
  FScrollBar.Visible := False;
  FColumnsBar := TScrollBar.Create(Self);
  FColumnsBar.Kind := ScrollHorizontal;
  FColumnsBar.ReportsToParent := True;
  FColumnsBar.Visible := False;
end;

destructor TListViewBase.Destroy;
begin
  Clear;
  FItems.Free;
  FCaptions.Free;
  inherited Destroy;
end;

procedure TListViewBase.ItemChanged(Item: TListItem; SelectionChanged: Boolean);
begin
  Invalidate;
end;

{ --- The program's items, check boxes, columns ----------------------------------- }

function TListViewBase.CachedItem(Row: LongInt): TListItem;
begin
  if (Row < 0) or (Row >= FItems.Count) then
    Exit(nil);
  Result := TListItem(FItems[Row]);
end;

procedure TListViewBase.SetOwnerData(Value: Boolean);
begin
  if FOwnerData = Value then
    Exit;
  Clear;
  FOwnerData := Value;
end;

procedure TListViewBase.SetVirtualCount(Value: LongInt);
var
  Index: LongInt;
begin
  if not FOwnerData then
    Exit;
  if Value < 0 then
    Value := 0;
  for Index := Value to FItems.Count - 1 do
    if FItems[Index] <> nil then
    begin
      TListItem(FItems[Index]).Free;
      Dec(FCachedCount);
    end;
  FItems.Count := Value;
  if FItemIndex >= Value then
    FItemIndex := Value - 1;
  if FAnchor >= Value then
    FAnchor := Value - 1;
  if FDropTarget >= Value then
    FDropTarget := -1;
  SetFirstLine(FFirstLine);
  UpdateScrollBar;
  Invalidate;
end;

procedure TListViewBase.SetSortIndicator(Column: LongInt; Ascending: Boolean);
begin
  if (Column < -1) or (Column >= FCaptions.Count) then
    Column := -1;
  if (FSortColumn = Column) and (FSortAscending = Ascending) then
    Exit;
  FSortColumn := Column;
  FSortAscending := Ascending;
  Invalidate;
end;

procedure TListViewBase.RefreshItems(First, Last: LongInt);
var
  Index: LongInt;
  Item: TListItem;
  Selected: Boolean;
  Checked: Boolean;
begin
  if not FOwnerData then
    Exit;
  if First < 0 then
    First := 0;
  if Last > FItems.Count - 1 then
    Last := FItems.Count - 1;
  for Index := First to Last do
  begin
    Item := TListItem(FItems[Index]);
    if Item = nil then
      Continue;
    { Asked again, keeping what the user chose of it. }
    Selected := Item.Selected;
    Checked := Item.Checked;
    Item.Free;
    FItems[Index] := nil;
    Dec(FCachedCount);
    Item := GetItem(Index);
    FRequesting := True;
    try
      Item.Selected := Selected;
      Item.Checked := Checked;
    finally
      FRequesting := False;
    end;
  end;
  Invalidate;
end;

function TListViewBase.CheckRoom: LongInt;
begin
  if FCheckboxes and (FViewMode <> ViewLargeIcons) then
    Result := CheckMarkSize + Scaled(6)
  else
    Result := 0;
end;

function TListViewBase.CheckBoxBounds(Index: LongInt): TRectangle;
var
  Cell: TRectangle;
  Size: LongInt;
begin
  if CheckRoom = 0 then
    Exit(MakeRectangle(0, 0, 0, 0));
  Cell := ItemCell(Grid, Index);
  Size := CheckMarkSize;
  Result := MakeRectangle(Cell.Left + Scaled(3), Cell.Top + (RectangleHeight(Cell) - Size) div 2, Size, Size);
end;

procedure TListViewBase.ToggleItemCheck(Index: LongInt);
var
  Item: TListItem;
begin
  Item := GetItem(Index);
  if Item = nil then
    Exit;
  Item.Checked := not Item.Checked;
  if Assigned(FOnItemChecked) then
    FOnItemChecked(Self, Index);
end;

procedure TListViewBase.SetCheckboxes(Value: Boolean);
begin
  FCheckboxes := Value;
  Invalidate;
end;

procedure TListViewBase.SetShowColumnHeaders(Value: Boolean);
begin
  FShowColumnHeaders := Value;
  RequestLayout;
  Invalidate;
end;

procedure TListViewBase.SetGridLines(Value: Boolean);
begin
  FGridLines := Value;
  Invalidate;
end;

function TListViewBase.GetColumnAlignment(Column: LongInt): THorizontalAlignment;
begin
  if (Column >= 0) and (Column < Length(FAlignments)) then
    Result := FAlignments[Column]
  else
    Result := AlignTextLeft;
end;

procedure TListViewBase.SetColumnAlignment(Column: LongInt; Value: THorizontalAlignment);
var
  Index: LongInt;
begin
  if Column < 0 then
    Exit;
  if Column >= Length(FAlignments) then
  begin
    Index := Length(FAlignments);
    SetLength(FAlignments, Column + 1);
    while Index < Length(FAlignments) do
    begin
      FAlignments[Index] := AlignTextLeft;
      Inc(Index);
    end;
  end;
  FAlignments[Column] := Value;
  Invalidate;
end;

function TListViewBase.TopIndex: LongInt;
begin
  Result := FFirstLine;
end;

function TListViewBase.VisibleRowCount: LongInt;
begin
  Result := VisibleLineCount(Grid);
end;

{ --- Columns and rows -------------------------------------------------------- }

procedure TListViewBase.AddColumn(const Caption: string; Width: LongInt);
begin
  FCaptions.Add(Caption);
  SetLength(FWidths, FCaptions.Count);
  SetLength(FNumericColumns, FCaptions.Count);
  FWidths[FCaptions.Count - 1] := Width;
  FNumericColumns[FCaptions.Count - 1] := False;
  Invalidate;
end;

procedure TListViewBase.InsertColumn(Position: LongInt; const Caption: string; Width: LongInt);
var
  Index: LongInt;
begin
  if (Position < 0) or (Position > FCaptions.Count) then
    Position := FCaptions.Count;
  FCaptions.Insert(Position, Caption);
  SetLength(FWidths, FCaptions.Count);
  SetLength(FNumericColumns, FCaptions.Count);
  for Index := FCaptions.Count - 1 downto Position + 1 do
  begin
    FWidths[Index] := FWidths[Index - 1];
    FNumericColumns[Index] := FNumericColumns[Index - 1];
  end;
  FWidths[Position] := Width;
  FNumericColumns[Position] := False;
  if Position < Length(FAlignments) then
  begin
    SetLength(FAlignments, Length(FAlignments) + 1);
    for Index := High(FAlignments) downto Position + 1 do
      FAlignments[Index] := FAlignments[Index - 1];
    FAlignments[Position] := AlignTextLeft;
  end;
  if FSortColumn >= Position then
    Inc(FSortColumn);
  Invalidate;
end;

procedure TListViewBase.DeleteColumn(Column: LongInt);
var
  Index: LongInt;
begin
  if (Column < 0) or (Column >= FCaptions.Count) then
    Exit;
  FCaptions.Delete(Column);
  for Index := Column to FCaptions.Count - 1 do
  begin
    FWidths[Index] := FWidths[Index + 1];
    FNumericColumns[Index] := FNumericColumns[Index + 1];
  end;
  SetLength(FWidths, FCaptions.Count);
  SetLength(FNumericColumns, FCaptions.Count);
  if Column < Length(FAlignments) then
  begin
    for Index := Column to High(FAlignments) - 1 do
      FAlignments[Index] := FAlignments[Index + 1];
    SetLength(FAlignments, Length(FAlignments) - 1);
  end;
  if FSortColumn = Column then
    FSortColumn := -1
  else if FSortColumn > Column then
    Dec(FSortColumn);
  Invalidate;
end;

procedure TListViewBase.SetColumnWidth(Column, Width: LongInt);
begin
  if (Column < 0) or (Column >= FCaptions.Count) or (Width < 0) then
    Exit;
  FWidths[Column] := Width;
  Invalidate;
end;

function TListViewBase.GetColumnCaption(Column: LongInt): string;
begin
  if (Column >= 0) and (Column < FCaptions.Count) then
    Result := FCaptions[Column]
  else
    Result := '';
end;

procedure TListViewBase.SetColumnCaption(Column: LongInt; const Value: string);
begin
  if (Column < 0) or (Column >= FCaptions.Count) then
    Exit;
  FCaptions[Column] := Value;
  Invalidate;
end;

function TListViewBase.ColumnCount: LongInt;
begin
  Result := FCaptions.Count;
end;

function TListViewBase.ColumnWidth(Column: LongInt): LongInt;
begin
  Result := FWidths[Column];
end;

function TListViewBase.GetColumnNumeric(Column: LongInt): Boolean;
begin
  Result := (Column >= 0) and (Column < ColumnCount) and FNumericColumns[Column];
end;

procedure TListViewBase.SetColumnNumeric(Column: LongInt; Value: Boolean);
begin
  if (Column >= 0) and (Column < ColumnCount) then
    FNumericColumns[Column] := Value;
end;

function TListViewBase.AddRow(const Texts: array of string): LongInt;
var
  Item: TListItem;
  Index: LongInt;
begin
  Item := TListItem.Create(Self);
  for Index := 0 to High(Texts) do
    Item.Cells[Index] := Texts[Index];
  Result := FItems.Add(Item);
  UpdateScrollBar;
  Invalidate;
end;

function TListViewBase.InsertRow(Position: LongInt; const Texts: array of string): LongInt;
var
  Item: TListItem;
  Index: LongInt;
begin
  if (Position < 0) or (Position >= FItems.Count) then
    Exit(AddRow(Texts));
  Item := TListItem.Create(Self);
  for Index := 0 to High(Texts) do
    Item.Cells[Index] := Texts[Index];
  FItems.Insert(Position, Item);
  if FItemIndex >= Position then
    Inc(FItemIndex);
  if FAnchor >= Position then
    Inc(FAnchor);
  if FDropTarget >= Position then
    Inc(FDropTarget);
  Result := Position;
  UpdateScrollBar;
  Invalidate;
end;

procedure TListViewBase.DeleteRow(Index: LongInt);
var
  WasSelected: Boolean;
begin
  if (Index < 0) or (Index >= FItems.Count) then
    Exit;
  WasSelected := GetItem(Index).Selected;
  TListItem(FItems[Index]).Free;
  FItems.Delete(Index);
  if FDropTarget = Index then
    FDropTarget := -1
  else if FDropTarget > Index then
    Dec(FDropTarget);
  if FItemIndex > Index then
    Dec(FItemIndex)
  else if FItemIndex >= FItems.Count then
    FItemIndex := FItems.Count - 1;
  if FAnchor >= FItems.Count then
    FAnchor := FItems.Count - 1;
  SetFirstLine(FFirstLine);
  UpdateScrollBar;
  Invalidate;
  if WasSelected then
    Changed;
end;

procedure TListViewBase.Clear;
var
  Index: LongInt;
begin
  for Index := 0 to FItems.Count - 1 do
    TListItem(FItems[Index]).Free;
  FItems.Clear;
  FCachedCount := 0;
  FItemIndex := -1;
  FAnchor := -1;
  FDropTarget := -1;
  FFirstLine := 0;
  UpdateScrollBar;
  Invalidate;
end;

function TListViewBase.GetRowCount: LongInt;
begin
  Result := FItems.Count;
end;

function TListViewBase.GetItem(Row: LongInt): TListItem;
begin
  if (Row < 0) or (Row >= FItems.Count) then
    Exit(nil);
  Result := TListItem(FItems[Row]);
  if Result <> nil then
    Exit;
  { A row of the program's list, made now and filled by it. }
  Result := TListItem.Create(Self);
  FItems[Row] := Result;
  Inc(FCachedCount);
  if Assigned(FOnRequestItem) then
  begin
    FRequesting := True;
    try
      FOnRequestItem(Self, Row, Result);
    finally
      FRequesting := False;
    end;
  end;
end;

function TListViewBase.GetCell(Row, Column: LongInt): string;
begin
  if (Row < 0) or (Row >= FItems.Count) then
    Exit('');
  Result := GetItem(Row).Cells[Column];
end;

procedure TListViewBase.SetCell(Row, Column: LongInt; const Value: string);
begin
  if (Row >= 0) and (Row < FItems.Count) then
    GetItem(Row).Cells[Column] := Value;
end;

function TListViewBase.GetSelected(Row: LongInt): Boolean;
begin
  Result := (CachedItem(Row) <> nil) and CachedItem(Row).Selected;
end;

function TListViewBase.SelectedCount: LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to FItems.Count - 1 do
    if (CachedItem(Index) <> nil) and CachedItem(Index).Selected then
      Inc(Result);
end;

{ --- Geometry ---------------------------------------------------------------- }

function TListViewBase.HeaderHeight: LongInt;
begin
  Result := TextHeight(ControlFace) + Scaled(6);
end;

function TListViewBase.RowHeight: LongInt;
begin
  Result := TextHeight(ControlFace) + Scaled(2);
  if FViewMode in [ViewList, ViewSmallIcons] then
    if Result < Scaled(SmallIconSize + 2) then
      Result := Scaled(SmallIconSize + 2);
  if Result < 1 then
    Result := 1;
end;

function TListViewBase.ShowsHeader: Boolean;
begin
  Result := (FViewMode = ViewDetails) and FShowColumnHeaders;
end;

function TListViewBase.ColumnLeft(Column: LongInt): LongInt;
var
  Index: LongInt;
  Widths: TPixelWidths;
begin
  Widths := PixelWidths;
  Result := BevelWidth - ScrollLeftPixels;
  for Index := 0 to Column - 1 do
    if Index <= High(Widths) then
      Result := Result + Widths[Index];
end;

procedure TListViewBase.SetSpringColumn(Value: LongInt);
begin
  if Value < -1 then
    Value := -1;
  if Value = FSpringColumn then
    Exit;
  FSpringColumn := Value;
  Invalidate;
end;

function TListViewBase.ShownColumnWidth(Column: LongInt): LongInt;
var
  Widths: TPixelWidths;
begin
  Widths := PixelWidths;
  if (Column < 0) or (Column > High(Widths)) then
    Exit(0);
  Result := Unscaled(Widths[Column]);
end;

{ The column whose right edge is at X (within a grip), or -1. }
function TListViewBase.ColumnEdgeAt(X: LongInt): LongInt;
var
  Column: LongInt;
begin
  for Column := 0 to ColumnCount - 1 do
    if Abs(X - ColumnLeft(Column + 1)) <= Scaled(EdgeGrip) then
      Exit(Column);
  Result := -1;
end;

function TListViewBase.ColumnAt(X: LongInt): LongInt;
var
  Column: LongInt;
begin
  for Column := 0 to ColumnCount - 1 do
    if (X >= ColumnLeft(Column)) and (X < ColumnLeft(Column + 1)) then
      Exit(Column);
  Result := -1;
end;

function TListViewBase.PixelWidths: TPixelWidths;
var
  Column: LongInt;
begin
  Result := nil;
  SetLength(Result, ColumnCount);
  for Column := 0 to ColumnCount - 1 do
    Result[Column] := Scaled(FWidths[Column]);
  { The spring column takes what is left across the rows. }
  if (FSpringColumn >= 0) and (FSpringColumn < ColumnCount) and (FScrollBar <> nil) then
    Result := SpringColumnWidths(Result, FSpringColumn, RectangleWidth(ItemArea(FScrollBar.Visible)));
end;

{ Inside the bevel, below the header, beside (or above) the scroll bar. }
function TListViewBase.ItemArea(WithScrollBar: Boolean): TRectangle;
begin
  Result := MakeRectangle(BevelWidth, BevelWidth, RectangleWidth(PixelBounds) - 2 * BevelWidth,
    RectangleHeight(PixelBounds) - 2 * BevelWidth);
  if ShowsHeader then
    Result.Top := Result.Top + HeaderHeight;
  if WithScrollBar and (FViewMode = ViewList) then
    Result.Bottom := Result.Bottom - Scaled(Theme.ScrollBarWidth)
  else if WithScrollBar then
    Result.Right := Result.Right - Scaled(Theme.ScrollBarWidth);
  if (FViewMode = ViewDetails) and (FColumnsBar <> nil) and FColumnsBar.Visible then
    Result.Bottom := Result.Bottom - Scaled(Theme.ScrollBarWidth);
  if Result.Bottom < Result.Top then
    Result.Bottom := Result.Top;
end;

function TListViewBase.ColumnsWidth: LongInt;
var
  Column: LongInt;
begin
  Result := 0;
  for Column := 0 to ColumnCount - 1 do
    Result := Result + Scaled(FWidths[Column]);
end;

function TListViewBase.ScrollLeftPixels: LongInt;
begin
  Result := 0;
  if FViewMode = ViewDetails then
    Result := Scaled(FScrollLeft);
end;

function TListViewBase.MakeGrid(WithScrollBar: Boolean): TListViewGrid;
var
  Index: LongInt;
  Width: LongInt;
begin
  Result.Area := ItemArea(WithScrollBar);
  Result.ItemCount := FItems.Count;
  Result.FirstLine := FFirstLine;
  Result.ColumnMajor := FViewMode = ViewList;
  case FViewMode of
    ViewDetails:
      begin
        { One row per line: a cell as wide as the area. }
        Result.CellWidth := RectangleWidth(Result.Area);
        Result.CellHeight := RowHeight;
      end;
    ViewList, ViewSmallIcons:
      begin
        { Every cell as wide as the widest name needs. }
        Result.CellWidth := Scaled(SmallIconSize * 4);
        for Index := 0 to FItems.Count - 1 do
        begin
          Width := SmallIconCellWidthFor(GetItem(Index).Caption);
          if Width > Result.CellWidth then
            Result.CellWidth := Width;
        end;
        Result.CellHeight := RowHeight;
      end;
    ViewLargeIcons:
      begin
        Result.CellWidth := LargeIconCellWidth;
        Result.CellHeight := LargeIconCellHeight;
      end;
  end;
  if Result.CellWidth < 1 then
    Result.CellWidth := 1;
  if Result.CellHeight < 1 then
    Result.CellHeight := 1;
end;

function TListViewBase.Grid: TListViewGrid;
begin
  Result := MakeGrid(FScrollBar.Visible);
end;

function TListViewBase.NeedsScrollBar: Boolean;
var
  Whole: TListViewGrid;
begin
  Whole := MakeGrid(False);
  Result := LineCount(Whole) > VisibleLineCount(Whole);
end;

function TListViewBase.RowMiddle(Index: LongInt): LongInt;
var
  Cell: TRectangle;
begin
  Cell := ItemCell(Grid, Index);
  Result := Cell.Top + RectangleHeight(Cell) div 2;
end;

function TListViewBase.HeaderMiddle: LongInt;
begin
  Result := BevelWidth + HeaderHeight div 2;
end;

function TListViewBase.ItemBounds(Index: LongInt): TRectangle;
begin
  Result := ItemCell(Grid, Index);
end;

function TListViewBase.IconBounds(Index: LongInt): TRectangle;
begin
  case FViewMode of
    ViewList, ViewSmallIcons: Result := SmallIconBox(ItemBounds(Index));
    ViewLargeIcons: Result := LargeIconBox(ItemBounds(Index));
  else
    Result := MakeRectangle(0, 0, 0, 0);
  end;
end;

function TListViewBase.CaptionBounds(Index: LongInt): TRectangle;
var
  Widths: TPixelWidths;
  FirstWidth: LongInt;
begin
  case FViewMode of
    ViewList, ViewSmallIcons: Result := SmallIconCaptionBox(ItemBounds(Index));
    ViewLargeIcons: Result := LargeIconCaptionBox(ItemBounds(Index));
  else
    begin
      Widths := PixelWidths;
      FirstWidth := RectangleWidth(ItemBounds(Index));
      if Length(Widths) > 0 then
        FirstWidth := Widths[0];
      Result := DetailsCaptionBox(ItemBounds(Index), FirstWidth, FIconsInDetails);
    end;
  end;
end;

function TListViewBase.ItemAt(X, Y: LongInt): LongInt;
begin
  Result := ItemAtPoint(Grid, X, Y);
end;

procedure TListViewBase.SetDropTarget(Value: LongInt);
begin
  if (Value < -1) or (Value >= FItems.Count) then
    Value := -1;
  if Value = FDropTarget then
    Exit;
  FDropTarget := Value;
  Invalidate;
end;

procedure TListViewBase.SetIconsInDetails(Value: Boolean);
begin
  if Value = FIconsInDetails then
    Exit;
  FIconsInDetails := Value;
  Invalidate;
end;

{ --- Scrolling --------------------------------------------------------------- }

procedure TListViewBase.Layout;
var
  Thickness: LongInt;
  Area: TRectangle;
begin
  Thickness := Scaled(Theme.ScrollBarWidth);
  if FViewMode = ViewList then
    FScrollBar.Kind := ScrollHorizontal
  else
    FScrollBar.Kind := ScrollVertical;
  UpdateScrollBar;
  { The bars where they are now needed: the lines' along the side (along
    the bottom in the list view), the columns' along the bottom. }
  Area := ItemArea(False);
  if FViewMode = ViewList then
    FScrollBar.AssignBounds(Unscaled(Area.Left), Unscaled(Area.Bottom - Thickness), Unscaled(RectangleWidth(Area)),
      Unscaled(Thickness))
  else
    FScrollBar.AssignBounds(Unscaled(Area.Right - Thickness), Unscaled(Area.Top), Unscaled(Thickness),
      Unscaled(RectangleHeight(Area)));
  Area := ItemArea(FScrollBar.Visible);
  FColumnsBar.AssignBounds(Unscaled(Area.Left), Unscaled(Area.Bottom), Unscaled(RectangleWidth(Area)),
    Unscaled(Thickness));
  inherited Layout;
end;

procedure TListViewBase.UpdateScrollBar;
var
  Needed: Boolean;
  Columns: Boolean;
  Shown: TListViewGrid;
  Room: LongInt;
begin
  Needed := NeedsScrollBar;
  if FScrollBar.Visible <> Needed then
    FScrollBar.Visible := Needed;
  { The columns' bar takes height, which may call for the lines' bar. }
  Columns := (FViewMode = ViewDetails) and (ColumnsWidth > RectangleWidth(ItemArea(FScrollBar.Visible)));
  if FColumnsBar.Visible <> Columns then
  begin
    FColumnsBar.Visible := Columns;
    Needed := NeedsScrollBar;
    if FScrollBar.Visible <> Needed then
      FScrollBar.Visible := Needed;
  end;
  Shown := Grid;
  FScrollBar.SetRange(0, LineCount(Shown), VisibleLineCount(Shown));
  FScrollBar.Position := FFirstLine;
  Room := Unscaled(RectangleWidth(ItemArea(FScrollBar.Visible)));
  if not Columns then
    FScrollLeft := 0
  else if FScrollLeft > Unscaled(ColumnsWidth) - Room then
    FScrollLeft := Unscaled(ColumnsWidth) - Room;
  if FScrollLeft < 0 then
    FScrollLeft := 0;
  FColumnsBar.SetRange(0, Unscaled(ColumnsWidth), Room);
  FColumnsBar.Position := FScrollLeft;
end;

procedure TListViewBase.SetScrollLeft(Value: LongInt);
begin
  if not FColumnsBar.Visible then
    Value := 0;
  if Value > FColumnsBar.Maximum - FColumnsBar.PageSize then
    Value := FColumnsBar.Maximum - FColumnsBar.PageSize;
  if Value < 0 then
    Value := 0;
  if Value = FScrollLeft then
    Exit;
  FScrollLeft := Value;
  FColumnsBar.Position := Value;
  Invalidate;
end;

procedure TListViewBase.HorizontalWheel(Steps: LongInt);
begin
  if FColumnsBar.Visible then
    SetScrollLeft(FScrollLeft + Steps * ColumnsWheelStep)
  else
    inherited HorizontalWheel(Steps);
end;

procedure TListViewBase.ReceiveMessage(var Message: TPostedMessage);
begin
  if (Message.Code = MessageNotify) and (TControl(Message.Parameter1) = FColumnsBar) then
  begin
    if (Message.Parameter2 = NotifyChanged) and (FColumnsBar.Position <> FScrollLeft) then
    begin
      FScrollLeft := FColumnsBar.Position;
      Invalidate;
    end;
    Exit;
  end;
  if (Message.Code = MessageNotify) and (TControl(Message.Parameter1) = FScrollBar) then
  begin
    if (Message.Parameter2 = NotifyChanged) and (FScrollBar.Position <> FFirstLine) then
    begin
      FFirstLine := FScrollBar.Position;
      Invalidate;
    end;
    Exit;
  end;
  inherited ReceiveMessage(Message);
end;

function TListViewBase.GetScrollInfo(Axis: TScrollAxis; out Info: TScrollInfo): Boolean;
begin
  Result := (Axis = AxisVertical) and FScrollBar.GetScrollInfo(Axis, Info);
end;

function TListViewBase.SetScrollInfo(Axis: TScrollAxis; const Info: TScrollInfo): Boolean;
begin
  Result := Axis = AxisVertical;
  if Result then
    SetFirstLine(Info.Position);
end;

procedure TListViewBase.SetFirstLine(Value: LongInt);
var
  Shown: TListViewGrid;
begin
  Shown := Grid;
  if Value > LineCount(Shown) - VisibleLineCount(Shown) then
    Value := LineCount(Shown) - VisibleLineCount(Shown);
  if Value < 0 then
    Value := 0;
  if Value = FFirstLine then
    Exit;
  FFirstLine := Value;
  FScrollBar.Position := Value;
  Invalidate;
end;

procedure TListViewBase.EnsureVisible(Index: LongInt);
var
  Shown: TListViewGrid;
  Line: LongInt;
begin
  Shown := Grid;
  Line := LineOfItem(Shown, Index);
  if Line < FFirstLine then
    SetFirstLine(Line)
  else if Line >= FFirstLine + VisibleLineCount(Shown) then
    SetFirstLine(Line - VisibleLineCount(Shown) + 1);
end;

procedure TListViewBase.SetViewMode(Value: TListViewMode);
begin
  if Value = FViewMode then
    Exit;
  FViewMode := Value;
  FFirstLine := 0;
  { The scroll bar changes side and the cells their size. }
  Layout;
  if FItemIndex >= 0 then
    EnsureVisible(FItemIndex);
  Invalidate;
end;

procedure TListViewBase.Wheel(Steps: LongInt);
begin
  SetFirstLine(FFirstLine - Steps * 3);
end;

{ --- Painting ---------------------------------------------------------------- }

{ The details view's lines: under each row shown, and at each column's
  right edge. }
procedure TListViewBase.PaintGridLines(const Canvas: TCanvas; const Shown: TListViewGrid; const Widths: TPixelWidths);
var
  Index: LongInt;
  Cell: TRectangle;
  Left: LongInt;
  Column: LongInt;
  First: LongInt;
  Last: LongInt;
begin
  VisibleItemRange(Shown, First, Last);
  for Index := First to Last do
  begin
    Cell := ItemCell(Shown, Index);
    if Cell.Top >= Shown.Area.Bottom then
      Break;
    if Cell.Bottom <= Shown.Area.Top then
      Continue;
    DrawHorizontalLine(Canvas, Shown.Area.Left, Shown.Area.Right, Cell.Bottom - 1, Theme.Separator);
  end;
  Left := Shown.Area.Left - ScrollLeftPixels;
  for Column := 0 to High(Widths) do
  begin
    Left := Left + Widths[Column];
    DrawVerticalLine(Canvas, Left - 1, Shown.Area.Top, Shown.Area.Bottom, Theme.Separator);
  end;
end;

procedure TListViewBase.Paint(var Canvas: TCanvas);
const
  CheckStates: array[Boolean] of TCheckState = (CheckUnchecked, CheckChecked);
var
  State: TListViewItemDrawStates;
  Room: LongInt;
  RowWidths: TPixelWidths;
  Box: TRectangle;
  Inner: TCanvas;
  Shown: TListViewGrid;
  Widths: TPixelWidths;
  Index: LongInt;
  Cell: TRectangle;
  Item: TListItem;
  Highlighted: Boolean;
  FocusFrame: Boolean;
  VisiblePart: TRectangle;
  FirstShown: LongInt;
  LastShown: LongInt;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  DrawFieldBox(Canvas, Box, FieldColor, Focused, Enabled);
  Inner := Canvas;
  NarrowCanvasClip(Inner, InflateRectangle(Box, -BevelWidth));
  Widths := PixelWidths;
  if ShowsHeader then
    PaintListHeader(Inner, MakeRectangle(BevelWidth - ScrollLeftPixels, BevelWidth,
      RectangleWidth(Box) - 2 * BevelWidth + ScrollLeftPixels, HeaderHeight), FCaptions, Widths, FSortColumn,
      FSortAscending);
  Shown := Grid;
  NarrowCanvasClip(Inner, Shown.Area);
  { Only the items on the lines shown: a list of the program's may hold
    a hundred thousand rows. }
  VisibleItemRange(Shown, FirstShown, LastShown);
  for Index := FirstShown to LastShown do
  begin
    Cell := ItemCell(Shown, Index);
    if not IntersectRectangles(Cell, Shown.Area, VisiblePart) then
      Continue;
    Item := GetItem(Index);
    Highlighted := Item.Selected or (Index = FDropTarget);
    FocusFrame := (Index = FItemIndex) and Focused;
    if Assigned(FOnDrawItem) then
    begin
      State := [];
      if Item.Selected then
        Include(State, ListItemDrawSelected);
      if FocusFrame then
        Include(State, ListItemDrawFocused);
      if Index = FDropTarget then
        Include(State, ListItemDrawDropTarget);
      if not Enabled then
        Include(State, ListItemDrawDisabled);
      FOnDrawItem(Self, Inner, Index, Cell, State);
      Continue;
    end;
    Room := CheckRoom;
    if Room > 0 then
    begin
      DrawCheckMark(Inner, CheckBoxBounds(Index), CheckStates[Item.Checked], Enabled);
      Cell.Left := Cell.Left + Room;
    end;
    case FViewMode of
      ViewDetails:
        begin
          { Scrolled sideways: the row from where its first column is. }
          Cell.Left := Cell.Left - ScrollLeftPixels;
          if Cell.Right < Cell.Left + ColumnsWidth then
            Cell.Right := Cell.Left + ColumnsWidth;
          RowWidths := Copy(Widths);
          if (Room > 0) and (Length(RowWidths) > 0) then
            RowWidths[0] := RowWidths[0] - Room;
          PaintAlignedDetailsRow(Inner, Item, Cell, RowWidths, FAlignments, Highlighted, FocusFrame, FIconsInDetails);
        end;
      ViewList, ViewSmallIcons: PaintSmallIconItem(Inner, Item, Cell, Highlighted, FocusFrame);
      ViewLargeIcons: PaintLargeIconItem(Inner, Item, Cell, Highlighted, FocusFrame, Index <> FEditIndex);
    end;
  end;
  if FGridLines and (FViewMode = ViewDetails) then
    PaintGridLines(Inner, Shown, Widths);
  if FOwnerData and (FCachedCount > OwnerDataCacheLimit) then
    TrimItemCache(FirstShown, LastShown);
end;

{ The program's rows made for showing are let go again, but for those
  near the ones shown, the selected ones and the focused one (a list
  scrolled from end to end would otherwise keep every row). }
procedure TListViewBase.TrimItemCache(FirstShown, LastShown: LongInt);
var
  Index: LongInt;
  Item: TListItem;
begin
  for Index := 0 to FItems.Count - 1 do
  begin
    Item := TListItem(FItems[Index]);
    if (Item = nil) or Item.Selected or Item.Checked or (Index = FItemIndex) or (Index = FAnchor) or
       (Index = FEditIndex) or ((Index >= FirstShown - OwnerDataCacheMargin) and
       (Index <= LastShown + OwnerDataCacheMargin)) then
      Continue;
    Item.Free;
    FItems[Index] := nil;
    Dec(FCachedCount);
  end;
end;

end.
