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
  The AMD driver's first stage (docs/architecture/amd-graphics.md, "Order of bring-up and
  options", step 1): what the GPU is, read without changing anything -
  the video BIOS, IP discovery and the versions of its blocks (which
  pick the generation's routines, or refuse a chip the driver has none
  for), whether the card is posted, where VRAM is in the GPU's address
  space, and the display pipes the GOP lit (their timing, size, pitch,
  format and the address they scan out), which the display stage takes
  over. Everything is logged.

  The choice of routines by IP version follows Linux's
  amdgpu_discovery_set_ip_blocks (drivers/gpu/drm/amd/amdgpu/
  amdgpu_discovery.c; AmdGpu.ChipFamilies), the VRAM location the
  vram_gtt_location of gmc_v10_0, gmc_v11_0 and gmc_v12_0 with the
  MMHUBs' get_fb_location (AmdGpu.VramLocation), whether the card is
  posted amdgpu_device_need_post (amdgpu_device.c), the pipes the
  registers Linux's gmc_v10_0_get_vbios_fb_size and DC's hubp and optc
  read (AmdGpu.DisplayRegisters) (all MIT, see AmdGpu.Discovery for the
  notice).
}
unit AmdGpu.Identify;

{$mode objfpc}

interface

uses
  AmdGpu.Discovery,
  AmdGpu.Device;

{ Stage 1. False (logged) when the GPU is not one the driver can go on
  with. }
function IdentifyAmdGpu(Gpu: PAmdGpu): Boolean;

{ Without a word in the log: parses Gpu^.DiscoveryRaw into
  Gpu^.Discovery, takes the IP versions and the generation, and, for a
  generation the driver knows, VRAM's place and the display pipes. }
function ClassifyAmdGpu(Gpu: PAmdGpu; out Parsed: TAmdDiscoveryResult): Boolean;

{ The pipes the firmware left on. }
function AmdLitPipeCount(Gpu: PAmdGpu): LongInt;

{ Where the console is: in this GPU's VRAM or another's. }
procedure LogAmdConsoleLocation(Gpu: PAmdGpu);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Debug.Output,
  AmdGpu.RegisterTypes,
  AmdGpu.DiscoveryRead,
  AmdGpu.VideoBios,
  AmdGpu.Registers,
  AmdGpu.Log,
  AmdGpu.ChipFamilies,
  AmdGpu.AtomTables,
  AmdGpu.VramLocation,
  AmdGpu.DisplayRegisters;

const
  { Bytes of a line of the hex dump of amdgpu.dumpdiscovery. }
  DumpLineBytes = 32;

procedure LogEntries(Gpu: PAmdGpu);
var
  Index: LongInt;
  Segment: LongInt;
  Entry: ^TAmdDiscoveryEntry;
  Name: PChar;
begin
  AmdLogBegin(Gpu);
  DebugWrite('IP discovery: binary v');
  DebugWriteDecimal(Gpu^.Discovery^.BinaryVersionMajor);
  DebugWrite('.');
  DebugWriteDecimal(Gpu^.Discovery^.BinaryVersionMinor);
  DebugWrite(', table v');
  DebugWriteDecimal(Gpu^.Discovery^.TableVersion);
  DebugWrite(', ');
  DebugWriteDecimal(Gpu^.Discovery^.DieCount);
  DebugWrite(' die(s), ');
  DebugWriteDecimal(Gpu^.Discovery^.EntryCount);
  DebugWrite(' IP entries');
  if Gpu^.Discovery^.Uses64BitBases then
    DebugWrite(', 64-bit bases');
  if Gpu^.Discovery^.EntriesSkipped > 0 then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Gpu^.Discovery^.EntriesSkipped);
    DebugWrite(' more not kept');
  end;
  DebugWriteLine('');
  AmdLogEnd;
  for Index := 0 to Gpu^.Discovery^.EntryCount - 1 do
  begin
    Entry := @Gpu^.Discovery^.Entries[Index];
    AmdLogBegin(Gpu);
    DebugWrite('  ');
    Name := AmdHardwareIdName(Entry^.HardwareId);
    if Name <> nil then
      DebugWrite(Name)
    else
    begin
      DebugWrite('hw id ');
      DebugWriteDecimal(Entry^.HardwareId);
    end;
    DebugWrite(' #');
    DebugWriteDecimal(Entry^.Instance);
    DebugWrite(' v');
    DebugWriteDecimal(Entry^.Major);
    DebugWrite('.');
    DebugWriteDecimal(Entry^.Minor);
    DebugWrite('.');
    DebugWriteDecimal(Entry^.Revision);
    if (Entry^.Variant <> 0) or (Entry^.SubRevision <> 0) then
    begin
      DebugWrite(' (variant ');
      DebugWriteDecimal(Entry^.Variant);
      DebugWrite(', sub-revision ');
      DebugWriteDecimal(Entry^.SubRevision);
      DebugWrite(')');
    end;
    if Entry^.Harvest <> 0 then
      DebugWrite(' harvested');
    DebugWrite(':');
    for Segment := 0 to Entry^.SegmentCount - 1 do
    begin
      DebugWrite(' 0x');
      DebugWriteHex(Entry^.Segments[Segment], 1);
    end;
    DebugWriteLine('');
    AmdLogEnd;
  end;
