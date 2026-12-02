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
  termiotest - checks the termio unit and the terminal's raw reading

  termiotest

  Run by coretest. Starts a copy of itself on a pseudo-terminal
  (--child) and types to it through the master side, as a person at a
  terminal window would. The copy checks what a full-screen program
  needs: IsATTY and TTYName, the settings TCGetAttr reports at first,
  raw mode (CFMakeRaw and TCSetAttr): a key read without Enter, Enter
  read as a carriage return; reads that do not wait (VMIN 0, VTIME 0)
  and that wait a while (VTIME); an escape sequence read whole and
  Escape alone told from it by a timeout; TCFlush throwing typed input
  away; setting the mode putting the default read limits back; the
  window size and a new one; and the settings given back at the end.

  The copy says "step NAME" when it waits for input and prints a line
  for each check, which this program passes on; the exit status is 1 if
  any check failed.
}
program TermioTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  termio,
  Abi.SystemCalls,
  Sys.Console,
  Sys.Files,
  Sys.Kernel,
  Sys.Objects,
  Sys.Processes,
  Sys.PseudoTerminals,
  Sys.Streams,
  Sys.Time;

const
  ProgramPath = '/bin/termiotest';
  ChildTimeout = 10000;
  KeyEscape = #27;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Say(const Text: string);
