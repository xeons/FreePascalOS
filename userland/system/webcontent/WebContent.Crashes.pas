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
  What a content process says when an exception nothing catches ends
  it, on any of its threads. The runtime's own report formats the
  exception's message (an AnsiString, converted as it is written): at
  the memory limit that allocates, fails again, and the report was cut
  after its first line or lost while the process ended with 217. This
  one writes short strings straight to the error output (the class, the
  address and the back trace with modules, for scripts/symbolize.py),
  and an EOutOfMemory ends the process at once with the heap's run time
  error 203, which the browser shows as the page running out of memory
  (WebView.ContentMemory.EndedForMemory) rather than as a crash.
}
unit WebContent.Crashes;

{$mode objfpc}
{$H+}

interface

{ Puts the report below in place of the runtime's (after SysUtils set
  its own). }
procedure InstallCrashReports;
{ The exception being handled reported as above (an EOutOfMemory ends
  the process there): for a loop that catches it before its finally
  blocks free what it made. }
procedure ReportCaughtException;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  WebView.ContentMemory;

procedure WriteErrorLine(const Text: ShortString);
const
  Ending: string[2] = LineEnding;
begin
  FileWrite(StdErrorHandle, Text[1], Length(Text));
  FileWrite(StdErrorHandle, Ending[1], Length(Ending));
end;

procedure ReportUnhandledException(Obj: TObject; Addr: CodePointer; FrameCount: LongInt; Frames: PCodePointer);
var
  Index: LongInt;
  Line: ShortString;
begin
  Line := 'webcontent: an unhandled exception at $' + HexStr(Addr);
  if Obj <> nil then
    Line := Line + ': ' + Obj.ClassName;
  WriteErrorLine(Line);
  WriteErrorLine(BackTraceStrFunc(Addr));
  for Index := 0 to FrameCount - 1 do
    WriteErrorLine(BackTraceStrFunc(Frames[Index]));
  if Obj is EOutOfMemory then
  begin
    WriteErrorLine('webcontent: out of memory: the page needs more than this process may commit');
    { Not Halt: its exit procedures would allocate again. }
    while True do
      SystemCall(CallExit, ExitStatusHeapOverflow, 0, 0, 0, 0, 0);
  end;
  { Otherwise the runtime ends the process (217). }
end;

procedure ReportCaughtException;
begin
  ReportUnhandledException(ExceptObject, ExceptAddr, ExceptFrameCount, ExceptFrames);
end;

procedure InstallCrashReports;
begin
  ExceptProc := @ReportUnhandledException;
end;

end.
