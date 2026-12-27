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

  Translated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/ce.c and
  the MSI parts of pcic.c, licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2019 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
}

{
  ath11k's copy engines (ce.c) over the HAL's SRNG rings: the pipes of
  the chip's host table (ce.c's ath11k_host_ce_config_*), their source,
  destination and status rings, the MSI each ring raises
  (ath11k_ce_srng_msi_ring_params_setup with pcic.c's CE assignment),
  receive buffers posted and their completions handed up, sends and the
  reaping of what was sent, and the shadow configuration of the copy
  engine rings (ath11k_ce_shadow_config, ath11k_ce_get_shadow_config).

  Where Linux maps an skb per entry, a pipe here has one DMA block per
  ring with a buffer per entry: a send copies into the entry's buffer,
  a receive hands the entry's buffer to the pipe's handler and posts it
  again. The CE4 shadow-register timer of dp.c becomes a flush at the
  next service pass. Pure: the platform gives DMA and memory.
}
unit QualcommWireless.CopyEngine;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HalDefinitions,
  QualcommWireless.Hal;

const
  Ath11kCopyEngineMaximum = 12;
  Ath11kCopyEngineErrorNoBuffers = -105;
  Ath11kCopyEngineErrorNoSpace = -28;
  Ath11kCopyEngineErrorInvalid = -22;
  Ath11kCopyEngineErrorNoMemory = -12;
  Ath11kCopyEngineErrorIo = -5;
  Ath11kCopyEngineErrorShutdown = -108;
  { ath11k_ce_need_shadow_fix. }
  Ath11kCopyEngineShadowFix = 4;

