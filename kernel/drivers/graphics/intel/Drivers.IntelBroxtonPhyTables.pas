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

  The PHY layout and the voltage swing tables follow Linux's
  drivers/gpu/drm/i915/display/intel_dpio_phy.c (bxt_dpio_phy_info,
  glk_dpio_phy_info, bxt_port_to_phy_channel), bxt_dpio_phy_regs.h,
  intel_display_regs.h (BXT_PHY_CTL_FAMILY, BXT_P_CR_GT_DISP_PWRON),
  intel_ddi_buf_trans.c (_bxt_trans_dp, _bxt_trans_edp, _bxt_trans_hdmi,
  bxt_get_buf_trans) and intel_ddi.c (index_to_dp_signal_levels,
  intel_ddi_hdmi_level):

  Copyright 2014-2016, 2020, 2023 Intel Corporation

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
  The DDI PHYs of Broxton and Gemini Lake, their pure part
  (docs/architecture/intel-graphics-gen9.md, "Mode setting"). Broxton has
  two DPIO PHYs: PHY0 (at 6C000h) with two channels, ports B and C, and
  PHY1 (162000h) for port A, which owns the resistor whose calibration
  (GRC) PHY0 copies. Gemini Lake has three single-channel PHYs: PHY0 port
  B, PHY1 port A (the resistor), PHY2 (163000h) port C. A channel's
  registers sit at the PHY's base plus the register's offset from PHY0's,
  channel 1 a fixed stride further; per-lane registers add 200h per lane
  pair and 80h for the odd lane; the "group" copies write all lanes.
  The voltage swing tables (margin, scale, its enable, de-emphasis) are
  picked by output: HDMI, eDP with the VBT's low swing, else DP. Tested
  on the host.
}
unit Drivers.IntelBroxtonPhyTables;

{$mode objfpc}

interface

