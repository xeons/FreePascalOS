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
  Talking to one HID over I2C device (Drivers.I2cHidProtocol says the
  bytes, Io.I2cBuses moves them): reading its HID descriptor and report
  descriptor, its power, reset, and getting and setting reports.

  As Windows does and Linux learnt (a device asleep may not answer the
  first transfer after a while; many need a moment after power on), a
  power-on that is not answered is tried again after half a millisecond,
  and 60 milliseconds pass after power-on before anything else.
  Everything waits: the device's own thread only.
}
unit Drivers.I2cHidDevice;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Events,
  Kernel.DeferredCalls,
  Io.PlatformDevices,
  Io.I2cBuses,
  Io.GpioControllers,
  Drivers.I2cHidProtocol;

const
  { Report descriptors are a few hundred bytes; a touch screen's may
    run to a couple of thousand. }
  MaximumReportDescriptor = 4096;
  MaximumInputLength = 512;

type
  { AttentionInterrupt: an edge interrupt of the interrupt controller's;
    AttentionLevelInterrupt: a level one, the line the device's alone,
    masked by its handler until the thread has read the device (Linux's
    i2c-hid: a threaded one-shot interrupt). }
  THidAttention = (AttentionPolled, AttentionGpio, AttentionInterrupt, AttentionLevelInterrupt);

  PI2cHidDevice = ^TI2cHidDevice;
  TI2cHidDevice = record
    Device: PPlatformDevice;
    Bus: PI2cBus;
    Address: Word;
    Speed: LongWord;
    DescriptorRegister: Word;
    Descriptor: THidI2cDescriptor;
    Attention: THidAttention;
    Line: TGpioLine;
    { Signaled (through WakeCall) when the device asks for attention. }
    Attended: TEvent;
    WakeCall: TDeferredCall;
    AttentionCount: QWord;
    { AttentionLevelInterrupt: its line, and that the handler masked it
      (the device has something; the thread takes it once). }
    LevelGsi: LongWord;
    LevelPending: Boolean;
    InputLength: LongWord;
    Input: array[0..MaximumInputLength - 1] of Byte;
    LastResult: TI2cResult;
    { Suspend: the power handler asks (Sleeping set, Attended
      signaled) and waits for PowerDone; the thread puts the device to
      sleep, says so, and waits for Woken before it brings it back. }
    Sleeping: Boolean;
    PowerDone: TEvent;
    Woken: TEvent;
    { Its driver stops (docs/architecture/stop-and-start.md): Stopping
      set and Attended signaled, the thread lets go of the device (its
      inputs released, the device asleep, its line disconnected) and
      signals Ended as its last act. ReleaseWanted: the input class hold
      asks for the keys and buttons to be let go of. }
    Stopping: Boolean;
    ReleaseWanted: Boolean;
    Ended: TEvent;
    { Its device node (a PDeviceNode). }
    Node: Pointer;
  end;

{ Reads the HID descriptor at DescriptorRegister (tries a few times: the
  device may be asleep). }
function ReadHidDescriptor(Hid: PI2cHidDevice): Boolean;
{ The report descriptor into Buffer (Descriptor's length, at most
  Capacity); its length, 0 if it could not be read. }
function ReadReportDescriptor(Hid: PI2cHidDevice; Buffer: PByte; Capacity: LongWord): LongWord;
function SetHidPower(Hid: PI2cHidDevice; State: Byte): Boolean;
{ Sends the reset command (its completion comes as an input of length
  0). }
function SendHidReset(Hid: PI2cHidDevice): Boolean;
{ Reads one input (Hid^.Input, InputLength bytes long). }
function ReadHidInput(Hid: PI2cHidDevice): Boolean;
{ GET_REPORT: the report (its id first, when ReportId is not 0) into
  Buffer; its length, 0 if it failed. }
function GetHidReport(Hid: PI2cHidDevice; ReportType, ReportId: Byte; Buffer: PByte; Capacity: LongWord): LongWord;
{ SET_REPORT with Report (its id first when ReportId is not 0). }
function SetHidReport(Hid: PI2cHidDevice; ReportType, ReportId: Byte; Report: PByte; Length: LongWord): Boolean;

{ The event and call the attention line wakes the thread through. }
procedure InitializeHidAttention(Hid: PI2cHidDevice);
{ Connects the attention line: the GpioInt, else an edge interrupt or a
  level one the device has to itself, else none (polled); logged. }
