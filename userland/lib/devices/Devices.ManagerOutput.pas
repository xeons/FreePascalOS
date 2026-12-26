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
  The device manager's part of a device as text, for devices show and
  why, the Device Manager's pages and the report: why this driver (the
  rule and rank that won, every candidate and what came of it, or what
  the device waits for), its links, its history; the timeline; the
  drivers.
}
unit Devices.ManagerOutput;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model;

{ Why Node has the driver it has, or none. }
procedure WriteWhyDriver(Node: TDeviceNode; Lines: TStrings; const Indent: string);
{ Its suppliers and consumers. }
procedure WriteLinks(Node: TDeviceNode; Lines: TStrings; const Indent: string);
procedure WriteHistory(Node: TDeviceNode; Lines: TStrings; const Indent: string);
{ A sub-node's function and parent, a composite's parts and what it
  waits for, the sub-nodes a node's driver made and the composites it
  is a part of; nothing for a node that is none of these. }
procedure WriteAssembly(Tree: TDeviceTree; Node: TDeviceNode; Lines: TStrings; const Indent: string);
{ "waits for its parts: display (no node yet)", '' when it waits for
  none. }
function AssemblyWaitText(Node: TDeviceNode): string;
{ What its driver holds (the resource ledger): by kind, then each thing
  (root), and what checking found. }
