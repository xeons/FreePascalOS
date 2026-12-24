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
  DMA remapping's self test (iommutest, make iommu-qemu-test), on
  QEMU's "edu" teaching device (1234:11e8: a 4 KiB buffer at 0x40000 of
  its own and a DMA engine moving up to that between it and memory;
  addresses above its 28-bit mask are cut).

  1. Good DMA: a pattern to the device and back into another buffer,
     through their device addresses.
  2. Bad DMA: the device told to write a page it was never given (a
     canary page's physical address, which is not a device address of
     its domain): the canary must stay as it was, and the fault must
     be reported for the device with that address; the handler fences
     the device.
  3. Fenced: a write into its own buffer must not arrive (and faults).
  4. Unfenced again, a good write arrives.
  5. Invalidation cost: map and unmap a page 2000 times strict and
     lazy, the time each takes logged.

  The result is one line: "iommu self test: passed" or "... FAILED:
  why".

  Stopping (restart, rebind, unbind) waits for the test's thread; what
  the test took (its DMA buffers, the canary page, the fault handler,
  a fence left by a failure) is let go when it ends, and the removal
  unmaps the registers, so a start runs the test again.
}
unit Iommu.EduSelfTest;

{$mode objfpc}

interface

{ The test as the driver of the edu device (1234:11e8): with the option
  iommutest and DMA remapping running it starts the test on its own
  thread, else it declines. }
