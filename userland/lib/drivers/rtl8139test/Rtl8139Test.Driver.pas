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
  rtl8139test: the RTL8139 in user mode as the U5 tests' DMA path
  (docs/architecture/driver-framework-user-mode-u5.md; make
  user-mode-pci-qemu-test with driver.test=pci). The registers and
  values are the kernel's driver's (Drivers.Rtl8139.Registers, from
  Linux 7.3.7's drivers/net/ethernet/realtek/8139too.c): the ports
  BAR through the relay's port calls, a 32 KiB receive ring and four
  transmit buffers in DMA buffers of the grant, INTx with the interrupt
  disable bit (the RTL8139 has no MSI).

  A test device (rtl8139test0) whose controls (KernelControlHandle) are:

    Rtl8139TestLoopback N   N broadcast frames sent with the
                            transmitter's loopback (TxLoopBack, as
                            8139too's loopback test), each received
                            back and compared; answers the count alike
    Rtl8139TestCounters     frames looped back (low 32 bits) and
                            interrupts taken (high)
    Rtl8139TestExit         the host exits (status 3)
    Rtl8139TestBadDma       the receive ring's address moved past the
                            grant's buffers (64 MiB on) and a frame
                            looped: the device's write is outside its
                            domain, the IOMMU faults and the relay ends
                            the instance
    Rtl8139TestHangInterrupt interrupts no longer acknowledged and a
                            frame looped: the line stays masked and the
                            relay calls it a hang after 2 s
    Rtl8139TestDmaMode      the grant's DMA mode (GrantDma*)
}
unit Rtl8139Test.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  PendingDriversAbi,
  Driver.Bus,
  Driver.PciBus,
  Driver.Objects;

const
  Rtl8139TestLoopback = 1;
  Rtl8139TestCounters = 2;
  Rtl8139TestExit = 3;
  Rtl8139TestBadDma = 4;
  Rtl8139TestHangInterrupt = 5;
  Rtl8139TestDmaMode = 6;

  { Drivers.Rtl8139.Registers' (8139too.c's) registers and bits. }
  RegisterStationAddress = $00;
  RegisterTransmitStatus0 = $10;
  RegisterTransmitAddress0 = $20;
  RegisterReceiveBufferStart = $30;
  RegisterCommand = $37;
  RegisterReceiveReadPointer = $38;
  RegisterInterruptMask = $3C;
  RegisterInterruptStatus = $3E;
  RegisterTransmitConfiguration = $40;
  RegisterReceiveConfiguration = $44;
  RegisterMissedPackets = $4C;
  CommandBufferEmpty = $01;
  CommandTransmitEnable = $04;
  CommandReceiveEnable = $08;
  CommandReset = $10;
  InterruptReceiveOk = $0001;
  InterruptTransmitOk = $0004;
  InterruptsUsed = $807F;
  TransmitStatusOk = LongWord($00008000);
  TransmitEarlyThreshold256 = LongWord($00080000);
  TransmitConfigurationValue = LongWord($03000600);
  { 8139too.c's TxLoopBack: (1 << 18) | (1 << 17). }
  TransmitLoopback = LongWord($00060000);
  ReceiveAcceptPhysicalMatch = $00000002;
  ReceiveAcceptMulticast = $00000004;
  ReceiveAcceptBroadcast = $00000008;
  ReceiveWrap = $00000080;
  ReceiveDmaUnlimited = $00000700;
  ReceiveRing32K = $00001000;
  ReceiveNoFifoThreshold = $0000E000;
  ReceiveHeaderOk = $0001;
  ReceiveRingBytes = 32768;
  ReceiveBufferBytes = ReceiveRingBytes + 16 + 2048;
  TransmitSlotCount = 4;
  TransmitSlotBytes = 2048;
  LengthStillArriving = $FFF0;
  TestFrameBytes = 128;
  CheckSequenceBytes = 4;
  BadDmaDistance = QWord(64) shl 20;
  PortsBar = 0;

type
  TRtl8139TestDriver = class(TDriver)
  private
    FPci: TPciFunctionBus;
    FReceive: TPciDmaBuffer;
    FTransmit: TPciDmaBuffer;
    FInterrupt: TDeviceInterrupt;
    FReceiveOffset: LongWord;
    FTransmitNext: LongWord;
    FLooped: LongWord;
    FInterrupts: LongWord;
    FHanging: Boolean;
    FAddress: array[0..5] of Byte;
    function Ports8(Offset: LongWord): Byte;
    function Ports16(Offset: LongWord): Word;
    function Ports32(Offset: LongWord): LongWord;
    procedure SetPorts8(Offset: LongWord; Value: Byte);
    procedure SetPorts16(Offset: LongWord; Value: Word);
    procedure SetPorts32(Offset: LongWord; Value: LongWord);
    function ResetChip: Boolean;
    procedure StartReceiver(RingAddress: QWord);
    procedure SendFrame(Sequence: LongWord);
    function ReceiveFrame(Sequence: LongWord; TimeoutMilliseconds: LongWord): Boolean;
    function Loopback(Count: LongWord): LongInt;
    procedure ServiceInterrupt;
  public
    destructor Destroy; override;
    function Name: string; override;
    function Version: string; override;
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; override;
    function StartDevice(out Classes: TClassDeviceList): LongInt; override;
    procedure StopDevice(Reason: LongWord); override;
    procedure StartRequest(const Request: TDriverRequest); override;
    procedure Cancel(RequestId: QWord); override;
    procedure InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord); override;
    function InterruptCount: LongInt; override;
    function InterruptAt(Index: LongInt): TDeviceInterrupt; override;
  end;