end;

procedure LogGcInfo(Gpu: PAmdGpu);
var
  Info: ^TAmdGcInfo;
begin
  if not Gpu^.Discovery^.HasGcInfo then
  begin
    AmdLog(Gpu, 'IP discovery has no GC table');
    Exit;
  end;
  Info := @Gpu^.Discovery^.GcInfo;
  AmdLogBegin(Gpu);
  DebugWrite('GC table v');
  DebugWriteDecimal(Info^.VersionMajor);
  DebugWrite('.');
  DebugWriteDecimal(Info^.VersionMinor);
  DebugWrite(': ');
  DebugWriteDecimal(Info^.ShaderEngines);
  DebugWrite(' shader engines x ');
  DebugWriteDecimal(Info^.ShaderArraysPerEngine);
  DebugWrite(' arrays x ');
  DebugWriteDecimal(Info^.ComputeUnitsPerShaderArray);
  DebugWrite(' compute units, ');
  DebugWriteDecimal(Info^.RenderBackendsPerEngine);
  DebugWrite(' render backends an engine, wave ');
  DebugWriteDecimal(Info^.WaveSize);
  DebugWrite(', LDS ');
  DebugWriteDecimal(Info^.LdsSize);
  DebugWrite(', ');
  DebugWriteDecimal(Info^.TextureChannelCaches);
  DebugWriteLine(' GL2 channels');
  AmdLogEnd;
end;

procedure DumpDiscovery(Gpu: PAmdGpu);
var
  Offset: LongWord;
  Index: LongWord;
  Bytes: LongWord;
begin
  Bytes := Gpu^.Discovery^.BinarySize;
  if (Bytes = 0) or (Bytes > Gpu^.DiscoveryRawBytes) then
    Bytes := Gpu^.DiscoveryRawBytes;
  Offset := 0;
  while Offset < Bytes do
  begin
    AmdLogBegin(Gpu);
    DebugWrite('discovery ');
    DebugWriteHex(Offset, 4);
    DebugWrite(':');
    Index := 0;
    while (Index < DumpLineBytes) and (Offset + Index < Bytes) do
    begin
      DebugWrite(' ');
      DebugWriteHex(Gpu^.DiscoveryRaw[Offset + Index], 2);
      Inc(Index);
    end;
    DebugWriteLine('');
    AmdLogEnd;
    Offset := Offset + DumpLineBytes;
  end;
end;

{ An integrated GPU by its PCI id must be one by its GC version too, and
  the other way round: the routines differ (memory, PSP, SMU). }
function GenerationMatchesDeviceId(Gpu: PAmdGpu): Boolean;
begin
  Result := AmdGenerationIsIntegrated(Gpu^.Generation) =
    AmdGenerationIsIntegrated(AmdGenerationOfDeviceId(Gpu^.Pci^.DeviceId));
end;

procedure LogGeneration(Gpu: PAmdGpu);
var
  ChipName: PChar;
