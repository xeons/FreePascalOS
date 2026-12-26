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
  I2C accelerometers' chips as Linux 7.3.7 drives them, without
  hardware (the driver, Drivers.I2cAccelerometers, gives the register
  access):

  - bmc150-accel (bmc150-accel-core.c, bmc150-accel-i2c.c): BMA222,
    BMA222E, BMA250E, BMA253/254/255, BMC150, BMC156, BMI055, BMA280 by
    their chip ID after the soft reset (B6h to 14h, 1.8 ms), normal
    mode (PMU_LPW 0), 125 Hz bandwidth (PMU_BW 0Bh), +-4 g (PMU_RANGE
    05h), the slope threshold and duration (INT_6 1, INT_5's low bits
    1) and latched interrupts (INT_RST_LATCH 8Fh); axes at 02h, 04h,
    06h little-endian, the top 8, 10, 12 or 14 bits; the scale table of
    the chip and range; suspend (PMU_LPW 80h) and normal again; the
    ACPI IDs bmc150_accel_acpi_match lists; BOSC0200's ROTM, else ROMS
    (the display's, "accel-display") or ROMK (the base's); DUAL250E's
    labels;
  - kxcjk-1013 (kxcjk-1013.c): KXCJK1013, KXCJ91008, KXTJ21009, KXTF9,
    KX023-1025 by kx_acpi_match's IDs: KIOX010A's laptop-mode _DSM
    first, WHO_AM_I read, standby, 12-bit mode (CTRL1 RES), +-4 g (GSEL
    01), the data rate kept as read, the interrupt polarity (active
    high: IEA set), operation; axes at 06h + 2n as SMBus words, the top
    12 bits; scale 9582, 19163, 38326 micro m/s^2; suspend to standby
    and back to operation with the range set again; KIOX010A labelled
    "accel-display", KIOX020A "accel-base";
  - mxc4005 (mxc4005.c): MXC4005, MXC6655, MDA6655: the device ID read,
    the software reset (INT_CLR1 10h, 2 ms), both interrupt masks 0;
    axes at 03h, 05h, 07h big-endian, the top 12 bits; the scale by
    CONTROL's FSR bits (9582, 19164, 38329); CONTROL kept across a
    suspend and written back after a reset.

  IIO's buffers, triggers and motion events are not here: the sensor
  class reads raw values (in_accel_*_raw), which is what Linux's
  iio-sensor-proxy reads without a trigger.
}
unit Drivers.AccelerometerChips;

{$mode objfpc}

interface

