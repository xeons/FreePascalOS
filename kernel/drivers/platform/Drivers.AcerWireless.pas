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
  acer-wireless: the Acer wireless radio button's ACPI device (10251229,
  "SMKB"), as Linux 7.3.7's acer-wireless.c: its Notify 80h is
  KEY_RFKILL pressed and released (the airplane mode key); any other
  value is logged as an unknown SMKB event.
}
unit Drivers.AcerWireless;

{$mode objfpc}

interface

procedure RegisterAcerWirelessDriver;

implementation

uses
  Abi.SystemCalls,
  Memory.KernelHeap,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiPlatformDrivers,
  Io.AcpiDeviceNotify,
  Io.SparseKeymaps,
  Io.PlatformKeys,
  Debug.Output;

type
  PAcerWireless = ^TAcerWireless;
  TAcerWireless = record
    Device: PPlatformDevice;
    Keys: TPlatformKeys;
  end;

procedure NoteAcerWireless(Context: Pointer; Value: LongWord);
begin
  if Value <> $80 then
  begin
    DebugBeginMessage;
    DebugWriteTag('acer-wireless');
    DebugWrite('Unknown SMKB event: 0x');
    DebugWriteHex(Value, 2);
    DebugWriteLine('');
    DebugEndMessage;
    Exit;
  end;
  ReportPlatformKey(PAcerWireless(Context)^.Keys, LinuxKeyRfKill, Value, 1, True);
end;

function ProbeAcerWireless(Device: PPlatformDevice): Boolean;
var
  Wireless: PAcerWireless;
begin
  Result := False;
  if Device^.Node = nil then
    Exit;
  Wireless := AllocateZeroedKernelMemory(SizeOf(TAcerWireless));
  if Wireless = nil then
    Exit;
  Wireless^.Device := Device;
  InitializePlatformKeys(Wireless^.Keys, 'acer-wireless');
  if not InstallAcpiDeviceNotify(Device^.Node, @NoteAcerWireless, Wireless) then
  begin
    FreeKernelMemory(Wireless);
    Exit;
  end;
  if Device^.DeviceNode <> nil then
    PDeviceNode(Device^.DeviceNode)^.DriverContext := Wireless;
  DebugWriteLine('[acer-wireless] Acer Wireless Radio Control');
  Result := True;
end;

function StopAcerWireless(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  RemoveAcpiDeviceNotify(Device^.Node);
  Result := True;
end;

procedure RemoveAcerWireless(Device: PPlatformDevice; Node: PDeviceNode);
begin
  if (Node <> nil) and (Node^.DriverContext <> nil) then
  begin
    FreeKernelMemory(Node^.DriverContext);
    Node^.DriverContext := nil;
  end;
end;

const
  AcerWirelessIds: array[0..1] of PChar = ('10251229', nil);
  AcerWirelessDriver: TPlatformDriver = (Name: 'acer-wireless'; Ids: @AcerWirelessIds[0];
    Probe: @ProbeAcerWireless);

procedure RegisterAcerWirelessDriver;
begin
  PrepareAcpiDeviceNotify;
  RegisterAcpiPlatformDriver(AcerWirelessDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(AcerWirelessDriver, @StopAcerWireless, @RemoveAcerWireless, nil, nil);
end;

end.
