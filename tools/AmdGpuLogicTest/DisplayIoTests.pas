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
  AmdGpu.DisplayIoRegisters: each DCN's AUX engine, audio and DIG
  registers against the offsets and masks in Linux's
  dcn_3_0_0/3_0_2/3_1_4/3_2_0/3_2_1/4_1_0 headers, the counts of the
  resource pools (num_ddc, num_audio), the chips' differences (DCN 4.1's
  DIG_BE_CLK_CNTL, the two-bit DCCG_AUDIO_DTO_SEL, the AFMT's power
  routines), and the DisplayPort reference clock the clock managers
  start from (dentist_get_divider_from_did, the VCO from FbMult).
}
unit DisplayIoTests;

{$mode objfpc}

interface

procedure RunDisplayIoTests;

implementation

uses
  SysUtils,
  AmdTestSupport,
  AmdGpu.Discovery,
  AmdGpu.ChipFamilies,
  AmdGpu.RegisterTypes,
  AmdGpu.DisplayRegisters,
  AmdGpu.DisplayIoRegisters;

procedure CheckRegister(constref Register: TAmdRegister; Offset: LongWord; Segment: Byte; const What: string);
begin
  CheckNumber(Register.Offset, Offset, What + ' offset');
  CheckNumber(Register.Segment, Segment, What + ' segment');
end;

procedure TestChips;
var
  Io: TAmdDisplayIoRegisters;
