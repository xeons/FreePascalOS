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
  The USB4 host interface (PCI class 0C0340, the "NHI"; USB4
  specification chapter 13): the host router's adapter through which
  the connection manager talks to every router of the domain.

  Only the control path is used: HopID 0, a transmit and a receive
  ring in raw mode (frames of at most 256 bytes, the CRC included),
  16 descriptors each. The rings live in one shared DMA buffer, the
  frame buffers in another.

  Registers (BAR 0; the layout every USB4 host interface has):
    00000h + 16 * hop  transmit ring: base (8 bytes), producer (31:16)
                       and consumer (15:0) indexes, ring size
    08000h + 16 * hop  receive ring: the same, the size with the frame
                       size in 31:16
    19800h + 32 * hop  transmit ring options: enable (31), raw (30)
    29800h + 32 * hop  receive ring options: the same; at +4 which
                       start (31:16) and end (15:0) of frame PDFs to
                       take
    37800h             ring interrupt status (read)
    37808h             ring interrupt status clear (write ones)
    38200h             ring interrupt enable mask
    38C00h + 4 * v     interrupt throttling of vector v (256 ns units)
    38C40h             interrupt vector of each ring interrupt (4 bits)
    39640h             capabilities: hop count (9:0), version (23:16)
    39864h             DMA miscellaneous: Intel's interrupt status auto
                       clear (2), others' "no auto clear" (17)
    39898h             host router reset (version 2 interfaces)
    39944h             firmware status: Intel's firmware connection
                       manager running (0)

  Interrupt index of a ring: hop (transmit) or hop count + hop
  (receive). Everything goes to MSI-X entry 0 (or MSI); the interrupt
  handler only clears the status and wakes the connection manager's
  thread, which reads the rings itself (and also every few ms without
  interrupts, so a missing interrupt never stalls it).

  Intel host interfaces from Ice Lake on (Tiger Lake, Alder Lake's
  8086:463E, Raptor Lake, Meteor Lake) keep their firmware asleep until
  told: "force power" in configuration space (VS_CAP_22 bit 1, with a
  DMA delay of 22h in 31:24) and then waiting for "firmware ready"
  (VS_CAP_9 bit 31) for up to a second; the latency tolerance the
  firmware reports (VS_CAP_16) is then copied to VS_CAP_15. AMD's USB4
  host interfaces (1022:1668, 1022:1669 in Phoenix) need nothing more
  than D0.

  Written from the USB4 specification and the behaviour of Linux's
  drivers/thunderbolt (nhi.c, nhi_regs.h, nhi_ops; GPL-2.0-only, read
  for behaviour only) and FreeBSD's nhi.c (BSD-2-Clause).
}
unit Drivers.Usb4HostInterface;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Events,
  Kernel.DeferredCalls,
  Kernel.SpinLock,
  Io.Pci,
  Io.Dma,
  Usb4.NhiRings;

const
  Usb4RingSize = 16;
  Usb4FrameBufferBytes = 256;
  MaximumUsb4HostInterfaces = 4;

