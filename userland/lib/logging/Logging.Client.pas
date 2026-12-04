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
  Reading the system's log: a connection to the log service for the
  requests of Sys.LogProtocol other than writing (Sys.Logging writes).

    Client := TLogClient.Create;
    if Client.Connect = ErrorNone then
      if Client.Query(Filter, Count) = ErrorNone then
        Client.Fetch(0, 100, Records);

  A query's records stay with the connection, in the filter's order,
  for Fetch to page through (a list of 100 000 records asks only for
  the ones it shows). A TLogFollower is a connection of its own that
  hears new records as they are kept.

  Every call waits for the service's answer (at most ReplyTimeout) and
  returns ErrorNone or an error code (ErrorNotFound: the service does
  not run; ErrorNotPermitted: not for this user).
}
unit Logging.Client;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Sys.LogRecords,
  Sys.LogProtocol,
  Logging.Filters;

type
  TLogChannelInfo = record
    Name: string;
    RecordCount: QWord;
    Bytes: QWord;
    MaximumBytes: QWord;
    RetentionDays: LongWord;
    Flags: LongWord;
  end;
  TLogChannelInfos = array of TLogChannelInfo;

  TLogSourceInfo = record
    Name: string;
    Channel: string;
    Flags: LongWord;
  end;
  TLogSourceInfos = array of TLogSourceInfo;

  TLogClient = class
  private
    FChannel: Int64;
    FPortName: string;
    function Ask(Code: LongWord; const Payload: TBytes; out Reply: TBytes; out Header: TLogMessageHeader): LongInt;
    function AskSimple(Code: LongWord; const Payload: TBytes): LongInt;
  public
    constructor Create(const PortName: string = '');
    destructor Destroy; override;
    function Connect: LongInt;
    procedure Disconnect;
    function Connected: Boolean;
    { Count: how many records match; they are kept for Fetch. }
    function Query(const Filter: TLogFilter; out Count: LongWord): LongInt;
    { Records First to First + Count - 1 of the last query (fewer at its
      end), asking as many times as it takes. }
    function Fetch(First, Count: LongWord; out Records: TLogRecords): LongInt;
    function Channels(out Infos: TLogChannelInfos): LongInt;
    function Sources(out Infos: TLogSourceInfos): LongInt;
    function ClearChannel(const Channel: string): LongInt;
    function SetChannelLimits(const Channel: string; MaximumBytes: QWord; RetentionDays: LongWord): LongInt;
    function RegisterSource(const Source, Channel: string): LongInt;
    function SetSourceDebug(const Source: string; Enabled: Boolean): LongInt;
  end;

  TLogFollower = class
  private
    FChannel: Int64;
    FBuffer: TBytes;
  public
    destructor Destroy; override;
    { Connects and asks for the records matching Filter from now on. }
    function Start(const Filter: TLogFilter; const PortName: string = ''): LongInt;
    { Waits up to TimeoutMilliseconds (-1: for ever) for new records;
      ErrorNone with Records (perhaps none, after the time), or an
      error when the service went away. }
    function Receive(TimeoutMilliseconds: Int64; out Records: TLogRecords): LongInt;
    { The handle to wait on (readable when records came). }
    property Handle: Int64 read FChannel;
  end;

const
  ReplyTimeoutMilliseconds = 30000;

{ The records of a records message (after its header). }
function DecodeRecordList(Data: PByte; Count: LongWord; RecordCount: LongWord): TLogRecords;

implementation

uses
  Abi.SystemCalls,
  Sys.Errors,
  Sys.LogEncoding,
  Sys.Objects,
  Sys.Processes,
  Sys.Time;

const
  HeaderBytes = SizeOf(TLogMessageHeader);
  BusyPatienceMilliseconds = 3000;

function DecodeRecordList(Data: PByte; Count: LongWord; RecordCount: LongWord): TLogRecords;
var
  Position: LongWord;
  RecordLength: LongWord;
  Index: LongWord;
  Taken: LongInt;
begin
  Result := nil;
  SetLength(Result, RecordCount);
  Position := 0;
  Taken := 0;
  for Index := 1 to RecordCount do
  begin
    if Position + 4 > Count then
      Break;
    Move(Data[Position], RecordLength, 4);
    Inc(Position, 4);
    if Position + RecordLength > Count then
      Break;
    if DecodeLogRecord(@Data[Position], RecordLength, Result[Taken]) then
      Inc(Taken);
    Inc(Position, RecordLength);
  end;
  SetLength(Result, Taken);
end;

{ --- The client ---------------------------------------------------------------- }

constructor TLogClient.Create(const PortName: string);
begin
  inherited Create;
  FChannel := -1;
  FPortName := PortName;
  if FPortName = '' then
    FPortName := LogPortName;
end;

destructor TLogClient.Destroy;
begin
  Disconnect;
  inherited Destroy;
end;

{ A connection to Name, tried again for a while when the port is busy
  (connections wait to be accepted there: a burst of writers). }
