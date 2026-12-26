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
  The display registers of each DCN version the driver knows, one record
  per chip (docs/architecture/amd-graphics.md, "Display: DC through DMCUB"): per pipe the
  OTG's (on, totals, frame counter) and the HUBP's (pixel format,
  viewport, pitch, the surface address, the flip control), and the
  fields in them. DCN 3.0.2 (Navi 2x, five pipes), 3.1.4 (Phoenix's
  integrated GPU, Linux's dcn314: four), 3.2.0 (Navi 31 and 32, dcn32:
  four), 3.2.1 (Navi 33, dcn321: four) and 4.0.1 (Navi 4x, whose
  registers are dcn_4_1_0's: four). AmdGpu.Identify
  reads the pipes the GOP lit through it and AmdGpu.Kms flips them, the
  same code for every chip. Pure, for the host tests.

  The registers are those DC's hubp and optc code programs
  (drivers/gpu/drm/amd/display/dc/hubp/dcn20/dcn20_hubp.c,
  dc/optc/dcn10/dcn10_optc.c), which carry this notice:

  Copyright 2012-17 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.DisplayRegisters;

{$mode objfpc}

interface

uses
  AmdGpu.RegisterTypes,
  AmdGpu.ChipFamilies,
  AmdGpu.DisplayIoRegisters;

const
  MaximumAmdDcnPipes = 6;

type
  TAmdDcnPipeRegisters = record
    OtgControl: TAmdRegister;
    OtgHorizontalTotal: TAmdRegister;
    OtgVerticalTotal: TAmdRegister;
    OtgFrameCount: TAmdRegister;
    SurfaceConfig: TAmdRegister;
    ViewportDimension: TAmdRegister;
    SurfacePitch: TAmdRegister;
    SurfaceAddress: TAmdRegister;
    SurfaceAddressHigh: TAmdRegister;
    FlipControl: TAmdRegister;
  end;

  TAmdDcnRegisters = record
    { "DCN 3.2.1", for the log. }
    Name: PChar;
    PipeCount: LongInt;
    Pipes: array[0..MaximumAmdDcnPipes - 1] of TAmdDcnPipeRegisters;
    DmcubControl: TAmdRegister;
    DmcubEnable: TAmdRegisterField;
    { DMCUB_SCRATCH0, the DMCUB firmware's boot status (dmub_dcn31's
      get_fw_boot_status); offset 0 where the record does not have it. }
    DmcubBootStatus: TAmdRegister;
    OtgMasterEnable: TAmdRegisterField;
    HorizontalTotal: TAmdRegisterField;
    VerticalTotal: TAmdRegisterField;
    FrameCount: TAmdRegisterField;
    PixelFormat: TAmdRegisterField;
    ViewportWidth: TAmdRegisterField;
    ViewportHeight: TAmdRegisterField;
    Pitch: TAmdRegisterField;
    FlipType: TAmdRegisterField;
    { The AUX engines, audio and DIGs (AmdGpu.DisplayIoRegisters), when
      the DCN's are known. }
    Io: TAmdDisplayIoRegisters;
    HasIo: Boolean;
  end;

{ The registers of the generation's DCN (DcnVersion as AmdIpVersionOf
  gives it); False for a generation the driver does not know. }
function ChooseAmdDcnRegisters(Generation: TAmdGeneration; DcnVersion: LongWord;
  out Registers: TAmdDcnRegisters): Boolean;

implementation

uses
  Runtime.Memory,
  AmdGpu.Discovery,
  AmdGpu.Reg.Dcn302,
  AmdGpu.Reg.Dcn314,
  AmdGpu.Reg.Dcn320,
  AmdGpu.Reg.Dcn321,
  AmdGpu.Reg.Dcn410;

procedure Choose302(out Registers: TAmdDcnRegisters);
var
  Pipe: LongInt;
