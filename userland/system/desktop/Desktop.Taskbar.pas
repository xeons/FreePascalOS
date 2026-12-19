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
  The taskbar: a strip along an edge of the first display (the bottom,
  unless the user moved it) with the Start button, the band of program
  and window buttons (Desktop.TaskBand), the virtual desktops' switcher
  (Desktop.DesktopSwitcher), the notification area with the clock, and
  the show-desktop button at the very end.

  It is a topmost window that never takes the keyboard, so clicking it
  leaves the keyboard with the window that had it. Its strip is kept
  out of the display's work area (none of it when it hides itself), so
  maximized windows stop beside it. What it is like follows the user's
  options (Desktop.TaskbarSettings, taken at once when they change):
  locked or not (unlocked, its inner edge can be dragged to make it a
  row thicker or thinner, and the taskbar itself dragged to another
  edge), hiding itself (it slides off but for a sliver, and comes back
  when the pointer reaches the edge), small icons, its edge, its rows,
  how buttons combine, peeking, and whose windows it shows.

  What opens from it opens next to it (Desktop.TaskbarPlace): the Start
  menu, a program's menu (Desktop.ProgramMenu), a window's menu
  (Desktop.WindowMenu), the thumbnails of a button the pointer rests on
  (Desktop.ThumbnailPopup), the calendar from the clock
  (Desktop.CalendarFlyout), the hidden notification icons
  (Desktop.NotificationOverflow), programs' notifications
  (Desktop.Balloons), the volume control and the list of network
  interfaces, and its own menu (Desktop.TaskbarMenu). The clock is
  checked every second, and the volume and network icons with it.

  In the outlined look its face is the theme's taskbar colour with a
  separator line along its inner edge, whichever edge it is on.
}
unit Desktop.Taskbar;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Configuration.Changes,
  Drawing.Rectangles,
  Drawing.Canvas,
  Windowing.Protocol,
  Controls.Base,
  Controls.Window,
  Desktop.WindowList,
  Desktop.TaskbarOptions,
  Desktop.StartButton,
  Desktop.StartMenu,
  Desktop.StartMenuWindow,
  Desktop.TaskBand,
  Desktop.DesktopSwitcher,
  Desktop.ShowDesktopButton,
  Desktop.TaskbarTray,
  Desktop.TaskbarPreviews,
  Desktop.WindowMenu,
  Desktop.TaskbarMenu,
  Desktop.SwitcherMenu,
  Desktop.VirtualDesktops;