begin
  WriteString(StandardOutput, Format('%s'#10, [PChar(Text)]));
  FlushStream(StandardOutput);
end;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    Say('termiotest: pass: ' + Name)
  else
  begin
    Say('termiotest: FAIL: ' + Name);
    Inc(Failures);
  end;
end;

{ --- The copy on the terminal ------------------------------------------ }

{ Reads what is there from standard input as the read limits say; the
  text, and how long it took. }
function ReadKeys(out Elapsed: QWord): string;
var
  Buffer: array[0..15] of Char;
  Got: Int64;
  Started: QWord;
begin
  Started := UptimeMilliseconds;
  Got := ReadFile(StandardInputHandle, @Buffer[0], SizeOf(Buffer));
  Elapsed := UptimeMilliseconds - Started;
  if Got <= 0 then
    Exit('');
  SetString(Result, PChar(@Buffer[0]), Got);
end;

function ReadKeysNow: string;
var
  Elapsed: QWord;
begin
  Result := ReadKeys(Elapsed);
end;

function SetLimits(var Settings: Termios; Minimum, Tenths: Byte): Boolean;
begin
  Settings.c_cc[VMIN] := Minimum;
  Settings.c_cc[VTIME] := Tenths;
  Result := TCSetAttr(StandardInputHandle, TCSANOW, Settings) = 0;
end;

procedure CheckIdentity;
var
  ReadEnd: Int64;
  WriteEnd: Int64;
begin
  Check('standard input is a terminal', IsATTY(StandardInputHandle) = 1);
  Check('and so is Output', IsATTY(Output) = 1);
  CreatePipe(ReadEnd, WriteEnd);
  Check('a pipe is not', (IsATTY(cint(ReadEnd)) = 0) and (TCDrain(cint(ReadEnd)) = -1) and
    (TermioLastError = ErrorUnsupported));
  CloseFile(ReadEnd);
  CloseFile(WriteEnd);
  Check('its name is /dev/ptsN', Pos('/dev/pts', TTYName(StandardInputHandle)) = 1);
end;

procedure CheckFirstSettings(out Settings: Termios);
var
  Size: TWinSize;
begin
  Check('the settings can be read', TCGetAttr(StandardInputHandle, Settings) = 0);
  Check('line editing, echo and the signal keys are on', (Settings.c_lflag and (ICANON or ECHO or ISIG)) =
    (ICANON or ECHO or ISIG));
  Check('Enter reads as a line feed', (Settings.c_iflag and ICRNL) <> 0);
  Check('the window size', (TCGetWinSize(StandardInputHandle, Size) = 0) and (Size.ws_row = 25) and
    (Size.ws_col = 80));
end;

procedure CheckRawKeys(var Raw: Termios);
var
  Again: Termios;
begin
  CFMakeRaw(Raw);
  Check('raw mode is set', TCSetAttr(StandardInputHandle, TCSAFLUSH, Raw) = 0);
  Check('and read back', (TCGetAttr(StandardInputHandle, Again) = 0) and
    ((Again.c_lflag and (ICANON or ECHO or ISIG)) = 0) and ((Again.c_iflag and ICRNL) = 0) and
    (Again.c_cc[VMIN] = 1) and (Again.c_cc[VTIME] = 0));
  Say('step key');
  Check('a key is read without Enter', ReadKeysNow = 'a');
  Say('step return');
  Check('Enter reads as a carriage return', ReadKeysNow = #13);
end;

procedure CheckTimedReads(var Raw: Termios);
var
  Elapsed: QWord;
  Got: string;
begin
  SetLimits(Raw, 0, 0);
  Got := ReadKeys(Elapsed);
  Check('with VMIN 0 and VTIME 0 a read does not wait', (Got = '') and (Elapsed < 200));
  SetLimits(Raw, 0, 3);
  Got := ReadKeys(Elapsed);
  Check('with VTIME 3 and nothing typed a read gives nothing after 0.3 s', (Got = '') and (Elapsed >= 250) and
    (Elapsed < 2000));

  SetLimits(Raw, 1, 1);
  Say('step sequence');
  Check('an escape sequence is read whole', ReadKeysNow = KeyEscape + '[A');
  Say('step escape');
  Check('Escape alone is read alone', ReadKeysNow = KeyEscape);
  SetLimits(Raw, 0, 1);
  Got := ReadKeys(Elapsed);
  Check('and nothing follows it within the timeout', Got = '');
end;

procedure CheckFlush(var Raw: Termios);
var
  Minimum: LongWord;
  Timeout: LongWord;
begin
  Say('step flush');
  WaitForHandle(StandardInputHandle, ChildTimeout);
  SleepMilliseconds(200);
  Check('typed input is thrown away', TCFlush(StandardInputHandle, TCIFLUSH) = 0);
  SetLimits(Raw, 0, 0);
  Check('nothing is left to read', ReadKeysNow = '');
  SetConsoleMode(StandardInputHandle, 0);
  Check('setting the mode puts the default read limits back',
    (GetConsoleReadLimits(StandardInputHandle, Minimum, Timeout) = ErrorNone) and (Minimum = 1) and (Timeout = 0));
end;

procedure CheckNewSize;
var
  Size: TWinSize;
  Deadline: QWord;
begin
  Say('step size');
  Deadline := UptimeMilliseconds + ChildTimeout;
  repeat
    TCGetWinSize(StandardInputHandle, Size);
    if (Size.ws_row = 30) or (UptimeMilliseconds > Deadline) then
      Break;
    SleepMilliseconds(50);
  until False;
  Check('a new window size', (Size.ws_row = 30) and (Size.ws_col = 100));
end;

procedure RunOnTerminal;
var
  Saved: Termios;
  Raw: Termios;
  Restored: Termios;
begin
  CheckIdentity;
  CheckFirstSettings(Saved);
  Raw := Saved;
  CheckRawKeys(Raw);
  CheckTimedReads(Raw);
  CheckFlush(Raw);
  CheckNewSize;
  Check('the first settings are given back', (TCSetAttr(StandardInputHandle, TCSANOW, Saved) = 0) and
    (TCGetAttr(StandardInputHandle, Restored) = 0) and ((Restored.c_lflag and ICANON) <> 0) and
    ((Restored.c_iflag and ICRNL) <> 0));
  Say(Format('child: %d checks, %d failed', [Checks, Failures]));
  if Failures > 0 then
    Halt(1);
  Halt(0);
end;

{ --- Driving the copy ---------------------------------------------------- }

var
  Terminal: TAbiPseudoTerminal;
  Said: string = '';

function WaitUntilSaid(const Part: string): Boolean;
var
  Buffer: array[0..511] of Char;
  Got: Int64;
  Deadline: QWord;
  Text: string;
begin
  Deadline := UptimeMilliseconds + ChildTimeout;
  while Pos(Part, Said) = 0 do
  begin
    if UptimeMilliseconds > Deadline then
      Exit(False);
    if WaitForHandle(Terminal.OutputHandle, 100) <> ErrorNone then
      Continue;
    Got := ReadFile(Terminal.OutputHandle, @Buffer[0], SizeOf(Buffer));
    if Got <= 0 then
      Exit(Pos(Part, Said) > 0);
    SetString(Text, PChar(@Buffer[0]), Got);
    Said := Said + Text;
  end;
  Result := True;
end;

procedure TypeText(const Text: string);
begin
  WriteFile(Terminal.InputHandle, @Text[1], Length(Text));
end;

{ Types Text once the copy says it waits at step Name. }
procedure TypeAt(const Name, Text: string);
begin
  if WaitUntilSaid('step ' + Name) then
    TypeText(Text);
end;

procedure PassOnChildLines;
var
  Rest: string;
  Line: string;
  Ending: LongInt;
begin
  Rest := Said;
  while Rest <> '' do
  begin
    Ending := Pos(#10, Rest);
    if Ending = 0 then
      Ending := Length(Rest) + 1;
    Line := Copy(Rest, 1, Ending - 1);
    Delete(Rest, 1, Ending);
    if (Pos('termiotest: ', Line) = 1) or (Pos('child: ', Line) = 1) then
      Say(Line);
  end;
end;

procedure DriveCopy;
var
  Arguments: array[0..2] of PChar;
  Child: Int64;
  Status: LongInt;
begin
  if CreatePseudoTerminal(25, 80, Terminal) <> ErrorNone then
  begin
    Check('a pseudo-terminal', False);
    Exit;
  end;
  Arguments[0] := ProgramPath;
  Arguments[1] := '--child';
  Arguments[2] := nil;
  Child := StartOnTerminal(ProgramPath, @Arguments[0], Terminal.TerminalHandle);
  Check('the copy started on the terminal', Child >= 0);
  TypeAt('key', 'a');
  TypeAt('return', #13);
  TypeAt('sequence', KeyEscape + '[A');
  TypeAt('escape', KeyEscape);
  TypeAt('flush', 'junk');
  if WaitUntilSaid('step size') then
    KernelControlHandle(Terminal.InputHandle, ControlSetConsoleSize, (30 shl 16) or 100);
  WaitUntilSaid('child: ');
  if WaitForProgramWithTimeout(Child, ChildTimeout, Status) <> ErrorNone then
    Status := -1;
  PassOnChildLines;
  Check('every check on the terminal passed', Status = 0);
  if Status <> 0 then
    Say('received: ' + Said);
  CloseHandle(Child);
  CloseHandle(Terminal.TerminalHandle);
  CloseHandle(Terminal.InputHandle);
  CloseHandle(Terminal.OutputHandle);
end;

begin
  if ParamStr(1) = '--child' then
    RunOnTerminal;
  DriveCopy;
  Say(Format('termiotest: %d checks, %d failed', [Checks, Failures]));
  if Failures > 0 then
    Halt(1);
  Halt(0);
end.
