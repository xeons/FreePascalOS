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
  The Gen9 LP parts of the Intel driver (docs/architecture/intel-graphics-gen9.md)
  that need no hardware: the Broxton and Gemini Lake IDs and facts
  (pciids.h, i915_pci.c, intel_display_device.c), the CDCLK tables, the
  readout's arithmetic and CDCLK_CTL's value (intel_cdclk.c), the
  display 9 and 10 watermark rules (skl_watermark.c), a Gemini Lake VBT
  made here (BDB 212, 38-byte children as intel_vbt_defs.h lays them
  out: eDP on A, HDMI on B, DisplayPort on C), and the real VBT of an
  Asus E210MA (Gemini Lake) from a hardware report when its path (the
  test's second argument, make's INTEL_ASUS_VBT) is there; firmware is
  never kept in the tree. Both are checked for their outputs and hotplug
  inversion, panel type, eDP power sequence and backlight.
}
unit Gen9Tests;

{$mode objfpc}

interface

{ VbtPath: the Asus E210MA's VBT, skipped when it is not there. }
procedure RunGen9Tests(const VbtPath: string);

implementation

uses
  Classes,
  SysUtils,
  IntelTestSupport,
  Drivers.IntelPlatforms,
  Drivers.IntelGen9Clocks,
  Drivers.IntelGen9Watermarks,
  Drivers.IntelVbt,
  VbtBuilder;

const
  Gen9ChildBytes = 38;
  { The BDB's version word, after the 48-byte VBT header and the BDB's
    16-byte signature. }
  BdbVersionOffset = 48 + 16;

procedure RunPlatformChecks;
const
  BroxtonIds: array[0..4] of Word = ($0A84, $1A84, $1A85, $5A84, $5A85);
var
  Facts: TIntelPlatformFacts;
  Index: LongInt;
begin
  Check(FindIntelPlatform($3185, Facts) and (Facts.Platform = IntelPlatformGeminiLake), '3185 is Gemini Lake');
  CheckNumber(Facts.GraphicsVersion, 9, 'Gemini Lake''s graphics version');
  CheckNumber(Facts.DisplayVersion, 10, 'Gemini Lake''s display version (glk_desc ip.ver 10)');
  Check(Facts.IsGen9LowPower and not Facts.HasLlc and Facts.HasEdpTranscoder,
    'Gemini Lake: GEN9_LP, no LLC, an eDP transcoder');
  CheckNumber(Facts.PipeCount, 3, 'GEN9_LP_DISPLAY''s three pipes');
  CheckNumber(Facts.PortMask, 7, 'GEN9_LP_DISPLAY''s ports A to C');
  Check(StrPas(Facts.DmcFirmware) = 'i915/glk_dmc_ver1_04.bin', 'Gemini Lake''s DMC file');
  CheckNumber(Facts.DmcMaximumBytes, $4000, 'GLK_DMC_MAX_FW_SIZE');
  Check((Facts.GucFirmware = nil) and (Facts.HucFirmware = nil), 'no GuC or HuC on Gen9 by default');
  Check(FindIntelPlatform($3184, Facts) and (Facts.Platform = IntelPlatformGeminiLake), '3184 is Gemini Lake');
  for Index := Low(BroxtonIds) to High(BroxtonIds) do
    Check(FindIntelPlatform(BroxtonIds[Index], Facts) and (Facts.Platform = IntelPlatformBroxton) and
      (Facts.DisplayVersion = 9) and (Facts.GraphicsVersion = 9), IntToHex(BroxtonIds[Index], 4) + ' is Broxton');
  Check(StrPas(Facts.DmcFirmware) = 'i915/bxt_dmc_ver1_07.bin', 'Broxton''s DMC file');
  CheckNumber(Facts.DmcMaximumBytes, $3000, 'BXT_DMC_MAX_FW_SIZE');
  Check(FindIntelPlatform($46A6, Facts) and Facts.HasLlc and not Facts.HasEdpTranscoder and (Facts.PipeCount = 4),
    'Alder Lake-P keeps its facts');
  Check(not FindIntelPlatform($5A86, Facts), '5A86 is not taken');
end;

procedure RunCdclkChecks;
var
  Configuration: TGen9CdclkConfiguration;
begin
  CheckNumber(Gen9CdclkAtLeast(True, 192000), 316800, 'Gemini Lake: the audio minimum needs 316.8 MHz');
  CheckNumber(Gen9CdclkAtLeast(True, 79200), 79200, 'Gemini Lake''s lowest CDCLK');
  CheckNumber(Gen9CdclkAtLeast(False, 192000), 288000, 'Broxton: the audio minimum needs 288 MHz');
  CheckNumber(Gen9CdclkAtLeast(False, 700000), 624000, 'Broxton''s highest CDCLK when none suffices');
  CheckNumber(Gen9CdclkVco(True, 158400), 633600, 'Gemini Lake''s VCO (ratio 33)');
  CheckNumber(Gen9CdclkVco(False, 576000), 1152000, 'Broxton''s VCO for 576 MHz (ratio 60)');
  CheckNumber(Gen9CdclkVco(False, 624000), 1248000, 'Broxton''s VCO for 624 MHz (ratio 65)');
  CheckNumber(Gen9CdclkVco(False, 19200), 0, 'the bypass needs no PLL');
  CheckNumber(Gen9CdclkVoltageLevel(316800), 13, 'bxt_calc_voltage_level(316.8 MHz)');
  DecodeGen9Cdclk($C0000000, 33, LongWord(Gen9Cd2xDivider2) shl Gen9Cd2xDividerShift, Configuration);
  Check((Configuration.Vco = 633600) and (Configuration.Cdclk = 158400), 'read back: 633.6 MHz / 4 is 158.4 MHz');
  DecodeGen9Cdclk($80000000, 33, 0, Configuration);
  CheckNumber(Configuration.Cdclk, 19200, 'an unlocked DE PLL reads as the bypass');
  DecodeGen9Cdclk($C0000000, 60, LongWord(Gen9Cd2xDivider15) shl Gen9Cd2xDividerShift, Configuration);
  CheckNumber(Configuration.Cdclk, 384000, 'read back: 1152 MHz / 3 is 384 MHz');
  CheckNumber(Gen9CdclkControlValue(316800, 633600, 0), $00000278,
    'CDCLK_CTL for 316.8 MHz synced to pipe A (divider 1, decimal 632)');
  CheckNumber(Gen9CdclkControlValue(158400, 633600, -1), $00B0013B,
    'CDCLK_CTL for 158.4 MHz with no pipe (divider 2, decimal 315)');
  CheckNumber(Gen9CdclkControlValue(624000, 1248000, 1), $001104DE,
    'CDCLK_CTL for 624 MHz on pipe B with the SSA precharge (decimal 1246)');
end;

procedure RunWatermarkChecks;
var
  Latencies: TGen9Latencies;
  Geometry: TGen9PlaneGeometry;
  Watermarks: TGen9PlaneWatermarks;
begin
  DecodeGen9Latencies($04040400, $00000404, Latencies);
  CheckNumber(Latencies[1], 4, 'pcode''s level 1 latency');
  CheckNumber(Latencies[5], 4, 'pcode''s level 5 latency');
  AdjustGen9Latencies(Latencies);
  Check((Latencies[0] = 2) and (Latencies[1] = 6) and (Latencies[5] = 6) and (Latencies[6] = 0),
    'WaWmMemoryReadLatency adds 2 us to the valid levels when level 0 reads 0');
  Latencies[0] := 5;
  Latencies[1] := 3;
  Latencies[2] := 0;
  Latencies[3] := 9;
  AdjustGen9Latencies(Latencies);
  Check((Latencies[1] = 5) and (Latencies[3] = 0), 'latencies made monotonic, those after a 0 dropped');

