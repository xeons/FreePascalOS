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
  Console settings: echo and line editing, how reads wait, and the
  screen size. They work the same on every terminal: the console and
  pseudo-terminals (/dev/ptsN, a terminal window's), which programs are
  told are consoles too. The termio unit puts the Unix termios names on
  them.
}
unit Sys.Console;

{$mode objfpc}

interface

{ True if Handle is the console. }
function IsConsole(Handle: Int64): Boolean;
{ ConsoleMode* bits, or a negative error. }
function GetConsoleMode(Handle: Int64): Int64;
{ Sets the ConsoleMode* bits, and the default read limits with them. }
function SetConsoleMode(Handle: Int64; Mode: LongWord): LongInt;
{ How a read without line editing waits (ControlSetConsoleReadLimits):
  for at least Minimum characters, with a timeout in milliseconds (0:
  none) for the first (Minimum 0) or between characters. Set after the
  mode. }
function SetConsoleReadLimits(Handle: Int64; Minimum, TimeoutMilliseconds: LongWord): LongInt;
function GetConsoleReadLimits(Handle: Int64; out Minimum, TimeoutMilliseconds: LongWord): LongInt;
{ Throws away what was typed and not yet read. }
function FlushConsoleInput(Handle: Int64): LongInt;
procedure GetConsoleSize(Handle: Int64; out Rows, Columns: LongInt);
{ What the terminal's window shows (a terminal window tells its
  pseudo-terminal when it is resized). }
function SetConsoleSize(Handle: Int64; Rows, Columns: LongInt): LongInt;
{ N for the pseudo-terminal /dev/ptsN, -1 for the console (or a handle
  that is no terminal). }
function TerminalNumber(Handle: Int64): Int64;
{ The process group that Ctrl-C ends. }
function SetForegroundGroup(Handle: Int64; GroupId: Int64): LongInt;
function GetForegroundGroup(Handle: Int64): Int64;
{ True once for each Ctrl-C that was passed to the console's reader
  while it was not reading (see ControlTakePendingInterrupt). }
function TakePendingInterrupt(Handle: Int64): Boolean;

implementation

uses
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Errors;

function IsConsole(Handle: Int64): Boolean;
begin
  Result := KernelGetHandleKind(Handle) = HandleKindConsole;
end;

function GetConsoleMode(Handle: Int64): Int64;
begin
  Result := KernelControlHandle(Handle, ControlGetConsoleMode, 0);
end;

function SetConsoleMode(Handle: Int64; Mode: LongWord): LongInt;
begin
  Result := ErrorCodeOf(KernelControlHandle(Handle, ControlSetConsoleMode, Mode));
end;

function SetConsoleReadLimits(Handle: Int64; Minimum, TimeoutMilliseconds: LongWord): LongInt;
begin
  if (Minimum > ConsoleReadMinimumMask) or (TimeoutMilliseconds > ConsoleReadTimeoutLimit) then
    Exit(ErrorInvalidArgument);
  Result := ErrorCodeOf(KernelControlHandle(Handle, ControlSetConsoleReadLimits,
    QWord(Minimum) or (QWord(TimeoutMilliseconds) shl ConsoleReadTimeoutShift)));
end;

function GetConsoleReadLimits(Handle: Int64; out Minimum, TimeoutMilliseconds: LongWord): LongInt;
var
  Limits: Int64;
begin
  Minimum := 1;
  TimeoutMilliseconds := 0;
  Limits := KernelControlHandle(Handle, ControlGetConsoleReadLimits, 0);
  if Limits < 0 then
    Exit(ErrorCodeOf(Limits));
  Minimum := LongWord(Limits and ConsoleReadMinimumMask);
  TimeoutMilliseconds := LongWord(Limits shr ConsoleReadTimeoutShift);
  Result := ErrorNone;
end;

function FlushConsoleInput(Handle: Int64): LongInt;
begin
  Result := ErrorCodeOf(KernelControlHandle(Handle, ControlFlushConsoleInput, 0));
end;

function SetForegroundGroup(Handle: Int64; GroupId: Int64): LongInt;
begin
  Result := ErrorCodeOf(KernelControlHandle(Handle, ControlSetForegroundGroup, QWord(GroupId)));
end;

function GetForegroundGroup(Handle: Int64): Int64;
begin
  Result := KernelControlHandle(Handle, ControlGetForegroundGroup, 0);
end;

function TakePendingInterrupt(Handle: Int64): Boolean;
begin
  Result := KernelControlHandle(Handle, ControlTakePendingInterrupt, 0) = 1;
end;

procedure GetConsoleSize(Handle: Int64; out Rows, Columns: LongInt);
var
  Size: Int64;
begin
  Size := KernelControlHandle(Handle, ControlGetConsoleSize, 0);
  if Size < 0 then
  begin
    Rows := 24;
    Columns := 80;
    Exit;
  end;
  Rows := LongInt(Size shr 16);
  Columns := LongInt(Size and $FFFF);
end;

function SetConsoleSize(Handle: Int64; Rows, Columns: LongInt): LongInt;
begin
  Result := ErrorCodeOf(KernelControlHandle(Handle, ControlSetConsoleSize,
    (QWord(Rows) shl 16) or QWord(Columns)));
end;

function TerminalNumber(Handle: Int64): Int64;
begin
  Result := KernelControlHandle(Handle, ControlGetTerminalNumber, 0);
  if Result < 0 then
    Result := -1;
end;

end.
