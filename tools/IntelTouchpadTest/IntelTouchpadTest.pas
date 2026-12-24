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
  Host test of the Intel laptop touchpad's platform side, the parts with
  no hardware in them: the LPSS I2C platforms' clocks and line timings
  (Drivers.IntelLpssPlatforms) and the DesignWare counts they give,
  with the firmware's FMCN-style packages and the SDA hold register
  (Drivers.DesignWareI2cTiming); the Intel GPIO layout's ACPI numbers
  to community, group and registers on Alder Lake-P and Meteor Lake-P
  (Drivers.IntelGpioLayout); an interrupt pad's PADCFG0
  (Drivers.IntelGpioPads); the ACPI companion's _ADR
  (Firmware.AcpiPciAddress); ELAN's HID over I2C quirk
  (Drivers.I2cHidProtocol). And the Broxton class SoCs' LPSS functions
  and GPIO communities (Broxton, Apollo Lake, Gemini Lake: the ASUS
  VivoBook E210MA's 31B4 and INT3453, the Acer's 5AB4 and INT3452).

  The expectations are the MSI Raider GE76 12UE's: an ELAN 04F3:30AA
  touchpad on \_SB.PC00.I2C0 (PCI 00:15.0, 8086:51E8), its line ACPI
  GPIO 332 of the INTC1055 controller (Linux: intel-gpio 332).
}
program IntelTouchpadTest;

{$mode objfpc}

uses
  SysUtils,
  Firmware.AcpiPciAddress,
  Drivers.IntelLpssPlatforms,
  Drivers.DesignWareI2cTiming,
  Drivers.IntelGpioLayout,
  Drivers.IntelGpioPads,
  Drivers.I2cHidProtocol;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: AnsiString);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('FAILED: ', What);
  end;
end;

procedure CheckEqual(Actual, Expected: Int64; const What: AnsiString);
begin
  Check(Actual = Expected, Format('%s: %d (0x%x) instead of %d (0x%x)', [What, Actual, Actual, Expected, Expected]));
end;

{ --- LPSS platforms and the DesignWare counts --------------------------------------- }

procedure TestLpssPlatforms;
var
  Platform: TLpssI2cPlatform;
begin
  Check(FindLpssI2cPlatform($51E8, Platform), 'Alder Lake-P I2C #0 (51E8) is known');
  Check(StrComp(Platform.Name, 'Alder Lake-P') = 0, '51E8 is Alder Lake-P');
  CheckEqual(Platform.ClockKilohertz, 133000, 'Alder Lake-P clock');
  CheckEqual(Platform.SdaHoldNanoseconds, 42, 'Alder Lake-P SDA hold');
  CheckEqual(Platform.SdaFallNanoseconds, 171, 'Alder Lake-P SDA fall');
  CheckEqual(Platform.SclFallNanoseconds, 208, 'Alder Lake-P SCL fall');
  Check(FindLpssI2cPlatform($51C5, Platform) and FindLpssI2cPlatform($51D9, Platform) and
    FindLpssI2cPlatform($51EB, Platform), 'the other Alder Lake-P I2C functions');
  Check(FindLpssI2cPlatform($A0E8, Platform), 'Tiger Lake-LP I2C #0');
  CheckEqual(Platform.ClockKilohertz, 120000, 'Tiger Lake-LP clock');
  CheckEqual(Platform.SdaHoldNanoseconds, 230, 'Tiger Lake-LP SDA hold');
  CheckEqual(Platform.SdaFallNanoseconds, 0, 'Tiger Lake-LP SDA fall (the default)');
  Check(FindLpssI2cPlatform($7E78, Platform) and (Platform.ClockKilohertz = 133000), 'Meteor Lake-P: 133 MHz');
  Check(FindLpssI2cPlatform($02E8, Platform) and (Platform.ClockKilohertz = 216000), 'Comet Lake: 216 MHz');
  Check(FindLpssI2cPlatform($A878, Platform) and (Platform.ClockKilohertz = 100000), 'Lunar Lake: 100 MHz');
  Check(not FindLpssI2cPlatform($51E3, Platform), 'an Alder Lake function that is no I2C one');
  Check(not FindLpssI2cPlatform($1234, Platform), 'an unknown id');
  CheckEqual(LpssFunctionType($00000000), LpssTypeI2c, 'CAPS type 0: I2C');
  CheckEqual(LpssFunctionType($00000120), LpssTypeSpi, 'CAPS type 2: SPI');
  Check(LpssHasDma($00000000), 'CAPS without NO_IDMA: DMA');
  Check(not LpssHasDma($00000100), 'CAPS with NO_IDMA');
  CheckEqual(LpssResetsReleased, 7, 'RESETS out of reset');
  CheckEqual(LpssResets, $204, 'RESETS offset');
  CheckEqual(LpssRemapAddressLow, $240, 'REMAP_ADDR offset');
  CheckEqual(LpssCapabilities, $2FC, 'CAPS offset');
