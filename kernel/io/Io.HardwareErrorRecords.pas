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
  The one stream of hardware error records (driver-framework.md,
  "Hardware error records"; docs/architecture/hardware-errors.md).

  Every source - machine checks, PCI Express errors and port
  containment, the firmware's error sources, the previous boot's
  records - hands a finished record to SubmitHardwareErrorRecord, at
  passive level (the sources that hear of errors where nothing may be
  locked go through Io.HardwareErrorPending and the hardware errors
  thread). The record is numbered, counted by source, severity and
  device node, kept in a ring of the newest HardwareErrorRingSize,
  written to the log under the tag "hardware" (rate limited per source
  and device: Io.HardwareErrorRates) and posted to the node's device
  events (DeviceEventHardwareError) so Device Manager hears of it.
}
unit Io.HardwareErrorRecords;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

type
  { Adds a source's part of the summary (machine check banks, ports,
    firmware tables). }
  TSummaryContributor = procedure(var Summary: TAbiHardwareErrorSummary);

procedure InitializeHardwareErrorRecords;

{ Passive level. Fills in Sequence, the times (unless set) and the
  NotLogged flag; returns the sequence number. }
function SubmitHardwareErrorRecord(var Entry: TAbiHardwareErrorRecord): QWord;

{ The first record after AfterSequence (of NodeId, if not 0). }
function FindHardwareErrorRecord(AfterSequence, NodeId: QWord; out Entry: TAbiHardwareErrorRecord): Boolean;
procedure GetHardwareErrorSummary(out Summary: TAbiHardwareErrorSummary);
procedure GetNodeHardwareErrorCounts(var Counts: TAbiHardwareErrorNodeCounts);
function NewestHardwareErrorSequence: QWord;

procedure RegisterSummaryContributor(Contributor: TSummaryContributor);

type
  { Keeps a fatal record where the next boot finds it (the firmware's
    error record store, Io.ErrorRecordStore). Runs on the panic path,
    also from the machine check handler: no lock, no heap. }
  TFatalRecordKeeper = function(constref Entry: TAbiHardwareErrorRecord): Boolean;

procedure SetFatalRecordKeeper(Keeper: TFatalRecordKeeper);
{ False if there is no keeper or it failed. }
function KeepFatalRecord(constref Entry: TAbiHardwareErrorRecord): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Clock,
  Debug.Output,
  Io.DeviceNodes,
  Io.DeviceEvents,
  Io.Pci,
  Io.HardwareErrorPending,
  Io.HardwareErrorRates,
  Io.HardwareErrorText;

const
  MaximumTrackedNodes = 64;
  MaximumContributors = 8;

type
  TNodeErrorCounts = record
    NodeId: QWord;
    Counts: array[0..HardwareErrorSeverityCount - 1] of QWord;
    LastSequence: QWord;
    Window: TWarningWindow;
  end;

var
  Lock: TSpinLock;
  Ring: array[0..HardwareErrorRingSize - 1] of TAbiHardwareErrorRecord;
  RingStart: Integer;
  RingCount: Integer;
  NextSequence: QWord;
  LostCount: QWord;
  NotLoggedCount: QWord;
  PreviousBootCount: LongWord;
  SourceCounts: array[0..HardwareErrorSourceCount - 1] of array[0..HardwareErrorSeverityCount - 1] of QWord;
  Nodes: array[0..MaximumTrackedNodes - 1] of TNodeErrorCounts;
  NodeCount: Integer;
  Limiter: TLogRateLimiter;
  Contributors: array[0..MaximumContributors - 1] of TSummaryContributor;
  ContributorCount: Integer;

procedure InitializeHardwareErrorRecords;
begin
  InitializeSpinLock(Lock);
  RingStart := 0;
  RingCount := 0;
  NextSequence := 1;
  ClearLogRateLimiter(Limiter);
end;

procedure RegisterSummaryContributor(Contributor: TSummaryContributor);
begin
  if ContributorCount < MaximumContributors then
  begin
    Contributors[ContributorCount] := Contributor;
    Inc(ContributorCount);
  end;
end;

