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

  The window follows uBlock Origin's logger (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, GPLv3.
}

{
  The content blocker's request logger: a window of its own listing
  what the blocker did on every tab, newest first - each request with
  its type, party, address, the filter or rule that decided and the list
  the filter came from, and the cosmetic filters, scriptlets and other
  filters applied. Blocked, Allowed and Other narrow it; the box filters
  by text (every word must be found); Clear empties the log.
}
unit Browser.BlockerLogger;

{$mode objfpc}
{$H+}

interface

procedure ShowBlockerLogger;

implementation

uses
  SysUtils,
  Classes,
  DateUtils,
  Controls.Base,
  Controls.Window,
  Controls.ToolBar,
  Controls.EditBox,
  Controls.ListView,
  Controls.Panels,
  Controls.Timers,
  ContentBlocking.Events,
  ContentBlocking.RequestTypes,
  Browser.BlockerService,
  Browser.Output;

const
  { Rows shown at most (the newest). }
  ShownLimit = 1500;

type
  TLoggerFilter = (LogEverything, LogBlocked, LogAllowed, LogOther);

  TBlockerLoggerWindow = class(TControlWindow)
  private
    FToolBar: TToolBar;
    FFilterButtons: array[TLoggerFilter] of TToolButton;
    FFilter: TLoggerFilter;
    FSearch: TEditBox;
    FList: TListView;
    FRefresh: TTimer;
    FDirty: Boolean;
    procedure FilterClicked(Sender: TControl);
    procedure ClearClicked(Sender: TControl);
    procedure SearchChanged(Sender: TControl);
    procedure ServiceChanged(Change: TBlockerChange);
    procedure RefreshFired(Sender: TTimer);
    function Wanted(constref Event: TBlockingEvent; const Words: TStringArray; const ListName: string): Boolean;
  protected
    procedure CloseRequested; override;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Fill;
  end;

var
  LoggerWindow: TBlockerLoggerWindow;

function EventTypeText(constref Event: TBlockingEvent): string;
begin
  case Event.Kind of
    EventRequest: Result := RequestTypeName(Event.RequestType);
    EventCosmetic: Result := 'cosmetic';
    EventProcedural: Result := 'procedural';
    EventScriptlet: Result := 'scriptlet';
    EventHtmlFilter: Result := 'html';
    EventResponseModifier: Result := 'response';
  else
    Result := '';
  end;
end;

function EventOutcomeText(constref Event: TBlockingEvent): string;
begin
  Result := BlockingOutcomeNames[Event.Outcome];
  if Event.Source in [SourceDynamicRule, SourceSiteSwitch, SourceTrustedSite] then
    Result := Result + ' (' + BlockingSourceNames[Event.Source] + ')';
end;

function EventTimeText(constref Event: TBlockingEvent): string;
begin
  if Event.Time <= 0 then
    Exit('');
  Result := FormatDateTime('hh:nn:ss', UniversalTimeToLocal(UnixToDateTime(Event.Time div 1000)));
end;

constructor TBlockerLoggerWindow.Create;
const
  FilterNames: array[TLoggerFilter] of string = ('&All', '&Blocked', 'A&llowed', '&Other');
var
  Filter: TLoggerFilter;
  Bar: TPanel;
begin
  inherited Create('Content Blocker Logger', 100, 100, 820, 460);
  IconName := 'content-blocker';
  FToolBar := TToolBar.Create(Root);
  for Filter := Low(TLoggerFilter) to High(TLoggerFilter) do
  begin
    FFilterButtons[Filter] := FToolBar.AddButton(FilterNames[Filter], 0, @FilterClicked);
    FFilterButtons[Filter].IsToggle := True;
    FFilterButtons[Filter].Tag := Ord(Filter);
  end;
  FFilterButtons[LogEverything].Down := True;
  FToolBar.AddSeparator;
  FToolBar.AddButton('&Clear', 0, @ClearClicked);
  Bar := TPanel.Create(Root);
  Bar.Edge := PanelFlat;
  Bar.Align := AlignTop;
  Bar.SetBounds(0, 0, 400, 30);
  FSearch := TEditBox.Create(Bar);
  FSearch.SetBounds(4, 4, 360, 22);
  FSearch.Placeholder := 'Filter (words: address, filter, list, type, 3p...)';
  FSearch.OnChange := @SearchChanged;
  FList := TListView.Create(Root);
  FList.Align := AlignClient;
  FList.AddColumn('Time', 64);
  FList.AddColumn('Tab', 120);
  FList.AddColumn('Type', 80);
  FList.AddColumn('Party', 40);
  FList.AddColumn('Outcome', 110);
  FList.AddColumn('Address', 300);
  FList.AddColumn('Filter', 220);
  FList.AddColumn('List', 140);
  FRefresh := TTimer.Create(Self);
  FRefresh.Enabled := False;
  FRefresh.Interval := 400;
  FRefresh.OnTimer := @RefreshFired;
  BlockerService.AddListener(@ServiceChanged);
  Fill;
