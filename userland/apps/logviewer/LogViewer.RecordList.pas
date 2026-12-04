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
  The list of records: a list view of the program's rows (OwnerData,
  libcontrols' virtual list) with the columns Level (and its icon),
  Date and Time, Source, Event, User, Process and Message, filled from
  the record source a page at a time as rows are shown.

  A click on a column's header sorts by it - the service sorts, the
  list asks again - and a second click turns the order round; the
  columns' edges drag to resize them. When new records come while it
  is shown newest first, the rows in view stay where they are unless
  the list is at its top, where the new ones show.
}
unit LogViewer.RecordList;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Controls.Base,
  Controls.ImageList,
  Controls.ListItems,
  Controls.ListViewBase,
  Controls.ListView,
  Sys.LogRecords,
  Logging.Filters,
  LogViewer.RecordSource;

type
  TSortChangedEvent = procedure(Key: TLogSortKey; Descending: Boolean) of object;

  TRecordList = class
  private
    FList: TListView;
    FImages: TImageList;
    FSource: TRecordSource;
    FSeverityImages: array[TLogSeverity] of LongInt;
    FSortKey: TLogSortKey;
    FDescending: Boolean;
    FOnSortChanged: TSortChangedEvent;
    procedure RequestItem(Sender: TListViewBase; Index: LongInt; Item: TListItem);
    procedure ColumnClicked(Sender: TListView; Column: LongInt);
    procedure ShowSortIndicator;
    function GetTopIndex: LongInt;
    procedure SetTopIndex(Value: LongInt);
  public
    constructor Create(Parent: TControl; Source: TRecordSource);
    destructor Destroy; override;
    { The rows again after the source asked the service again. }
    procedure Reload;
    { The same after Added new records came: the rows in view stay put
      unless at the top of a newest-first list. }
    procedure ReloadWithNewRecords(Added: LongInt);
    function SelectedRecord(out LogRecord: TLogRecord): Boolean;
    procedure SetSort(Key: TLogSortKey; Descending: Boolean);
    property View: TListView read FList;
    property SortKey: TLogSortKey read FSortKey;
    property Descending: Boolean read FDescending;
    property TopIndex: LongInt read GetTopIndex write SetTopIndex;
    property OnSortChanged: TSortChangedEvent read FOnSortChanged write FOnSortChanged;
  end;

const
  ColumnLevel = 0;
  ColumnTime = 1;
  ColumnSource = 2;
  ColumnEvent = 3;
  ColumnUser = 4;
  ColumnProcess = 5;
  ColumnMessage = 6;

implementation

uses
  Controls.Icons,
  Controls.IconTheme,
  Controls.ScrollInfo,
  Controls.Text,
  Logging.Export,
  Logging.TimeRanges;

const
  ColumnKeys: array[ColumnLevel..ColumnProcess] of TLogSortKey = (SortBySeverity, SortByTime, SortBySource,
    SortByEventId, SortByUser, SortByProcess);
  SummaryLength = 200;

constructor TRecordList.Create(Parent: TControl; Source: TRecordSource);
var
  Severity: TLogSeverity;
begin
  inherited Create;
  FSource := Source;
  FImages := TImageList.Create(SmallIconSize, SmallIconSize);
  FSeverityImages[SeverityDebug] := AddThemeIcon(FImages, 'action-info');
  FSeverityImages[SeverityInfo] := FSeverityImages[SeverityDebug];
  FSeverityImages[SeverityNotice] := FSeverityImages[SeverityDebug];
  FSeverityImages[SeverityWarning] := AddThemeIcon(FImages, 'action-warning');
  FSeverityImages[SeverityError] := AddThemeIcon(FImages, 'action-error');
  FSeverityImages[SeverityCritical] := AddThemeIcon(FImages, 'dialog-error');
  if FSeverityImages[SeverityCritical] < 0 then
    FSeverityImages[SeverityCritical] := FSeverityImages[SeverityError];
  for Severity := Low(TLogSeverity) to High(TLogSeverity) do
    if FSeverityImages[Severity] < 0 then
      FSeverityImages[Severity] := -1;
  FList := TListView.Create(Parent);
  FList.ViewMode := ViewDetails;
  FList.OwnerData := True;
  FList.Images := FImages;
  FList.IconsInDetails := True;
  FList.SortOnHeaderClick := False;
  FList.AddColumn('Level', 100);
  FList.AddColumn('Date and Time', 160);
  FList.AddColumn('Source', 120);
  FList.AddColumn('Event', 50);
  FList.AddColumn('User', 70);
  FList.AddColumn('Process', 60);
  FList.AddColumn('Message', 520);
  FList.ColumnAlignment[ColumnEvent] := AlignTextRight;
  FList.ColumnAlignment[ColumnProcess] := AlignTextRight;
  FList.OnRequestItem := @RequestItem;
  FList.OnColumnClick := @ColumnClicked;
  FList.Hint := 'The records: a click on a column''s header sorts by it';
  FSortKey := SortByTime;
  FDescending := True;
  ShowSortIndicator;
