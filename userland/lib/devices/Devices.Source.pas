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
  Where the device tree comes from. Callers (the devices command, the
  Device Manager, the report) ask a TDeviceSource for a TDeviceTree and
  never look behind it: THardwareDataSource reads the hardware data
  (M0 and M1), and TDeviceManagerSource (Devices.ManagerSource, M2) lays
  the device manager's nodes of /dev/devices over what it read;
  OpenDeviceSource (Devices.Contents) chooses.

  THardwareDataSource builds the tree in this order: the machine; the
  PCI functions (the summaries anyone may read, with the whole
  configuration space for root); the platform devices and the I2C
  connections; the USB devices; the displays; the USB4 domains; the
  class devices; the interrupt sources (which need the nodes to
  attribute). When the kernel has no device items (an older kernel, or
  a boot log from another machine) the nodes come from the kernel log
  (Devices.LogNodes).
}
unit Devices.Source;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Devices.Model,
  Devices.HardwareReader,
  Devices.ManagerReader;

type
  TDeviceSource = class
  public
    { The device manager's reader behind the source (its event queue, a
      rescan), nil if it has none. The source keeps it. }
    function DeviceManager: TDeviceManagerReader; virtual;
    { Fills Tree (cleared first); False if nothing could be read (the
      reasons in Tree.Problems). }
    function ReadTree(Tree: TDeviceTree): Boolean; virtual; abstract;
    { The kernel log of this boot, for the Log tab (the caller frees). }
    function KernelLogLines: TStringList; virtual; abstract;
    function Name: string; virtual; abstract;
  end;

  THardwareDataSource = class(TDeviceSource)
  private
    FReader: THardwareReader;
    FOwnsReader: Boolean;
    function ReadPci(Tree: TDeviceTree): Integer;
    function ReadPlatform(Tree: TDeviceTree): Integer;
    function ReadUsb(Tree: TDeviceTree): Integer;
  public
    constructor Create(Reader: THardwareReader; OwnsReader: Boolean);
    destructor Destroy; override;
    function ReadTree(Tree: TDeviceTree): Boolean; override;
    function KernelLogLines: TStringList; override;
    function Name: string; override;
    property Reader: THardwareReader read FReader;
  end;

implementation

uses
  Abi.SystemCalls,
  Devices.PciNodes,
  Devices.UsbNodes,
  Devices.PlatformNodes,
  Devices.SystemNodes,
  Devices.ClassDevices,
  Devices.InterruptNodes,
  Devices.LogNodes;

const
  MaximumItems = 4096;

function TDeviceSource.DeviceManager: TDeviceManagerReader;
begin
  Result := nil;
end;

constructor THardwareDataSource.Create(Reader: THardwareReader; OwnsReader: Boolean);
begin
  inherited Create;
  FReader := Reader;
  FOwnsReader := OwnsReader;
end;

destructor THardwareDataSource.Destroy;
begin
  if FOwnsReader then
    FReader.Free;
  inherited Destroy;
end;

function THardwareDataSource.Name: string;
begin
  Result := FReader.Name;
end;

function THardwareDataSource.KernelLogLines: TStringList;
begin
  Result := FReader.KernelLogLines;
end;

{ The function Index of the root-only list with the same address as
  Summary (the two lists are in the same order, but a hot plug between
  the reads could shift them). }
function FindFullFunction(Reader: THardwareReader; constref Summary: TAbiPciDevice; Index: QWord;
  out Full: TAbiPciFunction): Boolean;
begin
  Result := (Reader.ReadRecord(HardwareDataPciFunction, Index, Full, SizeOf(Full)) = ErrorNone) and
    (Full.Segment = Summary.Segment) and (Full.Bus = Summary.Bus) and (Full.Device = Summary.Device) and
    (Full.FunctionNumber = Summary.FunctionNumber);
end;

function THardwareDataSource.ReadPci(Tree: TDeviceTree): Integer;
var
  Index: QWord;
  Summary: TAbiPciDevice;
  Full: TAbiPciFunction;
  HasFull: Boolean;
  Error: LongInt;
