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
  The Device Manager's window:

    menus and a command bar   Refresh, the three views, Report, Copy
    a summary strip           the machine, how many devices, how many
                              without a driver, read as root or not
    the filter                a search box, "Needs attention" and
                              "Hidden devices"
    the tree of devices       (DeviceManager.DeviceTreePane) on the
                              left, its width dragged with a splitter
    the device chosen         (DeviceManager.DetailPane) on the right
    the timeline              (DeviceManager.TimelinePane) along the
                              bottom: the events of this boot, of the
                              device chosen and what is below it
    a status bar              where the data came from, problems

  Everything is read-only (stage M2 of the design): the data comes from
  libdevices' source, the device manager's nodes (/dev/devices) laid
  over the hardware data. The window follows the device manager's event
  stream: every second it takes what the open's queue holds, and when
  the tree it shows is no longer the kernel's (the generation moved, or
  events were lost) it reads the devices again, so devices appear and
  go as they are plugged in and out. Typing in the search box filters
  after a short pause; while the Resources page or the By resource view
  shows, the data is read again every few seconds for the interrupt
  rates, and so it is while a sensor is chosen (an accelerometer's
  axes, a temperature: its live readings).
}
unit DeviceManager.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Controls.Base,
  Controls.Window,
  Controls.Menus,
  Controls.CommandBar,
  Controls.ImageList,
  Controls.Panels,
  Controls.Labels,
  Controls.EditBox,
  Controls.Toggles,
  Controls.Splitter,
  Controls.StatusBar,
  Devices.Model,
  Devices.Source,
  Devices.Views,
  Devices.EventStream,
  Devices.Timeline,
  Devices.DevicePages,
  DeviceManager.Actions,
  DeviceManager.DeviceTreePane,
  DeviceManager.DetailPane,
  DeviceManager.TimelinePane;

