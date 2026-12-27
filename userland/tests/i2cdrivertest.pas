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
  i2cdrivertest: the user-mode I2C drivers in a running system, for
  make i2c-user-mode-driver-test (driver.test=i2c,gpio):

    i2cdrivertest nvmem             the first read-only memory
                                    (/dev/nvmem0..9, at24's): its size,
                                    its first 16 bytes, a read across
                                    its end, a write (refused)
    i2cdrivertest nvmems            every read-only memory: its size and
                                    a read of 4 bytes past its first 256
                                    (a chip's second address)
    i2cdrivertest nvmem-loop N      N reads of all of it, each the same
                                    as the first ("nvmem-loop: N reads
                                    alike"), for crash-every
    i2cdrivertest gpio PIN VALUE    pulls the GPIO simulator's line PIN
                                    to VALUE (0, 1) and prints its state
    i2cdrivertest counters          i2ctest's interrupts and
                                    notifications
    i2cdrivertest read              i2ctest's byte at command 10

  Exit status 0 when it did what it was asked, 1 otherwise.
}
program i2cdrivertest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel;

const
  DriverControlI2cTestCounters = 1;

function OpenNumbered(const Stem: string; Flags: LongWord; out Path: string): Int64;
var
  Index: LongInt;
begin
  for Index := 0 to 9 do
  begin
    Path := Stem + IntToStr(Index);
    Result := KernelOpen(PChar(Path), Flags);
    if Result >= 0 then
      Exit;
  end;
  Path := '';
end;

function HexText(const Buffer: array of Byte; Count: Int64): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to Count - 1 do
    Result := Result + ' ' + IntToHex(Buffer[Index], 2);
end;

function ReadAt(Handle: Int64; Offset: Int64; Buffer: Pointer; Count: QWord): Int64;
begin
  Result := KernelSeek(Handle, Offset, 0);
  if Result < 0 then
    Exit;
  Result := KernelRead(Handle, Buffer, Count);
end;

function Nvmem: Boolean;
var
  Handle: Int64;
  Path: string;
  Size: Int64;
  Buffer: array[0..255] of Byte;
  Moved: Int64;
  Written: Int64;
begin
  Result := False;
  Handle := OpenNumbered('/dev/nvmem', OpenRead, Path);
  if Handle < 0 then
  begin
    WriteLn('i2cdrivertest: no /dev/nvmemN (error ', -Handle, ')');
    Exit;
  end;
  Size := KernelControlHandle(Handle, DriverControlNvmemSize, 0);
  WriteLn('i2cdrivertest: ', Path, ' size ', Size);
  Moved := ReadAt(Handle, 0, @Buffer[0], 16);
  if Moved < 0 then
  begin
    WriteLn('read failed: error ', -Moved);
    KernelClose(Handle);
    Exit;
  end;
  WriteLn('first ', Moved, ' bytes:', HexText(Buffer, Moved));
  if Size > 10 then
  begin
    Moved := ReadAt(Handle, Size - 10, @Buffer[0], 16);
    WriteLn('across the end: ', Moved, ' bytes');
    Moved := ReadAt(Handle, Size, @Buffer[0], 16);
    WriteLn('at the end: ', Moved, ' bytes');
  end;
  KernelClose(Handle);
  Handle := KernelOpen(PChar(Path), OpenRead or OpenWrite);
  if Handle >= 0 then
  begin
    Buffer[0] := 0;
    Written := KernelWrite(Handle, @Buffer[0], 1);
    if Written < 0 then
      WriteLn('write: error ', -Written)
    else
      WriteLn('write: ', Written, ' bytes written');
    KernelClose(Handle);
  end
  else
    WriteLn('write: open error ', -Handle);
  Result := Size > 0;
end;

function Nvmems: Boolean;
var
  Index: LongInt;
  Handle: Int64;
  Path: string;
  Size: Int64;
  Buffer: array[0..3] of Byte;
  Moved: Int64;
begin
  Result := False;
  for Index := 0 to 9 do
  begin
    Path := '/dev/nvmem' + IntToStr(Index);
    Handle := KernelOpen(PChar(Path), OpenRead);
    if Handle < 0 then
      Continue;
    Size := KernelControlHandle(Handle, DriverControlNvmemSize, 0);
    Write('i2cdrivertest: ', Path, ' size ', Size);
    if Size > 260 then
    begin
      Moved := ReadAt(Handle, 256, @Buffer[0], 4);
      if Moved < 0 then
        Write(', at 256: error ', -Moved)
      else
        Write(', at 256: ', Moved, ' bytes', HexText(Buffer, Moved));
    end;
    WriteLn;
    KernelClose(Handle);
    Result := True;
  end;
end;

function NvmemLoop(Count: LongInt): Boolean;
var
  Handle: Int64;
  Path: string;
  First: array[0..255] of Byte;
  Again: array[0..255] of Byte;
  FirstLength: Int64;
  Moved: Int64;
  Index: LongInt;
  Alike: LongInt;
begin
  Result := False;
  Handle := OpenNumbered('/dev/nvmem', OpenRead, Path);
  if Handle < 0 then
  begin
    WriteLn('i2cdrivertest: no /dev/nvmemN (error ', -Handle, ')');
    Exit;
  end;
  FirstLength := ReadAt(Handle, 0, @First[0], SizeOf(First));
  if FirstLength <= 0 then
  begin
    WriteLn('read failed: error ', -FirstLength);
    KernelClose(Handle);
    Exit;
  end;
  Alike := 1;
  for Index := 2 to Count do
  begin
    Moved := ReadAt(Handle, 0, @Again[0], SizeOf(Again));
    if Moved < 0 then
      WriteLn('read ', Index, ' failed: error ', -Moved)
    else if (Moved = FirstLength) and CompareMem(@First[0], @Again[0], Moved) then
      Inc(Alike)
    else
      WriteLn('read ', Index, ' differs (', Moved, ' bytes)');
    Sleep(100);
  end;
  KernelClose(Handle);
  WriteLn('nvmem-loop: ', Alike, ' of ', Count, ' reads alike');
  Result := Alike = Count;
end;

function PullLine(Pin, Value: LongInt): Boolean;
var
  Handle: Int64;
  Line: TAbiRelayGpioSimulator;
  Status: Int64;
begin
  Result := False;
  Handle := KernelOpen('/dev/relays', OpenRead or OpenWrite);
  if Handle < 0 then
  begin
    WriteLn('i2cdrivertest: /dev/relays: error ', -Handle);
    Exit;
  end;
  Line := Default(TAbiRelayGpioSimulator);
  Line.Pin := Pin;
  Line.Value := Value;
  Status := KernelControlHandleWithData(Handle, ControlRelayGpioSimulator, @Line, SizeOf(Line),
    ControlDataIn or ControlDataOut);
  KernelClose(Handle);
  if Status < 0 then
  begin
    WriteLn('i2cdrivertest: gpio simulator: error ', -Status);
    Exit;
  end;
  WriteLn('gpio ', Pin, ': level ', Line.Level, ', output ', Line.Output, ', connected ', Line.Connected);
  Result := True;
end;

function TestDevice(Control: Boolean): Boolean;
var
  Handle: Int64;
  Path: string;
  Value: Int64;
  Buffer: array[0..3] of Byte;
begin
  Result := False;
  Handle := OpenNumbered('/dev/i2ctest', OpenRead, Path);
  if Handle < 0 then
  begin
    WriteLn('i2cdrivertest: no /dev/i2ctestN (error ', -Handle, ')');
    Exit;
  end;
  if Control then
  begin
    Value := KernelControlHandle(Handle, DriverControlI2cTestCounters, 0);
    if Value >= 0 then
      WriteLn('interrupts ', Value and $FFFFFFFF, ', notifications ', Value shr 32)
    else
      WriteLn('counters: error ', -Value);
  end
  else
  begin
    Value := KernelRead(Handle, @Buffer[0], 1);
    if Value > 0 then
      WriteLn('byte ', IntToHex(Buffer[0], 2))
    else
      WriteLn('read: error ', -Value);
  end;
  KernelClose(Handle);
  Result := Value >= 0;
end;

var
  Done: Boolean;
begin
  Done := False;
  if ParamStr(1) = 'nvmem' then
    Done := Nvmem
  else if ParamStr(1) = 'nvmems' then
    Done := Nvmems
  else if (ParamStr(1) = 'nvmem-loop') and (ParamCount = 2) then
    Done := NvmemLoop(StrToIntDef(ParamStr(2), 1))
  else if (ParamStr(1) = 'gpio') and (ParamCount = 3) then
    Done := PullLine(StrToIntDef(ParamStr(2), 0), StrToIntDef(ParamStr(3), 0))
  else if ParamStr(1) = 'counters' then
    Done := TestDevice(True)
  else if ParamStr(1) = 'read' then
    Done := TestDevice(False)
  else
    WriteLn('usage: i2cdrivertest nvmem | nvmems | nvmem-loop N | gpio PIN VALUE | counters | read');
  if Done then
    Halt(0);
  Halt(1);
end.
