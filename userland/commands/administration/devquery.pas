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
  devquery - the device manager's /dev/devices, raw (for tests and
  debugging; the device manager program is for people)

  devquery                 the device tree: each node's id, location,
                           name, state and driver, and why a node has
                           no working driver
  devquery info            the snapshot's version, generation and counts
  devquery show ID         one node: identity, identifiers, properties,
                           driver and candidates, resources, links,
                           history
  devquery drivers         the registered drivers
  devquery driver NAME     one driver's match rules
  devquery timeline        the kernel's recent device events
  devquery events [-t S]   waits for events and prints each as it comes,
                           for S seconds (default 10)
  devquery rescan          looks for devices behind the hot plug ports
                           again (root only)
}
program devquery;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Errors,
  Util.CommandLine,
  Util.Messages,
  Sys.Streams;

const
  Usage = 'Usage: devquery [info | show ID | drivers | driver NAME | timeline | events [-t SECONDS] | rescan]'#10 +
    'Query the kernel''s device manager (/dev/devices).'#10;
  DevicesPath = '/dev/devices';
  OptionSeconds = 1;

var
  Handle: Int64;
  Seconds: Integer;

procedure Line(const Text: string);
begin
  PrintStringLine(Text);
end;

function TextOf(const Field: array of Char): string;
begin
  Result := string(PChar(@Field[0]));
end;

procedure OpenDevices;
begin
  Handle := KernelOpen(DevicesPath, OpenRead);
  if Handle < 0 then
    FailWithError(1, ErrorCodeOf(Handle), 'cannot open ' + DevicesPath);
end;

function Control(Code: QWord; Data: Pointer; Size: QWord): LongInt;
var
  Answer: Int64;
begin
  Answer := KernelControlHandleWithData(Handle, Code, Data, Size, ControlDataIn or ControlDataOut);
  if Answer < 0 then
    Result := ErrorCodeOf(Answer)
  else
    Result := ErrorNone;
end;

procedure Check(Error: LongInt; const What: string);
begin
  if Error <> ErrorNone then
    FailWithError(1, Error, What);
end;

function StateText(State: LongWord): string;
begin
  case State of
    DeviceStateFound: Result := 'found';
    DeviceStateWaiting: Result := 'waiting';
    DeviceStateStarting: Result := 'starting';
    DeviceStateStarted: Result := 'started';
    DeviceStateFailed: Result := 'failed';
    DeviceStateDisabled: Result := 'disabled';
    DeviceStateNoDriver: Result := 'no driver';
    DeviceStateRemoving: Result := 'removing';
    DeviceStateRemoved: Result := 'removed';
  else
    Result := Format('state %d', [State]);
  end;
end;

{ An interrupt's or GPIO line's trigger and sharing. }
function TriggerText(Flags: LongWord): string;
begin
  Result := '';
  if (Flags and DeviceResourceLevelTriggered) <> 0 then
    Result := Result + ', level'
  else
    Result := Result + ', edge';
  if (Flags and DeviceResourceActiveLow) <> 0 then
    Result := Result + ', active low';
  if (Flags and DeviceResourceShared) <> 0 then
    Result := Result + ', shared';
  if (Flags and DeviceResourceWakeCapable) <> 0 then
    Result := Result + ', wakes';
end;

function BusText(Bus: LongWord): string;
begin
  case Bus of
    DeviceBusRoot: Result := 'root';
    DeviceBusPci: Result := 'pci';
    DeviceBusUsb: Result := 'usb';
    DeviceBusAcpi: Result := 'acpi';
    DeviceBusI2c: Result := 'i2c';
    DeviceBusDeviceTree: Result := 'devicetree';
    DeviceBusSubFunction: Result := 'subfunction';
  else
    Result := Format('bus %d', [Bus]);
  end;
end;

