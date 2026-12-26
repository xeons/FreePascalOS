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
  Broadcom's UART Bluetooth (the Raspberry Pi 5's CYW43455), after
  Linux 7.3.7's drivers/bluetooth/hci_bcm.c (the serdev probe for the
  device tree, bcm_open, bcm_gpio_set_power, bcm_setup), btbcm.c
  (BroadcomBluetooth.Setup), hci_serdev.c and hci_h4.c, on the UART of
  drivers/tty/serial/8250/8250_bcm7271.c (PORT_BCM7271 in 8250_port.c:
  a 16550 with 32-byte FIFOs and auto RTS/CTS, its registers 4 bytes
  apart, its clock from clock-frequency).

  Linux makes the UART a serdev controller and binds hci_bcm to its
  child (the "brcm,bcm43438-bt" node). Here the driver takes the UART
  node itself when its child is one of hci_bcm's devices (no other
  driver has a use for that UART: it is wired to the Bluetooth chip
  alone), and reads the child's settings: max-speed (3000000 on the Pi
  5), shutdown-gpios (BT_ON, gio 29), brcm,requires-autobaud-mode.
  host-wakeup and device-wakeup are absent on the Pi 5 (so is the sleep
  mode they would allow, bcm_setup_sleep).

  Receiving: the UART's interrupt takes the bytes out of the FIFO into
  a ring and queues a deferred call, which runs the H4 parser and hands
  each packet to the stack (QueueReceivedPacket). With auto flow control
  the UART drops RTS itself when its FIFO fills, so a full ring only
  pauses the receive interrupt until the deferred call has emptied it.
  Sending: the controller's thread writes the packet's type and bytes as
  the transmitter has room (32 at a time), the UART pausing itself while
  the chip holds CTS off.

  The setup (the controller's VendorSetup): the chip powered (BT_ON
  high, 100 ms) with RTS held off, as drive_rts_on_open does for the
  43438 family, then hci_uart_setup's speeds and bcm_setup: Reset, Read
  Local Version, Broadcom's verbose config, features and the local name,
  the patch (brcm/BCM4345C0.raspberrypi,5-model-b.hcd, then
  brcm/BCM4345C0.hcd, then brcm/BCM...), the speed again (3000000 Bd:
  Update UART Baud Rate, then the UART), the first steps once more and
  the address check.
}
unit Drivers.BroadcomBluetooth;

{$mode objfpc}

interface

procedure RegisterBroadcomBluetoothDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.Clock,
  Kernel.Scheduler,
  Kernel.Arch.TrapFrame,
  Kernel.Interrupts,
  Kernel.DeferredCalls,
  Debug.Output,
  DeviceTree.Blob,
  Firmware.DeviceTree,
  Io.Firmware,
  Io.PlatformDevices,
  Io.PlatformProperties,
  Io.DeviceMatching,
  Io.DeviceTreeMatching,
  Io.DeviceNodes,
  Io.DeviceTreeBus,
  Io.DeviceTreeDrivers,
  Io.GpioControllers,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.Thread,
  BroadcomBluetooth.Setup;

