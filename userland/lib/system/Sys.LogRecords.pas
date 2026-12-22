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
  Log records: what the log service (userland/system/logservice) keeps,
  and the one binary form a record has, both on the way to the service
  (Sys.LogProtocol) and in its journals (liblogging's
  Logging.JournalFormat).

  A record says when (the wall clock and the time since the machine
  started, both in nanoseconds, and which boot), how much it matters (a
  severity), who wrote it (the source, a registered name such as
  "servicemanager" or "su"; the process, its program, user and session,
  which the service takes from the kernel rather than from the writer),
  where it belongs (a channel: System, Security, Application, Setup, or
  one a source registered), an event id the source numbers its kinds of
  event with, the message, and fields: names with values
  ("Service" = "sshd").

  The binary form, little endian, a version byte first:
    Version (1), Flags, Severity, Reserved: bytes
    EventId: 32 bits
    Sequence, WallClockNanoseconds, MonotonicNanoseconds: 64 bits
    BootNumber, UserId: 32 bits
    ProcessId, SessionId: 64 bits
    Channel, Source, Executable, UserName, Message: texts
    the number of fields, then each field's Name and Value: texts
  where a text is its length (a variable-length number: 7 bits a byte,
  the low ones first, the top bit set while more follow) and its UTF-8
  bytes. Nothing here depends on the system, so the host tests use it
  as it is (tools/LoggingTest).
}
unit Sys.LogRecords;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TLogSeverity = (SeverityDebug, SeverityInfo, SeverityNotice, SeverityWarning, SeverityError, SeverityCritical);
  TLogSeverities = set of TLogSeverity;

  TLogField = record
    Name: string;
    Value: string;
  end;
  TLogFields = array of TLogField;

  TLogRecord = record
    { The service's number for the record: one more for each record it
      keeps, across every channel. 0 until kept. }
    Sequence: QWord;
    WallClockNanoseconds: Int64;
    MonotonicNanoseconds: QWord;
    { Which boot of the machine (the service counts them). }
    BootNumber: LongWord;
    Severity: TLogSeverity;
    { LogRecordFlag* }
    Flags: Byte;
    Channel: string;
    Source: string;
    EventId: LongWord;
    ProcessId: QWord;
    Executable: string;
    UserId: LongWord;
    UserName: string;
    SessionId: QWord;
    Message: string;
    Fields: TLogFields;
  end;
  TLogRecords = array of TLogRecord;