implementation

destructor TRtl8139TestDriver.Destroy;
begin
  if FPci <> nil then
  begin
    if FReceive <> nil then
      FPci.FreeDma(FReceive);
    if FTransmit <> nil then
      FPci.FreeDma(FTransmit);
  end;
  inherited Destroy;
end;

function TRtl8139TestDriver.Name: string;
begin
  Result := 'rtl8139test';
end;

function TRtl8139TestDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TRtl8139TestDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  Result := inherited AddDevice(DeviceBus, Identifier, Generation, RestartRecord);
  if not (DeviceBus is TPciFunctionBus) then
    Exit(ErrorInvalidArgument);
  FPci := TPciFunctionBus(DeviceBus);
end;

function TRtl8139TestDriver.Ports8(Offset: LongWord): Byte;
begin
  Result := FPci.Read8(PortsBar, Offset);
end;

function TRtl8139TestDriver.Ports16(Offset: LongWord): Word;
begin
  Result := FPci.Read16(PortsBar, Offset);
end;

function TRtl8139TestDriver.Ports32(Offset: LongWord): LongWord;
begin
  Result := FPci.ReadLong(PortsBar, Offset);
end;

procedure TRtl8139TestDriver.SetPorts8(Offset: LongWord; Value: Byte);
begin
  FPci.Write8(PortsBar, Offset, Value);
end;

procedure TRtl8139TestDriver.SetPorts16(Offset: LongWord; Value: Word);
begin
  FPci.Write16(PortsBar, Offset, Value);
end;

procedure TRtl8139TestDriver.SetPorts32(Offset: LongWord; Value: LongWord);
begin
  FPci.WriteLong(PortsBar, Offset, Value);
end;

{ rtl8139_chip_reset: CmdReset, then wait (up to 1000 x 10 us there;
  100 ms here) for the bit to clear. }
function TRtl8139TestDriver.ResetChip: Boolean;
var
  Deadline: QWord;
begin
  SetPorts8(RegisterCommand, CommandReset);
  Deadline := GetTickCount64 + 100;
  repeat
    if (Ports8(RegisterCommand) and CommandReset) = 0 then
      Exit(True);
    Sleep(1);
  until GetTickCount64 > Deadline;
  Result := False;
end;

procedure TRtl8139TestDriver.StartReceiver(RingAddress: QWord);
begin
  SetPorts32(RegisterReceiveBufferStart, LongWord(RingAddress));
  SetPorts8(RegisterCommand, CommandReceiveEnable or CommandTransmitEnable);
  SetPorts32(RegisterReceiveConfiguration, ReceiveAcceptPhysicalMatch or ReceiveAcceptMulticast or
    ReceiveAcceptBroadcast or ReceiveWrap or ReceiveDmaUnlimited or ReceiveRing32K or ReceiveNoFifoThreshold);
  { The transmitter's configuration takes once it is enabled
    (rtl8139_hw_start writes it after the command). }
  SetPorts32(RegisterTransmitConfiguration, TransmitConfigurationValue or TransmitLoopback);
  FReceiveOffset := 0;
