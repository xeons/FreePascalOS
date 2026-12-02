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
  The ARM PL011 (and the SBSA generic UART, its subset) for the serial
  port driver.

  - Speed and format change only with the UART off: it is disabled,
    allowed to finish the character it sends, and its line control
    register written last (that write latches the divisor).
  - The receive FIFO interrupts at half full, and on a timeout with
    less. The transmit interrupt only comes when the FIFO drains past
    its level, so the driver fills the FIFO itself to start sending and
    unmasks the interrupt for the rest.
  - The receive, receive timeout and transmit interrupts clear by
    emptying or filling the FIFOs; the error and modem ones are cleared
    through UARTICR.
  - CTS flow control is the UART's own (CTSEn); RTS is the driver's.
  - The SBSA subset has only data, flags and interrupts: no speed,
    format, modem lines, break or loopback.
}
unit Drivers.UartPl011;

{$mode objfpc}

interface

uses
  SerialLineSettings,
  Drivers.SerialHardware;

function DetectPl011(var Hardware: TSerialHardware): Boolean;
procedure ResetPl011(var Hardware: TSerialHardware);
function ApplyPl011Settings(var Hardware: TSerialHardware; constref Settings: TSerialLineSettings): LongInt;
function ReceivePl011Byte(var Hardware: TSerialHardware; out Value: Byte; out Errors: LongWord): Boolean;
function TransmitPl011Room(var Hardware: TSerialHardware): LongWord;
procedure TransmitPl011Byte(var Hardware: TSerialHardware; Value: Byte);
function TransmitterPl011IsIdle(var Hardware: TSerialHardware): Boolean;
procedure EnablePl011Interrupts(var Hardware: TSerialHardware; Enabled: Boolean);
procedure EnablePl011TransmitInterrupt(var Hardware: TSerialHardware; Enabled: Boolean);
function InterruptPl011IsPending(var Hardware: TSerialHardware): Boolean;
procedure RetriggerPl011Interrupt(var Hardware: TSerialHardware);
function ReadPl011ModemInputs(var Hardware: TSerialHardware): LongWord;
function ReadPl011ModemOutputs(constref Hardware: TSerialHardware): LongWord;
procedure SetPl011ModemOutputs(var Hardware: TSerialHardware; Dtr, Rts: Boolean);
function SetPl011CtsFlowControl(var Hardware: TSerialHardware; Enabled: Boolean): Boolean;
procedure SetPl011Break(var Hardware: TSerialHardware; Enabled: Boolean);
procedure SetPl011Loopback(var Hardware: TSerialHardware; Enabled: Boolean);
procedure ClearPl011Fifos(var Hardware: TSerialHardware; Receive, Transmit: Boolean);

implementation

uses
  Abi.SystemCalls,
  Drivers.UartFormats;

const
  { Register offsets. }
  RegisterData = $00;
  RegisterReceiveStatus = $04;
  RegisterFlags = $18;
  RegisterIntegerDivisor = $24;
  RegisterFractionalDivisor = $28;
  RegisterLineControl = $2C;
  RegisterControl = $30;
  RegisterFifoLevels = $34;
  RegisterInterruptMask = $38;
  RegisterMaskedInterrupts = $40;
  RegisterInterruptClear = $44;

  { Data register: the error bits beside a received byte. }
  DataFramingError = $100;
  DataParityError = $200;
  DataBreak = $400;
  DataOverrun = $800;

  FlagCts = $001;
  FlagDsr = $002;
  FlagCarrier = $004;
  FlagBusy = $008;
  FlagReceiveEmpty = $010;
  FlagTransmitFull = $020;
  FlagTransmitEmpty = $080;
  FlagRing = $100;

  ControlEnable = $0001;
  ControlLoopback = $0080;
  ControlTransmitEnable = $0100;
  ControlReceiveEnable = $0200;
  ControlDtr = $0400;
  ControlRts = $0800;
  ControlCtsFlow = $8000;

  { Receive at half full, transmit at half empty. }
  FifoLevelsHalf = $12;

  InterruptRingModem = $001;
  InterruptCtsModem = $002;
  InterruptCarrierModem = $004;
  InterruptDsrModem = $008;
  InterruptReceive = $010;
  InterruptTransmit = $020;
  InterruptReceiveTimeout = $040;
  InterruptFraming = $080;
  InterruptParity = $100;
  InterruptBreak = $200;
  InterruptOverrun = $400;
  InterruptsModem = InterruptRingModem or InterruptCtsModem or InterruptCarrierModem or InterruptDsrModem;
  InterruptsErrors = InterruptFraming or InterruptParity or InterruptBreak or InterruptOverrun;
  InterruptsAll = $7FF;

  Pl011FifoDepth = 16;
  MaximumBusyWaitIterations = 1000000;

