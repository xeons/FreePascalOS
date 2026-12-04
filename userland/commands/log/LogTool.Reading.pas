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
  log show, follow and export: the records of a query, a page at a time
  (Logging.Client), printed as lines, details, JSON or CSV
  (Logging.Export) to the standard output or a file; following prints
  the last ten that match and then each new one as the service hands
  it over, until interrupted.
}
unit LogTool.Reading;

{$mode objfpc}
{$H+}

interface

uses
  LogTool.Options;

{ Exit statuses: 0, 1 (the service refused or is not there). }
function ShowRecords(const Options: TLogOptions): LongInt;
function FollowRecords(const Options: TLogOptions): LongInt;
function ExportRecords(const Options: TLogOptions): LongInt;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.LogRecords,
  Sys.Streams,
  Util.Messages,
  Logging.Client,
  Logging.Filters,
  Logging.Export,
  Logging.TimeRanges;

const
  PageSize = 256;

type
  TRecordSink = class
  private
    FStream: TStream;
    FOptions: TLogOptions;
  public
    constructor Create(const Options: TLogOptions; Stream: TStream);
    procedure Start;
    procedure Put(const LogRecord: TLogRecord);
  end;

constructor TRecordSink.Create(const Options: TLogOptions; Stream: TStream);
begin
  inherited Create;
  FOptions := Options;
  FStream := Stream;
end;

procedure TRecordSink.Start;
var
  Line: string;
begin
  if FOptions.Format <> ExportCsv then
    Exit;
  Line := CsvHeaderLine + #10;
  if FStream <> nil then
    FStream.WriteBuffer(Line[1], Length(Line))
  else
    WriteString(StandardOutput, Line);
end;

procedure TRecordSink.Put(const LogRecord: TLogRecord);
var
  Text: string;
  Offset: LongInt;
begin
  Offset := LocalOffsetAt(LogRecord.WallClockNanoseconds);
  if FOptions.Details and (FOptions.Format = ExportText) then
    Text := FormatRecordDetails(LogRecord, Offset) + #10
  else
    Text := FormatRecord(LogRecord, FOptions.Format, Offset);
  if FStream <> nil then
    FStream.WriteBuffer(Text[1], Length(Text))
  else
    WriteString(StandardOutput, Text);
end;

function Explain(Error: LongInt): LongInt;
begin
  if Error = ErrorNotFound then
    Report('the log service does not run')
  else if Error = ErrorNotPermitted then
    Report('not permitted (the Security channel is for administrators and log readers)')
  else
    Report(ErrorMessage(Error));
  Result := 1;
end;

{ Queries and hands every record (or the last LastCount) to Sink. }
function PrintQuery(Client: TLogClient; const Options: TLogOptions; Sink: TRecordSink; LastCount: LongInt): LongInt;
var
  Count: LongWord;
  First: LongWord;
  Records: TLogRecords;
  Index: LongInt;
begin
  Result := Client.Query(Options.Filter, Count);
  if Result <> ErrorNone then
    Exit;
  First := 0;
  if (LastCount > 0) and (Count > LongWord(LastCount)) then
    First := Count - LongWord(LastCount);
  while First < Count do
  begin
    Result := Client.Fetch(First, PageSize, Records);
    if (Result <> ErrorNone) or (Length(Records) = 0) then
      Break;
    for Index := 0 to High(Records) do
      Sink.Put(Records[Index]);
    Inc(First, Length(Records));
    FlushStream(StandardOutput);
  end;
end;

function ShowRecords(const Options: TLogOptions): LongInt;
var
  Client: TLogClient;
  Sink: TRecordSink;
  Error: LongInt;
begin
  Client := TLogClient.Create;
  Sink := TRecordSink.Create(Options, nil);
  try
    Sink.Start;
    Error := PrintQuery(Client, Options, Sink, Options.LastCount);
    FlushStream(StandardOutput);
    if Error <> ErrorNone then
      Exit(Explain(Error));
    Result := 0;
  finally
    Sink.Free;
    Client.Free;
  end;
end;

function FollowRecords(const Options: TLogOptions): LongInt;
var
  Client: TLogClient;
  Follower: TLogFollower;
  Sink: TRecordSink;
  Records: TLogRecords;
  Error: LongInt;
  Index: LongInt;
  LastCount: LongInt;
  Shown: TLogOptions;
begin
  Client := TLogClient.Create;
  Follower := TLogFollower.Create;
  Sink := TRecordSink.Create(Options, nil);
  try
    { Following first, so nothing falls between the two. }
    Error := Follower.Start(Options.Filter);
    if Error <> ErrorNone then
      Exit(Explain(Error));
    LastCount := Options.LastCount;
    if LastCount = 0 then
      LastCount := 10;
    Shown := Options;
    Shown.Filter.SortKey := SortByTime;
    Shown.Filter.Descending := False;
    Sink.Start;
    Error := PrintQuery(Client, Shown, Sink, LastCount);
    if Error <> ErrorNone then
      Exit(Explain(Error));
    WriteString(StandardOutput, '-- following --'#10);
    FlushStream(StandardOutput);
    repeat
      Error := Follower.Receive(-1, Records);
      if Error <> ErrorNone then
        Break;
      for Index := 0 to High(Records) do
        Sink.Put(Records[Index]);
      FlushStream(StandardOutput);
    until False;
    Report('the log service went away');
    Result := 1;
  finally
    Sink.Free;
    Follower.Free;
    Client.Free;
  end;
end;

function ExportRecords(const Options: TLogOptions): LongInt;
var
  Client: TLogClient;
  Sink: TRecordSink;
  Stream: TFileStream;
  Error: LongInt;
begin
  if Options.OutputPath = '' then
    Exit(ShowRecords(Options));
  try
    Stream := TFileStream.Create(Options.OutputPath, fmCreate);
  except
    on Problem: Exception do
    begin
      Report(Options.OutputPath + ': cannot be written');
      Exit(1);
    end;
  end;
  Client := TLogClient.Create;
  Sink := TRecordSink.Create(Options, Stream);
  try
    Sink.Start;
    Error := PrintQuery(Client, Options, Sink, Options.LastCount);
    if Error <> ErrorNone then
      Exit(Explain(Error));
    Result := 0;
  finally
    Sink.Free;
    Client.Free;
    Stream.Free;
  end;
end;

end.
