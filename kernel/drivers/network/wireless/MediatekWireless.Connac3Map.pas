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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The MT7925's (connac3) chip address map on its PCIe BAR (mt7925/pci.c
  __mt7925_reg_addr, mt7925_reg_map_l1, mt7925_reg_map_l2; mt7925/regs.h):
  addresses below 2 MiB as they are; the fixed windows of the BAR (the
  WFDMA, the UMAC and LMAC blocks, the system RAMs, CONN_INFRA); else
  through the L1 remap window (MT_HIF_REMAP_L1 at 0x155024 takes the
  address's upper half in its upper half; the window is at 0x130000)
  for the 0x18000000, 0x70000000 and 0x7c000000 ranges, or through the
  L2 window (L1 set to 0x1850, the address written to MT_HIF_REMAP_L2 at
  0x120, the word at 0x130000) for the rest.

  Pure: the host test checks the map.
}
unit MediatekWireless.Connac3Map;

{$mode objfpc}

interface

const
  Mt7925RemapL1 = $155024;
  Mt7925RemapBaseL1 = $130000;
  Mt7925RemapL2 = $0120;
  Mt7925RemapBaseL2 = $18500000;
  { mt792x_wfsys_reset_default's register on connac3. }
  Mt7925WfsysSoftwareReset = $7C000140;

type
  TConnac3Access = (Connac3Direct, Connac3RemapL1, Connac3RemapL2);

{ The BAR offset of chip address Address on the MT7925: Direct (Offset
  is in a fixed window or below 2 MiB), RemapL1 (write L1Value's upper
  half to MT_HIF_REMAP_L1, then use Offset) or RemapL2 (L1's upper half
  to L1Value, Address to MT_HIF_REMAP_L2, then Offset). }
function Mt7925BarOffset(Address: LongWord; out Offset: LongWord; out L1Value: LongWord): TConnac3Access;

implementation

type
  TConnac3Window = record
    Physical, Mapped, Size: LongWord;
  end;

const
  { default_fixed_map, in its order (the first that covers wins). }
  Windows: array[0..50] of TConnac3Window = (
    (Physical: $830C0000; Mapped: $000000; Size: $0001000), (Physical: $54000000; Mapped: $002000; Size: $0001000),
    (Physical: $55000000; Mapped: $003000; Size: $0001000), (Physical: $56000000; Mapped: $004000; Size: $0001000),
    (Physical: $57000000; Mapped: $005000; Size: $0001000), (Physical: $58000000; Mapped: $006000; Size: $0001000),
    (Physical: $59000000; Mapped: $007000; Size: $0001000), (Physical: $820C0000; Mapped: $008000; Size: $0004000),
    (Physical: $820C8000; Mapped: $00C000; Size: $0002000), (Physical: $820CC000; Mapped: $00E000; Size: $0002000),
    (Physical: $74030000; Mapped: $010000; Size: $0001000), (Physical: $820E0000; Mapped: $020000; Size: $0000400),
    (Physical: $820E1000; Mapped: $020400; Size: $0000200), (Physical: $820E2000; Mapped: $020800; Size: $0000400),
    (Physical: $820E3000; Mapped: $020C00; Size: $0000400), (Physical: $820E4000; Mapped: $021000; Size: $0000400),
    (Physical: $820E5000; Mapped: $021400; Size: $0000800), (Physical: $820CE000; Mapped: $021C00; Size: $0000200),
    (Physical: $820E7000; Mapped: $021E00; Size: $0000200), (Physical: $820CF000; Mapped: $022000; Size: $0001000),
    (Physical: $820E9000; Mapped: $023400; Size: $0000200), (Physical: $820EA000; Mapped: $024000; Size: $0000200),
    (Physical: $820EB000; Mapped: $024200; Size: $0000400), (Physical: $820EC000; Mapped: $024600; Size: $0000200),
    (Physical: $820ED000; Mapped: $024800; Size: $0000800), (Physical: $820CA000; Mapped: $026000; Size: $0002000),
    (Physical: $820D0000; Mapped: $030000; Size: $0010000), (Physical: $40000000; Mapped: $070000; Size: $0010000),
    (Physical: $00400000; Mapped: $080000; Size: $0010000), (Physical: $00410000; Mapped: $090000; Size: $0010000),
    (Physical: $820F0000; Mapped: $0A0000; Size: $0000400), (Physical: $820F1000; Mapped: $0A0600; Size: $0000200),
    (Physical: $820F2000; Mapped: $0A0800; Size: $0000400), (Physical: $820F3000; Mapped: $0A0C00; Size: $0000400),
    (Physical: $820F4000; Mapped: $0A1000; Size: $0000400), (Physical: $820F5000; Mapped: $0A1400; Size: $0000800),
    (Physical: $820F7000; Mapped: $0A1E00; Size: $0000200), (Physical: $820F9000; Mapped: $0A3400; Size: $0000200),
    (Physical: $820FA000; Mapped: $0A4000; Size: $0000200), (Physical: $820FB000; Mapped: $0A4200; Size: $0000400),
    (Physical: $820FC000; Mapped: $0A4600; Size: $0000200), (Physical: $820FD000; Mapped: $0A4800; Size: $0000800),
    (Physical: $820C4000; Mapped: $0A8000; Size: $0004000), (Physical: $820B0000; Mapped: $0AE000; Size: $0001000),
    (Physical: $80020000; Mapped: $0B0000; Size: $0010000), (Physical: $81020000; Mapped: $0C0000; Size: $0010000),
    (Physical: $7C020000; Mapped: $0D0000; Size: $0010000), (Physical: $7C060000; Mapped: $0E0000; Size: $0010000),
    (Physical: $7C000000; Mapped: $0F0000; Size: $0010000), (Physical: $70020000; Mapped: $1F0000; Size: $0010000),
    (Physical: $7C500000; Mapped: $060000; Size: $0200000));
  WindowCount = 51;

function Mt7925BarOffset(Address: LongWord; out Offset: LongWord; out L1Value: LongWord): TConnac3Access;
var
  Index: Integer;
  Distance: LongWord;
begin
  L1Value := 0;
  Result := Connac3Direct;
  Offset := Address;
  if Address < $200000 then
    Exit;
  for Index := 0 to WindowCount - 1 do
  begin
    if Address < Windows[Index].Physical then
      Continue;
    Distance := Address - Windows[Index].Physical;
    { The source's test is "ofs > size": the byte past a window counts. }
    if Distance > Windows[Index].Size then
      Continue;
    Offset := Windows[Index].Mapped + Distance;
    Exit;
  end;
  if ((Address >= $18000000) and (Address < $18C00000)) or ((Address >= $70000000) and (Address < $78000000)) or
    ((Address >= $7C000000) and (Address < $7C400000)) then
  begin
    L1Value := Address and $FFFF0000;
    Offset := Mt7925RemapBaseL1 + (Address and $FFFF);
    Exit(Connac3RemapL1);
  end;
  L1Value := Mt7925RemapBaseL2 and $FFFF0000;
  Offset := Mt7925RemapBaseL1;
  Result := Connac3RemapL2;
end;

end.
