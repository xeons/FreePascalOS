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
  libdevices' M2 back end on the host: the made-up machine's hardware
  data with its device manager's records (DevicesTest.ManagerRecords)
  laid over it - each device once, real states and status codes, the
  PCI core's bridges kept, why each driver, links, history, a remembered
  device beside the one that came back, a node the hardware data does
  not have, the buses without nodes untouched, the drivers and the
  timeline - then the views, text and JSON of it, the event stream (an
  event, the generation moving, events lost) and a reading whose
  generation moves between two pages, read again.
}
unit DevicesTest.Manager;

{$mode objfpc}
{$H+}

interface

procedure CheckDeviceManager(const Scratch: string);

implementation

uses
  Classes,
  SysUtils,
  Contnrs,
  TestChecks,
  Abi.SystemCalls,
  Json.Values,
  Devices.Model,
  Devices.HardwareReader,
  Devices.Source,
  Devices.ManagerReader,
  Devices.ManagerNodes,
  Devices.ManagerSource,
  Devices.ManagerOutput,
  Devices.EventStream,
  Devices.Views,
  Devices.PowerTexts,
  Devices.Timeline,
  Devices.BootHistory,
  Devices.HealthDumps,
  Devices.BootSets,
  Devices.DeviceSettings,
  Devices.Parity,
  Devices.DriverTexts,
  Devices.DevicePages,
  Devices.Json,
  Devices.TextOutput,
  DevicesTest.Records,
  DevicesTest.ManagerRecords;

type
  { Gives the nodes three at a time, and the second page of the first
    reading at another generation (a device plugged in meanwhile). }
  TShiftingReader = class(TRecordedDeviceManagerReader)
  public
    Calls: Integer;
    function Control(Code: QWord; var Data; Size: QWord): LongInt; override;
  end;

function TShiftingReader.Control(Code: QWord; var Data; Size: QWord): LongInt;
var
  List: PAbiDevicesNodeList;
begin
  Result := inherited Control(Code, Data, Size);
  if (Code <> ControlDevicesListNodes) or (Result <> ErrorNone) then
    Exit;
  List := @Data;
  Inc(Calls);
  if List^.Count > 3 then
  begin
    List^.Count := 3;
    List^.More := 1;
  end;
  if Calls = 2 then
    List^.Generation := List^.Generation + 1;
end;

function CountWithPrefix(Tree: TDeviceTree; const Prefix: string): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to Tree.Count - 1 do
    if Copy(Tree[Index].Id, 1, Length(Prefix)) = Prefix then
      Inc(Result);
end;

function ManagerSource(const Folder: string): TDeviceSource;
begin
  Result := TDeviceManagerSource.Create(THardwareDataSource.Create(TRecordedHardwareReader.Create(Folder), True),
    TRecordedDeviceManagerReader.Create(IncludeTrailingPathDelimiter(Folder) + DeviceManagerFolderName));
end;

