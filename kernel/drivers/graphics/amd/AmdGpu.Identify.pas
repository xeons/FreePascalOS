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
  The AMD driver's first stage (docs/Graphics.md, "Order of bring-up and
  options", step 1): what the GPU is, read without changing anything -
  the video BIOS, IP discovery and the versions of its blocks (which
  pick the generation's routines, or refuse a chip the driver has none
  for), whether the card is posted, where VRAM is in the GPU's address
  space, and the display pipes the GOP lit (their timing, size, pitch,
  format and the address they scan out), which the display stage takes
  over. Everything is logged.

  The choice of routines by IP version follows Linux's
  amdgpu_discovery_set_ip_blocks (drivers/gpu/drm/amd/amdgpu/
  amdgpu_discovery.c), the VRAM location gmc_v10_0_vram_gtt_location
  and gmc_v12_0_vram_gtt_location with mmhub_v2_0_get_fb_location and
  mmhub_v4_1_0_get_fb_location, the pipes the registers Linux's
  gmc_v10_0_get_vbios_fb_size and DC's hubp/optc read (all MIT, see
  AmdGpu.Discovery for the notice).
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

implementation

uses
  Memory.KernelHeap,
  Debug.Output,
  AmdGpu.RegisterTypes,
  AmdGpu.DiscoveryRead,
  AmdGpu.VideoBios,
  AmdGpu.Registers,
  AmdGpu.Log,
  AmdGpu.Reg.Mmhub200,
  AmdGpu.Reg.Mmhub410,
  AmdGpu.Reg.Dcn302,
  AmdGpu.Reg.Dcn410;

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

{ The routines' generation from the IP versions. }
procedure ChooseGeneration(Gpu: PAmdGpu);
var
  Gc: LongWord;
begin
  Gc := AmdIpVersionBase(Gpu^.GcVersion);
  if (AmdIpMajor(Gc) = 10) and (AmdIpMinor(Gc) = 3) then
    Gpu^.Generation := AmdGenerationNavi2x
  else if (AmdIpMajor(Gc) = 12) and (AmdIpMinor(Gc) = 0) then
    Gpu^.Generation := AmdGenerationNavi4x
  else
    Gpu^.Generation := AmdGenerationUnknown;
end;

procedure LogGeneration(Gpu: PAmdGpu);
var
  Gc: LongWord;
begin
  Gc := AmdIpVersionBase(Gpu^.GcVersion);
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
  DebugWrite(', SDMA ');
  AmdWriteIpVersion(Gpu^.SdmaVersion);
  DebugWrite(': ');
  DebugWriteLine(AmdGenerationName(Gpu^.Generation));
  AmdLogEnd;
  if Gpu^.Generation = AmdGenerationUnknown then
    AmdLog(Gpu, 'the driver has routines for GC 10.3 (Navi 2x) and GC 12.0 (Navi 4x) only; stopping')
  else if (Gc <> AmdIpVersion(10, 3, 2)) and (Gc <> AmdIpVersion(12, 0, 1)) then
    AmdLog(Gpu, 'a sibling of the chips the driver was written for (GC 10.3.2, 12.0.1): untested');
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
end;

{ mmhub_v2_0_get_fb_location, mmhub_v4_1_0_get_fb_location: FB_BASE and
  FB_TOP are in 16 MiB units. }
procedure ReadVramLocation(Gpu: PAmdGpu);
var
  Base: LongWord;
  Top: LongWord;
  Offset: LongWord;
begin
  if Gpu^.Generation = AmdGenerationNavi2x then
  begin
    Base := GetRegisterField(ReadIpRegister(Gpu, AmdIpMmhub, AmdGpu.Reg.Mmhub200.RegMmmcVmFbLocationBase),
      AmdGpu.Reg.Mmhub200.FieldMmmcVmFbLocationBaseFbBase);
    Top := GetRegisterField(ReadIpRegister(Gpu, AmdIpMmhub, AmdGpu.Reg.Mmhub200.RegMmmcVmFbLocationTop),
      AmdGpu.Reg.Mmhub200.FieldMmmcVmFbLocationTopFbTop);
    Offset := GetRegisterField(ReadIpRegister(Gpu, AmdIpMmhub, AmdGpu.Reg.Mmhub200.RegMmmcVmFbOffset),
      AmdGpu.Reg.Mmhub200.FieldMmmcVmFbOffsetFbOffset);
  end
  else
  begin
    Base := GetRegisterField(ReadIpRegister(Gpu, AmdIpMmhub, AmdGpu.Reg.Mmhub410.RegMmmcVmFbLocationBase),
      AmdGpu.Reg.Mmhub410.FieldMmmcVmFbLocationBaseFbBase);
    Top := GetRegisterField(ReadIpRegister(Gpu, AmdIpMmhub, AmdGpu.Reg.Mmhub410.RegMmmcVmFbLocationTop),
      AmdGpu.Reg.Mmhub410.FieldMmmcVmFbLocationTopFbTop);
    Offset := GetRegisterField(ReadIpRegister(Gpu, AmdIpMmhub, AmdGpu.Reg.Mmhub410.RegMmmcVmFbOffset),
      AmdGpu.Reg.Mmhub410.FieldMmmcVmFbOffsetFbOffset);
  end;
  Gpu^.VramBaseOffset := QWord(Offset) shl 24;
  Gpu^.VramMcBase := QWord(Base) shl 24;
  Gpu^.VramMcTop := (QWord(Top) shl 24) or $FFFFFF;
end;

procedure ReadPipe302(Gpu: PAmdGpu; Pipe: LongInt; var State: TAmdPipeState);
var
  Viewport: LongWord;
begin
  State.Enabled := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn302.RegOtgOtgControl[Pipe]),
    AmdGpu.Reg.Dcn302.FieldOtgOtgControlOtgMasterEn) <> 0;
  State.HorizontalTotal := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn302.RegOtgOtgHTotal[Pipe]),
    AmdGpu.Reg.Dcn302.FieldOtgOtgHTotalOtgHTotal) + 1;
  State.VerticalTotal := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn302.RegOtgOtgVTotal[Pipe]),
    AmdGpu.Reg.Dcn302.FieldOtgOtgVTotalOtgVTotal) + 1;
  Viewport := ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn302.RegHubpDcsurfPriViewportDimension[Pipe]);
  State.Width := GetRegisterField(Viewport, AmdGpu.Reg.Dcn302.FieldHubpDcsurfPriViewportDimensionPriViewportWidth);
  State.Height := GetRegisterField(Viewport, AmdGpu.Reg.Dcn302.FieldHubpDcsurfPriViewportDimensionPriViewportHeight);
  State.Pitch := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn302.RegHubpreqDcsurfSurfacePitch[Pipe]),
    AmdGpu.Reg.Dcn302.FieldHubpreqDcsurfSurfacePitchPitch) + 1;
  State.PixelFormat := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn,
    AmdGpu.Reg.Dcn302.RegHubpDcsurfSurfaceConfig[Pipe]), AmdGpu.Reg.Dcn302.FieldHubpDcsurfSurfaceConfigSurfacePixelFormat);
  State.SurfaceAddress := (QWord(ReadIpRegister(Gpu, AmdIpDcn,
    AmdGpu.Reg.Dcn302.RegHubpreqDcsurfPrimarySurfaceAddressHigh[Pipe]) and $FFFF) shl 32) or
    ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn302.RegHubpreqDcsurfPrimarySurfaceAddress[Pipe]);
