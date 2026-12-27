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
  What the Intel driver logs for diagnosing a machine it never ran on
  (docs/architecture/intel-graphics.md, "Tests"): the identity, the VBT's outputs and panel,
  and with the kernel option intel.dump=on a dump of the display
  registers the driver reads or writes (each "[intel] reg NAME OFFSET =
  VALUE"), before the takeover and after the first commit, so a boot log
  or a hardware report (which carries the kernel log) shows the
  hardware's state. Only reads.
}
unit Drivers.IntelDiagnostics;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

procedure LogIntelIdentity(Gpu: PIntelGpu);
procedure LogIntelVbt(Gpu: PIntelGpu);
{ The register dump (when Gpu^.DumpRegisters), headed by When. }
procedure DumpIntelDisplayRegisters(Gpu: PIntelGpu; When: PChar);

implementation

uses
  Runtime.Text,
  Debug.Output,
  Drivers.IntelMmio,
  Drivers.IntelVbt,
  Drivers.IntelPlatforms,
  Drivers.IntelRegisters,
  Drivers.IntelDisplayRegisters;

procedure WriteHex(Value: QWord; Digits: LongInt);
var
  Number: TNumberText;
begin
  DebugWrite('0x');
  DebugWrite(FormatUnsigned(Value, 16, Digits, Number));
end;

procedure LogIntelIdentity(Gpu: PIntelGpu);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite(Gpu^.Facts.Name);
  DebugWrite(' (device ');
  WriteHex(Gpu^.Pci^.DeviceId, 4);
  DebugWrite(', revision ');
  WriteHex(Gpu^.Pci^.Revision, 2);
  DebugWrite('), graphics ');
  DebugWriteDecimal(Gpu^.Facts.GraphicsVersion);
  DebugWrite(', display ');
  DebugWriteDecimal(Gpu^.Facts.DisplayVersion);
  DebugWrite(', GT');
  DebugWriteDecimal(Gpu^.Facts.GtLevel);
  DebugWrite(', south bridge ');
  DebugWrite(SouthBridgeName(Gpu^.SouthBridge));
  DebugWrite(' (');
  WriteHex(Gpu^.SouthBridgeId, 4);
  DebugWriteLine(')');
  DebugWrite('       stolen memory ');
  DebugWriteDecimal(Gpu^.Stolen.Size div (1024 * 1024));
  DebugWrite(' MiB at ');
  WriteHex(Gpu^.Stolen.Base, 9);
  DebugWrite(', GGTT ');
  DebugWriteDecimal(Gpu^.Stolen.GgttEntryBytes div (1024 * 1024));
  DebugWrite(' MiB of entries spanning ');
  DebugWriteDecimal(Gpu^.Stolen.GgttSpan div (1024 * 1024));
  DebugWrite(' MiB, aperture at ');
  WriteHex(Gpu^.ApertureBase, 9);
  DebugWrite(', firmware framebuffer at ');
  WriteHex(Gpu^.FirmwareFramebufferPhysical, 9);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure LogIntelVbt(Gpu: PIntelGpu);
var
  Index: LongInt;
  Child: ^TIntelVbtChild;
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  if not Gpu^.Vbt.Valid then
  begin
    DebugWriteLine('no VBT (no OpRegion, or its tables do not hold together)');
    DebugEndMessage;
    Exit;
  end;
  DebugWrite('VBT version ');
  DebugWriteDecimal(Gpu^.Vbt.Version);
  DebugWrite(', ');
  DebugWriteDecimal(Gpu^.Vbt.ChildCount);
  DebugWrite(' outputs, panel type ');
  DebugWriteDecimal(Gpu^.Vbt.PanelType);
  if Gpu^.Vbt.PanelTypeFromProductId then
    DebugWrite(' (by EDID product: entry 0 used)');
  if Gpu^.Vbt.PanelTimings.Valid then
  begin
    DebugWrite(', panel ');
    DebugWriteDecimal(Gpu^.Vbt.PanelTimings.HorizontalActive);
    DebugWrite('x');
    DebugWriteDecimal(Gpu^.Vbt.PanelTimings.VerticalActive);
    DebugWrite(' at ');
    DebugWriteDecimal(Gpu^.Vbt.PanelTimings.ClockKilohertz);
    DebugWrite(' kHz');
  end;
  if Gpu^.Vbt.PowerSequence.Valid then
  begin
    DebugWrite(', power sequence T3 ');
    DebugWriteDecimal(Gpu^.Vbt.PowerSequence.PowerUpToAux);
    DebugWrite(' T8 ');
    DebugWriteDecimal(Gpu^.Vbt.PowerSequence.BacklightOnDelay);
    DebugWrite(' T9 ');
    DebugWriteDecimal(Gpu^.Vbt.PowerSequence.BacklightOffDelay);
    DebugWrite(' T10 ');
    DebugWriteDecimal(Gpu^.Vbt.PowerSequence.PowerDownDelay);
    DebugWrite(' T12 ');
    DebugWriteDecimal(Gpu^.Vbt.PowerSequence.PowerCycleDelay);
    DebugWrite(' (100 us)');
  end;
  DebugWriteLine('');
  for Index := 0 to Gpu^.Vbt.ChildCount - 1 do
  begin
    Child := @Gpu^.Vbt.Children[Index];
    DebugWrite('       output ');
    DebugWrite(DvoPortName(Child^.DvoPort));
    DebugWrite(' = port ');
    DebugWrite(PortName(Child^.Port));
    DebugWrite(', type ');
    WriteHex(Child^.DeviceType, 4);
    if Child^.IsEdp then
      DebugWrite(' eDP')
    else
    begin
      if Child^.IsDisplayPort then
        DebugWrite(' DP');
      if Child^.IsHdmi then
        DebugWrite(' HDMI');
    end;
    if Child^.IsTypeC then
      DebugWrite(' Type-C');
    if Child^.IsThunderbolt then
      DebugWrite(' Thunderbolt');
    DebugWrite(', AUX ');
    WriteHex(Child^.AuxChannel, 2);
    DebugWrite(', DDC pin ');
    DebugWriteDecimal(Child^.DdcPin);
    if Child^.MaximumLinkRate <> 0 then
    begin
      DebugWrite(', up to ');
      DebugWriteDecimal(Child^.MaximumLinkRate div 100);
      DebugWrite(' Mbit/s a lane');
    end;
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