type
  TAccelerometerFamily = (AccelerometerNone, AccelerometerBmc150, AccelerometerKxcjk, AccelerometerMxc4005);

  { kxcjk-1013's chipset infos. }
  TKionixVariant = (KionixKxcjk1013, KionixKxcj91008, KionixKxtj21009, KionixKxtf9, KionixKx0231025);
  TKionixAcpiType = (KionixAcpiGeneric, KionixAcpiSmo8500, KionixAcpiKiox010a);

  TAccelerometerMatch = record
    Family: TAccelerometerFamily;
    Variant: TKionixVariant;
    AcpiType: TKionixAcpiType;
    { IIO's label set by the ID ('' none): KIOX010A, KIOX020A, DUAL250E. }
    LabelText: PChar;
  end;

  { The register access the driver gives: one register, a run of them
    (bulk read, auto-incrementing), an SMBus word (little-endian), a
    wait. False on a failed transfer. }
  TAccelerometerBus = record
    Context: Pointer;
    ReadRegister: function(Context: Pointer; Reg: Byte; out Value: Byte): Boolean;
    WriteRegister: function(Context: Pointer; Reg: Byte; Value: Byte): Boolean;
    ReadRegisters: function(Context: Pointer; Reg: Byte; Data: PByte; Count: LongWord): Boolean;
    Wait: procedure(Context: Pointer; Microseconds: LongWord);
  end;

  TAccelerometerState = record
    Family: TAccelerometerFamily;
    Variant: TKionixVariant;
    { bmc150's chip (index in its table), -1 not found. }
    Chip: LongInt;
    ChipId: Byte;
    { The top bits of each 16-bit axis that count. }
    Bits: LongInt;
    { bmc150: PMU_RANGE's value; kxcjk: its range index. }
    Range: LongInt;
    { kxcjk: DATA_CTRL as read; bmc150: PMU_BW's bits. }
    RateBits: Byte;
    { mxc4005: CONTROL kept across a suspend. }
    Control: Byte;
    InterruptMask1: Byte;
  end;

  TAccelerationReading = array[0..2] of LongInt;

const
  AccelerometerAcpiIdCount = 24;
  AccelerometerAcpiIds: array[0..AccelerometerAcpiIdCount - 1] of PChar = (
    { bmc150_accel_acpi_match }
    'BMA0255', 'BMA0280', 'BMA222', 'BMA222E', 'BMA250E', 'BMC150A', 'BMI055A', 'BOSC0200', 'BSBA0150', 'DUAL250E',
    { kx_acpi_match }
    'KIOX0008', 'KIOX0009', 'KIOX000A', 'KIOX010A', 'KIOX020A', 'KXCJ1008', 'KXCJ1013', 'KXCJ9000', 'KXJ2109',
    'KXTJ1009', 'SMO8500',
    { mxc4005_acpi_match }
    'MXC4005', 'MXC6655', 'MDA6655');

  Bmc150ChipCount = 5;
  Bmc150RangeCount = 4;
  Bmc150Range2G = $03;
  Bmc150Range4G = $05;
  Bmc150Range8G = $08;
  Bmc150Range16G = $0C;

{ The family and chipset info of an ACPI hardware ID; Family
  AccelerometerNone if no driver lists it. }
function MatchAccelerometerId(HardwareId: PChar): TAccelerometerMatch;
{ The chip's setup as the family's chip_init (kxcjk: after the 20 ms
  power-up wait, which the caller does). False: a failed transfer or,
  for bmc150, a chip ID none of its chips have ("Invalid chip"). }
function InitializeAccelerometer(var State: TAccelerometerState; constref Bus: TAccelerometerBus;
  constref Match: TAccelerometerMatch): Boolean;
function ReadAcceleration(var State: TAccelerometerState; constref Bus: TAccelerometerBus;
  out Reading: TAccelerationReading): Boolean;
{ in_accel_scale in micro m/s^2 (IIO_VAL_INT_PLUS_MICRO's val2), -1
  when the chip's range is not in its table. }
function AccelerometerScaleMicro(constref State: TAccelerometerState): LongInt;
{ in_accel_sampling_frequency in thousandths of a Hz, 0 none. }
function AccelerometerSamplingMilliHertz(constref State: TAccelerometerState): LongWord;
{ The IIO name of an ACPI-enumerated chip: bmc150's chip name; kxcjk
  and mxc4005 take the device's name (DeviceName). }
function AccelerometerName(constref State: TAccelerometerState; DeviceName: PChar): PChar;
function SuspendAccelerometer(var State: TAccelerometerState; constref Bus: TAccelerometerBus): Boolean;
function ResumeAccelerometer(var State: TAccelerometerState; constref Bus: TAccelerometerBus): Boolean;
{ The top Bits of a 16-bit value, sign-extended (sign_extend32 of
  value >> (16 - bits)). }
function TopBitsSigned(Value: Word; Bits: LongInt): LongInt;
{ IIO_VAL_INT_PLUS_MICRO's text for 0.Micro: "0.019154". }
procedure MicroScaleText(Micro: LongInt; Text: PChar; Capacity: LongInt);
function Bmc150ChipName(Chip: LongInt): PChar;
function Bmc150ChipId(Chip: LongInt): Byte;
function Bmc150Scale(Chip, RangeIndex: LongInt): LongInt;

implementation

uses
  Runtime.Text;

const
  { bmc150-accel-core.c }
  Bmc150RegisterChipId = $00;
  Bmc150RegisterXLow = $02;
  Bmc150RegisterRange = $0F;
  Bmc150RegisterBandwidth = $10;
  Bmc150RegisterPowerMode = $11;
  Bmc150RegisterReset = $14;
  Bmc150RegisterInterruptLatch = $21;
  Bmc150RegisterInterrupt5 = $27;
  Bmc150RegisterInterrupt6 = $28;
  Bmc150ResetValue = $B6;
  Bmc150ModeShift = 5;
  Bmc150ModeNormal = 0;
  Bmc150ModeSuspend = 4;
  Bmc150SlopeDurationMask = $03;
  Bmc150DefaultSlopeThreshold = 1;
  Bmc150DefaultSlopeDuration = 1;
  Bmc150LatchInterrupt = $0F;
  Bmc150LatchReset = $80;
  { 125 Hz }
  Bmc150DefaultBandwidthBits = $0B;

  Bmc150Names: array[0..Bmc150ChipCount - 1] of PChar = ('BMA222', 'BMA222E', 'BMA250E',
    'BMA253/BMA254/BMA255/BMC150/BMC156/BMI055', 'BMA280');
  Bmc150ChipIds: array[0..Bmc150ChipCount - 1] of Byte = ($03, $F8, $F9, $FA, $FB);
  Bmc150Bits: array[0..Bmc150ChipCount - 1] of LongInt = (8, 8, 10, 12, 14);
  Bmc150Scales: array[0..Bmc150ChipCount - 1, 0..Bmc150RangeCount - 1] of LongInt = (
    (153229, 306458, 612916, 1225831),
    (153229, 306458, 612916, 1225831),
    (38307, 76614, 153229, 306458),
    (9577, 19154, 38307, 76614),
    (2394, 4788, 9577, 19154));
  Bmc150Ranges: array[0..Bmc150RangeCount - 1] of Byte = (Bmc150Range2G, Bmc150Range4G, Bmc150Range8G,
    Bmc150Range16G);
  { bmc150_accel_samp_freq_table: bw_bits 08h-0Fh in milli-Hz. }
  Bmc150Rates: array[0..7] of LongWord = (15620, 31260, 62500, 125000, 250000, 500000, 1000000, 2000000);

  { kxcjk-1013.c }
  KionixRegisterXLow = $06;
  KionixRegisterWhoAmI = $0F;
  KionixCtrl1Operation = $80;
  KionixCtrl1Resolution = $40;
  KionixCtrl1Gsel1 = $10;
  KionixCtrl1Gsel0 = $08;
  KionixInterruptActiveHigh = $10;
  KionixRange4G = 1;
  KionixScales: array[0..2] of LongInt = (9582, 19163, 38326);
  KionixGsel0: array[0..2] of Byte = (0, 1, 0);
  KionixGsel1: array[0..2] of Byte = (0, 0, 1);

  { samp_freq_table's odr bits 00h-0Bh, milli-Hz. }
  KionixRates: array[0..11] of record
    Bits: Byte;
    MilliHertz: LongWord;
  end = (
    (Bits: $08; MilliHertz: 781), (Bits: $09; MilliHertz: 1563), (Bits: $0A; MilliHertz: 3125),
    (Bits: $0B; MilliHertz: 6250), (Bits: $00; MilliHertz: 12500), (Bits: $01; MilliHertz: 25000),
    (Bits: $02; MilliHertz: 50000), (Bits: $03; MilliHertz: 100000), (Bits: $04; MilliHertz: 200000),
    (Bits: $05; MilliHertz: 400000), (Bits: $06; MilliHertz: 800000), (Bits: $07; MilliHertz: 1600000));
  { kxtf9_samp_freq_table }
  KionixTf9Rates: array[0..5] of record
    Bits: Byte;
    MilliHertz: LongWord;
  end = (
    (Bits: $01; MilliHertz: 25000), (Bits: $02; MilliHertz: 50000), (Bits: $03; MilliHertz: 100000),
    (Bits: $04; MilliHertz: 200000), (Bits: $05; MilliHertz: 400000), (Bits: $06; MilliHertz: 800000));

  { mxc4005.c }
  MemsicRegisterInterruptClear1 = $01;
  MemsicRegisterXUpper = $03;
  MemsicRegisterInterruptMask0 = $0A;
  MemsicRegisterInterruptMask1 = $0B;
  MemsicRegisterControl = $0D;
  MemsicRegisterDeviceId = $0E;
  MemsicSoftwareReset = $10;
  MemsicFsrShift = 5;
  MemsicResetMicroseconds = 2000;
  MemsicScales: array[0..2] of LongInt = (9582, 19164, 38329);

type
  { kx_chipset_regs }
  TKionixRegisters = record
    Ctrl1: Byte;
    InterruptCtrl1: Byte;
    DataCtrl: Byte;
  end;

function KionixRegistersOf(Variant: TKionixVariant): TKionixRegisters;
begin
  case Variant of
    { KX023: CNTL1 18h, INC1 1Ch, ODCNTL 1Bh. }
    KionixKx0231025:
      begin
        Result.Ctrl1 := $18;
        Result.InterruptCtrl1 := $1C;
        Result.DataCtrl := $1B;
      end;
  else
    { kxcjk1013_regs and kxtf9_regs: CTRL1 1Bh, INT_CTRL1 1Eh, DATA_CTRL 21h. }
    Result.Ctrl1 := $1B;
    Result.InterruptCtrl1 := $1E;
    Result.DataCtrl := $21;
  end;
end;

function MatchAccelerometerId(HardwareId: PChar): TAccelerometerMatch;

  procedure Take(Family: TAccelerometerFamily; Variant: TKionixVariant; AcpiType: TKionixAcpiType; LabelText: PChar);
  begin
    MatchAccelerometerId.Family := Family;
    MatchAccelerometerId.Variant := Variant;
    MatchAccelerometerId.AcpiType := AcpiType;
    MatchAccelerometerId.LabelText := LabelText;
  end;

var
  Index: LongInt;
begin
  Take(AccelerometerNone, KionixKxcjk1013, KionixAcpiGeneric, '');
  if HardwareId = nil then
    Exit;
  for Index := 0 to 9 do
    if TextIsEqual(HardwareId, AccelerometerAcpiIds[Index]) then
    begin
      Take(AccelerometerBmc150, KionixKxcjk1013, KionixAcpiGeneric, '');
      Exit;
    end;
  if TextIsEqual(HardwareId, 'KIOX0008') or TextIsEqual(HardwareId, 'KIOX000A') or
     TextIsEqual(HardwareId, 'KXCJ1008') or TextIsEqual(HardwareId, 'KXCJ9000') then
    Take(AccelerometerKxcjk, KionixKxcj91008, KionixAcpiGeneric, '')
  else if TextIsEqual(HardwareId, 'KIOX0009') or TextIsEqual(HardwareId, 'KXJ2109') or
     TextIsEqual(HardwareId, 'KXTJ1009') then
    Take(AccelerometerKxcjk, KionixKxtj21009, KionixAcpiGeneric, '')
  else if TextIsEqual(HardwareId, 'KIOX010A') then
    Take(AccelerometerKxcjk, KionixKxcj91008, KionixAcpiKiox010a, 'accel-display')
  else if TextIsEqual(HardwareId, 'KIOX020A') then
    Take(AccelerometerKxcjk, KionixKxcj91008, KionixAcpiGeneric, 'accel-base')
  else if TextIsEqual(HardwareId, 'KXCJ1013') then
    Take(AccelerometerKxcjk, KionixKxcjk1013, KionixAcpiGeneric, '')
  else if TextIsEqual(HardwareId, 'SMO8500') then
    Take(AccelerometerKxcjk, KionixKxcj91008, KionixAcpiSmo8500, '')
  else if TextIsEqual(HardwareId, 'MXC4005') or TextIsEqual(HardwareId, 'MXC6655') or
     TextIsEqual(HardwareId, 'MDA6655') then
    Take(AccelerometerMxc4005, KionixKxcjk1013, KionixAcpiGeneric, '');
end;

function TopBitsSigned(Value: Word; Bits: LongInt): LongInt;
var
  Shifted: LongInt;
begin
  Shifted := LongInt(Value) shr (16 - Bits);
  if (Shifted and (LongInt(1) shl (Bits - 1))) <> 0 then
    Shifted := Shifted - (LongInt(1) shl Bits);
  Result := Shifted;
end;

function UpdateRegister(constref Bus: TAccelerometerBus; Reg, Mask, Bits: Byte): Boolean;
var
  Value: Byte;
begin
  Result := Bus.ReadRegister(Bus.Context, Reg, Value) and
    Bus.WriteRegister(Bus.Context, Reg, (Value and not Mask) or (Bits and Mask));
end;

{ --- bmc150 ---------------------------------------------------------------------------------- }

function Bmc150SetMode(constref Bus: TAccelerometerBus; Mode: Byte): Boolean;
begin
  { lpw_bits = mode << 5 | dur_val << 1, the sleep duration 0. }
  Result := Bus.WriteRegister(Bus.Context, Bmc150RegisterPowerMode, Byte(Mode shl Bmc150ModeShift));
end;

function InitializeBmc150(var State: TAccelerometerState; constref Bus: TAccelerometerBus): Boolean;
var
  Value: Byte;
  Index: LongInt;
begin
  Result := False;
  { The reset's own write fails on some chips (it is not checked). }
  Bus.WriteRegister(Bus.Context, Bmc150RegisterReset, Bmc150ResetValue);
  Bus.Wait(Bus.Context, 1800);
  if not Bus.ReadRegister(Bus.Context, Bmc150RegisterChipId, Value) then
    Exit;
  State.ChipId := Value;
  State.Chip := -1;
  for Index := 0 to Bmc150ChipCount - 1 do
    if Bmc150ChipIds[Index] = Value then
    begin
      State.Chip := Index;
      Break;
    end;
  if State.Chip < 0 then
    Exit;
  State.Bits := Bmc150Bits[State.Chip];
  if not Bmc150SetMode(Bus, Bmc150ModeNormal) then
    Exit;
  if not Bus.WriteRegister(Bus.Context, Bmc150RegisterBandwidth, Bmc150DefaultBandwidthBits) then
    Exit;
  State.RateBits := Bmc150DefaultBandwidthBits;
  if not Bus.WriteRegister(Bus.Context, Bmc150RegisterRange, Bmc150Range4G) then
    Exit;
  State.Range := Bmc150Range4G;
  { bmc150_accel_update_slope }
  if not Bus.WriteRegister(Bus.Context, Bmc150RegisterInterrupt6, Bmc150DefaultSlopeThreshold) then
    Exit;
  if not UpdateRegister(Bus, Bmc150RegisterInterrupt5, Bmc150SlopeDurationMask, Bmc150DefaultSlopeDuration) then
    Exit;
  Result := Bus.WriteRegister(Bus.Context, Bmc150RegisterInterruptLatch, Bmc150LatchInterrupt or Bmc150LatchReset);
end;

{ --- kxcjk-1013 ------------------------------------------------------------------------------ }

function KionixSetOperation(var State: TAccelerometerState; constref Bus: TAccelerometerBus; On: Boolean): Boolean;
var
  Regs: TKionixRegisters;
  Value: Byte;
begin
  Regs := KionixRegistersOf(State.Variant);
  Result := False;
  if not Bus.ReadRegister(Bus.Context, Regs.Ctrl1, Value) then
    Exit;
  if On then
    Value := Value or KionixCtrl1Operation
  else
    Value := Value and not KionixCtrl1Operation;
  Result := Bus.WriteRegister(Bus.Context, Regs.Ctrl1, Value);
end;

function KionixSetRange(var State: TAccelerometerState; constref Bus: TAccelerometerBus; RangeIndex: LongInt): Boolean;
var
  Regs: TKionixRegisters;
  Value: Byte;
begin
  Regs := KionixRegistersOf(State.Variant);
  Result := False;
  if not Bus.ReadRegister(Bus.Context, Regs.Ctrl1, Value) then
    Exit;
  Value := Value and not (KionixCtrl1Gsel0 or KionixCtrl1Gsel1);
  Value := Value or Byte(KionixGsel0[RangeIndex] shl 3) or Byte(KionixGsel1[RangeIndex] shl 4);
  if not Bus.WriteRegister(Bus.Context, Regs.Ctrl1, Value) then
    Exit;
  State.Range := RangeIndex;
  Result := True;
end;

function InitializeKionix(var State: TAccelerometerState; constref Bus: TAccelerometerBus): Boolean;
var
  Regs: TKionixRegisters;
  Value: Byte;
begin
  Result := False;
  Regs := KionixRegistersOf(State.Variant);
  State.Bits := 12;
  if not Bus.ReadRegister(Bus.Context, KionixRegisterWhoAmI, Value) then
    Exit;
  State.ChipId := Value;
  if not KionixSetOperation(State, Bus, False) then
    Exit;
  if not Bus.ReadRegister(Bus.Context, Regs.Ctrl1, Value) then
    Exit;
  if not Bus.WriteRegister(Bus.Context, Regs.Ctrl1, Value or KionixCtrl1Resolution) then
    Exit;
  if not KionixSetRange(State, Bus, KionixRange4G) then
    Exit;
  if not Bus.ReadRegister(Bus.Context, Regs.DataCtrl, Value) then
    Exit;
  State.RateBits := Value;
  { active_high_intr: the default polarity. }
  if not Bus.ReadRegister(Bus.Context, Regs.InterruptCtrl1, Value) then
    Exit;
  if not Bus.WriteRegister(Bus.Context, Regs.InterruptCtrl1, Value or KionixInterruptActiveHigh) then
    Exit;
  { KX023's INC4 routing only with an interrupt, which is not used. }
  Result := KionixSetOperation(State, Bus, True);
end;

{ --- mxc4005 --------------------------------------------------------------------------------- }

function InitializeMemsic(var State: TAccelerometerState; constref Bus: TAccelerometerBus): Boolean;
var
  Value: Byte;
begin
  Result := False;
  State.Bits := 12;
  if not Bus.ReadRegister(Bus.Context, MemsicRegisterDeviceId, Value) then
    Exit;
  State.ChipId := Value;
  if not Bus.WriteRegister(Bus.Context, MemsicRegisterInterruptClear1, MemsicSoftwareReset) then
    Exit;
  Bus.Wait(Bus.Context, MemsicResetMicroseconds);
  if not Bus.WriteRegister(Bus.Context, MemsicRegisterInterruptMask0, 0) then
    Exit;
  if not Bus.WriteRegister(Bus.Context, MemsicRegisterInterruptMask1, 0) then
    Exit;
  State.InterruptMask1 := 0;
  if not Bus.ReadRegister(Bus.Context, MemsicRegisterControl, Value) then
    Exit;
  State.Control := Value;
  Result := True;
end;

function InitializeAccelerometer(var State: TAccelerometerState; constref Bus: TAccelerometerBus;
  constref Match: TAccelerometerMatch): Boolean;
begin
  State.Family := Match.Family;
  State.Variant := Match.Variant;
  State.Chip := -1;
  State.ChipId := 0;
  State.Bits := 16;
  State.Range := 0;
  State.RateBits := 0;
  State.Control := 0;
  State.InterruptMask1 := 0;
  case Match.Family of
    AccelerometerBmc150: Result := InitializeBmc150(State, Bus);
    AccelerometerKxcjk: Result := InitializeKionix(State, Bus);
    AccelerometerMxc4005: Result := InitializeMemsic(State, Bus);
  else
    Result := False;
  end;
end;

function ReadAcceleration(var State: TAccelerometerState; constref Bus: TAccelerometerBus;
  out Reading: TAccelerationReading): Boolean;
var
  Data: array[0..5] of Byte;
  Axis: LongInt;
begin
  Reading[0] := 0;
  Reading[1] := 0;
  Reading[2] := 0;
  Result := False;
  case State.Family of
    AccelerometerBmc150:
      begin
        if not Bus.ReadRegisters(Bus.Context, Bmc150RegisterXLow, @Data[0], 6) then
          Exit;
        for Axis := 0 to 2 do
          Reading[Axis] := TopBitsSigned(Word(Data[Axis * 2]) or (Word(Data[Axis * 2 + 1]) shl 8), State.Bits);
      end;
    AccelerometerKxcjk:
      { One SMBus word read per axis, as kxcjk1013_get_acc_reg. }
      for Axis := 0 to 2 do
      begin
        if not Bus.ReadRegisters(Bus.Context, Byte(KionixRegisterXLow + Axis * 2), @Data[Axis * 2], 2) then
          Exit;
        Reading[Axis] := TopBitsSigned(Word(Data[Axis * 2]) or (Word(Data[Axis * 2 + 1]) shl 8), State.Bits);
      end;
    AccelerometerMxc4005:
      begin
        { mxc4005_read_xyz: 6 bytes from XOUT_UPPER, big-endian. }
        if not Bus.ReadRegisters(Bus.Context, MemsicRegisterXUpper, @Data[0], 6) then
          Exit;
        for Axis := 0 to 2 do
          Reading[Axis] := TopBitsSigned((Word(Data[Axis * 2]) shl 8) or Word(Data[Axis * 2 + 1]), State.Bits);
      end;
  else
    Exit;
  end;
  Result := True;
end;

function AccelerometerScaleMicro(constref State: TAccelerometerState): LongInt;
var
  Index: LongInt;
begin
  Result := -1;
  case State.Family of
    AccelerometerBmc150:
      if State.Chip >= 0 then
        for Index := 0 to Bmc150RangeCount - 1 do
          if Bmc150Ranges[Index] = State.Range then
            Exit(Bmc150Scales[State.Chip, Index]);
    AccelerometerKxcjk:
      if (State.Range >= 0) and (State.Range <= High(KionixScales)) then
        Result := KionixScales[State.Range];
    AccelerometerMxc4005:
      begin
        { mxc4005_read_scale: reg >> FSR shift, the whole register. }
        Index := State.Control shr MemsicFsrShift;
        if Index <= High(MemsicScales) then
          Result := MemsicScales[Index];
      end;
  end;
end;

function AccelerometerSamplingMilliHertz(constref State: TAccelerometerState): LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  case State.Family of
    AccelerometerBmc150:
      if (State.RateBits >= $08) and (State.RateBits <= $0F) then
        Result := Bmc150Rates[State.RateBits - $08];
    AccelerometerKxcjk:
      if State.Variant = KionixKxtf9 then
      begin
        for Index := 0 to High(KionixTf9Rates) do
          if KionixTf9Rates[Index].Bits = State.RateBits then
            Exit(KionixTf9Rates[Index].MilliHertz);
      end
      else
        for Index := 0 to High(KionixRates) do
          if KionixRates[Index].Bits = State.RateBits then
            Exit(KionixRates[Index].MilliHertz);
  end;
end;

function AccelerometerName(constref State: TAccelerometerState; DeviceName: PChar): PChar;
begin
  if (State.Family = AccelerometerBmc150) and (State.Chip >= 0) then
    Result := Bmc150Names[State.Chip]
  else if State.Family = AccelerometerMxc4005 then
    { indio_dev->name = MXC4005_DRV_NAME }
    Result := 'mxc4005'
  else
    Result := DeviceName;
end;

function SuspendAccelerometer(var State: TAccelerometerState; constref Bus: TAccelerometerBus): Boolean;
begin
  case State.Family of
    AccelerometerBmc150: Result := Bmc150SetMode(Bus, Bmc150ModeSuspend);
    AccelerometerKxcjk: Result := KionixSetOperation(State, Bus, False);
    AccelerometerMxc4005: Result := Bus.ReadRegister(Bus.Context, MemsicRegisterControl, State.Control);
  else
    Result := False;
  end;
end;

function ResumeAccelerometer(var State: TAccelerometerState; constref Bus: TAccelerometerBus): Boolean;
begin
  case State.Family of
    { bmc150_accel_resume: normal mode; the FIFO mode (bypass, 0) set
      again, as bmc150_accel_fifo_set_mode writes FIFO_CONFIG1. }
    AccelerometerBmc150:
      Result := Bmc150SetMode(Bus, Bmc150ModeNormal) and Bus.WriteRegister(Bus.Context, $3E, 0);
    AccelerometerKxcjk:
      Result := KionixSetOperation(State, Bus, True) and KionixSetRange(State, Bus, State.Range);
    AccelerometerMxc4005:
      begin
        Result := False;
        if not Bus.WriteRegister(Bus.Context, MemsicRegisterInterruptClear1, MemsicSoftwareReset) then
          Exit;
        Bus.Wait(Bus.Context, MemsicResetMicroseconds);
        Result := Bus.WriteRegister(Bus.Context, MemsicRegisterControl, State.Control) and
          Bus.WriteRegister(Bus.Context, MemsicRegisterInterruptMask0, 0) and
          Bus.WriteRegister(Bus.Context, MemsicRegisterInterruptMask1, State.InterruptMask1);
      end;
  else
    Result := False;
  end;
end;

procedure MicroScaleText(Micro: LongInt; Text: PChar; Capacity: LongInt);
var
  Buffer: array[0..15] of Char;
  Whole, Fraction: LongInt;
  Position, Digit: LongInt;
begin
  Whole := Micro div 1000000;
  Fraction := Micro mod 1000000;
  Position := 0;
  if Whole = 0 then
  begin
    Buffer[Position] := '0';
    Inc(Position);
  end
  else
  begin
    { At most a few digits: the scales are below 2 m/s^2. }
    Buffer[Position] := Char(Ord('0') + Whole mod 10);
    Inc(Position);
  end;
  Buffer[Position] := '.';
  Inc(Position);
  for Digit := 5 downto 0 do
  begin
    Buffer[Position + Digit] := Char(Ord('0') + Fraction mod 10);
    Fraction := Fraction div 10;
  end;
  Inc(Position, 6);
  Buffer[Position] := #0;
  CopyText(Text, @Buffer[0], Capacity);
end;

function Bmc150ChipName(Chip: LongInt): PChar;
begin
  Result := Bmc150Names[Chip];
end;

function Bmc150ChipId(Chip: LongInt): Byte;
begin
  Result := Bmc150ChipIds[Chip];
end;

function Bmc150Scale(Chip, RangeIndex: LongInt): LongInt;
begin
  Result := Bmc150Scales[Chip, RangeIndex];
end;

end.
