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
  Hardware feedback on AArch64: none (big.LITTLE capacities come from
  the device tree's capacity-dmips-mhz, Kernel.Arch.ProcessorTopology).
  The same interface as x86-64's Intel HFI, always absent.
}
unit Hal.HardwareFeedback;

{$mode objfpc}

interface

function HardwareFeedbackIsAvailable: Boolean;
function StartHardwareFeedbackOnThisProcessor(PackageKey: LongWord): Boolean;
function ReadHardwareFeedback(PackageKey, Row: LongWord; out Performance, Efficiency: LongWord): Boolean;
function TakeHardwareFeedbackUpdate: Boolean;

implementation

function HardwareFeedbackIsAvailable: Boolean;
begin
  Result := False;
end;

function StartHardwareFeedbackOnThisProcessor(PackageKey: LongWord): Boolean;
begin
  Result := False;
end;

function ReadHardwareFeedback(PackageKey, Row: LongWord; out Performance, Efficiency: LongWord): Boolean;
begin
  Performance := 0;
  Efficiency := 0;
  Result := False;
end;

function TakeHardwareFeedbackUpdate: Boolean;
begin
  Result := False;
end;

end.