begin
  Registers.Name := 'DCN 3.0.2';
  Registers.PipeCount := Length(AmdGpu.Reg.Dcn302.RegOtgOtgControl);
  for Pipe := 0 to Registers.PipeCount - 1 do
    with Registers.Pipes[Pipe] do
    begin
      OtgControl := AmdGpu.Reg.Dcn302.RegOtgOtgControl[Pipe];
      OtgHorizontalTotal := AmdGpu.Reg.Dcn302.RegOtgOtgHTotal[Pipe];
      OtgVerticalTotal := AmdGpu.Reg.Dcn302.RegOtgOtgVTotal[Pipe];
      OtgFrameCount := AmdGpu.Reg.Dcn302.RegOtgOtgStatusFrameCount[Pipe];
      SurfaceConfig := AmdGpu.Reg.Dcn302.RegHubpDcsurfSurfaceConfig[Pipe];
      ViewportDimension := AmdGpu.Reg.Dcn302.RegHubpDcsurfPriViewportDimension[Pipe];
      SurfacePitch := AmdGpu.Reg.Dcn302.RegHubpreqDcsurfSurfacePitch[Pipe];
      SurfaceAddress := AmdGpu.Reg.Dcn302.RegHubpreqDcsurfPrimarySurfaceAddress[Pipe];
      SurfaceAddressHigh := AmdGpu.Reg.Dcn302.RegHubpreqDcsurfPrimarySurfaceAddressHigh[Pipe];
      FlipControl := AmdGpu.Reg.Dcn302.RegHubpreqDcsurfFlipControl[Pipe];
    end;
  Registers.DmcubControl := AmdGpu.Reg.Dcn302.RegDmcubCntl;
  Registers.DmcubEnable := AmdGpu.Reg.Dcn302.FieldDmcubCntlDmcubEnable;
  Registers.OtgMasterEnable := AmdGpu.Reg.Dcn302.FieldOtgOtgControlOtgMasterEn;
  Registers.HorizontalTotal := AmdGpu.Reg.Dcn302.FieldOtgOtgHTotalOtgHTotal;
  Registers.VerticalTotal := AmdGpu.Reg.Dcn302.FieldOtgOtgVTotalOtgVTotal;
  Registers.FrameCount := AmdGpu.Reg.Dcn302.FieldOtgOtgStatusFrameCountOtgFrameCount;
  Registers.PixelFormat := AmdGpu.Reg.Dcn302.FieldHubpDcsurfSurfaceConfigSurfacePixelFormat;
  Registers.ViewportWidth := AmdGpu.Reg.Dcn302.FieldHubpDcsurfPriViewportDimensionPriViewportWidth;
  Registers.ViewportHeight := AmdGpu.Reg.Dcn302.FieldHubpDcsurfPriViewportDimensionPriViewportHeight;
  Registers.Pitch := AmdGpu.Reg.Dcn302.FieldHubpreqDcsurfSurfacePitchPitch;
  Registers.FlipType := AmdGpu.Reg.Dcn302.FieldHubpreqDcsurfFlipControlSurfaceFlipType;
end;

procedure Choose314(out Registers: TAmdDcnRegisters);
var
  Pipe: LongInt;