function ConnectPatiently(const Name: string): Int64;
var
  Deadline: QWord;
begin
  Deadline := UptimeMilliseconds + BusyPatienceMilliseconds;
  repeat
    Result := ConnectPort(PChar(Name));
    if (Result <> -ErrorBusy) or (UptimeMilliseconds >= Deadline) then
      Exit;
    SleepMilliseconds(10);
  until False;
end;

function TLogClient.Connect: LongInt;
begin
  Disconnect;
  FChannel := ConnectPatiently(FPortName);
  if FChannel < 0 then
  begin
    Result := ErrorCodeOf(FChannel);
    FChannel := -1;
  end
  else
    Result := ErrorNone;
end;

procedure TLogClient.Disconnect;
begin
  if FChannel >= 0 then
    CloseHandle(FChannel);
  FChannel := -1;
end;

function TLogClient.Connected: Boolean;
begin
  Result := FChannel >= 0;
end;

function TLogClient.Ask(Code: LongWord; const Payload: TBytes; out Reply: TBytes;
  out Header: TLogMessageHeader): LongInt;
var
  Request: TBytes;
  ReplyLength: QWord;
begin
  Reply := nil;
  Header := Default(TLogMessageHeader);
  if FChannel < 0 then
  begin
    Result := Connect;
    if Result <> ErrorNone then
      Exit;
  end;
  Request := nil;
  SetLength(Request, HeaderBytes + Length(Payload));
  Header.Code := Code;
  Move(Header, Request[0], HeaderBytes);
  if Length(Payload) > 0 then
    Move(Payload[0], Request[HeaderBytes], Length(Payload));
  SetLength(Reply, LogMessageCapacity);
  Result := CallChannel(FChannel, @Request[0], Length(Request), @Reply[0], Length(Reply), ReplyLength,
    ReplyTimeoutMilliseconds);
  if Result <> ErrorNone then
  begin
    Disconnect;
    Exit;
  end;
  if ReplyLength < HeaderBytes then
    Exit(ErrorIo);
  Move(Reply[0], Header, HeaderBytes);
  SetLength(Reply, ReplyLength);
  Reply := Copy(Reply, HeaderBytes, ReplyLength - HeaderBytes);
  Result := Header.Status;
end;

function TLogClient.AskSimple(Code: LongWord; const Payload: TBytes): LongInt;
var
  Reply: TBytes;
  Header: TLogMessageHeader;
begin
  Result := Ask(Code, Payload, Reply, Header);
end;

function TLogClient.Query(const Filter: TLogFilter; out Count: LongWord): LongInt;
var
  Reply: TBytes;
  Header: TLogMessageHeader;
begin
  Count := 0;
  Result := Ask(LogRequestQuery, EncodeFilter(Filter), Reply, Header);
  if Result = ErrorNone then
    Count := Header.Count;
end;

function TLogClient.Fetch(First, Count: LongWord; out Records: TLogRecords): LongInt;
var
  Writer: TLogByteWriter;
  Reply: TBytes;
  Header: TLogMessageHeader;
  Part: TLogRecords;
  Index: LongInt;
  Have: LongInt;
begin
  Records := nil;
  Result := ErrorNone;
  while Count > 0 do
  begin
    StartWriter(Writer, 8);
    PutLongWord(Writer, First);
    PutLongWord(Writer, Count);
    Result := Ask(LogRequestFetch, WrittenBytes(Writer), Reply, Header);
    if Result <> ErrorNone then
      Exit;
    if Header.Count = 0 then
      Exit;
    Part := DecodeRecordList(@Reply[0], Length(Reply), Header.Count);
    Have := Length(Records);
    SetLength(Records, Have + Length(Part));
    for Index := 0 to High(Part) do
      Records[Have + Index] := Part[Index];
    Inc(First, Header.Count);
    if Header.Count >= Count then
      Break;
    Dec(Count, Header.Count);
    if (Header.Flags and LogFlagMore) = 0 then
      Break;
  end;
end;

function TLogClient.Channels(out Infos: TLogChannelInfos): LongInt;
var
  Reply: TBytes;
  Header: TLogMessageHeader;
  Reader: TLogByteReader;
  Index: LongInt;
begin
  Infos := nil;
  Result := Ask(LogRequestChannels, nil, Reply, Header);
  if Result <> ErrorNone then
    Exit;
  StartReader(Reader, PByte(Reply), Length(Reply));
  SetLength(Infos, Header.Count);
  for Index := 0 to LongInt(Header.Count) - 1 do
  begin
    Infos[Index].Name := TakeText(Reader, LogMaximumNameBytes);
    Infos[Index].RecordCount := TakeQWord(Reader);
    Infos[Index].Bytes := TakeQWord(Reader);
    Infos[Index].MaximumBytes := TakeQWord(Reader);
    Infos[Index].RetentionDays := TakeLongWord(Reader);
    Infos[Index].Flags := TakeLongWord(Reader);
  end;
  if Reader.Failed then
    Result := ErrorIo;