procedure DumpRegister(Gpu: PIntelGpu; Name: PChar; Offset: LongWord);
begin
  DebugWrite('       reg ');
  DebugWrite(Name);
  DebugWrite(' ');
  WriteHex(Offset, 5);
  DebugWrite(' = ');
  WriteHex(IntelRead32(Gpu^.Mmio, Offset), 8);
  DebugWriteLine('');
end;

{ A transcoder's registers (its TRANSCONF is in the pipe block). }
procedure DumpTranscoder(Gpu: PIntelGpu; Transcoder: LongInt);
begin
  DumpRegister(Gpu, 'TRANSCONF', PipeRegister(TranscoderConfiguration, Transcoder));
  DumpRegister(Gpu, 'TRANS_DDI_FUNC_CTL', TranscoderRegister(TranscoderDdiFunctionControl, Transcoder));
  DumpRegister(Gpu, 'TRANS_HTOTAL', TranscoderRegister(TranscoderHtotal, Transcoder));
  DumpRegister(Gpu, 'TRANS_HBLANK', TranscoderRegister(TranscoderHblank, Transcoder));
  DumpRegister(Gpu, 'TRANS_HSYNC', TranscoderRegister(TranscoderHsync, Transcoder));
  DumpRegister(Gpu, 'TRANS_VTOTAL', TranscoderRegister(TranscoderVtotal, Transcoder));
  DumpRegister(Gpu, 'TRANS_VBLANK', TranscoderRegister(TranscoderVblank, Transcoder));
  DumpRegister(Gpu, 'TRANS_VSYNC', TranscoderRegister(TranscoderVsync, Transcoder));
  DumpRegister(Gpu, 'PIPE_DATA_M1', TranscoderRegister(TranscoderDataM1, Transcoder));
  DumpRegister(Gpu, 'PIPE_DATA_N1', TranscoderRegister(TranscoderDataN1, Transcoder));
  DumpRegister(Gpu, 'PIPE_LINK_M1', TranscoderRegister(TranscoderLinkM1, Transcoder));
  DumpRegister(Gpu, 'PIPE_LINK_N1', TranscoderRegister(TranscoderLinkN1, Transcoder));
end;

procedure DumpIntelDisplayRegisters(Gpu: PIntelGpu; When: PChar);
var
  Pipe: LongInt;
  Port: LongInt;
begin
  if not Gpu^.DumpRegisters then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('display registers ');
  DebugWriteLine(When);
  DumpRegister(Gpu, 'FUSE_STATUS', FuseStatus);
  DumpRegister(Gpu, 'PWR_WELL_CTL1', PowerWellFirmwareRequests);
  DumpRegister(Gpu, 'PWR_WELL_CTL2', PowerWellDriverRequests);
  if Gpu^.Facts.DisplayVersion >= 11 then
  begin
    DumpRegister(Gpu, 'PWR_WELL_CTL4', PowerWellDebugRequests);
    DumpRegister(Gpu, 'PWR_WELL_CTL_AUX1', PowerWellAuxFirmwareRequests);
    DumpRegister(Gpu, 'PWR_WELL_CTL_AUX2', PowerWellAuxDriverRequests);
    DumpRegister(Gpu, 'PWR_WELL_CTL_DDI1', PowerWellDdiFirmwareRequests);
    DumpRegister(Gpu, 'PWR_WELL_CTL_DDI2', PowerWellDdiDriverRequests);
  end;
  DumpRegister(Gpu, 'DC_STATE_EN', DcStateEnable);
  DumpRegister(Gpu, 'DBUF_CTL_S1', DbufSlice1Control);
  if Gpu^.Facts.DisplayVersion >= 11 then
    DumpRegister(Gpu, 'DBUF_CTL_S2', DbufSlice2Control);
  DumpRegister(Gpu, 'CDCLK_CTL', CdclkControl);
  DumpRegister(Gpu, 'DISPLAY_INT_CTL', DisplayInterruptControl);
  if Gpu^.Facts.GraphicsVersion >= 11 then
    DumpRegister(Gpu, 'GFX_MSTR_IRQ', Gen11GraphicsMasterInterrupt);
  if Gpu^.Facts.HasEdpTranscoder then
  begin
    DebugWriteLine('       transcoder EDP');
    DumpTranscoder(Gpu, IntelTranscoderEdp);
  end;
  for Pipe := 0 to Gpu^.Facts.PipeCount - 1 do
  begin
    DebugWrite('       pipe ');
    DebugWriteLine(PipeLetter(Pipe));
    DumpTranscoder(Gpu, Pipe);
    DumpRegister(Gpu, 'PIPESRC', TranscoderRegister(PipeSourceSize, Pipe));
    DumpRegister(Gpu, 'PIPE_MISC', PipeRegister(PipeMiscellaneous, Pipe));
    DumpRegister(Gpu, 'PIPE_FRMCOUNT', PipeRegister(PipeFrameCount, Pipe));
    DumpRegister(Gpu, 'PS_CTRL_1', PipeScalerControl(Pipe, 0));
    DumpRegister(Gpu, 'PS_CTRL_2', PipeScalerControl(Pipe, 1));
    DumpRegister(Gpu, 'PLANE_CTL_1', PlaneRegister(PlaneControl, Pipe, 0));
    DumpRegister(Gpu, 'PLANE_STRIDE_1', PlaneRegister(PlaneStride, Pipe, 0));
    DumpRegister(Gpu, 'PLANE_POS_1', PlaneRegister(PlanePosition, Pipe, 0));
    DumpRegister(Gpu, 'PLANE_SIZE_1', PlaneRegister(PlaneSize, Pipe, 0));
    DumpRegister(Gpu, 'PLANE_SURF_1', PlaneRegister(PlaneSurface, Pipe, 0));
    DumpRegister(Gpu, 'PLANE_OFFSET_1', PlaneRegister(PlaneOffset, Pipe, 0));
    DumpRegister(Gpu, 'PLANE_SURFLIVE_1', PlaneRegister(PlaneSurfaceLive, Pipe, 0));
    DumpRegister(Gpu, 'PLANE_COLOR_CTL_1', PlaneRegister(PlaneColorControl, Pipe, 0));
    DumpRegister(Gpu, 'PLANE_WM_1_0', PlaneRegister(PlaneWatermark0, Pipe, 0));
    DumpRegister(Gpu, 'PLANE_WM_TRANS_1', PlaneRegister(PlaneWatermarkTransition, Pipe, 0));
    DumpRegister(Gpu, 'PLANE_BUF_CFG_1', PlaneRegister(PlaneBufferConfiguration, Pipe, 0));
    DumpRegister(Gpu, 'CUR_CTL', CursorRegister(CursorControl, Pipe));
    DumpRegister(Gpu, 'CUR_BASE', CursorRegister(CursorBase, Pipe));
    DumpRegister(Gpu, 'CUR_POS', CursorRegister(CursorPosition, Pipe));
    DumpRegister(Gpu, 'CUR_WM_0', CursorRegister(CursorWatermark0, Pipe));
    DumpRegister(Gpu, 'CUR_BUF_CFG', CursorRegister(CursorBufferConfiguration, Pipe));
    DumpRegister(Gpu, 'DE_PIPE_IMR', PipeInterruptRegister(PipeInterruptMask, Pipe));
    DumpRegister(Gpu, 'DE_PIPE_IER', PipeInterruptRegister(PipeInterruptEnable, Pipe));
  end;
  for Port := 0 to MaximumIntelPorts - 1 do
  begin
    if (Gpu^.Facts.PortMask and (LongWord(1) shl Port)) = 0 then
      Continue;
    DebugWrite('       port ');
    DebugWriteLine(PortName(Port));
    DumpRegister(Gpu, 'DDI_BUF_CTL', PortRegister(DdiBufferControl, Port));
    DumpRegister(Gpu, 'DP_AUX_CH_CTL', PortRegister(DdiAuxChannelControl, Port));
  end;
  DebugEndMessage;
end;

end.
