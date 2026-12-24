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
  FTDI's USB serial chips (SIO, FT232A/B, FT232R, FT2232C/D, FT2232H,
  FT4232H, FT232H, FT-X and the HP types): the chip from bcdDevice, the
  baud rate divisors, the vendor requests, the two status bytes at the
  start of each bulk IN packet.

  Every request goes to the device (bmRequestType 40h/C0h), the port
  named in wIndex's low byte (the channel: interface + 1) on the chips
  with more than one; a single-port chip has channel 0. Bulk IN packets
  start with the modem status (CTS 10h, DSR 20h, RI 40h, DCD 80h: the
  same bits as SerialModem*) and the line status (OE 02h, PE 04h, FE
  08h, BI 10h, THRE 20h, TEMT 40h); the SIO frames each bulk OUT packet
  with a length byte.

  The divisor arithmetic (FtdiDivisor232am, FtdiDivisor232bm,
  FtdiDivisor2232h, FtdiDivisorOf) is translated from Linux's
  drivers/usb/serial/ftdi_sio.c (ftdi_232am_baud_base_to_divisor,
  ftdi_232bm_baud_base_to_divisor, ftdi_2232h_baud_base_to_divisor,
  get_ftdi_divisor), GPL-2.0-or-later, which carries this notice:

    Copyright (C) 2009 - 2013 Johan Hovold (jhovold@gmail.com)
    Copyright (C) 1999 - 2001 Greg Kroah-Hartman (greg@kroah.com),
                              Bill Ryder (bryder@sgi.com)
    Copyright (C) 2002 Kuba Ober (kuba@mareimbrium.org)

  Where Linux falls back to 9600 baud for a rate the chip cannot make,
  this answers ErrorUnsupported (the port keeps its settings). The
  FT232B whose bcdDevice says 200h (no serial number) is told from an
  FT232A by its latency timer answering, as Linux does.
}
unit UsbSerial.Ftdi;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Driver.UsbBus,
  UsbSerial.Chip;

type
  TFtdiChipType = (FtdiSio, Ftdi232A, Ftdi232B, Ftdi2232C, Ftdi232R, Ftdi2232H, Ftdi4232H, Ftdi232H, FtdiX,
    Ftdi2233HP, Ftdi4233HP, Ftdi2232HP, Ftdi4232HP, Ftdi233HP, Ftdi232HP, Ftdi4232HA, FtdiUnknown);

const
  FtdiRequestReset = 0;
  FtdiRequestModemControl = 1;
  FtdiRequestSetFlow = 2;
  FtdiRequestSetBaudRate = 3;
  FtdiRequestSetData = 4;
  FtdiRequestGetModemStatus = 5;
  FtdiRequestSetLatency = 9;
  FtdiRequestGetLatency = $0A;

  FtdiResetSio = 0;
  FtdiResetPurgeReceive = 1;
  FtdiResetPurgeTransmit = 2;

  FtdiSetDtrHigh = $0101;
  FtdiSetDtrLow = $0100;
  FtdiSetRtsHigh = $0202;
  FtdiSetRtsLow = $0200;

  FtdiFlowNone = $0000;
  FtdiFlowRtsCts = $0100;

  FtdiDataParityOdd = 1 shl 8;
  FtdiDataParityEven = 2 shl 8;
  FtdiDataParityMark = 3 shl 8;
  FtdiDataParitySpace = 4 shl 8;
  FtdiDataStopTwo = 2 shl 11;
  FtdiDataBreak = 1 shl 14;

  FtdiDefaultLatency = 16;

  FtdiLineOverrun = $02;
  FtdiLineParity = $04;
  FtdiLineFraming = $08;
  FtdiLineBreak = $10;
  FtdiLineTransmitterEmpty = $40;

  FtdiChipNames: array[TFtdiChipType] of string = ('SIO', 'FT232A', 'FT232B', 'FT2232C', 'FT232R', 'FT2232H',
    'FT4232H', 'FT232H', 'FT-X', 'FT2233HP', 'FT4233HP', 'FT2232HP', 'FT4232HP', 'FT233HP', 'FT232HP',
    'FT4232HA', 'unknown');

