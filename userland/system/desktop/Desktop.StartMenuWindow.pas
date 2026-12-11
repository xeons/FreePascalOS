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
  The Start menu's window: a frame (glass under the modern theme, its
  pixels translucent) holding the program pane (Desktop.StartProgramPane)
  with the search box under it, and on the right the places
  (Desktop.StartPlacesPane) with the power button under them.

  It takes the keyboard when it opens, the search box focused, and goes
  when another window takes it. Typing searches; the arrows move
  through the column the keys are in (Tab and Left/Right move between
  the programs, the places and the power button; Right on a program
  with a recent item list opens it), Enter acts on what is highlighted
  (the search's top hit when nothing is), Escape steps back (out of a
  list, the search, All Programs) and then closes the menu.

  What it opens goes through Desktop.StartTargets; what the window
  cannot do itself (the taskbar's pins, the network flyout, the Run
  dialog, the properties) it asks its owner for by its events.

  The tests find its parts by the places it says (Desktop.Report):
  start-COMMAND for each program shown, start-category-FOLDER for All
  Programs' folders, start-all-programs, start-search, start-place-KEY
  for the places, start-shutdown for the power button (said each time
  the menu opens), start-power-menu for its arrow, and start-lock,
  start-logoff, start-suspend and start-restart when its menu opens.
}
unit Desktop.StartMenuWindow;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Drawing.Canvas,
  Drawing.Rectangles,
  Controls.Base,
  Controls.Window,
  Controls.EditBox,
  Controls.Menus,
  Controls.ImageList,
  Desktop.StartRows,
  Desktop.StartMenuOptions,
  Desktop.StartProgramPane,
  Desktop.StartPlacesPane,
  Desktop.StartPowerButton,
  Desktop.StartPlaces;

type
  TStartMenuRequest = (RequestConnectTo, RequestRun, RequestProperties);
  TStartMenuRequestEvent = procedure(Request: TStartMenuRequest) of object;
  TTaskbarPinnedQuery = function(const ProgramName: string): Boolean of object;
  TTaskbarPinChange = procedure(const ProgramName: string; Pinned: Boolean) of object;

  TStartKeyArea = (KeysInPrograms, KeysInList, KeysInPlaces, KeysInPower);

  TStartMenuWindow = class(TControlWindow)
  private
    FOptions: TStartMenuOptions;
    FPins: TStringArray;
    FNewPrograms: TStringArray;
    FExpanded: TStringArray;
    FProgramPane: TStartProgramPane;
    FPlacesPane: TStartPlacesPane;
    FSearch: TEditBox;
    FPower: TStartPowerButton;
    FKeys: TStartKeyArea;
    FMenu: TMenuItem;
    FMenuRow: LongInt;
    FMenuPlace: LongInt;
    FMenuEntry: LongInt;
    FPlaceMenu: TPlaceMenu;
    FMenuImages: TImageList;
    FRestingRow: LongInt;
    FClosing: Boolean;
    { The size Prepare chose (logical units). }
    FHeight: LongInt;
    FOnClosed: TControlEvent;
    FOnRequest: TStartMenuRequestEvent;
    FIsTaskbarPinned: TTaskbarPinnedQuery;
    FOnTaskbarPinChanged: TTaskbarPinChange;
    procedure Arrange;
    procedure PaintFrame(Sender: TControl; var Canvas: TCanvas);
    procedure ShowPrograms;
    procedure ShowAllPrograms;
    procedure ShowSearch;
    procedure TellPlaces;
    procedure TellPowerMenuPlaces(List: TMenuList);
    procedure Launch(const Target, Caption: string);
    procedure OpenRecentList(Row: LongInt);
    procedure CloseRecentList;
    procedure ToggleFolder(const Folder: string);
    procedure ChooseProgramRow(Row: LongInt);
    procedure ChoosePlace(Index: LongInt);
    procedure OpenPlaceMenu(Index: LongInt);
    procedure ChooseEntry(Index: LongInt; OnPin: Boolean);
    procedure ShowContextMenu(Menu: TMenuItem; Pane: TControl; X, Y: LongInt);
    procedure FreeMenus;
    { Pane events. }
    procedure RowChosen(Index: LongInt; OnArrow: Boolean);
    procedure RowHot(Index: LongInt; OnArrow: Boolean);
    procedure RowMenu(Index: LongInt; X, Y: LongInt);
    procedure BottomChosen;
    procedure PinDropped(const Command: string; Place: LongInt);
    procedure PlaceChosen(Index: LongInt);
    procedure PlaceMenu(Index: LongInt; X, Y: LongInt);
    procedure EntryChosen(Index: LongInt; OnPin: Boolean);
    procedure EntryMenu(Index: LongInt; X, Y: LongInt);
    procedure PlaceTargetChosen(const Target: string);
    procedure SearchChanged(Sender: TControl);
    procedure PowerAction(Sender: TControl);
    procedure PowerArrow(Sender: TControl);
    procedure PowerChosen(Item: TMenuItem);
    procedure ContextChosen(Item: TMenuItem);
    procedure KeyPreview(Sender: TControlWindow; Code, Character, Modifiers: LongWord; var Handled: Boolean);
    procedure MoveKeysTo(Area: TStartKeyArea);
    procedure ActOnEnter;
  protected
    procedure ActiveChanged; override;
    procedure TimerFired(Timer: LongWord); override;
    procedure CloseRequested; override;
  public
    constructor CreateStartMenu;
    destructor Destroy; override;
    { Reads the options, pins and programs again, sizes itself and shows
      at (Left, Top) - or, with PlaceIt, asks for the place by Placer. }
    procedure Prepare(out Width, Height: LongInt);
    procedure Open(Left, Top: LongInt);
    procedure CloseMenu;
    property OnClosed: TControlEvent read FOnClosed write FOnClosed;
    property OnRequest: TStartMenuRequestEvent read FOnRequest write FOnRequest;
    property IsTaskbarPinned: TTaskbarPinnedQuery read FIsTaskbarPinned write FIsTaskbarPinned;
    property OnTaskbarPinChanged: TTaskbarPinChange read FOnTaskbarPinChanged write FOnTaskbarPinChanged;
  end;

