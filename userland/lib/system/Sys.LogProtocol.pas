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
  Talking to the log service (userland/system/logservice), which serves
  the port "log" (LOG_SERVICE_PORT in the environment names another,
  for tests).

  Every message on a connection starts with a TLogMessageHeader; what
  follows depends on its Code. The kernel tells the service who
  connected (CallGetChannelPeer: the process, its user, session and
  program), and that, not anything a message says, is what a record is
  written as.

    LogRequestSubmit      Count records, each a 32-bit length and the
                          record's binary form (Sys.LogRecords). Not
                          answered: a writer never waits.
    LogRequestQuery       a filter (liblogging's Logging.Filters):
                          answered with Count, the number of records
                          that match; they are kept on the connection
                          for LogRequestFetch, in the filter's order.
    LogRequestFetch       First and Count (32 bits each): answered with
                          as many of the query's records from First on
                          as fit in a message (Flags: LogFlagMore if
                          there are more of the Count asked for).
    LogRequestFollow      a filter: answered once, then every new
                          record that matches and the caller may read
                          comes as a LogMessageRecords message, until
                          the connection is closed. A connection that
                          follows asks nothing else.
    LogRequestChannels    answered with Count channels: name, records,
                          bytes, the size limit (64 bits each, bytes),
                          the retention (days, 32 bits), flags
                          (LogChannelFlag*).
    LogRequestSources     answered with Count sources: name, channel,
                          flags (LogSourceFlag*).
    LogRequestClear       a channel's name: every record of it goes
                          (administrators).
    LogRequestSetChannel  name, size limit (64 bits), retention days (32
                          bits): kept in the settings (administrators).
    LogRequestRegisterSource  a source's name and its channel: the
                          source is the caller's user's from then on.
    LogRequestSetSourceDebug  a source's name and a byte: its debug
                          records are kept (1) or dropped (0)
                          (administrators).

  Answers carry Status: ErrorNone, ErrorNotPermitted (not for this
  caller), ErrorNotFound (no such channel or source), ErrorExists (the
  source is another user's), ErrorInvalidArgument.
}
unit Sys.LogProtocol;

{$mode objfpc}
{$H+}

interface

const
  LogServicePortName = 'log';
  { Names another port (a second service in a test). }
  LogServicePortVariable = 'LOG_SERVICE_PORT';

  LogRequestSubmit = 1;
  LogRequestQuery = 2;
  LogRequestFetch = 3;
  LogRequestFollow = 4;
  LogRequestChannels = 5;
  LogRequestSources = 6;
  LogRequestClear = 7;
  LogRequestSetChannel = 8;
  LogRequestRegisterSource = 9;
  LogRequestSetSourceDebug = 10;
  { From the service: records a follower asked for. }
  LogMessageRecords = 100;
  { From the service: the answer to a request. }
  LogMessageReply = 101;

  { TLogMessageHeader.Flags of a fetch's answer. }
  LogFlagMore = $01;

  { A channel's flags. }
  { Kept in memory only (the disk could not be written). }
  LogChannelFlagVolatile = $01;
  { The caller may read every record of it (not only its own). }
  LogChannelFlagReadable = $02;
  { One of the system's own (System, Security, Application, Setup). }
  LogChannelFlagBuiltIn = $04;
  { The caller may read its own records of it only. }
  LogChannelFlagOwnRecords = $08;

  { A source's flags. }
  LogSourceFlagDebug = $01;
  { Registered (its channel and owner are remembered). }
  LogSourceFlagRegistered = $02;

  { The largest message: the kernel's limit for a channel message. }
  LogMessageCapacity = 16 * 1024;

type
  TLogMessageHeader = packed record
    Code: LongWord;
    Status: LongInt;
    Count: LongWord;
    Flags: LongWord;
  end;
  PLogMessageHeader = ^TLogMessageHeader;

{ The port the writers and readers of this process talk to: "log", or
  what LOG_SERVICE_PORT says. }
function LogPortName: string;

implementation

uses
  Sys.Environment;

function LogPortName: string;
begin
  Result := GetVariable(LogServicePortVariable);
  if Result = '' then
    Result := LogServicePortName;
end;

end.
