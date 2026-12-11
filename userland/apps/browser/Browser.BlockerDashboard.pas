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

  The dashboard follows uBlock Origin's (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, GPLv3.
}

{
  The content blocker's dashboard, a window of its own with uBO's
  panes: Settings (the badge, list updates, the per-site defaults,
  backup, restore and reset), Filter lists (grouped, a box each, when
  each was updated, Update now, lists added by address), My filters,
  My rules (permanent and temporary side by side) and Trusted sites -
  the last three in Browser.BlockerTextPanes.
}
unit Browser.BlockerDashboard;

{$mode objfpc}
{$H+}

interface

procedure ShowBlockerDashboard;

implementation

uses
  SysUtils,
  Classes,
  DateUtils,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Buttons,
  Controls.EditBox,
  Controls.Toggles,
  Controls.TabControl,
  Controls.CheckedListBox,
  Controls.FileDialog,
  Controls.MessageBoxes,
  Controls.Dialogs,
  ContentBlocking.ListCatalogue,
  ContentBlocking.ListSchedule,
  ContentBlocking.SiteSwitches,
  Browser.BlockerStore,
  Browser.BlockerService,
  Browser.BlockerTextPanes,
  Browser.Output;

const
  DefaultSwitches: array[0..4] of TSiteSwitch = (SwitchNoPopups, SwitchNoLargeMedia, SwitchNoCosmeticFiltering,
    SwitchNoRemoteFonts, SwitchNoScripting);
  DefaultSwitchCaptions: array[0..4] of string = ('Block all &pop-ups', 'Block &large media elements',
    'Turn off &cosmetic filtering', 'Block remote &fonts', 'Turn off &JavaScript');

type
  TDashboardWindow = class(TControlWindow)
  private
    FTabs: TTabControl;
    { Settings. }
    FShowBadge, FAutoUpdate, FTrustMyFilters: TCheckBox;
    FDefaults: array[0..4] of TCheckBox;
    FMediaSize: TEditBox;
    FFilling: Boolean;
    { Filter lists. }
    FLists: TCheckedListBox;
    FListIds: TStringArray;
    FListStatus: TLabel;
    FCustomUrl: TEditBox;
    FTextPanes: TBlockerTextPanes;
    procedure BuildSettings(Page: TControl);
    procedure BuildLists(Page: TControl);
    procedure FillSettings;
    procedure FillLists;
    procedure SettingClicked(Sender: TControl);
    procedure DefaultClicked(Sender: TControl);
    procedure MediaSizeChanged(Sender: TControl);
    procedure ListChecked(Sender: TControl; Index: LongInt; Checked: Boolean);
    procedure UpdateClicked(Sender: TControl);
    procedure AddListClicked(Sender: TControl);
    procedure RemoveListClicked(Sender: TControl);
    procedure BackupClicked(Sender: TControl);
    procedure RestoreClicked(Sender: TControl);
    procedure ResetClicked(Sender: TControl);
    procedure ServiceChanged(Change: TBlockerChange);
  protected
    procedure CloseRequested; override;
  public
    constructor Create;
    destructor Destroy; override;
  end;

var
  Dashboard: TDashboardWindow;

function CheckBoxAt(Parent: TControl; const Caption: string; Left, Top: LongInt; OnClick: TControlEvent): TCheckBox;
begin
  Result := TCheckBox.Create(Parent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, 420, 22);
  Result.OnChange := OnClick;
end;

function ButtonAt(Parent: TControl; const Caption: string; Left, Top, Width: LongInt; OnClick: TControlEvent): TButton;
begin
  Result := TButton.Create(Parent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, Width, 26);
  Result.OnClick := OnClick;
end;

function LabelAt(Parent: TControl; const Caption: string; Left, Top, Width: LongInt): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, Width, 20);
end;

constructor TDashboardWindow.Create;
var
  FiltersPage, RulesPage, TrustedPage: TControl;
begin
  inherited Create('Content Blocker Dashboard', 80, 80, 700, 500);
  IconName := 'content-blocker';
  FTabs := TTabControl.Create(Root);
  FTabs.Align := AlignClient;
  BuildSettings(FTabs.AddPage('Settings'));
  BuildLists(FTabs.AddPage('Filter lists'));
  { One at a time: the order of the tabs. }
  FiltersPage := FTabs.AddPage('My filters');
  RulesPage := FTabs.AddPage('My rules');
  TrustedPage := FTabs.AddPage('Trusted sites');
  FTextPanes := TBlockerTextPanes.Create(FiltersPage, RulesPage, TrustedPage);
  FTabs.PageIndex := 1;
  BlockerService.AddListener(@ServiceChanged);
  FillSettings;
  FillLists;
end;

destructor TDashboardWindow.Destroy;
begin
  BlockerService.RemoveListener(@ServiceChanged);
  FTextPanes.Free;
  inherited Destroy;
