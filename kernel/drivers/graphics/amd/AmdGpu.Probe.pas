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
  Finding AMD GPUs and starting the driver on them (docs/Graphics.md,
  "The AMD driver", "Order of bring-up and options"): the PCI ids of the
  Navi 2x, Navi 3x and Navi 4x families (which chip it really is, IP
  discovery says; AmdGpu.ChipFamilies), the graphics options
  (gpu.disable=amdgpu, gpu.only, gpu=safe: Drivers.GraphicsOptions) and
  the driver's own (amdgpu.stage, amdgpu.display, amdgpu.gfx,
  amdgpu.verbose, amdgpu.dumpdiscovery), the BARs, and a thread per GPU
  that runs the bring-up's stages, so the boot never waits for a GPU.
  Until the display stage registers the card with the graphics
  framework, the firmware's framebuffer stays the console, whatever
  happens here.

  The PCI ids are Linux's (drivers/gpu/drm/amd/amdgpu/amdgpu_drv.c:
  CHIP_NAVY_FLOUNDER and its family's ranges; Navi 3x and 4x chips Linux
  takes by class and IP discovery). Another AMD display device (an
  integrated GPU such as Phoenix's, an older card) is named in the log
  and left alone.
}
unit AmdGpu.Probe;

{$mode objfpc}

interface

uses
  Boot.Information;

{ Starts the driver on every AMD GPU it knows that the graphics options
  allow. Returns at once: each GPU's bring-up runs on its own thread.
  Framebuffer is the firmware's (the console), to tell whether a GPU
  shows it. }
