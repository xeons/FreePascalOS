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
  Intel High Definition Audio controllers (PCI class 04h, subclass 03h).

  The controller is the bus of its codecs, as in Linux (the hda bus,
  sound/hda/core): it is reset, and each codec that announced itself
  (the state change bits) becomes a sub-node of the controller's node,
  codec0 to codec14, with the codec's identity (hd-audio.codec, vendor,
  revision and subsystem ids: Drivers.HdAudio.CodecIds). The codec
  drivers bind to those (Drivers.HdAudio.CodecDriver: the analog codecs,
  Realtek with its machines' fix-ups; Drivers.HdAudio.HdmiCodec: the
  GPUs' HDMI and DisplayPort audio), and reach the controller through
  the codec's THdAudioBus (Drivers.HdAudio.Bus): verbs through the
  immediate command interface, and the controller's streams (input
  streams first among the descriptors, then output streams), each
  opened for one output or input. A period done raises the stream's
  interrupt (by MSI; without it a timer asks where the stream is) and
  the codec driver's routine is called as a deferred call.

  Stopping the controller stops its codecs' drivers first (they are its
  children); their nodes are detached and come back, the same nodes,
  when the controller starts again (Io.SubFunctions).
}
unit Drivers.HdAudio;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of HD Audio controllers (class 04:03), and its codec
  drivers. }
procedure RegisterHdAudioDriver;

implementation

uses
  Drivers.SoundMachineNodes,
  Abi.SystemCalls,
  Io.PowerManagement,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Arch.TrapFrame,
  Kernel.Arch.Cpu,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Kernel.Clock,
  Kernel.Mutex,
  Io.TextBuffers,
  Io.Pci,
  Io.Dma,
  Io.NodeDma,
  Io.PciMessageInterrupts,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Drivers.HdAudio.Registers,
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.CodecIds,
  Drivers.HdAudio.Streams,
  Drivers.HdAudio.Bus,
  Drivers.HdAudio.CodecDriver,
  Drivers.HdAudio.HdmiCodec,
  Drivers.HdAudio.CodecDump,
  Drivers.HdAudio.CodecReport,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus;

const
  PciClassMultimedia = $04;
  PciSubclassAudio = $03;

  GlobalControlReset = 1;
  InterruptGlobalEnable = LongWord(1) shl 31;
  PollIntervalMilliseconds = 10;
  { GCAP bit 0: the controller puts out 64-bit addresses. }
  CapabilityAddresses64Bit = 1;
  FourGibibytes = QWord($100000000);
  { The registers up to the last stream descriptor GCAP can describe
    (15 input and 15 output streams at most: 80h + 30 descriptors of
    20h). }
  MinimumRegisterBytes = $280;
  MaximumStreams = 30;
  MaximumCodecs = MaximumCodecAddress + 1;

