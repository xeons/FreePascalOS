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
  The desktop's icons as a control over the wallpaper (the window paints
  the wallpaper through OnPaintBackground).

  The items (Desktop.DesktopFolder) stand where Desktop.IconArrangement
  puts them, drawn by Desktop.IconPainting. The mouse: a click selects an
  icon (Ctrl adds or takes it away, Shift selects from the anchor to
  it), a double click opens it, a press on the wallpaper and a drag
  draw a rubber band selecting what it touches, the right button opens
  the menu of the selection or of the desktop. Dragging icons carries
  their files (a file list) to any program or folder; let go on the
  desktop they move there (to the grid's nearest free cell with Align to
  grid). Files dropped from elsewhere (or icons onto a folder, the
  recycle bin or a program) are handed to the window (OnDropFiles) with
  what the drop means (Desktop.DropRules). Ctrl with the wheel changes
  the icons' size. The keyboard: the arrows go to the nearest icon that
  way (Shift adds it), typing a name's first letters goes to it, Ctrl+A
  selects every icon, Enter opens; the rest goes to the window
  (OnCommandKey). Resting on an icon shows its tooltip: its type, size
  and date. F2 (BeginRename) puts an edit box over the caption.
}
unit Desktop.IconView;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.DragData,
  Controls.ListEditing,
  Controls.TypeAhead,
  Desktop.DesktopItems,
  Desktop.IconArrangement,
  Desktop.IconSettings,
  Desktop.DropRules;

