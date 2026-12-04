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
  Writing to the system's log (the log service, Sys.LogProtocol).

    LogInfo('backup', 'copied 120 files');
    LogWarning('backup', 'disk nearly full', ['Volume', '/home', 'Free', '3%']);
    LogEvent('backup', SeverityError, 12, 'could not copy', ['File', Name]);

  The source is a name the program logs as (usually its own); the
  service files the record in the source's channel (Application unless
  the source is registered for another: System, Security, Setup or one
  of its own). Who wrote it - the process, its program, user and
  session - the service learns from the kernel, so a writer cannot say
  it is someone else.

  Writing never waits: a record is put in the process's queue and sent
  at once when the service can take it, in one message with whatever
  else is queued; when the service does not run yet (early in the boot)
  or is busy, records wait in the queue (up to QueueRecordLimit; past it
  the oldest go, and a record saying how many went is sent in their
  place) and go with the next record written, with DeliverQueuedLog, or
  when the program ends; and a thread of the library tries every second
  meanwhile (for ten minutes at most), so a program that logs once and
  then waits a long time - login, waiting for the user's shell - still
  hands its records over once the service runs. A program ending with records the service
  never took writes them to the spool folder (/var/log/spool) if it may
  (root), where the service picks them up when it starts; so nothing
  written at boot is lost. Not reaching the service costs a failed
  connection attempt at most once a second.

  Safe to call from any thread.
}
unit Sys.Logging;

{$mode objfpc}
{$H+}

interface

uses
  Sys.LogRecords;

