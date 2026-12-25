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
  The entropy source class (Linux's drivers/char/hw_random/core.c):
  each hardware random number generator a driver has (virtio-rng,
  iproc-rng200, a TPM's tpm-rng-N, the processor's own) registers with a quality (bits of
  entropy per 1024 bits it gives, 1024 by default, rng_quality) and a
  read routine; the best (highest quality) is the current one unless
  root chose one (rng_current; "none" for none), and the "hwrng"
  thread reads 32 bytes of it at a time into the kernel's pool
  (Kernel.Random's AddHardwareRandomness), credited bytes * 8 *
  quality / 1024 bits as add_hwgenerator_randomness does; once the
  pool is ready it waits the reseed interval (60 s) between reads.

  Each source is a class device named as Linux names the generator
  ("virtio_rng.0", "iproc-rng200", "rdseed"), with its quality
  (writable, root), whether it is the current one, and what it gave.
  The control device "hwrng" holds rng_current (writable),
  rng_available, rng_selected, rng_quality, and the pool's
  entropy_avail, poolsize and crng_ready.
}
unit Io.EntropySources;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.ClassDevices;

type
  { Up to Capacity bytes into Buffer: how many (0 none now, below 0 an
    error). Passive level; Wait: it may wait for more. }
  TEntropySourceRead = function(Context: Pointer; Buffer: PByte; Capacity: LongWord; Wait: Boolean): LongInt;

  PEntropySource = ^TEntropySource;
  TEntropySource = record
    Device: PClassDevice;
    Name: array[0..23] of Char;
    Quality: LongWord;
    Read: TEntropySourceRead;
    Context: Pointer;
    BytesRead: QWord;
    BitsCredited: QWord;
    Failures: QWord;
  end;

{ Quality 0: the default (1024). Passive level. }
function RegisterEntropySource(Node: PDeviceNode; Name: PChar; Quality: LongWord; Read: TEntropySourceRead;
  Context: Pointer): PEntropySource;
{ Waits while a read of it runs. }
procedure UnregisterEntropySource(Source: PEntropySource);
{ The processor's generator (RDSEED, RDRAND, RNDR) as a source, if the
  processor has one. At start. }
procedure RegisterProcessorEntropySource;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Arch.Cpu,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Threads,
  Kernel.LedgerOwners,
  Kernel.Random,
  Memory.KernelHeap,
  Processes.Thread,
  Io.TextBuffers,
  Io.ClassAttributes;

const
  MaximumSources = 8;
  DefaultQuality = 1024;
  ReadBytes = 32;
  { crng_reseed_interval once ready; until then a short pause. }
  ReseedIntervalMilliseconds = 60000;
  NotReadyMilliseconds = 100;

var
  Lock: TMutex;
  { Held while the thread reads a source. }
  ReadLock: TMutex;
  Ready: Boolean;
  Started: Boolean;
  Wake: TEvent;
  Sources: array[0..MaximumSources - 1] of PEntropySource;
  Current: PEntropySource;
  { Chosen by root (rng_selected): kept even if a better one comes. }
  Selected: Boolean;
  Routines: TClassDeviceRoutines;
  ControlRoutines: TClassDeviceRoutines;
  ControlDevice: PClassDevice;

function ReadProcessor(Context: Pointer; Buffer: PByte; Capacity: LongWord; Wait: Boolean): LongInt; forward;

{ Under Lock: the best source, unless one was chosen. }
procedure ChooseCurrent;
var
  Index: LongInt;
begin
  if Selected then
    Exit;
  Current := nil;
  for Index := 0 to MaximumSources - 1 do
    if (Sources[Index] <> nil) and ((Current = nil) or (Sources[Index]^.Quality > Current^.Quality) or
       ((Sources[Index]^.Quality = Current^.Quality) and (Current^.Read = @ReadProcessor) and
        (Sources[Index]^.Read <> @ReadProcessor))) then
      { A device's generator before the processor's at the same quality
        (Linux has no processor hwrng). }
      Current := Sources[Index];
end;

procedure ReadCurrent(out Wait: QWord);
var
  Buffer: array[0..ReadBytes - 1] of Byte;
  Count: LongInt;
  Source: PEntropySource;
  Credit: QWord;
begin
  Wait := ReseedIntervalMilliseconds;
  AcquireMutex(ReadLock);
  AcquireMutex(Lock);
  Source := Current;
  ReleaseMutex(Lock);
  if (Source = nil) or not Assigned(Source^.Read) then
  begin
    ReleaseMutex(ReadLock);
    Exit;
  end;
  Count := Source^.Read(Source^.Context, @Buffer[0], ReadBytes, True);
  if Count > 0 then
  begin
    { rc * (rng->quality ?: 1024) * 8 / 1024. }
    Credit := QWord(Count) * 8 * Source^.Quality div 1024;
    AddHardwareRandomness(@Buffer[0], Count, LongWord(Credit));
    Inc(Source^.BytesRead, Count);
    Inc(Source^.BitsCredited, Credit);
  end
  else
    Inc(Source^.Failures);
  FillMemory(@Buffer[0], SizeOf(Buffer), 0);
  ReleaseMutex(ReadLock);
  if not RandomIsReady then
    Wait := NotReadyMilliseconds;
end;

procedure RunFill(Context: Pointer);
var
  Wait: QWord;
begin
  while True do
  begin
    ReadCurrent(Wait);
    WaitForEventWithOptions(Wake, Wait, False);
  end;
end;

procedure Describe(Device: PClassDevice; var List: TClassAttributeList);
var
  Copy: TEntropySource;
  IsCurrent: Boolean;
begin
  AcquireMutex(Lock);
  Copy := PEntropySource(Device^.ClassData)^;
  IsCurrent := Current = PEntropySource(Device^.ClassData);
  ReleaseMutex(Lock);
  AddTextAttribute(List, 'name', @Copy.Name[0]);
  AddIntegerAttribute(List, 'rng_quality', Copy.Quality, ClassAttributeWritable);
  AddIntegerAttribute(List, 'current', Ord(IsCurrent));
  AddIntegerAttribute(List, 'bytes_read', Int64(Copy.BytesRead));
  AddIntegerAttribute(List, 'bits_credited', Int64(Copy.BitsCredited));
  AddIntegerAttribute(List, 'failures', Int64(Copy.Failures));
end;

function Store(Device: PClassDevice; constref Attribute: TAbiClassAttribute): LongInt;
begin
  if not AttributeIs(Attribute, 'rng_quality') then
    Exit(ErrorNotFound);
  { rng_quality_store: 0-1024, and the best source chosen again. }
  if (Attribute.Value < 0) or (Attribute.Value > 1024) then
    Exit(ErrorInvalidArgument);
  AcquireMutex(Lock);
  PEntropySource(Device^.ClassData)^.Quality := LongWord(Attribute.Value);
  ChooseCurrent;
  ReleaseMutex(Lock);
  Result := ErrorNone;
end;

{ The class device's last reference: a driver that never unregistered
  its source (its stop did not return, recovery released its class
  devices) leaves it in the list; it goes now, before its memory. }
procedure Release(Device: PClassDevice);
var
  Source: PEntropySource;
  Index: LongInt;
begin
  Source := PEntropySource(Device^.ClassData);
  if Source <> nil then
  begin
    AcquireMutex(ReadLock);
    AcquireMutex(Lock);
    for Index := 0 to MaximumSources - 1 do
      if Sources[Index] = Source then
        Sources[Index] := nil;
    if Current = Source then
    begin
      Current := nil;
      Selected := False;
    end;
    Source^.Read := nil;
    ChooseCurrent;
    ReleaseMutex(Lock);
    ReleaseMutex(ReadLock);
  end;
  FreeKernelMemory(Source);
end;

procedure DescribeControl(Device: PClassDevice; var List: TClassAttributeList);
var
  Index: LongInt;
  Available: array[0..ClassAttributeTextLength - 1] of Char;
  CurrentName: array[0..23] of Char;
  Quality: LongWord;
begin
  Available[0] := #0;
  AcquireMutex(Lock);
  for Index := 0 to MaximumSources - 1 do
    if Sources[Index] <> nil then
    begin
      if Available[0] <> #0 then
        AppendText(@Available[0], SizeOf(Available), ' ');
      AppendText(@Available[0], SizeOf(Available), @Sources[Index]^.Name[0]);
    end;
  if Current <> nil then
  begin
    CopyText(@CurrentName[0], @Current^.Name[0], SizeOf(CurrentName));
    Quality := Current^.Quality;
  end
  else
  begin
    CopyText(@CurrentName[0], 'none', SizeOf(CurrentName));
    Quality := 0;
  end;
  ReleaseMutex(Lock);
  AddTextAttribute(List, 'rng_current', @CurrentName[0], ClassAttributeWritable);
  AddTextAttribute(List, 'rng_available', @Available[0]);
  AddIntegerAttribute(List, 'rng_selected', Ord(Selected));
  AddIntegerAttribute(List, 'rng_quality', Quality);
  AddIntegerAttribute(List, 'entropy_avail', RandomEntropyAvailable);
  AddIntegerAttribute(List, 'poolsize', RandomPoolBits);
  AddIntegerAttribute(List, 'crng_ready', Ord(RandomIsReady));
end;

function StoreControl(Device: PClassDevice; constref Attribute: TAbiClassAttribute): LongInt;
var
  Name: array[0..ClassAttributeTextLength] of Char;
  Index: LongInt;
begin
  if not AttributeIs(Attribute, 'rng_current') then
    Exit(ErrorNotFound);
  CopyMemory(@Name[0], @Attribute.Text[0], ClassAttributeTextLength);
  Name[ClassAttributeTextLength] := #0;
  Result := ErrorNotFound;
  AcquireMutex(ReadLock);
  AcquireMutex(Lock);
  { rng_current_store: "none" for none, "" for the best again. }
  if TextIsEqual(@Name[0], 'none') then
  begin
    Current := nil;
    Selected := True;
    Result := ErrorNone;
  end
  else if Name[0] = #0 then
  begin
    Selected := False;
    ChooseCurrent;
    Result := ErrorNone;
  end
  else
    for Index := 0 to MaximumSources - 1 do
      if (Sources[Index] <> nil) and TextIsEqual(@Sources[Index]^.Name[0], @Name[0]) then
      begin
        Current := Sources[Index];
        Selected := True;
        Result := ErrorNone;
      end;
  ReleaseMutex(Lock);
  ReleaseMutex(ReadLock);
  if Result = ErrorNone then
    SignalEvent(Wake);
end;

procedure EnsureReady;
var
  Claimed: Boolean;
  PreviousOwner: TLedgerOwner;
begin
  if Ready then
    Exit;
  InitializeMutex(Lock);
  InitializeMutex(ReadLock);
  InitializeEvent(Wake, EventKindSynchronization, False);
  Routines.Describe := @Describe;
  Routines.Store := @Store;
  Routines.Release := @Release;
  ControlRoutines.Describe := @DescribeControl;
  ControlRoutines.Store := @StoreControl;
  Ready := True;
  ControlDevice := RegisterClassDevice(nil, DeviceClassEntropySource, 'hwrng', 'control', @ControlRoutines, nil,
    Claimed);
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Started := CreateSystemThread(@RunFill, nil, DefaultThreadPriority, 'hwrng', False) <> nil;
  LeaveLedgerOwner(PreviousOwner);
end;

function RegisterEntropySource(Node: PDeviceNode; Name: PChar; Quality: LongWord; Read: TEntropySourceRead;
  Context: Pointer): PEntropySource;
var
  Device: PClassDevice;
  Claimed: Boolean;
  PreviousOwner: TLedgerOwner;
  Index: LongInt;
begin
  EnsureReady;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Result := AllocateZeroedKernelMemory(SizeOf(TEntropySource));
  LeaveLedgerOwner(PreviousOwner);
  if Result = nil then
    Exit;
  CopyText(@Result^.Name[0], Name, SizeOf(Result^.Name));
  if Quality = 0 then
    Quality := DefaultQuality;
  if Quality > 1024 then
    Quality := 1024;
  Result^.Quality := Quality;
  Result^.Read := Read;
  Result^.Context := Context;
  Device := RegisterClassDevice(Node, DeviceClassEntropySource, Name, 'hwrng', @Routines, Result, Claimed);
  if Device = nil then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  if Claimed then
  begin
    { Its counts and quality kept; the new driver's routine. }
    FreeKernelMemory(Result);
    Result := PEntropySource(Device^.ClassData);
    AcquireMutex(Lock);
    Result^.Read := Read;
    Result^.Context := Context;
    ReleaseMutex(Lock);
  end;
  AcquireMutex(Lock);
  Result^.Device := Device;
  for Index := 0 to MaximumSources - 1 do
    if Sources[Index] = nil then
    begin
      Sources[Index] := Result;
      Break;
    end;
  ChooseCurrent;
  ReleaseMutex(Lock);
  if Started then
    SignalEvent(Wake);
end;

procedure UnregisterEntropySource(Source: PEntropySource);
var
  Index: LongInt;
begin
  if Source = nil then
    Exit;
  AcquireMutex(ReadLock);
  AcquireMutex(Lock);
  for Index := 0 to MaximumSources - 1 do
    if Sources[Index] = Source then
      Sources[Index] := nil;
  if Current = Source then
  begin
    Current := nil;
    Selected := False;
  end;
  Source^.Read := nil;
  ChooseCurrent;
  ReleaseMutex(Lock);
  ReleaseMutex(ReadLock);
  UnregisterClassDevice(Source^.Device);
end;

function ReadProcessor(Context: Pointer; Buffer: PByte; Capacity: LongWord; Wait: Boolean): LongInt;
var
  Value: QWord;
  Offset: LongWord;
  Part: LongWord;
begin
  Offset := 0;
  while Offset < Capacity do
  begin
    if not (ReadHardwareSeed(Value) or ReadHardwareRandom(Value)) then
      Break;
    for Part := 0 to 7 do
      if Offset + Part < Capacity then
        Buffer[Offset + Part] := Byte(Value shr (Part * 8));
    Inc(Offset, 8);
  end;
  if Offset > Capacity then
    Offset := Capacity;
  Result := LongInt(Offset);
end;

procedure RegisterProcessorEntropySource;
var
  Value: QWord;
begin
  { Not a hwrng on Linux (arch_get_random, trusted at boot); here a
    source like the others so it is seen and can be turned off. }
  if ReadHardwareSeed(Value) then
{$ifdef CPUX86_64}
    RegisterEntropySource(nil, 'rdseed', DefaultQuality, @ReadProcessor, nil)
{$else}
    RegisterEntropySource(nil, 'rndrrs', DefaultQuality, @ReadProcessor, nil)
{$endif}
  else if ReadHardwareRandom(Value) then
{$ifdef CPUX86_64}
    RegisterEntropySource(nil, 'rdrand', DefaultQuality, @ReadProcessor, nil);
{$else}
    RegisterEntropySource(nil, 'rndr', DefaultQuality, @ReadProcessor, nil);
{$endif}
end;

end.
