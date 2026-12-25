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
  The virtio PCI transport for user-mode drivers (U5), modern devices
  only (virtio 1.0 and later), on a TPciFunctionBus: Linux 7.3.7's
  drivers/virtio/virtio_pci_modern_dev.c and virtio_pci_modern.c, with
  the split virtqueue of virtio_ring.c (include/uapi/linux/virtio_pci.h,
  virtio_config.h, virtio_ring.h).

    - the vendor capabilities (09h) name the structures: common (type
      1), notify (2, with its offset multiplier), ISR (3), device (4);
      the first of each type with a BAR the function has
      (virtio_pci_find_capability), common and notify required;
    - the reset writes status 0 and waits for it to read 0 (vp_reset);
      the status goes ACKNOWLEDGE, DRIVER, then FEATURES_OK after the
      features (VERSION_1 required; ACCESS_PLATFORM taken when offered:
      the device's addresses are the grant's device addresses), read
      back, then DRIVER_OK (virtio_dev_probe, virtio_features_ok);
    - a queue: selected, its size read (0: none) and kept as offered,
      its vector set and read back (MSI-X entry 0 for everything: the
      grant has one message), its rings' addresses written, enabled;
      notified at notify base + queue_notify_off * multiplier with the
      queue's index (vp_notify);
    - without MSI-X the INTx line, the ISR byte read (which clears it)
      on each interrupt (vp_interrupt);
    - the device configuration read under config_generation
      (vp_get + vp_generation).

  The rings live in one DMA buffer each queue: descriptors (16 bytes
  each), then the available ring, then the used ring at the next 4 KiB.
}
unit Driver.VirtioPci;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  PendingDriversAbi,
  Driver.Bus,
  Driver.PciBus;

const
  VirtioStatusAcknowledge = $01;
  VirtioStatusDriver = $02;
  VirtioStatusDriverOk = $04;
  VirtioStatusFeaturesOk = $08;
  VirtioStatusNeedsReset = $40;
  VirtioStatusFailed = $80;

  VirtioFeatureVersion1 = 32;
  VirtioFeatureAccessPlatform = 33;
  VirtioFeatureRingPacked = 34;

  VirtioCapabilityCommon = 1;
  VirtioCapabilityNotify = 2;
  VirtioCapabilityIsr = 3;
  VirtioCapabilityDevice = 4;

  VirtioCommonDeviceFeatureSelect = 0;
  VirtioCommonDeviceFeature = 4;
  VirtioCommonDriverFeatureSelect = 8;
  VirtioCommonDriverFeature = 12;
  VirtioCommonConfigVector = 16;
  VirtioCommonQueueCount = 18;
  VirtioCommonStatus = 20;
  VirtioCommonConfigGeneration = 21;
  VirtioCommonQueueSelect = 22;
  VirtioCommonQueueSize = 24;
  VirtioCommonQueueVector = 26;
  VirtioCommonQueueEnable = 28;
  VirtioCommonQueueNotifyOffset = 30;
  VirtioCommonQueueDescriptorLow = 32;
  VirtioCommonQueueDescriptorHigh = 36;
  VirtioCommonQueueAvailableLow = 40;
  VirtioCommonQueueAvailableHigh = 44;
  VirtioCommonQueueUsedLow = 48;
  VirtioCommonQueueUsedHigh = 52;

  VirtioNoVector = $FFFF;
  VirtioIsrQueue = $01;
  VirtioIsrConfig = $02;

  VirtqDescriptorNext = $0001;
  VirtqDescriptorWrite = $0002;

  { Our largest queue: the device may offer more; we take at most this
    (a power of two, as the queue size must be). }
  VirtioMaximumQueueSize = 256;
  VirtioResetWaitMilliseconds = 1000;

