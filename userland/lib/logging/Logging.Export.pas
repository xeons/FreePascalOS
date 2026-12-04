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
  Records as text: what the log command prints and what it and the Log
  Viewer export.

    a line    2026-12-03 21:05:13.120 warning sshd[41] root: login refused
    details   every part on a line of its own, the fields after them
    JSON      one object a record (JSON Lines when written one a line),
              through libjson's writer, with the members sequence, time
              (UTC, "2026-12-03T20:05:13.120Z"), timeNanoseconds,
              monotonicNanoseconds, boot, severity ("warning"), channel,
              source, eventId, processId, executable, userId, user,
              sessionId, origin, message and fields (an object of the
              fields' names and values)
    CSV       RFC 4180: a header line, then a line a record, fields
              quoted when they hold a comma, a quote or a line break

  Times are shown in the zone whose offset from UTC (seconds) the caller
  gives; JSON's are UTC.
}
unit Logging.Export;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Sys.LogRecords;

type
  TLogExportFormat = (ExportText, ExportJson, ExportCsv);

{ "2026-12-03 21:05:13.120" at OffsetSeconds from UTC. }
function FormatLogTime(WallClockNanoseconds: Int64; OffsetSeconds: LongInt): string;
{ "2026-12-03T20:05:13.120Z". }
function FormatUtcTime(WallClockNanoseconds: Int64): string;
function FormatRecordLine(const LogRecord: TLogRecord; OffsetSeconds: LongInt): string;
{ Every part, a line each ("Time: ...", "Fields:" and the fields). }
function FormatRecordDetails(const LogRecord: TLogRecord; OffsetSeconds: LongInt): string;
function RecordToJson(const LogRecord: TLogRecord): string;
function CsvHeaderLine: string;
function RecordToCsv(const LogRecord: TLogRecord; OffsetSeconds: LongInt): string;
{ A record in Format, ended by a line break. }
function FormatRecord(const LogRecord: TLogRecord; Format: TLogExportFormat; OffsetSeconds: LongInt): string;
{ "text", "json", "csv"; False otherwise. }
function ParseExportFormat(const Text: string; out Format: TLogExportFormat): Boolean;
{ The message's first line, cut to Limit characters (a list's summary). }
function MessageSummary(const Message: string; Limit: LongInt): string;

implementation

uses
  Classes,
  Json.Options,
  Json.Writer;

const
  NanosecondsPerSecond = 1000000000;
  SecondsPerDay = 86400;

procedure SplitTime(WallClockNanoseconds: Int64; OffsetSeconds: LongInt; out Year, Month, Day, Hour, Minute,
  Second, Millisecond: Word);
var
  Seconds: Int64;
  Remainder: Int64;
  Days: Int64;
  DaySeconds: Int64;
begin
  Seconds := WallClockNanoseconds div NanosecondsPerSecond;
  Remainder := WallClockNanoseconds mod NanosecondsPerSecond;
  if Remainder < 0 then
  begin
    Dec(Seconds);
    Inc(Remainder, NanosecondsPerSecond);
  end;
  Seconds := Seconds + OffsetSeconds;
  Days := Seconds div SecondsPerDay;
  DaySeconds := Seconds mod SecondsPerDay;
  if DaySeconds < 0 then
  begin
    Dec(Days);
    Inc(DaySeconds, SecondsPerDay);
  end;
  DecodeDate(UnixDateDelta + Days, Year, Month, Day);
  Hour := DaySeconds div 3600;
  Minute := (DaySeconds mod 3600) div 60;
  Second := DaySeconds mod 60;
  Millisecond := Remainder div 1000000;
end;

function FormatLogTime(WallClockNanoseconds: Int64; OffsetSeconds: LongInt): string;
var
  Year, Month, Day, Hour, Minute, Second, Millisecond: Word;
begin
  SplitTime(WallClockNanoseconds, OffsetSeconds, Year, Month, Day, Hour, Minute, Second, Millisecond);
  Result := Format('%.4d-%.2d-%.2d %.2d:%.2d:%.2d.%.3d', [Year, Month, Day, Hour, Minute, Second, Millisecond]);
end;

