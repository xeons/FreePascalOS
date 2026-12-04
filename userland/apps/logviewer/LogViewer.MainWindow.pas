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
  The Log Viewer's window:

    menus and a command bar   Refresh, Live, Export, Save View, Clear,
                              Properties, Copy
    the tree of channels      (LogViewer.ChannelTree) on the left, its
                              width dragged with a splitter
    the filter                (LogViewer.FilterBar) above the list
    the records               (LogViewer.RecordList), the details of
                              the one chosen under them (a splitter
                              between; View > Details Pane hides them)
    a status bar              how many records, live or not, problems

  A choice in the tree, the filter or a header click asks the service
  again; typing in a text box after a short pause. Live (on at start)
  hears new records and brings the list up to date twice a second at
  most. The size, the panes and the custom views are kept in the user's
  settings (LogViewer.SavedViews).
}
unit LogViewer.MainWindow;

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
  Controls.Splitter,
  Controls.StatusBar,
  Sys.LogRecords,
  Logging.Client,
  Logging.Filters,
  LogViewer.RecordSource,
  LogViewer.RecordList,
  LogViewer.FilterBar,
  LogViewer.DetailsPane,
  LogViewer.ChannelTree,
  LogViewer.SavedViews;

type
  TLogViewerWindow = class(TControlWindow)
  private
    FSource: TRecordSource;
    FMenuBar: TMenuBar;
    FCommandImages: TImageList;
    FCommandBar: TCommandBar;
    FLiveButton: TCommandButton;
    FStatusBar: TStatusBar;
    FTree: TChannelTree;
    FTreeSplitter: TSplitter;
    FRightPane: TPanel;
    FFilterBar: TFilterBar;
    FList: TRecordList;
    FDetails: TDetailsPane;
    FDetailsSplitter: TSplitter;
    FLiveItem: TMenuItem;
    FDetailsItem: TMenuItem;
    FChannels: TLogChannelInfos;
    FViews: TViewerFilters;
    FLive: Boolean;
    FFilling: Boolean;
    FProblem: string;
    procedure BuildMenus;
    procedure BuildCommandBar;
    procedure BuildPanes;
    procedure LoadChannels;
    procedure LoadSources;
    procedure Requery;
    procedure ApplyChoice;
    procedure ShowStatus;
    procedure ShowSelected;
    procedure SetLive(Value: Boolean);
    procedure TellPlaces;
    function ChosenChannel: string;
    function FindChannel(const Name: string; out Info: TLogChannelInfo): Boolean;
    procedure TreeChanged(Sender: TControl);
    procedure ListChanged(Sender: TControl);
    procedure FilterChanged(Sender: TControl);
    procedure FilterTextChanged(Sender: TControl);
    procedure SortChanged(Key: TLogSortKey; Descending: Boolean);
    procedure RefreshClicked(Sender: TControl);
    procedure LiveClicked(Sender: TControl);
    procedure ExportClicked(Sender: TControl);
    procedure SaveViewClicked(Sender: TControl);
    procedure ClearClicked(Sender: TControl);
    procedure PropertiesClicked(Sender: TControl);
    procedure CopyClicked(Sender: TControl);
    procedure RefreshChosen(Item: TMenuItem);
    procedure LiveChosen(Item: TMenuItem);
    procedure DetailsChosen(Item: TMenuItem);
    procedure ResetChosen(Item: TMenuItem);
    procedure FindChosen(Item: TMenuItem);
    procedure ExportChosen(Item: TMenuItem);
    procedure SaveViewChosen(Item: TMenuItem);
    procedure DeleteViewChosen(Item: TMenuItem);
    procedure ClearChosen(Item: TMenuItem);
    procedure PropertiesChosen(Item: TMenuItem);
    procedure CopyChosen(Item: TMenuItem);
    procedure ExitChosen(Item: TMenuItem);
    procedure AboutChosen(Item: TMenuItem);
  protected
    procedure TimerFired(TimerId: LongWord); override;
    procedure CloseRequested; override;
  public
    constructor Create;
    destructor Destroy; override;
    { Reads the channels and the records, starts following. }
    procedure Start;
  end;