procedure RegisterIommuSelfTestDriver;
{ With iommutest and no edu device started: the test's FAILED line. }
procedure ReportIommuSelfTestNotStarted;

implementation

uses
  Runtime.Memory,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.DeviceMapping,
  Kernel.Options,
  Kernel.Clock,
  Kernel.Scheduler,
  Kernel.Events,
  Kernel.Threads,
  Kernel.LedgerOwners,
  Processes.Thread,
  Io.Pci,
  Io.Dma,
  Io.DmaRemapping,
  Io.PlatformDevices,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Debug.Output;

const
  OptionIommuTest = 'iommutest';
  EduVendor = $1234;
  EduDevice = $11E8;
  RegisterIdentification = $00;
  RegisterSource = $80;
  RegisterDestination = $88;
  RegisterCount = $90;
  RegisterCommand = $98;
  CommandStart = 1;
  CommandToMemory = 2;
  EduBufferAddress = $40000;
  EduMask = QWord(1) shl 28;
  TestBytes = 4096;
  MeasureRounds = 2000;

var
  Registers: PByte;
  RegistersBytes: QWord;
  Pci: PPciDevice;
  { What the test took, let go when it ends (well or not). }
  Source: TDmaBuffer;
  Target: TDmaBuffer;
  CanaryPhysical: QWord;
  TestEnded: TEvent;
  Dma: TDmaAttributes;
  FaultSeen: Boolean = False;
  FaultAddress: QWord = 0;

function Read64(Offset: LongWord): QWord;
begin
  Result := PQWord(Registers + Offset)^;
end;

procedure Write64(Offset: LongWord; Value: QWord);
begin
  PQWord(Registers + Offset)^ := Value;
end;

{ One transfer; False if the engine did not finish in a second. }
function Transfer(Source, Destination: QWord; ToMemory: Boolean): Boolean;
var
  Waited: Integer;
  Command: QWord;
begin
  Write64(RegisterSource, Source);
  Write64(RegisterDestination, Destination);
  Write64(RegisterCount, TestBytes);
  Command := CommandStart;
  if ToMemory then
    Command := Command or CommandToMemory;
  Write64(RegisterCommand, Command);
  Waited := 0;
  while ((Read64(RegisterCommand) and CommandStart) <> 0) and (Waited < 100) do
  begin
    SleepMilliseconds(10);
    Inc(Waited);
  end;
  Result := (Read64(RegisterCommand) and CommandStart) = 0;
end;

procedure Fill(Address: PByte; Seed: Byte);
var
  Index: Integer;
begin
  for Index := 0 to TestBytes - 1 do
    Address[Index] := Byte(Index * 7 + Seed);
end;

function Matches(Address: PByte; Seed: Byte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to TestBytes - 1 do
    if Address[Index] <> Byte(Index * 7 + Seed) then
      Exit(False);
  Result := True;
end;

procedure OnFault(Device: PDmaRemapDevice; Address: QWord; IsWrite: Boolean; Context: Pointer);
begin
  FaultAddress := Address;
  FaultSeen := True;
  FenceDmaDevice(Device^.Pci, 'the self test''s fault handler');
end;

function WaitForFault: Boolean;
var
  Waited: Integer;
begin
  Waited := 0;
  while not FaultSeen and (Waited < 100) do
  begin
    SleepMilliseconds(20);
    Inc(Waited);
  end;
  Result := FaultSeen;
end;

procedure WriteResult(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iommu');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure Report(Passed: Boolean; Why: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iommu');
  if Passed then
    DebugWriteLine('self test: passed')
  else
  begin
    DebugWrite('self test: FAILED: ');
    DebugWriteLine(Why);
  end;
  DebugEndMessage;
end;

procedure Measure(Lazy: Boolean; Page: QWord);
var
  Device: PDmaRemapDevice;
  Start: QWord;
  Round: Integer;
  Address: QWord;
  Failed: Integer;
  Elapsed: QWord;
begin
  Device := PDmaRemapDevice(Dma.Remapping);
  SetDmaRemappingFlushLazy(Lazy);
  Failed := 0;
  Start := ClockNanoseconds;
  for Round := 1 to MeasureRounds do
    if MapDmaPages(Device, Page, PageSize, DmaBidirectional, 0, 0, EduMask, Address) then
      UnmapDmaPages(Device, Address, PageSize)
    else
      Inc(Failed);
  Elapsed := ClockNanoseconds - Start;
  DebugBeginMessage;
  DebugWriteTag('iommu');
  DebugWrite('map and unmap of a page, ');
  if Lazy then
    DebugWrite('lazy')
  else
    DebugWrite('strict');
  DebugWrite(' invalidation: ');
  DebugWriteDecimal(Elapsed div MeasureRounds);
  DebugWrite(' ns each (');
  DebugWriteDecimal(MeasureRounds);
  DebugWrite(' rounds, ');
  DebugWriteDecimal(Failed);
  DebugWriteLine(' failed)');
  DebugEndMessage;
end;

procedure RunTestSteps;
var
  Index: Integer;
  Bar: TPciBar;
  Canary: PByte;
  WasLazy: Boolean;
begin
  if not PciReadBar(Pci, 0, Bar) then
  begin
    Report(False, 'no BAR 0');
    Exit;
  end;
  Registers := PByte(MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes));
  RegistersBytes := Bar.SizeInBytes;
  if (Registers = nil) or ((PLongWord(Registers + RegisterIdentification)^ and $FF) <> $ED) then
  begin
    Report(False, 'edu registers not there');
    Exit;
  end;
  GetPciDmaAttributes(Pci, Dma);
  LimitDmaBusAddresses(Dma, EduMask);
  if not DmaIsTranslated(Dma) then
  begin
    Report(False, 'the edu device is not in a translated domain');
    Exit;
  end;
  PciEnableDevice(Pci, True);
  SetDmaFaultHandler(Pci, @OnFault, nil);
  if not AllocateDmaBuffer(Dma, TestBytes, DmaShared, Source) or
     not AllocateDmaBuffer(Dma, TestBytes, DmaShared, Target) then
  begin
    Report(False, 'no DMA buffers');
    Exit;
  end;

  { 1. A round trip. }
  Fill(Source.Address, 11);
  ZeroMemory(Target.Address, TestBytes);
  if not Transfer(Source.DeviceAddress, EduBufferAddress, False) or
     not Transfer(EduBufferAddress, Target.DeviceAddress, True) then
  begin
    Report(False, 'the DMA engine did not finish');
    Exit;
  end;
  if not Matches(Target.Address, 11) then
  begin
    Report(False, 'the good DMA did not arrive');
    Exit;
  end;
  DebugBeginMessage;
  DebugWriteTag('iommu');
  DebugWrite('self test: good DMA through device addresses 0x');
  DebugWriteHex(Source.DeviceAddress, 1);
  DebugWrite(' and 0x');
  DebugWriteHex(Target.DeviceAddress, 1);
  DebugWrite(' (physical 0x');
  DebugWriteHex(Source.Physical, 1);
  DebugWriteLine(') arrived');
  DebugEndMessage;

  { 2. A page it was never given, below its mask. }
  CanaryPhysical := AllocateZeroedPhysicalPageBelow(EduMask, PageUsageGeneral);
  if CanaryPhysical = 0 then
  begin
    Report(False, 'no canary page');
    Exit;
  end;
  Canary := PByte(PhysicalToVirtual(CanaryPhysical));
  Fill(Canary, 99);
  FaultSeen := False;
  Transfer(EduBufferAddress, CanaryPhysical, True);
  if not Matches(Canary, 99) then
  begin
    Report(False, 'the bad DMA reached memory');
    Exit;
  end;
  if not WaitForFault then
  begin
    Report(False, 'the bad DMA''s fault was not reported');
    Exit;
  end;
  { QEMU's AMD-Vi (11.1) writes its page fault events without the
    address (always 0); the device id and the type are right, so 0 is
    taken as "not recorded" rather than as another address. }
  if FaultAddress = 0 then
    WriteResult('self test: the IOMMU recorded no address for the fault (QEMU''s AMD-Vi does not)')
  else if (FaultAddress and not QWord($FFF)) <> CanaryPhysical then
  begin
    Report(False, 'the fault was reported at another address');
    Exit;
  end;

  { 3. Fenced: not even its own buffer. }
  Fill(Source.Address, 55);
  ZeroMemory(Target.Address, TestBytes);
  Transfer(Source.DeviceAddress, EduBufferAddress, False);
  Transfer(EduBufferAddress, Target.DeviceAddress, True);
  for Index := 0 to TestBytes - 1 do
    if Target.Address[Index] <> 0 then
    begin
      Report(False, 'a fenced device''s DMA arrived');
      Exit;
    end;

  { 4. Back. }
  SetDmaFaultHandler(Pci, nil, nil);
  UnfenceDmaDevice(Pci);
  Fill(Source.Address, 77);
  if not Transfer(Source.DeviceAddress, EduBufferAddress, False) or
     not Transfer(EduBufferAddress, Target.DeviceAddress, True) or not Matches(Target.Address, 77) then
  begin
    Report(False, 'the device did not work again after the fence');
    Exit;
  end;

  { 5. What invalidation costs. }
  WasLazy := DmaRemappingFlushIsLazy;
  Measure(False, Source.Physical);
  Measure(True, Source.Physical);
  SetDmaRemappingFlushLazy(WasLazy);
  Report(True, nil);
end;

{ The test's thread: the steps, then what they took let go; it ends as
  the kernel's before it says so. }
procedure RunTest(Context: Pointer);
begin
  Source.Address := nil;
  Target.Address := nil;
  CanaryPhysical := 0;
  RunTestSteps;
  if Pci <> nil then
  begin
    SetDmaFaultHandler(Pci, nil, nil);
    UnfenceDmaDevice(Pci);
  end;
  if Source.Address <> nil then
    FreeDmaBuffer(Source);
  if Target.Address <> nil then
    FreeDmaBuffer(Target);
  Source.Address := nil;
  Target.Address := nil;
  if CanaryPhysical <> 0 then
    FreePhysicalPage(CanaryPhysical);
  CanaryPhysical := 0;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(TestEnded);
end;

var
  EduMatches: array[0..1] of TDeviceMatch;
  EduDescription: TDriverDescription;
  TestStarted: Boolean;

function StartEduDevice(Node: PDeviceNode): TDeviceStartStatus;
begin
  if not KernelOptionIsSet(OptionIommuTest) or not DmaRemappingIsActive then
  begin
    SetNodeReason(Node, 'only for the DMA remapping self test (iommutest)');
    Exit(DeviceStartDeclined);
  end;
  if TestStarted then
  begin
    SetNodeReason(Node, 'the self test runs on another edu device');
    Exit(DeviceStartDeclined);
  end;
  Pci := PciOfNode(Node);
  InitializeEvent(TestEnded, EventKindNotification, False);
  if CreateSystemThread(@RunTest, nil, 16, 'IommuSelfTest', False) = nil then
  begin
    SetNodeReason(Node, 'no thread for the self test');
    Exit(DeviceStartFailed);
  end;
  TestStarted := True;
  Result := DeviceStartOk;
end;

const
  TestEndMilliseconds = 30000;

function StopEduDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := WaitForEventWithOptions(TestEnded, TestEndMilliseconds, False) = WaitSignaled;
  if not Result then
    SetNodeReason(Node, 'the self test did not end');
end;

procedure RemoveEduDevice(Node: PDeviceNode);
begin
  if Registers <> nil then
    UnmapDeviceMemory(Registers, RegistersBytes);
  Registers := nil;
  TestStarted := False;
end;

procedure RegisterIommuSelfTestDriver;
begin
  EduMatches[0] := PciDeviceMatch(EduVendor, EduDevice, nil);
  EduMatches[1] := EndOfMatches;
  RegisterPciDriver(EduDescription, 'iommu-self-test', @EduMatches[0], DeviceServiceBuses, @StartEduDevice);
  EduDescription.StopDevice := @StopEduDevice;
  EduDescription.RemoveDevice := @RemoveEduDevice;
end;

procedure ReportIommuSelfTestNotStarted;
begin
  if KernelOptionIsSet(OptionIommuTest) and DmaRemappingIsActive and not TestStarted then
    Report(False, 'no edu device (-device edu)');
end;

end.
