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
  The 16550 family (8250, 16450, 16550A, the DesignWare APB UART) for
  the serial port driver: at I/O ports on a PC, or memory mapped with
  registers spaced and sized as the device tree says.

  - A 16550A has 16-byte FIFOs (IIR bits 6-7 read 11b once they are
    turned on); the older ones hold one byte each way.
  - The receive FIFO interrupts at 8 bytes, and after four characters'
    time of quiet with fewer.
  - OUT2 gates the UART's interrupt line on a PC; it is set only when
    the port's interrupt is connected, so a polled port never drives an
    ISA line someone else uses.
  - The DesignWare UART refuses line control writes while busy and says
    so with a "busy detect" interrupt (IIR 7h), cleared by reading its
    UART status register (index 31).
  - RTS/CTS flow control is the driver's (the 16550A has none of its
    own): CTS is read before each refill of the transmitter.
}
unit Drivers.Uart16550;

{$mode objfpc}

interface

uses
  SerialLineSettings,
  Drivers.SerialHardware;

function Detect16550(var Hardware: TSerialHardware): Boolean;
procedure Reset16550(var Hardware: TSerialHardware);
function Apply16550Settings(var Hardware: TSerialHardware; constref Settings: TSerialLineSettings): LongInt;
function Receive16550Byte(var Hardware: TSerialHardware; out Value: Byte; out Errors: LongWord): Boolean;
function Transmit16550Room(var Hardware: TSerialHardware): LongWord;
procedure Transmit16550Byte(var Hardware: TSerialHardware; Value: Byte);
function Transmitter16550IsIdle(var Hardware: TSerialHardware): Boolean;
procedure Enable16550Interrupts(var Hardware: TSerialHardware; Enabled: Boolean);
procedure Enable16550TransmitInterrupt(var Hardware: TSerialHardware; Enabled: Boolean);
function Interrupt16550IsPending(var Hardware: TSerialHardware): Boolean;
procedure Retrigger16550Interrupt(var Hardware: TSerialHardware);
function Read16550ModemInputs(var Hardware: TSerialHardware): LongWord;
function Read16550ModemOutputs(constref Hardware: TSerialHardware): LongWord;
procedure Set16550ModemOutputs(var Hardware: TSerialHardware; Dtr, Rts: Boolean);
procedure Set16550Break(var Hardware: TSerialHardware; Enabled: Boolean);
procedure Set16550Loopback(var Hardware: TSerialHardware; Enabled: Boolean);
procedure Clear16550Fifos(var Hardware: TSerialHardware; Receive, Transmit: Boolean);

implementation

uses
  Abi.SystemCalls,
  Hal.PortIo,
  Drivers.UartFormats;

const
  { Register indices. }
  RegisterData = 0;
  RegisterInterruptEnable = 1;
  { Read: interrupt identification; write: FIFO control. }
  RegisterInterruptIdentification = 2;
  RegisterFifoControl = 2;
  RegisterLineControl = 3;
  RegisterModemControl = 4;
  RegisterLineStatus = 5;
  RegisterModemStatus = 6;
  RegisterScratch = 7;
  RegisterDivisorLow = 0;
  RegisterDivisorHigh = 1;
  { DesignWare: the UART status register. }
  RegisterDesignWareStatus = 31;

  InterruptReceiveData = $01;
  InterruptTransmitEmpty = $02;
  InterruptLineStatus = $04;
  InterruptModemStatus = $08;

  IdentificationNonePending = $01;
  IdentificationCauseMask = $0F;
  IdentificationBusyDetect = $07;
  IdentificationFifoBits = $C0;

  FifoEnable = $01;
  FifoClearReceive = $02;
  FifoClearTransmit = $04;
  FifoTrigger8Bytes = $80;

  ModemDtr = $01;
  ModemRts = $02;
  ModemOut2 = $08;
  ModemLoopback = $10;

  LineDataReady = $01;
  LineOverrun = $02;
  LineParityError = $04;
  LineFramingError = $08;
  LineBreak = $10;
  LineTransmitHoldingEmpty = $20;
  LineTransmitterEmpty = $40;

  StatusCts = $10;
  StatusDsr = $20;
  StatusRing = $40;
  StatusCarrier = $80;

  ScratchTestValue = $5A;
  ScratchSecondTestValue = $A5;
  FifoDepth16550A = 16;

