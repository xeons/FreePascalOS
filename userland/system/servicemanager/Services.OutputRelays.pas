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
  A service's output, carried to its log file and to the system's log.

  A service not on the console writes its standard output and error
  into two pipes; the manager waits on their other ends with everything
  else (Services.Manager) and, as text comes, adds it to the service's
  log file (LOGDIRECTORY/NAME.log, unchanged: the tests read it) and
  hands each line to the log service (Sys.Logging) as a record of the
  System channel with the service's name as its source, at the level a
  marker at the line's start gives ("<6>": Sys.OutputLevels, taken off
  the record and the file), else an error or a warning when the line's
  words say so (error, failed, cannot; warning, refused, denied), else
  information from the standard output and a notice from the error
  output. A service is told markers are read (OutputLevelsVariable),
  so a program can file a line quoting a title or an address - which
  may say "failed" - as information. The record
  is about the service's process, its user and session, not the
  manager's (LogRecordFlagForwarded, which only root may send).

  A relay lasts until every holder of its pipe's other end has closed
  it - the service and whatever it started - so output written after
  the service ended still arrives.
}
unit Services.OutputRelays;

{$mode objfpc}
{$H+}

interface

type
  TOutputRelay = class
  public
    ReadHandle: Int64;
    LogHandle: Int64;
    ServiceName: string;
    Executable: string;
    ProcessId: QWord;
    UserId: LongWord;
    UserName: string;
    IsErrorOutput: Boolean;
    { The part of a line not ended yet. }
    Partial: string;
    { The next text starts a line (for the file, which gets no markers). }
    AtLineStart: Boolean;
    destructor Destroy; override;
  end;

var
  Relays: array of TOutputRelay;

{ Two relays for a service about to start: OutputHandle and ErrorHandle
  are the pipes' ends to give it (the caller closes them once it has
  started). False if the pipes cannot be made. }
function CreateRelays(const ServiceName, ProgramPath, UserName: string; UserId: LongWord; LogHandle: Int64;
  out OutputHandle, ErrorHandle: Int64): Boolean;
{ The service's process, once it started. }
procedure SetRelayProcess(const ServiceName: string; ProcessId: QWord);
{ Carries what Relay's pipe holds; False once the pipe is over (the
  relay is then freed and taken out of Relays). }
function CarryOutput(Relay: TOutputRelay): Boolean;
{ Carries everything the service's pipes hold now (before its end is
  acted on, so its last words are in its log first). }
procedure DrainRelaysOf(const ServiceName: string);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.LogRecords,
  Sys.Logging,
  Sys.OutputLevels,
  Sys.Objects,
  Sys.Processes,
  Services.Logs;

const
  ChunkBytes = 4096;
  { A line longer than this is sent in parts. }
  LineLimit = 2048;

destructor TOutputRelay.Destroy;
begin
  if ReadHandle >= 0 then
    CloseHandle(ReadHandle);
  if LogHandle >= 0 then
    CloseFile(LogHandle);
  inherited Destroy;
end;

function NewRelay(const ServiceName, ProgramPath, UserName: string; UserId: LongWord; ReadHandle, LogHandle: Int64;
  IsErrorOutput: Boolean): TOutputRelay;
begin
  Result := TOutputRelay.Create;
  Result.ReadHandle := ReadHandle;
  Result.LogHandle := LogHandle;
  Result.ServiceName := ServiceName;
  Result.Executable := ExtractFileName(ProgramPath);
  Result.UserName := UserName;
  Result.UserId := UserId;
  Result.IsErrorOutput := IsErrorOutput;
  Result.AtLineStart := True;
  SetLength(Relays, Length(Relays) + 1);
  Relays[High(Relays)] := Result;
end;

function CreateRelays(const ServiceName, ProgramPath, UserName: string; UserId: LongWord; LogHandle: Int64;
  out OutputHandle, ErrorHandle: Int64): Boolean;
var
  OutputRead: Int64;
  ErrorRead: Int64;
  SecondLog: Int64;
begin
  OutputHandle := NoHandle;
  ErrorHandle := NoHandle;
  if CreatePipe(OutputRead, OutputHandle) <> ErrorNone then
    Exit(False);
  if CreatePipe(ErrorRead, ErrorHandle) <> ErrorNone then
  begin
    CloseHandle(OutputRead);
    CloseHandle(OutputHandle);
    OutputHandle := NoHandle;
    Exit(False);
  end;
  { Each relay adds to the file through a handle of its own. }
  SecondLog := NoHandle;
  if LogHandle >= 0 then
    SecondLog := ReopenServiceLog(ServiceName);
  NewRelay(ServiceName, ProgramPath, UserName, UserId, OutputRead, LogHandle, False);
  NewRelay(ServiceName, ProgramPath, UserName, UserId, ErrorRead, SecondLog, True);
  Result := True;
end;

procedure SetRelayProcess(const ServiceName: string; ProcessId: QWord);
var
  Index: LongInt;
begin
  for Index := 0 to High(Relays) do
    if (Relays[Index].ServiceName = ServiceName) and (Relays[Index].ProcessId = 0) then
      Relays[Index].ProcessId := ProcessId;
