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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  WCH's CH340 and CH341 USB serial chips (and the CH34x clones), whose
  vendor requests (to the device, 40h/C0h) read and write the chip's
  registers: READ_VERSION (5Fh), SERIAL_INIT (A1h), WRITE_REG (9Ah: two
  registers, wValue their numbers, wIndex their values), READ_REG
  (95h), MODEM_CTRL (A4h: the modem outputs, inverted). Linux's
  drivers/usb/serial/ch341.c and FreeBSD's uchcom were read for how.

  The rate is 48 MHz / (2^(12 - 3 x prescaler - fact) x divisor), the
  prescaler 0 to 3, fact 0 or 1, the divisor 2 to 256 (9 to 256 with
  fact 1): written as (256 - divisor) << 8 | fact << 2 | prescaler to
  registers 12h and 13h, bit 7 set on chips after version 27h (else
  they hold bytes until a full packet). The line control register
  (18h) is written only on chips from version 30h (the older ones have
  registers of their own Linux does not know either). Chips that
  cannot read the break register have a limited prescaler and no break
  (Linux simulates one; here ControlSerialSetBreak is ErrorUnsupported
  on them).

  The interrupt endpoint's 4-byte notifications carry the modem inputs
  in byte 2, inverted (CTS 1, DSR 2, RI 4, DCD 8).
}
unit UsbSerial.Ch34x;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Driver.UsbBus,
  UsbSerial.Chip;

const
  Ch34xReadVersion = $5F;
  Ch34xWriteRegister = $9A;
  Ch34xReadRegister = $95;
  Ch34xSerialInit = $A1;
  Ch34xModemControl = $A4;

  Ch34xRegisterBreak = $05;
  Ch34xRegisterPrescaler = $12;
  Ch34xRegisterDivisor = $13;
  Ch34xRegisterLineControl = $18;
  Ch34xRegisterLineControl2 = $25;
  Ch34xRegisterFlowControl = $27;

  Ch34xNotBreak = $01;
  Ch34xLineReceive = $80;
  Ch34xLineTransmit = $40;
  Ch34xLineMarkSpace = $20;
  Ch34xLineParityEven = $10;
  Ch34xLineParity = $08;
  Ch34xLineStopTwo = $04;

  Ch34xModemDtr = $20;
  Ch34xModemRts = $40;

  Ch34xMinimumBaud = 46;
  Ch34xMaximumBaud = 3000000;

{ The prescaler and divisor word for Baud, False if the chip cannot
  make it. LimitedPrescaler: the chips that cannot read register 5. }
