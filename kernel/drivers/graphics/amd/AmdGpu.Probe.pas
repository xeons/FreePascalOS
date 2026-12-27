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
  Finding AMD GPUs and starting the driver on them (docs/architecture/amd-graphics.md,
  "The AMD driver", "Order of bring-up and options"): the PCI ids of the
  Navi 2x, Navi 3x and Navi 4x families and of Phoenix's integrated GPU
  (which chip it really is, IP discovery says; AmdGpu.ChipFamilies), the
  graphics options (gpu.disable=amdgpu, gpu.only, gpu=safe:
  Drivers.GraphicsOptions) and the driver's own (amdgpu.stage,
  amdgpu.display, amdgpu.gfx, amdgpu.rombar, amdgpu.verbose,
  amdgpu.dumpdiscovery), and a thread per GPU that runs the bring-up's
  stages, so the boot never waits for a GPU. Until the display stage
  registers the card with the graphics framework, the firmware's
  framebuffer stays the console, whatever happens here.

  Stage 0 reads configuration space and ACPI only: the BARs as the
  firmware assigned them (their sizes measured at start, Io.PciSizes,
  so nothing is written to the GPU), the path from the root port down
  (AmdGpu.PciPath), the platform's power control (AmdGpu.PlatformPower)
  and where the console is. Without amdgpu.stage the driver stops
  there: no register of any AMD GPU is read on a boot that did not ask,
  since on a laptop with two GPUs an access to the wrong one at the
  wrong time can stop the machine. With amdgpu.stage=1 or more it waits
  (at most 30 s) for the boot log file, so the log of what follows
  reaches the disk, powers a GPU that is not in D0 up, maps the
  registers and goes on. A GPU that cannot be reached is left alone.

  The PCI ids are Linux's (drivers/gpu/drm/amd/amdgpu/amdgpu_drv.c:
  CHIP_NAVY_FLOUNDER and its family's ranges; Navi 3x, 4x and Phoenix
  Linux takes by class and IP discovery). Another AMD display device
  (an older card or integrated GPU) is named in the log and left alone.
}
unit AmdGpu.Probe;

{$mode objfpc}

interface

{ The driver of AMD GPUs (1002, display class): started on every one it
  knows that the graphics options allow; each GPU's bring-up runs on its
  own thread. The firmware's framebuffer (Drivers.FirmwareConsole) tells
  whether a GPU shows the console. }
procedure RegisterAmdGpuDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Options,
  Kernel.SpinLock,
  Kernel.Threads,
  Kernel.LedgerOwners,
  Runtime.Atomic,
  Processes.Thread,
  Io.Pci,
  Io.PciSizes,
  Io.BootLogFile,
  Debug.Output,
  Drivers.GraphicsOptions,
  AmdGpu.ChipFamilies,
  AmdGpu.Device,
  AmdGpu.Log,
  AmdGpu.PciPath,
  AmdGpu.PlatformPower,
  AmdGpu.Panel,
  AmdGpu.Backlight,
  AmdGpu.Dmcub,
  AmdGpu.Identify,
  AmdGpu.Common,
  AmdGpu.Psp,
  AmdGpu.AsicInit,
  AmdGpu.RuntimePowerMode,
  AmdGpu.VramWindow,
  AmdGpu.Kms,
  AmdGpu.Removal,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Drivers.FirmwareConsole;

const
  PciClassDisplay = $03;

  RegistersBar = 5;
  DoorbellsBar = 2;
  VramBar = 0;

  OptionStage = 'amdgpu.stage';
  OptionDisplay = 'amdgpu.display';
  OptionEngines = 'amdgpu.gfx';
  OptionVerbose = 'amdgpu.verbose';
  OptionDumpDiscovery = 'amdgpu.dumpdiscovery';
  OptionRomBar = 'amdgpu.rombar';
  { Until the stages are known to work on the machines, a boot that does
    not ask reads no register. }
  AmdDefaultStage = AmdStageIdentify;
  { How long the bring-up waits for the boot log file before it touches
    the GPU (USB storage brings the system volume a few seconds in). }
  BootLogWaitMilliseconds = 30 * 1000;
  { The AML interpreter recurses as the AML nests (ATRM, _PS0). }
  BringUpStackBytes = 256 * 1024;

