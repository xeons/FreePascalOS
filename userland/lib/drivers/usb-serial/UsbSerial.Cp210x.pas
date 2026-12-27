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
  Silicon Labs' CP210x USB serial chips (CP2101 to CP2105, CP2108,
  CP2102N), from Silicon Labs' AN571 (the interface's requests) and
  AN205 (the rates the CP2101 to CP2103 make); Linux's
  drivers/usb/serial/cp210x.c was read for how it uses them.

  Requests go to the interface (bmRequestType 41h/C1h, wIndex the
  interface): IFC_ENABLE opens the UART, SET_LINE_CTL sets stop bits
  (bits 0-3), parity (4-7) and data bits (8-15), SET_BAUDRATE the rate
  (a 32-bit value), SET_MHS the modem outputs (with their masks),
  SET_FLOW / GET_FLOW the 16-byte flow record (the control handshake:
  DTR's mode in bits 0-1, CTS handshake bit 3; the flow replace: RTS's
  mode in bits 6-7), SET_BREAK, PURGE, GET_MDMSTS the modem inputs
  (polled: the chip has no interrupt endpoint). The part number is a
  vendor request to the device (FFh, 370Bh).

  The CP2101 to CP2103 take a rate below 1 Mbaud as AN205's table
  quantises it; the CP2104, the CP2105's first port and the CP2102N
  make 48 MHz / (2 x prescale x divisor), the rate asked rounded to it.
}
unit UsbSerial.Cp210x;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Driver.UsbBus,
  UsbSerial.Chip;

const
  Cp210xInterfaceEnable = $00;
  Cp210xSetLineControl = $03;
  Cp210xSetBreak = $05;
  Cp210xSetModemHandshake = $07;
  Cp210xGetModemStatus = $08;
  Cp210xPurge = $12;
  Cp210xSetFlow = $13;
  Cp210xGetFlow = $14;
  Cp210xSetBaudRate = $1E;
  Cp210xVendorSpecific = $FF;
  Cp210xGetPartNumber = $370B;

  Cp210xPartCp2101 = $01;
  Cp210xPartCp2102 = $02;
  Cp210xPartCp2103 = $03;
  Cp210xPartCp2104 = $04;
  Cp210xPartCp2105 = $05;
  Cp210xPartCp2108 = $08;
  Cp210xPartCp2102NQfn28 = $20;
  Cp210xPartCp2102NQfn24 = $21;
  Cp210xPartCp2102NQfn20 = $22;
  Cp210xPartUnknown = $FF;

  Cp210xDtrActive = $00000001;
  Cp210xDtrMask = $00000003;
  Cp210xCtsHandshake = $00000008;
  Cp210xDsrHandshake = $00000010;
  Cp210xDcdHandshake = $00000020;
  Cp210xDsrSensitivity = $00000040;
  Cp210xRtsActive = $00000040;
  Cp210xRtsFlowControl = $00000080;
  Cp210xRtsMask = $000000C0;
  Cp210xAutoTransmit = $00000001;
  Cp210xAutoReceive = $00000002;

  Cp210xPurgeTransmit = $0005;
  Cp210xPurgeReceive = $000A;

type
  TCp210xFlow = record
    ControlHandshake: LongWord;
    FlowReplace: LongWord;
    XonLimit: LongWord;
    XoffLimit: LongWord;
  end;