begin
  Registers.Name := 'DCN 3.1.4';
  Registers.PipeCount := Length(AmdGpu.Reg.Dcn314.RegOtgOtgControl);
  for Pipe := 0 to Registers.PipeCount - 1 do
    with Registers.Pipes[Pipe] do
    begin
      OtgControl := AmdGpu.Reg.Dcn314.RegOtgOtgControl[Pipe];
      OtgHorizontalTotal := AmdGpu.Reg.Dcn314.RegOtgOtgHTotal[Pipe];
      OtgVerticalTotal := AmdGpu.Reg.Dcn314.RegOtgOtgVTotal[Pipe];
      OtgFrameCount := AmdGpu.Reg.Dcn314.RegOtgOtgStatusFrameCount[Pipe];
      SurfaceConfig := AmdGpu.Reg.Dcn314.RegHubpDcsurfSurfaceConfig[Pipe];
      ViewportDimension := AmdGpu.Reg.Dcn314.RegHubpDcsurfPriViewportDimension[Pipe];
      SurfacePitch := AmdGpu.Reg.Dcn314.RegHubpreqDcsurfSurfacePitch[Pipe];
      SurfaceAddress := AmdGpu.Reg.Dcn314.RegHubpreqDcsurfPrimarySurfaceAddress[Pipe];
      SurfaceAddressHigh := AmdGpu.Reg.Dcn314.RegHubpreqDcsurfPrimarySurfaceAddressHigh[Pipe];
      FlipControl := AmdGpu.Reg.Dcn314.RegHubpreqDcsurfFlipControl[Pipe];
    end;
  Registers.DmcubControl := AmdGpu.Reg.Dcn314.RegDmcubCntl;
  Registers.DmcubEnable := AmdGpu.Reg.Dcn314.FieldDmcubCntlDmcubEnable;
  Registers.DmcubBootStatus := AmdGpu.Reg.Dcn314.RegDmcubScratch0;
  Registers.OtgMasterEnable := AmdGpu.Reg.Dcn314.FieldOtgOtgControlOtgMasterEn;
  Registers.HorizontalTotal := AmdGpu.Reg.Dcn314.FieldOtgOtgHTotalOtgHTotal;
  Registers.VerticalTotal := AmdGpu.Reg.Dcn314.FieldOtgOtgVTotalOtgVTotal;
  Registers.FrameCount := AmdGpu.Reg.Dcn314.FieldOtgOtgStatusFrameCountOtgFrameCount;
  Registers.PixelFormat := AmdGpu.Reg.Dcn314.FieldHubpDcsurfSurfaceConfigSurfacePixelFormat;
  Registers.ViewportWidth := AmdGpu.Reg.Dcn314.FieldHubpDcsurfPriViewportDimensionPriViewportWidth;
  Registers.ViewportHeight := AmdGpu.Reg.Dcn314.FieldHubpDcsurfPriViewportDimensionPriViewportHeight;
  Registers.Pitch := AmdGpu.Reg.Dcn314.FieldHubpreqDcsurfSurfacePitchPitch;
  Registers.FlipType := AmdGpu.Reg.Dcn314.FieldHubpreqDcsurfFlipControlSurfaceFlipType;
end;

procedure Choose320(out Registers: TAmdDcnRegisters);
var
  Pipe: LongInt;
begin
  Registers.Name := 'DCN 3.2.0';
  Registers.PipeCount := Length(AmdGpu.Reg.Dcn320.RegOtgOtgControl);
  for Pipe := 0 to Registers.PipeCount - 1 do
    with Registers.Pipes[Pipe] do
    begin
      OtgControl := AmdGpu.Reg.Dcn320.RegOtgOtgControl[Pipe];
      OtgHorizontalTotal := AmdGpu.Reg.Dcn320.RegOtgOtgHTotal[Pipe];
      OtgVerticalTotal := AmdGpu.Reg.Dcn320.RegOtgOtgVTotal[Pipe];
      OtgFrameCount := AmdGpu.Reg.Dcn320.RegOtgOtgStatusFrameCount[Pipe];
      SurfaceConfig := AmdGpu.Reg.Dcn320.RegHubpDcsurfSurfaceConfig[Pipe];
      ViewportDimension := AmdGpu.Reg.Dcn320.RegHubpDcsurfPriViewportDimension[Pipe];
      SurfacePitch := AmdGpu.Reg.Dcn320.RegHubpreqDcsurfSurfacePitch[Pipe];
      SurfaceAddress := AmdGpu.Reg.Dcn320.RegHubpreqDcsurfPrimarySurfaceAddress[Pipe];
      SurfaceAddressHigh := AmdGpu.Reg.Dcn320.RegHubpreqDcsurfPrimarySurfaceAddressHigh[Pipe];
      FlipControl := AmdGpu.Reg.Dcn320.RegHubpreqDcsurfFlipControl[Pipe];
    end;
  Registers.DmcubControl := AmdGpu.Reg.Dcn320.RegDmcubCntl;
  Registers.DmcubEnable := AmdGpu.Reg.Dcn320.FieldDmcubCntlDmcubEnable;
  Registers.OtgMasterEnable := AmdGpu.Reg.Dcn320.FieldOtgOtgControlOtgMasterEn;
  Registers.HorizontalTotal := AmdGpu.Reg.Dcn320.FieldOtgOtgHTotalOtgHTotal;
  Registers.VerticalTotal := AmdGpu.Reg.Dcn320.FieldOtgOtgVTotalOtgVTotal;
  Registers.FrameCount := AmdGpu.Reg.Dcn320.FieldOtgOtgStatusFrameCountOtgFrameCount;
  Registers.PixelFormat := AmdGpu.Reg.Dcn320.FieldHubpDcsurfSurfaceConfigSurfacePixelFormat;
  Registers.ViewportWidth := AmdGpu.Reg.Dcn320.FieldHubpDcsurfPriViewportDimensionPriViewportWidth;
  Registers.ViewportHeight := AmdGpu.Reg.Dcn320.FieldHubpDcsurfPriViewportDimensionPriViewportHeight;
  Registers.Pitch := AmdGpu.Reg.Dcn320.FieldHubpreqDcsurfSurfacePitchPitch;
  Registers.FlipType := AmdGpu.Reg.Dcn320.FieldHubpreqDcsurfFlipControlSurfaceFlipType;
