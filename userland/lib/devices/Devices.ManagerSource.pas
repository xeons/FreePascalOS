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
  The M2 back end: the hardware data's tree (THardwareDataSource) with
  the device manager's nodes laid over it (Devices.ManagerNodes), so
  the PCI functions have their real states, reasons, bindings and
  links, the buses without nodes yet keep what the hardware data says,
  and the tree carries the timeline of this boot.
}
unit Devices.ManagerSource;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Devices.Model,
  Devices.Source,
  Devices.ManagerReader;

type
  TDeviceManagerSource = class(TDeviceSource)
  private
    FHardware: TDeviceSource;
    FManager: TDeviceManagerReader;
  public
    { Takes both over. }
    constructor Create(Hardware: TDeviceSource; Manager: TDeviceManagerReader);
    destructor Destroy; override;
    function ReadTree(Tree: TDeviceTree): Boolean; override;
    function KernelLogLines: TStringList; override;
    function Name: string; override;
    function DeviceManager: TDeviceManagerReader; override;
  end;

implementation

uses
  Devices.ManagerNodes;

constructor TDeviceManagerSource.Create(Hardware: TDeviceSource; Manager: TDeviceManagerReader);
begin
  inherited Create;
  FHardware := Hardware;
  FManager := Manager;
end;

destructor TDeviceManagerSource.Destroy;
begin
  FManager.Free;
  FHardware.Free;
  inherited Destroy;
end;

function TDeviceManagerSource.ReadTree(Tree: TDeviceTree): Boolean;
begin
  Result := FHardware.ReadTree(Tree);
  if MergeDeviceManagerNodes(Tree, FManager) then
  begin
    Tree.SourceName := FManager.Name + ' and ' + Tree.SourceName;
    Result := Tree.Count > 1;
  end;
end;

function TDeviceManagerSource.KernelLogLines: TStringList;
begin
  Result := FHardware.KernelLogLines;
end;

function TDeviceManagerSource.Name: string;
begin
  Result := FManager.Name + ' and ' + FHardware.Name;
end;

function TDeviceManagerSource.DeviceManager: TDeviceManagerReader;
begin
  Result := FManager;
end;

end.
