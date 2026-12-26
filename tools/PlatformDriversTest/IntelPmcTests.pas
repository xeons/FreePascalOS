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
  The Intel PMC core driver's logic (Drivers.IntelPmcCore) against a
  played Alder Lake PMC (the MSI Raider GE76's PCH map) and a Tiger
  Lake one: the tables written from Linux spot-checked, the SLP_S0
  step, LTR decoding and ignoring by ltr_show index, the low power
  modes from LPM_EN and LPM_PRI, the views' text in Linux's format,
  the writes, suspend and resume with the S0ix check and its
  diagnostics, the LPIT's residency counter.
}
unit IntelPmcTests;

{$mode objfpc}{$H+}

interface

procedure RunIntelPmcTests;

implementation

uses
  SysUtils,
  Io.ViewText,
  Drivers.IntelPmcTypes,
  Drivers.IntelPmcCore,
  Drivers.IntelPmcAdl,
  Drivers.IntelPmcTgl,
  Drivers.IntelPmcCnp,
  Drivers.IntelPmcMtl,
  Drivers.IntelPmcModels,
  PlatformTestChecks;

const
  RegisterBytes = $8000;

var
  Registers: array[0..MaximumPmcCount - 1, 0..RegisterBytes - 1] of Byte;
  Msrs: array[0..7] of QWord;
  MsrReadable: Boolean;
  Slept: LongWord;

function Read32(Context: Pointer; Pmc: LongInt; Offset: LongWord): LongWord;
begin
  Result := PLongWord(@Registers[Pmc, Offset])^;
end;

procedure Write32(Context: Pointer; Pmc: LongInt; Offset, Value: LongWord);
begin
  PLongWord(@Registers[Pmc, Offset])^ := Value;
end;

function Read8(Context: Pointer; Pmc: LongInt; Offset: LongWord): Byte;
begin
  Result := Registers[Pmc, Offset];
end;

function ReadMsr(Context: Pointer; Msr: LongWord; out Value: QWord): Boolean;
var
  Index: LongInt;
begin
  Value := 0;
  Result := MsrReadable;
  for Index := 0 to MsrMapCount - 1 do
    if MsrMap[Index].Mask = Msr then
      Value := Msrs[Index];
end;

procedure SleepFor(Context: Pointer; Milliseconds: LongWord);
begin
  Inc(Slept, Milliseconds);
end;

procedure Put(Pmc: LongInt; Offset, Value: LongWord);
begin
  Write32(nil, Pmc, Offset, Value);
end;

function Get(Pmc: LongInt; Offset: LongWord): LongWord;
begin
  Result := Read32(nil, Pmc, Offset);
end;

procedure MakeDevice(out Device: TPmcDevice; Info: PPmcDeviceInfo);
var
  Access: TPmcAccess;
begin
  FillChar(Registers, SizeOf(Registers), 0);
  Access.Context := nil;
  Access.Read32 := @Read32;
  Access.Write32 := @Write32;
  Access.Read8 := @Read8;
  Access.ReadMsr := @ReadMsr;
  Access.Sleep := @SleepFor;
  InitializePmcDevice(Device, Access);
  Device.Info := Info;
  Device.Pmcs[PmcIndexMain].Present := True;
  Device.Pmcs[PmcIndexMain].Map := Info^.Map;
end;

function Render(View: TPmcView; var Device: TPmcDevice): string;
var
  Buffer: array[0..65535] of Char;
  Text: TViewText;
begin
  StartViewText(Text, @Buffer[0], SizeOf(Buffer));
  View(Device, Text);
  Result := StrPas(@Buffer[0]);
end;

function FirstLine(const Text: string): string;
var
  Position: SizeInt;
