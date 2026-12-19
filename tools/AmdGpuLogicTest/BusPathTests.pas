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
  AmdGpu.BusPath: the bridges' windows decoded from their configuration
  space (32-bit memory, 32- and 64-bit prefetchable, closed windows),
  whether they forward a BAR, the power state, the link state a port
  reports, and what a missing function reads. The values are those of
  the Framework Laptop 16's path to its RX 7700S (root port 00:01.1,
  the Navi switch's two ports) as Windows left them: registers at
  0x90D00000, VRAM at 0x80_0000_0000 (8 GiB), doorbells at
  0x82_0000_0000.
}
unit BusPathTests;

{$mode objfpc}

interface

procedure RunBusPathTests;

implementation

uses
  AmdTestSupport,
  AmdGpu.BusPath;

procedure TestWindows;
var
  Windows: TAmdBridgeWindows;
begin
  { Memory 0x90D00000-0x90DFFFFF; prefetchable 64-bit
    0x80_0000_0000-0x82_0FFF_FFFF. }
  DecodeBridgeWindows($90D090D0, $0FF10001, $00000080, $00000082, Windows);
  Check(Windows.MemoryOpen, 'memory window open');
  CheckNumber(Windows.MemoryBase, $90D00000, 'memory window base');
  CheckNumber(Windows.MemoryLimit, $90DFFFFF, 'memory window limit (1 MiB granules)');
  Check(Windows.PrefetchableOpen, 'prefetchable window open');
  CheckNumber(Windows.PrefetchableBase, QWord($8000000000), 'prefetchable base with the upper half');
  CheckNumber(Windows.PrefetchableLimit, QWord($820FFFFFFF), 'prefetchable limit with the upper half');
  Check(BridgeForwards(Windows, $90D00000, 512 * 1024), 'the register BAR is forwarded');
  Check(BridgeForwards(Windows, QWord($8000000000), QWord(8) shl 30), 'the 8 GiB VRAM BAR is forwarded');
  Check(not BridgeForwards(Windows, $90C00000, 512 * 1024), 'a BAR below the window is not forwarded');
  Check(not BridgeForwards(Windows, $90DC0000, 512 * 1024), 'a BAR straddling the window''s end is not forwarded');
  Check(not BridgeForwards(Windows, $90D00000, 0), 'an empty range is not forwarded');
  { A 32-bit prefetchable window ignores the upper registers. }
  DecodeBridgeWindows($90D090D0, $C00FC000, $FFFFFFFF, $FFFFFFFF, Windows);
  CheckNumber(Windows.PrefetchableBase, $C0000000, '32-bit prefetchable base');
  CheckNumber(Windows.PrefetchableLimit, $C00FFFFF, '32-bit prefetchable limit');
  { Closed windows: the base above the limit (what a firmware that never
    set the bridge up leaves, or a bridge with nothing behind it). }
  DecodeBridgeWindows($0000FFF0, $0000FFF1, 0, 0, Windows);
  Check(not Windows.MemoryOpen and not Windows.PrefetchableOpen, 'closed windows');
  Check(not BridgeForwards(Windows, $90D00000, 4096), 'a closed bridge forwards nothing');
end;

procedure TestPowerAndLink;
begin
  CheckNumber(PciPowerStateOf($0008), 0, 'D0 with No_Soft_Reset');
  CheckNumber(PciPowerStateOf($0003), 3, 'D3hot');
  { The root port reports its data link layer (bit 20 of its link
    capabilities); a link up at 16 GT/s x8 has bit 13 of the status. }
  Check(PciLinkStateOf($00704C04, $2084) = AmdLinkActive, 'link active');
  Check(PciLinkStateOf($00704C04, $0084) = AmdLinkDown, 'link down (the platform cut the power)');
  Check(PciLinkStateOf($00404C04, $0084) = AmdLinkUnknown, 'a port that does not report its link');
  Check(PciLinkStateOf($00704C04, $FFFF) = AmdLinkDown, 'a port that reads all ones');
  CheckNumber(PciExpressTypeOf($0042), ExpressTypeRootPort, 'root port type');
  CheckNumber(PciExpressTypeOf($0062), ExpressTypeDownstreamPort, 'downstream port type');
  Check(PciFunctionAnswers($74801002), 'the RX 7700S answers');
  Check(not PciFunctionAnswers($FFFFFFFF), 'all ones: nothing answers');
  Check(not PciFunctionAnswers($0000FFFF), 'vendor FFFF: nothing answers');
  Check(not PciFunctionAnswers(0), 'vendor 0: nothing answers');
end;

procedure RunBusPathTests;
begin
  TestWindows;
  TestPowerAndLink;
end;

end.