procedure ConnectHidAttention(Hid: PI2cHidDevice);
{ Gives the attention line back (the GPIO line or the interrupt), the
  deferred call cancelled after it. }
procedure DisconnectHidAttention(Hid: PI2cHidDevice);
{ The device holds its line asserted (always True without a GPIO line:
  then the device is just read). A level interrupt says so once for each
  time it fired (the line stays masked until RearmHidAttention, so the
  device is read once, as Linux reads it once an interrupt). }
function HidAttentionAsserted(Hid: PI2cHidDevice): Boolean;
{ After the inputs were read: a level line masked by its controller (the
  GPIO controller, or the interrupt controller for a level interrupt)
  is unmasked. }
procedure RearmHidAttention(Hid: PI2cHidDevice);

implementation

uses
  Firmware.LegacyIrqOverrides,
  Kernel.Scheduler,
  Kernel.Clock,
  Kernel.Arch.TrapFrame,
  Io.DriverRecords,
  Io.InterruptRouting,
  Abi.SystemCalls,
  Debug.Output;

const
  DescriptorAttempts = 3;
  PowerOnSettleMilliseconds = 60;

function ReadHidDescriptor(Hid: PI2cHidDevice): Boolean;
var
  Command: array[0..1] of Byte;
  Data: array[0..HidI2cDescriptorLength - 1] of Byte;
  Attempt: Integer;
begin
  Result := False;
  EncodeRegister(@Command[0], Hid^.DescriptorRegister);
  for Attempt := 1 to DescriptorAttempts do
  begin
    Hid^.LastResult := I2cTransfer(Hid^.Bus, Hid^.Address, @Command[0], 2, @Data[0], SizeOf(Data));
    if Hid^.LastResult = I2cDone then
    begin
      AddDriverRecord(DriverRecordI2cHidDescriptor, @Hid^.Device^.Path[0], nil, @Data[0], SizeOf(Data));
      Exit(DecodeHidI2cDescriptor(@Data[0], SizeOf(Data), Hid^.Descriptor));
    end;
    SleepMilliseconds(1);
  end;
end;

function ReadReportDescriptor(Hid: PI2cHidDevice; Buffer: PByte; Capacity: LongWord): LongWord;
var
  Command: array[0..1] of Byte;
  Length: LongWord;
begin
  Result := 0;
  Length := Hid^.Descriptor.ReportDescriptorLength;
  if (Length = 0) or (Length > Capacity) then
    Exit;
  EncodeRegister(@Command[0], Hid^.Descriptor.ReportDescriptorRegister);
  Hid^.LastResult := I2cTransfer(Hid^.Bus, Hid^.Address, @Command[0], 2, Buffer, Length);
  if Hid^.LastResult = I2cDone then
    Result := Length;
end;

function SetHidPower(Hid: PI2cHidDevice; State: Byte): Boolean;
var
  Command: array[0..HidI2cCommandCapacity - 1] of Byte;
  Length: LongWord;
begin
  Length := EncodeSetPower(@Command[0], Hid^.Descriptor, State);
  Hid^.LastResult := I2cTransfer(Hid^.Bus, Hid^.Address, @Command[0], Length, nil, 0);
  if (Hid^.LastResult <> I2cDone) and (State = HidI2cPowerOn) then
  begin
    SleepMilliseconds(1);
    Hid^.LastResult := I2cTransfer(Hid^.Bus, Hid^.Address, @Command[0], Length, nil, 0);
  end;
  Result := Hid^.LastResult = I2cDone;
  if Result and (State = HidI2cPowerOn) then
    SleepMilliseconds(PowerOnSettleMilliseconds);
end;

function SendHidReset(Hid: PI2cHidDevice): Boolean;
var
  Command: array[0..HidI2cCommandCapacity - 1] of Byte;
  Length: LongWord;
begin
  Length := EncodeReset(@Command[0], Hid^.Descriptor);
  Hid^.LastResult := I2cTransfer(Hid^.Bus, Hid^.Address, @Command[0], Length, nil, 0);
  Result := Hid^.LastResult = I2cDone;
end;

function ReadHidInput(Hid: PI2cHidDevice): Boolean;
var
  Length: LongWord;