implementation

uses
  Abi.SystemCalls,
  Sys.Errors,
  Sys.LogProtocol,
  Windowing.Windows,
  Windowing.Protocol,
  Sys.Environment,
  Drawing.Rectangles,
  Controls.Keys,
  Controls.Dialogs,
  Controls.IconTheme,
  Controls.MessageBoxes,
  Controls.FileDialog,
  LogViewer.Exporting,
  LogViewer.PropertiesDialog,
  LogViewer.ViewNameDialog,
  LogViewer.Output;

const
  ProgramName = 'Log Viewer';
  FilterTimer = 1;
  LiveTimer = 2;
  FilterPauseMilliseconds = 350;
  LiveMilliseconds = 500;
  StatusCountWidth = 180;
  StatusLiveWidth = 120;

constructor TLogViewerWindow.Create;
var
  Layout: TViewerLayout;
begin
  Layout := LoadLayout;
  inherited Create(ProgramName, 60, 40, Layout.Width, Layout.Height);
  IconName := 'app-log-viewer';
  FSource := TRecordSource.Create;
  BuildMenus;
  BuildCommandBar;
  FStatusBar := TStatusBar.Create(Root);
  BuildPanes;
  FTree.Tree.SetBounds(0, 0, Layout.TreeWidth, 0);
  FDetails.SetBounds(0, 0, 0, Layout.DetailsHeight);
  FLive := True;
end;

destructor TLogViewerWindow.Destroy;
begin
  inherited Destroy;
  FList.Free;
  FTree.Free;
  FSource.Free;
  FCommandImages.Free;
end;

{ --- Building ---------------------------------------------------------------- }

procedure TLogViewerWindow.BuildMenus;
var
  Menu: TMenuItem;
  Item: TMenuItem;
begin
  FMenuBar := TMenuBar.Create(Root);
  Menu := FMenuBar.Menu.Add('&File');
  Item := Menu.Add('&Export View...', @ExportChosen, 'Ctrl+S');
  AddItemAccelerator(Self, Item, KeyS, ModifierControl);
  Menu.AddSeparator;
  Menu.Add('E&xit', @ExitChosen);
  Menu := FMenuBar.Menu.Add('&View');
  Item := Menu.Add('&Refresh', @RefreshChosen, 'F5');
  AddItemAccelerator(Self, Item, KeyF5, 0);
  FLiveItem := Menu.Add('&Live Updates', @LiveChosen);
  FLiveItem.Checked := True;
  FDetailsItem := Menu.Add('&Details Pane', @DetailsChosen);
  FDetailsItem.Checked := True;
  Menu.AddSeparator;
  Item := Menu.Add('&Find...', @FindChosen, 'Ctrl+F');
  AddItemAccelerator(Self, Item, KeyF, ModifierControl);
  Menu.Add('Reset &Filter', @ResetChosen);
  Menu := FMenuBar.Menu.Add('&Action');
  Menu.Add('&Save Custom View...', @SaveViewChosen);
  Menu.Add('&Delete Custom View', @DeleteViewChosen);
  Menu.AddSeparator;
  Item := Menu.Add('&Copy Record', @CopyChosen, 'Ctrl+Shift+C');
  AddItemAccelerator(Self, Item, KeyC, ModifierControl or ModifierShift);
  Menu.AddSeparator;
  Menu.Add('C&lear Channel...', @ClearChosen);
  Menu.Add('Channel &Properties...', @PropertiesChosen);
  Menu := FMenuBar.Menu.Add('&Help');
  Menu.Add('&About Log Viewer', @AboutChosen);
end;

