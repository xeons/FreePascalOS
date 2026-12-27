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
  x86 I/O port access.

  The kernel is compiled with the System V calling convention, so the first
  argument arrives in RDI (EDI/DI) and the second in RSI (ESI/SI).
}
unit Hal.PortIo;

{$mode objfpc}
{$asmmode intel}

interface

function ReadPortByte(Port: Word): Byte;
function ReadPortWord(Port: Word): Word;
function ReadPortLongWord(Port: Word): LongWord;

procedure WritePortByte(Port: Word; Value: Byte);
procedure WritePortWord(Port: Word; Value: Word);
procedure WritePortLongWord(Port: Word; Value: LongWord);

{ Writes to an unused port, giving slow legacy devices time to settle. }
procedure WaitForPortIo;

{ False: the processor has I/O instructions, no window is needed (the
  AArch64 HAL maps one, Io.PciPortWindow). }
function PortIoNeedsWindow: Boolean;
function UsePortIoWindow(PhysicalBase, Length: QWord): Boolean;

{ Recovery's fence (docs/architecture/driver-framework-recovery.md,
  "Fencing"): ports of a device whose driver may still be running are
  cut off; reads of them return all ones (as a removed device's), writes
  go nowhere. Count ports from First; Fenced False lets them through
  again. }
procedure FencePortRange(First: Word; Count: LongWord; Fenced: Boolean);
function PortIsFenced(Port: Word): Boolean;

implementation

var
  FencedPorts: array[0..1023] of QWord;
  FencedPortCount: LongInt = 0;

procedure FencePortRange(First: Word; Count: LongWord; Fenced: Boolean);
var
  Port: LongWord;
  Bit: QWord;
begin
  Port := First;
  while (Port < $10000) and (Port < LongWord(First) + Count) do
  begin
    Bit := QWord(1) shl (Port and 63);
    if Fenced and ((FencedPorts[Port shr 6] and Bit) = 0) then
    begin
      FencedPorts[Port shr 6] := FencedPorts[Port shr 6] or Bit;
      Inc(FencedPortCount);
    end
    else if not Fenced and ((FencedPorts[Port shr 6] and Bit) <> 0) then
    begin
      FencedPorts[Port shr 6] := FencedPorts[Port shr 6] and not Bit;
      Dec(FencedPortCount);
    end;
    Inc(Port);
  end;
end;

function PortIsFenced(Port: Word): Boolean;
begin
  Result := (FencedPortCount > 0) and ((FencedPorts[Port shr 6] and (QWord(1) shl (Port and 63))) <> 0);
end;

function PortIoNeedsWindow: Boolean;
begin
  Result := False;
end;

function UsePortIoWindow(PhysicalBase, Length: QWord): Boolean;
begin
  Result := True;
end;

function RawReadPortByte(Port: Word): Byte; assembler; nostackframe;
asm
  mov dx, di
  in al, dx
end;

function RawReadPortWord(Port: Word): Word; assembler; nostackframe;
asm
  mov dx, di
  in ax, dx
end;

function RawReadPortLongWord(Port: Word): LongWord; assembler; nostackframe;
asm
  mov dx, di
  in eax, dx
end;

procedure RawWritePortByte(Port: Word; Value: Byte); assembler; nostackframe;
asm
  mov dx, di
  mov al, sil
  out dx, al
end;

procedure RawWritePortWord(Port: Word; Value: Word); assembler; nostackframe;
asm
  mov dx, di
  mov ax, si
  out dx, ax
end;

procedure RawWritePortLongWord(Port: Word; Value: LongWord); assembler; nostackframe;
asm
  mov dx, di
  mov eax, esi
  out dx, eax
end;

function ReadPortByte(Port: Word): Byte;
begin
  if (FencedPortCount > 0) and PortIsFenced(Port) then
    Exit($FF);
  Result := RawReadPortByte(Port);
end;

procedure WritePortByte(Port: Word; Value: Byte);
begin
  if (FencedPortCount > 0) and PortIsFenced(Port) then
    Exit;
  RawWritePortByte(Port, Value);
end;

function ReadPortWord(Port: Word): Word;
begin
  if (FencedPortCount > 0) and PortIsFenced(Port) then
    Exit($FFFF);
  Result := RawReadPortWord(Port);
end;

procedure WritePortWord(Port: Word; Value: Word);
begin
  if (FencedPortCount > 0) and PortIsFenced(Port) then
    Exit;
  RawWritePortWord(Port, Value);
end;

function ReadPortLongWord(Port: Word): LongWord;
begin
  if (FencedPortCount > 0) and PortIsFenced(Port) then
    Exit($FFFFFFFF);
  Result := RawReadPortLongWord(Port);
end;

procedure WritePortLongWord(Port: Word; Value: LongWord);
begin
  if (FencedPortCount > 0) and PortIsFenced(Port) then
    Exit;
  RawWritePortLongWord(Port, Value);
end;

procedure WaitForPortIo;
const
  UnusedDiagnosticPort = $80;
begin
  WritePortByte(UnusedDiagnosticPort, 0);
end;

end.
