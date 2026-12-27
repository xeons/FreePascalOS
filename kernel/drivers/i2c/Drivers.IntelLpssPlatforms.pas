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
  Intel's LPSS ("Serial IO") I2C controllers on PCI: which ones there
  are and what each platform's controllers run at.

  Each is a PCI function whose BAR0 holds a DesignWare I2C controller at
  offset 0 and the LPSS private registers at 0x200: RESETS (0x204: the
  function and its DMA engine held in reset while their bits are 0),
  the latency tolerance (0x210 active, 0x214 idle), REMAP_ADDR
  (0x240/0x244: the BAR's own address, which the LPSS DMA engine needs)
  and CAPS (0x2FC: what the function is, I2C being type 0, and whether
  it has the DMA engine). Linux's intel-lpss leaves an I2C function's
  clock divider (0x200) alone: the controller runs at the platform's
  input clock.

  The clocks and line timings are the platform facts Linux's
  intel-lpss-pci gives each id (read for the data, not translated):

    Broxton (A and B steppings)                133 MHz, SDA hold 42 ns,
                                                SDA fall 171 ns, SCL fall 208 ns
    Apollo Lake                                 133 MHz, SDA hold 207 ns,
                                                SDA fall 171 ns, SCL fall 208 ns
    Gemini Lake                                 133 MHz, SDA hold 313 ns,
                                                SDA fall 171 ns, SCL fall 290 ns
    Tiger Lake-LP (Sunrise Point class)        120 MHz, SDA hold 230 ns
    Cannon Lake, Comet Lake                     216 MHz, SDA hold 230 ns
    Ice Lake, Tiger Lake-H, Jasper Lake, Alder Lake (P, M, S), Raptor
      Lake-S, Meteor Lake, Arrow Lake-H (Broxton class)
                                                133 MHz, SDA hold 42 ns,
                                                SDA fall 171 ns, SCL fall 208 ns
    Elkhart Lake, Lunar Lake, Panther Lake      100 MHz, the Broxton class's lines

  Broxton, Apollo Lake and Gemini Lake number their functions alike:
  I2C 0-7 (base id + 0 ... + 0x0E, even ids), HS-UART 0-2 (+ 0x10,
  + 0x12, + 0x14), SPI 0-2 (+ 0x16, + 0x18, + 0x1A) and HS-UART 3
  (+ 0x42), for the bases 0x0AAC (Broxton A), 0x1AAC (Broxton B),
  0x5AAC (Apollo Lake) and 0x31AC (Gemini Lake). Their UART and SPI
  functions (100 MHz in Linux) are known here by name only
  (FindLpssOtherFunction), for the device manager's reason: no driver
  here drives an LPSS UART or SPI function yet.

  Raptor Lake-P laptops have the Alder Lake-P PCH ids. The firmware's
  SSCN/FMCN/FPCN counts, when the controller's ACPI companion has them,
  come before any of these (Drivers.DesignWareI2c).

  Plain Pascal, host tested (tools/IntelTouchpadTest).
}
unit Drivers.IntelLpssPlatforms;

{$mode objfpc}

interface

const
  IntelVendorId = $8086;

  { From BAR0. }
  LpssPrivateOffset = $200;
  LpssClockParameters = LpssPrivateOffset + $00;
  LpssResets = LpssPrivateOffset + $04;
  LpssActiveLatencyTolerance = LpssPrivateOffset + $10;
  LpssIdleLatencyTolerance = LpssPrivateOffset + $14;
  LpssRemapAddressLow = LpssPrivateOffset + $40;
  LpssRemapAddressHigh = LpssPrivateOffset + $44;
  LpssCapabilities = LpssPrivateOffset + $FC;
  { The private registers end here: a BAR this long at least. }
  LpssMinimumBarLength = LpssPrivateOffset + $100;

  { LpssResets: out of reset while set. }
  LpssResetsFunction = $3;
  LpssResetsDma = $4;

  { LpssCapabilities }
  LpssCapabilitiesNoDma = $100;
  LpssCapabilitiesTypeMask = $F0;
  LpssCapabilitiesTypeShift = 4;
  LpssTypeI2c = 0;
  LpssTypeUart = 1;
  LpssTypeSpi = 2;

