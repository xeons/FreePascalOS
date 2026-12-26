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
  The SMBus function of AMD's (and ATI's, Hygon's) fusion controller
  hubs: 1002:4385 (SBx00), 1022:780B (Hudson-2), 1022:790B and
  1D94:790B (Kern and later, the FCH of every Zen machine). Linux 7.3.7
  has two drivers on it: i2c-piix4 binds it as an SMBus host, and
  sp5100_tco finds it (pci_match_id over every device) for its watchdog.
  Here this driver binds it and makes the watchdog its sub-function,
  "amd-fch-smbus.sp5100-tco" (Drivers.Sp5100Tco, which reads the
  function's vendor, device and revision through its parent); the SMBus
  host itself (i2c-piix4) is not driven yet.
}
unit Drivers.AmdFchSmbus;

{$mode objfpc}

interface

procedure RegisterAmdFchSmbusDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.Pci,
  Io.PciBus,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.SubFunctionMatching,
  Io.SubFunctions;

function StartFchSmbus(Node: PDeviceNode): TDeviceStartStatus;
var
  Identity: TSubFunctionIdentity;
begin
  if PciOfNode(Node) = nil then
    Exit(DeviceStartDeclined);
  ZeroMemory(@Identity, SizeOf(Identity));
  CopyText(@Identity.Name[0], 'amd-fch-smbus.sp5100-tco', SizeOf(Identity.Name));
  CreateSubFunctionNode(Node, 'watchdog', Identity, 'SP5100/SB800 TCO watchdog', nil);
  Result := DeviceStartOk;
end;

function StopFchSmbus(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
end;

var
  FchMatches: array[0..4] of TDeviceMatch;
  FchDescription: TDriverDescription;

procedure RegisterAmdFchSmbusDriver;
begin
  { sp5100_tco_pci_tbl. }
  FchMatches[0] := PciDeviceMatch($1002, $4385, nil);
  FchMatches[1] := PciDeviceMatch($1022, $780B, nil);
  FchMatches[2] := PciDeviceMatch($1022, $790B, nil);
  FchMatches[3] := PciDeviceMatch($1D94, $790B, nil);
  FchMatches[4] := EndOfMatches;
  RegisterPciDriver(FchDescription, 'amd-fch-smbus', @FchMatches[0], DeviceServiceIoSystem, @StartFchSmbus);
  FchDescription.StopDevice := @StopFchSmbus;
end;

end.
