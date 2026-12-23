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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}


{
  libdevices: what the machine's devices are, for the Device Manager,
  the devices command and the hardware report. Callers open a source
  (OpenDeviceSource), read a TDeviceTree from it, and build views of it
  (Devices.Views); they never see where the data came from.

  Today the source is the hardware data (CallReadHardwareData). When
  the kernel has the device manager's /dev/devices (M2), OpenDeviceSource
  returns a source over it instead, and nothing above changes.
}
unit Devices.Contents;

{$mode objfpc}{$H+}

interface

uses
  Devices.Model,
  Devices.Source,
  Devices.HardwareReader,
  Devices.KernelReader,
  Devices.Views,
  Devices.Json,
  Devices.KernelLog,
  Devices.TextOutput,
  Devices.Placeholders,
  Devices.Diff,
  Devices.Report;

const
  DeviceManagerFile = '/dev/devices';

{ The running system's devices. }
function OpenDeviceSource: TDeviceSource;
{ A recording made by devices record (or a test's fixture). }
function OpenRecordedSource(const Folder: string): TDeviceSource;

implementation

function OpenDeviceSource: TDeviceSource;
begin
  { /dev/devices (M2) is not served yet: when it is, a source over it
    goes here, chosen when the file opens. }
  Result := THardwareDataSource.Create(TKernelHardwareReader.Create, True);
end;

function OpenRecordedSource(const Folder: string): TDeviceSource;
begin
  Result := THardwareDataSource.Create(TRecordedHardwareReader.Create(Folder), True);
end;

end.