type
  TUsb4HostVendor = (HostVendorIntelForcePower, HostVendorIntel, HostVendorOther);

  TUsb4HostInterface = record
    Pci: PPciDevice;
    Registers: PByte;
    RegistersBytes: QWord;
    Dma: TDmaAttributes;
    Vendor: TUsb4HostVendor;
    HopCount: Integer;
    Version: Byte;
    FirmwareStatus: LongWord;
    FirmwareCmRunning: Boolean;
    PowerOk: Boolean;
    { 'MSI-X', 'MSI' or 'polling'. }
    InterruptKind: PChar;
    RingMemory: TDmaBuffer;
    FrameMemory: TDmaBuffer;
    Transmit: TNhiRingState;
    Receive: TNhiRingState;
    TransmitDescriptors: PNhiDescriptor;
    ReceiveDescriptors: PNhiDescriptor;
    RingsRunning: Boolean;
    { Signaled by WakeActivity, a deferred call the interrupt handler
      queues: signaling takes the dispatcher lock, which is below an
      interrupt's level (RaisePriorityLevel would panic there). }
    Activity: TEvent;
    WakeCall: TDeferredCall;
    Interrupts: QWord;
    FramesSent: QWord;
    FramesReceived: QWord;
    FramesDamaged: QWord;
    { The connection manager is told after a resume. }
    Resumed: Boolean;
  end;
  PUsb4HostInterface = ^TUsb4HostInterface;

{ The driver of USB4 host interfaces (class 0c:03:40): starting one only
  records it (usb4=off declines), the connection manager's thread brings
  it up (FindUsb4HostInterfaces), so the boot does not wait for its
  firmware. }
procedure RegisterUsb4HostInterfaceDriver;
{ The usb4=off kernel option. }
function Usb4IsTurnedOff: Boolean;
{ Brings each recorded host interface up to running rings (one that
  cannot be marks its device node failed); returns how many run. }
function FindUsb4HostInterfaces: Integer;
function Usb4HostInterfaceCount: Integer;
function Usb4HostInterfaceAt(Index: Integer): PUsb4HostInterface;

{ Sends one control frame (Bytes with the CRC, at most 256) with
  protocol defined field Pdf; waits (up to 50 ms) for the controller to
  take it. }
function SendUsb4Frame(Host: PUsb4HostInterface; Pdf: Byte; Data: PByte; Bytes: Integer): Boolean;
{ The next received frame, waiting up to TimeoutMs: its PDF, bytes
  (CRC included) copied to Buffer. False when nothing came. }
function ReceiveUsb4Frame(Host: PUsb4HostInterface; out Pdf: Byte; Buffer: PByte; Capacity: Integer;
  out Bytes: Integer; TimeoutMs: LongWord): Boolean;
{ Rings stopped, interrupts off (before teardown or after an error). }
procedure StopUsb4HostInterface(Host: PUsb4HostInterface);
function Usb4HostVendorName(Vendor: TUsb4HostVendor): PChar;

implementation

uses
  Runtime.Memory,
  Memory.DeviceMapping,
  Memory.KernelHeap,
  Kernel.Scheduler,
  Kernel.Clock,
  Kernel.Arch.TrapFrame,
  Io.PciMessageInterrupts,
  Io.PlatformDevices,
  Io.NodeDma,
  Io.PowerManagement,
  Kernel.Options,
  Io.PciHotplug,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Debug.Output;

const
  RegisterTransmitRingBase = $00000;
  RegisterReceiveRingBase = $08000;
  RegisterTransmitOptionsBase = $19800;
  RegisterReceiveOptionsBase = $29800;
  RegisterRingNotify = $37800;
  RegisterRingInterruptClear = $37808;
  RegisterRingInterruptMask = $38200;
  RegisterRingInterruptMaskClear = $38208;
  RegisterThrottling = $38C00;
  RegisterInterruptVectors = $38C40;
  RegisterCapabilities = $39640;
  RegisterDmaMiscellaneous = $39864;
  RegisterReset = $39898;
  RegisterFirmwareStatus = $39944;

  RingOptionEnable = LongWord($80000000);
  RingOptionRaw = $40000000;
  DmaMiscellaneousAutoClear = $00000004;
  DmaMiscellaneousNoAutoClear = $00020000;
  ResetHostRouter = $00000001;
  FirmwareStatusCmEnabled = $00000001;
  CapabilitiesVersion2 = $40;

  { Intel vendor specific configuration registers (Ice Lake on). }
  VsCap9 = $C8;
  VsCap9FirmwareReady = LongWord($80000000);
  VsCap15 = $E0;
  VsCap16 = $E4;
  VsCap22 = $FC;
  VsCap22ForcePower = $00000002;
  VsCap22DmaDelayMask = LongWord($FF000000);
  VsCap22DmaDelayShift = 24;
  ForcePowerTries = 350;
  ForcePowerPollMs = 3;

  PciCapabilityPowerManagement = $01;
  PowerControlStatus = 4;
  PowerStateMask = $0003;

  { About 128 us between interrupts. }
  ThrottleNanoseconds = 128000;
  TransmitWaitMs = 50;
  { Raw control frames: 256 bytes; every start and end of frame PDF. }
  ControlFrameSize = 256;
  ControlSofEofMask = LongWord($FFFF0000) or $FFFF;
  PciClassSerialBusCode = $0C;
  PciSubclassUsbCode = $03;
  PciInterfaceUsb4 = $40;

  IntelForcePowerIds: array[0..11] of Word = (
    $8A17, $8A0D, $9A1B, $9A1D, $9A1F, $9A21, $463E, $466D, $A73E, $A76D, $7EB2, $7EC2);

var
  Hosts: array[0..MaximumUsb4HostInterfaces - 1] of PUsb4HostInterface;
  HostCount: Integer;
  { The nodes the driver was given, brought up by FindUsb4HostInterfaces. }
  Recorded: array[0..MaximumUsb4HostInterfaces - 1] of PDeviceNode;
  RecordedCount: Integer;

function Usb4HostVendorName(Vendor: TUsb4HostVendor): PChar;
begin
  case Vendor of
    HostVendorIntelForcePower: Result := 'Intel (force power)';
    HostVendorIntel: Result := 'Intel';
  else
    Result := 'generic USB4';
  end;
end;

function ReadRegister(Host: PUsb4HostInterface; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Host^.Registers + Offset)^;
end;

procedure WriteRegister(Host: PUsb4HostInterface; Offset: LongWord; Value: LongWord);
begin
  PLongWord(Host^.Registers + Offset)^ := Value;
end;

procedure Say(Host: PUsb4HostInterface; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb4');
  if Host <> nil then
  begin
    DebugWrite('host interface ');
    DebugWriteHex(Host^.Pci^.Bus, 2);
    DebugWrite(':');
    DebugWriteHex(Host^.Pci^.Device, 2);
    DebugWrite('.');
    DebugWriteDecimal(Host^.Pci^.FunctionNumber);
    DebugWrite(': ');
  end;
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ --- Power --------------------------------------------------------------- }

procedure SetD0(Pci: PPciDevice);
var
  Capability: Word;
  Control: Word;
begin
  Capability := FindPciCapability(Pci, PciCapabilityPowerManagement);
  if Capability = 0 then
    Exit;
  Control := PciRead16(Pci, Capability + PowerControlStatus);
  if (Control and PowerStateMask) <> 0 then
  begin
    PciWrite16(Pci, Capability + PowerControlStatus, Control and not PowerStateMask);
    { D3hot to D0 takes up to 10 ms. }
    SleepMilliseconds(10);
  end;
end;

function ForcePower(Host: PUsb4HostInterface): Boolean;
var
  Value: LongWord;
  Try_: Integer;
begin
  Value := PciRead32(Host^.Pci, VsCap22);
  Value := (Value and not VsCap22DmaDelayMask) or (LongWord($22) shl VsCap22DmaDelayShift) or VsCap22ForcePower;
  PciWrite32(Host^.Pci, VsCap22, Value);
  for Try_ := 1 to ForcePowerTries do
  begin
    if (PciRead32(Host^.Pci, VsCap9) and VsCap9FirmwareReady) <> 0 then
    begin
      { The same latency tolerance for snoop and no snoop. }
      Value := PciRead32(Host^.Pci, VsCap16) and $FFFF;
      PciWrite32(Host^.Pci, VsCap15, (Value shl 16) or Value);
      Exit(True);
    end;
    SleepMilliseconds(ForcePowerPollMs);
  end;
  Result := False;
end;

function PowerUp(Host: PUsb4HostInterface): Boolean;
begin
  SetD0(Host^.Pci);
  if Host^.Vendor = HostVendorIntelForcePower then
    Result := ForcePower(Host)
  else
    Result := True;
end;

{ --- Rings --------------------------------------------------------------- }

function InterruptRegisterCount(Host: PUsb4HostInterface): Integer;
begin
  Result := (31 + 2 * Host^.HopCount) div 32;
end;

function NotifyRegisterCount(Host: PUsb4HostInterface): Integer;
begin
  Result := (31 + 3 * Host^.HopCount) div 32;
end;

procedure DisableAllInterrupts(Host: PUsb4HostInterface);
var
  Index: Integer;
begin
  for Index := 0 to InterruptRegisterCount(Host) - 1 do
    WriteRegister(Host, RegisterRingInterruptMask + LongWord(Index) * 4, 0);
  for Index := 0 to NotifyRegisterCount(Host) - 1 do
    if Host^.Vendor = HostVendorOther then
      WriteRegister(Host, RegisterRingInterruptClear + LongWord(Index) * 4, $FFFFFFFF)
    else
      ReadRegister(Host, RegisterRingNotify + LongWord(Index) * 4);
end;

procedure ClearInterruptStatus(Host: PUsb4HostInterface);
var
  Index: Integer;
begin
  for Index := 0 to NotifyRegisterCount(Host) - 1 do
    if Host^.Vendor = HostVendorOther then
      WriteRegister(Host, RegisterRingInterruptClear + LongWord(Index) * 4, $FFFFFFFF)
    else
      ReadRegister(Host, RegisterRingNotify + LongWord(Index) * 4);
end;

{ At dispatch level, queued by HandleInterrupt. }
procedure WakeActivity(Context: Pointer);
begin
  SignalEvent(PUsb4HostInterface(Context)^.Activity);
end;

{ At the interrupt's level: only register access and queuing the
  deferred call; no events, locks or log messages here. }
procedure HandleInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Host: PUsb4HostInterface;
begin
  Host := PUsb4HostInterface(Context);
  Inc(Host^.Interrupts);
  ClearInterruptStatus(Host);
  QueueDeferredCall(Host^.WakeCall);
end;

{ Ring interrupt Index on vector 0 with throttling, enabled. }
procedure EnableRingInterrupt(Host: PUsb4HostInterface; Index: Integer);
var
  Value: LongWord;
  Misc: LongWord;
  Register: LongWord;
begin
  Misc := ReadRegister(Host, RegisterDmaMiscellaneous);
  if Host^.Vendor = HostVendorOther then
    Misc := Misc or DmaMiscellaneousNoAutoClear
  else
    Misc := Misc or DmaMiscellaneousAutoClear;
  WriteRegister(Host, RegisterDmaMiscellaneous, Misc);
  Register := RegisterInterruptVectors + LongWord(Index div 8) * 4;
  Value := ReadRegister(Host, Register);
  Value := Value and not (LongWord($F) shl ((Index mod 8) * 4));
  WriteRegister(Host, Register, Value);
  WriteRegister(Host, RegisterThrottling, (ThrottleNanoseconds + 255) div 256);
  Register := RegisterRingInterruptMask + LongWord(Index div 32) * 4;
  WriteRegister(Host, Register, ReadRegister(Host, Register) or (LongWord(1) shl (Index mod 32)));
end;

function AllocateRings(Host: PUsb4HostInterface): Boolean;
begin
  Result := AllocateAlignedDmaBuffer(Host^.Dma, 2 * Usb4RingSize * SizeOf(TNhiDescriptor), 4096, DmaShared,
    Host^.RingMemory) and
    AllocateDmaBuffer(Host^.Dma, 2 * Usb4RingSize * Usb4FrameBufferBytes, DmaShared, Host^.FrameMemory);
  if Result then
  begin
    Host^.TransmitDescriptors := PNhiDescriptor(Host^.RingMemory.Address);
    Host^.ReceiveDescriptors := Host^.TransmitDescriptors + Usb4RingSize;
  end;
end;

function TransmitBuffer(Host: PUsb4HostInterface; Index: Integer): PByte;
begin
  Result := Host^.FrameMemory.Address + Index * Usb4FrameBufferBytes;
end;

function TransmitBufferDevice(Host: PUsb4HostInterface; Index: Integer): QWord;
begin
  Result := Host^.FrameMemory.DeviceAddress + QWord(Index) * Usb4FrameBufferBytes;
end;

function ReceiveBuffer(Host: PUsb4HostInterface; Index: Integer): PByte;
begin
  Result := Host^.FrameMemory.Address + (Usb4RingSize + Index) * Usb4FrameBufferBytes;
end;

function ReceiveBufferDevice(Host: PUsb4HostInterface; Index: Integer): QWord;
begin
  Result := Host^.FrameMemory.DeviceAddress + QWord(Usb4RingSize + Index) * Usb4FrameBufferBytes;
end;

procedure StartRings(Host: PUsb4HostInterface);
var
  Index: Integer;
begin
  ZeroMemory(Host^.RingMemory.Address, 2 * Usb4RingSize * SizeOf(TNhiDescriptor));
  InitializeRingState(Host^.Transmit, Usb4RingSize, True);
  InitializeRingState(Host^.Receive, Usb4RingSize, False);
  { Transmit ring, hop 0. }
  WriteRegister(Host, RegisterTransmitRingBase + 0, LongWord(Host^.RingMemory.DeviceAddress));
  WriteRegister(Host, RegisterTransmitRingBase + 4, LongWord(Host^.RingMemory.DeviceAddress shr 32));
  WriteRegister(Host, RegisterTransmitRingBase + 12, Usb4RingSize);
  WriteRegister(Host, RegisterTransmitOptionsBase + 4, 0);
  WriteRegister(Host, RegisterTransmitOptionsBase + 0, RingOptionEnable or RingOptionRaw);
  { Receive ring, hop 0. }
  WriteRegister(Host, RegisterReceiveRingBase + 0,
    LongWord(Host^.RingMemory.DeviceAddress + Usb4RingSize * SizeOf(TNhiDescriptor)));
  WriteRegister(Host, RegisterReceiveRingBase + 4,
    LongWord((Host^.RingMemory.DeviceAddress + Usb4RingSize * SizeOf(TNhiDescriptor)) shr 32));
  WriteRegister(Host, RegisterReceiveRingBase + 12, (LongWord(ControlFrameSize) shl 16) or Usb4RingSize);
  WriteRegister(Host, RegisterReceiveOptionsBase + 4, ControlSofEofMask);
  WriteRegister(Host, RegisterReceiveOptionsBase + 0, RingOptionEnable or RingOptionRaw);
  { Every receive buffer but one posted. }
  for Index := 0 to Usb4RingSize - 2 do
    PostDescriptor(Host^.Receive, Host^.ReceiveDescriptors, ReceiveBufferDevice(Host, Host^.Receive.Head), 0, 0, 0);
  WriteRegister(Host, RegisterReceiveRingBase + 8, RingDoorbellValue(Host^.Receive));
  if Host^.InterruptKind <> nil then
  begin
    EnableRingInterrupt(Host, 0);
    EnableRingInterrupt(Host, Host^.HopCount);
  end;
  Host^.RingsRunning := True;
end;

procedure StopUsb4HostInterface(Host: PUsb4HostInterface);
begin
  if (Host = nil) or (Host^.Registers = nil) then
    Exit;
  DisableAllInterrupts(Host);
  WriteRegister(Host, RegisterTransmitOptionsBase, 0);
  WriteRegister(Host, RegisterReceiveOptionsBase, 0);
  WriteRegister(Host, RegisterTransmitRingBase + 0, 0);
  WriteRegister(Host, RegisterTransmitRingBase + 4, 0);
  WriteRegister(Host, RegisterTransmitRingBase + 8, 0);
  WriteRegister(Host, RegisterTransmitRingBase + 12, 0);
  WriteRegister(Host, RegisterReceiveRingBase + 0, 0);
  WriteRegister(Host, RegisterReceiveRingBase + 4, 0);
  WriteRegister(Host, RegisterReceiveRingBase + 8, 0);
  WriteRegister(Host, RegisterReceiveRingBase + 12, 0);
  Host^.RingsRunning := False;
end;

function SendUsb4Frame(Host: PUsb4HostInterface; Pdf: Byte; Data: PByte; Bytes: Integer): Boolean;
var
  Index: Integer;
  Start: QWord;
  Completion: TNhiCompletion;
begin
  Result := False;
  if not Host^.RingsRunning or (Bytes <= 0) or (Bytes > Usb4FrameBufferBytes) then
    Exit;
  { Take back what is done; a full ring means the controller stalled. }
  while TakeCompletedDescriptor(Host^.Transmit, Host^.TransmitDescriptors, Completion) do
    ;
  if RingIsFull(Host^.Transmit) then
    Exit;
  Index := Host^.Transmit.Head;
  CopyMemory(TransmitBuffer(Host, Index), Data, Bytes);
  PrepareDmaToDevice(Host^.Dma, TransmitBuffer(Host, Index), Bytes);
  PostDescriptor(Host^.Transmit, Host^.TransmitDescriptors, TransmitBufferDevice(Host, Index), Bytes, Pdf, Pdf);
  WriteRegister(Host, RegisterTransmitRingBase + 8, RingDoorbellValue(Host^.Transmit));
  Start := UptimeMilliseconds;
  repeat
    if ((Host^.TransmitDescriptors + Index)^.Control and NhiDescriptorDone) <> 0 then
    begin
      Inc(Host^.FramesSent);
      Exit(True);
    end;
    SleepMilliseconds(1);
  until UptimeMilliseconds - Start > TransmitWaitMs;
end;

function ReceiveUsb4Frame(Host: PUsb4HostInterface; out Pdf: Byte; Buffer: PByte; Capacity: Integer;
  out Bytes: Integer; TimeoutMs: LongWord): Boolean;
var
  Completion: TNhiCompletion;
  Start: QWord;
  Elapsed: QWord;
  Wait: QWord;
begin
  Pdf := 0;
  Bytes := 0;
  Result := False;
  if not Host^.RingsRunning then
    Exit;
  Start := UptimeMilliseconds;
  repeat
    if TakeCompletedDescriptor(Host^.Receive, Host^.ReceiveDescriptors, Completion) then
    begin
      FinishDmaFromDevice(Host^.Dma, ReceiveBuffer(Host, Completion.Index), Usb4FrameBufferBytes);
      if (Completion.Flags and NhiDescriptorCrcError) <> 0 then
        Inc(Host^.FramesDamaged)
      else
      begin
        Pdf := Completion.Eof;
        Bytes := Completion.Length;
        { A length of 0 means 4096 in frame mode; never here. }
        if Bytes > Capacity then
          Bytes := Capacity;
        CopyMemory(Buffer, ReceiveBuffer(Host, Completion.Index), Bytes);
        Result := True;
      end;
      { The buffer goes back to the controller. }
      PostDescriptor(Host^.Receive, Host^.ReceiveDescriptors, ReceiveBufferDevice(Host, Host^.Receive.Head), 0, 0, 0);
      WriteRegister(Host, RegisterReceiveRingBase + 8, RingDoorbellValue(Host^.Receive));
      if Result then
      begin
        Inc(Host^.FramesReceived);
        Exit;
      end;
      Continue;
    end;
    Elapsed := UptimeMilliseconds - Start;
    if Elapsed >= TimeoutMs then
      Exit;
    { An interrupt wakes the wait; without one the rings are looked at
      every 5 ms. }
    Wait := TimeoutMs - Elapsed;
    if Wait > 5 then
      Wait := 5;
    WaitForEventWithOptions(Host^.Activity, Wait, False);
  until False;
end;

{ --- Start --------------------------------------------------------------- }

function IsIntelForcePower(Pci: PPciDevice): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if Pci^.VendorId <> $8086 then
    Exit;
  for Index := Low(IntelForcePowerIds) to High(IntelForcePowerIds) do
    if IntelForcePowerIds[Index] = Pci^.DeviceId then
      Exit(True);
end;

procedure WriteHostSummary(Host: PUsb4HostInterface);
begin
  DebugBeginMessage;
  DebugWriteTag('usb4');
  DebugWrite('host interface ');
  DebugWriteHex(Host^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Host^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Host^.Pci^.FunctionNumber);
  DebugWrite(' ');
  DebugWriteHex(Host^.Pci^.VendorId, 4);
  DebugWrite(':');
  DebugWriteHex(Host^.Pci^.DeviceId, 4);
  DebugWrite(' (');
  DebugWrite(Usb4HostVendorName(Host^.Vendor));
  DebugWrite('), version ');
  DebugWriteDecimal(Host^.Version);
  DebugWrite(', ');
  DebugWriteDecimal(Host^.HopCount);
  DebugWrite(' hops, control rings ');
  DebugWriteDecimal(Usb4RingSize);
  DebugWrite('+');
  DebugWriteDecimal(Usb4RingSize);
  DebugWrite(' x ');
  DebugWriteDecimal(Usb4FrameBufferBytes);
  DebugWrite(' bytes, ');
  DebugWrite(Host^.InterruptKind);
  DebugWrite(', power ');
  if Host^.PowerOk then
    DebugWrite('on')
  else
    DebugWrite('firmware not ready');
  DebugWrite(', firmware status ');
  DebugWriteHex(Host^.FirmwareStatus, 8);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ Suspend to idle keeps the power: the rings, the routers and the
  tunnels stay as they are (the devices behind them keep their power
  too), so nothing is done. Suspend to RAM loses all of it. }