function ReadRegister(constref Hardware: TSerialHardware; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Hardware.Registers + Offset)^;
end;

procedure WriteRegister(constref Hardware: TSerialHardware; Offset: LongWord; Value: LongWord);
begin
  PLongWord(Hardware.Registers + Offset)^ := Value;
end;

procedure WriteControl(var Hardware: TSerialHardware);
begin
  if not Hardware.IsSbsaSubset then
    WriteRegister(Hardware, RegisterControl, Hardware.ModemControl);
end;

procedure WriteInterruptMask(var Hardware: TSerialHardware);
begin
  if Hardware.InterruptsAllowed then
    WriteRegister(Hardware, RegisterInterruptMask, Hardware.InterruptEnable)
  else
    WriteRegister(Hardware, RegisterInterruptMask, 0);
end;

function DetectPl011(var Hardware: TSerialHardware): Boolean;
begin
  Hardware.ReportedKind := SerialKindPl011;
  Hardware.TransmitFifoDepth := Pl011FifoDepth;
  Hardware.InterruptEnable := 0;
  WriteRegister(Hardware, RegisterInterruptMask, 0);
  if Hardware.IsSbsaSubset then
  begin
    Hardware.ModemControl := ControlEnable or ControlTransmitEnable or ControlReceiveEnable;
    Hardware.LineControl := Pl011FifoEnable or (3 shl Pl011WordLengthShift);
  end
  else
  begin
    Hardware.ModemControl := ReadRegister(Hardware, RegisterControl);
    Hardware.LineControl := ReadRegister(Hardware, RegisterLineControl);
  end;
  Result := True;
end;

{ Lets the character being sent go out (at most a moment). }
procedure WaitWhileBusy(constref Hardware: TSerialHardware);
var
  Iteration: LongWord;
begin
  Iteration := 0;
  while ((ReadRegister(Hardware, RegisterFlags) and FlagBusy) <> 0) and (Iteration < MaximumBusyWaitIterations) do
    Inc(Iteration);
end;

procedure ClearPl011Fifos(var Hardware: TSerialHardware; Receive, Transmit: Boolean);
begin
  if Hardware.IsSbsaSubset then
  begin
    { No FIFO control: read what waits. }
    if Receive then
      while (ReadRegister(Hardware, RegisterFlags) and FlagReceiveEmpty) = 0 do
        ReadRegister(Hardware, RegisterData);
    Exit;
  end;
  { Turning the FIFOs off and on again empties both; that is the only
    way the PL011 has. }
  WaitWhileBusy(Hardware);
  WriteRegister(Hardware, RegisterLineControl, Hardware.LineControl and not LongWord(Pl011FifoEnable));
  WriteRegister(Hardware, RegisterLineControl, Hardware.LineControl);
  if Receive then
    while (ReadRegister(Hardware, RegisterFlags) and FlagReceiveEmpty) = 0 do
      ReadRegister(Hardware, RegisterData);
end;

procedure ResetPl011(var Hardware: TSerialHardware);
begin
  Hardware.InterruptEnable := 0;
  WriteRegister(Hardware, RegisterInterruptMask, 0);
  WriteRegister(Hardware, RegisterInterruptClear, InterruptsAll);
  if not Hardware.IsSbsaSubset then
  begin
    Hardware.LineControl := Hardware.LineControl and not LongWord(Pl011Break);
    Hardware.ModemControl := ControlEnable or ControlTransmitEnable or ControlReceiveEnable;
    WriteRegister(Hardware, RegisterFifoLevels, FifoLevelsHalf);
    WriteControl(Hardware);
  end;
  ClearPl011Fifos(Hardware, True, True);
  WriteRegister(Hardware, RegisterReceiveStatus, 0);