type
  PHdAudioController = ^THdAudioController;

  { One of the controller's streams, and who uses it. }
  PStreamSlot = ^TStreamSlot;
  TStreamSlot = record
    Controller: PHdAudioController;
    InUse: Boolean;
    IsInput: Boolean;
    IsRunning: Boolean;
    Stream: THdAudioStream;
    Elapsed: THdAudioStreamElapsed;
    Context: Pointer;
    PeriodCall: TDeferredCall;
    PollTimer: TTimer;
  end;

  THdAudioController = record
    Node: PDeviceNode;
    Pci: PPciDevice;
    Registers: PByte;
    RegistersBytes: QWord;
    Dma: TDmaAttributes;
    UsesInterrupts: Boolean;
    { Serializes the immediate command interface. }
    CommandLock: TMutex;
    { Opening and closing streams. }
    StreamLock: TMutex;
    InputStreams: LongWord;
    OutputStreams: LongWord;
    InterruptEnables: LongWord;
    CodecMask: Word;
    Slots: array[0..MaximumStreams - 1] of TStreamSlot;
    Buses: array[0..MaximumCodecs - 1] of THdAudioBus;
  end;

{ --- Verbs ------------------------------------------------------------------ }

function ControllerCommand(Context: Pointer; Command: LongWord; out Response: LongWord): Boolean;
var
  Controller: PHdAudioController;
begin
  Controller := PHdAudioController(Context);
  AcquireMutex(Controller^.CommandLock);
  Result := SendImmediateCommand(Controller^.Registers, Command, Response);
  ReleaseMutex(Controller^.CommandLock);
end;

{ A Realtek coefficient read for the codec dump: the vendor widget's
  index read, set, the coefficient read and the index put back, under
  one hold of the command lock so no driver's coefficient access comes
  between them. }
function ControllerReadCoefficient(Context: Pointer; Address, Node, Index: LongWord; out Value: LongWord): Boolean;
var
  Controller: PHdAudioController;
  Base: LongWord;
  Saved: LongWord;
  Ignored: LongWord;
begin
  Controller := PHdAudioController(Context);
  Base := (Address shl 28) or ((Node and $FF) shl 20);
  Value := 0;
  Saved := 0;
  AcquireMutex(Controller^.CommandLock);
  Result := SendImmediateCommand(Controller^.Registers, Base or (ShortVerbGetCoefficientIndex shl 16), Saved);
  if Result then
  begin
    Result := SendImmediateCommand(Controller^.Registers,
        Base or (ShortVerbSetCoefficientIndex shl 16) or (Index and $FFFF), Ignored) and
      SendImmediateCommand(Controller^.Registers, Base or (ShortVerbGetCoefficient shl 16), Value);
    SendImmediateCommand(Controller^.Registers, Base or (ShortVerbSetCoefficientIndex shl 16) or (Saved and $FFFF),
      Ignored);
  end;
  ReleaseMutex(Controller^.CommandLock);
end;

procedure DumpControllerCodec(Controller: Pointer; Address: LongWord; var Sink: THdAudioDumpSink);
begin
  if Address >= MaximumCodecs then
    Exit;
  DumpCodec(PHdAudioController(Controller)^.Buses[Address].Access, @ControllerReadCoefficient, Controller, Sink);
end;

{ --- Periods done ------------------------------------------------------------ }

{ Deferred call: after the stream's interrupt, or the poll timer. }
procedure StreamPeriodsElapsed(Context: Pointer);
var
  Slot: PStreamSlot;
begin
  Slot := PStreamSlot(Context);
  if not Slot^.InUse then
    Exit;
  if Assigned(Slot^.Elapsed) then
    Slot^.Elapsed(Slot^.Context);
  if not Slot^.Controller^.UsesInterrupts and Slot^.IsRunning then
    SetTimer(Slot^.PollTimer, PollIntervalMilliseconds, Slot^.PeriodCall);
end;

procedure HandleHdAudioInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Controller: PHdAudioController;
  Status: LongWord;
  Index: LongInt;
begin
  Controller := PHdAudioController(Context);
  Status := Read32(Controller^.Registers, RegisterInterruptStatus);
  for Index := 0 to MaximumStreams - 1 do
    if ((Status and (LongWord(1) shl Index)) <> 0) and Controller^.Slots[Index].InUse then
    begin
      AcknowledgeStream(Controller^.Slots[Index].Stream);
      QueueDeferredCall(Controller^.Slots[Index].PeriodCall);
    end;
end;

procedure WriteInterruptEnables(Controller: PHdAudioController);
begin
  if Controller^.UsesInterrupts then
    Write32(Controller^.Registers, RegisterInterruptControl, InterruptGlobalEnable or Controller^.InterruptEnables)
  else
    Write32(Controller^.Registers, RegisterInterruptControl, 0);
end;

{ --- Streams for the codec drivers ------------------------------------------ }

function SlotTag(Controller: PHdAudioController; Index: LongWord): LongWord;
begin
  { Stream numbers count per direction, from 1. }
  if Index < Controller^.InputStreams then
    Result := Index + 1
  else
    Result := Index - Controller^.InputStreams + 1;
end;

function OpenControllerStream(Context: Pointer; IsInput: Boolean; const Pages: array of QWord;
  Elapsed: THdAudioStreamElapsed; ElapsedContext: Pointer): PHdAudioStreamHandle;
var
  Controller: PHdAudioController;
  First: LongWord;
  Count: LongWord;
  Step: LongWord;
  Slot: PStreamSlot;
begin
  Result := nil;
  Controller := PHdAudioController(Context);
  if IsInput then
  begin
    First := 0;
    Count := Controller^.InputStreams;
  end
  else
  begin
    First := Controller^.InputStreams;
    Count := Controller^.OutputStreams;
  end;
  AcquireMutex(Controller^.StreamLock);
  for Step := 1 to Count do
  begin
    Slot := @Controller^.Slots[First + Step - 1];
    if Slot^.InUse then
      Continue;
    if not PrepareStream(Slot^.Stream, Controller^.Registers, First + Step - 1,
      SlotTag(Controller, First + Step - 1), Controller^.Dma, Pages) then
      Break;
    Slot^.IsInput := IsInput;
    Slot^.IsRunning := False;
    Slot^.Elapsed := Elapsed;
    Slot^.Context := ElapsedContext;
    Slot^.InUse := True;
    Controller^.InterruptEnables := Controller^.InterruptEnables or (LongWord(1) shl (First + Step - 1));
    WriteInterruptEnables(Controller);
    Result := Slot;
    Break;
  end;
  ReleaseMutex(Controller^.StreamLock);
end;

procedure QuietSlot(Slot: PStreamSlot);
begin
  Slot^.IsRunning := False;
  if Slot^.Stream.List.Address <> nil then
    HaltStream(Slot^.Stream);
  CancelTimer(Slot^.PollTimer);
  CancelDeferredCall(Slot^.PeriodCall);
end;

procedure CloseControllerStream(Context: Pointer; Stream: PHdAudioStreamHandle);
var
  Controller: PHdAudioController;
  Slot: PStreamSlot;
begin
  Controller := PHdAudioController(Context);
  Slot := PStreamSlot(Stream);
  if Slot = nil then
    Exit;
  AcquireMutex(Controller^.StreamLock);
  Controller^.InterruptEnables := Controller^.InterruptEnables and not (LongWord(1) shl Slot^.Stream.Index);
  WriteInterruptEnables(Controller);
  QuietSlot(Slot);
  Slot^.InUse := False;
  { An interrupt already taken may have queued it again. }
  CancelDeferredCall(Slot^.PeriodCall);
  FreeDmaBuffer(Slot^.Stream.List);
  Slot^.Elapsed := nil;
  Slot^.Context := nil;
  ReleaseMutex(Controller^.StreamLock);
end;

function ControllerStreamTag(Stream: PHdAudioStreamHandle): LongWord;
begin
  Result := PStreamSlot(Stream)^.Stream.Tag;
end;

procedure RunControllerStream(Context: Pointer; Stream: PHdAudioStreamHandle);
var
  Slot: PStreamSlot;
begin
  Slot := PStreamSlot(Stream);
  { A stream whose list could not be made never runs (it would fetch
    descriptors from bus address 0). }
  if (Slot = nil) or (Slot^.Stream.List.Address = nil) then
    Exit;
  Slot^.IsRunning := True;
  RunStream(Slot^.Stream);
  if not Slot^.Controller^.UsesInterrupts then
    SetTimer(Slot^.PollTimer, PollIntervalMilliseconds, Slot^.PeriodCall);
end;

procedure HaltControllerStream(Context: Pointer; Stream: PHdAudioStreamHandle);
var
  Slot: PStreamSlot;
begin
  Slot := PStreamSlot(Stream);
  if Slot = nil then
    Exit;
  Slot^.IsRunning := False;
  { Halting resets it: the next start begins at the start of the ring. }
  HaltStream(Slot^.Stream);
end;

function ControllerStreamPosition(Stream: PHdAudioStreamHandle): LongWord;
begin
  Result := StreamPosition(PStreamSlot(Stream)^.Stream);
end;

{ --- Starting a controller ---------------------------------------------------- }

{ The state change bits: one per codec that announced itself. }
function ResetController(Controller: PHdAudioController): Word;
var
  Deadline: QWord;
begin
  Result := 0;
  Write32(Controller^.Registers, RegisterGlobalControl,
    Read32(Controller^.Registers, RegisterGlobalControl) and not GlobalControlReset);
  Deadline := ClockTickCount + MillisecondsToTicks(100);
  while (Read32(Controller^.Registers, RegisterGlobalControl) and GlobalControlReset) <> 0 do
    if ClockTickCount > Deadline then
      Exit;
  Write32(Controller^.Registers, RegisterGlobalControl, GlobalControlReset);
  Deadline := ClockTickCount + MillisecondsToTicks(100);
  while (Read32(Controller^.Registers, RegisterGlobalControl) and GlobalControlReset) = 0 do
    if ClockTickCount > Deadline then
      Exit;
  { Codecs announce themselves within about a millisecond. }
  Deadline := ClockTickCount + MillisecondsToTicks(20);
  while ClockTickCount < Deadline do
    CpuRelax;
  Result := Read16(Controller^.Registers, RegisterStateChange) and $7FFF;
  { Cleared, for the next reset to say again. }
  Write16(Controller^.Registers, RegisterStateChange, Result);
end;

procedure InitializeBuses(Controller: PHdAudioController);
var
  Index: LongInt;
  Bus: PHdAudioBus;
begin
  for Index := 0 to MaximumStreams - 1 do
  begin
    Controller^.Slots[Index].Controller := Controller;
    InitializeDeferredCall(Controller^.Slots[Index].PeriodCall, @StreamPeriodsElapsed, @Controller^.Slots[Index]);
    InitializeTimer(Controller^.Slots[Index].PollTimer);
  end;
  for Index := 0 to MaximumCodecs - 1 do
  begin
    Bus := @Controller^.Buses[Index];
    Bus^.Access.Context := Controller;
    Bus^.Access.Command := @ControllerCommand;
    Bus^.Access.Address := LongWord(Index);
    Bus^.Dma := @Controller^.Dma;
    Bus^.Controller := Controller;
    Bus^.OpenStream := @OpenControllerStream;
    Bus^.CloseStream := @CloseControllerStream;
    Bus^.StreamTag := @ControllerStreamTag;
    Bus^.RunStream := @RunControllerStream;
    Bus^.HaltStream := @HaltControllerStream;
    Bus^.StreamPosition := @ControllerStreamPosition;
  end;
end;

{ A sub-node for each codec that answers. }
procedure CreateCodecNodes(Controller: PHdAudioController);
var
  Address: LongInt;
  Identity: TSubFunctionIdentity;
  Instance: array[0..15] of Char;
  Name: array[0..DeviceNameTextLength - 1] of Char;
begin
  for Address := 0 to MaximumCodecs - 1 do
  begin
    if (Controller^.CodecMask and (Word(1) shl Address)) = 0 then
      Continue;
    if not ReadCodecIdentity(Controller^.Buses[Address].Access, Identity) then
      Continue;
    Instance[0] := #0;
    AppendText(@Instance[0], SizeOf(Instance), 'codec');
    AppendDecimalText(@Instance[0], SizeOf(Instance), Address);
    FormatCodecName(Identity, @Name[0], SizeOf(Name));
    CreateSubFunctionNode(Controller^.Node, @Instance[0], Identity, @Name[0], @Controller^.Buses[Address]);
  end;
end;

procedure DescribeController(Controller: PHdAudioController);
begin
  DebugBeginMessage;
  DebugWriteTag('audio');
  DebugWrite('HD Audio ');
  DebugWriteHex(Controller^.Pci^.VendorId, 4);
  DebugWrite(':');
  DebugWriteHex(Controller^.Pci^.DeviceId, 4);
  DebugWrite(', codecs at ');
  DebugWriteHex(Controller^.CodecMask, 4);
  DebugWrite(', ');
  DebugWriteDecimal(Controller^.InputStreams);
  DebugWrite(' input and ');
  DebugWriteDecimal(Controller^.OutputStreams);
  DebugWrite(' output streams');
  if Controller^.UsesInterrupts then
    DebugWriteLine(', interrupts by MSI')
  else
    DebugWriteLine(', polled');
  DebugEndMessage;
end;

{ --- Suspend to RAM ------------------------------------------------------------ }

{ Waking reset the controller and the codecs (the framework stopped the
  streams before): the controller is reset again, the open streams
  given their lists again and the interrupts enabled. The codec drivers'
  own handlers (registered after this one) set their codecs up again. }
procedure ResumeController(Context: Pointer);
var
  Controller: PHdAudioController;
  Index: LongInt;
begin
  Controller := PHdAudioController(Context);
  ResetController(Controller);
  for Index := 0 to MaximumStreams - 1 do
    if Controller^.Slots[Index].InUse then
      ResetStream(Controller^.Slots[Index].Stream);
  WriteInterruptEnables(Controller);
end;

function StartController(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Controller: PHdAudioController;
  Bar: TPciBar;
  Capabilities: Word;
begin
  Result := False;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
    Exit;
  Controller := PHdAudioController(AllocateZeroedKernelMemory(SizeOf(THdAudioController)));
  if Controller = nil then
    Exit;
  Node^.DriverContext := Controller;
  Controller^.Node := Node;
  Controller^.Pci := Pci;
  InitializeMutex(Controller^.CommandLock);
  InitializeMutex(Controller^.StreamLock);
  InitializeBuses(Controller);
  GetPciFunctionDmaAttributes(Pci, Controller^.Dma);
  PciEnableDevice(Pci, True);
  Controller^.Registers := PByte(MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes));
  Controller^.RegistersBytes := Bar.SizeInBytes;
  if (Controller^.Registers = nil) or (Bar.SizeInBytes < MinimumRegisterBytes) then
    Exit;
  Capabilities := Read16(Controller^.Registers, RegisterCapabilities);
  { Without "64-bit addresses supported" the streams and lists stay below
    4 GiB of bus addresses. }
  if (Capabilities and CapabilityAddresses64Bit) = 0 then
    LimitDmaBusAddresses(Controller^.Dma, FourGibibytes);
  Controller^.InputStreams := (Capabilities shr 8) and $F;
  Controller^.OutputStreams := (Capabilities shr 12) and $F;
  Controller^.CodecMask := ResetController(Controller);
  if Controller^.CodecMask = 0 then
    Exit;
  Controller^.UsesInterrupts := ConnectPciMessageInterrupt(Pci, @HandleHdAudioInterrupt, Controller);
  WriteInterruptEnables(Controller);
  RegisterPowerHandler('HD Audio', PowerStageDevices, nil, @ResumeController, Controller);
  DescribeController(Controller);
  CreateCodecNodes(Controller);
  AddReportedController(Controller, Pci^.Segment, Pci^.Bus, Pci^.Device, Pci^.FunctionNumber, Controller^.CodecMask,
    @DumpControllerCodec);
  Result := True;
end;

var
  HdAudioMatches: array[0..1] of TDeviceMatch;
  HdAudioDescription: TDriverDescription;

{ --- Stop and removal (docs/architecture/stop-and-start.md) ----------------- }

{ The codecs' drivers stopped before (their nodes are the controller's
  children): every stream is closed. Any left is halted, the interrupt
  disconnected and the controller put in reset. }
function StopHdAudioController(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Controller: PHdAudioController;
  Index: LongInt;
begin
  Controller := PHdAudioController(Node^.DriverContext);
  { A codec dump of the hardware report ends first. }
  RemoveReportedController(Controller);
  Controller^.InterruptEnables := 0;
  if Controller^.Registers <> nil then
    Write32(Controller^.Registers, RegisterInterruptControl, 0);
  if Controller^.UsesInterrupts then
    DisconnectPciMessageInterrupt(Controller^.Pci, @HandleHdAudioInterrupt, Controller);
  Controller^.UsesInterrupts := False;
  for Index := 0 to MaximumStreams - 1 do
  begin
    if Controller^.Slots[Index].InUse then
      QuietSlot(@Controller^.Slots[Index]);
    CancelTimer(Controller^.Slots[Index].PollTimer);
    CancelDeferredCall(Controller^.Slots[Index].PeriodCall);
  end;
  if Controller^.Registers <> nil then
    Write32(Controller^.Registers, RegisterGlobalControl,
      Read32(Controller^.Registers, RegisterGlobalControl) and not GlobalControlReset);
  Result := True;
end;

procedure RemoveHdAudioController(Node: PDeviceNode);
var
  Controller: PHdAudioController;
  Index: LongInt;
begin
  Controller := PHdAudioController(Node^.DriverContext);
  if Controller = nil then
    Exit;
  RemoveReportedController(Controller);
  for Index := 0 to MaximumStreams - 1 do
    FreeDmaBuffer(Controller^.Slots[Index].Stream.List);
  if Controller^.Registers <> nil then
    UnmapDeviceMemory(Controller^.Registers, Controller^.RegistersBytes);
  FreeKernelMemory(Controller);
  Node^.DriverContext := nil;
end;

function StartHdAudioController(Node: PDeviceNode): TDeviceStartStatus;
begin
  if StartController(Node, PciOfNode(Node)) then
  begin
    { An Intel DSP's I2S machine, if its table finds one. }
    RegisterSoundMachine(Node, PciOfNode(Node));
    Exit(DeviceStartOk);
  end;
  { What it took goes (the ledger finds nothing of the node's). }
  if Node^.DriverContext <> nil then
  begin
    StopHdAudioController(Node, DeviceStopUnbind);
    RemoveHdAudioController(Node);
  end;
  SetNodeReason(Node, 'not set up, or no codec answered');
  Result := DeviceStartFailed;
end;

procedure RegisterHdAudioDriver;
begin
  InitializeCodecReports;
  HdAudioMatches[0] := PciClassMatch(MatchAny, (LongWord(PciClassMultimedia) shl 16) or
    (LongWord(PciSubclassAudio) shl 8), $FFFF00, nil);
  HdAudioMatches[1] := EndOfMatches;
  RegisterPciDriver(HdAudioDescription, 'hd-audio', @HdAudioMatches[0], DeviceServiceIoSystem, @StartHdAudioController);
  HdAudioDescription.StopDevice := @StopHdAudioController;
  HdAudioDescription.RemoveDevice := @RemoveHdAudioController;
  RegisterHdAudioCodecDrivers;
  RegisterHdmiCodecDriver;
end;

end.