function EventKindText(Kind: LongWord): string;
begin
  case Kind of
    DeviceEventNodeAdded: Result := 'added';
    DeviceEventNodeRemoved: Result := 'removed';
    DeviceEventStateChanged: Result := 'state';
    DeviceEventDriverBound: Result := 'bound';
    DeviceEventDriverUnbound: Result := 'unbound';
    DeviceEventStartFailed: Result := 'start-failed';
    DeviceEventWaitingBegan: Result := 'waiting';
    DeviceEventWaitingEnded: Result := 'waiting-ended';
    DeviceEventEventsLost: Result := 'events-lost';
  else
    Result := Format('kind %d', [Kind]);
  end;
end;

function RankText(Rank: LongWord): string;
begin
  case Rank of
    DeviceRankGenericFallback: Result := 'fallback';
    DeviceRankClass: Result := 'class';
    DeviceRankCompatible: Result := 'compatible';
    DeviceRankVendorDevice: Result := 'vendor+device';
    DeviceRankSubsystem: Result := 'subsystem';
    DeviceRankUserChoice: Result := 'user choice';
  else
    Result := Format('rank %d', [Rank]);
  end;
end;

function OutcomeText(Outcome: LongWord): string;
begin
  case Outcome of
    DeviceCandidateWon: Result := 'won';
    DeviceCandidateLowerRank: Result := 'lower rank';
    DeviceCandidateDisabled: Result := 'disabled';
    DeviceCandidateDeclined: Result := 'declined';
    DeviceCandidateFailed: Result := 'failed';
    DeviceCandidateNotTried: Result := 'not tried';
  else
    Result := '-';
  end;
end;

function LinkKindText(Kind: LongWord): string;
begin
  case Kind of
    DeviceLinkParent: Result := 'parent';
    DeviceLinkInterrupt: Result := 'interrupt';
    DeviceLinkGpio: Result := 'gpio';
    DeviceLinkClock: Result := 'clock';
    DeviceLinkReset: Result := 'reset';
    DeviceLinkRegulator: Result := 'regulator';
    DeviceLinkPhy: Result := 'phy';
    DeviceLinkPwm: Result := 'pwm';
    DeviceLinkPinControl: Result := 'pin control';
    DeviceLinkPower: Result := 'power';
    DeviceLinkOrdering: Result := 'ordering';
    DeviceLinkCompositePart: Result := 'composite part';
    DeviceLinkPartner: Result := 'partner';
  else
    Result := Format('link %d', [Kind]);
  end;
end;

{ --- The tree ------------------------------------------------------------- }

type
  TSummaries = array of TAbiDeviceNodeSummary;

function ReadAllNodes: TSummaries;
var
  List: TAbiDevicesNodeList;
  Index: Integer;
  Count: Integer;
begin
  Result := nil;
  Count := 0;
  List := Default(TAbiDevicesNodeList);
  repeat
    Check(Control(ControlDevicesListNodes, @List, SizeOf(List)), 'cannot list the device nodes');
    SetLength(Result, Count + Integer(List.Count));
    for Index := 0 to Integer(List.Count) - 1 do
      Result[Count + Index] := List.Nodes[Index];
    Count := Count + Integer(List.Count);
    if List.Count > 0 then
      List.AfterNode := List.Nodes[List.Count - 1].Id;
  until List.More = 0;
end;

function StatusLine(constref Node: TAbiDeviceNodeSummary): string;
var
  Identity: TAbiDeviceIdentity;
begin
  Result := '';
  if Node.StatusCode = DeviceStatusNone then
    Exit;
  Identity := Default(TAbiDeviceIdentity);
  Identity.Header.NodeId := Node.Id;
  Identity.Header.Part := DevicePartIdentity;
  if Control(ControlDevicesDescribeNode, @Identity, SizeOf(Identity)) <> ErrorNone then
    Exit;
  Result := TextOf(Identity.StatusCodeText);
  if TextOf(Identity.StatusText) <> '' then
    Result := Result + ': ' + TextOf(Identity.StatusText);