end;

destructor TBlockerLoggerWindow.Destroy;
begin
  BlockerService.RemoveListener(@ServiceChanged);
  FRefresh.Free;
  inherited Destroy;
end;

procedure TBlockerLoggerWindow.CloseRequested;
begin
  FRefresh.Enabled := False;
  Hide;
end;

function TBlockerLoggerWindow.Wanted(constref Event: TBlockingEvent; const Words: TStringArray;
  const ListName: string): Boolean;
var
  Haystack: string;
  Index: Integer;
begin
  case FFilter of
    LogBlocked: if Event.Outcome <> OutcomeBlocked then Exit(False);
    LogAllowed: if not (Event.Outcome in [OutcomeAllowed, OutcomeExcepted]) then Exit(False);
    LogOther: if Event.Kind = EventRequest then Exit(False);
  end;
  if Length(Words) = 0 then
    Exit(True);
  Haystack := LowerCase(Event.Url + ' ' + Event.Filter + ' ' + ListName + ' ' + EventTypeText(Event) + ' ' +
    EventOutcomeText(Event) + ' ' + Event.TabHostname);
  if Event.ThirdParty then
    Haystack := Haystack + ' 3p'
  else
    Haystack := Haystack + ' 1p';
  for Index := 0 to High(Words) do
    if (Words[Index] <> '') and (Pos(Words[Index], Haystack) = 0) then
      Exit(False);
  Result := True;
end;

procedure TBlockerLoggerWindow.Fill;
var
  Index, Shown: Integer;
  Event: TBlockingEvent;
  Words: TStringArray;
  ListName, Party: string;
begin
  FDirty := False;
  Words := LowerCase(Trim(FSearch.Text)).Split([' ']);
  FList.Clear;
  Shown := 0;
  for Index := BlockerService.LogCount - 1 downto 0 do
  begin
    Event := BlockerService.LogEvent(Index);
    ListName := '';
    if (Event.Source = SourceStaticFilter) or (Event.Kind <> EventRequest) then
      ListName := BlockerService.Lists.ListTitle(BlockerService.Lists.ListOfFilter(Event.Filter));
    if Event.Filter = '' then
      ListName := '';
    if not Wanted(Event, Words, ListName) then
      Continue;
    if Event.Kind <> EventRequest then
      Party := ''
    else if Event.ThirdParty then
      Party := '3p'
    else
      Party := '1p';
    FList.AddRow([EventTimeText(Event), Event.TabHostname, EventTypeText(Event), Party, EventOutcomeText(Event),
      Event.Url, Event.Filter, ListName]);
    Inc(Shown);
    if Shown >= ShownLimit then
      Break;
  end;
end;

procedure TBlockerLoggerWindow.FilterClicked(Sender: TControl);
var
  Filter: TLoggerFilter;
begin
  FFilter := TLoggerFilter(Sender.Tag);
  for Filter := Low(TLoggerFilter) to High(TLoggerFilter) do
    FFilterButtons[Filter].Down := Filter = FFilter;
  Fill;
end;

procedure TBlockerLoggerWindow.ClearClicked(Sender: TControl);
begin
  BlockerService.ClearLog;
end;

procedure TBlockerLoggerWindow.SearchChanged(Sender: TControl);
begin
  Fill;
end;

procedure TBlockerLoggerWindow.ServiceChanged(Change: TBlockerChange);
begin
  if (Change = ChangeEvents) and Visible then
  begin
    { Pages send many events: the list is filled again at most a few
      times a second. }
    FDirty := True;
    FRefresh.Enabled := True;
  end;
end;

procedure TBlockerLoggerWindow.RefreshFired(Sender: TTimer);
begin
  FRefresh.Enabled := False;
  if FDirty then
    Fill;
end;

procedure ShowBlockerLogger;
begin
  if LoggerWindow = nil then
    LoggerWindow := TBlockerLoggerWindow.Create;
  LoggerWindow.Show;
  LoggerWindow.Fill;
  LoggerWindow.Activate;
  Say('blocker-logger ' + IntToStr(BlockerService.LogCount));
end;

end.