implementation

uses
  Abi.SystemCalls,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Controls.Keys,
  Controls.Popups,
  Controls.Icons,
  Controls.IconTheme,
  Configuration.ProgramInfo,
  Configuration.ProgramMenuLists,
  Configuration.ProgramMenus,
  Desktop.Report,
  Desktop.Programs,
  Desktop.ProgramTree,
  Desktop.StartMenuSettings,
  Desktop.StartMenuOptionStore,
  Desktop.StartMenuLook,
  Desktop.StartMenuContext,
  Desktop.StartPins,
  Desktop.StartRowBuilder,
  Desktop.StartSearch,
  Desktop.StartSearchModel,
  Desktop.StartTargets,
  Desktop.StartFileIndex,
  Desktop.RecentItemLists,
  Desktop.DesktopItems,
  Desktop.PowerActions;

const
  { Logical units. }
  FrameMargin = 8;
  ProgramPaneWidth = 268;
  PlacesWidth = 176;
  ColumnGap = 6;
  SearchHeight = 28;
  PowerHeight = 26;
  BottomGap = 8;
  SmallestListHeight = 360;
  TallestListHeight = 560;

  RestTimer = 1;
  RestMilliseconds = 400;

  ResultsPerGroup = 4;
  MostResults = 16;

  PowerMenuActions: array[0..4] of TPowerAction = (PowerLock, PowerLogOff, PowerSleep, PowerRestart, PowerShutDown);
  PowerPlaceNames: array[TPowerAction] of string = ('start-shutdown-menu', 'start-restart', 'start-suspend',
    'start-lock', 'start-logoff');

function InstalledCommands: TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, DesktopProgramCount);
  for Index := 0 to DesktopProgramCount - 1 do
    Result[Index] := DesktopPrograms[Index].Command;
end;

constructor TStartMenuWindow.CreateStartMenu;
begin
  inherited Create('Start menu', 0, 0, 480, 480, WindowTopmost or WindowPopupShape or WindowNoTaskbar or
    WindowSurfaceAlpha);
  FMenuRow := -1;
  FMenuPlace := -1;
  FMenuEntry := -1;
  FRestingRow := -1;
  Root.OnPaint := @PaintFrame;
  FProgramPane := TStartProgramPane.Create(Root);
  FProgramPane.OnRowChosen := @RowChosen;
  FProgramPane.OnRowHot := @RowHot;
  FProgramPane.OnRowMenu := @RowMenu;
  FProgramPane.OnBottomChosen := @BottomChosen;
  FProgramPane.OnPinDropped := @PinDropped;
  FPlacesPane := TStartPlacesPane.Create(Root);
  FPlacesPane.OnPlaceChosen := @PlaceChosen;
  FPlacesPane.OnPlaceMenu := @PlaceMenu;
  FPlacesPane.OnEntryChosen := @EntryChosen;
  FPlacesPane.OnEntryMenu := @EntryMenu;
  FSearch := TEditBox.Create(Root);
  FSearch.Placeholder := 'Search programs and files';
  FSearch.OnChange := @SearchChanged;
  FPower := TStartPowerButton.Create(Root);
  FPower.OnAction := @PowerAction;
  FPower.OnArrow := @PowerArrow;
  OnKeyPreview := @KeyPreview;
end;

destructor TStartMenuWindow.Destroy;
begin
  FreeMenus;
  inherited Destroy;
end;

procedure TStartMenuWindow.FreeMenus;
begin
  FreeAndNil(FMenu);
  FreeAndNil(FMenuImages);
  FreeAndNil(FPlaceMenu);
end;

{ --- Size and place ------------------------------------------------------------- }

{ The fewest logical units whose pixels cover Pixels (Unscaled rounds,
  which can come out a pixel or two short). }
