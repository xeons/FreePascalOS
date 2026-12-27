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
  Intel's Primary to Sideband bridge (P2SB), as Linux 7.3.7's
  drivers/platform/x86/p2sb.c finds its BAR: the bridge at 00:1F.1
  (00:0D.0 on Goldmont and Goldmont Plus, family 6 models 5Ch and 7Ah),
  which the firmware usually hides (P2SBC, E0h, bit 8). Hidden, it is
  shown for a moment (P2SBC written 0), its BAR 0 read and sized, and
  hidden again (P2SBC written 100h); a function in that place whose
  class is not "other memory controller" (0580h) is left alone. The
  result is cached at the first call, as Linux's fs_initcall caches it.
  Configuration space through the MCFG's ECAM window for segment 0, bus
  0 (the function is not in the PCI list while hidden). The SPI
  function Linux caches with it on Goldmont (00:0D.2) is not read: no
  driver here wants it.
}
unit Drivers.IntelP2sb;

{$mode objfpc}
{$pointermath on}

interface

{ p2sb_bar: the P2SB's BAR 0 (DeviceFunction 0: the default place for
  this processor, else PCI_DEVFN(device, function)). }
function P2sbBar(DeviceFunction: Byte; out Start, Length: QWord): Boolean;

implementation

uses
  Runtime.Atomic,
{$ifdef CPUX86_64}
  Kernel.Arch.Cpu,
{$endif}
  Memory.DeviceMapping,
  Firmware.Acpi;

const
  P2sbControl = $E0;
  P2sbHide = $100;
  DefaultDeviceFunction = (31 shl 3) or 1;
  GoldmontDeviceFunction = (13 shl 3) or 0;
  ClassMemoryOther = $0580;
  FunctionBytes = 4096;

var
  Cached: Boolean;
  CachedDeviceFunction: Byte;
  CachedStart, CachedLength: QWord;

function DefaultPlace: Byte;
{$ifdef CPUX86_64}
var
  Registers: TCpuidResult;
  Family, Model: LongWord;
{$endif}
begin
  Result := DefaultDeviceFunction;
{$ifdef CPUX86_64}
  ExecuteCpuid(0, 0, Registers);
  { "GenuineIntel" }
  if (Registers.Ebx <> $756E6547) or (Registers.Edx <> $49656E69) or (Registers.Ecx <> $6C65746E) then
    Exit;
  ExecuteCpuid(1, 0, Registers);
  Family := (Registers.Eax shr 8) and $F;
  Model := (Registers.Eax shr 4) and $F;
  if (Family = 6) or (Family = 15) then
    Model := Model or (((Registers.Eax shr 16) and $F) shl 4);
  if (Family = 6) and ((Model = $5C) or (Model = $7A)) then
    Result := GoldmontDeviceFunction;
{$endif}
end;

{ The ECAM address of segment 0, bus 0's configuration space. }
function EcamBase(out Base: QWord): Boolean;
var
  Header: PAcpiTableHeader;
  Bytes: PByte;
  Offset: LongWord;
begin
  Result := False;
  Base := 0;
  Header := FindAcpiTable('MCFG', 0);
  if Header = nil then
    Exit;
  Bytes := PByte(Header);
  Offset := 44;
  while Offset + 16 <= Header^.Length do
  begin
    if (PWord(Bytes + Offset + 8)^ = 0) and (Bytes[Offset + 10] = 0) then
    begin
      Base := PQWord(Bytes + Offset)^;
      Exit(True);
    end;
    Inc(Offset, 16);
  end;
end;

function ReadBar(Configuration: PByte; out Start, Length: QWord): Boolean;
var
  Low, High, SizeLow, SizeHigh: LongWord;
  Is64: Boolean;
  Size: QWord;
begin
  Start := 0;
  Length := 0;
  Low := PLongWord(Configuration + $10)^;
  if (Low and 1) <> 0 then
    Exit(False);
  Is64 := ((Low shr 1) and 3) = 2;
  High := 0;
  if Is64 then
    High := PLongWord(Configuration + $14)^;
  PLongWord(Configuration + $10)^ := $FFFFFFFF;
  SizeLow := PLongWord(Configuration + $10)^;
  PLongWord(Configuration + $10)^ := Low;
  SizeHigh := $FFFFFFFF;
  if Is64 then
  begin
    PLongWord(Configuration + $14)^ := $FFFFFFFF;
    SizeHigh := PLongWord(Configuration + $14)^;
    PLongWord(Configuration + $14)^ := High;
  end;
  FullMemoryBarrier;
  Start := (QWord(High) shl 32) or (Low and $FFFFFFF0);
  Size := (QWord(SizeHigh) shl 32) or (SizeLow and $FFFFFFF0);
  if not Is64 then
    Size := Size or $FFFFFFFF00000000;
  Length := (not Size) + 1;
  Result := Start <> 0;
end;

function ReadPlace(DeviceFunction: Byte; out Start, Length: QWord): Boolean;
var
  Base: QWord;
  Configuration: PByte;
  ClassWord: Word;
  Hidden: Boolean;
begin
  Result := False;
  Start := 0;
  Length := 0;
  if not EcamBase(Base) then
    Exit;
  Configuration := PByte(MapDeviceMemory(Base + QWord(DeviceFunction) * FunctionBytes, FunctionBytes));
  if Configuration = nil then
    Exit;
  ClassWord := PWord(Configuration + $0A)^;
  if (ClassWord = $FFFF) or (ClassWord = ClassMemoryOther) then
  begin
    Hidden := (PLongWord(Configuration + P2sbControl)^ and P2sbHide) <> 0;
    if Hidden then
    begin
      PLongWord(Configuration + P2sbControl)^ := 0;
      FullMemoryBarrier;
    end;
    if PWord(Configuration)^ <> $FFFF then
      Result := ReadBar(Configuration, Start, Length);
    if Hidden then
    begin
      PLongWord(Configuration + P2sbControl)^ := P2sbHide;
      FullMemoryBarrier;
    end;
  end;
  UnmapDeviceMemory(Configuration, FunctionBytes);
end;

function P2sbBar(DeviceFunction: Byte; out Start, Length: QWord): Boolean;
begin
  if DeviceFunction = 0 then
    DeviceFunction := DefaultPlace;
  if not Cached or (CachedDeviceFunction <> DeviceFunction) then
  begin
    CachedDeviceFunction := DeviceFunction;
    if not ReadPlace(DeviceFunction, CachedStart, CachedLength) then
    begin
      CachedStart := 0;
      CachedLength := 0;
    end;
    Cached := True;
  end;
  Start := CachedStart;
  Length := CachedLength;
  Result := Start <> 0;
end;

end.