  Latencies[0] := 2;
  Latencies[1] := 6;
  Latencies[2] := 6;
  Latencies[3] := 6;
  Latencies[4] := 6;
  Latencies[5] := 6;
  Latencies[6] := 0;
  Latencies[7] := 0;
  Geometry.DisplayVersion := 10;
  Geometry.PixelRate := 76420;
  Geometry.HorizontalTotal := 1592;
  Geometry.Width := 1366;
  Geometry.BytesPerPixel := 4;
  Geometry.XTiled := False;
  Geometry.IpcEnabled := False;
  ComputeGen9PlaneWatermarks(Geometry, Latencies, Watermarks);
  Check(Watermarks.Levels[0].Enabled and (Watermarks.Levels[0].Blocks = 12) and (Watermarks.Levels[0].Lines = 1),
    'Gemini Lake 1366x768: level 0 is 12 blocks (a line of 11 + 1), 1 line');
  CheckNumber(Watermarks.Levels[0].MinimumAllocation, 13, 'its minimum DDB is one above');
  Check(not Watermarks.Levels[6].Enabled and not Watermarks.Transition.Enabled,
    'no level 6 (no latency), no transition watermark without IPC');
  Geometry.IpcEnabled := True;
  ComputeGen9PlaneWatermarks(Geometry, Latencies, Watermarks);
  Check(Watermarks.Transition.Enabled and (Watermarks.Transition.Blocks = 26),
    'Gemini Lake''s transition watermark: 11 + 14 (WA #1140) + 1 blocks');
  CheckNumber(EncodeGen9Watermark(Watermarks.Levels[0]), $8000400C, 'PLANE_WM for 12 blocks, 1 line');