end;

procedure ShowBranch(const Nodes: TSummaries; Parent: QWord; Depth: Integer);
var
  Index: Integer;
  Text: string;
  Status: string;
begin
  for Index := 0 to High(Nodes) do
    if Nodes[Index].ParentId = Parent then
    begin
      Text := Format('%s%d %s %s: %s', [StringOfChar(' ', 2 * Depth), Nodes[Index].Id,
        TextOf(Nodes[Index].Location), TextOf(Nodes[Index].Name), StateText(Nodes[Index].State)]);
      if TextOf(Nodes[Index].Driver) <> '' then
        Text := Text + ', ' + TextOf(Nodes[Index].Driver);
      Status := StatusLine(Nodes[Index]);
      if Status <> '' then
        Text := Text + ' (' + Status + ')';
      Line(Text);
      ShowBranch(Nodes, Nodes[Index].Id, Depth + 1);
    end;
end;

procedure ShowTree;
var
  Nodes: TSummaries;
  Index: Integer;
  Started: Integer;
  Missing: Integer;
begin
  Nodes := ReadAllNodes;
  ShowBranch(Nodes, 0, 0);
  Started := 0;
  Missing := 0;
  for Index := 0 to High(Nodes) do
    if Nodes[Index].State = DeviceStateStarted then
      Inc(Started)
    else if Nodes[Index].State <> DeviceStateRemoved then
      Inc(Missing);
  Line(Format('%d nodes, %d started, %d without a working driver', [Length(Nodes), Started, Missing]));
end;

procedure ShowInfo;
var
  Info: TAbiDevicesSnapshotInfo;
begin
  Info := Default(TAbiDevicesSnapshotInfo);
  Check(Control(ControlDevicesGetSnapshotInfo, @Info, SizeOf(Info)), 'cannot read the snapshot');
  Line(Format('version %d, generation %d, %d nodes, %d drivers, last event %d', [Info.Version, Info.Generation,
    Info.NodeCount, Info.DriverCount, Info.LastEventSequence]));
end;

{ --- One node --------------------------------------------------------------- }

procedure Describe(Id: QWord; Part: LongWord; Data: Pointer; Size: QWord);
begin
  FillChar(Data^, Size, 0);
  PAbiDevicePartHeader(Data)^.NodeId := Id;
  PAbiDevicePartHeader(Data)^.Part := Part;
  Check(Control(ControlDevicesDescribeNode, Data, Size), Format('cannot describe node %d', [Id]));
end;

procedure ShowNode(Id: QWord);
var
  Identity: TAbiDeviceIdentity;
  Identifiers: TAbiDeviceIdentifiers;
  Properties: TAbiDeviceProperties;
  Binding: TAbiDeviceBinding;
  Resources: TAbiDeviceResources;
  Dependencies: TAbiDeviceDependencies;
  History: TAbiDeviceHistory;
  Index: Integer;
  Text: string;