end;

function TLogClient.Sources(out Infos: TLogSourceInfos): LongInt;
var
  Reply: TBytes;
  Header: TLogMessageHeader;
  Reader: TLogByteReader;
  Index: LongInt;
begin
  Infos := nil;
  Result := Ask(LogRequestSources, nil, Reply, Header);
  if Result <> ErrorNone then
    Exit;
  StartReader(Reader, PByte(Reply), Length(Reply));
  SetLength(Infos, Header.Count);
  for Index := 0 to LongInt(Header.Count) - 1 do
  begin
    Infos[Index].Name := TakeText(Reader, LogMaximumNameBytes);
    Infos[Index].Channel := TakeText(Reader, LogMaximumNameBytes);
    Infos[Index].Flags := TakeLongWord(Reader);
  end;
  if Reader.Failed then
    Result := ErrorIo;
end;

function TLogClient.ClearChannel(const Channel: string): LongInt;
var
  Writer: TLogByteWriter;
begin
  StartWriter(Writer, 64);
  PutText(Writer, Channel, LogMaximumNameBytes);
  Result := AskSimple(LogRequestClear, WrittenBytes(Writer));
end;

function TLogClient.SetChannelLimits(const Channel: string; MaximumBytes: QWord; RetentionDays: LongWord): LongInt;
var
  Writer: TLogByteWriter;
begin
  StartWriter(Writer, 64);
  PutText(Writer, Channel, LogMaximumNameBytes);
  PutQWord(Writer, MaximumBytes);
  PutLongWord(Writer, RetentionDays);
  Result := AskSimple(LogRequestSetChannel, WrittenBytes(Writer));
end;

function TLogClient.RegisterSource(const Source, Channel: string): LongInt;
var
  Writer: TLogByteWriter;
begin
  StartWriter(Writer, 64);
  PutText(Writer, Source, LogMaximumNameBytes);
  PutText(Writer, Channel, LogMaximumNameBytes);
  Result := AskSimple(LogRequestRegisterSource, WrittenBytes(Writer));
end;

function TLogClient.SetSourceDebug(const Source: string; Enabled: Boolean): LongInt;
var
  Writer: TLogByteWriter;
begin
  StartWriter(Writer, 64);
  PutText(Writer, Source, LogMaximumNameBytes);
  PutByte(Writer, Ord(Enabled));
  Result := AskSimple(LogRequestSetSourceDebug, WrittenBytes(Writer));
end;

{ --- Following ------------------------------------------------------------------- }

destructor TLogFollower.Destroy;
begin
  if FChannel >= 0 then
    CloseHandle(FChannel);
  inherited Destroy;
end;

function TLogFollower.Start(const Filter: TLogFilter; const PortName: string): LongInt;
var
  Name: string;
  Request: TBytes;
  Payload: TBytes;
  Header: TLogMessageHeader;
  Reply: TLogMessageHeader;
  ReplyLength: QWord;
begin
  Name := PortName;
  if Name = '' then
    Name := LogPortName;
  FChannel := ConnectPatiently(Name);
  if FChannel < 0 then
  begin
    Result := ErrorCodeOf(FChannel);
    FChannel := -1;
    Exit;
  end;
  Payload := EncodeFilter(Filter);
  Header := Default(TLogMessageHeader);
  Header.Code := LogRequestFollow;
  Request := nil;
  SetLength(Request, HeaderBytes + Length(Payload));
  Move(Header, Request[0], HeaderBytes);
  Move(Payload[0], Request[HeaderBytes], Length(Payload));
  Result := CallChannel(FChannel, @Request[0], Length(Request), @Reply, SizeOf(Reply), ReplyLength,
    ReplyTimeoutMilliseconds);
  if (Result = ErrorNone) and (ReplyLength < HeaderBytes) then
    Result := ErrorIo;
  if Result = ErrorNone then
    Result := Reply.Status;
  SetLength(FBuffer, LogMessageCapacity);
end;

function TLogFollower.Receive(TimeoutMilliseconds: Int64; out Records: TLogRecords): LongInt;
var
  Length: QWord;
  NoHandles: array[0..0] of Int64;
  HandleCount: QWord;
  Header: TLogMessageHeader;
begin
  Records := nil;
  if FChannel < 0 then
    Exit(ErrorBrokenPipe);
  Result := WaitForMessage(FChannel, @FBuffer[0], System.Length(FBuffer), Length, NoHandles, HandleCount,
    TimeoutMilliseconds);
  if (Result = ErrorTimedOut) or (Result = ErrorWouldBlock) then
    Exit(ErrorNone);
  if Result <> ErrorNone then
    Exit;
  if Length < HeaderBytes then
    Exit(ErrorNone);
  Move(FBuffer[0], Header, HeaderBytes);
  if Header.Code = LogMessageRecords then
    Records := DecodeRecordList(@FBuffer[HeaderBytes], Length - HeaderBytes, Header.Count);
end;

end.