procedure LogDebug(const Source, Message: string); overload;
procedure LogDebug(const Source, Message: string; const Fields: array of string); overload;
procedure LogInfo(const Source, Message: string); overload;
procedure LogInfo(const Source, Message: string; const Fields: array of string); overload;
procedure LogNotice(const Source, Message: string); overload;
procedure LogNotice(const Source, Message: string; const Fields: array of string); overload;
procedure LogWarning(const Source, Message: string); overload;
procedure LogWarning(const Source, Message: string; const Fields: array of string); overload;
procedure LogError(const Source, Message: string); overload;
procedure LogError(const Source, Message: string; const Fields: array of string); overload;
procedure LogCritical(const Source, Message: string); overload;
procedure LogCritical(const Source, Message: string; const Fields: array of string); overload;
{ A record with an event id (the source's number for this kind of event)
  and fields given as name, value, name, value... }
procedure LogEvent(const Source: string; Severity: TLogSeverity; EventId: LongWord; const Message: string;
  const Fields: array of string);
{ The same in a given channel (one the source may write: the service
  keeps a record asking for another in the source's own, and says so). }
procedure LogToChannel(const Channel, Source: string; Severity: TLogSeverity; EventId: LongWord;
  const Message: string; const Fields: array of string);
{ Any record: its times are set now if they are 0. A privileged writer
  (root) may set LogRecordFlagForwarded with the process, user, session
  and program the record is about (the service manager for a service's
  output); from anyone else the service writes its own identity. }
procedure SubmitLogRecord(const LogRecord: TLogRecord);
{ The same, only queued: sent with the next record, DeliverQueuedLog or
  FlushLog (several records written together go in one message). }
procedure QueueLogRecord(const LogRecord: TLogRecord);

{ Sends what is queued if the service takes it now; True when nothing
  is left. }
function DeliverQueuedLog: Boolean;
{ Keeps trying for up to Milliseconds while the service runs but is busy
  (not when it does not run); True when everything went. }
function FlushLog(Milliseconds: LongWord): Boolean;
{ Records waiting in the queue. }
function QueuedLogRecordCount: LongInt;

const
  QueueRecordLimit = 1024;
  QueueByteLimit = 512 * 1024;
  SpoolDirectory = '/var/log/spool';
  { Names another spool folder (a second service in a test). }
  LogSpoolVariable = 'LOG_SPOOL_DIRECTORY';
  { 'LSPL': the start of a spool file. }
  SpoolMagic = $4C50534C;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Environment,
  Sys.Errors,
  Sys.Files,
  Sys.Kernel,
  Sys.Locks,
  Sys.LogEncoding,
  Sys.LogProtocol,
  Sys.Objects,
  Sys.Processes,
  Sys.Threads,
  Sys.Time;

const
  RetryMilliseconds = 1000;
  HeaderBytes = SizeOf(TLogMessageHeader);

var
  QueueLock: TLock;
  Queue: array of TBytes;
  QueueBytes: LongInt = 0;
  DroppedCount: QWord = 0;
  { The last attempt found no service at all (not a busy one). }
  ServiceMissing: Boolean = False;
  { The thread delivering what waits runs. }
  RetryThreadRuns: Boolean = False;
  NextAttempt: QWord = 0;

{ --- The queue (QueueLock held) ------------------------------------------------- }

procedure DropOldest;
var
  Index: LongInt;
begin
  Dec(QueueBytes, Length(Queue[0]));
  for Index := 0 to High(Queue) - 1 do
    Queue[Index] := Queue[Index + 1];
  SetLength(Queue, Length(Queue) - 1);
  Inc(DroppedCount);
end;

procedure Enqueue(const Bytes: TBytes);
begin
  while (Length(Queue) > 0) and ((Length(Queue) >= QueueRecordLimit) or
    (QueueBytes + Length(Bytes) > QueueByteLimit)) do
    DropOldest;
  SetLength(Queue, Length(Queue) + 1);
  Queue[High(Queue)] := Bytes;
  Inc(QueueBytes, Length(Bytes));
end;

{ The record saying how many the queue lost, put first. }
procedure NoteDropped;
var
  Notice: TLogRecord;
  Bytes: TBytes;
  Index: LongInt;
begin
  if DroppedCount = 0 then
    Exit;
  Notice := NewLogRecord('log', Format('%d records were lost: the log service did not take them in time',
    [DroppedCount]), SeverityWarning);
  Notice.WallClockNanoseconds := WallClockNanoseconds;
  Notice.MonotonicNanoseconds := MonotonicNanoseconds;
  AddLogField(Notice, 'Lost', IntToStr(DroppedCount));
  Bytes := EncodeLogRecord(Notice);
  SetLength(Queue, Length(Queue) + 1);
  for Index := High(Queue) downto 1 do
    Queue[Index] := Queue[Index - 1];
  Queue[0] := Bytes;
  Inc(QueueBytes, Length(Bytes));
  DroppedCount := 0;
end;

{ A connection for one delivery: the service learns from the kernel who
  connected, so every batch is attested as the process is when it is
  sent. Connections are not kept, so the service holds none for
  programs that log now and then. }
function ConnectToService(out Channel: Int64): Boolean;
var
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  Channel := -1;
  if Now < NextAttempt then
    Exit(False);
  Channel := ConnectPort(PChar(LogPortName));
  ServiceMissing := Channel = -ErrorNotFound;
  if Channel < 0 then
  begin
    Channel := -1;
    NextAttempt := Now + RetryMilliseconds;
    Exit(False);
  end;
  Result := True;
end;

procedure SendQueuedOn(Channel: Int64); forward;

{ Sends queued records, as many to a message as fit, until the queue is
  empty or the service cannot take more now. }
procedure SendQueued;
var
  Channel: Int64;
begin
  if Length(Queue) = 0 then
    Exit;
  if not ConnectToService(Channel) then
    Exit;
  try
    SendQueuedOn(Channel);
  finally
    CloseHandle(Channel);
  end;
end;

procedure SendQueuedOn(Channel: Int64);
var
  Message: array of Byte;
  Header: PLogMessageHeader;
  Used: LongInt;
  Taken: LongInt;
  RecordLength: LongWord;
  Error: LongInt;
  Index: LongInt;
begin
  NoteDropped;
  SetLength(Message, LogMessageCapacity);
  while Length(Queue) > 0 do
  begin
    Used := HeaderBytes;
    Taken := 0;
    while (Taken < Length(Queue)) and (Used + 4 + Length(Queue[Taken]) <= LogMessageCapacity) do
    begin
      RecordLength := Length(Queue[Taken]);
      Move(RecordLength, Message[Used], 4);
      Move(Queue[Taken][0], Message[Used + 4], RecordLength);
      Inc(Used, 4 + LongInt(RecordLength));
      Inc(Taken);
    end;
    if Taken = 0 then
    begin
      { Larger than a message can be (it cannot be: records are cut). }
      DropOldest;
      Continue;
    end;
    Header := PLogMessageHeader(@Message[0]);
    Header^.Code := LogRequestSubmit;
    Header^.Status := 0;
    Header^.Count := Taken;
    Header^.Flags := 0;
    Error := Sys.Objects.SendMessage(Channel, @Message[0], Used, []);
    if Error <> ErrorNone then
    begin
      { The service is busy (a full connection) or went away: later. }
      NextAttempt := UptimeMilliseconds + RetryMilliseconds;
      Exit;
    end;
    for Index := 0 to Taken - 1 do
      Dec(QueueBytes, Length(Queue[Index]));
    Queue := Copy(Queue, Taken, Length(Queue) - Taken);
  end;
end;

{ --- Delivering later -------------------------------------------------------------- }

const
  RetryTries = 600;

{ Tries every second until the queue is empty (or ten minutes went). }
function RetryDelivery(Argument: Pointer): LongInt;
var
  Attempt: LongInt;
  Empty: Boolean;
begin
  Empty := False;
  for Attempt := 1 to RetryTries do
  begin
    SleepMilliseconds(RetryMilliseconds);
    AcquireLock(QueueLock);
    try
      NextAttempt := 0;
      SendQueued;
      Empty := Length(Queue) = 0;
      if Empty then
        RetryThreadRuns := False;
    finally
      ReleaseLock(QueueLock);
    end;
    if Empty then
      Exit(0);
  end;
  AcquireLock(QueueLock);
  RetryThreadRuns := False;
  ReleaseLock(QueueLock);
  Result := 0;
end;

{ With the lock held: records are left, so a thread keeps trying. }
procedure RetryLaterIfLeft;
var
  Thread: Int64;
begin
  if (Length(Queue) = 0) or RetryThreadRuns then
    Exit;
  Thread := CreateThread(@RetryDelivery, nil, 64 * 1024);
  if Thread >= 0 then
  begin
    RetryThreadRuns := True;
    CloseThreadHandle(Thread);
  end;
end;

{ --- Writing --------------------------------------------------------------------- }

function StampedBytes(const LogRecord: TLogRecord): TBytes;
var
  Stamped: TLogRecord;
begin
  Stamped := LogRecord;
  if Stamped.WallClockNanoseconds = 0 then
    Stamped.WallClockNanoseconds := WallClockNanoseconds;
  if Stamped.MonotonicNanoseconds = 0 then
    Stamped.MonotonicNanoseconds := MonotonicNanoseconds;
  Result := EncodeLogRecord(Stamped);
end;

procedure SubmitLogRecord(const LogRecord: TLogRecord);
var
  Bytes: TBytes;
begin
  Bytes := StampedBytes(LogRecord);
  AcquireLock(QueueLock);
  try
    Enqueue(Bytes);
    SendQueued;
    RetryLaterIfLeft;
  finally
    ReleaseLock(QueueLock);
  end;
end;

procedure QueueLogRecord(const LogRecord: TLogRecord);
var
  Bytes: TBytes;
begin
  Bytes := StampedBytes(LogRecord);
  AcquireLock(QueueLock);
  try
    Enqueue(Bytes);
  finally
    ReleaseLock(QueueLock);
  end;
end;

procedure LogToChannel(const Channel, Source: string; Severity: TLogSeverity; EventId: LongWord;
  const Message: string; const Fields: array of string);
var
  LogRecord: TLogRecord;
  Index: LongInt;
begin
  LogRecord := NewLogRecord(Source, Message, Severity);
  LogRecord.Channel := Channel;
  LogRecord.EventId := EventId;
  Index := 0;
  while Index + 1 <= High(Fields) do
  begin
    AddLogField(LogRecord, Fields[Index], Fields[Index + 1]);
    Inc(Index, 2);
  end;
  SubmitLogRecord(LogRecord);
end;

procedure LogEvent(const Source: string; Severity: TLogSeverity; EventId: LongWord; const Message: string;
  const Fields: array of string);
begin
  LogToChannel('', Source, Severity, EventId, Message, Fields);
end;

procedure LogDebug(const Source, Message: string);
begin
  LogEvent(Source, SeverityDebug, 0, Message, []);
end;

procedure LogDebug(const Source, Message: string; const Fields: array of string);
begin
  LogEvent(Source, SeverityDebug, 0, Message, Fields);
end;

procedure LogInfo(const Source, Message: string);
begin
  LogEvent(Source, SeverityInfo, 0, Message, []);
end;

procedure LogInfo(const Source, Message: string; const Fields: array of string);
begin
  LogEvent(Source, SeverityInfo, 0, Message, Fields);
end;

procedure LogNotice(const Source, Message: string);
begin
  LogEvent(Source, SeverityNotice, 0, Message, []);
end;

procedure LogNotice(const Source, Message: string; const Fields: array of string);
begin
  LogEvent(Source, SeverityNotice, 0, Message, Fields);
end;

procedure LogWarning(const Source, Message: string);
begin
  LogEvent(Source, SeverityWarning, 0, Message, []);
end;

procedure LogWarning(const Source, Message: string; const Fields: array of string);
begin
  LogEvent(Source, SeverityWarning, 0, Message, Fields);
end;

procedure LogError(const Source, Message: string);
begin
  LogEvent(Source, SeverityError, 0, Message, []);
end;

procedure LogError(const Source, Message: string; const Fields: array of string);
begin
  LogEvent(Source, SeverityError, 0, Message, Fields);
end;

procedure LogCritical(const Source, Message: string);
begin
  LogEvent(Source, SeverityCritical, 0, Message, []);
end;

procedure LogCritical(const Source, Message: string; const Fields: array of string);
begin
  LogEvent(Source, SeverityCritical, 0, Message, Fields);
end;

{ --- Delivering ------------------------------------------------------------------ }

function DeliverQueuedLog: Boolean;
begin
  AcquireLock(QueueLock);
  try
    SendQueued;
    RetryLaterIfLeft;
    Result := Length(Queue) = 0;
  finally
    ReleaseLock(QueueLock);
  end;
end;

function FlushLog(Milliseconds: LongWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := UptimeMilliseconds + Milliseconds;
  repeat
    AcquireLock(QueueLock);
    try
      { Try to connect at once rather than after the usual pause. }
      NextAttempt := 0;
      SendQueued;
      Result := Length(Queue) = 0;
    finally
      ReleaseLock(QueueLock);
    end;
    { Waiting helps a busy service, not one that does not run. }
    if Result or ServiceMissing or (UptimeMilliseconds >= Deadline) then
      Exit;
    SleepMilliseconds(20);
  until False;
end;

function QueuedLogRecordCount: LongInt;
begin
  AcquireLock(QueueLock);
  Result := Length(Queue);
  ReleaseLock(QueueLock);
end;

{ The records the service never took, into the spool folder for it to
  pick up when it starts (only where this process may write: root). A
  spool file starts with SpoolMagic, the writer's process id, effective
  user id and program name (the folder is root's alone, so the service
  believes it), then each record as its length and its bytes. }
procedure SpoolQueued;
var
  Folder: string;
  Path: string;
  Handle: Int64;
  Index: LongInt;
  RecordLength: LongWord;
  Writer: TLogByteWriter;
  Credentials: TAbiCredentials;
begin
  if Length(Queue) = 0 then
    Exit;
  Folder := GetVariable(LogSpoolVariable);
  if Folder = '' then
    Folder := SpoolDirectory;
  Path := Format('%s/%d-%d.records', [Folder, CurrentProcessId, MonotonicNanoseconds]);
  Handle := OpenFile(PChar(Path), OpenWrite or OpenCreate or OpenExclusive);
  if Handle < 0 then
    Exit;
  FillChar(Credentials, SizeOf(Credentials), 0);
  KernelGetCredentials(Credentials);
  StartWriter(Writer, 64);
  PutLongWord(Writer, SpoolMagic);
  PutQWord(Writer, QWord(CurrentProcessId));
  PutLongWord(Writer, Credentials.EffectiveUserId);
  PutText(Writer, ExtractFileName(ParamStr(0)), 32);
  WriteAll(Handle, @Writer.Bytes[0], Writer.Count);
  for Index := 0 to High(Queue) do
  begin
    RecordLength := Length(Queue[Index]);
    WriteAll(Handle, @RecordLength, 4);
    WriteAll(Handle, @Queue[Index][0], RecordLength);
  end;
  CloseFile(Handle);
  Queue := nil;
  QueueBytes := 0;
end;

procedure FinishLog;
var
  ServiceRuns: Boolean;
  Probe: Int64;
begin
  if QueuedLogRecordCount = 0 then
    Exit;
  AcquireLock(QueueLock);
  try
    NextAttempt := 0;
    SendQueued;
    ServiceRuns := False;
    if Length(Queue) > 0 then
    begin
      Probe := ConnectPort(PChar(LogPortName));
      ServiceRuns := Probe >= 0;
      if ServiceRuns then
        CloseHandle(Probe);
    end;
  finally
    ReleaseLock(QueueLock);
  end;
  { A service that runs but is busy gets a moment; one that does not run
    is not waited for. }
  if ServiceRuns then
    FlushLog(250);
  AcquireLock(QueueLock);
  try
    SpoolQueued;
  finally
    ReleaseLock(QueueLock);
  end;
end;

initialization
  InitializeLock(QueueLock);

finalization
  FinishLog;

end.
