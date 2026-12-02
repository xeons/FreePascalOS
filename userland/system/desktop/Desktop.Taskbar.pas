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
  Controls.Menus,
  Desktop.WindowList,
  Desktop.TaskbarOptions,
  Desktop.StartButton,
  Desktop.StartMenu,
  Desktop.TaskBand,
  Desktop.DesktopSwitcher,
  Desktop.NotificationArea,
  Desktop.ShowDesktopButton,
  Desktop.VolumeIndicator,
  Desktop.NetworkIndicator,
  Desktop.ThumbnailPopup,
  Desktop.WindowMenu,
  Desktop.TaskbarMenu,
  Desktop.Balloons,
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
    FNotificationArea: TNotificationArea;
    FShowDesktop: TShowDesktopButton;
    FThumbnails: TThumbnailPopup;
    FPreviewGroup: LongInt;
    { The window of the button (-1: all of the group's). }
    FPreviewWindow: LongInt;
    FPreviewButton: TRectangle;
    FWindowMenu: TWindowMenu;
    FTaskbarMenu: TTaskbarMenu;
    FSwitcherMenu: TMenuItem;
    FSwitcherDesktop: LongInt;
    FOnTaskViewChosen: TTaskbarEvent;
    FBalloons: TBalloons;
    FVolumeIndicator: TVolumeIndicator;
    FNetworkIndicator: TNetworkIndicator;
    FDesktopPeeking: Boolean;
    { Dragging the taskbar (unlocked): its inner edge, or itself. }
    FResizing: Boolean;
    FMoving: Boolean;
    FOnTaskManagerChosen: TTaskbarEvent;
    FOnPropertiesChosen: TTaskbarEvent;
    function Thickness: LongInt;
    procedure Place;
    procedure ArrangeControls;
    procedure ArrangeHorizontally;
    procedure ArrangeVertically;
    procedure TellPlaces;
    procedure SetHidden(Value: Boolean);
    function ScreenRectangleOf(const Pixels: TRectangle): TRectangle;
    function OnInnerEdge(X, Y: LongInt): Boolean;
    function IsBare(X, Y: LongInt): Boolean;
    procedure StartClicked(Sender: TControl);
    procedure StartMenuClosed(Sender: TControl);
    procedure BandMenu(Sender: TTaskBand; Kind: TTaskMenuKind; Group, Window: LongInt; X, Y: LongInt);
    procedure BandPreview(Sender: TTaskBand; Group, Window: LongInt; const Button: TRectangle; Shown: Boolean);
    procedure OpenThumbnails;
    procedure CloseThumbnails;
    procedure ThumbnailsEntered(Sender: TObject);
    procedure ThumbnailsLeft(Sender: TObject);
    procedure ThumbnailsDone(Sender: TObject);
    procedure PinChanged(const ProgramName: string; Pinned: Boolean);
    function ProgramPinned(const ProgramName: string): Boolean;
    procedure IconClicked(Sender: TNotificationArea; Index: LongInt; Button: LongWord);
    procedure OverflowIconClicked(Index: LongInt; Button: LongWord);
    procedure ChevronClicked(Sender: TControl);
    procedure ClockClicked(Sender: TControl);
    procedure ShowDesktopClicked(Sender: TControl);
    procedure ShowDesktopHover(Sender: TShowDesktopButton; Hovering: Boolean);
    procedure SwitcherMenu(Sender: TDesktopSwitcher; Desktop: LongInt; X, Y: LongInt);
    procedure TaskbarCommand(Command: TTaskbarCommand);
    procedure Arrange(Command: TTaskbarCommand);
    procedure SwitcherChosen(Item: TMenuItem);
    procedure HintShown(Sender: TControl; const Text: string);
    procedure SettingsChanged(const Group: string; const Changes: TSettingChanges);
    procedure CountDesktopWindows;
  protected
    procedure Resized; override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; ReleasedButton: LongWord); override;
    procedure PointerLeave; override;
    procedure TimerFired(TimerId: LongWord); override;
    procedure CloseRequested; override;
  public
    { On the first display, whose logical place and size these are. }
    constructor CreateTaskbar(WindowList: TWindowList; Desktops: TVirtualDesktops; const Display: TRectangle);
    destructor Destroy; override;
    { Follows the window list. }
    procedure WindowsChanged;
    { Takes an EventNotificationIconChanged. }
    procedure NotificationIconChanged(const Message: TWindowMessage);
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
    { The user's choices about the notification icons (a dialog). }
    procedure CustomizeNotificationIcons;
    property Options: TTaskbarOptions read FOptions;
    property Band: TTaskBand read FBand;
    property OnTaskManagerChosen: TTaskbarEvent read FOnTaskManagerChosen write FOnTaskManagerChosen;
    property OnPropertiesChosen: TTaskbarEvent read FOnPropertiesChosen write FOnPropertiesChosen;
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
  Desktop.Clock,
  Desktop.Settings,
  Desktop.TaskbarSettings,
  Desktop.TaskbarGeometry,
  Desktop.TaskbarPlace,
  Desktop.ProgramIdentity,
  Desktop.ProgramMenu,
  Desktop.CalendarFlyout,
  Desktop.NotificationOverflow,
  Desktop.NotificationIconsDialog,
  Desktop.WindowArrangement,
  Desktop.ShowDesktop,
  Desktop.RenameDialog,
  Desktop.VolumePopup,
  Desktop.NetworkPopup,
  Desktop.Report;

const
  ClockTimer = 1;
  AnimationTimer = 2;
  PreviewShowTimer = 3;
  PreviewHideTimer = 4;
  HideTimer = 5;
  DesktopPeekTimer = 6;
  ClockCheckMilliseconds = 1000;
  AnimationMilliseconds = 100;
  PreviewShowMilliseconds = 400;
  PreviewHideMilliseconds = 400;
  HideMilliseconds = 700;
  DesktopPeekMilliseconds = 500;
  { Logical units: around and between the parts, the Start button's and
    the notification area's height. }
  Margin = 3;
  Gap = 4;
  PartHeight = 24;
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
  FPreviewGroup := -1;
  Bounds := TaskbarRectangle(Display, FOptions.Edge, TaskbarThickness(FOptions), False);
  inherited Create('Taskbar', Bounds.Left, Bounds.Top, RectangleWidth(Bounds), RectangleHeight(Bounds),
    WindowTopmost or WindowNoActivate);
  FStartButton := TStartButton.Create(Root);
  FStartButton.Text := 'Start';
  FStartButton.OnClick := @StartClicked;
  FStartMenu := TStartMenu.Create;
  FStartMenu.OnClosed := @StartMenuClosed;
  FStartMenu.IsPinned := @ProgramPinned;
  FStartMenu.OnPinChanged := @PinChanged;
  FBand := TTaskBand.CreateBand(Root, WindowList);
  FBand.OnMenu := @BandMenu;
  FBand.OnPreview := @BandPreview;
  FSwitcher := TDesktopSwitcher.CreateSwitcher(Root, Desktops);
  FSwitcher.OnMenu := @SwitcherMenu;
  FNotificationArea := TNotificationArea.Create(Root);
  FNotificationArea.OnIconClicked := @IconClicked;
  FNotificationArea.OnClockClicked := @ClockClicked;
  FNotificationArea.OnChevronClicked := @ChevronClicked;
  FShowDesktop := TShowDesktopButton.Create(Root);
  FShowDesktop.OnClick := @ShowDesktopClicked;
  FShowDesktop.OnHover := @ShowDesktopHover;
  FWindowMenu := TWindowMenu.Create;
  FTaskbarMenu := TTaskbarMenu.Create;
  FTaskbarMenu.OnChosen := @TaskbarCommand;
  FBalloons := TBalloons.Create(Self);
  Hints.OnShown := @HintShown;
  ClockFormat := RememberedClockFormat;
  FNotificationArea.SetClock(ClockText);
  SubscribeToSettings(DesktopSettingsGroup, @SettingsChanged);
  SubscribeToSettings(TimeSettingsGroup, @SettingsChanged);
  SubscribeToSettings(TaskbarSettingsGroup, @SettingsChanged);
  FVolumeIndicator := TVolumeIndicator.Create;
  FVolumeIndicator.Refresh;
  FNetworkIndicator := TNetworkIndicator.Create;
  FNetworkIndicator.Refresh;
  FBand.SetOptions(FOptions);
  Place;
  StartTimer(ClockTimer, ClockCheckMilliseconds);
end;

destructor TTaskbarWindow.Destroy;
begin
  UnsubscribeFromSettings(@SettingsChanged);
  FThumbnails.Free;
  FStartMenu.Free;
  FWindowMenu.Free;
  FTaskbarMenu.Free;
  FSwitcherMenu.Free;
  FBalloons.Free;
  FVolumeIndicator.Free;
  FNetworkIndicator.Free;
  inherited Destroy;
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
  Area := WorkAreaBeside(FDisplay, FOptions.Edge, Thickness, FOptions.AutoHide);
  SetWorkArea(0, Area.Left, Area.Top, RectangleWidth(Area), RectangleHeight(Area));
end;

procedure TTaskbarWindow.PlaceOnDisplay(const Display: TRectangle);
begin
  FDisplay := Display;
  Place;
end;

procedure TTaskbarWindow.TakeOptions(const Options: TTaskbarOptions);
begin
  FOptions := Options;
  if not FOptions.AutoHide then
    FHidden := False;
  FBand.SetOptions(FOptions);
  FDesktops.TakeOptions(FOptions);
  Place;
  if FOptions.AutoHide and not FHidden then
    StartTimer(HideTimer, HideMilliseconds);
end;

procedure TTaskbarWindow.ArrangeHorizontally;
var
  StartWidth: LongInt;
  AreaWidth: LongInt;
  SwitcherWidth: LongInt;
  Right: LongInt;
  Top: LongInt;
  Height: LongInt;
begin
  Height := ClientHeight;
  Top := (Height - PartHeight) div 2;
  if FOptions.Rows > 1 then
    Top := (Height div FOptions.Rows - PartHeight) div 2;
  StartWidth := FStartButton.PreferredWidth;
  FStartButton.SetBounds(Margin, Top, StartWidth, PartHeight);
  Right := ClientWidth - TShowDesktopButton.Thickness;
  FShowDesktop.SetBounds(Right, 0, TShowDesktopButton.Thickness, Height);
  AreaWidth := FNotificationArea.PreferredWidth;
  Right := Right - Gap - AreaWidth;
  FNotificationArea.SetBounds(Right, (Height - PartHeight) div 2, AreaWidth, PartHeight);
  if FOptions.DesktopSwitcher then
  begin
    SwitcherWidth := FSwitcher.PreferredLength(PartHeight);
    Right := Right - Gap - SwitcherWidth;
    FSwitcher.SetBounds(Right, (Height - PartHeight) div 2, SwitcherWidth, PartHeight);
  end;
  FBand.SetBounds(Margin + StartWidth + Gap, 0, Right - Gap - (Margin + StartWidth + Gap), Height);
end;

procedure TTaskbarWindow.ArrangeVertically;
var
  Width: LongInt;
  Bottom: LongInt;
  AreaHeight: LongInt;
  SwitcherHeight: LongInt;
  Top: LongInt;
begin
  Width := ClientWidth;
  FStartButton.SetBounds(Margin, Margin, Width - 2 * Margin, PartHeight);
  Top := Margin + PartHeight + Gap;
  Bottom := ClientHeight - TShowDesktopButton.Thickness;
  FShowDesktop.SetBounds(0, Bottom, Width, TShowDesktopButton.Thickness);
  AreaHeight := FNotificationArea.PreferredHeight(Width - 2 * Margin);
  Bottom := Bottom - Gap - AreaHeight;
  FNotificationArea.SetBounds(Margin, Bottom, Width - 2 * Margin, AreaHeight);
  if FOptions.DesktopSwitcher then
  begin
    SwitcherHeight := FSwitcher.PreferredLength(Width);
    Bottom := Bottom - Gap - SwitcherHeight;
    FSwitcher.SetBounds(0, Bottom, Width, SwitcherHeight);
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
  FNotificationArea.Vertical := not Horizontal;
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
  Index: LongInt;
  Bounds: TRectangle;
begin
  Bounds := FStartButton.PixelBounds;
  SayPlace('start', Self, (Bounds.Left + Bounds.Right) div 2, (Bounds.Top + Bounds.Bottom) div 2);
  for Index := 0 to FNotificationArea.IconCount - 1 do
  begin
    Bounds := FNotificationArea.IconBounds(Index);
    if RectangleWidth(Bounds) = 0 then
      Continue;
    Bounds := OffsetRectangle(Bounds, FNotificationArea.PixelBounds.Left, FNotificationArea.PixelBounds.Top);
    SayPlace(Format('notification-%u', [FNotificationArea.Icons[Index].Number]), Self,
      (Bounds.Left + Bounds.Right) div 2, (Bounds.Top + Bounds.Bottom) div 2);
  end;
  if FNotificationArea.HasHiddenIcons then
  begin
    Bounds := OffsetRectangle(FNotificationArea.ChevronBounds, FNotificationArea.PixelBounds.Left,
      FNotificationArea.PixelBounds.Top);
    SayPlace('notification-chevron', Self, (Bounds.Left + Bounds.Right) div 2, (Bounds.Top + Bounds.Bottom) div 2);
  end;
  Bounds := OffsetRectangle(FNotificationArea.ClockBounds, FNotificationArea.PixelBounds.Left,
    FNotificationArea.PixelBounds.Top);
  SayPlace('clock', Self, (Bounds.Left + Bounds.Right) div 2, (Bounds.Top + Bounds.Bottom) div 2);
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
  if FThumbnails <> nil then
    OpenThumbnails;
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
  CloseThumbnails;
  ArrangeControls;
end;

procedure TTaskbarWindow.NotificationIconChanged(const Message: TWindowMessage);
begin
  FNotificationArea.TakeChange(Message, ProgramNameOfProcess(QWord(LongWord(Message.Width))));
  { The icon under the pointer may be another one now. }
  Hints.Dismiss;
  ArrangeControls;
end;

procedure TTaskbarWindow.NotificationShown(const Message: TWindowMessage);
var
  Index: LongInt;
begin
  { A program whose icon the user hid entirely shows none. }
  Index := FNotificationArea.IndexOfNumber(Message.Code);
  if (Index >= 0) and (FNotificationArea.Icons[Index].Visibility = IconHidden) then
  begin
    AnswerNotification(LongWord(Message.Value), NotificationAnswerDismissed);
    Say('balloon-suppressed ' + FNotificationArea.Icons[Index].Key);
    Exit;
  end;
  FBalloons.TakeNotification(Message);
end;

{ --- The Start menu ------------------------------------------------------------- }

procedure TTaskbarWindow.OpenStartMenu;
begin
  if FStartButton.Down then
    Exit;
  FStartButton.Down := True;
  FStartMenu.Open(Self, ScreenRectangleOf(FStartButton.PixelBounds));
end;

procedure TTaskbarWindow.StartClicked(Sender: TControl);
begin
  OpenStartMenu;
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
  CloseThumbnails;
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
  if not Shown or (Group < 0) then
  begin
    StopTimer(PreviewShowTimer);
    if FThumbnails <> nil then
      StartTimer(PreviewHideTimer, PreviewHideMilliseconds);
    Exit;
  end;
  StopTimer(PreviewHideTimer);
  FPreviewGroup := Group;
  FPreviewWindow := Window;
  FPreviewButton := ScreenRectangleOf(OffsetRectangle(Button, FBand.PixelBounds.Left, FBand.PixelBounds.Top));
  { Moving from one button to the next while they show: at once. }
  if FThumbnails <> nil then
    OpenThumbnails
  else
    StartTimer(PreviewShowTimer, PreviewShowMilliseconds);
end;

procedure TTaskbarWindow.OpenThumbnails;
var
  Windows: TLongWordArray;
begin
  StopTimer(PreviewShowTimer);
  if (FPreviewGroup < 0) or (FPreviewGroup >= FBand.GroupCount) or (Popup <> nil) then
    Exit;
  Windows := FBand.GroupWindowIds(FPreviewGroup);
  { A button of one window of the group: that window's alone. }
  if (FPreviewWindow >= 0) and (FPreviewWindow < Length(Windows)) then
    Windows := Copy(Windows, FPreviewWindow, 1);
  if Length(Windows) = 0 then
  begin
    CloseThumbnails;
    Exit;
  end;
  if (FThumbnails <> nil) and FThumbnails.ShowsWindows(Windows) then
    Exit;
  CloseThumbnails;
  FThumbnails := TThumbnailPopup.CreateThumbnails(Self, FWindowList, Windows, FPreviewButton, FOptions.Peek);
  FThumbnails.OnPointerInside := @ThumbnailsEntered;
  FThumbnails.OnPointerOutside := @ThumbnailsLeft;
  FThumbnails.OnDone := @ThumbnailsDone;
  FThumbnails.Open;
end;

procedure TTaskbarWindow.CloseThumbnails;
begin
  StopTimer(PreviewShowTimer);
  StopTimer(PreviewHideTimer);
  FreeAndNil(FThumbnails);
end;

procedure TTaskbarWindow.ThumbnailsEntered(Sender: TObject);
begin
  StopTimer(PreviewHideTimer);
end;

procedure TTaskbarWindow.ThumbnailsLeft(Sender: TObject);
begin
  StartTimer(PreviewHideTimer, PreviewHideMilliseconds);
end;

{ A thumbnail was chosen: it closes once its own event is over. }
procedure TTaskbarWindow.ThumbnailsDone(Sender: TObject);
begin
  StartTimer(PreviewHideTimer, 1);
end;

procedure TTaskbarWindow.ActivateButton(Index: LongInt; StartAnew: Boolean);
begin
  if (Index >= 0) and (Index < FBand.GroupCount) then
    FBand.ActivateGroup(Index, StartAnew);
end;

procedure TTaskbarWindow.CycleButtons(Step: LongInt);
var
  Group: LongInt;
begin
  if FBand.GroupCount = 0 then
    Exit;
  if FPreviewGroup < 0 then
  begin
    if Step > 0 then
      Group := 0
    else
      Group := FBand.GroupCount - 1;
  end
  else
    Group := (FPreviewGroup + Step + FBand.GroupCount) mod FBand.GroupCount;
  FPreviewGroup := Group;
  FPreviewWindow := -1;
  Say('cycle ' + FBand.GroupProgram(Group));
  FPreviewButton := ScreenRectangleOf(OffsetRectangle(FBand.ButtonBounds(Group, -1), FBand.PixelBounds.Left,
    FBand.PixelBounds.Top));
  CloseThumbnails;
  FPreviewGroup := Group;
  OpenThumbnails;
end;

procedure TTaskbarWindow.FinishCycling;
var
  Group: LongInt;
begin
  Group := FPreviewGroup;
  CloseThumbnails;
  FPreviewGroup := -1;
  if (Group >= 0) and (Group < FBand.GroupCount) then
    FBand.ActivateGroup(Group, False);
end;

{ --- The notification area -------------------------------------------------------- }

procedure TTaskbarWindow.IconClicked(Sender: TNotificationArea; Index: LongInt; Button: LongWord);
var
  Picture: LongWord;
  Icon: TRectangle;
  X: LongInt;
  Y: LongInt;
begin
  Picture := FNotificationArea.Icons[Index].Picture;
  Icon := FNotificationArea.IconBounds(Index);
  if RectangleWidth(Icon) = 0 then
    Icon := FNotificationArea.ChevronBounds;
  Icon := ScreenRectangleOf(OffsetRectangle(Icon, FNotificationArea.PixelBounds.Left,
    FNotificationArea.PixelBounds.Top));
  X := (Icon.Left + Icon.Right) div 2;
  Y := (Icon.Top + Icon.Bottom) div 2;
  if (Button = ButtonLeft) and (Picture in [NotificationPictureVolume, NotificationPictureVolumeMuted]) then
    TVolumePopup.CreateVolumePopup(Self, X, Y).Open
  else if (Button = ButtonLeft) and IsNetworkPicture(Picture) then
    TNetworkPopup.CreateNetworkPopup(Self, X, Y).Open
  else
  begin
    { Another program's icon: the program hears of the click. }
    Say(Format('notification-clicked %u %u', [FNotificationArea.Icons[Index].Number, Button]));
    ClickNotificationIcon(FNotificationArea.Icons[Index].Number, Button);
  end;
end;

procedure TTaskbarWindow.OverflowIconClicked(Index: LongInt; Button: LongWord);
begin
  if (Index >= 0) and (Index < FNotificationArea.IconCount) then
    IconClicked(FNotificationArea, Index, Button);
end;

procedure TTaskbarWindow.ChevronClicked(Sender: TControl);
begin
  OpenNotificationOverflow;
end;

procedure TTaskbarWindow.OpenNotificationOverflow;
var
  Overflow: TNotificationOverflow;
  Chevron: TRectangle;
begin
  Chevron := FNotificationArea.ChevronBounds;
  if RectangleWidth(Chevron) = 0 then
    Chevron := FNotificationArea.ClockBounds;
  Chevron := ScreenRectangleOf(OffsetRectangle(Chevron, FNotificationArea.PixelBounds.Left,
    FNotificationArea.PixelBounds.Top));
  Overflow := TNotificationOverflow.CreateOverflow(Self, FNotificationArea, (Chevron.Left + Chevron.Right) div 2,
    (Chevron.Top + Chevron.Bottom) div 2);
  Overflow.OnIconClicked := @OverflowIconClicked;
  Overflow.OnCustomize := @CustomizeNotificationIcons;
  Overflow.Open;
end;

procedure TTaskbarWindow.CustomizeNotificationIcons;
begin
  if EditNotificationIcons(FNotificationArea) then
  begin
    FNotificationArea.ReadVisibility;
    ArrangeControls;
  end;
end;

procedure TTaskbarWindow.ClockClicked(Sender: TControl);
var
  Clock: TRectangle;
begin
  Clock := ScreenRectangleOf(OffsetRectangle(FNotificationArea.ClockBounds, FNotificationArea.PixelBounds.Left,
    FNotificationArea.PixelBounds.Top));
  TCalendarFlyout.CreateFlyout(Self, (Clock.Left + Clock.Right) div 2, (Clock.Top + Clock.Bottom) div 2,
    FOptions.ExtraClocks).Open;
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

const
  SwitchTag = 1;
  RenameTag = 2;
  RemoveTag = 3;
  NewTag = 4;
  TaskViewTag = 5;

{ A right click on the switcher: the desktop under the pointer's menu
  (or only New desktop and Task view off the desktops). }
procedure TTaskbarWindow.SwitcherMenu(Sender: TDesktopSwitcher; Desktop: LongInt; X, Y: LongInt);
var
  Item: TMenuItem;
  List: TMenuList;
  Index: LongInt;
begin
  FSwitcherDesktop := Desktop;
  FreeAndNil(FSwitcherMenu);
  FSwitcherMenu := TMenuItem.Create('');
  if Desktop >= 0 then
  begin
    Item := FSwitcherMenu.Add('&Switch to ' + FDesktops.Name(Desktop), @SwitcherChosen);
    Item.Tag := SwitchTag;
    Item.Enabled := Desktop <> FDesktops.Current;
    FSwitcherMenu.Add('&Rename...', @SwitcherChosen).Tag := RenameTag;
    Item := FSwitcherMenu.Add('Re&move', @SwitcherChosen);
    Item.Tag := RemoveTag;
    Item.Enabled := FDesktops.Count > 1;
    FSwitcherMenu.AddSeparator;
  end;
  Item := FSwitcherMenu.Add('&New desktop', @SwitcherChosen);
  Item.Tag := NewTag;
  Item.Enabled := FDesktops.Count < MaximumDesktops;
  FSwitcherMenu.Add('&Task view', @SwitcherChosen).Tag := TaskViewTag;
  List := ShowPopupMenu(Self, FSwitcherMenu, ScreenLeft + Unscaled(Sender.PixelBounds.Left + X),
    ScreenTop + Unscaled(Sender.PixelBounds.Top + Y));
  TWindow(List.Host.OwnerWindow).PrepareToReceive;
  for Index := 0 to FSwitcherMenu.Count - 1 do
    if not FSwitcherMenu[Index].IsSeparator then
      SayPlace('switcher-' + LowerCase(StringReplace(FSwitcherMenu[Index].Caption, ' ', '-', [rfReplaceAll])),
        TWindow(List.Host.OwnerWindow), Scaled(40), Scaled(PopupMenuItemTop(FSwitcherMenu, Index) +
        Theme.MenuItemHeight div 2));
end;

procedure TTaskbarWindow.SwitcherChosen(Item: TMenuItem);
var
  NewName: string;
begin
  Say('context ' + LowerCase(Item.Caption));
  case Item.Tag of
    SwitchTag:
      FDesktops.Switch(FSwitcherDesktop);
    RenameTag:
      if AskDesktopName(FDesktops.Name(FSwitcherDesktop), NewName) then
        FDesktops.Rename(FSwitcherDesktop, NewName);
    RemoveTag:
      FDesktops.Remove(FSwitcherDesktop);
    NewTag:
      FDesktops.Add(True);
    TaskViewTag:
      if Assigned(FOnTaskViewChosen) then
        FOnTaskViewChosen();
  end;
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
    CloseThumbnails;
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
        FNotificationArea.SetClock(ClockText);
        FVolumeIndicator.Refresh;
        FNetworkIndicator.Refresh;
      end;
    AnimationTimer:
      if FBand.Animating then
        FBand.Tick
      else
        StopTimer(AnimationTimer);
    PreviewShowTimer:
      OpenThumbnails;
    PreviewHideTimer:
      CloseThumbnails;
    HideTimer:
      begin
        StopTimer(HideTimer);
        { Not while something opened from it is up. }
        if FOptions.AutoHide and (Popup = nil) and (FThumbnails = nil) then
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
    FNotificationArea.ReadVisibility;
    ArrangeControls;
    Exit;
  end;
  if (Group = DesktopSettingsGroup) and not ChangesInclude(Changes, ClockFormatSetting) then
    Exit;
  ClockFormat := RememberedClockFormat;
  FNotificationArea.SetClock(ClockText);
  ArrangeControls;
end;

procedure TTaskbarWindow.CloseRequested;
begin
  { The taskbar stays as long as the desktop runs. }
end;

end.