end;

destructor TRecordList.Destroy;
begin
  FImages.Free;
  inherited Destroy;
end;

procedure TRecordList.RequestItem(Sender: TListViewBase; Index: LongInt; Item: TListItem);
var
  LogRecord: TLogRecord;
begin
  if not FSource.RecordAt(Index, LogRecord) then
  begin
    Item.Cells[ColumnLevel] := '';
    Item.Cells[ColumnMessage] := '(not available)';
    Exit;
  end;
  Item.Cells[ColumnLevel] := SeverityCaptions[LogRecord.Severity];
  Item.ImageIndex := FSeverityImages[LogRecord.Severity];
  Item.Cells[ColumnTime] := Copy(FormatLogTime(LogRecord.WallClockNanoseconds,
    LocalOffsetAt(LogRecord.WallClockNanoseconds)), 1, 19);
  Item.Cells[ColumnSource] := LogRecord.Source;
  Item.Cells[ColumnEvent] := IntToStr(LogRecord.EventId);
  Item.Cells[ColumnUser] := LogRecord.UserName;
  if LogRecord.ProcessId <> 0 then
    Item.Cells[ColumnProcess] := IntToStr(LogRecord.ProcessId)
  else
    Item.Cells[ColumnProcess] := '';
  Item.Cells[ColumnMessage] := MessageSummary(LogRecord.Message, SummaryLength);
end;

procedure TRecordList.ShowSortIndicator;
var
  Column: LongInt;
begin
  for Column := ColumnLevel to ColumnProcess do
    if ColumnKeys[Column] = FSortKey then
    begin
      FList.SetSortIndicator(Column, not FDescending);
      Exit;
    end;
  FList.SetSortIndicator(-1, True);
end;

procedure TRecordList.SetSort(Key: TLogSortKey; Descending: Boolean);
begin
  FSortKey := Key;
  FDescending := Descending;
  ShowSortIndicator;
end;

procedure TRecordList.ColumnClicked(Sender: TListView; Column: LongInt);
var
  Key: TLogSortKey;
begin
  if (Column < ColumnLevel) or (Column > ColumnProcess) then
    Exit;
  Key := ColumnKeys[Column];
  if Key = FSortKey then
    FDescending := not FDescending
  else
  begin
    FSortKey := Key;
    { Times and severities read best from the newest or worst. }
    FDescending := Key in [SortByTime, SortBySeverity];
  end;
  ShowSortIndicator;
  if Assigned(FOnSortChanged) then
    FOnSortChanged(FSortKey, FDescending);
end;

function TRecordList.GetTopIndex: LongInt;
begin
  Result := FList.TopIndex;
end;

procedure TRecordList.SetTopIndex(Value: LongInt);
var
  Info: TScrollInfo;
begin
  Info := Default(TScrollInfo);
  Info.Position := Value;
  Info.TrackPosition := Value;
  FList.SetScrollInfo(AxisVertical, Info);
end;

procedure TRecordList.Reload;
begin
  FList.VirtualCount := 0;
  FList.VirtualCount := FSource.Count;
end;

procedure TRecordList.ReloadWithNewRecords(Added: LongInt);
var
  Top: LongInt;
  Focused: LongInt;
  Shifts: Boolean;
begin
  Top := FList.TopIndex;
  Focused := FList.ItemIndex;
  { New records come first in a newest-first list: what was in view
    moves down by as many, unless the list was at its top. }
  Shifts := (FSortKey = SortByTime) and FDescending and (Added > 0);
  FList.VirtualCount := 0;
  FList.VirtualCount := FSource.Count;
  if Shifts and (Top > 0) then
    SetTopIndex(Top + Added);
  if Focused >= 0 then
  begin
    if Shifts then
      Inc(Focused, Added);
    if Focused < FList.RowCount then
      FList.ItemIndex := Focused;
  end;
  if Shifts and (Top > 0) then
    SetTopIndex(Top + Added);
end;

function TRecordList.SelectedRecord(out LogRecord: TLogRecord): Boolean;
begin
  Result := (FList.ItemIndex >= 0) and FSource.RecordAt(FList.ItemIndex, LogRecord);
end;

end.