const
  BroxtonPhyCount = 2;
  GeminiLakePhyCount = 3;
  MaximumBroxtonPhys = 3;
  NoBroxtonRcompPhy = -1;
  BroxtonSwingEntries = 10;

  { BXT_P_CR_GT_DISP_PWRON (the punit powers the PHYs whose bits are set). }
  BroxtonPhyPowerOn = $138090;
  { BXT_PHY_CTL_FAMILY's COMMON_RESET_DIS. }
  BroxtonPhyCommonResetDisable = LongWord(1) shl 31;

  { Registers by their PHY0 channel 0 / channel 1 offsets (_B / _C). }
  PhyPllEbb0: array[0..1] of LongWord = ($6C034, $6C340);
  PhyPllEbb4: array[0..1] of LongWord = ($6C038, $6C344);
  PhyPll0: array[0..1] of LongWord = ($6C100, $6C380);
  PhyPcsDw10Lanes01: array[0..1] of LongWord = ($6C428, $6C828);
  PhyPcsDw10Group: array[0..1] of LongWord = ($6CC28, $6CE28);
  PhyPcsDw12Lanes01: array[0..1] of LongWord = ($6C430, $6C830);
  PhyPcsDw12Lanes23: array[0..1] of LongWord = ($6C630, $6CA30);
  PhyPcsDw12Group: array[0..1] of LongWord = ($6CC30, $6CE30);
  PhyTxDw2Lane0: array[0..1] of LongWord = ($6C508, $6C908);
  PhyTxDw3Lane0: array[0..1] of LongWord = ($6C50C, $6C90C);
  PhyTxDw4Lane0: array[0..1] of LongWord = ($6C510, $6C910);
  PhyTxDw5Lane0: array[0..1] of LongWord = ($6C514, $6C914);
  PhyTxDw5Group: array[0..1] of LongWord = ($6CD14, $6CF14);
  PhyTxDw14Lane0: array[0..1] of LongWord = ($6C538, $6C938);
  { Common-lane registers, by their PHY0 offsets (_BC). }
  PhyCl1cmDw0 = $6C000;
  PhyCl1cmDw9 = $6C024;
  PhyCl1cmDw10 = $6C028;
  PhyCl1cmDw28 = $6C070;
  PhyCl2cmDw6 = $6C358;
  PhyRefDw3 = $6C18C;
  PhyRefDw6 = $6C198;
  PhyRefDw8 = $6C1A0;

type
  TBroxtonPhyInfo = record
    DualChannel: Boolean;
    { The PHY whose GRC this one copies, or NoBroxtonRcompPhy. }
    RcompPhy: LongInt;
    { Microseconds before COMMON_RESET_DIS. }
    ResetDelay: LongWord;
    PowerOnMask: LongWord;
    ChannelPorts: array[0..1] of LongInt;
  end;

  TBroxtonOutputKind = (BroxtonOutputHdmi, BroxtonOutputDisplayPort, BroxtonOutputEdp);

  { struct bxt_ddi_buf_trans. }
  TBroxtonSwingEntry = record
    Margin: Byte;
    Scale: Byte;
    ScaleEnable: Byte;
    DeEmphasis: Byte;
  end;
  TBroxtonSwingTable = array[0..BroxtonSwingEntries - 1] of TBroxtonSwingEntry;
  PBroxtonSwingTable = ^TBroxtonSwingTable;

function BroxtonPhyCountOf(GeminiLake: Boolean): LongInt;
function BroxtonPhyInfo(GeminiLake: Boolean; Phy: LongInt): TBroxtonPhyInfo;
{ bxt_port_to_phy_channel; False (PHY0 channel 0) for a port no PHY has. }
function BroxtonPortPhy(GeminiLake: Boolean; Port: LongInt; out Phy, Channel: LongInt): Boolean;
{ BXT_PHY_BASE. }
function BroxtonPhyBase(Phy: LongInt): LongWord;
{ _BXT_PHY: a common register (its PHY0 offset) of Phy. }
function BroxtonPhyRegister(Phy: LongInt; Offset: LongWord): LongWord;
{ _BXT_PHY_CH: a channel register (its two PHY0 offsets). }
function BroxtonChannelRegister(Phy, Channel: LongInt; const Offsets: array of LongWord): LongWord;
{ _BXT_PHY_CH_LN: a lane's copy. }
function BroxtonLaneRegister(Phy, Channel, Lane: LongInt; const Offsets: array of LongWord): LongWord;
{ BXT_PORT_PLL(phy, ch, index). }
function BroxtonPllRegister(Phy, Channel: LongInt; Index: LongWord): LongWord;
{ BXT_PHY_CTL_FAMILY(phy). }
function BroxtonPhyFamilyControl(Phy: LongInt): LongWord;
{ BXT_PORT_PLL_ENABLE(port). }
function BroxtonPortPllEnable(Port: LongInt): LongWord;

{ bxt_get_buf_trans. }
function BroxtonSwingTable(Kind: TBroxtonOutputKind; EdpLowSwing: Boolean): PBroxtonSwingTable;
{ intel_ddi_dp_level: the entry for a DP voltage swing and pre-emphasis
  level (0-3 each; the entry 9 has swing 3, pre-emphasis 0). -1 if the
  pair is not in the table. }
function BroxtonDisplayPortLevel(Swing, PreEmphasis: LongWord): LongInt;
{ intel_ddi_hdmi_level: the VBT's level shift (-1 for none: the table's
  default, entry 9), capped at the table. }
function BroxtonHdmiLevel(LevelShift: LongInt): LongInt;

implementation

const
  BroxtonPhys: array[0..BroxtonPhyCount - 1] of TBroxtonPhyInfo = (
    (DualChannel: True; RcompPhy: 1; ResetDelay: 0; PowerOnMask: 1 shl 0; ChannelPorts: (1, 2)),
    (DualChannel: False; RcompPhy: NoBroxtonRcompPhy; ResetDelay: 0; PowerOnMask: 1 shl 1; ChannelPorts: (0, -1)));
  GeminiLakePhys: array[0..GeminiLakePhyCount - 1] of TBroxtonPhyInfo = (
    (DualChannel: False; RcompPhy: 1; ResetDelay: 20; PowerOnMask: 1 shl 0; ChannelPorts: (1, -1)),
    (DualChannel: False; RcompPhy: NoBroxtonRcompPhy; ResetDelay: 20; PowerOnMask: 1 shl 3; ChannelPorts: (0, -1)),
    (DualChannel: False; RcompPhy: 1; ResetDelay: 20; PowerOnMask: 1 shl 1; ChannelPorts: (2, -1)));

  PhyBases: array[0..MaximumBroxtonPhys - 1] of LongWord = ($6C000, $162000, $163000);
  Phy0Base = $6C000;
  { _PHY_CTL_FAMILY_DDI, _EDP, _DDI_C. }
  FamilyControls: array[0..MaximumBroxtonPhys - 1] of LongWord = ($64C90, $64C80, $64CA0);
  PortPllEnables: array[0..2] of LongWord = ($46074, $46078, $4607C);

  DisplayPortSwings: TBroxtonSwingTable = (
    (Margin: 52; Scale: $9A; ScaleEnable: 0; DeEmphasis: 128),
    (Margin: 78; Scale: $9A; ScaleEnable: 0; DeEmphasis: 85),
    (Margin: 104; Scale: $9A; ScaleEnable: 0; DeEmphasis: 64),
    (Margin: 154; Scale: $9A; ScaleEnable: 0; DeEmphasis: 43),
    (Margin: 77; Scale: $9A; ScaleEnable: 0; DeEmphasis: 128),
    (Margin: 116; Scale: $9A; ScaleEnable: 0; DeEmphasis: 85),
    (Margin: 154; Scale: $9A; ScaleEnable: 0; DeEmphasis: 64),
    (Margin: 102; Scale: $9A; ScaleEnable: 0; DeEmphasis: 128),
    (Margin: 154; Scale: $9A; ScaleEnable: 0; DeEmphasis: 85),
    (Margin: 154; Scale: $9A; ScaleEnable: 1; DeEmphasis: 128));
  EdpLowSwings: TBroxtonSwingTable = (
    (Margin: 26; Scale: 0; ScaleEnable: 0; DeEmphasis: 128),
    (Margin: 38; Scale: 0; ScaleEnable: 0; DeEmphasis: 112),
    (Margin: 48; Scale: 0; ScaleEnable: 0; DeEmphasis: 96),
    (Margin: 54; Scale: 0; ScaleEnable: 0; DeEmphasis: 69),
    (Margin: 32; Scale: 0; ScaleEnable: 0; DeEmphasis: 128),
    (Margin: 48; Scale: 0; ScaleEnable: 0; DeEmphasis: 104),
    (Margin: 54; Scale: 0; ScaleEnable: 0; DeEmphasis: 85),
    (Margin: 43; Scale: 0; ScaleEnable: 0; DeEmphasis: 128),
    (Margin: 54; Scale: 0; ScaleEnable: 0; DeEmphasis: 101),
    (Margin: 48; Scale: 0; ScaleEnable: 0; DeEmphasis: 128));
  HdmiSwings: TBroxtonSwingTable = (
    (Margin: 52; Scale: $9A; ScaleEnable: 0; DeEmphasis: 128),
    (Margin: 52; Scale: $9A; ScaleEnable: 0; DeEmphasis: 85),
    (Margin: 52; Scale: $9A; ScaleEnable: 0; DeEmphasis: 64),
    (Margin: 42; Scale: $9A; ScaleEnable: 0; DeEmphasis: 43),
    (Margin: 77; Scale: $9A; ScaleEnable: 0; DeEmphasis: 128),
    (Margin: 77; Scale: $9A; ScaleEnable: 0; DeEmphasis: 85),
    (Margin: 77; Scale: $9A; ScaleEnable: 0; DeEmphasis: 64),
    (Margin: 102; Scale: $9A; ScaleEnable: 0; DeEmphasis: 128),
    (Margin: 102; Scale: $9A; ScaleEnable: 0; DeEmphasis: 85),
    (Margin: 154; Scale: $9A; ScaleEnable: 1; DeEmphasis: 128));
  { hdmi_default_entry: ARRAY_SIZE(_bxt_trans_hdmi) - 1. }
  HdmiDefaultEntry = BroxtonSwingEntries - 1;
  { index_to_dp_signal_levels: the entry of each swing (row) and
    pre-emphasis (column), -1 where the sum is above 3. }
  DisplayPortLevels: array[0..3, 0..3] of LongInt = (
    (0, 1, 2, 3),
    (4, 5, 6, -1),
    (7, 8, -1, -1),
    (9, -1, -1, -1));
  LaneStride = $200;
  OddLaneOffset = $80;

function BroxtonPhyCountOf(GeminiLake: Boolean): LongInt;
begin
  if GeminiLake then
    Result := GeminiLakePhyCount
  else
    Result := BroxtonPhyCount;
end;

function BroxtonPhyInfo(GeminiLake: Boolean; Phy: LongInt): TBroxtonPhyInfo;
begin
  if GeminiLake then
    Result := GeminiLakePhys[Phy]
  else
    Result := BroxtonPhys[Phy];
end;

function BroxtonPortPhy(GeminiLake: Boolean; Port: LongInt; out Phy, Channel: LongInt): Boolean;
var
  Index: LongInt;
  Info: TBroxtonPhyInfo;
begin
  for Index := 0 to BroxtonPhyCountOf(GeminiLake) - 1 do
  begin
    Info := BroxtonPhyInfo(GeminiLake, Index);
    if Info.ChannelPorts[0] = Port then
    begin
      Phy := Index;
      Channel := 0;
      Exit(True);
    end;
    if Info.DualChannel and (Info.ChannelPorts[1] = Port) then
    begin
      Phy := Index;
      Channel := 1;
      Exit(True);
    end;
  end;
  Phy := 0;
  Channel := 0;
  Result := False;
end;

function BroxtonPhyBase(Phy: LongInt): LongWord;
begin
  Result := PhyBases[Phy];
end;

function BroxtonPhyRegister(Phy: LongInt; Offset: LongWord): LongWord;
begin
  Result := BroxtonPhyBase(Phy) - Phy0Base + Offset;
end;

function BroxtonChannelRegister(Phy, Channel: LongInt; const Offsets: array of LongWord): LongWord;
begin
  { _PIPE(ch, a, b): a + ch x (b - a). }
  Result := BroxtonPhyBase(Phy) + (Offsets[0] - Phy0Base) + LongWord(Channel) * (Offsets[1] - Offsets[0]);
end;

function BroxtonLaneRegister(Phy, Channel, Lane: LongInt; const Offsets: array of LongWord): LongWord;
begin
  Result := BroxtonChannelRegister(Phy, Channel, Offsets) + LongWord(Lane shr 1) * LaneStride +
    LongWord(Lane and 1) * OddLaneOffset;
end;

function BroxtonPllRegister(Phy, Channel: LongInt; Index: LongWord): LongWord;
begin
  Result := BroxtonChannelRegister(Phy, Channel, PhyPll0) + Index * 4;
end;

function BroxtonPhyFamilyControl(Phy: LongInt): LongWord;
begin
  Result := FamilyControls[Phy];
end;

function BroxtonPortPllEnable(Port: LongInt): LongWord;
begin
  Result := PortPllEnables[Port];
end;

function BroxtonSwingTable(Kind: TBroxtonOutputKind; EdpLowSwing: Boolean): PBroxtonSwingTable;
begin
  if Kind = BroxtonOutputHdmi then
    Result := @HdmiSwings
  else if (Kind = BroxtonOutputEdp) and EdpLowSwing then
    Result := @EdpLowSwings
  else
    Result := @DisplayPortSwings;
end;

function BroxtonDisplayPortLevel(Swing, PreEmphasis: LongWord): LongInt;
begin
  if (Swing > 3) or (PreEmphasis > 3) then
    Exit(-1);
  Result := DisplayPortLevels[Swing, PreEmphasis];
end;

function BroxtonHdmiLevel(LevelShift: LongInt): LongInt;
begin
  if LevelShift < 0 then
    Result := HdmiDefaultEntry
  else
    Result := LevelShift;
  { intel_ddi_level: an entry past the table is its last. }
  if Result >= BroxtonSwingEntries then
    Result := BroxtonSwingEntries - 1;
end;

end.
