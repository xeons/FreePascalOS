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
  The class devices: what drivers publish for programs, the device
  files under /dev (disks, sound, cameras, gamepads, displays) and the
  network interfaces. Until the kernel says which device published
  which (M2's /dev/devices), they are nodes of their own under a
  "Device files and interfaces" group in By connection, and in their
  class group in By type: "has a device file or not", M0's status.
}
unit Devices.ClassDevices;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model;

const
  ClassDeviceGroupId = 'class';

{ Adds a node for each of Lines (THardwareReader.ClassDeviceLines). }
procedure AddClassDeviceNodes(Tree: TDeviceTree; Lines: TStrings);
{ The class group of a device file's name ("audio0": Sound). }
function DeviceFileGroup(const Name: string): TDeviceClassGroup;
{ The "Device files and interfaces" group node (made if missing). }
function EnsureClassDeviceGroup(Tree: TDeviceTree): TDeviceNode;

implementation

uses
  SysUtils;

function StartsWith(const Text, Prefix: string): Boolean;
begin
  Result := Copy(Text, 1, Length(Prefix)) = Prefix;
end;

function DeviceFileGroup(const Name: string): TDeviceClassGroup;
begin
  if StartsWith(Name, 'disk') then
    Result := GroupStorage
  else if StartsWith(Name, 'audio') then
    Result := GroupSound
  else if StartsWith(Name, 'camera') then
    Result := GroupCameras
  else if StartsWith(Name, 'gamepad') or StartsWith(Name, 'input') or StartsWith(Name, 'mouse') or
          StartsWith(Name, 'keyboard') then
    Result := GroupInput
  else if StartsWith(Name, 'display') or StartsWith(Name, 'dri') or StartsWith(Name, 'backlight') then
    Result := GroupDisplay
  else if StartsWith(Name, 'bluetooth') then
    Result := GroupBluetooth
  else if StartsWith(Name, 'tpm') then
    Result := GroupFirmwareSecurity
  else if StartsWith(Name, 'battery') then
    Result := GroupPower
  else
    Result := GroupOther;
end;

function DeviceFileKind(Group: TDeviceClassGroup): string;
begin
  case Group of
    GroupStorage: Result := 'disk';
    GroupSound: Result := 'sound device';
    GroupCameras: Result := 'camera';
    GroupInput: Result := 'input device';
    GroupDisplay: Result := 'display device';
    GroupBluetooth: Result := 'Bluetooth device';
    GroupFirmwareSecurity: Result := 'security device';
    GroupPower: Result := 'power device';
  else
    Result := 'device';
  end;
end;

function EnsureGroup(Tree: TDeviceTree): TDeviceNode;
begin
  Result := Tree.Find(ClassDeviceGroupId);
  if Result <> nil then
    Exit;
  Result := TDeviceNode.Create(ClassDeviceGroupId, BusGroup);
  Result.Name := 'Device files and interfaces';
  Result.NameSource := 'what drivers publish for programs';
  Result.Groups := [GroupOther];
  Result.IsBus := True;
  Result.IsHidden := False;
  Result.ParentId := RootNodeId;
  Result.Status := StatusStarted;
  Tree.Add(Result);
end;

function EnsureClassDeviceGroup(Tree: TDeviceTree): TDeviceNode;
begin
  Result := EnsureGroup(Tree);
end;

procedure AddClassDeviceNodes(Tree: TDeviceTree; Lines: TStrings);
var
  Line: string;
  Fields: TStringList;
  Node: TDeviceNode;
  Name: string;
  Group: TDeviceClassGroup;
begin
  Fields := TStringList.Create;
  try
    Fields.Delimiter := #9;
    Fields.StrictDelimiter := True;
    for Line in Lines do
    begin
      Fields.DelimitedText := Line;
      if Fields.Count < 2 then
        Continue;
      EnsureGroup(Tree);
      if Fields[0] = 'network' then
      begin
        Name := Fields[1];
        Node := TDeviceNode.Create('net/' + Name, BusDeviceFile);
        if StartsWith(Name, 'lo') then
          Node.Groups := [GroupSystem]
        else
          Node.Groups := [GroupNetwork];
        Node.Name := 'Network interface ' + Name;
        if (Fields.Count > 2) and (Fields[2] <> '') then
          Node.Name := Node.Name + ' (' + Fields[2] + ')';
        Node.NameSource := 'the network stack';
        Node.Location := 'network interface ' + Name;
        Node.AddProperty('Interface', Name);
        if (Fields.Count > 3) and (Fields[3] <> '') then
          Node.AddProperty('Hardware address', Fields[3], True);
        Node.LogTags.Add('network');
        Node.LogMarks.Add(Name);
      end
      else
      begin
        Name := ExtractFileName(Fields[1]);
        Group := DeviceFileGroup(Name);
        Node := TDeviceNode.Create('dev/' + Name, BusDeviceFile);
        Node.Groups := [Group];
        Node.Name := Fields[1];
        Node.NameSource := 'its device file';
        Node.Location := Fields[1];
        Node.AddProperty('Device file', Fields[1]);
        Node.AddProperty('Kind', DeviceFileKind(Group));
        Node.LogMarks.Add(Name);
      end;
      Node.Status := StatusStarted;
      Node.StatusText := 'published by its driver';
      Node.ParentId := ClassDeviceGroupId;
      Tree.Add(Node);
    end;
  finally
    Fields.Free;
  end;
end;

end.