end;

function ApplyPl011Settings(var Hardware: TSerialHardware; constref Settings: TSerialLineSettings): LongInt;
var
  LineControl: LongWord;
  Divisor: TPl011Divisor;
  ActualBaudRate: LongWord;
begin
  if Hardware.IsSbsaSubset then
  begin
    { Fixed by the firmware: only the format it has. }
    if (Settings.DataBits <> 8) or (Settings.Parity <> SerialParityNone) or
       (Settings.StopBits <> SerialStopBitsOne) or (Settings.FlowControl <> SerialFlowNone) then
      Exit(ErrorUnsupported);
    Exit(ErrorNone);
  end;
  if not EncodePl011LineControl(Settings, LineControl) then
    Exit(ErrorUnsupported);
  if Hardware.Clock <> 0 then
  begin
    if not ComputePl011Divisor(Hardware.Clock, Settings.BaudRate, Divisor, ActualBaudRate) then
      Exit(ErrorUnsupported);
  end
  else
  begin
    { The clock is not known: the speed stays as the firmware set it. }
    Divisor.IntegerPart := ReadRegister(Hardware, RegisterIntegerDivisor);
    Divisor.FractionPart := ReadRegister(Hardware, RegisterFractionalDivisor);
  end;
  LineControl := LineControl or (Hardware.LineControl and Pl011Break);
  WriteRegister(Hardware, RegisterControl, Hardware.ModemControl and not LongWord(ControlEnable));
  WaitWhileBusy(Hardware);
  WriteRegister(Hardware, RegisterIntegerDivisor, Divisor.IntegerPart);
  WriteRegister(Hardware, RegisterFractionalDivisor, Divisor.FractionPart);
  WriteRegister(Hardware, RegisterLineControl, LineControl);
  Hardware.LineControl := LineControl;
  WriteControl(Hardware);
  Result := ErrorNone;
end;

function ReceivePl011Byte(var Hardware: TSerialHardware; out Value: Byte; out Errors: LongWord): Boolean;
var
  Data: LongWord;
begin
  Value := 0;
  Errors := 0;
  if (ReadRegister(Hardware, RegisterFlags) and FlagReceiveEmpty) <> 0 then
    Exit(False);
  Data := ReadRegister(Hardware, RegisterData);
  if (Data and DataFramingError) <> 0 then
    Errors := Errors or SerialErrorFraming;
  if (Data and DataParityError) <> 0 then
    Errors := Errors or SerialErrorParity;
  if (Data and DataBreak) <> 0 then
    Errors := Errors or SerialErrorBreak;
  if (Data and DataOverrun) <> 0 then
    Errors := Errors or SerialErrorOverrun;
  Value := Byte(Data and $FF);
  Result := True;
end;

function TransmitPl011Room(var Hardware: TSerialHardware): LongWord;
begin
  if (ReadRegister(Hardware, RegisterFlags) and FlagTransmitFull) <> 0 then
    Result := 0
  else
    Result := 1;
end;

procedure TransmitPl011Byte(var Hardware: TSerialHardware; Value: Byte);
begin
  WriteRegister(Hardware, RegisterData, Value);
end;

function TransmitterPl011IsIdle(var Hardware: TSerialHardware): Boolean;
var
  Flags: LongWord;
begin
  Flags := ReadRegister(Hardware, RegisterFlags);
  Result := ((Flags and FlagTransmitEmpty) <> 0) and ((Flags and FlagBusy) = 0);
end;

procedure EnablePl011Interrupts(var Hardware: TSerialHardware; Enabled: Boolean);
var
  Receiving: LongWord;
begin
  Receiving := InterruptReceive or InterruptReceiveTimeout or InterruptsErrors;
  if not Hardware.IsSbsaSubset then
    Receiving := Receiving or InterruptsModem;
  if Enabled then
    Hardware.InterruptEnable := Hardware.InterruptEnable or Receiving
  else
    Hardware.InterruptEnable := 0;
  WriteRegister(Hardware, RegisterInterruptClear, InterruptsAll);
  WriteInterruptMask(Hardware);