function ReadRegister(constref Hardware: TSerialHardware; Index: LongWord): Byte;
var
  Address: PByte;
begin
  if Hardware.IsPortIo then
    Exit(ReadPortByte(Hardware.PortBase + Index));
  Address := Hardware.Registers + (Index shl Hardware.RegisterShift);
  if Hardware.RegisterWidth = 4 then
    Result := Byte(PLongWord(Address)^)
  else
    Result := Address^;
end;

procedure WriteRegister(constref Hardware: TSerialHardware; Index: LongWord; Value: Byte);
var
  Address: PByte;
begin
  if Hardware.IsPortIo then
  begin
    WritePortByte(Hardware.PortBase + Index, Value);
    Exit;
  end;
  Address := Hardware.Registers + (Index shl Hardware.RegisterShift);
  if Hardware.RegisterWidth = 4 then
    PLongWord(Address)^ := Value
  else
    Address^ := Value;
end;

procedure WriteModemControl(var Hardware: TSerialHardware);
var
  Value: LongWord;
begin
  Value := Hardware.ModemControl;
  if Hardware.InterruptsAllowed then
    Value := Value or ModemOut2
  else
    Value := Value and not LongWord(ModemOut2);
  WriteRegister(Hardware, RegisterModemControl, Byte(Value));
end;

function Detect16550(var Hardware: TSerialHardware): Boolean;
begin
  { A UART keeps what is written to its scratch register; an empty
    port reads all ones. }
  WriteRegister(Hardware, RegisterScratch, ScratchTestValue);
  if ReadRegister(Hardware, RegisterScratch) <> ScratchTestValue then
    Exit(False);
  WriteRegister(Hardware, RegisterScratch, ScratchSecondTestValue);
  if ReadRegister(Hardware, RegisterScratch) <> ScratchSecondTestValue then
    Exit(False);
  WriteRegister(Hardware, RegisterInterruptEnable, 0);
  Hardware.InterruptEnable := 0;
  WriteRegister(Hardware, RegisterFifoControl, FifoEnable or FifoClearReceive or FifoClearTransmit);
  if (ReadRegister(Hardware, RegisterInterruptIdentification) and IdentificationFifoBits) = IdentificationFifoBits then
  begin
    Hardware.TransmitFifoDepth := FifoDepth16550A;
    if Hardware.ReportedKind <> SerialKindDesignWare then
      Hardware.ReportedKind := SerialKind16550;
  end
  else
  begin
    Hardware.TransmitFifoDepth := 1;
    Hardware.ReportedKind := SerialKind8250;
  end;
  Hardware.LineControl := ReadRegister(Hardware, RegisterLineControl) and not LongWord(Uart16550DivisorLatch);
  Result := True;
end;

procedure Clear16550Fifos(var Hardware: TSerialHardware; Receive, Transmit: Boolean);
var
  Value: Byte;
begin
  Value := FifoEnable or FifoTrigger8Bytes;
  if Receive then
    Value := Value or FifoClearReceive;
  if Transmit then
    Value := Value or FifoClearTransmit;
  if Hardware.TransmitFifoDepth > 1 then
    WriteRegister(Hardware, RegisterFifoControl, Value);
end;

{ A DesignWare UART that interrupted for "busy detect" is calmed by
  reading its status register. }
procedure ClearBusyDetect(var Hardware: TSerialHardware);
begin
  if Hardware.ReportedKind = SerialKindDesignWare then
    ReadRegister(Hardware, RegisterDesignWareStatus);
