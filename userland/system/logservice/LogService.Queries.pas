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
  A reader's query: the records of every channel it may read that match
  its filter, as places in the journals (not the records themselves),
  sorted the way the filter says, kept with the connection for the
  reader to fetch a page at a time.

  What a caller may read (LogService.Callers): log readers everything;
  anyone else the Application channel and the sources' own channels
  whole, in System and Setup only the records written as themselves
  (the filter is narrowed to their user), and nothing of Security.

  Sorting by time is the order of the journals merged by time; by
  source, user or channel by their names (a source's name is read
  from one of its records); by severity, event id or process by number;
  equal keys by time, then by sequence.
}
unit LogService.Queries;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Sys.LogRecords,
  Logging.JournalFormat,
  Logging.Journal,
  Logging.Filters,
  LogService.Callers,
  LogService.Store;

type
  TChannelAccess = (AccessNone, AccessOwnRecords, AccessAll);

  TQueryMatch = record
    Journal: TChannelJournal;
    Location: TJournalLocation;
    Entry: TJournalIndexEntry;
    KeyText: string;
    KeyNumber: Int64;
  end;
  TQueryMatches = array of TQueryMatch;

  TQueryResult = class
  private
    FMatches: TQueryMatches;
    FCount: LongInt;
    FSortKey: TLogSortKey;
    FDescending: Boolean;
    procedure FillSortKeys;
    procedure Sort;
  public
    { The records of Store that Caller may read and Filter matches;
      Refused is set when the filter names a channel the caller may not
      read at all. }
    procedure Build(Store: TLogStore; const Caller: TLogCaller; const Filter: TLogFilter; out Refused: string);
    { Reads match Index; False if its record is gone (its segment went). }
    function ReadMatch(Index: LongInt; out LogRecord: TLogRecord): Boolean;
    property Count: LongInt read FCount;
  end;

