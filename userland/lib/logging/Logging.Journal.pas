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
  A channel's journal: its folder of segments (Logging.JournalSegment),
  the newest one written, the others only read.

  Size and age are kept in bounds a segment at a time: a segment is
  closed when it reaches SegmentLimit (an eighth of the channel's size,
  between 64 KiB and 8 MiB) and the next one started; then the oldest
  segments go while the channel takes more than its MaximumBytes, and
  any whose newest record is older than RetentionDays (0: kept as long
  as there is room). The newest segment never goes, so a channel always
  has its latest records.

  Records are found by their place: a segment's number and the record's
  index in it (TJournalLocation), which stays right until the segment
  goes. Queries walk the segments' indexes in memory (Logging.Filters'
  EntryMayMatch) and read a record only when the filter needs it.
}
unit Logging.Journal;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Sys.LogRecords,
  Logging.JournalFormat,
  Logging.JournalSegment,
  Logging.Filters;

type
  TJournalLocation = record
    SegmentNumber: LongWord;
    Index: LongWord;
  end;

  TJournalMatch = record
    Location: TJournalLocation;
    Entry: TJournalIndexEntry;
  end;
  TJournalMatches = array of TJournalMatch;

  TChannelJournal = class
  private
    FDirectory: string;
    FName: string;
    FMaximumBytes: Int64;
    FRetentionDays: LongWord;
    FSegments: TList;
    FRepairedSegments: LongInt;
    FSkippedFrames: LongInt;
    function GetSegment(Index: LongInt): TJournalSegment;
    function GetSegmentCount: LongInt;
    function ActiveSegment: TJournalSegment;
    function StartSegment(NowNanoseconds: Int64): Boolean;
    function SegmentLimit: Int64;
    procedure DropOldestSegment;
  public
    { The channel Name kept in BaseDirectory/Name. }
    constructor Create(const BaseDirectory, Name: string; MaximumBytes: Int64; RetentionDays: LongWord);
    destructor Destroy; override;
    { Opens the segments there are (making the folder if it is missing);
      False if the folder cannot be made or written. }
    function Open: Boolean;
    { Adds LogRecord (its sequence set by the caller), starting a new
      segment and dropping old ones as needed; False if it could not be
      written. }
    function Append(const LogRecord: TLogRecord; NowNanoseconds: Int64): Boolean;
    { Drops segments over the size or past the retention. }
    procedure EnforceLimits(NowNanoseconds: Int64);
    { Removes every record, leaving one new empty segment. }
    procedure Clear(NowNanoseconds: Int64);
    procedure Sync;
    procedure SetLimits(MaximumBytes: Int64; RetentionDays: LongWord);
    function RecordCount: QWord;
    function TotalBytes: Int64;
    function HighestSequence: QWord;
    function FindSegment(Number: LongWord): TJournalSegment;
    function ReadAt(const Location: TJournalLocation; out LogRecord: TLogRecord): Boolean;
    { Adds the records matching Prepared to Matches (MatchCount of them
      used), oldest first. }
    procedure CollectMatches(const Prepared: TPreparedFilter; var Matches: TJournalMatches; var MatchCount: LongInt);
    property Name: string read FName;
    property Directory: string read FDirectory;
    property MaximumBytes: Int64 read FMaximumBytes;
    property RetentionDays: LongWord read FRetentionDays;
    property SegmentCount: LongInt read GetSegmentCount;
    property Segments[Index: LongInt]: TJournalSegment read GetSegment;
    { Segments whose index had to be made again or that ended torn, and
      damaged frames passed over, when the journal was opened. }
    property RepairedSegments: LongInt read FRepairedSegments;
    property SkippedFrames: LongInt read FSkippedFrames;
  end;

const
  NanosecondsPerDay = Int64(86400) * 1000000000;
  MinimumSegmentBytes = 64 * 1024;
  MaximumSegmentBytes = 8 * 1024 * 1024;

implementation

constructor TChannelJournal.Create(const BaseDirectory, Name: string; MaximumBytes: Int64; RetentionDays: LongWord);
begin
  inherited Create;
  FDirectory := IncludeTrailingPathDelimiter(BaseDirectory) + Name;
  FName := Name;
  FMaximumBytes := MaximumBytes;
  FRetentionDays := RetentionDays;
  FSegments := TList.Create;
end;

destructor TChannelJournal.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to FSegments.Count - 1 do
    TJournalSegment(FSegments[Index]).Free;
  FSegments.Free;
  inherited Destroy;
