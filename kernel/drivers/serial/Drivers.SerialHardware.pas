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
  One UART as the serial port driver sees it, whichever kind it is.

  TSerialHardware says where the registers are and keeps copies of the
  ones the driver changes bit by bit; the routines here pick the
  16550's (Drivers.Uart16550) or the PL011's (Drivers.UartPl011) way of
  doing each thing. Every routine expects the port's lock held (or the
  port not yet in use): they read and write registers and the copies.
}
unit Drivers.SerialHardware;

{$mode objfpc}

interface

uses
  SerialLineSettings;

type
  TSerialHardwareKind = (SerialHardware16550, SerialHardwarePl011);

  PSerialHardware = ^TSerialHardware;
  TSerialHardware = record
    Kind: TSerialHardwareKind;
    { Abi SerialKind*, once detected. }
    ReportedKind: LongWord;
    { 16550s on a PC: I/O ports from PortBase. Otherwise memory mapped
      registers at Registers (from PhysicalAddress). }
    IsPortIo: Boolean;
    PortBase: Word;
    PhysicalAddress: QWord;
    Registers: PByte;
    { 16550: register N at N shl RegisterShift, RegisterWidth (1 or 4)
      bytes wide. }
    RegisterShift: LongWord;
    RegisterWidth: LongWord;
    { The UART's clock in Hz; 0 if not known (its speed is then left as
      the firmware set it). }
    Clock: LongWord;
    { The SBSA generic UART: a PL011 without line control, speed or
      modem lines. }
    IsSbsaSubset: Boolean;
    { Bytes the transmitter takes at once when it says it is empty. }
    TransmitFifoDepth: LongWord;
    { Copies of registers changed bit by bit. 16550: line control,
      modem control, interrupt enable. PL011: control, interrupt mask,
      line control. }
    LineControl: LongWord;
    ModemControl: LongWord;
    InterruptEnable: LongWord;
    { Interrupts may be enabled at the UART (its line is connected);
      without, the UART never raises its line (a polled 16550 must not
      drive an ISA line another device uses). }
    InterruptsAllowed: Boolean;
  end;

{ Makes sure a UART answers there and finds out what it is (FIFO
  depth, kind); False if nothing is there. Leaves its interrupts off. }
function DetectSerialHardware(var Hardware: TSerialHardware): Boolean;

{ Puts the UART in a known state: interrupts off, FIFOs on and empty,
  DTR and RTS off, no break, no loopback. }
procedure ResetSerialHardware(var Hardware: TSerialHardware);
{ Programs speed and format. ErrorNone, or ErrorUnsupported for a speed
  the clock cannot make or a format the UART does not have; nothing
  changes then. }
function ApplySerialSettings(var Hardware: TSerialHardware; constref Settings: TSerialLineSettings): LongInt;
{ Whether the UART can be told its speed (the clock is known) and its
  format (not an SBSA subset). }
function SerialHardwareCanSetSpeed(constref Hardware: TSerialHardware): Boolean;
function SerialHardwareHasModemLines(constref Hardware: TSerialHardware): Boolean;

{ Takes one received byte; Errors gets SerialError* bits of that byte
  (and of a break or overrun the UART reported with it). False if
  nothing waits. }
function ReceiveSerialByte(var Hardware: TSerialHardware; out Value: Byte; out Errors: LongWord): Boolean;
{ How many bytes may be written to the transmitter right now. }
function SerialTransmitRoom(var Hardware: TSerialHardware): LongWord;
procedure TransmitSerialByte(var Hardware: TSerialHardware; Value: Byte);
{ The transmitter sent everything (its shift register too). }
function SerialTransmitterIsIdle(var Hardware: TSerialHardware): Boolean;

