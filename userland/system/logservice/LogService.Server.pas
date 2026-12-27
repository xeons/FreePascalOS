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
  The service's port ("log", Sys.LogProtocol) and its one loop, which
  waits on the port, every connection, the program's notifications and
  the next thing due:

    - a new connection is accepted and what it sent is read at once
      (a writer connects, sends its records and goes, Sys.Logging);
    - each request is answered as it comes (LogService.Queries keeps a
      reader's query; LogService.Intake makes a writer's records what
      is kept);
    - the kernel's log is read twice a second (LogService.KernelFeed);
    - followers get the new records they may read, in one message each
      turn of the loop;
    - the journals are synced and kept to their limits when due
      (LogService.Store);
    - a request to end (the service stopped, a shutdown) syncs
      everything and ends the loop.

  The service's own events go straight into the store as records of
  source "log": its start, a channel cleared and by whom (Security),
  and refusals (a user asking to read Security, to clear a channel or
  change its limits: Security, warning).
}
unit LogService.Server;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Sys.LogRecords,
  Sys.LogProtocol,
  Logging.Filters,
  LogService.Callers,
  LogService.Settings,
  LogService.Store,
  LogService.Queries,
  Sys.CrashReports,
  LogService.CrashReports;

type
  TLogConnection = class
  public
    Channel: Int64;
    Caller: TLogCaller;
    Known: Boolean;
    Following: Boolean;
    Follow: TPreparedFilter;
    Outgoing: array of TBytes;
    Query: TQueryResult;
    destructor Destroy; override;
  end;

  TLogServer = class
  private
    FPort: Int64;
    FStore: TLogStore;
    FSettings: TLogServiceSettings;
    FConnections: TList;
    FBuffer: TBytes;
    FReadsKernel: Boolean;
    FKernelDue: QWord;
    FStopping: Boolean;
    FSeenSources: TStringList;
    FSelf: TLogCaller;
    FTakingWaiting: Boolean;
    FCrashKeeper: TCrashKeeper;
    procedure AcceptWaiting;
    procedure TakeWaitingRecords(Asking: TLogConnection);
    procedure SweepConnections;
    procedure MakeRoom;
    procedure Drop(Connection: TLogConnection);
    function Serve(Connection: TLogConnection): Boolean;
    procedure Handle(Connection: TLogConnection; Data: PByte; Count: LongWord);
    procedure Answer(Connection: TLogConnection; Status: LongInt; Count, Flags: LongWord; const Payload: TBytes);
    procedure Submit(Connection: TLogConnection; Data: PByte; Count: LongWord; RecordCount: LongWord);
    procedure Query(Connection: TLogConnection; Data: PByte; Count: LongWord);
    procedure Fetch(Connection: TLogConnection; Data: PByte; Count: LongWord);
    procedure StartFollowing(Connection: TLogConnection; Data: PByte; Count: LongWord);
    procedure ListChannels(Connection: TLogConnection);
    procedure ListSources(Connection: TLogConnection);
    procedure Clear(Connection: TLogConnection; Data: PByte; Count: LongWord);
    procedure SetChannel(Connection: TLogConnection; Data: PByte; Count: LongWord);
    procedure RegisterSource(Connection: TLogConnection; Data: PByte; Count: LongWord);
    procedure SetSourceDebug(Connection: TLogConnection; Data: PByte; Count: LongWord);
    procedure Keep(var LogRecord: TLogRecord);
    procedure KeepKernelRecord(var LogRecord: TLogRecord);
    procedure KeepSpooledRecord(const Writer: TLogCaller; var LogRecord: TLogRecord);
    procedure Refused(const Caller: TLogCaller; const What: string);
    procedure SendToFollowers;
    procedure ReadKernel;
    procedure KeptCrash(Report: TCrashReport; const Path: string);
    procedure ActOnNotifications;
    function NextTimeout: Int64;
  public
    constructor Create(Store: TLogStore; Settings: TLogServiceSettings; ReadsKernel: Boolean);
    destructor Destroy; override;
    function OpenPort(const Name: string): Boolean;
    { Takes the spooled records (before serving). }
    procedure TakeSpool(const Directory: string);
    { A record of the service's own. }
    procedure Say(Severity: TLogSeverity; const Channel: string; EventId: LongWord; const Message: string;
      const Fields: array of string);
    procedure Run;
  end;

const
  LogSource = 'log';
  { The service's own event ids. }
  LogEventStarted = 1;
  LogEventChannelCleared = 2;
  LogEventAccessRefused = 3;
  LogEventLimitsChanged = 4;
  LogEventSourceRegistered = 5;
  LogEventStopped = 6;
  { A program crashed: its crash record was kept (LogService.CrashReports). }
  LogEventProgramCrashed = 7;

implementation

uses
  LogService.UserLogMirror,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.LogEncoding,
  Sys.Notifications,
  Sys.Objects,
  Sys.Processes,
  Sys.Time,
  Logging.Journal,
  LogService.Intake,
  LogService.KernelFeed,
  LogService.Spool;

const
  HeaderBytes = SizeOf(TLogMessageHeader);
  MaximumConnections = MaximumWaitHandles - 2;
  KernelPeriodMilliseconds = 500;
  FollowerQueueLimit = 2000;
  { Sources named by records, offered to readers (Sources). }
  SeenSourceLimit = 1000;

destructor TLogConnection.Destroy;
begin
  if Channel >= 0 then
    CloseHandle(Channel);
  Query.Free;
  inherited Destroy;
end;

constructor TLogServer.Create(Store: TLogStore; Settings: TLogServiceSettings; ReadsKernel: Boolean);
begin
  inherited Create;
  FStore := Store;
  FSettings := Settings;
  FReadsKernel := ReadsKernel;
  FPort := -1;
  FConnections := TList.Create;
  SetLength(FBuffer, LogMessageCapacity);
  FSeenSources := TStringList.Create;
  FSeenSources.Sorted := True;
  FSeenSources.Duplicates := dupIgnore;
  FSeenSources.CaseSensitive := False;
  FSelf := Default(TLogCaller);
  FSelf.ProcessId := QWord(CurrentProcessId);
  FSelf.Executable := 'logservice';
  FSelf.UserName := UserNameOf(0);
  FSelf.Privileged := True;
  { The system's own service keeps the crash reports. }
  if FReadsKernel then
    FCrashKeeper := TCrashKeeper.Create(DefaultCrashDirectory);
end;

destructor TLogServer.Destroy;
begin
  while FConnections.Count > 0 do
    Drop(TLogConnection(FConnections[0]));
  FConnections.Free;
  FSeenSources.Free;
  FCrashKeeper.Free;
  if FPort >= 0 then
    CloseHandle(FPort);
  inherited Destroy;
end;

function TLogServer.OpenPort(const Name: string): Boolean;
begin
  FPort := CreatePort(PChar(Name));
  Result := FPort >= 0;
end;

{ --- Keeping records --------------------------------------------------------- }

procedure TLogServer.Keep(var LogRecord: TLogRecord);
var
  Index: LongInt;
  Connection: TLogConnection;
  Bytes: TBytes;
begin
  if not FStore.Append(LogRecord) then
    Exit;
  MirrorRecord(LogRecord);
  if FSeenSources.Count < SeenSourceLimit then
    FSeenSources.Add(LogRecord.Source);
  Bytes := nil;
  for Index := 0 to FConnections.Count - 1 do
  begin
    Connection := TLogConnection(FConnections[Index]);
    if not Connection.Following then
      Continue;
    if not FilterWantsChannel(Connection.Follow.Filter, LogRecord.Channel) or
       not RecordMatches(Connection.Follow, LogRecord) or not MayRead(Connection.Caller, LogRecord) then
      Continue;
    if Bytes = nil then
      Bytes := EncodeLogRecord(LogRecord);
    if Length(Connection.Outgoing) >= FollowerQueueLimit then
      Continue;
    SetLength(Connection.Outgoing, Length(Connection.Outgoing) + 1);
    Connection.Outgoing[High(Connection.Outgoing)] := Bytes;
  end;
end;

procedure TLogServer.Say(Severity: TLogSeverity; const Channel: string; EventId: LongWord; const Message: string;
  const Fields: array of string);
var
  LogRecord: TLogRecord;
  Index: LongInt;
begin
  LogRecord := NewLogRecord(LogSource, Message, Severity);
  LogRecord.Channel := Channel;
  LogRecord.EventId := EventId;
  LogRecord.Flags := LogRecordFlagAttested;
  LogRecord.ProcessId := FSelf.ProcessId;
  LogRecord.Executable := FSelf.Executable;
  LogRecord.UserName := FSelf.UserName;
  LogRecord.WallClockNanoseconds := WallClockNanoseconds;
  LogRecord.MonotonicNanoseconds := MonotonicNanoseconds;
  Index := 0;
  while Index + 1 <= High(Fields) do
  begin
    AddLogField(LogRecord, Fields[Index], Fields[Index + 1]);
    Inc(Index, 2);
  end;
  Keep(LogRecord);
end;

procedure TLogServer.KeepKernelRecord(var LogRecord: TLogRecord);
begin
  Keep(LogRecord);
end;

procedure TLogServer.KeepSpooledRecord(const Writer: TLogCaller; var LogRecord: TLogRecord);
var
  Forwarder: TLogCaller;
begin
  { Written by root (the folder is root's alone) for itself: its
    identity as the file gives it. }
  LogRecord.Flags := LogRecord.Flags or LogRecordFlagForwarded;
  LogRecord.ProcessId := Writer.ProcessId;
  LogRecord.UserId := Writer.UserId;
  LogRecord.UserName := Writer.UserName;
  LogRecord.Executable := Writer.Executable;
  Forwarder := FSelf;
  Forwarder.Executable := 'spool';
  if TakeRecord(Forwarder, FSettings, LogRecord) then
    Keep(LogRecord);
end;

procedure TLogServer.TakeSpool(const Directory: string);
var
  Count: LongInt;
begin
  PrepareSpoolDirectory(Directory);
  Count := TakeSpooledRecords(Directory, @KeepSpooledRecord);
  if Count > 0 then
    Say(SeverityInfo, ChannelSystem, LogEventStarted, Format('%d records written while the service did not run ' +
      'were taken from the spool', [Count]), ['Count', IntToStr(Count)]);
end;

procedure TLogServer.Refused(const Caller: TLogCaller; const What: string);
begin
  Say(SeverityWarning, ChannelSecurity, LogEventAccessRefused, Format('%s was refused to %s (process %d, %s)',
    [What, Caller.UserName, Caller.ProcessId, Caller.Executable]),
    ['User', Caller.UserName, 'ProcessId', IntToStr(Caller.ProcessId), 'Executable', Caller.Executable]);
end;

procedure TLogServer.ReadKernel;
var
  Sequence: LongWord;
begin
  Sequence := FStore.KernelSequence;
  if ReadKernelLog(Sequence, FStore.BootStartNanoseconds, @KeepKernelRecord) > 0 then
  begin
    FStore.SetKernelSequence(Sequence);
    FStore.SaveState;
  end;
  if FCrashKeeper <> nil then
    FCrashKeeper.Take(@KeptCrash);
end;

procedure TLogServer.KeptCrash(Report: TCrashReport; const Path: string);
var
  Severity: TLogSeverity;
begin
  Severity := SeverityError;
  if Report.Kind = CrashKindNotResponding then
    Severity := SeverityWarning;
  Say(Severity, ChannelSystem, LogEventProgramCrashed, Format('%s (%d) stopped working: %s', [Report.ProgramName,
    Report.ProcessId, ReasonText(Report)]), ['Program', Report.ProgramPath, 'ProcessId', IntToStr(Report.ProcessId),
    'Kind', Report.Kind, 'Report', Path]);
end;

{ --- Connections ---------------------------------------------------------------- }

procedure TLogServer.AcceptWaiting;
var
  Channel: Int64;
  Connection: TLogConnection;
begin
  repeat
    Channel := AcceptConnection(FPort);
    if Channel < 0 then
      Exit;
    Connection := TLogConnection.Create;
    Connection.Channel := Channel;
    Connection.Known := DescribeCaller(Channel, Connection.Caller);
    FConnections.Add(Connection);
    { A writer's records are usually there already, and it gone. }
    if not Serve(Connection) then
      Drop(Connection)
    else if FConnections.Count > MaximumConnections then
      MakeRoom;
  until False;
end;

{ Serves every connection something waits on (a writer's records, a
  reader's request, the end of one whose other end went), dropping
  those that are over: the loop hears one handle a turn, and a burst of
  writers would otherwise leave their finished connections behind. }
procedure TLogServer.SweepConnections;
var
  Index: LongInt;
  Connection: TLogConnection;
begin
  Index := FConnections.Count - 1;
  while Index >= 0 do
  begin
    if Index < FConnections.Count then
    begin
      Connection := TLogConnection(FConnections[Index]);
      if WaitForHandle(Connection.Channel, 0) = ErrorNone then
        if not Serve(Connection) then
          Drop(Connection);
    end;
    Dec(Index);
  end;
end;

{ No room to wait on every connection: the finished ones go first; then
  the oldest that is quiet (no query, not following: a writer that has
  not sent yet, whose writer sends again later), then the oldest that
  does not follow (its reader's client connects again). }
procedure TLogServer.MakeRoom;
var
  Index: LongInt;
  Connection: TLogConnection;
begin
  SweepConnections;
  if FConnections.Count <= MaximumConnections then
    Exit;
  for Index := 0 to FConnections.Count - 1 do
  begin
    Connection := TLogConnection(FConnections[Index]);
    if not Connection.Following and (Connection.Query = nil) then
    begin
      Drop(Connection);
      Exit;
    end;
  end;
  for Index := 0 to FConnections.Count - 1 do
  begin
    Connection := TLogConnection(FConnections[Index]);
    if not Connection.Following then
    begin
      Drop(Connection);
      Exit;
    end;
  end;
  Drop(TLogConnection(FConnections[FConnections.Count - 1]));
end;

procedure TLogServer.Drop(Connection: TLogConnection);
begin
  FConnections.Remove(Connection);
  Connection.Free;
end;

{ Reads and handles every message waiting; False when the connection is
  over (the other end gone). }
function TLogServer.Serve(Connection: TLogConnection): Boolean;
var
  Length: QWord;
  NoHandles: array[0..0] of Int64;
  HandleCount: QWord;
  Error: LongInt;
begin
  repeat
    Error := ReceiveMessage(Connection.Channel, @FBuffer[0], System.Length(FBuffer), Length, NoHandles, HandleCount);
    if Error = ErrorWouldBlock then
      Exit(True);
    if Error <> ErrorNone then
      Exit(False);
    if not Connection.Known then
      Exit(False);
    Handle(Connection, @FBuffer[0], Length);
  until False;
end;

procedure TLogServer.Answer(Connection: TLogConnection; Status: LongInt; Count, Flags: LongWord; const Payload: TBytes);
var
  Message: TBytes;
  Header: TLogMessageHeader;
begin
  Header.Code := LogMessageReply;
  Header.Status := Status;
  Header.Count := Count;
  Header.Flags := Flags;
  Message := nil;
  SetLength(Message, HeaderBytes + Length(Payload));
  Move(Header, Message[0], HeaderBytes);
  if Length(Payload) > 0 then
    Move(Payload[0], Message[HeaderBytes], Length(Payload));
  SendMessage(Connection.Channel, @Message[0], Length(Message), []);
end;

procedure TLogServer.Handle(Connection: TLogConnection; Data: PByte; Count: LongWord);
var
  Header: TLogMessageHeader;
  Payload: PByte;
  PayloadCount: LongWord;
begin
  if Count < HeaderBytes then
    Exit;
  Move(Data^, Header, HeaderBytes);
  Payload := Data + HeaderBytes;
  PayloadCount := Count - HeaderBytes;
  case Header.Code of
    LogRequestSubmit: Submit(Connection, Payload, PayloadCount, Header.Count);
    LogRequestQuery: Query(Connection, Payload, PayloadCount);
    LogRequestFetch: Fetch(Connection, Payload, PayloadCount);
    LogRequestFollow: StartFollowing(Connection, Payload, PayloadCount);
    LogRequestChannels: ListChannels(Connection);
    LogRequestSources: ListSources(Connection);
    LogRequestClear: Clear(Connection, Payload, PayloadCount);
    LogRequestSetChannel: SetChannel(Connection, Payload, PayloadCount);
    LogRequestRegisterSource: RegisterSource(Connection, Payload, PayloadCount);
    LogRequestSetSourceDebug: SetSourceDebug(Connection, Payload, PayloadCount);
  else
    Answer(Connection, ErrorInvalidArgument, 0, 0, nil);
  end;
end;

{ --- Writing --------------------------------------------------------------------- }

procedure TLogServer.Submit(Connection: TLogConnection; Data: PByte; Count: LongWord; RecordCount: LongWord);
var
  Position: LongWord;
  RecordLength: LongWord;
  Index: LongWord;
  LogRecord: TLogRecord;
begin
  Position := 0;
  for Index := 1 to RecordCount do
  begin
    if Position + 4 > Count then
      Break;
    Move(Data[Position], RecordLength, 4);
    Inc(Position, 4);
    if RecordLength > Count - Position then
      Break;
    if DecodeLogRecord(@Data[Position], RecordLength, LogRecord) then
      if TakeRecord(Connection.Caller, FSettings, LogRecord) then
        Keep(LogRecord);
    Inc(Position, RecordLength);
  end;
end;

{ --- Reading --------------------------------------------------------------------- }

{ Before a reader is answered, the records other connections sent and
  the loop has not read yet are taken: a program that wrote and then
  asked finds what it wrote (its writing connection may have been
  accepted before its records came, and wait behind the port). }
procedure TLogServer.TakeWaitingRecords(Asking: TLogConnection);
var
  Index: LongInt;
  Connection: TLogConnection;
  Over: TList;
begin
  if FTakingWaiting then
    Exit;
  FTakingWaiting := True;
  Over := TList.Create;
  try
    for Index := 0 to FConnections.Count - 1 do
    begin
      Connection := TLogConnection(FConnections[Index]);
      if (Connection <> Asking) and not Connection.Following then
        if not Serve(Connection) then
          Over.Add(Connection);
    end;
    for Index := 0 to Over.Count - 1 do
      Drop(TLogConnection(Over[Index]));
  finally
    Over.Free;
    FTakingWaiting := False;
  end;
end;

procedure TLogServer.Query(Connection: TLogConnection; Data: PByte; Count: LongWord);
var
  Filter: TLogFilter;
  RefusedChannel: string;
begin
  if not DecodeFilter(Data, Count, Filter) then
  begin
    Answer(Connection, ErrorInvalidArgument, 0, 0, nil);
    Exit;
  end;
  TakeWaitingRecords(Connection);
  FreeAndNil(Connection.Query);
  Connection.Query := TQueryResult.Create;
  Connection.Query.Build(FStore, Connection.Caller, Filter, RefusedChannel);
  if RefusedChannel <> '' then
    Refused(Connection.Caller, 'reading the ' + RefusedChannel + ' channel');
  if (RefusedChannel <> '') and (Connection.Query.Count = 0) and (Length(Filter.Channels) = 1) then
    Answer(Connection, ErrorNotPermitted, 0, 0, nil)
  else
    Answer(Connection, ErrorNone, Connection.Query.Count, 0, nil);
end;

procedure TLogServer.Fetch(Connection: TLogConnection; Data: PByte; Count: LongWord);
var
  Reader: TLogByteReader;
  First: LongWord;
  Wanted: LongWord;
  Writer: TLogByteWriter;
  Index: LongInt;
  LogRecord: TLogRecord;
  Bytes: TBytes;
  RecordLength: LongWord;
  Sent: LongWord;
  Flags: LongWord;
begin
  StartReader(Reader, Data, Count);
  First := TakeLongWord(Reader);
  Wanted := TakeLongWord(Reader);
  if Reader.Failed or (Connection.Query = nil) then
  begin
    Answer(Connection, ErrorInvalidArgument, 0, 0, nil);
    Exit;
  end;
  StartWriter(Writer, LogMessageCapacity);
  Sent := 0;
  Flags := 0;
  Index := First;
  while (Sent < Wanted) and (Index < Connection.Query.Count) do
  begin
    if Connection.Query.ReadMatch(Index, LogRecord) then
      Bytes := EncodeLogRecord(LogRecord)
    else
    begin
      { Gone with its segment: a record saying so keeps the places. }
      LogRecord := NewLogRecord(LogSource, 'this record is no longer kept', SeverityInfo);
      Bytes := EncodeLogRecord(LogRecord);
    end;
    if Writer.Count + 4 + Length(Bytes) > LogMessageCapacity - HeaderBytes then
    begin
      Flags := LogFlagMore;
      Break;
    end;
    RecordLength := Length(Bytes);
    PutLongWord(Writer, RecordLength);
    PutBytes(Writer, @Bytes[0], RecordLength);
    Inc(Sent);
    Inc(Index);
  end;
  if (Sent < Wanted) and (Index < Connection.Query.Count) then
    Flags := LogFlagMore;
  Answer(Connection, ErrorNone, Sent, Flags, WrittenBytes(Writer));
end;

procedure TLogServer.StartFollowing(Connection: TLogConnection; Data: PByte; Count: LongWord);
var
  Filter: TLogFilter;
  Index: LongInt;
  Asked: Boolean;
begin
  if not DecodeFilter(Data, Count, Filter) then
  begin
    Answer(Connection, ErrorInvalidArgument, 0, 0, nil);
    Exit;
  end;
  Asked := False;
  for Index := 0 to High(Filter.Channels) do
    if ChannelAccessOf(Connection.Caller, Filter.Channels[Index]) = AccessNone then
      Asked := True;
  if Asked then
  begin
    Refused(Connection.Caller, 'following the Security channel');
    if Length(Filter.Channels) = 1 then
    begin
      Answer(Connection, ErrorNotPermitted, 0, 0, nil);
      Exit;
    end;
  end;
  Connection.Follow := PrepareFilter(Filter);
  Connection.Following := True;
  Answer(Connection, ErrorNone, 0, 0, nil);
end;

procedure TLogServer.SendToFollowers;
var
  Index: LongInt;
  Connection: TLogConnection;
  Writer: TLogByteWriter;
  Header: TLogMessageHeader;
  Taken: LongInt;
  Error: LongInt;
begin
  for Index := FConnections.Count - 1 downto 0 do
  begin
    Connection := TLogConnection(FConnections[Index]);
    while Length(Connection.Outgoing) > 0 do
    begin
      StartWriter(Writer, LogMessageCapacity);
      PutBytes(Writer, @Header, HeaderBytes);
      Taken := 0;
      while (Taken < Length(Connection.Outgoing)) and
        (Writer.Count + 4 + Length(Connection.Outgoing[Taken]) <= LogMessageCapacity) do
      begin
        PutLongWord(Writer, Length(Connection.Outgoing[Taken]));
        PutBytes(Writer, @Connection.Outgoing[Taken][0], Length(Connection.Outgoing[Taken]));
        Inc(Taken);
      end;
      Header.Code := LogMessageRecords;
      Header.Status := ErrorNone;
      Header.Count := Taken;
      Header.Flags := 0;
      Move(Header, Writer.Bytes[0], HeaderBytes);
      Error := SendMessage(Connection.Channel, @Writer.Bytes[0], Writer.Count, []);
      if Error = ErrorWouldBlock then
        Break;
      if Error <> ErrorNone then
      begin
        Connection.Outgoing := nil;
        Break;
      end;
      Connection.Outgoing := Copy(Connection.Outgoing, Taken, Length(Connection.Outgoing) - Taken);
    end;
  end;
end;

procedure TLogServer.ListChannels(Connection: TLogConnection);
var
  Writer: TLogByteWriter;
  Index: LongInt;
  Journal: TChannelJournal;
  Flags: LongWord;
begin
  TakeWaitingRecords(Connection);
  StartWriter(Writer, 1024);
  for Index := 0 to FStore.ChannelCount - 1 do
  begin
    Journal := FStore.Channels[Index];
    Flags := 0;
    if FStore.Volatile then
      Flags := Flags or LogChannelFlagVolatile;
    case ChannelAccessOf(Connection.Caller, Journal.Name) of
      AccessAll: Flags := Flags or LogChannelFlagReadable;
      AccessOwnRecords: Flags := Flags or LogChannelFlagOwnRecords;
    end;
    if IsBuiltInChannel(Journal.Name) then
      Flags := Flags or LogChannelFlagBuiltIn;
    PutText(Writer, Journal.Name, LogMaximumNameBytes);
    PutQWord(Writer, Journal.RecordCount);
    PutQWord(Writer, QWord(Journal.TotalBytes));
    PutQWord(Writer, QWord(Journal.MaximumBytes));
    PutLongWord(Writer, Journal.RetentionDays);
    PutLongWord(Writer, Flags);
  end;
  Answer(Connection, ErrorNone, FStore.ChannelCount, 0, WrittenBytes(Writer));
end;

procedure TLogServer.ListSources(Connection: TLogConnection);
var
  Sources: TSourceRegistrations;
  Writer: TLogByteWriter;
  Index: LongInt;
  Count: LongInt;
  Flags: LongWord;
  Registration: TSourceRegistration;
begin
  Sources := FSettings.AllSources;
  StartWriter(Writer, 1024);
  Count := 0;
  for Index := 0 to High(Sources) do
  begin
    Flags := LogSourceFlagRegistered;
    if Sources[Index].Debug then
      Flags := Flags or LogSourceFlagDebug;
    PutText(Writer, Sources[Index].Name, LogMaximumNameBytes);
    PutText(Writer, Sources[Index].Channel, LogMaximumNameBytes);
    PutLongWord(Writer, Flags);
    Inc(Count);
  end;
  for Index := 0 to FSeenSources.Count - 1 do
  begin
    if FSettings.FindSource(FSeenSources[Index], Registration) then
      Continue;
    if Writer.Count > LogMessageCapacity - HeaderBytes - 2 * LogMaximumNameBytes - 16 then
      Break;
    PutText(Writer, FSeenSources[Index], LogMaximumNameBytes);
    PutText(Writer, ChannelApplication, LogMaximumNameBytes);
    PutLongWord(Writer, 0);
    Inc(Count);
  end;
  Answer(Connection, ErrorNone, Count, 0, WrittenBytes(Writer));
end;

{ --- Administration ----------------------------------------------------------- }

procedure TLogServer.Clear(Connection: TLogConnection; Data: PByte; Count: LongWord);
var
  Reader: TLogByteReader;
  Name: string;
  Journal: TChannelJournal;
begin
  StartReader(Reader, Data, Count);
  Name := TakeText(Reader, LogMaximumNameBytes);
  Journal := FStore.FindChannel(Name);
  if Journal = nil then
  begin
    Answer(Connection, ErrorNotFound, 0, 0, nil);
    Exit;
  end;
  if not Connection.Caller.Administrator then
  begin
    Refused(Connection.Caller, 'clearing the ' + Journal.Name + ' channel');
    Answer(Connection, ErrorNotPermitted, 0, 0, nil);
    Exit;
  end;
  FStore.ClearChannel(Journal.Name);
  Say(SeverityNotice, Journal.Name, LogEventChannelCleared, Format('the channel was cleared by %s',
    [Connection.Caller.UserName]), ['User', Connection.Caller.UserName]);
  if not SameText(Journal.Name, ChannelSecurity) then
    Say(SeverityNotice, ChannelSecurity, LogEventChannelCleared, Format('the %s channel was cleared by %s',
      [Journal.Name, Connection.Caller.UserName]), ['Channel', Journal.Name, 'User', Connection.Caller.UserName]);
  Answer(Connection, ErrorNone, 0, 0, nil);
end;

procedure TLogServer.SetChannel(Connection: TLogConnection; Data: PByte; Count: LongWord);
var
  Reader: TLogByteReader;
  Name: string;
  Limits: TChannelLimits;
  Journal: TChannelJournal;
  Error: LongInt;
begin
  StartReader(Reader, Data, Count);
  Name := TakeText(Reader, LogMaximumNameBytes);
  Limits.MaximumBytes := Int64(TakeQWord(Reader));
  Limits.RetentionDays := TakeLongWord(Reader);
  Journal := FStore.FindChannel(Name);
  if Reader.Failed or (Limits.MaximumBytes < 256 * 1024) or (Limits.RetentionDays > 36500) then
  begin
    Answer(Connection, ErrorInvalidArgument, 0, 0, nil);
    Exit;
  end;
  if Journal = nil then
  begin
    Answer(Connection, ErrorNotFound, 0, 0, nil);
    Exit;
  end;
  if not Connection.Caller.Administrator then
  begin
    Refused(Connection.Caller, 'changing the limits of the ' + Journal.Name + ' channel');
    Answer(Connection, ErrorNotPermitted, 0, 0, nil);
    Exit;
  end;
  Error := FSettings.SetChannelLimits(Journal.Name, Limits);
  FStore.ApplyLimits(Journal.Name);
  if Error = ErrorNone then
    Say(SeverityNotice, ChannelSystem, LogEventLimitsChanged, Format('the %s channel now keeps %d bytes for %d days',
      [Journal.Name, Limits.MaximumBytes, Limits.RetentionDays]), ['Channel', Journal.Name, 'User',
      Connection.Caller.UserName]);
  Answer(Connection, Error, 0, 0, nil);
end;

procedure TLogServer.RegisterSource(Connection: TLogConnection; Data: PByte; Count: LongWord);
var
  Reader: TLogByteReader;
  Name: string;
  Channel: string;
  Existing: TSourceRegistration;
  Error: LongInt;
begin
  StartReader(Reader, Data, Count);
  Name := TakeText(Reader, LogMaximumNameBytes);
  Channel := CanonicalChannel(TakeText(Reader, LogMaximumNameBytes));
  if Channel = '' then
    Channel := ChannelApplication;
  if Reader.Failed or not IsValidLogName(Name) or not IsValidLogName(Channel) then
  begin
    Answer(Connection, ErrorInvalidArgument, 0, 0, nil);
    Exit;
  end;
  if FSettings.FindSource(Name, Existing) and not Connection.Caller.Privileged and
     (Existing.BuiltIn or (Existing.OwnerId <> Connection.Caller.UserId)) then
  begin
    Answer(Connection, ErrorExists, 0, 0, nil);
    Exit;
  end;
  if IsBuiltInChannel(Channel) and not SameText(Channel, ChannelApplication) and
     not Connection.Caller.Privileged then
  begin
    Answer(Connection, ErrorNotPermitted, 0, 0, nil);
    Exit;
  end;
  Error := FSettings.RegisterSource(Name, Channel, Connection.Caller.UserId);
  if Error = ErrorNone then
  begin
    if FStore.Channel(Channel) = nil then
      Error := ErrorIo
    else
      Say(SeverityInfo, ChannelSystem, LogEventSourceRegistered, Format('%s registered the source %s for the %s ' +
        'channel', [Connection.Caller.UserName, Name, Channel]), ['Source', Name, 'Channel', Channel]);
  end;
  Answer(Connection, Error, 0, 0, nil);
end;

procedure TLogServer.SetSourceDebug(Connection: TLogConnection; Data: PByte; Count: LongWord);
var
  Reader: TLogByteReader;
  Name: string;
  Enabled: Boolean;
  Existing: TSourceRegistration;
begin
  StartReader(Reader, Data, Count);
  Name := TakeText(Reader, LogMaximumNameBytes);
  Enabled := TakeByte(Reader) <> 0;
  if Reader.Failed or not IsValidLogName(Name) then
  begin
    Answer(Connection, ErrorInvalidArgument, 0, 0, nil);
    Exit;
  end;
  if not Connection.Caller.Administrator and
     not (FSettings.FindSource(Name, Existing) and not Existing.BuiltIn and
     (Existing.OwnerId = Connection.Caller.UserId)) then
  begin
    Answer(Connection, ErrorNotPermitted, 0, 0, nil);
    Exit;
  end;
  Answer(Connection, FSettings.SetSourceDebug(Name, Enabled), 0, 0, nil);
end;

{ --- The loop ------------------------------------------------------------------- }

procedure TLogServer.ActOnNotifications;
var
  Notification: TAbiNotification;
begin
  while ReceiveNotification(Notification) do
    if Notification.Kind = NotificationEndRequested then
      FStopping := True;
end;

function TLogServer.NextTimeout: Int64;
var
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  Result := FStore.Maintain(Now);
  if FReadsKernel then
  begin
    if Now >= FKernelDue then
      Result := 0
    else if Int64(FKernelDue - Now) < Result then
      Result := FKernelDue - Now;
  end;
end;

procedure TLogServer.Run;
var
  Handles: array of Int64;
  Waited: array of TLogConnection;
  Index: LongInt;
  Ready: Int64;
  Connection: TLogConnection;
begin
  TakeNotifications(NotifyEndRequests);
  if FReadsKernel then
    ReadKernel;
  FKernelDue := UptimeMilliseconds + KernelPeriodMilliseconds;
  repeat
    SetLength(Handles, FConnections.Count + 2);
    SetLength(Waited, FConnections.Count + 2);
    Handles[0] := FPort;
    Handles[1] := NotificationsHandle;
    for Index := 0 to FConnections.Count - 1 do
    begin
      Handles[Index + 2] := TLogConnection(FConnections[Index]).Channel;
      Waited[Index + 2] := TLogConnection(FConnections[Index]);
    end;
    Ready := WaitForHandles(Handles, NextTimeout);
    if Ready = 0 then
      AcceptWaiting
    else if Ready = 1 then
      ActOnNotifications
    else if (Ready >= 2) and (Ready < Length(Handles)) then
    begin
      Connection := Waited[Ready];
      if not Serve(Connection) then
        Drop(Connection);
    end;
    SweepConnections;
    if FReadsKernel and (UptimeMilliseconds >= FKernelDue) then
    begin
      ReadKernel;
      FKernelDue := UptimeMilliseconds + KernelPeriodMilliseconds;
    end;
    SendToFollowers;
  until FStopping;
  if FReadsKernel then
    ReadKernel;
  Say(SeverityInfo, ChannelSystem, LogEventStopped, 'the log service stopped', []);
  FStore.SyncAll;
  FStore.SaveState;
end;

end.
