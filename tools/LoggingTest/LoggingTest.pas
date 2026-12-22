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
  LoggingTest - checks the log's records and journals on the host

  LoggingTest [WORK-DIRECTORY]

  Builds the log's portable units for the host (make logging-test):
  records in their binary form (Sys.LogRecords: every part kept, texts
  cut to their limits, damaged bytes refused), filters (Logging.Filters:
  their binary form and matching), the journal (a segment written and
  read again; a torn last frame skipped and cut off; a damaged frame in
  the middle passed over; an index lost, short, too long or wrong made
  again; a channel rotating its segments, keeping to its size and
  retention, cleared, opened again with its records and sequence; index
  queries by severity, source, time, event, user, process and text
  agreeing with a plain scan) and the export (Logging.Export: lines,
  details, JSON, CSV). Works in WORK-DIRECTORY (build/tools/logging-test-work)
  and removes it at the end.
}
program LoggingTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  Sys.LogRecords,
  Logging.JournalFormat,
  Logging.JournalSegment,
  Logging.Journal,
  Logging.Filters,
  Logging.Export;

var
  Checks: LongInt = 0;
  Failures: LongInt = 0;
  WorkDirectory: string;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    WriteLn('[logging] pass: ', Name)
  else
  begin
    WriteLn('[logging] FAIL: ', Name);
    Inc(Failures);
  end;
end;

