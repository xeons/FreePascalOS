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
  The I2C accelerometers' chips (Drivers.AccelerometerChips) against
  register models of a BMC150, a BMA250E, a KXCJ9, a KX023 and an
  MXC6655: the ACPI IDs to their families as Linux 7.3.7's match
  tables, each chip_init's writes in Linux's order and values, a chip
  ID bmc150 does not know refused, the axes decoded as Linux's
  sign_extend32 of the top bits (little- and big-endian), the scales
  and sampling rates, the IIO names, suspend and resume.
}
unit LaptopAccelerometerTests;

{$mode objfpc}{$H+}

interface

procedure TestAccelerometers;

implementation

uses
  SysUtils,
  LaptopTestChecks,
  Drivers.AccelerometerChips;

type
  TRegisterModel = record
    Registers: array[0..255] of Byte;
    Writes: string;
    Waited: LongWord;
    FailAll: Boolean;
  end;
  PRegisterModel = ^TRegisterModel;

function ModelRead(Context: Pointer; Reg: Byte; out Value: Byte): Boolean;
begin
  Value := PRegisterModel(Context)^.Registers[Reg];
  Result := not PRegisterModel(Context)^.FailAll;
end;

function ModelWrite(Context: Pointer; Reg: Byte; Value: Byte): Boolean;
var
  Model: PRegisterModel;
begin
  Model := PRegisterModel(Context);
  Model^.Writes := Model^.Writes + LowerCase(Format('%.2x=%.2x ', [Reg, Value]));
  Model^.Registers[Reg] := Value;
  Result := not Model^.FailAll;
end;

