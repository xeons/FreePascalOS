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
  The SCL timing of a DesignWare I2C controller for a bus speed.

  The controller counts its input clock: SCL is high for HCNT counts and
  low for LCNT (each plus a few of the controller's own). The I2C
  specification's minimums, with the signal's fall time (300 ns unless
  the firmware says) added as the clock starts counting before the line
  has fallen:

    standard (100 kHz)    tHIGH (and tHD;STA) 4.0 us, tLOW 4.7 us
    fast (400 kHz)        0.6 us, 1.3 us
    fast plus (1 MHz)     0.26 us, 0.5 us

  so HCNT = clock x (tHIGH + tf) - 3 and LCNT = clock x (tLOW + tf) - 1,
  rounded (the counts the DesignWare databook's rules and Linux's driver
  arrive at). The firmware may give its own counts (ACPI SSCN, FMCN,
  FPCN: packages of HCNT, LCNT and the SDA hold time), which are used as
  they are.

  The SDA hold time (counts the controller holds SDA after SCL falls)
  stays as the firmware left it; if it left none, 300 ns.

  Plain Pascal, host tested (tools/TouchpadTest).
}
unit Drivers.DesignWareI2cTiming;

{$mode objfpc}

interface

type
  TI2cSpeedMode = (I2cModeStandard, I2cModeFast, I2cModeFastPlus);

  TDesignWareTiming = record
    Mode: TI2cSpeedMode;
    HighCount: Word;
    LowCount: Word;
    { 0: keep the controller's. }
    SdaHold: Word;
  end;

{ The mode a bus speed (hertz) is run in: the fastest not above it. }
function SpeedModeOf(Speed: LongWord): TI2cSpeedMode;
{ Counts for Mode at ClockKilohertz, with FallNanoseconds (0: 300 ns). }
procedure ComputeTiming(Mode: TI2cSpeedMode; ClockKilohertz, FallNanoseconds: LongWord;
  out Timing: TDesignWareTiming);
{ The SDA hold count for 300 ns at ClockKilohertz (at least 1). }
function DefaultSdaHold(ClockKilohertz: LongWord): Word;
function SpeedModeName(Mode: TI2cSpeedMode): PChar;

implementation

const
  HighNanoseconds: array[TI2cSpeedMode] of LongWord = (4000, 600, 260);
  LowNanoseconds: array[TI2cSpeedMode] of LongWord = (4700, 1300, 500);
  DefaultFall = 300;
  SdaHoldNanoseconds = 300;

function SpeedModeOf(Speed: LongWord): TI2cSpeedMode;
begin
  if Speed >= 1000000 then
    Result := I2cModeFastPlus
  else if Speed >= 400000 then
    Result := I2cModeFast
  else
    Result := I2cModeStandard;
end;

{ Clock (kHz) x Nanoseconds, in counts, rounded. }
function Counts(ClockKilohertz, Nanoseconds: LongWord): LongWord;
begin
  Result := LongWord((QWord(ClockKilohertz) * Nanoseconds + 500000) div 1000000);
end;

function Clamped(Value: LongInt; Minimum: LongInt): Word;
begin
  if Value < Minimum then
    Value := Minimum;
  if Value > $FFFF then
    Value := $FFFF;
  Result := Word(Value);
end;

procedure ComputeTiming(Mode: TI2cSpeedMode; ClockKilohertz, FallNanoseconds: LongWord;
  out Timing: TDesignWareTiming);
begin
  if FallNanoseconds = 0 then
    FallNanoseconds := DefaultFall;
  Timing.Mode := Mode;
  { The databook's minimums: HCNT 6, LCNT 8. }
  Timing.HighCount := Clamped(LongInt(Counts(ClockKilohertz, HighNanoseconds[Mode] + FallNanoseconds)) - 3, 6);
  Timing.LowCount := Clamped(LongInt(Counts(ClockKilohertz, LowNanoseconds[Mode] + FallNanoseconds)) - 1, 8);
  Timing.SdaHold := 0;
end;

function DefaultSdaHold(ClockKilohertz: LongWord): Word;
begin
  Result := Clamped(LongInt(Counts(ClockKilohertz, SdaHoldNanoseconds)), 1);
end;

function SpeedModeName(Mode: TI2cSpeedMode): PChar;
begin
  case Mode of
    I2cModeStandard: Result := 'standard (100 kHz)';
    I2cModeFast: Result := 'fast (400 kHz)';
  else
    Result := 'fast plus (1 MHz)';
  end;
end;

end.