begin
  AmdLogBegin(Gpu);
  DebugWrite('GC ');
  AmdWriteIpVersion(Gpu^.GcVersion);
  DebugWrite(', DCN ');
  AmdWriteIpVersion(Gpu^.DcnVersion);
  DebugWrite(', PSP ');
  AmdWriteIpVersion(Gpu^.Mp0Version);
  DebugWrite(', SMU ');
  AmdWriteIpVersion(Gpu^.Mp1Version);
  DebugWrite(', NBIO ');
  AmdWriteIpVersion(Gpu^.NbioVersion);
  DebugWrite(', MMHUB ');
  AmdWriteIpVersion(Gpu^.MmhubVersion);
  DebugWrite(', OSSSYS ');
  AmdWriteIpVersion(Gpu^.OsssysVersion);
  DebugWrite(', HDP ');
  AmdWriteIpVersion(Gpu^.HdpVersion);
  DebugWrite(', SDMA ');
  AmdWriteIpVersion(Gpu^.SdmaVersion);
  DebugWrite(', VCN ');
  AmdWriteIpVersion(Gpu^.VcnVersion);
  DebugWrite(': ');
  DebugWrite(AmdGenerationName(Gpu^.Generation));
  ChipName := AmdChipName(Gpu^.GcVersion);
  if (Gpu^.Generation <> AmdGenerationUnknown) and (ChipName <> nil) then
  begin
    DebugWrite(', ');
    DebugWrite(ChipName);
  end;
  DebugWriteLine('');
  AmdLogEnd;
  if Gpu^.Generation = AmdGenerationUnknown then
    AmdLog(Gpu, 'the driver has routines for GC 10.3 (Navi 2x), GC 11.0.0/11.0.2/11.0.3 (Navi 3x), GC 11.0.1/11.0.4 ' +
      '(Phoenix, display only) and GC 12.0 (Navi 4x) only; stopping')
  else if not GenerationMatchesDeviceId(Gpu) then
    AmdLog(Gpu, 'IP discovery and the PCI id disagree on whether this is an integrated GPU; stopping')
  else if not AmdIsChipWrittenFor(Gpu^.GcVersion) then
    AmdLog(Gpu, 'a sibling of the chips the driver was written for (GC 10.3.2, 11.0.0, 11.0.1, 11.0.2, 11.0.3, ' +
      '12.0.1): untested');
  if Gpu^.Integrated then
    AmdLog(Gpu, 'an integrated GPU: its memory is a carve-out of system memory and its PSP and SMU are the ' +
      'processor''s; the driver drives its display only');
end;

procedure TakeVersions(Gpu: PAmdGpu);
var
  Discovery: ^TAmdDiscovery;
begin
  Discovery := Gpu^.Discovery;
  Gpu^.GcVersion := AmdIpVersionOf(Discovery^, AmdIpGc);
  Gpu^.DcnVersion := AmdIpVersionOf(Discovery^, AmdIpDcn);
  Gpu^.NbioVersion := AmdIpVersionOf(Discovery^, AmdIpNbio);
  Gpu^.Mp0Version := AmdIpVersionOf(Discovery^, AmdIpMp0);
  Gpu^.Mp1Version := AmdIpVersionOf(Discovery^, AmdIpMp1);
  Gpu^.MmhubVersion := AmdIpVersionOf(Discovery^, AmdIpMmhub);
  Gpu^.OsssysVersion := AmdIpVersionOf(Discovery^, AmdIpOsssys);
  Gpu^.SdmaVersion := AmdIpVersionOf(Discovery^, AmdIpSdma0);
  Gpu^.HdpVersion := AmdIpVersionOf(Discovery^, AmdIpHdp);
  Gpu^.VcnVersion := AmdIpVersionOf(Discovery^, AmdIpVcn);
end;

{ The MMHUBs' get_fb_location and get_mc_fb_offset, through
  AmdGpu.VramLocation. }
procedure ReadVramLocation(Gpu: PAmdGpu);
var
  Registers: TAmdMmhubRegisters;
  Location: TAmdVramLocation;
begin
  if not ChooseAmdMmhubRegisters(Gpu^.Generation, Gpu^.MmhubVersion, Registers) then
    Exit;
  ComputeAmdVramLocation(Registers, ReadIpRegister(Gpu, AmdIpMmhub, Registers.FbLocationBase),
    ReadIpRegister(Gpu, AmdIpMmhub, Registers.FbLocationTop), ReadIpRegister(Gpu, AmdIpMmhub, Registers.FbOffset),
    Gpu^.VramBytes, Location);
  Gpu^.VramMcBase := Location.McBase;
  Gpu^.VramMcTop := Location.McTop;
  Gpu^.VramBaseOffset := Location.BaseOffset;
  Gpu^.VramCpuPhysical := Gpu^.VramBarPhysical;
  Gpu^.VramCpuBytes := Gpu^.VramBarBytes;
  if Gpu^.Integrated and (Location.BaseOffset <> 0) and (Gpu^.VramBytes <> 0) then
  begin
    { The carve-out, where the memory controller puts VRAM. }
    Gpu^.VramCpuPhysical := Location.BaseOffset;
    Gpu^.VramCpuBytes := Gpu^.VramBytes;
    AmdLogBegin(Gpu);
    DebugWrite('the carve-out (its VRAM) at physical 0x');
    DebugWriteHex(Location.BaseOffset, 1);
    DebugWrite(', ');
    DebugWriteDecimal(Gpu^.VramBytes shr 20);
    DebugWriteLine(' MiB: the processor reaches it there, not through BAR 0');
    AmdLogEnd;
  end;