{ The chip from bcdDevice. }
function FtdiChipOfRelease(Release: Word): TFtdiChipType;
function FtdiIsHighSpeedType(Chip: TFtdiChipType): Boolean;
function FtdiHasChannels(Chip: TFtdiChipType): Boolean;
function FtdiDivisor232am(Baud, Base: LongInt): Word;
function FtdiDivisor232bm(Baud, Base: LongInt): LongWord;
function FtdiDivisor2232h(Baud, Base: LongInt): LongWord;
{ The divisor (wValue low 16 bits, wIndex the rest) for Baud, False if
  the chip cannot make it. }
function FtdiDivisorOf(Chip: TFtdiChipType; Baud: LongWord; out Divisor: LongWord): Boolean;
{ SET_BAUD_RATE's wValue and wIndex for a divisor and channel. }
procedure FtdiBaudRequest(Divisor: LongWord; Channel: Byte; out Value, Index: Word);
{ SET_DATA's wValue, False for what the chips cannot do (5 or 6 data
  bits, 1.5 stop bits). }
function FtdiDataValue(const Settings: TSerialLineSettings; out Value: Word): Boolean;

type
  TFtdiChip = class(TSerialChip)
  private
    FChip: TFtdiChipType;
    FChannel: Byte;
    FDataValue: Word;
    FBreakOn: Boolean;
    function Index(Value: Word): Word;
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
    procedure Purge(Receive, Transmit: Boolean; Plan: TControlPlan); override;
    function TakeBulkIn(const Data: TBytes; Moved: LongWord; var Payload: TBytes): Boolean; override;
    function FrameOut(const Data: TBytes): TBytes; override;
    function OutPieceBytes: LongWord; override;
    property Chip: TFtdiChipType read FChip;
    property Channel: Byte read FChannel;
  end;

implementation

const
  AnswerLatency = 1;
  SioBaudCodes: array[0..9] of LongWord = (300, 600, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200);
  DivisorFractions: array[0..7] of Byte = (0, 3, 2, 4, 1, 5, 6, 7);

function FtdiChipOfRelease(Release: Word): TFtdiChipType;
begin
  case Release of
    $200: Result := Ftdi232A;
    $400: Result := Ftdi232B;
    $500: Result := Ftdi2232C;
    $600: Result := Ftdi232R;
    $700: Result := Ftdi2232H;
    $800: Result := Ftdi4232H;
    $900: Result := Ftdi232H;
    $1000: Result := FtdiX;
    $2800: Result := Ftdi2233HP;
    $2900: Result := Ftdi4233HP;
    $3000: Result := Ftdi2232HP;
    $3100: Result := Ftdi4232HP;
    $3200: Result := Ftdi233HP;
    $3300: Result := Ftdi232HP;
    $3600: Result := Ftdi4232HA;
  else
    if Release < $200 then
      Result := FtdiSio
    else
      Result := FtdiUnknown;
  end;
end;

function FtdiIsHighSpeedType(Chip: TFtdiChipType): Boolean;
begin
  Result := not (Chip in [FtdiSio, Ftdi232A, Ftdi232B, Ftdi2232C, Ftdi232R, FtdiX, FtdiUnknown]);
end;

function FtdiHasChannels(Chip: TFtdiChipType): Boolean;
begin
  Result := not (Chip in [FtdiSio, Ftdi232A, Ftdi232B, Ftdi232R]);
end;

{ DIV_ROUND_CLOSEST of positive numbers. }
function DivideRounded(Dividend, Divisor: Int64): Int64;
begin
  Result := (Dividend + Divisor div 2) div Divisor;
end;

function FtdiDivisor232am(Baud, Base: LongInt): Word;
var
  Divisor3: LongInt;
  Divisor: Word;
