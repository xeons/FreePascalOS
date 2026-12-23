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
  Serial ports for programs: /dev/serial1, /dev/serial2... (the
  "serialport" driver).

  Every UART Drivers.SerialPortDiscovery finds becomes a character
  device, rw-rw-rw- like the audio outputs, whose extension is its
  TSerialPort (Drivers.SerialPortState). Its interrupt is connected
  unless it would collide: a line the console's UART uses, or an edge
  triggered (ISA) line another port took already - two 16550s cannot
  share an ISA line, so COM3 and COM4 next to COM1 and COM2 are polled
  (every millisecond while open; fast lines may lose bytes there).

  The console's own UART stays the kernel's: its log is written to it
  directly and its input is /dev/serial0 (Drivers.SerialDevice), which
  the console keeps open, so a program opening /dev/serial0 is told
  ErrorBusy. Nothing here touches it.

  After suspend to RAM every port is set up again as it was.

  A port found as an ACPI device can have its driver (serial8250,
  pl011) stopped and started again (docs/architecture/stop-and-start.md):
  /dev/serialN and its opener stay, its interrupt is disconnected and
  its UART left alone (written bytes wait, readers wait, line settings
  cannot change), and started again the UART is set up as its opener
  had it and what waited goes out.

  Each port's start-up line (the tests look for it):

    [serial] serial1: 16550 at I/O 2F8h, IRQ 3 (GSI 3), 1843200 Hz clock, interrupts
}
unit Drivers.SerialPorts;

{$mode objfpc}

interface

{ Finds the ports and makes their devices; returns how many there are. }
function InitializeSerialPorts: Integer;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Kernel.Arch.TrapFrame,
  Kernel.DeferredCalls,
  Firmware.AcpiResourceList,
  Io.Manager,
  Io.InterruptRouting,
  Firmware.LegacyIrqOverrides,
  Io.PlatformDevices,
  Io.PowerManagement,
  Hal.SerialPort,
  Debug.Output,
  Drivers.SerialHardware,
  Drivers.SerialPortDiscovery,
  Drivers.SerialPortState,
  Drivers.SerialPortRequests,
  Drivers.SerialPortControl;

const
  EveryoneReadWrite = $1B6; { rw-rw-rw- }
  NoLine = High(LongWord);

var
  SerialDriver: PDriverObject;
  Ports: array[0..MaximumSerialPorts - 1] of PSerialPort;
  PortCount: Integer;
  { The edge triggered lines ports took, so a second port is polled
    instead of sharing one. }
  EdgeLines: array[0..MaximumSerialPorts - 1] of LongWord;
  EdgeLineCount: Integer;

procedure HandleSerialInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Port: PSerialPort;
  WereEnabled: Boolean;
begin
  Port := PSerialPort(Context);
  WereEnabled := LockSerialPort(Port^);
  ServiceSerialPortLocked(Port^);
  UnlockSerialPort(Port^, WereEnabled);
  QueueDeferredCall(Port^.EventsCall);
end;

function CreateSerialDriver: PDriverObject;
var
  Dispatch: TDispatchTable;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenSerialPort;
  Dispatch[IoFunctionClose] := @CloseSerialPort;
  Dispatch[IoFunctionRead] := @ReadSerialPort;
  Dispatch[IoFunctionWrite] := @WriteSerialPort;
  Dispatch[IoFunctionControl] := @ControlSerialPort;
  Result := CreateDriver('serialport', Dispatch);
end;