end;

procedure ReadPipe(Gpu: PAmdGpu; Pipe: LongInt; var State: TAmdPipeState);
var
  Registers: ^TAmdDcnPipeRegisters;
  Control: LongWord;
  Viewport: LongWord;
begin
  Registers := @Gpu^.Dcn.Pipes[Pipe];
  ZeroMemory(@State, SizeOf(State));
  Control := ReadIpRegister(Gpu, AmdIpDcn, Registers^.OtgControl);
  { A display block that is powered down reads all ones: off. }
  State.Enabled := (Control <> AmdUnreachableValue) and (GetRegisterField(Control, Gpu^.Dcn.OtgMasterEnable) <> 0);
  { The HUBP of a pipe whose timing generator is off may be power gated:
    it is not read (DC itself reads only the OTG of every pipe before
    it powers the pipes up). }
  if not State.Enabled then
    Exit;
  State.HorizontalTotal := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, Registers^.OtgHorizontalTotal),
    Gpu^.Dcn.HorizontalTotal) + 1;
  State.VerticalTotal := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, Registers^.OtgVerticalTotal),
    Gpu^.Dcn.VerticalTotal) + 1;
  Viewport := ReadIpRegister(Gpu, AmdIpDcn, Registers^.ViewportDimension);
  State.Width := GetRegisterField(Viewport, Gpu^.Dcn.ViewportWidth);
  State.Height := GetRegisterField(Viewport, Gpu^.Dcn.ViewportHeight);
  State.Pitch := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, Registers^.SurfacePitch), Gpu^.Dcn.Pitch) + 1;
  State.PixelFormat := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, Registers^.SurfaceConfig),
    Gpu^.Dcn.PixelFormat);
  State.SurfaceAddress := (QWord(ReadIpRegister(Gpu, AmdIpDcn, Registers^.SurfaceAddressHigh) and $FFFF) shl 32) or
    ReadIpRegister(Gpu, AmdIpDcn, Registers^.SurfaceAddress);
end;

{ Reads the display pipes into Gpu^.Pipes. }
procedure ReadDisplayPipes(Gpu: PAmdGpu);
var
  Pipe: LongInt;
begin
  Gpu^.PipeCount := 0;
  Gpu^.HasDcn := False;
  if (Gpu^.Discovery = nil) or not Gpu^.Discovery^.Blocks[AmdIpDcn, 0].Present or
     Gpu^.Discovery^.DisplayHarvested then
    Exit;
  if not ChooseAmdDcnRegisters(Gpu^.Generation, Gpu^.DcnVersion, Gpu^.Dcn) then
    Exit;
  Gpu^.HasDcn := True;
  for Pipe := 0 to Gpu^.Dcn.PipeCount - 1 do
    ReadPipe(Gpu, Pipe, Gpu^.Pipes[Pipe]);
  Gpu^.PipeCount := Gpu^.Dcn.PipeCount;
end;

{ amdgpu_device_need_post through amdgpu_atombios_scratch_need_asic_init:
  whether the firmware ran the video BIOS's ASIC init. A laptop's
  firmware may leave a GPU that drives no display unposted, and this
  driver has no ATOM interpreter to post it. }
procedure LogAsicInit(Gpu: PAmdGpu);
var
  Scratch: LongWord;
