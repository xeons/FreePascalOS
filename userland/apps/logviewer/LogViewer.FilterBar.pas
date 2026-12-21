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
  The filter above the list of records, two rows:

    Levels:  [x] Critical [x] Error [x] Warning [x] Notice [x] Information [ ] Debug
    Source [all sources v]  Time [any time v]  From [....] To [....]
    Process or user [....]  Search [....]

  Every change is announced (OnChange) for the window to ask the
  service again; the text boxes after a short pause in typing (the
  window's timer). The From and To boxes show for a custom range only
  and take what the log command takes (2026-12-03 10:00, today, -2h).
}
unit LogViewer.FilterBar;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Controls.Base,
  Controls.Panels,
  Controls.Labels,
  Controls.Toggles,
  Controls.ComboBox,
  Controls.EditBox,
  Sys.LogRecords,
  Logging.Filters,
  LogViewer.SavedViews;

type
  TFilterBar = class(TPanel)
  private
    FLevelsLabel: TLabel;
    FLevelBoxes: array[TLogSeverity] of TCheckBox;
    FSourceLabel: TLabel;
    FSourceBox: TComboBox;
    FTimeLabel: TLabel;
    FTimeBox: TComboBox;
    FSinceLabel: TLabel;
    FSinceBox: TEditBox;
    FUntilLabel: TLabel;
    FUntilBox: TEditBox;
    FWhoLabel: TLabel;
    FWhoBox: TEditBox;
    FSearchLabel: TLabel;
    FSearchBox: TEditBox;
    FOnFilterChange: TControlEvent;
    FOnTextChange: TControlEvent;
    FUpdating: Boolean;
    function AddLabel(const Caption: string; Left, Top, Width: LongInt): TLabel;
    procedure ChoiceChanged(Sender: TControl);
    procedure BoxTextChanged(Sender: TControl);
    procedure ShowCustomRange;
  public
    constructor Create(AParent: TControl); override;
    { The filter the controls make for Channel ('' every channel); the
      time range as it is now. False (with Problem) when a custom
      range's end is not a time. }
    function MakeFilter(const Channel: string; out Filter: TLogFilter; out Problem: string): Boolean;
    { The controls as a saved view (Name and Channel the caller's). }
    function CurrentView: TViewerFilter;
    procedure ApplyView(const View: TViewerFilter);
    { The sources the box offers (after "All sources"). }
    procedure SetSources(const Names: TStringList);
    procedure Reset;
    property SearchBox: TEditBox read FSearchBox;
    { A check box or a list changed. }
    property OnFilterChange: TControlEvent read FOnFilterChange write FOnFilterChange;
    { A text box changed (the window waits for a pause in typing). }
    property OnTextChange: TControlEvent read FOnTextChange write FOnTextChange;
  end;

const
  FilterBarHeight = 66;

implementation

uses
  Sys.Time,
  Logging.TimeRanges;

const
  RowHeight = 24;
  FirstRow = 6;
  SecondRow = 36;
  AllSources = 'All sources';
  LevelOrder: array[0..5] of TLogSeverity = (SeverityCritical, SeverityError, SeverityWarning, SeverityNotice,
    SeverityInfo, SeverityDebug);
  LevelWidths: array[0..5] of LongInt = (76, 62, 80, 70, 98, 64);
  NanosecondsPerHour = Int64(3600) * 1000000000;

function TFilterBar.AddLabel(const Caption: string; Left, Top, Width: LongInt): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Text := Caption;
  Result.SetBounds(Left, Top + 4, Width, 18);
end;

constructor TFilterBar.Create(AParent: TControl);
var
  Index: LongInt;
  Left: LongInt;
  Severity: TLogSeverity;
  Range: TTimeRangeChoice;
begin
  inherited Create(AParent);
  SetBounds(0, 0, 0, FilterBarHeight);
  FUpdating := True;
  FLevelsLabel := AddLabel('Levels:', 8, FirstRow, 48);
  Left := 60;
  for Index := 0 to High(LevelOrder) do
  begin
    Severity := LevelOrder[Index];
    FLevelBoxes[Severity] := TCheckBox.Create(Self);
    FLevelBoxes[Severity].Text := SeverityCaptions[Severity];
    FLevelBoxes[Severity].SetBounds(Left, FirstRow + 2, LevelWidths[Index], 20);
    FLevelBoxes[Severity].Checked := Severity <> SeverityDebug;
    FLevelBoxes[Severity].Hint := 'Show records of the level ' + SeverityCaptions[Severity];
    FLevelBoxes[Severity].OnChange := @ChoiceChanged;
    Inc(Left, LevelWidths[Index] + 8);
  end;
  FSearchLabel := AddLabel('Search:', Left + 8, FirstRow, 52);
  FSearchBox := TEditBox.Create(Self);
  FSearchBox.SetBounds(Left + 64, FirstRow, 140, RowHeight);
  FSearchBox.Placeholder := 'Text in the records';
  FSearchBox.Hint := 'Records with this text in the message, the source, the program or a field';
  FSearchBox.OnChange := @BoxTextChanged;

  FSourceLabel := AddLabel('Source:', 8, SecondRow, 50);
  FSourceBox := TComboBox.Create(Self);
  FSourceBox.SetBounds(60, SecondRow, 140, RowHeight);
  FSourceBox.Items.Add(AllSources);
  FSourceBox.ItemIndex := 0;
  FSourceBox.Hint := 'Records from one source only';
  FSourceBox.OnChange := @ChoiceChanged;
  FTimeLabel := AddLabel('Time:', 210, SecondRow, 38);
  FTimeBox := TComboBox.Create(Self);
  FTimeBox.SetBounds(248, SecondRow, 118, RowHeight);
  for Range := Low(TTimeRangeChoice) to High(TTimeRangeChoice) do
    FTimeBox.Items.Add(TimeRangeCaptions[Range]);
  FTimeBox.ItemIndex := 0;
  FTimeBox.Hint := 'Records of a time range';
  FTimeBox.OnChange := @ChoiceChanged;
  FWhoLabel := AddLabel('Process or user:', 376, SecondRow, 104);
  FWhoBox := TEditBox.Create(Self);
  FWhoBox.SetBounds(480, SecondRow, 90, RowHeight);
  FWhoBox.Placeholder := 'ID or name';
  FWhoBox.Hint := 'Records of a process (its number) or a user (a name)';
  FWhoBox.OnChange := @BoxTextChanged;
  FSinceLabel := AddLabel('From:', 578, SecondRow, 36);
  FSinceBox := TEditBox.Create(Self);
  FSinceBox.SetBounds(614, SecondRow, 120, RowHeight);
  FSinceBox.Placeholder := '2026-12-03 10:00';
  FSinceBox.Hint := 'From: a date and time, today, yesterday or -2h';
  FSinceBox.OnChange := @BoxTextChanged;
  FUntilLabel := AddLabel('To:', 740, SecondRow, 22);
  FUntilBox := TEditBox.Create(Self);
  FUntilBox.SetBounds(764, SecondRow, 100, RowHeight);
  FUntilBox.Placeholder := 'now';
  FUntilBox.Hint := 'To: a date and time, or empty for now';
  FUntilBox.OnChange := @BoxTextChanged;
  ShowCustomRange;
  FUpdating := False;
end;

procedure TFilterBar.ShowCustomRange;
var
  Custom: Boolean;
begin
  Custom := FTimeBox.ItemIndex = Ord(TimeCustom);
  FSinceLabel.Visible := Custom;
  FSinceBox.Visible := Custom;
  FUntilLabel.Visible := Custom;
  FUntilBox.Visible := Custom;
end;

procedure TFilterBar.ChoiceChanged(Sender: TControl);
begin
  if Sender = FTimeBox then
    ShowCustomRange;
  if not FUpdating and Assigned(FOnFilterChange) then
    FOnFilterChange(Self);
end;

procedure TFilterBar.BoxTextChanged(Sender: TControl);
begin
  if not FUpdating and Assigned(FOnTextChange) then
    FOnTextChange(Self);
end;

procedure TFilterBar.SetSources(const Names: TStringList);
var
  Chosen: string;
  Index: LongInt;
begin
  Chosen := FSourceBox.Items[FSourceBox.ItemIndex];
  FUpdating := True;
  try
    FSourceBox.Items.Clear;
    FSourceBox.Items.Add(AllSources);
    FSourceBox.Items.AddStrings(Names);
    FSourceBox.ItemIndex := 0;
    for Index := 0 to FSourceBox.Items.Count - 1 do
      if FSourceBox.Items[Index] = Chosen then
        FSourceBox.ItemIndex := Index;
  finally
    FUpdating := False;
  end;
end;

function TFilterBar.MakeFilter(const Channel: string; out Filter: TLogFilter; out Problem: string): Boolean;
var
  Severity: TLogSeverity;
  Who: string;
  Number: Int64;
  SinceTime: Int64;
  UntilTime: Int64;
begin
  Problem := '';
  Filter := EmptyFilter;
  if Channel <> '' then
    AddFilterChannel(Filter, Channel);
  Filter.Severities := [];
  for Severity := Low(TLogSeverity) to High(TLogSeverity) do
    if FLevelBoxes[Severity].Checked then
      Include(Filter.Severities, Severity);
  if FSourceBox.ItemIndex > 0 then
    AddFilterSource(Filter, FSourceBox.Items[FSourceBox.ItemIndex]);
  Who := Trim(FWhoBox.Text);
  if Who <> '' then
  begin
    if TryStrToInt64(Who, Number) and (Number >= 0) then
    begin
      Filter.HasProcessId := True;
      Filter.ProcessId := Number;
    end
    else
      Filter.UserName := Who;
  end;
  Filter.Text := Trim(FSearchBox.Text);
  case TTimeRangeChoice(FTimeBox.ItemIndex) of
    TimeLastHour: Filter.SinceNanoseconds := WallClockNanoseconds - NanosecondsPerHour;
    TimeLastDay: Filter.SinceNanoseconds := WallClockNanoseconds - 24 * NanosecondsPerHour;
    TimeLastWeek: Filter.SinceNanoseconds := WallClockNanoseconds - 7 * 24 * NanosecondsPerHour;
    TimeCustom:
      begin
        if Trim(FSinceBox.Text) <> '' then
        begin
          if not ParseLogTime(FSinceBox.Text, SinceTime) then
            Problem := 'From is not a time: ' + FSinceBox.Text
          else
            Filter.SinceNanoseconds := SinceTime;
        end;
        if Trim(FUntilBox.Text) <> '' then
        begin
          if not ParseLogTime(FUntilBox.Text, UntilTime) then
            Problem := 'To is not a time: ' + FUntilBox.Text
          else
            Filter.UntilNanoseconds := UntilTime;
        end;
      end;
  end;
  Result := Problem = '';
end;

function TFilterBar.CurrentView: TViewerFilter;
var
  Severity: TLogSeverity;
  Levels: TLogSeverities;
begin
  Result := Default(TViewerFilter);
  Levels := [];
  for Severity := Low(TLogSeverity) to High(TLogSeverity) do
    if FLevelBoxes[Severity].Checked then
      Include(Levels, Severity);
  Result.Levels := SeverityMask(Levels);
  if FSourceBox.ItemIndex > 0 then
    Result.Source := FSourceBox.Items[FSourceBox.ItemIndex];
  Result.TimeRange := TTimeRangeChoice(FTimeBox.ItemIndex);
  Result.SinceText := FSinceBox.Text;
  Result.UntilText := FUntilBox.Text;
  Result.Who := FWhoBox.Text;
  Result.Text := FSearchBox.Text;
end;

procedure TFilterBar.ApplyView(const View: TViewerFilter);
var
  Severity: TLogSeverity;
  Levels: TLogSeverities;
  Index: LongInt;
begin
  FUpdating := True;
  try
    Levels := SeveritiesOfMask(View.Levels);
    for Severity := Low(TLogSeverity) to High(TLogSeverity) do
      FLevelBoxes[Severity].Checked := Severity in Levels;
    FSourceBox.ItemIndex := 0;
    if View.Source <> '' then
    begin
      Index := FSourceBox.Items.IndexOf(View.Source);
      if Index < 0 then
        Index := FSourceBox.Items.Add(View.Source);
      FSourceBox.ItemIndex := Index;
    end;
    FTimeBox.ItemIndex := Ord(View.TimeRange);
    FSinceBox.Text := View.SinceText;
    FUntilBox.Text := View.UntilText;
    FWhoBox.Text := View.Who;
    FSearchBox.Text := View.Text;
    ShowCustomRange;
  finally
    FUpdating := False;
  end;
end;

procedure TFilterBar.Reset;
var
  View: TViewerFilter;
begin
  View := Default(TViewerFilter);
  View.Levels := SeverityMask(AllSeverities - [SeverityDebug]);
  ApplyView(View);
end;

end.
