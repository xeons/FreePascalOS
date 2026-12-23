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
    a status bar              where the data came from, problems

  Everything is read-only (stages M0 and M1 of the design): the data
  comes from libdevices' source, the kernel's hardware data today.
  Typing in the search box filters after a short pause; while the
  Resources page or the By resource view shows, the data is read again
  every few seconds for the interrupt rates.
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
  DeviceManager.DevicePages,
  DeviceManager.DeviceTreePane,
  DeviceManager.DetailPane;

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
    FSummary: TPanel;
    FSummaryLabel: TLabel;
    FFilterBar: TPanel;
    FSearchBox: TEditBox;
    FAttentionBox: TCheckBox;
    FHiddenBox: TCheckBox;
    FTreePane: TDeviceTreePane;
    FTreeSplitter: TSplitter;
    FDetail: TDetailPane;
    FStatusBar: TStatusBar;
    FFilling: Boolean;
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
  protected
    procedure TimerFired(TimerId: LongWord); override;
    procedure CloseRequested; override;
  public
    constructor Create(Source: TDeviceSource);
    destructor Destroy; override;
    { Reads the devices and shows View, choosing DeviceId if given;
      Attention: only the devices that need attention. }
    procedure Start(View: TDeviceView; const DeviceId: string; Page: TDevicePage; Attention: Boolean);
  end;

implementation

uses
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
  DeviceManager.Output;

const
  ProgramName = 'Device Manager';
  SearchTimer = 1;
  RatesTimer = 2;
  SearchPauseMilliseconds = 300;
  RatesMilliseconds = 3000;
  SummaryHeight = 30;
  FilterBarHeight = 34;
  StatusSourceWidth = 320;

constructor TDeviceManagerWindow.Create(Source: TDeviceSource);
begin
  inherited Create(ProgramName, 60, 40, 960, 640);
  IconName := 'app-device-manager';
  FSource := Source;
  FDeviceTree := TDeviceTree.Create;
  FRates := TStringList.Create;
  FCounts := TStringList.Create;
  BuildMenus;
  BuildCommandBar;
  FStatusBar := TStatusBar.Create(Root);
  BuildPanes;
end;

destructor TDeviceManagerWindow.Destroy;
begin
  inherited Destroy;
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
begin
  FMenuBar := TMenuBar.Create(Root);
  Menu := FMenuBar.Menu.Add('&File');
  Item := Menu.Add('Write &Report...', @ReportChosen, 'Ctrl+S');
  AddItemAccelerator(Self, Item, KeyS, ModifierControl);
  Menu.AddSeparator;
  Menu.Add('E&xit', @ExitChosen);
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
  FAttentionBox.Hint := 'Only the devices that have no driver or are gone';
  FAttentionBox.OnChange := @FilterBoxChanged;
  FHiddenBox := TCheckBox.Create(FFilterBar);
  FHiddenBox.Text := 'Hidden devices';
  FHiddenBox.SetBounds(490, 7, 140, 20);
  FHiddenBox.Hint := 'Show the devices hidden by default too';
  FHiddenBox.OnChange := @FilterBoxChanged;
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
  Result := (FView = ViewByResource) or (FDetail.Page = PageResources);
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
  FLogLines.Free;
  FLogLines := FSource.KernelLogLines;
  NoteRates;
  Say(Format('devices %d interrupts %d', [FDeviceTree.Count, FDeviceTree.InterruptCount]));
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
begin
  FDetail.ShowItem(FTreePane.Chosen, FDeviceTree, FLogLines, FRates);
end;

procedure TDeviceManagerWindow.ShowSummary;
var
  Index: Integer;
  Node: TDeviceNode;
  Devices, Without, Gone: Integer;
  Text: string;
begin
  Devices := 0;
  Without := 0;
  Gone := 0;
  for Index := 0 to FDeviceTree.Count - 1 do
  begin
    Node := FDeviceTree[Index];
    if (Node = FDeviceTree.Root) or (Node.Bus = BusGroup) or Node.IsPart then
      Continue;
    Inc(Devices);
    if NodeNeedsAttention(Node) then
    begin
      if Node.Status = StatusGone then
        Inc(Gone)
      else
        Inc(Without);
    end;
  end;
  Text := FDeviceTree.Root.Name;
  Text := Text + Format('   -   %d devices', [Devices]);
  if Without > 0 then
    Text := Text + Format(', %d without a driver', [Without])
  else
    Text := Text + ', every one with a driver or the kernel''s own';
  if Gone > 0 then
    Text := Text + Format(', %d gone', [Gone]);
  if not FDeviceTree.ReadAsRoot then
    Text := Text + '   -   as a user: addresses and raw data for root only';
  FSummaryLabel.Text := Text;
  FStatusBar.SetPanels([StatusSourceWidth, ClientWidth - StatusSourceWidth]);
  FStatusBar.PanelText[0] := ' ' + ViewName(FView) + ' - ' + FSource.Name;
  if FDeviceTree.Problems.Count > 0 then
    FStatusBar.PanelText[1] := ' ' + FDeviceTree.Problems[0]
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
  for View := Low(TDeviceView) to High(TDeviceView) do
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
  end;
  FDetail.Page := Page;
  if WantsRates then
    StartTimer(RatesTimer, RatesMilliseconds);
  Say('view ' + ViewKey(FView));
  Say('page ' + DevicePageKeys[FDetail.Page]);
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
    Say('chose ' + FTreePane.Chosen.Key);
end;

procedure TDeviceManagerWindow.PageChanged(Sender: TControl);
begin
  Say('page ' + DevicePageKeys[FDetail.Page]);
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

end.