end;

procedure TDashboardWindow.CloseRequested;
begin
  Hide;
end;

{ ---- settings ---- }

procedure TDashboardWindow.BuildSettings(Page: TControl);
var
  Index: Integer;
begin
  LabelAt(Page, 'Appearance and updates', 12, 10, 400);
  FShowBadge := CheckBoxAt(Page, 'Show the number of blocked requests on the &button', 24, 32, @SettingClicked);
  FAutoUpdate := CheckBoxAt(Page, '&Update the filter lists automatically', 24, 56, @SettingClicked);
  FTrustMyFilters := CheckBoxAt(Page, 'Allow filters that need &trust in My filters', 24, 80, @SettingClicked);
  LabelAt(Page, 'Defaults for every site (a site''s own switches win)', 12, 114, 400);
  for Index := 0 to High(DefaultSwitches) do
  begin
    FDefaults[Index] := CheckBoxAt(Page, DefaultSwitchCaptions[Index], 24, 136 + Index * 24, @DefaultClicked);
    FDefaults[Index].Tag := Index;
  end;
  LabelAt(Page, 'Large media: elements over (KB)', 44, 262, 220);
  FMediaSize := TEditBox.Create(Page);
  FMediaSize.SetBounds(270, 260, 70, 22);
  FMediaSize.OnChange := @MediaSizeChanged;
  LabelAt(Page, 'Backup', 12, 300, 400);
  ButtonAt(Page, '&Back up to file...', 24, 324, 150, @BackupClicked);
  ButtonAt(Page, '&Restore from file...', 184, 324, 150, @RestoreClicked);
  ButtonAt(Page, 'Reset to &defaults...', 344, 324, 150, @ResetClicked);
end;

procedure TDashboardWindow.FillSettings;
var
  Settings: TBlockerSettings;
  Index: Integer;
begin
  FFilling := True;
  try
    Settings := BlockerService.Settings;
    FShowBadge.Checked := Settings.ShowBadge;
    FAutoUpdate.Checked := Settings.AutoUpdate;
    FTrustMyFilters.Checked := Settings.TrustMyFilters;
    for Index := 0 to High(DefaultSwitches) do
      FDefaults[Index].Checked := BlockerService.DefaultSwitch(DefaultSwitches[Index]);
    if not FMediaSize.Focused then
      FMediaSize.Text := IntToStr(Settings.LargeMediaKilobytes);
  finally
    FFilling := False;
  end;
end;

procedure TDashboardWindow.SettingClicked(Sender: TControl);
var
  Settings: TBlockerSettings;
begin
  if FFilling then
    Exit;
  Settings := BlockerService.Settings;
  Settings.ShowBadge := FShowBadge.Checked;
  Settings.AutoUpdate := FAutoUpdate.Checked;
  Settings.TrustMyFilters := FTrustMyFilters.Checked;
  BlockerService.SetSettings(Settings);
end;

procedure TDashboardWindow.DefaultClicked(Sender: TControl);
begin
  if FFilling then
    Exit;
  BlockerService.SetDefaultSwitch(DefaultSwitches[Sender.Tag], TCheckBox(Sender).Checked);
end;

procedure TDashboardWindow.MediaSizeChanged(Sender: TControl);
var
  Settings: TBlockerSettings;
  Value: LongInt;
begin
  if FFilling then
    Exit;
  Value := StrToIntDef(Trim(FMediaSize.Text), -1);
  if (Value < 0) or (Value > 1024 * 1024) then
    Exit;
  Settings := BlockerService.Settings;
  Settings.LargeMediaKilobytes := Value;
  BlockerService.SetSettings(Settings);
end;

procedure TDashboardWindow.BackupClicked(Sender: TControl);
var
  Path: string;
begin
  if not ChooseFileToSave('Back Up the Content Blocker', '', '*.txt', Path, 'content-blocker-backup.txt') then
    Exit;
  WriteTextFile(Path, BlockerService.ExportBackup);
  Say('blocker-backup ' + Path);
end;

procedure TDashboardWindow.RestoreClicked(Sender: TControl);
var
  Path: string;
begin
  if not ChooseFileToOpen('Restore the Content Blocker', '', '*.txt', Path) then
    Exit;
  if not BlockerService.ImportBackup(ReadTextFile(Path)) then
    ShowMessageBox('Restore', 'The file is not a content blocker backup.', MessageOk, SignWarning, Self)
  else
    FTextPanes.Fill;
end;

procedure TDashboardWindow.ResetClicked(Sender: TControl);
begin
  if ShowMessageBox('Reset to Defaults', 'All your filters, rules, trusted sites and list choices will be lost. ' +
    'Reset the content blocker?', MessageYesNo, SignWarning, Self) <> ResultYes then
    Exit;
  BlockerService.ResetAll;
  FTextPanes.Fill;
end;

{ ---- filter lists ---- }

