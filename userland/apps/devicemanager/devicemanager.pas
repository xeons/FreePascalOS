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
  devicemanager - the machine's devices, in a window

  devicemanager [--from PATH] [--view type|connection|resource] [--attention]
                [--page overview|identifiers|resources|driver|log|details]
                [DEVICE]

  The devices on the left in one of three views - by type (the class
  groups: display, network, sound, storage, input...), by connection
  (the buses and what is on each: PCI bridges, USB hubs, the ACPI
  namespace, I2C controllers) or by resource (memory, I/O ports,
  interrupts with their counts and owners, bus numbers) - and the one
  chosen on the right: its name and status, and the pages Overview,
  Identifiers, Resources (with interrupt rates), Driver, Log (the kernel
  log's lines about it) and Details (its configuration space,
  descriptors or EDID decoded). A search box and "Needs attention"
  (devices without a driver) filter the tree. Report writes the
  hardware report with the devices into a folder, serial numbers and
  addresses replaced unless asked to keep them. Read-only: stages M0 and
  M1 of docs/architecture/driver-framework-device-manager.md.

  --attention starts with only the devices that need attention. --from
  reads a recording (devices record) instead of the running
  system; DEVICE (an identifier such as pci/0000:00:1f.3) is chosen at
  start.

  Prints what happens, a line each: "devicemanager: devices N interrupts
  N" after each reading, "view KEY", "page KEY", "chose ID", "search
  TEXT", "filter attention on|off hidden on|off", "report FOLDER",
  "place NAME X Y" (the tree, the search box, the attention box, the
  details, the Copy and Report buttons, the view buttons, screen pixels)
  and "exit".

  The units are in userland/apps/devicemanager: DeviceManager.MainWindow,
  DeviceManager.DeviceTreePane, DeviceManager.DetailPane,
  DeviceManager.DevicePages and DeviceManager.Output; the devices come
  from libdevices (userland/lib/devices).
}
program DeviceManager;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.Windows,
  Devices.Model,
  Devices.Source,
  Devices.Views,
  Devices.Contents,
  DeviceManager.DevicePages,
  DeviceManager.MainWindow;

var
  Window: TDeviceManagerWindow;
  Source: TDeviceSource;
  View: TDeviceView;
  Page: TDevicePage;
  DeviceId: string;
  FromPath: string;
  Attention: Boolean;
  Index: Integer;
  Argument: string;
  Candidate: TDeviceView;
  PageCandidate: TDevicePage;
begin
  View := ViewByType;
  Page := PageOverview;
  DeviceId := '';
  FromPath := '';
  Attention := False;
  Index := 1;
  while Index <= ParamCount do
  begin
    Argument := ParamStr(Index);
    if (Argument = '--from') and (Index < ParamCount) then
    begin
      Inc(Index);
      FromPath := ParamStr(Index);
    end
    else if (Argument = '--view') and (Index < ParamCount) then
    begin
      Inc(Index);
      for Candidate := Low(TDeviceView) to High(TDeviceView) do
        if ViewKey(Candidate) = ParamStr(Index) then
          View := Candidate;
    end
    else if (Argument = '--page') and (Index < ParamCount) then
    begin
      Inc(Index);
      for PageCandidate := Low(TDevicePage) to High(TDevicePage) do
        if DevicePageKeys[PageCandidate] = ParamStr(Index) then
          Page := PageCandidate;
    end
    else if Argument = '--attention' then
      Attention := True
    else
      DeviceId := Argument;
    Inc(Index);
  end;
  if FromPath <> '' then
    Source := OpenRecordedSource(FromPath)
  else
    Source := OpenDeviceSource;
  Window := TDeviceManagerWindow.Create(Source);
  Window.Show;
  Window.Start(View, DeviceId, Page, Attention);
  RunMessageLoop;
  Window.Free;
end.
