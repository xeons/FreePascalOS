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
  The records the Log Viewer shows, from the log service (liblogging's
  Logging.Client): the service keeps the query's records, and this asks
  for them a page at a time as the list needs them, keeping the pages
  used last (a list of a hundred thousand records holds a few thousand
  at most). A follower connection hears new records that match, so the
  list can be brought up to date as they come.
}
unit LogViewer.RecordSource;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Sys.LogRecords,
  Logging.Client,
  Logging.Filters;

type
  TRecordPage = record
    First: LongWord;
    Records: TLogRecords;
    LastUsed: QWord;
  end;

  TRecordSource = class
  private
    FClient: TLogClient;
    FFollower: TLogFollower;
    FFilter: TLogFilter;
    FCount: LongWord;
    FPages: array of TRecordPage;
    FUseCounter: QWord;
    FLastError: LongInt;
    function FindPage(First: LongWord): LongInt;
    function LoadPage(First: LongWord): LongInt;
  public
    constructor Create;
    destructor Destroy; override;
    { Asks the service again with Filter; ErrorNone or why not. }
    function Query(const Filter: TLogFilter): LongInt;
    { The same filter again (new records, or after clearing). }
    function Requery: LongInt;
    { Record Index of the query; False if it cannot be read. }
    function RecordAt(Index: LongInt; out LogRecord: TLogRecord): Boolean;
    { Starts (again) hearing new records of the filter; False if the
      service does not answer. }
    function Follow: Boolean;
    procedure StopFollowing;
    { How many new records came since asked last (without waiting). }
    function TakeNewRecords: LongInt;
    function Following: Boolean;
    property Count: LongWord read FCount;
    property Filter: TLogFilter read FFilter;
    property Client: TLogClient read FClient;
    property LastError: LongInt read FLastError;
  end;

const
  RecordPageSize = 200;
  RecordPageLimit = 16;

implementation

uses
  Abi.SystemCalls;

constructor TRecordSource.Create;
begin
  inherited Create;
  FClient := TLogClient.Create;
  FFilter := EmptyFilter;
end;

destructor TRecordSource.Destroy;
begin
  StopFollowing;
  FClient.Free;
  inherited Destroy;
end;

function TRecordSource.Query(const Filter: TLogFilter): LongInt;
begin
  FFilter := Filter;
  Result := Requery;
end;

function TRecordSource.Requery: LongInt;
var
  Matching: LongWord;
begin
  FPages := nil;
  Result := FClient.Query(FFilter, Matching);
  FLastError := Result;
  if Result = ErrorNone then
    FCount := Matching
  else
    FCount := 0;
end;

function TRecordSource.FindPage(First: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FPages) do
    if FPages[Index].First = First then
      Exit(Index);
  Result := -1;
end;

function TRecordSource.LoadPage(First: LongWord): LongInt;
var
  Records: TLogRecords;
  Oldest: LongInt;
  Index: LongInt;
begin
  if FClient.Fetch(First, RecordPageSize, Records) <> ErrorNone then
    Exit(-1);
  if Length(FPages) < RecordPageLimit then
  begin
    SetLength(FPages, Length(FPages) + 1);
    Result := High(FPages);
  end
  else
  begin
    { The page used longest ago makes room. }
    Oldest := 0;
    for Index := 1 to High(FPages) do
      if FPages[Index].LastUsed < FPages[Oldest].LastUsed then
        Oldest := Index;
    Result := Oldest;
  end;
  FPages[Result].First := First;
  FPages[Result].Records := Records;
end;

function TRecordSource.RecordAt(Index: LongInt; out LogRecord: TLogRecord): Boolean;
var
  First: LongWord;
  Page: LongInt;
begin
  LogRecord := Default(TLogRecord);
  if (Index < 0) or (LongWord(Index) >= FCount) then
    Exit(False);
  First := (LongWord(Index) div RecordPageSize) * RecordPageSize;
  Page := FindPage(First);
  if Page < 0 then
    Page := LoadPage(First);
  if Page < 0 then
    Exit(False);
  Inc(FUseCounter);
  FPages[Page].LastUsed := FUseCounter;
  Result := LongWord(Index) - First < LongWord(Length(FPages[Page].Records));
  if Result then
    LogRecord := FPages[Page].Records[LongWord(Index) - First];
end;

function TRecordSource.Follow: Boolean;
begin
  StopFollowing;
  FFollower := TLogFollower.Create;
  Result := FFollower.Start(FFilter) = ErrorNone;
  if not Result then
    FreeAndNil(FFollower);
end;

procedure TRecordSource.StopFollowing;
begin
  FreeAndNil(FFollower);
end;

function TRecordSource.Following: Boolean;
begin
  Result := FFollower <> nil;
end;

function TRecordSource.TakeNewRecords: LongInt;
var
  Records: TLogRecords;
begin
  Result := 0;
  if FFollower = nil then
    Exit;
  repeat
    if FFollower.Receive(0, Records) <> ErrorNone then
    begin
      { The service went away: following ends. }
      StopFollowing;
      Exit;
    end;
    Inc(Result, Length(Records));
  until Length(Records) = 0;
end;

end.
