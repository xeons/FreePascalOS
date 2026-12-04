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
  log channels, sources, clear, limits, write, register and debug: the
  requests to the log service other than reading records.

    channels   NAME  RECORDS  SIZE / LIMIT  RETENTION  [volatile] [own records only]
    sources    NAME  CHANNEL  [registered] [debug]
}
unit LogTool.Administration;

{$mode objfpc}
{$H+}

interface

uses
  LogTool.Options;

function ListChannels: LongInt;
function ListSources: LongInt;
function ClearChannel(const Options: TLogOptions): LongInt;
function ShowOrSetLimits(const Options: TLogOptions): LongInt;
function WriteRecord(const Options: TLogOptions): LongInt;
function RegisterSource(const Options: TLogOptions): LongInt;
function SwitchDebug(const Options: TLogOptions): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.LogProtocol,
  Sys.LogRecords,
  Sys.Logging,
  Sys.Streams,
  Util.Messages,
  Logging.Client;

function Explain(Error: LongInt): LongInt;
begin
  if Error = ErrorNotFound then
    Report('no such channel or source, or the log service does not run')
  else if Error = ErrorNotPermitted then
    Report('not permitted (administrators only)')
  else if Error = ErrorExists then
    Report('the source is another user''s')
  else
    Report(ErrorMessage(Error));
  Result := 1;
end;

function SizeText(Bytes: QWord): string;
begin
  if Bytes >= 1024 * 1024 then
    Result := Format('%.1f MiB', [Bytes / (1024 * 1024)])
  else if Bytes >= 1024 then
    Result := Format('%.1f KiB', [Bytes / 1024])
  else
    Result := Format('%d B', [Bytes]);
end;

function RetentionText(Days: LongWord): string;
begin
  if Days = 0 then
    Result := 'while there is room'
  else
    Result := Format('%d days', [Days]);
end;

function ListChannels: LongInt;
var
  Client: TLogClient;
  Infos: TLogChannelInfos;
  Error: LongInt;
  Index: LongInt;
  Notes: string;
begin
  Client := TLogClient.Create;
  try
    Error := Client.Channels(Infos);
    if Error <> ErrorNone then
      Exit(Explain(Error));
    for Index := 0 to High(Infos) do
    begin
      Notes := '';
      if (Infos[Index].Flags and LogChannelFlagVolatile) <> 0 then
        Notes := Notes + ' [volatile]';
      if (Infos[Index].Flags and LogChannelFlagReadable) = 0 then
        Notes := Notes + ' [own records only]';
      PrintStringLine(Format('%-12s %8d records  %10s of %-10s  %s%s', [Infos[Index].Name, Infos[Index].RecordCount,
        SizeText(Infos[Index].Bytes), SizeText(Infos[Index].MaximumBytes), RetentionText(Infos[Index].RetentionDays),
        Notes]));
    end;
    Result := 0;
  finally
    Client.Free;
  end;
end;

function ListSources: LongInt;
var
  Client: TLogClient;
  Infos: TLogSourceInfos;
  Error: LongInt;
  Index: LongInt;
  Notes: string;
begin
  Client := TLogClient.Create;
  try
    Error := Client.Sources(Infos);
    if Error <> ErrorNone then
      Exit(Explain(Error));
    for Index := 0 to High(Infos) do
    begin
      Notes := '';
      if (Infos[Index].Flags and LogSourceFlagRegistered) <> 0 then
        Notes := Notes + ' registered';
      if (Infos[Index].Flags and LogSourceFlagDebug) <> 0 then
        Notes := Notes + ' debug';
      PrintStringLine(Format('%-16s %-12s%s', [Infos[Index].Name, Infos[Index].Channel, Notes]));
    end;
    Result := 0;
  finally
    Client.Free;
  end;
end;

function OneOperand(const Options: TLogOptions; const What: string): string;
begin
  if Length(Options.Operands) <> 1 then
    FailWithUsageHint('give one ' + What);
  Result := Options.Operands[0];
end;

function ClearChannel(const Options: TLogOptions): LongInt;
var
  Client: TLogClient;
  Error: LongInt;
begin
  Client := TLogClient.Create;
  try
    Error := Client.ClearChannel(OneOperand(Options, 'channel'));
    if Error <> ErrorNone then
      Exit(Explain(Error));
    Result := 0;
  finally
    Client.Free;
  end;
end;

function ShowOrSetLimits(const Options: TLogOptions): LongInt;
var
  Client: TLogClient;
  Infos: TLogChannelInfos;
  Error: LongInt;
  Index: LongInt;
  Name: string;
  MaximumBytes: QWord;
  RetentionDays: LongWord;
  Found: Boolean;