type
  TTaskbarEvent = procedure of object;

  TTaskbarWindow = class(TControlWindow)
  private
    FWindowList: TWindowList;
    FDesktops: TVirtualDesktops;
    FOptions: TTaskbarOptions;
    FDisplay: TRectangle;
    FHidden: Boolean;
    FStartButton: TStartButton;
    FStartMenu: TStartMenu;
    FBand: TTaskBand;
    FSwitcher: TDesktopSwitcher;
    FTray: TTaskbarTray;
    FShowDesktop: TShowDesktopButton;
    FPreviews: TTaskbarPreviews;
    FWindowMenu: TWindowMenu;
    FTaskbarMenu: TTaskbarMenu;
    FSwitcherMenu: TSwitcherMenu;
    FOnTaskViewChosen: TTaskbarEvent;
    FDesktopPeeking: Boolean;
    { Dragging the taskbar (unlocked): its inner edge, or itself. }
    FResizing: Boolean;
    FMoving: Boolean;
    FOnTaskManagerChosen: TTaskbarEvent;
    FOnPropertiesChosen: TTaskbarEvent;
    FOnStartMenuPropertiesChosen: TTaskbarEvent;
    FOnPlaced: TTaskbarEvent;
    function Thickness: LongInt;
    procedure Place;
    procedure ArrangeControls;
    function PartHeight: LongInt;
    function SwitcherHeight: LongInt;
    procedure ArrangeHorizontally;
    procedure ArrangeVertically;
    procedure TellPlaces;
    procedure SetHidden(Value: Boolean);
    function ScreenRectangleOf(const Pixels: TRectangle): TRectangle;
    function OnInnerEdge(X, Y: LongInt): Boolean;
    function IsBare(X, Y: LongInt): Boolean;
    procedure StartClicked(Sender: TControl);
    procedure StartMenuClosed(Sender: TControl);
    procedure StartMenuRequested(Request: TStartMenuRequest);
    procedure BandMenu(Sender: TTaskBand; Kind: TTaskMenuKind; Group, Window: LongInt; X, Y: LongInt);
    procedure BandPreview(Sender: TTaskBand; Group, Window: LongInt; const Button: TRectangle; Shown: Boolean);
    procedure PinChanged(const ProgramName: string; Pinned: Boolean);
    function ProgramPinned(const ProgramName: string): Boolean;
    procedure ShowDesktopClicked(Sender: TControl);
    procedure ShowDesktopHover(Sender: TShowDesktopButton; Hovering: Boolean);
    procedure SwitcherMenu(Sender: TDesktopSwitcher; Desktop: LongInt; X, Y: LongInt);
    procedure TaskbarCommand(Command: TTaskbarCommand);
    procedure Arrange(Command: TTaskbarCommand);
    procedure HintShown(Sender: TControl; const Text: string);
    procedure SettingsChanged(const Group: string; const Changes: TSettingChanges);
    procedure CountDesktopWindows;
    procedure TrayChanged;
    function ButtonPlace(Group, Window: LongInt): TRectangle;
    procedure SwitcherTaskView;
    procedure PaintFace(Sender: TControl; var Canvas: TCanvas);
  protected
    procedure Resized; override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; ReleasedButton: LongWord); override;
    procedure PointerLeave; override;
    procedure TimerFired(TimerId: LongWord); override;
    procedure CloseRequested; override;
    procedure Paint(var Canvas: TCanvas; const Area: TRectangle); override;
    procedure ThemeChanged; override;
  public
    { On the first display, whose logical place and size these are. }
    constructor CreateTaskbar(WindowList: TWindowList; Desktops: TVirtualDesktops; const Display: TRectangle);
    destructor Destroy; override;
    { Follows the window list. }
    procedure WindowsChanged;
    { Takes an EventNotificationIconChanged. }
    procedure NotificationIconChanged(const Message: TWindowMessage);
    { The keyboard's layouts changed. }
    procedure KeyboardChanged;
    { Takes an EventNotificationShown. }
    procedure NotificationShown(const Message: TWindowMessage);
    { The display was laid out again: this is its place and size now. }
    procedure PlaceOnDisplay(const Display: TRectangle);
    { The options changed (or were read again). }
    procedure TakeOptions(const Options: TTaskbarOptions);
    { Super+N: the Nth button's program (from 0); StartAnew: started
      anew. }
    procedure ActivateButton(Index: LongInt; StartAnew: Boolean);
    { Super+T: the next button's thumbnails (Step 1) or the one before. }
    procedure CycleButtons(Step: LongInt);
    { Super+T let go: the button cycled to is activated. }
    procedure FinishCycling;
    { Super+B: the hidden notification icons. }
    procedure OpenNotificationOverflow;
    procedure ToggleShowDesktop;
    { The virtual desktops changed (Desktop.VirtualDesktops). }
    procedure DesktopsChanged;
    { The menu of window WindowId at (Left, Top) of the screen (the title bar's,
      Alt+Space). }
    procedure OpenWindowMenu(WindowId: LongWord; Left, Top: LongInt);
    procedure OpenStartMenu;
    { Opens the Start menu, or closes it if open (the Start button, the
      Super key, Ctrl+Esc). }
    procedure ToggleStartMenu;
    { What it leaves of its display to the windows (logical units of the
      desktop). }
    function WorkArea: TRectangle;
    { The user's choices about the notification icons (a dialog). }
    procedure CustomizeNotificationIcons;
    property Options: TTaskbarOptions read FOptions;
    property Band: TTaskBand read FBand;
    property OnTaskManagerChosen: TTaskbarEvent read FOnTaskManagerChosen write FOnTaskManagerChosen;
    property OnPropertiesChosen: TTaskbarEvent read FOnPropertiesChosen write FOnPropertiesChosen;
    { The properties opened at their Start menu page. }
    property OnStartMenuPropertiesChosen: TTaskbarEvent read FOnStartMenuPropertiesChosen
      write FOnStartMenuPropertiesChosen;
    { It was placed again (another edge, size, or hiding): what it leaves
      of the display may be new (WorkArea). }
    property OnPlaced: TTaskbarEvent read FOnPlaced write FOnPlaced;
    { The switcher's menu's Task view (the overview of the desktops). }
    property OnTaskViewChosen: TTaskbarEvent read FOnTaskViewChosen write FOnTaskViewChosen;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Shell,
  Windowing.Displays,
  Windowing.SettingsChanges,
  Controls.Popups,
  Controls.OutlinedParts,
  Desktop.Clock,
  Desktop.Settings,
  Desktop.TaskbarSettings,
  Desktop.TaskbarOptionStore,
  Desktop.TaskbarGeometry,
  Desktop.TaskbarMetrics,
  Desktop.TaskbarPlace,
  Desktop.ProgramMenu,
  Desktop.WindowArrangement,
  Desktop.ShowDesktop,
  Desktop.NetworkPopup,
  Desktop.RunDialog,
  Desktop.Report;

const
  ClockTimer = 1;
  AnimationTimer = 2;
  HideTimer = 3;
  DesktopPeekTimer = 4;
  ClockCheckMilliseconds = 1000;
  AnimationMilliseconds = 100;
  HideMilliseconds = 700;
  DesktopPeekMilliseconds = 500;
  { Logical units: around and between the parts, the switcher's most
    height (the rest are Desktop.TaskbarMetrics'). }
  Margin = 3;
  Gap = 4;
  MostSwitcherHeight = 24;
  { How close to the inner edge a press resizes the taskbar. }
  EdgeGrip = 4;

constructor TTaskbarWindow.CreateTaskbar(WindowList: TWindowList; Desktops: TVirtualDesktops;
  const Display: TRectangle);
var
  Bounds: TRectangle;
begin
  FWindowList := WindowList;
  FDesktops := Desktops;
  FDisplay := Display;
  FOptions := ReadTaskbarOptions;
  Bounds := TaskbarRectangle(Display, FOptions.Edge, TaskbarThickness(FOptions), False);
  inherited Create('Taskbar', Bounds.Left, Bounds.Top, RectangleWidth(Bounds), RectangleHeight(Bounds),
    WindowTopmost or WindowNoActivate);
  Root.OnPaint := @PaintFace;
  FStartButton := TStartButton.Create(Root);
  FStartButton.Text := 'Start';
  FStartButton.OnClick := @StartClicked;
  FStartMenu := TStartMenu.Create;
  FStartMenu.OnClosed := @StartMenuClosed;
  FStartMenu.IsPinned := @ProgramPinned;
  FStartMenu.OnPinChanged := @PinChanged;
  FStartMenu.OnRequest := @StartMenuRequested;
  FBand := TTaskBand.CreateBand(Root, WindowList);
  FBand.OnMenu := @BandMenu;
  FBand.OnPreview := @BandPreview;
  FSwitcher := TDesktopSwitcher.CreateSwitcher(Root, Desktops);
  FSwitcher.OnMenu := @SwitcherMenu;
  FTray := TTaskbarTray.Create(Self, Root);
  FTray.OnLayoutChanged := @TrayChanged;
  FTray.ExtraClocks := FOptions.ExtraClocks;
  FShowDesktop := TShowDesktopButton.Create(Root);
  FShowDesktop.OnClick := @ShowDesktopClicked;
  FShowDesktop.OnHover := @ShowDesktopHover;
  FWindowMenu := TWindowMenu.Create;
  FTaskbarMenu := TTaskbarMenu.Create;
  FTaskbarMenu.OnChosen := @TaskbarCommand;
  Hints.OnShown := @HintShown;
  ClockFormat := RememberedClockFormat;
  FTray.SetClock(ClockText);
  SubscribeToSettings(DesktopSettingsGroup, @SettingsChanged);
  SubscribeToSettings(TimeSettingsGroup, @SettingsChanged);
  SubscribeToSettings(TaskbarSettingsGroup, @SettingsChanged);
  FPreviews := TTaskbarPreviews.Create(Self, FBand, WindowList, @ButtonPlace);
  FPreviews.UsePeek := FOptions.Peek;
  FSwitcherMenu := TSwitcherMenu.Create(Desktops);
  FSwitcherMenu.OnTaskView := @SwitcherTaskView;
  FBand.SetOptions(FOptions);
  Place;
  StartTimer(ClockTimer, ClockCheckMilliseconds);
end;

destructor TTaskbarWindow.Destroy;
begin
  UnsubscribeFromSettings(@SettingsChanged);
  FPreviews.Free;
  FTray.Free;
  FStartMenu.Free;
  FWindowMenu.Free;
  FTaskbarMenu.Free;
  FSwitcherMenu.Free;
  inherited Destroy;
end;

{ The outlined look's face: the taskbar colour (the root has filled the
  window's face). }
procedure TTaskbarWindow.PaintFace(Sender: TControl; var Canvas: TCanvas);
begin
  if Theme.OutlinedLook then
    FillRectangle(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), Theme.TaskbarFace);
end;

{ The separator along the inner edge, over the parts that reach it. }
procedure TTaskbarWindow.Paint(var Canvas: TCanvas; const Area: TRectangle);
var
  Line: LongInt;
begin
  inherited Paint(Canvas, Area);
  if not Theme.OutlinedLook then
    Exit;
  Line := OutlineWidth;
  case FOptions.Edge of
    EdgeBottom: DrawSeparatorHorizontal(Canvas, 0, PixelWidth, 0);
    EdgeTop: DrawSeparatorHorizontal(Canvas, 0, PixelWidth, PixelHeight - Line);
    EdgeLeft: DrawSeparatorVertical(Canvas, PixelWidth - Line, 0, PixelHeight);
    EdgeRight: DrawSeparatorVertical(Canvas, 0, 0, PixelHeight);
  end;
end;

{ Another theme (or accent) may size the parts differently: the Start
  button's width, the text of the clock. }
procedure TTaskbarWindow.ThemeChanged;
begin
  inherited ThemeChanged;
  ArrangeControls;
end;

function TTaskbarWindow.Thickness: LongInt;
begin
  Result := TaskbarThickness(FOptions);
end;

{ Moves to its edge (slid away when hidden) and keeps its strip out of
  the work area. }
procedure TTaskbarWindow.Place;
var
  Bounds: TRectangle;
  Area: TRectangle;
begin
  Bounds := TaskbarRectangle(FDisplay, FOptions.Edge, Thickness, FHidden);
  TaskbarEdge := FOptions.Edge;
  TaskbarBounds := TaskbarRectangle(FDisplay, FOptions.Edge, Thickness, False);
  MoveTo(Bounds.Left, Bounds.Top);
  if (ClientWidth <> RectangleWidth(Bounds)) or (ClientHeight <> RectangleHeight(Bounds)) then
    SetClientSize(RectangleWidth(Bounds), RectangleHeight(Bounds))
  else
    ArrangeControls;
  Area := WorkArea;
  SetWorkArea(0, Area.Left, Area.Top, RectangleWidth(Area), RectangleHeight(Area));
  Say(Format('work-area %d %d %d %d', [Area.Left, Area.Top, RectangleWidth(Area), RectangleHeight(Area)]));
  if Assigned(FOnPlaced) then
    FOnPlaced();
end;

function TTaskbarWindow.WorkArea: TRectangle;
begin
  Result := WorkAreaBeside(FDisplay, FOptions.Edge, Thickness, FOptions.AutoHide);
end;

procedure TTaskbarWindow.PlaceOnDisplay(const Display: TRectangle);
begin
  FDisplay := Display;
  Place;
end;

procedure TTaskbarWindow.TakeOptions(const Options: TTaskbarOptions);
begin
  FOptions := Options;
  FPreviews.UsePeek := FOptions.Peek;
  FTray.ExtraClocks := FOptions.ExtraClocks;
  if not FOptions.AutoHide then
    FHidden := False;
  FBand.SetOptions(FOptions);
  FDesktops.TakeOptions(FOptions);
  Place;
  if FOptions.AutoHide and not FHidden then
    StartTimer(HideTimer, HideMilliseconds);
end;

{ The Start button's, the switcher's and the notification area's
  heights across a horizontal taskbar (its first row), logical units. }
function TTaskbarWindow.PartHeight: LongInt;
begin
  Result := TaskbarMetricsFor(FOptions.SmallIcons).ButtonThickness;
end;

function TTaskbarWindow.SwitcherHeight: LongInt;
begin
  Result := PartHeight - 2 * Margin;
  if Result > MostSwitcherHeight then
    Result := MostSwitcherHeight;
end;

procedure TTaskbarWindow.ArrangeHorizontally;
var
  Sizes: TTaskbarMetrics;
  StartWidth: LongInt;
  AreaWidth: LongInt;
  SwitcherWidth: LongInt;
  Right: LongInt;
  RowHeight: LongInt;
  Height: LongInt;
  Part: LongInt;
begin
  Sizes := TaskbarMetricsFor(FOptions.SmallIcons);
  Height := ClientHeight;
  RowHeight := Height;
  if FOptions.Rows > 1 then
    RowHeight := Height div FOptions.Rows;
  Part := PartHeight;
  if Part > RowHeight then
    Part := RowHeight;
  { The outlined look's Start button has the round mark's room; the
    bevelled looks keep their caption. }
  if Theme.OutlinedLook then
  begin
    FStartButton.Text := '';
    StartWidth := Sizes.StartLength;
    FStartButton.SetBounds(0, 0, StartWidth, RowHeight);
  end
  else
  begin
    FStartButton.Text := 'Start';
    StartWidth := Margin + FStartButton.PreferredWidth;
    FStartButton.SetBounds(Margin, (RowHeight - Part) div 2, StartWidth - Margin, Part);
  end;
  FStartButton.MarkSize := Sizes.StartMarkSize;
  Right := ClientWidth - Sizes.ShowDesktopLength;
  FShowDesktop.SetBounds(Right, 0, Sizes.ShowDesktopLength, Height);
  FTray.Area.SmallButtons := FOptions.SmallIcons;
  AreaWidth := FTray.Area.PreferredWidth;
  Right := Right - Gap - AreaWidth;
  FTray.Area.SetBounds(Right, (Height - Part) div 2, AreaWidth, Part);
  if FOptions.DesktopSwitcher then
  begin
    SwitcherWidth := FSwitcher.PreferredLength(SwitcherHeight);
    Right := Right - Gap - SwitcherWidth;
    FSwitcher.SetBounds(Right, (Height - SwitcherHeight) div 2, SwitcherWidth, SwitcherHeight);
  end;
  FBand.SetBounds(StartWidth + Gap, 0, Right - Gap - (StartWidth + Gap), Height);
end;

procedure TTaskbarWindow.ArrangeVertically;
var
  Sizes: TTaskbarMetrics;
  Width: LongInt;
  Bottom: LongInt;
  AreaHeight: LongInt;
  SwitcherLength: LongInt;
  StartHeight: LongInt;
  Top: LongInt;
begin
  Sizes := TaskbarMetricsFor(FOptions.SmallIcons);
  Width := ClientWidth;
  FStartButton.MarkSize := Sizes.StartMarkSize;
  if Theme.OutlinedLook then
  begin
    FStartButton.Text := '';
    StartHeight := Sizes.RowThickness;
    FStartButton.SetBounds(0, 0, Width, StartHeight);
  end
  else
  begin
    StartHeight := Margin + PartHeight;
    FStartButton.SetBounds(Margin, Margin, Width - 2 * Margin, PartHeight);
    { Too narrow for its caption: the mark alone. }
    if FStartButton.PreferredWidth > Width - 2 * Margin then
      FStartButton.Text := ''
    else
      FStartButton.Text := 'Start';
  end;
  Top := StartHeight + Gap;
  Bottom := ClientHeight - Sizes.ShowDesktopLength;
  FShowDesktop.SetBounds(0, Bottom, Width, Sizes.ShowDesktopLength);
  FTray.Area.SmallButtons := FOptions.SmallIcons;
  AreaHeight := FTray.Area.PreferredHeight(Width - 2 * Margin);
  Bottom := Bottom - Gap - AreaHeight;
  FTray.Area.SetBounds(Margin, Bottom, Width - 2 * Margin, AreaHeight);
  if FOptions.DesktopSwitcher then
  begin
    SwitcherLength := FSwitcher.PreferredLength(Width);
    Bottom := Bottom - Gap - SwitcherLength;
    FSwitcher.SetBounds(0, Bottom, Width, SwitcherLength);
  end;
  FBand.SetBounds(Margin, Top, Width - 2 * Margin, Bottom - Gap - Top);
end;

procedure TTaskbarWindow.ArrangeControls;
var
  Horizontal: Boolean;
begin
  if FStartButton = nil then
    Exit;
  Horizontal := IsHorizontal(FOptions.Edge);
  FTray.Area.Vertical := not Horizontal;
  FSwitcher.Horizontal := Horizontal;
  FShowDesktop.Horizontal := Horizontal;
  FSwitcher.Visible := FOptions.DesktopSwitcher;
  if Horizontal then
    ArrangeHorizontally
  else
    ArrangeVertically;
  FBand.Refresh;
  Invalidate;
  TellPlaces;
end;

{ A rectangle of the window's pixels on the screen, logical units. }
function TTaskbarWindow.ScreenRectangleOf(const Pixels: TRectangle): TRectangle;
begin
  Result := MakeRectangle(ScreenLeft + Unscaled(Pixels.Left), ScreenTop + Unscaled(Pixels.Top),
    Unscaled(RectangleWidth(Pixels)), Unscaled(RectangleHeight(Pixels)));
end;

procedure TTaskbarWindow.TellPlaces;
var
  Bounds: TRectangle;
begin
  Bounds := FStartButton.PixelBounds;
  SayPlace('start', Self, (Bounds.Left + Bounds.Right) div 2, (Bounds.Top + Bounds.Bottom) div 2);
  FTray.TellPlaces;
  Bounds := FShowDesktop.PixelBounds;
  SayPlace('show-desktop', Self, (Bounds.Left + Bounds.Right) div 2, (Bounds.Top + Bounds.Bottom) div 2);
  if FOptions.DesktopSwitcher then
    FSwitcher.TellPlaces;
end;

procedure TTaskbarWindow.Resized;
begin
  inherited Resized;
  ArrangeControls;
end;

procedure TTaskbarWindow.WindowsChanged;
begin
  FBand.Refresh;
  CountDesktopWindows;
  { The thumbnails shown follow the windows of their button. }
  FPreviews.Refresh;
  if FBand.Animating then
    StartTimer(AnimationTimer, AnimationMilliseconds);
end;

{ The switcher's dots: the windows on each desktop. }
procedure TTaskbarWindow.CountDesktopWindows;
var
  Counts: array of LongInt;
  Index: LongInt;
  Entry: TTaskWindow;
begin
  Counts := nil;
  SetLength(Counts, FDesktops.Count);
  for Index := 0 to FWindowList.Count - 1 do
  begin
    Entry := FWindowList[Index];
    if FWindowList.HasButton(Index) and ((Entry.Flags and ShellWindowAllDesktops) = 0) and
       (Entry.Desktop >= 0) and (Entry.Desktop < Length(Counts)) then
      Inc(Counts[Entry.Desktop]);
  end;
  FSwitcher.SetWindowCounts(Counts);
end;

procedure TTaskbarWindow.DesktopsChanged;
begin
  FBand.SetCurrentDesktop(FDesktops.Current);
  CountDesktopWindows;
  FPreviews.Close;
  ArrangeControls;
end;

{ --- The Start menu ------------------------------------------------------------- }

procedure TTaskbarWindow.OpenStartMenu;
begin
  if FStartMenu.IsOpen then
    Exit;
  FStartButton.Down := True;
  FStartMenu.Open(Self, ScreenRectangleOf(FStartButton.PixelBounds));
end;

procedure TTaskbarWindow.ToggleStartMenu;
begin
  if FStartMenu.IsOpen then
    FStartMenu.Close
  else
    OpenStartMenu;
end;

procedure TTaskbarWindow.StartClicked(Sender: TControl);
begin
  ToggleStartMenu;
end;

{ What the Start menu cannot do itself: the network flyout opens from
  the notification area's end of the taskbar. }
procedure TTaskbarWindow.StartMenuRequested(Request: TStartMenuRequest);
begin
  case Request of
    RequestConnectTo:
      TNetworkPopup.CreateNetworkPopup(Self, TaskbarBounds.Right - 80, (TaskbarBounds.Top +
        TaskbarBounds.Bottom) div 2).Open;
    RequestRun:
      OpenRunDialog;
    RequestProperties:
      if Assigned(FOnStartMenuPropertiesChosen) then
        FOnStartMenuPropertiesChosen()
      else if Assigned(FOnPropertiesChosen) then
        FOnPropertiesChosen();
  end;
end;

procedure TTaskbarWindow.StartMenuClosed(Sender: TControl);
begin
  FStartButton.Down := False;
end;

function TTaskbarWindow.ProgramPinned(const ProgramName: string): Boolean;
begin
  Result := FBand.IsPinned(ProgramName);
end;

procedure TTaskbarWindow.PinChanged(const ProgramName: string; Pinned: Boolean);
begin
  FBand.SetPinned(ProgramName, Pinned);
  FOptions := FBand.Options;
end;

{ --- The band's menus and thumbnails --------------------------------------------- }

procedure TTaskbarWindow.BandMenu(Sender: TTaskBand; Kind: TTaskMenuKind; Group, Window: LongInt; X, Y: LongInt);
var
  Menu: TProgramMenu;
  Anchor: TRectangle;
  Windows: TLongWordArray;
begin
  FPreviews.Close;
  Anchor := ScreenRectangleOf(OffsetRectangle(FBand.ButtonBounds(Group, Window), FBand.PixelBounds.Left,
    FBand.PixelBounds.Top));
  Windows := FBand.GroupWindowIds(Group);
  if (Window >= 0) and (Window < Length(Windows)) then
    Windows := Copy(Windows, Window, 1);
  if Kind = TaskMenuWindow then
  begin
    FWindowMenu.Open(Self, FWindowList, Windows, FDesktops, ScreenLeft + Unscaled(FBand.PixelBounds.Left + X),
      ScreenTop + Unscaled(FBand.PixelBounds.Top + Y));
    Exit;
  end;
  Menu := TProgramMenu.CreateProgramMenu(Self, FBand.GroupProgram(Group), FBand.GroupCaption(Group),
    FBand.GroupPinned(Group), FBand.GroupWindowIds(Group), Anchor);
  Menu.OnPinChanged := @PinChanged;
  Menu.Open;
end;

procedure TTaskbarWindow.OpenWindowMenu(WindowId: LongWord; Left, Top: LongInt);
var
  Windows: TLongWordArray;
begin
  Windows := nil;
  Insert(WindowId, Windows, 0);
  FWindowMenu.Open(Self, FWindowList, Windows, FDesktops, Left, Top);
end;

procedure TTaskbarWindow.BandPreview(Sender: TTaskBand; Group, Window: LongInt; const Button: TRectangle;
  Shown: Boolean);
begin
  FPreviews.ButtonHovered(Group, Window, Shown);
end;

{ A button's place on the screen, for what opens from it. }
function TTaskbarWindow.ButtonPlace(Group, Window: LongInt): TRectangle;
begin
  Result := ScreenRectangleOf(OffsetRectangle(FBand.ButtonBounds(Group, Window), FBand.PixelBounds.Left,
    FBand.PixelBounds.Top));
end;

procedure TTaskbarWindow.CycleButtons(Step: LongInt);
begin
  FPreviews.Cycle(Step);
end;

procedure TTaskbarWindow.FinishCycling;
begin
  FPreviews.FinishCycling;
end;

procedure TTaskbarWindow.NotificationIconChanged(const Message: TWindowMessage);
begin
  FTray.IconChanged(Message);
end;

procedure TTaskbarWindow.KeyboardChanged;
begin
  FTray.KeyboardChanged;
end;

procedure TTaskbarWindow.NotificationShown(const Message: TWindowMessage);
begin
  FTray.NotificationShown(Message);
end;

procedure TTaskbarWindow.OpenNotificationOverflow;
begin
  FTray.OpenOverflow;
end;

procedure TTaskbarWindow.CustomizeNotificationIcons;
begin
  FTray.CustomizeIcons;
end;

procedure TTaskbarWindow.TrayChanged;
begin
  ArrangeControls;
end;

procedure TTaskbarWindow.ActivateButton(Index: LongInt; StartAnew: Boolean);
begin
  if (Index >= 0) and (Index < FBand.GroupCount) then
    FBand.ActivateGroup(Index, StartAnew);
end;

procedure TTaskbarWindow.HintShown(Sender: TControl; const Text: string);
begin
  Say('tooltip ' + Text);
end;

{ --- Show desktop, desktops, the taskbar's menu --------------------------------------- }

procedure TTaskbarWindow.ToggleShowDesktop;
begin
  Say('show-desktop');
  Desktop.ShowDesktop.ToggleShowDesktop(FWindowList, FDesktops.Current);
end;

procedure TTaskbarWindow.ShowDesktopClicked(Sender: TControl);
begin
  StopTimer(DesktopPeekTimer);
  if FDesktopPeeking then
  begin
    FDesktopPeeking := False;
    PeekAtWindow(0, False);
  end;
  Say('show-desktop');
  Desktop.ShowDesktop.ToggleShowDesktop(FWindowList, FDesktops.Current);
end;

procedure TTaskbarWindow.ShowDesktopHover(Sender: TShowDesktopButton; Hovering: Boolean);
begin
  if Hovering and FOptions.Peek then
  begin
    StartTimer(DesktopPeekTimer, DesktopPeekMilliseconds);
    Exit;
  end;
  StopTimer(DesktopPeekTimer);
  if FDesktopPeeking then
  begin
    FDesktopPeeking := False;
    PeekAtWindow(0, False);
    Say('peek-end');
  end;
end;

procedure TTaskbarWindow.SwitcherMenu(Sender: TDesktopSwitcher; Desktop: LongInt; X, Y: LongInt);
begin
  FSwitcherMenu.Open(Self, Desktop, ScreenLeft + Unscaled(Sender.PixelBounds.Left + X),
    ScreenTop + Unscaled(Sender.PixelBounds.Top + Y));
end;

procedure TTaskbarWindow.SwitcherTaskView;
begin
  if Assigned(FOnTaskViewChosen) then
    FOnTaskViewChosen();
end;

procedure TTaskbarWindow.TaskbarCommand(Command: TTaskbarCommand);
var
  NewOptions: TTaskbarOptions;
begin
  case Command of
    CommandDesktopSwitcher, CommandLock:
      begin
        NewOptions := FOptions;
        if Command = CommandLock then
          NewOptions.Locked := not NewOptions.Locked
        else
          NewOptions.DesktopSwitcher := not NewOptions.DesktopSwitcher;
        WriteTaskbarOptions(NewOptions);
        TakeOptions(NewOptions);
      end;
    CommandCascade, CommandStacked, CommandSideBySide:
      Arrange(Command);
    CommandShowDesktop:
      Desktop.ShowDesktop.ToggleShowDesktop(FWindowList, FDesktops.Current);
    CommandTaskManager:
      if Assigned(FOnTaskManagerChosen) then
        FOnTaskManagerChosen();
    CommandProperties:
      if Assigned(FOnPropertiesChosen) then
        FOnPropertiesChosen();
  end;
end;

{ The shown windows of the desktop shown, arranged in the work area. }
procedure TTaskbarWindow.Arrange(Command: TTaskbarCommand);
var
  Windows: TLongWordArray;
  Index: LongInt;
  Entry: TTaskWindow;
  Area: TRectangle;
  Frames: TFrames;
  Kind: TArrangement;
begin
  Windows := nil;
  for Index := 0 to FWindowList.Count - 1 do
  begin
    Entry := FWindowList[Index];
    if ((Entry.Flags and ShellWindowVisible) <> 0) and (((Entry.Flags and ShellWindowAllDesktops) <> 0) or
       (Entry.Desktop = FDesktops.Current)) then
      Insert(Entry.Id, Windows, Length(Windows));
  end;
  Area := WorkAreaBeside(FDisplay, FOptions.Edge, Thickness, FOptions.AutoHide);
  case Command of
    CommandCascade:
      Kind := ArrangeCascade;
    CommandStacked:
      Kind := ArrangeStacked;
  else
    Kind := ArrangeSideBySide;
  end;
  Frames := ArrangeWindows(Kind, Length(Windows), Area, Theme.TitleHeight + Theme.BorderWidth);
  Say(Format('arrange %d', [Length(Windows)]));
  for Index := 0 to High(Windows) do
    PlaceWindow(Windows[Index], Frames[Index].Left, Frames[Index].Top, RectangleWidth(Frames[Index]),
      RectangleHeight(Frames[Index]));
end;

{ --- The pointer on the taskbar itself ----------------------------------------------- }

procedure TTaskbarWindow.SetHidden(Value: Boolean);
begin
  if Value = FHidden then
    Exit;
  FHidden := Value;
  Say(BoolToStr(Value, 'taskbar-hidden', 'taskbar-shown'));
  Place;
end;

{ Near the edge facing the screen (pixels of the window). }
function TTaskbarWindow.OnInnerEdge(X, Y: LongInt): Boolean;
var
  Grip: LongInt;
begin
  Grip := Scaled(EdgeGrip);
  case FOptions.Edge of
    EdgeBottom:
      Result := Y < Grip;
    EdgeTop:
      Result := Y >= PixelHeight - Grip;
    EdgeLeft:
      Result := X >= PixelWidth - Grip;
  else
    Result := X < Grip;
  end;
end;

{ No part of the taskbar is at (X, Y): the taskbar itself, or the band
  where it has no button. }
function TTaskbarWindow.IsBare(X, Y: LongInt): Boolean;
var
  Control: TControl;
begin
  Control := Root.ControlAt(X, Y);
  Result := (Control = Root) or (Control = FBand);
end;

procedure TTaskbarWindow.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  inherited PointerDown(X, Y, Button);
  if (Button <> ButtonLeft) or FOptions.Locked then
    Exit;
  if not IsBare(X, Y) then
    Exit;
  if OnInnerEdge(X, Y) then
    FResizing := True
  else
    FMoving := True;
  SetCapture(True);
end;

procedure TTaskbarWindow.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  ScreenX: LongInt;
  ScreenY: LongInt;
  Size: LongInt;
  NewOptions: TTaskbarOptions;
  Edge: TTaskbarEdge;
begin
  inherited PointerMove(X, Y, Buttons);
  StopTimer(HideTimer);
  if FHidden then
    SetHidden(False);
  if not FOptions.Locked and not FResizing and not FMoving then
  begin
    if OnInnerEdge(X, Y) and IsBare(X, Y) then
    begin
      if IsHorizontal(FOptions.Edge) then
        SetPointerShape(PointerResizeVertical)
      else
        SetPointerShape(PointerResizeHorizontal);
    end
    else
      SetPointerShape(PointerArrow);
  end;
  if not FResizing and not FMoving then
    Exit;
  ScreenX := ScreenLeft + Unscaled(X);
  ScreenY := ScreenTop + Unscaled(Y);
  NewOptions := FOptions;
  if FMoving then
  begin
    Edge := NearestEdge(FDisplay, ScreenX, ScreenY);
    if Edge = FOptions.Edge then
      Exit;
    NewOptions.Edge := Edge;
  end
  else
  begin
    case FOptions.Edge of
      EdgeBottom:
        Size := FDisplay.Bottom - ScreenY;
      EdgeTop:
        Size := ScreenY - FDisplay.Top;
      EdgeLeft:
        Size := ScreenX - FDisplay.Left;
    else
      Size := FDisplay.Right - ScreenX;
    end;
    NewOptions.Rows := RowsForThickness(FOptions, Size);
    if NewOptions.Rows = FOptions.Rows then
      Exit;
  end;
  FOptions := NewOptions;
  FBand.SetOptions(FOptions);
  Place;
end;

procedure TTaskbarWindow.PointerUp(X, Y: LongInt; ReleasedButton: LongWord);
begin
  inherited PointerUp(X, Y, ReleasedButton);
  if FResizing or FMoving then
  begin
    FResizing := False;
    FMoving := False;
    SetCapture(False);
    { Kept for the next time (the change comes back as a settings
      change, which changes nothing more). }
    WriteTaskbarOptions(FOptions);
    Say(Format('taskbar %s %d', [EdgeName(FOptions.Edge), FOptions.Rows]));
    Exit;
  end;
  { A right click let go on the taskbar itself, where no button is. }
  if (ReleasedButton = ButtonRight) and IsBare(X, Y) then
  begin
    FPreviews.Close;
    FTaskbarMenu.Open(Self, ScreenLeft + Unscaled(X), ScreenTop + Unscaled(Y), FOptions.Locked,
      FOptions.DesktopSwitcher);
  end;
end;

procedure TTaskbarWindow.PointerLeave;
begin
  inherited PointerLeave;
  if FOptions.AutoHide then
    StartTimer(HideTimer, HideMilliseconds);
end;

procedure TTaskbarWindow.TimerFired(TimerId: LongWord);
begin
  case TimerId of
    ClockTimer:
      begin
        FTray.SetClock(ClockText);
        FTray.Tick;
      end;
    AnimationTimer:
      if FBand.Animating then
        FBand.Tick
      else
        StopTimer(AnimationTimer);
    HideTimer:
      begin
        StopTimer(HideTimer);
        { Not while something opened from it is up. }
        if FOptions.AutoHide and (Popup = nil) and not FPreviews.Showing then
          SetHidden(True)
        else if FOptions.AutoHide then
          StartTimer(HideTimer, HideMilliseconds);
      end;
    DesktopPeekTimer:
      begin
        StopTimer(DesktopPeekTimer);
        FDesktopPeeking := True;
        PeekAtWindow(0, True);
        Say('peek 0');
      end;
  end;
end;

{ The clock's format, a new time zone, or the taskbar's options: taken at
  once. }
procedure TTaskbarWindow.SettingsChanged(const Group: string; const Changes: TSettingChanges);
begin
  if Group = TaskbarSettingsGroup then
  begin
    TakeOptions(ReadTaskbarOptions);
    FTray.ReadVisibility;
    ArrangeControls;
    Exit;
  end;
  if (Group = DesktopSettingsGroup) and not ChangesInclude(Changes, ClockFormatSetting) then
    Exit;
  ClockFormat := RememberedClockFormat;
  FTray.SetClock(ClockText);
  ArrangeControls;
end;

procedure TTaskbarWindow.CloseRequested;
begin
  { The taskbar stays as long as the desktop runs. }
end;

end.