type
  TAth11kCopyEngineReceive = procedure(Context: Pointer; Pipe: Integer; Handler: LongWord; Data: PByte;
    Length: LongWord);

  TAth11kCopyEnginePlatform = record
    Context: Pointer;
    AllocateDma: function(Context: Pointer; Size: PtrUInt; out BusAddress: QWord): Pointer;
    FreeDma: procedure(Context: Pointer; Memory: Pointer; Size: PtrUInt; BusAddress: QWord);
    AllocateMemory: function(Context: Pointer; Size: PtrUInt): Pointer;
    FreeMemory: procedure(Context: Pointer; Memory: Pointer);
    Receive: TAth11kCopyEngineReceive;
  end;

  { struct ath11k_ce_ring, with the entries' buffers. }
  TAth11kCopyEngineRing = record
    Entries: LongWord;
    EntriesMask: LongWord;
    SoftwareIndex: LongWord;
    WriteIndex: LongWord;
    HalRingId: Integer;
    Descriptors: Pointer;
    DescriptorsBus: QWord;
    DescriptorsSize: PtrUInt;
    Buffers: PByte;
    BuffersBus: QWord;
    BufferSize: LongWord;
    { Per entry: the bytes posted (receive) or queued (send). }
    Lengths: PLongWord;
  end;
  PAth11kCopyEngineRing = ^TAth11kCopyEngineRing;

  { struct ath11k_ce_pipe. }
  TAth11kCopyEnginePipe = record
    PipeNumber: Integer;
    AttributeFlags: LongWord;
    BufferSize: LongWord;
    ReceiveHandler: LongWord;
    SendHandler: LongWord;
    ReceiveBuffersNeeded: LongWord;
    Source: PAth11kCopyEngineRing;
    Destination: PAth11kCopyEngineRing;
    Status: PAth11kCopyEngineRing;
    ShadowPending: Boolean;
  end;
  PAth11kCopyEnginePipe = ^TAth11kCopyEnginePipe;

  { struct ath11k_ce with the MSI parts of struct ath11k_pci. }
  TAth11kCopyEngines = record
    Platform: TAth11kCopyEnginePlatform;
    Hal: PAth11kHal;
    Attributes: PAth11kCopyEngineAttributes;
    Count: Integer;
    CreditFlow: Boolean;
    SupportsShadowRegisters: Boolean;
    Pipes: array[0..Ath11kCopyEngineMaximum - 1] of TAth11kCopyEnginePipe;
    { ab->pci.msi: the address and data the device writes, the CE
      user's vectors (ath11k_get_user_msi_vector "CE"). }
    MsiAddress: QWord;
    MsiCount: LongWord;
    MsiDataStart: LongWord;
    MsiEnabled: Boolean;
    CrashFlush: Boolean;
  end;
  PAth11kCopyEngines = ^TAth11kCopyEngines;

{ ath11k_ce_alloc_pipes for the host table of the chip (Count pipes). }
function Ath11kCopyEngineAllocatePipes(var Engines: TAth11kCopyEngines; const Platform: TAth11kCopyEnginePlatform;
  Hal: PAth11kHal; Attributes: PAth11kCopyEngineAttributes; Count: Integer; CreditFlow: Boolean): Integer;
procedure Ath11kCopyEngineFreePipes(var Engines: TAth11kCopyEngines);
{ The MSI the rings raise: ab->pci.msi's address, and the CE user's
  data start and count; without it the rings raise none (polled). }
procedure Ath11kCopyEngineSetMessageInterrupt(var Engines: TAth11kCopyEngines; Address: QWord;
  DataStart, Count: LongWord);
{ ath11k_ce_get_shadow_config: the HAL's and the copy engines' shadow
  registers, once. }
procedure Ath11kCopyEngineShadowConfiguration(var Engines: TAth11kCopyEngines);
{ ath11k_ce_init_pipes. }
function Ath11kCopyEngineInitializePipes(var Engines: TAth11kCopyEngines): Integer;
{ ath11k_ce_rx_post_buf. }
function Ath11kCopyEnginePostReceiveBuffers(var Engines: TAth11kCopyEngines): Integer;
{ ath11k_ce_send: Data copied into the pipe's next entry. }
function Ath11kCopyEngineSend(var Engines: TAth11kCopyEngines; PipeNumber: Integer; Data: PByte; Length: LongWord;
  TransferId: Word): Integer;
{ ath11k_ce_per_engine_service: completions of one pipe. }
procedure Ath11kCopyEngineService(var Engines: TAth11kCopyEngines; PipeNumber: Integer);
{ Every pipe: what the interrupt (or a poll) asks for. }
procedure Ath11kCopyEngineServiceAll(var Engines: TAth11kCopyEngines);
{ ath11k_ce_cleanup_pipes. }
procedure Ath11kCopyEngineCleanupPipes(var Engines: TAth11kCopyEngines);
{ ath11k_pcic_get_ce_msi_idx. }
function Ath11kCopyEngineMsiIndex(var Engines: TAth11kCopyEngines; CopyEngineId: Integer): LongWord;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic;

{ roundup_pow_of_two. }
function PowerOfTwo(Value: LongWord): LongWord;
begin
  Result := 1;
  while Result < Value do
    Result := Result shl 1;
end;

{ ath11k_ce_alloc_ring with a buffer per entry. }
function AllocateRing(var Engines: TAth11kCopyEngines; Entries, DescriptorSize, BufferSize: LongWord;
  out Ring: PAth11kCopyEngineRing): Integer;
var
  Platform: ^TAth11kCopyEnginePlatform;
begin
  Platform := @Engines.Platform;
  Ring := Platform^.AllocateMemory(Platform^.Context, SizeOf(TAth11kCopyEngineRing));
  if Ring = nil then
    Exit(Ath11kCopyEngineErrorNoMemory);
  ZeroMemory(Ring, SizeOf(Ring^));
  Ring^.Entries := Entries;
  Ring^.EntriesMask := Entries - 1;
  Ring^.HalRingId := -1;
  Ring^.DescriptorsSize := Entries * DescriptorSize + CeDescRingAlign;
  Ring^.Descriptors := Platform^.AllocateDma(Platform^.Context, Ring^.DescriptorsSize, Ring^.DescriptorsBus);
  Ring^.Lengths := Platform^.AllocateMemory(Platform^.Context, Entries * SizeOf(LongWord));
  if (Ring^.Descriptors = nil) or (Ring^.Lengths = nil) then
    Exit(Ath11kCopyEngineErrorNoMemory);
  ZeroMemory(Ring^.Lengths, Entries * SizeOf(LongWord));
  if BufferSize > 0 then
  begin
    Ring^.BufferSize := BufferSize;
    Ring^.Buffers := Platform^.AllocateDma(Platform^.Context, Entries * BufferSize, Ring^.BuffersBus);
    if Ring^.Buffers = nil then
      Exit(Ath11kCopyEngineErrorNoMemory);
  end;
  Result := 0;
end;

procedure FreeRing(var Engines: TAth11kCopyEngines; var Ring: PAth11kCopyEngineRing);
var
  Platform: ^TAth11kCopyEnginePlatform;
begin
  if Ring = nil then
    Exit;
  Platform := @Engines.Platform;
  if Ring^.Descriptors <> nil then
    Platform^.FreeDma(Platform^.Context, Ring^.Descriptors, Ring^.DescriptorsSize, Ring^.DescriptorsBus);
  if Ring^.Buffers <> nil then
    Platform^.FreeDma(Platform^.Context, Ring^.Buffers, Ring^.Entries * Ring^.BufferSize, Ring^.BuffersBus);
  if Ring^.Lengths <> nil then
    Platform^.FreeMemory(Platform^.Context, Ring^.Lengths);
  Platform^.FreeMemory(Platform^.Context, Ring);
  Ring := nil;
end;

function Ath11kCopyEngineAllocatePipes(var Engines: TAth11kCopyEngines; const Platform: TAth11kCopyEnginePlatform;
  Hal: PAth11kHal; Attributes: PAth11kCopyEngineAttributes; Count: Integer; CreditFlow: Boolean): Integer;
var
  Index: Integer;
  Attribute: PAth11kCopyEngineAttributes;
  Pipe: PAth11kCopyEnginePipe;
  Entries: LongWord;
begin
  ZeroMemory(@Engines, SizeOf(Engines));
  if (Count < 0) or (Count > Ath11kCopyEngineMaximum) then
    Exit(Ath11kCopyEngineErrorInvalid);
  Engines.Platform := Platform;
  Engines.Hal := Hal;
  Engines.Attributes := Attributes;
  Engines.Count := Count;
  Engines.CreditFlow := CreditFlow;
  Engines.SupportsShadowRegisters := Hal^.SupportsShadowRegisters;
  for Index := 0 to Count - 1 do
  begin
    Attribute := @Attributes[Index];
    Pipe := @Engines.Pipes[Index];
    Pipe^.PipeNumber := Index;
    Pipe^.BufferSize := Attribute^.SourceMaximumBytes;
    Pipe^.AttributeFlags := Attribute^.Flags;
    Result := 0;
    if Attribute^.SourceEntries > 0 then
    begin
      Pipe^.SendHandler := Attribute^.SendHandler;
      Entries := PowerOfTwo(Attribute^.SourceEntries);
      Result := AllocateRing(Engines, Entries, Ath11kHalCopyEngineDescriptorSize(HalCeDescSrc),
        Attribute^.SourceMaximumBytes, Pipe^.Source);
    end;
    if (Result = 0) and (Attribute^.DestinationEntries > 0) then
    begin
      Pipe^.ReceiveHandler := Attribute^.ReceiveHandler;
      Entries := PowerOfTwo(Attribute^.DestinationEntries);
      Result := AllocateRing(Engines, Entries, Ath11kHalCopyEngineDescriptorSize(HalCeDescDst),
        Pipe^.BufferSize, Pipe^.Destination);
      if Result = 0 then
        Result := AllocateRing(Engines, Entries, Ath11kHalCopyEngineDescriptorSize(HalCeDescDstStatus), 0,
          Pipe^.Status);
    end;
    if Result <> 0 then
    begin
      Ath11kCopyEngineFreePipes(Engines);
      Exit;
    end;
  end;
  Result := 0;
end;

procedure Ath11kCopyEngineFreePipes(var Engines: TAth11kCopyEngines);
var
  Index: Integer;
begin
  for Index := 0 to Engines.Count - 1 do
  begin
    FreeRing(Engines, Engines.Pipes[Index].Source);
    FreeRing(Engines, Engines.Pipes[Index].Destination);
    FreeRing(Engines, Engines.Pipes[Index].Status);
  end;
end;

procedure Ath11kCopyEngineSetMessageInterrupt(var Engines: TAth11kCopyEngines; Address: QWord;
  DataStart, Count: LongWord);
begin
  Engines.MsiAddress := Address;
  Engines.MsiDataStart := DataStart;
  Engines.MsiCount := Count;
  Engines.MsiEnabled := Count > 0;
end;

procedure Ath11kCopyEngineShadowConfiguration(var Engines: TAth11kCopyEngines);
var
  Index: Integer;
begin
  if not Engines.SupportsShadowRegisters then
    Exit;
  if Engines.Hal^.ShadowRegisterCount > 0 then
    Exit;
  Ath11kHalShadowConfiguration(Engines.Hal^);
  { ath11k_ce_shadow_config. }
  for Index := 0 to Engines.Count - 1 do
  begin
    if Engines.Attributes[Index].SourceEntries > 0 then
      Ath11kHalUpdateShadowConfiguration(Engines.Hal^, HalCeSrc, Index);
    if Engines.Attributes[Index].DestinationEntries > 0 then
    begin
      Ath11kHalUpdateShadowConfiguration(Engines.Hal^, HalCeDst, Index);
      Ath11kHalUpdateShadowConfiguration(Engines.Hal^, HalCeDstStatus, Index);
    end;
  end;
end;

function Ath11kCopyEngineMsiIndex(var Engines: TAth11kCopyEngines; CopyEngineId: Integer): LongWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to Engines.Count - 1 do
  begin
    if (Engines.Attributes[Index].Flags and CeAttrDisIntr) <> 0 then
      Continue;
    if Index = CopyEngineId then
      Break;
    Inc(Result);
  end;
end;

{ ath11k_ce_init_ring with ath11k_ce_srng_msi_ring_params_setup. }
function InitializeRing(var Engines: TAth11kCopyEngines; Ring: PAth11kCopyEngineRing; CopyEngineId: Integer;
  RingType: LongWord): Integer;
var
  Parameters: TAth11kSrngParameters;
  Attribute: PAth11kCopyEngineAttributes;
  Interrupts: Boolean;
begin
  ZeroMemory(@Parameters, SizeOf(Parameters));
  Attribute := @Engines.Attributes[CopyEngineId];
  Parameters.RingBaseBus := Ring^.DescriptorsBus;
  Parameters.RingBase := Ring^.Descriptors;
  Parameters.EntryCount := Ring^.Entries;
  Interrupts := (Attribute^.Flags and CeAttrDisIntr) = 0;
  if Interrupts and Engines.MsiEnabled then
  begin
    Parameters.MsiAddress := Engines.MsiAddress;
    Parameters.MsiData := Ath11kCopyEngineMsiIndex(Engines, CopyEngineId) mod Engines.MsiCount +
      Engines.MsiDataStart;
    Parameters.Flags := Parameters.Flags or HalSrngFlagsMsiIntr;
  end;
  case RingType of
    HalCeSrc:
      if Interrupts then
        Parameters.InterruptBatchThreshold := 1;
    HalCeDst:
      begin
        Parameters.MaximumBufferLength := Attribute^.SourceMaximumBytes;
        if Interrupts then
        begin
          Parameters.InterruptTimerThreshold := 1024;
          Parameters.Flags := Parameters.Flags or HalSrngFlagsLowThreshIntrEn;
          Parameters.LowThreshold := Ring^.Entries - 3;
        end;
      end;
    HalCeDstStatus:
      if Interrupts then
      begin
        Parameters.InterruptBatchThreshold := 1;
        Parameters.InterruptTimerThreshold := $1000;
      end;
  else
    Exit(Ath11kCopyEngineErrorInvalid);
  end;
  Result := Ath11kHalSrngSetup(Engines.Hal^, RingType, CopyEngineId, 0, Parameters);
  if Result < 0 then
    Exit;
  Ring^.HalRingId := Result;
  Result := 0;
end;

function Ath11kCopyEngineInitializePipes(var Engines: TAth11kCopyEngines): Integer;
var
  Index: Integer;
  Pipe: PAth11kCopyEnginePipe;
begin
  for Index := 0 to Engines.Count - 1 do
  begin
    Pipe := @Engines.Pipes[Index];
    if Pipe^.Source <> nil then
    begin
      Result := InitializeRing(Engines, Pipe^.Source, Index, HalCeSrc);
      if Result <> 0 then
        Exit;
      Pipe^.Source^.WriteIndex := 0;
      Pipe^.Source^.SoftwareIndex := 0;
    end;
    if Pipe^.Destination <> nil then
    begin
      Result := InitializeRing(Engines, Pipe^.Destination, Index, HalCeDst);
      if Result <> 0 then
        Exit;
      if Pipe^.Destination^.Entries > 0 then
        Pipe^.ReceiveBuffersNeeded := Pipe^.Destination^.Entries - 2
      else
        Pipe^.ReceiveBuffersNeeded := 0;
      Pipe^.Destination^.WriteIndex := 0;
      Pipe^.Destination^.SoftwareIndex := 0;
    end;
    if Pipe^.Status <> nil then
    begin
      Result := InitializeRing(Engines, Pipe^.Status, Index, HalCeDstStatus);
      if Result <> 0 then
        Exit;
      Pipe^.Status^.WriteIndex := 0;
      Pipe^.Status^.SoftwareIndex := 0;
    end;
  end;
  Result := 0;
end;

{ ath11k_ce_rx_buf_enqueue_pipe: the destination ring's next entry gets
  the buffer of the same index. }
function EnqueueReceiveBuffer(var Engines: TAth11kCopyEngines; Pipe: PAth11kCopyEnginePipe): Integer;
var
  Ring: PAth11kCopyEngineRing;
  Srng: PAth11kSrng;
  Descriptor: PLongWord;
  WriteIndex: LongWord;
begin
  Ring := Pipe^.Destination;
  WriteIndex := Ring^.WriteIndex;
  Srng := @Engines.Hal^.Srngs[Ring^.HalRingId];
  Ath11kHalAccessBegin(Engines.Hal^, Srng^);
  Result := Ath11kCopyEngineErrorNoSpace;
  if Ath11kHalSourceFree(Srng^, False) >= 1 then
  begin
    Descriptor := Ath11kHalSourceNextEntry(Srng^);
    if Descriptor <> nil then
    begin
      Ath11kHalCopyEngineDestinationSet(Descriptor, Ring^.BuffersBus + QWord(WriteIndex) * Ring^.BufferSize);
      Ring^.Lengths[WriteIndex] := Ring^.BufferSize;
      Ring^.WriteIndex := (WriteIndex + 1) and Ring^.EntriesMask;
      Dec(Pipe^.ReceiveBuffersNeeded);
      Result := 0;
    end;
  end;
  Ath11kHalAccessEnd(Engines.Hal^, Srng^);
end;

{ ath11k_ce_rx_post_pipe. }
function PostPipe(var Engines: TAth11kCopyEngines; Pipe: PAth11kCopyEnginePipe): Integer;
begin
  Result := 0;
  if (Pipe^.Destination = nil) or (Pipe^.Status = nil) then
    Exit;
  while Pipe^.ReceiveBuffersNeeded > 0 do
  begin
    Result := EnqueueReceiveBuffer(Engines, Pipe);
    if Result <> 0 then
      Exit;
  end;
end;

function Ath11kCopyEnginePostReceiveBuffers(var Engines: TAth11kCopyEngines): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Engines.Count - 1 do
  begin
    Result := PostPipe(Engines, @Engines.Pipes[Index]);
    if (Result <> 0) and (Result <> Ath11kCopyEngineErrorNoSpace) then
      Exit;
  end;
  Result := 0;
end;

{ ath11k_ce_completed_recv_next: the status ring's next entry, the
  length the chip wrote, the destination buffer at the software index. }
function CompletedReceiveNext(var Engines: TAth11kCopyEngines; Pipe: PAth11kCopyEnginePipe; out Index: LongWord;
  out Length: LongWord): Boolean;
var
  Srng: PAth11kSrng;
  Descriptor: PLongWord;
begin
  Index := Pipe^.Destination^.SoftwareIndex;
  Length := 0;
  Srng := @Engines.Hal^.Srngs[Pipe^.Status^.HalRingId];
  Ath11kHalAccessBegin(Engines.Hal^, Srng^);
  Descriptor := Ath11kHalDestinationNextEntry(Srng^);
  Result := Descriptor <> nil;
  if Result then
  begin
    Length := Ath11kHalCopyEngineStatusLength(Descriptor);
    Pipe^.Destination^.SoftwareIndex := (Index + 1) and Pipe^.Destination^.EntriesMask;
    Inc(Pipe^.ReceiveBuffersNeeded);
  end;
  Ath11kHalAccessEnd(Engines.Hal^, Srng^);
end;

{ ath11k_ce_recv_process_cb: each completion handed up as it comes
  (Linux gathers them first; the handler here takes the bytes before the
  buffer is posted again), then the buffers posted. }
procedure ReceiveProcess(var Engines: TAth11kCopyEngines; Pipe: PAth11kCopyEnginePipe);
var
  Index, Length, Maximum: LongWord;
  Ring: PAth11kCopyEngineRing;
begin
  Ring := Pipe^.Destination;
  while CompletedReceiveNext(Engines, Pipe, Index, Length) do
  begin
    Maximum := Ring^.Lengths[Index];
    if (Maximum < Length) or (Length = 0) then
      Continue;
    if Assigned(Engines.Platform.Receive) then
      Engines.Platform.Receive(Engines.Platform.Context, Pipe^.PipeNumber, Pipe^.ReceiveHandler,
        Ring^.Buffers + Index * Ring^.BufferSize, Length);
  end;
  PostPipe(Engines, Pipe);
end;

{ ath11k_ce_completed_send_next. }
function CompletedSendNext(var Engines: TAth11kCopyEngines; Pipe: PAth11kCopyEnginePipe): Boolean;
var
  Srng: PAth11kSrng;
begin
  Srng := @Engines.Hal^.Srngs[Pipe^.Source^.HalRingId];
  Ath11kHalAccessBegin(Engines.Hal^, Srng^);
  Result := Ath11kHalSourceReapNext(Srng^) <> nil;
  if Result then
  begin
    Pipe^.Source^.Lengths[Pipe^.Source^.SoftwareIndex] := 0;
    Pipe^.Source^.SoftwareIndex := (Pipe^.Source^.SoftwareIndex + 1) and Pipe^.Source^.EntriesMask;
  end;
end;

{ ath11k_ce_tx_process_cb: what was sent is done with (the buffer is the
  pipe's; HTC's completion is of no use with credit flow, and the copy
  leaves nothing to free without it). }
procedure SendProcess(var Engines: TAth11kCopyEngines; Pipe: PAth11kCopyEnginePipe);
begin
  while CompletedSendNext(Engines, Pipe) do
    ;
end;

function Ath11kCopyEngineSend(var Engines: TAth11kCopyEngines; PipeNumber: Integer; Data: PByte; Length: LongWord;
  TransferId: Word): Integer;
var
  Pipe: PAth11kCopyEnginePipe;
  Ring: PAth11kCopyEngineRing;
  Srng: PAth11kSrng;
  Descriptor: PLongWord;
  WriteIndex, SoftwareIndex, Used: LongWord;
  ByteSwap: Byte;
begin
  if (PipeNumber < 0) or (PipeNumber >= Engines.Count) then
    Exit(Ath11kCopyEngineErrorInvalid);
  Pipe := @Engines.Pipes[PipeNumber];
  Ring := Pipe^.Source;
  if (Ring = nil) or (Length > Ring^.BufferSize) then
    Exit(Ath11kCopyEngineErrorInvalid);
  if (Pipe^.AttributeFlags and CeAttrDisIntr) <> 0 then
  begin
    WriteIndex := Ring^.WriteIndex;
    SoftwareIndex := Ring^.SoftwareIndex;
    if WriteIndex >= SoftwareIndex then
      Used := WriteIndex - SoftwareIndex
    else
      Used := Ring^.Entries - SoftwareIndex + WriteIndex;
    if Used > Ath11kCeUsageThreshold then
      SendProcess(Engines, Pipe);
  end;
  if Engines.CrashFlush then
    Exit(Ath11kCopyEngineErrorShutdown);
  WriteIndex := Ring^.WriteIndex;
  Srng := @Engines.Hal^.Srngs[Ring^.HalRingId];
  Ath11kHalAccessBegin(Engines.Hal^, Srng^);
  if Ath11kHalSourceFree(Srng^, False) < 1 then
  begin
    Ath11kHalAccessEnd(Engines.Hal^, Srng^);
    Exit(Ath11kCopyEngineErrorNoBuffers);
  end;
  Descriptor := Ath11kHalSourceNextReaped(Srng^);
  if Descriptor = nil then
  begin
    Ath11kHalAccessEnd(Engines.Hal^, Srng^);
    Exit(Ath11kCopyEngineErrorNoBuffers);
  end;
  ByteSwap := 0;
  if (Pipe^.AttributeFlags and CeAttrByteSwapData) <> 0 then
    ByteSwap := 1;
  CopyMemory((Ring^.Buffers + WriteIndex * Ring^.BufferSize), Data, Length);
  FullMemoryBarrier;
  Ath11kHalCopyEngineSourceSet(Descriptor, Ring^.BuffersBus + QWord(WriteIndex) * Ring^.BufferSize, Length,
    TransferId, ByteSwap);
  Ring^.Lengths[WriteIndex] := Length;
  Ring^.WriteIndex := (WriteIndex + 1) and Ring^.EntriesMask;
  Ath11kHalAccessEnd(Engines.Hal^, Srng^);
  if Engines.SupportsShadowRegisters and (PipeNumber = Ath11kCopyEngineShadowFix) then
    Pipe^.ShadowPending := True;
  Result := 0;
end;

procedure Ath11kCopyEngineService(var Engines: TAth11kCopyEngines; PipeNumber: Integer);
var
  Pipe: PAth11kCopyEnginePipe;
begin
  if (PipeNumber < 0) or (PipeNumber >= Engines.Count) then
    Exit;
  Pipe := @Engines.Pipes[PipeNumber];
  if Engines.Attributes[PipeNumber].SourceEntries > 0 then
    SendProcess(Engines, Pipe);
  if (Pipe^.ReceiveHandler <> 0) and (Pipe^.Destination <> nil) then
    ReceiveProcess(Engines, Pipe);
  { dp.c's shadow timer: the head of CE4 written again once the ring
    has entries the chip has not taken. }
  if Pipe^.ShadowPending and (Pipe^.Source <> nil) then
  begin
    Ath11kHalShadowUpdate(Engines.Hal^, Engines.Hal^.Srngs[Pipe^.Source^.HalRingId]);
    Pipe^.ShadowPending := False;
  end;
end;

procedure Ath11kCopyEngineServiceAll(var Engines: TAth11kCopyEngines);
var
  Index: Integer;
begin
  for Index := 0 to Engines.Count - 1 do
    if (Engines.Attributes[Index].Flags and CeAttrDisIntr) = 0 then
      Ath11kCopyEngineService(Engines, Index)
    else if Engines.Pipes[Index].ShadowPending then
      Ath11kCopyEngineService(Engines, Index);
end;

procedure Ath11kCopyEngineCleanupPipes(var Engines: TAth11kCopyEngines);
var
  Index: Integer;
  Pipe: PAth11kCopyEnginePipe;
begin
  for Index := 0 to Engines.Count - 1 do
  begin
    Pipe := @Engines.Pipes[Index];
    { ath11k_ce_poll_send_completed. }
    if ((Pipe^.AttributeFlags and CeAttrDisIntr) <> 0) and (Engines.Attributes[Index].SourceEntries > 0) and
      (Pipe^.Source <> nil) and (Pipe^.Source^.HalRingId >= 0) then
      SendProcess(Engines, Pipe);
  end;
end;

end.