type
  TDesktopIconView = class;
  TIconViewEvent = procedure(Sender: TDesktopIconView) of object;
  TIconMenuEvent = procedure(Sender: TDesktopIconView; OnItem: Boolean; X, Y: LongInt) of object;
  TIconKeyEvent = procedure(Sender: TDesktopIconView; Code, Modifiers: LongWord; var Handled: Boolean) of object;
  { Files dropped: on item Target (-1: the desktop) at (X, Y) (logical
    units of the icon area), doing Effect. }
  TIconDropEvent = procedure(Sender: TDesktopIconView; Paths: TStrings; Target: LongInt; Effect: TDropEffect;
    X, Y: LongInt) of object;
  TIconRenameEvent = procedure(Sender: TDesktopIconView; Index: LongInt; const NewName: string) of object;
  TIconPaintEvent = procedure(Sender: TDesktopIconView; var Canvas: TCanvas) of object;
  TLongIntArray = array of LongInt;

  TDesktopIconView = class(TControl)
  private
    FShowsIcons: Boolean;
    FItems: TDesktopItems;
    FPoints: TIconPoints;
    FSelected: array of Boolean;
    FFocus: LongInt;
    FAnchor: LongInt;
    FHot: LongInt;
    FDropTarget: LongInt;
    FCutKeys: TStringList;
    { The places said last (TellPlaces), NAME=SAID. }
    FSaidPlaces: TStringList;
    FOptions: TDesktopIconOptions;
    FPlaces: TSavedPlaces;
    { Logical units of the window: what the taskbar leaves. }
    FIconArea: TRectangle;
    FPressIndex: LongInt;
    FPressX: LongInt;
    FPressY: LongInt;
    FPressed: Boolean;
    FDragging: Boolean;
    { A click on one of several selected icons selects it alone when let
      go without a drag. }
    FSelectOnRelease: Boolean;
    FBanding: Boolean;
    FBand: TRectangle;
    FBandKeeps: array of Boolean;
    FTypeAhead: TTypeAhead;
    FEditor: TCaptionEditor;
    FRenameIndex: LongInt;
    FOnOpen: TIconViewEvent;
    FOnMenu: TIconMenuEvent;
    FOnCommandKey: TIconKeyEvent;
    FOnDropFiles: TIconDropEvent;
    FOnRenamed: TIconRenameEvent;
    FOnPaintBackground: TIconPaintEvent;
    FOnSizeChanged: TIconViewEvent;
    function Grid: TIconGrid;
    function IconPixels: LongInt;
    function CellPixels(Index: LongInt): TRectangle;
    function ItemAt(X, Y: LongInt): LongInt;
    function HitBox(Index: LongInt): TRectangle;
    function ItemName(Index: LongInt): string;
    procedure InvalidateArea(const Area: TRectangle);
    procedure InvalidateItem(Index: LongInt);
    procedure SelectOnly(Index: LongInt);
    procedure SelectRange(First, Last: LongInt; Keep: Boolean);
    procedure SetHot(Index: LongInt);
    procedure UpdateBand(X, Y: LongInt);
    procedure MoveFocus(DeltaX, DeltaY: LongInt; Extend: Boolean);
    procedure StartDragging;
    function DragPaths(out Paths: TStringList): Boolean;
    function DropTargetKind(Index: LongInt): TDesktopDropTarget;
    procedure MoveSelectedBy(DeltaX, DeltaY: LongInt);
    procedure RenameDone(Sender: TCaptionEditor; Accepted: Boolean);
    function Renaming: Boolean;
    procedure SavePlaces;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerLeave; override;
    procedure Wheel(Steps: LongInt); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure ContextMenu(X, Y: LongInt; FromKeyboard: Boolean); override;
    function DragOver(Data: TDragData; X, Y: LongInt; Modifiers: LongWord): TDropEffect; override;
    procedure DragLeave; override;
    procedure DragDrop(Data: TDragData; X, Y: LongInt; Effect: TDropEffect); override;
  public
    constructor CreateView(AParent: TControl; ShowsIcons: Boolean);
    destructor Destroy; override;
    function HintAt(X, Y: LongInt; out Area: TRectangle): string; override;
    { Reads the items and the settings again and places the icons. }
    procedure Reload;
    { Places the icons again (the area or the options changed). }
    procedure Arrange;
    procedure SetIconArea(const Area: TRectangle);
    procedure SetOptions(const Options: TDesktopIconOptions);
    { Every icon placed by the order (Sort by): their places forgotten. }
    procedure SortNow(Key: TDesktopSortKey);
    procedure AlignNow;
    procedure SelectAll;
    procedure SelectKey(const Key: string);
    procedure ClearSelection;
    function SelectedCount: LongInt;
    function SelectedIndices: TLongIntArray;
    { The selected items' paths (files and folders only). }
    procedure SelectedPaths(Paths: TStrings);
    function FocusedIndex: LongInt;
    { Item Index's place (logical, the icon area's). }
    function ItemPoint(Index: LongInt): TIconPoint;
    { The files cut to the clipboard (drawn faded). }
    procedure SetCutPaths(Paths: TStrings);
    { Files that will appear at (X, Y) (logical, the icon area's): they
      are placed there when they do. }
    procedure PlaceComing(const Names: TStrings; X, Y: LongInt);
    procedure BeginRename(Index: LongInt);
    { Says where the icons are (place icon-KEY X Y) and what is selected. }
    procedure TellPlaces;
    { The pixel place of item Index's picture's middle in the window. }
    function ItemCenter(Index: LongInt): TPoint;
    property Items: TDesktopItems read FItems;
    property Options: TDesktopIconOptions read FOptions;
    property IconArea: TRectangle read FIconArea;
    property OnOpen: TIconViewEvent read FOnOpen write FOnOpen;
    property OnMenu: TIconMenuEvent read FOnMenu write FOnMenu;
    property OnCommandKey: TIconKeyEvent read FOnCommandKey write FOnCommandKey;
    property OnDropFiles: TIconDropEvent read FOnDropFiles write FOnDropFiles;
    property OnRenamed: TIconRenameEvent read FOnRenamed write FOnRenamed;
    property OnPaintBackground: TIconPaintEvent read FOnPaintBackground write FOnPaintBackground;
    { Ctrl with the wheel changed the size (the options are to be kept). }
    property OnSizeChanged: TIconViewEvent read FOnSizeChanged write FOnSizeChanged;
  end;

implementation

uses
  Abi.SystemCalls,
  Sys.Time,
  Sys.Files,
  Sys.LocalTime,
  Drawing.Colors,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.InputMetrics,
  Controls.Keys,
  Controls.Text,
  Controls.FileLists,
  Controls.FileNames,
  Controls.FolderListing,
  Controls.OutlinedParts,
  Desktop.IconPainting,
  Desktop.DesktopFolder,
  Desktop.Programs,
  Desktop.Report;

const
  { A private format: icons with no files (programs, the system's) moved
    on the desktop. }
  DesktopIconsFormat = 'desktop-icons';

{ --- TDesktopIconView --- }

constructor TDesktopIconView.CreateView(AParent: TControl; ShowsIcons: Boolean);
begin
  inherited Create(AParent);
  FShowsIcons := ShowsIcons;
  FFocus := -1;
  FAnchor := -1;
  FHot := -1;
  FDropTarget := -1;
  FPressIndex := -1;
  FRenameIndex := -1;
  FCutKeys := TStringList.Create;
  FCutKeys.Sorted := True;
  FSaidPlaces := TStringList.Create;
  FOptions := DefaultDesktopIconOptions;
  ResetTypeAhead(FTypeAhead);
  ShowHint := True;
  CanFocus := True;
end;

destructor TDesktopIconView.Destroy;
begin
  FCutKeys.Free;
  FSaidPlaces.Free;
  inherited Destroy;
end;

function TDesktopIconView.Grid: TIconGrid;
var
  Width: LongInt;
  Height: LongInt;
begin
  Width := RectangleWidth(FIconArea);
  Height := RectangleHeight(FIconArea);
  if (Width <= 0) or (Height <= 0) then
  begin
    Width := Unscaled(RectangleWidth(PixelBounds));
    Height := Unscaled(RectangleHeight(PixelBounds));
  end;
  Result := MakeIconGrid(Width, Height, FOptions.IconSize);
end;

function TDesktopIconView.IconPixels: LongInt;
begin
  Result := Scaled(FOptions.IconSize);
end;

function TDesktopIconView.CellPixels(Index: LongInt): TRectangle;
var
  Cells: TIconGrid;
begin
  Cells := Grid;
  Result := MakeRectangle(Scaled(FIconArea.Left + FPoints[Index].X), Scaled(FIconArea.Top + FPoints[Index].Y),
    Scaled(Cells.CellWidth), Scaled(Cells.CellHeight));
end;

function TDesktopIconView.HitBox(Index: LongInt): TRectangle;
var
  Cell: TRectangle;
  Caption: TRectangle;
begin
  Cell := CellPixels(Index);
  Result := IconPictureBox(Cell, IconPixels);
  Caption := IconCaptionBox(Cell, IconPixels, FItems[Index].Caption, FSelected[Index]);
  if Caption.Left < Result.Left then
    Result.Left := Caption.Left;
  if Caption.Right > Result.Right then
    Result.Right := Caption.Right;
  Result.Bottom := Caption.Bottom;
  Result := InflateRectangle(Result, Scaled(3));
end;

function TDesktopIconView.ItemAt(X, Y: LongInt): LongInt;
var
  Index: LongInt;
begin
  Result := -1;
  if not FShowsIcons or not FOptions.ShowIcons then
    Exit;
  { The selected ones are drawn last (on top): looked at first. }
  for Index := High(FItems) downto 0 do
    if FSelected[Index] and RectangleContainsPoint(HitBox(Index), X, Y) then
      Exit(Index);
  for Index := High(FItems) downto 0 do
    if RectangleContainsPoint(HitBox(Index), X, Y) then
      Exit(Index);
end;

function TDesktopIconView.ItemName(Index: LongInt): string;
begin
  Result := FItems[Index].Caption;
end;

procedure TDesktopIconView.InvalidateArea(const Area: TRectangle);
begin
  if Host <> nil then
    Host.InvalidatePixels(OffsetRectangle(Area, PixelBounds.Left, PixelBounds.Top));
end;

procedure TDesktopIconView.InvalidateItem(Index: LongInt);
var
  Box: TRectangle;
begin
  if (Index < 0) or (Index > High(FItems)) then
    Exit;
  { A selected caption shows whole and may reach below its cell. }
  Box := CellPixels(Index);
  Box.Bottom := Box.Bottom + 6 * TextHeight(ControlFace);
  InvalidateArea(InflateRectangle(Box, Scaled(4)));
end;

{ --- reading and placing --- }

procedure TDesktopIconView.Reload;
var
  OldSelected: TStringList;
  OldFocus: string;
  Index: LongInt;
begin
  OldSelected := TStringList.Create;
  try
    for Index := 0 to High(FItems) do
      if FSelected[Index] then
        OldSelected.Add(FItems[Index].Key);
    OldFocus := '';
    if (FFocus >= 0) and (FFocus <= High(FItems)) then
      OldFocus := FItems[FFocus].Key;
    if FShowsIcons then
      FItems := ReadDesktopItems(FOptions.SystemIcons)
    else
      FItems := nil;
    SortDesktopItems(FItems, FOptions.SortKey);
    FSelected := nil;
    SetLength(FSelected, Length(FItems));
    FFocus := -1;
    for Index := 0 to High(FItems) do
    begin
      FSelected[Index] := OldSelected.IndexOf(FItems[Index].Key) >= 0;
      if FItems[Index].Key = OldFocus then
        FFocus := Index;
    end;
  finally
    OldSelected.Free;
  end;
  FHot := -1;
  FPlaces := ReadIconPlaces;
  Arrange;
end;

procedure TDesktopIconView.Arrange;
var
  Keys: array of string;
  Index: LongInt;
  Before: TSavedPlaces;
  PlacesChanged: Boolean;
begin
  Keys := nil;
  SetLength(Keys, Length(FItems));
  for Index := 0 to High(FItems) do
    Keys[Index] := FItems[Index].Key;
  FPoints := ArrangeIcons(Keys, FPlaces, Grid, FOptions.AutoArrange, FOptions.AlignToGrid);
  { New icons keep the place they were given; gone ones are forgotten. }
  if not FOptions.AutoArrange then
  begin
    Before := FPlaces;
    FPlaces := nil;
    for Index := 0 to High(FItems) do
      SetSavedPlace(FPlaces, Keys[Index], FPoints[Index]);
    PlacesChanged := Length(Before) <> Length(FPlaces);
    for Index := 0 to High(FPlaces) do
      if not PlacesChanged and ((Before[Index].Key <> FPlaces[Index].Key) or (Before[Index].X <> FPlaces[Index].X) or
         (Before[Index].Y <> FPlaces[Index].Y)) then
        PlacesChanged := True;
    if PlacesChanged then
      SavePlaces;
  end;
  Invalidate;
  TellPlaces;
end;

procedure TDesktopIconView.SavePlaces;
begin
  if FShowsIcons then
    WriteIconPlaces(FPlaces);
end;

procedure TDesktopIconView.SetIconArea(const Area: TRectangle);
begin
  if (Area.Left = FIconArea.Left) and (Area.Top = FIconArea.Top) and (Area.Right = FIconArea.Right) and
     (Area.Bottom = FIconArea.Bottom) then
    Exit;
  FIconArea := Area;
  Arrange;
end;

procedure TDesktopIconView.SetOptions(const Options: TDesktopIconOptions);
var
  ReadAgain: Boolean;
  OldGrid: TIconGrid;
begin
  ReadAgain := (Options.SystemIcons <> FOptions.SystemIcons) or (Options.SortKey <> FOptions.SortKey);
  OldGrid := Grid;
  FOptions := Options;
  { Another size: the icons keep their columns and rows. }
  FPlaces := RemapPlaces(FPlaces, OldGrid, Grid);
  if (OldGrid.CellWidth <> Grid.CellWidth) or (OldGrid.CellHeight <> Grid.CellHeight) then
    SavePlaces;
  if ReadAgain then
    Reload
  else
    Arrange;
end;

procedure TDesktopIconView.SortNow(Key: TDesktopSortKey);
var
  Index: LongInt;
  Cells: TIconGrid;
begin
  FOptions.SortKey := Key;
  SortDesktopItems(FItems, Key);
  FPlaces := nil;
  Cells := Grid;
  for Index := 0 to High(FItems) do
    SetSavedPlace(FPlaces, FItems[Index].Key, CellPoint(Cells, Index));
  SavePlaces;
  Reload;
end;

procedure TDesktopIconView.AlignNow;
var
  Index: LongInt;
  Cells: TIconGrid;
begin
  Cells := Grid;
  for Index := 0 to High(FPlaces) do
  begin
    FPlaces[Index].X := SnapToGrid(Cells, IconPointOf(FPlaces[Index].X, FPlaces[Index].Y)).X;
    FPlaces[Index].Y := SnapToGrid(Cells, IconPointOf(FPlaces[Index].X, FPlaces[Index].Y)).Y;
  end;
  SavePlaces;
  Arrange;
end;

procedure TDesktopIconView.PlaceComing(const Names: TStrings; X, Y: LongInt);
var
  Index: LongInt;
  Cells: TIconGrid;
  Point: TIconPoint;
begin
  Cells := Grid;
  for Index := 0 to Names.Count - 1 do
  begin
    Point.X := X + (Index div Cells.Rows) * Cells.CellWidth;
    Point.Y := Y + (Index mod Cells.Rows) * Cells.CellHeight;
    SetSavedPlace(FPlaces, FileItemKey(Names[Index]), KeepInArea(Cells, Point));
  end;
  SavePlaces;
end;

{ --- selection --- }

procedure TDesktopIconView.SelectOnly(Index: LongInt);
var
  Item: LongInt;
begin
  for Item := 0 to High(FItems) do
    if FSelected[Item] <> (Item = Index) then
    begin
      FSelected[Item] := Item = Index;
      InvalidateItem(Item);
    end;
  if Index >= 0 then
  begin
    InvalidateItem(FFocus);
    FFocus := Index;
    FAnchor := Index;
    InvalidateItem(Index);
  end;
end;

procedure TDesktopIconView.SelectRange(First, Last: LongInt; Keep: Boolean);
var
  Item: LongInt;
  Low_: LongInt;
  High_: LongInt;
begin
  Low_ := First;
  High_ := Last;
  if Low_ > High_ then
  begin
    Low_ := Last;
    High_ := First;
  end;
  for Item := 0 to High(FItems) do
    if (Item >= Low_) and (Item <= High_) then
    begin
      FSelected[Item] := True;
      InvalidateItem(Item);
    end
    else if not Keep and FSelected[Item] then
    begin
      FSelected[Item] := False;
      InvalidateItem(Item);
    end;
end;

procedure TDesktopIconView.ClearSelection;
begin
  SelectOnly(-1);
end;

procedure TDesktopIconView.SelectAll;
var
  Item: LongInt;
begin
  for Item := 0 to High(FItems) do
    FSelected[Item] := True;
  Invalidate;
  Say('selected ' + IntToStr(SelectedCount));
end;

procedure TDesktopIconView.SelectKey(const Key: string);
var
  Index: LongInt;
begin
  Index := IndexOfItemKey(FItems, Key);
  if Index >= 0 then
    SelectOnly(Index);
end;

function TDesktopIconView.SelectedCount: LongInt;
var
  Item: LongInt;
begin
  Result := 0;
  for Item := 0 to High(FItems) do
    if FSelected[Item] then
      Inc(Result);
end;

function TDesktopIconView.SelectedIndices: TLongIntArray;
var
  Item: LongInt;
begin
  Result := nil;
  for Item := 0 to High(FItems) do
    if FSelected[Item] then
      Insert(Item, Result, Length(Result));
end;

procedure TDesktopIconView.SelectedPaths(Paths: TStrings);
var
  Item: LongInt;
begin
  for Item := 0 to High(FItems) do
    if FSelected[Item] and IsFileItem(FItems[Item]) then
      Paths.Add(FItems[Item].Path);
end;

function TDesktopIconView.FocusedIndex: LongInt;
var
  Index: LongInt;
begin
  Result := FFocus;
  if (Result >= 0) and (Result <= High(FItems)) and FSelected[Result] then
    Exit;
  Result := -1;
  for Index := 0 to High(FItems) do
    if FSelected[Index] then
    begin
      FFocus := Index;
      Exit(Index);
    end;
end;

function TDesktopIconView.ItemPoint(Index: LongInt): TIconPoint;
begin
  Result := FPoints[Index];
end;

procedure TDesktopIconView.SetCutPaths(Paths: TStrings);
var
  Index: LongInt;
begin
  FCutKeys.Clear;
  if Paths <> nil then
    for Index := 0 to Paths.Count - 1 do
      if ParentFolderOf(Paths[Index]) = DesktopFolderPath then
        FCutKeys.Add(FileItemKey(LastPartOf(Paths[Index])));
  Invalidate;
end;

procedure TDesktopIconView.SetHot(Index: LongInt);
begin
  if Index = FHot then
    Exit;
  InvalidateItem(FHot);
  FHot := Index;
  InvalidateItem(FHot);
end;

{ --- painting --- }

procedure TDesktopIconView.Paint(var Canvas: TCanvas);
var
  Index: LongInt;
  Look: TIconLook;
  Pass: LongInt;
begin
  if Assigned(FOnPaintBackground) then
    FOnPaintBackground(Self, Canvas);
  if not FShowsIcons or not FOptions.ShowIcons then
    Exit;
  { The selected icons last, so a caption shown whole is over the
    icons under it. }
  for Pass := 0 to 1 do
    for Index := 0 to High(FItems) do
    begin
      if FSelected[Index] <> (Pass = 1) then
        Continue;
      Look := Default(TIconLook);
      { Its caption is in the edit box. }
      Look.CaptionHidden := (Index = FRenameIndex) and Renaming;
      Look.Selected := FSelected[Index];
      Look.Hot := (Index = FHot) or (Index = FDropTarget);
      Look.Focused := (Index = FFocus) and Focused;
      Look.Faded := FCutKeys.IndexOf(FItems[Index].Key) >= 0;
      PaintDesktopIcon(Canvas, FItems[Index], CellPixels(Index), IconPixels, Look);
    end;
  if FBanding then
  begin
    FillRectangle(Canvas, FBand, WithAlpha(Theme.Accent, 60));
    DrawRectangleOutline(Canvas, FBand, WithAlpha(Theme.Accent, 220));
  end;
end;

function TDesktopIconView.ItemCenter(Index: LongInt): TPoint;
var
  Picture: TRectangle;
begin
  Picture := IconPictureBox(CellPixels(Index), IconPixels);
  Result.X := (Picture.Left + Picture.Right) div 2;
  Result.Y := (Picture.Top + Picture.Bottom) div 2;
end;

procedure TDesktopIconView.TellPlaces;
var
  Window: TWindow;
  Index: LongInt;
  Center: TPoint;
  Name: string;
  Said: string;
begin
  if not FShowsIcons or not FOptions.ShowIcons or (Host = nil) then
    Exit;
  Window := TWindow(Host.OwnerWindow);
  { Only the places that changed: the log is read over a serial line. }
  for Index := 0 to High(FItems) do
  begin
    Center := ItemCenter(Index);
    if FItems[Index].Kind = DesktopItemProgram then
      Name := 'icon-' + DesktopPrograms[FItems[Index].ProgramIndex].Command
    else
      Name := 'icon-' + StringReplace(FItems[Index].Key, ' ', '_', [rfReplaceAll]);
    Said := Format('%d %d %d %d', [Window.ScreenLeft, Window.ScreenTop, Center.X + PixelBounds.Left,
      Center.Y + PixelBounds.Top]);
    if FSaidPlaces.Values[Name] = Said then
      Continue;
    FSaidPlaces.Values[Name] := Said;
    SayPlace(Name, Window, Center.X + PixelBounds.Left, Center.Y + PixelBounds.Top);
  end;
end;

{ --- the mouse --- }

procedure TDesktopIconView.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Index: LongInt;
  Modifiers: LongWord;
begin
  if Renaming then
    FEditor.StopEditing(True);
  SetFocus;
  Modifiers := HeldModifiers;
  Index := ItemAt(X, Y);
  if Button = ButtonRight then
  begin
    if Index < 0 then
      ClearSelection
    else if not FSelected[Index] then
      SelectOnly(Index);
    Exit;
  end;
  if Button <> ButtonLeft then
    Exit;
  if (ClickCount >= 2) and (Index >= 0) and (Index = FPressIndex) then
  begin
    FPressed := False;
    SelectOnly(Index);
    if Assigned(FOnOpen) then
      FOnOpen(Self);
    Exit;
  end;
  FPressIndex := Index;
  FPressX := X;
  FPressY := Y;
  FPressed := True;
  FDragging := False;
  FSelectOnRelease := False;
  if Index >= 0 then
  begin
    if (Modifiers and ModifierControl) <> 0 then
    begin
      FSelected[Index] := not FSelected[Index];
      FFocus := Index;
      FAnchor := Index;
      InvalidateItem(Index);
    end
    else if ((Modifiers and ModifierShift) <> 0) and (FAnchor >= 0) and (FAnchor <= High(FItems)) then
    begin
      SelectRange(FAnchor, Index, False);
      FFocus := Index;
    end
    else if not FSelected[Index] then
      SelectOnly(Index)
    else
    begin
      FFocus := Index;
      FSelectOnRelease := SelectedCount > 1;
      Invalidate;
    end;
    Exit;
  end;
  { On the wallpaper: a rubber band (Ctrl or Shift keep the selection). }
  if (Modifiers and (ModifierControl or ModifierShift)) = 0 then
    ClearSelection;
  FBandKeeps := Copy(FSelected, 0, Length(FSelected));
  FBanding := False;
end;

procedure TDesktopIconView.UpdateBand(X, Y: LongInt);
var
  Common: TRectangle;
  Index: LongInt;
  Inside: Boolean;
begin
  InvalidateArea(InflateRectangle(FBand, Scaled(2)));
  FBand.Left := FPressX;
  FBand.Right := X;
  if FBand.Left > FBand.Right then
  begin
    FBand.Left := X;
    FBand.Right := FPressX;
  end;
  FBand.Top := FPressY;
  FBand.Bottom := Y;
  if FBand.Top > FBand.Bottom then
  begin
    FBand.Top := Y;
    FBand.Bottom := FPressY;
  end;
  InvalidateArea(InflateRectangle(FBand, Scaled(2)));
  for Index := 0 to High(FItems) do
  begin
    Inside := IntersectRectangles(HitBox(Index), FBand, Common);
    if (Index <= High(FBandKeeps)) and FBandKeeps[Index] then
      Inside := True;
    if Inside <> FSelected[Index] then
    begin
      FSelected[Index] := Inside;
      InvalidateItem(Index);
    end;
  end;
end;

procedure TDesktopIconView.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Far: Boolean;
begin
  if not FPressed then
  begin
    SetHot(ItemAt(X, Y));
    Exit;
  end;
  Far := (Abs(X - FPressX) > Scaled(DragThreshold)) or (Abs(Y - FPressY) > Scaled(DragThreshold));
  if FPressIndex >= 0 then
  begin
    if Far and not FDragging then
      StartDragging;
    Exit;
  end;
  if Far or FBanding then
  begin
    FBanding := True;
    UpdateBand(X, Y);
  end;
end;

procedure TDesktopIconView.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if FSelectOnRelease and FPressed and not FDragging and (FPressIndex >= 0) and (FPressIndex <= High(FItems)) then
    SelectOnly(FPressIndex);
  FSelectOnRelease := False;
  if FBanding then
  begin
    FBanding := False;
    InvalidateArea(InflateRectangle(FBand, Scaled(2)));
    Say('selected ' + IntToStr(SelectedCount));
  end;
  FPressed := False;
end;

procedure TDesktopIconView.PointerLeave;
begin
  SetHot(-1);
end;

procedure TDesktopIconView.Wheel(Steps: LongInt);
var
  OldGrid: TIconGrid;
  Size: LongInt;
begin
  if (HeldModifiers and ModifierControl) = 0 then
    Exit;
  { The wheel turned away from the user (negative steps) makes them
    larger. }
  Size := NextIconSize(FOptions.IconSize, -Steps);
  if Size = FOptions.IconSize then
    Exit;
  OldGrid := Grid;
  FOptions.IconSize := Size;
  FPlaces := RemapPlaces(FPlaces, OldGrid, Grid);
  Say('icon-size ' + IntToStr(Size));
  Arrange;
  if Assigned(FOnSizeChanged) then
    FOnSizeChanged(Self);
end;

function TDesktopIconView.HintAt(X, Y: LongInt; out Area: TRectangle): string;
var
  Index: LongInt;
  Item: TDesktopItem;
  Local: TLocalTime;
begin
  Area := MakeRectangle(0, 0, 0, 0);
  Result := '';
  if FPressed or Renaming then
    Exit;
  Index := ItemAt(X, Y);
  if Index < 0 then
    Exit;
  Area := HitBox(Index);
  Item := FItems[Index];
  Result := Item.Caption;
  if Item.Kind = DesktopItemProgram then
  begin
    if (Item.ProgramIndex >= 0) then
      Result := Result + #10 + DesktopPrograms[Item.ProgramIndex].Description;
    Exit;
  end;
  Result := Result + #10 + 'Type: ' + Item.TypeText;
  if Item.IsLink then
    Result := Result + #10 + 'Location: ' + Item.LinkTarget;
  if Item.Kind = DesktopItemFile then
    Result := Result + #10 + 'Size: ' + SizeText(Item.SizeInBytes);
  if Item.ModificationTime > 0 then
  begin
    DecodeLocalTime(Item.ModificationTime, Local);
    Result := Result + #10 + Format('Date modified: %d-%.2d-%.2d %.2d:%.2d', [Local.DateTime.Year,
      Local.DateTime.Month, Local.DateTime.Day, Local.DateTime.Hour, Local.DateTime.Minute]);
  end;
