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
  Intel High Definition Audio controllers (PCI class 04h, subclass 03h):
  sound output and input.

  The controller is reset, and its codecs are searched for an output
  path and an input path (Drivers.HdAudio.Codecs). The output plays the
  audio framework's ring (Io.AudioOutput) through the first output
  stream; the input, if there is one, captures into its ring
  (Io.AudioInput) through the first input stream
  (Drivers.HdAudio.Streams). Both carry 16-bit stereo at 48 kHz. Each
  period done raises an interrupt (by MSI; without it a timer asks where
  the streams are). The output's volume and the input's gain are their
  converters' amplifiers.
}
unit Drivers.HdAudio;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of HD Audio controllers (class 04:03): started when it has
  a codec with a usable output. }
procedure RegisterHdAudioDriver;

implementation

uses
  Abi.SystemCalls,
  Io.PowerManagement,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Arch.TrapFrame,
  Kernel.Arch.Cpu,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Kernel.Clock,
  Io.Pci,
  Io.Dma,
  Io.PlatformDevices,
  Io.NodeDma,
  Io.PciMessageInterrupts,
  Io.AudioOutput,
  Io.AudioInput,
  Io.AudioVolume,
  Drivers.HdAudio.Codecs,
  Drivers.HdAudio.Streams,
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
  OutputTag = 1;
  InputTag = 2;
  PollIntervalMilliseconds = 10;
  { GCAP bit 0: the controller puts out 64-bit addresses. }
  CapabilityAddresses64Bit = 1;
  FourGibibytes = QWord($100000000);
  { The registers up to the last stream descriptor GCAP can describe (15
    input, 15 output and 30 bidirectional streams at most, but the
    driver only uses the first input and the first output: 80h + 16
    descriptors of 20h). }
  MinimumRegisterBytes = $280;

type
  PHdAudioController = ^THdAudioController;

  { Playing or capturing: the codec path, the stream, and what wakes the
    framework when periods are done. }
  PDirection = ^TDirection;
  TDirection = record
    Controller: PHdAudioController;
    IsInput: Boolean;
    Path: TCodecPath;
    Stream: THdAudioStream;
    Output: PAudioOutput;
    Input: PAudioInput;
    IsRunning: Boolean;
    PeriodCall: TDeferredCall;
    PollTimer: TTimer;
  end;

  THdAudioController = record
    Pci: PPciDevice;
    Registers: PByte;
    RegistersBytes: QWord;
    Dma: TDmaAttributes;
    UsesInterrupts: Boolean;
    Playback: TDirection;
    Capture: TDirection;
    HasCapture: Boolean;
  end;

