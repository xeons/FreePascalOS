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
  The registers of a crash record (Processes.CrashRecords), x86-64: the
  general purpose registers, the instruction pointer, the flags and the
  stack pointer the program had when it was stopped, in the order a
  debugger shows them.
}
unit Processes.Arch.CrashRegisters;

{$mode objfpc}

interface

uses
  Kernel.Arch.TrapFrame;

type
  TRegisterVisitor = procedure(Context: Pointer; Name: PChar; Value: QWord);

procedure VisitCrashRegisters(Frame: PTrapFrame; Visitor: TRegisterVisitor; Context: Pointer);

implementation

procedure VisitCrashRegisters(Frame: PTrapFrame; Visitor: TRegisterVisitor; Context: Pointer);
begin
  Visitor(Context, 'rax', Frame^.Rax);
  Visitor(Context, 'rbx', Frame^.Rbx);
  Visitor(Context, 'rcx', Frame^.Rcx);
  Visitor(Context, 'rdx', Frame^.Rdx);
  Visitor(Context, 'rsi', Frame^.Rsi);
  Visitor(Context, 'rdi', Frame^.Rdi);
  Visitor(Context, 'rbp', Frame^.Rbp);
  Visitor(Context, 'rsp', Frame^.Rsp);
  Visitor(Context, 'r8', Frame^.R8);
  Visitor(Context, 'r9', Frame^.R9);
  Visitor(Context, 'r10', Frame^.R10);
  Visitor(Context, 'r11', Frame^.R11);
  Visitor(Context, 'r12', Frame^.R12);
  Visitor(Context, 'r13', Frame^.R13);
  Visitor(Context, 'r14', Frame^.R14);
  Visitor(Context, 'r15', Frame^.R15);
  Visitor(Context, 'rip', Frame^.Rip);
  Visitor(Context, 'rflags', Frame^.Rflags);
  Visitor(Context, 'cs', Frame^.Cs);
  Visitor(Context, 'ss', Frame^.Ss);
end;

end.