begin
  { Navi 21 (dcn30_resource: six of each). }
  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 0, 0), Io), 'DCN 3.0.0 known');
  CheckNumber(Io.AuxCount, 6, 'DCN 3.0.0 AUX engines');
  CheckNumber(Io.DigCount, 6, 'DCN 3.0.0 DIGs');
  CheckNumber(Io.AudioCount, 6, 'DCN 3.0.0 audio endpoints');
  CheckRegister(Io.Digs[5].FrontEndControl, $258B, 2, 'DCN 3.0.0 DIG5_DIG_FE_CNTL');
  CheckRegister(Io.Digs[5].BackEndControl, $25B0, 2, 'DCN 3.0.0 DIG5_DIG_BE_CNTL');
  CheckRegister(Io.Digs[5].HotPlugStatus, $1F3C, 2, 'DCN 3.0.0 HPD5_DC_HPD_INT_STATUS');
  CheckNumber(Io.DtoSelectMask, $30, 'DCN 3.0.0 DCCG_AUDIO_DTO_SEL is two bits');
  Check(not Io.AfmtPowerRoutines, 'DCN 3.0.0 AFMT has no power routines (dcn30_afmt_funcs)');
  CheckNumber(Io.DpReferenceClockKhz, 730000, 'DCN 3.0.0 DPREFCLK (dcn3_clk_mgr_construct)');
  Check(Io.DpReferenceClock = AmdDpReferenceFixed, 'DCN 3.0 does not read the DFS');

  { Navi 22 and 23. }
  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 0, 2), Io), 'DCN 3.0.2 known');
  CheckNumber(Io.AuxCount, 5, 'DCN 3.0.2 AUX engines (num_ddc)');
  CheckNumber(Io.AudioCount, 5, 'DCN 3.0.2 audio endpoints (num_audio)');
  CheckRegister(Io.Aux[0].Control, $1F50, 2, 'DCN 3.0.2 DP_AUX0_AUX_CONTROL');
  CheckRegister(Io.Aux[3].SwData, $1FAA, 2, 'DCN 3.0.2 DP_AUX3_AUX_SW_DATA');
  CheckRegister(Io.Endpoints[7].Data, $03B1, 2, 'DCN 3.0.2 AZF0ENDPOINT7 data');
  CheckRegister(Io.Dto1Module, $00AF, 1, 'DCN 3.0.2 DCCG_AUDIO_DTO1_MODULE');
  CheckRegister(Io.Digs[0].BackEndControl, $20B0, 2, 'DCN 3.0.2 DIG0_DIG_BE_CNTL');
  CheckRegister(Io.Digs[3].BackEndEnableControl, $23B1, 2, 'DCN 3.0.2 DIG3_DIG_BE_EN_CNTL');
  CheckRegister(Io.Digs[1].AfmtMemoryPower, $2187, 2, 'DCN 3.0.2 AFMT1_AFMT_MEM_PWR');
  CheckNumber(Io.DtoSelectMask, $30, 'DCN 3.0.2 DCCG_AUDIO_DTO_SEL is two bits');
  CheckNumber(Io.DpReferenceClockKhz, 730000, 'DCN 3.0.2 DPREFCLK');

  { Navi 24: dcn_3_0_2's offsets, two of each. }
  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 0, 3), Io), 'DCN 3.0.3 known');
  CheckNumber(Io.AuxCount, 2, 'DCN 3.0.3 AUX engines');
  CheckNumber(Io.AudioCount, 2, 'DCN 3.0.3 audio endpoints');
  CheckRegister(Io.Digs[1].AfmtMemoryPower, $2187, 2, 'DCN 3.0.3 AFMT1_AFMT_MEM_PWR');

  { Phoenix. }
  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 1, 4), Io), 'DCN 3.1.4 known');
  CheckRegister(Io.Digs[0].BackEndControl, $20B1, 2, 'DCN 3.1.4 DIG0_DIG_BE_CNTL');
  CheckRegister(Io.Digs[0].BackEndModeControl, $20B1, 2, 'DCN 3.1.4 DIG_MODE is in DIG_BE_CNTL');
  CheckRegister(Io.Digs[3].BackEndEnableControl, $23B2, 2, 'DCN 3.1.4 DIG3_DIG_BE_EN_CNTL');
  CheckRegister(Io.Digs[2].DpSecControl, $232B, 2, 'DCN 3.1.4 DP2_DP_SEC_CNTL');
  CheckRegister(Io.Digs[3].HotPlugStatus, $1F2C, 2, 'DCN 3.1.4 HPD3_DC_HPD_INT_STATUS');
  CheckNumber(Io.DtoSelectMask, $70, 'DCN 3.1.4 DCCG_AUDIO_DTO_SEL is three bits');
  Check(Io.AfmtPowerRoutines, 'DCN 3.1.4 AFMT has afmt31_poweron and _powerdown');
  CheckNumber(Io.DpReferenceClockKhz, 600000, 'DCN 3.1.4 DPREFCLK (dcn314_clk_mgr_construct)');
  CheckNumber(Io.BackEndMode.Mask, $00070000, 'DCN 3.1.4 DIG_MODE');
  CheckNumber(Io.BackEndClockEnable.Mask, 0, 'DCN 3.1.4 needs no back end clock');

  { Navi 31 and 32, Navi 33. }
  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 2, 0), Io), 'DCN 3.2.0 known');
  CheckRegister(Io.Digs[1].AfmtMemoryPower, $2187, 2, 'DCN 3.2.0 AFMT1_AFMT_MEM_PWR');
  Check(not Io.AfmtPowerRoutines, 'DCN 3.2.0 uses afmt3 (no power routines)');
  CheckNumber(Io.DpReferenceClockKhz, 716666, 'DCN 3.2.0 DPREFCLK before the snapshot');
  Check(Io.DpReferenceClock = AmdDpReferenceFromDfs, 'DCN 3.2.0 takes the boot snapshot');
  CheckNumber(Io.ClockPllRequest, $16E37, 'DCN 3.2.0 mmCLK1_CLK_PLL_REQ');
  CheckNumber(Io.ClockDpReferenceDivider, $16E6F, 'DCN 3.2.0 mmCLK1_CLK2_DFS_CNTL');
  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 2, 1), Io), 'DCN 3.2.1 known');
  CheckNumber(Io.AuxCount, 5, 'DCN 3.2.1 AUX engines');
  CheckRegister(Io.Aux[0].Control, $1F50, 2, 'DCN 3.2.1 DP_AUX0_AUX_CONTROL');
  CheckRegister(Io.Digs[3].BackEndEnableControl, $23B2, 2, 'DCN 3.2.1 DIG3_DIG_BE_EN_CNTL');
  CheckNumber(Io.ClockPllRequest, $16E37, 'DCN 3.2.1 mmCLK01_CLK0_CLK_PLL_REQ');
  CheckNumber(Io.ClockDpReferenceDivider, $16E6A, 'DCN 3.2.1 mmCLK01_CLK0_CLK2_DFS_CNTL');
  CheckNumber(Io.DefaultVcoKhz, 4300000, 'DCN 3.2 default VCO');

  { Navi 4x (dcn_4_1_0). }
  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(4, 0, 1), Io), 'DCN 4.0.1 known');
  CheckNumber(Io.AuxCount, 4, 'DCN 4.0.1 AUX engines');
  CheckNumber(Io.DigCount, 4, 'DCN 4.0.1 DIGs');
  CheckNumber(Io.AudioCount, 4, 'DCN 4.0.1 audio endpoints');
  CheckRegister(Io.Aux[0].Control, $16B2, 2, 'DCN 4.0.1 DP_AUX0_AUX_CONTROL');
  CheckRegister(Io.Aux[3].SwData, $170C, 2, 'DCN 4.0.1 DP_AUX3_AUX_SW_DATA');
  CheckRegister(Io.Digs[0].BackEndControl, $20BC, 2, 'DCN 4.0.1 DIG0_DIG_BE_CNTL');
  CheckRegister(Io.Digs[0].BackEndModeControl, $20BB, 2, 'DCN 4.0.1 DIG_BE_MODE is in DIG_BE_CLK_CNTL');
  CheckRegister(Io.Digs[3].BackEndEnableControl, $2429, 2, 'DCN 4.0.1 DIG3_DIG_BE_EN_CNTL');
  CheckRegister(Io.Digs[1].AfmtMemoryPower, $21AB, 2, 'DCN 4.0.1 AFMT1_AFMT_MEM_PWR');
  CheckRegister(Io.Digs[2].DpSecControl, $2389, 2, 'DCN 4.0.1 DP2_DP_SEC_CNTL');
  CheckRegister(Io.Digs[3].HotPlugStatus, $1772, 2, 'DCN 4.0.1 HPD3_DC_HPD_INT_STATUS');
  CheckNumber(Io.BackEndMode.Mask, $00000007, 'DCN 4.0.1 DIG_BE_MODE');
  CheckNumber(Io.BackEndEnable.Mask, $00000001, 'DCN 4.0.1 DIG_BE_ENABLE');
  CheckNumber(Io.BackEndClockEnable.Mask, $00000010, 'DCN 4.0.1 DIG_BE_CLK_EN (dcn401_is_dig_enabled)');
  CheckNumber(Io.DtoSelectMask, $30, 'DCN 4.0.1 DCCG_AUDIO_DTO_SEL is two bits');
  CheckNumber(Io.DpReferenceClockKhz, 720000, 'DCN 4.0.1 DPREFCLK before the snapshot');
  CheckNumber(Io.ClockDpReferenceDivider, $16E6F, 'DCN 4.0.1 mmCLK01_CLK0_CLK2_DFS_CNTL');
  CheckNumber(Io.DefaultVcoKhz, 4500000, 'DCN 4.0.1 default VCO');

  Check(not ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 5, 0), Io), 'DCN 3.5 (Strix) not listed');
  Check(not ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 0, 1), Io), 'DCN 3.0.1 (Van Gogh) not listed');