begin
  Length := Hid^.Descriptor.MaximumInputLength;
  if Length > MaximumInputLength then
    Length := MaximumInputLength;
  if Length < 2 then
    Length := 2;
  Hid^.LastResult := I2cTransfer(Hid^.Bus, Hid^.Address, nil, 0, @Hid^.Input[0], Length);
  Result := Hid^.LastResult = I2cDone;
  if Result then
    Hid^.InputLength := Length
  else
    Hid^.InputLength := 0;
end;

function GetHidReport(Hid: PI2cHidDevice; ReportType, ReportId: Byte; Buffer: PByte; Capacity: LongWord): LongWord;
var
  Command: array[0..HidI2cCommandCapacity - 1] of Byte;
  Answer: array[0..MaximumInputLength - 1] of Byte;
  Length: LongWord;
  Size: LongWord;
  Index: LongWord;
begin
  Result := 0;
  if Capacity + 2 > SizeOf(Answer) then
    Capacity := SizeOf(Answer) - 2;
  Length := EncodeGetReport(@Command[0], Hid^.Descriptor, ReportType, ReportId);
  Hid^.LastResult := I2cTransfer(Hid^.Bus, Hid^.Address, @Command[0], Length, @Answer[0], Capacity + 2);
  if Hid^.LastResult <> I2cDone then
    Exit;
  Size := Answer[0] or (LongWord(Answer[1]) shl 8);
  if Size <= 2 then
    Exit;
  Size := Size - 2;
  if Size > Capacity then
    Size := Capacity;
  { The device answers with the report's id first. }
  if (ReportId <> 0) and (Answer[2] <> ReportId) then
    Exit;
  Index := 0;
  while Index < Size do
  begin
    Buffer[Index] := Answer[2 + Index];
    Inc(Index);
  end;
  Result := Size;
end;

function SetHidReport(Hid: PI2cHidDevice; ReportType, ReportId: Byte; Report: PByte; Length: LongWord): Boolean;
var
  Command: array[0..HidI2cCommandCapacity - 1] of Byte;
  CommandLength: LongWord;
begin
  CommandLength := EncodeSetReport(@Command[0], Hid^.Descriptor, ReportType, ReportId, Report, Length);
  if CommandLength = 0 then
    Exit(False);
  Hid^.LastResult := I2cTransfer(Hid^.Bus, Hid^.Address, @Command[0], CommandLength, nil, 0);
  Result := Hid^.LastResult = I2cDone;
end;

{ --- Attention ------------------------------------------------------------------- }

procedure WakeHidThread(Context: Pointer);
begin
  SignalEvent(PI2cHidDevice(Context)^.Attended);
end;

{ At interrupt time: the thread does the reading. }
procedure HandleGpioAttention(Context: Pointer);
begin
  Inc(PI2cHidDevice(Context)^.AttentionCount);
  QueueDeferredCall(PI2cHidDevice(Context)^.WakeCall);
end;

procedure HandleInterruptAttention(Frame: PTrapFrame; Context: Pointer);
begin
  HandleGpioAttention(Context);
end;

{ The line stays asserted until the device is read (by the thread):
  masked till then. }
procedure HandleLevelAttention(Frame: PTrapFrame; Context: Pointer);
var
  Hid: PI2cHidDevice;
begin
  Hid := PI2cHidDevice(Context);
  SetExclusiveGlobalInterruptMasked(Hid^.LevelGsi, True);
  Hid^.LevelPending := True;
  HandleGpioAttention(Context);
end;

procedure ConnectHidAttention(Hid: PI2cHidDevice);
var
  Programming: TInterruptProgramming;
  Asserted: Boolean;
begin
  Hid^.Attention := AttentionPolled;
  if (GpioInterruptResource(Hid^.Device, 0) <> nil) and
     ConnectGpioInterrupt(Hid^.Device, 0, @HandleGpioAttention, Hid, Hid^.Line) then
    Hid^.Attention := AttentionGpio
  else if PlatformInterruptProgramming(Hid^.Device, 0, Programming) then
  begin
    if not Programming.LevelTriggered then
    begin
      if ConnectPlatformInterrupt(Hid^.Device, 0, @HandleInterruptAttention, Hid) then
        Hid^.Attention := AttentionInterrupt;
    end
    { A level one fires until the thread has read the input: masked by
      its handler till then, so only on a line of its own. }
    else
    begin
      Hid^.LevelPending := False;
      if ConnectPlatformExclusiveInterrupt(Hid^.Device, 0, @HandleLevelAttention, Hid, Hid^.LevelGsi) then
        Hid^.Attention := AttentionLevelInterrupt;
    end;
  end;
  { Read before the message is begun. }
  Asserted := (Hid^.Attention = AttentionGpio) and GpioLineIsAsserted(Hid^.Line);
  DebugBeginMessage;
  DebugWriteTag('i2c-hid');
  DebugWrite(@Hid^.Device^.Path[0]);
  case Hid^.Attention of
    AttentionGpio:
      begin
        DebugWrite(': attention on GPIO pin ');
        DebugWriteDecimal(Hid^.Line.Pin);
        if Hid^.Line.LevelTriggered then
          DebugWrite(' (level, ')
        else
          DebugWrite(' (edge, ');
        if Hid^.Line.ActiveLow then
          DebugWrite('active low, ')
        else
          DebugWrite('active high, ');
        if Asserted then
          DebugWriteLine('asserted now)')
        else
          DebugWriteLine('not asserted now)');
      end;
    AttentionInterrupt:
      begin
        DebugWrite(': attention on interrupt ');
        DebugWriteDecimal(PlatformInterruptNumber(Hid^.Device, 0));
        DebugWriteLine(' (edge)');
      end;
    AttentionLevelInterrupt:
      begin
        DebugWrite(': attention on interrupt ');
        DebugWriteDecimal(PlatformInterruptNumber(Hid^.Device, 0));
        DebugWrite(' (GSI ');
        DebugWriteDecimal(Hid^.LevelGsi);
        if Programming.ActiveLow then
          DebugWriteLine(', level, active low; masked until each input is read)')
        else
          DebugWriteLine(', level, active high; masked until each input is read)');
      end;
  else
    if GpioInterruptResource(Hid^.Device, 0) <> nil then
    begin
      DebugWrite(': its GPIO controller ');
      DebugWrite(@GpioInterruptResource(Hid^.Device, 0)^.Source[0]);
      DebugWriteLine(' has no driver: polled every 10 ms');
    end
    else
    begin
      { What its resources are, so a line not taken can be told from one
        not there: polled every 10 ms either way. }
      DebugWrite(': no attention line taken (resources:');
      WriteResources(Hid^.Device);
      DebugWriteLine('): polled every 10 ms');
    end;
  end;
  DebugEndMessage;
end;

procedure DisconnectHidAttention(Hid: PI2cHidDevice);
begin
  case Hid^.Attention of
    AttentionGpio: DisconnectGpioInterrupt(Hid^.Line);
    AttentionInterrupt: DisconnectPlatformInterrupt(Hid^.Device, 0, @HandleInterruptAttention, Hid);
    AttentionLevelInterrupt: DisconnectPlatformInterrupt(Hid^.Device, 0, @HandleLevelAttention, Hid);
  end;
  Hid^.LevelPending := False;
  Hid^.Attention := AttentionPolled;
  CancelDeferredCall(Hid^.WakeCall);
end;

{ Whether the device says it has an input waiting. }
function HidAttentionAsserted(Hid: PI2cHidDevice): Boolean;
begin
  case Hid^.Attention of
    AttentionGpio: Result := GpioLineIsAsserted(Hid^.Line);
    AttentionLevelInterrupt:
      begin
        { Masked while pending: the handler cannot set it again before
          the rearm. }
        Result := Hid^.LevelPending;
        Hid^.LevelPending := False;
      end;
  else
    Result := True;
  end;
end;

procedure RearmHidAttention(Hid: PI2cHidDevice);
begin
  case Hid^.Attention of
    AttentionGpio: UnmaskGpioLine(Hid^.Line);
    AttentionLevelInterrupt: SetExclusiveGlobalInterruptMasked(Hid^.LevelGsi, False);
  end;
end;

procedure InitializeHidAttention(Hid: PI2cHidDevice);
begin
  InitializeEvent(Hid^.Attended, EventKindNotification, False);
  InitializeEvent(Hid^.PowerDone, EventKindSynchronization, False);
  InitializeEvent(Hid^.Woken, EventKindSynchronization, False);
  InitializeEvent(Hid^.Ended, EventKindNotification, False);
  InitializeDeferredCall(Hid^.WakeCall, @WakeHidThread, Hid);
end;

end.