end;

function TRtl8139TestDriver.StartDevice(out Classes: TClassDeviceList): LongInt;
var
  Index: LongInt;
  Description: TAbiGrantPciDescription;
begin
  Classes := Default(TClassDeviceList);
  Result := FPci.DescribePci(Description);
  if Result <> ErrorNone then
    Exit;
  if not FPci.BarIsPorts(PortsBar) then
  begin
    WriteLn(StdErr, 'rtl8139test: BAR 0 is not the ports');
    Exit(ErrorNoDevice);
  end;
  WriteLn(StdErr, 'rtl8139test: DMA ', PciDmaModeName(Description.DmaMode));
  Result := FPci.EnableDevice(GrantEnablePorts);
  if Result = ErrorNone then
    Result := FPci.AllocateDma(ReceiveBufferBytes, GrantDma32Bit, FReceive);
  if Result = ErrorNone then
    Result := FPci.AllocateDma(TransmitSlotCount * TransmitSlotBytes, GrantDma32Bit, FTransmit);
  if Result <> ErrorNone then
  begin
    WriteLn(StdErr, 'rtl8139test: no grant for the ports or DMA (error ', Result, ')');
    Exit;
  end;
  Result := FPci.ConnectInterrupt(GrantPciLineResource, FInterrupt);
  if Result <> ErrorNone then
  begin
    WriteLn(StdErr, 'rtl8139test: no interrupt (error ', Result, ')');
    Exit;
  end;
  FPci.SetBusMaster(True);
  if not ResetChip then
  begin
    WriteLn(StdErr, 'rtl8139test: the chip did not come out of reset');
    Exit(ErrorIo);
  end;
  for Index := 0 to 5 do
    FAddress[Index] := Ports8(RegisterStationAddress + LongWord(Index));
  for Index := 0 to TransmitSlotCount - 1 do
    SetPorts32(RegisterTransmitAddress0 + LongWord(Index) * 4,
      LongWord(FTransmit.DeviceAddress + QWord(Index) * TransmitSlotBytes));
  FTransmitNext := 0;
  StartReceiver(FReceive.DeviceAddress);
  SetPorts32(RegisterMissedPackets, 0);
  SetPorts16(RegisterInterruptMask, InterruptsUsed);
  Classes.Count := 1;
  Classes.Classes[0] := DriverClassTest;
  Result := ErrorNone;
end;

procedure TRtl8139TestDriver.StopDevice(Reason: LongWord);
begin
  SetPorts16(RegisterInterruptMask, 0);
  SetPorts8(RegisterCommand, 0);
end;

procedure TRtl8139TestDriver.SendFrame(Sequence: LongWord);
var
  Slot: LongWord;
  Frame: PByte;
  Index: LongWord;
begin
  Slot := FTransmitNext mod TransmitSlotCount;
  Inc(FTransmitNext);
  Frame := FTransmit.Address + Slot * TransmitSlotBytes;
  FillChar(Frame^, 6, $FF);
  Move(FAddress[0], Frame[6], 6);
  { A local experimental EtherType (IEEE 802 88B5). }
  Frame[12] := $88;
  Frame[13] := $B5;
  PLongWord(Frame + 14)^ := Sequence;
  for Index := 18 to TestFrameBytes - 1 do
    Frame[Index] := Byte(Index xor Sequence);
  ReadWriteBarrier;
  SetPorts32(RegisterTransmitStatus0 + Slot * 4, TestFrameBytes or TransmitEarlyThreshold256);
end;