type
  EVirtio = class(Exception);

  TVirtioStructure = record
    Present: Boolean;
    Bar: LongWord;
    Offset: LongWord;
    Length: LongWord;
  end;

  TVirtqSegment = record
    DeviceAddress: QWord;
    Length: LongWord;
    { The device writes it. }
    Writable: Boolean;
  end;

  TVirtioPciDevice = class;

  TVirtqueue = class
  private
    FDevice: TVirtioPciDevice;
    FIndex: Word;
    FSize: Word;
    FRings: TPciDmaBuffer;
    FDescriptors: PByte;
    FAvailable: PByte;
    FUsed: PByte;
    FFreeHead: LongInt;
    FFreeCount: LongInt;
    FNextFree: array of LongInt;
    FChainLength: array of LongInt;
    FTokens: array of PtrUInt;
    FAvailableIndex: Word;
    FLastUsed: Word;
    FNotifyOffset: LongWord;
  public
    constructor Create(Device: TVirtioPciDevice; Index: Word; Size: Word; Rings: TPciDmaBuffer;
      NotifyOffset: LongWord);
    destructor Destroy; override;
    { Puts a chain of Segments (the device-readable ones first) in the
      available ring; Token comes back from TakeUsed. False if there
      are not enough free descriptors. }
    function Add(const Segments: array of TVirtqSegment; Token: PtrUInt): Boolean;
    procedure Kick;
    { The next buffer the device used: its token and the bytes it
      wrote. False when none waits. }
    function TakeUsed(out Token: PtrUInt; out Written: LongWord): Boolean;
    function FreeDescriptors: LongInt;
    property Size: Word read FSize;
    property Index: Word read FIndex;
  end;

  TVirtioPciDevice = class
  private
    FBus: TPciFunctionBus;
    FCommon: TVirtioStructure;
    FNotify: TVirtioStructure;
    FIsr: TVirtioStructure;
    FDeviceConfig: TVirtioStructure;
    FNotifyMultiplier: LongWord;
    FUsesMsix: Boolean;
    FInterrupt: TDeviceInterrupt;
    FFeatures: QWord;
    FQueues: array of TVirtqueue;
    procedure FindStructures;
    function Common8(Offset: LongWord): Byte;
    function Common16(Offset: LongWord): Word;
    function Common32(Offset: LongWord): LongWord;
    procedure SetCommon8(Offset: LongWord; Value: Byte);
    procedure SetCommon16(Offset: LongWord; Value: Word);
    procedure SetCommon32(Offset: LongWord; Value: LongWord);
  public
    constructor Create(Bus: TPciFunctionBus);
    destructor Destroy; override;
    { Enables decoding and bus mastering, finds the structures, maps
      the BARs that hold them. Raises EVirtio. }
    procedure Open;
    procedure Reset;
    function Status: Byte;
    procedure AddStatus(Bits: Byte);
    function DeviceFeatures: QWord;
    { Offers Wanted (and VERSION_1, ACCESS_PLATFORM where the device
      has them), FEATURES_OK read back. Raises EVirtio when refused. }
    procedure NegotiateFeatures(Wanted: QWord);
    function HasFeature(Bit: LongWord): Boolean;
    function QueueCount: Word;
    { Sets queue Index up (at most MaximumSize entries). Raises EVirtio. }
    function SetUpQueue(Index: Word; MaximumSize: Word): TVirtqueue;
    { The interrupt (MSI-X entry 0, else INTx), connected. }
    function ConnectInterrupt: TDeviceInterrupt;
    { After an interrupt: the ISR bits (INTx; with MSI-X: queue, as the
      vector says nothing more). }
    function TakeInterruptCause: Byte;
    procedure DriverReady;
    function ConfigGeneration: Byte;
    function Config8(Offset: LongWord): Byte;
    function Config16(Offset: LongWord): Word;
    function Config32(Offset: LongWord): LongWord;
    procedure SetConfig8(Offset: LongWord; Value: Byte);
    { A run of the device configuration read under its generation. }
    function ConfigBytes(Offset, Count: LongWord): TBytes;
    property Bus: TPciFunctionBus read FBus;
    property UsesMsix: Boolean read FUsesMsix;
    property Features: QWord read FFeatures;
  end;

implementation

const
  PciCapabilityVendor = $09;
  VirtqDescriptorBytes = 16;

{ --- The device ---------------------------------------------------------------------- }

constructor TVirtioPciDevice.Create(Bus: TPciFunctionBus);
begin
  inherited Create;
  FBus := Bus;
end;

destructor TVirtioPciDevice.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to High(FQueues) do
    FQueues[Index].Free;
  FInterrupt.Free;
  inherited Destroy;
end;

procedure TVirtioPciDevice.FindStructures;
var
  Offset: LongWord;
  Steps: LongInt;
  Kind: Byte;
  Bar: Byte;
  Structure: ^TVirtioStructure;
