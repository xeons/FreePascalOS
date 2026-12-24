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
  Devices the namespace describes that no driver binds because the
  kernel itself has them, as on Linux, where the ACPI PNP scan makes a
  device of each and no PNP driver takes it (the arch code drives the
  hardware directly):
    PNP0000, PNP0001  the 8259 interrupt controller pair (AT and EISA):
                      remapped and masked at start (Hal.LegacyPic), the
                      local and I/O APICs take the interrupts;
    PNP0100           the 8254 interval timer: the clock calibration's
                      reference (Hal.IntervalTimer, Hal.ClockCalibration),
                      its channel 0 silenced when the HPET has IRQ 0.
  Such a node stays without a driver, with the status
  DEVICE-NO-DRIVER/KERNEL-HANDLED and this reason, instead of NO-MATCH.
}
unit Io.KernelHandledDevices;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

{ Why the kernel has Node itself, or nil if it does not. }
function KernelHandledReason(Node: PDeviceNode): PChar;

implementation

uses
  Abi.SystemCalls,
  Io.AcpiMatching;

type
  TKernelHandledId = record
    Id: PChar;
    Reason: PChar;
  end;

const
  PicReason = 'the kernel''s own: the 8259 interrupt controllers are remapped and masked at start (Hal.LegacyPic); ' +
    'the local and I/O APICs take their lines. As on Linux, no driver binds it';
  TimerReason = 'the kernel''s own: the 8254 interval timer is the clock calibration''s reference ' +
    '(Hal.IntervalTimer), its channel 0 silenced when the HPET has IRQ 0. As on Linux, no driver binds it';

  KernelHandledIds: array[0..2] of TKernelHandledId = (
    (Id: 'PNP0000'; Reason: PicReason),
    (Id: 'PNP0001'; Reason: PicReason),
    (Id: 'PNP0100'; Reason: TimerReason));

function KernelHandledReason(Node: PDeviceNode): PChar;
var
  Index: Integer;
begin
  Result := nil;
  if (Node = nil) or (Node^.Bus <> DeviceBusAcpi) then
    Exit;
  for Index := Low(KernelHandledIds) to High(KernelHandledIds) do
    if AcpiIdentityHasId(Node^.Acpi, KernelHandledIds[Index].Id) then
      Exit(KernelHandledIds[Index].Reason);
end;

end.