end;

procedure Choose321(out Registers: TAmdDcnRegisters);
var
  Pipe: LongInt;
begin
  Registers.Name := 'DCN 3.2.1';
  Registers.PipeCount := Length(AmdGpu.Reg.Dcn321.RegOtgOtgControl);
  for Pipe := 0 to Registers.PipeCount - 1 do
    with Registers.Pipes[Pipe] do
    begin
      OtgControl := AmdGpu.Reg.Dcn321.RegOtgOtgControl[Pipe];
      OtgHorizontalTotal := AmdGpu.Reg.Dcn321.RegOtgOtgHTotal[Pipe];
      OtgVerticalTotal := AmdGpu.Reg.Dcn321.RegOtgOtgVTotal[Pipe];
      OtgFrameCount := AmdGpu.Reg.Dcn321.RegOtgOtgStatusFrameCount[Pipe];
      SurfaceConfig := AmdGpu.Reg.Dcn321.RegHubpDcsurfSurfaceConfig[Pipe];
      ViewportDimension := AmdGpu.Reg.Dcn321.RegHubpDcsurfPriViewportDimension[Pipe];
      SurfacePitch := AmdGpu.Reg.Dcn321.RegHubpreqDcsurfSurfacePitch[Pipe];
      SurfaceAddress := AmdGpu.Reg.Dcn321.RegHubpreqDcsurfPrimarySurfaceAddress[Pipe];
      SurfaceAddressHigh := AmdGpu.Reg.Dcn321.RegHubpreqDcsurfPrimarySurfaceAddressHigh[Pipe];
      FlipControl := AmdGpu.Reg.Dcn321.RegHubpreqDcsurfFlipControl[Pipe];
    end;
  Registers.DmcubControl := AmdGpu.Reg.Dcn321.RegDmcubCntl;
  Registers.DmcubEnable := AmdGpu.Reg.Dcn321.FieldDmcubCntlDmcubEnable;
  Registers.OtgMasterEnable := AmdGpu.Reg.Dcn321.FieldOtgOtgControlOtgMasterEn;
  Registers.HorizontalTotal := AmdGpu.Reg.Dcn321.FieldOtgOtgHTotalOtgHTotal;
  Registers.VerticalTotal := AmdGpu.Reg.Dcn321.FieldOtgOtgVTotalOtgVTotal;
  Registers.FrameCount := AmdGpu.Reg.Dcn321.FieldOtgOtgStatusFrameCountOtgFrameCount;
  Registers.PixelFormat := AmdGpu.Reg.Dcn321.FieldHubpDcsurfSurfaceConfigSurfacePixelFormat;
  Registers.ViewportWidth := AmdGpu.Reg.Dcn321.FieldHubpDcsurfPriViewportDimensionPriViewportWidth;
  Registers.ViewportHeight := AmdGpu.Reg.Dcn321.FieldHubpDcsurfPriViewportDimensionPriViewportHeight;
  Registers.Pitch := AmdGpu.Reg.Dcn321.FieldHubpreqDcsurfSurfacePitchPitch;
  Registers.FlipType := AmdGpu.Reg.Dcn321.FieldHubpreqDcsurfFlipControlSurfaceFlipType;
end;

procedure Choose410(out Registers: TAmdDcnRegisters);
var
  Pipe: LongInt;
