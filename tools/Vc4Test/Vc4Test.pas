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
  The Raspberry Pi 5's display driver against Linux 7.3.7's vc4 driver
  compiled on the host (make-vc4-values.py writes Vc4Test.Linux.inc):
  every register constant of Drivers.Vc4Registers next to Linux's
  value, and the register writes of Drivers.Vc4Program's routines next
  to those of Linux's functions in the same scenarios (the PHY at ten
  TMDS rates, the HDMI timings and pixel valve for six CEA modes, the
  RGB converter, the HVS's start on both steppings, its channels' start
  and stop, the filter kernel's upload). The register file reads back
  the last value written, 0 at first, as the harness's does.
}
program Vc4Test;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.Graphics,
  Drivers.Vc4Registers,
  Drivers.Vc4Program;

type
  TRegisterWrite = record
    Register: LongWord;
    Value: LongWord;
  end;


const
  { The harness's blocks for the HVS, pixel valve and list memory. }
  BlockHvs = 9;
  BlockPixelValve = 10;
  BlockList = 11;

var
  Checks: Integer = 0;
  Failures: Integer = 0;
  Writes: array of TRegisterWrite;
  WriteCount: Integer;
  { Register number -> last value. }
  FileRegisters: array of LongWord;
  FileValues: array of LongWord;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('VC4 TEST: FAIL: ', What);
  end;
end;

procedure CheckConstant(const Name: string; Ours, Linux: QWord);
begin
  Check(Ours = Linux, Format('%s is %d, Linux %d', [Name, Int64(Ours), Int64(Linux)]));
end;

{$i Vc4Test.Linux.inc}

procedure ResetFile;
begin
  SetLength(FileRegisters, 0);
  SetLength(FileValues, 0);
  SetLength(Writes, 0);
  WriteCount := 0;
end;

function FileRead(Register: LongWord): LongWord;
var
  Index: Integer;
begin
  for Index := 0 to High(FileRegisters) do
    if FileRegisters[Index] = Register then
      Exit(FileValues[Index]);
  Result := 0;
end;

procedure FileWrite(Register, Value: LongWord);
var
  Index: Integer;
begin
  for Index := 0 to High(FileRegisters) do
    if FileRegisters[Index] = Register then
    begin
      FileValues[Index] := Value;
      Exit;
    end;
  SetLength(FileRegisters, Length(FileRegisters) + 1);
  SetLength(FileValues, Length(FileValues) + 1);
  FileRegisters[High(FileRegisters)] := Register;
  FileValues[High(FileValues)] := Value;
end;

procedure Recorded(Register, Value: LongWord);
begin
  FileWrite(Register, Value);
  SetLength(Writes, WriteCount + 1);
  Writes[WriteCount].Register := Register;
  Writes[WriteCount].Value := Value;
  Inc(WriteCount);
end;

{ HDMI registers are named as they are; the others carry their block. }
function BlockRegister(Context: Pointer; Register: LongWord): LongWord;
begin
  Result := (LongWord(PtrUInt(Context)) shl 24) or Register;
end;

function ReadAccess(Context: Pointer; Register: LongWord): LongWord;
begin
  Result := FileRead(BlockRegister(Context, Register));
end;

procedure WriteAccess(Context: Pointer; Register, Value: LongWord);
begin
  Recorded(BlockRegister(Context, Register), Value);
end;

function Access(Block: LongWord): TRegisterAccess;
begin
  Result.Context := Pointer(PtrUInt(Block));
  Result.Read := @ReadAccess;
  Result.Write := @WriteAccess;
end;

procedure Compare(const Name: string; const Expected: array of TRegisterWrite; ExpectedCount: Integer);
var
  Index: Integer;
begin
  Check(WriteCount = ExpectedCount, Format('%s: %d writes, Linux %d', [Name, WriteCount, ExpectedCount]));
  for Index := 0 to ExpectedCount - 1 do
    if Index < WriteCount then
      Check((Writes[Index].Register = Expected[Index].Register) and (Writes[Index].Value = Expected[Index].Value),
        Format('%s: write %d is %.8x <- %.8x, Linux %.8x <- %.8x', [Name, Index, Int64(Writes[Index].Register),
          Int64(Writes[Index].Value), Int64(Expected[Index].Register), Int64(Expected[Index].Value)]));
end;

function Mode(Clock, Hd, Hss, Hse, Ht, Vd, Vss, Vse, Vt, Flags: LongWord): TVc4Timings;
var
  Info: TDrmModeModeinfo;
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.Clock := Clock;
  Info.Hdisplay := Hd;
  Info.HsyncStart := Hss;
  Info.HsyncEnd := Hse;
  Info.Htotal := Ht;
  Info.Vdisplay := Vd;
  Info.VsyncStart := Vss;
  Info.VsyncEnd := Vse;
  Info.Vtotal := Vt;
  Info.Flags := Flags;
  TimingsOfMode(Info, Result);
end;

procedure PhyCase(const Name: string; Rate: QWord; const Expected: array of TRegisterWrite; Count: Integer);
begin
  ResetFile;
  ProgramHdmiPhy(Access(0), Rate);
  Compare(Name, Expected, Count);
end;

procedure ModeCase(const Name: string; const Timings: TVc4Timings;
  const Timings8, Timings10, Timings12: array of TRegisterWrite; Count8, Count10, Count12: Integer;
  const PixelValve: array of TRegisterWrite; PixelValveCount: Integer;
  const ChannelC0, ChannelC1, ChannelD0, ChannelD1: array of TRegisterWrite;
  CountC0, CountC1, CountD0, CountD1: Integer);
begin
  ResetFile;
  ProgramHdmiTimings(Access(0), Timings, 8);
  Compare('Timings' + Name + '8', Timings8, Count8);
  ResetFile;
  ProgramHdmiTimings(Access(0), Timings, 10);
  Compare('Timings' + Name + '10', Timings10, Count10);
  ResetFile;
  ProgramHdmiTimings(Access(0), Timings, 12);
  Compare('Timings' + Name + '12', Timings12, Count12);
  ResetFile;
  FileWrite(BlockRegister(Pointer(BlockPixelValve), PixelValveControl), PixelValveControlEnable);
  ProgramPixelValve(Access(BlockPixelValve), Timings);
  Compare('PixelValve' + Name, PixelValve, PixelValveCount);
  ResetFile;
  StartHvsChannel(Access(BlockHvs), False, 0, Timings, False);
  Compare('HvsChannelC' + Name + '0', ChannelC0, CountC0);
  ResetFile;
  StartHvsChannel(Access(BlockHvs), False, 1, Timings, False);
  Compare('HvsChannelC' + Name + '1', ChannelC1, CountC1);
  ResetFile;
  StartHvsChannel(Access(BlockHvs), True, 0, Timings, False);
  Compare('HvsChannelD' + Name + '0', ChannelD0, CountD0);
  ResetFile;
  StartHvsChannel(Access(BlockHvs), True, 1, Timings, False);
  Compare('HvsChannelD' + Name + '1', ChannelD1, CountD1);
end;

procedure StopCase(const Name: string; SteppingD: Boolean; Channel: LongWord;
  const Expected: array of TRegisterWrite; Count: Integer);
begin
  ResetFile;
  FileWrite(BlockRegister(Pointer(BlockHvs), HvsChannelRegister(SteppingD, Channel, HvsChannelControl0)),
    HvsControl0Enable or $1234);
  StopHvsChannel(Access(BlockHvs), SteppingD, Channel);
  Compare(Name, Expected, Count);
end;

begin
  CheckLinuxConstants;
  CheckConstant('HvsChannelRegister(D, 1, LPTRS)', HvsChannelRegister(True, 1, HvsListPointers(True)), $150);
  PhyCase('Phy25175000', 25175000, LinuxPhy25175000, LinuxPhy25175000Count);
  PhyCase('Phy74250000', 74250000, LinuxPhy74250000, LinuxPhy74250000Count);
  PhyCase('Phy148500000', 148500000, LinuxPhy148500000, LinuxPhy148500000Count);
  PhyCase('Phy222000000', 222000000, LinuxPhy222000000, LinuxPhy222000000Count);
  PhyCase('Phy222000001', 222000001, LinuxPhy222000001, LinuxPhy222000001Count);
  PhyCase('Phy297000000', 297000000, LinuxPhy297000000, LinuxPhy297000000Count);
  PhyCase('Phy297000001', 297000001, LinuxPhy297000001, LinuxPhy297000001Count);
  PhyCase('Phy340000000', 340000000, LinuxPhy340000000, LinuxPhy340000000Count);
  PhyCase('Phy594000000', 594000000, LinuxPhy594000000, LinuxPhy594000000Count);
  PhyCase('Phy600000000', 600000000, LinuxPhy600000000, LinuxPhy600000000Count);
  ResetFile;
  ResetHdmiPhy(Access(0));
  Compare('PhyDisable', LinuxPhyDisable, LinuxPhyDisableCount);
  ModeCase('Vga', Mode(25175, 640, 656, 752, 800, 480, 490, 492, 525, 2 or 8),
    LinuxTimingsVga8, LinuxTimingsVga10, LinuxTimingsVga12, LinuxTimingsVga8Count, LinuxTimingsVga10Count,
    LinuxTimingsVga12Count, LinuxPixelValveVga, LinuxPixelValveVgaCount, LinuxHvsChannelCVga0, LinuxHvsChannelCVga1,
    LinuxHvsChannelDVga0, LinuxHvsChannelDVga1, LinuxHvsChannelCVga0Count, LinuxHvsChannelCVga1Count,
    LinuxHvsChannelDVga0Count, LinuxHvsChannelDVga1Count);
  ModeCase('Hd720', Mode(74250, 1280, 1390, 1430, 1650, 720, 725, 730, 750, 1 or 4),
    LinuxTimingsHd7208, LinuxTimingsHd72010, LinuxTimingsHd72012, LinuxTimingsHd7208Count,
    LinuxTimingsHd72010Count, LinuxTimingsHd72012Count, LinuxPixelValveHd720, LinuxPixelValveHd720Count,
    LinuxHvsChannelCHd7200, LinuxHvsChannelCHd7201, LinuxHvsChannelDHd7200, LinuxHvsChannelDHd7201,
    LinuxHvsChannelCHd7200Count, LinuxHvsChannelCHd7201Count, LinuxHvsChannelDHd7200Count,
    LinuxHvsChannelDHd7201Count);
  ModeCase('Hd1080', Mode(148500, 1920, 2008, 2052, 2200, 1080, 1084, 1089, 1125, 1 or 4),
    LinuxTimingsHd10808, LinuxTimingsHd108010, LinuxTimingsHd108012, LinuxTimingsHd10808Count,
    LinuxTimingsHd108010Count, LinuxTimingsHd108012Count, LinuxPixelValveHd1080, LinuxPixelValveHd1080Count,
    LinuxHvsChannelCHd10800, LinuxHvsChannelCHd10801, LinuxHvsChannelDHd10800, LinuxHvsChannelDHd10801,
    LinuxHvsChannelCHd10800Count, LinuxHvsChannelCHd10801Count, LinuxHvsChannelDHd10800Count,
    LinuxHvsChannelDHd10801Count);
  ModeCase('Hd1080Interlaced', Mode(74250, 1920, 2008, 2052, 2200, 1080, 1084, 1094, 1125, 1 or 4 or 16),
    LinuxTimingsHd1080Interlaced8, LinuxTimingsHd1080Interlaced10, LinuxTimingsHd1080Interlaced12,
    LinuxTimingsHd1080Interlaced8Count, LinuxTimingsHd1080Interlaced10Count, LinuxTimingsHd1080Interlaced12Count,
    LinuxPixelValveHd1080Interlaced, LinuxPixelValveHd1080InterlacedCount, LinuxHvsChannelCHd1080Interlaced0,
    LinuxHvsChannelCHd1080Interlaced1, LinuxHvsChannelDHd1080Interlaced0, LinuxHvsChannelDHd1080Interlaced1,
    LinuxHvsChannelCHd1080Interlaced0Count, LinuxHvsChannelCHd1080Interlaced1Count,
    LinuxHvsChannelDHd1080Interlaced0Count, LinuxHvsChannelDHd1080Interlaced1Count);
  ModeCase('Sd480Interlaced', Mode(27000, 1440, 1478, 1602, 1716, 480, 488, 494, 525,
    2 or 8 or 16 or ModeFlagDoubleClock),
    LinuxTimingsSd480Interlaced8, LinuxTimingsSd480Interlaced10, LinuxTimingsSd480Interlaced12,
    LinuxTimingsSd480Interlaced8Count, LinuxTimingsSd480Interlaced10Count, LinuxTimingsSd480Interlaced12Count,
    LinuxPixelValveSd480Interlaced, LinuxPixelValveSd480InterlacedCount, LinuxHvsChannelCSd480Interlaced0,
    LinuxHvsChannelCSd480Interlaced1, LinuxHvsChannelDSd480Interlaced0, LinuxHvsChannelDSd480Interlaced1,
    LinuxHvsChannelCSd480Interlaced0Count, LinuxHvsChannelCSd480Interlaced1Count,
    LinuxHvsChannelDSd480Interlaced0Count, LinuxHvsChannelDSd480Interlaced1Count);
  ModeCase('Uhd2160', Mode(594000, 3840, 4016, 4104, 4400, 2160, 2168, 2178, 2250, 1 or 4),
    LinuxTimingsUhd21608, LinuxTimingsUhd216010, LinuxTimingsUhd216012, LinuxTimingsUhd21608Count,
    LinuxTimingsUhd216010Count, LinuxTimingsUhd216012Count, LinuxPixelValveUhd2160, LinuxPixelValveUhd2160Count,
    LinuxHvsChannelCUhd21600, LinuxHvsChannelCUhd21601, LinuxHvsChannelDUhd21600, LinuxHvsChannelDUhd21601,
    LinuxHvsChannelCUhd21600Count, LinuxHvsChannelCUhd21601Count, LinuxHvsChannelDUhd21600Count,
    LinuxHvsChannelDUhd21601Count);
  ResetFile;
  ProgramHdmiRgbCsc(Access(0), False);
  Compare('Csc0', LinuxCsc0, LinuxCsc0Count);
  ResetFile;
  ProgramHdmiRgbCsc(Access(0), True);
  Compare('Csc1', LinuxCsc1, LinuxCsc1Count);
  ResetFile;
  InitializeHvs(Access(BlockHvs), False);
  Compare('HvsInitC', LinuxHvsInitC, LinuxHvsInitCCount);
  ResetFile;
  InitializeHvs(Access(BlockHvs), True);
  Compare('HvsInitD', LinuxHvsInitD, LinuxHvsInitDCount);
  StopCase('HvsStopC0', False, 0, LinuxHvsStopC0, LinuxHvsStopC0Count);
  StopCase('HvsStopC1', False, 1, LinuxHvsStopC1, LinuxHvsStopC1Count);
  StopCase('HvsStopC2', False, 2, LinuxHvsStopC2, LinuxHvsStopC2Count);
  StopCase('HvsStopD0', True, 0, LinuxHvsStopD0, LinuxHvsStopD0Count);
  StopCase('HvsStopD1', True, 1, LinuxHvsStopD1, LinuxHvsStopD1Count);
  StopCase('HvsStopD2', True, 2, LinuxHvsStopD2, LinuxHvsStopD2Count);
  ResetFile;
  UploadHvsKernel(Access(BlockList), HvsBootloaderDisplayListEnd);
  Compare('KernelUpload', LinuxKernelUpload, LinuxKernelUploadCount);
  if Failures = 0 then
    WriteLn('VC4 TEST: ', Checks, ' checks passed')
  else
  begin
    WriteLn('VC4 TEST: ', Failures, ' of ', Checks, ' checks FAILED');
    Halt(1);
  end;
end.