  Geometry.DisplayVersion := 9;
  Geometry.PixelRate := 148500;
  Geometry.HorizontalTotal := 2200;
  Geometry.Width := 1920;
  Latencies[2] := 30;
  Latencies[3] := 60;
  Latencies[4] := 90;
  Latencies[5] := 120;
  ComputeGen9PlaneWatermarks(Geometry, Latencies, Watermarks);
  Check((Watermarks.Levels[0].Blocks = 4) and (Watermarks.Levels[0].Lines = 0),
    'Broxton 1080p: level 0 by method 1, lines ignored');
  Check((Watermarks.Levels[1].Blocks = 17) and (Watermarks.Levels[1].Lines = 1),
    'level 1: a line of 16 blocks + WA #1126');
  Check((Watermarks.Levels[2].Blocks = 37) and (Watermarks.Levels[2].Lines = 3), 'level 2 at 30 us');
  Check((Watermarks.Levels[5].Blocks = 142) and (Watermarks.Levels[5].Lines = 9), 'level 5 at 120 us');
  Check(not Watermarks.Transition.Enabled, 'no transition watermark on display 9 (WaDisableTWM)');
  CheckNumber(FitGen9Watermarks(Watermarks, 100), 3, 'a 100-block DDB holds levels 0 to 3');
  Check(not Watermarks.Levels[4].Enabled and not Watermarks.Levels[5].Enabled, 'the levels above are off');
end;

function ReadWholeFile(const Path: string; out Data: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Result := FileExists(Path);
  if not Result then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead);
  SetLength(Data, Stream.Size);
  if Stream.Size > 0 then
    Stream.ReadBuffer(Data[0], Stream.Size);
  Stream.Free;
end;

procedure PutGen9Child(var Builder: TVbtBuilder; Handle, DeviceType: Word; DvoPort, DdcPin, Flags,
  AuxChannel, LevelShift: Byte);
var
  Child: array[0..Gen9ChildBytes - 1] of Byte;
  Index: LongInt;
begin
  FillChar(Child, SizeOf(Child), 0);
  Child[0] := Handle and $FF;
  Child[1] := Handle shr 8;
  Child[2] := DeviceType and $FF;
  Child[3] := DeviceType shr 8;
  { hdmi_level_shifter_value (bits 4:0), hdmi_max_data_rate (7:5). }
  Child[7] := LevelShift;
  Child[16] := DvoPort;
  Child[19] := DdcPin;
  { efp_routed, lane_reversal, lspcon, iboost, hpd_invert (bit 4). }
  Child[23] := Flags;
  Child[25] := AuxChannel;
  for Index := 0 to Gen9ChildBytes - 1 do
    PutByte(Builder, Child[Index]);
end;

procedure BuildGen9Vbt(out Builder: TVbtBuilder);
const
  BdbStart = 48;
var
  Block: LongInt;
  Index: LongInt;
  Field: LongInt;
begin
  Builder.Length := 0;
  SetLength(Builder.Data, 1024);
  PutText(Builder, '$VBT GEMINILAKE', 20);
  PutWord(Builder, 100);
  PutWord(Builder, BdbStart);
  PutWord(Builder, 0);
  PutByte(Builder, 0);
  PutByte(Builder, 0);
  PutLongWord(Builder, BdbStart);
  for Index := 1 to 4 do
    PutLongWord(Builder, 0);
  while Builder.Length < BdbStart do
    PutByte(Builder, 0);
  PutText(Builder, 'BIOS_DATA_BLOCK ', 16);
  PutWord(Builder, 212);
  PutWord(Builder, 22);
  PutWord(Builder, 0);
  { General definitions: eDP on DVO_PORT_DPA (10), HDMI on
    DVO_PORT_HDMIB (1), DisplayPort on DVO_PORT_DPC (8). }
  Block := BeginBlock(Builder, 2);
  PutByte(Builder, 0);
  PutByte(Builder, 0);
  PutByte(Builder, 0);
  PutByte(Builder, 0);
  PutByte(Builder, Gen9ChildBytes);
  PutGen9Child(Builder, $0008, $1806, 10, 0, $10, $40, 0);
  { HDMI at most 297 MHz (hdmi_max_data_rate 1), as the Asus VBT. }
  PutGen9Child(Builder, $0004, $60D2, 1, 1, $10, $10, $28);
  PutGen9Child(Builder, $0040, $68C6, 8, 2, $00, $20, 8);
  PutGen9Child(Builder, 0, 0, 0, 0, 0, 0, 0);
  EndBlock(Builder, Block);
  { LFP options: panel type 2. }
  Block := BeginBlock(Builder, 40);
  PutByte(Builder, 2);
  for Index := 1 to 21 do
    PutByte(Builder, 0);
  EndBlock(Builder, Block);
  { eDP power sequences, entry 2 the panel's. }
  Block := BeginBlock(Builder, 27);
  for Index := 0 to 15 do
    if Index = 2 then
    begin
      PutWord(Builder, 2000);
      PutWord(Builder, 120);
      PutWord(Builder, 2000);
      PutWord(Builder, 500);
      PutWord(Builder, 5000);
    end
    else
      for Field := 1 to 5 do
        PutWord(Builder, 1);
  { color_depth, 16 fast link parameters, sdrrs_msa_timing_delay,
    edp_s3d_feature, edp_t3_optimization, then edp_vswing_preemph:
    panel 2's nibble 0 (the low swing table). }
  PutLongWord(Builder, LongWord(1) shl 4);
  for Index := 0 to 15 do
    if Index = 2 then
    begin
      { 2.7 GHz on two lanes, swing level 1, no pre-emphasis. }
      PutByte(Builder, $11);
      PutByte(Builder, $10);
    end
    else
      PutWord(Builder, 0);
  for Field := 1 to 8 do
    PutByte(Builder, 0);
  PutLongWord(Builder, $11111011);
  PutLongWord(Builder, $11111111);
  { fast_link_training, dpcd_600h_write_required, then pwm_delays:
    panel 2's 10 ms and 10 ms. }
  PutWord(Builder, 0);
  PutWord(Builder, 0);
  for Index := 0 to 15 do
    if Index = 2 then
    begin
      PutWord(Builder, 100);
      PutWord(Builder, 100);
    end
    else
      PutLongWord(Builder, 0);
  EndBlock(Builder, Block);
  { LFP backlight: 6-byte entries; entry 2 a PWM, active high at 1 kHz,
  minimum 10; level[] 200; backlight_control: entry 2 PWM on
  controller 1. }
  Block := BeginBlock(Builder, 43);
  PutByte(Builder, 6);
  for Index := 0 to 15 do
  begin
    if Index = 2 then
    begin
      PutByte(Builder, 2);
      PutWord(Builder, 1000);
      PutByte(Builder, 10);
    end
    else
    begin
      PutByte(Builder, 0);
      PutWord(Builder, 200);
      PutByte(Builder, 0);
    end;
    PutByte(Builder, 0);
    PutByte(Builder, 0);
  end;
  for Index := 0 to 15 do
    if Index = 2 then
      PutByte(Builder, 200)
    else
      PutByte(Builder, 0);
  for Index := 0 to 15 do
    if Index = 2 then
      PutByte(Builder, $12)
    else
      PutByte(Builder, 0);
  EndBlock(Builder, Block);
  SetWord(Builder, 24, Builder.Length);
  SetWord(Builder, BdbStart + 20, Builder.Length - BdbStart);
end;

{ The outputs and panel both VBTs share. }
procedure CheckGen9Vbt(const Vbt: TIntelVbt; const Name: string);
begin
  Check(Vbt.Valid, Name + ' parses');
  CheckNumber(Vbt.Version, 212, Name + ': BDB 212');
  CheckNumber(Vbt.ChildCount, 3, Name + ': three outputs');
  Check(Vbt.Children[0].IsEdp and (Vbt.Children[0].Port = 0) and (Vbt.Children[0].AuxChannel = $40),
    Name + ' output 1: the eDP panel on port A, AUX A');
  Check(Vbt.Children[1].IsHdmi and not Vbt.Children[1].IsDisplayPort and (Vbt.Children[1].Port = 1) and
    (Vbt.Children[1].DdcPin = 1), Name + ' output 2: HDMI on port B, GMBUS pin 1 (BXT''s DDI B)');
  Check(Vbt.Children[2].IsDisplayPort and (Vbt.Children[2].Port = 2) and (Vbt.Children[2].AuxChannel = $20) and
    (Vbt.Children[2].DdcPin = 2), Name + ' output 3: DisplayPort on port C, AUX C, GMBUS pin 2');
  Check(Vbt.Children[0].HotplugInverted and Vbt.Children[1].HotplugInverted,
    Name + ': hpd_invert on ports A and B');
  CheckNumber(Vbt.PanelType, 2, Name + ': panel type 2');
  Check((Vbt.Children[1].HdmiLevelShift = 8) and (Vbt.Children[0].HdmiLevelShift = 0),
    Name + ': HDMI level shift 8 on port B');
  Check((Vbt.Children[1].HdmiMaximumClock = 297000) and (Vbt.Children[2].HdmiMaximumClock = 0),
    Name + ': HDMI on port B at most 297 MHz (hdmi_max_data_rate 1)');
  CheckNumber(Vbt.Children[2].DpMaximumLanes, 0, Name + ': no DP lane limit before BDB 244');
  Check(Vbt.PowerSequence.Valid, Name + ': its eDP power sequence');
  CheckNumber(Vbt.PowerSequence.PowerUpToAux, 2000, Name + ': T1+T3 200 ms');
  CheckNumber(Vbt.PowerSequence.BacklightOnDelay, 120, Name + ': T8 12 ms');
  CheckNumber(Vbt.PowerSequence.BacklightOffDelay, 2000, Name + ': T9 200 ms');
  CheckNumber(Vbt.PowerSequence.PowerDownDelay, 500, Name + ': T10 50 ms');
  CheckNumber(Vbt.PowerSequence.PowerCycleDelay, 5000, Name + ': T11+T12 500 ms');
  Check(Vbt.Backlight.Valid and Vbt.Backlight.Present and (Vbt.Backlight.PwmFrequencyHertz = 1000) and
    not Vbt.Backlight.ActiveLow, Name + ': panel 2''s backlight, a 1 kHz PWM, active high');
  CheckNumber(Vbt.EdpPanel.PwmOnToBacklightEnable, 100, Name + ': pwm_delays 10 ms on');
  CheckNumber(Vbt.EdpPanel.BacklightDisableToPwmOff, 100, Name + ': pwm_delays 10 ms off');
end;

procedure RunSyntheticVbtChecks;
var
  Builder: TVbtBuilder;
  Vbt: TIntelVbt;
begin
  BuildGen9Vbt(Builder);
  ParseIntelVbt(@Builder.Data[0], Builder.Length, 10, Vbt);
  CheckGen9Vbt(Vbt, 'the Gemini Lake VBT made here');
  Check(not Vbt.Children[2].HotplugInverted, 'its port C is not inverted');
  Check(Vbt.EdpLowSwing, 'its panel 2 asks for the low voltage swing');
  CheckNumber(Vbt.Backlight.Controller, 1, 'its backlight on controller 1 (backlight_control, BDB 191 on)');
  CheckNumber(Vbt.Backlight.MinimumBrightness, 10, 'its backlight minimum (the entry''s, before BDB 234)');
  CheckNumber(Vbt.Backlight.BrightnessLevel, 200, 'its backlight level (level[], before BDB 234)');
  CheckNumber(Vbt.EdpPanel.BitsPerPixel, 24, 'its panel''s 24 bpp (color_depth)');
  Check((Vbt.EdpPanel.FastLinkRate = 270000) and (Vbt.EdpPanel.FastLinkLanes = 2) and
    (Vbt.EdpPanel.FastLinkSwing = 1) and (Vbt.EdpPanel.FastLinkPreEmphasis = 0),
    'its fast link parameters: 2.7 GHz, 2 lanes, swing 1, pre-emphasis 0');
  Builder.Data[BdbVersionOffset] := 190;
  ParseIntelVbt(@Builder.Data[0], Builder.Length, 10, Vbt);
  CheckNumber(Vbt.Backlight.Controller, 0, 'controller 0 before BDB 191');
  Builder.Data[BdbVersionOffset] := 195;
  ParseIntelVbt(@Builder.Data[0], Builder.Length, 10, Vbt);
  Check(Vbt.Valid and not Vbt.Children[0].HotplugInverted, 'hpd_invert is ignored before BDB 196');
end;

procedure RunAsusVbtChecks(const Path: string);
var
  Data: TBytes;
  Vbt: TIntelVbt;
begin
  if (Path = '') or not ReadWholeFile(Path, Data) then
  begin
    WriteLn('intel-gpu-test: the Asus E210MA VBT is skipped: no VBT at ', Path);
    Exit;
  end;
  ParseIntelVbt(@Data[0], Length(Data), 10, Vbt);
  CheckGen9Vbt(Vbt, 'the Asus E210MA''s VBT');
  Check(Vbt.Children[2].HotplugInverted, 'the Asus inverts port C too');
  Check(not Vbt.EdpLowSwing, 'the Asus panel keeps the normal swing (its nibble is 1)');
  Check((Vbt.Backlight.Controller = 0) and (Vbt.Backlight.MinimumBrightness = 0) and
    (Vbt.Backlight.BrightnessLevel = 180), 'the Asus backlight: controller 0, minimum 0, level 180');
  CheckNumber(Vbt.EdpPanel.BitsPerPixel, 18, 'the Asus panel''s 18 bpp');
  CheckNumber(Vbt.EdpPanel.FastLinkRate, 162000, 'the Asus fast link rate (code 0)');
end;

procedure RunGen9Tests(const VbtPath: string);
begin
  RunPlatformChecks;
  RunCdclkChecks;
  RunWatermarkChecks;
  RunSyntheticVbtChecks;
  RunAsusVbtChecks(VbtPath);
end;

end.
