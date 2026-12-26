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
  The built-in half of the usbisotest test driver (driver.test=usb
  only): QEMU's USB audio device (46F4:0002) bound at boot like a
  dual-mode driver's device, so the tests walk the path a real camera
  or keyboard module takes on a laptop - a USB node bound to a relay
  before the driver service has registered the package ("driven from
  user mode by usbisotest once it is installed"), the function's
  streaming interface claimed with it, then the index completing and
  the device manager matching again (Relay.Rematching). Its user-mode
  build is the usbisotest package, run by default; its kernel build
  (driver.mode=usbisotest:kernel) only takes the function and does
  nothing with it.
}
unit Drivers.UsbIsoTestBinding;

{$mode objfpc}

interface

procedure RegisterUsbIsoTestDriver;

implementation

uses
  Abi.SystemCalls,
  Io.DeviceManager,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.UsbCore,
  Drivers.UsbDescriptors,
  Drivers.UsbInterfaces,
  Drivers.UsbFunctionInterfaces,
  Relay.Index,
  Relay.UsbDevices,
  Debug.Output;

const
  IsoTestDriverName = 'usbisotest';
  QemuAudioVendor = $46F4;
  QemuAudioProduct = $0002;
  ClassAudio = $01;
  SubclassControl = $01;

var
  IsoTestMatches: array[0..1] of TDeviceMatch;
  IsoTestDriver: TDriverDescription;
  { The kernel build's context: something to stop. }
  KernelBuildMarker: Byte;

function StopIsoTest(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
begin
  if IsUsbRelayBinding(Context) then
    Exit(UsbRelayStop(Device, UsbInterface, Context, Reason));
  Result := True;
end;

procedure ForgetIsoTest(Device: PUsbDevice; Context: Pointer);
begin
end;

function ProbeIsoTest(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Interfaces: TUsbFunctionInterfaces;
  Index: Integer;
begin
  if DualModeDriverRunsInUserMode(IsoTestDriverName) then
    Exit(BindUsbInterfaceToRelay(Device, UsbInterface, IsoTestDriverName, DriverClassTest, True));
  FindUsbFunctionInterfaces(Device^.Configuration, Device^.ConfigurationLength, UsbInterface^.Number, Interfaces);
  for Index := 1 to Interfaces.Count - 1 do
    UsbClaimInterface(Device, Interfaces.Numbers[Index]);
  UsbSetInterfaceContext(Device, @KernelBuildMarker);
  DebugBeginMessage;
  DebugWriteTag('usb');
  DebugWrite('usbisotest: the kernel build takes the audio function (and does nothing with it)');
  DebugWriteLine('');
  DebugEndMessage;
  Result := True;
end;

procedure RegisterUsbIsoTestDriver;
begin
  if not DriverTestOptionHas('usb') then
    Exit;
  IsoTestMatches[0] := UsbDeviceInterfaceMatch(QemuAudioVendor, QemuAudioProduct, ClassAudio, SubclassControl,
    MatchAny, nil);
  IsoTestMatches[1] := EndOfMatches;
  RegisterUsbInterfaceDriver(IsoTestDriver, IsoTestDriverName, @IsoTestMatches[0], @ProbeIsoTest);
  SetUsbInterfaceDriverStop(IsoTestDriver, @StopIsoTest, @ForgetIsoTest);
  RegisterDualModeDriver(IsoTestDriverName, DriverClassTest, True);
end;

end.