procedure StartAmdGpus(const Framebuffer: TFramebufferInformation);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Options,
  Kernel.SpinLock,
  Kernel.Threads,
  Processes.Thread,
  Io.Pci,
  Debug.Output,
  Drivers.GraphicsOptions,
  AmdGpu.ChipFamilies,
  AmdGpu.Device,
  AmdGpu.Log,
  AmdGpu.Identify,
  AmdGpu.Common,
  AmdGpu.Psp,
  AmdGpu.VramWindow,
  AmdGpu.Kms;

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
  PciCapabilityPowerManagement = 1;
  { The power management capability's control and status register. }
  PowerManagementControl = 4;
  AmdDefaultStage = AmdStageProbe;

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
  { Until the stages are known to work on the cards, a boot that does
    not ask runs the probe only (it changes nothing). }
  Options.LastStage := AmdDefaultStage;
  if GetKernelOptionNumber(OptionStage, Stage) and (Stage >= AmdStageProbe) and (Stage <= AmdLastStage) then
    Options.LastStage := Stage;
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

function MapBars(Gpu: PAmdGpu): Boolean;
var
  Bar: TPciBar;
begin
  Result := False;
  if not PciReadBar(Gpu^.Pci, RegistersBar, Bar) or Bar.IsIoPort or (Bar.PhysicalAddress = 0) or
     (Bar.SizeInBytes = 0) then
  begin
    AmdLog(Gpu, 'BAR 5 (the registers) is not set up; leaving the GPU alone');
    Exit;
  end;
  Gpu^.RegistersPhysical := Bar.PhysicalAddress;
  Gpu^.RegistersBytes := Bar.SizeInBytes;
  if PciReadBar(Gpu^.Pci, DoorbellsBar, Bar) and not Bar.IsIoPort then
  begin
    Gpu^.DoorbellsPhysical := Bar.PhysicalAddress;
    Gpu^.DoorbellsBytes := Bar.SizeInBytes;
  end;
  if PciReadBar(Gpu^.Pci, VramBar, Bar) and not Bar.IsIoPort then
  begin
    Gpu^.VramBarPhysical := Bar.PhysicalAddress;
    Gpu^.VramBarBytes := Bar.SizeInBytes;
  end;
  LogBar(Gpu, 'registers (BAR 5)', Gpu^.RegistersPhysical, Gpu^.RegistersBytes);
  LogBar(Gpu, 'doorbells (BAR 2)', Gpu^.DoorbellsPhysical, Gpu^.DoorbellsBytes);
  LogBar(Gpu, 'VRAM aperture (BAR 0)', Gpu^.VramBarPhysical, Gpu^.VramBarBytes);
  { The GOP had memory decoding on; keep it so (bus mastering is turned
    on by the stages that need it). }
  if (PciRead16(Gpu^.Pci, PciConfigurationCommand) and PciCommandMemorySpace) = 0 then
  begin
    AmdLog(Gpu, 'memory decoding was off; turning it on');
    PciEnableDevice(Gpu^.Pci, False);
  end;
  Gpu^.Registers := MapDeviceMemory(Gpu^.RegistersPhysical, Gpu^.RegistersBytes);
  if Gpu^.Registers = nil then
  begin
    AmdLog(Gpu, 'the register BAR could not be mapped');
    Exit;
  end;
  Result := True;
end;

{ The function's PCI power state: a laptop's firmware may leave a
  discrete GPU that drives no display in D3, where its registers read
  all ones. Only logged: the driver does not change it. }
procedure LogPowerState(Gpu: PAmdGpu);
var
  Capability: Word;
  State: Word;
begin
  Capability := FindPciCapability(Gpu^.Pci, PciCapabilityPowerManagement);
  if Capability = 0 then
    Exit;
  State := PciRead16(Gpu^.Pci, Capability + PowerManagementControl) and 3;
  AmdLogBegin(Gpu);
  DebugWrite('PCI power state D');
  DebugWriteDecimal(State);
  if State <> 0 then
    DebugWrite(': not D0, the registers will not answer (the firmware powered the GPU down)');
  DebugWriteLine('');
  AmdLogEnd;
end;

{ Whether the bring-up goes on past Stage (logging why not). }
function GoesOnAfter(Gpu: PAmdGpu; Stage: LongInt): Boolean;
begin
  Gpu^.StageReached := Stage;
  Result := Gpu^.Options.LastStage > Stage;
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

{ The bring-up's stages, in order; each says what it does first. }
procedure RunBringUp(Context: Pointer);
var
  Gpu: PAmdGpu;
  PspUp: Boolean;
begin
  Gpu := PAmdGpu(Context);
  AmdAnnounceStep(Gpu, 'stage 1 (probe): identifying the GPU, nothing is changed');
  if not IdentifyAmdGpu(Gpu) then
  begin
    SayFailed(Gpu, AmdStageProbe);
    Exit;
  end;
  if not GoesOnAfter(Gpu, AmdStageProbe) then
    Exit;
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
  AmdAnnounceStep(Gpu, 'stage 4 (PSP): the secure OS, its ring, the TMR, the SMU firmware');
  PspUp := StartAmdPsp(Gpu);
  if not PspUp then
    SayFailed(Gpu, AmdStagePsp)
  else if not GoesOnAfter(Gpu, AmdStagePsp) then
    Exit;
  if PspUp then
    AmdLog(Gpu, 'stages 5 (SMU) and 6 (memory) are not written yet; going on to the display');
  { The display needs neither the PSP nor the SMU yet: the GOP's pipes
    are taken as they are (AmdGpu.Kms). }
  if (Gpu^.Options.LastStage < AmdStageDisplay) or not Gpu^.Options.DisplayEnabled then
  begin
    AmdLog(Gpu, 'the display is left alone (amdgpu.stage or amdgpu.display=off)');
    Exit;
  end;
  AmdAnnounceStep(Gpu, 'stage 7 (display): the GOP''s pipes as a KMS device');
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
  AmdLog(Gpu, 'stage 8 (engines) is not written yet; done');
end;

procedure StartGpu(Pci: PPciDevice; FramebufferPhysical: QWord);
var
  Gpu: PAmdGpu;
begin
  Gpu := AllocateZeroedKernelMemory(SizeOf(TAmdGpu));
  if Gpu = nil then
    Exit;
  Gpu^.Pci := Pci;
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
  LogPowerState(Gpu);
  if not MapBars(Gpu) then
    Exit;
  if CreateSystemThread(@RunBringUp, Gpu, DefaultThreadPriority, 'AmdGpu', False) = nil then
    AmdLog(Gpu, 'no thread for the bring-up');
end;

{ "[amdgpu] AMD display device 1002:15bf on 0000:c4:00.0 is not a
  discrete Navi 2x, 3x or 4x; left alone". }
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
  DebugWriteLine(' is not a discrete Navi 2x, 3x or 4x (an integrated GPU such as Phoenix''s, or an older chip); ' +
    'left alone');
  AmdLogEnd;
end;

procedure StartAmdGpus(const Framebuffer: TFramebufferInformation);
var
  Index: LongInt;
  Pci: PPciDevice;
begin
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Pci := PciDeviceAt(Index);
    if (Pci^.VendorId <> AmdVendorId) or (Pci^.ClassCode <> PciClassDisplay) then
      Continue;
    if AmdGenerationOfDeviceId(Pci^.DeviceId) = AmdGenerationUnknown then
    begin
      SayUnknownDevice(Pci);
      Continue;
    end;
    if not GraphicsDriverMayStart(GraphicsDriverAmd, Pci) then
      Continue;
    StartGpu(Pci, Framebuffer.PhysicalBase);
  end;
end;

end.
