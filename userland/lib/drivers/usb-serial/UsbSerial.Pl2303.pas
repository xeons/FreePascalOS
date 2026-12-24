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
  Prolific's PL2303 USB serial chips: the legacy H, HX, TA, TB, HXD and
  the G family (HXN: GC, GB, GT, GL, GE, GS). Linux's
  drivers/usb/serial/pl2303.c was read for how (its type detection, the
  start sequence, the rate's encodings and the registers; GPL-2.0-only,
  so nothing of it is translated).

  - The type: from the device descriptor (read first: bDeviceClass,
    bMaxPacketSize0, bcdUSB) and bcdDevice. Class 02h or a control
    packet other than 64 bytes is the legacy H; USB 1.1 is an HX
    (bcdDevice 400h: HXD); USB 2.0 is a G chip (HXN) except bcdDevice
    300h and 500h answering the HX status read (vendor read 8080h):
    the TA and TB.
  - Vendor requests to the device: read (C0h, request 01h; G chips
    81h), wValue the register, one byte; write (40h, request 01h; G
    chips 80h), wValue the register, wIndex the value. Chips before the
    G family get the start sequence Prolific's driver sends (reads of
    8484h and 8383h around writes of 0404h, then registers 0 to 2;
    register 2 is 24h on the H, 44h on the others).
  - The line: CDC's SET_LINE_CODING (21h, request 20h, 7 bytes) with
    the rate in dwDTERate. A rate in Prolific's list goes as itself
    (the G chips take any rate so); another as a divisor with bit 31
    set: 12 MHz x 32 / (mantissa x 4^exponent), a 9 bit mantissa and 3
    bit exponent, or, on the TA and TB, / (mantissa x 2^exponent), 11
    and 4 bits (the exponent's low bit in byte 2). The highest rate is
    the type's: 1228800 on the H, 6 M on the HX and TA, 12 M on the
    others.
  - Flow control: register 0's high nibble (RTS/CTS 40h on the H, 60h
    on the others), read, changed and written; on the G chips register
    0Ah's bits 2-4 (18h RTS/CTS, 1Ch none).
  - Modem outputs: SET_CONTROL_LINE_STATE (21h, request 22h: DTR 1, RTS
    2); break: request 23h (FFFFh on, 0 off).
  - The interrupt endpoint's status, byte 8: DCD 1, DSR 2, break 4, RI
    8, framing 10h, parity 20h, overrun 40h, CTS 80h.
  - Opening: the data pipes reset (registers 8 and 9 written; on the G
    chips register 7 with both reset bits); the H instead has its bulk
    endpoints' halts cleared.
}
unit UsbSerial.Pl2303;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Driver.UsbBus,
  UsbSerial.Chip;

type
  TPl2303Type = (Pl2303Unknown, Pl2303H, Pl2303Hx, Pl2303Ta, Pl2303Tb, Pl2303Hxd, Pl2303Hxn);

const
  Pl2303VendorRequest = $01;
  Pl2303VendorReadG = $81;
  Pl2303VendorWriteG = $80;
  Pl2303SetLineCoding = $20;
  Pl2303SetControlLines = $22;
  Pl2303Break = $23;
  Pl2303ReadHxStatus = $8080;

  Pl2303FlowRegister = 0;
  Pl2303FlowMask = $F0;
  Pl2303FlowRtsCtsLegacy = $40;
  Pl2303FlowRtsCts = $60;
  Pl2303GFlowRegister = $0A;
  Pl2303GFlowMask = $1C;
  Pl2303GFlowNone = $1C;
  Pl2303GFlowRtsCts = $18;
  Pl2303GResetRegister = $07;
  Pl2303GResetPipes = $03;

  Pl2303Dtr = $01;
  Pl2303Rts = $02;

  Pl2303StatusIndex = 8;
  Pl2303StatusDcd = $01;
  Pl2303StatusDsr = $02;
  Pl2303StatusBreak = $04;
  Pl2303StatusRing = $08;
  Pl2303StatusFraming = $10;
  Pl2303StatusParity = $20;
  Pl2303StatusOverrun = $40;
  Pl2303StatusCts = $80;