begin
  Position := Pos(#10, Text);
  if Position = 0 then
    Result := Text
  else
    Result := Copy(Text, 1, Position - 1);
end;

function LineCount(const Text: string): LongInt;
var
  Index: SizeInt;
begin
  Result := 0;
  for Index := 1 to Length(Text) do
    if Text[Index] = #10 then
      Inc(Result);
end;

function Pad(const Text: string; Width: LongInt): string;
begin
  Result := Text;
  while Length(Result) < Width do
    Result := Result + ' ';
end;

function PadLeft(const Text: string; Width: LongInt): string;
begin
  Result := Text;
  while Length(Result) < Width do
    Result := ' ' + Result;
end;

procedure TestTables;
var
  Index: LongInt;
  Found: PPmcDeviceInfo;
begin
  { adl.c's adl_reg_map. }
  CheckNumber(AdlRegMap.SlpS0Offset, $1098, 'ADL slp_s0_offset (ADL_PMC_SLP_S0_RES_COUNTER_OFFSET)');
  CheckNumber(AdlRegMap.LtrIgnoreOffset, $1B0C, 'ADL ltr_ignore_offset');
  CheckNumber(AdlRegMap.LtrIgnoreMaximum, 23, 'ADL ltr_ignore_max');
  CheckNumber(AdlRegMap.LpmMapCount, 14, 'ADL lpm_num_maps');
  CheckNumber(AdlRegMap.LpmEnableOffset, $179C, 'ADL lpm_en_offset');
  CheckNumber(AdlRegMap.LpmResidencyOffset, $17A4, 'ADL lpm_residency_offset');
  CheckNumber(AdlRegMap.LpmResidencyCounterStepX2, 61, 'ADL lpm_res_counter_step_x2');
  CheckNumber(AdlRegMap.PpfearBuckets, 8, 'ADL ppfear_buckets');
  CheckNumber(AdlRegMap.Ppfear0Offset, $1D90, 'ADL ppfear0_offset');
  CheckNumber(AdlRegMap.PsonResidencyOffset, $18F8, 'ADL pson_residency_offset');
  Check(StrPas(AdlPfearMap[0].Name) = 'SPI/eSPI', 'ADL pfear map starts with SPI/eSPI');
  CheckNumber(AdlPfearMap[0].Mask, 4, 'SPI/eSPI is BIT(2)');
  Check(StrPas(AdlLtrShowMap[0].Name) = 'SOUTHPORT_A', 'ADL LTR map starts with SOUTHPORT_A');
  CheckNumber(AdlLtrShowMap[0].Mask, $1B60, 'SOUTHPORT_A is CNP_PMC_LTR_SPA');
  Index := 0;
  while AdlLtrShowMap[Index].Name <> nil do
    Inc(Index);
  CheckNumber(Index, 26, 'ADL ltr_show entries (24 IPs and the two totals)');
  Check(StrPas(AdlLtrShowMap[Index - 1].Name) = 'AGGREGATED_SYSTEM', 'the last is AGGREGATED_SYSTEM');
  Check(AdlPmcDev.SuspendCannonLake, 'ADL suspends as Cannon Lake');
  Check(AdlPmcDev.Map = @AdlRegMap, 'adl_pmc_dev''s map');
  Check(TglLPmcDev.Setup = PmcInitializeTigerLake, 'tgl_l reads the _DSM requirements');
  CheckNumber(MtlPmcDev.D3DeviceCount, 3, 'MTL D3 fixups (GNA, IPU, VPU)');
  CheckNumber(MtlPmcDev.D3Devices[0], $7E4C, 'MTL_GNA_PCI_DEV');
  CheckNumber(MtlPmcDev.PmcCount, 2, 'MTL has the main and IOE PMCs');
  Check(MtlPmcDev.Requirements = PmcRequirementsLpmTable, 'MTL reads the LPM table');
  Found := nil;
  for Index := 0 to High(PmcCpuModels) do
    if (PmcCpuModels[Index].Family = 6) and (PmcCpuModels[Index].Model = $97) then
      Found := PmcCpuModels[Index].Info;
  Check(Found = @AdlPmcDev, 'INTEL_ALDERLAKE (6, 0x97) is adl_pmc_dev');
  Found := nil;
  for Index := 0 to High(PmcCpuModels) do
    if (PmcCpuModels[Index].Family = 6) and (PmcCpuModels[Index].Model = $9A) then
      Found := PmcCpuModels[Index].Info;
  Check(Found = @TglLPmcDev, 'INTEL_ALDERLAKE_L (6, 0x9A) is tgl_l_pmc_dev');
  CheckNumber(Length(PmcCpuModels), 30, 'intel_pmc_core_ids has 30 models');
end;

procedure TestCounters;
var
  Device: TPmcDevice;
  NonSnoop, Snoop: QWord;
begin
  MakeDevice(Device, @AdlPmcDev);
  { ADL has no SLP_S0 counter: the LPM counter's 30.5 us tick, as
    GET_X2_COUNTER(61) = 30. }
  Put(0, $1098, 1000);
  CheckNumber(ReadPmcSlpS0Residency(Device), 30000, 'ADL SLP_S0 residency (1000 x 30)');
  CheckNumber(PmcMaximumHardwareSleep(Device), QWord($FFFFFFFF) * 30, 'ADL maximum hardware sleep');
  MakeDevice(Device, @CnpPmcDev);
  Put(0, CnpRegMap.SlpS0Offset, 1000);
  CheckNumber(ReadPmcSlpS0Residency(Device), 104000, 'CNP SLP_S0 residency (1000 x 0x68)');
  CheckNumber(ConvertPmcLtrScale(0), 1, 'LTR scale 0');
  CheckNumber(ConvertPmcLtrScale(5), 33554432, 'LTR scale 5');
  CheckNumber(ConvertPmcLtrScale(6), 0, 'LTR scale 6 is invalid');
  { Snoop 0x8803: required, scale 2 (1024), value 3; non-snoop 0x0C05:
    not required. }
  DecodePmcLtr($0C058803, NonSnoop, Snoop);
  CheckNumber(Snoop, 3072, 'snoop LTR 3 x 1024 ns');
  CheckNumber(NonSnoop, 0, 'non-snoop not required');
  DecodePmcLtr($84010000, NonSnoop, Snoop);
  CheckNumber(NonSnoop, 32, 'non-snoop LTR 1 x 32 ns (0x8401: required, scale 1)');
end;

procedure TestLtr;
var
  Device: TPmcDevice;
  Text: string;
  Line: string;
begin
  MakeDevice(Device, @AdlPmcDev);
  CheckNumber(SendPmcLtrIgnore(Device, 5, True), 0, 'ltr_ignore 5');
  CheckNumber(Get(0, $1B0C), $20, 'bit 5 of LTR_IGN');
  CheckNumber(SendPmcLtrIgnore(Device, 24, True), PmcErrorInvalid, 'index 24 is past ADL''s LTR_IGN bits');
  CheckNumber(SendPmcLtrIgnore(Device, 5, False), 0, 'ltr_restore 5');
  CheckNumber(Get(0, $1B0C), 0, 'bit 5 cleared');
  { Two PMCs: the second's indexes start after the first's 23 + 2 + 1. }
  Device.Pmcs[1].Present := True;
  Device.Pmcs[1].Map := @AdlRegMap;
  CheckNumber(SendPmcLtrIgnore(Device, 26 + 2, True), 0, 'ltr_ignore for the second PMC');
  CheckNumber(Get(1, $1B0C), $4, 'the second PMC''s bit 2');
  Device.Pmcs[1].Present := False;
  Put(0, $1B0C, $80000000);
  PmcLtrIgnoreAll(Device);
  CheckNumber(Get(0, $1B0C), $80000000 or ($FFFFFF and not $40), 'all ignored but the ME (index 6)');
  PmcLtrRestoreAll(Device);
  CheckNumber(Get(0, $1B0C), $80000000, 'restored');
  Put(0, $1B60, $0C058803);
  Put(0, $1B0C, 1);
  Text := Render(@ViewPmcLtr, Device);
  Line := '0'#9'PMC0:' + Pad('SOUTHPORT_A', 32) + #9'LTR: RAW: 0x' + Pad('c058803', 16) + #9'Non-Snoop(ns): ' +
    Pad('0', 16) + #9'Snoop(ns): ' + Pad('3072', 16) + #9'LTR_IGNORE: 1';
  CheckText(FirstLine(Text), Line, 'ltr_show''s first line');
  CheckNumber(LineCount(Text), 26, 'ltr_show lines');
  CheckNumber(WritePmcLtrIgnore(Device, '7'#10, 2), 2, 'echo 7 > ltr_ignore');
  CheckNumber(Get(0, $1B0C), $81, 'bit 7 set');
  CheckNumber(WritePmcLtrRestore(Device, '7', 1), 1, 'echo 7 > ltr_restore');
  CheckNumber(WritePmcLtrIgnore(Device, 'x', 1), PmcErrorInvalid, 'not a number');
end;

procedure TestModes;
var
  Device: TPmcDevice;
  Order: array[0..7] of Byte;
  Text: string;
begin
  MakeDevice(Device, @AdlPmcDev);
  Check(not VerifyPmcPriority(0, Order), 'LPM_PRI 0 is not verified');
  Check(not VerifyPmcPriority($11111111, Order), 'repeated levels are refused');
  Check(VerifyPmcPriority($01234567, Order), 'a permutation verifies');
  CheckNumber(Order[0], 7, 'mode 0''s level');
  { S0i2.0 and S0i3.0 enabled, LPM_PRI unusable: the default order. }
  Put(0, $179C, $9);
  GetPmcLowPowerModes(Device);
  CheckNumber(Device.Pmcs[0].LpmModeCount, 2, 'two modes');
  CheckNumber(Device.Pmcs[0].LpmEnabledModes[0], 0, 'S0i2.0 first (lowest priority)');
  CheckNumber(Device.Pmcs[0].LpmEnabledModes[1], 3, 'then S0i3.0');
  Put(0, $17A4, 100);
  Put(0, $17A4 + 12, 7);
  Text := Render(@ViewPmcSubstateResidencies, Device);
  CheckText(Text, 'pmc0 ' + PadLeft('Substate', 10) + ' ' + PadLeft('Residency', 15) + #10 +
    PadLeft('S0i2.0', 15) + ' ' + PadLeft('3050', 15) + #10 + PadLeft('S0i3.0', 15) + ' ' + PadLeft('213', 15) + #10,
    'substate_residencies (61 x 100 / 2, 61 x 7 / 2)');
  Put(0, $1704, 0);
  CheckText(Render(@ViewPmcLpmLatchMode, Device), '[c10] S0i2.0 S0i3.0 clear'#10, 'lpm_latch_mode (c10)');
  CheckNumber(WritePmcLpmLatchMode(Device, 'S0i3.0'#10, 7), 7, 'latch S0i3.0');
  CheckNumber(Get(0, $1704), $80000008, 'LPM_STS_LATCH_MODE with bit 3');
  CheckText(Render(@ViewPmcLpmLatchMode, Device), 'c10 S0i2.0 [S0i3.0] clear'#10, 'lpm_latch_mode (S0i3.0)');
  CheckNumber(WritePmcLpmLatchMode(Device, 'S0i3.1', 6), PmcErrorInvalid, 'a mode not enabled');
  CheckNumber(WritePmcLpmLatchMode(Device, 'c10', 3), 3, 'c10');
  CheckNumber(Get(0, $1704), $8, 'latch mode bit cleared');
  CheckNumber(WritePmcLpmLatchMode(Device, 'clear', 5), 5, 'clear');
  CheckNumber(Get(0, $1048), Etr3ClearLpmEvents, 'ETR3_CLEAR_LPM_EVENTS');
  { Requirements (_DSM): 8 modes x 14 maps. }
  Check(not TakePmcTigerLakeRequirements(Device, @Registers[1, 0], 100), 'a _DSM buffer of the wrong size');
  PLongWord(@Registers[1, 0])[0 + 3 * 14] := $1;
  Check(TakePmcTigerLakeRequirements(Device, @Registers[1, 0], 8 * 14 * 4), 'the _DSM buffer');
  Put(0, $170C, 1);
  Text := Render(@ViewPmcSubstateRequirements, Device);
  CheckText(FirstLine(Text), PadLeft('Element', 40) + ' | ' + PadLeft('S0i2.0', 9) + ' | ' + PadLeft('S0i3.0', 9) +
    ' | ' + PadLeft('Status', 9) + ' | ' + PadLeft('Live Status', 11) + ' |', 'substate_requirements header');
  CheckText(Copy(Text, Length(FirstLine(Text)) + 2, 200), 'pmc0: ' + PadLeft(StrPas(AdlLpmMaps[0][0].Name), 34) +
    ' | ' + PadLeft(' ', 9) + ' | ' + PadLeft('Required', 9) + ' | ' + PadLeft('Yes', 9) + ' | ' + PadLeft(' ', 11) + ' |'#10,
    'the one required element');
end;

procedure TestViews;
var
  Device: TPmcDevice;
  Text: string;
begin
  MakeDevice(Device, @AdlPmcDev);
  { PPFEAR0A bit 2 set: SPI/eSPI is gated. }
  Registers[0, $1D90] := $04;
  Text := Render(@ViewPmcPpfear, Device);
  CheckText(FirstLine(Text), 'PMC0:PCH IP: 0  - ' + Pad('SPI/eSPI', 32) + #9'State: Off', 'pch_ip_power_gating_status');
  CheckNumber(LineCount(Text), 34, 'ADL''s 34 IP blocks');
  Check(Pos('PCH IP: 1  - ' + Pad('XHCI', 32) + #9'State: On', Text) > 0, 'XHCI on');
  CheckText(Render(@ViewPmcSlpS0Residency, Device), '0'#10, 'slp_s0_residency_usec');
  Put(0, $1048, Etr3Cf9Lock or $5);
  CheckText(Render(@ViewPmcEtr3, Device), '0x80000000', 'etr3');
  CheckNumber(WritePmcEtr3(Device, '100000', 6), PmcErrorAccess, 'CF9 locked');
  Put(0, $1048, 0);
  CheckNumber(WritePmcEtr3(Device, '100000'#10, 7), 7, 'CF9GR set');
  CheckNumber(WritePmcEtr3(Device, '1', 1), PmcErrorInvalid, 'only CF9GR');
  Check(PmcHasView(Device, 'pch_ip_power_gating_status', False), 'ADL has the PPFEAR view');
  Check(not PmcHasView(Device, 'pll_status', False), 'ADL has no PLL view');
  Check(not PmcHasView(Device, 'slp_s0_debug_status', False), 'ADL has no SLP_S0 debug maps');
  Check(PmcHasView(Device, 'substate_status_registers', False), 'ADL has the substate registers');
  Check(not PmcHasView(Device, 'pson_residency_usec', False), 'PSON only when the firmware says');
  Check(PmcHasView(Device, 'pson_residency_usec', True), 'PSON with the property');
  { CNP: SLP_S0_DBG, the latch. }
  MakeDevice(Device, @CnpPmcDev);
  Put(0, CnpRegMap.SlpS0DebugOffset, CnpSlps0Dbg0Map[0].Mask);
  Text := Render(@ViewPmcSlpS0Debug, Device);
  CheckText(FirstLine(Text), 'SLP_S0_DBG: ' + Pad(StrPas(CnpSlps0Dbg0Map[0].Name), 32) + #9'State: Yes', 'slp_s0_debug_status');
  CheckNumber(WritePmcSlpS0DebugLatch(Device, 'Y', 1), 1, 'slp_s0_dbg_latch Y');
  Render(@ViewPmcSlpS0Debug, Device);
  Check(not Device.SlpS0DebugLatch, 'the latch is taken by a read');
  CheckNumber(Get(0, CnpRegMap.SlpS0DebugOffset) and CnpPmcLatchSlpS0Events, 0, 'and reset after');
  Device.TscKilohertz := 1000;
  MsrReadable := True;
  Msrs[6] := 5;
  Text := Render(@ViewPmcPackageCState, Device);
  Check(Pos(Pad('Package C10', 8) + ' : 5', Text) > 0, 'package_cstate_show');
  MsrReadable := False;
end;

procedure TestSuspend;
var
  Device: TPmcDevice;
  Buffer: array[0..8191] of Char;
  Log: TViewText;
begin
  MakeDevice(Device, @AdlPmcDev);
  MsrReadable := True;
  FillChar(Msrs, SizeOf(Msrs), 0);
  Put(0, $1098, 10);
  Check(PmcSuspend(Device, False), 'suspend');
  CheckNumber(Get(0, $1B0C), $FFFFFF and not $40, 'every LTR ignored but the ME''s (and the GbE''s)');
  CheckNumber(Device.S0ixCounter, 300, 'S0ix counter saved');
  Put(0, $1098, 110);
  StartViewText(Log, @Buffer[0], SizeOf(Buffer));
  PmcResume(Device, False, Log);
  CheckNumber(Get(0, $1B0C), 0, 'LTRs restored, the GbE''s too');
  Check(Device.LastS0ixKnown and not Device.LastS0ixFailed, 'S0ix reached');
  CheckNumber(Device.LastS0ixMicroseconds, 3000, 'hardware sleep 100 x 30 us');
  CheckNumber(Log.Length, 0, 'nothing to say');
  { Failed, deepest package C-state reached: SLP_S0's own report. }
  Device.WarnOnS0ixFailures := True;
  PmcSuspend(Device, False);
  Msrs[6] := 99;
  StartViewText(Log, @Buffer[0], SizeOf(Buffer));
  PmcResume(Device, False, Log);
  Check(Device.LastS0ixFailed, 'S0ix failed');
  Check(Pos('CPU did not enter SLP_S0!!! (S0ix cnt=3300)', StrPas(@Buffer[0])) = 1, 'the SLP_S0 report');
  Check(Pos('PMC0:LPM_STATUS_0:', StrPas(@Buffer[0])) > 0, 'with the LPM status registers');
  { Failed in the package: PC10 not reached. }
  PmcSuspend(Device, False);
  StartViewText(Log, @Buffer[0], SizeOf(Buffer));
  PmcResume(Device, False, Log);
  Check(Pos('CPU did not enter Package C10!!! (Package C10 cnt=0x63)', StrPas(@Buffer[0])) = 1, 'the PC10 report');
  Check(Pos('Prev Package C2 cnt = 0x0, Current Package C2 cnt = 0x0', StrPas(@Buffer[0])) > 0, 'each counter');
  { Through the firmware (S3): nothing saved or checked. }
  PmcSuspend(Device, True);
  StartViewText(Log, @Buffer[0], SizeOf(Buffer));
  PmcResume(Device, True, Log);
  Check(not Device.LastS0ixKnown, 'not checked after S3');
  MsrReadable := False;
end;

procedure TestLpit;
var
  Table: array[0..36 + 56 * 2 - 1] of Byte;
begin
  FillChar(Table, SizeOf(Table), 0);
  { A disabled descriptor, then an enabled one with a memory counter. }
  PLongWord(@Table[36 + 4])^ := 56;
  PLongWord(@Table[36 + 12])^ := 1;
  Table[36 + 36] := 0;
  PQWord(@Table[36 + 40])^ := $FE001000;
  PLongWord(@Table[92 + 4])^ := 56;
  Table[92 + 36] := 0;
  PQWord(@Table[92 + 40])^ := $FE00193C;
  CheckNumber(FindLpitResidencyAddress(@Table[0], SizeOf(Table)), $FE00193C, 'the enabled descriptor''s counter');
  Table[92 + 36] := 127;
  CheckNumber(FindLpitResidencyAddress(@Table[0], SizeOf(Table)), 0, 'a fixed hardware counter is not memory');
end;

procedure RunIntelPmcTests;
begin
  TestTables;
  TestCounters;
  TestLtr;
  TestModes;
  TestViews;
  TestSuspend;
  TestLpit;
end;

end.