procedure TDashboardWindow.BuildLists(Page: TControl);
begin
  FListStatus := LabelAt(Page, '', 12, 8, 520);
  ButtonAt(Page, '&Update now', 560, 4, 110, @UpdateClicked);
  FLists := TCheckedListBox.Create(Page);
  FLists.SetBounds(12, 36, 658, 334);
  FLists.OnItemCheck := @ListChecked;
  LabelAt(Page, 'Add a list by address:', 12, 382, 160);
  FCustomUrl := TEditBox.Create(Page);
  FCustomUrl.SetBounds(172, 380, 300, 24);
  FCustomUrl.Placeholder := 'https://...';
  ButtonAt(Page, '&Add', 480, 379, 80, @AddListClicked);
  ButtonAt(Page, 'Re&move', 568, 379, 100, @RemoveListClicked);
end;

function ListLine(constref Entry: TFilterListEntry; constref State: TListState): string;
begin
  Result := Entry.Title;
  if Result = '' then
    Result := State.Title;
  if Result = '' then
    Result := Entry.Url;
  if State.LastError <> '' then
    Result := Result + '  - update failed: ' + State.LastError
  else if State.WriteTime > 0 then
    Result := Result + '  - updated ' + FormatDateTime('yyyy-mm-dd hh:nn',
      UniversalTimeToLocal(UnixToDateTime(State.WriteTime)))
  else if not Entry.Bundled then
    Result := Result + '  - downloaded when turned on';
end;

procedure TDashboardWindow.FillLists;
var
  Groups: TStringArray;
  Group, Index, Row, OnCount, Top: Integer;
  Catalogue: TFilterListCatalogue;
  Entry: TFilterListEntry;
begin
  Catalogue := BlockerService.Lists.Catalogue;
  Top := FLists.TopIndex;
  FLists.Items.Clear;
  FListIds := nil;
  OnCount := 0;
  Groups := Catalogue.Groups;
  for Group := 0 to High(Groups) do
  begin
    Row := FLists.Items.Add(Groups[Group]);
    FLists.Header[Row] := True;
    Insert('', FListIds, Length(FListIds));
    for Index := 0 to Catalogue.Count - 1 do
    begin
      Entry := Catalogue.Entry(Index);
      if Entry.Group <> Groups[Group] then
        Continue;
      Row := FLists.Items.Add(ListLine(Entry, BlockerService.Lists.States.Find(Entry.Id)));
      FLists.Checked[Row] := BlockerService.Lists.States.IsEnabled(Entry.Id);
      if FLists.Checked[Row] then
        Inc(OnCount);
      Insert(Entry.Id, FListIds, Length(FListIds));
    end;
  end;
  if Top < FLists.Items.Count then
    FLists.TopIndex := Top;
  FLists.Invalidate;
  if BlockerService.Lists.Status <> '' then
    FListStatus.Text := BlockerService.Lists.Status
  else
    FListStatus.Text := IntToStr(OnCount) + ' lists in use out of ' + IntToStr(Catalogue.Count) + '.';
end;

procedure TDashboardWindow.ListChecked(Sender: TControl; Index: LongInt; Checked: Boolean);
begin
  if (Index < 0) or (Index > High(FListIds)) or (FListIds[Index] = '') then
    Exit;
  BlockerService.Lists.SetListEnabled(FListIds[Index], Checked);
  Say('blocker-list ' + FListIds[Index] + ' ' + BoolToStr(Checked, 'on', 'off'));
end;

procedure TDashboardWindow.UpdateClicked(Sender: TControl);
begin
  BlockerService.Lists.UpdateLists(True);
  Say('blocker-update');
end;

procedure TDashboardWindow.AddListClicked(Sender: TControl);
begin
  if not BlockerService.Lists.AddCustomList(Trim(FCustomUrl.Text)) then
  begin
    ShowMessageBox('Add a List', 'That is not the address of a list (or the list is there already).', MessageOk,
      SignWarning, Self);
    Exit;
  end;
  FCustomUrl.Text := '';
end;

procedure TDashboardWindow.RemoveListClicked(Sender: TControl);
var
  Index: LongInt;
begin
  Index := FLists.ItemIndex;
  if (Index < 0) or (Index > High(FListIds)) or (FListIds[Index] = '') then
    Exit;
  BlockerService.Lists.RemoveCustomList(FListIds[Index]);
end;

procedure TDashboardWindow.ServiceChanged(Change: TBlockerChange);
begin
  case Change of
    ChangeLists: FillLists;
    ChangeSettings, ChangeRules: FillSettings;
  end;
  if Change = ChangeRules then
    FTextPanes.RulesChanged;
end;

procedure ShowBlockerDashboard;
begin
  if Dashboard = nil then
    Dashboard := TDashboardWindow.Create;
  Dashboard.Show;
  Dashboard.Activate;
  Say('blocker-dashboard');
end;

end.