end;

procedure EnablePl011TransmitInterrupt(var Hardware: TSerialHardware; Enabled: Boolean);
var
  Wanted: LongWord;
begin
  if Enabled then
    Wanted := Hardware.InterruptEnable or InterruptTransmit
  else
    Wanted := Hardware.InterruptEnable and not LongWord(InterruptTransmit);
  if Wanted = Hardware.InterruptEnable then
    Exit;
  Hardware.InterruptEnable := Wanted;
  WriteInterruptMask(Hardware);
end;

function InterruptPl011IsPending(var Hardware: TSerialHardware): Boolean;
var
  Pending: LongWord;
begin
  Pending := ReadRegister(Hardware, RegisterMaskedInterrupts);
  { The data interrupts clear as the FIFOs are emptied and filled. }
  if (Pending and (InterruptsModem or InterruptsErrors)) <> 0 then
    WriteRegister(Hardware, RegisterInterruptClear, Pending and (InterruptsModem or InterruptsErrors));
  Result := Pending <> 0;
end;

procedure RetriggerPl011Interrupt(var Hardware: TSerialHardware);
begin
  WriteRegister(Hardware, RegisterInterruptMask, 0);
  WriteInterruptMask(Hardware);
end;

function ReadPl011ModemInputs(var Hardware: TSerialHardware): LongWord;
var
  Flags: LongWord;
begin
  Flags := ReadRegister(Hardware, RegisterFlags);
  Result := 0;
  if (Flags and FlagCts) <> 0 then
    Result := Result or SerialModemCts;
  if (Flags and FlagDsr) <> 0 then
    Result := Result or SerialModemDsr;
  if (Flags and FlagRing) <> 0 then
    Result := Result or SerialModemRing;
  if (Flags and FlagCarrier) <> 0 then
    Result := Result or SerialModemCarrier;
end;

function ReadPl011ModemOutputs(constref Hardware: TSerialHardware): LongWord;
begin
  Result := 0;
  if Hardware.IsSbsaSubset then
    Exit;
  if (Hardware.ModemControl and ControlDtr) <> 0 then
    Result := Result or SerialModemDtr;
  if (Hardware.ModemControl and ControlRts) <> 0 then
    Result := Result or SerialModemRts;
end;

procedure SetPl011ModemOutputs(var Hardware: TSerialHardware; Dtr, Rts: Boolean);
begin
  Hardware.ModemControl := Hardware.ModemControl and not LongWord(ControlDtr or ControlRts);
  if Dtr then
    Hardware.ModemControl := Hardware.ModemControl or ControlDtr;
  if Rts then
    Hardware.ModemControl := Hardware.ModemControl or ControlRts;
  WriteControl(Hardware);
end;

function SetPl011CtsFlowControl(var Hardware: TSerialHardware; Enabled: Boolean): Boolean;
begin
  if Hardware.IsSbsaSubset then
    Exit(False);
  if Enabled then
    Hardware.ModemControl := Hardware.ModemControl or ControlCtsFlow
  else
    Hardware.ModemControl := Hardware.ModemControl and not LongWord(ControlCtsFlow);
  WriteControl(Hardware);
  Result := True;
end;

procedure SetPl011Break(var Hardware: TSerialHardware; Enabled: Boolean);
begin
  if Hardware.IsSbsaSubset then
    Exit;
  if Enabled then
    Hardware.LineControl := Hardware.LineControl or Pl011Break
  else
    Hardware.LineControl := Hardware.LineControl and not LongWord(Pl011Break);
  WriteRegister(Hardware, RegisterLineControl, Hardware.LineControl);
end;

procedure SetPl011Loopback(var Hardware: TSerialHardware; Enabled: Boolean);
begin
  if Hardware.IsSbsaSubset then
    Exit;
  if Enabled then
    Hardware.ModemControl := Hardware.ModemControl or ControlLoopback
  else
    Hardware.ModemControl := Hardware.ModemControl and not LongWord(ControlLoopback);
  WriteControl(Hardware);
end;

end.
