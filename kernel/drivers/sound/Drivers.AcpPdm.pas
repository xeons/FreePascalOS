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
  The digital microphones of AMD's audio coprocessor, ACP 6.3 (PCI
  1022:15E2 revision 63h, Ryzen 7040 laptops such as the Framework
  Laptop 16): a capture device of the sound framework (Io.AudioInput,
  /dev/audioin1 beside the HD Audio codec's input).
  docs/architecture/sound.md.

  Taking it, in order, each step logged if it fails and nothing more
  done (the system starts regardless):
  - the PCI function brought to D0 (its power management capability)
    with memory decoding and bus mastering on, and checked to be so,
    before any of its registers is read;
  - ACPI and the pin configuration say there are PDM microphones
    (Drivers.AcpPdmAcpi, Drivers.AcpPdmRules);
  - powered on (the power gating state machine), its clock gating
    control set, soft reset and released, as Linux's pci-ps.c does;
  - a ring of 16 shared DMA pages, which the ACP reads through its
    address translation (a page table in its scratch memory).

  Capturing: the PDM interface decimates the microphones' bit streams
  to 48 kHz, 32-bit stereo, into the ring. Nothing interrupts: the
  framework's capture thread asks for the position every 50 ms or so,
  and the driver then reads how far the DMA went (a 64-bit byte
  counter), turns what is new into 16-bit samples with the input's
  gain and writes them into the framework's ring. The ring holds 170
  ms, so a late thread loses nothing; a far later one loses the oldest
  (counted in the log once).

  Two drivers, as Linux's: snd-pci-ps takes the PCI function (power,
  reset, the pin configuration and ACPI's word on the microphones,
  pci-ps.c) and makes a function sub-node, pdm-dma (acp.pdm-dma), when
  there are PDM microphones; acp-pdm-dma (ps-pdm-dma.c) binds it and
  owns the ring and the audio input. Stopping the controller stops the
  microphones' driver first; the input waits for its readers meanwhile.

  Its registers and their meaning come from Linux's ACP 6.3 headers;
  the sequences follow the behaviour of its ps-pdm-dma.c and pci-ps.c.
}
unit Drivers.AcpPdm;

{$mode objfpc}
{$pointermath on}

interface