procedure CheckText(const Name, Got, Expected: string);
begin
  Check(Name, Got = Expected);
  if Got <> Expected then
  begin
    WriteLn('[logging]   expected: ', StringReplace(Expected, #10, '\n', [rfReplaceAll]));
    WriteLn('[logging]   got:      ', StringReplace(Got, #10, '\n', [rfReplaceAll]));
  end;
end;

procedure RemoveTree(const Path: string);
var
  Search: TSearchRec;
begin
  if FindFirst(IncludeTrailingPathDelimiter(Path) + '*', faAnyFile or faDirectory, Search) = 0 then
  begin
    repeat
      if (Search.Name = '.') or (Search.Name = '..') then
        Continue;
      if (Search.Attr and faDirectory) <> 0 then
        RemoveTree(IncludeTrailingPathDelimiter(Path) + Search.Name)
      else
        DeleteFile(IncludeTrailingPathDelimiter(Path) + Search.Name);
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
  RemoveDir(Path);
end;

const
  BaseTime = Int64(1764792313) * 1000000000;
  Second = Int64(1000000000);
  SourceNames: array[0..3] of string = ('servicemanager', 'sshd', 'kernel', 'su');

function SampleRecord(Number: LongInt): TLogRecord;
begin
  Result := NewLogRecord(SourceNames[Number mod 4], Format('record %d of the test', [Number]),
    TLogSeverity(Number mod 6));
  Result.Sequence := Number + 1;
  Result.WallClockNanoseconds := BaseTime + Int64(Number) * Second;
  Result.MonotonicNanoseconds := QWord(Number) * 1000;
  Result.BootNumber := 1 + Number div 1000;
  Result.Channel := ChannelSystem;
  Result.EventId := Number mod 7;
  Result.ProcessId := 100 + Number mod 5;
  Result.UserId := 1000 * LongWord(Number mod 2);
  if Result.UserId = 0 then
    Result.UserName := 'root'
  else
    Result.UserName := 'user';
  Result.Executable := Result.Source;
  Result.SessionId := 7;
  Result.Flags := LogRecordFlagAttested;
  AddLogField(Result, 'Number', IntToStr(Number));
  if Number mod 10 = 3 then
    AddLogField(Result, 'Note', 'needle in field');
end;

function SameRecords(const First, Second: TLogRecord): Boolean;
var
  Index: LongInt;
begin
  Result := (First.Sequence = Second.Sequence) and (First.WallClockNanoseconds = Second.WallClockNanoseconds) and
    (First.MonotonicNanoseconds = Second.MonotonicNanoseconds) and (First.BootNumber = Second.BootNumber) and
    (First.Severity = Second.Severity) and (First.Flags = Second.Flags) and (First.Channel = Second.Channel) and
    (First.Source = Second.Source) and (First.EventId = Second.EventId) and (First.ProcessId = Second.ProcessId) and
    (First.Executable = Second.Executable) and (First.UserId = Second.UserId) and
    (First.UserName = Second.UserName) and (First.SessionId = Second.SessionId) and
    (First.Message = Second.Message) and (Length(First.Fields) = Length(Second.Fields));
  if not Result then
    Exit;
  for Index := 0 to High(First.Fields) do
    if (First.Fields[Index].Name <> Second.Fields[Index].Name) or
       (First.Fields[Index].Value <> Second.Fields[Index].Value) then
      Exit(False);
end;

{ --- Records ------------------------------------------------------------------- }

procedure TestRecords;
var
  Original: TLogRecord;
  Decoded: TLogRecord;
  Bytes: TBytes;
  Long: string;
  Index: LongInt;
  Severity: TLogSeverity;
begin
  Original := SampleRecord(1234);
  Original.Message := 'grüße, wörld: ünïcode';
  Bytes := EncodeLogRecord(Original);
  Check('a record decodes to what was encoded', DecodeLogRecord(@Bytes[0], Length(Bytes), Decoded) and
    SameRecords(Original, Decoded));
  Check('a record cut short is refused', not DecodeLogRecord(@Bytes[0], Length(Bytes) - 3, Decoded));
  Bytes[0] := 9;
  Check('another version is refused', not DecodeLogRecord(@Bytes[0], Length(Bytes), Decoded));
  Check('nothing is refused', not DecodeLogRecord(nil, 0, Decoded));

  Long := '';
  for Index := 1 to 3000 do
    Long := Long + 'äbc';
  Original := NewLogRecord('test', Long, SeverityInfo);
  for Index := 1 to 40 do
    AddLogField(Original, 'F' + IntToStr(Index), Long);
  Bytes := EncodeLogRecord(Original);
  Check('a long record decodes', DecodeLogRecord(@Bytes[0], Length(Bytes), Decoded));
  Check('its message is cut to the limit', Length(Decoded.Message) <= LogMaximumMessageBytes);
  Check('not inside a character', (Ord(Decoded.Message[Length(Decoded.Message)]) and $C0) <> $C0);
  Check('fields go to keep it in its size', (Length(Decoded.Fields) > 0) and (Length(Decoded.Fields) < 40));
  Check('a field value is cut', Length(Decoded.Fields[0].Value) <= LogMaximumValueBytes);
  Check('the record fits a message', Length(Bytes) <= LogMaximumRecordBytes);
  Original := NewLogRecord('test', 'short', SeverityInfo);
  for Index := 1 to 40 do
    AddLogField(Original, 'F' + IntToStr(Index), 'v');
  Bytes := EncodeLogRecord(Original);
  Check('at most so many fields', DecodeLogRecord(@Bytes[0], Length(Bytes), Decoded) and
    (Length(Decoded.Fields) = LogMaximumFieldCount));

  Check('severity names are read', ParseSeverity('warning', Severity) and (Severity = SeverityWarning) and
    ParseSeverity('ERR', Severity) and (Severity = SeverityError) and ParseSeverity('5', Severity) and
    (Severity = SeverityCritical) and not ParseSeverity('loud', Severity));
  Check('severity masks', SeveritiesOfMask(SeverityMask([SeverityDebug, SeverityError])) = [SeverityDebug, SeverityError]);
  Check('names are checked', IsValidLogName('sshd') and IsValidLogName('my-app.v2') and not IsValidLogName('') and
    not IsValidLogName('-x') and not IsValidLogName('a b') and not IsValidLogName('../etc'));
  Check('fields are found', LogFieldValue(SampleRecord(3), 'Note') = 'needle in field');
end;

{ --- Filters ------------------------------------------------------------------- }

{ A line's level marker ("<6>title ..."): read at the start only, taken
  off; the service manager files the line at its level. }
procedure TestLevelMarkers;
var
  Severity: TLogSeverity;
  Rest: string;
begin
  Check('level marker: info is <6>, error <3>, debug <7>',
    (LevelMarker(SeverityInfo) = '<6>') and (LevelMarker(SeverityError) = '<3>') and
    (LevelMarker(SeverityDebug) = '<7>'));
  Check('level marker: a title that says "Cannot" filed as information',
    SplitLevelMarker('<6>title Cannot display the page - Tuxcat', Severity, Rest) and (Severity = SeverityInfo) and
    (Rest = 'title Cannot display the page - Tuxcat'));
  Check('level marker: 0 to 2 are critical, 4 a warning',
    SplitLevelMarker('<1>x', Severity, Rest) and (Severity = SeverityCritical) and
    SplitLevelMarker('<4>y', Severity, Rest) and (Severity = SeverityWarning) and (Rest = 'y'));
  Check('level marker: none without one at the start (the line kept)',
    not SplitLevelMarker('title <6> x', Severity, Rest) and (Rest = 'title <6> x') and
    not SplitLevelMarker('<8>x', Severity, Rest) and not SplitLevelMarker('<6', Severity, Rest));
  Check('level marker: found at a position', IsLevelMarkerAt('ab<5>c', 3) and not IsLevelMarkerAt('ab<5>c', 1));
end;

procedure TestFilters;
var
  Filter: TLogFilter;
  Decoded: TLogFilter;
  Bytes: TBytes;
  Prepared: TPreparedFilter;
begin
  Filter := EmptyFilter;
  AddFilterChannel(Filter, ChannelSecurity);
  AddFilterSource(Filter, 'sshd');
  AddFilterSource(Filter, 'su');
  Filter.Severities := [SeverityWarning, SeverityError];
  Filter.HasUserId := True;
  Filter.UserId := 1000;
  Filter.HasEventId := True;
  Filter.EventId := 4;
  Filter.SinceNanoseconds := 5;
  Filter.UntilNanoseconds := 99;
  Filter.Text := 'refused';
  Filter.SortKey := SortBySource;
  Filter.Descending := True;
  Bytes := EncodeFilter(Filter);
  Check('a filter decodes to what was encoded', DecodeFilter(@Bytes[0], Length(Bytes), Decoded) and
    (Length(Decoded.Channels) = 1) and (Decoded.Channels[0] = ChannelSecurity) and (Length(Decoded.Sources) = 2) and
    (Decoded.Sources[1] = 'su') and (Decoded.Severities = [SeverityWarning, SeverityError]) and Decoded.HasUserId and
    (Decoded.UserId = 1000) and Decoded.HasEventId and (Decoded.EventId = 4) and not Decoded.HasProcessId and
    (Decoded.SinceNanoseconds = 5) and (Decoded.UntilNanoseconds = 99) and (Decoded.Text = 'refused') and
    (Decoded.SortKey = SortBySource) and Decoded.Descending);
  Check('a cut filter is refused', not DecodeFilter(@Bytes[0], Length(Bytes) - 1, Decoded));
  Check('channels are wanted by name', FilterWantsChannel(Filter, 'security') and
    not FilterWantsChannel(Filter, ChannelSystem) and FilterWantsChannel(EmptyFilter, 'Anything'));

  Prepared := PrepareFilter(EmptyFilter);
  Check('the empty filter matches', RecordMatches(Prepared, SampleRecord(1)) and
    EntryMayMatch(Prepared, MakeIndexEntry(SampleRecord(1), 64, 128)) and not FilterNeedsRecord(Prepared));
  Filter := EmptyFilter;
  Filter.Text := 'NEEDLE';
  Prepared := PrepareFilter(Filter);
  Check('text is looked for in the fields, in any case', RecordMatches(Prepared, SampleRecord(3)) and
    not RecordMatches(Prepared, SampleRecord(4)) and FilterNeedsRecord(Prepared));
  Filter := EmptyFilter;
  AddFilterSource(Filter, 'SSHD');
  Prepared := PrepareFilter(Filter);
  Check('sources match in any case', RecordMatches(Prepared, SampleRecord(1)) and
    not RecordMatches(Prepared, SampleRecord(2)) and EntryMayMatch(Prepared, MakeIndexEntry(SampleRecord(5), 64, 128)));
end;

{ --- One segment --------------------------------------------------------------- }

function SegmentPath(const Directory: string; Number: LongWord): string;
begin
  Result := IncludeTrailingPathDelimiter(Directory) + SegmentFileName(Number);
end;

function IndexPath(const Directory: string; Number: LongWord): string;
begin
  Result := IncludeTrailingPathDelimiter(Directory) + IndexFileName(Number);
end;

function FileLength(const Path: string): Int64;
var
  Handle: THandle;
begin
  Handle := FileOpen(Path, fmOpenRead or fmShareDenyNone);
  if Int64(Handle) < 0 then
    Exit(-1);
  Result := FileSeek(Handle, Int64(0), fsFromEnd);
  FileClose(Handle);
end;

procedure CutFile(const Path: string; Size: Int64);
var
  Handle: THandle;
begin
  Handle := FileOpen(Path, fmOpenReadWrite or fmShareDenyNone);
  FileTruncate(Handle, Size);
  FileClose(Handle);
end;

procedure PokeByte(const Path: string; Offset: Int64; Value: Byte);
var
  Handle: THandle;
begin
  Handle := FileOpen(Path, fmOpenReadWrite or fmShareDenyNone);
  FileSeek(Handle, Offset, fsFromBeginning);
  FileWrite(Handle, Value, 1);
  FileClose(Handle);
end;

procedure AppendGarbage(const Path: string; Count: LongInt);
var
  Handle: THandle;
  Garbage: array of Byte;
begin
  SetLength(Garbage, Count);
  FillChar(Garbage[0], Count, $5A);
  Handle := FileOpen(Path, fmOpenReadWrite or fmShareDenyNone);
  FileSeek(Handle, Int64(0), fsFromEnd);
  FileWrite(Handle, Garbage[0], Count);
  FileClose(Handle);
end;

function AllReadable(Segment: TJournalSegment; FirstNumber: LongInt): Boolean;
var
  Index: LongInt;
  LogRecord: TLogRecord;
begin
  for Index := 0 to Segment.Count - 1 do
    if not Segment.ReadRecord(Index, LogRecord) or not SameRecords(LogRecord, SampleRecord(FirstNumber + Index)) then
      Exit(False);
  Result := True;
end;

procedure TestSegment;
var
  Directory: string;
  Segment: TJournalSegment;
  Index: LongInt;
  WholeSize: Int64;
  SecondOffset: LongWord;
  LogRecord: TLogRecord;
begin
  Directory := WorkDirectory + '/segment';
  ForceDirectories(Directory);
  Segment := TJournalSegment.CreateNew(Directory, 1, ChannelSystem, BaseTime);
  Check('a segment is made', Segment <> nil);
  for Index := 0 to 99 do
    Segment.Append(SampleRecord(Index));
  Segment.Sync;
  Check('it counts its records', Segment.Count = 100);
  Check('they read back', AllReadable(Segment, 0));
  Check('a time finds its first record', (Segment.FirstAtOrAfter(BaseTime + 10 * Second) = 10) and
    (Segment.FirstAtOrAfter(BaseTime + 10 * Second + 1) = 11) and (Segment.FirstAtOrAfter(0) = 0) and
    (Segment.FirstAtOrAfter(BaseTime + 1000 * Second) = 100));
  SecondOffset := Segment.Entries[1].Offset;
  Segment.Free;
  WholeSize := FileLength(SegmentPath(Directory, 1));

  Segment := TJournalSegment.OpenExisting(Directory, 1, False);
  Check('it opens again with every record', (Segment <> nil) and (Segment.Count = 100) and AllReadable(Segment, 0) and
    not Segment.Repaired);
  Segment.Free;

  { A crash in the middle of the last frame: half of it is on the disk. }
  CutFile(SegmentPath(Directory, 1), WholeSize - 20);
  Segment := TJournalSegment.OpenExisting(Directory, 1, True);
  Check('a torn last frame is skipped', (Segment <> nil) and (Segment.Count = 99) and AllReadable(Segment, 0) and
    Segment.Repaired);
  Check('and cut off', FileLength(SegmentPath(Directory, 1)) = Segment.Entries[98].Offset + Segment.Entries[98].FrameLength);
  Check('the index loses its entry', FileLength(IndexPath(Directory, 1)) = 99 * JournalIndexEntryBytes);
  Segment.Append(SampleRecord(99));
  Check('a record added after it reads back', (Segment.Count = 100) and AllReadable(Segment, 0));
  Segment.Free;
  Segment := TJournalSegment.OpenExisting(Directory, 1, True);
  Check('and is there when opened again', (Segment <> nil) and (Segment.Count = 100) and AllReadable(Segment, 0));
  Segment.Free;

  { Garbage after the last frame (a frame's header torn). }
  AppendGarbage(SegmentPath(Directory, 1), 11);
  Segment := TJournalSegment.OpenExisting(Directory, 1, True);
  Check('garbage after the frames is cut off', (Segment <> nil) and (Segment.Count = 100) and
    (FileLength(SegmentPath(Directory, 1)) = WholeSize));
  Segment.Free;

  { The frames written, the index not (a crash between the writes). }
  CutFile(IndexPath(Directory, 1), 90 * JournalIndexEntryBytes);
  Segment := TJournalSegment.OpenExisting(Directory, 1, False);
  Check('frames past a short index are indexed', (Segment <> nil) and (Segment.Count = 100) and AllReadable(Segment, 0));
  Segment.Free;

  { An index torn inside an entry. }
  CutFile(IndexPath(Directory, 1), 50 * JournalIndexEntryBytes + 7);
  Segment := TJournalSegment.OpenExisting(Directory, 1, True);
  Check('an index torn inside an entry is made whole', (Segment <> nil) and (Segment.Count = 100) and
    (FileLength(IndexPath(Directory, 1)) = 100 * JournalIndexEntryBytes));
  Segment.Free;

  { No index at all. }
  DeleteFile(IndexPath(Directory, 1));
  Segment := TJournalSegment.OpenExisting(Directory, 1, True);
  Check('a lost index is made again', (Segment <> nil) and (Segment.Count = 100) and AllReadable(Segment, 0) and
    FileExists(IndexPath(Directory, 1)));
  Segment.Free;

  { A damaged frame in the middle, its body's checksum wrong. }
  PokeByte(SegmentPath(Directory, 1), SecondOffset + JournalFrameHeaderBytes + 5, $FF);
  Segment := TJournalSegment.OpenExisting(Directory, 1, False);
  Check('a damaged frame does not read', (Segment <> nil) and (Segment.Count = 100) and
    not Segment.ReadRecord(1, LogRecord) and Segment.ReadRecord(2, LogRecord));
  Segment.Free;
  DeleteFile(IndexPath(Directory, 1));
  Segment := TJournalSegment.OpenExisting(Directory, 1, False);
  Check('scanning passes over a damaged frame', (Segment <> nil) and (Segment.Count = 99) and
    (Segment.SkippedFrames = 1) and Segment.ReadRecord(1, LogRecord) and SameRecords(LogRecord, SampleRecord(2)));
  Segment.Free;

  Check('a file that is not a segment does not open', TJournalSegment.OpenExisting(Directory, 7, False) = nil);
end;

{ --- A channel ----------------------------------------------------------------- }

function ScanCount(Journal: TChannelJournal; const Filter: TLogFilter): LongInt;
var
  Prepared: TPreparedFilter;
  SegmentIndex: LongInt;
  Index: LongInt;
  LogRecord: TLogRecord;
begin
  Prepared := PrepareFilter(Filter);
  Result := 0;
  for SegmentIndex := 0 to Journal.SegmentCount - 1 do
    for Index := 0 to Journal.Segments[SegmentIndex].Count - 1 do
      if Journal.Segments[SegmentIndex].ReadRecord(Index, LogRecord) and RecordMatches(Prepared, LogRecord) then
        Inc(Result);
end;

function QueryCount(Journal: TChannelJournal; const Filter: TLogFilter): LongInt;
var
  Matches: TJournalMatches;
begin
  Matches := nil;
  Result := 0;
  Journal.CollectMatches(PrepareFilter(Filter), Matches, Result);
end;

procedure CheckQuery(Journal: TChannelJournal; const Name: string; const Filter: TLogFilter; Expected: LongInt);
var
  Queried: LongInt;
  Scanned: LongInt;
begin
  Queried := QueryCount(Journal, Filter);
  Scanned := ScanCount(Journal, Filter);
  Check(Format('query by %s (%d records)', [Name, Queried]), (Queried = Scanned) and
    ((Expected < 0) or (Queried = Expected)));
end;

procedure TestChannel;
var
  Journal: TChannelJournal;
  Index: LongInt;
  Filter: TLogFilter;
  Count: QWord;
  Highest: QWord;
  LogRecord: TLogRecord;
  Matches: TJournalMatches;
  MatchCount: LongInt;
  OldRecord: TLogRecord;
begin
  Journal := TChannelJournal.Create(WorkDirectory + '/journal', ChannelSystem, 512 * 1024, 0);
  Check('a channel opens in a new folder', Journal.Open and DirectoryExists(WorkDirectory + '/journal/System'));
  for Index := 0 to 4999 do
    Journal.Append(SampleRecord(Index), BaseTime + Int64(Index) * Second);
  Journal.Sync;
  Check(Format('it rotates its segments (%d)', [Journal.SegmentCount]), Journal.SegmentCount > 2);
  Check(Format('it keeps to its size (%d bytes)', [Journal.TotalBytes]),
    Journal.TotalBytes <= 512 * 1024 + MinimumSegmentBytes);
  Check('the oldest records went', (Journal.RecordCount < 5000) and (Journal.Segments[0].Number > 1));
  Check('the newest are there', Journal.HighestSequence = 5000);
  Count := Journal.RecordCount;
  Highest := Journal.HighestSequence;

  Filter := EmptyFilter;
  CheckQuery(Journal, 'nothing', Filter, Count);
  Filter.Severities := [SeverityError, SeverityCritical];
  CheckQuery(Journal, 'severity', Filter, -1);
  Filter := EmptyFilter;
  AddFilterSource(Filter, 'sshd');
  CheckQuery(Journal, 'source', Filter, Count div 4);
  Filter := EmptyFilter;
  Filter.SinceNanoseconds := BaseTime + 4500 * Second;
  Filter.UntilNanoseconds := BaseTime + 4599 * Second;
  CheckQuery(Journal, 'time range', Filter, 100);
  Filter := EmptyFilter;
  Filter.HasEventId := True;
  Filter.EventId := 3;
  CheckQuery(Journal, 'event id', Filter, -1);
  Filter := EmptyFilter;
  Filter.HasUserId := True;
  Filter.UserId := 1000;
  CheckQuery(Journal, 'user', Filter, Count div 2);
  Filter := EmptyFilter;
  Filter.UserName := 'ROOT';
  CheckQuery(Journal, 'user name', Filter, Count div 2);
  Filter := EmptyFilter;
  Filter.HasProcessId := True;
  Filter.ProcessId := 102;
  CheckQuery(Journal, 'process', Filter, Count div 5);
  Filter := EmptyFilter;
  Filter.Text := 'needle';
  CheckQuery(Journal, 'text', Filter, Count div 10);
  Filter := EmptyFilter;
  Filter.Text := 'record 4999 of';
  CheckQuery(Journal, 'a message', Filter, 1);
  Filter := EmptyFilter;
  Filter.HasBootNumber := True;
  Filter.BootNumber := 5;
  CheckQuery(Journal, 'boot', Filter, 1000);

  Matches := nil;
  MatchCount := 0;
  Filter := EmptyFilter;
  Filter.Text := 'record 4321 of';
  Journal.CollectMatches(PrepareFilter(Filter), Matches, MatchCount);
  Check('a match reads by its location', (MatchCount = 1) and Journal.ReadAt(Matches[0].Location, LogRecord) and
    SameRecords(LogRecord, SampleRecord(4321)));
  Journal.Free;

  Journal := TChannelJournal.Create(WorkDirectory + '/journal', ChannelSystem, 512 * 1024, 0);
  Check('it opens again with the same records', Journal.Open and (Journal.RecordCount = Count) and
    (Journal.HighestSequence = Highest) and (Journal.RepairedSegments = 0));
  OldRecord := SampleRecord(5000);
  Check('and goes on', Journal.Append(OldRecord, BaseTime) and (Journal.HighestSequence = 5001));

  { Retention: records a day old go with their segments, the newest
    segment stays. }
  Journal.SetLimits(512 * 1024, 1);
  Journal.EnforceLimits(BaseTime + 5000 * Second + 2 * NanosecondsPerDay);
  Check('retention leaves the newest segment', (Journal.SegmentCount = 1) and (Journal.HighestSequence = 5001));
  Journal.Clear(BaseTime);
  Check('a cleared channel has nothing', (Journal.RecordCount = 0) and (Journal.SegmentCount = 1));
  Check('and takes records again', Journal.Append(SampleRecord(7), BaseTime) and (Journal.RecordCount = 1));
  Journal.Free;

end;

procedure TestTornChannel;
var
  Journal: TChannelJournal;
  Directory: string;
  Search: TSearchRec;
  Newest: string;
  Index: LongInt;
begin
  Directory := WorkDirectory + '/torn';
  Journal := TChannelJournal.Create(Directory, ChannelApplication, 1024 * 1024, 0);
  Journal.Open;
  for Index := 0 to 9 do
    Journal.Append(SampleRecord(Index), BaseTime);
  Journal.Free;
  Newest := '';
  if FindFirst(Directory + '/Application/*.journal', faAnyFile, Search) = 0 then
  begin
    repeat
      if Search.Name > Newest then
        Newest := Search.Name;
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
  CutFile(Directory + '/Application/' + Newest, FileLength(Directory + '/Application/' + Newest) - 9);
  Journal := TChannelJournal.Create(Directory, ChannelApplication, 1024 * 1024, 0);
  Check('a channel opens past a torn record', Journal.Open and (Journal.RecordCount = 9) and
    (Journal.RepairedSegments = 1));
  Check('and keeps writing', Journal.Append(SampleRecord(9), BaseTime) and (Journal.RecordCount = 10));
  Journal.Free;
end;

{ --- Export -------------------------------------------------------------------- }

procedure TestExport;
var
  LogRecord: TLogRecord;
  Format: TLogExportFormat;
  Json: string;
begin
  LogRecord := NewLogRecord('sshd', 'login refused for "eve", twice', SeverityWarning);
  LogRecord.WallClockNanoseconds := Int64(1764792313) * 1000000000 + 120000000;
  LogRecord.ProcessId := 41;
  LogRecord.UserName := 'root';
  LogRecord.Channel := ChannelSecurity;
  LogRecord.EventId := 2;
  AddLogField(LogRecord, 'User', 'eve');
  CheckText('a time in UTC', FormatLogTime(LogRecord.WallClockNanoseconds, 0), '2025-12-03 20:05:13.120');
  CheckText('a time an hour east', FormatLogTime(LogRecord.WallClockNanoseconds, 3600), '2025-12-03 21:05:13.120');
  CheckText('a time before 1970', FormatLogTime(-1500000000, 0), '1969-12-31 23:59:58.500');
  CheckText('a line', FormatRecordLine(LogRecord, 0),
    '2025-12-03 20:05:13.120 warning  sshd[41] root: login refused for "eve", twice');
  Json := RecordToJson(LogRecord);
  Check('JSON has the parts', (Pos('"severity":"warning"', Json) > 0) and (Pos('"time":"2025-12-03T20:05:13.120Z"', Json) > 0)
    and (Pos('"message":"login refused for \"eve\", twice"', Json) > 0) and (Pos('"fields":{"User":"eve"}', Json) > 0)
    and (Pos('"channel":"Security"', Json) > 0));
  CheckText('CSV quotes what needs it', RecordToCsv(LogRecord, 0),
    '2025-12-03 20:05:13.120,warning,Security,sshd,2,41,,root,0,"login refused for ""eve"", twice",User=eve');
  Check('details list the fields', Pos('  User = eve', FormatRecordDetails(LogRecord, 0)) > 0);
  Check('formats are named', ParseExportFormat('JSON', Format) and (Format = ExportJson) and
    ParseExportFormat('csv', Format) and (Format = ExportCsv) and not ParseExportFormat('xml', Format));
  CheckText('a summary is the first line', MessageSummary('first' + #10 + 'second', 40), 'first ...');
end;

begin
  if ParamCount >= 1 then
    WorkDirectory := ParamStr(1)
  else
    WorkDirectory := 'build/tools/logging-test-work';
  RemoveTree(WorkDirectory);
  ForceDirectories(WorkDirectory);
  TestRecords;
  TestLevelMarkers;
  TestFilters;
  TestSegment;
  TestChannel;
  TestTornChannel;
  TestExport;
  RemoveTree(WorkDirectory);
  WriteLn('[logging] ', Checks - Failures, ' passed, ', Failures, ' failed');
  if Failures > 0 then
    Halt(1);
end.
