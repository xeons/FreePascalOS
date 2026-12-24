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

  The register offsets and fields are those of Linux's
  drivers/gpu/drm/i915/display/intel_display_regs.h,
  skl_universal_plane_regs.h, intel_cursor_regs.h, skl_watermark_regs.h
  and intel_display_device.c (the pipe and transcoder offsets):

  Copyright 2003 Tungsten Graphics, Inc., Cedar Park, Texas.
  Copyright 2019-2024 Intel Corporation
  All Rights Reserved.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  The display engine's registers on display versions 12 and 13 (Tiger
  Lake, Alder Lake-P), and 9 and 10 (Broxton, Gemini Lake: the same
  blocks, with an eDP transcoder and Gen9's DDI function fields), as the
  Intel driver uses them (docs/architecture/intel-graphics.md,
  "The Intel driver"). From display version 12 on, pipe N feeds
  transcoder N (there is no eDP transcoder); before, a pipe's readout
  names its transcoder (IntelTranscoderEdp for eDP's);
  the functions give each register's offset for a pipe, transcoder,
  plane or port index (pipe A = 0, the first universal plane = 0, port
  A = 0, as Linux's enums).
}
unit Drivers.IntelDisplayRegisters;

{$mode objfpc}

interface

const
  MaximumIntelPipes = 4;
  { Universal planes per pipe on these versions (the cursor besides). }
  IntelPlanesPerPipe = 5;
  MaximumIntelPorts = 9;

  { --- Transcoder timings (0x60000 + 0x1000 * transcoder) ------------------- }

  TranscoderHtotal = $60000;
  TranscoderHblank = $60004;
  TranscoderHsync = $60008;
  TranscoderVtotal = $6000C;
  TranscoderVblank = $60010;
  TranscoderVsync = $60014;
  PipeSourceSize = $6001C;
  TranscoderDataM1 = $60030;
  TranscoderDataN1 = $60034;
  TranscoderLinkM1 = $60040;
  TranscoderLinkN1 = $60044;
  LinkMnValueMask = $00FFFFFF;
  TransferUnitShift = 25;
  TransferUnitMask = $3F;

  TranscoderDdiFunctionControl = $60400;
  DdiFunctionEnable = LongWord($80000000);
  { The port, plus one (0: none), in bits 30:27 (display 12+). }
  DdiFunctionPortShift = 27;
  DdiFunctionPortMask = $F;
  { Before display 12: the port itself in bits 30:28 (TRANS_DDI_PORT_MASK),
    and the eDP transcoder's input pipe in 14:12 (TRANS_DDI_EDP_INPUT_*:
    0 A always on, 4 A, 5 B, 6 C, 7 D). }
  DdiFunctionGen9PortShift = 28;
  DdiFunctionGen9PortMask = $7;
  DdiFunctionEdpInputShift = 12;
  DdiFunctionEdpInputMask = $7;
  DdiEdpInputAOn = 0;
  DdiEdpInputAOnOff = 4;
  DdiEdpInputBOnOff = 5;
  DdiEdpInputCOnOff = 6;
  DdiEdpInputDOnOff = 7;

  { The eDP transcoder of display 9 to 11 as a transcoder index: its
    registers are at 6F000h (TRANSCODER_EDP_OFFSET) and its TRANSCONF at
    7F008h (PIPE_EDP_OFFSET), 0Fh blocks of 1000h on from A's. }
  IntelTranscoderEdp = $F;
  DdiFunctionModeShift = 24;
  DdiFunctionModeMask = $7;
  DdiModeHdmi = 0;
  DdiModeDvi = 1;
  DdiModeDisplayPortSst = 2;
  DdiModeDisplayPortMst = 3;
  DdiModeFdiOr128b132b = 4;
  DdiFunctionBpcShift = 20;
  DdiFunctionBpcMask = $7;
  DdiBpc8 = 0;
  DdiBpc10 = 1;
  DdiBpc6 = 2;
  DdiBpc12 = 3;
  DdiFunctionPositiveVsync = $00020000;
  DdiFunctionPositiveHsync = $00010000;
  { The DP lane count minus one, bits 3:1. }
  DdiFunctionPortWidthShift = 1;
  DdiFunctionPortWidthMask = $7;

  { --- Pipe registers (0x70000 + 0x1000 * pipe) ------------------------------- }

  PipeScanline = $70000;
  PipeScanlineMask = $000FFFFF;
  TranscoderConfiguration = $70008;
  TranscoderEnable = LongWord($80000000);
  TranscoderStateEnabled = $40000000;
  TranscoderInterlaceMask = $00600000;
  PipeMiscellaneous = $70030;
  PipeFrameCount = $70040;

  { The universal planes: plane 1's registers, 0x100 apart for the next. }
  PlaneControl = $70180;
  PlaneEnable = LongWord($80000000);
  PlaneFormatShift = 23;
  PlaneFormatMask = $1F;
  { PLANE_CTL_FORMAT_XRGB_8888 is 4 in bits 27:24, so 8 in 27:23. }
  PlaneFormatXrgb8888 = 8;
  { Before display 11 the format is bits 27:24 only
    (PLANE_CTL_FORMAT_MASK_SKL); bit 23 is the pipe CSC's enable
    (PLANE_CTL_PIPE_CSC_ENABLE, display 9) and 30 the pipe gamma's, and
    display 9 has no PLANE_COLOR_CTL: its alpha is PLANE_CTL's bits 5:4
    (PLANE_CTL_ALPHA_MASK, the same values as PLANE_COLOR_CTL's). }
  PlaneFormatSkylakeShift = 24;
  PlaneFormatSkylakeMask = $F;
  PlaneControlAlphaMask = $00000030;
  PlaneOrderRgbx = $00100000;
  PlaneTilingShift = 10;
  PlaneTilingMask = $7;
  PlaneTilingLinear = 0;
  PlaneTilingX = 1;
  PlaneTilingY = 4;
  PlaneTiling4 = 5;
  PlaneAsyncFlip = $00000200;
  PlaneRotationMask = $00000003;
  PlaneRenderDecompression = $00008000;
  PlaneStride = $70188;
  PlaneStrideMask = $FFF;
  PlanePosition = $7018C;
  PlaneSize = $70190;
  PlaneSurface = $7019C;
  PlaneSurfaceAddressMask = LongWord($FFFFF000);
  PlaneOffset = $701A4;
  PlaneSurfaceLive = $701AC;
  PlaneColorControl = $701CC;
  PlaneColorAlphaMask = $00000030;
  PlaneColorAlphaDisable = $00000000;
  PlaneColorAlphaPremultiplied = $00000020;
  PlaneColorAlphaHardwarePremultiply = $00000030;
  PlaneColorGammaDisable = $00002000;
  PlaneWatermark0 = $70240;
  PlaneWatermarkTransition = $70268;
  PlaneBufferConfiguration = $7027C;
  PlaneRegistersApart = $100;
  { Watermark fields. }
  WatermarkEnable = LongWord($80000000);
  WatermarkLinesShift = 14;
  WatermarkLinesMask = $1FFF;
  WatermarkBlocksMask = $1FFF;
  { DDB allocation: start in bits 11:0 (12:0 from display 13), end in
    28:16. }
  BufferStartMask = $1FFF;
  BufferEndShift = 16;
  BufferEndMask = $1FFF;

  { The cursor. }
  CursorControl = $70080;
  CursorModeMask = $27;
  CursorModeDisabled = $00;
  CursorMode64Argb = $27;
  CursorBase = $70084;
  CursorPosition = $70088;
  CursorPositionYSign = LongWord($80000000);
  CursorPositionXSign = $00008000;
  CursorSurfaceLive = $700AC;
  CursorWatermark0 = $70140;
  CursorWatermarkTransition = $70168;
  CursorBufferConfiguration = $7017C;

  { The pipe scalers (0x68180 + 0x800 * pipe for A and B, 0x69180 ...
    for C and D; the second scaler 0x100 on). }
  PipeScalerControlA = $68180;
  PipeScalerControlC = $69180;
  PipeScalerEnable = LongWord($80000000);
  PipeScalerWindowSizeA = $68174;
  PipeScalerWindowSizeC = $69174;

  { --- DDI ports (0x64000 + 0x100 * port) -------------------------------------- }

  DdiBufferControl = $64000;
  DdiBufferEnable = LongWord($80000000);
  DdiBufferIdle = $00000080;
  DdiAuxChannelControl = $64010;

  { --- Interrupts ---------------------------------------------------------------- }

  DisplayInterruptControl = $44200;
  DisplayInterruptEnable = LongWord($80000000);
  DisplayInterruptPipeA = $00010000;
  DisplayInterruptPort = $00100000;
  DisplayInterruptHotplug = $00200000;
  DisplayInterruptMisc = $00400000;
  DisplayInterruptSouth = $00800000;

  { Per pipe: 0x10 apart. }
  PipeInterruptStatus = $44400;
  PipeInterruptMask = $44404;
  PipeInterruptIdentity = $44408;
  PipeInterruptEnable = $4440C;
  PipeInterruptVblank = $00000001;
  PipeInterruptPlane1FlipDone = $00000008;
  PipeInterruptFifoUnderrun = LongWord($80000000);

  PortInterruptIdentity = $44448;
  PortInterruptMask = $44444;
  PortInterruptEnable = $4444C;
  MiscInterruptIdentity = $44468;
  MiscInterruptMask = $44464;
  MiscInterruptEnable = $4446C;
  HotplugInterruptIdentity = $44478;
  HotplugInterruptMask = $44474;
  HotplugInterruptEnable = $4447C;
  SouthInterruptIdentity = $C4008;
  SouthInterruptMask = $C4004;
  SouthInterruptEnable = $C400C;

  { --- Power ------------------------------------------------------------------------- }

  { Each well: request bit 2N+1, state bit 2N. The firmware's requests,
    the driver's, and the AUX and DDI wells' pairs. }
  PowerWellFirmwareRequests = $45400;
  PowerWellDriverRequests = $45404;
  PowerWellDebugRequests = $4540C;
  PowerWellAuxFirmwareRequests = $45440;
  PowerWellAuxDriverRequests = $45444;
  PowerWellDdiFirmwareRequests = $45450;
  PowerWellDdiDriverRequests = $45454;
  FuseStatus = $42000;
  FuseDownloadDone = LongWord($80000000);
  DcStateEnable = $45504;
  DcStateEnableMask = $00000003;
  DcStateEnableUpToDc5 = $00000001;
  DcStateEnableDc9 = $00000008;
  DbufSlice1Control = $45008;
  DbufSlice2Control = $44FE8;
  DbufPowerRequest = LongWord($80000000);
  DbufPowerState = $40000000;
  CdclkControl = $46000;

{ The offsets of a transcoder's (0x60000 block), a pipe's (0x70000
  block), a universal plane's and a port's register Base. }
function TranscoderRegister(Base: LongWord; Transcoder: LongInt): LongWord;
function PipeRegister(Base: LongWord; Pipe: LongInt): LongWord;
function PlaneRegister(Base: LongWord; Pipe, Plane: LongInt): LongWord;
function CursorRegister(Base: LongWord; Pipe: LongInt): LongWord;
function PortRegister(Base: LongWord; Port: LongInt): LongWord;
function PipeInterruptRegister(Base: LongWord; Pipe: LongInt): LongWord;
{ A pipe scaler's control (Scaler 0 or 1) and window size. }
function PipeScalerControl(Pipe, Scaler: LongInt): LongWord;
function PipeScalerWindowSize(Pipe, Scaler: LongInt): LongWord;

implementation

function TranscoderRegister(Base: LongWord; Transcoder: LongInt): LongWord;
begin
  Result := Base + LongWord(Transcoder) * $1000;
end;

function PipeRegister(Base: LongWord; Pipe: LongInt): LongWord;
begin
  Result := Base + LongWord(Pipe) * $1000;
end;

function PlaneRegister(Base: LongWord; Pipe, Plane: LongInt): LongWord;
begin
  Result := Base + LongWord(Pipe) * $1000 + LongWord(Plane) * PlaneRegistersApart;
end;

function CursorRegister(Base: LongWord; Pipe: LongInt): LongWord;
begin
  Result := Base + LongWord(Pipe) * $1000;
end;

function PortRegister(Base: LongWord; Port: LongInt): LongWord;
begin
  Result := Base + LongWord(Port) * $100;
end;

function PipeInterruptRegister(Base: LongWord; Pipe: LongInt): LongWord;
begin
  Result := Base + LongWord(Pipe) * $10;
end;

function PipeScalerControl(Pipe, Scaler: LongInt): LongWord;
begin
  if Pipe < 2 then
    Result := PipeScalerControlA + LongWord(Pipe) * $800
  else
    Result := PipeScalerControlC + LongWord(Pipe - 2) * $800;
  Result := Result + LongWord(Scaler) * $100;
end;

function PipeScalerWindowSize(Pipe, Scaler: LongInt): LongWord;
begin
  if Pipe < 2 then
    Result := PipeScalerWindowSizeA + LongWord(Pipe) * $800
  else
    Result := PipeScalerWindowSizeC + LongWord(Pipe - 2) * $800;
  Result := Result + LongWord(Scaler) * $100;
end;

end.
