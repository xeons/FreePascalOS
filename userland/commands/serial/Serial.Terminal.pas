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
  serial terminal and serial echo.

  The terminal waits on the standard input and the port together
  (CallWaitForHandles) and copies each to the other side: what is typed
  goes to the port as it is typed (the console's echo and line editing
  are off meanwhile, and Enter goes out as the carriage return a
  terminal sends, ConsoleModeKeepReturn, not as a line feed), what
  arrives is written to the standard output.
  Ctrl-] ends it, as does the end of a standard input that is not a
  terminal (once what it sent has gone out).

  Echo sends back everything that arrives, until Count bytes did (0: until
  the program is ended): the other end of a cable, or of QEMU's socket,
  sees its own bytes return.
}
unit Serial.Terminal;

{$mode objfpc}
{$H+}

interface

uses
  Sys.SerialPorts;

{ Returns the exit status. }
function RunTerminal(Port: TSerialPort): Integer;
function RunEcho(Port: TSerialPort; Count: QWord): Integer;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Console,
  Sys.Errors,
  Sys.Objects,
  Sys.Streams,
  Util.Messages;

const
  EndKey = #$1D; { Ctrl-] }
  BufferSize = 4096;

function WriteAll(Handle: Int64; const Text: string): Boolean;
var
  Written: Int64;
  Offset: Integer;
begin
  Offset := 1;
  while Offset <= Length(Text) do
  begin
    Written := KernelWrite(Handle, @Text[Offset], Length(Text) - Offset + 1);
    if Written <= 0 then
      Exit(False);
    Inc(Offset, Written);
  end;
  Result := True;
end;

{ Moves what was typed to the port; False once the terminal should end. }
function CopyInput(Port: TSerialPort): Boolean;
var
  Buffer: array[0..BufferSize - 1] of Char;
  Count: Int64;
  Text: string;
  EndAt: Integer;
begin
  Count := KernelRead(StandardInputHandle, @Buffer[0], SizeOf(Buffer));
  if Count <= 0 then
    Exit(False);
  SetString(Text, PChar(@Buffer[0]), Count);
  EndAt := Pos(EndKey, Text);
  if EndAt > 0 then
    SetLength(Text, EndAt - 1);
  if (Text <> '') and (Port.WriteText(Text) < 0) then
    Exit(False);
  Result := EndAt = 0;
end;

function CopyOutput(Port: TSerialPort): Boolean;
var
  Text: string;
begin
  Text := Port.ReadText(BufferSize);
  Result := (Text = '') or WriteAll(StandardOutputHandle, Text);
end;

function RunTerminal(Port: TSerialPort): Integer;
var
  OldMode: Int64;
  IsTerminal: Boolean;
  Handles: array[0..1] of Int64;
  Ready: Int64;
begin
  IsTerminal := IsConsole(StandardInputHandle);
  OldMode := -1;
  if IsTerminal then
  begin
    OldMode := GetConsoleMode(StandardInputHandle);
    SetConsoleMode(StandardInputHandle, ConsoleModeKeepReturn);
    PrintErrorStringLine(Format('Connected to %s; Ctrl-] ends.', [Port.Name]));
  end;
  { Reads take what came and never wait: the handles were ready. }
  Port.SetNonBlocking(True);
  Handles[0] := StandardInputHandle;
  Handles[1] := Port.Handle;
  Result := 0;
  repeat
    Ready := WaitForHandles(Handles, InfiniteWait);
    if Ready = 0 then
    begin
      if not CopyInput(Port) then
        Break;
    end
    else if Ready = 1 then
    begin
      if not CopyOutput(Port) then
      begin
        Result := 1;
        Break;
      end;
    end
    else
    begin
      ReportError(ErrorCodeOf(Ready), 'waiting');
      Result := 1;
      Break;
    end;
  until False;
  Port.SetNonBlocking(False);
  Port.Drain(2000);
  if IsTerminal and (OldMode >= 0) then
  begin
    SetConsoleMode(StandardInputHandle, LongWord(OldMode));
    PrintErrorStringLine('');
  end;
end;

function RunEcho(Port: TSerialPort; Count: QWord): Integer;
var
  Buffer: array[0..BufferSize - 1] of Byte;
  Wanted: LongWord;
  Received, Sent: Int64;
  Echoed: QWord;
begin
  Echoed := 0;
  while (Count = 0) or (Echoed < Count) do
  begin
    Wanted := SizeOf(Buffer);
    if (Count <> 0) and (Count - Echoed < Wanted) then
      Wanted := LongWord(Count - Echoed);
    Received := Port.Read(Buffer, Wanted);
    if Received < 0 then
    begin
      ReportError(ErrorCodeOf(Received), Port.Name);
      Exit(1);
    end;
    Sent := Port.Write(Buffer, Received);
    if Sent < 0 then
    begin
      ReportError(ErrorCodeOf(Sent), Port.Name);
      Exit(1);
    end;
    Inc(Echoed, Received);
  end;
  Port.Drain(InfiniteWait);
  Result := 0;
end;

end.