end;

procedure TestDcnRecord;
var
  Registers: TAmdDcnRegisters;
begin
  Check(ChooseAmdDcnRegisters(AmdGenerationNavi3x, AmdIpVersion(3, 2, 1), Registers) and Registers.HasIo and
    (Registers.Io.AuxCount = 5), 'Navi 33''s DCN record has its display I/O');
  Check(ChooseAmdDcnRegisters(AmdGenerationNavi2x, AmdIpVersion(3, 0, 0), Registers) and Registers.HasIo and
    (Registers.Io.DigCount = 6), 'Navi 21''s DCN record has six DIGs');
  Check(ChooseAmdDcnRegisters(AmdGenerationNavi2x, AmdIpVersion(3, 0, 1), Registers) and not Registers.HasIo,
    'an unlisted Navi 2x DCN keeps its pipes but has no display I/O');
end;

procedure TestReferenceClock;
var
  Io: TAmdDisplayIoRegisters;
begin
  { dentist_get_divider_from_did's four ranges and its clamps. }
  CheckNumber(AmdDentistDivider(0), 8, 'DID under the first base is the first');
  CheckNumber(AmdDentistDivider($18), 24, 'DID 0x18: divider 6.00');
  CheckNumber(AmdDentistDivider($40), 64, 'DID 0x40: divider 16.00');
  CheckNumber(AmdDentistDivider($41), 66, 'DID 0x41: divider 16.50');
  CheckNumber(AmdDentistDivider($60), 128, 'DID 0x60: divider 32.00');
  CheckNumber(AmdDentistDivider($7E), 248, 'DID 0x7E: divider 62.00');
  CheckNumber(AmdDentistDivider($7F), 512, 'DID 0x7F: divider 128.00');
  CheckNumber(AmdDentistDivider($1FF), 512, 'DID over the maximum is the maximum');
  { FbMult 43 = 4.3 GHz; with the fraction 0.5 = 4.35 GHz; 0 = the default. }
  CheckNumber(AmdDentistVcoKhz($0000002B, 4300000), 4300000, 'VCO from FbMult_int 43');
  CheckNumber(AmdDentistVcoKhz($8000002B, 4300000), 4350000, 'VCO with FbMult_frac one half');
  CheckNumber(AmdDentistVcoKhz($00001000, 4500000), 4500000, 'VCO 0 (PllSpineDiv only) takes the default');
  { Navi 33: 4 x 4.3 GHz / 24 = 716666 kHz; Navi 48: 4 x 4.5 GHz / 25 = 720000 kHz. }
  ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 2, 1), Io);
  CheckNumber(AmdDpReferenceClockKhz(Io, $2B, $18), 716666, 'DCN 3.2.1 boot snapshot DPREFCLK');
  CheckNumber(AmdDpReferenceClockKhz(Io, 0, $18), 716666, 'DCN 3.2.1 with the default VCO');
  CheckNumber(AmdDpReferenceClockKhz(Io, $2B, $20), 537500, 'DCN 3.2.1 with DID 0x20 (divider 8.00)');
  ChooseAmdDisplayIoRegisters(AmdIpVersion(4, 0, 1), Io);
  CheckNumber(AmdDpReferenceClockKhz(Io, $2D, $19), 720000, 'DCN 4.0.1 boot snapshot DPREFCLK');
  ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 0, 2), Io);
  CheckNumber(AmdDpReferenceClockKhz(Io, $2B, $18), 730000, 'DCN 3.0.2 keeps its constant');
end;

procedure RunDisplayIoTests;
begin
  TestChips;
  TestDcnRecord;
  TestReferenceClock;
end;

end.