const
  LogRecordVersion = 1;

  { TLogRecord.Flags. }
  { The writer's identity (process, user, session) is the kernel's word. }
  LogRecordFlagAttested = $01;
  { A privileged writer wrote it for another process (the service
    manager for a service's output; a spooled record). }
  LogRecordFlagForwarded = $02;
  { From the kernel's log. }
  LogRecordFlagKernel = $04;
  { The writer asked for another source or channel than it may use; the
    record was kept under its own (the fields say what it asked). }
  LogRecordFlagRedirected = $08;

  { The channels every system has. }
  ChannelSystem = 'System';
  ChannelSecurity = 'Security';
  ChannelApplication = 'Application';
  ChannelSetup = 'Setup';

  { Limits a record is cut to. }
  LogMaximumMessageBytes = 8192;
  LogMaximumNameBytes = 64;
  LogMaximumValueBytes = 1024;
  LogMaximumFieldCount = 32;
  LogMaximumTextBytes = 256;
  { A whole record's binary form: fields past it are left out, so that
    a record always fits a message (Sys.LogProtocol). }
  LogMaximumRecordBytes = 15 * 1024;

  SeverityNames: array[TLogSeverity] of string = ('debug', 'info', 'notice', 'warning', 'error', 'critical');
  { As a list's column shows it. }
  SeverityCaptions: array[TLogSeverity] of string = ('Debug', 'Information', 'Notice', 'Warning', 'Error',
    'Critical');
  AllSeverities = [SeverityDebug..SeverityCritical];

{ A record of Severity from Source with Message, the rest empty (the
  channel too: the service picks the source's). }
function NewLogRecord(const Source, Message: string; Severity: TLogSeverity): TLogRecord;
procedure AddLogField(var LogRecord: TLogRecord; const Name, Value: string);
{ The value of field Name, or '' (Found False) if there is none. }
function LogFieldValue(const LogRecord: TLogRecord; const Name: string): string;
function FindLogField(const LogRecord: TLogRecord; const Name: string; out Value: string): Boolean;

{ "debug" ... "critical" (also "information", "warn", "err", "crit"
  and the numbers 0-5); False for anything else. }
function ParseSeverity(const Text: string; out Severity: TLogSeverity): Boolean;
{ A bit for each severity (bit 0 debug). }
function SeverityMask(Severities: TLogSeverities): Byte;
function SeveritiesOfMask(Mask: Byte): TLogSeverities;

{ The binary form of LogRecord (cut to the limits above). }
function EncodeLogRecord(const LogRecord: TLogRecord): TBytes;
{ Reads a record from Count bytes at Data; False if they are not one
  (too short, another version, a text running past the end). }
function DecodeLogRecord(Data: PByte; Count: LongWord; out LogRecord: TLogRecord): Boolean;

{ Cuts Text to at most Limit bytes without splitting a UTF-8 character. }
function CutText(const Text: string; Limit: LongInt): string;
{ A source's or channel's name: letters, digits, '.', '-' and '_', 1 to
  LogMaximumNameBytes long, starting with a letter or digit. }
function IsValidLogName(const Name: string): Boolean;

{ A line's level marker (Sys.OutputLevels): "<N>" with N a syslog
  priority, 0 to 2 critical, 3 error, 4 warning, 5 notice, 6 info,
  7 debug. }
function LevelMarker(Severity: TLogSeverity): string;
{ Whether Text has a marker at Position (3 characters). }
function IsLevelMarkerAt(const Text: string; Position: Integer): Boolean;
{ A marker at Line's start: its level, and Rest the line after it
  (False: none; Rest is Line). }
function SplitLevelMarker(const Line: string; out Severity: TLogSeverity; out Rest: string): Boolean;

implementation

uses
  Sys.LogEncoding;

const
  FixedPartBytes = 4 + 4 + 8 * 3 + 4 * 2 + 8 * 2;

{ --- Building ------------------------------------------------------------------ }

function NewLogRecord(const Source, Message: string; Severity: TLogSeverity): TLogRecord;
begin
  Result := Default(TLogRecord);
  Result.Source := Source;
  Result.Message := Message;
  Result.Severity := Severity;
end;

procedure AddLogField(var LogRecord: TLogRecord; const Name, Value: string);
var
  Count: LongInt;
begin
  Count := Length(LogRecord.Fields);
  SetLength(LogRecord.Fields, Count + 1);
  LogRecord.Fields[Count].Name := Name;
  LogRecord.Fields[Count].Value := Value;
end;

function FindLogField(const LogRecord: TLogRecord; const Name: string; out Value: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(LogRecord.Fields) do
    if LogRecord.Fields[Index].Name = Name then
    begin
      Value := LogRecord.Fields[Index].Value;
      Exit(True);
    end;
  Value := '';
  Result := False;
end;

function LogFieldValue(const LogRecord: TLogRecord; const Name: string): string;
begin
  FindLogField(LogRecord, Name, Result);
end;

function ParseSeverity(const Text: string; out Severity: TLogSeverity): Boolean;
var
  Lower: string;
  Candidate: TLogSeverity;
begin
  Lower := LowerCase(Trim(Text));
  for Candidate := Low(TLogSeverity) to High(TLogSeverity) do
    if (Lower = SeverityNames[Candidate]) or (Lower = IntToStr(Ord(Candidate))) or
       (Lower = LowerCase(SeverityCaptions[Candidate])) then
    begin
      Severity := Candidate;
      Exit(True);
    end;
  Result := True;
  if Lower = 'warn' then
    Severity := SeverityWarning
  else if Lower = 'err' then
    Severity := SeverityError
  else if Lower = 'crit' then
    Severity := SeverityCritical
  else
    Result := False;
end;

function SeverityMask(Severities: TLogSeverities): Byte;
var
  Severity: TLogSeverity;
begin
  Result := 0;
  for Severity := Low(TLogSeverity) to High(TLogSeverity) do
    if Severity in Severities then
      Result := Result or (1 shl Ord(Severity));
end;

function SeveritiesOfMask(Mask: Byte): TLogSeverities;
var
  Severity: TLogSeverity;
begin
  Result := [];
  for Severity := Low(TLogSeverity) to High(TLogSeverity) do
    if (Mask and (1 shl Ord(Severity))) <> 0 then
      Include(Result, Severity);
end;

function CutText(const Text: string; Limit: LongInt): string;
begin
  Result := CutUtf8(Text, Limit);
end;

function IsValidLogName(const Name: string): Boolean;
var
  Index: LongInt;
begin
  if (Length(Name) = 0) or (Length(Name) > LogMaximumNameBytes) then
    Exit(False);
  if not (Name[1] in ['A'..'Z', 'a'..'z', '0'..'9']) then
    Exit(False);
  for Index := 1 to Length(Name) do
    if not (Name[Index] in ['A'..'Z', 'a'..'z', '0'..'9', '.', '-', '_']) then
      Exit(False);
  Result := True;
end;

function EncodeLogRecord(const LogRecord: TLogRecord): TBytes;
var
  Writer: TLogByteWriter;
  FieldCount: LongInt;
  Index: LongInt;
  Budget: LongInt;
  FieldBytes: LongInt;
begin
  StartWriter(Writer, 128 + Length(LogRecord.Message));
  PutByte(Writer, LogRecordVersion);
  PutByte(Writer, LogRecord.Flags);
  PutByte(Writer, Ord(LogRecord.Severity));
  PutByte(Writer, 0);
  PutLongWord(Writer, LogRecord.EventId);
  PutQWord(Writer, LogRecord.Sequence);
  PutQWord(Writer, QWord(LogRecord.WallClockNanoseconds));
  PutQWord(Writer, LogRecord.MonotonicNanoseconds);
  PutLongWord(Writer, LogRecord.BootNumber);
  PutLongWord(Writer, LogRecord.UserId);
  PutQWord(Writer, LogRecord.ProcessId);
  PutQWord(Writer, LogRecord.SessionId);
  PutText(Writer, LogRecord.Channel, LogMaximumNameBytes);
  PutText(Writer, LogRecord.Source, LogMaximumNameBytes);
  PutText(Writer, LogRecord.Executable, LogMaximumTextBytes);
  PutText(Writer, LogRecord.UserName, LogMaximumNameBytes);
  PutText(Writer, LogRecord.Message, LogMaximumMessageBytes);
  { As many fields as the record's size leaves room for. }
  FieldCount := 0;
  Budget := LogMaximumRecordBytes - Writer.Count - 2;
  while (FieldCount < Length(LogRecord.Fields)) and (FieldCount < LogMaximumFieldCount) do
  begin
    FieldBytes := 6 + Length(CutText(LogRecord.Fields[FieldCount].Name, LogMaximumNameBytes)) +
      Length(CutText(LogRecord.Fields[FieldCount].Value, LogMaximumValueBytes));
    if FieldBytes > Budget then
      Break;
    Dec(Budget, FieldBytes);
    Inc(FieldCount);
  end;
  PutNumber(Writer, FieldCount);
  for Index := 0 to FieldCount - 1 do
  begin
    PutText(Writer, LogRecord.Fields[Index].Name, LogMaximumNameBytes);
    PutText(Writer, LogRecord.Fields[Index].Value, LogMaximumValueBytes);
  end;
  Result := WrittenBytes(Writer);
end;

function DecodeLogRecord(Data: PByte; Count: LongWord; out LogRecord: TLogRecord): Boolean;
var
  Reader: TLogByteReader;
  FieldCount: QWord;
  Index: LongInt;
  SeverityNumber: Byte;
begin
  LogRecord := Default(TLogRecord);
  if (Data = nil) or (Count < FixedPartBytes) or (Data[0] <> LogRecordVersion) then
    Exit(False);
  StartReader(Reader, Data, Count);
  TakeByte(Reader);
  LogRecord.Flags := TakeByte(Reader);
  SeverityNumber := TakeByte(Reader);
  if SeverityNumber > Ord(High(TLogSeverity)) then
    Exit(False);
  LogRecord.Severity := TLogSeverity(SeverityNumber);
  TakeByte(Reader);
  LogRecord.EventId := TakeLongWord(Reader);
  LogRecord.Sequence := TakeQWord(Reader);
  LogRecord.WallClockNanoseconds := Int64(TakeQWord(Reader));
  LogRecord.MonotonicNanoseconds := TakeQWord(Reader);
  LogRecord.BootNumber := TakeLongWord(Reader);
  LogRecord.UserId := TakeLongWord(Reader);
  LogRecord.ProcessId := TakeQWord(Reader);
  LogRecord.SessionId := TakeQWord(Reader);
  LogRecord.Channel := TakeText(Reader, LogMaximumNameBytes);
  LogRecord.Source := TakeText(Reader, LogMaximumNameBytes);
  LogRecord.Executable := TakeText(Reader, LogMaximumTextBytes);
  LogRecord.UserName := TakeText(Reader, LogMaximumNameBytes);
  LogRecord.Message := TakeText(Reader, LogMaximumMessageBytes);
  FieldCount := TakeNumber(Reader);
  if Reader.Failed or (FieldCount > LogMaximumFieldCount) then
    Exit(False);
  SetLength(LogRecord.Fields, FieldCount);
  for Index := 0 to LongInt(FieldCount) - 1 do
  begin
    LogRecord.Fields[Index].Name := TakeText(Reader, LogMaximumNameBytes);
    LogRecord.Fields[Index].Value := TakeText(Reader, LogMaximumValueBytes);
  end;
  Result := not Reader.Failed;
end;

{ --- Level markers ------------------------------------------------------------- }

function LevelMarker(Severity: TLogSeverity): string;
const
  Priorities: array[TLogSeverity] of Char = ('7', '6', '5', '4', '3', '2');
begin
  Result := '<' + Priorities[Severity] + '>';
end;

function IsLevelMarkerAt(const Text: string; Position: Integer): Boolean;
begin
  Result := (Position >= 1) and (Position + 2 <= Length(Text)) and (Text[Position] = '<') and
    (Text[Position + 1] in ['0'..'7']) and (Text[Position + 2] = '>');
end;

function SplitLevelMarker(const Line: string; out Severity: TLogSeverity; out Rest: string): Boolean;
begin
  Result := IsLevelMarkerAt(Line, 1);
  if not Result then
  begin
    Severity := SeverityInfo;
    Rest := Line;
    Exit;
  end;
  case Line[2] of
    '0', '1', '2': Severity := SeverityCritical;
    '3': Severity := SeverityError;
    '4': Severity := SeverityWarning;
    '5': Severity := SeverityNotice;
    '6': Severity := SeverityInfo;
  else
    Severity := SeverityDebug;
  end;
  Rest := Copy(Line, 4, MaxInt);
end;

end.