{ The global system interrupt of the console's UART, or NoLine. }
function ConsoleLine: LongWord;
var
  Line: TSerialInterrupt;
  IsPortIo: Boolean;
  Address: QWord;
begin
  if not SerialConsoleLocation(IsPortIo, Address) then
    Exit(NoLine);
  Line := SerialPortInterrupt;
  if Line.IsIsaIrq then
    Result := GlobalInterruptOfIsaIrq(Byte(Line.Number))
  else
    Result := Line.Number;
end;

{ The line a port interrupts on and how; False if it has none (or it is
  connected through a controller of its own, which never collides). }
function PortLine(constref Found: TSerialPortFound; out Line: LongWord; out EdgeTriggered: Boolean): Boolean;
var
  Interrupt: TAcpiInterrupt;
begin
  Line := NoLine;
  EdgeTriggered := False;
  if Found.Platform = nil then
  begin
    if Found.LegacyIrq = NoLegacyIrq then
      Exit(False);
    Line := GlobalInterruptOfIsaIrq(Byte(Found.LegacyIrq));
    EdgeTriggered := True;
    Exit(True);
  end;
  if (Found.Platform^.Resources.InterruptCount = 0) or Assigned(Found.Platform^.InterruptConnect) then
    Exit(False);
  Interrupt := Found.Platform^.Resources.Interrupts[0];
  if Interrupt.IsIsaIrq then
    Line := GlobalInterruptOfIsaIrq(Byte(Interrupt.Number))
  else
    Line := Interrupt.Number;
  EdgeTriggered := not Interrupt.LevelTriggered;
  Result := True;
end;

function EdgeLineIsTaken(Line: LongWord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to EdgeLineCount - 1 do
    if EdgeLines[Index] = Line then
      Exit(True);
  Result := False;
end;

{ Connects the port's interrupt where nothing collides; False leaves it
  polled. }
function ConnectPortInterrupt(var Port: TSerialPort; constref Found: TSerialPortFound): Boolean;
var
  Line: LongWord;
  EdgeTriggered: Boolean;
  HasLine: Boolean;
begin
  Result := False;
  if not InterruptRoutingIsAvailable then
    Exit;
  HasLine := PortLine(Found, Line, EdgeTriggered);
  if HasLine and ((Line = ConsoleLine) or (EdgeTriggered and EdgeLineIsTaken(Line))) then
    Exit;
  if Found.Platform <> nil then
  begin
    if Found.Platform^.Resources.InterruptCount = 0 then
      Exit;
    Result := ConnectPlatformInterrupt(Found.Platform, 0, @HandleSerialInterrupt, @Port);
  end
  else if HasLine then
    Result := ConnectGlobalInterrupt(Line, False, False, @HandleSerialInterrupt, @Port);
  if Result and HasLine and EdgeTriggered then
  begin
    EdgeLines[EdgeLineCount] := Line;
    Inc(EdgeLineCount);
  end;
end;

procedure WriteKindName(constref Hardware: TSerialHardware);
begin
  case Hardware.ReportedKind of
    SerialKind8250: DebugWrite('8250/16450');
    SerialKind16550: DebugWrite('16550');
    SerialKindDesignWare: DebugWrite('DesignWare 16550');
  else
    if Hardware.IsSbsaSubset then
      DebugWrite('SBSA UART')
    else
      DebugWrite('PL011');
  end;
end;

{ The ISA IRQ a port interrupts on (a COM port's), or -1. }
function IsaIrqOf(constref Found: TSerialPortFound): Integer;
begin
  Result := -1;
  if Found.Platform = nil then
    Result := Found.LegacyIrq
  else if (Found.Platform^.Resources.InterruptCount > 0) and Found.Platform^.Resources.Interrupts[0].IsIsaIrq then
    Result := Integer(Found.Platform^.Resources.Interrupts[0].Number);
end;

procedure WritePortLine(constref Port: TSerialPort; constref Found: TSerialPortFound);
var
  Line: LongWord;
  EdgeTriggered: Boolean;
begin
  DebugBeginMessage;
  DebugWriteTag('serial');
  DebugWrite(@Port.Name[0]);
  DebugWrite(': ');
  WriteKindName(Port.Hardware);
  if Port.Hardware.IsPortIo then
  begin
    DebugWrite(' at I/O ');
    DebugWriteHex(Port.Hardware.PortBase, 1);
    DebugWrite('h');
  end
  else
  begin
    DebugWrite(' at ');
    DebugWriteHex(Port.Hardware.PhysicalAddress, 1);
    DebugWrite('h');
  end;
  if IsaIrqOf(Found) >= 0 then
  begin
    DebugWrite(', IRQ ');
    DebugWriteDecimal(IsaIrqOf(Found));
  end;
  if PortLine(Found, Line, EdgeTriggered) then
  begin
    DebugWrite(' (GSI ');
    DebugWriteDecimal(Line);
    DebugWrite(')');
  end;
  if Port.Hardware.Clock <> 0 then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Port.Hardware.Clock);
    DebugWrite(' Hz clock');
  end
  else
    DebugWrite(', clock not known (speed as the firmware set it)');
  if Port.IsInterruptDriven then
    DebugWriteLine(', interrupts')
  else
    DebugWriteLine(', polled');
  DebugEndMessage;
end;

procedure AddPort(constref Found: TSerialPortFound);
var
  Name: array[0..SerialPortNameLength - 1] of Char;
  Digits: TNumberText;
  Device: PDeviceObject;
  Port: PSerialPort;
begin
  if PortCount = MaximumSerialPorts then
    Exit;
  CopyText(@Name[0], 'serial', SerialPortNameLength);
  CopyText(@Name[6], FormatDecimal(Found.Number, Digits), SerialPortNameLength - 6);
  Device := CreateDevice(SerialDriver, @Name[0], DeviceKindCharacter, EveryoneReadWrite, SizeOf(TSerialPort));
  if Device = nil then
    Exit;
  Port := PSerialPort(Device^.Extension);
  InitializeSerialPortState(Port^);
  Port^.Hardware := Found.Hardware;
  Port^.Number := Found.Number;
  Port^.Device := Device;
  Port^.Platform := Found.Platform;
  CopyText(@Port^.Name[0], @Name[0], SerialPortNameLength);
  ResetSerialHardware(Port^.Hardware);
  Port^.IsInterruptDriven := ConnectPortInterrupt(Port^, Found);
  Port^.Hardware.InterruptsAllowed := Port^.IsInterruptDriven;
  Device^.ReadyEvent := @Port^.Readable;
  Device^.WritableEvent := @Port^.Writable;
  Ports[PortCount] := Port;
  Inc(PortCount);
  WritePortLine(Port^, Found);
end;

procedure WriteConsoleLine;
var
  IsPortIo: Boolean;
  Address: QWord;
begin
  if not SerialConsoleLocation(IsPortIo, Address) then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('serial');
  DebugWrite('serial0: the console''s UART at ');
  if IsPortIo then
    DebugWrite('I/O ');
  DebugWriteHex(Address, 1);
  DebugWriteLine('h, kept by the kernel (its log and the console''s input)');
  DebugEndMessage;
end;

{ Waking from suspend to RAM reset the UARTs: each is set up again, an
  open one as its opener had it. }
procedure ResumeSerialPorts(Context: Pointer);
var
  Index: Integer;
  Port: PSerialPort;
  WereEnabled: Boolean;
begin
  for Index := 0 to PortCount - 1 do
  begin
    Port := Ports[Index];
    WereEnabled := LockSerialPort(Port^);
    ResetSerialHardware(Port^.Hardware);
    if Port^.IsOpenForData then
    begin
      ApplySerialSettings(Port^.Hardware, Port^.Settings);
      Port^.UartWatchesCts := (Port^.Settings.FlowControl = SerialFlowRtsCts) and
        SetSerialHardwareFlowControl(Port^.Hardware, True);
      ApplyModemOutputsLocked(Port^);
      SetSerialBreak(Port^.Hardware, Port^.IsBreakOn);
      SetSerialLoopback(Port^.Hardware, Port^.IsLoopbackOn);
      EnableSerialInterrupts(Port^.Hardware, True);
      ServiceSerialPortLocked(Port^);
    end;
    UnlockSerialPort(Port^, WereEnabled);
    RefreshSerialPortEvents(Port^);
  end;
end;

function PortOfPlatform(Device: PPlatformDevice): PSerialPort;
var
  Index: Integer;
begin
  for Index := 0 to PortCount - 1 do
    if Ports[Index]^.Platform = Device then
      Exit(Ports[Index]);
  Result := nil;
end;

procedure SayPort(constref Port: TSerialPort; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('serial');
  DebugWrite(@Port.Name[0]);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function StopPlatformPort(Device: PPlatformDevice): Boolean;
var
  Port: PSerialPort;
  WereEnabled: Boolean;
  Programming: TInterruptProgramming;
begin
  Port := PortOfPlatform(Device);
  if (Port = nil) or Port^.IsStopped then
    Exit(False);
  WereEnabled := LockSerialPort(Port^);
  EnableSerialInterrupts(Port^.Hardware, False);
  Port^.IsStopped := True;
  UnlockSerialPort(Port^, WereEnabled);
  UpdateSerialPortPolling(Port^);
  if Port^.IsInterruptDriven and PlatformInterruptProgramming(Device, 0, Programming) then
    DisconnectGlobalInterrupt(Programming.GlobalInterrupt, @HandleSerialInterrupt, Port);
  RefreshSerialPortEvents(Port^);
  SayPort(Port^, 'its driver stopped: the device and its opener stay, the UART is left alone');
  Result := True;
end;

function ReturnPlatformPort(Device: PPlatformDevice): Boolean;
var
  Port: PSerialPort;
  WereEnabled: Boolean;
begin
  Port := PortOfPlatform(Device);
  if (Port = nil) or not Port^.IsStopped then
    Exit(False);
  if Port^.IsInterruptDriven and not ConnectPlatformInterrupt(Device, 0, @HandleSerialInterrupt, Port) then
    Port^.IsInterruptDriven := False;
  WereEnabled := LockSerialPort(Port^);
  Port^.IsStopped := False;
  Port^.Hardware.InterruptsAllowed := Port^.IsInterruptDriven;
  ResetSerialHardware(Port^.Hardware);
  if Port^.IsOpenForData then
  begin
    ApplySerialSettings(Port^.Hardware, Port^.Settings);
    Port^.UartWatchesCts := (Port^.Settings.FlowControl = SerialFlowRtsCts) and
      SetSerialHardwareFlowControl(Port^.Hardware, True);
    ApplyModemOutputsLocked(Port^);
    SetSerialBreak(Port^.Hardware, Port^.IsBreakOn);
    SetSerialLoopback(Port^.Hardware, Port^.IsLoopbackOn);
    EnableSerialInterrupts(Port^.Hardware, True);
    ServiceSerialPortLocked(Port^);
  end;
  UnlockSerialPort(Port^, WereEnabled);
  UpdateSerialPortPolling(Port^);
  RefreshSerialPortEvents(Port^);
  if Port^.IsInterruptDriven then
    SayPort(Port^, 'its driver started again: the UART set up as its opener had it, interrupts')
  else
    SayPort(Port^, 'its driver started again: the UART set up as its opener had it, polled');
  Result := True;
end;

function InitializeSerialPorts: Integer;
begin
  PortCount := 0;
  EdgeLineCount := 0;
  WriteConsoleLine;
  SerialDriver := CreateSerialDriver;
  if SerialDriver = nil then
    Exit(0);
  DiscoverSerialPorts(@AddPort);
  SerialPortStopping := @StopPlatformPort;
  SerialPortReturning := @ReturnPlatformPort;
  if PortCount > 0 then
    RegisterPowerHandler('serial ports', PowerStageDevices, nil, @ResumeSerialPorts, nil);
  Result := PortCount;
end;

end.
