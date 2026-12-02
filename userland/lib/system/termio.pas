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
  termio: Free Pascal's Unix terminal unit (TTermios, TCGetAttr,
  TCSetAttr, CFMakeRaw, IsATTY ...) over the system's console settings
  (Sys.Console), so that terminal programs written for Unix build here.
  The handles are the system's (0, 1 and 2 are standard input, output
  and error, as on Unix).

  What the terminal does, and the termios flags that say so:

    ECHO            echo (ConsoleModeEcho)
    ICANON          line editing (ConsoleModeLineEditing)
    ISIG            Ctrl-C asks the foreground group to end, Ctrl-Z
                    stops it (ConsoleModeInterruptKey)
    ICRNL           without ICANON, Enter reads as a line feed; cleared
                    (CFMakeRaw), as the carriage return it is
                    (ConsoleModeKeepReturn)
    VMIN, VTIME     without ICANON, how a read waits: VMIN characters,
                    VTIME tenths of a second (ControlSetConsoleReadLimits)

  The other flags (parity, speeds, output processing, the other control
  characters) are kept here and given back by TCGetAttr, but change
  nothing: the terminal's output always goes to the next line on a line
  feed and its input is always 8-bit. TCSAFLUSH and TCFlush throw away
  typed input; output is never held, so TCSADRAIN and TCDrain have
  nothing to wait for.

  The window size, which Unix programs read with fpIOCtl(TIOCGWINSZ), is
  TCGetWinSize (POSIX's tcgetwinsize). A full-screen program hears that
  it changed (Unix's SIGWINCH) through Sys.TerminalResizes, and that it
  is asked to end (SIGINT, SIGTERM, SIGHUP) through Sys.Termination.
  Functions return 0 or -1, the error then in TermioLastError (there is
  no errno).
}
unit termio;

{$mode objfpc}
{$H+}

interface

type
  cint = LongInt;
  pid_t = LongInt;
  tcflag_t = Cardinal;
  speed_t = Cardinal;
  cc_t = Byte;

const
  NCCS = 32;

  { c_iflag }
  IGNBRK = $0001;
  BRKINT = $0002;
  IGNPAR = $0004;
  PARMRK = $0008;
  INPCK = $0010;
  ISTRIP = $0020;
  INLCR = $0040;
  IGNCR = $0080;
  ICRNL = $0100;
  IUCLC = $0200;
  IXON = $0400;
  IXANY = $0800;
  IXOFF = $1000;
  IMAXBEL = $2000;
  IUTF8 = $4000;

  { c_oflag }
  OPOST = $0001;
  OLCUC = $0002;
  ONLCR = $0004;
  OCRNL = $0008;
  ONOCR = $0010;
  ONLRET = $0020;

  { c_cflag }
  CSIZE = $0030;
  CS5 = $0000;
  CS6 = $0010;
  CS7 = $0020;
  CS8 = $0030;
  CSTOPB = $0040;
  CREAD = $0080;
  PARENB = $0100;
  PARODD = $0200;
  HUPCL = $0400;
  CLOCAL = $0800;

  { Speeds (c_ispeed, c_ospeed; kept, not used). }
  B0 = $0000;
  B1200 = $0009;
  B2400 = $000B;
  B4800 = $000C;
  B9600 = $000D;
  B19200 = $000E;
  B38400 = $000F;
  B57600 = $1001;
  B115200 = $1002;

  { c_lflag }
  ISIG = $0001;
  ICANON = $0002;
  ECHO = $0008;
  ECHOE = $0010;
  ECHOK = $0020;
  ECHONL = $0040;
  NOFLSH = $0080;
  TOSTOP = $0100;
  ECHOCTL = $0200;
  ECHOPRT = $0400;
  ECHOKE = $0800;
  IEXTEN = $8000;

  { c_cc }
  VINTR = 0;
  VQUIT = 1;
  VERASE = 2;
  VKILL = 3;
  VEOF = 4;
  VTIME = 5;
  VMIN = 6;
  VSWTC = 7;
  VSTART = 8;
  VSTOP = 9;
  VSUSP = 10;
  VEOL = 11;
  VREPRINT = 12;
  VDISCARD = 13;
  VWERASE = 14;
  VLNEXT = 15;
  VEOL2 = 16;

  { TCSetAttr }
  TCSANOW = 0;
  TCSADRAIN = 1;
  TCSAFLUSH = 2;
  { TCFlush }
  TCIFLUSH = 0;
  TCOFLUSH = 1;
  TCIOFLUSH = 2;
  { TCFlow }
  TCOOFF = 0;
  TCOON = 1;
  TCIOFF = 2;
  TCION = 3;

type
  Termios = record
    c_iflag: tcflag_t;
    c_oflag: tcflag_t;
    c_cflag: tcflag_t;
    c_lflag: tcflag_t;
    c_line: Char;
    c_cc: array[0..NCCS - 1] of cc_t;
    c_ispeed: speed_t;
    c_ospeed: speed_t;
  end;
  TTermios = Termios;
  PTermios = ^Termios;

  { The window size in characters (the pixels are not known: 0). }
  WinSize = record
    ws_row: Word;
    ws_col: Word;
    ws_xpixel: Word;
    ws_ypixel: Word;
  end;
  TWinSize = WinSize;
  PWinSize = ^WinSize;

function TCGetAttr(fd: cint; var tios: Termios): cint;
function TCSetAttr(fd: cint; OptAct: cint; const tios: Termios): cint;
{ Character at a time, no echo, no signal keys, Enter as a carriage
  return, a read waiting for one character. }
procedure CFMakeRaw(var tios: Termios);
procedure CFSetISpeed(var tios: Termios; speed: speed_t);
procedure CFSetOSpeed(var tios: Termios; speed: speed_t);
function CFGetISpeed(const tios: Termios): speed_t;
function CFGetOSpeed(const tios: Termios): speed_t;

function TCFlush(fd, qsel: cint): cint;
function TCDrain(fd: cint): cint;
function TCFlow(fd, act: cint): cint;
function TCSendBreak(fd, duration: cint): cint;
{ The terminal's foreground process group (the one Ctrl-C asks to end). }
function TCSetPGrp(fd: cint; id: pid_t): cint;
function TCGetPGrp(fd: cint; var id: pid_t): cint;

function TCGetWinSize(fd: cint; out ws: WinSize): cint;
function TCSetWinSize(fd: cint; const ws: WinSize): cint;

{ 1 if the handle is a terminal, else 0. }
function IsATTY(Handle: cint): cint;
function IsATTY(var f: Text): cint;
{ /dev/console or /dev/ptsN; '' for a handle that is no terminal. }
function TTYName(Handle: cint): string;
function TTYName(var f: Text): string;

{ The Error* code of the last call that returned -1 in this thread. }
function TermioLastError: LongInt;

implementation

uses
  Abi.SystemCalls,
  Sys.Console,
  Sys.PseudoTerminals;

const
  { VTIME counts tenths of a second. }
  MillisecondsPerTenth = 100;

threadvar
  LastError: LongInt;

var
  { What the program set last, for the flags the terminal does not
    have; the defaults until it sets something. }
  SavedSettings: Termios;
  HaveSavedSettings: Boolean = False;

function TermioLastError: LongInt;
begin
  Result := LastError;
end;

{ 0 for ErrorNone; otherwise notes the error and gives -1. }
function Outcome(Error: LongInt): cint;
begin
  if Error = ErrorNone then
    Exit(0);
  LastError := Error;
  Result := -1;
end;

procedure DefaultSettings(out tios: Termios);
begin
  FillChar(tios, SizeOf(tios), 0);
  tios.c_iflag := ICRNL or IXON or IUTF8;
  tios.c_oflag := OPOST or ONLCR;
  tios.c_cflag := CS8 or CREAD;
  tios.c_lflag := ISIG or ICANON or ECHO or ECHOE or ECHOK or IEXTEN;
  tios.c_cc[VINTR] := 3;
  tios.c_cc[VQUIT] := 28;
  tios.c_cc[VERASE] := 127;
  tios.c_cc[VKILL] := 21;
  tios.c_cc[VEOF] := 4;
  tios.c_cc[VTIME] := 0;
  tios.c_cc[VMIN] := 1;
  tios.c_cc[VSTART] := 17;
  tios.c_cc[VSTOP] := 19;
  tios.c_cc[VSUSP] := 26;
  tios.c_ispeed := B38400;
  tios.c_ospeed := B38400;
end;

function IsTerminal(fd: cint): Boolean;
begin
  Result := IsConsole(fd);
  if not Result then
    LastError := ErrorUnsupported;
end;

{ The terminal's switches as termios flags, on top of what was kept. }
procedure ReadModeInto(Mode: LongWord; var tios: Termios);
begin
  tios.c_lflag := tios.c_lflag and not tcflag_t(ECHO or ICANON or ISIG);
  if (Mode and ConsoleModeEcho) <> 0 then
    tios.c_lflag := tios.c_lflag or ECHO;
  if (Mode and ConsoleModeLineEditing) <> 0 then
    tios.c_lflag := tios.c_lflag or ICANON;
  if (Mode and ConsoleModeInterruptKey) <> 0 then
    tios.c_lflag := tios.c_lflag or ISIG;
  if (Mode and ConsoleModeKeepReturn) <> 0 then
    tios.c_iflag := tios.c_iflag and not tcflag_t(ICRNL)
  else
    tios.c_iflag := tios.c_iflag or ICRNL;
end;

function ModeOf(const tios: Termios): LongWord;
begin
  Result := 0;
  if (tios.c_lflag and ECHO) <> 0 then
    Result := Result or ConsoleModeEcho;
  if (tios.c_lflag and ICANON) <> 0 then
    Result := Result or ConsoleModeLineEditing;
  if (tios.c_lflag and ISIG) <> 0 then
    Result := Result or ConsoleModeInterruptKey;
  if (tios.c_iflag and ICRNL) = 0 then
    Result := Result or ConsoleModeKeepReturn;
end;

function TCGetAttr(fd: cint; var tios: Termios): cint;
var
  Mode: Int64;
  Minimum: LongWord;
  Timeout: LongWord;
begin
  if not IsTerminal(fd) then
    Exit(-1);
  Mode := GetConsoleMode(fd);
  if Mode < 0 then
    Exit(Outcome(LongInt(-Mode)));
  if HaveSavedSettings then
    tios := SavedSettings
  else
    DefaultSettings(tios);
  ReadModeInto(LongWord(Mode), tios);
  if ((Mode and ConsoleModeLineEditing) = 0) and (GetConsoleReadLimits(fd, Minimum, Timeout) = ErrorNone) then
  begin
    if Minimum > High(cc_t) then
      Minimum := High(cc_t);
    tios.c_cc[VMIN] := cc_t(Minimum);
    Timeout := (Timeout + MillisecondsPerTenth - 1) div MillisecondsPerTenth;
    if Timeout > High(cc_t) then
      Timeout := High(cc_t);
    tios.c_cc[VTIME] := cc_t(Timeout);
  end;
  Result := 0;
end;

function TCSetAttr(fd: cint; OptAct: cint; const tios: Termios): cint;
var
  Mode: LongWord;
  Error: LongInt;
begin
  if not IsTerminal(fd) then
    Exit(-1);
  if (OptAct < TCSANOW) or (OptAct > TCSAFLUSH) then
    Exit(Outcome(ErrorInvalidArgument));
  if OptAct = TCSAFLUSH then
    FlushConsoleInput(fd);
  Mode := ModeOf(tios);
  { Setting the mode puts the default read limits back; a program
    reading characters gets its own after it. }
  Error := SetConsoleMode(fd, Mode);
  if (Error = ErrorNone) and ((Mode and ConsoleModeLineEditing) = 0) then
    Error := SetConsoleReadLimits(fd, tios.c_cc[VMIN], LongWord(tios.c_cc[VTIME]) * MillisecondsPerTenth);
  if Error = ErrorNone then
  begin
    SavedSettings := tios;
    HaveSavedSettings := True;
  end;
  Result := Outcome(Error);
end;

procedure CFMakeRaw(var tios: Termios);
begin
  tios.c_iflag := tios.c_iflag and not tcflag_t(IGNBRK or BRKINT or PARMRK or ISTRIP or INLCR or IGNCR or
    ICRNL or IXON);
  tios.c_oflag := tios.c_oflag and not tcflag_t(OPOST);
  tios.c_lflag := tios.c_lflag and not tcflag_t(ECHO or ECHONL or ICANON or ISIG or IEXTEN);
  tios.c_cflag := (tios.c_cflag and not tcflag_t(CSIZE or PARENB)) or CS8;
  tios.c_cc[VMIN] := 1;
  tios.c_cc[VTIME] := 0;
end;

procedure CFSetISpeed(var tios: Termios; speed: speed_t);
begin
  tios.c_ispeed := speed;
end;

procedure CFSetOSpeed(var tios: Termios; speed: speed_t);
begin
  tios.c_ospeed := speed;
end;

function CFGetISpeed(const tios: Termios): speed_t;
begin
  Result := tios.c_ispeed;
end;

function CFGetOSpeed(const tios: Termios): speed_t;
begin
  Result := tios.c_ospeed;
end;

function TCFlush(fd, qsel: cint): cint;
begin
  if not IsTerminal(fd) then
    Exit(-1);
  if (qsel < TCIFLUSH) or (qsel > TCIOFLUSH) then
    Exit(Outcome(ErrorInvalidArgument));
  { Output is never held back: only input can be thrown away. }
  if qsel <> TCOFLUSH then
    Exit(Outcome(FlushConsoleInput(fd)));
  Result := 0;
end;

function TCDrain(fd: cint): cint;
begin
  if not IsTerminal(fd) then
    Exit(-1);
  Result := 0;
end;

function TCFlow(fd, act: cint): cint;
begin
  if not IsTerminal(fd) then
    Exit(-1);
  if (act < TCOOFF) or (act > TCION) then
    Exit(Outcome(ErrorInvalidArgument));
  Result := 0;
end;

function TCSendBreak(fd, duration: cint): cint;
begin
  if not IsTerminal(fd) then
    Exit(-1);
  Result := 0;
end;

function TCSetPGrp(fd: cint; id: pid_t): cint;
begin
  if not IsTerminal(fd) then
    Exit(-1);
  Result := Outcome(SetForegroundGroup(fd, id));
end;

function TCGetPGrp(fd: cint; var id: pid_t): cint;
var
  Group: Int64;
begin
  if not IsTerminal(fd) then
    Exit(-1);
  Group := GetForegroundGroup(fd);
  if Group < 0 then
    Exit(Outcome(LongInt(-Group)));
  id := pid_t(Group);
  Result := 0;
end;

function TCGetWinSize(fd: cint; out ws: WinSize): cint;
var
  Rows: LongInt;
  Columns: LongInt;
begin
  FillChar(ws, SizeOf(ws), 0);
  if not IsTerminal(fd) then
    Exit(-1);
  GetConsoleSize(fd, Rows, Columns);
  ws.ws_row := Word(Rows);
  ws.ws_col := Word(Columns);
  Result := 0;
end;

function TCSetWinSize(fd: cint; const ws: WinSize): cint;
begin
  if not IsTerminal(fd) then
    Exit(-1);
  Result := Outcome(SetConsoleSize(fd, ws.ws_row, ws.ws_col));
end;

function IsATTY(Handle: cint): cint;
begin
  if IsConsole(Handle) then
    Result := 1
  else
    Result := 0;
end;

function IsATTY(var f: Text): cint;
begin
  Result := IsATTY(cint(TextRec(f).Handle));
end;

function TTYName(Handle: cint): string;
var
  Number: Int64;
begin
  if not IsTerminal(Handle) then
    Exit('');
  Number := TerminalNumber(Handle);
  if Number >= 0 then
    Result := PseudoTerminalPath(Number)
  else
    Result := '/dev/console';
end;

function TTYName(var f: Text): string;
begin
  Result := TTYName(cint(TextRec(f).Handle));
end;

end.