end;

procedure Reset16550(var Hardware: TSerialHardware);
begin
  Hardware.InterruptEnable := 0;
  WriteRegister(Hardware, RegisterInterruptEnable, 0);
  Hardware.ModemControl := 0;
  WriteModemControl(Hardware);
  Hardware.LineControl := Hardware.LineControl and not LongWord(Uart16550Break);
  WriteRegister(Hardware, RegisterLineControl, Byte(Hardware.LineControl));
  Clear16550Fifos(Hardware, True, True);
  { Whatever was pending goes: line status, data, modem status. }
  ReadRegister(Hardware, RegisterLineStatus);
  ReadRegister(Hardware, RegisterData);
  ReadRegister(Hardware, RegisterModemStatus);
  ClearBusyDetect(Hardware);
end;

function Apply16550Settings(var Hardware: TSerialHardware; constref Settings: TSerialLineSettings): LongInt;
var
  LineControl: Byte;
  Divisor: Word;
  ActualBaudRate: LongWord;
  ChangeSpeed: Boolean;
begin
  if not Encode16550LineControl(Settings, LineControl) then
    Exit(ErrorUnsupported);
  ChangeSpeed := Hardware.Clock <> 0;
  if ChangeSpeed and not Compute16550Divisor(Hardware.Clock, Settings.BaudRate, Divisor, ActualBaudRate) then
    Exit(ErrorUnsupported);
  { Keep the break bit as it is. }
  LineControl := LineControl or Byte(Hardware.LineControl and Uart16550Break);
  ClearBusyDetect(Hardware);
  if ChangeSpeed then
  begin
    WriteRegister(Hardware, RegisterLineControl, LineControl or Uart16550DivisorLatch);
    WriteRegister(Hardware, RegisterDivisorLow, Byte(Divisor and $FF));
    WriteRegister(Hardware, RegisterDivisorHigh, Byte(Divisor shr 8));
  end;
  WriteRegister(Hardware, RegisterLineControl, LineControl);
  Hardware.LineControl := LineControl;
  Result := ErrorNone;
end;

function Receive16550Byte(var Hardware: TSerialHardware; out Value: Byte; out Errors: LongWord): Boolean;
var
  Status: Byte;
begin
  Value := 0;
  Errors := 0;
  Status := ReadRegister(Hardware, RegisterLineStatus);
  if (Status and LineOverrun) <> 0 then
    Errors := Errors or SerialErrorOverrun;
  if (Status and LineDataReady) = 0 then
    Exit(False);
  if (Status and LineParityError) <> 0 then
    Errors := Errors or SerialErrorParity;
  if (Status and LineFramingError) <> 0 then
    Errors := Errors or SerialErrorFraming;
  if (Status and LineBreak) <> 0 then
    Errors := Errors or SerialErrorBreak;
  Value := ReadRegister(Hardware, RegisterData);
  Result := True;
end;

function Transmit16550Room(var Hardware: TSerialHardware): LongWord;
begin
  if (ReadRegister(Hardware, RegisterLineStatus) and LineTransmitHoldingEmpty) <> 0 then
    Result := Hardware.TransmitFifoDepth
  else
    Result := 0;
end;

procedure Transmit16550Byte(var Hardware: TSerialHardware; Value: Byte);
begin
  WriteRegister(Hardware, RegisterData, Value);
end;

function Transmitter16550IsIdle(var Hardware: TSerialHardware): Boolean;
begin
  Result := (ReadRegister(Hardware, RegisterLineStatus) and LineTransmitterEmpty) <> 0;
end;

procedure WriteInterruptEnable(var Hardware: TSerialHardware);
begin
  if Hardware.InterruptsAllowed then
    WriteRegister(Hardware, RegisterInterruptEnable, Byte(Hardware.InterruptEnable))
  else
    WriteRegister(Hardware, RegisterInterruptEnable, 0);
end;

