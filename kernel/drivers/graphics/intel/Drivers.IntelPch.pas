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
  Which south bridge (PCH) sits beside the Intel GPU (docs/architecture/intel-graphics.md,
  "Bring-up order"): the hot-plug detection and the GMBUS pins of the
  display depend on it. It is the Intel ISA bridge (class 06h, subclass
  01h); Drivers.IntelPlatforms names its family.
}
unit Drivers.IntelPch;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Finds the south bridge and records it in Gpu. }
procedure DetectIntelSouthBridge(Gpu: PIntelGpu);

implementation

uses
  Io.Pci,
  Drivers.IntelPlatforms;

const
  IntelVendorId = $8086;
  PciClassBridge = $06;
  PciSubclassIsaBridge = $01;

procedure DetectIntelSouthBridge(Gpu: PIntelGpu);
var
  Index: LongInt;
  Device: PPciDevice;
begin
  Gpu^.SouthBridge := IntelSouthBridgeUnknown;
  Gpu^.SouthBridgeId := 0;
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Device := PciDeviceAt(Index);
    if (Device^.VendorId = IntelVendorId) and (Device^.ClassCode = PciClassBridge) and
       (Device^.Subclass = PciSubclassIsaBridge) then
    begin
      Gpu^.SouthBridgeId := Device^.DeviceId;
      Gpu^.SouthBridge := SouthBridgeOfDeviceId(Device^.DeviceId);
      Exit;
    end;
  end;
end;

end.