procedure WriteLedger(Node: TDeviceNode; Lines: TStrings; const Indent: string);
{ "  12.345 s  #17  pci/0000:01:00.0  bound nvme, started" }
function EventLine(Event: TDeviceEvent): string;
{ The timeline, oldest first; NodeId '' for every device, else that
  one's and those of the devices below it. }
procedure WriteTimeline(Tree: TDeviceTree; const NodeId: string; Lines: TStrings);
{ Whether Event is about the node NodeId or one below it. }
function EventConcerns(Tree: TDeviceTree; Event: TDeviceEvent; const NodeId: string): Boolean;
procedure WriteDriverList(Tree: TDeviceTree; Lines: TStrings);
{ "waiting for KERNEL-SERVICE", a short form of the status for a row. }
function StatusShortText(Node: TDeviceNode): string;

implementation

uses
  SysUtils;

function StatusShortText(Node: TDeviceNode): string;
begin
  case Node.Status of
    StatusWaiting:
      if AssemblyWaitText(Node) <> '' then
        Result := AssemblyWaitText(Node)
      else
        Result := 'waiting';
    StatusFailed: Result := 'failed';
    StatusDisabled: Result := 'disabled';
    StatusNoDriver: Result := 'no driver';
    StatusGone: Result := 'not connected';
    StatusStarting: Result := 'starting';
    StatusRemoving: Result := 'removing';
    StatusRestarting: Result := 'restarting';
    StatusWarning: Result := 'warning';
  else
    Result := '';
  end;
end;

procedure WriteWhyDriver(Node: TDeviceNode; Lines: TStrings; const Indent: string);
var
  Index: Integer;
  Text: string;
  Candidate: TDeviceCandidate;
begin
  if Node.KernelId = 0 then
  begin
    if Node.Driver <> '' then
      Lines.Add(Indent + 'The hardware data says ' + Node.Driver + ' took it; the device manager has no node for it ' +
        'yet (its bus still finds devices the old way).')
    else
      Lines.Add(Indent + 'The device manager has no node for it yet (its bus still finds devices the old way).');
    Exit;
  end;
  case Node.Status of
    StatusStarted:
      if Node.DriverImplied then
        Lines.Add(Indent + 'No driver of its own: it is the ' + Node.Driver + ' core''s.')
      else if Node.BindingRule <> '' then
        Lines.Add(Format('%s%s was chosen by its rule %s (%s).', [Indent, Node.Driver, Node.BindingRule,
          Node.BindingRank]))
      else
        Lines.Add(Indent + Node.Driver + ' drives it.');
    StatusWaiting:
      Lines.Add(Indent + 'It waits: ' + Node.StatusText + ' (' + Node.StatusCode + ').');
    StatusDisabled:
      Lines.Add(Indent + 'Disabled: ' + Node.StatusText + ' (' + Node.StatusCode + ').');
    StatusFailed:
      Lines.Add(Indent + 'Its driver could not start it: ' + Node.StatusText + ' (' + Node.StatusCode + ').');
    StatusNoDriver:
      if Length(Node.Candidates) = 0 then
        Lines.Add(Indent + 'No driver''s rules match it (' + Node.StatusCode + ').')
      else
        Lines.Add(Indent + 'Every driver that matched declined it (' + Node.StatusCode + ').');
    StatusGone:
      Lines.Add(Indent + 'It is not connected: ' + Node.StatusText + '.');
  else
    Lines.Add(Indent + Node.StatusText + '.');
  end;
  if Node.DriverMode = 'user' then
  begin
    if Node.HostProcessId <> 0 then
      Text := Format('host process %d', [Node.HostProcessId])
    else
      Text := 'no host process now';
    Lines.Add(Format('%s%s runs in user mode: %s, %s, restarted %d times (drivers list).', [Indent, Node.Driver,
      Node.RelayState, Text, Node.DriverRestarts]));
    if Node.GrantKinds <> '' then
      Lines.Add(Format('%sIts grant reaches: %s.', [Indent, Node.GrantKinds]));
  end;
  if Length(Node.Candidates) = 0 then
    Exit;
  Lines.Add(Indent + 'Drivers whose rules match, best first:');
  for Index := 0 to High(Node.Candidates) do
  begin
    Candidate := Node.Candidates[Index];
    Text := Format('%s  %-12s %s by %s (%s)', [Indent, Candidate.Outcome, Candidate.Driver, Candidate.Rule,
      Candidate.Rank]);
    if Candidate.Text <> '' then
      Text := Text + ': ' + Candidate.Text;
    Lines.Add(Text);
  end;
end;

procedure WriteLinks(Node: TDeviceNode; Lines: TStrings; const Indent: string);
var
  Index: Integer;
  Text: string;
  Link: TDeviceLink;
begin
  for Index := 0 to High(Node.Links) do
  begin
    Link := Node.Links[Index];
    if Link.Supplier then
      Text := Indent + 'needs     '
    else
      Text := Indent + 'needed by ';
    Text := Text + Format('%s (%s link)', [Link.OtherName, Link.Kind]);
    if Link.OtherId <> '' then
      Text := Text + ' [' + Link.OtherId + '] ' + StatusMark(Link.OtherStatus);
    if Link.Notes <> '' then
      Text := Text + ', ' + Link.Notes;
    Lines.Add(Text);
  end;
end;

procedure WriteHistory(Node: TDeviceNode; Lines: TStrings; const Indent: string);
var
  Index: Integer;
  Text: string;
begin
  for Index := 0 to High(Node.History) do
  begin
    Text := Format('%s%10s  %s', [Indent, MillisecondsText(Node.History[Index].Time),
      LowerCase(StatusName(Node.History[Index].Status))]);
    if Node.History[Index].StatusCode <> '' then
      Text := Text + ' (' + Node.History[Index].StatusCode + ')';
    Lines.Add(Text);
  end;
end;

function PartStateText(constref Part: TDeviceAssemblyPart): string;
begin
  if not Part.Present then
    Result := 'no node yet'
  else if Part.Started then
    Result := 'started'
  else
    Result := 'not started';
end;

function AssemblyWaitText(Node: TDeviceNode): string;
var
  Index: Integer;
begin
  Result := '';
  if not Node.Assembly.Known or (Node.Assembly.Kind <> 'composite') then
    Exit;
  for Index := 0 to High(Node.Assembly.Parts) do
    if Node.Assembly.Parts[Index].Required and not Node.Assembly.Parts[Index].Started then
    begin
      if Result <> '' then
        Result := Result + ', ';
      Result := Result + Node.Assembly.Parts[Index].Role + ' (' + PartStateText(Node.Assembly.Parts[Index]) + ')';
    end;
  if Result <> '' then
    Result := 'waits for its parts: ' + Result;
end;

function KernelNodeName(Tree: TDeviceTree; KernelId: QWord): string;
var
  Other: TDeviceNode;
begin
  Other := nil;
  if Tree <> nil then
    Other := Tree.FindKernelNode(KernelId);
  if Other <> nil then
    Result := Format('%s [%s] #%d', [Other.Name, Other.Id, KernelId])
  else
    Result := Format('#%d', [KernelId]);
end;

procedure WriteAssembly(Tree: TDeviceTree; Node: TDeviceNode; Lines: TStrings; const Indent: string);
var
  Index: Integer;
  Part: TDeviceAssemblyPart;
  Text: string;
begin
  if not Node.Assembly.Known then
    Exit;
  if Node.Assembly.Kind = 'subfunction' then
    Lines.Add(Format('%sfunction %s, made by the driver of %s', [Indent, Node.Assembly.FunctionName,
      KernelNodeName(Tree, Node.Assembly.ParentKernelId)]))
  else if Node.Assembly.Kind = 'composite' then
  begin
    Lines.Add(Format('%scomposite %s: starts when all its parts run', [Indent, Node.Assembly.FunctionName]));
    for Index := 0 to High(Node.Assembly.Parts) do
    begin
      Part := Node.Assembly.Parts[Index];
      Text := Format('%s  part %-10s ', [Indent, Part.Role]);
      if Part.Present then
        Text := Text + KernelNodeName(Tree, Part.KernelId) + ', ' + PartStateText(Part)
      else
        Text := Text + PartStateText(Part);
      if Part.Text <> '' then
        Text := Text + ' (' + Part.Text + ')';
      if not Part.Required then
        Text := Text + ', optional';
      Lines.Add(Text);
    end;
    if AssemblyWaitText(Node) <> '' then
      Lines.Add(Indent + AssemblyWaitText(Node));
  end;
  if Node.Assembly.SubFunctionCount > 0 then
    Lines.Add(Format('%s%d sub-node(s) made by its driver (stopped before it, made again when it starts)',
      [Indent, Node.Assembly.SubFunctionCount]));
  if Node.Assembly.CompositeCount > 0 then
    Lines.Add(Format('%sa part of %d composite(s) (they stop before it)', [Indent, Node.Assembly.CompositeCount]));
end;

function LedgerBytesText(Bytes: QWord): string;
begin
  if Bytes >= 1024 * 1024 then
    Result := Format('%d MiB', [Bytes div (1024 * 1024)])
  else if Bytes >= 1024 then
    Result := Format('%d KiB', [Bytes div 1024])
  else
    Result := Format('%d bytes', [Bytes]);
end;

procedure WriteLedger(Node: TDeviceNode; Lines: TStrings; const Indent: string);
var
  Index: Integer;
  Text: string;
  Entry: TDeviceLedgerEntry;
begin
  if Length(Node.Ledger.Kinds) = 0 then
    Lines.Add(Indent + 'nothing')
  else
    for Index := 0 to High(Node.Ledger.Kinds) do
    begin
      Text := Format('%s%-16s %4d', [Indent, Node.Ledger.Kinds[Index].Name, Node.Ledger.Kinds[Index].Count]);
      if Node.Ledger.Kinds[Index].Bytes > 0 then
        Text := Text + '  ' + LedgerBytesText(Node.Ledger.Kinds[Index].Bytes);
      Lines.Add(Text);
    end;
  if Node.Ledger.Checked then
    Lines.Add(Indent + 'checking mode on (driver.check=)');
  if Node.Ledger.RemovalChecked then
    Lines.Add(Format('%schecked after its removal: %d left', [Indent, Node.Ledger.LeakCount]));
  if Node.Ledger.ViolationCount > 0 then
    Lines.Add(Format('%s%d checking mode checks failed (the kernel log has them)', [Indent,
      Node.Ledger.ViolationCount]));
  for Index := 0 to High(Node.Ledger.Entries) do
  begin
    Entry := Node.Ledger.Entries[Index];
    Text := Format('%s  %-14s', [Indent, Entry.Kind]);
    if Entry.Key <> 0 then
      Text := Text + Format(' %x', [Entry.Key]);
    if Entry.Size > 0 then
      Text := Text + ' ' + LedgerBytesText(Entry.Size);
    if Entry.Text <> '' then
      Text := Text + ' ' + Entry.Text;
    if Entry.Where <> '' then
      Text := Text + '  at ' + Entry.Where;
    Lines.Add(Text);
  end;
  if Node.Ledger.MoreEntries then
    Lines.Add(Indent + '  and more');
end;

function EventLine(Event: TDeviceEvent): string;
var
  Device: string;
begin
  Device := Event.NodeId;
  if Device = '' then
    if Event.KernelNodeId <> 0 then
      Device := 'node ' + IntToStr(Event.KernelNodeId)
    else
      Device := '-';
  Result := Format('%10s  #%d  %s  %s', [MillisecondsText(Event.Time), Event.Sequence, Device, Event.Sentence]);
end;

function EventConcerns(Tree: TDeviceTree; Event: TDeviceEvent; const NodeId: string): Boolean;
var
  Node: TDeviceNode;
  Steps: Integer;
begin
  if NodeId = '' then
    Exit(True);
  Node := Tree.Find(Event.NodeId);
  Steps := 0;
  while (Node <> nil) and (Steps < 64) do
  begin
    if Node.Id = NodeId then
      Exit(True);
    Node := Node.Parent;
    Inc(Steps);
  end;
  Result := False;
end;

procedure WriteTimeline(Tree: TDeviceTree; const NodeId: string; Lines: TStrings);
var
  Index: Integer;
  Shown: Integer;
begin
  if not Tree.HasDeviceManager then
  begin
    Lines.Add('No timeline: the kernel has no device manager (/dev/devices).');
    Exit;
  end;
  if (NodeId = '') and (Tree.EventsLost > 0) then
    Lines.Add(Format('(%d older events of this boot are no longer kept)', [Tree.EventsLost]));
  Shown := 0;
  for Index := 0 to Tree.EventCount - 1 do
    if EventConcerns(Tree, Tree.Event(Index), NodeId) then
    begin
      Lines.Add(EventLine(Tree.Event(Index)));
      Inc(Shown);
    end;
  if Shown = 0 then
    Lines.Add('(no events)');
end;

procedure WriteDriverList(Tree: TDeviceTree; Lines: TStrings);
var
  Index: Integer;
  Text: string;
  Driver: TDeviceDriverInfo;
begin
  if not Tree.HasDeviceManager then
  begin
    Lines.Add('The kernel has no device manager (/dev/devices): no driver list.');
    Exit;
  end;
  for Index := 0 to High(Tree.Drivers) do
  begin
    Driver := Tree.Drivers[Index];
    Text := Format('%-16s %-6s %3d rules  %2d devices', [Driver.Name, Driver.Bus, Driver.RuleCount,
      Driver.BoundCount]);
    if Driver.Disabled then
      Text := Text + '  disabled (driver.disable=)';
    if Driver.BuiltIn then
      Text := Text + '  built in';
    if Driver.Checked then
      Text := Text + '  checked (driver.check=)';
    Lines.Add(Text);
  end;
  Lines.Add(Format('%d drivers', [Length(Tree.Drivers)]));
end;

end.