procedure Enable16550Interrupts(var Hardware: TSerialHardware; Enabled: Boolean);
const
  Receiving = InterruptReceiveData or InterruptLineStatus or InterruptModemStatus;
begin
  if Enabled then
    Hardware.InterruptEnable := Hardware.InterruptEnable or Receiving
  else
    Hardware.InterruptEnable := 0;
  WriteInterruptEnable(Hardware);
  WriteModemControl(Hardware);
end;

procedure Enable16550TransmitInterrupt(var Hardware: TSerialHardware; Enabled: Boolean);
var
  Wanted: LongWord;
begin
  if Enabled then
    Wanted := Hardware.InterruptEnable or InterruptTransmitEmpty
  else
    Wanted := Hardware.InterruptEnable and not LongWord(InterruptTransmitEmpty);
  if Wanted = Hardware.InterruptEnable then
    Exit;
  Hardware.InterruptEnable := Wanted;
  { Turning it on while the transmitter is empty raises it at once. }
  WriteInterruptEnable(Hardware);
end;

function Interrupt16550IsPending(var Hardware: TSerialHardware): Boolean;
var
  Identification: Byte;
begin
  Identification := ReadRegister(Hardware, RegisterInterruptIdentification);
  if (Identification and IdentificationCauseMask) = IdentificationBusyDetect then
  begin
    ClearBusyDetect(Hardware);
    Exit(True);
  end;
  Result := (Identification and IdentificationNonePending) = 0;
end;

procedure Retrigger16550Interrupt(var Hardware: TSerialHardware);
begin
  { The UART drops its interrupt output while none is enabled and raises
    it again for what is still pending. }
  WriteRegister(Hardware, RegisterInterruptEnable, 0);
  WriteInterruptEnable(Hardware);
end;

function Read16550ModemInputs(var Hardware: TSerialHardware): LongWord;
var
  Status: Byte;
begin
  Status := ReadRegister(Hardware, RegisterModemStatus);
  Result := 0;
  if (Status and StatusCts) <> 0 then
    Result := Result or SerialModemCts;
  if (Status and StatusDsr) <> 0 then
    Result := Result or SerialModemDsr;
  if (Status and StatusRing) <> 0 then
    Result := Result or SerialModemRing;
  if (Status and StatusCarrier) <> 0 then
    Result := Result or SerialModemCarrier;
end;

function Read16550ModemOutputs(constref Hardware: TSerialHardware): LongWord;
begin
  Result := 0;
  if (Hardware.ModemControl and ModemDtr) <> 0 then
    Result := Result or SerialModemDtr;
  if (Hardware.ModemControl and ModemRts) <> 0 then
    Result := Result or SerialModemRts;
end;

procedure Set16550ModemOutputs(var Hardware: TSerialHardware; Dtr, Rts: Boolean);
begin
  Hardware.ModemControl := Hardware.ModemControl and not LongWord(ModemDtr or ModemRts);
  if Dtr then
    Hardware.ModemControl := Hardware.ModemControl or ModemDtr;
  if Rts then
    Hardware.ModemControl := Hardware.ModemControl or ModemRts;
  WriteModemControl(Hardware);
end;

procedure Set16550Break(var Hardware: TSerialHardware; Enabled: Boolean);
begin
  if Enabled then
    Hardware.LineControl := Hardware.LineControl or Uart16550Break
  else
    Hardware.LineControl := Hardware.LineControl and not LongWord(Uart16550Break);
  ClearBusyDetect(Hardware);
  WriteRegister(Hardware, RegisterLineControl, Byte(Hardware.LineControl));
end;

procedure Set16550Loopback(var Hardware: TSerialHardware; Enabled: Boolean);
begin
  if Enabled then
    Hardware.ModemControl := Hardware.ModemControl or ModemLoopback
  else
    Hardware.ModemControl := Hardware.ModemControl and not LongWord(ModemLoopback);
  WriteModemControl(Hardware);
end;

end.