procedure TLogViewerWindow.BuildCommandBar;
begin
  FCommandImages := TImageList.Create(16, 16);
  FCommandBar := TCommandBar.Create(Root);
  FCommandBar.Align := AlignTop;
  FCommandBar.Images := FCommandImages;
  FCommandBar.AddCommand('Refresh', AddThemeIcon(FCommandImages, 'action-refresh'), 'Ask for the records again (F5)',
    @RefreshClicked);
  FLiveButton := FCommandBar.AddCommand('Pause', AddThemeIcon(FCommandImages, 'action-pause'),
    'Stop or start showing new records as they come', @LiveClicked);
  FCommandBar.AddSeparator;
  FCommandBar.AddCommand('Export', AddThemeIcon(FCommandImages, 'action-save'),
    'Save the records shown as text, JSON or CSV (Ctrl+S)', @ExportClicked);
  FCommandBar.AddCommand('Save View', AddThemeIcon(FCommandImages, 'action-star'),
    'Keep this filter as a custom view', @SaveViewClicked);
  FCommandBar.AddCommand('Copy', AddThemeIcon(FCommandImages, 'action-copy'),
    'Copy the record chosen (Ctrl+Shift+C)', @CopyClicked);
  FCommandBar.AddSeparator;
  FCommandBar.AddCommand('Clear', AddThemeIcon(FCommandImages, 'action-delete'),
    'Remove every record of the channel chosen (administrators)', @ClearClicked);
  FCommandBar.AddCommand('Properties', AddThemeIcon(FCommandImages, 'action-properties'),
    'How much the channel chosen keeps', @PropertiesClicked);
  { Every command fits: no "..." for them. }
  FCommandBar.OverflowButton.Visible := False;
end;

procedure TLogViewerWindow.BuildPanes;
begin
  FTree := TChannelTree.Create(Root);
  FTree.Tree.SetBounds(0, 0, 190, 0);
  FTree.Tree.Align := AlignLeft;
  FTree.Tree.OnChange := @TreeChanged;
  FTreeSplitter := TSplitter.Create(Root);
  FTreeSplitter.Pane := FTree.Tree;
  FRightPane := TPanel.Create(Root);
  FRightPane.Align := AlignClient;
  FFilterBar := TFilterBar.Create(FRightPane);
  FFilterBar.Align := AlignTop;
  FFilterBar.OnFilterChange := @FilterChanged;
  FFilterBar.OnTextChange := @FilterTextChanged;
  FDetails := TDetailsPane.Create(FRightPane);
  FDetails.SetBounds(0, 0, 0, 190);
  FDetails.Align := AlignBottom;
  FDetailsSplitter := TSplitter.Create(FRightPane);
  FDetailsSplitter.Pane := FDetails;
  FList := TRecordList.Create(FRightPane, FSource);
  FList.View.Align := AlignClient;
  FList.View.OnChange := @ListChanged;
  FList.OnSortChanged := @SortChanged;
end;

{ --- Asking the service ------------------------------------------------------ }

procedure TLogViewerWindow.LoadChannels;
var
  Error: LongInt;
begin
  Error := FSource.Client.Channels(FChannels);
  if Error <> ErrorNone then
    FChannels := nil;
  FViews := LoadSavedViews;
  FFilling := True;
  try
    FTree.Fill(FChannels, FViews);
  finally
    FFilling := False;
  end;
end;

procedure TLogViewerWindow.LoadSources;
var
  Infos: TLogSourceInfos;
  Names: TStringList;
  Index: LongInt;
begin
  if FSource.Client.Sources(Infos) <> ErrorNone then
    Exit;
  Names := TStringList.Create;
  try
    Names.Sorted := True;
    Names.Duplicates := dupIgnore;
    for Index := 0 to High(Infos) do
      Names.Add(Infos[Index].Name);
    FFilterBar.SetSources(Names);
  finally
    Names.Free;
  end;
end;

function TLogViewerWindow.ChosenChannel: string;
var
  Choice: TTreeChoice;
begin
  Choice := FTree.Choice;
  if Choice.Kind = ChoiceChannel then
    Result := Choice.Name
  else
    Result := '';