end;

function TChannelJournal.GetSegment(Index: LongInt): TJournalSegment;
begin
  Result := TJournalSegment(FSegments[Index]);
end;

function TChannelJournal.GetSegmentCount: LongInt;
begin
  Result := FSegments.Count;
end;

function TChannelJournal.ActiveSegment: TJournalSegment;
begin
  if FSegments.Count = 0 then
    Exit(nil);
  Result := TJournalSegment(FSegments[FSegments.Count - 1]);
end;

function TChannelJournal.SegmentLimit: Int64;
begin
  Result := FMaximumBytes div 8;
  if Result < MinimumSegmentBytes then
    Result := MinimumSegmentBytes;
  if Result > MaximumSegmentBytes then
    Result := MaximumSegmentBytes;
end;

procedure TChannelJournal.SetLimits(MaximumBytes: Int64; RetentionDays: LongWord);
begin
  FMaximumBytes := MaximumBytes;
  FRetentionDays := RetentionDays;
end;

function CompareNumbers(First, Second: Pointer): LongInt;
begin
  if PtrUInt(First) < PtrUInt(Second) then
    Result := -1
  else if PtrUInt(First) > PtrUInt(Second) then
    Result := 1
  else
    Result := 0;
end;

function TChannelJournal.Open: Boolean;
var
  Search: TSearchRec;
  Numbers: TList;
  Number: LongWord;
  Index: LongInt;
  Segment: TJournalSegment;
begin
  if not DirectoryExists(FDirectory) and not ForceDirectories(FDirectory) then
    Exit(False);
  Numbers := TList.Create;
  try
    if FindFirst(IncludeTrailingPathDelimiter(FDirectory) + '*' + JournalSegmentExtension, faAnyFile, Search) = 0 then
    begin
      repeat
        if ParseSegmentFileName(Search.Name, Number) then
          Numbers.Add(Pointer(PtrUInt(Number)));
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    Numbers.Sort(@CompareNumbers);
    for Index := 0 to Numbers.Count - 1 do
    begin
      Segment := TJournalSegment.OpenExisting(FDirectory, LongWord(PtrUInt(Numbers[Index])),
        Index = Numbers.Count - 1);
      if Segment = nil then
        Continue;
      if Segment.Repaired then
        Inc(FRepairedSegments);
      Inc(FSkippedFrames, Segment.SkippedFrames);
      FSegments.Add(Segment);
    end;
  finally
    Numbers.Free;
  end;
  { The newest segment could not be opened for writing: start another. }
  if (ActiveSegment = nil) or not ActiveSegment.Writable then
    Result := StartSegment(0)
  else
    Result := True;
end;

function TChannelJournal.StartSegment(NowNanoseconds: Int64): Boolean;
var
  Number: LongWord;
  Segment: TJournalSegment;
begin
  Number := 1;
  if ActiveSegment <> nil then
    Number := ActiveSegment.Number + 1;
  Segment := TJournalSegment.CreateNew(FDirectory, Number, FName, NowNanoseconds);
  if Segment = nil then
    Exit(False);
  FSegments.Add(Segment);
  Result := True;
end;

procedure TChannelJournal.DropOldestSegment;
var
  Segment: TJournalSegment;
begin
  Segment := TJournalSegment(FSegments[0]);
  FSegments.Delete(0);
  Segment.DeleteFiles;
  Segment.Free;
end;

procedure TChannelJournal.EnforceLimits(NowNanoseconds: Int64);
var
  Oldest: TJournalSegment;
  Newest: Int64;
begin
  while (FSegments.Count > 1) and (TotalBytes > FMaximumBytes) do
    DropOldestSegment;
  if (FRetentionDays = 0) or (NowNanoseconds = 0) then
    Exit;
  while FSegments.Count > 1 do
  begin
    Oldest := TJournalSegment(FSegments[0]);
    if Oldest.Count > 0 then
      Newest := Oldest.Entries[Oldest.Count - 1].WallClockNanoseconds
    else
      Newest := Oldest.CreatedNanoseconds;
    if NowNanoseconds - Newest <= Int64(FRetentionDays) * NanosecondsPerDay then
      Break;
    DropOldestSegment;
  end;
end;