function FormatUtcTime(WallClockNanoseconds: Int64): string;
var
  Year, Month, Day, Hour, Minute, Second, Millisecond: Word;
begin
  SplitTime(WallClockNanoseconds, 0, Year, Month, Day, Hour, Minute, Second, Millisecond);
  Result := Format('%.4d-%.2d-%.2dT%.2d:%.2d:%.2d.%.3dZ', [Year, Month, Day, Hour, Minute, Second, Millisecond]);
end;

function ProcessText(const LogRecord: TLogRecord): string;
begin
  if LogRecord.ProcessId <> 0 then
    Result := Format('%s[%d]', [LogRecord.Source, LogRecord.ProcessId])
  else
    Result := LogRecord.Source;
end;

function FormatRecordLine(const LogRecord: TLogRecord; OffsetSeconds: LongInt): string;
var
  UserPart: string;
begin
  UserPart := '';
  if LogRecord.UserName <> '' then
    UserPart := ' ' + LogRecord.UserName;
  Result := Format('%s %-8s %s%s: %s', [FormatLogTime(LogRecord.WallClockNanoseconds, OffsetSeconds),
    SeverityNames[LogRecord.Severity], ProcessText(LogRecord), UserPart, LogRecord.Message]);
end;

function FlagsText(Flags: Byte): string;
begin
  Result := '';
  if (Flags and LogRecordFlagAttested) <> 0 then
    Result := Result + ' attested';
  if (Flags and LogRecordFlagForwarded) <> 0 then
    Result := Result + ' forwarded';
  if (Flags and LogRecordFlagKernel) <> 0 then
    Result := Result + ' kernel';
  if (Flags and LogRecordFlagRedirected) <> 0 then
    Result := Result + ' redirected';
  Result := Trim(Result);
end;

function FormatRecordDetails(const LogRecord: TLogRecord; OffsetSeconds: LongInt): string;
var
  Lines: TStringList;
  Index: LongInt;
begin
  Lines := TStringList.Create;
  try
    Lines.Add('Time: ' + FormatLogTime(LogRecord.WallClockNanoseconds, OffsetSeconds));
    Lines.Add(Format('Since start: %.3f s (boot %d)', [LogRecord.MonotonicNanoseconds / NanosecondsPerSecond,
      LogRecord.BootNumber]));
    Lines.Add('Severity: ' + SeverityCaptions[LogRecord.Severity]);
    Lines.Add('Channel: ' + LogRecord.Channel);
    Lines.Add('Source: ' + LogRecord.Source);
    Lines.Add('Event: ' + IntToStr(LogRecord.EventId));
    Lines.Add(Format('Process: %d (%s)', [LogRecord.ProcessId, LogRecord.Executable]));
    Lines.Add(Format('User: %s (%d)', [LogRecord.UserName, LogRecord.UserId]));
    Lines.Add('Session: ' + IntToStr(LogRecord.SessionId));
    Lines.Add('Record: ' + IntToStr(LogRecord.Sequence));
    if LogRecord.Flags <> 0 then
      Lines.Add('Origin: ' + FlagsText(LogRecord.Flags));
    Lines.Add('Message: ' + LogRecord.Message);
    if Length(LogRecord.Fields) > 0 then
    begin
      Lines.Add('Fields:');
      for Index := 0 to High(LogRecord.Fields) do
        Lines.Add('  ' + LogRecord.Fields[Index].Name + ' = ' + LogRecord.Fields[Index].Value);
    end;
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

function RecordToJson(const LogRecord: TLogRecord): string;
var
  Writer: TJsonWriter;
  Index: LongInt;
