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
  The memory the firmware set aside for the Intel GPU, decoded from the
  display controller's PCI configuration (docs/architecture/intel-graphics.md, "Bring-up
  order"): written from the descriptions of GGC (graphics control,
  offset 50h) and BDSM (base of data stolen memory, offset C0h on
  Gen11+) in Intel's datasheets; Linux reads them in GPL-only early
  x86 quirks, which are not followed here.

    GGC bits 7:6   GGMS: the GGTT's stolen memory, 2^GGMS MiB (0: none)
    GGC bits 15:8  GMS: the data stolen memory, GMS * 32 MiB below F0h,
                   (GMS - F0h + 1) * 4 MiB from F0h
    BDSM           its physical base, 1 MiB aligned (bits 63:20)

  The GGTT has one 8-byte entry per 4 KiB page, so 8 MiB of entries
  span 4 GiB of GPU addresses. Pure: tested on the host.
}
unit Drivers.IntelStolen;

{$mode objfpc}

interface

type
  TIntelStolenMemory = record
    { The data stolen memory (the firmware's framebuffer lives there). }
    Base: QWord;
    Size: QWord;
    { The bytes of GGTT entries, and the GPU addresses they span. }
    GgttEntryBytes: QWord;
    GgttSpan: QWord;
  end;

{ Decodes GGC and the two halves of BDSM. }
procedure DecodeIntelStolenMemory(GraphicsControl: Word; BaseLow, BaseHigh: LongWord;
  out Stolen: TIntelStolenMemory);
function DecodeDataStolenSize(GraphicsControl: Word): QWord;
function DecodeGgttEntryBytes(GraphicsControl: Word): QWord;

implementation

uses
  Drivers.IntelRegisters;

const
  Mebibyte = QWord(1024) * 1024;
  GgttPageSize = 4096;
  GgttEntrySize = 8;
  FirstFourMebibyteCode = $F0;

function DecodeDataStolenSize(GraphicsControl: Word): QWord;
var
  Code: LongWord;
begin
  Code := (GraphicsControl shr IntelGmsShift) and IntelGmsMask;
  if Code < FirstFourMebibyteCode then
    Result := QWord(Code) * 32 * Mebibyte
  else
    Result := QWord(Code - FirstFourMebibyteCode + 1) * 4 * Mebibyte;
end;

function DecodeGgttEntryBytes(GraphicsControl: Word): QWord;
var
  Code: LongWord;
begin
  Code := (GraphicsControl shr IntelGgmsShift) and IntelGgmsMask;
  if Code = 0 then
    Result := 0
  else
    Result := (QWord(1) shl Code) * Mebibyte;
end;

procedure DecodeIntelStolenMemory(GraphicsControl: Word; BaseLow, BaseHigh: LongWord;
  out Stolen: TIntelStolenMemory);
begin
  Stolen.Base := (QWord(BaseHigh) shl 32) or (BaseLow and IntelStolenBaseMask);
  Stolen.Size := DecodeDataStolenSize(GraphicsControl);
  Stolen.GgttEntryBytes := DecodeGgttEntryBytes(GraphicsControl);
  Stolen.GgttSpan := (Stolen.GgttEntryBytes div GgttEntrySize) * GgttPageSize;
end;

end.
