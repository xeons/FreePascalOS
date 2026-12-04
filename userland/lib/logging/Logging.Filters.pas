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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Which records a reader wants: a filter, as the log command, the Log
  Viewer and the service share it.

  Every part left empty matches everything: the channels (names), the
  severities, the sources (names, any case), the process, the user (by
  number or by name), the event id, the boot, a time range (wall clock,
  nanoseconds since 1970, either end open) and a text looked for, in
  any case, in the message, the source, the program and the fields'
  values. A filter also says the order a query's records come in
  (SortKey, Descending): by time unless told otherwise.

  The binary form (in a query or follow request, Sys.LogProtocol):
    Version (1), Severities (a bit each), SortKey, Descending: bytes
    ProcessId: 64 bits, UserId: 32 bits, flags of what is set: 32 bits
    EventId, BootNumber: 32 bits
    Since, Until: 64 bits
    Text, UserName: texts
    the channels and the sources: a count each, then texts
}
unit Logging.Filters;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Sys.LogRecords,
  Logging.JournalFormat;

type
  TLogSortKey = (SortByTime, SortBySeverity, SortBySource, SortByEventId, SortByUser, SortByProcess,
    SortByChannel);

  TLogFilter = record
    Channels: array of string;
    Severities: TLogSeverities;
    Sources: array of string;
    HasProcessId: Boolean;
    ProcessId: QWord;
    HasUserId: Boolean;
    UserId: LongWord;
    UserName: string;
    HasEventId: Boolean;
    EventId: LongWord;
    HasBootNumber: Boolean;
    BootNumber: LongWord;
    { 0: open. }
    SinceNanoseconds: Int64;
    UntilNanoseconds: Int64;
    Text: string;
    SortKey: TLogSortKey;
    Descending: Boolean;
  end;

  { What a filter needs of an index entry, worked out once. }
  TPreparedFilter = record
    Filter: TLogFilter;
    SourceHashes: array of LongWord;
    LowerText: string;
    LowerSources: array of string;
  end;

{ Matches everything, by time. }
function EmptyFilter: TLogFilter;
procedure AddFilterChannel(var Filter: TLogFilter; const Channel: string);
procedure AddFilterSource(var Filter: TLogFilter; const Source: string);
function FilterWantsChannel(const Filter: TLogFilter; const Channel: string): Boolean;

function EncodeFilter(const Filter: TLogFilter): TBytes;
function DecodeFilter(Data: PByte; Count: LongWord; out Filter: TLogFilter): Boolean;