type
  TLpssFamily = (LpssSunrisePointClass, LpssCannonLakeClass, LpssBroxtonClass, LpssElkhartLakeClass,
    LpssApolloLakeClass, LpssGeminiLakeClass);

  { An LPSS function no driver here drives (an HS-UART or SPI one). }
  TLpssOtherFunction = record
    { LpssTypeUart or LpssTypeSpi }
    FunctionType: LongWord;
    { Its number among the SoC's functions of that type (HS-UART 0-3, SPI 0-2). }
    Number: LongWord;
    { The SoC ("Gemini Lake"). }
    Name: PChar;
    ClockKilohertz: LongWord;
  end;

  TLpssI2cPlatform = record
    Family: TLpssFamily;
    { The PCH the id belongs to ("Alder Lake-P"). }
    Name: PChar;
    ClockKilohertz: LongWord;
    SdaHoldNanoseconds: LongWord;
    { 0: the I2C specification's 300 ns. }
    SdaFallNanoseconds: LongWord;
    SclFallNanoseconds: LongWord;
  end;

{ The platform of an Intel LPSS I2C function's PCI device id; False if
  the id is none of them. }
function FindLpssI2cPlatform(DeviceId: Word; out Platform: TLpssI2cPlatform): Boolean;
{ The device ids one by one, for the driver's match table. }
function LpssI2cIdCount: Integer;
function LpssI2cIdAt(Index: Integer): Word;
{ An HS-UART or SPI function of the Broxton class SoCs; False for any
  other id. }
function FindLpssOtherFunction(DeviceId: Word; out Found: TLpssOtherFunction): Boolean;
function LpssOtherIdCount: Integer;
function LpssOtherIdAt(Index: Integer): Word;
{ The function type CAPS says (LpssTypeI2c, ...). }
function LpssFunctionType(Capabilities: LongWord): LongWord;
function LpssHasDma(Capabilities: LongWord): Boolean;
{ RESETS with the function and its DMA engine out of reset. }
function LpssResetsReleased: LongWord;

implementation

uses
  Runtime.Memory;

type
  TLpssId = record
    DeviceId: Word;
    Family: TLpssFamily;
    Name: PChar;
  end;

  TLpssFamilyFacts = record
    ClockKilohertz: LongWord;
    SdaHoldNanoseconds: LongWord;
    SdaFallNanoseconds: LongWord;
    SclFallNanoseconds: LongWord;
  end;

const
  FamilyFacts: array[TLpssFamily] of TLpssFamilyFacts = (
    (ClockKilohertz: 120000; SdaHoldNanoseconds: 230; SdaFallNanoseconds: 0; SclFallNanoseconds: 0),
    (ClockKilohertz: 216000; SdaHoldNanoseconds: 230; SdaFallNanoseconds: 0; SclFallNanoseconds: 0),
    (ClockKilohertz: 133000; SdaHoldNanoseconds: 42; SdaFallNanoseconds: 171; SclFallNanoseconds: 208),
    (ClockKilohertz: 100000; SdaHoldNanoseconds: 42; SdaFallNanoseconds: 171; SclFallNanoseconds: 208),
    (ClockKilohertz: 133000; SdaHoldNanoseconds: 207; SdaFallNanoseconds: 171; SclFallNanoseconds: 208),
    (ClockKilohertz: 133000; SdaHoldNanoseconds: 313; SdaFallNanoseconds: 171; SclFallNanoseconds: 290));

  LpssI2cIds: array[0..138] of TLpssId = (
    { Broxton A stepping }
    (DeviceId: $0AAC; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $0AAE; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $0AB0; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $0AB2; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $0AB4; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $0AB6; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $0AB8; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $0ABA; Family: LpssBroxtonClass; Name: 'Broxton'),
    { Broxton B stepping }
    (DeviceId: $1AAC; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $1AAE; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $1AB0; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $1AB2; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $1AB4; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $1AB6; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $1AB8; Family: LpssBroxtonClass; Name: 'Broxton'),
    (DeviceId: $1ABA; Family: LpssBroxtonClass; Name: 'Broxton'),
    { Apollo Lake }
    (DeviceId: $5AAC; Family: LpssApolloLakeClass; Name: 'Apollo Lake'),
    (DeviceId: $5AAE; Family: LpssApolloLakeClass; Name: 'Apollo Lake'),
    (DeviceId: $5AB0; Family: LpssApolloLakeClass; Name: 'Apollo Lake'),
    (DeviceId: $5AB2; Family: LpssApolloLakeClass; Name: 'Apollo Lake'),
    (DeviceId: $5AB4; Family: LpssApolloLakeClass; Name: 'Apollo Lake'),
    (DeviceId: $5AB6; Family: LpssApolloLakeClass; Name: 'Apollo Lake'),
    (DeviceId: $5AB8; Family: LpssApolloLakeClass; Name: 'Apollo Lake'),
    (DeviceId: $5ABA; Family: LpssApolloLakeClass; Name: 'Apollo Lake'),
    { Gemini Lake }
    (DeviceId: $31AC; Family: LpssGeminiLakeClass; Name: 'Gemini Lake'),
    (DeviceId: $31AE; Family: LpssGeminiLakeClass; Name: 'Gemini Lake'),
    (DeviceId: $31B0; Family: LpssGeminiLakeClass; Name: 'Gemini Lake'),
    (DeviceId: $31B2; Family: LpssGeminiLakeClass; Name: 'Gemini Lake'),
    (DeviceId: $31B4; Family: LpssGeminiLakeClass; Name: 'Gemini Lake'),
    (DeviceId: $31B6; Family: LpssGeminiLakeClass; Name: 'Gemini Lake'),
    (DeviceId: $31B8; Family: LpssGeminiLakeClass; Name: 'Gemini Lake'),
    (DeviceId: $31BA; Family: LpssGeminiLakeClass; Name: 'Gemini Lake'),
    { Tiger Lake-LP }
    (DeviceId: $A0C5; Family: LpssSunrisePointClass; Name: 'Tiger Lake-LP'),
    (DeviceId: $A0C6; Family: LpssSunrisePointClass; Name: 'Tiger Lake-LP'),
    (DeviceId: $A0D8; Family: LpssSunrisePointClass; Name: 'Tiger Lake-LP'),
    (DeviceId: $A0D9; Family: LpssSunrisePointClass; Name: 'Tiger Lake-LP'),
    (DeviceId: $A0E8; Family: LpssSunrisePointClass; Name: 'Tiger Lake-LP'),
    (DeviceId: $A0E9; Family: LpssSunrisePointClass; Name: 'Tiger Lake-LP'),
    (DeviceId: $A0EA; Family: LpssSunrisePointClass; Name: 'Tiger Lake-LP'),
    (DeviceId: $A0EB; Family: LpssSunrisePointClass; Name: 'Tiger Lake-LP'),
    { Cannon Lake and Comet Lake }
    (DeviceId: $9DC5; Family: LpssCannonLakeClass; Name: 'Cannon Lake-LP'),
    (DeviceId: $9DC6; Family: LpssCannonLakeClass; Name: 'Cannon Lake-LP'),
    (DeviceId: $9DE8; Family: LpssCannonLakeClass; Name: 'Cannon Lake-LP'),
    (DeviceId: $9DE9; Family: LpssCannonLakeClass; Name: 'Cannon Lake-LP'),
    (DeviceId: $9DEA; Family: LpssCannonLakeClass; Name: 'Cannon Lake-LP'),
    (DeviceId: $9DEB; Family: LpssCannonLakeClass; Name: 'Cannon Lake-LP'),
    (DeviceId: $A368; Family: LpssCannonLakeClass; Name: 'Cannon Lake-H'),
    (DeviceId: $A369; Family: LpssCannonLakeClass; Name: 'Cannon Lake-H'),
    (DeviceId: $A36A; Family: LpssCannonLakeClass; Name: 'Cannon Lake-H'),
    (DeviceId: $A36B; Family: LpssCannonLakeClass; Name: 'Cannon Lake-H'),
    (DeviceId: $02C5; Family: LpssCannonLakeClass; Name: 'Comet Lake-LP'),
    (DeviceId: $02C6; Family: LpssCannonLakeClass; Name: 'Comet Lake-LP'),
    (DeviceId: $02E8; Family: LpssCannonLakeClass; Name: 'Comet Lake-LP'),
    (DeviceId: $02E9; Family: LpssCannonLakeClass; Name: 'Comet Lake-LP'),
    (DeviceId: $02EA; Family: LpssCannonLakeClass; Name: 'Comet Lake-LP'),
    (DeviceId: $02EB; Family: LpssCannonLakeClass; Name: 'Comet Lake-LP'),
    (DeviceId: $06E8; Family: LpssCannonLakeClass; Name: 'Comet Lake-H'),
    (DeviceId: $06E9; Family: LpssCannonLakeClass; Name: 'Comet Lake-H'),
    (DeviceId: $06EA; Family: LpssCannonLakeClass; Name: 'Comet Lake-H'),
    (DeviceId: $06EB; Family: LpssCannonLakeClass; Name: 'Comet Lake-H'),
    { Ice Lake-LP }
    (DeviceId: $34C5; Family: LpssBroxtonClass; Name: 'Ice Lake-LP'),
    (DeviceId: $34C6; Family: LpssBroxtonClass; Name: 'Ice Lake-LP'),
    (DeviceId: $34E8; Family: LpssBroxtonClass; Name: 'Ice Lake-LP'),
    (DeviceId: $34E9; Family: LpssBroxtonClass; Name: 'Ice Lake-LP'),
    (DeviceId: $34EA; Family: LpssBroxtonClass; Name: 'Ice Lake-LP'),
    (DeviceId: $34EB; Family: LpssBroxtonClass; Name: 'Ice Lake-LP'),
    { Tiger Lake-H }
    (DeviceId: $43AD; Family: LpssBroxtonClass; Name: 'Tiger Lake-H'),
    (DeviceId: $43AE; Family: LpssBroxtonClass; Name: 'Tiger Lake-H'),
    (DeviceId: $43D8; Family: LpssBroxtonClass; Name: 'Tiger Lake-H'),
    (DeviceId: $43E8; Family: LpssBroxtonClass; Name: 'Tiger Lake-H'),
    (DeviceId: $43E9; Family: LpssBroxtonClass; Name: 'Tiger Lake-H'),
    (DeviceId: $43EA; Family: LpssBroxtonClass; Name: 'Tiger Lake-H'),
    (DeviceId: $43EB; Family: LpssBroxtonClass; Name: 'Tiger Lake-H'),
    { Jasper Lake }
    (DeviceId: $4DC5; Family: LpssBroxtonClass; Name: 'Jasper Lake'),
    (DeviceId: $4DC6; Family: LpssBroxtonClass; Name: 'Jasper Lake'),
    (DeviceId: $4DE8; Family: LpssBroxtonClass; Name: 'Jasper Lake'),
    (DeviceId: $4DE9; Family: LpssBroxtonClass; Name: 'Jasper Lake'),
    (DeviceId: $4DEA; Family: LpssBroxtonClass; Name: 'Jasper Lake'),
    (DeviceId: $4DEB; Family: LpssBroxtonClass; Name: 'Jasper Lake'),
    { Alder Lake-P (and Raptor Lake-P laptops) }
    (DeviceId: $51C5; Family: LpssBroxtonClass; Name: 'Alder Lake-P'),
    (DeviceId: $51C6; Family: LpssBroxtonClass; Name: 'Alder Lake-P'),
    (DeviceId: $51D8; Family: LpssBroxtonClass; Name: 'Alder Lake-P'),
    (DeviceId: $51D9; Family: LpssBroxtonClass; Name: 'Alder Lake-P'),
    (DeviceId: $51E8; Family: LpssBroxtonClass; Name: 'Alder Lake-P'),
    (DeviceId: $51E9; Family: LpssBroxtonClass; Name: 'Alder Lake-P'),
    (DeviceId: $51EA; Family: LpssBroxtonClass; Name: 'Alder Lake-P'),
    (DeviceId: $51EB; Family: LpssBroxtonClass; Name: 'Alder Lake-P'),
    { Alder Lake-M }
    (DeviceId: $54C5; Family: LpssBroxtonClass; Name: 'Alder Lake-M'),
    (DeviceId: $54C6; Family: LpssBroxtonClass; Name: 'Alder Lake-M'),
    (DeviceId: $54E8; Family: LpssBroxtonClass; Name: 'Alder Lake-M'),
    (DeviceId: $54E9; Family: LpssBroxtonClass; Name: 'Alder Lake-M'),
    (DeviceId: $54EA; Family: LpssBroxtonClass; Name: 'Alder Lake-M'),
    (DeviceId: $54EB; Family: LpssBroxtonClass; Name: 'Alder Lake-M'),
    { Alder Lake-S }
    (DeviceId: $7ACC; Family: LpssBroxtonClass; Name: 'Alder Lake-S'),
    (DeviceId: $7ACD; Family: LpssBroxtonClass; Name: 'Alder Lake-S'),
    (DeviceId: $7ACE; Family: LpssBroxtonClass; Name: 'Alder Lake-S'),
    (DeviceId: $7ACF; Family: LpssBroxtonClass; Name: 'Alder Lake-S'),
    (DeviceId: $7AFC; Family: LpssBroxtonClass; Name: 'Alder Lake-S'),
    (DeviceId: $7AFD; Family: LpssBroxtonClass; Name: 'Alder Lake-S'),
    { Raptor Lake-S }
    (DeviceId: $7A4C; Family: LpssBroxtonClass; Name: 'Raptor Lake-S'),
    (DeviceId: $7A4D; Family: LpssBroxtonClass; Name: 'Raptor Lake-S'),
    (DeviceId: $7A4E; Family: LpssBroxtonClass; Name: 'Raptor Lake-S'),
    (DeviceId: $7A4F; Family: LpssBroxtonClass; Name: 'Raptor Lake-S'),
    (DeviceId: $7A7C; Family: LpssBroxtonClass; Name: 'Raptor Lake-S'),
    (DeviceId: $7A7D; Family: LpssBroxtonClass; Name: 'Raptor Lake-S'),
    { Meteor Lake-P }
    (DeviceId: $7E50; Family: LpssBroxtonClass; Name: 'Meteor Lake-P'),
    (DeviceId: $7E51; Family: LpssBroxtonClass; Name: 'Meteor Lake-P'),
    (DeviceId: $7E78; Family: LpssBroxtonClass; Name: 'Meteor Lake-P'),
    (DeviceId: $7E79; Family: LpssBroxtonClass; Name: 'Meteor Lake-P'),
    (DeviceId: $7E7A; Family: LpssBroxtonClass; Name: 'Meteor Lake-P'),
    (DeviceId: $7E7B; Family: LpssBroxtonClass; Name: 'Meteor Lake-P'),
    { Arrow Lake-H }
    (DeviceId: $7750; Family: LpssBroxtonClass; Name: 'Arrow Lake-H'),
    (DeviceId: $7751; Family: LpssBroxtonClass; Name: 'Arrow Lake-H'),
    (DeviceId: $7778; Family: LpssBroxtonClass; Name: 'Arrow Lake-H'),
    (DeviceId: $7779; Family: LpssBroxtonClass; Name: 'Arrow Lake-H'),
    (DeviceId: $777A; Family: LpssBroxtonClass; Name: 'Arrow Lake-H'),
    (DeviceId: $777B; Family: LpssBroxtonClass; Name: 'Arrow Lake-H'),
    { Elkhart Lake }
    (DeviceId: $4B44; Family: LpssElkhartLakeClass; Name: 'Elkhart Lake'),
    (DeviceId: $4B45; Family: LpssElkhartLakeClass; Name: 'Elkhart Lake'),
    (DeviceId: $4B4B; Family: LpssElkhartLakeClass; Name: 'Elkhart Lake'),
    (DeviceId: $4B4C; Family: LpssElkhartLakeClass; Name: 'Elkhart Lake'),
    (DeviceId: $4B78; Family: LpssElkhartLakeClass; Name: 'Elkhart Lake'),
    (DeviceId: $4B79; Family: LpssElkhartLakeClass; Name: 'Elkhart Lake'),
    (DeviceId: $4B7A; Family: LpssElkhartLakeClass; Name: 'Elkhart Lake'),
    (DeviceId: $4B7B; Family: LpssElkhartLakeClass; Name: 'Elkhart Lake'),
    { Lunar Lake-M }
    (DeviceId: $A850; Family: LpssElkhartLakeClass; Name: 'Lunar Lake-M'),
    (DeviceId: $A851; Family: LpssElkhartLakeClass; Name: 'Lunar Lake-M'),
    (DeviceId: $A878; Family: LpssElkhartLakeClass; Name: 'Lunar Lake-M'),
    (DeviceId: $A879; Family: LpssElkhartLakeClass; Name: 'Lunar Lake-M'),
    (DeviceId: $A87A; Family: LpssElkhartLakeClass; Name: 'Lunar Lake-M'),
    (DeviceId: $A87B; Family: LpssElkhartLakeClass; Name: 'Lunar Lake-M'),
    { Panther Lake-H and -P }
    (DeviceId: $E350; Family: LpssElkhartLakeClass; Name: 'Panther Lake-H'),
    (DeviceId: $E351; Family: LpssElkhartLakeClass; Name: 'Panther Lake-H'),
    (DeviceId: $E378; Family: LpssElkhartLakeClass; Name: 'Panther Lake-H'),
    (DeviceId: $E379; Family: LpssElkhartLakeClass; Name: 'Panther Lake-H'),
    (DeviceId: $E450; Family: LpssElkhartLakeClass; Name: 'Panther Lake-P'),
    (DeviceId: $E451; Family: LpssElkhartLakeClass; Name: 'Panther Lake-P'),
    (DeviceId: $E478; Family: LpssElkhartLakeClass; Name: 'Panther Lake-P'),
    (DeviceId: $E479; Family: LpssElkhartLakeClass; Name: 'Panther Lake-P'));

type
  TLpssSocBase = record
    Base: Word;
    Name: PChar;
  end;

const
  { The Broxton class SoCs' first I2C id; their UART and SPI functions
    follow it (OtherOffsets). }
  OtherSocBases: array[0..3] of TLpssSocBase = (
    (Base: $0AAC; Name: 'Broxton'),
    (Base: $1AAC; Name: 'Broxton'),
    (Base: $5AAC; Name: 'Apollo Lake'),
    (Base: $31AC; Name: 'Gemini Lake'));

  OtherFunctionsPerSoc = 7;
  OtherOffsets: array[0..OtherFunctionsPerSoc - 1] of Word = ($10, $12, $14, $42, $16, $18, $1A);
  OtherTypes: array[0..OtherFunctionsPerSoc - 1] of LongWord = (LpssTypeUart, LpssTypeUart, LpssTypeUart,
    LpssTypeUart, LpssTypeSpi, LpssTypeSpi, LpssTypeSpi);
  OtherNumbers: array[0..OtherFunctionsPerSoc - 1] of LongWord = (0, 1, 2, 3, 0, 1, 2);
  { Linux's bxt_uart_info and bxt_spi_info. }
  OtherClockKilohertz = 100000;

function FindLpssOtherFunction(DeviceId: Word; out Found: TLpssOtherFunction): Boolean;
var
  Soc: Integer;
  Index: Integer;
begin
  ZeroMemory(@Found, SizeOf(Found));
  for Soc := Low(OtherSocBases) to High(OtherSocBases) do
    for Index := Low(OtherOffsets) to High(OtherOffsets) do
      if OtherSocBases[Soc].Base + OtherOffsets[Index] = DeviceId then
      begin
        Found.FunctionType := OtherTypes[Index];
        Found.Number := OtherNumbers[Index];
        Found.Name := OtherSocBases[Soc].Name;
        Found.ClockKilohertz := OtherClockKilohertz;
        Exit(True);
      end;
  Result := False;
end;

function LpssOtherIdCount: Integer;
begin
  Result := Length(OtherSocBases) * OtherFunctionsPerSoc;
end;

function LpssOtherIdAt(Index: Integer): Word;
begin
  Result := OtherSocBases[Low(OtherSocBases) + Index div OtherFunctionsPerSoc].Base +
    OtherOffsets[Index mod OtherFunctionsPerSoc];
end;

function LpssI2cIdCount: Integer;
begin
  Result := Length(LpssI2cIds);
end;

function LpssI2cIdAt(Index: Integer): Word;
begin
  Result := LpssI2cIds[Low(LpssI2cIds) + Index].DeviceId;
end;

function FindLpssI2cPlatform(DeviceId: Word; out Platform: TLpssI2cPlatform): Boolean;
var
  Index: Integer;
begin
  ZeroMemory(@Platform, SizeOf(Platform));
  for Index := Low(LpssI2cIds) to High(LpssI2cIds) do
    if LpssI2cIds[Index].DeviceId = DeviceId then
    begin
      Platform.Family := LpssI2cIds[Index].Family;
      Platform.Name := LpssI2cIds[Index].Name;
      Platform.ClockKilohertz := FamilyFacts[Platform.Family].ClockKilohertz;
      Platform.SdaHoldNanoseconds := FamilyFacts[Platform.Family].SdaHoldNanoseconds;
      Platform.SdaFallNanoseconds := FamilyFacts[Platform.Family].SdaFallNanoseconds;
      Platform.SclFallNanoseconds := FamilyFacts[Platform.Family].SclFallNanoseconds;
      Exit(True);
    end;
  Result := False;
end;

function LpssFunctionType(Capabilities: LongWord): LongWord;
begin
  Result := (Capabilities and LpssCapabilitiesTypeMask) shr LpssCapabilitiesTypeShift;
end;

function LpssHasDma(Capabilities: LongWord): Boolean;
begin
  Result := (Capabilities and LpssCapabilitiesNoDma) = 0;
end;

function LpssResetsReleased: LongWord;
begin
  Result := LpssResetsFunction or LpssResetsDma;
end;

end.
