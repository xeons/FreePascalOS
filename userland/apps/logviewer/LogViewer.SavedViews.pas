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
  What the Log Viewer remembers in the user's settings (libconfiguration,
  group LogViewer): the window's size, where the panes divide, and the
  custom views - filters saved under a name, a section each:

    [Views.N]
    Name = "Failed log-ons"
    Channel = "Security"         (empty: every channel)
    Levels = 48                  (a bit for each severity, debug first)
    Source = "sshd"              (empty: every source)
    Time = 2                     (TTimeRangeChoice)
    Since = "2026-12-01 08:00"   (a custom range's ends)
    Until = ""
    Who = "1000"                 (a process id, or a user's name)
    Text = "refused"
}
unit LogViewer.SavedViews;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TTimeRangeChoice = (TimeAny, TimeLastHour, TimeLastDay, TimeLastWeek, TimeCustom);

  TViewerFilter = record
    Name: string;
    Channel: string;
    Levels: Byte;
    Source: string;
    TimeRange: TTimeRangeChoice;
    SinceText: string;
    UntilText: string;
    Who: string;
    Text: string;
  end;
  TViewerFilters = array of TViewerFilter;

  TViewerLayout = record
    Width: LongInt;
    Height: LongInt;
    TreeWidth: LongInt;
    DetailsHeight: LongInt;
  end;

function LoadSavedViews: TViewerFilters;
{ Adds View (or replaces the one of its name). }
procedure SaveView(const View: TViewerFilter);
procedure DeleteView(const Name: string);
function LoadLayout: TViewerLayout;
procedure SaveLayout(const Layout: TViewerLayout);

const
  TimeRangeCaptions: array[TTimeRangeChoice] of string = ('Any time', 'Last hour', 'Last 24 hours', 'Last 7 days',
    'Custom range');

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

const
  Group = 'LogViewer';
  ViewLimit = 64;

function ViewSection(Index: LongInt): string;
begin
  Result := Format('%s/Views/%d/', [Group, Index]);
end;

function ReadView(Store: TSettings; Index: LongInt; out View: TViewerFilter): Boolean;
var
  Section: string;
begin
  Section := ViewSection(Index);
  View.Name := Store.ReadString(Section + 'Name', '');
  Result := View.Name <> '';
  if not Result then
    Exit;
  View.Channel := Store.ReadString(Section + 'Channel', '');
  View.Levels := Store.ReadIntegerWithin(Section + 'Levels', $3F, 0, $3F);
  View.Source := Store.ReadString(Section + 'Source', '');
  View.TimeRange := TTimeRangeChoice(Store.ReadIntegerWithin(Section + 'Time', 0, 0, Ord(High(TTimeRangeChoice))));
  View.SinceText := Store.ReadString(Section + 'Since', '');
  View.UntilText := Store.ReadString(Section + 'Until', '');
  View.Who := Store.ReadString(Section + 'Who', '');
  View.Text := Store.ReadString(Section + 'Text', '');
end;

procedure WriteView(Store: TSettings; Index: LongInt; const View: TViewerFilter);
var
  Section: string;
begin
  Section := ViewSection(Index);
  Store.WriteString(Section + 'Name', View.Name);
  Store.WriteString(Section + 'Channel', View.Channel);
  Store.WriteInteger(Section + 'Levels', View.Levels);
  Store.WriteString(Section + 'Source', View.Source);
  Store.WriteInteger(Section + 'Time', Ord(View.TimeRange));
  Store.WriteString(Section + 'Since', View.SinceText);
  Store.WriteString(Section + 'Until', View.UntilText);
  Store.WriteString(Section + 'Who', View.Who);
  Store.WriteString(Section + 'Text', View.Text);
end;

function LoadSavedViews: TViewerFilters;
var
  Store: TSettings;
  Index: LongInt;
  View: TViewerFilter;
begin
  Result := nil;
  Store := OpenSettings;
  try
    for Index := 0 to ViewLimit - 1 do
      if ReadView(Store, Index, View) then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := View;
      end;
  finally
    Store.Free;
  end;
end;

procedure SaveView(const View: TViewerFilter);
var
  Store: TSettings;
  Index: LongInt;
  FreeSlot: LongInt;
  Existing: TViewerFilter;
begin
  Store := OpenSettings;
  try
    FreeSlot := -1;
    for Index := 0 to ViewLimit - 1 do
    begin
      if ReadView(Store, Index, Existing) then
      begin
        if SameText(Existing.Name, View.Name) then
        begin
          FreeSlot := Index;
          Break;
        end;
      end
      else if FreeSlot < 0 then
        FreeSlot := Index;
    end;
    if FreeSlot >= 0 then
      WriteView(Store, FreeSlot, View);
    Store.Flush;
  finally
    Store.Free;
  end;
end;

procedure DeleteView(const Name: string);
var
  Store: TSettings;
  Index: LongInt;
  Existing: TViewerFilter;
begin
  Store := OpenSettings;
  try
    for Index := 0 to ViewLimit - 1 do
      if ReadView(Store, Index, Existing) and SameText(Existing.Name, Name) then
        Store.Delete(Format('%s/Views/%d', [Group, Index]));
    Store.Flush;
  finally
    Store.Free;
  end;
end;

function LoadLayout: TViewerLayout;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result.Width := Store.ReadIntegerWithin(Group + '/Window/Width', 960, 480, 8000);
    Result.Height := Store.ReadIntegerWithin(Group + '/Window/Height', 620, 320, 8000);
    Result.TreeWidth := Store.ReadIntegerWithin(Group + '/Window/TreeWidth', 190, 100, 1000);
    Result.DetailsHeight := Store.ReadIntegerWithin(Group + '/Window/DetailsHeight', 190, 80, 2000);
  finally
    Store.Free;
  end;
end;

procedure SaveLayout(const Layout: TViewerLayout);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteInteger(Group + '/Window/Width', Layout.Width);
    Store.WriteInteger(Group + '/Window/Height', Layout.Height);
    Store.WriteInteger(Group + '/Window/TreeWidth', Layout.TreeWidth);
    Store.WriteInteger(Group + '/Window/DetailsHeight', Layout.DetailsHeight);
    Store.Flush;
  finally
    Store.Free;
  end;
end;

end.