function OptionIsOn(Name: PChar): Boolean;
var
  Value: array[0..15] of Char;
begin
  Result := GetKernelOptionValue(Name, @Value[0], SizeOf(Value)) and
    (TextIsEqual(@Value[0], 'on') or TextIsEqual(@Value[0], '1') or TextIsEqual(@Value[0], 'yes'));
end;

function OptionIsOff(Name: PChar): Boolean;
var
  Value: array[0..15] of Char;
begin
  Result := GetKernelOptionValue(Name, @Value[0], SizeOf(Value)) and
    (TextIsEqual(@Value[0], 'off') or TextIsEqual(@Value[0], '0') or TextIsEqual(@Value[0], 'no'));
end;

procedure ReadOptions(out Options: TAmdOptions);
var
  Stage: QWord;
begin
  Options.LastStage := AmdDefaultStage;
  Options.StageGiven := GetKernelOptionNumber(OptionStage, Stage) and (Stage <= AmdLastStage);
  if Options.StageGiven then
    Options.LastStage := Stage;
  Options.ReadRomBar := OptionIsOn(OptionRomBar);
  Options.DisplayEnabled := not OptionIsOff(OptionDisplay);
  Options.EnginesEnabled := not OptionIsOff(OptionEngines);
  Options.Verbose := KernelOptionIsSet(OptionVerbose);
  Options.DumpDiscovery := KernelOptionIsSet(OptionDumpDiscovery);
end;

procedure WriteHexDigits(Destination: PChar; Value: LongWord; Digits: LongInt);
const
  HexDigits: PChar = '0123456789abcdef';
var
  Index: LongInt;
begin
  for Index := Digits - 1 downto 0 do
  begin
    Destination[Index] := HexDigits[Value and $F];
    Value := Value shr 4;
  end;
end;

{ "amdgpu 0000:03:00.0". }
procedure MakeName(Gpu: PAmdGpu);
var
  Name: PChar;
begin
  Name := @Gpu^.Name[0];
  CopyText(Name, 'amdgpu ', SizeOf(Gpu^.Name));
  WriteHexDigits(Name + 7, Gpu^.Pci^.Segment, 4);
  Name[11] := ':';
  WriteHexDigits(Name + 12, Gpu^.Pci^.Bus, 2);
  Name[14] := ':';
  WriteHexDigits(Name + 15, Gpu^.Pci^.Device, 2);
  Name[17] := '.';
  WriteHexDigits(Name + 18, Gpu^.Pci^.FunctionNumber, 1);
  Name[19] := #0;
end;

procedure LogBar(Gpu: PAmdGpu; What: PChar; Physical, Bytes: QWord);
begin
  AmdLogBegin(Gpu);
  DebugWrite(What);
  DebugWrite(' at 0x');
  DebugWriteHex(Physical, 1);
  DebugWrite(', ');
  DebugWriteSize(Bytes);
  DebugWriteLine('');
  AmdLogEnd;
end;

{ The BARs as the firmware assigned them, with the sizes measured at
  start: nothing is written to the GPU. }
procedure ReadBars(Gpu: PAmdGpu);
var
  Bar: TPciBar;
