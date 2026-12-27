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
  The Control Panel's window: the list of pages on the left (each with
  its icon: ControlPanel.PageList), a splitter that widens it, the page
  chosen on the right, and OK, Cancel and Apply along the bottom right.

  The window can be resized and maximized, down to the size every page
  was made for (its least): the list keeps its width and grows down,
  the page takes the rest - what on it is anchored to both sides or to
  the top and the bottom (lists, diagrams) stretches - and a page
  taller than the room there is scrolls up and down (Controls.ScrollBox:
  the wheel, its bar, the keys, and a control reached by Tab scrolled
  into view). Its place, size, maximized or not, and the list's width
  are kept for the next run (ControlPanel.WindowPlacement).

  Apply makes the changes of every page that has some (it can be
  pressed once something was changed); OK does the same and closes the
  window, unless a change failed; Cancel and the close button close it,
  forgetting what was not applied. Every second the page shown hears
  the time (the Date and Time page's clock moves on, the Network page's
  counters). When settings a page shows change elsewhere (the settings
  tool, another program), the page shown is loaded again unless the
  user changed something on it ("refreshed PAGE"); another page is
  loaded when it is shown anyway.
}
unit ControlPanel.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.Changes,
  Controls.Base,
  Controls.Window,
  Controls.ListBox,
  Controls.Buttons,
  Controls.Splitter,
  Controls.ScrollBox,
  ControlPanel.Pages,
  ControlPanel.PageList,
  ControlPanel.WindowPlacement;