end;

procedure TDesktopIconView.ContextMenu(X, Y: LongInt; FromKeyboard: Boolean);
var
  OnItem: Boolean;
  Center: TPoint;
begin
  OnItem := SelectedCount > 0;
  if FromKeyboard and OnItem and (FocusedIndex >= 0) then
  begin
    Center := ItemCenter(FocusedIndex);
    X := Center.X;
    Y := Center.Y;
  end;
  if Assigned(FOnMenu) then
    FOnMenu(Self, OnItem, X, Y);
end;

{ --- the keyboard --- }

procedure TDesktopIconView.MoveFocus(DeltaX, DeltaY: LongInt; Extend: Boolean);
var
  Index: LongInt;
  Best: LongInt;
  BestScore: Int64;
  Score: Int64;
  Along: LongInt;
  Across: LongInt;
  Here: TIconPoint;
begin
  if Length(FItems) = 0 then
    Exit;
  if (FFocus < 0) or (FFocus > High(FItems)) then
  begin
    SelectOnly(0);
    Exit;
  end;
  Here := FPoints[FFocus];
  Best := -1;
  BestScore := High(Int64);
  for Index := 0 to High(FItems) do
  begin
    if Index = FFocus then
      Continue;
    Along := (FPoints[Index].X - Here.X) * DeltaX + (FPoints[Index].Y - Here.Y) * DeltaY;
    Across := Abs((FPoints[Index].X - Here.X) * DeltaY) + Abs((FPoints[Index].Y - Here.Y) * DeltaX);
    if Along <= 0 then
      Continue;
    Score := Int64(Along) + 4 * Int64(Across);
    if Score < BestScore then
    begin
      BestScore := Score;
      Best := Index;
    end;
  end;
  if Best < 0 then
    Exit;
  if Extend then
  begin
    FSelected[Best] := True;
    InvalidateItem(FFocus);
    FFocus := Best;
    InvalidateItem(Best);
  end
  else
    SelectOnly(Best);