begin
  Result := 0;
  Index := 0;
  repeat
    Error := FReader.ReadRecord(HardwareDataPciDevice, Index, Summary, SizeOf(Summary));
    if Error <> ErrorNone then
      Break;
    HasFull := Tree.ReadAsRoot and FindFullFunction(FReader, Summary, Index, Full);
    if not HasFull then
      Full := Default(TAbiPciFunction);
    AddPciNode(Tree, Summary, HasFull, Full);
    Inc(Result);
    Inc(Index);
  until Index >= MaximumItems;
  if (Error <> ErrorNone) and (Error <> ErrorNotFound) then
    Tree.Problems.Add('PCI devices: error ' + IntToStr(Error));
  LinkPciNodes(Tree);
end;

function THardwareDataSource.ReadPlatform(Tree: TDeviceTree): Integer;
var
  Index: QWord;
  Device: TAbiPlatformDevice;
  Connection: TAbiI2cDevice;
begin
  Result := 0;
  Index := 0;
  while (Index < MaximumItems) and
        (FReader.ReadRecord(HardwareDataPlatformDevice, Index, Device, SizeOf(Device)) = ErrorNone) do
  begin
    AddPlatformNode(Tree, Index, Device);
    Inc(Result);
    Inc(Index);
  end;
  Index := 0;
  while (Index < MaximumItems) and
        (FReader.ReadRecord(HardwareDataI2cDevice, Index, Connection, SizeOf(Connection)) = ErrorNone) do
  begin
    AddI2cConnection(Tree, Connection);
    Inc(Index);
  end;
  LinkPlatformNodes(Tree);
end;

function THardwareDataSource.ReadUsb(Tree: TDeviceTree): Integer;
var
  Devices: TUsbDeviceList;
  Configurations: TUsbConfigurationList;
  Index: QWord;
  Device: TAbiUsbDevice;
  Generation: QWord;
  Attempt: Integer;
  Consistent: Boolean;
begin
  { A device plugged in or out between the reads shifts the list: the
    generation each record carries says so, and the reads start again. }
  Attempt := 0;
  repeat
    Devices := nil;
    Configurations := nil;
    Consistent := True;
    Generation := 0;
    Index := 0;
    while (Index < MaximumItems) and
          (FReader.ReadRecord(HardwareDataUsbDevice, Index, Device, SizeOf(Device)) = ErrorNone) do
    begin
      if Index = 0 then
        Generation := Device.Generation
      else if Device.Generation <> Generation then
        Consistent := False;
      SetLength(Devices, Length(Devices) + 1);
      Devices[High(Devices)] := Device;
      SetLength(Configurations, Length(Configurations) + 1);
      if FReader.ReadItem(HardwareDataUsbConfiguration, Index, Configurations[High(Configurations)]) <> ErrorNone then
        Configurations[High(Configurations)] := nil;
      Inc(Index);
    end;
    Inc(Attempt);
  until Consistent or (Attempt >= 3);
  if not Consistent then
    Tree.Problems.Add('USB devices: the devices kept changing while they were read');
  AddUsbNodes(Tree, Devices, Configurations);
  Result := Length(Devices);
end;

function THardwareDataSource.ReadTree(Tree: TDeviceTree): Boolean;
var
  Lines: TStringList;
  PciCount: Integer;
  UsbCount: Integer;
begin
  Tree.Clear;
  Tree.SourceName := FReader.Name;
  Tree.ReadAsRoot := FReader.IsRoot;
  AddMachineNode(Tree, FReader);
  PciCount := ReadPci(Tree);
  ReadPlatform(Tree);
  UsbCount := ReadUsb(Tree);
  if (PciCount = 0) and (UsbCount = 0) then
  begin
    Lines := FReader.KernelLogLines;
    try
      if AddNodesFromLog(Tree, Lines) > 0 then
        Tree.Problems.Add('The kernel has no device lists: the devices are as the kernel log describes them');
    finally
      Lines.Free;
    end;
  end;
  AddDisplayNodes(Tree, FReader);
  AddUsb4Nodes(Tree, FReader);
  Lines := FReader.ClassDeviceLines;
  try
    AddClassDeviceNodes(Tree, Lines);
  finally
    Lines.Free;
  end;
  AddInterruptSources(Tree, FReader);
  Tree.Link;
  Result := Tree.Count > 1;
  if not Result then
    Tree.Problems.Add('No devices could be read from ' + FReader.Name);
end;

end.