type
  TDeviceManagerWindow = class(TControlWindow)
  private
    FSource: TDeviceSource;
    FDeviceTree: TDeviceTree;
    FLogLines: TStringList;
    FRates: TStringList;
    FCounts: TStringList;
    FCountsTime: QWord;
    FView: TDeviceView;
    FMenuBar: TMenuBar;
    FCommandImages: TImageList;
    FCommandBar: TCommandBar;
    FViewButtons: array[TDeviceView] of TCommandButton;
    FReportButton: TCommandButton;
    FViewItems: array[TDeviceView] of TMenuItem;
    FAttentionItem: TMenuItem;
    FHiddenItem: TMenuItem;
    FActionItems: array[TDeviceManagerAction] of TMenuItem;
    FEditMenu: TMenuItem;
    FUndoItem: TMenuItem;
    FSummary: TPanel;
    FSummaryLabel: TLabel;
    FFilterBar: TPanel;
    FSearchBox: TEditBox;
    FAttentionBox: TCheckBox;
    FHiddenBox: TCheckBox;
    FTreePane: TDeviceTreePane;
    FTreeSplitter: TSplitter;
    FDetail: TDetailPane;
    FTimeline: TTimelinePane;
    FStatusBar: TStatusBar;
    FFollower: TDeviceEventFollower;
    FFilling: Boolean;
    FLiveSystem: Boolean;
    procedure TimelineFilterChanged(Sender: TControl);
    procedure BuildMenus;
    procedure BuildCommandBar;
    procedure BuildPanes;
    procedure ReadDevices;
    procedure NoteRates;
    procedure ShowView;
    procedure ShowChosen;
    procedure ShowSummary;
    procedure SetView(View: TDeviceView);
    procedure TellPlaces;
    function CurrentFilter: TDeviceFilter;
    function WantsRates: Boolean;
    procedure WriteReport;
    procedure FollowEvents;
    procedure TreeChanged(Sender: TControl);
    procedure PageChanged(Sender: TControl);
    procedure SearchChanged(Sender: TControl);
    procedure FilterBoxChanged(Sender: TControl);
    procedure RefreshClicked(Sender: TControl);
    procedure ByTypeClicked(Sender: TControl);
    procedure ByConnectionClicked(Sender: TControl);
    procedure ByResourceClicked(Sender: TControl);
    procedure ReportClicked(Sender: TControl);
    procedure CopyClicked(Sender: TControl);
    procedure RefreshChosen(Item: TMenuItem);
    procedure ViewChosen(Item: TMenuItem);
    procedure AttentionChosen(Item: TMenuItem);
    procedure HiddenChosen(Item: TMenuItem);
    procedure ExpandChosen(Item: TMenuItem);
    procedure FindChosen(Item: TMenuItem);
    procedure ReportChosen(Item: TMenuItem);
    procedure CopyChosen(Item: TMenuItem);
    procedure ExitChosen(Item: TMenuItem);
    procedure AboutChosen(Item: TMenuItem);
    procedure ActionChosen(Item: TMenuItem);
    procedure EditOpening(Item: TMenuItem);
    procedure UndoChosen(Item: TMenuItem);
    procedure EnableActions;
  protected
    procedure TimerFired(TimerId: LongWord); override;
    procedure CloseRequested; override;
  public
    constructor Create(Source: TDeviceSource);
    destructor Destroy; override;
    { Reads the devices and shows View, choosing DeviceId if given;
      Attention: only the devices that need attention. }
    procedure Start(View: TDeviceView; const DeviceId: string; Page: TDevicePage; Attention: Boolean);
    { Does Kind to the device chosen (the Action menu's), then reads the
      devices again. }
    procedure ActOnChosen(Kind: TDeviceManagerAction);
    { Edit > Undo: kept action Number (0: the newest). }
    procedure UndoAction(Number: Integer);
    { Says the chosen device's page (--say-page). }
    procedure SayPage;
    { The timeline's filter at start (--timeline-kind and the like). }
    procedure SetTimelineFilter(Kind: Integer; Severity: TEventSeverity; Earlier: Boolean);
    { The running system's devices (not a recording): the boots the
      driver service kept are laid over them. }
    property LiveSystem: Boolean read FLiveSystem write FLiveSystem;
  end;

implementation

uses
  Contnrs,
  Abi.SystemCalls,
  Sys.Time,
  Windowing.Windows,
  Controls.Keys,
  Controls.Dialogs,
  Controls.IconTheme,
  Controls.MessageBoxes,
  Controls.LayoutRules,
  HardwareReport.Destination,
  Devices.Report,
  Devices.BootHistory,
  Devices.DeviceSettings,
  DeviceManager.DriverActions,
  Sys.BootStart,
  DeviceManager.Output;

const
  ProgramName = 'Device Manager';
  SearchTimer = 1;
  RatesTimer = 2;
  EventsTimer = 3;
  SearchPauseMilliseconds = 300;
  RatesMilliseconds = 3000;
  EventsMilliseconds = 1000;
  TimelineHeight = 130;
  SummaryHeight = 30;
  FilterBarHeight = 34;
  StatusSourceWidth = 320;

constructor TDeviceManagerWindow.Create(Source: TDeviceSource);
begin
  inherited Create(ProgramName, 60, 40, 960, 640);
  IconName := 'app-device-manager';
  FSource := Source;
  CountersReader := Source.DeviceManager;
  FDeviceTree := TDeviceTree.Create;
  FRates := TStringList.Create;
  FCounts := TStringList.Create;
  if FSource.DeviceManager <> nil then
    FFollower := TDeviceEventFollower.Create(FSource.DeviceManager);
  BuildMenus;
  BuildCommandBar;
  FStatusBar := TStatusBar.Create(Root);
  BuildPanes;
end;

destructor TDeviceManagerWindow.Destroy;
begin
  inherited Destroy;
  FFollower.Free;
  FTreePane.Free;
  FDeviceTree.Free;
  FLogLines.Free;
  FRates.Free;
  FCounts.Free;
  FSource.Free;
  FCommandImages.Free;
end;

{ --- Building ---------------------------------------------------------------- }

procedure TDeviceManagerWindow.BuildMenus;
var
  Menu: TMenuItem;
  Item: TMenuItem;
  View: TDeviceView;
  Kind: TDeviceManagerAction;
begin
  FMenuBar := TMenuBar.Create(Root);
  Menu := FMenuBar.Menu.Add('&File');
  Item := Menu.Add('Write &Report...', @ReportChosen, 'Ctrl+S');
  AddItemAccelerator(Self, Item, KeyS, ModifierControl);
  Menu.AddSeparator;
  Menu.Add('E&xit', @ExitChosen);
  { Edit: Undo the newest kept action (Ctrl+Z), then the last few. }
  FEditMenu := FMenuBar.Menu.Add('&Edit');
  FEditMenu.OnOpening := @EditOpening;
  FUndoItem := FEditMenu.Add('&Undo', @UndoChosen, 'Ctrl+Z');
  FUndoItem.Tag := 0;
  AddItemAccelerator(Self, FUndoItem, KeyZ, ModifierControl);
  Menu := FMenuBar.Menu.Add('&View');
  for View := Low(TDeviceView) to High(TDeviceView) do
  begin
    FViewItems[View] := Menu.Add('Devices ' + LowerCase(ViewName(View)), @ViewChosen);
    FViewItems[View].Tag := Ord(View);
  end;
  Menu.AddSeparator;
  FAttentionItem := Menu.Add('Only Devices That Need &Attention', @AttentionChosen);
  FHiddenItem := Menu.Add('Show &Hidden Devices', @HiddenChosen);
  Menu.Add('&Expand All', @ExpandChosen);
  Menu.AddSeparator;
  Item := Menu.Add('&Find...', @FindChosen, 'Ctrl+F');
  AddItemAccelerator(Self, Item, KeyF, ModifierControl);
  Item := Menu.Add('&Refresh', @RefreshChosen, 'F5');
  AddItemAccelerator(Self, Item, KeyF5, 0);
  Menu := FMenuBar.Menu.Add('&Action');
  FActionItems[ActionDisable] := Menu.Add('&Disable Device...', @ActionChosen);
  FActionItems[ActionEnable] := Menu.Add('&Enable Device...', @ActionChosen);
  FActionItems[ActionRestart] := Menu.Add('Re&start Device...', @ActionChosen);
  FActionItems[ActionRebind] := Menu.Add('Re&bind Driver...', @ActionChosen);
  FActionItems[ActionReset] := Menu.Add('Rese&t Device...', @ActionChosen);
  FActionItems[ActionEject] := Menu.Add('Safely Remo&ve (Eject)...', @ActionChosen);
  Menu.AddSeparator;
  FActionItems[ActionLoadModule] := Menu.Add('L&oad Driver Module...', @ActionChosen);
  FActionItems[ActionRestartModule] := Menu.Add('Restart Driver &Module...', @ActionChosen);
  FActionItems[ActionReloadModule] := Menu.Add('S&wap Driver Module (Installed Version)...', @ActionChosen);
  FActionItems[ActionRollbackModule] := Menu.Add('Roll Back Driver Mo&dule...', @ActionChosen);
  FActionItems[ActionUnloadModule] := Menu.Add('&Unload Driver Module...', @ActionChosen);
  FActionItems[ActionDisableDriver] := Menu.Add('Disable Dri&ver...', @ActionChosen);
  FActionItems[ActionEnableDriver] := Menu.Add('Enable Driver...', @ActionChosen);
  FActionItems[ActionInstallDriver] := Menu.Add('Install Driver &Package...', @ActionChosen);
  Menu.AddSeparator;
  FActionItems[ActionHealth] := Menu.Add('&Health Reporter...', @ActionChosen);
  { The developer tools (an administrator's): checking mode, fault
    injection and the trace ring. }
  Item := Menu.Add('Developer &Tools');
  FActionItems[ActionCheckDriver] := Item.Add('&Checking Mode On or Off...', @ActionChosen);
  FActionItems[ActionInjectFaults] := Item.Add('&Fault Injection...', @ActionChosen);
  FActionItems[ActionTraceDevice] := Item.Add('&Trace Ring On or Off', @ActionChosen);
  Menu.AddSeparator;
  FActionItems[ActionAllowIdle] := Menu.Add('Allow &Idle Power-Down', @ActionChosen);
  FActionItems[ActionKeepUp] := Menu.Add('&Keep Powered Up', @ActionChosen);
  FActionItems[ActionAllowDevice] := Menu.Add('Allo&w Device to Connect...', @ActionChosen);
  FActionItems[ActionBlockDevice] := Menu.Add('Bloc&k Device...', @ActionChosen);
  FActionItems[ActionForget] := Menu.Add('&Forget Device...', @ActionChosen);
  Menu.AddSeparator;
  FActionItems[ActionRescan] := Menu.Add('Scan for &Hardware Changes', @ActionChosen);
  for Kind := Low(TDeviceManagerAction) to High(TDeviceManagerAction) do
    FActionItems[Kind].Tag := Ord(Kind);
  Menu.AddSeparator;
  Item := Menu.Add('&Copy Page', @CopyChosen, 'Ctrl+Shift+C');
  AddItemAccelerator(Self, Item, KeyC, ModifierControl or ModifierShift);
  Menu := FMenuBar.Menu.Add('&Help');
  Menu.Add('&About Device Manager', @AboutChosen);
end;

procedure TDeviceManagerWindow.BuildCommandBar;
begin
  FCommandImages := TImageList.Create(16, 16);
  FCommandBar := TCommandBar.Create(Root);
  FCommandBar.Align := AlignTop;
  FCommandBar.Images := FCommandImages;
  FCommandBar.AddCommand('Refresh', AddThemeIcon(FCommandImages, 'action-refresh'), 'Read the devices again (F5)',
    @RefreshClicked);
  FCommandBar.AddSeparator;
  FViewButtons[ViewByType] := FCommandBar.AddCommand('By type', AddThemeIcon(FCommandImages, 'device-display'),
    'The devices in their classes: display, network, sound...', @ByTypeClicked);
  FViewButtons[ViewByConnection] := FCommandBar.AddCommand('By connection', AddThemeIcon(FCommandImages,
    'computer'), 'The buses and what is on each, as the hardware connects them', @ByConnectionClicked);
  FViewButtons[ViewByResource] := FCommandBar.AddCommand('By resource', AddThemeIcon(FCommandImages,
    'device-processor'), 'Memory, I/O ports, interrupts and bus numbers, and who uses each', @ByResourceClicked);
  FCommandBar.AddSeparator;
  FReportButton := FCommandBar.AddCommand('Report', AddThemeIcon(FCommandImages, 'action-save'),
    'Write the hardware report with the devices, to attach to a bug (Ctrl+S)', @ReportClicked);
  FCommandBar.AddCommand('Copy', AddThemeIcon(FCommandImages, 'action-copy'),
    'Copy the page shown (Ctrl+Shift+C)', @CopyClicked);
  FCommandBar.OverflowButton.Visible := False;
end;

procedure TDeviceManagerWindow.BuildPanes;
var
  Search: TLabel;
begin
  FSummary := TPanel.Create(Root);
  FSummary.SetBounds(0, 0, 0, SummaryHeight);
  FSummary.Align := AlignTop;
  FSummaryLabel := TLabel.Create(FSummary);
  FSummaryLabel.Align := AlignClient;
  FSummaryLabel.Margins := MakeSpacing(10, 7, 10, 4);
  FFilterBar := TPanel.Create(Root);
  FFilterBar.SetBounds(0, 0, 0, FilterBarHeight);
  FFilterBar.Align := AlignTop;
  Search := TLabel.Create(FFilterBar);
  Search.Text := 'Search:';
  Search.SetBounds(10, 9, 52, 20);
  FSearchBox := TEditBox.Create(FFilterBar);
  FSearchBox.SetBounds(64, 5, 260, 24);
  FSearchBox.Placeholder := 'Name, identifier, driver or location';
  FSearchBox.Hint := 'Devices whose name, identifier (8086:a0c8, pci:v8086...), driver or location has these words';
  FSearchBox.OnChange := @SearchChanged;
  FAttentionBox := TCheckBox.Create(FFilterBar);
  FAttentionBox.Text := 'Needs attention';
  FAttentionBox.SetBounds(340, 7, 140, 20);
  FAttentionBox.Hint := 'Only the devices that are waiting, failed, disabled, have no driver or are gone';
  FAttentionBox.OnChange := @FilterBoxChanged;
  FHiddenBox := TCheckBox.Create(FFilterBar);
  FHiddenBox.Text := 'Hidden devices';
  FHiddenBox.SetBounds(490, 7, 140, 20);
  FHiddenBox.Hint := 'Show the devices hidden by default too: empty buses, and devices not connected now (greyed)';
  FHiddenBox.OnChange := @FilterBoxChanged;
  FTimeline := TTimelinePane.Create(Root);
  FTimeline.SetBounds(0, 0, 0, TimelineHeight);
  FTimeline.Align := AlignBottom;
  FTimeline.OnFilterChanged := @TimelineFilterChanged;
  FTreePane := TDeviceTreePane.Create(Root);
  FTreePane.Tree.SetBounds(0, 0, 380, 0);
  FTreePane.Tree.Align := AlignLeft;
  FTreePane.Tree.OnChange := @TreeChanged;
  FTreeSplitter := TSplitter.Create(Root);
  FTreeSplitter.Pane := FTreePane.Tree;
  FDetail := TDetailPane.Create(Root);
  FDetail.Align := AlignClient;
  FDetail.OnPageChange := @PageChanged;
end;

{ --- Reading ----------------------------------------------------------------- }

function TDeviceManagerWindow.WantsRates: Boolean;
begin
  { The resources' interrupt rates, and a sensor's readings (an
    accelerometer's axes, a thermal zone's temperature) as they move. }
  Result := (FView in [ViewByResource, ViewByPower]) or (FDetail.Page in [PageResources, PagePower, PagePerformance]) or
    ((FTreePane.Chosen <> nil) and not FTreePane.Chosen.IsGroup and (FTreePane.Chosen.Node <> nil) and
     (GroupSensors in FTreePane.Chosen.Node.Groups));
end;

{ The interrupts a second of each counted resource since the reading
  before. }
procedure TDeviceManagerWindow.NoteRates;
var
  Now: QWord;
  Elapsed: QWord;
  Index: Integer;
  Position: Integer;
  Node: TDeviceNode;
  Key: string;
  Before: Int64;
  Counts: TStringList;
begin
  Now := UptimeMilliseconds;
  Elapsed := Now - FCountsTime;
  Counts := TStringList.Create;
  try
    FRates.Clear;
    for Index := 0 to FDeviceTree.Count - 1 do
    begin
      Node := FDeviceTree[Index];
      for Position := 0 to Node.ResourceCount - 1 do
        if Node.Resources[Position].Count >= 0 then
        begin
          Key := RateKey(Node, Position);
          Counts.Values[Key] := IntToStr(Node.Resources[Position].Count);
          Before := StrToInt64Def(FCounts.Values[Key], -1);
          if (FCountsTime <> 0) and (Elapsed > 0) and (Before >= 0) and (Node.Resources[Position].Count >= Before) then
            FRates.Values[Key] := IntToStr((Node.Resources[Position].Count - Before) * 1000 div Int64(Elapsed));
        end;
    end;
    FCounts.Assign(Counts);
  finally
    Counts.Free;
  end;
  FCountsTime := Now;
end;

procedure TDeviceManagerWindow.ReadDevices;
begin
  FSource.ReadTree(FDeviceTree);
  if FLiveSystem then
  begin
    AddEarlierBoots(FDeviceTree, DefaultBootHistoryFolder, BootStartNanoseconds);
    AddJournalEvents(FDeviceTree, DefaultDriverStateFolder, BootStartNanoseconds);
    ModulesText := ReadModulesText;
  end;
  FLogLines.Free;
  FLogLines := FSource.KernelLogLines;
  NoteRates;
  Say(Format('devices %d interrupts %d', [FDeviceTree.Count, FDeviceTree.InterruptCount]));
  if FDeviceTree.HasDeviceManager then
    Say(Format('generation %d timeline %d', [FDeviceTree.Generation, FDeviceTree.EventCount]));
end;

{ What the event queue gave since the last look: each event said, and
  the devices read again when the tree is not the kernel's any more. }
procedure TDeviceManagerWindow.FollowEvents;
var
  Events: TObjectList;
  Outcome: TDeviceFollowResult;
  Index: Integer;
  Event: TDeviceEvent;
begin
  if FFollower = nil then
    Exit;
  Events := TObjectList.Create(True);
  try
    Outcome := FFollower.Poll(FDeviceTree, Events);
    for Index := 0 to Events.Count - 1 do
    begin
      Event := TDeviceEvent(Events[Index]);
      Say(Format('event %s %d %s', [Event.Kind, Event.KernelNodeId, Event.Driver]));
    end;
    if not Outcome.Stale then
      Exit;
    ReadDevices;
    ShowView;
    if Outcome.Lost then
      Say(Format('resync generation %d', [FDeviceTree.Generation]))
    else
      Say(Format('updated generation %d', [FDeviceTree.Generation]));
  finally
    Events.Free;
  end;
end;

function TDeviceManagerWindow.CurrentFilter: TDeviceFilter;
begin
  Result := NoFilter;
  Result.Text := FSearchBox.Text;
  Result.ProblemsOnly := FAttentionBox.Checked;
  Result.ShowHidden := FHiddenBox.Checked;
end;

procedure TDeviceManagerWindow.ShowView;
var
  View: TDeviceView;
begin
  FFilling := True;
  try
    FTreePane.Fill(BuildView(FDeviceTree, FView, CurrentFilter), FView);
  finally
    FFilling := False;
  end;
  for View := Low(TDeviceView) to High(TDeviceView) do
    FViewItems[View].Checked := View = FView;
  ShowSummary;
  ShowChosen;
end;

procedure TDeviceManagerWindow.ShowChosen;
var
  Chosen: TDeviceViewItem;
  Node: TDeviceNode;
begin
  Chosen := FTreePane.Chosen;
  FDetail.ShowItem(Chosen, FDeviceTree, FLogLines, FRates);
  Node := nil;
  if (Chosen <> nil) and not Chosen.IsGroup then
    Node := Chosen.Node;
  FTimeline.ShowEvents(FDeviceTree, Node);
  Say(Format('timeline %s shown %d', [FTimeline.FilterText, FTimeline.Shown]));
  EnableActions;
  if WantsRates then
    StartTimer(RatesTimer, RatesMilliseconds);
end;

{ The Action menu's device actions, for the device chosen. }
procedure TDeviceManagerWindow.EnableActions;
var
  Node: TDeviceNode;
  Kind: TDeviceManagerAction;
begin
  Node := nil;
  if (FTreePane.Chosen <> nil) and not FTreePane.Chosen.IsGroup then
    Node := FTreePane.Chosen.Node;
  for Kind := Low(TDeviceManagerAction) to High(TDeviceManagerAction) do
    FActionItems[Kind].Enabled := (FSource.DeviceManager <> nil) and ActionFits(Node, Kind);
end;

procedure TDeviceManagerWindow.ActOnChosen(Kind: TDeviceManagerAction);
var
  Node: TDeviceNode;
  Key: string;
begin
  Node := nil;
  if (FTreePane.Chosen <> nil) and not FTreePane.Chosen.IsGroup then
    Node := FTreePane.Chosen.Node;
  if not ActionFits(Node, Kind) or (FSource.DeviceManager = nil) then
  begin
    Say('action ' + ActionKey(Kind) + ' does not fit the device chosen');
    Exit;
  end;
  Key := '';
  if FTreePane.Chosen <> nil then
    Key := FTreePane.Chosen.Key;
  if not RunDeviceAction(Self, FSource, FDeviceTree, Node, Kind) then
    Exit;
  { Its state changed: read again, the same device chosen. }
  ReadDevices;
  ShowView;
  if FTreePane.Choose(Key) then
    ShowChosen;
  if (FTreePane.Chosen <> nil) and (FTreePane.Chosen.Node <> nil) then
    Say(Format('status %s %s %s: %s', [FTreePane.Chosen.Key, StatusKey(FTreePane.Chosen.Node.Status),
      FTreePane.Chosen.Node.StatusCode, FTreePane.Chosen.Node.StatusText]));
  SayPage;
end;

procedure TDeviceManagerWindow.ActionChosen(Item: TMenuItem);
begin
  ActOnChosen(TDeviceManagerAction(Item.Tag));
end;

procedure TDeviceManagerWindow.EditOpening(Item: TMenuItem);
var
  Undoable: TDeviceActionEntries;
  Index: Integer;
  Entry: TMenuItem;
begin
  Undoable := UndoableActions(ReadActionJournal(DefaultDriverStateFolder), UndoListLength);
  FEditMenu.DeleteFrom(1);
  if Length(Undoable) = 0 then
  begin
    FUndoItem.Text := '&Undo';
    FUndoItem.Enabled := False;
    Exit;
  end;
  FUndoItem.Text := '&Undo ' + Undoable[0].Verb + ' ' + Undoable[0].Target;
  FUndoItem.Enabled := FSource.DeviceManager <> nil;
  if Length(Undoable) < 2 then
    Exit;
  FEditMenu.AddSeparator;
  for Index := 0 to High(Undoable) do
  begin
    Entry := FEditMenu.Add(Format('Undo #%d: %s %s (%s)', [Undoable[Index].Number, Undoable[Index].Verb,
      Undoable[Index].Target, Undoable[Index].Time]), @UndoChosen);
    Entry.Tag := Undoable[Index].Number;
    Entry.Enabled := FUndoItem.Enabled;
  end;
end;

procedure TDeviceManagerWindow.UndoChosen(Item: TMenuItem);
begin
  UndoAction(Item.Tag);
end;

procedure TDeviceManagerWindow.UndoAction(Number: Integer);
var
  Key: string;
begin
  if FSource.DeviceManager = nil then
    Exit;
  Key := '';
  if FTreePane.Chosen <> nil then
    Key := FTreePane.Chosen.Key;
  if not RunUndo(Self, FSource, FDeviceTree, Number) then
    Exit;
  ReadDevices;
  ShowView;
  if (Key <> '') and FTreePane.Choose(Key) then
    ShowChosen;
end;

procedure TDeviceManagerWindow.ShowSummary;
var
  Index: Integer;
  Node: TDeviceNode;
  Devices, Problems, Remembered: Integer;
  Counts: array[TDeviceStatus] of Integer;
  Status: TDeviceStatus;
  Text: string;
  Parts: string;
begin
  Devices := 0;
  Problems := 0;
  Remembered := 0;
  for Status := Low(TDeviceStatus) to High(TDeviceStatus) do
    Counts[Status] := 0;
  for Index := 0 to FDeviceTree.Count - 1 do
  begin
    Node := FDeviceTree[Index];
    if (Node = FDeviceTree.Root) or (Node.Bus = BusGroup) or Node.IsPart then
      Continue;
    if Node.Remembered then
    begin
      Inc(Remembered);
      Continue;
    end;
    Inc(Devices);
    if NodeNeedsAttention(Node) then
    begin
      Inc(Problems);
      Inc(Counts[Node.Status]);
    end;
  end;
  Text := FDeviceTree.Root.Name;
  Text := Text + Format('   -   %d devices', [Devices]);
  if Problems = 0 then
    Text := Text + ': all devices working'
  else
  begin
    Parts := '';
    for Status in [StatusFailed, StatusWaiting, StatusDisabled, StatusNoDriver, StatusGone] do
      if Counts[Status] > 0 then
      begin
        if Parts <> '' then
          Parts := Parts + ', ';
        Parts := Parts + Format('%d %s', [Counts[Status], LowerCase(StatusName(Status))]);
      end;
    Text := Text + Format(', %d need attention (%s)', [Problems, Parts]);
  end;
  if Remembered > 0 then
    Text := Text + Format(', %d not connected now', [Remembered]);
  if not FDeviceTree.ReadAsRoot then
    Text := Text + '   -   as a user: addresses and raw data for root only';
  FSummaryLabel.Text := Text;
  FStatusBar.SetPanels([StatusSourceWidth, ClientWidth - StatusSourceWidth]);
  FStatusBar.PanelText[0] := ' ' + ViewName(FView) + ' - ' + FSource.Name;
  if FDeviceTree.Problems.Count > 0 then
    FStatusBar.PanelText[1] := ' ' + FDeviceTree.Problems[0]
  else if FDeviceTree.HasDeviceManager and (FFollower <> nil) then
    FStatusBar.PanelText[1] := Format(' Live: following the device manager (generation %d)', [FDeviceTree.Generation])
  else
    FStatusBar.PanelText[1] := ' Read-only: drivers are built into the kernel';
end;

procedure TDeviceManagerWindow.SetView(View: TDeviceView);
begin
  FView := View;
  ShowView;
  if WantsRates then
    StartTimer(RatesTimer, RatesMilliseconds)
  else
    StopTimer(RatesTimer);
  Say('view ' + ViewKey(View));
end;

procedure TDeviceManagerWindow.TellPlaces;
var
  View: TDeviceView;
begin
  SayControlPlace('tree', Self, FTreePane.Tree);
  SayControlPlace('search', Self, FSearchBox);
  SayControlPlace('attention', Self, FAttentionBox);
  SayControlPlace('details', Self, FDetail.Tabs);
  SayControlPlace('copy', Self, FDetail.CopyButton);
  SayControlPlace('report', Self, FReportButton);
  SayControlPlace('timeline', Self, FTimeline);
  for View := Low(TDeviceView) to High(TDeviceView) do
    if FViewButtons[View] <> nil then
      SayControlPlace('view-' + ViewKey(View), Self, FViewButtons[View]);
end;

procedure TDeviceManagerWindow.Start(View: TDeviceView; const DeviceId: string; Page: TDevicePage;
  Attention: Boolean);
begin
  ReadDevices;
  FView := View;
  FFilling := True;
  FAttentionBox.Checked := Attention;
  FAttentionItem.Checked := Attention;
  FFilling := False;
  ShowView;
  if DeviceId <> '' then
  begin
    if FTreePane.Choose(DeviceId) then
      Say('chose ' + DeviceId)
    else
      Say('no device ' + DeviceId);
    ShowChosen;
    if (FTreePane.Chosen <> nil) and (FTreePane.Chosen.Node <> nil) then
      Say(Format('status %s %s %s: %s', [FTreePane.Chosen.Key, StatusKey(FTreePane.Chosen.Node.Status),
        FTreePane.Chosen.Node.StatusCode, FTreePane.Chosen.Node.StatusText]));
  end;
  FDetail.Page := Page;
  if WantsRates then
    StartTimer(RatesTimer, RatesMilliseconds);
  if FFollower <> nil then
    StartTimer(EventsTimer, EventsMilliseconds);
  Say('view ' + ViewKey(FView));
  Say('page ' + DevicePageKeys[FDetail.Page]);
  SayPage;
  TellPlaces;
end;

procedure TDeviceManagerWindow.WriteReport;
var
  Answer: LongInt;
  Options: TDeviceReportOptions;
  Folder: string;
  ReportPath: string;
begin
  Answer := ShowMessageBox('Write Report', 'The report holds the devices, the PCI configuration spaces, the ACPI ' +
    'and SMBIOS tables and the kernel log, for a driver developer.'#10#10 +
    'Keep serial numbers, hardware addresses and user names in it?'#10 +
    'No replaces them with placeholders (serial-1, address-1).', MessageYesNoCancel, SignQuestion, Self);
  if Answer = ResultCancel then
    Exit;
  Options := DefaultDeviceReportOptions;
  Options.IncludeIdentifiers := Answer = ResultYes;
  Folder := MakeReportFolder('');
  if Folder = '' then
  begin
    ShowMessageBox('Write Report', 'No folder could be made for the report.', MessageOk, SignError, Self);
    Exit;
  end;
  FStatusBar.PanelText[1] := ' Writing the report...';
  if not WriteDeviceReport(Folder, FDeviceTree, Options, ReportPath) then
  begin
    ShowMessageBox('Write Report', 'The report could not be written in ' + Folder + '.', MessageOk, SignError, Self);
    Exit;
  end;
  FStatusBar.PanelText[1] := ' Report written: ' + Folder;
  Say('report ' + Folder);
  ShowMessageBox('Write Report', 'The report is in ' + Folder + '.', MessageOk, SignInformation, Self);
end;

{ --- Events ------------------------------------------------------------------ }

procedure TDeviceManagerWindow.TreeChanged(Sender: TControl);
begin
  if FFilling then
    Exit;
  ShowChosen;
  if FTreePane.Chosen <> nil then
  begin
    Say('chose ' + FTreePane.Chosen.Key);
    if FTreePane.Chosen.Node <> nil then
      Say(Format('status %s %s %s: %s', [FTreePane.Chosen.Key, StatusKey(FTreePane.Chosen.Node.Status),
        FTreePane.Chosen.Node.StatusCode, FTreePane.Chosen.Node.StatusText]));
  end;
end;

{ --say-page (the tests): the page's text, a line at a time. }
procedure TDeviceManagerWindow.SayPage;
var
  Lines: TStringList;
  Index: Integer;
begin
  if not SayPageLines or (FTreePane.Chosen = nil) or (FTreePane.Chosen.Node = nil) then
    Exit;
  Lines := TStringList.Create;
  try
    Lines.Text := DevicePageText(FTreePane.Chosen.Node, FDetail.Page, FDeviceTree, FLogLines, nil);
    for Index := 0 to Lines.Count - 1 do
      Say('page-line ' + Lines[Index]);
    Say('page-end ' + DevicePageKeys[FDetail.Page]);
  finally
    Lines.Free;
  end;
end;

procedure TDeviceManagerWindow.PageChanged(Sender: TControl);
begin
  Say('page ' + DevicePageKeys[FDetail.Page]);
  SayPage;
  if WantsRates then
    StartTimer(RatesTimer, RatesMilliseconds)
  else
    StopTimer(RatesTimer);
end;

procedure TDeviceManagerWindow.SearchChanged(Sender: TControl);
begin
  StopTimer(SearchTimer);
  StartTimer(SearchTimer, SearchPauseMilliseconds);
end;

procedure TDeviceManagerWindow.FilterBoxChanged(Sender: TControl);
begin
  if FFilling then
    Exit;
  FAttentionItem.Checked := FAttentionBox.Checked;
  FHiddenItem.Checked := FHiddenBox.Checked;
  ShowView;
  Say(Format('filter attention %s hidden %s', [BoolToStr(FAttentionBox.Checked, 'on', 'off'),
    BoolToStr(FHiddenBox.Checked, 'on', 'off')]));
end;

procedure TDeviceManagerWindow.TimerFired(TimerId: LongWord);
begin
  case TimerId of
    SearchTimer:
      begin
        StopTimer(SearchTimer);
        ShowView;
        Say('search ' + FSearchBox.Text);
      end;
    RatesTimer:
      if WantsRates then
      begin
        ReadDevices;
        ShowView;
      end
      else
        StopTimer(RatesTimer);
    EventsTimer:
      FollowEvents;
  end;
end;

procedure TDeviceManagerWindow.RefreshClicked(Sender: TControl);
begin
  ReadDevices;
  ShowView;
end;

procedure TDeviceManagerWindow.ByTypeClicked(Sender: TControl);
begin
  SetView(ViewByType);
end;

procedure TDeviceManagerWindow.ByConnectionClicked(Sender: TControl);
begin
  SetView(ViewByConnection);
end;

procedure TDeviceManagerWindow.ByResourceClicked(Sender: TControl);
begin
  SetView(ViewByResource);
end;

procedure TDeviceManagerWindow.ReportClicked(Sender: TControl);
begin
  WriteReport;
end;

procedure TDeviceManagerWindow.CopyClicked(Sender: TControl);
begin
  FDetail.CopyToClipboard;
end;

procedure TDeviceManagerWindow.RefreshChosen(Item: TMenuItem);
begin
  RefreshClicked(nil);
end;

procedure TDeviceManagerWindow.ViewChosen(Item: TMenuItem);
begin
  SetView(TDeviceView(Item.Tag));
end;

procedure TDeviceManagerWindow.AttentionChosen(Item: TMenuItem);
begin
  FAttentionBox.Checked := not FAttentionBox.Checked;
end;

procedure TDeviceManagerWindow.HiddenChosen(Item: TMenuItem);
begin
  FHiddenBox.Checked := not FHiddenBox.Checked;
end;

procedure TDeviceManagerWindow.ExpandChosen(Item: TMenuItem);
begin
  FTreePane.ExpandAll;
end;

procedure TDeviceManagerWindow.FindChosen(Item: TMenuItem);
begin
  FSearchBox.SetFocus;
  FSearchBox.SelectAll;
end;

procedure TDeviceManagerWindow.ReportChosen(Item: TMenuItem);
begin
  WriteReport;
end;

procedure TDeviceManagerWindow.CopyChosen(Item: TMenuItem);
begin
  FDetail.CopyToClipboard;
end;

procedure TDeviceManagerWindow.ExitChosen(Item: TMenuItem);
begin
  CloseRequested;
end;

procedure TDeviceManagerWindow.AboutChosen(Item: TMenuItem);
begin
  ShowMessageBox('About Device Manager', 'Device Manager'#10'The machine''s devices: what there is, how it is ' +
    'connected, which driver took each and what it uses.', MessageOk, SignInformation, Self);
end;

procedure TDeviceManagerWindow.CloseRequested;
begin
  Say('exit');
  QuitMessageLoop(0);
end;

procedure TDeviceManagerWindow.TimelineFilterChanged(Sender: TControl);
begin
  Say(Format('timeline %s shown %d', [FTimeline.FilterText, FTimeline.Shown]));
end;

procedure TDeviceManagerWindow.SetTimelineFilter(Kind: Integer; Severity: TEventSeverity; Earlier: Boolean);
begin
  FTimeline.SetFilter(Kind, Severity, Earlier);
end;

end.
