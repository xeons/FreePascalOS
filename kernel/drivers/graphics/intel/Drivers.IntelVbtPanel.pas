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

  The block layouts and their meaning follow Linux's
  drivers/gpu/drm/i915/display/intel_vbt_defs.h (struct bdb_edp, struct
  bdb_lfp_backlight) and intel_bios.c (parse_edp, vbt_edp_to_pps_delays,
  parse_lfp_backlight):

  Copyright 2006-2016 Intel Corporation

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
  The VBT's eDP and LFP backlight blocks for the panel type
  (docs/architecture/intel-graphics-gen9.md, "Panel power and
  backlight"): the panel's power sequencing delays, its bits per pixel,
  fast link parameters, low swing choice and PWM delays; its backlight's
  type, PWM frequency, polarity, minimum, controller and starting level.
  Bytes past a block's end read as zero, as Linux's copies of short
  blocks do. Called by Drivers.IntelVbt's parser.
}
unit Drivers.IntelVbtPanel;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.IntelVbt;

procedure ParseVbtEdp(var Vbt: TIntelVbt; Block: PByte; BlockSize: LongWord);
procedure ParseVbtBacklight(var Vbt: TIntelVbt; Block: PByte; BlockSize: LongWord);

implementation

const
  { struct bdb_edp: 16 power sequences of 10 bytes, color_depth (2 bits
    per panel), 16 fast link parameters (2 bytes), sdrrs_msa_timing_delay,
    edp_s3d_feature, edp_t3_optimization, edp_vswing_preemph (a nibble
    per panel), fast_link_training, dpcd_600h_write_required, then 16
    pwm_delays of 4 bytes. }
  EdpPowerSequenceBytes = 10;
  EdpColorDepthOffset = 160;
  EdpFastLinkOffset = 164;
  EdpVswingPreemphasisOffset = 204;
  EdpPwmDelaysOffset = 216;
  { EDP_18BPP, EDP_24BPP, EDP_30BPP; EDP_RATE_1_62 ...; EDP_LANE_1, 2, 4. }
  EdpBitsPerPixel: array[0..3] of LongWord = (18, 24, 30, 0);
  EdpRates: array[0..3] of LongWord = (162000, 270000, 540000, 0);
  { struct bdb_lfp_backlight: entry_size, 16 entries, level[16], then
    backlight_control[16] (type 3:0, controller 7:4; BDB 191 on). }
  BacklightTypePwm = 2;
  BrightnessLevelOffset = 129;
  BrightnessMinimumOffset = 193;
  PrecisionBitsOffset = 257;
  BacklightEntryMinimumBytes = 6;
  PanelTypes = 16;

function ByteAt(Block: PByte; BlockSize, Offset: LongWord): Byte;
begin
  if Offset < BlockSize then
    Result := Block[Offset]
  else
    Result := 0;
end;

function WordAt(Block: PByte; BlockSize, Offset: LongWord): Word;
begin
  Result := Word(ByteAt(Block, BlockSize, Offset)) or (Word(ByteAt(Block, BlockSize, Offset + 1)) shl 8);
end;

function LongWordAt(Block: PByte; BlockSize, Offset: LongWord): LongWord;
begin
  Result := LongWord(WordAt(Block, BlockSize, Offset)) or (LongWord(WordAt(Block, BlockSize, Offset + 2)) shl 16);
end;

procedure ParseVbtEdp(var Vbt: TIntelVbt; Block: PByte; BlockSize: LongWord);
var
  Panel: LongWord;
  Entry: LongWord;
  Link: Byte;
  Levels: Byte;
  Nibbles: QWord;