const
  { serial_reg.h. }
  RegisterData = 0;
  RegisterInterruptEnable = 1;
  RegisterInterruptIdentity = 2;
  RegisterFifoControl = 2;
  RegisterLineControl = 3;
  RegisterModemControl = 4;
  RegisterLineStatus = 5;
  InterruptEnableReceive = $01;
  InterruptEnableLineStatus = $04;
  FifoEnable = $01;
  FifoClearReceive = $02;
  FifoClearTransmit = $04;
  { PORT_BCM7271's fcr: UART_FCR_ENABLE_FIFO | UART_FCR_R_TRIG_01. }
  FifoReceiveTrigger01 = $40;
  LineControlWordLength8 = $03;
  LineControlDivisorLatch = $80;
  ModemControlDtr = $01;
  ModemControlRts = $02;
  ModemControlOut2 = $08;
  ModemControlAutoFlow = $20;
  LineStatusDataReady = $01;
  LineStatusTransmitEmpty = $20;
  LineStatusTransmitterIdle = $40;
  { PORT_BCM7271's tx_loadsz. }
  TransmitLoadBytes = 32;

  ReceiveRingBytes = 8192;
  TransmitTimeoutMilliseconds = 1000;
  ShutdownWaitMilliseconds = 10000;
  { Linux's manufacturer for the controller (bcm_proto.manufacturer). }
  BroadcomManufacturer = 15;

  BluetoothIds: array[0..12] of PChar = ('brcm,bcm20702a1', 'brcm,bcm4329-bt', 'brcm,bcm4330-bt',
    'brcm,bcm4334-bt', 'brcm,bcm4345c5', 'brcm,bcm43430a0-bt', 'brcm,bcm43430a1-bt', 'brcm,bcm43438-bt',
    'brcm,bcm4349-bt', 'brcm,bcm43540-bt', 'brcm,bcm4335a0', 'cypress,cyw4373a0-bt', 'infineon,cyw55572-bt');
  UartIds: array[0..0] of PChar = ('brcm,bcm7271-uart');

type
  PBroadcomBluetooth = ^TBroadcomBluetooth;
  TBroadcomBluetooth = record
    Platform: PPlatformDevice;
    Node: PDeviceNode;
    ChildNode: LongInt;
    Registers: PByte;
    Clock: LongWord;
    InterruptConnected: Boolean;
    Shutdown: TGpioLine;
    HasShutdown: Boolean;
    { shutdown-gpios is there but its controller had no driver yet: looked
      for again when the controller is set up. }
    ShutdownPending: Boolean;
    Powered: Boolean;
    { bcm_device_data's: drive_rts_on_open (the 43438 and 4349). }
    DriveRtsOnOpen: Boolean;
    NoEarlySetBaudRate: Boolean;
    NoUartClockSet: Boolean;
    AutobaudMode: Boolean;
    ModemControl: Byte;
    InterruptEnable: Byte;
    { The ring: the interrupt handler moves Head, the deferred call Tail. }
    Ring: array[0..ReceiveRingBytes - 1] of Byte;
    Head: LongWord;
    Tail: LongWord;
    ReceivePaused: Boolean;
    Overruns: LongWord;
    ReceiveCall: TDeferredCall;
    Receiver: TH4Receiver;
    Controller: PBluetoothController;
    Setup: TBroadcomSetupState;
    { The firmware file (RequestDeviceFirmware's answer). }
    FileArrived: TEvent;
    FileData: PByte;
    FileSize: QWord;
    FileIndex: LongInt;
    SendBuffer: array[0..H4MaximumPacketBytes] of Byte;
  end;

var
  BluetoothMatches: array[0..1] of TDeviceMatch;
  BluetoothDescription: TDriverDescription;

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('hci_bcm');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure SayWith(Text, Detail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('hci_bcm');
  DebugWrite(Text);
  if Detail <> nil then
    DebugWrite(Detail);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SayNumber(Text: PChar; Value: Int64);
begin
  DebugBeginMessage;
  DebugWriteTag('hci_bcm');
  DebugWrite(Text);
  DebugWriteSignedDecimal(Value);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- The UART ------------------------------------------------------------------------------------- }

function ReadUart(Device: PBroadcomBluetooth; Index: LongWord): Byte; inline;
begin
  Result := Byte(PLongWord(Device^.Registers + (Index shl 2))^);
end;

procedure WriteUart(Device: PBroadcomBluetooth; Index: LongWord; Value: Byte); inline;
begin
  PLongWord(Device^.Registers + (Index shl 2))^ := Value;
end;

{ serial8250_do_set_termios's divisor: the clock over 16 times the speed,
  rounded. }
procedure SetUartSpeed(Device: PBroadcomBluetooth; Speed: LongWord);
var
  Divisor: LongWord;
begin
  if (Speed = 0) or (Device^.Clock = 0) then
    Exit;
  Divisor := (Device^.Clock + Speed * 8) div (Speed * 16);
  if Divisor = 0 then
    Divisor := 1;
  WriteUart(Device, RegisterLineControl, LineControlWordLength8 or LineControlDivisorLatch);
  WriteUart(Device, RegisterData, Divisor and $FF);
  WriteUart(Device, RegisterInterruptEnable, (Divisor shr 8) and $FF);
  WriteUart(Device, RegisterLineControl, LineControlWordLength8);
end;

{ serdev_device_set_flow_control and set_rts: the UART watching CTS and
  driving RTS itself (UART_MCR_AFE), or RTS as asked. }
procedure SetFlowControl(Device: PBroadcomBluetooth; Enabled, Rts: Boolean);
begin
  Device^.ModemControl := ModemControlDtr or ModemControlOut2;
  if Enabled then
    Device^.ModemControl := Device^.ModemControl or ModemControlAutoFlow;
  if Rts then
    Device^.ModemControl := Device^.ModemControl or ModemControlRts;
  WriteUart(Device, RegisterModemControl, Device^.ModemControl);
end;

procedure InitializeUart(Device: PBroadcomBluetooth);
begin
  WriteUart(Device, RegisterInterruptEnable, 0);
  WriteUart(Device, RegisterFifoControl, FifoEnable or FifoClearReceive or FifoClearTransmit);
  WriteUart(Device, RegisterFifoControl, FifoEnable or FifoReceiveTrigger01);
  SetUartSpeed(Device, BroadcomInitSpeed);
  SetFlowControl(Device, True, True);
  while (ReadUart(Device, RegisterLineStatus) and LineStatusDataReady) <> 0 do
    ReadUart(Device, RegisterData);
end;

{ The UART's interrupt: the FIFO into the ring, the rest deferred. }
procedure UartInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Device: PBroadcomBluetooth;
  Head: LongWord;
begin
  Device := PBroadcomBluetooth(Context);
  ReadUart(Device, RegisterInterruptIdentity);
  Head := Device^.Head;
  while (ReadUart(Device, RegisterLineStatus) and LineStatusDataReady) <> 0 do
  begin
    if Head - Device^.Tail >= ReceiveRingBytes then
    begin
      { The ring is full: no more taken until the deferred call has
        emptied it (RTS drops as the FIFO fills). }
      Device^.ReceivePaused := True;
      Device^.InterruptEnable := 0;
      WriteUart(Device, RegisterInterruptEnable, 0);
      Break;
    end;
    Device^.Ring[Head mod ReceiveRingBytes] := ReadUart(Device, RegisterData);
    Inc(Head);
  end;
  { The bytes before the count that says they are there. }
  FullMemoryBarrier;
  Device^.Head := Head;
  QueueDeferredCall(Device^.ReceiveCall);
end;

procedure DeliverPacket(Context: Pointer; Kind: Byte; Packet: PByte; Length: LongWord);
var
  Device: PBroadcomBluetooth;
begin
  Device := PBroadcomBluetooth(Context);
  if Device^.Controller = nil then
    Exit;
  case Kind of
    H4Event: QueueReceivedPacket(Device^.Controller, HciEventPacket, Packet, Length);
    H4Acl: QueueReceivedPacket(Device^.Controller, HciAclPacket, Packet, Length);
    H4Sco: QueueReceivedPacket(Device^.Controller, HciScoPacket, Packet, Length);
  end;
  WakeController(Device^.Controller);
end;

{ Dispatch level: the ring through the H4 parser. }
procedure ReceiveDeferred(Context: Pointer);
var
  Device: PBroadcomBluetooth;
  Head, Count, Start: LongWord;
begin
  Device := PBroadcomBluetooth(Context);
  Head := Device^.Head;
  FullMemoryBarrier;
  while Device^.Tail <> Head do
  begin
    Start := Device^.Tail mod ReceiveRingBytes;
    Count := Head - Device^.Tail;
    if Count > ReceiveRingBytes - Start then
      Count := ReceiveRingBytes - Start;
    FeedH4Receiver(Device^.Receiver, @Device^.Ring[Start], Count);
    FullMemoryBarrier;
    Inc(Device^.Tail, Count);
    Head := Device^.Head;
    FullMemoryBarrier;
  end;
  if Device^.ReceivePaused then
  begin
    Device^.ReceivePaused := False;
    Device^.InterruptEnable := InterruptEnableReceive or InterruptEnableLineStatus;
    WriteUart(Device, RegisterInterruptEnable, Device^.InterruptEnable);
  end;
end;

{ Passive level, the controller's thread: the packet's type, then its
  bytes as the transmitter takes them. }
function WritePacket(Device: PBroadcomBluetooth; Kind: Byte; Packet: PByte; Length: LongWord): Boolean;
var
  Sent, Index: LongWord;
  Deadline: QWord;
begin
  Result := False;
  if Length > H4MaximumPacketBytes then
    Exit;
  Device^.SendBuffer[0] := Kind;
  MoveMemory(@Device^.SendBuffer[1], Packet, Length);
  Inc(Length);
  Sent := 0;
  Deadline := UptimeMilliseconds + TransmitTimeoutMilliseconds;
  while Sent < Length do
  begin
    if (ReadUart(Device, RegisterLineStatus) and LineStatusTransmitEmpty) = 0 then
    begin
      if UptimeMilliseconds > Deadline then
      begin
        Say('the UART did not send (CTS held off)');
        Exit;
      end;
      YieldExecution;
      Continue;
    end;
    Index := 0;
    while (Index < TransmitLoadBytes) and (Sent < Length) do
    begin
      WriteUart(Device, RegisterData, Device^.SendBuffer[Sent]);
      Inc(Sent);
      Inc(Index);
    end;
  end;
  Result := True;
end;

function SendCommand(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
begin
  Result := WritePacket(PBroadcomBluetooth(Context), H4Command, Packet, Length);
end;

function SendAcl(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
begin
  Result := WritePacket(PBroadcomBluetooth(Context), H4Acl, Packet, Length);
end;

{ --- The setup's hooks ---------------------------------------------------------------------------- }

function RunCommand(Context: Pointer; Opcode: Word; Parameters: PByte; Length: LongWord; Reply: PByte;
  Capacity: LongWord; out ReplyLength: LongWord): Byte;
var
  Device: PBroadcomBluetooth;
begin
  Device := PBroadcomBluetooth(Context);
  Result := RunControllerCommand(Device^.Controller, Opcode, Parameters, Length, Reply, Capacity, ReplyLength,
    InitTimeoutMilliseconds);
end;

procedure SetHostSpeed(Context: Pointer; Speed: LongWord);
var
  Device: PBroadcomBluetooth;
  Deadline: QWord;
begin
  Device := PBroadcomBluetooth(Context);
  { What was written goes out at the old speed first. }
  Deadline := UptimeMilliseconds + 100;
  while ((ReadUart(Device, RegisterLineStatus) and LineStatusTransmitterIdle) = 0) and (UptimeMilliseconds < Deadline) do
    YieldExecution;
  SetUartSpeed(Device, Speed);
end;

procedure SleepFor(Context: Pointer; Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

procedure FileChosen(Context: Pointer; Data: PByte; Size: QWord; NameIndex: LongInt);
var
  Device: PBroadcomBluetooth;
begin
  Device := PBroadcomBluetooth(Context);
  Device^.FileData := Data;
  Device^.FileSize := Size;
  Device^.FileIndex := NameIndex;
  SignalEvent(Device^.FileArrived);
end;

function LoadFirmware(Context: Pointer; Names: PPChar; Count: Integer; out Data: PByte; out Size: LongWord;
  out Index: Integer): Boolean;
var
  Device: PBroadcomBluetooth;
begin
  Device := PBroadcomBluetooth(Context);
  Data := nil;
  Size := 0;
  Index := -1;
  ResetEvent(Device^.FileArrived);
  Device^.FileData := nil;
  Device^.FileIndex := -1;
  RequestDeviceFirmware(nil, Names, Count, FirmwareOptional, @FileChosen, Device);
  WaitForEventWithOptions(Device^.FileArrived, 30000, False);
  Result := (Device^.FileData <> nil) and (Device^.FileIndex >= 0) and (Device^.FileSize <= High(LongWord));
  if not Result then
    Exit;
  Data := Device^.FileData;
  Size := LongWord(Device^.FileSize);
  Index := Device^.FileIndex;
  SayWith('loaded ', Names[Index]);
end;

procedure ReleaseFile(Context: Pointer; Data: PByte);
begin
  ReleaseFirmware(Data);
end;

procedure SayHook(Context: Pointer; Text: PChar);
begin
  Say(Text);
end;

{ bcm_gpio_set_power. }
procedure SetPower(Device: PBroadcomBluetooth; Powered: Boolean);
begin
  if Device^.HasShutdown then
    SetDeviceTreeGpioLine(Device^.Shutdown, Powered);
  SleepMilliseconds(PowerOnDelayMilliseconds);
  Device^.Powered := Powered;
end;

{ bcm_open's power on, then hci_uart_setup and bcm_setup. }
function VendorSetup(Controller: PBluetoothController): Boolean;
var
  Device: PBroadcomBluetooth;
  Hooks: TBroadcomSetupHooks;
  Error: LongInt;
  Deadline: QWord;
begin
  Device := PBroadcomBluetooth(Controller^.VendorState);
  SetSetupMessage(Controller, 'powering the controller');
  { As a serdev probe waits for its GPIO controller (-EPROBE_DEFER). }
  Deadline := UptimeMilliseconds + ShutdownWaitMilliseconds;
  while Device^.ShutdownPending and not Device^.HasShutdown and (UptimeMilliseconds < Deadline) do
  begin
    Device^.HasShutdown := FindDeviceTreeGpioLine(Device^.ChildNode, 'shutdown-gpios', 0, Device^.Shutdown);
    if not Device^.HasShutdown then
      SleepMilliseconds(100);
  end;
  if Device^.ShutdownPending and not Device^.HasShutdown then
  begin
    Say('shutdown-gpios'' controller (BT_ON) has no driver: the chip cannot be powered');
    SetControllerText(Controller^.Message, 'BT_ON''s GPIO controller has no driver');
    Exit(False);
  end;
  Device^.ShutdownPending := False;
  if not Device^.Powered then
  begin
    if Device^.DriveRtsOnOpen then
      SetFlowControl(Device, False, False);
    SetUartSpeed(Device, BroadcomInitSpeed);
    SetPower(Device, True);
    if Device^.DriveRtsOnOpen then
      SetFlowControl(Device, True, True);
  end;
  ResetH4Receiver(Device^.Receiver);
  FillMemory(@Hooks, SizeOf(Hooks), 0);
  Hooks.Context := Device;
  Hooks.RunCommand := @RunCommand;
  Hooks.SetHostSpeed := @SetHostSpeed;
  Hooks.Sleep := @SleepFor;
  Hooks.LoadFirmware := @LoadFirmware;
  Hooks.ReleaseFirmware := @ReleaseFile;
  Hooks.Say := @SayHook;
  SetSetupMessage(Controller, 'loading the patch');
  Error := RunBroadcomSetup(Hooks, Device^.Setup);
  if Error <> 0 then
  begin
    if Device^.Setup.Failure <> nil then
    begin
      Say(Device^.Setup.Failure);
      SetControllerText(Controller^.Message, Device^.Setup.Failure);
    end
    else
      SetControllerText(Controller^.Message, 'the Broadcom setup failed');
    Exit(False);
  end;
  if Device^.Setup.HardwareName <> nil then
    SayWith('chip ', Device^.Setup.HardwareName);
  if Device^.Setup.FirmwareLoaded then
  begin
    SetControllerText(Controller^.Firmware, @Device^.Setup.FirmwareName[0]);
    if Device^.Setup.PatchFailed then
      Say('the patch failed: the controller runs its ROM');
  end;
  SayWith('local name ', @Device^.Setup.LocalName[0]);
  Controller^.Quirks := Controller^.Quirks or BluetoothQuirkStrictDuplicateFilter;
  if Device^.Setup.InvalidAddress then
    Controller^.Quirks := Controller^.Quirks or BluetoothQuirkInvalidAddress;
  Result := True;
end;

{ --- The driver ----------------------------------------------------------------------------------- }

{ The UART's child that hci_bcm drives. }
function FindBluetoothChild(TreeNode: LongInt): LongInt;
var
  Tree: PDeviceTree;
  Child: LongInt;
  Index: Integer;
begin
  Result := NoNode;
  Tree := SystemDeviceTree;
  if (Tree = nil) or (TreeNode = NoDeviceTreeNode) then
    Exit;
  Child := FirstChildNode(Tree^, TreeNode);
  while Child <> NoNode do
  begin
    if NodeIsEnabled(Tree^, Child) then
      for Index := 0 to High(BluetoothIds) do
        if NodeIsCompatible(Tree^, Child, BluetoothIds[Index]) then
          Exit(Child);
    Child := NextSiblingNode(Tree^, Child);
  end;
end;

{ btbcm_get_board_name: the root's first compatible, '/' as '-'. }
procedure ReadBoard(Device: PBroadcomBluetooth);
var
  Tree: PDeviceTree;
  Prop: TDeviceTreeProperty;
  Text: PChar;
  Index: Integer;
begin
  Device^.Setup.Board[0] := #0;
  Tree := SystemDeviceTree;
  if (Tree = nil) or not FindProperty(Tree^, RootNode(Tree^), 'compatible', Prop) then
    Exit;
  Text := PropertyString(Prop, 0);
  if Text = nil then
    Exit;
  Index := 0;
  while (Text[Index] <> #0) and (Index < High(Device^.Setup.Board)) do
  begin
    if Text[Index] = '/' then
      Device^.Setup.Board[Index] := '-'
    else
      Device^.Setup.Board[Index] := Text[Index];
    Inc(Index);
  end;
  Device^.Setup.Board[Index] := #0;
end;

{ bcm_of_probe and bcm_get_resources. }
procedure ReadChildSettings(Device: PBroadcomBluetooth);
var
  Tree: PDeviceTree;
  Speed: LongWord;
begin
  Tree := SystemDeviceTree;
  Device^.Setup.InitSpeed := 0;
  Device^.Setup.OperatingSpeed := 0;
  if ReadCellProperty(Tree^, Device^.ChildNode, 'max-speed', Speed) then
    Device^.Setup.OperatingSpeed := Speed;
  Device^.AutobaudMode := NodeHasProperty(Tree^, Device^.ChildNode, 'brcm,requires-autobaud-mode');
  Device^.DriveRtsOnOpen := NodeIsCompatible(Tree^, Device^.ChildNode, 'brcm,bcm43438-bt') or
    NodeIsCompatible(Tree^, Device^.ChildNode, 'brcm,bcm4349-bt');
  Device^.NoEarlySetBaudRate := NodeIsCompatible(Tree^, Device^.ChildNode, 'brcm,bcm43540-bt');
  Device^.NoUartClockSet := NodeIsCompatible(Tree^, Device^.ChildNode, 'cypress,cyw4373a0-bt');
  Device^.Setup.NoUartClockSet := Device^.NoUartClockSet;
  Device^.HasShutdown := FindDeviceTreeGpioLine(Device^.ChildNode, 'shutdown-gpios', 0, Device^.Shutdown);
  { bcm_serdev_probe: without a reset line the chip keeps its default
    speed. }
  if not Device^.HasShutdown then
  begin
    if NodeHasProperty(Tree^, Device^.ChildNode, 'shutdown-gpios') then
      Device^.ShutdownPending := True
    else
    begin
      Say('No reset resource, using default baud rate');
      Device^.Setup.OperatingSpeed := Device^.Setup.InitSpeed;
    end;
  end;
end;

function StartBluetooth(Node: PDeviceNode): TDeviceStartStatus;
var
  Platform: PPlatformDevice;
  Device: PBroadcomBluetooth;
  Child: LongInt;
  Length: QWord;
  Value: QWord;
  Transport: TBluetoothTransport;
begin
  Result := DeviceStartDeclined;
  Platform := PlatformDeviceOfNode(Node);
  if Platform = nil then
    Exit;
  Child := FindBluetoothChild(Platform^.DeviceTreeNode);
  if Child = NoNode then
    Exit;
  if BluetoothController <> nil then
  begin
    SetNodeReason(Node, 'another Bluetooth controller is driven already');
    Exit;
  end;
  Device := AllocateZeroedKernelMemory(SizeOf(TBroadcomBluetooth));
  if Device = nil then
    Exit(DeviceStartFailed);
  Device^.Platform := Platform;
  Device^.Node := Node;
  Device^.ChildNode := Child;
  Device^.Registers := PByte(MapPlatformMemory(Platform, 0, Length));
  if Device^.Registers = nil then
  begin
    FreeKernelMemory(Device);
    SetNodeReason(Node, 'its registers could not be mapped');
    Exit(DeviceStartFailed);
  end;
  if PlatformPropertyInteger(Platform, 'clock-frequency', Value) and (Value <= High(LongWord)) then
    Device^.Clock := LongWord(Value);
  if Device^.Clock = 0 then
  begin
    FreeKernelMemory(Device);
    SetNodeReason(Node, 'no clock-frequency: the UART''s speed cannot be set');
    Exit(DeviceStartFailed);
  end;
  ReadBoard(Device);
  ReadChildSettings(Device);
  InitializeEvent(Device^.FileArrived, EventKindNotification, False);
  InitializeDeferredCall(Device^.ReceiveCall, @ReceiveDeferred, Device);
  Device^.Receiver.Deliver := @DeliverPacket;
  Device^.Receiver.Context := Device;
  ResetH4Receiver(Device^.Receiver);
  InitializeUart(Device);
  { bcm_serdev_probe: powered down until the controller opens. }
  if Device^.HasShutdown then
    SetPower(Device, False);
  Device^.InterruptConnected := ConnectPlatformInterrupt(Platform, 0, @UartInterrupt, Device);
  if not Device^.InterruptConnected then
  begin
    FreeKernelMemory(Device);
    SetNodeReason(Node, 'its interrupt could not be connected');
    Exit(DeviceStartFailed);
  end;
  Device^.InterruptEnable := InterruptEnableReceive or InterruptEnableLineStatus;
  WriteUart(Device, RegisterInterruptEnable, Device^.InterruptEnable);
  FillMemory(@Transport, SizeOf(Transport), 0);
  Transport.SendCommand := @SendCommand;
  Transport.SendAcl := @SendAcl;
  Transport.Context := Device;
  Device^.Controller := CreateBluetoothController(Transport, BroadcomManufacturer, 0,
    'Broadcom UART Bluetooth (hci_bcm)');
  if Device^.Controller = nil then
  begin
    WriteUart(Device, RegisterInterruptEnable, 0);
    DisconnectPlatformInterrupt(Platform, 0, @UartInterrupt, Device);
    CancelDeferredCall(Device^.ReceiveCall);
    FreeKernelMemory(Device);
    Exit(DeviceStartFailed);
  end;
  Device^.Controller^.Node := Node;
  Device^.Controller^.VendorSetup := @VendorSetup;
  Device^.Controller^.VendorState := Device;
  Node^.DriverContext := Device;
  SayNumber('the Bluetooth UART, operating speed (Bd) ', Device^.Setup.OperatingSpeed);
  NoteDeviceTaken(Node);
  StartBluetoothThread(Device^.Controller);
  Result := DeviceStartOk;
end;

function StopBluetooth(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  { The stack keeps its controller for the system's life (no remove
    of a controller that is not on a removable bus). }
  Result := False;
end;

procedure RegisterBroadcomBluetoothDriver;
begin
  FillCompatibleMatches(BluetoothMatches, UartIds);
  RegisterDeviceTreeDriver(BluetoothDescription, 'hci_bcm', @BluetoothMatches[0], DeviceServicePlatform,
    @StartBluetooth);
  BluetoothDescription.StopDevice := @StopBluetooth;
end;

end.