procedure SuspendHost(Context: Pointer);
begin
  if SuspendingToIdle then
    Exit;
  StopUsb4HostInterface(PUsb4HostInterface(Context));
end;

procedure ResumeHost(Context: Pointer);
var
  Host: PUsb4HostInterface;
begin
  if SuspendingToIdle then
    Exit;
  Host := PUsb4HostInterface(Context);
  { The PCIe tunnels went with the power: what was found behind them is
    gone for the drivers resuming after this stage. }
  ForgetPciHotplugFunctionsWithoutLink;
  Host^.PowerOk := PowerUp(Host);
  PciEnableDevice(Host^.Pci, True);
  DisableAllInterrupts(Host);
  StartRings(Host);
  { Everything below the host router was reset: the connection manager
    starts over. }
  Host^.Resumed := True;
  SignalEvent(Host^.Activity);
end;

function StartHost(Pci: PPciDevice): PUsb4HostInterface;
var
  Host: PUsb4HostInterface;
  Bar: TPciBar;
  Value: LongWord;
  Start: QWord;
begin
  Result := nil;
  Host := PUsb4HostInterface(AllocateZeroedKernelMemory(SizeOf(TUsb4HostInterface)));
  if Host = nil then
    Exit;
  Host^.Pci := Pci;
  if IsIntelForcePower(Pci) then
    Host^.Vendor := HostVendorIntelForcePower
  else if Pci^.VendorId = $8086 then
    Host^.Vendor := HostVendorIntel
  else
    Host^.Vendor := HostVendorOther;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort or (Bar.SizeInBytes < $40000) then
  begin
    Say(Host, 'BAR 0 missing or too small; left alone');
    Exit;
  end;
  Host^.PowerOk := PowerUp(Host);
  if not Host^.PowerOk then
    Say(Host, 'the firmware did not say it is ready after force power; trying anyway');
  PciEnableDevice(Pci, True);
  Host^.Registers := PByte(MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes));
  Host^.RegistersBytes := Bar.SizeInBytes;
  if Host^.Registers = nil then
  begin
    Say(Host, 'could not map its registers; left alone');
    Exit;
  end;
  Value := ReadRegister(Host, RegisterCapabilities);
  if Value = $FFFFFFFF then
  begin
    Say(Host, 'registers read as all ones (powered down?); left alone');
    Exit;
  end;
  Host^.HopCount := Value and $3FF;
  Host^.Version := (Value shr 16) and $FF;
  Host^.FirmwareStatus := ReadRegister(Host, RegisterFirmwareStatus);
  Host^.FirmwareCmRunning := (Host^.Vendor <> HostVendorOther) and
    ((Host^.FirmwareStatus and FirmwareStatusCmEnabled) <> 0);
  if Host^.HopCount < 1 then
  begin
    Say(Host, 'reports no hops; left alone');
    Exit;
  end;
  { Version 2 host routers are reset to a known state first. }
  if Host^.Version >= CapabilitiesVersion2 then
  begin
    WriteRegister(Host, RegisterReset, ResetHostRouter);
    SleepMilliseconds(100);
    Start := UptimeMilliseconds;
    while ((ReadRegister(Host, RegisterReset) and ResetHostRouter) <> 0) and (UptimeMilliseconds - Start < 500) do
      SleepMilliseconds(1);
  end;
  DisableAllInterrupts(Host);
  GetPciFunctionDmaAttributes(Pci, Host^.Dma);
  if not AllocateRings(Host) then
  begin
    Say(Host, 'not enough memory for the rings; left alone');
    Exit;
  end;
  InitializeEvent(Host^.Activity, EventKindSynchronization, False);
  InitializeDeferredCall(Host^.WakeCall, @WakeActivity, Host);
  if ConnectPciExtendedMessageInterrupt(Pci, @HandleInterrupt, Host) then
    Host^.InterruptKind := 'MSI-X'
  else if ConnectPciMessageInterrupt(Pci, @HandleInterrupt, Host) then
    Host^.InterruptKind := 'MSI'
  else
    Host^.InterruptKind := nil;
  StartRings(Host);
  if Host^.InterruptKind = nil then
    Host^.InterruptKind := 'polling';
  WriteHostSummary(Host);
  RegisterPowerHandler('USB4 host interface', PowerStageBuses, @SuspendHost, @ResumeHost, Host);
  Result := Host;