end;

procedure TestLpssTiming;
var
  Timing: TDesignWareTiming;
  Values: array[0..2] of QWord;
begin
  { Linux's i2c-designware: HCNT = clk x (t + SDA fall) - 3, LCNT =
    clk x (t + SCL fall) - 1, at 133 MHz with 171 / 208 ns. }
  ComputeTimingWithFalls(I2cModeStandard, 133000, 171, 208, Timing);
  CheckEqual(Timing.HighCount, 552, 'standard HCNT at 133 MHz');
  CheckEqual(Timing.LowCount, 652, 'standard LCNT at 133 MHz');
  ComputeTimingWithFalls(I2cModeFast, 133000, 171, 208, Timing);
  CheckEqual(Timing.HighCount, 100, 'fast HCNT at 133 MHz');
  CheckEqual(Timing.LowCount, 200, 'fast LCNT at 133 MHz');
  ComputeTimingWithFalls(I2cModeFastPlus, 133000, 171, 208, Timing);
  CheckEqual(Timing.HighCount, 54, 'fast plus HCNT at 133 MHz');
  CheckEqual(Timing.LowCount, 93, 'fast plus LCNT at 133 MHz');
  ComputeTimingWithFalls(I2cModeFast, 150000, 0, 0, Timing);
  CheckEqual(Timing.HighCount, 132, 'no falls given: 300 ns (as ComputeTiming)');
  { Gemini Lake: 171 / 290 ns (the E210MA's FMCN of two, 0x6B / 0xD2,
    is ignored as Linux ignores it: these are what Linux computes). }
  ComputeTimingWithFalls(I2cModeFast, 133000, 171, 290, Timing);
  CheckEqual(Timing.HighCount, 100, 'Gemini Lake fast HCNT');
  CheckEqual(Timing.LowCount, 210, 'Gemini Lake fast LCNT');
  ComputeTimingWithFalls(I2cModeStandard, 133000, 171, 290, Timing);
  CheckEqual(Timing.HighCount, 552, 'Gemini Lake standard HCNT');
  CheckEqual(Timing.LowCount, 663, 'Gemini Lake standard LCNT');
  CheckEqual(SdaHoldCounts(133000, 313), 42, 'Gemini Lake SDA hold 313 ns at 133 MHz');
  CheckEqual(SdaHoldCounts(133000, 207), 28, 'Apollo Lake SDA hold 207 ns at 133 MHz');
  CheckEqual(SdaHoldCounts(133000, 42), 6, 'SDA hold 42 ns at 133 MHz');
  CheckEqual(SdaHoldCounts(120000, 230), 28, 'SDA hold 230 ns at 120 MHz');
  { The firmware's FMCN: HCNT, LCNT, SDA hold. }
  Timing.SdaHold := 0;
  Values[0] := $62;
  Values[1] := $C8;
  Values[2] := $1E;
  Check(TimingFromFirmwareValues(Values, 3, Timing), 'an FMCN package');
  CheckEqual(Timing.HighCount, $62, 'FMCN HCNT');
  CheckEqual(Timing.LowCount, $C8, 'FMCN LCNT');
  CheckEqual(Timing.SdaHold, $1E, 'FMCN SDA hold');
  Timing.SdaHold := 0;
  Check(not TimingFromFirmwareValues(Values, 2, Timing) and (Timing.SdaHold = 0),
    'a package of two (the VivoBook E210MA''s FMCN) is ignored, as Linux ignores it');
  Values[0] := 0;
  Check(not TimingFromFirmwareValues(Values, 3, Timing), 'a zero HCNT is refused');
  Values[0] := $10000;
  Check(not TimingFromFirmwareValues(Values, 3, Timing), 'an HCNT over 16 bits is refused');
  Values[0] := $62;
  Check(not TimingFromFirmwareValues(Values, 1, Timing), 'a package of one');
  CheckEqual(SdaHoldRegister(0, 6, 133000), $00010006, 'hold 6, receive hold made 1');
  CheckEqual(SdaHoldRegister($00020005, 0, 133000), $00020005, 'the controller''s hold kept');
  CheckEqual(SdaHoldRegister(0, 0, 133000), $00010028, 'no hold anywhere: 300 ns');
  CheckEqual(SdaHoldRegister($00030009, $1E, 133000), $0003001E, 'the firmware''s over the controller''s');
end;

{ --- Broxton class LPSS: Broxton, Apollo Lake, Gemini Lake --------------------------- }

procedure TestBroxtonClassLpss;
var
  Platform: TLpssI2cPlatform;
  Other: TLpssOtherFunction;
  Id: Word;
  Index: Integer;
  AllI2c: Boolean;
begin
  { The VivoBook E210MA's touchpad bus: 00:17.0, I2C 4. }
  Check(FindLpssI2cPlatform($31B4, Platform), 'Gemini Lake I2C 4 (31B4) is known');
  Check(StrComp(Platform.Name, 'Gemini Lake') = 0, '31B4 is Gemini Lake');
  CheckEqual(Platform.ClockKilohertz, 133000, 'Gemini Lake clock');
  CheckEqual(Platform.SdaHoldNanoseconds, 313, 'Gemini Lake SDA hold');
  CheckEqual(Platform.SdaFallNanoseconds, 171, 'Gemini Lake SDA fall');
  CheckEqual(Platform.SclFallNanoseconds, 290, 'Gemini Lake SCL fall');
  { The Acer's: 00:17.0 and 00:17.1 (5AB4, 5AB6). }
  Check(FindLpssI2cPlatform($5AB4, Platform) and (StrComp(Platform.Name, 'Apollo Lake') = 0),
    'Apollo Lake I2C 4 (5AB4)');
  CheckEqual(Platform.ClockKilohertz, 133000, 'Apollo Lake clock');
  CheckEqual(Platform.SdaHoldNanoseconds, 207, 'Apollo Lake SDA hold');
  CheckEqual(Platform.SdaFallNanoseconds, 171, 'Apollo Lake SDA fall');
  CheckEqual(Platform.SclFallNanoseconds, 208, 'Apollo Lake SCL fall');
  Check(FindLpssI2cPlatform($0AAC, Platform) and (Platform.Family = LpssBroxtonClass) and
    (Platform.SdaHoldNanoseconds = 42), 'Broxton A I2C 0: the Broxton values');
  Check(FindLpssI2cPlatform($1ABA, Platform) and (Platform.Family = LpssBroxtonClass), 'Broxton B I2C 7');
  { Eight I2C functions each, the even ids from the base. }
  AllI2c := True;
  for Index := 0 to 7 do
    AllI2c := AllI2c and FindLpssI2cPlatform($31AC + 2 * Index, Platform) and
      FindLpssI2cPlatform($5AAC + 2 * Index, Platform) and FindLpssI2cPlatform($0AAC + 2 * Index, Platform) and
      FindLpssI2cPlatform($1AAC + 2 * Index, Platform);
  Check(AllI2c, 'I2C 0-7 of every Broxton class SoC');
  Check(not FindLpssI2cPlatform($31AD, Platform), 'an odd id between them is none');
  Check(not FindLpssI2cPlatform($31BC, Platform), 'Gemini Lake HS-UART 0 is no I2C function');
  { Their HS-UART and SPI functions, by name only. }
  Check(FindLpssOtherFunction($31BC, Other) and (Other.FunctionType = LpssTypeUart) and (Other.Number = 0),
    '31BC: HS-UART 0');
  Check(StrComp(Other.Name, 'Gemini Lake') = 0, '31BC is Gemini Lake''s');
  CheckEqual(Other.ClockKilohertz, 100000, 'LPSS UART clock (bxt_uart_info)');
  Check(FindLpssOtherFunction($31EE, Other) and (Other.FunctionType = LpssTypeUart) and (Other.Number = 3),
    '31EE: HS-UART 3');
  Check(FindLpssOtherFunction($31C2, Other) and (Other.FunctionType = LpssTypeSpi) and (Other.Number = 0),
    '31C2: SPI 0');
  Check(FindLpssOtherFunction($31C6, Other) and (Other.FunctionType = LpssTypeSpi) and (Other.Number = 2),
    '31C6: SPI 2');
  Check(FindLpssOtherFunction($5AC0, Other) and (Other.Number = 2) and (StrComp(Other.Name, 'Apollo Lake') = 0),
    '5AC0: Apollo Lake HS-UART 2');
  Check(FindLpssOtherFunction($1AEE, Other) and (StrComp(Other.Name, 'Broxton') = 0), '1AEE: Broxton HS-UART 3');
  Check(not FindLpssOtherFunction($31B4, Other), 'an I2C function is not among them');
  Check(not FindLpssOtherFunction($318C, Other), 'the processor thermal device (00:00.1) is not');
  CheckEqual(LpssOtherIdCount, 28, 'four SoCs of seven UART and SPI functions');
  Check(LpssI2cIdCount + LpssOtherIdCount <= 192, 'the driver''s match table holds them');
  AllI2c := True;
  for Index := 0 to LpssOtherIdCount - 1 do
  begin
    Id := LpssOtherIdAt(Index);
    AllI2c := AllI2c and FindLpssOtherFunction(Id, Other) and not FindLpssI2cPlatform(Id, Platform);
  end;
  Check(AllI2c, 'every UART and SPI id is found and is no I2C one');
end;

{ --- Intel GPIO -------------------------------------------------------------------- }

procedure TestBroxtonClassGpio;
var
  Soc: PIntelGpioSoc;
  Location: TIntelPadLocation;
begin
  Check(FindIntelGpioSoc('INT3453') = nil, 'INT3453 without a _UID: no layout');
  Check(FindIntelGpioSocOfUnique('INT3453', 0) = nil, 'INT3453 _UID 0: none');
  Check(FindIntelGpioSocOfUnique('INT3453', 5) = nil, 'INT3453 _UID 5: none');
  Check(FindIntelGpioSocOfUnique('INTC1055', 7) = FindIntelGpioSoc('INTC1055'), 'Alder Lake-P whatever its _UID');
  { Gemini Lake: GPO1 (_UID 1) is the northwest community, GPO0 (2) the north one. }
  Soc := FindIntelGpioSocOfUnique('INT3453', 1);
  Check((Soc <> nil) and (StrComp(Soc^.Name, 'Gemini Lake northwest community') = 0), 'INT3453 _UID 1: northwest');
  if Soc <> nil then
  begin
    CheckEqual(Soc^.CommunityCount, 1, 'one community a device');
    CheckEqual(Soc^.GroupCount, 3, 'northwest: 80 pads in groups of 32');
    CheckEqual(IntelGpioNumberLimit(Soc), 80, 'northwest GPIO numbers: its pads');
    Check(LocateIntelGpio(Soc, 79, Location), 'GPIO 79 (GPIO_214)');
    CheckEqual(Location.Pad, 79, 'pad 79');
    CheckEqual(Location.Group, 2, 'the third group');
    CheckEqual(Location.BitInGroup, 15, 'its bit 15');
    CheckEqual(Location.PadOwnershipOffset, $20 + (8 + 1) * 4, 'PAD_OWN: four a group before it, then 15 div 8');
    CheckEqual(Location.PadOwnershipShift, 28, 'PAD_OWN nibble');
    CheckEqual(Location.HostOwnershipOffset, $B0 + 8, 'HOSTSW_OWN at 0xB0 (Gemini Lake)');
    CheckEqual(Location.LockOffset, $80 + 16, 'PADCFGLOCK at 0x80');
    CheckEqual(Location.TransmitLockOffset, $80 + 20, 'PADCFGLOCKTX');
    CheckEqual(Location.InterruptStatusOffset, $108, 'GPI_IS at 0x100');
    CheckEqual(Location.InterruptEnableOffset, $118, 'GPI_IE at 0x110');
    CheckEqual(IntelPadConfigOffset(Location, $500, IntelPadConfigStride($00900000)), $500 + 79 * 8,
      'PADCFG0 two registers a pad');
    Check(not LocateIntelGpio(Soc, 80, Location), 'GPIO 80: past the community');
  end;
  Soc := FindIntelGpioSocOfUnique('INT3453', 4);
  Check((Soc <> nil) and (IntelGpioNumberLimit(Soc) = 35) and (Soc^.GroupCount = 2), 'Gemini Lake SCC: 35 pads');
  Soc := FindIntelGpioSocOfUnique('INT3453', 3);
  Check((Soc <> nil) and (IntelGpioNumberLimit(Soc) = 20) and (Soc^.GroupCount = 1), 'Gemini Lake audio: 20 pads');
  Check(FindIntelGpioSocOfUnique('INT3453', 2) <> nil, 'Gemini Lake north');
  { Apollo Lake: its own register offsets. }
  Soc := FindIntelGpioSocOfUnique('INT3452', 1);
  Check((Soc <> nil) and (IntelGpioNumberLimit(Soc) = 78), 'Apollo Lake north: 78 pads');
  if Soc <> nil then
  begin
    Check(LocateIntelGpio(Soc, 40, Location), 'Apollo Lake north GPIO 40');
    CheckEqual(Location.Group, 1, 'in the second group');
    CheckEqual(Location.BitInGroup, 8, 'its bit 8');
    CheckEqual(Location.PadOwnershipOffset, $20 + (4 + 1) * 4, 'PAD_OWN');
    CheckEqual(Location.HostOwnershipOffset, $84, 'HOSTSW_OWN at 0x80 (Apollo Lake)');
    CheckEqual(Location.LockOffset, $68, 'PADCFGLOCK at 0x60');
    CheckEqual(Location.InterruptStatusOffset, $104, 'GPI_IS');
    CheckEqual(Location.InterruptEnableOffset, $114, 'GPI_IE');
  end;
  Check((FindIntelGpioSocOfUnique('INT3452', 2) <> nil) and
    (IntelGpioNumberLimit(FindIntelGpioSocOfUnique('INT3452', 2)) = 77), 'Apollo Lake northwest: 77');
  Check((FindIntelGpioSocOfUnique('INT3452', 3) <> nil) and
    (IntelGpioNumberLimit(FindIntelGpioSocOfUnique('INT3452', 3)) = 47), 'Apollo Lake west: 47');
  Check((FindIntelGpioSocOfUnique('INT3452', 4) <> nil) and
    (IntelGpioNumberLimit(FindIntelGpioSocOfUnique('INT3452', 4)) = 43), 'Apollo Lake southwest: 43');
  Check(FindIntelGpioSocOfUnique('INT3452', 5) = nil, 'Apollo Lake has no fifth community');
  { Broxton: five. }
  Check((FindIntelGpioSocOfUnique('INT34D1', 1) <> nil) and
    (IntelGpioNumberLimit(FindIntelGpioSocOfUnique('INT34D1', 1)) = 83), 'Broxton north: 83');
  Check((FindIntelGpioSocOfUnique('INT34D1', 5) <> nil) and
    (IntelGpioNumberLimit(FindIntelGpioSocOfUnique('INT34D1', 5)) = 20), 'Broxton south: 20');
end;


procedure TestAlderLakeLayout;
var
  Soc: PIntelGpioSoc;
  Location: TIntelPadLocation;
begin
  Soc := FindIntelGpioSoc('INTC1055');
  Check(Soc <> nil, 'INTC1055 (Alder Lake-P) has a layout');
  Check(FindIntelGpioSoc('intc1055') = Soc, 'ids compare without case');
  Check(FindIntelGpioSoc('INT34C5') = Soc, 'Tiger Lake-LP shares it');
  Check(FindIntelGpioSoc('AMDI0030') = nil, 'not an Intel controller');
  if Soc = nil then
    Exit;
  CheckEqual(Soc^.CommunityCount, 4, 'Alder Lake-P communities');
  CheckEqual(IntelGpioNumberLimit(Soc), 360, 'GPIO numbers end after GPP_R');
  { The GE76's touchpad line. }
  Check(LocateIntelGpio(Soc, 332, Location), 'GPIO 332 is in a group');
  Check(StrComp(IntelGpioGroup(Soc, Location.Group)^.Name, 'GPP_E') = 0, 'GPIO 332 is in GPP_E');
  CheckEqual(Location.BitInGroup, 12, 'GPIO 332 is GPP_E12');
  CheckEqual(Location.Pad, 238, 'GPIO 332 is pad 238');
  CheckEqual(Location.Community, 2, 'GPIO 332 is in the third community');
  CheckEqual(Location.PadInCommunity, 67, 'GPIO 332 is the community''s pad 67');
  CheckEqual(Location.GpioNumber, 332, 'its number back');
  CheckEqual(Location.PadOwnershipOffset, $44, 'PAD_OWN register (after GPP_C, GPP_F, HVCMOS: 8, then 1)');
  CheckEqual(Location.PadOwnershipShift, 16, 'PAD_OWN nibble');
  CheckEqual(Location.HostOwnershipOffset, $BC, 'HOSTSW_OWN of GPP_E');
  CheckEqual(Location.LockOffset, $98, 'PADCFGLOCK of GPP_E');
  CheckEqual(Location.TransmitLockOffset, $9C, 'PADCFGLOCKTX of GPP_E');
  CheckEqual(Location.InterruptStatusOffset, $10C, 'GPI_IS of GPP_E');
  CheckEqual(Location.InterruptEnableOffset, $12C, 'GPI_IE of GPP_E');
  CheckEqual(GroupBit(Location.BitInGroup), $1000, 'its bit in GPI_IS / GPI_IE');
  CheckEqual(IntelPadConfigOffset(Location, $700, IntelPadConfigStride($00920000)), $700 + 67 * 16,
    'PADCFG0 with four registers a pad');
  CheckEqual(IntelPadConfigOffset(Location, $400, IntelPadConfigStride($00900000)), $400 + 67 * 8,
    'PADCFG0 with two registers a pad');
  Check(LocateIntelGpio(Soc, 0, Location) and (Location.Pad = 0) and (Location.Community = 0) and
    (Location.PadOwnershipOffset = $20) and (Location.InterruptEnableOffset = $120), 'GPIO 0: GPP_B0');
  Check(LocateIntelGpio(Soc, 32, Location) and (Location.Pad = 26) and (Location.InterruptStatusOffset = $104) and
    (Location.PadOwnershipOffset = $20 + 4 * 4), 'GPIO 32: GPP_T0 (GPP_B took four PAD_OWN registers)');
  Check(LocateIntelGpio(Soc, 352, Location) and (Location.Pad = 260) and (Location.Community = 3),
    'GPIO 352: GPP_R0');
  Check(not LocateIntelGpio(Soc, 26, Location), 'GPIO 26: past GPP_B''s 26 pads');
  Check(not LocateIntelGpio(Soc, 350, Location), 'GPIO 350: between GPP_E and GPP_R');
  Check(not LocateIntelGpio(Soc, 360, Location), 'GPIO 360: past the end');
  Check(LocateIntelPad(Soc, 12, 0, Location) and (Location.GpioNumber = -1) and (Location.Pad = 251),
    'JTAG has no GPIO numbers');
  Check(not LocateIntelPad(Soc, 0, 26, Location), 'GPP_B has no pad 26');
end;

procedure TestMeteorLakeLayout;
var
  Soc: PIntelGpioSoc;
  Location: TIntelPadLocation;
begin
  Soc := FindIntelGpioSoc('INTC1083');
  Check((Soc <> nil) and (Soc <> FindIntelGpioSoc('INTC1055')), 'INTC1083 (Meteor Lake-P) has its own layout');
  if Soc = nil then
    Exit;
  CheckEqual(Soc^.CommunityCount, 5, 'Meteor Lake-P communities');
  Check(LocateIntelGpio(Soc, 133, Location), 'GPIO 133');
  Check(StrComp(IntelGpioGroup(Soc, Location.Group)^.Name, 'GPP_E') = 0, 'GPIO 133 is in GPP_E');
  CheckEqual(Location.Pad, 83, 'GPIO 133 is pad 83');
  CheckEqual(Location.Community, 1, 'in the second community');
  CheckEqual(Location.PadInCommunity, 30, 'its pad 30');
  CheckEqual(Location.PadOwnershipOffset, $C0, 'PAD_OWN after GPP_A''s four');
  CheckEqual(Location.PadOwnershipShift, 20, 'PAD_OWN nibble');
  CheckEqual(Location.HostOwnershipOffset, $144, 'HOSTSW_OWN');
  CheckEqual(Location.LockOffset, $118, 'PADCFGLOCK');
  CheckEqual(Location.InterruptStatusOffset, $204, 'GPI_IS');
  CheckEqual(Location.InterruptEnableOffset, $214, 'GPI_IE');
end;

procedure TestInterruptPad;
const
  { A pad the firmware left unused: no event, routed to the I/O APIC,
    input and output off; reset configuration bits and the RX state
    kept. }
  Unused = LongWord($C4100302);
begin
  CheckEqual(InterruptPadConfig(Unused, True, True, False), LongWord($C0800102), 'level, active low');
  CheckEqual(InterruptPadConfig(Unused, False, False, False), LongWord($C2000102), 'edge, active high');
  CheckEqual(InterruptPadConfig(Unused, False, True, False), LongWord($C2800102), 'falling edge');
  CheckEqual(InterruptPadConfig(Unused, True, False, True), LongWord($C6000102), 'both edges: no inversion');
  CheckEqual(InterruptPadConfig($00000C00, True, True, False), $00800100, 'a native function made a GPIO');
  Check(PadConfigServesInterrupt($00800100, True, True, False), 'a level low pad serves');
  Check(PadConfigServesInterrupt($00800102, True, True, False), 'its level does not matter');
  Check(not PadConfigServesInterrupt($02800100, True, True, False), 'an edge pad does not serve a level line');
  Check(not PadConfigServesInterrupt($00000100, True, True, False), 'an uninverted pad does not serve active low');
  Check(not PadConfigServesInterrupt($00900100, True, True, False), 'a directly routed pad does not serve');
  CheckEqual(PadMode($00000C00), 3, 'native function 3');
  Check(StrComp(PadEventName($00000000), 'level') = 0, 'level event');
  Check(StrComp(PadEventName($04000000), 'no event') = 0, 'no event');
  Check(PadLevel($00000002) and not PadLevel($00000001), 'RX state is bit 1');
  CheckEqual(PadOwner($000F0000, 16), 15, 'PAD_OWN nibble read');
  CheckEqual(PadOwner($0000F0FF, 16), PadOwnerHost, 'the host');
end;

{ --- The companion and the device --------------------------------------------------- }

procedure TestCompanionAndQuirks;
var
  Device: Byte;
  FunctionNumber: Word;
begin
  CheckEqual(AcpiPciAddressOf($15, 0), $00150000, '00:15.0''s _ADR');
  Check(AcpiPciAddressNames($00150000, $15, 0), '\_SB.PC00.I2C0 is 00:15.0''s companion');
  Check(not AcpiPciAddressNames($00150001, $15, 0), 'I2C1 (_ADR 0x00150001) is not');
  Check(not AcpiPciAddressNames($0015FFFF, $15, 0), 'every function of 15 is not exactly 15.0');
  Check(DecodeAcpiPciAddress($00150001, Device, FunctionNumber) and (Device = $15) and (FunctionNumber = 1),
    '_ADR 0x00150001 decoded');
  Check(DecodeAcpiPciAddress($0015FFFF, Device, FunctionNumber) and (FunctionNumber = AcpiPciAllFunctions),
    'every function');
  Check(not DecodeAcpiPciAddress($00200000, Device, FunctionNumber), 'device 32 is none');
  Check(not DecodeAcpiPciAddress($00150008, Device, FunctionNumber), 'function 8 is none');
  Check(not DecodeAcpiPciAddress(QWord(1) shl 32, Device, FunctionNumber), 'beyond 32 bits');
  Check(not HidI2cPowerOnAfterReset($04F3), 'ELAN: no power on after the reset');
  Check(HidI2cPowerOnAfterReset($093A), 'PixArt: power on after the reset');
end;

begin
  TestLpssPlatforms;
  TestLpssTiming;
  TestBroxtonClassLpss;
  TestAlderLakeLayout;
  TestBroxtonClassGpio;
  TestMeteorLakeLayout;
  TestInterruptPad;
  TestCompanionAndQuirks;
  if Failures = 0 then
    WriteLn('INTEL TOUCHPAD TEST PASSED (', Checks, ' checks)')
  else
  begin
    WriteLn('INTEL TOUCHPAD TEST FAILED (', Failures, ' of ', Checks, ' checks)');
    Halt(1);
  end;
end.