begin
  if (FBus.Config16($06) and $0010) = 0 then
    raise EVirtio.Create('the function has no capabilities');
  Offset := FBus.Config8($34) and $FC;
  Steps := 0;
  while (Offset >= $40) and (Offset < $100) and (Steps < 48) do
  begin
    if FBus.Config8(Offset) = PciCapabilityVendor then
    begin
      Kind := FBus.Config8(Offset + 3);
      Bar := FBus.Config8(Offset + 4);
      Structure := nil;
      case Kind of
        VirtioCapabilityCommon: Structure := @FCommon;
        VirtioCapabilityNotify: Structure := @FNotify;
        VirtioCapabilityIsr: Structure := @FIsr;
        VirtioCapabilityDevice: Structure := @FDeviceConfig;
      end;
      { The first of each type whose BAR the function has. }
      if (Structure <> nil) and not Structure^.Present and (Bar < GrantPciBarCount) and FBus.BarIsMemory(Bar) then
      begin
        Structure^.Present := True;
        Structure^.Bar := Bar;
        Structure^.Offset := FBus.Config32(Offset + 8);
        Structure^.Length := FBus.Config32(Offset + 12);
        if Kind = VirtioCapabilityNotify then
          FNotifyMultiplier := FBus.Config32(Offset + 16);
      end;
    end;
    Offset := FBus.Config8(Offset + 1) and $FC;
    Inc(Steps);
  end;
  if not FCommon.Present or not FNotify.Present then
    raise EVirtio.Create('no common or notify structure: not a modern virtio device');
  if FCommon.Offset + 56 > FBus.BarBytes(FCommon.Bar) then
    raise EVirtio.Create('the common structure lies outside its BAR');
end;

procedure TVirtioPciDevice.Open;
var
  Index: LongWord;
begin
  if FBus.EnableDevice(GrantEnableMemory) <> ErrorNone then
    raise EVirtio.Create('the function''s memory decoding could not be turned on');
  FindStructures;
  for Index := 0 to GrantPciBarCount - 1 do
    if FBus.BarIsMappable(Index) and ((FCommon.Bar = Index) or (FNotify.Bar = Index) or
       (FIsr.Present and (FIsr.Bar = Index)) or (FDeviceConfig.Present and (FDeviceConfig.Bar = Index))) then
      FBus.MapBar(Index, False);
  if FBus.SetBusMaster(True) <> ErrorNone then
    raise EVirtio.Create('bus mastering refused (the grant has no DMA)');
end;

function TVirtioPciDevice.Common8(Offset: LongWord): Byte;
begin
  Result := FBus.Read8(FCommon.Bar, FCommon.Offset + Offset);
end;

function TVirtioPciDevice.Common16(Offset: LongWord): Word;
begin
  Result := FBus.Read16(FCommon.Bar, FCommon.Offset + Offset);
end;

function TVirtioPciDevice.Common32(Offset: LongWord): LongWord;
begin
  Result := FBus.ReadLong(FCommon.Bar, FCommon.Offset + Offset);
end;

procedure TVirtioPciDevice.SetCommon8(Offset: LongWord; Value: Byte);
begin
  FBus.Write8(FCommon.Bar, FCommon.Offset + Offset, Value);
end;

procedure TVirtioPciDevice.SetCommon16(Offset: LongWord; Value: Word);
begin
  FBus.Write16(FCommon.Bar, FCommon.Offset + Offset, Value);
end;

procedure TVirtioPciDevice.SetCommon32(Offset: LongWord; Value: LongWord);
begin
  FBus.WriteLong(FCommon.Bar, FCommon.Offset + Offset, Value);
end;

procedure TVirtioPciDevice.Reset;
var
  GiveUpAt: QWord;
begin
  SetCommon8(VirtioCommonStatus, 0);
  GiveUpAt := GetTickCount64 + VirtioResetWaitMilliseconds;
  while Common8(VirtioCommonStatus) <> 0 do
  begin
    if GetTickCount64 > GiveUpAt then
      raise EVirtio.Create('the device did not reset');
    Sleep(1);
  end;
end;

function TVirtioPciDevice.Status: Byte;
begin
  Result := Common8(VirtioCommonStatus);
end;

procedure TVirtioPciDevice.AddStatus(Bits: Byte);
begin
  SetCommon8(VirtioCommonStatus, Common8(VirtioCommonStatus) or Bits);
end;