function TChannelJournal.Append(const LogRecord: TLogRecord; NowNanoseconds: Int64): Boolean;
begin
  if (ActiveSegment = nil) or (ActiveSegment.Count > 0) and (ActiveSegment.ByteSize >= SegmentLimit) then
  begin
    if ActiveSegment <> nil then
      ActiveSegment.Sync;
    if not StartSegment(NowNanoseconds) then
      Exit(False);
    EnforceLimits(NowNanoseconds);
  end;
  Result := ActiveSegment.Append(LogRecord);
end;

procedure TChannelJournal.Clear(NowNanoseconds: Int64);
var
  Next: LongWord;
begin
  Next := 1;
  if ActiveSegment <> nil then
    Next := ActiveSegment.Number + 1;
  while FSegments.Count > 0 do
    DropOldestSegment;
  { The numbers go on, so a reader's old locations find nothing rather
    than other records. }
  FSegments.Add(TJournalSegment.CreateNew(FDirectory, Next, FName, NowNanoseconds));
  if FSegments[0] = nil then
    FSegments.Delete(0);
end;

procedure TChannelJournal.Sync;
begin
  if ActiveSegment <> nil then
    ActiveSegment.Sync;
end;

function TChannelJournal.RecordCount: QWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to FSegments.Count - 1 do
    Inc(Result, TJournalSegment(FSegments[Index]).Count);
end;

function TChannelJournal.TotalBytes: Int64;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to FSegments.Count - 1 do
    Inc(Result, TJournalSegment(FSegments[Index]).ByteSize);
end;

function TChannelJournal.HighestSequence: QWord;
var
  Index: LongInt;
  Segment: TJournalSegment;
begin
  Result := 0;
  for Index := FSegments.Count - 1 downto 0 do
  begin
    Segment := TJournalSegment(FSegments[Index]);
    if Segment.Count > 0 then
      Exit(Segment.Entries[Segment.Count - 1].Sequence);
  end;
end;

function TChannelJournal.FindSegment(Number: LongWord): TJournalSegment;
var
  Index: LongInt;
begin
  for Index := 0 to FSegments.Count - 1 do
    if TJournalSegment(FSegments[Index]).Number = Number then
      Exit(TJournalSegment(FSegments[Index]));
  Result := nil;
end;

function TChannelJournal.ReadAt(const Location: TJournalLocation; out LogRecord: TLogRecord): Boolean;
var
  Segment: TJournalSegment;
begin
  Segment := FindSegment(Location.SegmentNumber);
  if Segment = nil then
  begin
    LogRecord := Default(TLogRecord);
    Exit(False);
  end;
  Result := Segment.ReadRecord(Location.Index, LogRecord);
end;

procedure TChannelJournal.CollectMatches(const Prepared: TPreparedFilter; var Matches: TJournalMatches;
  var MatchCount: LongInt);
var
  SegmentIndex: LongInt;
  Segment: TJournalSegment;
  First: LongInt;
  Index: LongInt;
  Entry: TJournalIndexEntry;
  NeedsRecord: Boolean;
  LogRecord: TLogRecord;
begin
  NeedsRecord := FilterNeedsRecord(Prepared);
  for SegmentIndex := 0 to FSegments.Count - 1 do
  begin
    Segment := TJournalSegment(FSegments[SegmentIndex]);
    if Segment.Count = 0 then
      Continue;
    { Segments wholly outside the time range are passed by. }
    if (Prepared.Filter.UntilNanoseconds <> 0) and
       (Segment.Entries[0].WallClockNanoseconds > Prepared.Filter.UntilNanoseconds) then
      Continue;
    if (Prepared.Filter.SinceNanoseconds <> 0) and
       (Segment.Entries[Segment.Count - 1].WallClockNanoseconds < Prepared.Filter.SinceNanoseconds) then
      Continue;
    First := 0;
    if Prepared.Filter.SinceNanoseconds <> 0 then
      First := Segment.FirstAtOrAfter(Prepared.Filter.SinceNanoseconds);
    for Index := First to Segment.Count - 1 do
    begin
      Entry := Segment.Entries[Index];
      if not EntryMayMatch(Prepared, Entry) then
        Continue;
      if NeedsRecord then
        if not Segment.ReadRecord(Index, LogRecord) or not RecordMatches(Prepared, LogRecord) then
          Continue;
      if MatchCount >= Length(Matches) then
        SetLength(Matches, MatchCount * 2 + 256);
      Matches[MatchCount].Location.SegmentNumber := Segment.Number;
      Matches[MatchCount].Location.Index := Index;
      Matches[MatchCount].Entry := Entry;
      Inc(MatchCount);
    end;
  end;
end;

end.