function ChannelAccessOf(const Caller: TLogCaller; const Channel: string): TChannelAccess;
{ Whether Caller may see LogRecord (a follower's new records). }
function MayRead(const Caller: TLogCaller; const LogRecord: TLogRecord): Boolean;

implementation

function ChannelAccessOf(const Caller: TLogCaller; const Channel: string): TChannelAccess;
begin
  if Caller.LogReader then
    Exit(AccessAll);
  if SameText(Channel, ChannelSecurity) then
    Result := AccessNone
  else if SameText(Channel, ChannelSystem) or SameText(Channel, ChannelSetup) then
    Result := AccessOwnRecords
  else
    Result := AccessAll;
end;

function MayRead(const Caller: TLogCaller; const LogRecord: TLogRecord): Boolean;
begin
  case ChannelAccessOf(Caller, LogRecord.Channel) of
    AccessAll: Result := True;
    AccessOwnRecords: Result := LogRecord.UserId = Caller.UserId;
  else
    Result := False;
  end;
end;

procedure TQueryResult.Build(Store: TLogStore; const Caller: TLogCaller; const Filter: TLogFilter; out Refused: string);
var
  Index: LongInt;
  Journal: TChannelJournal;
  Narrowed: TLogFilter;
  Matches: TJournalMatches;
  MatchCount: LongInt;
  Position: LongInt;
begin
  Refused := '';
  FMatches := nil;
  FCount := 0;
  FSortKey := Filter.SortKey;
  FDescending := Filter.Descending;
  for Index := 0 to Store.ChannelCount - 1 do
  begin
    Journal := Store.Channels[Index];
    if not FilterWantsChannel(Filter, Journal.Name) then
      Continue;
    Narrowed := Filter;
    case ChannelAccessOf(Caller, Journal.Name) of
      AccessNone:
        begin
          if Length(Filter.Channels) > 0 then
            Refused := Journal.Name;
          Continue;
        end;
      AccessOwnRecords:
        begin
          if Filter.HasUserId and (Filter.UserId <> Caller.UserId) then
            Continue;
          Narrowed.HasUserId := True;
          Narrowed.UserId := Caller.UserId;
        end;
    end;
    Matches := nil;
    MatchCount := 0;
    Journal.CollectMatches(PrepareFilter(Narrowed), Matches, MatchCount);
    if MatchCount = 0 then
      Continue;
    SetLength(FMatches, FCount + MatchCount);
    for Position := 0 to MatchCount - 1 do
    begin
      FMatches[FCount + Position].Journal := Journal;
      FMatches[FCount + Position].Location := Matches[Position].Location;
      FMatches[FCount + Position].Entry := Matches[Position].Entry;
    end;
    Inc(FCount, MatchCount);
  end;
  FillSortKeys;
  Sort;
end;

function TQueryResult.ReadMatch(Index: LongInt; out LogRecord: TLogRecord): Boolean;
begin
  if (Index < 0) or (Index >= FCount) then
  begin
    LogRecord := Default(TLogRecord);
    Exit(False);
  end;
  Result := FMatches[Index].Journal.ReadAt(FMatches[Index].Location, LogRecord);
end;

{ --- Sorting --------------------------------------------------------------------- }

type
  TSourceName = record
    Hash: LongWord;
    Name: string;
  end;

procedure TQueryResult.FillSortKeys;
var
  Index: LongInt;
  Names: array of TSourceName;
  Known: LongInt;
  Found: Boolean;
  LogRecord: TLogRecord;
begin
  Names := nil;
  for Index := 0 to FCount - 1 do
  begin
    FMatches[Index].KeyText := '';
    FMatches[Index].KeyNumber := 0;
    case FSortKey of
      SortBySeverity: FMatches[Index].KeyNumber := FMatches[Index].Entry.Severity;
      SortByEventId: FMatches[Index].KeyNumber := FMatches[Index].Entry.EventId;
      SortByProcess: FMatches[Index].KeyNumber := FMatches[Index].Entry.ProcessId;
      SortByUser: FMatches[Index].KeyText := LowerCase(UserNameOf(FMatches[Index].Entry.UserId));
      SortByChannel: FMatches[Index].KeyText := LowerCase(FMatches[Index].Journal.Name);
      SortBySource:
        begin
          Found := False;
          for Known := 0 to High(Names) do
            if Names[Known].Hash = FMatches[Index].Entry.SourceHash then
            begin
              FMatches[Index].KeyText := Names[Known].Name;
              Found := True;
              Break;
            end;
          if not Found then
          begin
            if ReadMatch(Index, LogRecord) then
              FMatches[Index].KeyText := LowerCase(LogRecord.Source);
            SetLength(Names, Length(Names) + 1);
            Names[High(Names)].Hash := FMatches[Index].Entry.SourceHash;
            Names[High(Names)].Name := FMatches[Index].KeyText;
          end;
        end;
    end;
  end;
end;

function CompareMatches(const First, Second: TQueryMatch): LongInt;
begin
  Result := CompareStr(First.KeyText, Second.KeyText);
  if Result <> 0 then
    Exit;
  if First.KeyNumber < Second.KeyNumber then
    Exit(-1);
  if First.KeyNumber > Second.KeyNumber then
    Exit(1);
  if First.Entry.WallClockNanoseconds < Second.Entry.WallClockNanoseconds then
    Exit(-1);
  if First.Entry.WallClockNanoseconds > Second.Entry.WallClockNanoseconds then
    Exit(1);
  if First.Entry.Sequence < Second.Entry.Sequence then
    Exit(-1);
  if First.Entry.Sequence > Second.Entry.Sequence then
    Exit(1);
  Result := 0;
end;

procedure TQueryResult.Sort;
var
  Scratch: TQueryMatches;
  Width: LongInt;
  Left: LongInt;
  Middle: LongInt;
  Right: LongInt;
  Low: LongInt;
  High: LongInt;
  Target: LongInt;
  Order: LongInt;
  Swap: TQueryMatches;
begin
  if FCount < 2 then
    Exit;
  Order := 1;
  if FDescending then
    Order := -1;
  { A bottom-up merge sort: stable, and n log n whatever the order. }
  Scratch := nil;
  SetLength(Scratch, FCount);
  Width := 1;
  while Width < FCount do
  begin
    Left := 0;
    while Left < FCount do
    begin
      Middle := Left + Width;
      if Middle > FCount then
        Middle := FCount;
      Right := Left + 2 * Width;
      if Right > FCount then
        Right := FCount;
      Low := Left;
      High := Middle;
      Target := Left;
      while (Low < Middle) and (High < Right) do
      begin
        if Order * CompareMatches(FMatches[Low], FMatches[High]) <= 0 then
        begin
          Scratch[Target] := FMatches[Low];
          Inc(Low);
        end
        else
        begin
          Scratch[Target] := FMatches[High];
          Inc(High);
        end;
        Inc(Target);
      end;
      while Low < Middle do
      begin
        Scratch[Target] := FMatches[Low];
        Inc(Low);
        Inc(Target);
      end;
      while High < Right do
      begin
        Scratch[Target] := FMatches[High];
        Inc(High);
        Inc(Target);
      end;
      Left := Right;
    end;
    Swap := FMatches;
    FMatches := Scratch;
    Scratch := Swap;
    Width := Width * 2;
  end;
end;

end.
