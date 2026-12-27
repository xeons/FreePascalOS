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

  When the kernel has the device manager's /dev/devices (M2), the
  source is its nodes laid over the hardware data (Devices.ManagerSource);
  otherwise the hardware data alone (CallReadHardwareData). A recording
  with a "devices" folder (devices record) is read the same way. Live
  updates follow the source's DeviceManager with Devices.EventStream.
}
unit Devices.Contents;

{$mode objfpc}{$H+}

interface

uses
  Devices.Model,
  Devices.Source,
  Devices.HardwareReader,
  Devices.KernelReader,
  Devices.ManagerReader,
  Devices.ManagerKernel,
  Devices.ManagerTexts,
  Devices.ManagerNodes,
  Devices.ClassDeviceNodes,
  Devices.ManagerSource,
  Devices.EventStream,
  Devices.Views,
  Devices.PowerTexts,
  Devices.Timeline,
  Devices.BootHistory,
  Devices.BootSets,
  Devices.HealthDumps,
  Devices.DeviceSettings,
  Devices.PersistentActions,
  Devices.Parity,
  Devices.DriverTexts,
  Devices.DevicePages,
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

uses
  SysUtils;

function OpenDeviceSource: TDeviceSource;
var
  Hardware: TDeviceSource;
  Manager: TKernelDeviceManagerReader;
begin
  Hardware := THardwareDataSource.Create(TKernelHardwareReader.Create, True);
  Manager := TKernelDeviceManagerReader.Create(DeviceManagerFile);
  if Manager.Opened then
    Result := TDeviceManagerSource.Create(Hardware, Manager)
  else
  begin
    Manager.Free;
    Result := Hardware;
  end;
end;

function OpenRecordedSource(const Folder: string): TDeviceSource;
var
  Hardware: TDeviceSource;
  ManagerFolder: string;
begin
  Hardware := THardwareDataSource.Create(TRecordedHardwareReader.Create(Folder), True);
  ManagerFolder := IncludeTrailingPathDelimiter(Folder) + DeviceManagerFolderName;
  if DirectoryExists(ManagerFolder) then
    Result := TDeviceManagerSource.Create(Hardware, TRecordedDeviceManagerReader.Create(ManagerFolder))
  else
    Result := Hardware;
end;

end.
