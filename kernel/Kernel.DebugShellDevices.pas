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
  The kernel debug shell's "device" command: a device action
  (docs/architecture/stop-and-start.md) on a node, where no user program
  runs (the arm64 native test's init=/bin/true boots, a board without a
  shell):

    device ACTION NODE    ACTION: restart, unbind, bind, rebind, cycle
                          or check (a dry run of a restart); NODE: the
                          node's id or its location (/pl031@9010000,
                          0000:00:01.0)

  It runs as the administrator's devices tool would (Io.DeviceStopping's
  RunDeviceAction) and says what came of it on one line:

    device restart #12 /pl031@9010000: done, 0 left
    device restart #3 /intc@8000000: refused: ...
}
unit Kernel.DebugShellDevices;

{$mode objfpc}

interface

{ "device ACTION NODE" with Arguments the text after "device". }
procedure RunDeviceCommand(Arguments: PChar);

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.DeviceNodes,
  Io.DeviceStopping,
  Debug.Output;

const
  WordCapacity = 96;

{ The next word of Text (spaces skipped) into Word; the rest. }
function NextWord(Text: PChar; Word: PChar; Capacity: Integer): PChar;
var
  Length: Integer;
begin
  while Text^ = ' ' do
    Inc(Text);
  Length := 0;
  while (Text^ <> #0) and (Text^ <> ' ') do
  begin
    if Length < Capacity - 1 then
    begin
      Word[Length] := Text^;
      Inc(Length);
    end;
    Inc(Text);
  end;
  Word[Length] := #0;
  Result := Text;
end;

function ParseAction(Word: PChar; out Action, Flags: LongWord): Boolean;
begin
  Result := True;
  Flags := 0;
  if TextIsEqual(Word, 'restart') then
    Action := DeviceActionRestart
  else if TextIsEqual(Word, 'unbind') then
    Action := DeviceActionUnbind
  else if TextIsEqual(Word, 'bind') then
    Action := DeviceActionBind
  else if TextIsEqual(Word, 'rebind') then
    Action := DeviceActionRebind
  else if TextIsEqual(Word, 'cycle') then
    Action := DeviceActionCycle
  else if TextIsEqual(Word, 'check') then
  begin
    Action := DeviceActionRestart;
    Flags := DeviceActionDryRun;
  end
  else
    Result := False;
end;

{ The node whose id (a number) or location Word names, nil if none. }
function FindNamedNode(Word: PChar): PDeviceNode;
var
  Index: LongInt;
  Node: PDeviceNode;
  Id: QWord;
  First: Integer;
  Position: Integer;
begin
  First := 0;
  if Word[0] = '#' then
    First := 1;
  Position := First;
  Id := 0;
  while Word[Position] in ['0'..'9'] do
  begin
    Id := Id * 10 + QWord(Ord(Word[Position]) - Ord('0'));
    Inc(Position);
  end;
  if (Position > First) and (Word[Position] = #0) then
    Exit(FindDeviceNode(Id));
  for Index := DeviceNodeCount - 1 downto 0 do
  begin
    Node := DeviceNodeAt(Index);
    if (Node <> nil) and (Node^.State <> DeviceStateRemoved) and TextIsEqual(@Node^.Location[0], Word) then
      Exit(Node);
  end;
  Result := nil;
end;

procedure WriteOutcome(Command: PChar; Node: PDeviceNode; constref Action: TAbiDeviceAction; Status: LongInt);
begin
  DebugBeginMessage;
  DebugWrite('device ');
  DebugWrite(Command);
  DebugWrite(' #');
  DebugWriteDecimal(Node^.Id);
  DebugWrite(' ');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': ');
  if Status <> ErrorNone then
  begin
    DebugWrite('error ');
    DebugWriteDecimal(QWord(-Int64(Status)));
  end
  else if Action.Severity = DeviceImpactRefused then
    DebugWrite('refused')
  else if Action.Done <> 0 then
  begin
    DebugWrite('done, ');
    DebugWriteDecimal(Action.Leaks);
    DebugWrite(' left');
  end
  else if (Action.Flags and DeviceActionDryRun) <> 0 then
    DebugWrite('would stop ')
  else
    DebugWrite('not done');
  if (Action.Flags and DeviceActionDryRun) <> 0 then
  begin
    if Action.Severity = DeviceImpactRefused then
      DebugWrite(', ');
    DebugWriteDecimal(Action.AffectedCount);
    DebugWrite(' nodes');
  end;
  if Action.Reason[0] <> #0 then
  begin
    DebugWrite(': ');
    DebugWrite(@Action.Reason[0]);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure RunDeviceCommand(Arguments: PChar);
var
  Command: array[0..WordCapacity - 1] of Char;
  Name: array[0..WordCapacity - 1] of Char;
  Kind: LongWord;
  Flags: LongWord;
  Node: PDeviceNode;
  Action: PAbiDeviceAction;
  Previous: TLedgerOwner;
  Status: LongInt;
begin
  Arguments := NextWord(Arguments, @Command[0], SizeOf(Command));
  NextWord(Arguments, @Name[0], SizeOf(Name));
  if (Name[0] = #0) or not ParseAction(@Command[0], Kind, Flags) then
  begin
    DebugWriteLine('device: say restart, unbind, bind, rebind, cycle or check, then a node (its id or location)');
    Exit;
  end;
  Node := FindNamedNode(@Name[0]);
  if Node = nil then
  begin
    DebugWriteLine('device: no node of that id or location');
    Exit;
  end;
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Action := PAbiDeviceAction(AllocateZeroedKernelMemory(SizeOf(TAbiDeviceAction)));
  LeaveLedgerOwner(Previous);
  if Action = nil then
  begin
    DebugWriteLine('device: no memory');
    Exit;
  end;
  Action^.NodeId := Node^.Id;
  Action^.Action := Kind;
  Action^.Flags := Flags;
  Action^.Count := 1;
  Status := RunDeviceAction(Action^, True);
  WriteOutcome(@Command[0], Node, Action^, Status);
  FreeKernelMemory(Action);
end;

end.