function PrepareFilter(const Filter: TLogFilter): TPreparedFilter;
{ Whether a record with this index entry may match (False: it cannot). }
function EntryMayMatch(const Prepared: TPreparedFilter; const Entry: TJournalIndexEntry): Boolean;
{ Whether the filter needs the record itself (a text, a user name, a
  source's name to confirm its hash). }
function FilterNeedsRecord(const Prepared: TPreparedFilter): Boolean;
{ Whether LogRecord matches (its channel is the caller's to check). }
function RecordMatches(const Prepared: TPreparedFilter; const LogRecord: TLogRecord): Boolean;

{ "time", "severity", "source", "event", "user", "process", "channel". }
function ParseSortKey(const Text: string; out Key: TLogSortKey): Boolean;

const
  SortKeyNames: array[TLogSortKey] of string = ('time', 'severity', 'source', 'event', 'user', 'process', 'channel');

implementation

uses
  Sys.LogEncoding;

const
  FilterVersion = 1;
  FlagProcess = $01;
  FlagUser = $02;
  FlagEvent = $04;
  FlagBoot = $08;
  ListLimit = 64;

function EmptyFilter: TLogFilter;
begin
  Result := Default(TLogFilter);
  Result.Severities := AllSeverities;
  Result.SortKey := SortByTime;
end;

procedure AddFilterChannel(var Filter: TLogFilter; const Channel: string);
begin
  SetLength(Filter.Channels, Length(Filter.Channels) + 1);
  Filter.Channels[High(Filter.Channels)] := Channel;
end;

procedure AddFilterSource(var Filter: TLogFilter; const Source: string);
begin
  SetLength(Filter.Sources, Length(Filter.Sources) + 1);
  Filter.Sources[High(Filter.Sources)] := Source;
end;

function FilterWantsChannel(const Filter: TLogFilter; const Channel: string): Boolean;
var
  Index: LongInt;
begin
  if Length(Filter.Channels) = 0 then
    Exit(True);
  for Index := 0 to High(Filter.Channels) do
    if SameText(Filter.Channels[Index], Channel) then
      Exit(True);
  Result := False;
end;

{ --- The binary form ------------------------------------------------------------- }

function EncodeFilter(const Filter: TLogFilter): TBytes;
var
  Writer: TLogByteWriter;
  Flags: LongWord;
  Index: LongInt;
begin
  StartWriter(Writer, 128);
  PutByte(Writer, FilterVersion);
  PutByte(Writer, SeverityMask(Filter.Severities));
  PutByte(Writer, Ord(Filter.SortKey));
  PutByte(Writer, Ord(Filter.Descending));
  PutQWord(Writer, Filter.ProcessId);
  PutLongWord(Writer, Filter.UserId);
  Flags := 0;
  if Filter.HasProcessId then
    Flags := Flags or FlagProcess;
  if Filter.HasUserId then
    Flags := Flags or FlagUser;
  if Filter.HasEventId then
    Flags := Flags or FlagEvent;
  if Filter.HasBootNumber then
    Flags := Flags or FlagBoot;
  PutLongWord(Writer, Flags);
  PutLongWord(Writer, Filter.EventId);
  PutLongWord(Writer, Filter.BootNumber);
  PutQWord(Writer, QWord(Filter.SinceNanoseconds));
  PutQWord(Writer, QWord(Filter.UntilNanoseconds));
  PutText(Writer, Filter.Text, LogMaximumTextBytes);
  PutText(Writer, Filter.UserName, LogMaximumNameBytes);
  PutNumber(Writer, Length(Filter.Channels));
  for Index := 0 to High(Filter.Channels) do
    PutText(Writer, Filter.Channels[Index], LogMaximumNameBytes);
  PutNumber(Writer, Length(Filter.Sources));
  for Index := 0 to High(Filter.Sources) do
    PutText(Writer, Filter.Sources[Index], LogMaximumNameBytes);
  Result := WrittenBytes(Writer);
end;

function DecodeFilter(Data: PByte; Count: LongWord; out Filter: TLogFilter): Boolean;
var
  Reader: TLogByteReader;
  Flags: LongWord;
  ListCount: QWord;
  Index: LongInt;
  SortNumber: Byte;
begin
  Filter := EmptyFilter;
  StartReader(Reader, Data, Count);
  if TakeByte(Reader) <> FilterVersion then
    Exit(False);
  Filter.Severities := SeveritiesOfMask(TakeByte(Reader));
  SortNumber := TakeByte(Reader);
  if SortNumber > Ord(High(TLogSortKey)) then
    Exit(False);
  Filter.SortKey := TLogSortKey(SortNumber);
  Filter.Descending := TakeByte(Reader) <> 0;
  Filter.ProcessId := TakeQWord(Reader);
  Filter.UserId := TakeLongWord(Reader);
  Flags := TakeLongWord(Reader);
  Filter.HasProcessId := (Flags and FlagProcess) <> 0;
  Filter.HasUserId := (Flags and FlagUser) <> 0;
  Filter.HasEventId := (Flags and FlagEvent) <> 0;
  Filter.HasBootNumber := (Flags and FlagBoot) <> 0;
  Filter.EventId := TakeLongWord(Reader);
  Filter.BootNumber := TakeLongWord(Reader);
  Filter.SinceNanoseconds := Int64(TakeQWord(Reader));
  Filter.UntilNanoseconds := Int64(TakeQWord(Reader));
  Filter.Text := TakeText(Reader, LogMaximumTextBytes);
  Filter.UserName := TakeText(Reader, LogMaximumNameBytes);
  ListCount := TakeNumber(Reader);
  if Reader.Failed or (ListCount > ListLimit) then
    Exit(False);
  SetLength(Filter.Channels, ListCount);
  for Index := 0 to LongInt(ListCount) - 1 do
    Filter.Channels[Index] := TakeText(Reader, LogMaximumNameBytes);
  ListCount := TakeNumber(Reader);
  if Reader.Failed or (ListCount > ListLimit) then
    Exit(False);
  SetLength(Filter.Sources, ListCount);
  for Index := 0 to LongInt(ListCount) - 1 do
    Filter.Sources[Index] := TakeText(Reader, LogMaximumNameBytes);
  Result := not Reader.Failed;
end;

{ --- Matching -------------------------------------------------------------------- }

function PrepareFilter(const Filter: TLogFilter): TPreparedFilter;
var
  Index: LongInt;
begin
  Result.Filter := Filter;
  Result.LowerText := LowerCase(Filter.Text);
  Result.SourceHashes := nil;
  Result.LowerSources := nil;
  SetLength(Result.SourceHashes, Length(Filter.Sources));
  SetLength(Result.LowerSources, Length(Filter.Sources));
  for Index := 0 to High(Filter.Sources) do
  begin
    Result.SourceHashes[Index] := SourceHash(Filter.Sources[Index]);
    Result.LowerSources[Index] := LowerCase(Filter.Sources[Index]);
  end;
end;

function EntryMayMatch(const Prepared: TPreparedFilter; const Entry: TJournalIndexEntry): Boolean;
var
  Index: LongInt;
  SourceFound: Boolean;
begin
  Result := False;
  if Entry.Severity > Ord(High(TLogSeverity)) then
    Exit;
  if not (TLogSeverity(Entry.Severity) in Prepared.Filter.Severities) then
    Exit;
  if (Prepared.Filter.SinceNanoseconds <> 0) and (Entry.WallClockNanoseconds < Prepared.Filter.SinceNanoseconds) then
    Exit;
  if (Prepared.Filter.UntilNanoseconds <> 0) and (Entry.WallClockNanoseconds > Prepared.Filter.UntilNanoseconds) then
    Exit;
  if Prepared.Filter.HasProcessId and (Entry.ProcessId <> LongWord(Prepared.Filter.ProcessId)) then
    Exit;
  if Prepared.Filter.HasUserId and (Entry.UserId <> Prepared.Filter.UserId) then
    Exit;
  if Prepared.Filter.HasEventId and (Entry.EventId <> Prepared.Filter.EventId) then
    Exit;
  if Prepared.Filter.HasBootNumber and (Entry.BootNumber <> Prepared.Filter.BootNumber) then
    Exit;
  if Length(Prepared.SourceHashes) > 0 then
  begin
    SourceFound := False;
    for Index := 0 to High(Prepared.SourceHashes) do
      if Prepared.SourceHashes[Index] = Entry.SourceHash then
        SourceFound := True;
    if not SourceFound then
      Exit;
  end;
  Result := True;
end;

function FilterNeedsRecord(const Prepared: TPreparedFilter): Boolean;
begin
  Result := (Prepared.LowerText <> '') or (Prepared.Filter.UserName <> '') or (Length(Prepared.SourceHashes) > 0) or
    (Prepared.Filter.HasProcessId and (Prepared.Filter.ProcessId > High(LongWord)));
end;

function TextAppears(const Prepared: TPreparedFilter; const LogRecord: TLogRecord): Boolean;
var
  Index: LongInt;
begin
  if Pos(Prepared.LowerText, LowerCase(LogRecord.Message)) > 0 then
    Exit(True);
  if Pos(Prepared.LowerText, LowerCase(LogRecord.Source)) > 0 then
    Exit(True);
  if Pos(Prepared.LowerText, LowerCase(LogRecord.Executable)) > 0 then
    Exit(True);
  for Index := 0 to High(LogRecord.Fields) do
    if Pos(Prepared.LowerText, LowerCase(LogRecord.Fields[Index].Value)) > 0 then
      Exit(True);
  Result := False;
end;

function RecordMatches(const Prepared: TPreparedFilter; const LogRecord: TLogRecord): Boolean;
var
  Index: LongInt;
  SourceFound: Boolean;
  LowerSource: string;
begin
  Result := False;
  if not (LogRecord.Severity in Prepared.Filter.Severities) then
    Exit;
  if (Prepared.Filter.SinceNanoseconds <> 0) and (LogRecord.WallClockNanoseconds < Prepared.Filter.SinceNanoseconds) then
    Exit;
  if (Prepared.Filter.UntilNanoseconds <> 0) and (LogRecord.WallClockNanoseconds > Prepared.Filter.UntilNanoseconds) then
    Exit;
  if Prepared.Filter.HasProcessId and (LogRecord.ProcessId <> Prepared.Filter.ProcessId) then
    Exit;
  if Prepared.Filter.HasUserId and (LogRecord.UserId <> Prepared.Filter.UserId) then
    Exit;
  if (Prepared.Filter.UserName <> '') and not SameText(LogRecord.UserName, Prepared.Filter.UserName) then
    Exit;
  if Prepared.Filter.HasEventId and (LogRecord.EventId <> Prepared.Filter.EventId) then
    Exit;
  if Prepared.Filter.HasBootNumber and (LogRecord.BootNumber <> Prepared.Filter.BootNumber) then
    Exit;
  if Length(Prepared.LowerSources) > 0 then
  begin
    LowerSource := LowerCase(LogRecord.Source);
    SourceFound := False;
    for Index := 0 to High(Prepared.LowerSources) do
      if Prepared.LowerSources[Index] = LowerSource then
        SourceFound := True;
    if not SourceFound then
      Exit;
  end;
  if (Prepared.LowerText <> '') and not TextAppears(Prepared, LogRecord) then
    Exit;
  Result := True;
end;

function ParseSortKey(const Text: string; out Key: TLogSortKey): Boolean;
var
  Candidate: TLogSortKey;
begin
  for Candidate := Low(TLogSortKey) to High(TLogSortKey) do
    if SameText(Text, SortKeyNames[Candidate]) then
    begin
      Key := Candidate;
      Exit(True);
    end;
  Result := False;
end;

end.