{ The drivers of AMD's audio coprocessor (1022:15e2), revision 6.3, and
  of its digital microphones' function (an audio input). }
procedure RegisterAcpMicrophoneDriver;

implementation

uses
  Drivers.SoundMachineNodes,
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Scheduler,
  Io.Pci,
  Io.Dma,
  Io.PowerManagement,
  Io.PlatformDevices,
  Io.NodeDma,
  Io.AudioOutput,
  Io.AudioInput,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Drivers.AcpPdmRules,
  Drivers.AcpPdmAcpi,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus;

const
  PciCommandRegister = $04;
  PciCommandMemory = $02;
  PciCapabilityPowerManagement = $01;
  PowerControlOffset = 4;
  PowerStateMask = 3;
  { What the registers need to be: ACP 6.3's go up to its scratch
    memory and past. }
  MinimumRegisterBytes = AcpScratchRegister0 + $1000;
  { Linux waits up to 500 ms for each step. }
  StepTimeoutNanoseconds = 500 * 1000 * 1000;
  UnityGain = 80;

type
  PAcpMicrophones = ^TAcpMicrophones;
  TAcpMicrophones = record
    Pci: PPciDevice;
    Registers: PByte;
    RegistersBytes: QWord;
    Dma: TDmaAttributes;
    Ring: array[0..AcpRingPages - 1] of TDmaBuffer;
    Input: PAudioInput;
    Gain: LongWord;
    { The DMA's byte counter read up to, and the 16-bit bytes written
      to the framework's ring since capturing started. }
    ReadLinear: QWord;
    Written: QWord;
    Overruns: QWord;
    OverrunReported: Boolean;
  end;

function ReadRegister(Acp: PAcpMicrophones; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Acp^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteRegister(Acp: PAcpMicrophones; Offset, Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Acp^.Registers + Offset)^ := Value;
end;

procedure Report(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('audio');
  DebugWrite('ACP microphones: ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure ReportValue(What: PChar; Value: QWord);
begin
  DebugBeginMessage;
  DebugWriteTag('audio');
  DebugWrite('ACP microphones: ');
  DebugWrite(What);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 1);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Power and reset ------------------------------------------------------------- }

{ Waits until the register's bits under Mask are Expected. }
function WaitForRegister(Acp: PAcpMicrophones; Offset, Mask, Expected: LongWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + StepTimeoutNanoseconds;
  while (ReadRegister(Acp, Offset) and Mask) <> Expected do
  begin
    if ClockNanoseconds > Deadline then
      Exit(False);
    CpuRelax;
  end;
  Result := True;
end;

function PowerOn(Acp: PAcpMicrophones): Boolean;
var
  Status: LongWord;
begin
  Status := ReadRegister(Acp, AcpPgfsmStatus);
  if AcpPowerOnNeeded(Status) then
    WriteRegister(Acp, AcpPgfsmControl, AcpPgfsmPowerOn);
  Result := WaitForRegister(Acp, AcpPgfsmStatus, $FFFFFFFF, 0);
  if not Result then
    ReportValue('would not power on, power gating status', ReadRegister(Acp, AcpPgfsmStatus));
end;

function Reset(Acp: PAcpMicrophones): Boolean;
begin
  WriteRegister(Acp, AcpSoftReset, 1);
  Result := WaitForRegister(Acp, AcpSoftReset, AcpSoftResetMask, AcpSoftResetMask);
  if not Result then
  begin
    ReportValue('soft reset not acknowledged:', ReadRegister(Acp, AcpSoftReset));
    Exit;
  end;
  WriteRegister(Acp, AcpSoftReset, 0);
  Result := WaitForRegister(Acp, AcpSoftReset, AcpSoftResetMask, 0);
  if not Result then
    ReportValue('soft reset not released:', ReadRegister(Acp, AcpSoftReset));
end;

{ Powered on, clocked, reset; its interrupts stay off (nothing here
  uses them). }
function BringUp(Acp: PAcpMicrophones): Boolean;
begin
  Result := PowerOn(Acp);
  if not Result then
    Exit;
  WriteRegister(Acp, AcpControl, 1);
  Result := Reset(Acp);
  if not Result then
    Exit;
  WriteRegister(Acp, AcpExternalInterruptEnable, 0);
  WriteRegister(Acp, AcpZscDspControl, 0);
end;

{ --- The ring ---------------------------------------------------------------------- }

{ The page table and the address translation that make the ring
  AcpPdmWindow in the ACP's address space. }
procedure ProgramRing(Acp: PAcpMicrophones);
var
  Index: Integer;
  Entry: TAcpPageTableEntry;
begin
  for Index := 0 to AcpRingPages - 1 do
  begin
    Entry := AcpPageTableEntryFor(Acp^.Ring[Index].DeviceAddress);
    WriteRegister(Acp, AcpScratchRegister0 + LongWord(Index) * 8, Entry.Low);
    WriteRegister(Acp, AcpScratchRegister0 + LongWord(Index) * 8 + 4, Entry.High);
  end;
  WriteRegister(Acp, AcpPageSizeGroup1, AcpPageSize4K);
  WriteRegister(Acp, AcpBaseAddressGroup1, AcpPageTableBase or $80000000);
  WriteRegister(Acp, AcpAddressTranslationControl, 1);
  WriteRegister(Acp, AcpWovRingBufferAddress, AcpPdmWindow);
  WriteRegister(Acp, AcpWovRingBufferSize, AcpRingBytes);
  WriteRegister(Acp, AcpWovWatermarkSize, AcpRingBytes div 2);
end;

function LinearPosition(Acp: PAcpMicrophones): QWord;
var
  High, Low, HighAgain: LongWord;
begin
  repeat
    High := ReadRegister(Acp, AcpWovLinearPositionHigh);
    Low := ReadRegister(Acp, AcpWovLinearPositionLow);
    HighAgain := ReadRegister(Acp, AcpWovLinearPositionHigh);
  until High = HighAgain;
  Result := (QWord(High) shl 32) or Low;
end;

{ --- The framework's routines ------------------------------------------------------ }

procedure StartCapture(Context: Pointer);
var
  Acp: PAcpMicrophones;
begin
  Acp := PAcpMicrophones(Context);
  ProgramRing(Acp);
  WriteRegister(Acp, AcpWovChannelCount, AcpPdmTwoChannels);
  WriteRegister(Acp, AcpWovDecimationFactor, AcpPdmDecimation);
  WriteRegister(Acp, AcpWovClockControl, AcpPdmClockEnable);
  WriteRegister(Acp, AcpWovMiscControl, AcpMiscControlWithGain(ReadRegister(Acp, AcpWovMiscControl)));
  Acp^.ReadLinear := LinearPosition(Acp);
  Acp^.Written := 0;
  if (ReadRegister(Acp, AcpWovPdmEnable) and 1) = 0 then
    WriteRegister(Acp, AcpWovPdmEnable, 1);
  WriteRegister(Acp, AcpWovPdmDmaEnable, 1);
  if not WaitForRegister(Acp, AcpWovPdmDmaEnable, AcpPdmDmaEnableStatus, AcpPdmDmaEnableStatus) then
    ReportValue('the DMA did not start, its enable register', ReadRegister(Acp, AcpWovPdmDmaEnable));
end;

procedure StopCapture(Context: Pointer);
var
  Acp: PAcpMicrophones;
begin
  Acp := PAcpMicrophones(Context);
  if (ReadRegister(Acp, AcpWovPdmDmaEnable) and 1) <> 0 then
  begin
    WriteRegister(Acp, AcpWovPdmDmaEnable, AcpPdmDmaEnableStatus);
    if not WaitForRegister(Acp, AcpWovPdmDmaEnable, AcpPdmDmaEnableStatus, 0) then
      Report('the DMA did not stop');
  end;
  if (ReadRegister(Acp, AcpWovPdmEnable) and 1) <> 0 then
    WriteRegister(Acp, AcpWovPdmEnable, 0);
  WriteRegister(Acp, AcpWovFifoFlush, 1);
end;

{ Converts Bytes bytes of the ring (32-bit stereo) from ReadLinear on
  into the framework's ring. }
procedure ConvertNew(Acp: PAcpMicrophones; Bytes: QWord);
var
  SourceOffset: LongWord;
  TargetOffset: LongWord;
  Frames: LongWord;
  Room: LongWord;
  Source: PByte;
  Target: PByte;
begin
  while Bytes >= AcpFrameBytes do
  begin
    SourceOffset := LongWord(Acp^.ReadLinear mod AcpRingBytes);
    TargetOffset := LongWord(Acp^.Written mod (AudioPeriodCount * AudioPeriodBytes));
    Frames := LongWord(Bytes div AcpFrameBytes);
    Room := (AcpPageBytes - SourceOffset mod AcpPageBytes) div AcpFrameBytes;
    if Frames > Room then
      Frames := Room;
    Room := (AudioPeriodBytes - TargetOffset mod AudioPeriodBytes) div 4;
    if Frames > Room then
      Frames := Room;
    if Frames = 0 then
      Break;
    Source := Acp^.Ring[SourceOffset div AcpPageBytes].Address + SourceOffset mod AcpPageBytes;
    Target := Acp^.Input^.Periods[TargetOffset div AudioPeriodBytes] + TargetOffset mod AudioPeriodBytes;
    ConvertPdmSamples(PLongInt(Source), PPdmSample16(Target), Frames, Acp^.Gain, UnityGain);
    Inc(Acp^.ReadLinear, Frames * AcpFrameBytes);
    Inc(Acp^.Written, Frames * 4);
    Dec(Bytes, Frames * AcpFrameBytes);
  end;
end;

function CapturePosition(Context: Pointer): LongWord;
var
  Acp: PAcpMicrophones;
  Bytes: QWord;
  Lost: Boolean;
begin
  Acp := PAcpMicrophones(Context);
  Bytes := AcpCaptureSpan(Acp^.ReadLinear, LinearPosition(Acp), Acp^.ReadLinear, Lost);
  if Lost then
  begin
    Inc(Acp^.Overruns);
    if not Acp^.OverrunReported then
    begin
      Acp^.OverrunReported := True;
      Report('capture fell behind the microphones (samples lost)');
    end;
  end;
  ConvertNew(Acp, Bytes);
  Result := LongWord(Acp^.Written mod (AudioPeriodCount * AudioPeriodBytes));
end;

procedure SetGain(Context: Pointer; Percent: LongWord);
begin
  PAcpMicrophones(Context)^.Gain := Percent;
end;

{ After suspend to RAM the ACP lost its power and state: up again (the
  framework starts capturing again afterwards). }
procedure ResumeAcp(Context: Pointer);
begin
  BringUp(PAcpMicrophones(Context));
end;

{ --- Taking the device --------------------------------------------------------------- }

{ D0, memory decoding and bus mastering on; False (and why logged) if
  the function would not. }
function PowerUpFunction(Pci: PPciDevice): Boolean;
var
  Capability: Word;
  Control: Word;
begin
  Capability := FindPciCapability(Pci, PciCapabilityPowerManagement);
  if Capability <> 0 then
  begin
    Control := PciRead16(Pci, Capability + PowerControlOffset);
    if (Control and PowerStateMask) <> 0 then
    begin
      ReportValue('bringing the function to D0; its power state was', Control and PowerStateMask);
      PciWrite16(Pci, Capability + PowerControlOffset, Control and not Word(PowerStateMask));
      { D3hot to D0 takes up to 10 ms (PCI power management 1.2). }
      SleepMilliseconds(10);
    end;
  end;
  PciEnableDevice(Pci, True);
  if PciRead16(Pci, 0) = $FFFF then
  begin
    Report('the function does not answer (configuration space reads all ones)');
    Exit(False);
  end;
  if (Capability <> 0) and ((PciRead16(Pci, Capability + PowerControlOffset) and PowerStateMask) <> 0) then
  begin
    Report('the function stays out of D0');
    Exit(False);
  end;
  if (PciRead16(Pci, PciCommandRegister) and PciCommandMemory) = 0 then
  begin
    Report('memory decoding would not turn on');
    Exit(False);
  end;
  Result := True;
end;

function AllocateRing(Acp: PAcpMicrophones): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to AcpRingPages - 1 do
    if not AllocateDmaBuffer(Acp^.Dma, AcpPageBytes, DmaShared, Acp^.Ring[Index]) then
    begin
      Report('no memory for the ring');
      Exit(False);
    end;
  Result := True;
end;

procedure ReportFound(Acp: PAcpMicrophones; PinConfig: LongWord; constref Findings: TAcpAcpiFindings);
begin
  DebugBeginMessage;
  DebugWriteTag('audio');
  DebugWrite('ACP 6.3 at ');
  DebugWriteHex(Acp^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Acp^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Acp^.Pci^.FunctionNumber);
  DebugWrite(': pin configuration ');
  DebugWriteDecimal(PinConfig);
  if not Findings.HasAcpNode then
    DebugWrite(', not in ACPI')
  else if not Findings.HasMicrophoneDevice then
    DebugWrite(', no ACPI device at address 2')
  else
  begin
    DebugWrite(', ACPI device type ');
    if Findings.DeviceType < 0 then
      DebugWrite('none')
    else
      DebugWriteDecimal(QWord(Findings.DeviceType));
  end;
  if Findings.HasWakeOnVoice then
  begin
    DebugWrite(', _WOV ');
    DebugWriteDecimal(Findings.WakeOnVoice);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ The controller: up, and its microphones looked for; Acp nil if it
  could not be brought up. }
function StartAcp(Pci: PPciDevice; out Acp: PAcpMicrophones): Boolean;
var
  Bar: TPciBar;
  Findings: TAcpAcpiFindings;
  PinConfig: LongWord;
  Verdict: TAcpMicrophoneVerdict;
begin
  Result := False;
  Acp := nil;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort or (Bar.SizeInBytes < MinimumRegisterBytes) then
  begin
    Report('BAR 0 is missing or too small');
    Exit;
  end;
  if not PowerUpFunction(Pci) then
    Exit;
  Acp := PAcpMicrophones(AllocateZeroedKernelMemory(SizeOf(TAcpMicrophones)));
  if Acp = nil then
    Exit;
  Acp^.Pci := Pci;
  Acp^.Gain := UnityGain;
  GetPciFunctionDmaAttributes(Pci, Acp^.Dma);
  Acp^.Registers := PByte(MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes));
  Acp^.RegistersBytes := Bar.SizeInBytes;
  if Acp^.Registers = nil then
  begin
    Report('its registers could not be mapped');
    FreeKernelMemory(Acp);
    Acp := nil;
    Exit;
  end;
  { The pin configuration is read once powered on. }
  if not BringUp(Acp) then
  begin
    UnmapDeviceMemory(Acp^.Registers, Acp^.RegistersBytes);
    FreeKernelMemory(Acp);
    Acp := nil;
    Exit;
  end;
  RegisterPowerHandler('ACP', PowerStageDevices, nil, @ResumeAcp, Acp);
  PinConfig := ReadRegister(Acp, AcpPinConfig);
  ReadAcpAcpiFindings(Pci, Findings);
  ReportFound(Acp, PinConfig, Findings);
  Verdict := AcpMicrophoneVerdict(PinConfig, Findings.HasMicrophoneDevice, Findings.DeviceType);
  if Verdict <> AcpMicrophonesPresent then
  begin
    Report(AcpMicrophoneVerdictText(Verdict));
    Exit;
  end;
  Result := True;
end;

{ --- The microphones' function (acp-pdm-dma) -------------------------------------------- }

procedure FreeRing(Acp: PAcpMicrophones);
var
  Index: Integer;
begin
  for Index := 0 to AcpRingPages - 1 do
    FreeDmaBuffer(Acp^.Ring[Index]);
end;

function StartPdmDma(Node: PDeviceNode): TDeviceStartStatus;
var
  Acp: PAcpMicrophones;
  Routines: TAudioInputRoutines;
begin
  Acp := PAcpMicrophones(SubFunctionInterface(Node));
  if Acp = nil then
  begin
    SetNodeReason(Node, 'its controller (snd-pci-ps) is not running');
    Exit(DeviceStartFailed);
  end;
  if not AllocateRing(Acp) then
  begin
    FreeRing(Acp);
    Exit(DeviceStartFailed);
  end;
  Routines.Start := @StartCapture;
  Routines.Stop := @StopCapture;
  Routines.Position := @CapturePosition;
  Routines.SetGain := @SetGain;
  Acp^.Input := RegisterAudioInput(Routines, Acp, AudioInputRankDigitalMicrophones, @Acp^.Dma);
  if Acp^.Input = nil then
  begin
    Report('the sound framework took no more inputs');
    FreeRing(Acp);
    Exit(DeviceStartFailed);
  end;
  Node^.DriverContext := Acp;
  Report('PDM microphones, 2 channels at 48 kHz (32-bit, captured as 16-bit), polled');
  Result := DeviceStartOk;
end;

{ The input waits with its readers (the next start takes it again); the
  DMA stops. }
function StopPdmDma(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Acp: PAcpMicrophones;
begin
  Acp := PAcpMicrophones(Node^.DriverContext);
  if Acp^.Input <> nil then
    DetachAudioInput(Acp^.Input);
  Acp^.Input := nil;
  StopCapture(Acp);
  Result := True;
end;

procedure RemovePdmDma(Node: PDeviceNode);
begin
  FreeRing(PAcpMicrophones(Node^.DriverContext));
  Node^.DriverContext := nil;
end;

{ --- The controller (snd-pci-ps) -------------------------------------------------------- }

var
  AcpMatches: array[0..1] of TDeviceMatch;
  AcpDescription: TDriverDescription;
  PdmMatches: array[0..1] of TDeviceMatch;
  PdmDescription: TDriverDescription;

function StartAcpDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
  Acp: PAcpMicrophones;
  Identity: TSubFunctionIdentity;
begin
  Pci := PciOfNode(Node);
  { acp-pci.c's machine: described, its legacy driver is not built. }
  if Pci^.Revision <> AcpRevision63 then
    RegisterSoundMachine(Node, Pci);
  if Pci^.Revision <> AcpRevision63 then
  begin
    ReportValue('an ACP of another revision, not used:', Pci^.Revision);
    SetNodeReason(Node, 'an ACP of another revision than 6.3');
    Exit(DeviceStartDeclined);
  end;
  if StartAcp(Pci, Acp) then
  begin
    ZeroMemory(@Identity, SizeOf(Identity));
    CopyText(@Identity.Name[0], 'acp.pdm-dma', SizeOf(Identity.Name));
    CreateSubFunctionNode(Node, 'pdm-dma', Identity, 'ACP digital microphones', Acp);
  end;
  if Acp = nil then
  begin
    SetNodeReason(Node, 'the coprocessor did not come up (the log says why)');
    Exit(DeviceStartFailed);
  end;
  Node^.DriverContext := Acp;
  Result := DeviceStartOk;
end;

{ Its microphones' driver stopped before (a child). }
function StopAcpDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
end;

procedure RemoveAcpDevice(Node: PDeviceNode);
var
  Acp: PAcpMicrophones;
begin
  Acp := PAcpMicrophones(Node^.DriverContext);
  if Acp = nil then
    Exit;
  UnmapDeviceMemory(Acp^.Registers, Acp^.RegistersBytes);
  FreeKernelMemory(Acp);
  Node^.DriverContext := nil;
end;

procedure RegisterAcpMicrophoneDriver;
begin
  AcpMatches[0] := PciDeviceMatch(AcpVendorAmd, AcpDeviceId, nil);
  AcpMatches[1] := EndOfMatches;
  RegisterPciDriver(AcpDescription, 'snd-pci-ps', @AcpMatches[0], DeviceServiceIoSystem, @StartAcpDevice);
  AcpDescription.StopDevice := @StopAcpDevice;
  AcpDescription.RemoveDevice := @RemoveAcpDevice;
  PdmMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'acp.pdm-dma', 0, nil);
  PdmMatches[1] := EndOfMatches;
  RegisterBusDriver(PdmDescription, DeviceBusSubFunction, 'acp-pdm-dma', @PdmMatches[0], DeviceServiceIoSystem,
    @StartPdmDma);
  PdmDescription.StopDevice := @StopPdmDma;
  PdmDescription.RemoveDevice := @RemovePdmDma;
end;

end.