{ A loopback is answered as it is started, so the host's loop does not
  take the card's interrupts meanwhile: taken here, or the line would
  stay masked past the relay's deadline through a long loop. }
procedure TRtl8139TestDriver.ServiceInterrupt;
var
  Count: QWord;
begin
  if (FInterrupt <> nil) and not FHanging and (FInterrupt.Take(Count) = ErrorNone) and (Count > 0) then
    InterruptFired(FInterrupt, Count);
end;

function TRtl8139TestDriver.ReceiveFrame(Sequence: LongWord; TimeoutMilliseconds: LongWord): Boolean;
var
  Deadline: QWord;
  Header: PByte;
  Status: Word;
  Length: Word;
  Index: LongWord;
begin
  Result := False;
  Deadline := GetTickCount64 + TimeoutMilliseconds;
  while (Ports8(RegisterCommand) and CommandBufferEmpty) <> 0 do
  begin
    if GetTickCount64 > Deadline then
      Exit;
    ServiceInterrupt;
    Sleep(1);
  end;
  ReadWriteBarrier;
  Header := FReceive.Address + FReceiveOffset;
  Status := PWord(Header)^;
  Length := PWord(Header + 2)^;
  if (Length = LengthStillArriving) or ((Status and ReceiveHeaderOk) = 0) or
     (Length <> TestFrameBytes + CheckSequenceBytes) then
  begin
    WriteLn(StdErr, 'rtl8139test: frame ', Sequence, ' came back with status $', IntToHex(Status, 4),
      ' length ', Length);
    StartReceiver(FReceive.DeviceAddress);
    Exit;
  end;
  Result := (PLongWord(Header + 4 + 14)^ = Sequence);
  for Index := 18 to TestFrameBytes - 1 do
    if Header[4 + Index] <> Byte(Index xor Sequence) then
      Result := False;
  FReceiveOffset := ((FReceiveOffset + Length + 4 + 3) and not LongWord(3)) mod ReceiveRingBytes;
  SetPorts16(RegisterReceiveReadPointer, Word((FReceiveOffset - 16) and $FFFF));
end;

function TRtl8139TestDriver.Loopback(Count: LongWord): LongInt;
var
  Sequence: LongWord;
begin
  Result := 0;
  for Sequence := 1 to Count do
  begin
    SendFrame(FLooped + Sequence);
    if ReceiveFrame(FLooped + Sequence, 1000) then
      Inc(Result);
    ServiceInterrupt;
  end;
  Inc(FLooped, Result);
end;

procedure TRtl8139TestDriver.StartRequest(const Request: TDriverRequest);
begin
  if Request.Entry.Operation <> DriverRequestControl then
  begin
    Complete(Request, ErrorUnsupported, 0);
    Exit;
  end;
  case Request.Entry.Code of
    Rtl8139TestLoopback:
      if (Request.Entry.Value <= 0) or (Request.Entry.Value > 10000) then
        Complete(Request, ErrorInvalidArgument, 0)
      else
        Complete(Request, ErrorNone, Loopback(LongWord(Request.Entry.Value)));
    Rtl8139TestCounters:
      Complete(Request, ErrorNone, Int64((QWord(FInterrupts) shl 32) or FLooped));
    Rtl8139TestExit:
      begin
        { Answered first: a request outstanding when the host ends is
          sent again to the next instance, which would exit too. }
        Complete(Request, ErrorNone, 0);
        WriteLn(StdErr, 'rtl8139test: exiting as asked');
        Halt(3);
      end;
    Rtl8139TestBadDma:
      begin
        WriteLn(StdErr, 'rtl8139test: the receive ring moved outside the grant');
        Complete(Request, ErrorNone, 0);
        StartReceiver(FReceive.DeviceAddress + BadDmaDistance);
        SendFrame(0);
      end;
    Rtl8139TestHangInterrupt:
      begin
        WriteLn(StdErr, 'rtl8139test: interrupts left unacknowledged');
        FHanging := True;
        Complete(Request, ErrorNone, 0);
        SendFrame(0);
      end;
    Rtl8139TestDmaMode:
      Complete(Request, ErrorNone, 0);
  else
    Complete(Request, ErrorUnsupported, 0);
  end;
end;

procedure TRtl8139TestDriver.Cancel(RequestId: QWord);
begin
  { Every request is completed as it is started. }
end;

procedure TRtl8139TestDriver.InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord);
var
  Status: Word;
begin
  Inc(FInterrupts);
  if FHanging then
    Exit;
  Status := Ports16(RegisterInterruptStatus);
  { Write one to clear (rtl8139_interrupt's RTL_W16 (IntrStatus, ...)). }
  if Status <> 0 then
    SetPorts16(RegisterInterruptStatus, Status);
  Interrupt.Acknowledge;
end;

function TRtl8139TestDriver.InterruptCount: LongInt;
begin
  Result := Ord(FInterrupt <> nil);
end;

function TRtl8139TestDriver.InterruptAt(Index: LongInt): TDeviceInterrupt;
begin
  Result := FInterrupt;
end;

end.
