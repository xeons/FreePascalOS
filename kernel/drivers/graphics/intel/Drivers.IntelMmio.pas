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
  The Intel GPU's registers (BAR 0's low 4 MiB, mapped uncached):
  reads, writes and waits. Every wait has a timeout and says whether
  the condition came true, so no hardware that stops answering can hang
  the driver (docs/architecture/intel-graphics.md, "Bring-up order"). Short waits spin
  (any level); long ones sleep between polls (passive level only).
}
unit Drivers.IntelMmio;

{$mode objfpc}

interface

type
  TIntelMmio = record
    Registers: PByte;
    Size: QWord;
  end;

function IntelRead32(const Mmio: TIntelMmio; Offset: LongWord): LongWord;
procedure IntelWrite32(const Mmio: TIntelMmio; Offset: LongWord; Value: LongWord);
{ Read, change the bits of Mask to Value's, write back. }
procedure IntelModify32(const Mmio: TIntelMmio; Offset: LongWord; Mask, Value: LongWord);
{ Spins until (register and Mask) = Expected or TimeoutMicroseconds
  passed; True if it came true. Any priority level. }
function IntelSpinFor(const Mmio: TIntelMmio; Offset: LongWord; Mask, Expected: LongWord;
  TimeoutMicroseconds: QWord): Boolean;
{ The same, polling every millisecond with the thread asleep between;
  passive level. }
function IntelSleepFor(const Mmio: TIntelMmio; Offset: LongWord; Mask, Expected: LongWord;
  TimeoutMilliseconds: QWord): Boolean;
{ Spins for Microseconds. }
procedure IntelDelayMicroseconds(Microseconds: QWord);

implementation

uses
  Kernel.Clock,
  Kernel.Scheduler;

function IntelRead32(const Mmio: TIntelMmio; Offset: LongWord): LongWord;
begin
  if Offset + 4 > Mmio.Size then
    Exit(0);
  Result := PLongWord(Mmio.Registers + Offset)^;
end;

procedure IntelWrite32(const Mmio: TIntelMmio; Offset: LongWord; Value: LongWord);
begin
  if Offset + 4 > Mmio.Size then
    Exit;
  PLongWord(Mmio.Registers + Offset)^ := Value;
end;

procedure IntelModify32(const Mmio: TIntelMmio; Offset: LongWord; Mask, Value: LongWord);
begin
  IntelWrite32(Mmio, Offset, (IntelRead32(Mmio, Offset) and not Mask) or (Value and Mask));
end;

function IntelSpinFor(const Mmio: TIntelMmio; Offset: LongWord; Mask, Expected: LongWord;
  TimeoutMicroseconds: QWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + TimeoutMicroseconds * 1000;
  repeat
    if (IntelRead32(Mmio, Offset) and Mask) = Expected then
      Exit(True);
  until ClockNanoseconds > Deadline;
  { Once more: the time may have gone by while this was interrupted. }
  Result := (IntelRead32(Mmio, Offset) and Mask) = Expected;
end;

function IntelSleepFor(const Mmio: TIntelMmio; Offset: LongWord; Mask, Expected: LongWord;
  TimeoutMilliseconds: QWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + TimeoutMilliseconds * 1000000;
  repeat
    if (IntelRead32(Mmio, Offset) and Mask) = Expected then
      Exit(True);
    SleepMilliseconds(1);
  until ClockNanoseconds > Deadline;
  Result := (IntelRead32(Mmio, Offset) and Mask) = Expected;
end;

procedure IntelDelayMicroseconds(Microseconds: QWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + Microseconds * 1000;
  while ClockNanoseconds < Deadline do
    ;
end;

end.