begin
  if ReadRecordedPciBar(Gpu^.PciIndex, RegistersBar, Bar) and not Bar.IsIoPort then
  begin
    Gpu^.RegistersPhysical := Bar.PhysicalAddress;
    Gpu^.RegistersBytes := Bar.SizeInBytes;
  end;
  if ReadRecordedPciBar(Gpu^.PciIndex, DoorbellsBar, Bar) and not Bar.IsIoPort then
  begin
    Gpu^.DoorbellsPhysical := Bar.PhysicalAddress;
    Gpu^.DoorbellsBytes := Bar.SizeInBytes;
  end;
  if ReadRecordedPciBar(Gpu^.PciIndex, VramBar, Bar) and not Bar.IsIoPort then
  begin
    Gpu^.VramBarPhysical := Bar.PhysicalAddress;
    Gpu^.VramBarBytes := Bar.SizeInBytes;
  end;
  LogBar(Gpu, 'registers (BAR 5)', Gpu^.RegistersPhysical, Gpu^.RegistersBytes);
  LogBar(Gpu, 'doorbells (BAR 2)', Gpu^.DoorbellsPhysical, Gpu^.DoorbellsBytes);
  LogBar(Gpu, 'VRAM aperture (BAR 0)', Gpu^.VramBarPhysical, Gpu^.VramBarBytes);
end;

{ Maps the register BAR (the path to it checked by AmdGpu.PciPath). }
function MapRegisters(Gpu: PAmdGpu): Boolean;
var
  Command: Word;
begin
  Result := False;
  { The GOP had memory decoding on; keep it so (bus mastering is turned
    on by the stages that need it). The bridges forward the BAR. }
  Command := PciRead16(Gpu^.Pci, PciConfigurationCommand);
  if (Command and PciCommandMemorySpace) = 0 then
  begin
    AmdLog(Gpu, 'memory decoding was off; turning it on');
    PciWrite16(Gpu^.Pci, PciConfigurationCommand, Command or PciCommandMemorySpace);
  end;
  Gpu^.Registers := MapDeviceMemory(Gpu^.RegistersPhysical, Gpu^.RegistersBytes);
  if Gpu^.Registers = nil then
  begin
    AmdLog(Gpu, 'the register BAR could not be mapped');
    Exit;
  end;
  Result := True;
end;

{ Whether the bring-up goes on past Stage (logging why not). }
function GoesOnAfter(Gpu: PAmdGpu; Stage: LongInt): Boolean;
begin
  Gpu^.StageReached := Stage;
  Result := Gpu^.Options.LastStage > Stage;
  if not Result and not Gpu^.Options.StageGiven then
  begin
    AmdLog(Gpu, 'amdgpu.stage not given: stopping after stage 0, no register of the GPU is read and the ' +
      'firmware''s framebuffer stays (amdgpu.stage=1 reads them: the menu''s "AMD graphics: probe only")');
    Exit;
  end;
  if not Result then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('amdgpu.stage=');
    DebugWriteDecimal(Gpu^.Options.LastStage);
    DebugWrite(': stopping after stage ');
    DebugWriteDecimal(Stage);
    DebugWrite(' (');
    DebugWrite(AmdStageName(Stage));
    DebugWriteLine(') as asked; the firmware''s framebuffer stays');
    AmdLogEnd;
  end;
end;

procedure SayFailed(Gpu: PAmdGpu; Stage: LongInt);
begin
  Gpu^.FailedStage := Stage;
  AmdLogBegin(Gpu);
  DebugWrite('stage ');
  DebugWriteDecimal(Stage);
  DebugWrite(' (');
  DebugWrite(AmdStageName(Stage));
  DebugWriteLine(') failed; stopping here, the firmware''s framebuffer stays');
  AmdLogEnd;
end;

{ Stage 0: configuration space and ACPI only. False when the GPU is
  left alone; Verdict says whether it must be powered up first. }
function IdentifyFromConfiguration(Gpu: PAmdGpu; out Verdict: TAmdPathVerdict): Boolean;
begin
  AmdLog(Gpu, 'stage 0 (identify): configuration space and ACPI only');
  ReadBars(Gpu);
  Verdict := CheckAmdPciPath(Gpu, False);
  DescribeAmdPlatformPower(Gpu);
  LogAmdConsoleLocation(Gpu);
  Result := Verdict <> AmdPathUnreachable;
  if not Result then
    SayFailed(Gpu, AmdStageIdentify);