begin
  if (Block = nil) or (Vbt.PanelType = NoVbtPanel) or
     (LongWord(Vbt.PanelType + 1) * EdpPowerSequenceBytes > BlockSize) then
    Exit;
  Panel := Vbt.PanelType;
  { vbt_edp_to_pps_delays: t1_t3, t8, t9, t10, t11_t12. }
  Entry := Panel * EdpPowerSequenceBytes;
  Vbt.PowerSequence.PowerUpToAux := WordAt(Block, BlockSize, Entry);
  Vbt.PowerSequence.BacklightOnDelay := WordAt(Block, BlockSize, Entry + 2);
  Vbt.PowerSequence.BacklightOffDelay := WordAt(Block, BlockSize, Entry + 4);
  Vbt.PowerSequence.PowerDownDelay := WordAt(Block, BlockSize, Entry + 6);
  Vbt.PowerSequence.PowerCycleDelay := WordAt(Block, BlockSize, Entry + 8);
  Vbt.PowerSequence.Valid := True;
  Vbt.EdpPanel.BitsPerPixel := EdpBitsPerPixel[(LongWordAt(Block, BlockSize, EdpColorDepthOffset) shr
    (Panel * 2)) and 3];
  { edp_fast_link_params: rate 3:0, lanes 7:4; pre-emphasis 3:0,
    voltage swing 7:4. }
  Link := ByteAt(Block, BlockSize, EdpFastLinkOffset + Panel * 2);
  Levels := ByteAt(Block, BlockSize, EdpFastLinkOffset + Panel * 2 + 1);
  if (Link and $F) <= 2 then
    Vbt.EdpPanel.FastLinkRate := EdpRates[Link and $F];
  case Link shr 4 of
    0: Vbt.EdpPanel.FastLinkLanes := 1;
    1: Vbt.EdpPanel.FastLinkLanes := 2;
    3: Vbt.EdpPanel.FastLinkLanes := 4;
  end;
  Vbt.EdpPanel.FastLinkPreEmphasis := Levels and 3;
  Vbt.EdpPanel.FastLinkSwing := (Levels shr 4) and 3;
  if Vbt.Version >= 173 then
  begin
    Nibbles := QWord(LongWordAt(Block, BlockSize, EdpVswingPreemphasisOffset)) or
      (QWord(LongWordAt(Block, BlockSize, EdpVswingPreemphasisOffset + 4)) shl 32);
    Vbt.EdpLowSwing := ((Nibbles shr (Panel * 4)) and $F) = 0;
  end;
  if Vbt.Version >= 186 then
  begin
    Vbt.EdpPanel.PwmOnToBacklightEnable := WordAt(Block, BlockSize, EdpPwmDelaysOffset + Panel * 4);
    Vbt.EdpPanel.BacklightDisableToPwmOff := WordAt(Block, BlockSize, EdpPwmDelaysOffset + Panel * 4 + 2);
  end;
end;

procedure ParseVbtBacklight(var Vbt: TIntelVbt; Block: PByte; BlockSize: LongWord);
var
  EntrySize: LongWord;
  Entry: LongWord;
  Method: Byte;
  Panel: LongWord;
  Level: Word;
  Minimum: Word;
  Scale: Boolean;
begin
  if (Block = nil) or (BlockSize < 1) or (Vbt.PanelType = NoVbtPanel) then
    Exit;
  Panel := Vbt.PanelType;
  EntrySize := Block[0];
  { Linux takes only the entry size it knows (sizeof the entry, 6). }
  if (EntrySize <> BacklightEntryMinimumBytes) or (1 + (Panel + 1) * EntrySize > BlockSize) then
    Exit;
  Entry := 1 + Panel * EntrySize;
  Vbt.Backlight.Valid := True;
  Vbt.Backlight.Present := (Block[Entry] and 3) = BacklightTypePwm;
  if not Vbt.Backlight.Present then
    Exit;
  Vbt.Backlight.Controller := 0;
  if Vbt.Version >= 191 then
  begin
    Method := ByteAt(Block, BlockSize, 1 + PanelTypes * EntrySize + PanelTypes + Panel);
    Vbt.Backlight.Controller := Method shr 4;
  end;
  Vbt.Backlight.ActiveLow := (Block[Entry] and $04) <> 0;
  Vbt.Backlight.PwmFrequencyHertz := WordAt(Block, BlockSize, Entry + 1);
  if Vbt.Version >= 234 then
  begin
    { brightness_level[16] and brightness_min_level[16] (a 16-bit level
      and a reserved word each), brightness_precision_bits[16] (BDB 236
      on): a 16-bit minimum is scaled to 0-255. }
    Level := WordAt(Block, BlockSize, BrightnessLevelOffset + Panel * 4);
    Minimum := WordAt(Block, BlockSize, BrightnessMinimumOffset + Panel * 4);
    if Vbt.Version >= 236 then
      Scale := ByteAt(Block, BlockSize, PrecisionBitsOffset + Panel) = 16
    else
      Scale := Level > 255;
    if Scale then
      Minimum := Minimum div 255;
    if Minimum > 255 then
      Minimum := 255;
    Vbt.Backlight.MinimumBrightness := Minimum;
    Vbt.Backlight.BrightnessLevel := Level;
  end
  else
  begin
    Vbt.Backlight.MinimumBrightness := Block[Entry + 3];
    Vbt.Backlight.BrightnessLevel := ByteAt(Block, BlockSize, 1 + PanelTypes * EntrySize + Panel);
  end;
end;

end.
