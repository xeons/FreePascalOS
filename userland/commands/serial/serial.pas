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
  serial - list, set up and talk to serial ports

  serial [list]
  serial show PORT
  serial set PORT SETTINGS...
  serial send [-n] PORT TEXT...
  serial terminal PORT [SETTINGS...]
  serial echo [-c COUNT] PORT [SETTINGS...]
  serial break PORT [MILLISECONDS]

  PORT is serial1, serial2... (or /dev/serial1); serial0 is the
  console's, which the kernel keeps. SETTINGS are words like 115200,
  8N1 (data bits, parity N/O/E/M/S, stop bits 1/1.5/2), rtscts and
  noflow; a port keeps its settings from one program to the next.
  "send" writes the text and a newline (not with -n); "terminal" types
  into the port and shows what comes back until Ctrl-]; "echo" sends
  back what arrives (COUNT bytes, or until ended); "break" holds the
  line at space for MILLISECONDS (250).

  The pieces are in userland/commands/serial (Serial.*).
}
program serial;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Sys.Errors,
  Sys.Streams,
  Sys.SerialPorts,
  Sys.SerialSettingsText,
  Util.CommandLine,
  Util.Messages,
  Util.Numbers,
  Serial.Listing,
  Serial.Terminal;

const
  Usage = 'Usage: serial [list]'#10 +
    '  or:  serial show PORT'#10 +
    '  or:  serial set PORT SETTINGS...'#10 +
    '  or:  serial send [-n] PORT TEXT...'#10 +
    '  or:  serial terminal PORT [SETTINGS...]'#10 +
    '  or:  serial echo [-c COUNT] PORT [SETTINGS...]'#10 +
    '  or:  serial break PORT [MILLISECONDS]'#10 +
    'List the serial ports, change a port''s settings, or send, receive and echo'#10 +
    'through it. PORT is serial1, serial2... SETTINGS are words like 115200, 8N1'#10 +
    '(data bits, parity N/O/E/M/S, stop bits 1/1.5/2), rtscts and noflow.'#10 +
    #10 +
    '  -n           send: no newline after the text'#10 +
    '  -c COUNT     echo: end after COUNT bytes'#10;

  OptionNoNewline = 1;
  OptionCount = 2;

var
  CommandLine: TCommandLine;
  NoNewline: Boolean;
  EchoCount: QWord;

{ Operands from Index on, joined by spaces. }
function OperandsFrom(Index: Integer): string;
begin
  Result := '';
  while Index < CommandLine.OperandCount do
  begin
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + CommandLine.Operands[Index];
    Inc(Index);
  end;
end;

{ Opens operand 1 as a port for data; ends the program if it cannot. }
function OpenPort: TSerialPort;
var
  Error: LongInt;
  Name: string;
begin
  if CommandLine.OperandCount < 2 then
    FailWithUsageHint('a port is needed');
  Name := CommandLine.Operands[1];
  Result := TSerialPort.Create;
  Error := Result.Open(Name);
  if Error = ErrorNone then
    Exit;
  Result.Free;
  if (Error = ErrorBusy) and (ExtractFileName(SerialPortPath(Name)) = 'serial0') then
    Fail(1, Name + ': the console''s port, kept by the kernel');
  FailWithError(1, Error, Name);
end;

{ Applies SETTINGS from operand Index on; ends the program if they are
  wrong or the port refuses them. }
procedure ApplySettings(Port: TSerialPort; Index: Integer);
var
  Settings: TSerialLineSettings;
  ErrorText: string;
  Error: LongInt;
begin
  if Index >= CommandLine.OperandCount then
    Exit;
  Error := Port.GetSettings(Settings);
  if Error <> ErrorNone then
    FailWithError(1, Error, Port.Name);
  if not ParseSerialSettingsText(OperandsFrom(Index), Settings, ErrorText) then
    Fail(1, ErrorText);
  Error := Port.SetSettings(Settings);
  if Error = ErrorUnsupported then
    Fail(1, Port.Name + ': the port cannot do ' + FormatSerialSettingsText(Settings));
  if Error <> ErrorNone then
    FailWithError(1, Error, Port.Name);
end;

function SetCommand: Integer;
var
  Port: TSerialPort;
  Settings: TSerialLineSettings;
begin
  Port := OpenPort;
  try
    ApplySettings(Port, 2);
    if Port.GetSettings(Settings) = ErrorNone then
      PrintStringLine(Port.Name + ': ' + FormatSerialSettingsText(Settings));
    Result := 0;
  finally
    Port.Free;
  end;
end;

function SendCommand: Integer;
var
  Port: TSerialPort;
  Text: string;
  Written: Int64;
begin
  Port := OpenPort;
  try
    Text := OperandsFrom(2);
    if not NoNewline then
      Text := Text + #10;
    Written := Port.WriteText(Text);
    if Written < 0 then
      FailWithError(1, ErrorCodeOf(Written), Port.Name);
    Port.Drain(InfiniteWait);
    Result := 0;
  finally
    Port.Free;
  end;
end;

function TerminalCommand: Integer;
var
  Port: TSerialPort;
begin
  Port := OpenPort;
  try
    ApplySettings(Port, 2);
    Result := RunTerminal(Port);
  finally
    Port.Free;
  end;
end;

function EchoCommand: Integer;
var
  Port: TSerialPort;
begin
  Port := OpenPort;
  try
    ApplySettings(Port, 2);
    Result := RunEcho(Port, EchoCount);
  finally
    Port.Free;
  end;
end;

function BreakCommand: Integer;
var
  Port: TSerialPort;
  Milliseconds: QWord;
  Error: LongInt;
begin
  Milliseconds := 250;
  if (CommandLine.OperandCount > 2) and
     (not ParseUnsignedDecimal(CommandLine.Operands[2], Milliseconds) or (Milliseconds > 60000)) then
    FailWithUsageHint('not a time in milliseconds (up to 60000): ' + CommandLine.Operands[2]);
  Port := OpenPort;
  try
    Error := Port.SendBreak(Milliseconds);
    if Error <> ErrorNone then
      FailWithError(1, Error, Port.Name);
    Result := 0;
  finally
    Port.Free;
  end;
end;

var
  Code: Integer;
  Value: string;
  Command: string;
  Status: Integer;
begin
  NoNewline := False;
  EchoCount := 0;
  CommandLine := TCommandLine.Create([CommandOption('n', '', False, OptionNoNewline),
    CommandOption('c', 'count', True, OptionCount)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionNoNewline:
        NoNewline := True;
      OptionCount:
        if not ParseUnsignedDecimal(Value, EchoCount) then
          FailWithUsageHint('not a count: ' + Value);
    end;
  if CommandLine.OperandCount = 0 then
    Command := 'list'
  else
    Command := CommandLine.Operands[0];
  if Command = 'list' then
    Status := ListPorts
  else if Command = 'show' then
  begin
    if CommandLine.OperandCount < 2 then
      FailWithUsageHint('a port is needed');
    Status := ShowPort(CommandLine.Operands[1]);
  end
  else if Command = 'set' then
    Status := SetCommand
  else if Command = 'send' then
    Status := SendCommand
  else if Command = 'terminal' then
    Status := TerminalCommand
  else if Command = 'echo' then
    Status := EchoCommand
  else if Command = 'break' then
    Status := BreakCommand
  else
  begin
    FailWithUsageHint('unknown command: ' + Command);
    Status := 1;
  end;
  CommandLine.Free;
  Halt(Status);
end.
