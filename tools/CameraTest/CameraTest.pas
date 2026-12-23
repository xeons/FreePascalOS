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
  Host test of the USB video class driver's pure parts (make
  camera-test): descriptors, probe and commit, picture controls and the
  endpoint contexts of alternate settings (UvcDescriptorTests); payload
  headers, frame assembly and the xHCI isochronous bookkeeping
  (UvcStreamTests); the user-mode build (the usb-video package) against
  the modelled camera and on its recorded bus capture (UvcUserModeTests;
  --record writes the capture anew). QEMU has no USB video device, so
  this is where the driver's decisions are checked before the camera
  itself.

  Prints every failed check and exits with 1 if there was one.
}
program CameraTest;

{$mode objfpc}

uses
  CameraTestChecks,
  UvcDescriptorTests,
  UvcStreamTests,
  UvcUserModeTests;

begin
  TestUvcDescriptors;
  TestUvcStreams;
  TestUvcUserMode;
  if Failures > 0 then
  begin
    WriteLn('CAMERA TEST: ', Failures, ' checks failed');
    Halt(1);
  end;
  WriteLn('CAMERA TEST: all checks passed');
end.