type
  TControlPanelWindow = class(TControlWindow)
  private
    FPageList: TPageList;
    FSplitter: TSplitter;
    { Where the pages are, scrolling up and down. }
    FPageArea: TScrollBox;
    FButtonRow: TControl;
    FPages: array of TSettingsPage;
    { Its place when neither maximized nor snapped, kept for the next
      run (picked up a moment after a move or resize, once the server
      has said whether that was a maximize). }
    FPlacement: TWindowPlacement;
    FOkButton: TButton;
    FCancelButton: TButton;
    FApplyButton: TButton;
    FCurrent: LongInt;
    { The list is being set to the page shown: not a choice of the user's. }
    FFollowingList: Boolean;
    procedure AddPage(Page: TSettingsPage);
    procedure PageChosen(Sender: TControl);
    procedure PageModified(Sender: TControl);
    procedure OkClicked(Sender: TControl);
    procedure CancelClicked(Sender: TControl);
    procedure ApplyClicked(Sender: TControl);
    function ApplyAll: Boolean;
    procedure UpdateApplyButton;
    procedure KeepInWorkArea;
    procedure SubscribeToPageSettings;
    procedure PageSettingsChanged(const Group: string; const Changes: TSettingChanges);
    function MakeDialogButton(const Caption: string; Order: LongInt; Handler: TControlEvent): TButton;
    procedure NotePlacement;
    procedure TakeNormalPlace;
    procedure SavePlacement;
    procedure SplitterMoved(Sender: TControl);
  protected
    procedure TimerFired(Timer: LongWord); override;
    procedure CloseRequested; override;
    procedure ScaleChanged; override;
    procedure Resized; override;
    procedure Moved; override;
    procedure StateChanged; override;
  public
    constructor Create;
    { Shows the window where it was last (maximized if it was). }
    procedure ShowWhereItWas;
    destructor Destroy; override;
    { Shows the page whose name is Name ("display"); False if none is. }
    function ShowPageNamed(const Name: string): Boolean;
    procedure ShowPage(Index: LongInt);
    procedure TellPlaces;
  end;

implementation

uses
  SysUtils,
  Windowing.Protocol,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Theme,
  Windowing.Displays,
  Windowing.SettingsChanges,
  Controls.Dialogs,
  Controls.CommonDialogs,
  Controls.LayoutRules,
  ControlPanel.DisplayPage,
  ControlPanel.MousePage,
  ControlPanel.TouchpadPage,
  ControlPanel.KeyboardPage,
  ControlPanel.SoundPage,
  ControlPanel.DateTimePage,
  ControlPanel.NetworkPage,
  ControlPanel.BluetoothPage,
  ControlPanel.UsersPage,
  ControlPanel.LockPage,
  ControlPanel.ProblemReportsPage,
  ControlPanel.AppearancePage,
  ControlPanel.BackgroundPage,
  ControlPanel.PowerPage,
  ControlPanel.LaptopPage,
  ControlPanel.Usb4Page,
  ControlPanel.ProcessorsPage,
  ControlPanel.DevicesPage,
  ControlPanel.Report;

const
  ListWidth = 150;
  { The least the list may be dragged to. }
  NarrowestList = 110;
  { Between the splitter and the page. }
  PageGap = 3;
  { Above the row of buttons, and above the list (level with the page's
    frame under its heading). }
  ButtonRowGap = 10;
  ListDrop = 6;
  ClockTimer = 1;
  PlacementTimer = 2;
  { Milliseconds after a move or resize before its place is noted. }
  PlacementDelay = 400;
  { Logical units: the window as first shown, when it fits. }
  FirstWidth = 760;
  FirstHeight = 560;

{ The least the client area may be: every page at the size it was made
  for, with room for a scroll bar beside it. }
function LeastWidth: LongInt;
begin
  Result := DialogMargin + ListWidth + SplitterThickness + PageGap + PageWidth + Theme.ScrollBarWidth + DialogMargin;
end;

function LeastHeight: LongInt;
begin
  Result := DialogMargin + PageHeight + ButtonRowGap + DialogButtonHeight + DialogMargin;
end;

{ The work area of the first display (logical units), or the screen. }
procedure FirstWorkArea(out Left, Top, Width, Height: LongInt);
begin
  ConnectToDisplay;
  if not DescribeWorkArea(0, Left, Top, Width, Height) then
  begin
    Left := 0;
    Top := 0;
    Width := PixelsToLogical(ScreenWidth, DefaultScale);
    Height := PixelsToLogical(ScreenHeight, DefaultScale);
  end;
end;

{ Where the window goes: where it was, kept on the work area, or centred
  at its first size (smaller if the work area is). }
function PlacementToShow: TWindowPlacement;
var
  AreaLeft, AreaTop, AreaWidth, AreaHeight: LongInt;
  FrameTop: LongInt;
  FirstW, FirstH: LongInt;
begin
  FirstWorkArea(AreaLeft, AreaTop, AreaWidth, AreaHeight);
  FrameTop := Theme.TitleHeight + Theme.BorderWidth;
  FirstW := FirstWidth;
  if FirstW > AreaWidth - 2 * Theme.BorderWidth then
    FirstW := AreaWidth - 2 * Theme.BorderWidth;
  FirstH := FirstHeight;
  if FirstH > AreaHeight - FrameTop - Theme.BorderWidth then
    FirstH := AreaHeight - FrameTop - Theme.BorderWidth;
  if FirstW < LeastWidth then
    FirstW := LeastWidth;
  if FirstH < LeastHeight then
    FirstH := LeastHeight;
  Result := RememberedPlacement(LeastWidth, LeastHeight, FirstW, FirstH, ListWidth);
  if not Result.Known then
  begin
    Result.Left := AreaLeft + (AreaWidth - Result.Width) div 2;
    Result.Top := AreaTop + FrameTop + (AreaHeight - FrameTop - Result.Height) div 3;
  end;
  { Back on the work area if the displays changed since. }
  if Result.Left + Result.Width > AreaLeft + AreaWidth then
    Result.Left := AreaLeft + AreaWidth - Result.Width - Theme.BorderWidth;
  if Result.Top + Result.Height > AreaTop + AreaHeight then
    Result.Top := AreaTop + AreaHeight - Result.Height - Theme.BorderWidth;
  if Result.Left < AreaLeft + Theme.BorderWidth then
    Result.Left := AreaLeft + Theme.BorderWidth;
  if Result.Top < AreaTop + FrameTop then
    Result.Top := AreaTop + FrameTop;
end;

constructor TControlPanelWindow.Create;
begin
  FPlacement := PlacementToShow;
  inherited Create('Control Panel', FPlacement.Left, FPlacement.Top, FPlacement.Width, FPlacement.Height,
    WindowFramed or WindowResizable);
  IconName := 'app-control-panel';
  SetSizeLimits(LeastWidth, LeastHeight, 0, 0);
  Root.ContentPadding := UniformSpacing(DialogMargin);
  { OK, Cancel and Apply along the bottom, at the right. }
  FButtonRow := TControl.Create(Root);
  FButtonRow.SetBounds(0, 0, 0, DialogButtonHeight);
  FButtonRow.Margins := MakeSpacing(0, ButtonRowGap, 0, 0);
  FButtonRow.DockOrder := 0;
  FButtonRow.Align := AlignBottom;
  FApplyButton := MakeDialogButton('&Apply', 0, @ApplyClicked);
  FApplyButton.Enabled := False;
  FCancelButton := MakeDialogButton('Cancel', 1, @CancelClicked);
  FOkButton := MakeDialogButton('OK', 2, @OkClicked);
  FOkButton.IsDefault := True;
  { The list on the left, as wide as it was left, and its splitter. }
  FPageList := TPageList.Create(Root);
  FPageList.SetBounds(0, 0, FPlacement.ListWidth, 0);
  FPageList.Margins := MakeSpacing(0, ListDrop, 0, 0);
  FPageList.DockOrder := 1;
  FPageList.Align := AlignLeft;
  FSplitter := TSplitter.Create(Root);
  FSplitter.Pane := FPageList;
  FSplitter.MinimumWidth := NarrowestList;
  FSplitter.MinimumRest := PageGap + PageWidth + Theme.ScrollBarWidth;
  FSplitter.KeyboardMovable := True;
  FSplitter.DockOrder := 2;
  FSplitter.Align := AlignLeft;
  FSplitter.OnChange := @SplitterMoved;
  { The pages in the rest. }
  FPageArea := TScrollBox.Create(Root);
  FPageArea.Margins := MakeSpacing(PageGap, 0, 0, 0);
  FPageArea.Align := AlignClient;
  AddPage(TDisplayPage.CreatePage(FPageArea, Self, 'Display'));
  AddPage(TMousePage.CreatePage(FPageArea, Self, 'Mouse'));
  AddPage(TTouchpadPage.CreatePage(FPageArea, Self, 'Touchpad'));
  AddPage(TKeyboardPage.CreatePage(FPageArea, Self, 'Keyboard'));
  AddPage(TSoundPage.CreatePage(FPageArea, Self, 'Sound'));
  AddPage(TDateTimePage.CreatePage(FPageArea, Self, 'Date and Time'));
  AddPage(TNetworkPage.CreatePage(FPageArea, Self, 'Network'));
  AddPage(TBluetoothPage.CreatePage(FPageArea, Self, 'Bluetooth'));
  AddPage(TUsersPage.CreatePage(FPageArea, Self, 'Users'));
  AddPage(TLockPage.CreatePage(FPageArea, Self, 'Screen Lock'));
  AddPage(TAppearancePage.CreatePage(FPageArea, Self, 'Appearance'));
  AddPage(TBackgroundPage.CreatePage(FPageArea, Self, 'Desktop background'));
  AddPage(TPowerPage.CreatePage(FPageArea, Self, 'Power'));
  AddPage(TLaptopPage.CreatePage(FPageArea, Self, 'Laptop'));
  AddPage(TUsb4Page.CreatePage(FPageArea, Self, 'Thunderbolt and USB4'));
  AddPage(TProcessorsPage.CreatePage(FPageArea, Self, 'Processors'));
  AddPage(TDevicesPage.CreatePage(FPageArea, Self, 'Devices and drivers'));
  AddPage(TProblemReportsPage.CreatePage(FPageArea, Self, 'Problem Reports'));
  FPageList.OnChange := @PageChosen;
  DefaultControl := FOkButton;
  CancelControl := FCancelButton;
  FCurrent := -1;
  SubscribeToPageSettings;
  StartTimer(ClockTimer, 1000);
end;

destructor TControlPanelWindow.Destroy;
begin
  UnsubscribeFromSettings(@PageSettingsChanged);
  inherited Destroy;
end;

procedure TControlPanelWindow.SubscribeToPageSettings;
var
  Index: LongInt;
  Groups: TStringArray;
  GroupIndex: LongInt;
begin
  for Index := 0 to High(FPages) do
  begin
    Groups := FPages[Index].SettingsGroups;
    for GroupIndex := 0 to High(Groups) do
      SubscribeToSettings(Groups[GroupIndex], @PageSettingsChanged);
  end;
end;

function GroupsInclude(const Groups: TStringArray; const Group: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Groups) do
    if Groups[Index] = Group then
      Exit(True);
  Result := False;
end;

procedure TControlPanelWindow.PageSettingsChanged(const Group: string; const Changes: TSettingChanges);
var
  Page: TSettingsPage;
begin
  if (FCurrent < 0) or (FCurrent > High(FPages)) then
    Exit;
  Page := FPages[FCurrent];
  if Page.Modified or not GroupsInclude(Page.SettingsGroups, Group) then
    Exit;
  Page.Reload(Group);
  Invalidate;
  Say('refreshed ' + Page.PageName);
end;

function TControlPanelWindow.MakeDialogButton(const Caption: string; Order: LongInt;
  Handler: TControlEvent): TButton;
begin
  Result := TButton.Create(FButtonRow);
  Result.Text := Caption;
  Result.SetBounds(0, 0, DialogButtonWidth, DialogButtonHeight);
  Result.Margins := MakeSpacing(DialogButtonGap, 0, 0, 0);
  Result.DockOrder := Order;
  Result.Align := AlignRight;
  Result.OnClick := Handler;
end;

procedure TControlPanelWindow.ShowWhereItWas;
begin
  Show;
  if FPlacement.Maximized then
    Maximize;
end;

{ A moment after it moved or resized: the server has said by now
  whether it was maximized or snapped, which are not its own place. }
procedure TControlPanelWindow.NotePlacement;
begin
  StopTimer(PlacementTimer);
  StartTimer(PlacementTimer, PlacementDelay);
end;

procedure TControlPanelWindow.TakeNormalPlace;
begin
  if (WindowState <> WindowStateNormal) or WindowSnapped then
    Exit;
  FPlacement.Left := ScreenLeft;
  FPlacement.Top := ScreenTop;
  FPlacement.Width := ClientWidth;
  FPlacement.Height := ClientHeight;
end;

procedure TControlPanelWindow.SavePlacement;
begin
  TakeNormalPlace;
  if WindowState <> WindowStateMinimized then
    FPlacement.Maximized := WindowState = WindowStateMaximized;
  FPlacement.ListWidth := FSplitter.PaneWidth;
  RememberPlacement(FPlacement);
end;

procedure TControlPanelWindow.SplitterMoved(Sender: TControl);
begin
  if Visible and (FCurrent >= 0) then
    TellPlaces;
end;

procedure TControlPanelWindow.AddPage(Page: TSettingsPage);
begin
  { As large as it was made for (the least the area scrolls to), and
    filling the area when that is larger. }
  Page.SetBounds(0, 0, Page.DesignWidth, Page.DesignHeight);
  Page.Align := AlignClient;
  Page.Visible := False;
  Page.OnModified := @PageModified;
  SetLength(FPages, Length(FPages) + 1);
  FPages[High(FPages)] := Page;
  FPageList.AddPage(Page.Text, Page.PageName);
end;

procedure TControlPanelWindow.ShowPage(Index: LongInt);
begin
  if (Index < 0) or (Index > High(FPages)) then
    Exit;
  if (FCurrent >= 0) and (FCurrent <> Index) then
    FPages[FCurrent].Visible := False;
  if FCurrent <> Index then
  begin
    FCurrent := Index;
    FPageArea.ScrollTo(0, 0);
    if not FPages[Index].Modified then
      FPages[Index].Load;
    FPages[Index].Visible := True;
    FPages[Index].Shown;
  end;
  if FPageList.ItemIndex <> Index then
  begin
    FFollowingList := True;
    FPageList.ItemIndex := Index;
    FFollowingList := False;
  end;
  Say('page ' + FPages[Index].PageName);
  TellPlaces;
end;

function TControlPanelWindow.ShowPageNamed(const Name: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(FPages) do
    if (FPages[Index].PageName = Name) or ((Name = 'date') and (FPages[Index].PageName = 'datetime')) then
    begin
      ShowPage(Index);
      Exit(True);
    end;
  Result := False;
end;

procedure TControlPanelWindow.PageChosen(Sender: TControl);
begin
  if not FFollowingList then
    ShowPage(FPageList.ItemIndex);
end;

procedure TControlPanelWindow.PageModified(Sender: TControl);
begin
  UpdateApplyButton;
end;

procedure TControlPanelWindow.UpdateApplyButton;
var
  Index: LongInt;
  AnyModified: Boolean;
begin
  AnyModified := False;
  for Index := 0 to High(FPages) do
    if FPages[Index].Modified then
      AnyModified := True;
  FApplyButton.Enabled := AnyModified;
end;

function TControlPanelWindow.ApplyAll: Boolean;
var
  Index: LongInt;
begin
  Result := True;
  for Index := 0 to High(FPages) do
    if FPages[Index].Modified and not FPages[Index].Apply then
      Result := False;
  UpdateApplyButton;
end;

procedure TControlPanelWindow.ApplyClicked(Sender: TControl);
begin
  ApplyAll;
  TellPlaces;
end;

procedure TControlPanelWindow.OkClicked(Sender: TControl);
begin
  if ApplyAll then
  begin
    SavePlacement;
    Say('closed');
    QuitMessageLoop(0);
  end;
end;

procedure TControlPanelWindow.CancelClicked(Sender: TControl);
begin
  SavePlacement;
  Say('cancelled');
  QuitMessageLoop(0);
end;

procedure TControlPanelWindow.CloseRequested;
begin
  SavePlacement;
  Say('closed');
  QuitMessageLoop(0);
end;

procedure TControlPanelWindow.TimerFired(Timer: LongWord);
begin
  if Timer = ClockTimer then
  begin
    if FCurrent >= 0 then
      FPages[FCurrent].Tick;
  end
  else if Timer = PlacementTimer then
  begin
    StopTimer(PlacementTimer);
    TakeNormalPlace;
  end
  else
    inherited TimerFired(Timer);
end;

procedure TControlPanelWindow.KeepInWorkArea;
var
  AreaLeft, AreaTop, AreaWidth, AreaHeight: LongInt;
  Left: LongInt;
  Top: LongInt;
  FrameTop: LongInt;
  Width: LongInt;
  Height: LongInt;
begin
  if not DescribeWorkArea(0, AreaLeft, AreaTop, AreaWidth, AreaHeight) then
    Exit;
  FrameTop := Theme.TitleHeight + Theme.BorderWidth;
  { Larger than the work area now (a higher scale): as large as fits,
    though never below the least the pages need. }
  if WindowState = WindowStateNormal then
  begin
    Width := ClientWidth;
    Height := ClientHeight;
    if Width > AreaWidth - 2 * Theme.BorderWidth then
      Width := AreaWidth - 2 * Theme.BorderWidth;
    if Height > AreaHeight - FrameTop - Theme.BorderWidth then
      Height := AreaHeight - FrameTop - Theme.BorderWidth;
    if Width < LeastWidth then
      Width := LeastWidth;
    if Height < LeastHeight then
      Height := LeastHeight;
    if (Width <> ClientWidth) or (Height <> ClientHeight) then
      SetClientSize(Width, Height);
  end;
  Left := ScreenLeft;
  Top := ScreenTop;
  if Left + ClientWidth + Theme.BorderWidth > AreaLeft + AreaWidth then
    Left := AreaLeft + AreaWidth - ClientWidth - Theme.BorderWidth;
  if Left - Theme.BorderWidth < AreaLeft then
    Left := AreaLeft + Theme.BorderWidth;
  if Top + ClientHeight + Theme.BorderWidth > AreaTop + AreaHeight then
    Top := AreaTop + AreaHeight - ClientHeight - Theme.BorderWidth;
  if Top - FrameTop < AreaTop then
    Top := AreaTop + FrameTop;
  if (Left <> ScreenLeft) or (Top <> ScreenTop) then
    MoveTo(Left, Top);
end;

procedure TControlPanelWindow.ScaleChanged;
begin
  inherited ScaleChanged;
  Say('scale ' + IntToStr(DisplayScale));
  { A denser display has fewer logical units: this window, which the
    user is changing the scale from, keeps itself in view, so its
    buttons can still be pressed. }
  KeepInWorkArea;
end;

procedure TControlPanelWindow.Resized;
begin
  inherited Resized;
  NotePlacement;
  { A new size or scale moves everything: say where it is now. }
  if Visible and (FCurrent >= 0) then
  begin
    Say('size ' + IntToStr(ClientWidth) + ' ' + IntToStr(ClientHeight));
    TellPlaces;
  end;
end;

procedure TControlPanelWindow.StateChanged;
begin
  inherited StateChanged;
  case WindowState of
    WindowStateMaximized: Say('maximized');
    WindowStateMinimized: Say('minimized');
  else
    Say('restored');
  end;
end;

procedure TControlPanelWindow.Moved;
begin
  inherited Moved;
  NotePlacement;
  { The server moved it (a smaller mode): its controls moved too. }
  if Visible and (FCurrent >= 0) then
    TellPlaces;
end;

procedure TControlPanelWindow.TellPlaces;
var
  Index: LongInt;
  RowMiddle: LongInt;
begin
  { The window's places move with it: after a new scale too. }
  PrepareToReceive;
  for Index := 0 to High(FPages) do
  begin
    RowMiddle := 2 + Index * FPageList.ItemHeight + FPageList.ItemHeight div 2;
    SayPlace('page-' + FPages[Index].PageName, Self, FPageList, Scaled(30), RowMiddle);
  end;
  SayControlPlace('ok', Self, FOkButton);
  SayControlPlace('cancel', Self, FCancelButton);
  SayControlPlace('apply', Self, FApplyButton);
  if FCurrent >= 0 then
    FPages[FCurrent].TellPlaces;
end;

end.