{ The type from the device descriptor's fields; HxStatusAnswered: the
  vendor read of 8080h succeeded (only asked for bcdDevice 300h and
  500h at USB 2.0). Pl2303Unknown for a bcdDevice no chip has. }
function Pl2303TypeOf(DeviceClass, ControlPacket: Byte; UsbVersion, Release: Word;
  HxStatusAnswered: Boolean): TPl2303Type;
{ Prolific's products that are a PL2303 (the vendor's other vendor
  interfaces are not serial ports). }
function Pl2303IsKnownProduct(Product: Word): Boolean;
{ Whether the type needs the HX status read to be told apart. }
function Pl2303NeedsStatusRead(UsbVersion, Release: Word): Boolean;
function Pl2303MaximumBaud(Kind: TPl2303Type): LongWord;
function Pl2303TypeName(Kind: TPl2303Type): string;
{ The 4 bytes of dwDTERate for Baud and the rate the chip then runs
  at. }
function Pl2303EncodeBaud(Kind: TPl2303Type; Baud: LongWord; out Encoded: LongWord): LongWord;
{ The 7 bytes of SET_LINE_CODING; False for what the chip lacks. }
function Pl2303LineCoding(Kind: TPl2303Type; const Settings: TSerialLineSettings; out Coding: TBytes;
  out ActualBaud: LongWord): Boolean;

type
  TPl2303Chip = class(TSerialChip)
  private
    FKind: TPl2303Type;
    FDeviceClass: Byte;
    FControlPacket: Byte;
    FUsbVersion: Word;
    FModem: Byte;
    FFlowControl: Byte;
    FActualBaud: LongWord;
    function VendorRead(Register: Word): TUsbTransfer;
    function VendorWrite(Register, Value: Word): TUsbTransfer;
    procedure AddStart(Plan: TControlPlan);
    procedure AddFlowControl(Plan: TControlPlan);
    function IsFlowWrite(const Transfer: TUsbTransfer): Boolean;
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
    function TakeInterrupt(const Data: TBytes; Moved: LongWord): Boolean; override;
    property Kind: TPl2303Type read FKind;
    property ActualBaud: LongWord read FActualBaud;
  end;

implementation

const
  AnswerDeviceDescriptor = 1;
  AnswerHxStatus = 2;
  AnswerFlowRegister = 3;
  AnswerIgnored = 4;
  DescriptorTypeDevice = 1;
  StandardInFromDevice = $80;
  RequestGetDescriptor = 6;
  { 12 MHz x 32. }
  DivisorBaseline = 384000000;
  SupportedRates: array[0..24] of LongWord = (75, 150, 300, 600, 1200, 1800, 2400, 3600, 4800, 7200, 9600, 14400,
    19200, 28800, 38400, 57600, 115200, 230400, 460800, 614400, 921600, 1228800, 2457600, 3000000, 6000000);

