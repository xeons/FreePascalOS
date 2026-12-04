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
  The channels the service keeps, each a journal (liblogging's
  Logging.Journal) in a folder of the journal directory
  (/var/log/journal/NAME), and what goes with them:

    - the sequence numbers, one more for each record kept, across the
      channels (the highest kept is found when the journals open);
    - the boot: its number and when it started, and how far the
      kernel's log has been read in it, in the file "state" there
      (a line "BootNumber BootStartNanoseconds KernelSequence"); a
      start time more than a few seconds from the remembered one is a
      new boot;
    - writing out: the journals are synced a second after a record
      came, a tenth of a second after an error or worse (records that
      come together share the sync);
    - keeping within the limits: each channel's size and retention,
      looked at as segments fill and once an hour.

  When the journal directory cannot be written (a read-only disk) the
  journals live on the memory volume (/tmp/.log-journal) instead and
  every channel says it is volatile: kept until the machine stops.
}
unit LogService.Store;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Sys.LogRecords,
  Logging.Journal,
  LogService.Settings;

type
  TLogStore = class
  private
    FDirectory: string;
    FVolatile: Boolean;
    FChannels: TList;
    FSettings: TLogServiceSettings;
    FNextSequence: QWord;
    FBootNumber: LongWord;
    FBootStartNanoseconds: Int64;
    FKernelSequence: LongWord;
    FSyncDue: QWord;
    FLimitsDue: QWord;
    function OpenChannel(const Name: string): TChannelJournal;
    function GetChannel(Index: LongInt): TChannelJournal;
    function GetChannelCount: LongInt;
    procedure ReadState;
  public
    constructor Create(const Directory: string; Settings: TLogServiceSettings);
    destructor Destroy; override;
    { Opens the channels (falling back to the memory volume); the
      problems met, for the service's log. }
    function Open(out Problems: TStringArray): Boolean;
    { The channel Name, opened (and made) if it is a custom one not yet
      kept; nil if it cannot be. }
    function Channel(const Name: string): TChannelJournal;
    function FindChannel(const Name: string): TChannelJournal;
    { Keeps LogRecord in its channel, giving it its sequence and boot;
      False if it could not be written. }
    function Append(var LogRecord: TLogRecord): Boolean;
    procedure ClearChannel(const Name: string);
    procedure ApplyLimits(const Name: string);
    { Syncs and checks limits when due; the milliseconds until the next
      thing is due. }
    function Maintain(NowMilliseconds: QWord): Int64;
    procedure SyncAll;
    procedure SaveState;
    procedure SetKernelSequence(Sequence: LongWord);
    property ChannelCount: LongInt read GetChannelCount;
    property Channels[Index: LongInt]: TChannelJournal read GetChannel;
    property Volatile: Boolean read FVolatile;
    property BootNumber: LongWord read FBootNumber;
    property BootStartNanoseconds: Int64 read FBootStartNanoseconds;
    property KernelSequence: LongWord read FKernelSequence;
    property Directory: string read FDirectory;
  end;

const
  DefaultJournalDirectory = '/var/log/journal';
  VolatileJournalDirectory = '/tmp/.log-journal';

implementation

uses
  Abi.SystemCalls,
  Sys.Files,
  Sys.Time;

const
  StateFileName = 'state';
  SyncDelayMilliseconds = 1000;
  UrgentSyncDelayMilliseconds = 100;
  LimitsPeriodMilliseconds = 3600 * 1000;
  NewBootSlackNanoseconds = Int64(5) * 1000000000;

constructor TLogStore.Create(const Directory: string; Settings: TLogServiceSettings);
begin
  inherited Create;
  FDirectory := Directory;
  FSettings := Settings;
  FChannels := TList.Create;
  FNextSequence := 1;
end;

destructor TLogStore.Destroy;
var
  Index: LongInt;
begin
  SyncAll;
  for Index := 0 to FChannels.Count - 1 do
    TChannelJournal(FChannels[Index]).Free;
  FChannels.Free;
  inherited Destroy;
end;

function TLogStore.GetChannel(Index: LongInt): TChannelJournal;
begin
  Result := TChannelJournal(FChannels[Index]);
end;

function TLogStore.GetChannelCount: LongInt;
begin
  Result := FChannels.Count;
end;

{ Makes Path and its parents, root's alone. }
function PrepareDirectory(const Path: string): Boolean;
var
  Index: LongInt;
  Probe: string;
  Handle: THandle;
begin
  for Index := 2 to Length(Path) do
    if Path[Index] = '/' then
      CreateDirectory(PChar(Copy(Path, 1, Index - 1)));
  CreateDirectory(PChar(Path));
  ChangeMode(PChar(Path), &700);
  Probe := IncludeTrailingPathDelimiter(Path) + '.probe';
  Handle := FileCreate(Probe);
  Result := Int64(Handle) >= 0;
  if Result then
  begin
    FileClose(Handle);
    DeleteFile(Probe);
  end;
end;

function TLogStore.OpenChannel(const Name: string): TChannelJournal;
var
  Limits: TChannelLimits;
begin
  Limits := FSettings.ChannelLimits(Name);
  Result := TChannelJournal.Create(FDirectory, Name, Limits.MaximumBytes, Limits.RetentionDays);
  if not Result.Open then
  begin
    FreeAndNil(Result);
    Exit;
  end;
  FChannels.Add(Result);
  if Result.HighestSequence >= FNextSequence then
    FNextSequence := Result.HighestSequence + 1;
end;

function TLogStore.Open(out Problems: TStringArray): Boolean;
var
  Index: LongInt;
  Custom: TStringArray;
  Journal: TChannelJournal;

  procedure Note(const Text: string);
  begin
    SetLength(Problems, Length(Problems) + 1);
    Problems[High(Problems)] := Text;
  end;

begin
  Problems := nil;
  if not PrepareDirectory(FDirectory) then
  begin
    Note(FDirectory + ' cannot be written: the log is kept in memory until the machine stops');
    FDirectory := VolatileJournalDirectory;
    FVolatile := True;
    if not PrepareDirectory(FDirectory) then
    begin
      Note(FDirectory + ' cannot be written either');
      Exit(False);
    end;
  end;
  for Index := 0 to High(BuiltInChannels) do
  begin
    Journal := OpenChannel(BuiltInChannels[Index]);
    if Journal = nil then
      Note('the channel ' + BuiltInChannels[Index] + ' cannot be opened')
    else if (Journal.RepairedSegments > 0) or (Journal.SkippedFrames > 0) then
      Note(Format('the channel %s was not closed cleanly: %d segment(s) repaired, %d damaged record(s) passed over',
        [Journal.Name, Journal.RepairedSegments, Journal.SkippedFrames]));
  end;
  Custom := FSettings.CustomChannels;
  for Index := 0 to High(Custom) do
    if OpenChannel(Custom[Index]) = nil then
      Note('the channel ' + Custom[Index] + ' cannot be opened');
  ReadState;
  Result := FChannels.Count > 0;
end;

function TLogStore.FindChannel(const Name: string): TChannelJournal;
var
  Index: LongInt;
begin
  for Index := 0 to FChannels.Count - 1 do
    if SameText(TChannelJournal(FChannels[Index]).Name, Name) then
      Exit(TChannelJournal(FChannels[Index]));
  Result := nil;
end;

function TLogStore.Channel(const Name: string): TChannelJournal;
begin
  Result := FindChannel(Name);
  if (Result = nil) and IsValidLogName(Name) then
    Result := OpenChannel(Name);
end;

function TLogStore.Append(var LogRecord: TLogRecord): Boolean;
var
  Journal: TChannelJournal;
  Now: QWord;
begin
  Journal := Channel(LogRecord.Channel);
  if Journal = nil then
  begin
    LogRecord.Channel := ChannelApplication;
    Journal := FindChannel(ChannelApplication);
    if Journal = nil then
      Exit(False);
  end;
  LogRecord.Channel := Journal.Name;
  LogRecord.Sequence := FNextSequence;
  LogRecord.BootNumber := FBootNumber;
  Result := Journal.Append(LogRecord, WallClockNanoseconds);
  if not Result then
    Exit;
  Inc(FNextSequence);
  Now := UptimeMilliseconds;
  { Synced soon, an error or worse sooner; many records at once share
    one sync (each would wait for the disk). }
  if LogRecord.Severity >= SeverityError then
  begin
    if (FSyncDue = 0) or (FSyncDue > Now + UrgentSyncDelayMilliseconds) then
      FSyncDue := Now + UrgentSyncDelayMilliseconds;
  end
  else if FSyncDue = 0 then
    FSyncDue := Now + SyncDelayMilliseconds;
end;

procedure TLogStore.ClearChannel(const Name: string);
var
  Journal: TChannelJournal;
begin
  Journal := FindChannel(Name);
  if Journal <> nil then
  begin
    Journal.Clear(WallClockNanoseconds);
    Journal.Sync;
  end;
end;

procedure TLogStore.ApplyLimits(const Name: string);
var
  Journal: TChannelJournal;
  Limits: TChannelLimits;
begin
  Journal := FindChannel(Name);
  if Journal = nil then
    Exit;
  Limits := FSettings.ChannelLimits(Name);
  Journal.SetLimits(Limits.MaximumBytes, Limits.RetentionDays);
  Journal.EnforceLimits(WallClockNanoseconds);
end;

procedure TLogStore.SyncAll;
var
  Index: LongInt;
begin
  for Index := 0 to FChannels.Count - 1 do
    TChannelJournal(FChannels[Index]).Sync;
  FSyncDue := 0;
end;

function TLogStore.Maintain(NowMilliseconds: QWord): Int64;
var
  Index: LongInt;
begin
  if (FSyncDue <> 0) and (NowMilliseconds >= FSyncDue) then
    SyncAll;
  if FLimitsDue = 0 then
    FLimitsDue := NowMilliseconds + LimitsPeriodMilliseconds
  else if NowMilliseconds >= FLimitsDue then
  begin
    for Index := 0 to FChannels.Count - 1 do
      TChannelJournal(FChannels[Index]).EnforceLimits(WallClockNanoseconds);
    FLimitsDue := NowMilliseconds + LimitsPeriodMilliseconds;
  end;
  Result := FLimitsDue - NowMilliseconds;
  if (FSyncDue <> 0) and (Int64(FSyncDue - NowMilliseconds) < Result) then
    Result := FSyncDue - NowMilliseconds;
  if Result < 0 then
    Result := 0;
end;

{ --- The boot ------------------------------------------------------------------ }

procedure TLogStore.ReadState;
var
  Lines: TStringList;
  Parts: TStringArray;
  StoredNumber: LongInt;
  StoredStart: Int64;
  StoredSequence: Int64;
  NowStart: Int64;
begin
  NowStart := WallClockNanoseconds - Int64(MonotonicNanoseconds);
  FBootStartNanoseconds := NowStart;
  FBootNumber := 1;
  FKernelSequence := 0;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(IncludeTrailingPathDelimiter(FDirectory) + StateFileName);
    except
      Lines.Clear;
    end;
    if Lines.Count > 0 then
    begin
      Parts := Lines[0].Split([' ']);
      if (Length(Parts) >= 3) and TryStrToInt(Parts[0], StoredNumber) and TryStrToInt64(Parts[1], StoredStart) and
         TryStrToInt64(Parts[2], StoredSequence) then
      begin
        if Abs(StoredStart - NowStart) <= NewBootSlackNanoseconds then
        begin
          { The same boot: the service started again. }
          FBootNumber := StoredNumber;
          FBootStartNanoseconds := StoredStart;
          FKernelSequence := StoredSequence;
        end
        else
          FBootNumber := StoredNumber + 1;
      end;
    end;
  finally
    Lines.Free;
  end;
  SaveState;
end;

procedure TLogStore.SaveState;
var
  Lines: TStringList;
  Path: string;
begin
  Path := IncludeTrailingPathDelimiter(FDirectory) + StateFileName;
  Lines := TStringList.Create;
  try
    Lines.Add(Format('%d %d %d', [FBootNumber, FBootStartNanoseconds, FKernelSequence]));
    try
      Lines.SaveToFile(Path + '.new');
      DeleteFile(Path);
      RenameFile(Path + '.new', Path);
    except
      { Kept in memory: the next start counts a new boot at worst. }
    end;
  finally
    Lines.Free;
  end;
end;

procedure TLogStore.SetKernelSequence(Sequence: LongWord);
begin
  FKernelSequence := Sequence;
end;

end.
