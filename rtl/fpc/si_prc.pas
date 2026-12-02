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
  Program startup code, linked into every user program (the compiler
  expects a unit of this name for Linux style programs).

  The kernel starts a program at _start with the stack pointer at the
  argument count, followed by the argument pointers, a nil, the
  environment pointers, a nil and the auxiliary vector. The compiler puts
  the unit tables into the program itself; this unit is the program
  side, so it collects their addresses and the initial stack into a
  TEntryInformation and hands it to System.SysEntry in libsystem, which
  never returns.
}
unit si_prc;

{$mode objfpc}

interface

implementation

procedure PascalMain; external name 'PASCALMAIN';

var
  InitFinalTable: record end; external name 'INITFINAL';
  ThreadvarTablesTable: record end; external name 'FPC_THREADVARTABLES';
  ResStrInitTables: record end; external name 'FPC_RESSTRINITTABLES';
  ResourceStringTables: record end; external name 'FPC_RESOURCESTRINGTABLES';
  ResLocation: Pointer; external name 'FPC_RESLOCATION';

procedure EnterProgram(InitialStack: PQWord);
var
  Information: TEntryInformation;
  Environment: PPChar;
begin
  FillChar(Information, SizeOf(Information), 0);
  Information.InitFinalTable := @InitFinalTable;
  Information.ThreadvarTablesTable := @ThreadvarTablesTable;
  Information.ResStrInitTables := @ResStrInitTables;
  Information.ResourceStringTables := @ResourceStringTables;
  Information.ResLocation := @ResLocation;
  Information.PascalMain := @PascalMain;
  Information.OS.argc := LongInt(InitialStack[0]);
  Information.OS.argv := PPChar(@InitialStack[1]);
  Environment := PPChar(@InitialStack[2 + InitialStack[0]]);
  Information.OS.envp := Environment;
  while Environment^ <> nil do
    Inc(Environment);
  Information.OS.auxv := PQWord(Environment + 1);
  Information.OS.stkptr := InitialStack;
  SysEntry(Information);
end;

{$ifdef CPUAARCH64}
procedure ProgramEntry; assembler; nostackframe; [public, alias: '_start'];
asm
  mov x0, sp
  and x1, x0, #-16
  mov sp, x1
  { No frame and no return address: the end of every stack trace. }
  mov x29, xzr
  mov x30, xzr
  bl EnterProgram
.LNeverReturns:
  b .LNeverReturns
end;
{$else}
procedure ProgramEntry; assembler; nostackframe; [public, alias: '_start'];
asm
  movq %rsp, %rdi
  andq $-16, %rsp
  call EnterProgram
.LNeverReturns:
  jmp .LNeverReturns
end;
{$endif}

end.