end;

procedure WaitForTheBootLog(Gpu: PAmdGpu);
begin
  AmdLog(Gpu, 'waiting (at most 30 s) for the boot log file, so the log of what follows reaches the disk');
  if WaitForBootLogFile(BootLogWaitMilliseconds) then
    AmdLog(Gpu, 'the boot log file is being written; going on')
  else
    AmdLog(Gpu, 'no boot log file (bootlog=off, no system volume, or it came too late); going on');
end;

{ Stages 2 to 4 of a discrete GPU; False when the bring-up stops. }
function RunDiscreteStages(Gpu: PAmdGpu): Boolean;
var
  PspUp: Boolean;
begin
  Result := False;
  AmdAnnounceStep(Gpu, 'stage 2 (common): bus mastering, HDP remapping, doorbells');
  if not StartAmdCommon(Gpu) then
  begin
    SayFailed(Gpu, AmdStageCommon);
    Exit;
  end;
  if not GoesOnAfter(Gpu, AmdStageCommon) then
    Exit;
  AmdLog(Gpu, 'stage 3 (interrupts): not written yet; the PSP is polled, going on');
  if not GoesOnAfter(Gpu, AmdStageInterrupts) then
    Exit;
  { The PSP's bootloader and the SMU's firmware expect the state the
    video BIOS's ASIC init leaves; a card the firmware did not post (a
    laptop's discrete GPU may be left so) is posted first, as
    amdgpu_device_init does when amdgpu_device_need_post says so. }
  if not Gpu^.AsicInitDone and not Gpu^.Integrated then
  begin
    AmdAnnounceStep(Gpu, 'posting the card: the video BIOS''s ASIC init through the AtomBIOS interpreter');
    PostAmdGpu(Gpu);
  end;
  if not Gpu^.AsicInitDone then
  begin
    AmdLog(Gpu, 'stage 4 (PSP) not run: ASIC init did not complete (or it cannot be told), and the PSP and ' +
      'the SMU are not given firmware on a card in an unknown state');
    SayFailed(Gpu, AmdStagePsp);
    PspUp := False;
  end
  else
  begin
    AmdAnnounceStep(Gpu, 'stage 4 (PSP): the secure OS, its ring, the TMR, the SMU firmware');
    PspUp := StartAmdPsp(Gpu);
    if not PspUp then
      SayFailed(Gpu, AmdStagePsp)
    else if not GoesOnAfter(Gpu, AmdStagePsp) then
      Exit;
  end;
  if PspUp then
    AmdLog(Gpu, 'stages 5 (SMU) and 6 (memory) are not written yet; going on to the display');
  Result := True;
end;

{ Stage 7: the GOP's pipes as a KMS device. The display needs neither
  the PSP nor the SMU yet: the GOP's pipes are taken as they are
  (AmdGpu.Kms). }
procedure RunDisplayStage(Gpu: PAmdGpu);
begin
  if (Gpu^.Options.LastStage < AmdStageDisplay) or not Gpu^.Options.DisplayEnabled then
  begin
    AmdLog(Gpu, 'the display is left alone (amdgpu.stage or amdgpu.display=off)');
    Exit;
  end;
  AmdAnnounceStep(Gpu, 'stage 7 (display): the GOP''s pipes as a KMS device');
  { The panel and monitors behind the AUX engines: their kinds, EDIDs and
    backlight control. }
  FindAmdSinks(Gpu);
  if Gpu^.Integrated then
    OpenAmdDmcub(Gpu);
  RegisterAmdBacklight(Gpu);
  if (Gpu^.VramWindow = nil) and (AmdLitPipeCount(Gpu) > 0) and not OpenVramWindow(Gpu) then
  begin
    SayFailed(Gpu, AmdStageDisplay);
    Exit;
  end;
  case StartAmdKms(Gpu) of
    AmdKmsFailed:
      begin
        SayFailed(Gpu, AmdStageDisplay);
        Exit;
      end;
    AmdKmsNoLitPipe:
      if AmdFirmwareFramebufferIsOurs(Gpu) then
        AmdLog(Gpu, 'stage 7 (display): the console is in this GPU''s VRAM but no pipe shows it; display left alone')
      else
        AmdLog(Gpu, 'stage 7 (display): this GPU drives no display (the console is another GPU''s, on a laptop the ' +
          'integrated one); display left alone, going on');
  end;
  Gpu^.StageReached := AmdStageDisplay;
  if Gpu^.Integrated then
    AmdLog(Gpu, 'an integrated GPU: no engines are started (display only); done')
  else
    AmdLog(Gpu, 'stage 8 (engines) is not written yet; done');