end;

function TLogViewerWindow.FindChannel(const Name: string; out Info: TLogChannelInfo): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(FChannels) do
    if SameText(FChannels[Index].Name, Name) then
    begin
      Info := FChannels[Index];
      Exit(True);
    end;
  Info := Default(TLogChannelInfo);
  Result := False;
end;

procedure TLogViewerWindow.Requery;
var
  Filter: TLogFilter;
  Error: LongInt;
begin
  StopTimer(FilterTimer);
  if not FFilterBar.MakeFilter(ChosenChannel, Filter, FProblem) then
  begin
    ShowStatus;
    Exit;
  end;
  Filter.SortKey := FList.SortKey;
  Filter.Descending := FList.Descending;
  Error := FSource.Query(Filter);
  FProblem := '';
  if Error = ErrorNotFound then
    FProblem := 'The log service does not run'
  else if Error = ErrorNotPermitted then
    FProblem := 'Only administrators and log readers may read this channel'
  else if Error <> ErrorNone then
    FProblem := 'The log service did not answer: ' + ErrorMessage(Error);
  FList.Reload;
  if FLive and (Error = ErrorNone) then
    FSource.Follow
  else
    FSource.StopFollowing;
  ShowSelected;
  ShowStatus;
  Say(Format('records %d', [FSource.Count]));
end;

procedure TLogViewerWindow.ApplyChoice;
var
  Choice: TTreeChoice;
  Index: LongInt;
begin
  Choice := FTree.Choice;
  if Choice.Kind = ChoiceView then
    for Index := 0 to High(FViews) do
      if SameText(FViews[Index].Name, Choice.Name) then
      begin
        FFilterBar.ApplyView(FViews[Index]);
        Say('view ' + Choice.Name);
      end;
  Requery;
end;

procedure TLogViewerWindow.ShowStatus;
begin
  FStatusBar.SetPanels([StatusCountWidth, StatusLiveWidth, ClientWidth - StatusCountWidth - StatusLiveWidth]);
  FStatusBar.PanelText[0] := Format(' %s records', [GroupedNumber(FSource.Count)]);
  if FSource.Following then
    FStatusBar.PanelText[1] := ' Live'
  else
    FStatusBar.PanelText[1] := ' Paused';
  if FProblem <> '' then
    FStatusBar.PanelText[2] := ' ' + FProblem
  else if ChosenChannel <> '' then
    FStatusBar.PanelText[2] := ' Channel: ' + ChosenChannel
  else
    FStatusBar.PanelText[2] := ' Every channel';
end;

procedure TLogViewerWindow.ShowSelected;
var
  LogRecord: TLogRecord;
begin
  if FList.SelectedRecord(LogRecord) then
    FDetails.ShowRecord(LogRecord)
  else
    FDetails.ShowNothing;
end;

procedure TLogViewerWindow.SetLive(Value: Boolean);
begin
  FLive := Value;
  FLiveItem.Checked := Value;
  if Value then
  begin
    FLiveButton.Text := 'Pause';
    FSource.Follow;
    StartTimer(LiveTimer, LiveMilliseconds);
    Requery;
  end
  else
  begin
    FLiveButton.Text := 'Go Live';
    FSource.StopFollowing;
    StopTimer(LiveTimer);
  end;
  ShowStatus;
  Say('live ' + BoolToStr(Value, 'on', 'off'));
end;

procedure TLogViewerWindow.TellPlaces;
begin
  SayControlPlace('tree', Self, FTree.Tree);
  SayControlPlace('list', Self, FList.View);
  SayControlPlace('search', Self, FFilterBar.SearchBox);
  SayControlPlace('details', Self, FDetails.TextView);
  SayControlPlace('copy', Self, FDetails.CopyButton);
end;

