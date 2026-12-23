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
  The i8042 driver's nodes (Io.AcpiCoreDrivers): the namespace's PS/2
  keyboard port (PNP0303 and the other keyboard ids) and its auxiliary,
  mouse, port (PNP0F13, SYN0801...), as Linux's i8042 takes its KBD and
  AUX ports from them (i8042-acpipnpio.h).

  The controller was set up before the namespace was loaded
  (Io.Startup: Drivers.Ps2Keyboard, Drivers.Ps2Mouse); a node's start
  at boot names the port's input device for the input class hold
  (Io.InputClassHolds: /dev/keyboard, the PS/2 mouse's events), its
  stop turns that port off (docs/architecture/stop-and-start.md: the
  port disabled, its interrupt disconnected, keys and buttons held
  released), its start after a stop brings the port up again.
}
unit Drivers.Ps2Nodes;

{$mode objfpc}

interface

{ Io.BuiltinDrivers, after the ACPI core drivers. }
procedure RegisterPs2NodeHooks;

implementation

uses
  Kernel.LedgerOwners,
  Io.Manager,
  Io.PlatformDevices,
  Io.DeviceNodes,
  Io.AcpiCoreDrivers,
  Io.InputClassHolds,
  Drivers.Ps2Keyboard,
  Drivers.Ps2Mouse;

{ The auxiliary port's ids (i8042-acpipnpio.h's pnp_aux_devids). }
function IsAuxiliaryPort(Device: PPlatformDevice): Boolean;
const
  AuxiliaryIds: array[0..10] of PChar = ('AUI0200', 'FJC6000', 'FJC6001', 'PNP0F03', 'PNP0F0B', 'PNP0F0E',
    'PNP0F12', 'PNP0F13', 'PNP0F19', 'PNP0F1C', 'SYN0801');
var
  Index: Integer;
begin
  for Index := 0 to High(AuxiliaryIds) do
    if PlatformDeviceHasId(Device, AuxiliaryIds[Index]) then
      Exit(True);
  Result := False;
end;

function StopPort(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
begin
  if IsAuxiliaryPort(Device) then
    StopPs2Mouse
  else
    StopPs2Keyboard;
  Result := True;
end;

function PortStarted(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
var
  PreviousOwner: TLedgerOwner;
begin
  Result := True;
  if IsAuxiliaryPort(Device) then
  begin
    if Node^.StopCount > 0 then
      Result := RestartPs2Mouse;
    if Ps2MouseIsPresent then
    begin
      PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
      RegisterInputClassDevice(LongWord(Node^.Id), 'PS/2 mouse', nil, @ReleasePs2Buttons, nil);
      LeaveLedgerOwner(PreviousOwner);
    end;
    Exit;
  end;
  if Node^.StopCount > 0 then
    Result := RestartPs2Keyboard;
  if Ps2KeyboardIsPresent then
  begin
    PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
    RegisterInputClassDevice(LongWord(Node^.Id), 'keyboard', PDeviceObject(Ps2KeyboardDevice), @ReleasePs2Keys, nil);
    LeaveLedgerOwner(PreviousOwner);
  end;
end;

procedure RegisterPs2NodeHooks;
var
  Hooks: TAcpiCoreHooks;
begin
  Hooks.Stop := @StopPort;
  Hooks.Started := @PortStarted;
  Hooks.Changed := nil;
  SetAcpiCoreDriverHooks(AcpiDriverI8042, Hooks);
end;

end.
