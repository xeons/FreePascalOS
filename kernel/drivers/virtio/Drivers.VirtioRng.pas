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
  virtio-rng (virtio 1.x section 5.4, Linux's drivers/char/hw_random/
  virtio-rng.c): the entropy device's one queue (requestq) is given a
  device-writable buffer and fills it with random bytes. Here one
  request at a time from the entropy source thread, polled with short
  sleeps (up to a second); an entropy source "virtio_rng.N" of the
  default quality, as Linux registers it.

  Dual mode (docs/architecture/driver-framework-user-mode-u5.md): its
  user-mode build is the virtio-rng package (DriverClassRandom through
  the relay, Relay.RandomClass); the kernel's stays the default, as the
  design keeps hardware random numbers in the kernel
  (driver.mode=virtio-rng:user runs the package).
}
unit Drivers.VirtioRng;

{$mode objfpc}

interface

procedure RegisterVirtioRngDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Mutex,
  Kernel.Scheduler,
  Io.Pci,
  Io.Dma,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Io.TextBuffers,
  Io.EntropySources,
  Abi.SystemCalls,
  Relay.Index,
  Relay.PciDevices,
  Io.SubFunctionMatching,
  Drivers.VirtioPci;

const
  RngDriverName = 'virtio-rng';
  TransitionalEntropyDeviceId = $1005;
  BufferBytes = 4096;
  ReadTimeoutMilliseconds = 1000;

type
  PVirtioRng = ^TVirtioRng;
  TVirtioRng = record
    Virtio: TVirtioDevice;
    Queue: TVirtqueue;
    Buffer: TDmaBuffer;
    Source: PEntropySource;
    Name: array[0..23] of Char;
  end;

var
  Matches: array[0..2] of TDeviceMatch;
  Description: TDriverDescription;
  MmioMatches: array[0..1] of TDeviceMatch;
  MmioDescription: TDriverDescription;
  NextNumber: LongWord;

function ReadRandom(Context: Pointer; Buffer: PByte; Capacity: LongWord; Wait: Boolean): LongInt;
var
  Rng: PVirtioRng;
  Started: QWord;
  Head: Word;
  Length: LongWord;
begin
  Rng := PVirtioRng(Context);
  if Capacity > BufferBytes then
    Capacity := BufferBytes;
  Rng^.Queue.Descriptors[0].Address := Rng^.Buffer.DeviceAddress;
  Rng^.Queue.Descriptors[0].Length := Capacity;
  Rng^.Queue.Descriptors[0].Flags := VirtqueueDescriptorWrite;
  Rng^.Queue.Descriptors[0].Next := 0;
  SubmitVirtqueueChain(Rng^.Queue);
  Started := UptimeMilliseconds;
  while not TakeVirtqueueUsedChain(Rng^.Queue, Head, Length) do
  begin
    if UptimeMilliseconds - Started > ReadTimeoutMilliseconds then
      Exit(-1);
    SleepMilliseconds(1);
  end;
  if Length > Capacity then
    Length := Capacity;
  CopyMemory(Buffer, Rng^.Buffer.Address, Length);
  FillMemory(Rng^.Buffer.Address, Length, 0);
  Result := LongInt(Length);
end;

function StartRng(Node: PDeviceNode): TDeviceStartStatus;
var
  Rng: PVirtioRng;
  Accepted: QWord;
begin
  Result := DeviceStartFailed;
  if (PciOfNode(Node) <> nil) and DualModeDriverRunsInUserMode(RngDriverName) then
  begin
    if BindPciNodeToRelay(Node, RngDriverName, DriverClassRandom, True) then
      Result := DeviceStartOk;
    Exit;
  end;
  Rng := AllocateZeroedKernelMemory(SizeOf(TVirtioRng));
  if Rng = nil then
    Exit;
  if not OpenVirtioNodeDevice(Node, Rng^.Virtio) then
  begin
    FreeKernelMemory(Rng);
    Exit;
  end;
  if not NegotiateVirtioFeatures(Rng^.Virtio, 0, Accepted) or
     not AllocateDmaBuffer(Rng^.Virtio.Dma, BufferBytes, DmaShared, Rng^.Buffer) or
     not SetUpVirtqueue(Rng^.Virtio, 0, Rng^.Queue) then
  begin
    FailVirtioDevice(Rng^.Virtio);
    if Rng^.Buffer.Address <> nil then
      FreeDmaBuffer(Rng^.Buffer);
    FreeKernelMemory(Rng);
    Exit;
  end;
  StartVirtioDevice(Rng^.Virtio);
  Rng^.Name[0] := #0;
  AppendText(@Rng^.Name[0], SizeOf(Rng^.Name), 'virtio_rng.');
  AppendDecimalText(@Rng^.Name[0], SizeOf(Rng^.Name), NextNumber);
  Inc(NextNumber);
  Node^.DriverContext := Rng;
  Rng^.Source := RegisterEntropySource(Node, @Rng^.Name[0], 0, @ReadRandom, Rng);
  Result := DeviceStartOk;
end;

function StopRng(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Rng: PVirtioRng;
begin
  if NodeIsBoundToPciRelay(Node) then
    Exit(StopPciRelayBinding(Node));
  Rng := PVirtioRng(Node^.DriverContext);
  if Rng <> nil then
  begin
    { Waits for a read running now. }
    UnregisterEntropySource(Rng^.Source);
    Rng^.Source := nil;
    StopVirtioDevice(Rng^.Virtio, nil, nil);
  end;
  Result := True;
end;

procedure RemoveRng(Node: PDeviceNode);
var
  Rng: PVirtioRng;
begin
  if NodeIsBoundToPciRelay(Node) then
  begin
    Node^.DriverContext := nil;
    Exit;
  end;
  Rng := PVirtioRng(Node^.DriverContext);
  if Rng = nil then
    Exit;
  FreeVirtqueue(Rng^.Queue);
  FreeDmaBuffer(Rng^.Buffer);
  CloseVirtioDevice(Rng^.Virtio);
  FreeKernelMemory(Rng);
  Node^.DriverContext := nil;
end;

procedure RegisterVirtioRngDriver;
begin
  Matches[0] := PciDeviceMatch(VirtioVendorId, VirtioModernDeviceIdBase + VirtioDeviceTypeEntropy, nil);
  Matches[1] := PciDeviceMatch(VirtioVendorId, TransitionalEntropyDeviceId, nil);
  Matches[2] := EndOfMatches;
  RegisterPciDriver(Description, RngDriverName, @Matches[0], DeviceServiceIoSystem, @StartRng);
  Description.StopDevice := @StopRng;
  Description.RemoveDevice := @RemoveRng;
  { The same device behind virtio-mmio (Drivers.VirtioMmioBus). }
  MmioMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'virtio-mmio.rng', 0, nil);
  MmioMatches[1] := EndOfMatches;
  RegisterBusDriver(MmioDescription, DeviceBusSubFunction, 'virtio-rng-mmio', @MmioMatches[0],
    DeviceServiceIoSystem, @StartRng);
  MmioDescription.StopDevice := @StopRng;
  MmioDescription.RemoveDevice := @RemoveRng;
  { Dual mode: the kernel's by default (hardware random numbers stay in
    the kernel), the virtio-rng package with driver.mode=virtio-rng:user. }
  RegisterDualModeDriver(RngDriverName, DriverClassRandom, False);
end;

end.