begin
  if not Gpu^.HasAtom or (Gpu^.Atom.BiosScratchStart = 0) then
  begin
    AmdLog(Gpu, 'ASIC init: unknown (the video BIOS names no BIOS_SCRATCH registers)');
    Exit;
  end;
  Scratch := ReadRegisterDword(Gpu, Gpu^.Atom.BiosScratchStart + 7);
  AmdLogBegin(Gpu);
  DebugWrite('ASIC init ');
  if Scratch = AmdUnreachableValue then
    DebugWrite('unknown')
  else if (Scratch and AtomScratch7AsicInitComplete) <> 0 then
  begin
    Gpu^.AsicInitDone := True;
    DebugWrite('done by the firmware');
  end
  else
    DebugWrite('NOT done by the firmware (Linux would post the card; this driver cannot)');
  DebugWrite(' (BIOS_SCRATCH_7 at dword 0x');
  DebugWriteHex(Gpu^.Atom.BiosScratchStart + 7, 1);
  DebugWrite(' = 0x');
  DebugWriteHex(Scratch, 8);
  DebugWriteLine(')');
  AmdLogEnd;
end;

{ Whether the console is this GPU's: the firmware's framebuffer inside
  BAR 0. On a laptop whose dGPU drives no display it is the integrated
  GPU's. }
procedure LogAmdConsoleLocation(Gpu: PAmdGpu);
begin
  AmdLogBegin(Gpu);
  if Gpu^.FirmwareFramebufferPhysical = 0 then
    DebugWriteLine('the firmware gave no framebuffer')
  else
  begin
    DebugWrite('the firmware''s framebuffer (the console) at 0x');
    DebugWriteHex(Gpu^.FirmwareFramebufferPhysical, 1);
    if AmdFirmwareFramebufferIsOurs(Gpu) then
      DebugWriteLine(' is in this GPU''s VRAM')
    else
      DebugWriteLine(' is not in this GPU''s VRAM: another GPU shows the console (on a laptop, the integrated one)');
  end;
  AmdLogEnd;
end;

{ Whether the display microcontroller runs (the firmware's display
  driver may have started it) and, where the DCN has it, the boot status
  its firmware writes (dmub_dcn31_get_fw_boot_status: bit 0 the firmware
  runs, bit 1 its mailbox is ready, bit 2 its initialization is done). }
procedure LogDmcub(Gpu: PAmdGpu);
var
  Control: LongWord;
begin
  Control := ReadIpRegister(Gpu, AmdIpDcn, Gpu^.Dcn.DmcubControl);
  AmdLogBegin(Gpu);
  DebugWrite('DMCUB ');
  if Control = AmdUnreachableValue then
    DebugWrite('control reads all ones (the display block is powered down)')
  else if GetRegisterField(Control, Gpu^.Dcn.DmcubEnable) <> 0 then
    DebugWrite('enabled (the firmware''s display driver started it)')
  else
    DebugWrite('not running');
  if Gpu^.Dcn.DmcubBootStatus.Offset <> 0 then
  begin
    DebugWrite(', boot status 0x');
    DebugWriteHex(ReadIpRegister(Gpu, AmdIpDcn, Gpu^.Dcn.DmcubBootStatus), 8);
  end;
  DebugWriteLine('');
  AmdLogEnd;
end;

function AmdLitPipeCount(Gpu: PAmdGpu): LongInt;
var
  Pipe: LongInt;
begin
  Result := 0;
  for Pipe := 0 to Gpu^.PipeCount - 1 do
    if Gpu^.Pipes[Pipe].Enabled then
      Inc(Result);
end;

procedure LogPipes(Gpu: PAmdGpu);
var
  Pipe: LongInt;
  State: ^TAmdPipeState;
begin
  for Pipe := 0 to Gpu^.PipeCount - 1 do
  begin
    State := @Gpu^.Pipes[Pipe];
    AmdLogBegin(Gpu);
    DebugWrite('display pipe ');
    DebugWriteDecimal(Pipe);
    if not State^.Enabled then
    begin
      DebugWriteLine(': off');
      AmdLogEnd;
      Continue;
    end;
    DebugWrite(': on, ');
    DebugWriteDecimal(State^.Width);
    DebugWrite('x');
    DebugWriteDecimal(State^.Height);
    DebugWrite(' of ');
    DebugWriteDecimal(State^.HorizontalTotal);
    DebugWrite('x');
    DebugWriteDecimal(State^.VerticalTotal);
    DebugWrite(', pitch ');
    DebugWriteDecimal(State^.Pitch);
    DebugWrite(' pixels, format ');
    DebugWriteDecimal(State^.PixelFormat);
    DebugWrite(', scanning out MC 0x');
    DebugWriteHex(State^.SurfaceAddress, 1);
    if (State^.SurfaceAddress >= Gpu^.VramMcBase) and (State^.SurfaceAddress <= Gpu^.VramMcTop) then
    begin
      DebugWrite(' (VRAM offset 0x');
      DebugWriteHex(State^.SurfaceAddress - Gpu^.VramMcBase, 1);
      DebugWrite(')');
    end;
    DebugWriteLine('');
    AmdLogEnd;
  end;
end;

function ClassifyAmdGpu(Gpu: PAmdGpu; out Parsed: TAmdDiscoveryResult): Boolean;
begin
  Result := False;
  Parsed := DiscoveryTooSmall;
  if Gpu^.DiscoveryRaw = nil then
    Exit;
  if Gpu^.Discovery = nil then
    Gpu^.Discovery := AllocateZeroedKernelMemory(SizeOf(TAmdDiscovery));
  if Gpu^.Discovery = nil then
    Exit;
  Parsed := ParseAmdDiscovery(Gpu^.DiscoveryRaw, Gpu^.DiscoveryRawBytes, Gpu^.Discovery^);
  if Parsed <> DiscoveryParsed then
    Exit;
  TakeVersions(Gpu);
  Gpu^.Generation := AmdGenerationOfGc(Gpu^.GcVersion);
  Gpu^.Integrated := AmdGenerationIsIntegrated(Gpu^.Generation);
  if (Gpu^.Generation = AmdGenerationUnknown) or not GenerationMatchesDeviceId(Gpu) then
    Exit;
  ReadVramLocation(Gpu);
  ReadDisplayPipes(Gpu);
  Result := True;
end;

function IdentifyAmdGpu(Gpu: PAmdGpu): Boolean;
var
  Parsed: TAmdDiscoveryResult;
begin
  AmdAnnounceStep(Gpu, 'probe: the video BIOS (VFCT, ATRM, the ROM BAR of the console''s GPU)');
  FetchVideoBios(Gpu, False);
  AmdAnnounceStep(Gpu, 'probe: the first register reads (C2PMSG_33, RCC_CONFIG_MEMSIZE), then IP discovery ' +
    'through the MM_INDEX window');
  if not ReadDiscoveryBinary(Gpu, False) then
    Exit(False);
  AmdAnnounceStep(Gpu, 'probe: the memory hub''s VRAM registers and the display pipes'' timing generators');
  Result := ClassifyAmdGpu(Gpu, Parsed);
  if Gpu^.Options.DumpDiscovery and (Gpu^.Discovery <> nil) then
    DumpDiscovery(Gpu);
  if Parsed <> DiscoveryParsed then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('the IP discovery binary is refused: ');
    DebugWriteLine(AmdDiscoveryResultText(Parsed));
    AmdLogEnd;
    Exit(False);
  end;
  LogEntries(Gpu);
  LogGcInfo(Gpu);
  AmdLogBegin(Gpu);
  DebugWrite('VRAM ');
  DebugWriteDecimal(Gpu^.VramBytes shr 20);
  DebugWrite(' MiB, the CPU sees ');
  DebugWriteDecimal(Gpu^.VramBarBytes shr 20);
  DebugWrite(' MiB of it through BAR 0');
  if Gpu^.VramBarBytes >= Gpu^.VramBytes then
    DebugWrite(' (all of it: the firmware resized the BAR)');
  DebugWriteLine('');
  AmdLogEnd;
  LogGeneration(Gpu);
  if not Result then
    Exit;
  AmdLogBegin(Gpu);
  DebugWrite('VRAM at MC 0x');
  DebugWriteHex(Gpu^.VramMcBase, 1);
  DebugWrite(' - 0x');
  DebugWriteHex(Gpu^.VramMcTop, 1);
  DebugWrite(', physical base 0x');
  DebugWriteHex(Gpu^.VramBaseOffset, 1);
  DebugWriteLine('');
  AmdLogEnd;
  LogAsicInit(Gpu);
  if Gpu^.HasDcn then
  begin
    AmdLogBegin(Gpu);
    DebugWrite(Gpu^.Dcn.Name);
    DebugWrite(': ');
    DebugWriteDecimal(Gpu^.Dcn.PipeCount);
    DebugWrite(' pipes, ');
    DebugWriteDecimal(AmdLitPipeCount(Gpu));
    DebugWriteLine(' lit by the firmware');
    AmdLogEnd;
    LogDmcub(Gpu);
  end
  else
    AmdLog(Gpu, 'no display block the driver knows (DCN absent or harvested)');
  LogPipes(Gpu);
end;

end.