function LogicalCovering(Pixels: LongInt): LongInt;
begin
  Result := Unscaled(Pixels);
  while Scaled(Result) < Pixels do
    Inc(Result);
  { The pane's edges are placed in logical units too; a unit more keeps
    a rounded top edge from taking the last row's pixel. }
  if Scaled(Result) <> Pixels then
    Inc(Result);
end;

procedure TStartMenuWindow.Prepare(out Width, Height: LongInt);
var
  ListHeight: LongInt;
begin
  FOptions := ReadStartMenuOptions;
  FPins := ReadStartPins;
  FNewPrograms := ReadNewPrograms(InstalledCommands);
  FExpanded := nil;
  FProgramPane.LargeIcons := FOptions.LargeIcons;
  FProgramPane.AllowDragging := FOptions.ContextMenus;
  FPlacesPane.ShowPlaces(FOptions);
  FPower.Action := FOptions.PowerAction;
  ListHeight := LogicalCovering(FProgramPane.MeasureRows(BuildProgramRows(FOptions, FPins, FNewPrograms)) +
    FProgramPane.BottomHeight);
  if FPlacesPane.NeededHeight > ListHeight then
    ListHeight := FPlacesPane.NeededHeight;
  if ListHeight < SmallestListHeight then
    ListHeight := SmallestListHeight;
  if ListHeight > TallestListHeight then
    ListHeight := TallestListHeight;
  Width := 2 * FrameMargin + ProgramPaneWidth + ColumnGap + PlacesWidth;
  Height := 2 * FrameMargin + ListHeight + BottomGap + SearchHeight;
  FHeight := Height;
  SetClientSize(Width, Height);
end;

procedure TStartMenuWindow.Arrange;
var
  Width: LongInt;
  Height: LongInt;
  ListHeight: LongInt;
  PlacesLeft: LongInt;
  PowerWidth: LongInt;
begin
  Width := 2 * FrameMargin + ProgramPaneWidth + ColumnGap + PlacesWidth;
  { (Root's bounds follow the new size only once the server has it.) }
  Height := FHeight;
  ListHeight := Height - 2 * FrameMargin - BottomGap - SearchHeight;
  PlacesLeft := FrameMargin + ProgramPaneWidth + ColumnGap;
  FProgramPane.SetBounds(FrameMargin, FrameMargin, ProgramPaneWidth, ListHeight);
  FSearch.SetBounds(FrameMargin + 4, FrameMargin + ListHeight + BottomGap, ProgramPaneWidth - 8, SearchHeight);
  FPlacesPane.SetBounds(PlacesLeft, FrameMargin, PlacesWidth, ListHeight);
  PowerWidth := FPower.PreferredWidth;
  if PowerWidth > PlacesWidth - 8 then
    PowerWidth := PlacesWidth - 8;
  FPower.SetBounds(Width - FrameMargin - 8 - PowerWidth, FrameMargin + ListHeight + BottomGap +
    (SearchHeight - PowerHeight) div 2, PowerWidth, PowerHeight);
end;

procedure TStartMenuWindow.PaintFrame(Sender: TControl; var Canvas: TCanvas);
begin
  PaintStartFrame(Canvas, MakeRectangle(0, 0, RectangleWidth(Root.PixelBounds), RectangleHeight(Root.PixelBounds)));
end;

procedure TStartMenuWindow.Open(Left, Top: LongInt);
begin
  FClosing := False;
  MoveTo(Left, Top);
  Arrange;
  FSearch.Text := '';
  FKeys := KeysInPrograms;
  FPower.Focus := PowerPartNone;
  FPlacesPane.ShowPlacesAgain;
  FProgramPane.LeaveClearsHot := True;
  ShowPrograms;
  Show;
  Activate;
  FocusControl(FSearch);
end;

procedure TStartMenuWindow.CloseMenu;
begin
  if FClosing or not Visible then
    Exit;
  FClosing := True;
  StopTimer(RestTimer);
  if Popup is TPopupWindow then
    TPopupWindow(Popup).Dismiss;
  Hide;
  ForgetFileIndex;
  if Assigned(FOnClosed) then
    FOnClosed(Root);
end;

procedure TStartMenuWindow.ActiveChanged;
begin
  inherited ActiveChanged;
  if not Active and Visible then
    CloseMenu;
end;

procedure TStartMenuWindow.CloseRequested;
begin
  CloseMenu;
end;

{ --- Views ------------------------------------------------------------------------ }

procedure TStartMenuWindow.ShowPrograms;
begin
  FProgramPane.BottomHighlighted := FOptions.HighlightNew and (Length(FNewPrograms) > 0);
  FProgramPane.ShowRows(BuildProgramRows(FOptions, FPins, FNewPrograms), PaneViewPrograms);
  TellPlaces;
end;

procedure TStartMenuWindow.ShowAllPrograms;
begin
  FProgramPane.ShowRows(BuildAllProgramsRows(FOptions, FExpanded, FNewPrograms), PaneViewAllPrograms);
  TellPlaces;
end;

procedure TStartMenuWindow.ShowSearch;
var
  Results: TSearchResults;
  Index: LongInt;
begin
  Results := SearchStartMenu(FSearch.Text, FOptions, ResultsPerGroup, MostResults);
  FProgramPane.ShowRows(BuildSearchRows(Results, FSearch.Text), PaneViewSearch);
  { The top hit is highlighted: Enter opens it. }
  for Index := 0 to High(FProgramPane.Rows) do
    if FProgramPane.Rows[Index].Kind = StartRowResult then
    begin
      FProgramPane.ChooseRow(Index);
      Break;
    end;
  TellPlaces;
end;

procedure TStartMenuWindow.TellPlaces;
var
  Index: LongInt;
  Box: TRectangle;
  Row: TStartRow;
  Name: string;
  Left: LongInt;
  Top: LongInt;
begin
  PrepareToReceive;
  Left := FProgramPane.PixelBounds.Left;
  Top := FProgramPane.PixelBounds.Top;
  for Index := 0 to High(FProgramPane.Rows) do
  begin
    Row := FProgramPane.Rows[Index];
    Box := FProgramPane.RowBox(Index);
    if (Box.Top < 0) or (Box.Bottom > RectangleHeight(FProgramPane.PixelBounds) - FProgramPane.BottomHeight) then
      Continue;
    case Row.Kind of
      StartRowProgram: Name := 'start-' + Row.Command;
      StartRowFolder: Name := 'start-category-' + LowerCase(Row.Folder);
      StartRowSeeMore: Name := 'start-see-more';
      StartRowResult: Name := 'start-result-' + IntToStr(Index);
    else
      Continue;
    end;
    SayPlace(Name, Self, Left + Box.Left + Scaled(40), Top + (Box.Top + Box.Bottom) div 2);
  end;
  if FProgramPane.View <> PaneViewSearch then
  begin
    Box := FProgramPane.BottomCenter;
    if FProgramPane.View = PaneViewAllPrograms then
      Name := 'start-back'
    else
      Name := 'start-all-programs';
    SayPlace(Name, Self, Left + Box.Left + Scaled(60), Top + (Box.Top + Box.Bottom) div 2);
  end;
  for Index := 0 to FPlacesPane.PlaceCount - 1 do
  begin
    Box := FPlacesPane.PlaceBox(Index);
    SayPlace('start-place-' + PlaceKeys[FPlacesPane.PlaceOf(Index)], Self, FPlacesPane.PixelBounds.Left + Scaled(40),
      FPlacesPane.PixelBounds.Top + (Box.Top + Box.Bottom) div 2);
  end;
  SayPlace('start-search', Self, FSearch.PixelBounds.Left + Scaled(40), (FSearch.PixelBounds.Top +
    FSearch.PixelBounds.Bottom) div 2);
  Box := FPower.ActionBox;
  SayPlace('start-shutdown', Self, FPower.PixelBounds.Left + (Box.Left + Box.Right) div 2,
    FPower.PixelBounds.Top + (Box.Top + Box.Bottom) div 2);
  Box := FPower.ArrowBox;
  SayPlace('start-power-menu', Self, FPower.PixelBounds.Left + (Box.Left + Box.Right) div 2,
    FPower.PixelBounds.Top + (Box.Top + Box.Bottom) div 2);
end;

{ --- Acting ----------------------------------------------------------------------- }

procedure TStartMenuWindow.Launch(const Target, Caption: string);
begin
  Say('menu ' + Caption);
  CloseMenu;
  if Target = PropertiesTarget then
  begin
    if Assigned(FOnRequest) then
      FOnRequest(RequestProperties);
    Exit;
  end;
  OpenStartTarget(Target);
end;

procedure TStartMenuWindow.ToggleFolder(const Folder: string);
var
  Index: LongInt;
begin
  for Index := 0 to High(FExpanded) do
    if FExpanded[Index] = Folder then
    begin
      Delete(FExpanded, Index, 1);
      ShowAllPrograms;
      Exit;
    end;
  Insert(Folder, FExpanded, Length(FExpanded));
  ShowAllPrograms;
end;

procedure TStartMenuWindow.ChooseProgramRow(Row: LongInt);
var
  Info: TStartRow;
  Rows: TStartRows;
  Index: LongInt;
begin
  if (Row < 0) or (Row > High(FProgramPane.Rows)) then
    Exit;
  Info := FProgramPane.Rows[Row];
  case Info.Kind of
    StartRowFolder:
      begin
        ToggleFolder(Info.Folder);
        Rows := FProgramPane.Rows;
        for Index := 0 to High(Rows) do
          if (Rows[Index].Kind = StartRowFolder) and (Rows[Index].Folder = Info.Folder) then
            FProgramPane.ChooseRow(Index);
      end;
    StartRowProgram, StartRowResult, StartRowSeeMore:
      Launch(Info.Target, Info.Caption);
  end;
end;

procedure TStartMenuWindow.OpenRecentList(Row: LongInt);
var
  Command: string;
begin
  if (Row < 0) or (Row > High(FProgramPane.Rows)) or not FProgramPane.Rows[Row].HasList then
    Exit;
  Command := FProgramPane.Rows[Row].Command;
  if FPlacesPane.ShowingList and (FPlacesPane.ListProgram = Command) then
    Exit;
  if FOptions.StoreRecentItems then
    FPlacesPane.ShowRecentList(Command, BuildRecentItemList(PinnedItems(Command), RecentItems(Command),
      FOptions.RecentItemCount))
  else
    FPlacesPane.ShowRecentList(Command, BuildRecentItemList(PinnedItems(Command), nil, 0));
  FProgramPane.LeaveClearsHot := False;
  Say('recent items ' + Command);
end;

procedure TStartMenuWindow.CloseRecentList;
begin
  if not FPlacesPane.ShowingList then
    Exit;
  FPlacesPane.ShowPlacesAgain;
  FProgramPane.LeaveClearsHot := True;
  if FKeys = KeysInList then
    FKeys := KeysInPrograms;
end;

procedure TStartMenuWindow.ChoosePlace(Index: LongInt);
var
  Place: TStartPlace;
  Target: string;
  Folder: string;
  Rows: TStartRows;
  Row: LongInt;
begin
  if (Index < 0) or (Index >= FPlacesPane.PlaceCount) then
    Exit;
  Place := FPlacesPane.PlaceOf(Index);
  if FPlacesPane.DisplayOf(Index) = DisplayMenu then
  begin
    OpenPlaceMenu(Index);
    Exit;
  end;
  case PlaceLink(Place, Target) of
    PlaceLinkTarget:
      Launch(Target, PlaceCaption(Place));
    PlaceLinkGames:
      begin
        Folder := ProgramCategoryNames[CategoryGames];
        FExpanded := nil;
        Insert(Folder, FExpanded, 0);
        FSearch.Text := '';
        ShowAllPrograms;
        Rows := FProgramPane.Rows;
        for Row := 0 to High(Rows) do
          if (Rows[Row].Kind = StartRowFolder) and (Rows[Row].Folder = Folder) then
            FProgramPane.ChooseRow(Row);
        MoveKeysTo(KeysInPrograms);
      end;
    PlaceLinkConnectTo:
      begin
        Say('menu ' + PlaceCaption(Place));
        CloseMenu;
        if Assigned(FOnRequest) then
          FOnRequest(RequestConnectTo);
      end;
    PlaceLinkRun:
      begin
        Say('menu ' + PlaceCaption(Place));
        CloseMenu;
        if Assigned(FOnRequest) then
          FOnRequest(RequestRun);
      end;
  end;
end;

procedure TStartMenuWindow.OpenPlaceMenu(Index: LongInt);
var
  Box: TRectangle;
  List: TMenuList;
begin
  FreeAndNil(FPlaceMenu);
  FPlaceMenu := TPlaceMenu.Create(FPlacesPane.PlaceOf(Index));
  FPlaceMenu.OnChosen := @PlaceTargetChosen;
  Box := FPlacesPane.PlaceBox(Index);
  Box := OffsetRectangle(Box, FPlacesPane.PixelBounds.Left, FPlacesPane.PixelBounds.Top);
  List := ShowPopupMenuBeside(Self, FPlaceMenu.Menu, MakeRectangle(ScreenLeft + Unscaled(Box.Left), ScreenTop +
    Unscaled(Box.Top), Unscaled(RectangleWidth(Box)), Unscaled(RectangleHeight(Box))));
  TWindow(List.Host.OwnerWindow).PrepareToReceive;
  SayPlace('start-place-menu', TWindow(List.Host.OwnerWindow), Scaled(40),
    Scaled(PopupMenuItemTop(FPlaceMenu.Menu, 0) + Theme.MenuItemHeight div 2));
end;

procedure TStartMenuWindow.PlaceTargetChosen(const Target: string);
begin
  Launch(Target, 'place item');
end;

procedure TStartMenuWindow.ChooseEntry(Index: LongInt; OnPin: Boolean);
var
  Entry: TRecentEntry;
  Command: string;
begin
  if (Index < 0) or (Index > High(FPlacesPane.Entries)) then
    Exit;
  Entry := FPlacesPane.Entries[Index];
  Command := FPlacesPane.ListProgram;
  if OnPin then
  begin
    if Entry.Kind = RecentEntryPinned then
      UnpinItem(Command, Entry.Item.Target)
    else
      PinItem(Command, Entry.Item);
    FPlacesPane.ShowPlacesAgain;
    OpenRecentList(FProgramPane.HotIndex);
    if not FPlacesPane.ShowingList then
      FPlacesPane.ShowRecentList(Command, BuildRecentItemList(PinnedItems(Command), RecentItems(Command),
        FOptions.RecentItemCount));
    FPlacesPane.SetHotEntry(Index);
    Exit;
  end;
  Launch(DocumentTarget(Command, Entry.Item.Target), ShownTitle(Entry.Item));
end;

{ --- Pane events ------------------------------------------------------------------ }

procedure TStartMenuWindow.RowChosen(Index: LongInt; OnArrow: Boolean);
begin
  if OnArrow then
  begin
    OpenRecentList(Index);
    Exit;
  end;
  ChooseProgramRow(Index);
end;

procedure TStartMenuWindow.RowHot(Index: LongInt; OnArrow: Boolean);
begin
  StopTimer(RestTimer);
  FRestingRow := -1;
  if Index < 0 then
    Exit;
  FKeys := KeysInPrograms;
  FPower.Focus := PowerPartNone;
  if not FProgramPane.Rows[Index].HasList then
  begin
    CloseRecentList;
    Exit;
  end;
  if OnArrow then
    OpenRecentList(Index)
  else if FOptions.HoverOpens then
  begin
    FRestingRow := Index;
    StartTimer(RestTimer, RestMilliseconds);
  end
  else if FPlacesPane.ShowingList and (FPlacesPane.ListProgram <> FProgramPane.Rows[Index].Command) then
    CloseRecentList;
end;

procedure TStartMenuWindow.TimerFired(Timer: LongWord);
begin
  if Timer <> RestTimer then
  begin
    inherited TimerFired(Timer);
    Exit;
  end;
  StopTimer(RestTimer);
  if (FRestingRow >= 0) and (FRestingRow = FProgramPane.HotIndex) then
    OpenRecentList(FRestingRow);
  FRestingRow := -1;
end;

procedure TStartMenuWindow.BottomChosen;
begin
  if FProgramPane.View = PaneViewAllPrograms then
    ShowPrograms
  else
  begin
    Say('menu All Programs');
    ShowAllPrograms;
  end;
end;

procedure TStartMenuWindow.PinDropped(const Command: string; Place: LongInt);
var
  Was: LongInt;
begin
  Was := IndexOfPin(FPins, Command);
  if Was >= 0 then
  begin
    if Place > Was then
      Dec(Place);
    MovePin(FPins, Was, Place);
  end
  else
    PinAt(FPins, Command, Place);
  WriteStartPins(FPins);
  Say('start pins ' + string.Join(',', FPins));
  ShowPrograms;
end;

procedure TStartMenuWindow.PlaceChosen(Index: LongInt);
begin
  ChoosePlace(Index);
end;

procedure TStartMenuWindow.EntryChosen(Index: LongInt; OnPin: Boolean);
begin
  ChooseEntry(Index, OnPin);
end;

{ --- Context menus ------------------------------------------------------------- }

procedure TStartMenuWindow.ShowContextMenu(Menu: TMenuItem; Pane: TControl; X, Y: LongInt);
var
  List: TMenuList;
begin
  FreeAndNil(FMenu);
  FMenu := Menu;
  List := ShowPopupMenu(Self, FMenu, ScreenLeft + Unscaled(Pane.PixelBounds.Left + X), ScreenTop +
    Unscaled(Pane.PixelBounds.Top + Y));
  TWindow(List.Host.OwnerWindow).PrepareToReceive;
  SayPlace('start-context', TWindow(List.Host.OwnerWindow), Scaled(40),
    Scaled(PopupMenuItemTop(FMenu, 0) + Theme.MenuItemHeight div 2));
end;

procedure TStartMenuWindow.RowMenu(Index: LongInt; X, Y: LongInt);
var
  Row: TStartRow;
  Taskbar: Boolean;
begin
  if not FOptions.ContextMenus or (Index < 0) then
    Exit;
  Row := FProgramPane.Rows[Index];
  if Row.Command = '' then
    Exit;
  FMenuRow := Index;
  FMenuPlace := -1;
  FMenuEntry := -1;
  Taskbar := Assigned(FIsTaskbarPinned) and FIsTaskbarPinned(Row.Command);
  ShowContextMenu(ProgramContextMenu(@ContextChosen, IndexOfPin(FPins, Row.Command) >= 0, Taskbar,
    (FProgramPane.View = PaneViewPrograms) and not Row.Pinned), FProgramPane, X, Y);
end;

procedure TStartMenuWindow.PlaceMenu(Index: LongInt; X, Y: LongInt);
var
  Icon: TSystemIcon;
  HasIcon: Boolean;
begin
  if not FOptions.ContextMenus then
    Exit;
  FMenuRow := -1;
  FMenuPlace := Index;
  FMenuEntry := -1;
  HasIcon := PlaceDesktopIcon(FPlacesPane.PlaceOf(Index), Icon);
  ShowContextMenu(PlaceContextMenu(@ContextChosen, HasIcon, HasIcon and DesktopIconShown(Icon)), FPlacesPane, X, Y);
end;

procedure TStartMenuWindow.EntryMenu(Index: LongInt; X, Y: LongInt);
begin
  if not FOptions.ContextMenus then
    Exit;
  FMenuRow := -1;
  FMenuPlace := -1;
  FMenuEntry := Index;
  ShowContextMenu(RecentItemContextMenu(@ContextChosen, FPlacesPane.Entries[Index].Kind = RecentEntryPinned),
    FPlacesPane, X, Y);
end;

procedure TStartMenuWindow.ContextChosen(Item: TMenuItem);
var
  Verb: TStartContextVerb;
  Command: string;
  Found: LongInt;
  Icon: TSystemIcon;
  Entry: TRecentEntry;
begin
  Verb := VerbOf(Item);
  Say('menu ' + StringReplace(Item.Caption, '&', '', [rfReplaceAll]));
  if FMenuPlace >= 0 then
  begin
    if Verb = VerbOpen then
      ChoosePlace(FMenuPlace)
    else if (Verb = VerbShowOnDesktop) and PlaceDesktopIcon(FPlacesPane.PlaceOf(FMenuPlace), Icon) then
      ShowDesktopIcon(Icon, not DesktopIconShown(Icon));
    Exit;
  end;
  if FMenuEntry >= 0 then
  begin
    if FMenuEntry > High(FPlacesPane.Entries) then
      Exit;
    Entry := FPlacesPane.Entries[FMenuEntry];
    Command := FPlacesPane.ListProgram;
    case Verb of
      VerbOpen:
        ChooseEntry(FMenuEntry, False);
      VerbPinItem, VerbUnpinItem:
        ChooseEntry(FMenuEntry, True);
      VerbForgetItem:
        begin
          ForgetItem(Command, Entry.Item.Target);
          FPlacesPane.ShowRecentList(Command, BuildRecentItemList(PinnedItems(Command), RecentItems(Command),
            FOptions.RecentItemCount));
        end;
    end;
    Exit;
  end;
  if (FMenuRow < 0) or (FMenuRow > High(FProgramPane.Rows)) then
    Exit;
  Command := FProgramPane.Rows[FMenuRow].Command;
  case Verb of
    VerbOpen:
      ChooseProgramRow(FMenuRow);
    VerbPinStart:
      begin
        PinAt(FPins, Command, -1);
        WriteStartPins(FPins);
        ShowPrograms;
      end;
    VerbUnpinStart:
      begin
        Unpin(FPins, Command);
        WriteStartPins(FPins);
        if FProgramPane.View = PaneViewPrograms then
          ShowPrograms;
      end;
    VerbPinTaskbar, VerbUnpinTaskbar:
      if Assigned(FOnTaskbarPinChanged) then
        FOnTaskbarPinChanged(Command, Verb = VerbPinTaskbar);
    VerbRemove:
      begin
        ForgetProgramStarts(Command);
        ShowPrograms;
      end;
    VerbProperties:
      begin
        Found := IndexOfDesktopProgram(Command);
        CloseMenu;
        if Found >= 0 then
          StartCommandWith('files', ['--properties', DesktopPrograms[Found].Path], 'Properties');
      end;
  end;
end;

{ --- The search and the power button ---------------------------------------------- }

procedure TStartMenuWindow.SearchChanged(Sender: TControl);
begin
  CloseRecentList;
  FKeys := KeysInPrograms;
  if Trim(FSearch.Text) = '' then
    ShowPrograms
  else
    ShowSearch;
end;

procedure TStartMenuWindow.PowerAction(Sender: TControl);
var
  Action: TPowerAction;
begin
  Action := FOptions.PowerAction;
  CloseMenu;
  CarryOutPowerAction(Action);
end;

procedure TStartMenuWindow.TellPowerMenuPlaces(List: TMenuList);
var
  Host: TWindow;
  Index: LongInt;
begin
  Host := TWindow(List.Host.OwnerWindow);
  Host.PrepareToReceive;
  for Index := 0 to FMenu.Count - 1 do
    if not FMenu[Index].IsSeparator then
      SayPlace(PowerPlaceNames[TPowerAction(FMenu[Index].Tag)], Host, Scaled(40),
        Scaled(PopupMenuItemTop(FMenu, Index) + Theme.MenuItemHeight div 2));
end;

procedure TStartMenuWindow.PowerArrow(Sender: TControl);
var
  Index: LongInt;
  Item: TMenuItem;
  Images: TImageList;
  Box: TRectangle;
  List: TMenuList;
begin
  FreeAndNil(FMenu);
  FMenu := TMenuItem.Create('');
  Images := TImageList.Create(SmallIconSize, SmallIconSize);
  FMenu.Images := Images;
  FreeAndNil(FMenuImages);
  FMenuImages := Images;
  for Index := 0 to High(PowerMenuActions) do
  begin
    if PowerMenuActions[Index] = FOptions.PowerAction then
      Continue;
    Item := FMenu.Add(PowerActionCaptions[PowerMenuActions[Index]], @PowerChosen);
    Item.Tag := Ord(PowerMenuActions[Index]);
    Item.ImageIndex := AddThemeIcon(Images, PowerActionIcon(PowerMenuActions[Index]));
  end;
  Box := OffsetRectangle(FPower.ArrowBox, FPower.PixelBounds.Left, FPower.PixelBounds.Top);
  List := ShowPopupMenuFromBox(Self, FMenu, MakeRectangle(ScreenLeft + Unscaled(Box.Left), ScreenTop +
    Unscaled(Box.Top), Unscaled(RectangleWidth(Box)), Unscaled(RectangleHeight(Box))));
  TellPowerMenuPlaces(List);
end;

procedure TStartMenuWindow.PowerChosen(Item: TMenuItem);
var
  Action: TPowerAction;
begin
  Action := TPowerAction(Item.Tag);
  CloseMenu;
  CarryOutPowerAction(Action);
end;

{ --- The keys --------------------------------------------------------------------- }

procedure TStartMenuWindow.MoveKeysTo(Area: TStartKeyArea);
begin
  FKeys := Area;
  if Area <> KeysInPrograms then
    FProgramPane.ChooseRow(-1);
  if Area = KeysInPlaces then
  begin
    CloseRecentList;
    FKeys := KeysInPlaces;
    if FPlacesPane.HotIndex < 0 then
      FPlacesPane.StepHot(1);
  end;
  if Area = KeysInList then
    FPlacesPane.SetHotEntry(0);
  if Area = KeysInPower then
    FPower.Focus := PowerPartAction
  else
    FPower.Focus := PowerPartNone;
end;

procedure TStartMenuWindow.ActOnEnter;
begin
  case FKeys of
    KeysInPrograms:
      if FProgramPane.HotIndex >= 0 then
        ChooseProgramRow(FProgramPane.HotIndex);
    KeysInList:
      ChooseEntry(FPlacesPane.HotEntry, False);
    KeysInPlaces:
      ChoosePlace(FPlacesPane.HotIndex);
    KeysInPower:
      if FPower.Focus = PowerPartArrow then
        PowerArrow(FPower)
      else
        PowerAction(FPower);
  end;
end;

procedure TStartMenuWindow.KeyPreview(Sender: TControlWindow; Code, Character, Modifiers: LongWord;
  var Handled: Boolean);
var
  Hot: LongInt;
begin
  Handled := True;
  Hot := FProgramPane.HotIndex;
  case Code of
    KeyEscape:
      if FKeys = KeysInList then
        CloseRecentList
      else if FSearch.Text <> '' then
        FSearch.Text := ''
      else if FProgramPane.View = PaneViewAllPrograms then
        ShowPrograms
      else
        CloseMenu;
    KeyEnter, KeyNumpadEnter:
      ActOnEnter;
    KeyArrowUp, KeyArrowDown:
      begin
        if Code = KeyArrowUp then
          Hot := -1
        else
          Hot := 1;
        case FKeys of
          KeysInPrograms: FProgramPane.StepHot(Hot);
          KeysInList, KeysInPlaces: FPlacesPane.StepHot(Hot);
          KeysInPower: ;
        end;
      end;
    KeyTab:
      if (Modifiers and ModifierShift) <> 0 then
      begin
        if FKeys = KeysInPrograms then
          MoveKeysTo(KeysInPower)
        else if FKeys = KeysInPower then
          MoveKeysTo(KeysInPlaces)
        else
          MoveKeysTo(KeysInPrograms);
      end
      else if FKeys in [KeysInPrograms, KeysInList] then
        MoveKeysTo(KeysInPlaces)
      else if FKeys = KeysInPlaces then
        MoveKeysTo(KeysInPower)
      else
      begin
        MoveKeysTo(KeysInPrograms);
        FProgramPane.StepHot(1);
      end;
    KeyArrowRight:
      case FKeys of
        KeysInPrograms:
          if (FSearch.Text <> '') and (Hot < 0) then
            Handled := False
          else if (Hot >= 0) and FProgramPane.Rows[Hot].HasList then
          begin
            OpenRecentList(Hot);
            MoveKeysTo(KeysInList);
          end
          else if (Hot >= 0) and (FProgramPane.Rows[Hot].Kind = StartRowFolder) and
                  not FProgramPane.Rows[Hot].Expanded then
            ChooseProgramRow(Hot)
          else
            MoveKeysTo(KeysInPlaces);
        KeysInPlaces:
          if (FPlacesPane.HotIndex >= 0) and (FPlacesPane.DisplayOf(FPlacesPane.HotIndex) = DisplayMenu) then
            OpenPlaceMenu(FPlacesPane.HotIndex)
          else
            MoveKeysTo(KeysInPower);
        KeysInPower:
          FPower.Focus := PowerPartArrow;
      end;
    KeyArrowLeft:
      case FKeys of
        KeysInPrograms:
          if (Hot >= 0) and (FProgramPane.Rows[Hot].Kind = StartRowFolder) and FProgramPane.Rows[Hot].Expanded then
            ChooseProgramRow(Hot)
          else
            Handled := False;
        KeysInList:
          begin
            CloseRecentList;
            FProgramPane.ChooseRow(Hot);
          end;
        KeysInPlaces:
          begin
            MoveKeysTo(KeysInPrograms);
            FProgramPane.StepHot(1);
          end;
        KeysInPower:
          if FPower.Focus = PowerPartArrow then
            FPower.Focus := PowerPartAction
          else
            MoveKeysTo(KeysInPlaces);
      end;
    KeyMenu:
      if (FKeys = KeysInPrograms) and (Hot >= 0) then
        RowMenu(Hot, Scaled(40), FProgramPane.RowBox(Hot).Bottom)
      else if (FKeys = KeysInPlaces) and (FPlacesPane.HotIndex >= 0) then
        PlaceMenu(FPlacesPane.HotIndex, Scaled(40), FPlacesPane.PlaceBox(FPlacesPane.HotIndex).Bottom);
  else
    { Typing goes to the search box (focused all along). }
    Handled := False;
  end;
end;

end.