end;

{ What a line says of itself; else information (the standard output) or
  a notice (the error output, where some programs write everything). }
function SeverityOfLine(const Line: string; FromErrorOutput: Boolean): TLogSeverity;
var
  Lower: string;
begin
  Lower := LowerCase(Line);
  if (Pos('error', Lower) > 0) or (Pos('failed', Lower) > 0) or (Pos('cannot', Lower) > 0) or
     (Pos('could not', Lower) > 0) then
    Result := SeverityError
  else if (Pos('warning', Lower) > 0) or (Pos('refused', Lower) > 0) or (Pos('denied', Lower) > 0) then
    Result := SeverityWarning
  else if FromErrorOutput then
    Result := SeverityNotice
  else
    Result := SeverityInfo;
end;

procedure ForwardLine(Relay: TOutputRelay; const Line: string);
var
  LogRecord: TLogRecord;
  Severity: TLogSeverity;
  Text: string;
begin
  if not SplitLevelMarker(Line, Severity, Text) then
    Severity := SeverityOfLine(Line, Relay.IsErrorOutput);
  if Trim(Text) = '' then
    Exit;
  LogRecord := NewLogRecord(Relay.ServiceName, Text, Severity);
  LogRecord.Channel := ChannelSystem;
  LogRecord.Flags := LogRecordFlagForwarded;
  LogRecord.ProcessId := Relay.ProcessId;
  LogRecord.SessionId := Relay.ProcessId;
  LogRecord.UserId := Relay.UserId;
  LogRecord.UserName := Relay.UserName;
  LogRecord.Executable := Relay.Executable;
  if Relay.IsErrorOutput then
    AddLogField(LogRecord, 'Stream', 'error')
  else
    AddLogField(LogRecord, 'Stream', 'output');
  QueueLogRecord(LogRecord);
end;

procedure RemoveRelay(Relay: TOutputRelay);
var
  Index: LongInt;
  Position: LongInt;
begin
  for Index := 0 to High(Relays) do
    if Relays[Index] = Relay then
    begin
      for Position := Index to High(Relays) - 1 do
        Relays[Position] := Relays[Position + 1];
      SetLength(Relays, Length(Relays) - 1);
      Break;
    end;
  Relay.Free;
end;

{ Text for the log file: the markers at the starts of lines taken out
  (one cut by the end of a read stays). }
function WithoutMarkers(Relay: TOutputRelay; const Text: string): string;
var
  Index, Count: Integer;
begin
  SetLength(Result, Length(Text));
  Count := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    if Relay.AtLineStart then
    begin
      Relay.AtLineStart := False;
      if IsLevelMarkerAt(Text, Index) then
      begin
        Inc(Index, 3);
        Continue;
      end;
    end;
    Inc(Count);
    Result[Count] := Text[Index];
    if Text[Index] = #10 then
      Relay.AtLineStart := True;
    Inc(Index);
  end;
  SetLength(Result, Count);
end;

function CarryOutput(Relay: TOutputRelay): Boolean;
var
  Chunk: array[0..ChunkBytes - 1] of Char;
  Count: Int64;
  Text, FileText: string;
  LineEnd: LongInt;
begin
  Count := ReadFile(Relay.ReadHandle, @Chunk[0], ChunkBytes);
  if Count <= 0 then
  begin
    if Relay.Partial <> '' then
      ForwardLine(Relay, Relay.Partial);
    DeliverQueuedLog;
    RemoveRelay(Relay);
    Exit(False);
  end;
  SetString(Text, PChar(@Chunk[0]), Count);
  FileText := WithoutMarkers(Relay, Text);
  if (Relay.LogHandle >= 0) and (FileText <> '') then
    WriteAll(Relay.LogHandle, PChar(FileText), Length(FileText));
  Relay.Partial := Relay.Partial + Text;
  repeat
    LineEnd := Pos(#10, Relay.Partial);
    if LineEnd = 0 then
      Break;
    ForwardLine(Relay, TrimRight(Copy(Relay.Partial, 1, LineEnd - 1)));
    Delete(Relay.Partial, 1, LineEnd);
  until False;
  if Length(Relay.Partial) > LineLimit then
  begin
    ForwardLine(Relay, Relay.Partial);
    Relay.Partial := '';
  end;
  { The chunk's lines in one message. }
  DeliverQueuedLog;
  Result := True;
end;

procedure DrainRelaysOf(const ServiceName: string);
var
  Index: LongInt;
  Relay: TOutputRelay;
  Rounds: LongInt;
begin
  Index := High(Relays);
  while Index >= 0 do
  begin
    if Index > High(Relays) then
      Index := High(Relays);
    if Index < 0 then
      Break;
    Relay := Relays[Index];
    if Relay.ServiceName = ServiceName then
    begin
      Rounds := 0;
      while (Rounds < 64) and (WaitForHandle(Relay.ReadHandle, 0) = ErrorNone) do
      begin
        if not CarryOutput(Relay) then
          Break;
        Inc(Rounds);
      end;
    end;
    Dec(Index);
  end;
end;

end.
