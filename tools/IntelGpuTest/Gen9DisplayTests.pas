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
  The Gen9 LP mode-setting arithmetic (docs/architecture/intel-graphics-gen9.md,
  "Mode setting"): the port PLLs' DP dividers, the HDMI divider search
  and the register values (intel_dpll_mgr.c, intel_dpll.c; the expected
  dividers worked out apart from the driver), the DDI PHYs' layout
  against bxt_dpio_phy_regs.h's literal offsets, and the voltage swing
  tables and levels (intel_ddi_buf_trans.c, intel_ddi.c).
}
unit Gen9DisplayTests;

{$mode objfpc}

interface

procedure RunGen9DisplayTests;

implementation

uses
  SysUtils,
  IntelTestSupport,
  Drivers.IntelGen9Dpll,
  Drivers.IntelBroxtonPhyTables;

procedure CheckDividers(PortClock, P1, P2, M2, Vco: LongWord);
var
  Dividers: TBroxtonDividers;
  State: TBroxtonPllState;
  Name: string;
begin
  Name := IntToStr(PortClock) + ' kHz HDMI';
  Check(FindBroxtonHdmiDividers(PortClock, Dividers), Name + ' has dividers');
  Check((Dividers.P1 = P1) and (Dividers.P2 = P2) and (Dividers.M2 = M2) and (Dividers.Vco = Vco) and
    (Dividers.Dot = PortClock), Name + ': p1 ' + IntToStr(Dividers.P1) + ' p2 ' + IntToStr(Dividers.P2) + ' m2 0x' +
    IntToHex(Dividers.M2, 7) + ' vco ' + IntToStr(Dividers.Vco));
  Check(ComputeBroxtonPllState(Dividers, PortClock, State), Name + ': a state');
  CheckNumber(BroxtonPllFrequency(State), PortClock, Name + ' reads back from its state');
end;

procedure RunPllChecks;
var
  Dividers: TBroxtonDividers;
  State: TBroxtonPllState;
begin
  Check(BroxtonDisplayPortDividers(162000, Dividers) and (Dividers.Vco = 6480000) and (Dividers.P = 40),
    'RBR: VCO 6.48 GHz, P 40');
  Check(BroxtonDisplayPortDividers(540000, Dividers) and (Dividers.Vco = 5400000) and (Dividers.Dot = 540000),
    'HBR2: VCO 5.4 GHz');
  Check(not BroxtonDisplayPortDividers(123456, Dividers) and (Dividers.Dot = 162000),
    'a rate not in bxt_dp_clk_val: RBR''s dividers, refused');

  Check(BroxtonDisplayPortDividers(270000, Dividers) and ComputeBroxtonPllState(Dividers, 270000, State), 'HBR');
  CheckNumber(State.Ebb0, $8100, 'HBR EBB_0: p1 4, p2 1');
  CheckNumber(State.Pll0, 27, 'HBR PLL_0: m2 integer 27');
  Check((State.Pll2 = 0) and (State.Pll3 = 0), 'HBR: no m2 fraction');
  CheckNumber(State.Pll6, $10803, 'HBR PLL_6 at a 5.4 GHz VCO: prop 3, int 8, gain 1');
  CheckNumber(State.Pll8, 9, 'HBR PLL_8: target count 9');
  CheckNumber(State.Pll9, 5 shl 1, 'PLL_9: lock threshold 5');
  CheckNumber(State.Pll10, $08003C00, 'PLL_10: DCO amplitude 15, override');
  CheckNumber(State.Ebb4, $2000, 'EBB_4: the 10-bit clock');
  CheckNumber(State.PcsDw12, $4D, 'HBR lane stagger 0x0d, strap override');
  CheckNumber(BroxtonPllFrequency(State), 270000, 'HBR reads back');

  Check(BroxtonDisplayPortDividers(162000, Dividers) and ComputeBroxtonPllState(Dividers, 162000, State), 'RBR');
  Check((State.Pll0 = 32) and (State.Pll2 = $19999A) and (State.Pll3 = $10000),
    'RBR: m2 32.4 (integer 32, fraction 0x19999a enabled)');
  CheckNumber(State.Pll6, $30904, 'RBR PLL_6 at 6.48 GHz: prop 4, int 9, gain 3');
  CheckNumber(State.Pll8, 8, 'RBR PLL_8: target count 8');

  CheckDividers(148500, 3, 3, $85A6666, 6682500);
  CheckDividers(74250, 3, 6, $85A6666, 6682500);
  CheckDividers(297000, 4, 1, $76CCCCD, 5940000);
  CheckDividers(25175, 4, 12, $78D70A4, 6042000);
  CheckDividers(594000, 2, 1, $76CCCCD, 5940000);
  Check(FindBroxtonHdmiDividers(297000, Dividers) and ComputeBroxtonPllState(Dividers, 297000, State) and
    (State.Pll6 = (5 or (11 shl 8) or (3 shl 16))) and (State.PcsDw12 = $58), '297 MHz: prop 5, int 11, stagger 0x18');
  Check(not FindBroxtonHdmiDividers(700000, Dividers), 'above 594 MHz: no dividers');
  Dividers.Vco := 4000000;
  Check(not ComputeBroxtonPllState(Dividers, 100000, State), 'a VCO outside the ranges is refused');
end;

procedure RunPhyChecks;
var
  Phy: LongInt;
  Channel: LongInt;