end;

function FindUsb4HostInterfaces: Integer;
var
  Index: Integer;
  Host: PUsb4HostInterface;
begin
  HostCount := 0;
  for Index := 0 to RecordedCount - 1 do
  begin
    Host := StartHost(PciOfNode(Recorded[Index]));
    if Host <> nil then
    begin
      Hosts[HostCount] := Host;
      Inc(HostCount);
    end
    else
      MarkDeviceNodeFailed(Recorded[Index], 'the host interface could not be brought up');
  end;
  Result := HostCount;
end;

function Usb4IsTurnedOff: Boolean;
var
  Value: array[0..7] of Char;
begin
  Result := GetKernelOptionValue('usb4', @Value[0], SizeOf(Value)) and (Value[0] = 'o') and
    (Value[1] = 'f') and (Value[2] = 'f');
end;

var
  Usb4Matches: array[0..1] of TDeviceMatch;
  Usb4Description: TDriverDescription;

function RecordHostInterface(Node: PDeviceNode): TDeviceStartStatus;
begin
  if Usb4IsTurnedOff then
  begin
    SetNodeReason(Node, 'left alone (usb4=off)');
    Exit(DeviceStartDeclined);
  end;
  if RecordedCount >= MaximumUsb4HostInterfaces then
  begin
    SetNodeReason(Node, 'more host interfaces than the connection manager takes');
    Exit(DeviceStartFailed);
  end;
  Recorded[RecordedCount] := Node;
  Inc(RecordedCount);
  Result := DeviceStartOk;
end;

procedure RegisterUsb4HostInterfaceDriver;
begin
  Usb4Matches[0] := PciClassMatch(MatchAny, (LongWord(PciClassSerialBusCode) shl 16) or
    (LongWord(PciSubclassUsbCode) shl 8) or PciInterfaceUsb4, $FFFFFF, nil);
  Usb4Matches[1] := EndOfMatches;
  RegisterPciDriver(Usb4Description, 'usb4-nhi', @Usb4Matches[0], DeviceServiceIoSystem, @RecordHostInterface);
  { docs/architecture/stop-and-start.md }
  Usb4Description.StopRefusal := 'its driver cannot stop yet: the connection manager''s tunnels (PCIe, USB 3, ' +
    'DisplayPort) and the devices behind them would go with it, and its rings are not given back';
end;

function Usb4HostInterfaceCount: Integer;
begin
  Result := HostCount;
end;

function Usb4HostInterfaceAt(Index: Integer): PUsb4HostInterface;
begin
  if (Index < 0) or (Index >= HostCount) then
    Exit(nil);
  Result := Hosts[Index];
end;

end.
