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
  libdevices' object model: the devices of the machine as nodes in one
  tree, each with what is known of it.

    TDeviceNode      one device, bus, function or interface: its node
                     identifier ("pci/0000:00:1f.2", "usb/1-3.2",
                     "usb/1-3.2:1.0", "acpi/\_SB_.PCI0.LPC0.EC0_",
                     "dev/disk0"), the node it is connected to, its bus,
                     its class groups (Display, Network...), a name, a
                     location in words, its status and driver, the
                     identifiers the matcher sees, other properties,
                     its resources and the raw details
    TDeviceResource  a register range, port range, interrupt, bus range
                     or DMA window a node uses
    TInterruptSource a vector in use, with its owners and count
    TDeviceTree      all of them, with lookups by identifier

  Back ends (Devices.Source) fill a tree; the views (Devices.Views), the
  text and JSON forms (Devices.TextOutput, Devices.Json) and the
  programs read it. Nothing here knows where the data came from, so the
  /dev/devices back end of the driver framework replaces the hardware
  data one without the callers changing.
}
unit Devices.Model;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Contnrs;

type
  TDeviceBus = (BusSystem, BusPci, BusUsb, BusPlatform, BusDeviceTree, BusI2c, BusUsb4, BusDisplay,
    BusDeviceFile, BusGroup);

  { The class groups of the By type view, in their order. }
  TDeviceClassGroup = (GroupDisplay, GroupNetwork, GroupSound, GroupStorage, GroupInput, GroupCameras,
    GroupUsbControllers, GroupBluetooth, GroupSensors, GroupPower, GroupFirmwareSecurity, GroupSystem, GroupOther);
  TDeviceClassGroups = set of TDeviceClassGroup;

  { The status vocabulary (driver-framework-device-manager.md, "Status
    at a glance"). The hardware data knows the first four; the device
    manager's nodes (/dev/devices, M2) the rest too. }
  TDeviceStatus = (
    { The kernel does not say (no claim table for this kind of node). }
    StatusNotKnown,
    { A driver is bound (its name in Driver). }
    StatusStarted,
    { Nothing took it: no driver matched, or every one declined. }
    StatusNoDriver,
    { A remembered or removed device (a PCI function unplugged). }
    StatusGone,
    { It can't start yet: StatusText says what it waits for. }
    StatusWaiting,
    { Found, or its driver is starting it. }
    StatusStarting,
    { Its driver's start failed (the reason in StatusText). }
    StatusFailed,
    { Its driver is disabled (driver.disable=). }
    StatusDisabled,
    { Being stopped for removal. }
    StatusRemoving,
    { Its recovery is in progress (DEVICE-STOPPED/RECOVERING): the step
      in StatusText. }
    StatusRestarting,
    { Working, with a warning in StatusText: it recovered in the last
      hour, or the last suspend did not meet its standby constraint. }
    StatusWarning);
  TDeviceStatuses = set of TDeviceStatus;

  TDeviceResourceKind = (ResourceMemory, ResourceIoPorts, ResourceInterrupt, ResourceBusNumbers, ResourceGpio,
    ResourceDma);

  { A name and a value as the detail pane shows them. Sensitive: a
    serial number or another identifier of this very machine, replaced
    by a placeholder in reports (Devices.Placeholders). }
  TDeviceProperty = record
    Name: string;
    Value: string;
    Sensitive: Boolean;
  end;
  TDeviceProperties = array of TDeviceProperty;

  TDeviceNode = class;

  { A driver whose rules matched a device (the device manager's binding):
    the rule, its rank ("vendor+device") and what came of it ("won",
    "declined", "disabled") with why. }
  TDeviceCandidate = record
    Driver: string;
    Rule: string;
    Rank: string;
    Outcome: string;
    Text: string;
  end;
  TDeviceCandidates = array of TDeviceCandidate;

  { A dependency link: Kind ("parent", "gpio", "power"...), Supplier
    (True: the other node supplies this one), the other node (its
    identifier in the tree, '' if it is no node) with its name and
    status, and notes ("optional", "no node", "dropped: cycle"). }
  TDeviceLink = record
    Kind: string;
    Supplier: Boolean;
    OtherId: string;
    OtherName: string;
    OtherStatus: TDeviceStatus;
    Notes: string;
  end;
  TDeviceLinks = array of TDeviceLink;

  { A state the device was in, from when (milliseconds since start). }
  TDeviceHistoryEntry = record
    Time: QWord;
    Status: TDeviceStatus;
    StatusCode: string;
  end;
  TDeviceHistory = array of TDeviceHistoryEntry;

  { What the node's driver holds (the kernel's resource ledger): by kind
    ("memory", "dma-buffer", "thread"), and for root each thing with
    where it was taken. }
  TDeviceLedgerKind = record
    Name: string;
    Count: Integer;
    Bytes: QWord;
  end;
  TDeviceLedgerEntry = record
    Kind: string;
    Text: string;
    Key: QWord;
    Size: QWord;
    Time: QWord;
    Where: string;
  end;
  TDeviceLedger = record
    Known: Boolean;
    { Its driver is in checking mode (driver.check=), its removal was
      checked. }
    Checked: Boolean;
    RemovalChecked: Boolean;
    LeakCount: Integer;
    ViolationCount: Integer;
    Kinds: array of TDeviceLedgerKind;
    { Root only. }
    Entries: array of TDeviceLedgerEntry;
    MoreEntries: Boolean;
  end;

  { A composite's part, or what a node's assembly says
    (DevicePartAssembly). }
  TDeviceAssemblyPart = record
    Role: string;
    { The node playing it (0: none yet), where it is and its words. }
    KernelId: QWord;
    Location: string;
    Text: string;
    Required: Boolean;
    Present: Boolean;
    Started: Boolean;
  end;
  { Runtime power, wake and the standby constraint (DevicePartPower). }
  TDevicePower = record
    Known: Boolean;
    { DevicePower* status and flags (Abi.Devices.inc). }
    Status: LongWord;
    Flags: LongWord;
    UsageCount: LongInt;
    ActiveChildren: LongInt;
    DelayMilliseconds: LongInt;
    ResumeLatencyMicroseconds: LongInt;
    SuspendCount: LongWord;
    ResumeCount: LongWord;
    FailureCount: LongWord;
    ConstraintState: LongWord;
    StatusSince: QWord;
    SuspendedMilliseconds: QWord;
    ActiveMilliseconds: QWord;
    BusState: string;
    Holders: string;
    Wake: string;
  end;

  TDeviceAssembly = record
    Known: Boolean;
    { 'composite', 'subfunction' or ''. }
    Kind: string;
    { A sub-node's function ("hd-audio.codec"), a composite's kind. }
    FunctionName: string;
    { A sub-node's parent (its kernel id). }
    ParentKernelId: QWord;
    SubFunctionCount: Integer;
    CompositeCount: Integer;
    Parts: array of TDeviceAssemblyPart;
  end;

  { An event of the device manager's timeline. }
  TDeviceEvent = class
  public
    Sequence: QWord;
    { Milliseconds since the system started. }
    Time: QWord;
    { The node's identifier in the tree ('' if it is not in it). }
    NodeId: string;
    KernelNodeId: QWord;
    { "added", "removed", "bound", "waiting", "events-lost"... }
    Kind: string;
    { The node's status after the event. }
    Status: TDeviceStatus;
    StatusCode: string;
    Driver: string;
    Text: string;
    { The boot it happened in: 0 this one, else the boot record's
      number (Devices.BootHistory). }
    Boot: Integer;
    { "added: nvme", a line for the timeline. }
    function Sentence: string;
  end;

  { A driver the kernel has: its bus, how many rules, how many devices
    it drives now. }
  TDeviceDriverInfo = record
    Name: string;
    Bus: string;
    Disabled: Boolean;
    BuiltIn: Boolean;
    { In the resource ledger's checking mode (driver.check=). }
    Checked: Boolean;
    BoundCount: Integer;
    RuleCount: Integer;
  end;
  TDeviceDriverInfos = array of TDeviceDriverInfo;

  TDeviceResource = class
  public
    Kind: TDeviceResourceKind;
    Start: QWord;
    Length: QWord;
    { The address is known (root reads it; others see sizes). }
    HasAddress: Boolean;
    { "BAR 0, 64-bit, prefetchable", "GSI 9 level low", "vector 0x34" }
    Description: string;
    { Interrupts: how many came (since start), -1 if not known. }
    Count: Int64;
    Owner: TDeviceNode;
    { The whole text, as a report read back has it. }
    FixedText: string;
    function Text: string;
  end;

  TDeviceNode = class
  private
    FChildren: TList;
    FResources: TObjectList;
    function GetChild(Index: Integer): TDeviceNode;
    function GetChildCount: Integer;
    function GetResource(Index: Integer): TDeviceResource;
    function GetResourceCount: Integer;
  public
    Id: string;
    ParentId: string;
    Parent: TDeviceNode;
    Bus: TDeviceBus;
    Groups: TDeviceClassGroups;
    Name: string;
    { How the name came about ("from the class code", "the driver's"). }
    NameSource: string;
    { "PCI 0000:00:14.0", "USB port 1-3.2" }
    Location: string;
    Status: TDeviceStatus;
    { Why: "no driver took this PCI function". }
    StatusText: string;
    Driver: string;
    { The driver is the PCI core's or the kernel's own (bridges). }
    DriverImplied: Boolean;
    { Most specific first: "pci:v8086d2725sv8086sd0024", "8086:2725". }
    Identifiers: TStringList;
    Properties: TDeviceProperties;
    { Decoded raw data for the Details tab (capabilities, descriptors). }
    Details: TStringList;
    { Details holds identifiers of this very machine (an EDID's serial
      number): left out of reports unless they are asked for. }
    DetailsSensitive: Boolean;
    { The kernel log's tag for this node's lines and texts that mark them
      ("usb" and "Port 1-3"): the Log tab (Devices.KernelLog). }
    LogTags: TStringList;
    LogMarks: TStringList;
    { A bus or a hub: shown even without devices. }
    IsBus: Boolean;
    { Hidden in the views unless asked (an empty bridge). }
    IsHidden: Boolean;
    { A part of its parent (a USB interface): under it in By
      connection, not a device of its own in By type. }
    IsPart: Boolean;
    { The device manager's node (/dev/devices; 0: the hardware data's
      only), the number devices prints and the kernel's records use. }
    KernelId: QWord;
    { The device manager's name of it when the hardware data names it
      otherwise: Linux's device name on its bus (acpi/PNP0C0A:00 for
      acpi/\_SB_.BAT0); '' when it is Id. }
    KernelName: string;
    { The status code as words ("DEVICE-DISABLED/DRIVER-DISABLED"), ''
      when working. }
    StatusCode: string;
    { The rule its driver was bound by, and the rule's rank. }
    BindingRule: string;
    BindingRank: string;
    { Where its driver runs: 'kernel', or 'user' for a user-mode driver
      (its relay's state, its host process, 0 while there is none, and
      how often the host was restarted). }
    DriverMode: string;
    RelayState: string;
    HostProcessId: QWord;
    DriverRestarts: LongWord;
    { What its grant reaches ("I2C, GPIO, ACPI"), '' if not said. }
    GrantKinds: string;
    { Every driver whose rules matched, best first. }
    Candidates: TDeviceCandidates;
    Links: TDeviceLinks;
    History: TDeviceHistory;
    Ledger: TDeviceLedger;
    { Sub-node and composite (DevicePartAssembly). }
    Assembly: TDeviceAssembly;
    Power: TDevicePower;
    { Milliseconds since start: when the node was made and when it
      entered its state (for a gone device: when it was last seen); 0
      not known. }
    CreatedTime: QWord;
    StateTime: QWord;
    { Arrived after boot. }
    HotPlugged: Boolean;
    { Not connected now: kept as a record of what was (greyed, under
      Hidden devices). }
    Remembered: Boolean;
    constructor Create(const NodeId: string; NodeBus: TDeviceBus);
    destructor Destroy; override;
    procedure AddProperty(const PropertyName, Value: string; Sensitive: Boolean = False);
    function PropertyValue(const PropertyName: string): string;
    function AddResource(ResourceKind: TDeviceResourceKind; ResourceStart, ResourceLength: QWord;
      Known: Boolean; const Text: string): TDeviceResource;
    procedure AddChild(Child: TDeviceNode);
    procedure ClearChildren;
    property ChildCount: Integer read GetChildCount;
    property Children[Index: Integer]: TDeviceNode read GetChild;
    property ResourceCount: Integer read GetResourceCount;
    property Resources[Index: Integer]: TDeviceResource read GetResource;
  end;

  TInterruptOwnerInfo = record
    Node: TDeviceNode;
    { What the kernel said when no node matched ("acpi", "PCI 00:1f.3"). }
    Text: string;
  end;

  TInterruptSource = class
  public
    Vector: LongWord;
    { "IRQ 1", "GSI 16", "message", "system" }
    KindText: string;
    Number: LongWord;
    IsMessage: Boolean;
    IsSystem: Boolean;
    TargetProcessor: LongWord;
    LevelTriggered: Boolean;
    ActiveLow: Boolean;
    Count: QWord;
    Owners: array of TInterruptOwnerInfo;
    function Title: string;
    function OwnerText: string;
  end;

  { One boot the driver service recorded. }
  TDeviceBootInfo = record
    Number: Integer;
    { "2026-12-25 10:04:31", wall clock, as recorded. }
    Started: string;
    StartNanoseconds: Int64;
    Folder: string;
    DeviceCount: Integer;
    EventCount: Integer;
    { The half of the folder its last whole save is in ('A', 'B'). }
    Saved: string;
  end;
  TDeviceBootInfos = array of TDeviceBootInfo;

  TDeviceTree = class
  private
    FNodes: TObjectList;
    FIndex: TStringList;
    FInterrupts: TObjectList;
    function GetNode(Index: Integer): TDeviceNode;
    function GetCount: Integer;
    function GetInterrupt(Index: Integer): TInterruptSource;
    function GetInterruptCount: Integer;
    function LeadsBackTo(Start, Node: TDeviceNode): Boolean;
  public
    { The machine: "Framework Laptop 16 (AMD Ryzen 7040 Series)". }
    MachineName: string;
    { Where the data came from ("hardware data", "/dev/devices", a file). }
    SourceName: string;
    { Root may read everything; others see no addresses or tables. }
    ReadAsRoot: Boolean;
    { What could not be read, for a note in the views and the report. }
    Problems: TStringList;
    Root: TDeviceNode;
    { The device manager's (/dev/devices) part: whether it was read,
      the generation it was read at and the newest event's sequence. }
    HasDeviceManager: Boolean;
    Generation: QWord;
    LastEventSequence: QWord;
    { The timeline of this boot, oldest first (TDeviceEvent), and how
      many older events the kernel no longer had. }
    Events: TObjectList;
    EventsLost: QWord;
    Drivers: TDeviceDriverInfos;
    { The earlier boots the driver service kept (Devices.BootHistory),
      newest first, and their events (TDeviceEvent, Boot set), newest
      boot first and in each boot oldest first. }
    EarlierBoots: TDeviceBootInfos;
    EarlierEvents: TObjectList;
    { This boot's record number, 0 if the driver service keeps none. }
    BootNumber: Integer;
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    { Adds Node (taken over); an existing identifier gets a suffix. }
    function Add(Node: TDeviceNode): TDeviceNode;
    function Find(const NodeId: string): TDeviceNode;
    function AddInterrupt: TInterruptSource;
    function AddEvent: TDeviceEvent;
    function Event(Index: Integer): TDeviceEvent;
    function EventCount: Integer;
    { The node the device manager calls KernelId, or nil. }
    function FindKernelNode(KernelId: QWord): TDeviceNode;
    { Links every node to its ParentId's node (the root if there is none
      or it is unknown) and sorts children by identifier. }
    procedure Link;
    property Count: Integer read GetCount;
    property Nodes[Index: Integer]: TDeviceNode read GetNode; default;
    property InterruptCount: Integer read GetInterruptCount;
    property Interrupts[Index: Integer]: TInterruptSource read GetInterrupt;
  end;

const
  RootNodeId = 'system';

function BusName(Bus: TDeviceBus): string;
function GroupName(Group: TDeviceClassGroup): string;
{ "display", "network" ...: the words of --json and the filters. }
function GroupKey(Group: TDeviceClassGroup): string;
function StatusName(Status: TDeviceStatus): string;
{ "[ok]", "[none]", "[gone]", "[-]" }
function StatusMark(Status: TDeviceStatus): string;
function StatusKey(Status: TDeviceStatus): string;
{ The statuses of a device that needs attention (the Problems view). }
function ProblemStatuses: TDeviceStatuses;
{ "12.345 s" }
function MillisecondsText(Milliseconds: QWord): string;
function ResourceKindName(Kind: TDeviceResourceKind): string;
function ResourceKindKey(Kind: TDeviceResourceKind): string;
function SizeWords(Bytes: QWord): string;

implementation

function BusName(Bus: TDeviceBus): string;
const
  Names: array[TDeviceBus] of string = ('system', 'pci', 'usb', 'acpi', 'devicetree', 'i2c', 'usb4', 'display',
    'dev', 'group');
begin
  Result := Names[Bus];
end;

function GroupName(Group: TDeviceClassGroup): string;
const
  Names: array[TDeviceClassGroup] of string = ('Display', 'Network', 'Sound', 'Storage', 'Input', 'Cameras',
    'USB controllers', 'Bluetooth', 'Sensors', 'Power and batteries', 'Firmware and security', 'System devices',
    'Other');
begin
  Result := Names[Group];
end;

function GroupKey(Group: TDeviceClassGroup): string;
const
  Keys: array[TDeviceClassGroup] of string = ('display', 'network', 'sound', 'storage', 'input', 'cameras',
    'usb', 'bluetooth', 'sensors', 'power', 'firmware', 'system', 'other');
begin
  Result := Keys[Group];
end;

function StatusName(Status: TDeviceStatus): string;
const
  Names: array[TDeviceStatus] of string = ('Not known', 'Started', 'No driver', 'Not connected', 'Waiting',
    'Starting', 'Failed', 'Disabled', 'Removing', 'Restarting', 'Started, with warnings');
begin
  Result := Names[Status];
end;

function StatusMark(Status: TDeviceStatus): string;
const
  Marks: array[TDeviceStatus] of string = ('[-]', '[ok]', '[none]', '[gone]', '[wait]', '[start]', '[FAIL]', '[off]',
    '[removing]', '[restart]', '[warn]');
begin
  Result := Marks[Status];
end;

function StatusKey(Status: TDeviceStatus): string;
const
  Keys: array[TDeviceStatus] of string = ('unknown', 'started', 'no-driver', 'gone', 'waiting', 'starting',
    'failed', 'disabled', 'removing', 'restarting', 'warning');
begin
  Result := Keys[Status];
end;

function ProblemStatuses: TDeviceStatuses;
begin
  Result := [StatusNoDriver, StatusGone, StatusWaiting, StatusFailed, StatusDisabled, StatusRestarting];
end;

function MillisecondsText(Milliseconds: QWord): string;
begin
  Result := Format('%d.%.3d s', [Milliseconds div 1000, Milliseconds mod 1000]);
end;

{ TDeviceEvent }

function TDeviceEvent.Sentence: string;
begin
  Result := Kind;
  if Driver <> '' then
    Result := Result + ' ' + Driver;
  if (Status <> StatusNotKnown) and (Kind <> 'events-lost') then
    Result := Result + ', ' + LowerCase(StatusName(Status));
  if StatusCode <> '' then
    Result := Result + ' (' + StatusCode + ')';
  if Text <> '' then
    Result := Result + ': ' + Text;
end;

function ResourceKindName(Kind: TDeviceResourceKind): string;
const
  Names: array[TDeviceResourceKind] of string = ('Memory', 'I/O ports', 'Interrupts', 'Bus numbers', 'GPIO lines',
    'DMA');
begin
  Result := Names[Kind];
end;

function ResourceKindKey(Kind: TDeviceResourceKind): string;
const
  Keys: array[TDeviceResourceKind] of string = ('memory', 'ports', 'interrupts', 'buses', 'gpio', 'dma');
begin
  Result := Keys[Kind];
end;

function SizeWords(Bytes: QWord): string;
begin
  if Bytes = 0 then
    Result := '0 bytes'
  else if (Bytes mod (QWord(1) shl 30)) = 0 then
    Result := IntToStr(Bytes shr 30) + ' GiB'
  else if (Bytes mod (QWord(1) shl 20)) = 0 then
    Result := IntToStr(Bytes shr 20) + ' MiB'
  else if (Bytes mod 1024) = 0 then
    Result := IntToStr(Bytes shr 10) + ' KiB'
  else
    Result := IntToStr(Bytes) + ' bytes';
end;

{ TDeviceResource }

function TDeviceResource.Text: string;
begin
  if FixedText <> '' then
    Exit(FixedText);
  case Kind of
    ResourceMemory, ResourceDma:
      if HasAddress then
        Result := Format('%.8xh-%.8xh (%s)', [Start, Start + Length - 1, SizeWords(Length)])
      else
        Result := SizeWords(Length) + ' (address for root only)';
    ResourceIoPorts:
      if HasAddress then
        Result := Format('%.4xh-%.4xh', [Start, Start + Length - 1])
      else
        Result := IntToStr(Length) + ' ports (address for root only)';
    ResourceBusNumbers:
      Result := Format('%.2xh-%.2xh', [Start, Start + Length - 1]);
  else
    Result := '';
  end;
  if Description <> '' then
  begin
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + Description;
  end;
  if Count >= 0 then
    Result := Result + Format(', %d interrupts', [Count]);
end;

{ TDeviceNode }

constructor TDeviceNode.Create(const NodeId: string; NodeBus: TDeviceBus);
begin
  inherited Create;
  Id := NodeId;
  Bus := NodeBus;
  FChildren := TList.Create;
  FResources := TObjectList.Create(True);
  Identifiers := TStringList.Create;
  Details := TStringList.Create;
  LogTags := TStringList.Create;
  LogMarks := TStringList.Create;
end;

destructor TDeviceNode.Destroy;
begin
  LogMarks.Free;
  LogTags.Free;
  Details.Free;
  Identifiers.Free;
  FResources.Free;
  FChildren.Free;
  inherited Destroy;
end;

procedure TDeviceNode.AddProperty(const PropertyName, Value: string; Sensitive: Boolean);
begin
  SetLength(Properties, Length(Properties) + 1);
  Properties[High(Properties)].Name := PropertyName;
  Properties[High(Properties)].Value := Value;
  Properties[High(Properties)].Sensitive := Sensitive;
end;

function TDeviceNode.PropertyValue(const PropertyName: string): string;
var
  Index: Integer;
begin
  for Index := 0 to High(Properties) do
    if Properties[Index].Name = PropertyName then
      Exit(Properties[Index].Value);
  Result := '';
end;

function TDeviceNode.AddResource(ResourceKind: TDeviceResourceKind; ResourceStart, ResourceLength: QWord;
  Known: Boolean; const Text: string): TDeviceResource;
begin
  Result := TDeviceResource.Create;
  Result.Kind := ResourceKind;
  Result.Start := ResourceStart;
  Result.Length := ResourceLength;
  Result.HasAddress := Known;
  Result.Description := Text;
  Result.Count := -1;
  Result.Owner := Self;
  FResources.Add(Result);
end;

procedure TDeviceNode.AddChild(Child: TDeviceNode);
begin
  FChildren.Add(Child);
  Child.Parent := Self;
end;

procedure TDeviceNode.ClearChildren;
begin
  FChildren.Clear;
end;

function TDeviceNode.GetChild(Index: Integer): TDeviceNode;
begin
  Result := TDeviceNode(FChildren[Index]);
end;

function TDeviceNode.GetChildCount: Integer;
begin
  Result := FChildren.Count;
end;

function TDeviceNode.GetResource(Index: Integer): TDeviceResource;
begin
  Result := TDeviceResource(FResources[Index]);
end;

function TDeviceNode.GetResourceCount: Integer;
begin
  Result := FResources.Count;
end;

{ TInterruptSource }

function TInterruptSource.Title: string;
begin
  Result := Format('%s (vector %.2xh)', [KindText, Vector]);
end;

function TInterruptSource.OwnerText: string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Owners) do
  begin
    if Result <> '' then
      Result := Result + ', ';
    if Owners[Index].Node <> nil then
      Result := Result + Owners[Index].Node.Name
    else
      Result := Result + Owners[Index].Text;
  end;
  if Result = '' then
    Result := 'not known';
end;

{ TDeviceTree }

function CompareChildren(First, Second: Pointer): Integer;
begin
  Result := CompareStr(TDeviceNode(First).Id, TDeviceNode(Second).Id);
end;

constructor TDeviceTree.Create;
begin
  inherited Create;
  FNodes := TObjectList.Create(True);
  FIndex := TStringList.Create;
  FIndex.Sorted := True;
  FIndex.Duplicates := dupError;
  FIndex.CaseSensitive := True;
  FInterrupts := TObjectList.Create(True);
  Events := TObjectList.Create(True);
  EarlierEvents := TObjectList.Create(True);
  Problems := TStringList.Create;
  Clear;
end;

destructor TDeviceTree.Destroy;
begin
  Problems.Free;
  Events.Free;
  EarlierEvents.Free;
  FInterrupts.Free;
  FIndex.Free;
  FNodes.Free;
  inherited Destroy;
end;

procedure TDeviceTree.Clear;
begin
  FIndex.Clear;
  FNodes.Clear;
  FInterrupts.Clear;
  Problems.Clear;
  Events.Clear;
  EarlierEvents.Clear;
  EarlierBoots := nil;
  BootNumber := 0;
  EventsLost := 0;
  Drivers := nil;
  HasDeviceManager := False;
  Generation := 0;
  LastEventSequence := 0;
  MachineName := '';
  Root := TDeviceNode.Create(RootNodeId, BusSystem);
  Root.Name := 'This computer';
  Root.Groups := [GroupSystem];
  Root.IsBus := True;
  Root.Status := StatusNotKnown;
  Add(Root);
end;

function TDeviceTree.Add(Node: TDeviceNode): TDeviceNode;
var
  Suffix: Integer;
  BaseId: string;
begin
  BaseId := Node.Id;
  Suffix := 1;
  while FIndex.IndexOf(Node.Id) >= 0 do
  begin
    Inc(Suffix);
    Node.Id := BaseId + '#' + IntToStr(Suffix);
  end;
  FNodes.Add(Node);
  FIndex.AddObject(Node.Id, Node);
  Result := Node;
end;

function TDeviceTree.Find(const NodeId: string): TDeviceNode;
var
  Position: Integer;
begin
  Position := FIndex.IndexOf(NodeId);
  if Position < 0 then
    Exit(nil);
  Result := TDeviceNode(FIndex.Objects[Position]);
end;

function TDeviceTree.AddInterrupt: TInterruptSource;
begin
  Result := TInterruptSource.Create;
  FInterrupts.Add(Result);
end;

function TDeviceTree.AddEvent: TDeviceEvent;
begin
  Result := TDeviceEvent.Create;
  Events.Add(Result);
end;

function TDeviceTree.Event(Index: Integer): TDeviceEvent;
begin
  Result := TDeviceEvent(Events[Index]);
end;

function TDeviceTree.EventCount: Integer;
begin
  Result := Events.Count;
end;

function TDeviceTree.FindKernelNode(KernelId: QWord): TDeviceNode;
var
  Index: Integer;
begin
  if KernelId <> 0 then
    for Index := 0 to Count - 1 do
      if Nodes[Index].KernelId = KernelId then
        Exit(Nodes[Index]);
  Result := nil;
end;

{ True if following parent identifiers up from Start reaches Node (a
  loop, from a damaged snapshot). }
function TDeviceTree.LeadsBackTo(Start, Node: TDeviceNode): Boolean;
var
  Steps: Integer;
begin
  Steps := 0;
  while (Start <> nil) and (Steps <= Count) do
  begin
    if Start = Node then
      Exit(True);
    if Start.ParentId = '' then
      Break;
    Start := Find(Start.ParentId);
    Inc(Steps);
  end;
  Result := Steps > Count;
end;

procedure TDeviceTree.Link;
var
  Index: Integer;
  Node: TDeviceNode;
  ParentNode: TDeviceNode;
begin
  for Index := 0 to Count - 1 do
    Nodes[Index].ClearChildren;
  for Index := 0 to Count - 1 do
  begin
    Node := Nodes[Index];
    if Node = Root then
      Continue;
    ParentNode := nil;
    if Node.ParentId <> '' then
      ParentNode := Find(Node.ParentId);
    if (ParentNode = nil) or LeadsBackTo(ParentNode, Node) then
      ParentNode := Root;
    ParentNode.AddChild(Node);
  end;
  for Index := 0 to Count - 1 do
    Nodes[Index].FChildren.Sort(@CompareChildren);
end;

function TDeviceTree.GetNode(Index: Integer): TDeviceNode;
begin
  Result := TDeviceNode(FNodes[Index]);
end;

function TDeviceTree.GetCount: Integer;
begin
  Result := FNodes.Count;
end;

function TDeviceTree.GetInterrupt(Index: Integer): TInterruptSource;
begin
  Result := TInterruptSource(FInterrupts[Index]);
end;

function TDeviceTree.GetInterruptCount: Integer;
begin
  Result := FInterrupts.Count;
end;

end.
