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
  The made-up machine's device manager (DevicesTest.Records has its
  hardware data) as a recording of /dev/devices
  (Devices.ManagerReader's files): the root, the PCI root bus, the host
  bridge no driver matches (the PCI core's), xHCI started by its class
  rule, the root port started by pci-bridge, the HD Audio controller
  disabled by driver.disable=hd-audio, the NVMe drive removed and back
  as a new node, an SMBus controller the hardware data does not have
  waiting for the disabled audio controller, and a display controller
  whose driver failed; USB's kernel nodes with Linux's modalias ids
  (the hub, the keyboard and its interface over the hardware data's, a
  tablet and its interface the hardware data does not have); the timeline with its two oldest events lost; a
  queue with one event.
}
unit DevicesTest.ManagerRecords;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

const
  SyntheticGeneration = 41;

{ Writes the device manager's records into Folder/devices. }
procedure WriteDeviceManagerRecording(const Folder: string);
{ Changes the recording as a hot plug would: the generation up and the
  events (Kinds and nodes) put into the open's queue. }
procedure QueueEvents(const Folder: string; Generation: QWord; const Kinds: array of LongWord;
  const NodeIds: array of QWord);
function SyntheticEvent(Sequence, Node: QWord; Kind, State, Code: LongWord; const Driver, Text: string):
  TAbiDeviceEvent;

implementation

uses
  Classes,
  SysUtils,
  Devices.ManagerReader;

{$include PendingControlAbi.inc}

var
  ManagerPath: string;
  Nodes: array of TAbiDeviceNodeSummary;

procedure SaveRecord(const FileName: string; const Data; Size: Integer);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(ManagerPath + FileName, fmCreate);
  try
    Stream.WriteBuffer(Data, Size);
  finally
    Stream.Free;
  end;
end;

procedure AppendRecord(const FileName: string; const Data; Size: Integer);
var
  Stream: TFileStream;
begin
  if FileExists(ManagerPath + FileName) then
  begin
    Stream := TFileStream.Create(ManagerPath + FileName, fmOpenReadWrite);
    Stream.Seek(0, soEnd);
  end
  else
    Stream := TFileStream.Create(ManagerPath + FileName, fmCreate);
  try
    Stream.WriteBuffer(Data, Size);
  finally
    Stream.Free;
  end;
end;

procedure SaveInfo(Generation: QWord; LastEvent: QWord);
var
  Info: TAbiDevicesSnapshotInfo;
begin
  Info := Default(TAbiDevicesSnapshotInfo);
  Info.Version := DevicesAbiVersion;
  Info.NodeCount := Length(Nodes);
  Info.Generation := Generation;
  Info.DriverCount := 4;
  Info.LastEventSequence := LastEvent;
  SaveRecord('info.bin', Info, SizeOf(Info));
end;

{ A node, its identity and binding. }
procedure AddNode(Id, Parent: QWord; Bus, State, Code, Flags: LongWord; const Location, Name, Driver, CodeText,
  Reason: string; StateTime: QWord; const FirmwarePath: string = '');
var
  Summary: TAbiDeviceNodeSummary;
  Identity: TAbiDeviceIdentity;
begin
  Summary := Default(TAbiDeviceNodeSummary);
  Summary.Id := Id;
  Summary.ParentId := Parent;
  Summary.Bus := Bus;
  Summary.State := State;
  Summary.StatusCode := Code;
  Summary.Flags := Flags;
  SetFieldText(Summary.Location, Location);
  SetFieldText(Summary.Name, Name);
  SetFieldText(Summary.Driver, Driver);
  SetLength(Nodes, Length(Nodes) + 1);
  Nodes[High(Nodes)] := Summary;
  Identity := Default(TAbiDeviceIdentity);
  Identity.Header.NodeId := Id;
  Identity.Header.Part := DevicePartIdentity;
  Identity.Summary := Summary;
  SetFieldText(Identity.StatusCodeText, CodeText);
  SetFieldText(Identity.StatusText, Reason);
  SetFieldText(Identity.FirmwarePath, FirmwarePath);
  Identity.CreatedTime := 100 + Id;
  Identity.StateTime := StateTime;
  SaveRecord(RecordedPartName(Id, DevicePartIdentity), Identity, SizeOf(Identity));
end;

procedure SetCandidate(var Candidate: TAbiDeviceCandidate; const Driver, Rule: string; Rank, Outcome: LongWord;
  const Text: string);
begin
  SetFieldText(Candidate.Driver, Driver);
  SetFieldText(Candidate.Rule, Rule);
  Candidate.Rank := Rank;
  Candidate.Outcome := Outcome;
  SetFieldText(Candidate.Text, Text);
end;

procedure SaveBinding(Id: QWord; const Driver, Rule: string; Rank: LongWord; const Candidates: array of string;
  const Outcomes: array of LongWord; const Texts: array of string);
var
  Binding: TAbiDeviceBinding;
  Index: Integer;
begin
  Binding := Default(TAbiDeviceBinding);
  Binding.Header.NodeId := Id;
  Binding.Header.Part := DevicePartBinding;
  SetFieldText(Binding.Driver, Driver);
  SetFieldText(Binding.Rule, Rule);
  Binding.Rank := Rank;
  Binding.CandidateCount := Length(Candidates);
  for Index := 0 to High(Candidates) do
    SetCandidate(Binding.Candidates[Index], Candidates[Index], Rule, Rank, Outcomes[Index], Texts[Index]);
  SaveRecord(RecordedPartName(Id, DevicePartBinding), Binding, SizeOf(Binding));
end;

procedure SaveSupplierLink(Id, Supplier: QWord; Kind, SupplierState: LongWord; const SupplierName: string);
var
  Dependencies: TAbiDeviceDependencies;
begin
  Dependencies := Default(TAbiDeviceDependencies);
  Dependencies.Header.NodeId := Id;
  Dependencies.Header.Part := DevicePartDependencies;
  Dependencies.Count := 1;
  Dependencies.Links[0].OtherId := Supplier;
  Dependencies.Links[0].Kind := Kind;
  Dependencies.Links[0].Direction := DeviceLinkToSupplier;
  Dependencies.Links[0].OtherState := SupplierState;
  SetFieldText(Dependencies.Links[0].Name, SupplierName);
  SaveRecord(RecordedPartName(Id, DevicePartDependencies), Dependencies, SizeOf(Dependencies));
end;

{ Phase 8's Power part: a suspended xHCI (D3hot, wake armed, its
  standby constraint met), an NVMe drive held up by its class. }
procedure SavePower(Id: QWord; Status, Flags: LongWord; Holds: LongInt; const BusState, Holders, Wake: string);
var
  Power: TAbiDevicePower;
begin
  Power := Default(TAbiDevicePower);
  Power.Header.NodeId := Id;
  Power.Header.Part := DevicePartPower;
  Power.Status := Status;
  Power.Flags := Flags;
  Power.UsageCount := Holds;
  Power.ResumeLatencyMicroseconds := -1;
  Power.DelayMilliseconds := 2000;
  Power.SuspendCount := 3;
  Power.ResumeCount := 2;
  Power.ConstraintState := 3;
  Power.SuspendedMilliseconds := 3000;
  Power.ActiveMilliseconds := 1000;
  SetFieldText(Power.BusState, BusState);
  SetFieldText(Power.Holders, Holders);
  SetFieldText(Power.Wake, Wake);
  SaveRecord(RecordedPartName(Id, DevicePartPower), Power, SizeOf(Power));
end;

procedure SaveOwnParts(Id: QWord);
var
  Identifiers: TAbiDeviceIdentifiers;
  Resources: TAbiDeviceResources;
  History: TAbiDeviceHistory;
begin
  Identifiers := Default(TAbiDeviceIdentifiers);
  Identifiers.Header.NodeId := Id;
  Identifiers.Header.Part := DevicePartIdentifiers;
  Identifiers.VendorId := $8086;
  Identifiers.DeviceId := $A0A3;
  Identifiers.ClassCode := $0C0500;
  Identifiers.Count := 2;
  SetFieldText(Identifiers.Identifiers[0].Text, 'pci:v8086dA0A3');
  SetFieldText(Identifiers.Identifiers[1].Text, 'pci:c0c0500');
  SaveRecord(RecordedPartName(Id, DevicePartIdentifiers), Identifiers, SizeOf(Identifiers));
  Resources := Default(TAbiDeviceResources);
  Resources.Header.NodeId := Id;
  Resources.Header.Part := DevicePartResources;
  Resources.Count := 2;
  Resources.Resources[0].Kind := DeviceResourcePorts;
  Resources.Resources[0].Index := 4;
  Resources.Resources[0].Flags := DeviceResourceAddressHidden;
  Resources.Resources[0].Length := 32;
  Resources.Resources[1].Kind := DeviceResourceDma;
  Resources.Resources[1].Index := DeviceDmaTranslated;
  Resources.Resources[1].Start := 7;
  SaveRecord(RecordedPartName(Id, DevicePartResources), Resources, SizeOf(Resources));
  History := Default(TAbiDeviceHistory);
  History.Header.NodeId := Id;
  History.Header.Part := DevicePartHistory;
  History.Count := 2;
  History.Entries[0].Time := 110;
  History.Entries[0].State := DeviceStateFound;
  History.Entries[1].Time := 250;
  History.Entries[1].State := DeviceStateWaiting;
  History.Entries[1].StatusCode := DeviceStatusWaitingSupplierDisabled;
  SaveRecord(RecordedPartName(Id, DevicePartHistory), History, SizeOf(History));
end;

{ A node's identifiers part (a USB node's vendor and product in the PCI
  fields, its class triple, an interface's own, in the class field). }
procedure SaveIdentifiers(Id: QWord; Vendor, Product: Word; ClassCode: LongWord;
  const Texts: array of string);
var
  Identifiers: TAbiDeviceIdentifiers;
  Index: Integer;
begin
  Identifiers := Default(TAbiDeviceIdentifiers);
  Identifiers.Header.NodeId := Id;
  Identifiers.Header.Part := DevicePartIdentifiers;
  Identifiers.VendorId := Vendor;
  Identifiers.DeviceId := Product;
  Identifiers.ClassCode := ClassCode;
  Identifiers.Count := Length(Texts);
  for Index := 0 to High(Texts) do
    SetFieldText(Identifiers.Identifiers[Index].Text, Texts[Index]);
  SaveRecord(RecordedPartName(Id, DevicePartIdentifiers), Identifiers, SizeOf(Identifiers));
end;

{ USB's nodes as Drivers.UsbBus makes them: each device on its hub's
  node (a root port's on the xHCI function's), each interface on its
  device's, the interface's ids its own and then its device's. }
procedure AddUsbNodes;
begin
  AddNode(11, 4, DeviceBusUsb, DeviceStateStarted, 0, DeviceNodeFlagBus, '1-2', 'USB hub', 'usb', '', '', 400);
  SaveIdentifiers(11, $05E3, $0610, $090001, ['usb:v05E3p0610d0100', 'usb:v05E3p0610', 'usb:dc09dsc00dp01',
    'usb:dc09']);
  AddNode(12, 11, DeviceBusUsb, DeviceStateStarted, 0, 0, '1-2.1', 'USB device', 'usb', '', '', 410);
  SaveIdentifiers(12, $046D, $C31C, 0, ['usb:v046DpC31Cd0100', 'usb:v046DpC31C', 'usb:dc00dsc00dp00',
    'usb:dc00']);
  AddNode(13, 12, DeviceBusUsb, DeviceStateStarted, 0, 0, '1-2.1:1.0', 'USB HID boot keyboard', 'hid', '', '',
    420);
  SaveIdentifiers(13, $046D, $C31C, $030101, ['usb:v046DpC31Cd0100dc00dsc00dp00ic03isc01ip01in00',
    'usb:ic03isc01ip01', 'usb:v046DpC31Cd0100', 'usb:v046DpC31C', 'usb:ic03isc01', 'usb:ic03', 'usb:dc00dsc00dp00',
    'usb:dc00']);
  AddNode(14, 4, DeviceBusUsb, DeviceStateStarted, 0, DeviceNodeFlagHotPlugged, '1-4', 'USB device', 'usb', '', '',
    1100);
  SaveIdentifiers(14, $0627, $0001, 0, ['usb:v0627p0001d0000', 'usb:v0627p0001', 'usb:dc00dsc00dp00',
    'usb:dc00']);
  AddNode(15, 14, DeviceBusUsb, DeviceStateStarted, 0, DeviceNodeFlagHotPlugged, '1-4:1.0', 'USB HID', 'hid', '',
    '', 1110);
  SaveIdentifiers(15, $0627, $0001, $030000, ['usb:v0627p0001d0000dc00dsc00dp00ic03isc00ip00in00',
    'usb:ic03isc00ip00', 'usb:v0627p0001d0000', 'usb:v0627p0001', 'usb:ic03isc00', 'usb:ic03',
    'usb:dc00dsc00dp00', 'usb:dc00']);
end;

{ ACPI's and I2C's nodes: Linux's device names as their locations, the
  namespace paths the hardware data names them by as their firmware
  paths; the fixed power button the hardware data does not have. }
procedure AddAcpiNodes;
begin
  AddNode(16, 1, DeviceBusAcpi, DeviceStateStarted, 0, 0, 'PNP0C09:00', 'Embedded controller', 'ec', '', '', 500,
    '\_SB_.PCI0.LPC0.EC0_');
  SaveIdentifiers(16, 0, 0, 0, ['acpi:PNP0C09']);
  AddNode(17, 1, DeviceBusAcpi, DeviceStateStarted, 0, DeviceNodeFlagBus, 'AMDI0010:00', 'I2C controller',
    'designware-i2c', '', '', 510, '\_SB_.I2CA');
  SaveIdentifiers(17, 0, 0, 0, ['acpi:AMDI0010']);
  AddNode(18, 17, DeviceBusI2c, DeviceStateStarted, 0, 0, 'i2c-PIXA3854:00', 'HID over I2C device', 'i2c-hid', '',
    '', 520, '\_SB_.I2CA.TPAD');
  SaveIdentifiers(18, 0, 0, 0, ['acpi:PIXA3854', 'acpi:PNP0C50', 'i2c:PIXA3854:00']);
  AddNode(19, 1, DeviceBusAcpi, DeviceStateNoDriver, DeviceStatusNoDriverMatch, 0, 'MSFT0101:00', 'TPM', '',
    'DEVICE-NO-DRIVER/NO-MATCH', 'no driver matches', 530, '\_SB_.TPM_');
  SaveIdentifiers(19, 0, 0, 0, ['acpi:MSFT0101']);
  AddNode(20, 1, DeviceBusAcpi, DeviceStateStarted, 0, 0, 'LNXPWRBN:00', 'Power button (fixed)', 'button', '', '',
    530);
  SaveIdentifiers(20, 0, 0, 0, ['acpi:LNXPWRBN']);
end;

procedure SaveDrivers;
const
  Names: array[0..3] of string = ('xhci', 'pci-bridge', 'hd-audio', 'nvme');
var
  Driver: TAbiDeviceDriverSummary;
  Matches: TAbiDeviceDriverMatches;
  Index: Integer;
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(ManagerPath + 'drivers.bin', fmCreate);
  try
    for Index := 0 to High(Names) do
    begin
      Driver := Default(TAbiDeviceDriverSummary);
      SetFieldText(Driver.Name, Names[Index]);
      Driver.Bus := DeviceBusPci;
      Driver.Flags := DeviceDriverBuiltIn;
      if Names[Index] = 'hd-audio' then
        Driver.Flags := Driver.Flags or DeviceDriverDisabled;
      Driver.MatchCount := Index + 1;
      if Names[Index] <> 'hd-audio' then
        Driver.BoundCount := 1;
      Stream.WriteBuffer(Driver, SizeOf(Driver));
      Matches := Default(TAbiDeviceDriverMatches);
      Matches.Name := Driver.Name;
      Matches.Count := 1;
      Matches.Flags := Driver.Flags;
      SetFieldText(Matches.Matches[0].Rule, 'pci:c0c0330');
      Matches.Matches[0].Rank := DeviceRankClass;
      SaveRecord(RecordedDriverName(Names[Index]), Matches, SizeOf(Matches));
    end;
  finally
    Stream.Free;
  end;
end;

function SyntheticEvent(Sequence, Node: QWord; Kind, State, Code: LongWord; const Driver, Text: string):
  TAbiDeviceEvent;
begin
  Result := Default(TAbiDeviceEvent);
  Result.Sequence := Sequence;
  Result.Time := 1000 + Sequence * 10;
  Result.NodeId := Node;
  Result.Kind := Kind;
  Result.State := State;
  Result.StatusCode := Code;
  SetFieldText(Result.Driver, Driver);
  SetFieldText(Result.Text, Text);
end;

procedure SaveTimeline;
var
  Events: array[0..4] of TAbiDeviceEvent;
begin
  { Sequences 1 and 2 fell out of the ring. }
  Events[0] := SyntheticEvent(3, 6, DeviceEventStateChanged, DeviceStateDisabled, DeviceStatusDisabledDriver, '',
    'driver.disable=hd-audio');
  Events[1] := SyntheticEvent(4, 9, DeviceEventWaitingBegan, DeviceStateWaiting, DeviceStatusWaitingSupplierDisabled,
    '', 'waits for 0000:00:1f.3');
  Events[2] := SyntheticEvent(5, 7, DeviceEventNodeRemoved, DeviceStateRemoved, DeviceStatusRemoved, 'nvme', '');
  Events[3] := SyntheticEvent(6, 8, DeviceEventNodeAdded, DeviceStateFound, 0, '', '0000:01:00.0');
  Events[4] := SyntheticEvent(7, 8, DeviceEventDriverBound, DeviceStateStarted, 0, 'nvme', 'pci:c010802');
  SaveRecord('timeline.bin', Events[0], SizeOf(Events));
end;

procedure WriteDeviceManagerRecording(const Folder: string);
var
  Stream: TFileStream;
  Summary: TAbiDeviceNodeSummary;
  Event: TAbiDeviceEvent;
begin
  ManagerPath := IncludeTrailingPathDelimiter(IncludeTrailingPathDelimiter(Folder) + DeviceManagerFolderName);
  ForceDirectories(ManagerPath);
  Nodes := nil;
  AddNode(1, 0, DeviceBusRoot, DeviceStateStarted, 0, DeviceNodeFlagBus, '', 'This computer', '', '', '', 1);
  AddNode(2, 1, DeviceBusPci, DeviceStateNoDriver, DeviceStatusNoDriverMatch, DeviceNodeFlagBus, 'pci0000:00',
    'PCI root bus', '', 'DEVICE-NO-DRIVER/NO-MATCH', 'no driver matches', 2);
  AddNode(3, 2, DeviceBusPci, DeviceStateNoDriver, DeviceStatusNoDriverMatch, 0, '0000:00:00.0', 'Host bridge', '',
    'DEVICE-NO-DRIVER/NO-MATCH', 'no driver matches', 3);
  AddNode(4, 2, DeviceBusPci, DeviceStateStarted, 0, 0, '0000:00:14.0', 'USB controller (xHCI)', 'xhci', '', '', 4);
  SaveBinding(4, 'xhci', 'pci:c0c0330', DeviceRankClass, ['xhci'], [DeviceCandidateWon], ['']);
  SavePower(4, DevicePowerSuspended, DevicePowerListed or DevicePowerDriverTakesPart or DevicePowerEnabled or
    DevicePowerAllowed or DevicePowerUsesDelay or DevicePowerWakeCapable or DevicePowerWakeArmed or
    DevicePowerHasConstraint or DevicePowerConstraintChecked or DevicePowerConstraintMet, 0, 'D3hot',
    'nothing holds it: may power down when idle', 'PME from D0, D3hot, D3cold; armed');
  AddNode(5, 2, DeviceBusPci, DeviceStateStarted, 0, DeviceNodeFlagBus, '0000:00:1c.0', 'PCI bridge', 'pci-bridge',
    '', '', 5);
  AddNode(6, 2, DeviceBusPci, DeviceStateDisabled, DeviceStatusDisabledDriver, 0, '0000:00:1f.3',
    'Audio device', '', 'DEVICE-DISABLED/DRIVER-DISABLED', 'its driver hd-audio is disabled (driver.disable=hd-audio)',
    1030);
  SaveBinding(6, '', 'pci:c0403', DeviceRankClass, ['hd-audio'], [DeviceCandidateDisabled],
    ['disabled by driver.disable=']);
  AddNode(7, 5, DeviceBusPci, DeviceStateRemoved, DeviceStatusRemoved, DeviceNodeFlagHotPlugged, '0000:01:00.0',
    'NVMe controller', 'nvme', 'DEVICE-REMOVED/GONE', '', 1050);
  AddNode(8, 5, DeviceBusPci, DeviceStateStarted, 0, DeviceNodeFlagHotPlugged, '0000:01:00.0', 'NVMe controller',
    'nvme', '', '', 1070);
  SaveBinding(8, 'nvme', 'pci:c010802', DeviceRankClass, ['nvme'], [DeviceCandidateWon], ['']);
  SavePower(8, DevicePowerActive, DevicePowerListed or DevicePowerDriverTakesPart or DevicePowerEnabled or
    DevicePowerAllowed, 1, 'D0', '1 hold: 1 by its classes (open, up, lit, playing)', '');
  AddNode(9, 2, DeviceBusPci, DeviceStateWaiting, DeviceStatusWaitingSupplierDisabled, 0, '0000:00:1f.4',
    'SMBus controller', '', 'DEVICE-WAITING/SUPPLIER-DISABLED', 'waits for 0000:00:1f.3: its driver is disabled',
    250);
  SaveSupplierLink(9, 6, DeviceLinkOrdering, DeviceStateDisabled, '0000:00:1f.3');
  SaveOwnParts(9);
  AddNode(10, 2, DeviceBusPci, DeviceStateFailed, DeviceStatusStartFailedDriver, 0, '0000:00:02.0',
    'VGA compatible controller', '', 'DEVICE-START-FAILED/DRIVER-ERROR', 'the firmware''s framebuffer is gone', 300);
  SaveBinding(10, '', 'pci:v1234d1111', DeviceRankVendorDevice, ['bochs', 'firmware-display'],
    [DeviceCandidateFailed, DeviceCandidateNotTried], ['the firmware''s framebuffer is gone', '']);
  AddUsbNodes;
  AddAcpiNodes;
  Stream := TFileStream.Create(ManagerPath + 'nodes.bin', fmCreate);
  try
    for Summary in Nodes do
      Stream.WriteBuffer(Summary, SizeOf(Summary));
  finally
    Stream.Free;
  end;
  SaveInfo(SyntheticGeneration, 7);
  SaveDrivers;
  SaveTimeline;
  Event := SyntheticEvent(8, 10, DeviceEventStartFailed, DeviceStateFailed, DeviceStatusStartFailedDriver, 'bochs',
    'the firmware''s framebuffer is gone');
  SaveRecord('queue.bin', Event, SizeOf(Event));
end;

procedure QueueEvents(const Folder: string; Generation: QWord; const Kinds: array of LongWord;
  const NodeIds: array of QWord);
var
  Index: Integer;
  Event: TAbiDeviceEvent;
begin
  ManagerPath := IncludeTrailingPathDelimiter(IncludeTrailingPathDelimiter(Folder) + DeviceManagerFolderName);
  for Index := 0 to High(Kinds) do
  begin
    Event := SyntheticEvent(20 + Index, NodeIds[Index], Kinds[Index], DeviceStateStarted, 0, '', '');
    AppendRecord('queue.bin', Event, SizeOf(Event));
  end;
  SaveInfo(Generation, 20 + Length(Kinds));
end;

end.
