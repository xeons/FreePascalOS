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
  What a content process's pages may learn of the device (Web.DeviceInfo:
  navigator.deviceMemory and the Keyboard Map API): the system's memory
  and keyboard layout, read once at start, before the sandbox closes the
  system calls that tell them.
}
unit WebContent.DeviceInfo;

{$mode objfpc}
{$H+}

interface

{ Reads the device's memory, processors and keyboard layout and gives
  them to the engine. }
procedure RememberDeviceInfo;

implementation

uses
  Sys.Information,
  Sys.SystemUsage,
  Sys.Keyboard,
  Web.DeviceInfo;

var
  MemoryBytes: Int64;
  LayoutName: string;
  Processors: Integer;

function RememberedMemory: Int64;
begin
  Result := MemoryBytes;
end;

function RememberedLayout: string;
begin
  Result := LayoutName;
end;

function RememberedProcessors: Integer;
begin
  Result := Processors;
end;

procedure RememberDeviceInfo;
var
  Usage: TSystemUsage;
  Settings: TKeyboardSettings;
  Information: TSystemInformation;
begin
  if GetSystemUsage(Usage) >= 0 then
    MemoryBytes := Int64(Usage.TotalMemory);
  if GetKeyboardSettings(Settings) >= 0 then
    LayoutName := Settings.Layout;
  if GetSystemInformation(Information) >= 0 then
    Processors := Information.ProcessorCount;
  DeviceMemoryQuery := @RememberedMemory;
  ProcessorCountQuery := @RememberedProcessors;
  KeyboardLayoutQuery := @RememberedLayout;
end;

end.
