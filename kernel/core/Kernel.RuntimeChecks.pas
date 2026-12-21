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
  What a failed runtime check does in the kernel. The checked build
  (make CHECKED=1) compiles the kernel with range (-Cr) and overflow
  (-Co) checks; a failed one calls the System unit's fpc_rangeerror or
  fpc_overflow, which call the handler installed here: a kernel panic
  that names the error, the source file and line of the check
  (Debug.CheckSites) and its routine, with the back trace from there.
  The panic path takes no lock, uses no heap and waits for nothing, so
  a check that fails in an interrupt handler stops the system the same
  way. In the normal build nothing calls the handler.
}
unit Kernel.RuntimeChecks;

{$mode objfpc}

interface

{ Makes failed runtime checks panic. The first thing the kernel does. }
procedure InstallRuntimeCheckPanic;

implementation

uses
  Kernel.Panic,
  Debug.Output,
  Debug.KernelSymbols,
  Debug.CheckSites;

function ErrorName(ErrorNumber: LongInt): PChar;
begin
  case ErrorNumber of
    RuntimeErrorRangeCheck: Result := 'range check error (runtime error 201) in the kernel';
    RuntimeErrorOverflow: Result := 'arithmetic overflow (runtime error 215) in the kernel';
  else
    Result := 'runtime check failed in the kernel';
  end;
end;

procedure PanicOnFailedCheck(ErrorNumber: LongInt; ReturnAddress, CallerFrame: Pointer);
var
  FileName: PChar;
  Line: LongWord;
begin
  SetPanicTraceStart(QWord(ReturnAddress), QWord(CallerFrame));
  BeginKernelPanic(PanicRuntimeCheckFailed, ErrorName(ErrorNumber));
  DebugWrite('  At ');
  if FindCheckSite(QWord(ReturnAddress), FileName, Line) then
  begin
    DebugWrite(FileName);
    DebugWrite(':');
    DebugWriteDecimal(Line);
  end
  else
    DebugWrite('an unknown line');
  DebugWrite(', in ');
  DebugWriteKernelSymbol(QWord(ReturnAddress) - 1);
  DebugWriteLine('');
  FinishKernelPanic;
end;

procedure InstallRuntimeCheckPanic;
begin
  RuntimeCheckHandler := @PanicOnFailedCheck;
end;

end.