begin
  Registers.Name := 'DCN 4.0.1';
  Registers.PipeCount := Length(AmdGpu.Reg.Dcn410.RegOtgOtgControl);
  for Pipe := 0 to Registers.PipeCount - 1 do
    with Registers.Pipes[Pipe] do
    begin
      OtgControl := AmdGpu.Reg.Dcn410.RegOtgOtgControl[Pipe];
      OtgHorizontalTotal := AmdGpu.Reg.Dcn410.RegOtgOtgHTotal[Pipe];
      OtgVerticalTotal := AmdGpu.Reg.Dcn410.RegOtgOtgVTotal[Pipe];
      OtgFrameCount := AmdGpu.Reg.Dcn410.RegOtgOtgStatusFrameCount[Pipe];
      SurfaceConfig := AmdGpu.Reg.Dcn410.RegHubpDcsurfSurfaceConfig[Pipe];
      ViewportDimension := AmdGpu.Reg.Dcn410.RegHubpDcsurfPriViewportDimension[Pipe];
      SurfacePitch := AmdGpu.Reg.Dcn410.RegHubpreqDcsurfSurfacePitch[Pipe];
      SurfaceAddress := AmdGpu.Reg.Dcn410.RegHubpreqDcsurfPrimarySurfaceAddress[Pipe];
      SurfaceAddressHigh := AmdGpu.Reg.Dcn410.RegHubpreqDcsurfPrimarySurfaceAddressHigh[Pipe];
      FlipControl := AmdGpu.Reg.Dcn410.RegHubpreqDcsurfFlipControl[Pipe];
    end;
  Registers.DmcubControl := AmdGpu.Reg.Dcn410.RegDmcubCntl;
  Registers.DmcubEnable := AmdGpu.Reg.Dcn410.FieldDmcubCntlDmcubEnable;
  Registers.OtgMasterEnable := AmdGpu.Reg.Dcn410.FieldOtgOtgControlOtgMasterEn;
  Registers.HorizontalTotal := AmdGpu.Reg.Dcn410.FieldOtgOtgHTotalOtgHTotal;
  Registers.VerticalTotal := AmdGpu.Reg.Dcn410.FieldOtgOtgVTotalOtgVTotal;
  Registers.FrameCount := AmdGpu.Reg.Dcn410.FieldOtgOtgStatusFrameCountOtgFrameCount;
  Registers.PixelFormat := AmdGpu.Reg.Dcn410.FieldHubpDcsurfSurfaceConfigSurfacePixelFormat;
  Registers.ViewportWidth := AmdGpu.Reg.Dcn410.FieldHubpDcsurfPriViewportDimensionPriViewportWidth;
  Registers.ViewportHeight := AmdGpu.Reg.Dcn410.FieldHubpDcsurfPriViewportDimensionPriViewportHeight;
  Registers.Pitch := AmdGpu.Reg.Dcn410.FieldHubpreqDcsurfSurfacePitchPitch;
  Registers.FlipType := AmdGpu.Reg.Dcn410.FieldHubpreqDcsurfFlipControlSurfaceFlipType;
end;

function ChooseAmdDcnRegisters(Generation: TAmdGeneration; DcnVersion: LongWord;
  out Registers: TAmdDcnRegisters): Boolean;
begin
  ZeroMemory(@Registers, SizeOf(Registers));
  Result := True;
  case Generation of
    AmdGenerationNavi2x: Choose302(Registers);
    { resource_parse_asic_id: DCN 3.2.1 on GC 11.0.2, 3.2.0 on the others. }
    AmdGenerationNavi3x:
      if AmdIpVersionBase(DcnVersion) = AmdIpVersion(3, 2, 1) then
        Choose321(Registers)
      else
        Choose320(Registers);
    AmdGenerationNavi4x: Choose410(Registers);
    { dcn314_resource: Phoenix and Phoenix 2 both have DCN 3.1.4; another
      DCN on an integrated GPU (Strix's 3.5) has other registers. }
    AmdGenerationRdna3Apu:
      if AmdIpVersionBase(DcnVersion) = AmdIpVersion(3, 1, 4) then
        Choose314(Registers)
      else
        Result := False;
  else
    Result := False;
  end;
  if Result then
    Registers.HasIo := ChooseAmdDisplayIoRegisters(DcnVersion, Registers.Io);
end;

end.