begin
  { The divisor shifted 3 bits to the left. }
  Divisor3 := DivideRounded(Base, 2 * Int64(Baud));
  if (Divisor3 and 7) = 7 then
    Inc(Divisor3); { round x.7/8 up to x+1 }
  Divisor := Word(Divisor3 shr 3);
  Divisor3 := Divisor3 and 7;
  if Divisor3 = 1 then
    Divisor := Divisor or $C000 { +0.125 }
  else if Divisor3 >= 4 then
    Divisor := Divisor or $4000 { +0.5 }
  else if Divisor3 <> 0 then
    Divisor := Divisor or $8000 { +0.25 }
  else if Divisor = 1 then
    Divisor := 0; { the special case for the highest rate }
  Result := Divisor;
end;

function FtdiDivisor232bm(Baud, Base: LongInt): LongWord;
var
  Divisor3: LongInt;
begin
  Divisor3 := DivideRounded(Base, 2 * Int64(Baud));
  Result := LongWord(Divisor3 shr 3) or (LongWord(DivisorFractions[Divisor3 and 7]) shl 14);
  { The special cases of the highest rates. }
  if Result = 1 then
    Result := 0 { 1.0 }
  else if Result = $4001 then
    Result := 1; { 1.5 }
end;

function FtdiDivisor2232h(Baud, Base: LongInt): LongWord;
var
  Divisor3: LongInt;
begin
  { Hi-speed rates sample 10 times a bit, not 16. }
  Divisor3 := DivideRounded(8 * Int64(Base), 10 * Int64(Baud));
  Result := LongWord(Divisor3 shr 3) or (LongWord(DivisorFractions[Divisor3 and 7]) shl 14);
  if Result = 1 then
    Result := 0
  else if Result = $4001 then
    Result := 1;
  { Turns off the divide by 2.5: up to 12 Mbaud, none below 1200. }
  Result := Result or $00020000;
end;

function FtdiDivisorOf(Chip: TFtdiChipType; Baud: LongWord; out Divisor: LongWord): Boolean;
var
  Code: LongInt;
begin
  Divisor := 0;
  Result := Baud > 0;
  if not Result then
    Exit;
  case Chip of
    FtdiSio:
      begin
        Result := False;
        for Code := 0 to High(SioBaudCodes) do
          if SioBaudCodes[Code] = Baud then
          begin
            Divisor := LongWord(Code);
            Result := True;
          end;
      end;
    Ftdi232A:
      begin
        Result := Baud <= 3000000;
        if Result then
          Divisor := FtdiDivisor232am(Baud, 48000000);
      end;
    Ftdi232B, Ftdi2232C, Ftdi232R, FtdiX:
      begin
        Result := Baud <= 3000000;
        if Result then
          Divisor := FtdiDivisor232bm(Baud, 48000000);
      end;
    FtdiUnknown:
      Result := False;
  else
    if (Baud <= 12000000) and (Baud >= 1200) then
      Divisor := FtdiDivisor2232h(Baud, 120000000)
    else if Baud < 1200 then
      Divisor := FtdiDivisor232bm(Baud, 48000000)
    else
      Result := False;
  end;
end;

procedure FtdiBaudRequest(Divisor: LongWord; Channel: Byte; out Value, Index: Word);
begin
  Value := Word(Divisor);
  Index := Word(Divisor shr 16);
  if Channel <> 0 then
    Index := Word((Index shl 8) or Channel);
end;

function FtdiDataValue(const Settings: TSerialLineSettings; out Value: Word): Boolean;
begin
  Value := 0;
  Result := (Settings.DataBits in [7, 8]) and (Settings.StopBits <> SerialStopBitsOneAndHalf);
  if not Result then
    Exit;
  Value := Settings.DataBits;
  case Settings.Parity of
    SerialParityOdd: Value := Value or FtdiDataParityOdd;
    SerialParityEven: Value := Value or FtdiDataParityEven;
    SerialParityMark: Value := Value or FtdiDataParityMark;
    SerialParitySpace: Value := Value or FtdiDataParitySpace;
  end;
  if Settings.StopBits = SerialStopBitsTwo then
    Value := Value or FtdiDataStopTwo;
end;

