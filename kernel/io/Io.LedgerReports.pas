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
  The resource ledger's reports (docs/architecture/resource-ledger.md):
  the check after a node's removal and the checking mode's failed
  checks, written to the log by the ledger's thread and posted as the
  node's events.

    [ledger] 1-2:1.0 (hid): left after its removal: 1 memory block (40 bytes), 1 input
    [ledger]   input usbkbd1 taken at Drivers.UsbKeyboard.CreateUsbKeyboard+0x9C <- ...
    [ledger] 1-2:1.0 (hid): nothing left after its removal
    [ledger] 1-3:1.0 (usb-storage): CHECK FAILED: dma-buffer 0x7f000 given back by 1-2:1.0, which does not hold it
}
unit Io.LedgerReports;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.ResourceLedger;

{ The check after Owner's removal: logs what is left and posts it;
  how many things were left. What says after what ("its removal", "its
  driver's removal"). }
function CheckRemovedOwner(Owner: LongWord; What: PChar = nil): LongWord;
{ Logs a failed check and posts it; panics if Panic. }
procedure ReportLedgerViolation(constref Violation: TLedgerViolation; Panic: Boolean);
{ "Unit.Routine+0x1C" for Address into Text (an address in hex when
  it is no kernel code). }
procedure DescribeCodeAddress(Address: QWord; Text: PChar; Capacity: PtrUInt);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.LedgerOwners,
  Kernel.Panic,
  Io.TextBuffers,
  Io.DeviceNodes,
  Io.DeviceEvents,
  Io.LedgerTable,
  Io.LedgerScans,
  Debug.KernelSymbols,
  Debug.Output;

const
  EntryBatch = 8;
  MaximumListedEntries = 24;
  { How long the check waits for the owner's threads to return from
    their routines (a thread that signalled its driver ends in far
    less; one still working after this is a leak). }
  ThreadEndWaitMilliseconds = 1000;

procedure DescribeCodeAddress(Address: QWord; Text: PChar; Capacity: PtrUInt);
var
  UnitName: PChar;
  RoutineName: PChar;
  Offset: QWord;
begin
  if Capacity = 0 then
    Exit;
  Text[0] := #0;
  if (Address <> 0) and FindKernelSymbol(Address, UnitName, RoutineName, Offset) then
  begin
    if UnitName <> nil then
    begin
      AppendText(Text, Capacity, UnitName);
      AppendText(Text, Capacity, '.');
    end;
    AppendText(Text, Capacity, RoutineName);
    AppendText(Text, Capacity, '+0x');
    AppendHexText(Text, Capacity, Offset, 1);
  end
  else
  begin
    AppendText(Text, Capacity, '0x');
    AppendHexText(Text, Capacity, Address, 1);
  end;
end;

procedure WriteOwnerName(Owner: LongWord);
var
  Node: PDeviceNode;
begin
  Node := FindDeviceNode(Owner);
  if Node = nil then
  begin
    DebugWrite('owner ');
    DebugWriteDecimal(Owner);
    Exit;
  end;
  DebugWrite(@Node^.Location[0]);
  if Node^.Location[0] = #0 then
    DebugWrite(@Node^.Name[0]);
  if Node^.Driver <> nil then
  begin
    DebugWrite(' (');
    DebugWrite(Node^.Driver^.Name);
    DebugWrite(')');
  end;
end;

procedure WriteTrace(constref Trace: array of QWord);
var
  Index: Integer;
begin
  for Index := 0 to High(Trace) do
  begin
    if Trace[Index] = 0 then
      Break;
    if Index > 0 then
      DebugWrite(' <- ');
    if KernelSymbolsArePresent and IsKernelCodeAddress(Trace[Index]) then
      DebugWriteKernelSymbol(Trace[Index])
    else
      DebugWriteAddress(Trace[Index]);
  end;
end;

procedure WriteCount(Count: QWord; One, Several: PChar);
begin
  DebugWriteDecimal(Count);
  DebugWrite(' ');
  if Count = 1 then
    DebugWrite(One)
  else
    DebugWrite(Several);
end;

procedure WriteEntry(constref Entry: TLedgerEntry);
begin
  DebugBeginMessage;
  DebugWriteTag('ledger');
  DebugWrite('  ');
  DebugWrite(LedgerKindName(Entry.Kind));
  if Entry.Text[0] <> #0 then
  begin
    DebugWrite(' ');
    DebugWrite(@Entry.Text[0]);
  end;
  if Entry.Size <> 0 then
  begin
    DebugWrite(' (');
    DebugWriteSize(Entry.Size);
    DebugWrite(')');
  end;
  DebugWrite(' taken at ');
  WriteTrace(Entry.Trace);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure WriteRoutineLine(What: PChar; Count: LongInt; Routine: Pointer);
begin
  DebugBeginMessage;
  DebugWriteTag('ledger');
  DebugWrite('  ');
  DebugWriteDecimal(Count);
  DebugWrite(' ');
  DebugWrite(What);
  if Routine <> nil then
  begin
    DebugWrite(', the first running ');
    DebugWriteKernelSymbol(PtrUInt(Routine));
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure WriteScanLines(constref Scan: TLedgerScan);
var
  Index: Integer;
begin
  for Index := 0 to Scan.ThreadCount - 1 do
  begin
    if Index >= MaximumScannedThreads then
      Break;
    DebugBeginMessage;
    DebugWriteTag('ledger');
    DebugWrite('  thread ');
    DebugWrite(@Scan.ThreadNames[Index][0]);
    DebugWrite(' (');
    DebugWriteDecimal(Scan.ThreadIds[Index]);
    DebugWriteLine(') still running');
    DebugEndMessage;
  end;
  if Scan.TimerCount > 0 then
    WriteRoutineLine('timers set', Scan.TimerCount, Scan.FirstTimerRoutine);
  if Scan.DeferredCallCount > 0 then
    WriteRoutineLine('deferred calls queued', Scan.DeferredCallCount, Scan.FirstDeferredRoutine);
  if Scan.VectorCount > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('ledger');
    DebugWrite('  ');
    WriteCount(Scan.VectorCount, 'interrupt vector', 'interrupt vectors');
    DebugWrite(' connected, the first 0x');
    DebugWriteHex(LongWord(Scan.FirstVector), 2);
    DebugWriteLine('');
    DebugEndMessage;
  end;
  if Scan.SharedHandlerCount > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('ledger');
    DebugWrite('  ');
    WriteCount(Scan.SharedHandlerCount, 'handler', 'handlers');
    DebugWrite(' on shared lines, the first on GSI ');
    DebugWriteDecimal(LongWord(Scan.FirstSharedGsi));
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

procedure SayKinds(Text: PChar; Capacity: PtrUInt; constref Totals: TLedgerTotals; constref Scan: TLedgerScan);
var
  Kind: LongInt;
  First: Boolean;

  procedure Item(Count: QWord; Name: PChar);
  begin
    if Count = 0 then
      Exit;
    if not First then
      AppendText(Text, Capacity, ', ');
    First := False;
    AppendDecimalText(Text, Capacity, Count);
    AppendText(Text, Capacity, ' ');
    AppendText(Text, Capacity, Name);
  end;

begin
  Text[0] := #0;
  First := True;
  Item(LongWord(Scan.HeapBlocks), 'memory');
  for Kind := DeviceLedgerDmaBuffer to DeviceLedgerKindCount - 1 do
    Item(LongWord(Totals[Kind].Count), LedgerKindName(LongWord(Kind)));
  Item(LongWord(Scan.ThreadCount), 'thread');
  Item(LongWord(Scan.TimerCount), 'timer');
  Item(LongWord(Scan.DeferredCallCount), 'deferred-call');
  Item(LongWord(Scan.VectorCount + Scan.SharedHandlerCount), 'interrupt');
end;

function CheckRemovedOwner(Owner: LongWord; What: PChar): LongWord;
var
  Node: PDeviceNode;
  Scan: TLedgerScan;
  Totals: TLedgerTotals;
  Entries: array[0..EntryBatch - 1] of TLedgerEntry;
  Count: LongInt;
  Listed: LongInt;
  Index: LongInt;
  More: Boolean;
  Left: LongWord;
  Kind: LongInt;
  TableCount: LongInt;
  Text: array[0..DeviceEventTextLength - 1] of Char;
begin
  Node := FindDeviceNode(Owner);
  { Its threads told to end may be on their way out (signalled their
    driver, not yet returned): they are given a while. }
  AwaitOwnerThreadsEnd(Owner, ThreadEndWaitMilliseconds);
  ScanLedgerOwner(Owner, Scan);
  CopyLedgerTotals(Owner, Totals);
  TableCount := 0;
  for Kind := DeviceLedgerDmaBuffer to DeviceLedgerKindCount - 1 do
    Inc(TableCount, Totals[Kind].Count);
  Left := LongWord(TableCount + ScannedRunningCount(Scan) + Scan.HeapBlocks);
  Result := Left;
  NoteLedgerLeaks(Owner, Left);
  if What = nil then
    What := 'its removal';

  DebugBeginMessage;
  DebugWriteTag('ledger');
  WriteOwnerName(Owner);
  if Left = 0 then
  begin
    DebugWrite(': nothing left after ');
    DebugWrite(What);
    DebugWriteLine('');
    DebugEndMessage;
    Exit;
  end;
  DebugWrite(': left after ');
  DebugWrite(What);
  DebugWrite(': ');
  SayKinds(@Text[0], SizeOf(Text), Totals, Scan);
  DebugWrite(@Text[0]);
  if Scan.HeapBlocks > 0 then
  begin
    DebugWrite(' (memory: ');
    DebugWriteSize(Scan.HeapBytes);
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;

  { The entries, newest first (in checking mode the heap's blocks too). }
  Listed := 0;
  repeat
    Count := CopyLedgerEntries(Owner, Listed, @Entries[0], EntryBatch, More);
    for Index := 0 to Count - 1 do
      WriteEntry(Entries[Index]);
    Inc(Listed, Count);
  until (not More) or (Count = 0) or (Listed >= MaximumListedEntries);
  if More then
  begin
    DebugBeginMessage;
    DebugWriteTag('ledger');
    DebugWriteLine('  and more');
    DebugEndMessage;
  end;
  WriteScanLines(Scan);
  if Node <> nil then
    if Node^.Driver <> nil then
      PostDeviceEvent(Node, DeviceEventLedgerLeak, Node^.Driver^.Name, @Text[0])
    else
      PostDeviceEvent(Node, DeviceEventLedgerLeak, nil, @Text[0]);
end;

procedure ReportLedgerViolation(constref Violation: TLedgerViolation; Panic: Boolean);
var
  Node: PDeviceNode;
  Text: array[0..DeviceEventTextLength - 1] of Char;
begin
  Text[0] := #0;
  case Violation.What of
    LedgerViolationForeign:
      begin
        AppendText(@Text[0], SizeOf(Text), LedgerKindName(Violation.Kind));
        AppendText(@Text[0], SizeOf(Text), ' of another device given back');
      end;
    LedgerViolationUnknown:
      begin
        AppendText(@Text[0], SizeOf(Text), LedgerKindName(Violation.Kind));
        AppendText(@Text[0], SizeOf(Text), ' given back twice or never taken');
      end;
    LedgerViolationAfterRemoval:
      begin
        AppendText(@Text[0], SizeOf(Text), LedgerKindName(Violation.Kind));
        AppendText(@Text[0], SizeOf(Text), ' taken after the removal');
      end;
  else
    begin
      AppendDecimalText(@Text[0], SizeOf(Text), LongWord(Violation.Count));
      AppendText(@Text[0], SizeOf(Text), ' deferred calls or timers after the removal');
    end;
  end;

  DebugBeginMessage;
  DebugWriteTag('ledger');
  WriteOwnerName(Violation.Owner);
  DebugWrite(': CHECK FAILED: ');
  DebugWrite(@Text[0]);
  if Violation.What = LedgerViolationForeign then
  begin
    DebugWrite(' (held by ');
    WriteOwnerName(Violation.Other);
    DebugWrite(')');
  end;
  if Violation.Trace[0] <> 0 then
  begin
    DebugWrite(' at ');
    WriteTrace(Violation.Trace);
  end;
  DebugWriteLine('');
  DebugEndMessage;

  Node := FindDeviceNode(Violation.Owner);
  if Node <> nil then
    if Node^.Driver <> nil then
      PostDeviceEvent(Node, DeviceEventLedgerCheckFailed, Node^.Driver^.Name, @Text[0])
    else
      PostDeviceEvent(Node, DeviceEventLedgerCheckFailed, nil, @Text[0]);
  if Panic then
    KernelPanic('driver.check.panic: a resource ledger check failed');
end;

end.