begin
  Writer := TJsonWriter.Create;
  try
    Writer.BeginObject;
    Writer.Key('sequence');
    Writer.UnsignedValue(LogRecord.Sequence);
    Writer.Key('time');
    Writer.Value(FormatUtcTime(LogRecord.WallClockNanoseconds));
    Writer.Key('timeNanoseconds');
    Writer.Value(LogRecord.WallClockNanoseconds);
    Writer.Key('monotonicNanoseconds');
    Writer.UnsignedValue(LogRecord.MonotonicNanoseconds);
    Writer.Key('boot');
    Writer.Value(Int64(LogRecord.BootNumber));
    Writer.Key('severity');
    Writer.Value(SeverityNames[LogRecord.Severity]);
    Writer.Key('channel');
    Writer.Value(LogRecord.Channel);
    Writer.Key('source');
    Writer.Value(LogRecord.Source);
    Writer.Key('eventId');
    Writer.Value(Int64(LogRecord.EventId));
    Writer.Key('processId');
    Writer.UnsignedValue(LogRecord.ProcessId);
    Writer.Key('executable');
    Writer.Value(LogRecord.Executable);
    Writer.Key('userId');
    Writer.Value(Int64(LogRecord.UserId));
    Writer.Key('user');
    Writer.Value(LogRecord.UserName);
    Writer.Key('sessionId');
    Writer.UnsignedValue(LogRecord.SessionId);
    Writer.Key('origin');
    Writer.Value(FlagsText(LogRecord.Flags));
    Writer.Key('message');
    Writer.Value(LogRecord.Message);
    Writer.Key('fields');
    Writer.BeginObject;
    for Index := 0 to High(LogRecord.Fields) do
    begin
      Writer.Key(LogRecord.Fields[Index].Name);
      Writer.Value(LogRecord.Fields[Index].Value);
    end;
    Writer.EndObject;
    Writer.EndObject;
    Result := Writer.Text;
  finally
    Writer.Free;
  end;
end;

function CsvField(const Text: string): string;
begin
  if (Pos(',', Text) = 0) and (Pos('"', Text) = 0) and (Pos(#10, Text) = 0) and (Pos(#13, Text) = 0) then
    Exit(Text);
  Result := '"' + StringReplace(Text, '"', '""', [rfReplaceAll]) + '"';
end;

function CsvHeaderLine: string;
begin
  Result := 'Time,Severity,Channel,Source,Event,Process,Executable,User,Session,Message,Fields';
end;

function FieldsText(const LogRecord: TLogRecord): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(LogRecord.Fields) do
  begin
    if Index > 0 then
      Result := Result + '; ';
    Result := Result + LogRecord.Fields[Index].Name + '=' + LogRecord.Fields[Index].Value;
  end;
end;

function RecordToCsv(const LogRecord: TLogRecord; OffsetSeconds: LongInt): string;
begin
  Result := CsvField(FormatLogTime(LogRecord.WallClockNanoseconds, OffsetSeconds)) + ',' +
    CsvField(SeverityNames[LogRecord.Severity]) + ',' + CsvField(LogRecord.Channel) + ',' +
    CsvField(LogRecord.Source) + ',' + IntToStr(LogRecord.EventId) + ',' + IntToStr(LogRecord.ProcessId) + ',' +
    CsvField(LogRecord.Executable) + ',' + CsvField(LogRecord.UserName) + ',' + IntToStr(LogRecord.SessionId) + ',' +
    CsvField(LogRecord.Message) + ',' + CsvField(FieldsText(LogRecord));
end;

function FormatRecord(const LogRecord: TLogRecord; Format: TLogExportFormat; OffsetSeconds: LongInt): string;
begin
  case Format of
    ExportJson: Result := RecordToJson(LogRecord);
    ExportCsv: Result := RecordToCsv(LogRecord, OffsetSeconds);
  else
    Result := FormatRecordLine(LogRecord, OffsetSeconds);
  end;
  Result := Result + #10;
end;

function ParseExportFormat(const Text: string; out Format: TLogExportFormat): Boolean;
begin
  Result := True;
  if SameText(Text, 'text') or SameText(Text, 'txt') then
    Format := ExportText
  else if SameText(Text, 'json') then
    Format := ExportJson
  else if SameText(Text, 'csv') then
    Format := ExportCsv
  else
    Result := False;
end;

function MessageSummary(const Message: string; Limit: LongInt): string;
var
  LineEnd: LongInt;
begin
  Result := Message;
  LineEnd := Pos(#10, Result);
  if LineEnd > 0 then
    Result := Copy(Result, 1, LineEnd - 1) + ' ...';
  if Length(Result) > Limit then
    Result := CutText(Result, Limit) + '...';
end;

end.
