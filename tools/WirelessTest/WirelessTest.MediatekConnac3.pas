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
  The MT7925's (connac3) address map as mt7925/pci.c __mt7925_reg_addr
  lays it out: low addresses, the fixed windows (with the source's
  inclusive end), the L1 remap window and the L2 window.
}
unit WirelessTest.MediatekConnac3;

{$mode objfpc}{$H+}

interface

procedure TestMediatekConnac3;

implementation

uses
  SysUtils,
  TestChecks,
  MediatekWireless.Connac3Map;

procedure Expect(Address: LongWord; Access: TConnac3Access; Offset, L1Value: LongWord; const Name: string);
var
  GotOffset, GotL1: LongWord;
  Got: TConnac3Access;
begin
  Got := Mt7925BarOffset(Address, GotOffset, GotL1);
  Check((Got = Access) and (GotOffset = Offset) and ((Access = Connac3Direct) or (GotL1 = L1Value)),
    Name + ' (0x' + IntToHex(Address, 8) + ' -> 0x' + IntToHex(GotOffset, 6) + ', L1 0x' + IntToHex(GotL1, 8) + ')');
end;

procedure TestMediatekConnac3;
begin
  Expect($0001F0, Connac3Direct, $0001F0, 0, 'below 2 MiB as it is');
  Expect($155024, Connac3Direct, $155024, 0, 'the L1 remap register itself');
  Expect($54000010, Connac3Direct, $002010, 0, 'WFDMA PCIE0 MCU DMA0');
  Expect($7C060010, Connac3Direct, $0E0010, 0, 'CONN_HOST_CSR_TOP (LPCR)');
  Expect($7C000140, Connac3Direct, $0F0140, 0, 'the WFSYS reset (CONN_INFRA)');
  Expect($820D4230, Connac3Direct, $034230, 0, 'WF_WTBLON');
  Expect($820C8000, Connac3Direct, $00C000, 0, 'the PSE');
  Expect($830C1000, Connac3Direct, $001000, 0, 'a window''s end byte (the source''s "ofs > size")');
  Expect($7C600000, Connac3Direct, $160000, 0, 'the 2 MiB remap window at 0x7c500000');
  Expect($70010200, Connac3RemapL1, $130200, $70010000, 'the chip id through L1');
  Expect($18060010, Connac3RemapL1, $130010, $18060000, 'TOP_LPCR through L1');
  Expect($7C3F0004, Connac3RemapL1, $130004, $7C3F0000, 'the top of the CONN_INFRA L1 range');
  Expect($7C400000, Connac3RemapL2, $130000, $18500000, 'past the L1 ranges: the L2 window');
  Expect($A0000000, Connac3RemapL2, $130000, $18500000, 'another address through L2');
end;

end.