function WithIdentifier(Tree: TDeviceTree; const Identifier: string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Tree.Count - 1 do
    if Tree[Index].Identifiers.IndexOf(Identifier) >= 0 then
      Result := Trim(Result + ' ' + Tree[Index].Id);
end;

{ USB's kernel nodes over the hardware data's: one entry each, a
  device's vendor and product ids its own, not its interfaces'. }
procedure CheckUsbNodes(Tree: TDeviceTree);
var
  Node: TDeviceNode;
begin
  Check(CountWithPrefix(Tree, 'usb/1-2.1') = 2, 'the keyboard and its interface once each');
  Node := Tree.Find('usb/1-2.1');
  Check((Node <> nil) and (Node.KernelId = 12) and (Node.Identifiers.IndexOf('046d:c31c') >= 0) and
    (Node.Identifiers.IndexOf('usb:v046DpC31Cd0100') >= 0) and (Node.Identifiers.IndexOf('usb:dc00') >= 0),
    'the keyboard has the hardware data''s and the kernel''s ids');
  Check((Node <> nil) and (Node.Name <> 'USB device'), 'the keyboard keeps the hardware data''s name');
  Check(WithIdentifier(Tree, 'usb:v046DpC31C') = 'usb/1-2.1', 'usb:v046DpC31C finds the keyboard only');
  Check(WithIdentifier(Tree, '046d:c31c') = 'usb/1-2.1', '046d:c31c finds the keyboard only');
  Node := Tree.Find('usb/1-2.1:1.0');
  Check((Node <> nil) and (Node.KernelId = 13) and (Node.Driver = 'hid') and
    (Node.Identifiers.IndexOf('usb:ic03isc01ip01') >= 0) and (Node.Identifiers.IndexOf('usb:ic03') >= 0) and
    (Node.Identifiers.IndexOf('usb:dc00') < 0), 'the interface has its own ids, not its device''s');
  Check((Node <> nil) and (Node.PropertyValue('Device''s vendor and product') = '046d:c31c'),
    'and its device''s vendor and product as a property');
  Check(WithIdentifier(Tree, 'usb:v0627p0001') = 'usb/1-4', 'a device the hardware data lacks: one node');
  Node := Tree.Find('usb/1-4');
  Check((Node <> nil) and (Node.Identifiers.IndexOf('0627:0001') >= 0) and (Node.Parent <> nil) and
    (Node.Parent.Id = 'pci/0000:00:14.0') and Node.HotPlugged, 'its ids, on the xHCI controller');
  Node := Tree.Find('usb/1-4:1.0');
  Check((Node <> nil) and (Node.Parent <> nil) and (Node.Parent.Id = 'usb/1-4') and (GroupInput in Node.Groups) and
    (Node.Identifiers.IndexOf('usb:ic03isc00ip00') >= 0) and (Node.Identifiers.IndexOf('0627:0001') < 0),
    'its interface: input, its own ids');
  Node := Tree.Find('usb/1-3');
  Check((Node <> nil) and (Node.KernelId = 0), 'a device without a kernel node keeps the hardware data''s');
  Check(CountWithPrefix(Tree, 'node/') = 0, 'no node the merge could not place');
end;

{ ACPI's and I2C's kernel nodes on the hardware data's namespace
  paths: one entry each, the hardware data's names kept. }
procedure CheckAcpiNodes(Tree: TDeviceTree);
var
  Node: TDeviceNode;
begin
  Node := Tree.Find('acpi/\_SB_.PCI0.LPC0.EC0_');
  Check((Node <> nil) and (Node.KernelId = 16) and (Node.Driver = 'ec') and
    (Node.Identifiers.IndexOf('acpi:PNP0C09') >= 0), 'the EC by its namespace path, with its driver');
  Check((Node <> nil) and (Node.KernelName = 'acpi/PNP0C09:00'), 'and the device manager''s name of it');
  Check((Tree.Find('usb/1-2.1') <> nil) and (Tree.Find('usb/1-2.1').KernelName = ''),
    'no second name where both name it alike');
  Node := Tree.Find('acpi/\_SB_.I2CA.TPAD');
  Check((Node <> nil) and (Node.KernelId = 18) and (Node.Driver = 'i2c-hid') and
    (Node.Identifiers.IndexOf('i2c:PIXA3854:00') >= 0) and (Node.ParentId = 'acpi/\_SB_.I2CA'),
    'the I2C touchpad by its path, on its controller');
  Node := Tree.Find('acpi/\_SB_.TPM_');
  Check((Node <> nil) and (Node.KernelId = 19) and (Pos('TPM 2.0', Node.Name) = 1), 'the TPM keeps its name');
  Check((CountWithPrefix(Tree, 'acpi/PNP0C09') = 0) and (CountWithPrefix(Tree, 'acpi/AMDI0010') = 0) and
    (CountWithPrefix(Tree, 'i2c/') = 0) and (CountWithPrefix(Tree, 'acpi/MSFT0101') = 0),
    'no second entry by Linux''s device name');
  Node := Tree.Find('acpi/LNXPWRBN:00');
  Check((Node <> nil) and (Node.KernelId = 20) and (Node.Driver = 'button'),
    'the fixed power button, a node of its own');
end;

procedure CheckNodes(Tree: TDeviceTree);
var
  Node: TDeviceNode;
  Index: Integer;
  Found: Boolean;
begin
  Check(Tree.HasDeviceManager and (Tree.Generation = SyntheticGeneration), 'the device manager was read');
  Check(Tree.Root.KernelId = 1, 'the root is the device manager''s node 1');
  Check(CountWithPrefix(Tree, 'pci/0000:00:1f.3') = 1, 'the audio controller appears once');
  Check(CountWithPrefix(Tree, 'pci/0000:00:14.0') = 1, 'the xHCI controller appears once');
  Check(CountWithPrefix(Tree, 'pci/0000:00:00.0') = 1, 'the host bridge appears once');
  Check(CountWithPrefix(Tree, 'pci/0000:01:00.0') = 2, 'the NVMe drive: the connected one and its record');
  Node := Tree.Find('pci/0000:00:1f.3');
  Check((Node <> nil) and (Node.Status = StatusDisabled) and (Node.KernelId = 6), 'the audio controller is disabled');
  if Node <> nil then
  begin
    Check(Node.StatusCode = 'DEVICE-DISABLED/DRIVER-DISABLED', 'with its status code');
    Check(Pos('driver.disable=hd-audio', Node.StatusText) > 0, 'and the reason');
    Check((Length(Node.Candidates) = 1) and (Node.Candidates[0].Outcome = 'disabled') and
      (Node.Candidates[0].Driver = 'hd-audio'), 'its candidate hd-audio is disabled');
    Check(NodeNeedsAttention(Node), 'it needs attention');
    Check(Node.NameSource = 'from its vendor and class codes', 'it keeps the hardware data''s name');
  end;
  Node := Tree.Find('pci/0000:00:00.0');
  Check((Node <> nil) and (Node.Status = StatusStarted) and Node.DriverImplied and (Node.StatusCode = ''),
    'the host bridge stays the PCI core''s');
  Node := Tree.Find('pci/0000:00');
  Check((Node <> nil) and (Node.KernelId = 2) and (Node.Status = StatusStarted), 'the root bus is node 2, the core''s');
  Node := Tree.Find('pci/0000:00:14.0');
  Check((Node <> nil) and (Node.Driver = 'xhci') and (Node.BindingRule = 'pci:c0c0330') and
    (Node.BindingRank = 'class'), 'xHCI: bound by its class rule');
  Check((Node <> nil) and (Length(Node.Candidates) = 1) and (Node.Candidates[0].Outcome = 'won'), 'which won');
  Node := Tree.Find('pci/0000:01:00.0');
  Check((Node <> nil) and (Node.KernelId = 8) and (Node.Status = StatusStarted) and Node.HotPlugged and
    not Node.Remembered, 'the NVMe drive that came back has the place');
  Check((Node <> nil) and (Node.Parent <> nil) and (Node.Parent.Id = 'pci/0000:00:1c.0'), 'behind its root port');
  Node := Tree.FindKernelNode(7);
  Check((Node <> nil) and Node.Remembered and Node.IsHidden and (Node.Status = StatusGone) and
    (Node.Id = 'pci/0000:01:00.0#2'), 'its earlier self is remembered beside it');
  Check((Node <> nil) and (Pos('its driver was nvme', Node.StatusText) > 0) and (Node.StateTime = 1050),
    'with its driver and when it was last seen');
  Check((Node <> nil) and not NodeNeedsAttention(Node), 'a remembered device is no problem');
  Node := Tree.Find('pci/0000:00:1f.4');
  Check((Node <> nil) and (Node.KernelId = 9) and (Node.Status = StatusWaiting), 'the SMBus controller waits');
  if Node <> nil then
  begin
    Check((Node.Parent <> nil) and (Node.Parent.Id = 'pci/0000:00'), 'a node of its own, on the root bus');
    Check(Node.StatusCode = 'DEVICE-WAITING/SUPPLIER-DISABLED', 'its status code');
    Check((Length(Node.Links) = 1) and Node.Links[0].Supplier and (Node.Links[0].OtherId = 'pci/0000:00:1f.3') and
      (Node.Links[0].OtherStatus = StatusDisabled), 'its supplier link names the audio controller');
    Check(Node.Identifiers.IndexOf('8086:a0a3') >= 0, 'its identifiers from the records');
    Check(GroupSystem in Node.Groups, 'its class from the class code');
    Found := False;
    for Index := 0 to Node.ResourceCount - 1 do
      if (Node.Resources[Index].Kind = ResourceDma) and (Pos('translated', Node.Resources[Index].Text) > 0) then
        Found := True;
    Check(Found, 'its DMA domain');
    Check((Node.ResourceCount >= 2) and not Node.Resources[0].HasAddress, 'its ports without an address');
    Check((Length(Node.History) = 2) and (Node.History[1].Status = StatusWaiting), 'its history');
  end;
  Node := Tree.Find('pci/0000:00:02.0');
  Check((Node <> nil) and (Node.Status = StatusFailed) and (Length(Node.Candidates) = 2) and
    (Node.Candidates[1].Outcome = 'not tried'), 'the display controller failed; the next was not tried');
  CheckUsbNodes(Tree);
  CheckAcpiNodes(Tree);
  Check(Length(Tree.Drivers) = 4, 'the four drivers');
  Check((Length(Tree.Drivers) = 4) and Tree.Drivers[2].Disabled and (Tree.Drivers[2].Name = 'hd-audio'),
    'hd-audio is disabled');
  Check(Tree.EventCount = 5, 'the timeline has five events');
  Check(Tree.EventsLost = 2, 'the two oldest are lost');
  Check((Tree.EventCount = 5) and (Tree.Event(0).NodeId = 'pci/0000:00:1f.3') and (Tree.Event(0).Kind = 'state'),
    'the first is the audio controller''s');
  Check((Tree.EventCount = 5) and (Tree.Event(4).Kind = 'bound') and (Tree.Event(4).Driver = 'nvme') and
    (Tree.Event(4).NodeId = 'pci/0000:01:00.0'), 'the last binds nvme');
end;

{ Phase 8: the Power part, and the views By driver, By dependency, By
  power and Problems. }
function FindItem(Item: TDeviceViewItem; const Key: string): TDeviceViewItem;
var
  Index: Integer;
begin
  for Index := 0 to Item.Count - 1 do
  begin
    if Item[Index].Key = Key then
      Exit(Item[Index]);
    Result := FindItem(Item[Index], Key);
    if Result <> nil then
      Exit;
  end;
  Result := nil;
end;

procedure CheckControlViews(Tree: TDeviceTree);
var
  Node: TDeviceNode;
  Root: TDeviceViewItem;
  Group: TDeviceViewItem;
  Lines: TStringList;
begin
  Node := Tree.Find('pci/0000:00:14.0');
  Check((Node <> nil) and Node.Power.Known and (Node.Power.BusState = 'D3hot'), 'xHCI: its power part is read');
  Check((Node <> nil) and (PowerGroupOf(Node) = PowerGroupSuspended), 'xHCI is in the powered down group');
  Check((Node <> nil) and (PowerStateText(Node) = 'suspended (D3hot)'), 'xHCI''s power state in words');
  Lines := TStringList.Create;
  try
    if Node <> nil then
      AddPowerLines(Node, Lines);
    Check(Lines.IndexOf('Wake: capable, armed now') >= 0, 'its Power tab: wake armed');
    Check(Lines.IndexOf('Standby constraint: needs D3hot; met at the last suspend') >= 0,
      'its Power tab: the standby constraint met');
    Check(Lines.IndexOf('Idle delay: 2000 ms') >= 0, 'its Power tab: the idle delay');
    Check(Lines.IndexOf('Time: 1 s active, 3 s suspended (75% suspended)') >= 0, 'its Power tab: the time');
  finally
    Lines.Free;
  end;
  Node := Tree.Find('pci/0000:01:00.0');
  Check((Node <> nil) and (PowerGroupOf(Node) = PowerGroupActive), 'the NVMe drive is active');
  Root := BuildView(Tree, ViewByPower, NoFilter);
  try
    Group := FindItem(Root, 'power/suspended');
    Check((Group <> nil) and (Group.Count = 1) and (Group[0].Key = 'pci/0000:00:14.0'), 'By power: xHCI powered down');
    Group := FindItem(Root, 'power/active');
    Check((Group <> nil) and (Group.Count = 1) and (Pos('by its classes', Group[0].Detail) > 0),
      'By power: the NVMe drive active, with who holds it');
  finally
    Root.Free;
  end;
  Root := BuildView(Tree, ViewByDriver, NoFilter);
  try
    Group := FindItem(Root, 'driver/xhci');
    Check((Group <> nil) and (Group.Count = 1) and (Group[0].Key = 'pci/0000:00:14.0'), 'By driver: xhci holds xHCI');
    Group := FindItem(Root, 'group/no-driver');
    Check((Group <> nil) and (FindItem(Group, 'pci/0000:00:1f.3') <> nil), 'By driver: the disabled audio has none');
  finally
    Root.Free;
  end;
  Root := BuildView(Tree, ViewByDependency, NoFilter);
  try
    Group := nil;
    if Root.Count > 0 then
      Group := Root[0];
    Check((Root.Count = 1) and (Group.Node <> nil) and (Group.Node.Id = 'pci/0000:00:1f.3') and (Group.Count = 1) and
      (Group[0].Node.Id = 'pci/0000:00:1f.4'), 'By dependency: the audio controller, and the SMBus waiting on it');
  finally
    Root.Free;
  end;
  Root := BuildView(Tree, ViewProblems, NoFilter);
  try
    Check((FindItem(Root, 'pci/0000:00:1f.3') <> nil) and (FindItem(Root, 'pci/0000:00:1f.4') <> nil) and
      (FindItem(Root, 'pci/0000:00:14.0') = nil), 'Problems: the disabled and the waiting, not the started');
    Check((Root.Count > 0) and (Root[0].Node <> nil), 'Problems: a flat list of devices');
  finally
    Root.Free;
  end;
  Check(ViewKey(ViewByPower) = 'power', 'the By power view''s key');
end;

procedure CheckForms(Tree: TDeviceTree);
var
  Filter: TDeviceFilter;
  Root: TDeviceViewItem;
  Lines: TStringList;
  Json: TJsonObject;
  Copy: TDeviceTree;
  Node: TDeviceNode;
begin
  Filter := NoFilter;
  Filter.ProblemsOnly := True;
  Root := BuildView(Tree, ViewByConnection, Filter);
  Lines := TStringList.Create;
  try
    WriteView(Root, ViewByConnection, Lines);
    Check((Pos('pci/0000:00:1f.3', Lines.Text) > 0) and (Pos('pci/0000:00:1f.4', Lines.Text) > 0) and
      (Pos('pci/0000:00:02.0', Lines.Text) > 0), 'Problems: disabled, waiting and failed');
    Check(Pos('[off]', Lines.Text) > 0, 'with their marks');
    Check(Pos('pci/0000:01:00.0#2', Lines.Text) = 0, 'but not the remembered device');
    Root.Free;
    Filter := NoFilter;
    Filter.ShowHidden := True;
    Root := BuildView(Tree, ViewByConnection, Filter);
    Lines.Clear;
    WriteView(Root, ViewByConnection, Lines);
    Check(Pos('[gone]', Lines.Text) > 0, 'Hidden devices: the remembered one');
    Lines.Clear;
    WriteNode(Tree.Find('pci/0000:00:1f.3'), Lines, nil, False);
    Check((Pos('Why this driver', Lines.Text) > 0) and (Pos('DEVICE-DISABLED/DRIVER-DISABLED', Lines.Text) > 0),
      'show: why, with the code');
    Check(Pos('disabled     hd-audio by pci:c0403 (class)', Lines.Text) > 0, 'show: the candidate');
    Lines.Clear;
    WriteNode(Tree.Find('pci/0000:00:1f.4'), Lines, nil, False);
    Check(Pos('needs     ', Lines.Text) > 0, 'show: the supplier');
    Lines.Clear;
    WriteTimeline(Tree, '', Lines);
    Check(Pos('(2 older events', Lines.Text) > 0, 'the timeline says what is lost');
    Check(Pos('bound nvme', Lines.Text) > 0, 'the timeline: bound nvme');
    Lines.Clear;
    WriteTimeline(Tree, 'pci/0000:00:1c.0', Lines);
    Check((Pos('bound nvme', Lines.Text) > 0) and (Pos('pci/0000:00:1f.3', Lines.Text) = 0),
      'a device''s timeline has what is below it only');
    Lines.Clear;
    WriteDriverList(Tree, Lines);
    Check(Pos('disabled (driver.disable=)', Lines.Text) > 0, 'the driver list');
    Lines.Clear;
    WriteSummary(Tree, Lines);
    Check(Pos('1 disabled', Lines.Text) > 0, 'the summary counts by state');
  finally
    Lines.Free;
    Root.Free;
  end;
  Json := TreeToJson(Tree, DefaultJsonOptions);
  Copy := TDeviceTree.Create;
  try
    Check(TreeFromJson(Json, Copy), 'JSON reads back');
    Check(Copy.HasDeviceManager and (Copy.Generation = SyntheticGeneration), 'JSON: the generation');
    Node := Copy.Find('pci/0000:00:1f.3');
    Check((Node <> nil) and (Node.Status = StatusDisabled) and (Node.StatusCode = 'DEVICE-DISABLED/DRIVER-DISABLED')
      and (Length(Node.Candidates) = 1), 'JSON: the audio controller''s status and candidate');
    Node := Copy.Find('pci/0000:01:00.0#2');
    Check((Node <> nil) and Node.Remembered, 'JSON: the remembered device');
    Node := Copy.Find('pci/0000:00:1f.4');
    Check((Node <> nil) and (Length(Node.Links) = 1) and (Length(Node.History) = 2), 'JSON: links and history');
    Check((Copy.EventCount = 5) and (Copy.EventsLost = 2) and (Length(Copy.Drivers) = 4),
      'JSON: the timeline and drivers');
  finally
    Copy.Free;
    Json.Free;
  end;
end;

procedure CheckStream(Source: TDeviceSource; Tree: TDeviceTree; const Folder: string);
var
  Follower: TDeviceEventFollower;
  Events: TObjectList;
  Result_: TDeviceFollowResult;
begin
  Follower := TDeviceEventFollower.Create(Source.DeviceManager);
  Events := TObjectList.Create(True);
  try
    Result_ := Follower.Poll(Tree, Events);
    Check((Result_.Count = 1) and not Result_.Lost and not Result_.Stale, 'the queue: one event, the tree current');
    Check((Events.Count = 1) and (TDeviceEvent(Events[0]).Kind = 'start-failed') and
      (TDeviceEvent(Events[0]).NodeId = 'pci/0000:00:02.0'), 'the event names its device');
    Result_ := Follower.Poll(Tree, Events);
    Check(Result_.Count = 0, 'then nothing');
    QueueEvents(Folder, SyntheticGeneration + 1, [DeviceEventNodeAdded], [31]);
    Result_ := Follower.Poll(Tree, Events);
    Check((Result_.Count = 1) and Result_.Stale and not Result_.Lost, 'a node added: the tree is stale');
    Check((Events.Count = 2) and (TDeviceEvent(Events[1]).NodeId = ''), 'its node is not in the tree yet');
    QueueEvents(Folder, SyntheticGeneration + 2, [DeviceEventEventsLost], [0]);
    Result_ := Follower.Poll(Tree, Events);
    Check(Result_.Lost and Result_.Stale, 'events lost: read again');
    Check(Source.ReadTree(Tree) and (Tree.Generation = SyntheticGeneration + 2), 'the new reading has the generation');
  finally
    Events.Free;
    Follower.Free;
  end;
end;

procedure CheckShiftingRead(const Folder: string);
var
  Hardware: TDeviceSource;
  Reader: TShiftingReader;
  Tree: TDeviceTree;
begin
  Hardware := THardwareDataSource.Create(TRecordedHardwareReader.Create(Folder), True);
  Reader := TShiftingReader.Create(IncludeTrailingPathDelimiter(Folder) + DeviceManagerFolderName);
  Tree := TDeviceTree.Create;
  try
    Hardware.ReadTree(Tree);
    Check(MergeDeviceManagerNodes(Tree, Reader), 'a reading in pages of three');
    Check(Reader.Calls > 4, 'read again after the generation moved');
    Check(Tree.Problems.IndexOf('The devices kept changing while they were read: the tree may be torn') < 0,
      'and not torn');
    Check(Tree.FindKernelNode(10) <> nil, 'with every node');
  finally
    Tree.Free;
    Reader.Free;
    Hardware.Free;
  end;
end;

{ Devices.HealthDumps: files numbered per reporter, the newest kept,
  a device id made a folder name, a long dump cut, the folder's cap. }
{ This machine's boot set (Devices.BootSets) chosen from a module list. }
procedure CheckBootSets;
const
  GenericText = '# comment'#10'interface 00AB'#10'module ahci'#10'module virtio-blk'#10'module nvme'#10 +
    'module usb-core'#10'module sdhci'#10'module usb-storage'#10'module usb-hid'#10'module i8042'#10;
  IndexText = 'interface 00AB'#10'module ahci'#10'rule pci pci:c010601'#10'module virtio-blk'#10'rule pci x'#10 +
    'module nvme'#10'rule pci y'#10'module usb-core'#10'library'#10'rule pci z'#10'module sdhci'#10'rule pci s'#10 +
    'module usb-storage'#10'depends usb-core'#10'rule usb a'#10'module usb-hid'#10'depends usb-core'#10 +
    'rule usb b'#10'module i8042'#10'library'#10;
var
  Generic, None, Written, Again: TBootSetFile;
  Index: TIndexedModules;
  ModuleUses: TBootSetModuleUses;
  Chosen, Grown: TMachineBootSet;
  Text: string;
begin
  Generic := ParseBootSetText(GenericText);
  Check((Length(Generic.Modules) = 8) and not Generic.Machine and (Generic.InterfaceLine = 'interface 00AB'),
    'boot sets: the generic file read (8 modules, no machine line)');
  Index := ParseModuleIndex(IndexText);
  Check((Length(Index) = 8) and (Length(Index[6].Depends) = 1) and (Index[6].Depends[0] = 'usb-core') and
    (Index[7].RuleCount = 0), 'boot sets: modules.index read (depends, rules)');
  SetLength(ModuleUses, 4);
  ModuleUses[0].Name := 'ahci';
  ModuleUses[0].Nodes := 1;
  ModuleUses[1].Name := 'virtio-blk';
  ModuleUses[1].Nodes := 2;
  ModuleUses[2].Name := 'usb-hid';
  ModuleUses[2].Nodes := 0;
  ModuleUses[3].Name := 'nvme';
  ModuleUses[3].Nodes := 0;
  None := Default(TBootSetFile);
  Chosen := ChooseMachineBootSet(Generic, Index, ModuleUses, None);
  Check(SameModules(Chosen.Modules, ['ahci', 'virtio-blk', 'i8042']),
    'boot sets: a disk on AHCI and virtio: those drivers and i8042 (no rules) stay (' +
    string.Join(' ', Chosen.Modules) + ')');
  Check(SameModules(Chosen.LeftOut, ['nvme', 'usb-core', 'sdhci', 'usb-storage', 'usb-hid']),
    'boot sets: the rest left out, in the generic order');
  Check((Chosen.Reasons[1] = 'drives 2 devices') and (Chosen.Reasons[2] = 'no rules: nothing to judge it by'),
    'boot sets: each kept module says why');
  Text := MachineBootSetText(Generic, Chosen, 'the test');
  Written := ParseBootSetText(Text);
  Check(Written.Machine and SameModules(Written.Modules, Chosen.Modules) and (Written.InterfaceLine = 'interface 00AB'),
    'boot sets: the written file reads back as this machine''s, the interface line kept');
  Check(Pos('# Left out: nvme usb-core sdhci usb-storage usb-hid', Text) > 0, 'boot sets: the file names what it left out');
  { A USB keyboard's usb-hid comes to drive a device: it and usb-core
    join; what the set had stays though it drives nothing now. }
  ModuleUses[0].Nodes := 0;
  ModuleUses[2].Nodes := 1;
  Grown := ChooseMachineBootSet(Generic, Index, ModuleUses, Written);
  Check(SameModules(Grown.Modules, ['ahci', 'virtio-blk', 'usb-core', 'usb-hid', 'i8042']),
    'boot sets: usb-hid driving a keyboard joins with usb-core, which it needs; ahci stays (' +
    string.Join(' ', Grown.Modules) + ')');
  Check(Grown.Reasons[2] = 'usb-hid needs it', 'boot sets: usb-core is there because usb-hid needs it');
  Again := ParseBootSetText('machine'#10'module ahci'#10'module gone-module'#10);
  Grown := ChooseMachineBootSet(Generic, Index, ModuleUses, Again);
  Check(not SameModules(Grown.Modules, Again.Modules) and (Pos('gone-module', string.Join(' ', Grown.Modules)) = 0),
    'boot sets: a module the generic set no longer names is dropped');
  Check(Pos('bootset=generic', MachineBootMenuText) > 0, 'boot sets: the boot menu''s second choice is the generic set');
end;

procedure CheckHealthDumps(const Scratch: string);
var
  Root, Path, Big: string;
  Header: THealthDumpHeader;
  Files: THealthDumpFiles;
  Index: Integer;
begin
  Root := IncludeTrailingPathDelimiter(Scratch) + 'dumps';
  RemoveTree(Root);
  Check(HealthDumpFolderName('FPOS0003:00') = 'FPOS0003_00', 'health dumps: a device id as a folder name');
  Check(HealthDumpFolderName('pci/0000:00:14.0') = 'pci_0000_00_14.0', 'health dumps: slashes and colons made _');
  Check(HealthDumpFolderName('..') = '_..', 'health dumps: ".." is no folder name');
  Header := Default(THealthDumpHeader);
  Header.DeviceId := 'FPOS0003:00';
  Header.Driver := 'simulated-radio';
  Header.Reporter := 'firmware';
  Header.Boot := 3;
  Header.Taken := '12.500 s after start';
  Header.Errors := 2;
  Path := SaveHealthDump(Root, Header, 'no firmware to dump');
  Check(ExtractFileName(Path) = 'firmware-000001.dump', 'health dumps: the first file is number 1 (' + Path + ')');
  Check(Pos('device FPOS0003:00' + LineEnding + 'driver simulated-radio' + LineEnding + 'reporter firmware' +
    LineEnding + 'boot 3' + LineEnding + 'taken 12.500 s after start' + LineEnding + 'errors 2' + LineEnding +
    'recoveries 0' + LineEnding + LineEnding + 'no firmware to dump' + LineEnding, ReadHealthDump(Path)) = 1,
    'health dumps: the header lines, an empty line, the text');
  for Index := 2 to 6 do
    SaveHealthDump(Root, Header, 'dump ' + IntToStr(Index));
  Header.Reporter := 'tx-queue';
  SaveHealthDump(Root, Header, 'a queue');
  Files := ListHealthDumps(Root, 'FPOS0003:00', 'firmware');
  Check((Length(Files) = KeptDumpsPerReporter) and (ExtractFileName(Files[0].Path) = 'firmware-000006.dump') and
    (ExtractFileName(Files[High(Files)].Path) = 'firmware-000003.dump'),
    Format('health dumps: the newest %d of a reporter kept, newest first', [KeptDumpsPerReporter]));
  Files := ListHealthDumps(Root, 'FPOS0003:00', 'tx-queue');
  Check((Length(Files) = 1) and (Files[0].Reporter = 'tx-queue') and (Files[0].Number = 1),
    'health dumps: a reporter with a dash in its name is its own');
  Check(Length(ListHealthDumps(Root, 'FPOS0003:00', '')) = KeptDumpsPerReporter + 1,
    'health dumps: every reporter''s of a device');
  SetLength(Big, MaxDumpFileBytes * 2);
  FillChar(Big[1], Length(Big), 'x');
  Header.DeviceId := 'big';
  Path := SaveHealthDump(Root, Header, Big);
  Files := ListHealthDumps(Root, 'big', '');
  Check((Length(Files) = 1) and (Files[0].Size <= MaxDumpFileBytes) and (Pos('(cut at', ReadHealthDump(Path)) > 0),
    'health dumps: a dump longer than the limit is cut and says so');
  for Index := 1 to (MaxDumpFolderBytes div MaxDumpFileBytes) + 8 do
  begin
    Header.DeviceId := 'big' + IntToStr(Index);
    SaveHealthDump(Root, Header, Big);
  end;
  Check((HealthDumpFolderBytes(Root) <= MaxDumpFolderBytes) and
    (HealthDumpFolderBytes(Root) > MaxDumpFolderBytes - 2 * MaxDumpFileBytes),
    Format('health dumps: the folder stays within %d bytes (%d)', [MaxDumpFolderBytes, HealthDumpFolderBytes(Root)]));
  Files := ListHealthDumps(Root, 'big' + IntToStr((MaxDumpFolderBytes div MaxDumpFileBytes) + 8), '');
  Check((Length(Files) > 0) and FileExists(Files[0].Path), 'health dumps: the newest file is kept');
end;

{ Devices.BootHistory and Devices.Timeline: two boots kept, the first
  with the fixture's devices; a tree of the second gets them as
  remembered devices with the first boot's events; forget; ten kept. }
procedure CheckBootHistory(const Scratch, Folder: string);
const
  Second = Int64(1000000000);
var
  Root: string;
  Boot, Again: TDeviceBootInfo;
  Reader: TRecordedDeviceManagerReader;
  Tree: TDeviceTree;
  Node: TDeviceNode;
  Lines: TStringList;
  Filter: TTimelineFilter;
  Index, Added, Recovery: Integer;
  Event: TDeviceEvent;
begin
  Root := IncludeTrailingPathDelimiter(Scratch) + 'boots';
  RemoveTree(Root);
  Check(OpenBootRecord(Root, 1000 * Second, '2026-12-24 10:00:00 UTC', Boot) and (Boot.Number = 1),
    'boot history: the first boot is number 1');
  Reader := TRecordedDeviceManagerReader.Create(IncludeTrailingPathDelimiter(Folder) + DeviceManagerFolderName);
  try
    Check(SaveBootRecord(Reader, Boot) and (Boot.Saved = 'A') and (Boot.DeviceCount > 5),
      Format('boot history: its devices are written (%d devices, %d events)', [Boot.DeviceCount, Boot.EventCount]));
    Check(SaveBootRecord(Reader, Boot) and (Boot.Saved = 'B'), 'boot history: written again in the other half');
  finally
    Reader.Free;
  end;
  Check(OpenBootRecord(Root, 1000 * Second + 2 * Second, '', Again) and (Again.Number = 1),
    'boot history: a start 2 s apart is the same boot (the service started again)');
  Check(OpenBootRecord(Root, 2000 * Second, '2026-12-25 09:00:00 UTC', Boot) and (Boot.Number = 2),
    'boot history: a new boot is number 2');
  Tree := TDeviceTree.Create;
  try
    Added := AddEarlierBoots(Tree, Root, 2000 * Second);
    Check((Tree.BootNumber = 2) and (Length(Tree.EarlierBoots) = 1) and (Tree.EarlierBoots[0].Number = 1),
      'boot history: this boot is 2, boot 1 is earlier');
    Node := Tree.Find('pci/0000:00:14.0');
    Check((Added > 5) and (Node <> nil) and Node.Remembered and (Node.Status = StatusGone) and
      (Node.PropertyValue('Last seen boot') = '1') and (Pos('boot 1 (2026-12-24 10:00:00 UTC)', Node.StatusText) > 0) and
      (Node.Driver = 'xhci'), Format('boot history: %d devices of boot 1 remembered, xHCI with its driver', [Added]));
    Recovery := 0;
    for Index := 0 to Tree.EarlierEvents.Count - 1 do
    begin
      Event := TDeviceEvent(Tree.EarlierEvents[Index]);
      if Event.Boot = 1 then
        Inc(Recovery);
    end;
    Check((Tree.EarlierEvents.Count > 0) and (Recovery = Tree.EarlierEvents.Count),
      Format('boot history: boot 1''s %d events, each saying its boot', [Tree.EarlierEvents.Count]));
    Lines := TStringList.Create;
    try
      Filter := DefaultTimelineFilter;
      Check(TimelineLines(Tree, Filter, Lines) = 0, 'timeline: this boot alone has no events here');
      Filter.EarlierBoots := True;
      Check((TimelineLines(Tree, Filter, Lines) = Tree.EarlierEvents.Count) and (Lines.Count > 0) and
        (Lines[0] = '--- boot 1, started 2026-12-24 10:00:00 UTC ---'), 'timeline: the earlier boot under its line');
      Lines.Clear;
      Filter.Kinds := [KindBinding];
      TimelineLines(Tree, Filter, Lines);
      for Index := 1 to Lines.Count - 1 do
        if Pos(' bound', Lines[Index]) + Pos(' unbound', Lines[Index]) + Pos(' state', Lines[Index]) = 0 then
        begin
          Check(False, 'timeline: only binding events pass --kind=binding: ' + Lines[Index]);
          Break;
        end;
      Check(Lines.Count > 1, Format('timeline: --kind=binding leaves %d lines', [Lines.Count]));
      Lines.Clear;
      Filter.Kinds := [];
      Filter.MinimumSeverity := SeverityError;
      Filter.NodeId := 'pci/0000:00:14.0';
      TimelineLines(Tree, Filter, Lines);
      Check(Lines.Count = 0, 'timeline: no errors of the xHCI controller');
    finally
      Lines.Free;
    end;
  finally
    Tree.Free;
  end;
  Check(EventKindGroupOf('recovery') = KindFailures, 'timeline: a recovery step is of the failures');
  Check(EventKindGroupOf('added') = KindHotPlug, 'timeline: an arrival is hot plug');
  Event := TDeviceEvent.Create;
  try
    Event.Kind := 'start-failed';
    Check(EventSeverityOf(Event) = SeverityError, 'timeline: a failed start is an error');
    Event.Kind := 'waiting';
    Check(EventSeverityOf(Event) = SeverityWarning, 'timeline: a wait is a warning');
    Event.Kind := 'bound';
    Check(EventSeverityOf(Event) = SeverityNotice, 'timeline: a binding is a notice');
  finally
    Event.Free;
  end;
  Check(ForgetRememberedDevice(Root, 'pci/0000:00:14.0'), 'boot history: forget writes');
  Tree := TDeviceTree.Create;
  try
    AddEarlierBoots(Tree, Root, 2000 * Second);
    Check(Tree.Find('pci/0000:00:14.0') = nil, 'boot history: a forgotten device is left out');
  finally
    Tree.Free;
  end;
  for Index := 3 to 14 do
    OpenBootRecord(Root, Int64(Index) * 1000 * Second, '', Boot);
  Check((Length(ListBootRecords(Root)) = KeptBoots) and (ListBootRecords(Root)[0].Number = 14) and
    (ListBootRecords(Root)[KeptBoots - 1].Number = 5), 'boot history: the last 10 boots are kept, the oldest removed');
end;

{ Devices.DeviceSettings: the settings file, the inverses, the journal
  and its undo, this boot's actions in the timeline. }
procedure CheckDeviceSettings(const Scratch: string);
const
  Boot = Int64(5000000000000);
var
  Folder: string;
  Settings, Again: TDeviceSettings;
  Verb, Value: string;
  Entry, Undo: TDeviceActionEntry;
  Entries, Undoable: TDeviceActionEntries;
  Tree: TDeviceTree;
  Index, Added: Integer;
  Found: Boolean;
begin
  Folder := IncludeTrailingPathDelimiter(Scratch) + 'drivers-state';
  RemoveTree(Folder);
  Settings := TDeviceSettings.Create;
  Again := TDeviceSettings.Create;
  try
    ApplyVerb(Settings, 'disable', 'pci/0000:00:05.0', '');
    ApplyVerb(Settings, 'bind', 'pci/0000:00:03.0', 'e1000e');
    ApplyVerb(Settings, 'idle-power', 'pci/0000:00:04.0', 'off');
    ApplyVerb(Settings, 'allow', 'usb4:0123456789abcdef', '');
    ApplyVerb(Settings, 'driver-disable', 'rtl8139', '');
    Check(Settings.SaveToFolder(Folder), 'settings: written');
    Again.LoadFromFolder(Folder);
    Check((Again.Count = 5) and (Again.ValueOf(SettingDisabled, 'pci/0000:00:05.0') = 'yes') and
      (Again.ValueOf(SettingDriver, 'pci/0000:00:03.0') = 'e1000e') and
      (Again.ValueOf(SettingIdlePower, 'pci/0000:00:04.0') = 'off') and
      (Again.ValueOf(SettingApproval, 'usb4:0123456789abcdef') = 'allow') and
      (Again.ValueOf(SettingDriverDisabled, 'rtl8139') = 'yes'), 'settings: read back, each kind');
    ApplyVerb(Again, 'enable', 'pci/0000:00:05.0', '');
    Check((Again.Count = 4) and (Again.ValueOf(SettingDisabled, 'pci/0000:00:05.0') = ''),
      'settings: enable takes the disable away');
    Check(InverseOf(Settings, 'disable', 'x', '', '', Verb, Value) and (Verb = 'enable'),
      'inverse: disable is undone by enable');
    Check(InverseOf(Settings, 'bind', 'pci/0000:00:03.0', 'igb', '', Verb, Value) and (Verb = 'bind') and
      (Value = 'e1000e'), 'inverse: an override goes back to the one before');
    Check(InverseOf(Settings, 'bind', 'pci/0000:00:09.0', 'igb', '', Verb, Value) and (Verb = 'unbind-override'),
      'inverse: a first override goes back to the matcher''s choice');
    Check(InverseOf(Settings, 'idle-power', 'pci/0000:00:08.0', 'off', 'on', Verb, Value) and
      (Verb = 'idle-power') and (Value = 'on'), 'inverse: a switch goes back to the state the device had');
    Check(InverseOf(Settings, 'allow', 'usb4:1', '', '', Verb, Value) and (Verb = 'block'),
      'inverse: allow is undone by block');
    Check(not InverseOf(Settings, 'reset', 'x', '', '', Verb, Value) and (NotUndoableReason('reset') <> ''),
      'inverse: a reset cannot be undone, and says why');
  finally
    Again.Free;
    Settings.Free;
  end;
  Entry := Default(TDeviceActionEntry);
  Entry.Verb := 'disable';
  Entry.Target := 'pci/0000:00:05.0';
  Entry.Who := 'root';
  Entry.InverseVerb := 'enable';
  Entry.BootStart := Boot;
  Entry.Uptime := 1500;
  Check(AppendActionJournal(Folder, Entry) and (Entry.Number = 1), 'journal: the first action is #1');
  Entry.Verb := 'reset';
  Entry.InverseVerb := '';
  Entry.Uptime := 2500;
  AppendActionJournal(Folder, Entry);
  Undo := Default(TDeviceActionEntry);
  Undo.Verb := 'enable';
  Undo.Target := 'pci/0000:00:05.0';
  Undo.InverseVerb := 'disable';
  Undo.UndoOf := 1;
  Undo.BootStart := Boot;
  Undo.Uptime := 3500;
  Check(AppendActionJournal(Folder, Undo) and (Undo.Number = 3), 'journal: an undo is an action of its own (#3)');
  Entries := ReadActionJournal(Folder);
  Check((Length(Entries) = 3) and (Entries[0].UndoneBy = 3) and (Entries[2].UndoOf = 1),
    'journal: the undone action names its undo');
  Undoable := UndoableActions(Entries, UndoListLength);
  Check((Length(Undoable) = 1) and (Undoable[0].Number = 3),
    'journal: what can be undone: not the undone, not the reset');
  Check(Pos('(undone by #3)', ActionText(Entries[0])) > 0, 'journal: its text says it was undone');
  Tree := TDeviceTree.Create;
  try
    Added := AddJournalEvents(Tree, Folder, Boot + 1000000000);
    Found := False;
    for Index := 0 to Tree.EventCount - 1 do
      if (Tree.Event(Index).Kind = 'action') and (Pos('#3 enable', Tree.Event(Index).Text) > 0) and
         (Pos('Undo: disable', Tree.Event(Index).Text) > 0) then
        Found := True;
    Check((Added = 3) and Found, 'timeline: this boot''s actions with their undo');
    Check(AddJournalEvents(Tree, Folder, Boot + 60 * Int64(1000000000)) = 0,
      'timeline: another boot''s actions are not this boot''s');
  finally
    Tree.Free;
  end;
  for Index := 1 to KeptJournalEntries + 5 do
  begin
    Entry := Default(TDeviceActionEntry);
    Entry.Verb := 'idle-power';
    Entry.Target := 'x';
    AppendActionJournal(Folder, Entry);
  end;
  Entries := ReadActionJournal(Folder);
  Check((Length(Entries) = KeptJournalEntries) and (Entries[High(Entries)].Number = KeptJournalEntries + 8),
    'journal: the last 200 kept, numbers going on');
end;

{ The driver tools' texts: the parity files of kernel/parity, /dev/modules'
  lines, By host, the M6 states and the recovery steps. }
procedure CheckDriverTools(const Scratch: string);
const
  ModulesText = 'loaded nvme at ffff800000000000 size 65536 signed 1 drivers'#10 +
    'available rtw88 network 4 rules'#10 + 'disabled ath10k network 2 rules'#10 + 'checking nvme,e1000e'#10 +
    'inject e1000e: request-fail=3,times=2'#10;
var
  Search: TSearchRec;
  Parity: TDriverParity;
  Files, Lines: TStringList;
  Index, Implemented: Integer;
  AllRead: Boolean;
  Modules: TIndexModules;
  Tree: TDeviceTree;
  Kernel, Hosted, Waiting, Recovering, Recovered: TDeviceNode;
  Root, Group: TDeviceViewItem;
  Event: TDeviceEvent;
  Folder: string;
  Page: TDevicePage;
begin
  Files := TStringList.Create;
  Lines := TStringList.Create;
  try
    AllRead := True;
    if FindFirst('kernel/parity/*.toml', faAnyFile, Search) = 0 then
    begin
      repeat
        Files.Add(Search.Name);
        Parity := ReadParityFile('kernel/parity/' + Search.Name);
        if not Parity.Found or (Parity.Problem <> '') or (Parity.Driver = '') or (Parity.Reference = '') or
           (Length(Parity.Features) = 0) then
        begin
          AllRead := False;
          WriteLn('parity file ', Search.Name, ': ', Parity.Problem);
        end;
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    Check((Files.Count >= 6) and AllRead, Format('parity: the %d files of kernel/parity read whole', [Files.Count]));
    Folder := IncludeTrailingPathDelimiter(Scratch) + 'parity';
    RemoveTree(Folder);
    ForceDirectories(Folder + '/nvme');
    Lines.Text := 'driver = "nvme"'#10 + 'reference = "Linux 7.3.7 drivers/nvme/host"'#10 + 'license = "GPL-2.0"'#10 +
      '[[feature]]'#10 + 'name = "Reset"'#10 + 'state = "implemented"'#10 + '[[feature]]'#10 +
      'name = "Zoned namespaces"'#10 + 'state = "missing"'#10 + 'when = "bus=usb"'#10 + '[[feature]]'#10 +
      'name = "APST"'#10 + 'state = "partial"'#10 + 'note = "no quirks"'#10;
    Lines.SaveToFile(Folder + '/nvme/parity.toml');
    Parity := FindDriverParity(Folder, 'nvme');
    Check(Parity.Found and (Parity.Reference = 'Linux 7.3.7 drivers/nvme/host') and (Length(Parity.Features) = 3) and
      (Parity.Features[1].State = ParityMissing) and (Parity.Features[2].Note = 'no quirks'),
      'parity: a driver''s file found and read');
    Check(not FindDriverParity(Folder, 'e1000e').Found, 'parity: none for a driver without a file');
    Tree := TDeviceTree.Create;
    try
      Kernel := Tree.Add(TDeviceNode.Create('pci/0000:01:00.0', BusPci));
      Kernel.Name := 'NVMe controller';
      Kernel.Driver := 'nvme';
      Kernel.DriverMode := 'kernel';
      Kernel.Status := StatusStarted;
      Implemented := CountParityState(Parity, Kernel, ParityImplemented);
      Check((Implemented = 1) and (CountParityState(Parity, Kernel, ParityMissing) = 0),
        'parity: a feature for another bus does not count for a PCI device');
      Lines.Clear;
      WriteParityLines(Kernel, Folder, Lines);
      Check((Pos('Linux 7.3.7 drivers/nvme/host', Lines.Text) > 0) and (Pos('APST', Lines.Text) > 0) and
        (Pos('Zoned', Lines.Text) = 0), 'parity: the Parity tab''s lines, the features that apply');
      Hosted := Tree.Add(TDeviceNode.Create('usb/1-2', BusUsb));
      Hosted.Name := 'Touchpad';
      Hosted.Driver := 'hid-multitouch';
      Hosted.DriverMode := 'user';
      Hosted.HostProcessId := 412;
      Hosted.Status := StatusStarted;
      Waiting := Tree.Add(TDeviceNode.Create('usb/1-3', BusUsb));
      Waiting.Name := 'Camera';
      Waiting.Driver := 'uvc';
      Waiting.DriverMode := 'user';
      Waiting.Status := StatusStarting;
      Root := BuildView(Tree, ViewByHost, NoFilter);
      try
        Group := FindItem(Root, 'host/kernel');
        Check((Group <> nil) and (Group.Count = 1) and (Group[0].Key = 'pci/0000:01:00.0'), 'By host: in the kernel');
        Group := FindItem(Root, 'host/412');
        Check((Group <> nil) and (Group.Count = 1) and (Group[0].Key = 'usb/1-2'), 'By host: its host process');
        Group := FindItem(Root, 'host/waiting');
        Check((Group <> nil) and (Group.Count = 1), 'By host: a user-mode driver waiting for its host');
      finally
        Root.Free;
      end;
      Recovering := Tree.Add(TDeviceNode.Create('pci/0000:02:00.0', BusPci));
      Recovering.Driver := 'iwlwifi';
      Recovering.Status := StatusStarted;
      Recovering.AddProperty('recovery.state', 'recovering: attempt 1 of 3, restart in 100 ms');
      ApplyRecoveryStatus(Recovering);
      Check((Recovering.Status = StatusRestarting) and (Pos('attempt 1 of 3', Recovering.StatusText) > 0),
        'M6: restarting while its recovery runs');
      Recovered := Tree.Add(TDeviceNode.Create('pci/0000:03:00.0', BusPci));
      Recovered.Driver := 'rtw88';
      Recovered.Status := StatusStarted;
      Recovered.AddProperty('recovery.state', 'recovered');
      Recovered.AddProperty('recovery.in-window', '2');
      Recovered.AddProperty('recovery.last-failure', 'firmware-crash');
      ApplyRecoveryStatus(Recovered);
      Check((Recovered.Status = StatusWarning) and (Pos('2 times', Recovered.StatusText) > 0) and
        (Pos('firmware-crash', Recovered.StatusText) > 0), 'M6: warning while recovered inside its window');
      ApplyRecoveryStatus(Kernel);
      Check(Kernel.Status = StatusStarted, 'M6: a device never recovered stays started');
      Event := Tree.AddEvent;
      Event.Kind := 'recovery';
      Event.Text := 'recovery begins';
      Event.Time := 1000;
      Event.KernelNodeId := 7;
      Event := Tree.AddEvent;
      Event.Kind := 'stopped';
      Event.Time := 1100;
      Event.KernelNodeId := 7;
      Event := Tree.AddEvent;
      Event.Kind := 'recovery';
      Event.Text := 'recovered';
      Event.Time := 1500;
      Event.KernelNodeId := 7;
      AnnotateRecoveries(Tree, 0);
      Check(Tree.Event(2).Text = 'recovered (step 1, 0.500 s after the recovery began)',
        'M6: a recovery step says which it is and how long since the recovery began: ' + Tree.Event(2).Text);
      Check(Tree.Event(0).Text = 'recovery begins', 'M6: the beginning is left as it is');
      Lines.Text := DevicePageText(Recovered, PageHistory, Tree, nil, nil);
      Check(Pos('firmware-crash', Lines.Text) > 0, 'History page: the last failure');
      Check(DevicePageOfKey('parity', Page) and (Page = PageParity) and DevicePageOfKey('history', Page) and
        (Page = PageHistory) and not DevicePageOfKey('nothing', Page), 'pages: found by their keys');
    finally
      Tree.Free;
    end;
    Modules := IndexModulesOf(ModulesText);
    Check((Length(Modules) = 2) and (Modules[0].Name = 'rtw88') and (Modules[0].State = 'available') and
      (Modules[1].State = 'disabled'), 'modules text: the index''s modules not loaded');
    Check(CheckedDriversOf(ModulesText) = 'nvme,e1000e', 'modules text: the checked drivers');
    Check(DriverIsCheckedIn(ModulesText, 'e1000e') and not DriverIsCheckedIn(ModulesText, 'rtw88'),
      'modules text: a driver checked or not');
    Check(DriverIsCheckedIn('checking all'#10, 'rtw88'), 'modules text: all checks every driver');
    Check((InjectionRulesOf(ModulesText, 'e1000e') = 'request-fail=3,times=2') and
      (InjectionRulesOf(ModulesText, 'nvme') = ''), 'modules text: a driver''s injection rules');
  finally
    Lines.Free;
    Files.Free;
  end;
end;

procedure CheckDeviceManager(const Scratch: string);
var
  Folder: string;
  Source: TDeviceSource;
  Tree: TDeviceTree;
begin
  Folder := IncludeTrailingPathDelimiter(Scratch) + 'manager';
  WriteSyntheticRecording(Folder, False);
  WriteDeviceManagerRecording(Folder);
  Source := ManagerSource(Folder);
  Tree := TDeviceTree.Create;
  try
    Check(Source.ReadTree(Tree), 'the recording with the device manager reads');
    CheckNodes(Tree);
    CheckControlViews(Tree);
    CheckForms(Tree);
    CheckStream(Source, Tree, Folder);
  finally
    Tree.Free;
    Source.Free;
  end;
  WriteDeviceManagerRecording(Folder);
  CheckBootHistory(Scratch, Folder);
  CheckHealthDumps(Scratch);
  CheckBootSets;
  CheckDeviceSettings(Scratch);
  CheckDriverTools(Scratch);
  CheckShiftingRead(Folder);
end;

end.
