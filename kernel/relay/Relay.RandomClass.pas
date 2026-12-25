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
  The hardware random number class through the relay (DriverClassRandom,
  docs/architecture/driver-framework-user-mode-u5.md): a user-mode
  driver of a random number generator (virtio-rng) becomes an entropy
  source (Io.EntropySources), as the kernel's built-in is, named
  DRIVER.N ("virtio_rng.0"; Linux's names).

  The relay keeps RandomReads reads of DriverControlRandomFill posted
  (each up to RandomReadBytes); a completed one puts its bytes in a
  ring and goes again while the ring has room for a whole read. The
  entropy source's read takes from the ring, waiting up to a second
  for bytes when asked to wait (the kernel's built-in waits as long).
  After a restart the reads are posted again; bytes in the ring stay
  (they came from the device). After a removal the source is
  unregistered (which waits for a read running).
}
unit Relay.RandomClass;

{$mode objfpc}

interface

uses
  Relay.Types;

function InitializeRandomClass(Relay: PRelay): Boolean;
procedure RandomInstanceRunning(Relay: PRelay);
procedure ServeRandomClass(Relay: PRelay);
procedure WithdrawRandomClass(Relay: PRelay);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  PendingDriversAbi,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Io.Manager,
  Io.TextBuffers,
  Io.DeviceNodes,
  Io.EntropySources,
  Relay.Requests;

const
  RandomReads = 2;
  RandomReadBytes = 256;
  RingBytes = 2048;
  WaitMilliseconds = 1000;

type
  PRandomRelay = ^TRandomRelay;

  TRandomRead = record
    Request: TIoRequest;
    Buffer: array[0..RandomReadBytes - 1] of Byte;
    Owner: PRandomRelay;
    Posted: Boolean;
  end;
  PRandomRead = ^TRandomRead;

  TRandomRelay = record
    Relay: PRelay;
    Lock: TSpinLock;
    Ring: array[0..RingBytes - 1] of Byte;
    Start: LongWord;
    Count: LongWord;
    Available: TEvent;
    Reads: array[0..RandomReads - 1] of TRandomRead;
    Source: PEntropySource;
    Name: array[0..23] of Char;
    Running: Boolean;
    Withdrawn: Boolean;
  end;

function PartOf(Relay: PRelay): PRandomRelay;
begin
  Result := PRandomRelay(Relay^.ClassPart);
end;

function InitializeRandomClass(Relay: PRelay): Boolean;
var
  Part: PRandomRelay;
  Index: LongInt;
begin
  if Relay^.ClassPart = nil then
    Relay^.ClassPart := AllocateZeroedKernelMemory(SizeOf(TRandomRelay))
  else
    FillMemory(Relay^.ClassPart, SizeOf(TRandomRelay), 0);
  Part := PartOf(Relay);
  if Part = nil then
    Exit(False);
  Part^.Relay := Relay;
  InitializeSpinLock(Part^.Lock);
  InitializeEvent(Part^.Available, EventKindNotification, False);
  for Index := 0 to RandomReads - 1 do
    Part^.Reads[Index].Owner := Part;
  Result := True;
end;

procedure PostRead(Read: PRandomRead); forward;

function RingRoom(Part: PRandomRelay): LongWord;
begin
  Result := RingBytes - Part^.Count;
end;

procedure TakeFill(Request: PIoRequest);
var
  Read: PRandomRead;
  Part: PRandomRelay;
  Bytes: LongWord;
  Index: LongWord;
  PreviousLevel: TPriorityLevel;
begin
  Read := PRandomRead(Request^.CompletionContext);
  Part := Read^.Owner;
  Read^.Posted := False;
  if Part^.Withdrawn then
    Exit;
  if (Request^.Status = ErrorNone) and (Request^.Information > 0) then
  begin
    Bytes := LongWord(Request^.Information);
    if Bytes > RandomReadBytes then
      Bytes := RandomReadBytes;
    PreviousLevel := AcquireSpinLock(Part^.Lock);
    if Bytes > RingRoom(Part) then
      Bytes := RingRoom(Part);
    for Index := 1 to Bytes do
      Part^.Ring[(Part^.Start + Part^.Count + Index - 1) mod RingBytes] := Read^.Buffer[Index - 1];
    Inc(Part^.Count, Bytes);
    ReleaseSpinLock(Part^.Lock, PreviousLevel);
    { What the device gave is not kept where it came. }
    FillMemory(@Read^.Buffer[0], RandomReadBytes, 0);
    if Bytes > 0 then
      SignalEvent(Part^.Available);
  end;
  if Request^.Status <> ErrorNoDevice then
    SignalEvent(Part^.Relay^.Work);
end;

procedure PostRead(Read: PRandomRead);
var
  Part: PRandomRelay;
begin
  Part := Read^.Owner;
  if Read^.Posted or Part^.Withdrawn or (RingRoom(Part) < RandomReadBytes) then
    Exit;
  FillMemory(@Read^.Request, SizeOf(TIoRequest), 0);
  Read^.Request.Operation := IoFunctionRead;
  Read^.Request.Device := Part^.Relay^.ClassDevice;
  Read^.Request.Buffer := @Read^.Buffer[0];
  Read^.Request.Length := RandomReadBytes;
  Read^.Request.ControlCode := DriverControlRandomFill;
  Read^.Request.Status := StatusPending;
  Read^.Request.CompletionRoutine := @TakeFill;
  Read^.Request.CompletionContext := Read;
  Read^.Posted := True;
  if SendRelayRequest(Part^.Relay, Read^.Request) <> StatusPending then
    Read^.Posted := False;
end;

{ The entropy source's read (the entropy thread, passive level). }
function ReadRandom(Context: Pointer; Buffer: PByte; Capacity: LongWord; Wait: Boolean): LongInt;
var
  Part: PRandomRelay;
  PreviousLevel: TPriorityLevel;
  Taken: LongWord;
  Index: LongWord;
begin
  Part := PRandomRelay(Context);
  if Part^.Withdrawn then
    Exit(-1);
  if Wait and (Part^.Count = 0) then
    WaitForEventWithOptions(Part^.Available, WaitMilliseconds, False);
  PreviousLevel := AcquireSpinLock(Part^.Lock);
  Taken := Part^.Count;
  if Taken > Capacity then
    Taken := Capacity;
  for Index := 1 to Taken do
  begin
    Buffer[Index - 1] := Part^.Ring[Part^.Start];
    Part^.Ring[Part^.Start] := 0;
    Part^.Start := (Part^.Start + 1) mod RingBytes;
  end;
  Dec(Part^.Count, Taken);
  if Part^.Count = 0 then
    ResetEvent(Part^.Available);
  ReleaseSpinLock(Part^.Lock, PreviousLevel);
  if Taken > 0 then
    SignalEvent(Part^.Relay^.Work);
  Result := LongInt(Taken);
end;

procedure RandomInstanceRunning(Relay: PRelay);
var
  Part: PRandomRelay;
  Index: LongInt;
  Length: LongInt;
begin
  Part := PartOf(Relay);
  if (Part = nil) or Part^.Withdrawn then
    Exit;
  Part^.Running := True;
  if Part^.Source = nil then
  begin
    { The driver's name with Linux's underscores: virtio-rng's source
      is virtio_rng.N as the built-in's. }
    CopyText(@Part^.Name[0], @Relay^.DriverName[0], SizeOf(Part^.Name) - 6);
    Length := 0;
    while Part^.Name[Length] <> #0 do
    begin
      if Part^.Name[Length] = '-' then
        Part^.Name[Length] := '_';
      Inc(Length);
    end;
    AppendText(@Part^.Name[0], SizeOf(Part^.Name), '.');
    AppendDecimalText(@Part^.Name[0], SizeOf(Part^.Name), Relay^.Id);
    Part^.Source := RegisterEntropySource(FindDeviceNode(Relay^.NodeId), @Part^.Name[0], 0, @ReadRandom, Part);
  end;
  for Index := 0 to RandomReads - 1 do
    PostRead(@Part^.Reads[Index]);
end;

procedure ServeRandomClass(Relay: PRelay);
var
  Part: PRandomRelay;
  Index: LongInt;
begin
  Part := PartOf(Relay);
  if (Part = nil) or Part^.Withdrawn or not Part^.Running then
    Exit;
  for Index := 0 to RandomReads - 1 do
    PostRead(@Part^.Reads[Index]);
end;

procedure WithdrawRandomClass(Relay: PRelay);
var
  Part: PRandomRelay;
begin
  Part := PartOf(Relay);
  if (Part = nil) or Part^.Withdrawn then
    Exit;
  Part^.Withdrawn := True;
  SignalEvent(Part^.Available);
  if Part^.Source <> nil then
    UnregisterEntropySource(Part^.Source);
  Part^.Source := nil;
end;

end.