begin
  Describe(Id, DevicePartIdentity, @Identity, SizeOf(Identity));
  Line(Format('node %d: %s %s (%s bus), parent %d', [Identity.Summary.Id, TextOf(Identity.Summary.Location),
    TextOf(Identity.Summary.Name), BusText(Identity.Summary.Bus), Identity.Summary.ParentId]));
  Text := '  state: ' + StateText(Identity.Summary.State);
  if TextOf(Identity.StatusCodeText) <> '' then
    Text := Text + ' (' + TextOf(Identity.StatusCodeText) + ')';
  if TextOf(Identity.StatusText) <> '' then
    Text := Text + ': ' + TextOf(Identity.StatusText);
  Line(Text);
  if TextOf(Identity.FirmwarePath) <> '' then
    Line('  firmware: ' + TextOf(Identity.FirmwarePath));

  Describe(Id, DevicePartIdentifiers, @Identifiers, SizeOf(Identifiers));
  if Identity.Summary.Bus = DeviceBusUsb then
    { Vendor, product and the class triple (the interface's on an
      interface's node). }
    Line(Format('  ids: %.4x:%.4x class %.6x', [Identifiers.VendorId, Identifiers.DeviceId, Identifiers.ClassCode]))
  else if (Identity.Summary.Bus = DeviceBusAcpi) or (Identity.Summary.Bus = DeviceBusI2c) then
    { The ids in matching order (_HID, _CIDs, the class; compatible
      strings, the I2C name), below. }
    Line('  ids:')
  else
    Line(Format('  ids: %.4x:%.4x subsystem %.4x:%.4x class %.6x revision %.2x', [Identifiers.VendorId,
      Identifiers.DeviceId, Identifiers.SubsystemVendorId, Identifiers.SubsystemId, Identifiers.ClassCode,
      Identifiers.Revision]));
  for Index := 0 to Integer(Identifiers.Count) - 1 do
    Line('    ' + TextOf(Identifiers.Identifiers[Index].Text));

  Describe(Id, DevicePartProperties, @Properties, SizeOf(Properties));
  for Index := 0 to Integer(Properties.Count) - 1 do
    with Properties.Properties[Index] do
      if Kind = DevicePropertyText then
        Line(Format('  property %s = %s', [TextOf(Name), TextOf(Text)]))
      else
        Line(Format('  property %s = %d', [TextOf(Name), Value]));

  Describe(Id, DevicePartBinding, @Binding, SizeOf(Binding));
  if TextOf(Binding.Driver) <> '' then
    Line(Format('  driver: %s by %s (%s)', [TextOf(Binding.Driver), TextOf(Binding.Rule), RankText(Binding.Rank)]));
  for Index := 0 to Integer(Binding.CandidateCount) - 1 do
  begin
    Text := Format('  candidate %s by %s (%s): %s', [TextOf(Binding.Candidates[Index].Driver),
      TextOf(Binding.Candidates[Index].Rule), RankText(Binding.Candidates[Index].Rank),
      OutcomeText(Binding.Candidates[Index].Outcome)]);
    if TextOf(Binding.Candidates[Index].Text) <> '' then
      Text := Text + ', ' + TextOf(Binding.Candidates[Index].Text);
    Line(Text);
  end;

  Describe(Id, DevicePartResources, @Resources, SizeOf(Resources));
  for Index := 0 to Integer(Resources.Count) - 1 do
    with Resources.Resources[Index] do
      case Kind of
        DeviceResourceMemory, DeviceResourcePorts, DeviceResourceExpansionRom:
          begin
            if Identity.Summary.Bus <> DeviceBusPci then
            begin
              if Kind = DeviceResourcePorts then
                Text := Format('  ports %d', [Index])
              else
                Text := Format('  memory %d', [Index]);
            end
            else if Kind = DeviceResourcePorts then
              Text := Format('  BAR %d ports', [Index])
            else if Kind = DeviceResourceExpansionRom then
              Text := '  expansion ROM'
            else
              Text := Format('  BAR %d memory', [Index]);
            if (Flags and DeviceResourceAddressHidden) <> 0 then
              Text := Text + Format(' (address for root), %d bytes', [Length])
            else
              Text := Text + Format(' %.8x, %d bytes', [Start, Length]);
            if (Flags and DeviceResource64Bit) <> 0 then
              Text := Text + ', 64-bit';
            if (Flags and DeviceResourcePrefetchable) <> 0 then
              Text := Text + ', prefetchable';
            Line(Text);
          end;
        DeviceResourceInterruptPin:
          Line(Format('  interrupt pin %d, line %d', [Index, Start]));
        DeviceResourceMessageInterrupts:
          if Index = 1 then
            Line(Format('  MSI-X: %d vectors', [Length]))
          else
            Line(Format('  MSI: %d vectors', [Length]));
        DeviceResourceDma:
          Line(Format('  DMA: group %d, domain kind %d', [Start, Index]));
        DeviceResourceInterrupt:
          Line(Format('  interrupt %d%s', [Start, TriggerText(Flags)]));
        DeviceResourceGpio:
          begin
            if (Flags and DeviceResourceGpioInterrupt) <> 0 then
              Text := Format('  GPIO interrupt: pin %d', [Start])
            else
              Text := Format('  GPIO: pin %d', [Start]);
            if Length > 1 then
              Text := Text + Format(' and %d more', [Length - 1]);
            Line(Text + TriggerText(Flags));
          end;
        DeviceResourceSerialBus:
          begin
            Text := Format('  I2C address 0x%.2x, %d Hz', [Start, Length]);
            if (Flags and DeviceResourceTenBitAddress) <> 0 then
              Text := Text + ', ten-bit';
            Line(Text);
          end;
      end;

  Describe(Id, DevicePartDependencies, @Dependencies, SizeOf(Dependencies));
  for Index := 0 to Integer(Dependencies.Count) - 1 do
    with Dependencies.Links[Index] do
    begin
      if Direction = DeviceLinkToSupplier then
        Text := '  supplier '
      else
        Text := '  consumer ';
      Text := Text + Format('%s %d %s (%s)', [LinkKindText(Kind), OtherId, TextOf(Name), StateText(OtherState)]);
      if (Flags and DeviceLinkUnresolved) <> 0 then
        Text := Text + ', no node';
      if (Flags and DeviceLinkDroppedCycle) <> 0 then
        Text := Text + ', dropped (cycle)';
      if (Flags and DeviceLinkOptional) <> 0 then
        Text := Text + ', optional';
      if (Flags and DeviceLinkWeak) <> 0 then
        Text := Text + ', weak (orders only while the supplier may start)';
      Line(Text);
    end;

  Describe(Id, DevicePartHistory, @History, SizeOf(History));
  for Index := 0 to Integer(History.Count) - 1 do
    Line(Format('  at %d ms: %s', [History.Entries[Index].Time, StateText(History.Entries[Index].State)]));
end;

{ --- Drivers ------------------------------------------------------------------ }

procedure ShowDrivers;
var
  List: TAbiDevicesDriverList;
  Index: Integer;
  Text: string;
begin
  List := Default(TAbiDevicesDriverList);
  repeat
    Check(Control(ControlDevicesListDrivers, @List, SizeOf(List)), 'cannot list the drivers');
    for Index := 0 to Integer(List.Count) - 1 do
      with List.Drivers[Index] do
      begin
        Text := Format('%s (%s): %d rules, %d devices', [TextOf(Name), BusText(Bus), MatchCount, BoundCount]);
        if (Flags and DeviceDriverDisabled) <> 0 then
          Text := Text + ', disabled';
        Line(Text);
      end;
    List.AfterIndex := List.Next;
  until List.More = 0;
end;

procedure ShowDriver(const Name: string);
var
  Matches: TAbiDeviceDriverMatches;
  Index: Integer;
begin
  Matches := Default(TAbiDeviceDriverMatches);
  StrPLCopy(@Matches.Name[0], Name, High(Matches.Name));
  Check(Control(ControlDevicesDescribeDriver, @Matches, SizeOf(Matches)), 'no driver ' + Name);
  if (Matches.Flags and DeviceDriverDisabled) <> 0 then
    Line(Name + ': disabled (driver.disable=)')
  else
    Line(Name + ':');
  for Index := 0 to Integer(Matches.Count) - 1 do
    Line(Format('  %s (%s)', [TextOf(Matches.Matches[Index].Rule), RankText(Matches.Matches[Index].Rank)]));
end;

{ --- Events ------------------------------------------------------------------ }

procedure ShowEvent(constref Event: TAbiDeviceEvent);
var
  Text: string;
begin
  Text := Format('%d at %d ms: node %d %s, %s', [Event.Sequence, Event.Time, Event.NodeId, EventKindText(Event.Kind),
    StateText(Event.State)]);
  if TextOf(Event.Driver) <> '' then
    Text := Text + ', ' + TextOf(Event.Driver);
  if TextOf(Event.Text) <> '' then
    Text := Text + ': ' + TextOf(Event.Text);
  Line(Text);
end;

procedure ShowTimeline;
var
  Page: TAbiDevicesEventPage;
  Index: Integer;
begin
  Page := Default(TAbiDevicesEventPage);
  repeat
    Check(Control(ControlDevicesReadEvents, @Page, SizeOf(Page)), 'cannot read the timeline');
    if Page.Lost <> 0 then
      Line(Format('(%d older events lost)', [Page.Lost]));
    for Index := 0 to Integer(Page.Count) - 1 do
      ShowEvent(Page.Events[Index]);
    if Page.Count = 0 then
      Break;
    Page.AfterSequence := Page.Events[Page.Count - 1].Sequence;
    Page.Lost := 0;
  until False;
end;

procedure WatchEvents;
var
  Events: array[0..15] of TAbiDeviceEvent;
  Bytes: Int64;
  Index: Integer;
  Deadline: QWord;
  Now: QWord;
begin
  Line('waiting for device events');
  Deadline := GetTickCount64 + QWord(Seconds) * 1000;
  repeat
    Bytes := KernelRead(Handle, @Events[0], SizeOf(Events));
    if Bytes > 0 then
    begin
      for Index := 0 to Integer(Bytes div SizeOf(TAbiDeviceEvent)) - 1 do
        ShowEvent(Events[Index]);
      Continue;
    end;
    if (Bytes < 0) and (ErrorCodeOf(Bytes) <> ErrorWouldBlock) then
      FailWithError(1, ErrorCodeOf(Bytes), 'cannot read events');
    Now := GetTickCount64;
    if Now >= Deadline then
      Break;
    KernelWaitForHandles(@Handle, 1, Int64(Deadline - Now), 0);
  until False;
end;

procedure Rescan;
var
  Answer: Int64;
begin
  Answer := KernelControlHandle(Handle, ControlDevicesRescan, 0);
  if Answer < 0 then
    FailWithError(1, ErrorCodeOf(Answer), 'cannot rescan');
  Line(Format('rescanned: %d functions arrived', [Answer]));
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  Command: string;
  Id: QWord;
begin
  Seconds := 10;
  CommandLine := TCommandLine.Create([CommandOption('t', 'seconds', True, OptionSeconds)], Usage);
  while CommandLine.NextOption(Code, Value) do
    if Code = OptionSeconds then
      if not TryStrToInt(Value, Seconds) or (Seconds < 0) then
        FailWithUsageHint(Format('''%s'' is not a number of seconds', [Value]));
  OpenDevices;
  if CommandLine.OperandCount = 0 then
    Command := ''
  else
    Command := CommandLine.Operands[0];
  if Command = '' then
    ShowTree
  else if Command = 'info' then
    ShowInfo
  else if Command = 'show' then
  begin
    if (CommandLine.OperandCount <> 2) or not TryStrToQWord(CommandLine.Operands[1], Id) then
      FailWithUsageHint('show takes a node id');
    ShowNode(Id);
  end
  else if Command = 'drivers' then
    ShowDrivers
  else if Command = 'driver' then
  begin
    if CommandLine.OperandCount <> 2 then
      FailWithUsageHint('driver takes a name');
    ShowDriver(CommandLine.Operands[1]);
  end
  else if Command = 'timeline' then
    ShowTimeline
  else if Command = 'events' then
    WatchEvents
  else if Command = 'rescan' then
    Rescan
  else
    FailWithUsageHint(Format('unknown command ''%s''', [Command]));
  KernelClose(Handle);
end.