function Ch34xDivisorOf(Baud: LongWord; LimitedPrescaler: Boolean; out Value: Word): Boolean;
{ The line control register's value; False for what the chip lacks. }
function Ch34xLineControl(const Settings: TSerialLineSettings; out Value: Byte): Boolean;

type
  TCh34xChip = class(TSerialChip)
  private
    FVersion: Byte;
    FLimited: Boolean;
    FModem: Byte;
    FLineControl: Byte;
    FBaud: LongWord;
    procedure AddRate(Plan: TControlPlan);
  public
    constructor Create(const Description: TAbiGrantUsbDescription); override;
    function SerialKind: LongWord; override;
    function ChipName: string; override;
    function MaximumBaud: LongWord; override;
    procedure Probe(Plan: TControlPlan); override;
    procedure Learn(Answer: LongWord; const Data: TBytes; Failed: Boolean; Plan: TControlPlan); override;
    procedure Open(Plan: TControlPlan); override;
    procedure Close(Plan: TControlPlan); override;
    function Configure(const Settings: TSerialLineSettings; Plan: TControlPlan): LongInt; override;
    procedure SetModemLines(Dtr, Rts: Boolean; Plan: TControlPlan); override;
    function SetBreak(Enabled: Boolean; Plan: TControlPlan): LongInt; override;
    function TakeInterrupt(const Data: TBytes; Moved: LongWord): Boolean; override;
    property Version: Byte read FVersion write FVersion;
    property LimitedPrescaler: Boolean read FLimited;
  end;

implementation

const
  ClockRate = 48000000;
  AnswerVersion = 1;
  AnswerBreakProbe = 2;
  AnswerModem = 3;
  AnswerBreak = 4;

{ 2^(12 - 3 x prescaler - fact). }
function ClockDivider(Prescaler, Fact: LongWord): LongWord;
begin
  Result := LongWord(1) shl (12 - 3 * Prescaler - Fact);
end;

function Ch34xDivisorOf(Baud: LongWord; LimitedPrescaler: Boolean; out Value: Word): Boolean;
var
  Prescaler, Fact, Divider, Divisor: LongWord;
  Found: Boolean;
  Candidate: LongInt;
  Below, Above: Int64;
begin
  Value := 0;
  if (Baud < Ch34xMinimumBaud) or (Baud > Ch34xMaximumBaud) then
    Exit(False);
  { The largest prescaler whose slowest rate (fact 1, divisor 512) is
    still below the rate: the base clock as high as it goes. }
  Found := False;
  Prescaler := 0;
  for Candidate := 3 downto 0 do
    if Baud > ClockRate div (ClockDivider(LongWord(Candidate), 1) * 512) then
    begin
      Prescaler := LongWord(Candidate);
      Found := True;
      Break;
    end;
  if not Found then
    Exit(False);
  Fact := 1;
  Divider := ClockDivider(Prescaler, Fact);
  Divisor := ClockRate div (Divider * Baud);
  if (Divisor < 9) or (Divisor > 255) or (LimitedPrescaler and (Prescaler < 3)) then
  begin
    { Half the base clock. }
    Divisor := Divisor div 2;
    Divider := Divider * 2;
    Fact := 0;
  end;
  if Divisor < 2 then
    Exit(False);
  { The next divisor if its rate is nearer (in sixteenths: low rates
    round well). }
  Below := Int64(16) * ClockRate div (Divider * Divisor) - Int64(16) * Baud;
  Above := Int64(16) * Baud - Int64(16) * ClockRate div (Divider * (Divisor + 1));
  if Below >= Above then
    Inc(Divisor);
  { An even divisor with fact 1 is the same rate with fact 0, which
    the receiver tolerates errors better at. }
  if (Fact = 1) and ((Divisor and 1) = 0) then
  begin
    Divisor := Divisor div 2;
    Fact := 0;
  end;
  Value := Word(((256 - Divisor) shl 8) or (Fact shl 2) or Prescaler);
  Result := True;
end;

function Ch34xLineControl(const Settings: TSerialLineSettings; out Value: Byte): Boolean;
begin
  Value := Ch34xLineReceive or Ch34xLineTransmit or Byte(Settings.DataBits - 5);
  case Settings.Parity of
    SerialParityOdd: Value := Value or Ch34xLineParity;
    SerialParityEven: Value := Value or Ch34xLineParity or Ch34xLineParityEven;
    SerialParityMark: Value := Value or Ch34xLineParity or Ch34xLineMarkSpace;
    SerialParitySpace: Value := Value or Ch34xLineParity or Ch34xLineParityEven or Ch34xLineMarkSpace;
  end;
  if Settings.StopBits = SerialStopBitsTwo then
    Value := Value or Ch34xLineStopTwo;
  Result := (Settings.DataBits in [5..8]) and (Settings.StopBits <> SerialStopBitsOneAndHalf);
end;

constructor TCh34xChip.Create(const Description: TAbiGrantUsbDescription);
begin
  inherited Create(Description);
  FBaud := 9600;
  { 8N1: some CH340s keep what the line control had otherwise. }
  FLineControl := Ch34xLineReceive or Ch34xLineTransmit or 3;
end;

function TCh34xChip.SerialKind: LongWord;
begin
  Result := SerialKindUsbCh34x;
end;

function TCh34xChip.ChipName: string;
begin
  Result := Format('WCH CH34x (version %.2xh)', [FVersion]);
end;

function TCh34xChip.MaximumBaud: LongWord;
begin
  Result := Ch34xMaximumBaud;
end;

procedure TCh34xChip.AddRate(Plan: TControlPlan);
var
  Value: Word;
begin
  if not Ch34xDivisorOf(FBaud, FLimited, Value) then
    Exit;
  if FVersion > $27 then
    Value := Value or $80;
  Plan.Add(Control(VendorOutToDevice, Ch34xWriteRegister, (Ch34xRegisterDivisor shl 8) or Ch34xRegisterPrescaler,
    Value));
  if FVersion >= $30 then
    Plan.Add(Control(VendorOutToDevice, Ch34xWriteRegister,
      (Ch34xRegisterLineControl2 shl 8) or Ch34xRegisterLineControl, FLineControl));
end;

procedure TCh34xChip.Probe(Plan: TControlPlan);
begin
  Plan.Add(ControlIn(VendorInFromDevice, Ch34xReadVersion, 0, 0, 2), AnswerVersion);
end;

procedure TCh34xChip.Learn(Answer: LongWord; const Data: TBytes; Failed: Boolean; Plan: TControlPlan);
var
  Last: LongInt;
  Value: Word;
begin
  case Answer of
    AnswerVersion:
      begin
        if Length(Data) >= 1 then
          FVersion := Data[0];
        Plan.Add(Control(VendorOutToDevice, Ch34xSerialInit, 0, 0));
        AddRate(Plan);
        Plan.Add(Control(VendorOutToDevice, Ch34xModemControl, Word(not Word(FModem)), 0));
        { The chips that cannot read the break register. }
        Plan.Add(ControlIn(VendorInFromDevice, Ch34xReadRegister, Ch34xRegisterBreak, 0, 2), AnswerBreakProbe, True);
      end;
    AnswerBreakProbe:
      FLimited := Failed;
    AnswerModem:
      if not Failed and (Length(Data) >= 1) then
        TakeInterrupt(TBytes.Create(0, 0, Data[0], 0), 4);
    AnswerBreak:
      if Length(Data) >= 2 then
        for Last := 0 to Plan.Count - 1 do
          if (Byte(Plan.Steps[Last].Transfer.Setup shr 8) = Ch34xWriteRegister) and
             (Word(Plan.Steps[Last].Transfer.Setup shr 16) = (Ch34xRegisterLineControl shl 8) or Ch34xRegisterBreak) then
          begin
            { The step's wIndex says on (0) or off (1) until now. }
            if Word(Plan.Steps[Last].Transfer.Setup shr 32) = 0 then
              Value := Word(Data[0] and not Ch34xNotBreak) or (Word(Data[1] and not Ch34xLineTransmit) shl 8)
            else
              Value := Word(Data[0] or Ch34xNotBreak) or (Word(Data[1] or Ch34xLineTransmit) shl 8);
            Plan.Steps[Last].Transfer.Setup := UsbSetup(VendorOutToDevice, Ch34xWriteRegister,
              (Ch34xRegisterLineControl shl 8) or Ch34xRegisterBreak, Value, 0);
            Break;
          end;
  end;
end;

procedure TCh34xChip.Open(Plan: TControlPlan);
begin
  Plan.Add(ControlIn(VendorInFromDevice, Ch34xReadRegister, $0706, 0, 2), AnswerModem, True);
end;

procedure TCh34xChip.Close(Plan: TControlPlan);
begin
  FModem := 0;
  Plan.Add(Control(VendorOutToDevice, Ch34xModemControl, Word(not Word(FModem)), 0), 0, True);
end;

function TCh34xChip.Configure(const Settings: TSerialLineSettings; Plan: TControlPlan): LongInt;
var
  LineControl: Byte;
  Value: Word;
  Flow: Word;
begin
  if not Ch34xLineControl(Settings, LineControl) or not Ch34xDivisorOf(Settings.BaudRate, FLimited, Value) then
    Exit(ErrorUnsupported);
  FBaud := Settings.BaudRate;
  FLineControl := LineControl;
  AddRate(Plan);
  if Settings.FlowControl = SerialFlowRtsCts then
    Flow := 1
  else
    Flow := 0;
  Plan.Add(Control(VendorOutToDevice, Ch34xWriteRegister, (Ch34xRegisterFlowControl shl 8) or Ch34xRegisterFlowControl,
    (Flow shl 8) or Flow));
  Result := ErrorNone;
end;

procedure TCh34xChip.SetModemLines(Dtr, Rts: Boolean; Plan: TControlPlan);
begin
  FModem := 0;
  if Dtr then
    FModem := FModem or Ch34xModemDtr;
  if Rts then
    FModem := FModem or Ch34xModemRts;
  Plan.Add(Control(VendorOutToDevice, Ch34xModemControl, Word(not Word(FModem)), 0));
end;

function TCh34xChip.SetBreak(Enabled: Boolean; Plan: TControlPlan): LongInt;
begin
  if FLimited then
    Exit(ErrorUnsupported);
  Plan.Add(ControlIn(VendorInFromDevice, Ch34xReadRegister, (Ch34xRegisterLineControl shl 8) or Ch34xRegisterBreak, 0,
    2), AnswerBreak);
  { wIndex: 0 for on, 1 for off, until Learn has the registers. }
  Plan.Add(Control(VendorOutToDevice, Ch34xWriteRegister, (Ch34xRegisterLineControl shl 8) or Ch34xRegisterBreak,
    Ord(not Enabled)));
  Result := ErrorNone;
end;

function TCh34xChip.TakeInterrupt(const Data: TBytes; Moved: LongWord): Boolean;
var
  Bits: Byte;
  Inputs: LongWord;
begin
  Result := False;
  if Moved < 4 then
    Exit;
  Bits := not Data[2];
  Inputs := 0;
  if (Bits and $01) <> 0 then
    Inputs := Inputs or SerialModemCts;
  if (Bits and $02) <> 0 then
    Inputs := Inputs or SerialModemDsr;
  if (Bits and $04) <> 0 then
    Inputs := Inputs or SerialModemRing;
  if (Bits and $08) <> 0 then
    Inputs := Inputs or SerialModemCarrier;
  Result := Inputs <> FStatus.ModemInputs;
  FStatus.ModemInputs := Inputs;
end;

end.