end;

function TDesktopIconView.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
var
  Handled: Boolean;
  Found: LongInt;
  Extend: Boolean;
begin
  Result := True;
  Extend := (Modifiers and ModifierShift) <> 0;
  if (Code = KeyArrowLeft) or (Code = KeyArrowRight) or (Code = KeyArrowUp) or (Code = KeyArrowDown) then
  begin
    case Code of
      KeyArrowLeft: MoveFocus(-1, 0, Extend);
      KeyArrowRight: MoveFocus(1, 0, Extend);
      KeyArrowUp: MoveFocus(0, -1, Extend);
    else
      MoveFocus(0, 1, Extend);
    end;
    Exit;
  end;
  if (Code = KeyA) and ((Modifiers and ModifierControl) <> 0) then
  begin
    SelectAll;
    Exit;
  end;
  if IsEnterKey(Code) and ((Modifiers and ModifierAlt) = 0) then
  begin
    if (SelectedCount > 0) and Assigned(FOnOpen) then
      FOnOpen(Self);
    Exit;
  end;
  Handled := False;
  if Assigned(FOnCommandKey) then
    FOnCommandKey(Self, Code, Modifiers, Handled);
  if Handled then
    Exit;
  { Typing a name's first letters goes to it. }
  if (Character >= 32) and ((Modifiers and (ModifierControl or ModifierAlt)) = 0) and (Length(FItems) > 0) then
  begin
    Found := TypeAheadFind(FTypeAhead, Character, UptimeMilliseconds, FFocus, Length(FItems), @ItemName);
    if Found >= 0 then
      SelectOnly(Found);
    Exit;
  end;
  Result := False;
end;

{ --- dragging --- }

function TDesktopIconView.DragPaths(out Paths: TStringList): Boolean;
begin
  Paths := TStringList.Create;
  SelectedPaths(Paths);
  Result := Paths.Count > 0;
end;

procedure TDesktopIconView.StartDragging;
var
  Paths: TStringList;
  Data: TDragData;
begin
  FDragging := True;
  FPressed := False;
  if DragPaths(Paths) then
    Data := TDragData.Create(DragFormatFileList, EncodeFileList(FileListCopy, Paths), Self)
  else
    Data := TDragData.Create(DesktopIconsFormat, '', Self);
  Paths.Free;
  Say('drag-start ' + IntToStr(SelectedCount));
  BeginDrag(Data);
end;

function TDesktopIconView.DropTargetKind(Index: LongInt): TDesktopDropTarget;
begin
  if Index < 0 then
    Exit(DropOnDesktop);
  case FItems[Index].Kind of
    DesktopItemTrash: Result := DropOnTrash;
    DesktopItemProgram: Result := DropOnProgram;
    DesktopItemFolder, DesktopItemHome: Result := DropOnFolder;
  else
    if FItems[Index].Executable then
      Result := DropOnProgram
    else
      Result := DropOnDesktop;
  end;
end;

function FirstVolumeOf(Paths: TStrings): LongWord;
var
  Information: TFileInformation;
begin
  Result := 0;
  if (Paths.Count > 0) and (GetLinkInformation(PChar(Paths[0]), Information) = ErrorNone) then
    Result := Information.VolumeNumber;
end;

function VolumeOfPath(const Path: string): LongWord;
var
  Information: TFileInformation;
begin
  Result := 0;
  if GetFileInformation(PChar(Path), Information) = ErrorNone then
    Result := Information.VolumeNumber;
end;

function TDesktopIconView.DragOver(Data: TDragData; X, Y: LongInt; Modifiers: LongWord): TDropEffect;
var
  Index: LongInt;
  Paths: TStringList;
  Action: TFileListAction;
  Target: TDesktopDropTarget;
  Folder: string;
  Own: Boolean;
begin
  Result := DropNone;
  if not FShowsIcons then
    Exit;
  Own := Data.Source = Self;
  Index := ItemAt(X, Y);
  { Over itself: the desktop under it. }
  if Own and (Index >= 0) and FSelected[Index] then
    Index := -1;
  Target := DropTargetKind(Index);
  if (Index >= 0) and (Target = DropOnDesktop) then
  begin
    Index := -1;
    Target := DropOnDesktop;
  end;
  if FDropTarget <> Index then
  begin
    InvalidateItem(FDropTarget);
    FDropTarget := Index;
    InvalidateItem(FDropTarget);
  end;
  if Data.Format = DesktopIconsFormat then
  begin
    if Own and (Index < 0) then
      Result := DropMove;
    Exit;
  end;
  if Data.Format <> DragFormatFileList then
    Exit;
  Paths := TStringList.Create;
  try
    if not DecodeFileList(Data.Text, Action, Paths) or (Paths.Count = 0) then
      Exit;
    case Target of
      DropOnFolder:
        Folder := FItems[Index].Path;
    else
      Folder := DesktopFolderPath;
    end;
    { The desktop's own icons let go on the desktop move there. }
    if Own and (Target = DropOnDesktop) then
    begin
      if (Modifiers and ModifierControl) <> 0 then
        Result := DropCopy
      else
        Result := DropMove;
      Exit;
    end;
    if (Target in [DropOnDesktop, DropOnFolder]) and not CanDropInto(Paths, Folder) and
       ((Modifiers and (ModifierControl or ModifierAlt)) = 0) then
      Exit;
    Result := DesktopDropEffect(Target, FirstVolumeOf(Paths) = VolumeOfPath(Folder),
      (Modifiers and ModifierControl) <> 0, (Modifiers and ModifierShift) <> 0, (Modifiers and ModifierAlt) <> 0);
  finally
    Paths.Free;
  end;
end;

procedure TDesktopIconView.DragLeave;
begin
  InvalidateItem(FDropTarget);
  FDropTarget := -1;
end;

procedure TDesktopIconView.MoveSelectedBy(DeltaX, DeltaY: LongInt);
var
  Keys: array of string;
  Order: array of LongInt;
  Points: TIconPoints;
  Cells: TIconGrid;
  Index: LongInt;
  Point: TIconPoint;
  Moved: TSavedPlaces;
  Count: LongInt;
begin
  if FOptions.AutoArrange then
  begin
    Invalidate;
    Exit;
  end;
  Cells := Grid;
  Moved := nil;
  for Index := 0 to High(FItems) do
    if FSelected[Index] then
    begin
      Point.X := FPoints[Index].X + DeltaX;
      Point.Y := FPoints[Index].Y + DeltaY;
      SetSavedPlace(Moved, FItems[Index].Key, KeepInArea(Cells, Point));
    end;
  { Those not moved keep their cells; the moved ones go to theirs, or the
    nearest free one. }
  Keys := nil;
  Order := nil;
  for Index := 0 to High(FItems) do
    if not FSelected[Index] then
    begin
      Insert(FItems[Index].Key, Keys, Length(Keys));
      Insert(Index, Order, Length(Order));
    end;
  for Index := 0 to High(FItems) do
    if FSelected[Index] then
    begin
      Insert(FItems[Index].Key, Keys, Length(Keys));
      Insert(Index, Order, Length(Order));
    end;
  for Index := 0 to High(Moved) do
    SetSavedPlace(FPlaces, Moved[Index].Key, IconPointOf(Moved[Index].X, Moved[Index].Y));
  Points := ArrangeIcons(Keys, FPlaces, Cells, False, FOptions.AlignToGrid);
  Count := 0;
  for Index := 0 to High(Order) do
  begin
    FPoints[Order[Index]] := Points[Index];
    SetSavedPlace(FPlaces, Keys[Index], Points[Index]);
    Inc(Count);
  end;
  SavePlaces;
  Say('moved-icons ' + IntToStr(SelectedCount));
  Invalidate;
  TellPlaces;
end;

procedure TDesktopIconView.DragDrop(Data: TDragData; X, Y: LongInt; Effect: TDropEffect);
var
  Paths: TStringList;
  Action: TFileListAction;
  Index: LongInt;
  Own: Boolean;
  Here: TDropEffect;
begin
  { Where it is let go decides (the pointer may not have been seen there
    before the drop). }
  Here := DragOver(Data, X, Y, HeldModifiers);
  if Here <> DropNone then
    Effect := Here;
  Index := FDropTarget;
  DragLeave;
  FDragging := False;
  Own := Data.Source = Self;
  if Own and (Index < 0) and ((Effect = DropMove) or (Data.Format = DesktopIconsFormat)) then
  begin
    MoveSelectedBy(Unscaled(X - FPressX), Unscaled(Y - FPressY));
    Exit;
  end;
  if Data.Format <> DragFormatFileList then
    Exit;
  Paths := TStringList.Create;
  try
    if DecodeFileList(Data.Text, Action, Paths) and (Paths.Count > 0) and Assigned(FOnDropFiles) then
      FOnDropFiles(Self, Paths, Index, Effect, Unscaled(X) - FIconArea.Left, Unscaled(Y) - FIconArea.Top);
  finally
    Paths.Free;
  end;
end;

{ --- renaming --- }

function TDesktopIconView.Renaming: Boolean;
begin
  Result := (FEditor <> nil) and FEditor.Editing;
end;

procedure TDesktopIconView.BeginRename(Index: LongInt);
var
  Cell: TRectangle;
  Caption: TRectangle;
begin
  if (Index < 0) or (Index > High(FItems)) or not IsFileItem(FItems[Index]) then
    Exit;
  if Renaming then
    FEditor.StopEditing(True);
  SelectOnly(Index);
  if FEditor = nil then
  begin
    FEditor := TCaptionEditor.Create(Self);
    FEditor.OnFinished := @RenameDone;
  end;
  FRenameIndex := Index;
  Cell := CellPixels(Index);
  Caption := IconCaptionBox(Cell, IconPixels, FItems[Index].Caption, False);
  { Placed before it starts, so the text is laid out in its width. }
  FEditor.AssignBounds(Unscaled(Cell.Left) - 8, Unscaled(Caption.Top) - 3, Unscaled(RectangleWidth(Cell)) + 16, 22);
  FEditor.UpdatePixelBounds;
  FEditor.StartEditing(FItems[Index].Caption, FItems[Index].Kind = DesktopItemFile);
  FEditor.UpdatePixelBounds;
  FEditor.Invalidate;
  Say('rename-start ' + FItems[Index].Caption);
  Invalidate;
end;

procedure TDesktopIconView.RenameDone(Sender: TCaptionEditor; Accepted: Boolean);
var
  Index: LongInt;
  NewName: string;
begin
  Index := FRenameIndex;
  NewName := Trim(Sender.Text);
  FRenameIndex := -1;
  if Sender.Focused then
    SetFocus;
  Invalidate;
  if not Accepted then
  begin
    Say('rename-cancelled');
    Exit;
  end;
  if (Index >= 0) and (Index <= High(FItems)) and (NewName <> FItems[Index].Caption) and Assigned(FOnRenamed) then
    FOnRenamed(Self, Index, NewName);
end;

end.