end;

procedure ReadPipe410(Gpu: PAmdGpu; Pipe: LongInt; var State: TAmdPipeState);
var
  Viewport: LongWord;
begin
  State.Enabled := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn410.RegOtgOtgControl[Pipe]),
    AmdGpu.Reg.Dcn410.FieldOtgOtgControlOtgMasterEn) <> 0;
  State.HorizontalTotal := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn410.RegOtgOtgHTotal[Pipe]),
    AmdGpu.Reg.Dcn410.FieldOtgOtgHTotalOtgHTotal) + 1;
  State.VerticalTotal := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn410.RegOtgOtgVTotal[Pipe]),
    AmdGpu.Reg.Dcn410.FieldOtgOtgVTotalOtgVTotal) + 1;
  Viewport := ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn410.RegHubpDcsurfPriViewportDimension[Pipe]);
  State.Width := GetRegisterField(Viewport, AmdGpu.Reg.Dcn410.FieldHubpDcsurfPriViewportDimensionPriViewportWidth);
  State.Height := GetRegisterField(Viewport, AmdGpu.Reg.Dcn410.FieldHubpDcsurfPriViewportDimensionPriViewportHeight);
  State.Pitch := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn410.RegHubpreqDcsurfSurfacePitch[Pipe]),
    AmdGpu.Reg.Dcn410.FieldHubpreqDcsurfSurfacePitchPitch) + 1;
  State.PixelFormat := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn,
    AmdGpu.Reg.Dcn410.RegHubpDcsurfSurfaceConfig[Pipe]), AmdGpu.Reg.Dcn410.FieldHubpDcsurfSurfaceConfigSurfacePixelFormat);
  State.SurfaceAddress := (QWord(ReadIpRegister(Gpu, AmdIpDcn,
    AmdGpu.Reg.Dcn410.RegHubpreqDcsurfPrimarySurfaceAddressHigh[Pipe]) and $FFFF) shl 32) or
    ReadIpRegister(Gpu, AmdIpDcn, AmdGpu.Reg.Dcn410.RegHubpreqDcsurfPrimarySurfaceAddress[Pipe]);
end;

{ Reads the display pipes into Gpu^.Pipes. }
procedure ReadDisplayPipes(Gpu: PAmdGpu);
var
  Pipe: LongInt;
begin
  Gpu^.PipeCount := 0;
  if (Gpu^.Discovery = nil) or not Gpu^.Discovery^.Blocks[AmdIpDcn, 0].Present or
     Gpu^.Discovery^.DisplayHarvested then
    Exit;
  if Gpu^.Generation = AmdGenerationNavi2x then
  begin
    for Pipe := Low(AmdGpu.Reg.Dcn302.RegOtgOtgControl) to High(AmdGpu.Reg.Dcn302.RegOtgOtgControl) do
      ReadPipe302(Gpu, Pipe, Gpu^.Pipes[Pipe]);
    Gpu^.PipeCount := Length(AmdGpu.Reg.Dcn302.RegOtgOtgControl);
  end
  else if Gpu^.Generation = AmdGenerationNavi4x then
  begin
    for Pipe := Low(AmdGpu.Reg.Dcn410.RegOtgOtgControl) to High(AmdGpu.Reg.Dcn410.RegOtgOtgControl) do
      ReadPipe410(Gpu, Pipe, Gpu^.Pipes[Pipe]);
    Gpu^.PipeCount := Length(AmdGpu.Reg.Dcn410.RegOtgOtgControl);
  end;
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
  ChooseGeneration(Gpu);
  if Gpu^.Generation = AmdGenerationUnknown then
    Exit;
  ReadVramLocation(Gpu);
  ReadDisplayPipes(Gpu);
  Result := True;
end;

function IdentifyAmdGpu(Gpu: PAmdGpu): Boolean;
var
  Parsed: TAmdDiscoveryResult;
begin
  FetchVideoBios(Gpu, False);
  if not ReadDiscoveryBinary(Gpu, False) then
    Exit(False);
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
  LogPipes(Gpu);
end;

end.