{ The rate a part makes of Baud (its range checked by the caller). }
function Cp210xQuantisedRate(Baud: LongWord): LongWord;
function Cp210xActualRate(Baud: LongWord): LongWord;
{ SET_LINE_CTL's value; False for what the chip cannot do. }
function Cp210xLineControl(const Settings: TSerialLineSettings; out Value: Word): Boolean;
{ The flow record with DTR, RTS and RTS/CTS as wanted, the rest kept. }
function Cp210xFlowWith(const Flow: TCp210xFlow; Dtr, Rts, RtsCts: Boolean): TCp210xFlow;
function Cp210xFlowBytes(const Flow: TCp210xFlow): TBytes;
function Cp210xFlowOfBytes(const Data: TBytes; out Flow: TCp210xFlow): Boolean;

type
  TCp210xChip = class(TSerialChip)
  private
    FPart: Byte;
    FDtr, FRts, FRtsCts: Boolean;
    procedure AddFlow(Plan: TControlPlan);
  public
    constructor Create(const Description: TAbiGrantUsbDescription); override;
    function SerialKind: LongWord; override;
    function ChipName: string; override;
    function MaximumBaud: LongWord; override;
    function MinimumBaud: LongWord;
    function UsesActualRate: Boolean;
    procedure Probe(Plan: TControlPlan); override;
    procedure Learn(Answer: LongWord; const Data: TBytes; Failed: Boolean; Plan: TControlPlan); override;
    procedure Open(Plan: TControlPlan); override;
    procedure Close(Plan: TControlPlan); override;
    function Configure(const Settings: TSerialLineSettings; Plan: TControlPlan): LongInt; override;
    procedure SetModemLines(Dtr, Rts: Boolean; Plan: TControlPlan); override;
    function SetBreak(Enabled: Boolean; Plan: TControlPlan): LongInt; override;
    procedure Purge(Receive, Transmit: Boolean; Plan: TControlPlan); override;
    function PollStep(out Transfer: TUsbTransfer): Boolean; override;
    function TakePoll(const Data: TBytes): Boolean; override;
    property Part: Byte read FPart write FPart;
  end;

implementation

const
  AnswerPart = 1;
  AnswerFlow = 2;

type
  TQuantisedRate = record
    Rate: LongWord;
    Highest: LongWord;
  end;

const
  { AN205, table 1: a rate asked up to Highest is made as Rate. }
  QuantisedRates: array[0..23] of TQuantisedRate = (
    (Rate: 300; Highest: 300), (Rate: 600; Highest: 600), (Rate: 1200; Highest: 1200),
    (Rate: 1800; Highest: 1800), (Rate: 2400; Highest: 2400), (Rate: 4000; Highest: 4000),
    (Rate: 4800; Highest: 4803), (Rate: 7200; Highest: 7207), (Rate: 9600; Highest: 9612),
    (Rate: 14400; Highest: 14428), (Rate: 16000; Highest: 16062), (Rate: 19200; Highest: 19250),
    (Rate: 28800; Highest: 28912), (Rate: 38400; Highest: 38601), (Rate: 51200; Highest: 51558),
    (Rate: 56000; Highest: 56280), (Rate: 57600; Highest: 58053), (Rate: 64000; Highest: 64111),
    (Rate: 76800; Highest: 77608), (Rate: 115200; Highest: 117028), (Rate: 128000; Highest: 129347),
    (Rate: 153600; Highest: 156868), (Rate: 230400; Highest: 237832), (Rate: 250000; Highest: 254234));
  QuantisedRatesHigh: array[0..4] of TQuantisedRate = (
    (Rate: 256000; Highest: 273066), (Rate: 460800; Highest: 491520), (Rate: 500000; Highest: 567138),
    (Rate: 576000; Highest: 670254), (Rate: 921600; Highest: $FFFFFFFF));

function Cp210xQuantisedRate(Baud: LongWord): LongWord;
var
  Index: LongInt;
begin
  for Index := 0 to High(QuantisedRates) do
    if Baud <= QuantisedRates[Index].Highest then
      Exit(QuantisedRates[Index].Rate);
  for Index := 0 to High(QuantisedRatesHigh) do
    if Baud <= QuantisedRatesHigh[Index].Highest then
      Exit(QuantisedRatesHigh[Index].Rate);
  Result := 921600;
end;

function Cp210xActualRate(Baud: LongWord): LongWord;
var
  Prescale, Divisor: LongWord;
begin
  if Baud <= 365 then
    Prescale := 4
  else
    Prescale := 1;
  Divisor := (48000000 + Prescale * Baud) div (2 * Prescale * Baud);
  Result := 48000000 div (2 * Prescale * Divisor);
end;

function Cp210xLineControl(const Settings: TSerialLineSettings; out Value: Word): Boolean;
begin
  Value := Word(Settings.DataBits) shl 8;
  case Settings.StopBits of
    SerialStopBitsOneAndHalf: Value := Value or 1;
    SerialStopBitsTwo: Value := Value or 2;
  end;
  { None 0, odd 1, even 2, mark 3, space 4: SerialParity*'s values. }
  Value := Value or (Word(Settings.Parity and $F) shl 4);
  Result := Settings.DataBits in [5..8];
end;

function Cp210xFlowWith(const Flow: TCp210xFlow; Dtr, Rts, RtsCts: Boolean): TCp210xFlow;
begin
  Result := Flow;
  Result.ControlHandshake := Result.ControlHandshake and
    not (Cp210xDsrHandshake or Cp210xDcdHandshake or Cp210xDsrSensitivity or Cp210xDtrMask);
  if Dtr then
    Result.ControlHandshake := Result.ControlHandshake or Cp210xDtrActive;
  Result.FlowReplace := Result.FlowReplace and not LongWord(Cp210xRtsMask);
  if RtsCts then
  begin
    Result.ControlHandshake := Result.ControlHandshake or Cp210xCtsHandshake;
    if Rts then
      Result.FlowReplace := Result.FlowReplace or Cp210xRtsFlowControl;
  end
  else
  begin
    Result.ControlHandshake := Result.ControlHandshake and not LongWord(Cp210xCtsHandshake);
    if Rts then
      Result.FlowReplace := Result.FlowReplace or Cp210xRtsActive;
  end;
  { No XON/XOFF: the ports have no such setting. }
  Result.FlowReplace := Result.FlowReplace and not LongWord(Cp210xAutoTransmit or Cp210xAutoReceive);
end;

function Cp210xFlowBytes(const Flow: TCp210xFlow): TBytes;
begin
  Result := nil;
  SetLength(Result, 16);
  Move(LittleEndian32(Flow.ControlHandshake)[0], Result[0], 4);
  Move(LittleEndian32(Flow.FlowReplace)[0], Result[4], 4);
  Move(LittleEndian32(Flow.XonLimit)[0], Result[8], 4);
  Move(LittleEndian32(Flow.XoffLimit)[0], Result[12], 4);
end;

function Cp210xFlowOfBytes(const Data: TBytes; out Flow: TCp210xFlow): Boolean;

  function At(Offset: LongInt): LongWord;
  begin
    Result := LongWord(Data[Offset]) or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
      (LongWord(Data[Offset + 3]) shl 24);
  end;

begin
  Flow := Default(TCp210xFlow);
  Result := Length(Data) >= 16;
  if not Result then
    Exit;
  Flow.ControlHandshake := At(0);
  Flow.FlowReplace := At(4);
  Flow.XonLimit := At(8);
  Flow.XoffLimit := At(12);
end;

constructor TCp210xChip.Create(const Description: TAbiGrantUsbDescription);
begin
  inherited Create(Description);
  FPart := Cp210xPartUnknown;
end;

function TCp210xChip.SerialKind: LongWord;
begin
  Result := SerialKindUsbCp210x;
end;

function TCp210xChip.ChipName: string;
begin
  case FPart of
    Cp210xPartCp2101: Result := 'CP2101';
    Cp210xPartCp2102: Result := 'CP2102';
    Cp210xPartCp2103: Result := 'CP2103';
    Cp210xPartCp2104: Result := 'CP2104';
    Cp210xPartCp2105: Result := 'CP2105';
    Cp210xPartCp2108: Result := 'CP2108';
    Cp210xPartCp2102NQfn28, Cp210xPartCp2102NQfn24, Cp210xPartCp2102NQfn20: Result := 'CP2102N';
  else
    Result := 'CP210x';
  end;
  Result := 'Silicon Labs ' + Result;
end;

function TCp210xChip.MaximumBaud: LongWord;
begin
  case FPart of
    Cp210xPartCp2101: Result := 921600;
    Cp210xPartCp2102, Cp210xPartCp2103: Result := 1000000;
    Cp210xPartCp2105:
      if FInterfaceNumber = 0 then
        Result := 2000000
      else
        Result := 921600;
    Cp210xPartCp2102NQfn28, Cp210xPartCp2102NQfn24, Cp210xPartCp2102NQfn20: Result := 3000000;
  else
    Result := 2000000;
  end;
end;

function TCp210xChip.MinimumBaud: LongWord;
begin
  if (FPart = Cp210xPartCp2105) and (FInterfaceNumber <> 0) then
    Result := 2400
  else
    Result := 300;
end;

function TCp210xChip.UsesActualRate: Boolean;
begin
  Result := (FPart in [Cp210xPartCp2104, Cp210xPartCp2102NQfn28, Cp210xPartCp2102NQfn24, Cp210xPartCp2102NQfn20]) or
    ((FPart = Cp210xPartCp2105) and (FInterfaceNumber = 0));
end;

procedure TCp210xChip.Probe(Plan: TControlPlan);
begin
  Plan.Add(ControlIn(VendorInFromDevice, Cp210xVendorSpecific, Cp210xGetPartNumber, 0, 1), AnswerPart, True);
end;

procedure TCp210xChip.AddFlow(Plan: TControlPlan);
begin
  { Read, changed, written: the chip's other flow fields are kept. }
  Plan.Add(ControlIn(VendorInFromInterface, Cp210xGetFlow, 0, FInterfaceNumber, 16), AnswerFlow);
  Plan.Add(ControlOut(VendorOutToInterface, Cp210xSetFlow, 0, FInterfaceNumber, nil));
end;

procedure TCp210xChip.Learn(Answer: LongWord; const Data: TBytes; Failed: Boolean; Plan: TControlPlan);
var
  Flow: TCp210xFlow;
  Last: LongInt;
begin
  case Answer of
    AnswerPart:
      if not Failed and (Length(Data) >= 1) then
        FPart := Data[0];
    AnswerFlow:
      begin
        if not Cp210xFlowOfBytes(Data, Flow) then
          Flow := Default(TCp210xFlow);
        Flow := Cp210xFlowWith(Flow, FDtr, FRts, FRtsCts);
        { The SET_FLOW after it. }
        for Last := 0 to Plan.Count - 1 do
          if (Byte(Plan.Steps[Last].Transfer.Setup shr 8) = Cp210xSetFlow) and
             (Plan.Steps[Last].Transfer.Length = 0) then
          begin
            Plan.Steps[Last].Transfer.Data := Cp210xFlowBytes(Flow);
            Plan.Steps[Last].Transfer.Length := 16;
            Plan.Steps[Last].Transfer.Setup := UsbSetup(VendorOutToInterface, Cp210xSetFlow, 0, FInterfaceNumber, 16);
            Break;
          end;
      end;
  end;
end;

procedure TCp210xChip.Open(Plan: TControlPlan);
begin
  Plan.Add(Control(VendorOutToInterface, Cp210xInterfaceEnable, 1, FInterfaceNumber));
end;

procedure TCp210xChip.Close(Plan: TControlPlan);
begin
  { Both queues cleared first (a CP2108 may hang otherwise). }
  Plan.Add(Control(VendorOutToInterface, Cp210xPurge, Cp210xPurgeTransmit or Cp210xPurgeReceive, FInterfaceNumber), 0,
    True);
  Plan.Add(Control(VendorOutToInterface, Cp210xInterfaceEnable, 0, FInterfaceNumber), 0, True);
end;

function TCp210xChip.Configure(const Settings: TSerialLineSettings; Plan: TControlPlan): LongInt;
var
  LineControl: Word;
  Rate: LongWord;
begin
  if not Cp210xLineControl(Settings, LineControl) or (Settings.BaudRate < MinimumBaud) or
     (Settings.BaudRate > MaximumBaud) then
    Exit(ErrorUnsupported);
  if UsesActualRate then
    Rate := Cp210xActualRate(Settings.BaudRate)
  else if Settings.BaudRate < 1000000 then
    Rate := Cp210xQuantisedRate(Settings.BaudRate)
  else
    Rate := Settings.BaudRate;
  Plan.Add(ControlOut(VendorOutToInterface, Cp210xSetBaudRate, 0, FInterfaceNumber, LittleEndian32(Rate)));
  Plan.Add(Control(VendorOutToInterface, Cp210xSetLineControl, LineControl, FInterfaceNumber));
  FRtsCts := Settings.FlowControl = SerialFlowRtsCts;
  AddFlow(Plan);
  Result := ErrorNone;
end;

procedure TCp210xChip.SetModemLines(Dtr, Rts: Boolean; Plan: TControlPlan);
begin
  FDtr := Dtr;
  FRts := Rts;
  { The flow record has both: with RTS/CTS the chip drives RTS. }
  AddFlow(Plan);
end;

function TCp210xChip.SetBreak(Enabled: Boolean; Plan: TControlPlan): LongInt;
begin
  Plan.Add(Control(VendorOutToInterface, Cp210xSetBreak, Ord(Enabled), FInterfaceNumber));
  Result := ErrorNone;
end;

procedure TCp210xChip.Purge(Receive, Transmit: Boolean; Plan: TControlPlan);
var
  Value: Word;
begin
  Value := 0;
  if Receive then
    Value := Value or Cp210xPurgeReceive;
  if Transmit then
    Value := Value or Cp210xPurgeTransmit;
  if Value <> 0 then
    Plan.Add(Control(VendorOutToInterface, Cp210xPurge, Value, FInterfaceNumber));
end;

function TCp210xChip.PollStep(out Transfer: TUsbTransfer): Boolean;
begin
  Transfer := ControlIn(VendorInFromInterface, Cp210xGetModemStatus, 0, FInterfaceNumber, 1);
  Result := True;
end;

function TCp210xChip.TakePoll(const Data: TBytes): Boolean;
var
  Inputs: LongWord;
begin
  Result := False;
  if Length(Data) < 1 then
    Exit;
  { CTS 10h, DSR 20h, RI 40h, DCD 80h: SerialModem*'s bits. }
  Inputs := Data[0] and (SerialModemCts or SerialModemDsr or SerialModemRing or SerialModemCarrier);
  Result := Inputs <> FStatus.ModemInputs;
  FStatus.ModemInputs := Inputs;
end;

end.