procedure TLogViewerWindow.Start;
begin
  LoadChannels;
  if ParamCount > 0 then
  begin
    FFilling := True;
    try
      FTree.ChooseChannel(ParamStr(1));
    finally
      FFilling := False;
    end;
  end;
  LoadSources;
  FFilterBar.Reset;
  Requery;
  if FLive then
    StartTimer(LiveTimer, LiveMilliseconds);
  TellPlaces;
end;

{ --- Events ------------------------------------------------------------------ }

procedure TLogViewerWindow.TreeChanged(Sender: TControl);
begin
  if FFilling then
    Exit;
  Say('chose ' + FTree.Choice.Name);
  ApplyChoice;
end;

procedure TLogViewerWindow.ListChanged(Sender: TControl);
begin
  ShowSelected;
end;

procedure TLogViewerWindow.FilterChanged(Sender: TControl);
begin
  Requery;
end;

procedure TLogViewerWindow.FilterTextChanged(Sender: TControl);
begin
  StopTimer(FilterTimer);
  StartTimer(FilterTimer, FilterPauseMilliseconds);
end;

procedure TLogViewerWindow.SortChanged(Key: TLogSortKey; Descending: Boolean);
begin
  Say(Format('sort %s %s', [SortKeyNames[Key], BoolToStr(Descending, 'descending', 'ascending')]));
  Requery;
end;

procedure TLogViewerWindow.TimerFired(TimerId: LongWord);
var
  Added: LongInt;
  Before: LongWord;
begin
  case TimerId of
    FilterTimer: Requery;
    LiveTimer:
      begin
        Added := FSource.TakeNewRecords;
        if Added <= 0 then
        begin
          if not FSource.Following and FLive then
            ShowStatus;
          Exit;
        end;
        Before := FSource.Count;
        if FSource.Requery = ErrorNone then
        begin
          FList.ReloadWithNewRecords(LongInt(FSource.Count) - LongInt(Before));
          if FSource.Client.Channels(FChannels) = ErrorNone then
            FTree.UpdateCounts(FChannels);
          ShowSelected;
          ShowStatus;
          Say(Format('new records %d', [Added]));
        end;
      end;
  end;
end;

procedure TLogViewerWindow.RefreshClicked(Sender: TControl);
begin
  LoadChannels;
  LoadSources;
  Requery;
end;

procedure TLogViewerWindow.LiveClicked(Sender: TControl);
begin
  SetLive(not FLive);
end;

procedure TLogViewerWindow.ExportClicked(Sender: TControl);
var
  Path: string;
  Written: LongInt;
begin
  if not ChooseFileToSave('Export View', GetVariable('HOME'), '*', Path, 'log.txt') then
    Exit;
  Written := ExportView(FSource, Path);
  if Written < 0 then
    ShowMessageBox('Export View', Path + ' cannot be written.', MessageOk, SignError, Self)
  else
    FStatusBar.PanelText[2] := Format(' %d records exported to %s', [Written, Path]);
  Say(Format('exported %d %s', [Written, Path]));
end;

procedure TLogViewerWindow.SaveViewClicked(Sender: TControl);
var
  View: TViewerFilter;
  Name: string;
  Suggested: string;
begin
  Suggested := ChosenChannel;
  if Suggested = '' then
    Suggested := 'My view';
  if not AskViewName(Self, Suggested, Name) then
    Exit;
  View := FFilterBar.CurrentView;
  View.Name := Name;
  View.Channel := ChosenChannel;
  SaveView(View);
  LoadChannels;
  FFilling := True;
  try
    FTree.ChooseView(Name);
  finally
    FFilling := False;
  end;
  Say('saved view ' + Name);
end;

procedure TLogViewerWindow.ClearClicked(Sender: TControl);
var
  Channel: string;
  Error: LongInt;