{ --- The framework's routines --------------------------------------------- }

procedure StartDirection(Context: Pointer);
var
  Direction: PDirection;
begin
  Direction := PDirection(Context);
  { A stream whose list could not be made never runs (it would fetch
    descriptors from bus address 0). }
  if Direction^.Stream.List.Address = nil then
    Exit;
  Direction^.IsRunning := True;
  RunStream(Direction^.Stream);
  if not Direction^.Controller^.UsesInterrupts then
    SetTimer(Direction^.PollTimer, PollIntervalMilliseconds, Direction^.PeriodCall);
end;

procedure StopDirection(Context: Pointer);
var
  Direction: PDirection;
begin
  Direction := PDirection(Context);
  Direction^.IsRunning := False;
  { Halting resets it: the next start begins at the start of the ring. }
  HaltStream(Direction^.Stream);
end;

function DirectionPosition(Context: Pointer): LongWord;
begin
  Result := StreamPosition(PDirection(Context)^.Stream);
end;

{ The output converter's amplifier at Percent's level on the volume
  curve (Io.AudioVolume: 100% its 0 dB step), muted at 0. }
function PlaybackGain(const Path: TCodecPath; Percent: LongWord): LongWord;
begin
  if Percent = 0 then
    Result := AmplifierMute
  else
    Result := AmplifierStepFor(Percent, Path.AmplifierSteps, Path.AmplifierZeroStep, Path.AmplifierStepMillibels);
end;

{ The input converter's amplifier at Percent of its steps (muted at 0). }
function AmplifierGain(const Path: TCodecPath; Percent: LongWord): LongWord;
begin
  if Percent = 0 then
    Result := AmplifierMute
  else
    Result := Path.AmplifierSteps * Percent div 100;
end;

procedure SetPlaybackVolume(Context: Pointer; Percent: LongWord);
var
  Direction: PDirection;
begin
  Direction := PDirection(Context);
  with Direction^.Path do
    ShortVerb(Direction^.Controller^.Registers, Codec, Converter, VerbSetAmplifier,
      AmplifierOutput or AmplifierBothSides or PlaybackGain(Direction^.Path, Percent));
end;

procedure SetCaptureGain(Context: Pointer; Percent: LongWord);
var
  Direction: PDirection;
begin
  Direction := PDirection(Context);
  with Direction^.Path do
    ShortVerb(Direction^.Controller^.Registers, Codec, Converter, VerbSetAmplifier,
      AmplifierInput or AmplifierBothSides or (ConnectionIndex shl 8) or AmplifierGain(Direction^.Path, Percent));
end;

{ --- Periods done ----------------------------------------------------------------- }

{ Deferred call: after the stream's interrupt, or the poll timer. }
procedure PeriodsElapsed(Context: Pointer);
var
  Direction: PDirection;
begin
  Direction := PDirection(Context);
  if Direction^.IsInput then
    AudioInputPeriodsElapsed(Direction^.Input)
  else
    AudioPeriodsElapsed(Direction^.Output);
  if not Direction^.Controller^.UsesInterrupts and Direction^.IsRunning then
    SetTimer(Direction^.PollTimer, PollIntervalMilliseconds, Direction^.PeriodCall);
end;

procedure ServiceDirection(var Direction: TDirection; Status: LongWord);
begin
  if (Status and (LongWord(1) shl Direction.Stream.Index)) = 0 then
    Exit;
  AcknowledgeStream(Direction.Stream);
  QueueDeferredCall(Direction.PeriodCall);
end;

procedure HandleHdAudioInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Controller: PHdAudioController;
  Status: LongWord;
begin
  Controller := PHdAudioController(Context);
  Status := Read32(Controller^.Registers, RegisterInterruptStatus);
  ServiceDirection(Controller^.Playback, Status);
  if Controller^.HasCapture then
    ServiceDirection(Controller^.Capture, Status);
end;

{ --- Starting a controller -------------------------------------------------------- }

function ResetController(Controller: PHdAudioController): Boolean;
var
  Deadline: QWord;
begin
  Write32(Controller^.Registers, RegisterGlobalControl,
    Read32(Controller^.Registers, RegisterGlobalControl) and not GlobalControlReset);
  Deadline := ClockTickCount + MillisecondsToTicks(100);
  while (Read32(Controller^.Registers, RegisterGlobalControl) and GlobalControlReset) <> 0 do
    if ClockTickCount > Deadline then
      Exit(False);
  Write32(Controller^.Registers, RegisterGlobalControl, GlobalControlReset);
  Deadline := ClockTickCount + MillisecondsToTicks(100);
  while (Read32(Controller^.Registers, RegisterGlobalControl) and GlobalControlReset) = 0 do
    if ClockTickCount > Deadline then
      Exit(False);
  { Codecs announce themselves within about a millisecond. }
  Deadline := ClockTickCount + MillisecondsToTicks(20);
  while ClockTickCount < Deadline do
    CpuRelax;
  Result := Read16(Controller^.Registers, RegisterStateChange) <> 0;
end;

procedure InitializeDirection(Controller: PHdAudioController; var Direction: TDirection; IsInput: Boolean);
begin
  Direction.Controller := Controller;
  Direction.IsInput := IsInput;
  InitializeDeferredCall(Direction.PeriodCall, @PeriodsElapsed, @Direction);
  InitializeTimer(Direction.PollTimer);
end;

{ Tells the converter the stream's format. }
procedure ApplyFormat(Controller: PHdAudioController; const Path: TCodecPath);
begin
  ShortVerb(Controller^.Registers, Path.Codec, Path.Converter, VerbSetFormat, FormatStereo16Bit48000);
end;

function StartPlayback(Controller: PHdAudioController): Boolean;
var
  Routines: TAudioDriverRoutines;
  Direction: PDirection;
begin
  Result := False;
  Direction := @Controller^.Playback;
  InitializeDirection(Controller, Direction^, False);
  if not FindOutputPath(Controller^.Registers, OutputTag, Direction^.Path) or
     ((Direction^.Path.SupportedRates and RateBit48000) = 0) then
    Exit;
  Routines.Start := @StartDirection;
  Routines.Stop := @StopDirection;
  Routines.Position := @DirectionPosition;
  Routines.SetVolume := @SetPlaybackVolume;
  Routines.Kind := AudioOutputKindHdAudio;
  Routines.PeriodWritten := nil;
  Direction^.Output := RegisterAudioOutput(Routines, Direction, @Controller^.Dma);
  if (Direction^.Output = nil) or not PrepareStream(Direction^.Stream, Controller^.Registers,
    FirstOutputStream(Controller^.Registers), OutputTag, Controller^.Dma,
    Direction^.Output^.PeriodsDeviceAddress) then
    Exit;
  ApplyFormat(Controller, Direction^.Path);
  Result := True;
end;

{ An input, if a codec has an input path and the controller input
  streams. }
function StartCapture(Controller: PHdAudioController): Boolean;
var
  Routines: TAudioInputRoutines;
  Direction: PDirection;
begin
  Result := False;
  Direction := @Controller^.Capture;
  InitializeDirection(Controller, Direction^, True);
  if (FirstOutputStream(Controller^.Registers) = 0) or
     not FindInputPath(Controller^.Registers, InputTag, Direction^.Path) or
     ((Direction^.Path.SupportedRates and RateBit48000) = 0) then
    Exit;
  Routines.Start := @StartDirection;
  Routines.Stop := @StopDirection;
  Routines.Position := @DirectionPosition;
  Routines.SetGain := @SetCaptureGain;
  Direction^.Input := RegisterAudioInput(Routines, Direction, @Controller^.Dma);
  if (Direction^.Input = nil) or not PrepareStream(Direction^.Stream, Controller^.Registers,
    FirstInputStream(Controller^.Registers), InputTag, Controller^.Dma,
    Direction^.Input^.PeriodsDeviceAddress) then
    Exit;
  ApplyFormat(Controller, Direction^.Path);
  Result := True;
end;

procedure DescribeController(Controller: PHdAudioController);
begin
  DebugBeginMessage;
  DebugWriteTag('audio');
  DebugWrite('HD Audio ');
  DebugWriteHex(Controller^.Pci^.VendorId, 4);
  DebugWrite(':');
  DebugWriteHex(Controller^.Pci^.DeviceId, 4);
  with Controller^.Playback.Path do
  begin
    DebugWrite(', codec ');
    DebugWriteDecimal(Codec);
    DebugWrite(', converter ');
    DebugWriteDecimal(Converter);
    DebugWrite(' to pin ');
    DebugWriteDecimal(Pin);
    { The volume's range: 0 dB at the zero step. }
    DebugWrite(', volume ');
    DebugWriteDecimal(AmplifierSteps + 1);
    DebugWrite(' steps of ');
    DebugWriteDecimal(AmplifierStepMillibels);
    DebugWrite(' mB, 0 dB at ');
    DebugWriteDecimal(AmplifierZeroStep);
  end;
  if Controller^.HasCapture then
    with Controller^.Capture.Path do
    begin
      DebugWrite(', input from pin ');
      DebugWriteDecimal(Pin);
      DebugWrite(' of codec ');
      DebugWriteDecimal(Codec);
    end;
  if Controller^.UsesInterrupts then
    DebugWriteLine(', interrupts by MSI')
  else
    DebugWriteLine(', polled');
  DebugEndMessage;
end;

{ The interrupt enables for the streams in use. }
procedure EnableStreamInterrupts(Controller: PHdAudioController);
var
  Enabled: LongWord;
begin
  if not Controller^.UsesInterrupts then
    Exit;
  Enabled := InterruptGlobalEnable or (LongWord(1) shl Controller^.Playback.Stream.Index);
  if Controller^.HasCapture then
    Enabled := Enabled or (LongWord(1) shl Controller^.Capture.Stream.Index);
  Write32(Controller^.Registers, RegisterInterruptControl, Enabled);
end;

{ --- Suspend to RAM --------------------------------------------------------- }

{ Waking reset the controller and the codecs (the framework stopped the
  streams before): the controller is reset again, the codec paths set
  up again, the streams given their lists, and the interrupts enabled.
  The framework sets the volume and starts the streams again. }
procedure ResumeController(Context: Pointer);
var
  Controller: PHdAudioController;
begin
  Controller := PHdAudioController(Context);
  if not ResetController(Controller) then
    Exit;
  if FindOutputPath(Controller^.Registers, OutputTag, Controller^.Playback.Path) then
    ApplyFormat(Controller, Controller^.Playback.Path);
  ResetStream(Controller^.Playback.Stream);
  if Controller^.HasCapture then
  begin
    if FindInputPath(Controller^.Registers, InputTag, Controller^.Capture.Path) then
      ApplyFormat(Controller, Controller^.Capture.Path);
    ResetStream(Controller^.Capture.Stream);
  end;
  EnableStreamInterrupts(Controller);
end;

function StartController(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Controller: PHdAudioController;
  Bar: TPciBar;
begin
  Result := False;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
    Exit;
  Controller := PHdAudioController(AllocateZeroedKernelMemory(SizeOf(THdAudioController)));
  if Controller = nil then
    Exit;
  Controller^.Pci := Pci;
  GetPciFunctionDmaAttributes(Pci, Controller^.Dma);
  PciEnableDevice(Pci, True);
  Controller^.Registers := PByte(MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes));
  Controller^.RegistersBytes := Bar.SizeInBytes;
  if (Controller^.Registers = nil) or (Bar.SizeInBytes < MinimumRegisterBytes) then
    Exit;
  { Without "64-bit addresses supported" the streams and lists stay below
    4 GiB of bus addresses. }
  if (Read16(Controller^.Registers, RegisterCapabilities) and CapabilityAddresses64Bit) = 0 then
    LimitDmaBusAddresses(Controller^.Dma, FourGibibytes);
  if not ResetController(Controller) or not StartPlayback(Controller) then
    Exit;
  Controller^.HasCapture := StartCapture(Controller);

  Controller^.UsesInterrupts := ConnectPciMessageInterrupt(Pci, @HandleHdAudioInterrupt, Controller);
  EnableStreamInterrupts(Controller);
  RegisterPowerHandler('HD Audio', PowerStageDevices, nil, @ResumeController, Controller);
  Node^.DriverContext := Controller;
  DescribeController(Controller);
  Result := True;
end;

var
  HdAudioMatches: array[0..1] of TDeviceMatch;
  HdAudioDescription: TDriverDescription;

{ --- Stop and removal (docs/architecture/stop-and-start.md) ------------- }

procedure QuietDirection(var Direction: TDirection);
begin
  Direction.IsRunning := False;
  if Direction.Stream.List.Address <> nil then
    HaltStream(Direction.Stream);
  CancelTimer(Direction.PollTimer);
  CancelDeferredCall(Direction.PeriodCall);
end;

{ The output goes (its streams move to the default; the next driver's
  output takes its place), the input is held with its readers, the
  streams halt, the interrupt is disconnected and the controller is put
  in reset. }
function StopHdAudioController(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Controller: PHdAudioController;
begin
  Controller := PHdAudioController(Node^.DriverContext);
  UnregisterAudioOutput(Controller^.Playback.Output);
  Controller^.Playback.Output := nil;
  if Controller^.HasCapture then
    DetachAudioInput(Controller^.Capture.Input);
  Controller^.Capture.Input := nil;
  QuietDirection(Controller^.Playback);
  if Controller^.HasCapture then
    QuietDirection(Controller^.Capture);
  Write32(Controller^.Registers, RegisterInterruptControl, 0);
  if Controller^.UsesInterrupts then
    DisconnectPciMessageInterrupt(Controller^.Pci, @HandleHdAudioInterrupt, Controller);
  Controller^.UsesInterrupts := False;
  CancelDeferredCall(Controller^.Playback.PeriodCall);
  CancelDeferredCall(Controller^.Capture.PeriodCall);
  Write32(Controller^.Registers, RegisterGlobalControl,
    Read32(Controller^.Registers, RegisterGlobalControl) and not GlobalControlReset);
  Result := True;
end;

procedure RemoveHdAudioController(Node: PDeviceNode);
var
  Controller: PHdAudioController;
begin
  Controller := PHdAudioController(Node^.DriverContext);
  FreeDmaBuffer(Controller^.Playback.Stream.List);
  FreeDmaBuffer(Controller^.Capture.Stream.List);
  UnmapDeviceMemory(Controller^.Registers, Controller^.RegistersBytes);
  FreeKernelMemory(Controller);
  Node^.DriverContext := nil;
end;

function StartHdAudioController(Node: PDeviceNode): TDeviceStartStatus;
begin
  if StartController(Node, PciOfNode(Node)) then
    Exit(DeviceStartOk);
  SetNodeReason(Node, 'not set up, or no codec with a usable output');
  Result := DeviceStartFailed;
end;

procedure RegisterHdAudioDriver;
begin
  HdAudioMatches[0] := PciClassMatch(MatchAny, (LongWord(PciClassMultimedia) shl 16) or
    (LongWord(PciSubclassAudio) shl 8), $FFFF00, nil);
  HdAudioMatches[1] := EndOfMatches;
  RegisterPciDriver(HdAudioDescription, 'hd-audio', @HdAudioMatches[0], DeviceServiceIoSystem, @StartHdAudioController);
  HdAudioDescription.StopDevice := @StopHdAudioController;
  HdAudioDescription.RemoveDevice := @RemoveHdAudioController;
end;

end.