constructor TFtdiChip.Create(const Description: TAbiGrantUsbDescription);
begin
  inherited Create(Description);
  FChip := FtdiChipOfRelease(Description.Release);
  if FtdiHasChannels(FChip) then
    FChannel := Description.InterfaceNumber + 1
  else
    FChannel := 0;
  FDataValue := 8;
end;

function TFtdiChip.Index(Value: Word): Word;
begin
  Result := Value or FChannel;
end;

function TFtdiChip.SerialKind: LongWord;
begin
  Result := SerialKindUsbFtdi;
end;

function TFtdiChip.ChipName: string;
begin
  Result := 'FTDI ' + FtdiChipNames[FChip];
end;

function TFtdiChip.MaximumBaud: LongWord;
begin
  if FChip = FtdiSio then
    Result := 115200
  else if FtdiIsHighSpeedType(FChip) then
    Result := 12000000
  else
    Result := 3000000;
end;

procedure TFtdiChip.Probe(Plan: TControlPlan);
begin
  if FChip = Ftdi232A then
    { An FT232B without a serial number says 200h: its latency timer
      answers, an FT232A's does not. }
    Plan.Add(ControlIn(VendorInFromDevice, FtdiRequestGetLatency, 0, Index(0), 1), AnswerLatency, True)
  else if FChip <> FtdiSio then
    Plan.Add(Control(VendorOutToDevice, FtdiRequestSetLatency, FtdiDefaultLatency, Index(0)), 0, True);
end;

procedure TFtdiChip.Learn(Answer: LongWord; const Data: TBytes; Failed: Boolean; Plan: TControlPlan);
begin
  if (Answer = AnswerLatency) and not Failed and (Length(Data) >= 1) then
  begin
    FChip := Ftdi232B;
    Plan.Add(Control(VendorOutToDevice, FtdiRequestSetLatency, FtdiDefaultLatency, Index(0)), 0, True);
  end;
end;

procedure TFtdiChip.Open(Plan: TControlPlan);
begin
  Plan.Add(Control(VendorOutToDevice, FtdiRequestReset, FtdiResetSio, Index(0)));
  FBreakOn := False;
end;

procedure TFtdiChip.Close(Plan: TControlPlan);
begin
  Plan.Add(Control(VendorOutToDevice, FtdiRequestModemControl, FtdiSetDtrLow or FtdiSetRtsLow, Index(0)), 0, True);
  Plan.Add(Control(VendorOutToDevice, FtdiRequestSetFlow, 0, Index(FtdiFlowNone)), 0, True);
end;

function TFtdiChip.Configure(const Settings: TSerialLineSettings; Plan: TControlPlan): LongInt;
var
  Divisor: LongWord;
  Value, BaudIndex: Word;
  DataValue: Word;
  Flow: Word;
begin
  if not FtdiDataValue(Settings, DataValue) or not FtdiDivisorOf(FChip, Settings.BaudRate, Divisor) then
    Exit(ErrorUnsupported);
  FDataValue := DataValue;
  if FBreakOn then
    DataValue := DataValue or FtdiDataBreak;
  Plan.Add(Control(VendorOutToDevice, FtdiRequestSetData, DataValue, Index(0)));
  FtdiBaudRequest(Divisor, FChannel, Value, BaudIndex);
  Plan.Add(Control(VendorOutToDevice, FtdiRequestSetBaudRate, Value, BaudIndex));
  if Settings.FlowControl = SerialFlowRtsCts then
    Flow := FtdiFlowRtsCts
  else
    Flow := FtdiFlowNone;
  Plan.Add(Control(VendorOutToDevice, FtdiRequestSetFlow, 0, Index(Flow)));
  Result := ErrorNone;
end;

procedure TFtdiChip.SetModemLines(Dtr, Rts: Boolean; Plan: TControlPlan);
var
  Value: Word;
begin
  Value := FtdiSetDtrLow or FtdiSetRtsLow;
  if Dtr then
    Value := Value or 1;
  if Rts then
    Value := Value or 2;
  Plan.Add(Control(VendorOutToDevice, FtdiRequestModemControl, Value, Index(0)));
end;

function TFtdiChip.SetBreak(Enabled: Boolean; Plan: TControlPlan): LongInt;
var
  Value: Word;
begin
  FBreakOn := Enabled;
  Value := FDataValue;
  if Enabled then
    Value := Value or FtdiDataBreak;
  Plan.Add(Control(VendorOutToDevice, FtdiRequestSetData, Value, Index(0)));
  Result := ErrorNone;
end;

procedure TFtdiChip.Purge(Receive, Transmit: Boolean; Plan: TControlPlan);
begin
  if Receive then
    Plan.Add(Control(VendorOutToDevice, FtdiRequestReset, FtdiResetPurgeReceive, Index(0)));
  if Transmit then
    Plan.Add(Control(VendorOutToDevice, FtdiRequestReset, FtdiResetPurgeTransmit, Index(0)));
end;

function TFtdiChip.TakeBulkIn(const Data: TBytes; Moved: LongWord; var Payload: TBytes): Boolean;
var
  PacketBytes: LongWord;
  Offset, Piece, Start: LongWord;
  Modem, Line: Byte;
  Before: TSerialLineStatus;
begin
  Before := FStatus;
  PacketBytes := FBulkIn.MaximumPacket;
  if PacketBytes < 3 then
    PacketBytes := 64;
  Offset := 0;
  while Offset + 2 <= Moved do
  begin
    Piece := Moved - Offset;
    if Piece > PacketBytes then
      Piece := PacketBytes;
    Modem := Data[Offset];
    Line := Data[Offset + 1];
    FStatus.ModemInputs := Modem and (SerialModemCts or SerialModemDsr or SerialModemRing or SerialModemCarrier);
    FStatus.TransmitterEmpty := (Line and FtdiLineTransmitterEmpty) <> 0;
    if (Line and FtdiLineOverrun) <> 0 then
      FStatus.Errors := FStatus.Errors or SerialErrorOverrun;
    if (Line and FtdiLineParity) <> 0 then
      FStatus.Errors := FStatus.Errors or SerialErrorParity;
    if (Line and FtdiLineFraming) <> 0 then
      FStatus.Errors := FStatus.Errors or SerialErrorFraming;
    if (Line and FtdiLineBreak) <> 0 then
      FStatus.Errors := FStatus.Errors or SerialErrorBreak;
    if Piece > 2 then
    begin
      Start := Length(Payload);
      SetLength(Payload, Start + Piece - 2);
      Move(Data[Offset + 2], Payload[Start], Piece - 2);
    end;
    Inc(Offset, Piece);
  end;
  Result := (FStatus.ModemInputs <> Before.ModemInputs) or (FStatus.Errors <> Before.Errors) or
    (FStatus.TransmitterEmpty <> Before.TransmitterEmpty);
end;

function TFtdiChip.FrameOut(const Data: TBytes): TBytes;
var
  PacketBytes, Offset, Piece, Written: LongInt;
begin
  Result := nil;
  if FChip <> FtdiSio then
    Exit(Data);
  { The SIO: each packet's first byte is its length (shifted 2) | 1. }
  PacketBytes := FBulkOut.MaximumPacket;
  if PacketBytes < 2 then
    PacketBytes := 64;
  SetLength(Result, Length(Data) + (Length(Data) + PacketBytes - 2) div (PacketBytes - 1));
  Offset := 0;
  Written := 0;
  while Offset < Length(Data) do
  begin
    Piece := Length(Data) - Offset;
    if Piece > PacketBytes - 1 then
      Piece := PacketBytes - 1;
    Result[Written] := Byte((Piece shl 2) or 1);
    Move(Data[Offset], Result[Written + 1], Piece);
    Inc(Written, Piece + 1);
    Inc(Offset, Piece);
  end;
  SetLength(Result, Written);
end;

function TFtdiChip.OutPieceBytes: LongWord;
begin
  if FChip = FtdiSio then
    Result := (UsbMaximumTransfer div 64) * 63
  else
    Result := UsbMaximumTransfer;
end;

end.
