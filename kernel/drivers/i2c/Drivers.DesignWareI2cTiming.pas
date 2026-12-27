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
  arrive at). A platform may know its two lines' fall times apart (Intel
  LPSS: SDA 171 ns, SCL 208 ns): HCNT takes SDA's, LCNT SCL's. The
  firmware may give its own counts (ACPI SSCN, FMCN, FPCN: packages of
  HCNT, LCNT and the SDA hold time), which are used as they are.

  The SDA hold time (counts the controller holds SDA after SCL falls):
  the firmware's, else the platform's (Intel LPSS: 42 or 230 ns), else
  as the controller was left; if it was left none, 300 ns. The receive
  hold (bits 16-23) is made at least 1, as Linux does against a target
  that pulls SDA low too quickly after SCL falls.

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
{ Counts with the SDA and SCL fall times apart (either 0: 300 ns). }
procedure ComputeTimingWithFalls(Mode: TI2cSpeedMode; ClockKilohertz, SdaFallNanoseconds,
  SclFallNanoseconds: LongWord; out Timing: TDesignWareTiming);
{ The firmware's SSCN/FMCN/FPCN package (Values: its integers, Count of
  them) into Timing's counts and hold; False (Timing kept) unless it is
  three integers (Linux's i2c_dw_acpi_params: package.count == 3) with
  usable HCNT and LCNT. }
function TimingFromFirmwareValues(const Values: array of QWord; Count: Integer;
  var Timing: TDesignWareTiming): Boolean;
{ The SDA hold count for 300 ns at ClockKilohertz (at least 1). }
function DefaultSdaHold(ClockKilohertz: LongWord): Word;
{ The SDA hold count for Nanoseconds at ClockKilohertz (at least 1). }
function SdaHoldCounts(ClockKilohertz, Nanoseconds: LongWord): Word;
{ The SDA hold register: Current with the transmit hold Hold (0: kept,
  or ClockKilohertz's default if it has none) and a receive hold of at
  least 1. }
function SdaHoldRegister(Current: LongWord; Hold: Word; ClockKilohertz: LongWord): LongWord;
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
  ComputeTimingWithFalls(Mode, ClockKilohertz, FallNanoseconds, FallNanoseconds, Timing);
end;

procedure ComputeTimingWithFalls(Mode: TI2cSpeedMode; ClockKilohertz, SdaFallNanoseconds,
  SclFallNanoseconds: LongWord; out Timing: TDesignWareTiming);
begin
  if SdaFallNanoseconds = 0 then
    SdaFallNanoseconds := DefaultFall;
  if SclFallNanoseconds = 0 then
    SclFallNanoseconds := DefaultFall;
  Timing.Mode := Mode;
  { The databook's minimums: HCNT 6, LCNT 8. }
  Timing.HighCount := Clamped(LongInt(Counts(ClockKilohertz, HighNanoseconds[Mode] + SdaFallNanoseconds)) - 3, 6);
  Timing.LowCount := Clamped(LongInt(Counts(ClockKilohertz, LowNanoseconds[Mode] + SclFallNanoseconds)) - 1, 8);
  Timing.SdaHold := 0;
end;

function TimingFromFirmwareValues(const Values: array of QWord; Count: Integer;
  var Timing: TDesignWareTiming): Boolean;
begin
  Result := False;
  if (Count <> 3) or (Length(Values) < 3) then
    Exit;
  if (Values[0] = 0) or (Values[1] = 0) or (Values[0] > $FFFF) or (Values[1] > $FFFF) then
    Exit;
  Timing.HighCount := Word(Values[0]);
  Timing.LowCount := Word(Values[1]);
  if Values[2] <= $FFFF then
    Timing.SdaHold := Word(Values[2]);
  Result := True;
end;

function DefaultSdaHold(ClockKilohertz: LongWord): Word;
begin
  Result := SdaHoldCounts(ClockKilohertz, SdaHoldNanoseconds);
end;

function SdaHoldCounts(ClockKilohertz, Nanoseconds: LongWord): Word;
begin
  Result := Clamped(LongInt(Counts(ClockKilohertz, Nanoseconds)), 1);
end;

function SdaHoldRegister(Current: LongWord; Hold: Word; ClockKilohertz: LongWord): LongWord;
const
  ReceiveHoldMask = $00FF0000;
  ReceiveHoldOne = $00010000;
begin
  Result := Current;
  if Hold <> 0 then
    Result := (Result and $FFFF0000) or Hold
  else if (Result and $FFFF) = 0 then
    Result := Result or DefaultSdaHold(ClockKilohertz);
  if (Result and ReceiveHoldMask) = 0 then
    Result := Result or ReceiveHoldOne;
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