begin
  Name := OneOperand(Options, 'channel');
  Client := TLogClient.Create;
  try
    Error := Client.Channels(Infos);
    if Error <> ErrorNone then
      Exit(Explain(Error));
    Found := False;
    MaximumBytes := 0;
    RetentionDays := 0;
    for Index := 0 to High(Infos) do
      if SameText(Infos[Index].Name, Name) then
      begin
        Found := True;
        Name := Infos[Index].Name;
        MaximumBytes := Infos[Index].MaximumBytes;
        RetentionDays := Infos[Index].RetentionDays;
      end;
    if not Found then
      Exit(Explain(ErrorNotFound));
    if (Options.MaximumBytes < 0) and (Options.RetentionDays < 0) then
    begin
      PrintStringLine(Format('%s keeps %s for %s', [Name, SizeText(MaximumBytes), RetentionText(RetentionDays)]));
      Exit(0);
    end;
    if Options.MaximumBytes >= 0 then
      MaximumBytes := Options.MaximumBytes;
    if Options.RetentionDays >= 0 then
      RetentionDays := Options.RetentionDays;
    Error := Client.SetChannelLimits(Name, MaximumBytes, RetentionDays);
    if Error = ErrorInvalidArgument then
    begin
      Report('a channel keeps 256 KiB at least, and at most 36500 days');
      Exit(1);
    end;
    if Error <> ErrorNone then
      Exit(Explain(Error));
    Result := 0;
  finally
    Client.Free;
  end;
end;

function WriteRecord(const Options: TLogOptions): LongInt;
var
  LogRecord: TLogRecord;
  Field: LongInt;
  Message: string;
  Index: LongInt;
  Source: string;
begin
  if Length(Options.Operands) = 0 then
    FailWithUsageHint('give the message');
  Message := '';
  for Index := 0 to High(Options.Operands) do
  begin
    if Index > 0 then
      Message := Message + ' ';
    Message := Message + Options.Operands[Index];
  end;
  Source := Options.Source;
  if Source = '' then
    Source := 'log';
  if Options.RepeatCount <= 1 then
    LogToChannel(Options.Channel, Source, Options.Severity, Options.EventId, Message, Options.Fields)
  else
    for Index := 1 to Options.RepeatCount do
    begin
      LogRecord := NewLogRecord(Source, Message, Options.Severity);
      LogRecord.Channel := Options.Channel;
      LogRecord.EventId := Options.EventId;
      Field := 0;
      while Field + 1 <= High(Options.Fields) do
      begin
        AddLogField(LogRecord, Options.Fields[Field], Options.Fields[Field + 1]);
        Inc(Field, 2);
      end;
      AddLogField(LogRecord, 'Copy', IntToStr(Index));
      QueueLogRecord(LogRecord);
      { Handed over in batches (as many to a message as fit): the queue
        holds a thousand. }
      if Index mod 500 = 0 then
        FlushLog(10000);
    end;
  if not FlushLog(10000) then
  begin
    Report('the log service did not take the record (it is kept for when it runs)');
    Exit(1);
  end;
  Result := 0;
end;

function RegisterSource(const Options: TLogOptions): LongInt;
var
  Client: TLogClient;
  Error: LongInt;
  Channel: string;
begin
  if (Length(Options.Operands) < 1) or (Length(Options.Operands) > 2) then
    FailWithUsageHint('give a source and perhaps its channel');
  Channel := ChannelApplication;
  if Length(Options.Operands) = 2 then
    Channel := Options.Operands[1];
  Client := TLogClient.Create;
  try
    Error := Client.RegisterSource(Options.Operands[0], Channel);
    if Error <> ErrorNone then
      Exit(Explain(Error));
    Result := 0;
  finally
    Client.Free;
  end;
end;

function SwitchDebug(const Options: TLogOptions): LongInt;
var
  Client: TLogClient;
  Error: LongInt;
  Enabled: Boolean;
begin
  if Length(Options.Operands) <> 2 then
    FailWithUsageHint('give a source and on or off');
  if SameText(Options.Operands[1], 'on') then
    Enabled := True
  else if SameText(Options.Operands[1], 'off') then
    Enabled := False
  else
    FailWithUsageHint('on or off, not ' + Options.Operands[1]);
  Client := TLogClient.Create;
  try
    Error := Client.SetSourceDebug(Options.Operands[0], Enabled);
    if Error <> ErrorNone then
      Exit(Explain(Error));
    Result := 0;
  finally
    Client.Free;
  end;
end;

end.
