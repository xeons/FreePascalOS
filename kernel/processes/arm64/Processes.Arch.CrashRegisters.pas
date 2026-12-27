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
  The registers of a crash record (Processes.CrashRecords), AArch64:
  x0 to x30 (x29 the frame pointer, x30 the link register), the stack
  pointer, the program counter, the saved program state, and the
  syndrome and fault address of a synchronous exception.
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

const
  RegisterNames: array[0..30] of PChar = ('x0', 'x1', 'x2', 'x3', 'x4', 'x5', 'x6', 'x7', 'x8', 'x9',
    'x10', 'x11', 'x12', 'x13', 'x14', 'x15', 'x16', 'x17', 'x18', 'x19', 'x20', 'x21', 'x22', 'x23',
    'x24', 'x25', 'x26', 'x27', 'x28', 'x29', 'x30');

procedure VisitCrashRegisters(Frame: PTrapFrame; Visitor: TRegisterVisitor; Context: Pointer);
var
  Index: Integer;
begin
  for Index := 0 to High(RegisterNames) do
    Visitor(Context, RegisterNames[Index], Frame^.X[Index]);
  Visitor(Context, 'sp', Frame^.Sp);
  Visitor(Context, 'pc', Frame^.Elr);
  Visitor(Context, 'pstate', Frame^.Spsr);
  Visitor(Context, 'esr', Frame^.Esr);
  Visitor(Context, 'far', Frame^.Far);
end;

end.