{ The receive, line status and modem status interrupts on or off. }
procedure EnableSerialInterrupts(var Hardware: TSerialHardware; Enabled: Boolean);
{ The "transmitter has room" interrupt, on while bytes wait to be sent. }
procedure EnableSerialTransmitInterrupt(var Hardware: TSerialHardware; Enabled: Boolean);
{ True if the UART is asking for attention; clears the causes that
  only clear by acknowledging (a DesignWare UART's busy detect, the
  PL011's error and modem interrupts). }
function SerialInterruptIsPending(var Hardware: TSerialHardware): Boolean;

{ Makes a UART that is still asking for attention raise its line
  afresh (interrupts off and on again), for an edge triggered line. }
procedure RetriggerSerialInterrupt(var Hardware: TSerialHardware);

{ The modem inputs as SerialModemCts, SerialModemDsr, SerialModemRing,
  SerialModemCarrier bits. }
function ReadSerialModemInputs(var Hardware: TSerialHardware): LongWord;
{ The outputs as set (SerialModemDtr, SerialModemRts). }
function SerialModemOutputs(constref Hardware: TSerialHardware): LongWord;
procedure SetSerialModemOutputs(var Hardware: TSerialHardware; Dtr, Rts: Boolean);
{ The UART pausing its transmitter by itself while CTS is off (the
  PL011's CTSEn); False if the driver must watch CTS instead. }
function SetSerialHardwareFlowControl(var Hardware: TSerialHardware; Enabled: Boolean): Boolean;
procedure SetSerialBreak(var Hardware: TSerialHardware; Enabled: Boolean);
procedure SetSerialLoopback(var Hardware: TSerialHardware; Enabled: Boolean);
procedure ClearSerialFifos(var Hardware: TSerialHardware; Receive, Transmit: Boolean);

implementation

uses
  Abi.SystemCalls,
  Drivers.Uart16550,
  Drivers.UartPl011;

function DetectSerialHardware(var Hardware: TSerialHardware): Boolean;
begin
  case Hardware.Kind of
    SerialHardware16550: Result := Detect16550(Hardware);
  else
    Result := DetectPl011(Hardware);
  end;
end;

procedure ResetSerialHardware(var Hardware: TSerialHardware);
begin
  case Hardware.Kind of
    SerialHardware16550: Reset16550(Hardware);
  else
    ResetPl011(Hardware);
  end;
end;

function ApplySerialSettings(var Hardware: TSerialHardware; constref Settings: TSerialLineSettings): LongInt;
begin
  if not SerialSettingsAreValid(Settings) then
    Exit(ErrorInvalidArgument);
  case Hardware.Kind of
    SerialHardware16550: Result := Apply16550Settings(Hardware, Settings);
  else
    Result := ApplyPl011Settings(Hardware, Settings);
  end;
end;

function SerialHardwareCanSetSpeed(constref Hardware: TSerialHardware): Boolean;
begin
  Result := (Hardware.Clock <> 0) and not Hardware.IsSbsaSubset;
end;

function SerialHardwareHasModemLines(constref Hardware: TSerialHardware): Boolean;
begin
  Result := not Hardware.IsSbsaSubset;
end;

function ReceiveSerialByte(var Hardware: TSerialHardware; out Value: Byte; out Errors: LongWord): Boolean;
begin
  case Hardware.Kind of
    SerialHardware16550: Result := Receive16550Byte(Hardware, Value, Errors);
  else
    Result := ReceivePl011Byte(Hardware, Value, Errors);
  end;
end;

function SerialTransmitRoom(var Hardware: TSerialHardware): LongWord;
begin
  case Hardware.Kind of
    SerialHardware16550: Result := Transmit16550Room(Hardware);
  else
    Result := TransmitPl011Room(Hardware);
  end;
end;

procedure TransmitSerialByte(var Hardware: TSerialHardware; Value: Byte);
begin
  case Hardware.Kind of
    SerialHardware16550: Transmit16550Byte(Hardware, Value);
  else
    TransmitPl011Byte(Hardware, Value);
  end;
end;

function SerialTransmitterIsIdle(var Hardware: TSerialHardware): Boolean;
begin
  case Hardware.Kind of
    SerialHardware16550: Result := Transmitter16550IsIdle(Hardware);
  else
    Result := TransmitterPl011IsIdle(Hardware);
  end;
end;

procedure EnableSerialInterrupts(var Hardware: TSerialHardware; Enabled: Boolean);
begin
  case Hardware.Kind of
    SerialHardware16550: Enable16550Interrupts(Hardware, Enabled);
  else
    EnablePl011Interrupts(Hardware, Enabled);
  end;
end;

procedure EnableSerialTransmitInterrupt(var Hardware: TSerialHardware; Enabled: Boolean);
begin
  case Hardware.Kind of
    SerialHardware16550: Enable16550TransmitInterrupt(Hardware, Enabled);
  else
    EnablePl011TransmitInterrupt(Hardware, Enabled);
  end;
end;

function SerialInterruptIsPending(var Hardware: TSerialHardware): Boolean;
begin
  case Hardware.Kind of
    SerialHardware16550: Result := Interrupt16550IsPending(Hardware);
  else
    Result := InterruptPl011IsPending(Hardware);
  end;
end;

procedure RetriggerSerialInterrupt(var Hardware: TSerialHardware);
begin
  case Hardware.Kind of
    SerialHardware16550: Retrigger16550Interrupt(Hardware);
  else
    RetriggerPl011Interrupt(Hardware);
  end;
end;

function ReadSerialModemInputs(var Hardware: TSerialHardware): LongWord;
begin
  if not SerialHardwareHasModemLines(Hardware) then
    { Nothing to ask: as if the other end were always ready. }
    Exit(SerialModemCts or SerialModemDsr or SerialModemCarrier);
  case Hardware.Kind of
    SerialHardware16550: Result := Read16550ModemInputs(Hardware);
  else
    Result := ReadPl011ModemInputs(Hardware);
  end;
end;

function SerialModemOutputs(constref Hardware: TSerialHardware): LongWord;
begin
  case Hardware.Kind of
    SerialHardware16550: Result := Read16550ModemOutputs(Hardware);
  else
    Result := ReadPl011ModemOutputs(Hardware);
  end;
end;

procedure SetSerialModemOutputs(var Hardware: TSerialHardware; Dtr, Rts: Boolean);
begin
  if not SerialHardwareHasModemLines(Hardware) then
    Exit;
  case Hardware.Kind of
    SerialHardware16550: Set16550ModemOutputs(Hardware, Dtr, Rts);
  else
    SetPl011ModemOutputs(Hardware, Dtr, Rts);
  end;
end;

function SetSerialHardwareFlowControl(var Hardware: TSerialHardware; Enabled: Boolean): Boolean;
begin
  if Hardware.Kind = SerialHardwarePl011 then
    Result := SetPl011CtsFlowControl(Hardware, Enabled)
  else
    Result := False;
end;

procedure SetSerialBreak(var Hardware: TSerialHardware; Enabled: Boolean);
begin
  case Hardware.Kind of
    SerialHardware16550: Set16550Break(Hardware, Enabled);
  else
    SetPl011Break(Hardware, Enabled);
  end;
end;

procedure SetSerialLoopback(var Hardware: TSerialHardware; Enabled: Boolean);
begin
  case Hardware.Kind of
    SerialHardware16550: Set16550Loopback(Hardware, Enabled);
  else
    SetPl011Loopback(Hardware, Enabled);
  end;
end;

procedure ClearSerialFifos(var Hardware: TSerialHardware; Receive, Transmit: Boolean);
begin
  case Hardware.Kind of
    SerialHardware16550: Clear16550Fifos(Hardware, Receive, Transmit);
  else
    ClearPl011Fifos(Hardware, Receive, Transmit);
  end;
end;

end.