function Pl2303IsKnownProduct(Product: Word): Boolean;
begin
  case Product of
    { PL2303 and TB, the G chips (GC, GB, GT, GL, GE, GS), and the ids
      of Prolific's own adapters and cables Linux lists. }
    $2303, $2304, $23A3, $23B3, $23C3, $23D3, $23E3, $23F3, $04BB, $1234, $AAA0, $AAA2, $AAA8, $0611, $0612,
    $0609, $331A, $0307, $E1F1:
      Result := True;
  else
    Result := False;
  end;
end;

function Pl2303NeedsStatusRead(UsbVersion, Release: Word): Boolean;
begin
  Result := (UsbVersion = $200) and ((Release = $300) or (Release = $500));
end;

function Pl2303TypeOf(DeviceClass, ControlPacket: Byte; UsbVersion, Release: Word;
  HxStatusAnswered: Boolean): TPl2303Type;
begin
  if (DeviceClass = $02) or (ControlPacket <> $40) then
    Exit(Pl2303H);
  Result := Pl2303Unknown;
  case UsbVersion of
    $101, $110:
      if Release = $400 then
        Result := Pl2303Hxd
      else
        Result := Pl2303Hx;
    $200:
      case Release of
        $100, $105, $305, $400, $405, $505, $605, $705, $905:
          Result := Pl2303Hxn;
        $300:
          if HxStatusAnswered then
            Result := Pl2303Ta
          else
            Result := Pl2303Hxn;
        $500:
          if HxStatusAnswered then
            Result := Pl2303Tb
          else
            Result := Pl2303Hxn;
      end;
  end;
end;

function Pl2303MaximumBaud(Kind: TPl2303Type): LongWord;
begin
  case Kind of
    Pl2303H: Result := 1228800;
    Pl2303Hx, Pl2303Ta: Result := 6000000;
  else
    Result := 12000000;
  end;
end;

function Pl2303TypeName(Kind: TPl2303Type): string;
begin
  case Kind of
    Pl2303H: Result := 'H';
    Pl2303Hx: Result := 'HX';
    Pl2303Ta: Result := 'TA';
    Pl2303Tb: Result := 'TB';
    Pl2303Hxd: Result := 'HXD';
    Pl2303Hxn: Result := 'G';
  else
    Result := '?';
  end;
end;

{ The nearest rate of Prolific's list (the higher of two as near). }
function NearestSupported(Baud: LongWord): LongWord;
var
  Index: Integer;
begin
  Index := 0;
  while (Index <= High(SupportedRates)) and (SupportedRates[Index] <= Baud) do
    Inc(Index);
  if Index > High(SupportedRates) then
    Result := SupportedRates[High(SupportedRates)]
  else if (Index > 0) and (SupportedRates[Index] - Baud > Baud - SupportedRates[Index - 1]) then
    Result := SupportedRates[Index - 1]
  else
    Result := SupportedRates[Index];
end;

{ 12 MHz x 32 / (mantissa x 4^exponent): a 9 bit mantissa, 3 bit
  exponent. }
function EncodeDivisor(Baud: LongWord; out Encoded: LongWord): LongWord;
var
  Mantissa, Exponent: LongWord;
begin
  Mantissa := DivisorBaseline div Baud;
  if Mantissa = 0 then
    Mantissa := 1;
  Exponent := 0;
  while Mantissa >= 512 do
    if Exponent < 7 then
    begin
      Mantissa := Mantissa shr 2;
      Inc(Exponent);
    end
    else
    begin
      Mantissa := 511;
      Break;
    end;
  Encoded := $80000000 or ((Exponent shl 1 or Mantissa shr 8) shl 8) or (Mantissa and $FF);
  Result := (DivisorBaseline div Mantissa) shr (Exponent shl 1);
end;

{ The TA and TB: / (mantissa x 2^exponent), an 11 bit mantissa and a 4
  bit exponent whose low bit is byte 2's. }
function EncodeDivisorAlternate(Baud: LongWord; out Encoded: LongWord): LongWord;
var
  Mantissa, Exponent: LongWord;
begin
  Mantissa := DivisorBaseline div Baud;
  if Mantissa = 0 then
    Mantissa := 1;
  Exponent := 0;
  while Mantissa >= 2048 do
    if Exponent < 15 then
    begin
      Mantissa := Mantissa shr 1;
      Inc(Exponent);
    end
    else
    begin
      Mantissa := 2047;
      Break;
    end;
  Encoded := $80000000 or ((Exponent and 1) shl 16) or ((((Exponent and not LongWord(1)) shl 4) or (Mantissa shr 8)) shl 8) or
    (Mantissa and $FF);
  Result := (DivisorBaseline div Mantissa) shr Exponent;
end;

function Pl2303EncodeBaud(Kind: TPl2303Type; Baud: LongWord; out Encoded: LongWord): LongWord;
var
  Supported: LongWord;
begin
  if Baud > Pl2303MaximumBaud(Kind) then
    Baud := Pl2303MaximumBaud(Kind);
  if Kind = Pl2303Hxn then
    Supported := Baud
  else
    Supported := NearestSupported(Baud);
  if Baud = Supported then
  begin
    Encoded := Baud;
    Result := Baud;
  end
  else if Kind in [Pl2303Ta, Pl2303Tb] then
    Result := EncodeDivisorAlternate(Baud, Encoded)
  else
    Result := EncodeDivisor(Baud, Encoded);
end;

function Pl2303LineCoding(Kind: TPl2303Type; const Settings: TSerialLineSettings; out Coding: TBytes;
  out ActualBaud: LongWord): Boolean;
var
  Encoded: LongWord;
begin
  Coding := nil;
  ActualBaud := 0;
  if (Settings.BaudRate = 0) or not (Settings.DataBits in [5..8]) or (Settings.Parity > SerialParitySpace) then
    Exit(False);
  { One and a half stop bits only with 5 data bits, as a UART has. }
  if (Settings.StopBits = SerialStopBitsOneAndHalf) and (Settings.DataBits <> 5) then
    Exit(False);
  ActualBaud := Pl2303EncodeBaud(Kind, Settings.BaudRate, Encoded);
  SetLength(Coding, 7);
  Coding[0] := Byte(Encoded);
  Coding[1] := Byte(Encoded shr 8);
  Coding[2] := Byte(Encoded shr 16);
  Coding[3] := Byte(Encoded shr 24);
  { bCharFormat: 0 one, 1 one and a half, 2 two (the same numbers). }
  Coding[4] := Settings.StopBits;
  { bParityType: none, odd, even, mark, space (SerialParity*'s order). }
  Coding[5] := Settings.Parity;
  Coding[6] := Settings.DataBits;
  Result := True;
end;

constructor TPl2303Chip.Create(const Description: TAbiGrantUsbDescription);
begin
  inherited Create(Description);
  FKind := Pl2303Unknown;
  FDeviceClass := Description.DeviceClass;
  FActualBaud := 9600;
end;

function TPl2303Chip.SerialKind: LongWord;
begin
  Result := SerialKindUsbPl2303;
end;

function TPl2303Chip.ChipName: string;
begin
  Result := 'Prolific PL2303 ' + Pl2303TypeName(FKind);
end;

function TPl2303Chip.MaximumBaud: LongWord;
begin
  Result := Pl2303MaximumBaud(FKind);
end;

function TPl2303Chip.VendorRead(Register: Word): TUsbTransfer;
begin
  if FKind = Pl2303Hxn then
    Result := ControlIn(VendorInFromDevice, Pl2303VendorReadG, Register, 0, 1)
  else
    Result := ControlIn(VendorInFromDevice, Pl2303VendorRequest, Register, 0, 1);
end;

function TPl2303Chip.VendorWrite(Register, Value: Word): TUsbTransfer;
begin
  if FKind = Pl2303Hxn then
    Result := Control(VendorOutToDevice, Pl2303VendorWriteG, Register, Value)
  else
    Result := Control(VendorOutToDevice, Pl2303VendorRequest, Register, Value);
end;

procedure TPl2303Chip.Probe(Plan: TControlPlan);
begin
  Plan.Add(ControlIn(StandardInFromDevice, RequestGetDescriptor, DescriptorTypeDevice shl 8, 0, 18),
    AnswerDeviceDescriptor);
end;

{ Prolific's start sequence (the chips before the G family). }
procedure TPl2303Chip.AddStart(Plan: TControlPlan);
begin
  if FKind = Pl2303Hxn then
    Exit;
  Plan.Add(VendorRead($8484), AnswerIgnored, True);
  Plan.Add(VendorWrite($0404, 0), 0, True);
  Plan.Add(VendorRead($8484), AnswerIgnored, True);
  Plan.Add(VendorRead($8383), AnswerIgnored, True);
  Plan.Add(VendorRead($8484), AnswerIgnored, True);
  Plan.Add(VendorWrite($0404, 1), 0, True);
  Plan.Add(VendorRead($8484), AnswerIgnored, True);
  Plan.Add(VendorRead($8383), AnswerIgnored, True);
  Plan.Add(VendorWrite(0, 1));
  Plan.Add(VendorWrite(1, 0));
  if FKind = Pl2303H then
    Plan.Add(VendorWrite(2, $24))
  else
    Plan.Add(VendorWrite(2, $44));
end;

{ A vendor write of the flow control register (Configure's last step). }
function TPl2303Chip.IsFlowWrite(const Transfer: TUsbTransfer): Boolean;
var
  Register: Word;
begin
  if FKind = Pl2303Hxn then
    Register := Pl2303GFlowRegister
  else
    Register := Pl2303FlowRegister;
  Result := (Transfer.Operation = DriverUsbControl) and (Byte(Transfer.Setup) = VendorOutToDevice) and
    (Word(Transfer.Setup shr 16) = Register);
end;

function ClearHalt(Endpoint: Byte): TUsbTransfer;
begin
  Result := Default(TUsbTransfer);
  Result.Operation := DriverUsbClearHalt;
  Result.Endpoint := Endpoint;
end;

procedure TPl2303Chip.Learn(Answer: LongWord; const Data: TBytes; Failed: Boolean; Plan: TControlPlan);
var
  Index: LongInt;
  Value: Byte;
begin
  case Answer of
    AnswerDeviceDescriptor:
      begin
        if Length(Data) >= 8 then
        begin
          FUsbVersion := Data[2] or (Word(Data[3]) shl 8);
          FDeviceClass := Data[4];
          FControlPacket := Data[7];
        end;
        if Pl2303NeedsStatusRead(FUsbVersion, FDescription.Release) and (FDeviceClass <> $02) and
           (FControlPacket = $40) then
          Plan.Add(ControlIn(VendorInFromDevice, Pl2303VendorRequest, Pl2303ReadHxStatus, 0, 1), AnswerHxStatus, True)
        else
        begin
          FKind := Pl2303TypeOf(FDeviceClass, FControlPacket, FUsbVersion, FDescription.Release, False);
          AddStart(Plan);
        end;
      end;
    AnswerHxStatus:
      begin
        FKind := Pl2303TypeOf(FDeviceClass, FControlPacket, FUsbVersion, FDescription.Release, not Failed);
        AddStart(Plan);
      end;
    AnswerFlowRegister:
      if not Failed and (Length(Data) >= 1) then
        for Index := 0 to Plan.Count - 1 do
          if IsFlowWrite(Plan.Steps[Index].Transfer) then
          begin
            { The write after the read: the register's other bits kept. }
            if FKind = Pl2303Hxn then
              Value := (Data[0] and not Pl2303GFlowMask) or (FFlowControl and Pl2303GFlowMask)
            else
              Value := (Data[0] and not Pl2303FlowMask) or (FFlowControl and Pl2303FlowMask);
            Plan.Steps[Index].Transfer := VendorWrite(Word(Plan.Steps[Index].Transfer.Setup shr 16), Value);
            Break;
          end;
  end;
end;

procedure TPl2303Chip.Open(Plan: TControlPlan);
begin
  if FKind = Pl2303Hxn then
    Plan.Add(VendorWrite(Pl2303GResetRegister, Pl2303GResetPipes), 0, True)
  else if FKind = Pl2303H then
  begin
    Plan.Add(ClearHalt(FBulkOut.Address), 0, True);
    Plan.Add(ClearHalt(FBulkIn.Address), 0, True);
  end
  else
  begin
    Plan.Add(VendorWrite(8, 0), 0, True);
    Plan.Add(VendorWrite(9, 0), 0, True);
  end;
end;

procedure TPl2303Chip.Close(Plan: TControlPlan);
begin
  FModem := 0;
  Plan.Add(Control(ClassOutToInterface, Pl2303SetControlLines, FModem, FInterfaceNumber), 0, True);
end;

procedure TPl2303Chip.AddFlowControl(Plan: TControlPlan);
begin
  if FKind = Pl2303Hxn then
  begin
    Plan.Add(VendorRead(Pl2303GFlowRegister), AnswerFlowRegister);
    Plan.Add(VendorWrite(Pl2303GFlowRegister, FFlowControl));
  end
  else
  begin
    { Read at the register's number with bit 7 set. }
    Plan.Add(VendorRead(Pl2303FlowRegister or $80), AnswerFlowRegister);
    Plan.Add(VendorWrite(Pl2303FlowRegister, FFlowControl));
  end;
end;

function TPl2303Chip.Configure(const Settings: TSerialLineSettings; Plan: TControlPlan): LongInt;
var
  Coding: TBytes;
  Actual: LongWord;
begin
  if not Pl2303LineCoding(FKind, Settings, Coding, Actual) then
    Exit(ErrorUnsupported);
  FActualBaud := Actual;
  Plan.Add(ControlOut(ClassOutToInterface, Pl2303SetLineCoding, 0, FInterfaceNumber, Coding));
  if Settings.FlowControl = SerialFlowRtsCts then
  begin
    if FKind = Pl2303Hxn then
      FFlowControl := Pl2303GFlowRtsCts
    else if FKind = Pl2303H then
      FFlowControl := Pl2303FlowRtsCtsLegacy
    else
      FFlowControl := Pl2303FlowRtsCts;
  end
  else if FKind = Pl2303Hxn then
    FFlowControl := Pl2303GFlowNone
  else
    FFlowControl := 0;
  AddFlowControl(Plan);
  Result := ErrorNone;
end;

procedure TPl2303Chip.SetModemLines(Dtr, Rts: Boolean; Plan: TControlPlan);
begin
  FModem := 0;
  if Dtr then
    FModem := FModem or Pl2303Dtr;
  if Rts then
    FModem := FModem or Pl2303Rts;
  Plan.Add(Control(ClassOutToInterface, Pl2303SetControlLines, FModem, FInterfaceNumber));
end;

function TPl2303Chip.SetBreak(Enabled: Boolean; Plan: TControlPlan): LongInt;
begin
  if Enabled then
    Plan.Add(Control(ClassOutToInterface, Pl2303Break, $FFFF, FInterfaceNumber))
  else
    Plan.Add(Control(ClassOutToInterface, Pl2303Break, 0, FInterfaceNumber));
  Result := ErrorNone;
end;

procedure TPl2303Chip.Purge(Receive, Transmit: Boolean; Plan: TControlPlan);
begin
  { The chip resets its data pipes as a whole. }
  if Receive or Transmit then
    Open(Plan);
end;

function TPl2303Chip.TakeInterrupt(const Data: TBytes; Moved: LongWord): Boolean;
var
  Bits: Byte;
  Inputs: LongWord;
  Errors: LongWord;
begin
  Result := False;
  if Moved <= Pl2303StatusIndex then
    Exit;
  Bits := Data[Pl2303StatusIndex];
  Inputs := 0;
  if (Bits and Pl2303StatusCts) <> 0 then
    Inputs := Inputs or SerialModemCts;
  if (Bits and Pl2303StatusDsr) <> 0 then
    Inputs := Inputs or SerialModemDsr;
  if (Bits and Pl2303StatusRing) <> 0 then
    Inputs := Inputs or SerialModemRing;
  if (Bits and Pl2303StatusDcd) <> 0 then
    Inputs := Inputs or SerialModemCarrier;
  Errors := 0;
  if (Bits and Pl2303StatusBreak) <> 0 then
    Errors := Errors or SerialErrorBreak;
  if (Bits and Pl2303StatusFraming) <> 0 then
    Errors := Errors or SerialErrorFraming;
  if (Bits and Pl2303StatusParity) <> 0 then
    Errors := Errors or SerialErrorParity;
  if (Bits and Pl2303StatusOverrun) <> 0 then
    Errors := Errors or SerialErrorOverrun;
  Result := (Inputs <> FStatus.ModemInputs) or (Errors <> 0);
  FStatus.ModemInputs := Inputs;
  FStatus.Errors := FStatus.Errors or Errors;
end;

end.