function TVirtioPciDevice.DeviceFeatures: QWord;
begin
  SetCommon32(VirtioCommonDeviceFeatureSelect, 0);
  Result := Common32(VirtioCommonDeviceFeature);
  SetCommon32(VirtioCommonDeviceFeatureSelect, 1);
  Result := Result or (QWord(Common32(VirtioCommonDeviceFeature)) shl 32);
end;

procedure TVirtioPciDevice.NegotiateFeatures(Wanted: QWord);
var
  Offered: QWord;
begin
  Offered := DeviceFeatures;
  if (Offered and (QWord(1) shl VirtioFeatureVersion1)) = 0 then
    raise EVirtio.Create('a legacy device (no VERSION_1)');
  FFeatures := (Wanted and Offered) or (QWord(1) shl VirtioFeatureVersion1);
  { The device goes through the platform's translation: it must be told
    we know (virtio_features_ok's check for ACCESS_PLATFORM). }
  if (Offered and (QWord(1) shl VirtioFeatureAccessPlatform)) <> 0 then
    FFeatures := FFeatures or (QWord(1) shl VirtioFeatureAccessPlatform);
  FFeatures := FFeatures and not (QWord(1) shl VirtioFeatureRingPacked);
  SetCommon32(VirtioCommonDriverFeatureSelect, 0);
  SetCommon32(VirtioCommonDriverFeature, LongWord(FFeatures));
  SetCommon32(VirtioCommonDriverFeatureSelect, 1);
  SetCommon32(VirtioCommonDriverFeature, LongWord(FFeatures shr 32));
  AddStatus(VirtioStatusFeaturesOk);
  if (Status and VirtioStatusFeaturesOk) = 0 then
    raise EVirtio.Create('the device refused the features');
end;

function TVirtioPciDevice.HasFeature(Bit: LongWord): Boolean;
begin
  Result := (FFeatures and (QWord(1) shl Bit)) <> 0;
end;

function TVirtioPciDevice.QueueCount: Word;
begin
  Result := Common16(VirtioCommonQueueCount);
end;

function TVirtioPciDevice.SetUpQueue(Index: Word; MaximumSize: Word): TVirtqueue;
var
  Size: Word;
  Rings: TPciDmaBuffer;
  RingBytes: QWord;
  UsedOffset: QWord;
  Vector: Word;
  Outcome: LongInt;
begin
  SetCommon16(VirtioCommonQueueSelect, Index);
  Size := Common16(VirtioCommonQueueSize);
  if (Size = 0) or (Size = $FFFF) then
    raise EVirtio.CreateFmt('queue %d is not available', [Index]);
  if Common16(VirtioCommonQueueEnable) <> 0 then
    raise EVirtio.CreateFmt('queue %d is already enabled', [Index]);
  if MaximumSize > VirtioMaximumQueueSize then
    MaximumSize := VirtioMaximumQueueSize;
  while Size > MaximumSize do
    Size := Size shr 1;
  SetCommon16(VirtioCommonQueueSize, Size);
  UsedOffset := (QWord(Size) * VirtqDescriptorBytes + 6 + 2 * QWord(Size) + 4095) and not QWord(4095);
  RingBytes := UsedOffset + ((6 + 8 * QWord(Size) + 4095) and not QWord(4095));
  Outcome := FBus.AllocateDma(RingBytes, 0, Rings);
  if Outcome <> ErrorNone then
    raise EVirtio.CreateFmt('no DMA memory for queue %d (error %d)', [Index, Outcome]);
  if FUsesMsix then
    Vector := 0
  else
    Vector := VirtioNoVector;
  SetCommon16(VirtioCommonQueueVector, Vector);
  if Common16(VirtioCommonQueueVector) <> Vector then
  begin
    FBus.FreeDma(Rings);
    raise EVirtio.CreateFmt('queue %d''s vector was not taken', [Index]);
  end;
  SetCommon32(VirtioCommonQueueDescriptorLow, LongWord(Rings.DeviceAddress));
  SetCommon32(VirtioCommonQueueDescriptorHigh, LongWord(Rings.DeviceAddress shr 32));
  SetCommon32(VirtioCommonQueueAvailableLow, LongWord(Rings.DeviceAddress + QWord(Size) * VirtqDescriptorBytes));
  SetCommon32(VirtioCommonQueueAvailableHigh,
    LongWord((Rings.DeviceAddress + QWord(Size) * VirtqDescriptorBytes) shr 32));
  SetCommon32(VirtioCommonQueueUsedLow, LongWord(Rings.DeviceAddress + UsedOffset));
  SetCommon32(VirtioCommonQueueUsedHigh, LongWord((Rings.DeviceAddress + UsedOffset) shr 32));
  Result := TVirtqueue.Create(Self, Index, Size, Rings,
    FNotify.Offset + LongWord(Common16(VirtioCommonQueueNotifyOffset)) * FNotifyMultiplier);
  Result.FUsed := Rings.Address + UsedOffset;
  SetCommon16(VirtioCommonQueueEnable, 1);
  SetLength(FQueues, Length(FQueues) + 1);
  FQueues[High(FQueues)] := Result;
end;

function TVirtioPciDevice.ConnectInterrupt: TDeviceInterrupt;
var
  Description: TAbiGrantPciDescription;
  Outcome: LongInt;
begin
  if FInterrupt <> nil then
    Exit(FInterrupt);
  FBus.DescribePci(Description);
  FUsesMsix := Description.MessageKind = GrantPciMessageMsix;
  if FUsesMsix then
    Outcome := FBus.ConnectInterrupt(GrantPciMessageResource, FInterrupt)
  else
    Outcome := FBus.ConnectInterrupt(GrantPciLineResource, FInterrupt);
  if Outcome <> ErrorNone then
    raise EVirtio.CreateFmt('the interrupt could not be connected (error %d)', [Outcome]);
  if FUsesMsix then
  begin
    SetCommon16(VirtioCommonConfigVector, 0);
    if Common16(VirtioCommonConfigVector) <> 0 then
      raise EVirtio.Create('the configuration vector was not taken');
  end;
  Result := FInterrupt;
end;

function TVirtioPciDevice.TakeInterruptCause: Byte;
begin
  if FUsesMsix or not FIsr.Present then
    Exit(VirtioIsrQueue);
  Result := FBus.Read8(FIsr.Bar, FIsr.Offset);
end;

procedure TVirtioPciDevice.DriverReady;
begin
  AddStatus(VirtioStatusDriverOk);
end;

function TVirtioPciDevice.ConfigGeneration: Byte;
begin
  Result := Common8(VirtioCommonConfigGeneration);
end;

function TVirtioPciDevice.Config8(Offset: LongWord): Byte;
begin
  if not FDeviceConfig.Present or (Offset >= FDeviceConfig.Length) then
    Exit(0);
  Result := FBus.Read8(FDeviceConfig.Bar, FDeviceConfig.Offset + Offset);
end;

function TVirtioPciDevice.Config16(Offset: LongWord): Word;
begin
  if not FDeviceConfig.Present or (Offset + 2 > FDeviceConfig.Length) then
    Exit(0);
  Result := FBus.Read16(FDeviceConfig.Bar, FDeviceConfig.Offset + Offset);
end;

function TVirtioPciDevice.Config32(Offset: LongWord): LongWord;
begin
  if not FDeviceConfig.Present or (Offset + 4 > FDeviceConfig.Length) then
    Exit(0);
  Result := FBus.ReadLong(FDeviceConfig.Bar, FDeviceConfig.Offset + Offset);
end;

procedure TVirtioPciDevice.SetConfig8(Offset: LongWord; Value: Byte);
begin
  if FDeviceConfig.Present and (Offset < FDeviceConfig.Length) then
    FBus.Write8(FDeviceConfig.Bar, FDeviceConfig.Offset + Offset, Value);
end;

function TVirtioPciDevice.ConfigBytes(Offset, Count: LongWord): TBytes;
var
  Before: Byte;
  Index: LongWord;
  Tries: LongInt;
begin
  Result := nil;
  SetLength(Result, Count);
  Tries := 0;
  repeat
    Before := ConfigGeneration;
    for Index := 1 to Count do
      Result[Index - 1] := Config8(Offset + Index - 1);
    Inc(Tries);
  until (ConfigGeneration = Before) or (Tries > 16);
end;

{ --- A split virtqueue ------------------------------------------------------------------ }

constructor TVirtqueue.Create(Device: TVirtioPciDevice; Index: Word; Size: Word; Rings: TPciDmaBuffer;
  NotifyOffset: LongWord);
var
  Slot: LongInt;
begin
  inherited Create;
  FDevice := Device;
  FIndex := Index;
  FSize := Size;
  FRings := Rings;
  FDescriptors := Rings.Address;
  FAvailable := Rings.Address + QWord(Size) * VirtqDescriptorBytes;
  FNotifyOffset := NotifyOffset;
  SetLength(FNextFree, Size);
  SetLength(FChainLength, Size);
  SetLength(FTokens, Size);
  for Slot := 0 to Size - 1 do
    FNextFree[Slot] := Slot + 1;
  FNextFree[Size - 1] := -1;
  FFreeHead := 0;
  FFreeCount := Size;
end;

destructor TVirtqueue.Destroy;
begin
  if FRings <> nil then
    FDevice.Bus.FreeDma(FRings);
  inherited Destroy;
end;

function TVirtqueue.FreeDescriptors: LongInt;
begin
  Result := FFreeCount;
end;

function TVirtqueue.Add(const Segments: array of TVirtqSegment; Token: PtrUInt): Boolean;
var
  Head: LongInt;
  Current: LongInt;
  Next: LongInt;
  Item: LongInt;
  Descriptor: PByte;
  Flags: Word;
  Slot: Word;
begin
  Result := False;
  if (Length(Segments) = 0) or (Length(Segments) > FFreeCount) then
    Exit;
  Head := FFreeHead;
  Current := Head;
  for Item := 0 to High(Segments) do
  begin
    Descriptor := FDescriptors + Current * VirtqDescriptorBytes;
    Next := FNextFree[Current];
    Flags := 0;
    if Segments[Item].Writable then
      Flags := Flags or VirtqDescriptorWrite;
    if Item < High(Segments) then
      Flags := Flags or VirtqDescriptorNext;
    PQWord(Descriptor)^ := Segments[Item].DeviceAddress;
    PLongWord(Descriptor + 8)^ := Segments[Item].Length;
    PWord(Descriptor + 12)^ := Flags;
    if Item < High(Segments) then
      PWord(Descriptor + 14)^ := Word(Next)
    else
      PWord(Descriptor + 14)^ := 0;
    if Item < High(Segments) then
      Current := Next;
  end;
  FFreeHead := FNextFree[Current];
  Dec(FFreeCount, Length(Segments));
  FChainLength[Head] := Length(Segments);
  FTokens[Head] := Token;
  Slot := FAvailableIndex mod FSize;
  PWord(FAvailable + 4 + 2 * Slot)^ := Word(Head);
  { The descriptors and the ring entry before the index the device
    reads (virtio_wmb). }
  ReadWriteBarrier;
  Inc(FAvailableIndex);
  PWord(FAvailable + 2)^ := FAvailableIndex;
  Result := True;
end;

procedure TVirtqueue.Kick;
begin
  ReadWriteBarrier;
  FDevice.Bus.Write16(FDevice.FNotify.Bar, FNotifyOffset, FIndex);
end;

function TVirtqueue.TakeUsed(out Token: PtrUInt; out Written: LongWord): Boolean;
var
  UsedIndex: Word;
  Slot: Word;
  Head: LongInt;
  Current: LongInt;
  Count: LongInt;
  Step: LongInt;
begin
  Token := 0;
  Written := 0;
  UsedIndex := PWord(FUsed + 2)^;
  if UsedIndex = FLastUsed then
    Exit(False);
  { The entry after the index (virtio_rmb). }
  ReadWriteBarrier;
  Slot := FLastUsed mod FSize;
  Head := LongInt(PLongWord(FUsed + 4 + 8 * Slot)^);
  Written := PLongWord(FUsed + 8 + 8 * Slot)^;
  Inc(FLastUsed);
  if (Head < 0) or (Head >= FSize) or (FChainLength[Head] = 0) then
    raise EVirtio.CreateFmt('queue %d: the device used descriptor %d, which it was not given', [FIndex, Head]);
  Token := FTokens[Head];
  Count := FChainLength[Head];
  FChainLength[Head] := 0;
  { The chain back on the free list. }
  Current := Head;
  for Step := 2 to Count do
    Current := PWord(FDescriptors + Current * VirtqDescriptorBytes + 14)^;
  FNextFree[Current] := FFreeHead;
  FFreeHead := Head;
  Inc(FFreeCount, Count);
  Result := True;
end;

end.