begin
  Channel := ChosenChannel;
  if Channel = '' then
  begin
    ShowMessageBox('Clear Channel', 'Choose a channel in the tree first.', MessageOk, SignInformation, Self);
    Exit;
  end;
  if ShowMessageBox('Clear Channel', Format('Remove every record of the %s channel?'#10 +
    'This cannot be undone; the clearing is noted in the Security channel.', [Channel]), MessageYesNo, SignWarning,
    Self) <> ResultYes then
    Exit;
  Error := FSource.Client.ClearChannel(Channel);
  if Error = ErrorNotPermitted then
    ShowMessageBox('Clear Channel', 'Only administrators may clear a channel.', MessageOk, SignError, Self)
  else if Error <> ErrorNone then
    ShowMessageBox('Clear Channel', 'The log service did not clear the channel.', MessageOk, SignError, Self);
  LoadChannels;
  Requery;
end;

procedure TLogViewerWindow.PropertiesClicked(Sender: TControl);
var
  Info: TLogChannelInfo;
begin
  if not FindChannel(ChosenChannel, Info) then
  begin
    ShowMessageBox('Channel Properties', 'Choose a channel in the tree first.', MessageOk, SignInformation, Self);
    Exit;
  end;
  if ShowChannelProperties(Info, FSource.Client, Self) then
    LoadChannels;
end;

procedure TLogViewerWindow.CopyClicked(Sender: TControl);
begin
  FDetails.CopyToClipboard;
end;

procedure TLogViewerWindow.RefreshChosen(Item: TMenuItem);
begin
  RefreshClicked(nil);
end;

procedure TLogViewerWindow.LiveChosen(Item: TMenuItem);
begin
  SetLive(not FLive);
end;

procedure TLogViewerWindow.DetailsChosen(Item: TMenuItem);
begin
  FDetailsItem.Checked := not FDetailsItem.Checked;
  FDetails.Visible := FDetailsItem.Checked;
  FDetailsSplitter.Visible := FDetailsItem.Checked;
end;

procedure TLogViewerWindow.ResetChosen(Item: TMenuItem);
begin
  FFilterBar.Reset;
  Requery;
end;

procedure TLogViewerWindow.FindChosen(Item: TMenuItem);
begin
  FFilterBar.SearchBox.SetFocus;
  FFilterBar.SearchBox.SelectAll;
end;

procedure TLogViewerWindow.ExportChosen(Item: TMenuItem);
begin
  ExportClicked(nil);
end;

procedure TLogViewerWindow.SaveViewChosen(Item: TMenuItem);
begin
  SaveViewClicked(nil);
end;

procedure TLogViewerWindow.DeleteViewChosen(Item: TMenuItem);
var
  Choice: TTreeChoice;
begin
  Choice := FTree.Choice;
  if Choice.Kind <> ChoiceView then
  begin
    ShowMessageBox('Delete Custom View', 'Choose a custom view in the tree first.', MessageOk, SignInformation, Self);
    Exit;
  end;
  DeleteView(Choice.Name);
  LoadChannels;
  Requery;
end;

procedure TLogViewerWindow.ClearChosen(Item: TMenuItem);
begin
  ClearClicked(nil);
end;

procedure TLogViewerWindow.PropertiesChosen(Item: TMenuItem);
begin
  PropertiesClicked(nil);
end;

procedure TLogViewerWindow.CopyChosen(Item: TMenuItem);
begin
  CopyClicked(nil);
end;

procedure TLogViewerWindow.ExitChosen(Item: TMenuItem);
begin
  CloseRequested;
end;

procedure TLogViewerWindow.AboutChosen(Item: TMenuItem);
begin
  ShowMessageBox('About Log Viewer', 'Log Viewer'#10'The records of the system''s log: the kernel, the services, ' +
    'security events, programs and package changes.', MessageOk, SignInformation, Self);
end;

procedure TLogViewerWindow.CloseRequested;
var
  Layout: TViewerLayout;
begin
  Layout.Width := ClientWidth;
  Layout.Height := ClientHeight;
  Layout.TreeWidth := RectangleWidth(FTree.Tree.Bounds);
  Layout.DetailsHeight := RectangleHeight(FDetails.Bounds);
  SaveLayout(Layout);
  Say('exit');
  QuitMessageLoop(0);
end;

end.