begin
  Check(BroxtonPortPhy(False, 0, Phy, Channel) and (Phy = 1) and (Channel = 0), 'Broxton port A: PHY1');
  Check(BroxtonPortPhy(False, 1, Phy, Channel) and (Phy = 0) and (Channel = 0), 'Broxton port B: PHY0 channel 0');
  Check(BroxtonPortPhy(False, 2, Phy, Channel) and (Phy = 0) and (Channel = 1), 'Broxton port C: PHY0 channel 1');
  Check(BroxtonPortPhy(True, 2, Phy, Channel) and (Phy = 2) and (Channel = 0), 'Gemini Lake port C: PHY2');
  Check(not BroxtonPortPhy(True, 3, Phy, Channel), 'no port D');
  CheckNumber(BroxtonPllRegister(1, 0, 0), $162100, '_PORT_PLL_0_A');
  CheckNumber(BroxtonPllRegister(0, 0, 0), $6C100, '_PORT_PLL_0_B');
  CheckNumber(BroxtonPllRegister(0, 1, 0), $6C380, '_PORT_PLL_0_C');
  CheckNumber(BroxtonPllRegister(2, 0, 10), $163128, 'Gemini Lake PHY2''s PORT_PLL_10');
  CheckNumber(BroxtonChannelRegister(1, 0, PhyPllEbb0), $162034, '_PORT_PLL_EBB_0_A');
  CheckNumber(BroxtonChannelRegister(0, 1, PhyPllEbb4), $6C344, '_PORT_PLL_EBB_4_C');
  CheckNumber(BroxtonChannelRegister(1, 0, PhyPcsDw12Group), $162C30, '_PORT_PCS_DW12_GRP_A');
  CheckNumber(BroxtonChannelRegister(1, 0, PhyPcsDw12Lanes23), $162630, '_PORT_PCS_DW12_LN23_A');
  CheckNumber(BroxtonChannelRegister(0, 1, PhyPcsDw10Group), $6CE28, '_PORT_PCS_DW10_GRP_C');
  CheckNumber(BroxtonLaneRegister(1, 0, 0, PhyTxDw2Lane0), $162508, '_PORT_TX_DW2_LN0_A');
  CheckNumber(BroxtonLaneRegister(1, 0, 1, PhyTxDw2Lane0), $162588, 'lane 1: +80h');
  CheckNumber(BroxtonLaneRegister(0, 1, 3, PhyTxDw14Lane0), $6CBB8, 'port C lane 3''s TX_DW14: +280h');
  CheckNumber(BroxtonChannelRegister(0, 1, PhyTxDw5Group), $6CF14, '_PORT_TX_DW5_GRP_C');
  CheckNumber(BroxtonPhyRegister(1, PhyCl1cmDw0), $162000, '_PORT_CL1CM_DW0_A');
  CheckNumber(BroxtonPhyRegister(1, PhyRefDw3), $16218C, '_PORT_REF_DW3_A');
  CheckNumber(BroxtonPhyRegister(0, PhyRefDw8), $6C1A0, '_PORT_REF_DW8_BC');
  Check((BroxtonPhyFamilyControl(0) = $64C90) and (BroxtonPhyFamilyControl(1) = $64C80) and
    (BroxtonPhyFamilyControl(2) = $64CA0), 'BXT_PHY_CTL_FAMILY of PHY0, 1, 2');
  CheckNumber(BroxtonPortPllEnable(2), $4607C, 'BXT_PORT_PLL_ENABLE(C)');
  Check((BroxtonPhyInfo(False, 0).PowerOnMask = 1) and (BroxtonPhyInfo(True, 1).PowerOnMask = 8) and
    (BroxtonPhyInfo(True, 2).PowerOnMask = 2), 'the punit power bits');
  Check(BroxtonPhyInfo(False, 0).DualChannel and (BroxtonPhyInfo(False, 0).RcompPhy = 1) and
    (BroxtonPhyInfo(True, 1).RcompPhy = NoBroxtonRcompPhy) and (BroxtonPhyInfo(True, 0).ResetDelay = 20) and
    (BroxtonPhyInfo(False, 1).ResetDelay = 0), 'dual channel, rcomp PHY and reset delays');
end;

procedure RunSwingChecks;
var
  Table: PBroxtonSwingTable;
begin
  Table := BroxtonSwingTable(BroxtonOutputHdmi, False);
  Check((Table^[9].Margin = 154) and (Table^[9].Scale = $9A) and (Table^[9].ScaleEnable = 1) and
    (Table^[9].DeEmphasis = 128), 'HDMI entry 9: 1200 mV');
  Check((Table^[8].Margin = 102) and (Table^[8].DeEmphasis = 85), 'HDMI entry 8 (the Asus VBT''s level shift)');
  Check(BroxtonSwingTable(BroxtonOutputEdp, True)^[0].Margin = 26, 'eDP low swing: 200 mV');
  Check(BroxtonSwingTable(BroxtonOutputEdp, False)^[0].Margin = 52, 'eDP without low swing uses the DP table');
  Check(BroxtonSwingTable(BroxtonOutputDisplayPort, True)^[3].Margin = 154, 'DP entry 3: 400 mV, 9.5 dB');
  CheckNumber(BroxtonHdmiLevel(-1), 9, 'HDMI default: the last entry');
  CheckNumber(BroxtonHdmiLevel(8), 8, 'HDMI level shift 8');
  CheckNumber(BroxtonHdmiLevel(12), 9, 'a level past the table: its last');
  Check((BroxtonDisplayPortLevel(1, 1) = 5) and (BroxtonDisplayPortLevel(2, 1) = 8) and
    (BroxtonDisplayPortLevel(3, 0) = 9) and (BroxtonDisplayPortLevel(2, 2) = -1), 'DP swing / pre-emphasis entries');
end;

procedure RunGen9DisplayTests;
begin
  RunPllChecks;
  RunPhyChecks;
  RunSwingChecks;
end;

end.
