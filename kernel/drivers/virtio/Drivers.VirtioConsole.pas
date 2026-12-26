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
  virtio-console (virtio 1.x section 5.3; Linux 7.3.7's drivers/char/
  virtio_console.c and uapi/linux/virtio_console.h), with multiport and
  the console port: QEMU's virtio-serial-pci (virtserialport,
  virtconsole) and virtconsole on virtio-mmio.

  Features: VIRTIO_CONSOLE_F_SIZE (0) and VIRTIO_CONSOLE_F_MULTIPORT
  (1), as Linux's table (EMERG_WRITE is not asked for). Without
  multiport the device is one console port (port 0) on queues 0 and 1,
  its size read from the configuration (cols at 0, rows at 2) when SIZE
  was agreed and at each configuration change. With it, max_nr_ports
  (at 4; 0 or above VIRTCONS_MAX_PORTS, 0x8000, refused: "Invalidate
  max_nr_ports") ports, each with an input and an output queue: port 0
  on queues 0 and 1, the control queues on 2 and 3 (control-i,
  control-o), port N on 2N+2 and 2N+3 (init_vqs).

  The control protocol (struct virtio_console_control: id u32, event
  u16, value u16): the driver says DEVICE_READY 1 (id BAD_ID) once the
  control queue is filled; the host says PORT_ADD (a port id below
  max_nr_ports: the port is made, its input queue filled with page
  sized buffers and PORT_READY 1 said; an id already there gets
  PORT_READY 1 again), PORT_REMOVE (unplug_port), CONSOLE_PORT 1 (the
  port is a console: hvcN, guest connected, PORT_OPEN 1 said), RESIZE
  (a console's rows and cols after the packet), PORT_OPEN (the host
  side connected or not: readers woken, a closed host's buffers taken
  back) and PORT_NAME (the bytes after the packet, once; kept as the
  node's property "portN.name" and logged). A packet for a port that is
  not there (other than PORT_ADD) is dropped. Control messages out go
  one at a time, waited for (__send_control_msg's spin).

  Each port is a character device "vport<D>p<N>" (D: the console
  devices counted from 0, as Linux's vdev index), a console port also
  "hvc<K>" (Linux's hvc, K from 0). One open at a time (EBUSY); opening
  says PORT_OPEN 1 and closing PORT_OPEN 0 and drops what was not read;
  a vport of a console port refuses opens (ENXIO, "done via /dev/hvc").
  A read waits for data (alertable) and returns 0 when the host side is
  not connected and nothing waits (port_fops_read); data that comes
  while nobody has the port open is discarded (in_intr). A write takes
  up to 32 KiB at a time, waits while the host is not connected or the
  port's buffers are all with the host (will_write_block), and returns
  what it queued. Here each port has OutputBufferCount buffers of that
  size (Linux allocates one per write); the input buffers are a page
  each, as Linux's fill_queue.

  The interrupt (any queue, or a configuration change) queues a
  deferred call that wakes the device's thread, which takes the control
  queue's and the ports' used buffers (Linux's control_work and in_intr)
  and reads a new size.

  Left: the kernel log on a console port (Linux's hvc console= output)
  and a login on hvcN; ports above MaximumPorts (32: QEMU's default
  max_ports is 31) are refused as out of bounds.
}
unit Drivers.VirtioConsole;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterVirtioConsoleDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Arch.TrapFrame,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.DeferredCalls,
  Kernel.Threads,
  Processes.Thread,
  Io.Dma,
  Io.Manager,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.SubFunctionMatching,
  Io.TextBuffers,
  Debug.Output,
  Drivers.VirtioPci,
  Drivers.VirtioUsedRing;

const
  DriverName = 'virtio-console';
  TransitionalConsoleDeviceId = $1003;

  FeatureSize = 0;
  FeatureMultiport = 1;

  ConfigurationColumns = 0;
  ConfigurationRows = 2;
  ConfigurationMaximumPorts = 4;

  { struct virtio_console_control's events. }
  ControlDeviceReady = 0;
  ControlPortAdd = 1;
  ControlPortRemove = 2;
  ControlPortReady = 3;
  ControlConsolePort = 4;
  ControlResize = 5;
  ControlPortOpen = 6;
  ControlPortName = 7;
  ControlPacketBytes = 8;
  BadPortId = $FFFFFFFF;
  VirtconsMaximumPorts = $8000;

  MaximumPorts = 32;
  MaximumQueues = 2 * (MaximumPorts + 1);
  PageBytes = 4096;
  OutputBufferBytes = 32 * 1024;
  OutputBufferCount = 4;
  PortNameLength = 64;
  ControlWaitMilliseconds = 1000;
  ThreadPriority = 8;
  EndMilliseconds = 5000;
  EveryoneReadWrite = $1B6;

type
  PConsoleDevice = ^TConsoleDevice;

  PConsolePort = ^TConsolePort;
  TConsolePort = record
    Console: PConsoleDevice;
    Id: LongWord;
    { Added by the host and not removed; Gone once the driver went. }
    Present: Boolean;
    Gone: Boolean;
    IsConsole: Boolean;
    HostConnected: Boolean;
    GuestConnected: Boolean;
    { A program has the vport (or hvc) open. }
    Opened: Boolean;
    InQueue: PVirtqueue;
    OutQueue: PVirtqueue;
    InBuffers: array[0..MaximumQueueSize - 1] of TDmaBuffer;
    InBufferCount: Word;
    { Used input buffers not read yet, oldest first, and how far into
      the first the reader is. }
    Ready: array[0..MaximumQueueSize - 1] of Word;
    ReadyLength: array[0..MaximumQueueSize - 1] of LongWord;
    ReadyFirst: Word;
    ReadyCount: Word;
    ReadOffset: LongWord;
    OutBuffers: array[0..OutputBufferCount - 1] of TDmaBuffer;
    OutBusy: array[0..OutputBufferCount - 1] of Boolean;
    Lock: TMutex;
    Readable: TEvent;
    Writable: TEvent;
    Name: array[0..PortNameLength - 1] of Char;
    Rows: Word;
    Columns: Word;
    BytesSent: QWord;
    BytesReceived: QWord;
    BytesDiscarded: QWord;
    PortDevice: PDeviceObject;
    ConsoleDevice: PDeviceObject;
  end;

  { What a port's device's extension holds. }
  PPortHandle = ^TPortHandle;
  TPortHandle = record
    Port: PConsolePort;
    IsHvc: Boolean;
  end;

  TConsoleDevice = record
    Node: PDeviceNode;
    Virtio: TVirtioDevice;
    Index: LongWord;
    Multiport: Boolean;
    HasSize: Boolean;
    MaximumPortCount: LongWord;
    QueueCount: Integer;
    Queues: array[0..MaximumQueues - 1] of TVirtqueue;
    QueuePointers: array[0..MaximumQueues - 1] of PVirtqueue;
    ControlBuffers: array[0..MaximumQueueSize - 1] of TDmaBuffer;
    ControlOut: TDmaBuffer;
    ControlLock: TMutex;
    Ports: array[0..MaximumPorts - 1] of PConsolePort;
    Interrupt: TDeferredCall;
    Wake: TEvent;
    Ended: TEvent;
    Stopping: Boolean;
    ThreadStarted: Boolean;
  end;

var
  PortDriver: PDriverObject;
  NextConsoleIndex: LongWord;
  NextHvcIndex: LongWord;
  Matches: array[0..2] of TDeviceMatch;
  Description: TDriverDescription;
  MmioMatches: array[0..1] of TDeviceMatch;
  MmioDescription: TDriverDescription;

procedure Say(Console: PConsoleDevice; Text: PChar; Value: Int64);
begin
  DebugBeginMessage;
  DebugWriteTag(DriverName);
  DebugWrite(@Console^.Node^.Location[0]);
  DebugWrite(': ');
  DebugWrite(Text);
  if Value >= 0 then
    DebugWriteDecimal(QWord(Value));
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Queues --------------------------------------------------------------------- }

function InQueueIndex(Id: LongWord): Integer;
begin
  if Id = 0 then
    Result := 0
  else
    Result := Integer(2 * Id + 2);
end;

{ Gives the device-writable buffer Index of Queue back (add_inbuf). }
procedure OfferInputBuffer(var Queue: TVirtqueue; constref Buffer: TDmaBuffer; Index: Word);
begin
  Queue.Descriptors[Index].Address := Buffer.DeviceAddress;
  Queue.Descriptors[Index].Length := PageBytes;
  Queue.Descriptors[Index].Flags := VirtqueueDescriptorWrite;
  Queue.Descriptors[Index].Next := 0;
  OfferVirtqueueChain(Queue, Index);
end;

{ fill_queue: a page sized buffer for every descriptor of Queue. }
function FillQueue(Console: PConsoleDevice; var Queue: TVirtqueue; Buffers: PDmaBuffer; out Count: Word): Boolean;
var
  Index: Word;
begin
  Count := 0;
  Result := False;
  Index := 0;
  while Index < Queue.Size do
  begin
    if not AllocateDmaBuffer(Console^.Virtio.Dma, PageBytes, DmaShared, Buffers[Index]) then
      Exit;
    OfferInputBuffer(Queue, Buffers[Index], Index);
    Inc(Index);
    Count := Index;
  end;
  NotifyVirtqueue(Queue);
  Result := True;
end;

{ __send_control_msg: one packet on control-o, waited for. Nothing
  without multiport. }
procedure SendControl(Console: PConsoleDevice; PortId: LongWord; Event, Value: Word);
var
  Packet: PByte;
  Queue: PVirtqueue;
  Head: Word;
  Length: LongWord;
  Started: QWord;
begin
  if not Console^.Multiport or Console^.Stopping then
    Exit;
  Queue := @Console^.Queues[3];
  AcquireMutex(Console^.ControlLock);
  Packet := Console^.ControlOut.Address;
  PLongWord(Packet)^ := PortId;
  PWord(Packet + 4)^ := Event;
  PWord(Packet + 6)^ := Value;
  Queue^.Descriptors[0].Address := Console^.ControlOut.DeviceAddress;
  Queue^.Descriptors[0].Length := ControlPacketBytes;
  Queue^.Descriptors[0].Flags := 0;
  Queue^.Descriptors[0].Next := 0;
  OfferVirtqueueChain(Queue^, 0);
  NotifyVirtqueue(Queue^);
  Started := UptimeMilliseconds;
  while not TakeVirtqueueUsedChain(Queue^, Head, Length) do
  begin
    if UptimeMilliseconds - Started > ControlWaitMilliseconds then
      Break;
    SleepMilliseconds(1);
  end;
  ReleaseMutex(Console^.ControlLock);
end;

{ --- Ports ---------------------------------------------------------------------- }

function FindPort(Console: PConsoleDevice; Id: LongWord): PConsolePort;
begin
  Result := nil;
  if (Id < MaximumPorts) and (Console^.Ports[Id] <> nil) and Console^.Ports[Id]^.Present then
    Result := Console^.Ports[Id];
end;

{ The ready state the events show (the port's lock held): readable when
  data waits, the host is gone or the port is (port_fops_read would not
  wait); writable when a buffer is free and the host is there. }
procedure RefreshPortEvents(Port: PConsolePort);
var
  Index: Integer;
  Free: Boolean;
begin
  if (Port^.ReadyCount > 0) or not Port^.HostConnected or not Port^.Present or Port^.Gone then
    SignalEvent(Port^.Readable)
  else
    ResetEvent(Port^.Readable);
  Free := False;
  for Index := 0 to OutputBufferCount - 1 do
    if not Port^.OutBusy[Index] then
      Free := True;
  if (Free and Port^.HostConnected) or not Port^.Present or Port^.Gone then
    SignalEvent(Port^.Writable)
  else
    ResetEvent(Port^.Writable);
end;

{ reclaim_consumed_buffers (the lock held). }
procedure ReclaimOutput(Port: PConsolePort);
var
  Head: Word;
  Length: LongWord;
begin
  while TakeVirtqueueUsedChain(Port^.OutQueue^, Head, Length) do
    if Head < OutputBufferCount then
      Port^.OutBusy[Head] := False;
end;

{ get_inbuf for every used buffer (the lock held). }
procedure TakeInput(Port: PConsolePort);
var
  Head: Word;
  Length: LongWord;
  Slot: Word;
begin
  while TakeVirtqueueUsedChain(Port^.InQueue^, Head, Length) do
  begin
    if (Head >= Port^.InBufferCount) or (Port^.ReadyCount >= MaximumQueueSize) then
      Continue;
    Length := ClampUsedLength(Length, PageBytes);
    Slot := (Port^.ReadyFirst + Port^.ReadyCount) mod MaximumQueueSize;
    Port^.Ready[Slot] := Head;
    Port^.ReadyLength[Slot] := Length;
    Inc(Port^.ReadyCount);
    Inc(Port^.BytesReceived, Length);
  end;
end;

{ The first ready buffer read to its end: back to the device. }
procedure ReturnFirstReady(Port: PConsolePort);
var
  Head: Word;
begin
  Head := Port^.Ready[Port^.ReadyFirst];
  Port^.ReadyFirst := (Port^.ReadyFirst + 1) mod MaximumQueueSize;
  Dec(Port^.ReadyCount);
  Port^.ReadOffset := 0;
  OfferInputBuffer(Port^.InQueue^, Port^.InBuffers[Head], Head);
end;

{ discard_port_data (the lock held). }
procedure DiscardInput(Port: PConsolePort);
var
  Discarded: Boolean;
begin
  TakeInput(Port);
  Discarded := Port^.ReadyCount > 0;
  while Port^.ReadyCount > 0 do
  begin
    Inc(Port^.BytesDiscarded, Port^.ReadyLength[Port^.ReadyFirst] - Port^.ReadOffset);
    ReturnFirstReady(Port);
  end;
  if Discarded then
    NotifyVirtqueue(Port^.InQueue^);
end;

procedure FormatPortName(Console: PConsoleDevice; Id: LongWord; Name: PChar; Capacity: PtrUInt);
begin
  Name[0] := #0;
  AppendText(Name, Capacity, 'vport');
  AppendDecimalText(Name, Capacity, Console^.Index);
  AppendText(Name, Capacity, 'p');
  AppendDecimalText(Name, Capacity, Id);
end;

function MakePortDevice(Port: PConsolePort; Name: PChar; IsHvc: Boolean): PDeviceObject;
var
  Handle: PPortHandle;
begin
  Result := CreateDevice(PortDriver, Name, DeviceKindCharacter, EveryoneReadWrite, SizeOf(TPortHandle));
  if Result = nil then
    Exit;
  Handle := PPortHandle(Result^.Extension);
  Handle^.Port := Port;
  Handle^.IsHvc := IsHvc;
  Result^.ReadyEvent := @Port^.Readable;
  Result^.WritableEvent := @Port^.Writable;
end;

{ init_port_console: hvcN, the guest side connected, PORT_OPEN 1. }
procedure MakeConsolePort(Port: PConsolePort);
var
  Name: array[0..15] of Char;
begin
  if Port^.IsConsole then
    Exit;
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'hvc');
  AppendDecimalText(@Name[0], SizeOf(Name), NextHvcIndex);
  Port^.ConsoleDevice := MakePortDevice(Port, @Name[0], True);
  if Port^.ConsoleDevice = nil then
    Exit;
  Inc(NextHvcIndex);
  Port^.IsConsole := True;
  Port^.GuestConnected := True;
  DebugBeginMessage;
  DebugWriteTag(DriverName);
  DebugWrite('port ');
  DebugWriteDecimal(Port^.Id);
  DebugWrite(' is the console /dev/');
  DebugWriteLine(@Name[0]);
  DebugEndMessage;
  SendControl(Port^.Console, Port^.Id, ControlPortOpen, 1);
end;

{ add_port. }
procedure AddPort(Console: PConsoleDevice; Id: LongWord);
var
  Port: PConsolePort;
  Name: array[0..31] of Char;
  Index: Integer;
begin
  Port := Console^.Ports[Id];
  if Port = nil then
  begin
    Port := AllocateZeroedKernelMemory(SizeOf(TConsolePort));
    if Port = nil then
    begin
      SendControl(Console, Id, ControlPortReady, 0);
      Exit;
    end;
    Port^.Console := Console;
    Port^.Id := Id;
    InitializeMutex(Port^.Lock);
    InitializeEvent(Port^.Readable, EventKindNotification, False);
    InitializeEvent(Port^.Writable, EventKindNotification, False);
    Port^.InQueue := @Console^.Queues[InQueueIndex(Id)];
    Port^.OutQueue := @Console^.Queues[InQueueIndex(Id) + 1];
    Console^.Ports[Id] := Port;
  end;
  AcquireMutex(Port^.Lock);
  Port^.HostConnected := False;
  Port^.GuestConnected := False;
  Port^.Name[0] := #0;
  Port^.ReadyCount := 0;
  Port^.ReadyFirst := 0;
  Port^.ReadOffset := 0;
  { Buffers stay in the queue across an unplug (virtcons_remove takes
    them): a port added again finds its queue full. }
  if Port^.InBufferCount = 0 then
    FillQueue(Console, Port^.InQueue^, @Port^.InBuffers[0], Port^.InBufferCount);
  for Index := 0 to OutputBufferCount - 1 do
    if Port^.OutBuffers[Index].Address = nil then
      AllocateDmaBuffer(Console^.Virtio.Dma, OutputBufferBytes, DmaShared, Port^.OutBuffers[Index]);
  ReleaseMutex(Port^.Lock);
  if Port^.InBufferCount = 0 then
  begin
    SendControl(Console, Id, ControlPortReady, 0);
    Exit;
  end;
  FormatPortName(Console, Id, @Name[0], SizeOf(Name));
  if Port^.PortDevice = nil then
    Port^.PortDevice := MakePortDevice(Port, @Name[0], False);
  Port^.Present := True;
  DebugBeginMessage;
  DebugWriteTag(DriverName);
  DebugWrite('port ');
  DebugWriteDecimal(Id);
  DebugWrite(': /dev/');
  DebugWriteLine(@Name[0]);
  DebugEndMessage;
  { Without multiport this is the console port. }
  if not Console^.Multiport then
  begin
    MakeConsolePort(Port);
    Port^.HostConnected := True;
  end;
  AcquireMutex(Port^.Lock);
  RefreshPortEvents(Port);
  ReleaseMutex(Port^.Lock);
  SendControl(Console, Id, ControlPortReady, 1);
end;

{ unplug_port: readers and writers let go, the devices out of /dev. }
procedure UnplugPort(Port: PConsolePort);
begin
  AcquireMutex(Port^.Lock);
  Port^.Present := False;
  Port^.HostConnected := False;
  Port^.GuestConnected := False;
  DiscardInput(Port);
  RefreshPortEvents(Port);
  ReleaseMutex(Port^.Lock);
  if Port^.ConsoleDevice <> nil then
    UnlistDevice(Port^.ConsoleDevice);
  if Port^.PortDevice <> nil then
    UnlistDevice(Port^.PortDevice);
  Port^.ConsoleDevice := nil;
  Port^.PortDevice := nil;
  Port^.IsConsole := False;
end;

{ set_console_size. }
procedure SetConsoleSize(Port: PConsolePort; Rows, Columns: Word);
begin
  if Port = nil then
    Exit;
  Port^.Rows := Rows;
  Port^.Columns := Columns;
end;

{ update_size_from_config: only without multiport, with SIZE. }
procedure UpdateSizeFromConfiguration(Console: PConsoleDevice);
begin
  if Console^.Multiport or not Console^.HasSize then
    Exit;
  SetConsoleSize(FindPort(Console, 0),
    PWord(Console^.Virtio.DeviceConfiguration + ConfigurationRows)^,
    PWord(Console^.Virtio.DeviceConfiguration + ConfigurationColumns)^);
end;

{ handle_control_message. }
procedure HandleControlMessage(Console: PConsoleDevice; Data: PByte; Length: LongWord);
var
  Id: LongWord;
  Event: Word;
  Value: Word;
  Port: PConsolePort;
  NameBytes: LongWord;
  PropertyName: array[0..31] of Char;
begin
  if Length < ControlPacketBytes then
    Exit;
  Id := PLongWord(Data)^;
  Event := PWord(Data + 4)^;
  Value := PWord(Data + 6)^;
  Port := FindPort(Console, Id);
  if (Port = nil) and (Event <> ControlPortAdd) then
    { No valid header at the start of the buffer: dropped. }
    Exit;
  case Event of
    ControlPortAdd:
      begin
        if Port <> nil then
        begin
          SendControl(Console, Port^.Id, ControlPortReady, 1);
          Exit;
        end;
        if (Id >= Console^.MaximumPortCount) or (Id >= MaximumPorts) then
        begin
          Say(Console, 'Request for adding port with out-of-bound id ', Id);
          Exit;
        end;
        AddPort(Console, Id);
      end;
    ControlPortRemove:
      UnplugPort(Port);
    ControlConsolePort:
      if Value <> 0 then
        MakeConsolePort(Port);
    ControlResize:
      if Port^.IsConsole and (Length >= ControlPacketBytes + 4) then
        { struct { cols; rows; } after the packet. }
        SetConsoleSize(Port, PWord(Data + ControlPacketBytes + 2)^, PWord(Data + ControlPacketBytes)^);
    ControlPortOpen:
      begin
        AcquireMutex(Port^.Lock);
        Port^.HostConnected := Value <> 0;
        { A closed host's unconsumed buffers come back now. }
        ReclaimOutput(Port);
        RefreshPortEvents(Port);
        ReleaseMutex(Port^.Lock);
      end;
    ControlPortName:
      begin
        { Once (again after waking from hibernation: skipped). }
        if Port^.Name[0] <> #0 then
          Exit;
        NameBytes := Length - ControlPacketBytes;
        if NameBytes >= PortNameLength then
          NameBytes := PortNameLength - 1;
        CopyMemory(@Port^.Name[0], Data + ControlPacketBytes, NameBytes);
        Port^.Name[NameBytes] := #0;
        PropertyName[0] := #0;
        AppendText(@PropertyName[0], SizeOf(PropertyName), 'port');
        AppendDecimalText(@PropertyName[0], SizeOf(PropertyName), Port^.Id);
        AppendText(@PropertyName[0], SizeOf(PropertyName), '.name');
        SetNodeTextProperty(Console^.Node, @PropertyName[0], @Port^.Name[0]);
        DebugBeginMessage;
        DebugWriteTag(DriverName);
        DebugWrite('port ');
        DebugWriteDecimal(Port^.Id);
        DebugWrite(' is named ');
        DebugWriteLine(@Port^.Name[0]);
        DebugEndMessage;
      end;
  end;
end;

{ control_work_handler: every used control buffer handled and given
  back. }
procedure HandleControlQueue(Console: PConsoleDevice);
var
  Head: Word;
  Length: LongWord;
  Offered: Boolean;
begin
  if not Console^.Multiport then
    Exit;
  Offered := False;
  while TakeVirtqueueUsedChain(Console^.Queues[2], Head, Length) do
  begin
    if Head >= Console^.Queues[2].Size then
      Continue;
    HandleControlMessage(Console, Console^.ControlBuffers[Head].Address, ClampUsedLength(Length, PageBytes));
    OfferInputBuffer(Console^.Queues[2], Console^.ControlBuffers[Head], Head);
    Offered := True;
  end;
  if Offered then
    NotifyVirtqueue(Console^.Queues[2]);
end;

{ in_intr and out_intr for every port. }
procedure HandlePorts(Console: PConsoleDevice);
var
  Id: Integer;
  Port: PConsolePort;
begin
  for Id := 0 to MaximumPorts - 1 do
  begin
    Port := Console^.Ports[Id];
    if (Port = nil) or not Port^.Present then
      Continue;
    AcquireMutex(Port^.Lock);
    TakeInput(Port);
    if not Port^.GuestConnected then
      DiscardInput(Port);
    ReclaimOutput(Port);
    RefreshPortEvents(Port);
    ReleaseMutex(Port^.Lock);
  end;
end;

procedure HandleInterruptLater(Context: Pointer);
begin
  SignalEvent(PConsoleDevice(Context)^.Wake);
end;

procedure HandleConsoleInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  QueueDeferredCall(PConsoleDevice(Context)^.Interrupt);
end;

procedure RunConsole(Context: Pointer);
const
  PollMilliseconds = 100;
var
  Console: PConsoleDevice;
begin
  Console := PConsoleDevice(Context);
  while not Console^.Stopping do
  begin
    ResetEvent(Console^.Wake);
    HandleControlQueue(Console);
    HandlePorts(Console);
    UpdateSizeFromConfiguration(Console);
    { Polled too: a device without interrupts, or one missed. }
    WaitForEventWithOptions(Console^.Wake, PollMilliseconds, False);
  end;
  SignalEvent(Console^.Ended);
end;

{ --- The ports' device files ---------------------------------------------------- }

function PortOfRequest(Device: PDeviceObject): PConsolePort;
begin
  Result := PPortHandle(Device^.Extension)^.Port;
end;

function PortIsUsable(Port: PConsolePort): Boolean;
begin
  Result := (Port <> nil) and Port^.Present and not Port^.Gone;
end;

{ port_fops_open (vportNpM) and hvc's open. }
function OpenPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PConsolePort;
  Handle: PPortHandle;
begin
  Handle := PPortHandle(Device^.Extension);
  Port := Handle^.Port;
  if not PortIsUsable(Port) then
    Exit(ErrorNoSuchAddress);
  { A console port is opened as hvcN. }
  if Port^.IsConsole and not Handle^.IsHvc then
    Exit(ErrorNoSuchAddress);
  AcquireMutex(Port^.Lock);
  if Port^.Opened then
  begin
    ReleaseMutex(Port^.Lock);
    Exit(ErrorBusy);
  end;
  Port^.Opened := True;
  ReclaimOutput(Port);
  if not Port^.IsConsole then
    Port^.GuestConnected := True;
  RefreshPortEvents(Port);
  ReleaseMutex(Port^.Lock);
  if not Port^.IsConsole then
    SendControl(Port^.Console, Port^.Id, ControlPortOpen, 1);
  Result := ErrorNone;
end;

{ port_fops_release. }
function ClosePort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PConsolePort;
begin
  Port := PortOfRequest(Device);
  Result := ErrorNone;
  if Port = nil then
    Exit;
  if PortIsUsable(Port) and not Port^.IsConsole then
    SendControl(Port^.Console, Port^.Id, ControlPortOpen, 0);
  AcquireMutex(Port^.Lock);
  Port^.Opened := False;
  if not Port^.IsConsole then
  begin
    Port^.GuestConnected := False;
    if not Port^.Gone then
      DiscardInput(Port);
  end;
  if not Port^.Gone then
    ReclaimOutput(Port);
  RefreshPortEvents(Port);
  ReleaseMutex(Port^.Lock);
end;

{ port_fops_read. }
function ReadPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PConsolePort;
  Wanted: QWord;
  Available: LongWord;
  Head: Word;
  Taken: QWord;
begin
  Port := PortOfRequest(Device);
  Request.Information := 0;
  if not PortIsUsable(Port) or not Port^.GuestConnected then
    Exit(ErrorNoDevice);
  if Request.Length = 0 then
    Exit(ErrorNone);
  repeat
    AcquireMutex(Port^.Lock);
    if not PortIsUsable(Port) or not Port^.GuestConnected then
    begin
      ReleaseMutex(Port^.Lock);
      Exit(ErrorNoDevice);
    end;
    TakeInput(Port);
    if Port^.ReadyCount > 0 then
    begin
      { fill_readbuf: from the first buffer only. }
      Head := Port^.Ready[Port^.ReadyFirst];
      Available := Port^.ReadyLength[Port^.ReadyFirst] - Port^.ReadOffset;
      Wanted := Request.Length;
      if Wanted > Available then
        Wanted := Available;
      CopyMemory(Request.Buffer, Port^.InBuffers[Head].Address + Port^.ReadOffset, Wanted);
      Inc(Port^.ReadOffset, LongWord(Wanted));
      Taken := Wanted;
      if Port^.ReadOffset >= Port^.ReadyLength[Port^.ReadyFirst] then
      begin
        ReturnFirstReady(Port);
        NotifyVirtqueue(Port^.InQueue^);
      end;
      RefreshPortEvents(Port);
      ReleaseMutex(Port^.Lock);
      Request.Information := Int64(Taken);
      Exit(ErrorNone);
    end;
    { Nothing, and the host's side is closed: the end. }
    if not Port^.HostConnected then
    begin
      ReleaseMutex(Port^.Lock);
      Exit(ErrorNone);
    end;
    ResetEvent(Port^.Readable);
    ReleaseMutex(Port^.Lock);
    case WaitForEventWithOptions(Port^.Readable, InfiniteTimeout, True) of
      WaitSignaled: ;
      WaitTimedOut: Exit(ErrorTimedOut);
    else
      Exit(ErrorInterrupted);
    end;
  until False;
end;

{ port_fops_write: up to 32 KiB, queued (__send_to_port nonblocking). }
function WritePort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PConsolePort;
  Count: QWord;
  Index: Integer;
  Free: Integer;
  Queue: PVirtqueue;
begin
  Port := PortOfRequest(Device);
  Request.Information := 0;
  if Request.Length = 0 then
    Exit(ErrorNone);
  if not PortIsUsable(Port) then
    Exit(ErrorNoDevice);
  Count := Request.Length;
  if Count > OutputBufferBytes then
    Count := OutputBufferBytes;
  repeat
    AcquireMutex(Port^.Lock);
    if not PortIsUsable(Port) then
    begin
      ReleaseMutex(Port^.Lock);
      Exit(ErrorNoDevice);
    end;
    ReclaimOutput(Port);
    Free := -1;
    if Port^.HostConnected or not Port^.GuestConnected then
      for Index := 0 to OutputBufferCount - 1 do
        if (Free < 0) and not Port^.OutBusy[Index] and (Port^.OutBuffers[Index].Address <> nil) then
          Free := Index;
    if Free >= 0 then
    begin
      CopyMemory(Port^.OutBuffers[Free].Address, Request.Buffer, Count);
      Queue := Port^.OutQueue;
      Queue^.Descriptors[Free].Address := Port^.OutBuffers[Free].DeviceAddress;
      Queue^.Descriptors[Free].Length := LongWord(Count);
      Queue^.Descriptors[Free].Flags := 0;
      Queue^.Descriptors[Free].Next := 0;
      Port^.OutBusy[Free] := True;
      OfferVirtqueueChain(Queue^, Word(Free));
      NotifyVirtqueue(Queue^);
      Inc(Port^.BytesSent, Count);
      RefreshPortEvents(Port);
      ReleaseMutex(Port^.Lock);
      Request.Information := Int64(Count);
      Exit(ErrorNone);
    end;
    ResetEvent(Port^.Writable);
    ReleaseMutex(Port^.Lock);
    case WaitForEventWithOptions(Port^.Writable, InfiniteTimeout, True) of
      WaitSignaled: ;
      WaitTimedOut: Exit(ErrorTimedOut);
    else
      Exit(ErrorInterrupted);
    end;
  until False;
end;

procedure CreatePortDriver;
var
  Dispatch: TDispatchTable;
begin
  if PortDriver <> nil then
    Exit;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenPort;
  Dispatch[IoFunctionClose] := @ClosePort;
  Dispatch[IoFunctionRead] := @ReadPort;
  Dispatch[IoFunctionWrite] := @WritePort;
  PortDriver := CreateDriver(DriverName, Dispatch);
end;

{ --- Start and stop ------------------------------------------------------------- }

procedure FreeConsole(Console: PConsoleDevice);
var
  Id: Integer;
  Index: Integer;
  Port: PConsolePort;
begin
  for Id := 0 to MaximumPorts - 1 do
  begin
    Port := Console^.Ports[Id];
    if Port = nil then
      Continue;
    { The port record lives on with its devices' handles: only its
      buffers go. }
    AcquireMutex(Port^.Lock);
    Port^.Gone := True;
    Port^.Present := False;
    RefreshPortEvents(Port);
    for Index := 0 to Port^.InBufferCount - 1 do
      FreeDmaBuffer(Port^.InBuffers[Index]);
    Port^.InBufferCount := 0;
    for Index := 0 to OutputBufferCount - 1 do
      FreeDmaBuffer(Port^.OutBuffers[Index]);
    ReleaseMutex(Port^.Lock);
    if Port^.ConsoleDevice <> nil then
      UnlistDevice(Port^.ConsoleDevice);
    if Port^.PortDevice <> nil then
      UnlistDevice(Port^.PortDevice);
    Port^.ConsoleDevice := nil;
    Port^.PortDevice := nil;
  end;
  for Index := 0 to MaximumQueueSize - 1 do
    FreeDmaBuffer(Console^.ControlBuffers[Index]);
  FreeDmaBuffer(Console^.ControlOut);
  for Index := 0 to Console^.QueueCount - 1 do
    FreeVirtqueue(Console^.Queues[Index]);
  CloseVirtioDevice(Console^.Virtio);
end;

function StartConsole(Node: PDeviceNode): TDeviceStartStatus;
var
  Console: PConsoleDevice;
  Accepted: QWord;
  Index: Integer;
  Filled: Word;
begin
  Result := DeviceStartFailed;
  CreatePortDriver;
  if PortDriver = nil then
    Exit;
  Console := AllocateZeroedKernelMemory(SizeOf(TConsoleDevice));
  if Console = nil then
    Exit;
  Console^.Node := Node;
  if not OpenVirtioNodeDevice(Node, Console^.Virtio) then
  begin
    FreeKernelMemory(Console);
    Exit;
  end;
  if not NegotiateVirtioFeatures(Console^.Virtio, (QWord(1) shl FeatureSize) or (QWord(1) shl FeatureMultiport),
    Accepted) then
  begin
    FailVirtioDevice(Console^.Virtio);
    CloseVirtioDevice(Console^.Virtio);
    FreeKernelMemory(Console);
    Exit;
  end;
  Console^.HasSize := (Accepted and (QWord(1) shl FeatureSize)) <> 0;
  Console^.MaximumPortCount := 1;
  if (Accepted and (QWord(1) shl FeatureMultiport)) <> 0 then
  begin
    Console^.MaximumPortCount := PLongWord(Console^.Virtio.DeviceConfiguration + ConfigurationMaximumPorts)^;
    if (Console^.MaximumPortCount = 0) or (Console^.MaximumPortCount > VirtconsMaximumPorts) then
    begin
      Say(Console, 'Invalidate max_nr_ports ', Console^.MaximumPortCount);
      FailVirtioDevice(Console^.Virtio);
      CloseVirtioDevice(Console^.Virtio);
      FreeKernelMemory(Console);
      Exit;
    end;
    Console^.Multiport := True;
  end;
  { init_vqs: (ports + 1) * 2 with multiport, else 2. }
  if Console^.Multiport then
  begin
    if Console^.MaximumPortCount > MaximumPorts then
      Console^.QueueCount := MaximumQueues
    else
      Console^.QueueCount := Integer(2 * (Console^.MaximumPortCount + 1));
  end
  else
    Console^.QueueCount := 2;
  for Index := 0 to Console^.QueueCount - 1 do
  begin
    if not SetUpVirtqueue(Console^.Virtio, Word(Index), Console^.Queues[Index]) then
    begin
      Say(Console, 'Error initializing vqs: queue ', Index);
      Console^.QueueCount := Index;
      FailVirtioDevice(Console^.Virtio);
      FreeConsole(Console);
      FreeKernelMemory(Console);
      Exit;
    end;
    Console^.QueuePointers[Index] := @Console^.Queues[Index];
  end;
  if not AllocateDmaBuffer(Console^.Virtio.Dma, PageBytes, DmaShared, Console^.ControlOut) then
  begin
    FailVirtioDevice(Console^.Virtio);
    FreeConsole(Console);
    FreeKernelMemory(Console);
    Exit;
  end;
  InitializeMutex(Console^.ControlLock);
  InitializeEvent(Console^.Wake, EventKindNotification, False);
  InitializeEvent(Console^.Ended, EventKindNotification, False);
  InitializeDeferredCall(Console^.Interrupt, @HandleInterruptLater, Console);
  Console^.Index := NextConsoleIndex;
  Inc(NextConsoleIndex);
  Node^.DriverContext := Console;
  ConnectVirtioQueuesInterrupt(Console^.Virtio, @Console^.QueuePointers[0], Console^.QueueCount, True,
    @HandleConsoleInterrupt, Console);
  { virtio_device_ready, then the control queue filled. }
  StartVirtioDevice(Console^.Virtio);
  if Console^.Multiport then
  begin
    if not FillQueue(Console, Console^.Queues[2], @Console^.ControlBuffers[0], Filled) then
    begin
      Say(Console, 'Error allocating buffers for control queue', -1);
      SendControl(Console, BadPortId, ControlDeviceReady, 0);
    end;
  end
  else
    { An older host: the console port. }
    AddPort(Console, 0);
  if CreateSystemThread(@RunConsole, Console, ThreadPriority, 'VirtioConsole', False) = nil then
  begin
    StopVirtioDevice(Console^.Virtio, @HandleConsoleInterrupt, Console);
    CancelDeferredCall(Console^.Interrupt);
    Node^.DriverContext := nil;
    FreeConsole(Console);
    FreeKernelMemory(Console);
    Exit;
  end;
  Console^.ThreadStarted := True;
  SendControl(Console, BadPortId, ControlDeviceReady, 1);
  UpdateSizeFromConfiguration(Console);
  DebugBeginMessage;
  DebugWriteTag(DriverName);
  DebugWrite(@Node^.Location[0]);
  if Console^.Multiport then
  begin
    DebugWrite(': multiport, up to ');
    DebugWriteDecimal(Console^.MaximumPortCount);
    DebugWrite(' ports');
  end
  else
    DebugWrite(': one console port');
  if Console^.Virtio.UsesInterrupts then
    DebugWriteLine(', interrupts')
  else
    DebugWriteLine(', polled');
  DebugEndMessage;
  Result := DeviceStartOk;
end;

{ virtcons_remove: the ports unplugged, the device reset. }
function StopConsole(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Console: PConsoleDevice;
  Id: Integer;
begin
  Console := PConsoleDevice(Node^.DriverContext);
  if Console = nil then
    Exit(True);
  for Id := 0 to MaximumPorts - 1 do
    if (Console^.Ports[Id] <> nil) and Console^.Ports[Id]^.Present then
      UnplugPort(Console^.Ports[Id]);
  Console^.Stopping := True;
  SignalEvent(Console^.Wake);
  if Console^.ThreadStarted and (WaitForEventWithOptions(Console^.Ended, EndMilliseconds, False) <> WaitSignaled) then
    Exit(False);
  StopVirtioDevice(Console^.Virtio, @HandleConsoleInterrupt, Console);
  CancelDeferredCall(Console^.Interrupt);
  Result := True;
end;

procedure RemoveConsole(Node: PDeviceNode);
var
  Console: PConsoleDevice;
begin
  Console := PConsoleDevice(Node^.DriverContext);
  if Console = nil then
    Exit;
  FreeConsole(Console);
  FreeKernelMemory(Console);
  Node^.DriverContext := nil;
end;

procedure RegisterVirtioConsoleDriver;
begin
  Matches[0] := PciDeviceMatch(VirtioVendorId, VirtioModernDeviceIdBase + VirtioDeviceTypeConsole, nil);
  Matches[1] := PciDeviceMatch(VirtioVendorId, TransitionalConsoleDeviceId, nil);
  Matches[2] := EndOfMatches;
  RegisterPciDriver(Description, DriverName, @Matches[0], DeviceServiceIoSystem, @StartConsole);
  Description.StopDevice := @StopConsole;
  Description.RemoveDevice := @RemoveConsole;
  MmioMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'virtio-mmio.console', 0, nil);
  MmioMatches[1] := EndOfMatches;
  RegisterBusDriver(MmioDescription, DeviceBusSubFunction, 'virtio-console-mmio', @MmioMatches[0],
    DeviceServiceIoSystem, @StartConsole);
  MmioDescription.StopDevice := @StopConsole;
  MmioDescription.RemoveDevice := @RemoveConsole;
end;

end.
