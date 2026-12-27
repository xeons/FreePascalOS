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
  Host test of the AMD driver's pure logic (make amdgpu-logic-test,
  docs/architecture/amd-graphics.md "The AMD driver", "Tests"): IP discovery and the chip
  families (Navi 2x, 3x, 4x, Phoenix), the video BIOS's ATOM tables and
  the VFCT, the PCI path to a GPU (bridge windows, power and link),
  firmware names and headers (linux-firmware's own files from the folder
  given as the argument, else ~/Downloads/sources/linux-firmware, when
  they are there), VRAM's place, the display registers, page table
  entries, the interrupt and command rings' arithmetic, register fields.

  Prints every failed check and exits with 1 if there was one.
}
program AmdGpuLogicTest;

{$mode objfpc}

uses
  SysUtils,
  AmdTestSupport,
  DiscoveryTests,
  BiosTests,
  MemoryTests,
  ChipTests,
  BusPathTests,
  DisplayPortTests,
  DisplayIoTests,
  DdcTests,
  AtomTests,
  UsbcTests;

begin
  RunDiscoveryTests;
  RunChipTests;
  RunBiosTests;
  RunFirmwareFileTests;
  RunNavi3xFirmwareTests;
  RunPageTableTests;
  RunVramLocationTests;
  RunRingTests;
  RunRegisterTests;
  RunBusPathTests;
  RunDisplayPortTests;
  RunDisplayIoTests;
  RunDdcTests;
  RunAtomTests;
  RunUsbcTests;
  if Failures > 0 then
  begin
    WriteLn('AMDGPU LOGIC TEST: ', Failures, ' of ', Checks, ' checks failed');
    Halt(1);
  end;
  WriteLn('amdgpu-logic-test: all ', Checks, ' checks passed');
end.