function NodeEntryLocked(NodeId: QWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to NodeCount - 1 do
    if Nodes[Index].NodeId = NodeId then
      Exit(Index);
  if NodeCount >= MaximumTrackedNodes then
    Exit(-1);
  Result := NodeCount;
  ZeroMemory(@Nodes[Result], SizeOf(Nodes[Result]));
  Nodes[Result].NodeId := NodeId;
  ClearWarningWindow(Nodes[Result].Window);
  Inc(NodeCount);
end;

{ A key per source and place, for the log's rate limit. }
function RateKeyOf(constref Entry: TAbiHardwareErrorRecord): QWord;
var
  Index: Integer;
begin
  Result := QWord(Entry.Source) shl 56 xor Entry.NodeId;
  Index := 0;
  while (Index < HardwareErrorLocationLength) and (Entry.Location[Index] <> #0) do
  begin
    {$push}{$Q-}{$R-} { a hash: wrapping is meant }
    Result := Result * 31 + Ord(Entry.Location[Index]);
    {$pop}
    Inc(Index);
  end;
end;

procedure WriteRecordLine(constref Entry: TAbiHardwareErrorRecord; LeftOut: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('hardware');
  DebugWrite(SeverityName(Entry.Severity));
  DebugWrite(' ');
  DebugWrite(SourceName(Entry.Source));
  DebugWrite(' error #');
  DebugWriteDecimal(Entry.Sequence);
  if (Entry.Flags and HardwareErrorFlagPreviousBoot) <> 0 then
    DebugWrite(' (previous boot)');
  if Entry.Location[0] <> #0 then
  begin
    DebugWrite(' at ');
    DebugWrite(@Entry.Location[0]);
  end;
  if Entry.NodeId <> 0 then
  begin
    DebugWrite(' (device #');
    DebugWriteDecimal(Entry.NodeId);
    DebugWrite(')');
  end;
  DebugWrite(': ');
  DebugWrite(@Entry.Summary[0]);
  if LeftOut > 0 then
  begin
    DebugWrite(' [');
    DebugWriteDecimal(LeftOut);
    DebugWrite(' like it not logged]');
  end;
  DebugWriteLine('');
  { Uncorrected errors are written in full. }
  if Entry.Severity >= HardwareErrorSeverityRecoverable then
    DebugWrite(@Entry.Details[0]);
  DebugEndMessage;
end;

var
  FatalRecordKeeper: TFatalRecordKeeper = nil;

procedure SetFatalRecordKeeper(Keeper: TFatalRecordKeeper);
begin
  FatalRecordKeeper := Keeper;
end;

function KeepFatalRecord(constref Entry: TAbiHardwareErrorRecord): Boolean;
begin
  Result := Assigned(FatalRecordKeeper) and FatalRecordKeeper(Entry);
end;

function NodeOfPciFunction(Segment: Word; Bus, Device, FunctionNumber: Byte): QWord;
var
  PciFunction: PPciDevice;
  Node: PDeviceNode;
begin
  Result := 0;
  PciFunction := FindPciFunction(Segment, Bus, Device, FunctionNumber);
  if PciFunction = nil then
    Exit;
  Node := FindDeviceNodeOfBusDevice(DeviceBusPci, PciFunction);
  if Node <> nil then
    Result := Node^.Id;
end;

function SubmitHardwareErrorRecord(var Entry: TAbiHardwareErrorRecord): QWord;
var
  Previous: TPriorityLevel;
  Slot: Integer;
  NodeIndex: Integer;
  LeftOut: LongWord;
  Logged: Boolean;
  Now: QWord;
begin
  Now := ClockNanoseconds;
  if Entry.TimeNanoseconds = 0 then
    Entry.TimeNanoseconds := Now;
  if (Entry.WallSeconds = 0) and ((Entry.Flags and HardwareErrorFlagPreviousBoot) = 0) then
    Entry.WallSeconds := CurrentWallClockTime;
  if Entry.Source >= HardwareErrorSourceCount then
    Entry.Source := HardwareErrorSourceNone;
  if Entry.Severity >= HardwareErrorSeverityCount then
    Entry.Severity := HardwareErrorSeverityFatal;

  { A PCI function's error counts toward its device. }
  if (Entry.NodeId = 0) and ((Entry.Flags and HardwareErrorFlagPciValid) <> 0) then
    Entry.NodeId := NodeOfPciFunction(Entry.PciSegment, Entry.PciBus, Entry.PciDevice, Entry.PciFunction);

  Previous := AcquireSpinLock(Lock);
  Entry.Sequence := NextSequence;
  Inc(NextSequence);
  Inc(SourceCounts[Entry.Source][Entry.Severity]);
  if (Entry.Flags and HardwareErrorFlagPreviousBoot) <> 0 then
    Inc(PreviousBootCount);
  if Entry.NodeId <> 0 then
  begin
    NodeIndex := NodeEntryLocked(Entry.NodeId);
    if NodeIndex >= 0 then
    begin
      Inc(Nodes[NodeIndex].Counts[Entry.Severity]);
      Nodes[NodeIndex].LastSequence := Entry.Sequence;
      if Entry.Severity = HardwareErrorSeverityCorrected then
        NoteCorrectedError(Nodes[NodeIndex].Window, Now);
    end;
  end;
  { Fatal and previous-boot records are always written. }
  Logged := (Entry.Severity = HardwareErrorSeverityFatal) or ((Entry.Flags and HardwareErrorFlagPreviousBoot) <> 0) or
    PassLogRate(Limiter, RateKeyOf(Entry), Now, LeftOut);
  if (Entry.Severity = HardwareErrorSeverityFatal) or ((Entry.Flags and HardwareErrorFlagPreviousBoot) <> 0) then
    LeftOut := 0;
  if not Logged then
  begin
    Entry.Flags := Entry.Flags or HardwareErrorFlagNotLogged;
    Inc(NotLoggedCount);
  end;
  if RingCount < HardwareErrorRingSize then
  begin
    Slot := (RingStart + RingCount) mod HardwareErrorRingSize;
    Inc(RingCount);
  end
  else
  begin
    Slot := RingStart;
    RingStart := (RingStart + 1) mod HardwareErrorRingSize;
    Inc(LostCount);
  end;
  Ring[Slot] := Entry;
  ReleaseSpinLock(Lock, Previous);

  Result := Entry.Sequence;
  if Logged then
    WriteRecordLine(Entry, LeftOut);
  if Entry.NodeId <> 0 then
    PostDeviceEvent(FindDeviceNode(Entry.NodeId), DeviceEventHardwareError, nil, @Entry.Summary[0]);
end;

function FindHardwareErrorRecord(AfterSequence, NodeId: QWord; out Entry: TAbiHardwareErrorRecord): Boolean;
var
  Previous: TPriorityLevel;
  Index: Integer;
  Slot: Integer;
begin
  Result := False;
  Previous := AcquireSpinLock(Lock);
  for Index := 0 to RingCount - 1 do
  begin
    Slot := (RingStart + Index) mod HardwareErrorRingSize;
    if (Ring[Slot].Sequence > AfterSequence) and ((NodeId = 0) or (Ring[Slot].NodeId = NodeId)) then
    begin
      Entry := Ring[Slot];
      Result := True;
      Break;
    end;
  end;
  ReleaseSpinLock(Lock, Previous);
  if not Result then
    ZeroMemory(@Entry, SizeOf(Entry));
end;

procedure GetHardwareErrorSummary(out Summary: TAbiHardwareErrorSummary);
var
  Previous: TPriorityLevel;
  Index: Integer;
begin
  ZeroMemory(@Summary, SizeOf(Summary));
  Summary.Version := HardwareErrorsAbiVersion;
  Previous := AcquireSpinLock(Lock);
  Summary.NewestSequence := NextSequence - 1;
  if RingCount > 0 then
    Summary.OldestSequence := Ring[RingStart].Sequence;
  Summary.Lost := LostCount;
  Summary.NotLogged := NotLoggedCount;
  CopyMemory(@Summary.Counts, @SourceCounts, SizeOf(Summary.Counts));
  Summary.PreviousBootCount := PreviousBootCount;
  ReleaseSpinLock(Lock, Previous);
  Summary.Dropped := PendingHardwareErrorsDropped;
  for Index := 0 to ContributorCount - 1 do
    Contributors[Index](Summary);
end;

procedure GetNodeHardwareErrorCounts(var Counts: TAbiHardwareErrorNodeCounts);
var
  Previous: TPriorityLevel;
  Index: Integer;
  NodeId: QWord;
  Now: QWord;
begin
  NodeId := Counts.NodeId;
  ZeroMemory(@Counts, SizeOf(Counts));
  Counts.NodeId := NodeId;
  Now := ClockNanoseconds;
  Previous := AcquireSpinLock(Lock);
  for Index := 0 to NodeCount - 1 do
    if Nodes[Index].NodeId = NodeId then
    begin
      CopyMemory(@Counts.Counts, @Nodes[Index].Counts, SizeOf(Counts.Counts));
      Counts.LastSequence := Nodes[Index].LastSequence;
      if WarningRatePassed(Nodes[Index].Window, Now) then
        Counts.Warning := 1;
      Break;
    end;
  ReleaseSpinLock(Lock, Previous);
end;

function NewestHardwareErrorSequence: QWord;
var
  Previous: TPriorityLevel;
begin
  Previous := AcquireSpinLock(Lock);
  Result := NextSequence - 1;
  ReleaseSpinLock(Lock, Previous);
end;

end.