end;

{ The bring-up's stages, in order; each says what it does first. }
procedure RunStages(Gpu: PAmdGpu);
var
  Verdict: TAmdPathVerdict;
begin
  if not IdentifyFromConfiguration(Gpu, Verdict) or not GoesOnAfter(Gpu, AmdStageIdentify) then
    Exit;
  WaitForTheBootLog(Gpu);
  if Verdict = AmdPathPoweredDown then
  begin
    AmdAnnounceStep(Gpu, 'powering the GPU up: ACPI''s D0 power resources and _PS0, then PCI power state D0');
    if not PowerUpAmdGpu(Gpu) then
    begin
      SayFailed(Gpu, AmdStageProbe);
      Exit;
    end;
  end;
  AmdAnnounceStep(Gpu, 'stage 1 (probe): mapping the registers; the video BIOS, IP discovery, the display pipes ' +
    'read, nothing is changed');
  if not MapRegisters(Gpu) or not IdentifyAmdGpu(Gpu) then
  begin
    SayFailed(Gpu, AmdStageProbe);
    Exit;
  end;
  if not GoesOnAfter(Gpu, AmdStageProbe) then
    Exit;
  if Gpu^.Integrated then
    AmdLog(Gpu, 'stages 2 to 6 (bus interface, interrupts, PSP, SMU, memory) are the platform''s on an integrated ' +
      'GPU: not run')
  else if not RunDiscreteStages(Gpu) then
    Exit;
  RunDisplayStage(Gpu);
end;

{ The bring-up's thread; once it is done the driver may be stopped
  (AmdGpu.Removal). Its end is the kernel's, not the node's. }
procedure RunBringUp(Context: Pointer);
var
  Gpu: PAmdGpu;
begin
  Gpu := PAmdGpu(Context);
  RunStages(Gpu);
  EnterLedgerOwner(LedgerOwnerKernel);
  FullMemoryBarrier;
  Gpu^.BringUpRunning := False;
  EnableAmdRuntimePower(Gpu);
end;

procedure StartGpu(Node: PDeviceNode; Pci: PPciDevice; PciIndex: LongInt; FramebufferPhysical: QWord);
var
  Gpu: PAmdGpu;
begin
  Gpu := AllocateZeroedKernelMemory(SizeOf(TAmdGpu));
  if Gpu = nil then
    Exit;
  Gpu^.Pci := Pci;
  Gpu^.Node := Node;
  Gpu^.PciIndex := PciIndex;
  Gpu^.FirmwareFramebufferPhysical := FramebufferPhysical;
  Gpu^.MemoryIndexHigh := -1;
  InitializeSpinLock(Gpu^.IndexLock);
  MakeName(Gpu);
  ReadOptions(Gpu^.Options);
  AmdLogBegin(Gpu);
  DebugWrite('AMD GPU ');
  DebugWriteHex(Pci^.VendorId, 4);
  DebugWrite(':');
  DebugWriteHex(Pci^.DeviceId, 4);
  DebugWrite(' revision ');
  DebugWriteHex(Pci^.Revision, 2);
  DebugWrite(' (by its PCI id ');
  DebugWrite(AmdGenerationName(AmdGenerationOfDeviceId(Pci^.DeviceId)));
  DebugWrite('), running the stages up to ');
  DebugWriteDecimal(Gpu^.Options.LastStage);
  DebugWrite(' (');
  DebugWrite(AmdStageName(Gpu^.Options.LastStage));
  DebugWrite(')');
  if not Gpu^.Options.DisplayEnabled then
    DebugWrite(', display off');
  if not Gpu^.Options.EnginesEnabled then
    DebugWrite(', engines off');
  DebugWriteLine('');
  AmdLogEnd;
  Node^.DriverContext := Gpu;
  Gpu^.BringUpRunning := True;
  FullMemoryBarrier;
  if CreateSystemThread(@RunBringUp, Gpu, DefaultThreadPriority, 'AmdGpu', False, BringUpStackBytes) = nil then
  begin
    Gpu^.BringUpRunning := False;
    AmdLog(Gpu, 'no thread for the bring-up');
  end;
end;

{ "[amdgpu] AMD display device 1002:1681 on 0000:c4:00.0 is not a Navi
  2x, 3x or 4x or a Phoenix integrated GPU ...; left alone". }
procedure SayUnknownDevice(Pci: PPciDevice);
begin
  AmdLogBegin(nil);
  DebugWrite('AMD display device ');
  DebugWriteHex(Pci^.VendorId, 4);
  DebugWrite(':');
  DebugWriteHex(Pci^.DeviceId, 4);
  DebugWrite(' on ');
  DebugWriteHex(Pci^.Segment, 4);
  DebugWrite(':');
  DebugWriteHex(Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteHex(Pci^.FunctionNumber, 1);
  DebugWriteLine(' is not a Navi 2x, 3x or 4x or a Phoenix integrated GPU (an older chip or another integrated ' +
    'GPU); left alone');
  AmdLogEnd;
end;

var
  AmdGpuMatches: array[0..1] of TDeviceMatch;
  AmdGpuDescription: TDriverDescription;

function StartAmdGpu(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
begin
  Pci := PciOfNode(Node);
  if AmdGenerationOfDeviceId(Pci^.DeviceId) = AmdGenerationUnknown then
  begin
    SayUnknownDevice(Pci);
    SetNodeReason(Node, 'a GPU generation this driver does not know');
    Exit(DeviceStartDeclined);
  end;
  if not GraphicsDriverMayStart(GraphicsDriverAmd, Pci) then
  begin
    SetNodeReason(Node, 'left alone by the graphics options');
    Exit(DeviceStartDeclined);
  end;
  StartGpu(Node, Pci, PciDeviceIndexOf(Pci), FirmwareFramebuffer.PhysicalBase);
  Result := DeviceStartOk;
end;

procedure RegisterAmdGpuDriver;
begin
  AmdGpuMatches[0] := PciClassMatch(AmdVendorId, LongWord(PciClassDisplay) shl 16, $FF0000, nil);
  AmdGpuMatches[1] := EndOfMatches;
  RegisterPciDriver(AmdGpuDescription, 'amdgpu', @AmdGpuMatches[0], DeviceServiceDisplays, @StartAmdGpu);
  { amdgpu_pci_remove (AmdGpu.Removal). }
  AmdGpuDescription.NodeStopRefusal := @RefuseAmdGpuStop;
  AmdGpuDescription.StopDevice := @StopAmdGpu;
  AmdGpuDescription.RuntimeIdle := @AmdGpuRuntimeIdle;
  AmdGpuDescription.RuntimeSuspend := @AmdGpuRuntimeSuspend;
  AmdGpuDescription.RuntimeResume := @AmdGpuRuntimeResume;
  AmdGpuDescription.RemoveDevice := @RemoveAmdGpu;
end;

end.