function ModelReadRun(Context: Pointer; Reg: Byte; Data: PByte; Count: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to LongInt(Count) - 1 do
    Data[Index] := PRegisterModel(Context)^.Registers[Byte(Reg + Index)];
  Result := not PRegisterModel(Context)^.FailAll;
end;

procedure ModelWait(Context: Pointer; Microseconds: LongWord);
begin
  Inc(PRegisterModel(Context)^.Waited, Microseconds);
end;

procedure MakeBus(var Model: TRegisterModel; out Bus: TAccelerometerBus);
begin
  Bus.Context := @Model;
  Bus.ReadRegister := @ModelRead;
  Bus.WriteRegister := @ModelWrite;
  Bus.ReadRegisters := @ModelReadRun;
  Bus.Wait := @ModelWait;
end;

procedure TestMatches;
var
  Match: TAccelerometerMatch;
  Index: Integer;
begin
  CheckNumber(AccelerometerAcpiIdCount, 24, 'accel: 10 + 11 + 3 ACPI IDs');
  for Index := 0 to 9 do
    Check(MatchAccelerometerId(AccelerometerAcpiIds[Index]).Family = AccelerometerBmc150,
      'accel: ' + AccelerometerAcpiIds[Index] + ' is bmc150''s');
  for Index := 10 to 20 do
    Check(MatchAccelerometerId(AccelerometerAcpiIds[Index]).Family = AccelerometerKxcjk,
      'accel: ' + AccelerometerAcpiIds[Index] + ' is kxcjk-1013''s');
  for Index := 21 to 23 do
    Check(MatchAccelerometerId(AccelerometerAcpiIds[Index]).Family = AccelerometerMxc4005,
      'accel: ' + AccelerometerAcpiIds[Index] + ' is mxc4005''s');
  Match := MatchAccelerometerId('KIOX010A');
  Check((Match.Variant = KionixKxcj91008) and (Match.AcpiType = KionixAcpiKiox010a) and
    (string(Match.LabelText) = 'accel-display'), 'accel: KIOX010A the display''s KXCJ91008 with its _DSM');
  Match := MatchAccelerometerId('KIOX020A');
  Check((Match.Variant = KionixKxcj91008) and (Match.AcpiType = KionixAcpiGeneric) and
    (string(Match.LabelText) = 'accel-base'), 'accel: KIOX020A the base''s');
  Check(MatchAccelerometerId('KIOX0009').Variant = KionixKxtj21009, 'accel: KIOX0009 KXTJ21009');
  Check(MatchAccelerometerId('KXJ2109').Variant = KionixKxtj21009, 'accel: KXJ2109 KXTJ21009');
  Check(MatchAccelerometerId('KXCJ1013').Variant = KionixKxcjk1013, 'accel: KXCJ1013 KXCJK1013');
  Check(MatchAccelerometerId('SMO8500').AcpiType = KionixAcpiSmo8500, 'accel: SMO8500');
  Check(MatchAccelerometerId('BMI323').Family = AccelerometerNone, 'accel: BMI323 not listed');
  Check(MatchAccelerometerId('PNP0C50').Family = AccelerometerNone, 'accel: PNP0C50 not one');
end;

procedure TestBmc150;
var
  Model: TRegisterModel;
  Bus: TAccelerometerBus;
  State: TAccelerometerState;
  Reading: TAccelerationReading;
  Scale: array[0..23] of Char;
begin
  Model := Default(TRegisterModel);
  Model.Registers[$00] := $FA;
  MakeBus(Model, Bus);
  Check(InitializeAccelerometer(State, Bus, MatchAccelerometerId('BOSC0200')), 'bmc150: set up');
  { reset, PMU_LPW normal, PMU_BW 125 Hz, PMU_RANGE 4 g, INT_6, INT_5, INT_RST_LATCH }
  Check(Model.Writes = '14=b6 11=00 10=0b 0f=05 28=01 27=01 21=8f ', 'bmc150: chip_init''s writes: ' + Model.Writes);
  CheckNumber(Model.Waited, 1800, 'bmc150: 1.8 ms after the reset');
  CheckNumber(State.Chip, 3, 'bmc150: chip FAh');
  Check(string(AccelerometerName(State, 'i2c-BOSC0200:00')) = 'BMA253/BMA254/BMA255/BMC150/BMC156/BMI055',
    'bmc150: the chip''s name');
  CheckNumber(AccelerometerScaleMicro(State), 19154, 'bmc150: +-4 g 19154');
  MicroScaleText(AccelerometerScaleMicro(State), @Scale[0], SizeOf(Scale));
  Check(string(PChar(@Scale[0])) = '0.019154', 'bmc150: scale text');
  CheckNumber(AccelerometerSamplingMilliHertz(State), 125000, 'bmc150: 125 Hz');
  { x = +1 g at 12 bits, 4 g: 512 counts -> 0x2000 in the register;
    y = -1 count: FFF0h; z = most negative: 8000h. }
  Model.Registers[$02] := $00;
  Model.Registers[$03] := $20;
  Model.Registers[$04] := $F0;
  Model.Registers[$05] := $FF;
  Model.Registers[$06] := $00;
  Model.Registers[$07] := $80;
  Check(ReadAcceleration(State, Bus, Reading), 'bmc150: read');
  CheckNumber(Reading[0], 512, 'bmc150: x');
  CheckNumber(Reading[1], -1, 'bmc150: y');
  CheckNumber(Reading[2], -2048, 'bmc150: z');
  Model.Writes := '';
  SuspendAccelerometer(State, Bus);
  Check(Model.Writes = '11=80 ', 'bmc150: suspend mode: ' + Model.Writes);
  Model.Writes := '';
  ResumeAccelerometer(State, Bus);
  Check(Model.Writes = '11=00 3e=00 ', 'bmc150: normal and the FIFO bypass again: ' + Model.Writes);

  { A BMA250E: 10 bits. }
  Model := Default(TRegisterModel);
  Model.Registers[$00] := $F9;
  MakeBus(Model, Bus);
  Check(InitializeAccelerometer(State, Bus, MatchAccelerometerId('BMA250E')), 'bma250e: set up');
  Check(string(AccelerometerName(State, nil)) = 'BMA250E', 'bma250e: name');
  CheckNumber(AccelerometerScaleMicro(State), 76614, 'bma250e: +-4 g 76614');
  Model.Registers[$02] := $C0;
  Model.Registers[$03] := $FF;
  Check(ReadAcceleration(State, Bus, Reading), 'bma250e: read');
  CheckNumber(Reading[0], -1, 'bma250e: FFC0h is -1 at 10 bits');

  { BMI323 behind BOSC0200: chip ID 43h, refused. }
  Model := Default(TRegisterModel);
  Model.Registers[$00] := $43;
  MakeBus(Model, Bus);
  Check(not InitializeAccelerometer(State, Bus, MatchAccelerometerId('BOSC0200')), 'bmc150: Invalid chip 43');
  CheckNumber(State.ChipId, $43, 'bmc150: the ID read kept for the log');
  Check(Model.Writes = '14=b6 ', 'bmc150: nothing after the chip ID');

  CheckNumber(Bmc150Scale(0, 0), 153229, 'bmc150: BMA222 2 g');
  CheckNumber(Bmc150Scale(4, 3), 19154, 'bmc150: BMA280 16 g');
  CheckNumber(Bmc150ChipId(1), $F8, 'bmc150: BMA222E F8h');
end;

procedure TestKionix;
var
  Model: TRegisterModel;
  Bus: TAccelerometerBus;
  State: TAccelerometerState;
  Reading: TAccelerationReading;
begin
  Model := Default(TRegisterModel);
  Model.Registers[$0F] := $0A;
  Model.Registers[$1B] := $80;
  Model.Registers[$21] := $02;
  Model.Registers[$1E] := $00;
  MakeBus(Model, Bus);
  Check(InitializeAccelerometer(State, Bus, MatchAccelerometerId('KIOX000A')), 'kxcj9: set up');
  { standby, RES, GSEL 4 g, INT_CTRL1 IEA, operation }
  Check(Model.Writes = '1b=00 1b=40 1b=48 1e=10 1b=c8 ', 'kxcj9: chip_init''s writes: ' + Model.Writes);
  CheckNumber(State.Range, 1, 'kxcj9: range 4 g');
  CheckNumber(AccelerometerScaleMicro(State), 19163, 'kxcj9: 19163');
  CheckNumber(AccelerometerSamplingMilliHertz(State), 50000, 'kxcj9: DATA_CTRL 2: 50 Hz');
  Check(string(AccelerometerName(State, 'i2c-KIOX000A:00')) = 'i2c-KIOX000A:00', 'kxcj9: dev_name');
  { x: 0x0400 (64 counts) little-endian at 06h; y: FFF0h; z: 7FF0h. }
  Model.Registers[$06] := $00;
  Model.Registers[$07] := $04;
  Model.Registers[$08] := $F0;
  Model.Registers[$09] := $FF;
  Model.Registers[$0A] := $F0;
  Model.Registers[$0B] := $7F;
  Check(ReadAcceleration(State, Bus, Reading), 'kxcj9: read');
  CheckNumber(Reading[0], 64, 'kxcj9: x');
  CheckNumber(Reading[1], -1, 'kxcj9: y');
  CheckNumber(Reading[2], 2047, 'kxcj9: z');
  Model.Writes := '';
  SuspendAccelerometer(State, Bus);
  Check(Model.Writes = '1b=48 ', 'kxcj9: standby: ' + Model.Writes);
  Model.Writes := '';
  ResumeAccelerometer(State, Bus);
  Check(Model.Writes = '1b=c8 1b=c8 ', 'kxcj9: operation, then the range again: ' + Model.Writes);

  { KX023's registers: CNTL1 18h, INC1 1Ch, ODCNTL 1Bh. }
  Model := Default(TRegisterModel);
  Model.Registers[$1B] := $06;
  MakeBus(Model, Bus);
  State := Default(TAccelerometerState);
  Check(InitializeAccelerometer(State, Bus, Default(TAccelerometerMatch)) = False, 'accel: no family');
  Model.Writes := '';
  State.Family := AccelerometerKxcjk;
end;

procedure TestKx023;
var
  Model: TRegisterModel;
  Bus: TAccelerometerBus;
  State: TAccelerometerState;
  Match: TAccelerometerMatch;
begin
  Model := Default(TRegisterModel);
  Model.Registers[$1B] := $06;
  MakeBus(Model, Bus);
  Match := MatchAccelerometerId('KXCJ1013');
  Match.Variant := KionixKx0231025;
  Check(InitializeAccelerometer(State, Bus, Match), 'kx023: set up');
  Check(Model.Writes = '18=00 18=40 18=48 1c=10 18=c8 ', 'kx023: CNTL1 and INC1: ' + Model.Writes);
  CheckNumber(AccelerometerSamplingMilliHertz(State), 800000, 'kx023: ODCNTL 6: 800 Hz');
  Match.Variant := KionixKxtf9;
  Model := Default(TRegisterModel);
  Model.Registers[$21] := $06;
  MakeBus(Model, Bus);
  Check(InitializeAccelerometer(State, Bus, Match), 'kxtf9: set up');
  CheckNumber(AccelerometerSamplingMilliHertz(State), 800000, 'kxtf9: 06h 800 Hz by its own table');
  Model.Registers[$21] := $00;
  State.RateBits := 0;
  CheckNumber(AccelerometerSamplingMilliHertz(State), 0, 'kxtf9: 00h not in its table');
end;

procedure TestMemsic;
var
  Model: TRegisterModel;
  Bus: TAccelerometerBus;
  State: TAccelerometerState;
  Reading: TAccelerationReading;
begin
  Model := Default(TRegisterModel);
  Model.Registers[$0E] := $02;
  MakeBus(Model, Bus);
  Check(InitializeAccelerometer(State, Bus, MatchAccelerometerId('MXC6655')), 'mxc6655: set up');
  Check(Model.Writes = '01=10 0a=00 0b=00 ', 'mxc6655: reset and the masks: ' + Model.Writes);
  CheckNumber(Model.Waited, 2000, 'mxc6655: 2 ms reset time');
  Check(string(AccelerometerName(State, 'i2c-MXC6655:00')) = 'mxc4005', 'mxc6655: named mxc4005');
  CheckNumber(AccelerometerScaleMicro(State), 9582, 'mxc6655: FSR 0: 9582');
  Model.Registers[$0D] := $40;
  SuspendAccelerometer(State, Bus);
  CheckNumber(AccelerometerScaleMicro(State), 38329, 'mxc6655: FSR 2: 38329');
  { Big-endian: x 0400h (64), y FFF0h (-1), z 8000h (-2048). }
  Model.Registers[$03] := $04;
  Model.Registers[$04] := $00;
  Model.Registers[$05] := $FF;
  Model.Registers[$06] := $F0;
  Model.Registers[$07] := $80;
  Model.Registers[$08] := $00;
  Check(ReadAcceleration(State, Bus, Reading), 'mxc6655: read');
  CheckNumber(Reading[0], 64, 'mxc6655: x');
  CheckNumber(Reading[1], -1, 'mxc6655: y');
  CheckNumber(Reading[2], -2048, 'mxc6655: z');
  Model.Writes := '';
  ResumeAccelerometer(State, Bus);
  Check(Model.Writes = '01=10 0d=40 0a=00 0b=00 ', 'mxc6655: reset, CONTROL back, masks: ' + Model.Writes);
  Model.FailAll := True;
  Check(not ReadAcceleration(State, Bus, Reading), 'mxc6655: a failed transfer');
end;

procedure TestAccelerometers;
begin
  CheckNumber(TopBitsSigned($FFF0, 12), -1, 'accel: FFF0h at 12 bits');
  CheckNumber(TopBitsSigned($7FFC, 14), 8191, 'accel: 7FFCh at 14 bits');
  CheckNumber(TopBitsSigned($80, 8), 0, 'accel: 0080h at 8 bits');
  CheckNumber(TopBitsSigned($8000, 8), -128, 'accel: 8000h at 8 bits');
  TestMatches;
  TestBmc150;
  TestKionix;
  TestKx023;
  TestMemsic;
end;

end.
