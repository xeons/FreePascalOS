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
  The driver service gives the Device Manager's persistent settings
  (Devices.DeviceSettings: /var/lib/drivers/settings.txt) to the
  running system at its start: the devices disabled are unbound, the
  driver overrides bound, the idle power and wake switches set
  (Devices.PersistentActions' ApplyDeviceSettings); and, every few
  seconds from the boot records' thread, the USB4 devices allowed are
  approved as they are connected. Logged:
    driverservice: settings: disable pci/0000:00:05.0: unbound ...
}
unit DriverService.Settings;

{$mode objfpc}{$H+}

interface

{ At start, before the first boot record. }
procedure ApplySettingsAtStart;
{ The USB4 devices allowed and waiting, approved. }
procedure ApplyApprovalsNow;

implementation

uses
  Classes,
  SysUtils,
  Devices.Model,
  Devices.Source,
  Devices.Contents,
  Devices.DeviceSettings,
  Devices.PersistentActions;

procedure Say(const Text: string);
begin
  WriteLn('driverservice: settings: ', Text);
  Flush(Output);
end;

procedure ApplySettingsAtStart;
var
  Source: TDeviceSource;
  Tree: TDeviceTree;
  Lines: TStringList;
  Count: Integer;
  Index: Integer;
begin
  Source := OpenDeviceSource;
  Tree := TDeviceTree.Create;
  Lines := TStringList.Create;
  try
    if (Source.DeviceManager = nil) or not Source.ReadTree(Tree) then
    begin
      Say('no device manager: the settings are not applied');
      Exit;
    end;
    Count := ApplyDeviceSettings(Source.DeviceManager, Tree, DefaultDriverStateFolder, Lines);
    for Index := 0 to Lines.Count - 1 do
      Say(Lines[Index]);
    Say(Format('%d applied from %s', [Count, IncludeTrailingPathDelimiter(DefaultDriverStateFolder) +
      DeviceSettingsFileName]));
  finally
    Lines.Free;
    Tree.Free;
    Source.Free;
  end;
end;

procedure ApplyApprovalsNow;
var
  Lines: TStringList;
  Index: Integer;
begin
  Lines := TStringList.Create;
  try
    if ApplyApprovals(DefaultDriverStateFolder, Lines) > 0 then
      for Index := 0 to Lines.Count - 1 do
        Say(Lines[Index]);
  finally
    Lines.Free;
  end;
end;

end.
