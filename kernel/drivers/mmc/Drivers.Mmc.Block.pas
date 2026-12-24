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
  The mmc block driver (Linux's drivers/mmc/core/block.c) and the card
  in the mmc classes (bus.c's mmc_add_card, Io.MemoryCards): an SD
  card brought up on an mmc host (Drivers.Mmc.SdCard) becomes a whole
  disk of 512-byte blocks. Reads and writes are CMD17/CMD18 and
  CMD24/CMD25 (several blocks end with an automatic CMD12), at most
  the host's largest request at a time; a failed piece is tried once
  more. A request runs with the host claimed (ClaimMmcHost); a card
  taken away (MmcDiskIsGone) fails what comes after.
}
unit Drivers.Mmc.Block;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Manager,
  Io.BlockDevice,
  Io.MemoryCards,
  Drivers.Mmc.Host,
  Drivers.Mmc.SdCard;

type
  PMmcDisk = ^TMmcDisk;
  TMmcDisk = record
    Host: PMmcHost;
    Card: TMmcCard;
    Device: PDeviceObject;
    BlockDevice: PBlockDevice;
    IsGone: Boolean;
  end;

{ The card's disk (registered, not announced) and the card in the mmc
  classes under CardHost. Host claimed by the caller; nil if it could
  not be made. }
function MmcCreateDisk(Host: PMmcHost; constref Card: TMmcCard; CardHost: PCardHost): PMmcDisk;
{ The card went: requests fail from now (host claimed by the caller). }
procedure MmcDiskIsGone(Disk: PMmcDisk);
{ Its device given back and the record freed (the block device stays
  the block class's, parked). }
procedure MmcFreeDisk(Disk: PMmcDisk);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Objects.Manager,
  Drivers.Mmc.Commands;

var
  BlockDriver: PDriverObject;

function MoveBlocks(Disk: PMmcDisk; IsWrite: Boolean; FirstBlock: QWord; BlockCount: LongWord;
  Buffer: PByte): Boolean;
var
  Done: LongWord;
  Piece: LongWord;
  MostBlocks: LongWord;
  Address: QWord;
  Opcode: Byte;
  Attempt: Integer;
  Moved: Boolean;
begin
  Result := False;
  MostBlocks := Disk^.Host^.MaximumRequestBytes div SdBlockSize;
  if MostBlocks = 0 then
    Exit;
  Done := 0;
  while Done < BlockCount do
  begin
    Piece := BlockCount - Done;
    if Piece > MostBlocks then
      Piece := MostBlocks;
    Address := FirstBlock + Done;
    if not Disk^.Card.HighCapacity then
      Address := Address * SdBlockSize;
    if Address > High(LongWord) then
      Exit;
    if IsWrite then
    begin
      Opcode := MmcWriteBlock;
      if Piece > 1 then
        Opcode := MmcWriteMultipleBlocks;
    end
    else
    begin
      Opcode := MmcReadSingleBlock;
      if Piece > 1 then
        Opcode := MmcReadMultipleBlocks;
    end;
    Moved := False;
    for Attempt := 1 to 2 do
      if not Moved then
        Moved := MmcWaitForData(Disk^.Host, Opcode, LongWord(Address), not IsWrite, Piece, SdBlockSize,
          Buffer + QWord(Done) * SdBlockSize);
    if not Moved then
      Exit;
    Done := Done + Piece;
  end;
  Result := True;
end;

function TransferMmcBlocks(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Disk: PMmcDisk;
  FirstBlock: QWord;
  BlockCount: QWord;
begin
  Disk := PMmcDisk(Device^.Extension);
  if Disk = nil then
    Exit(ErrorIo);
  ClaimMmcHost(Disk^.Host);
  Result := ErrorNone;
  if Disk^.IsGone then
    Result := ErrorIo
  else if Request.Operation = IoFunctionFlush then
    Result := ErrorNone
  else if (Request.Length = 0) or (Request.Length mod SdBlockSize <> 0) or
          (Request.Offset mod SdBlockSize <> 0) or
          ((Request.Offset + Request.Length) div SdBlockSize > Disk^.Card.BlockCount) then
    Result := ErrorInvalidArgument
  else
  begin
    FirstBlock := Request.Offset div SdBlockSize;
    BlockCount := Request.Length div SdBlockSize;
    if MoveBlocks(Disk, Request.Operation = IoFunctionWrite, FirstBlock, LongWord(BlockCount),
      PByte(Request.Buffer)) then
      Request.Information := Int64(Request.Length)
    else
      Result := ErrorIo;
  end;
  ReleaseMmcHost(Disk^.Host);
end;

procedure CreateBlockDriver;
var
  Dispatch: TDispatchTable;
begin
  if BlockDriver <> nil then
    Exit;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionRead] := @TransferMmcBlocks;
  Dispatch[IoFunctionWrite] := @TransferMmcBlocks;
  Dispatch[IoFunctionFlush] := @TransferMmcBlocks;
  BlockDriver := CreateDriver('mmcblk', Dispatch);
end;

{ The card's identity for its parked disk: its CID folded (manufacturer,
  product, serial number, date), never 0. }
function CardIdentity(constref Card: TMmcCard): QWord;
begin
  Result := (QWord(Card.Cid[0] xor Card.Cid[2]) shl 32) or (Card.Cid[1] xor Card.Cid[3]);
  if Result = 0 then
    Result := 1;
end;

{ mmc_ios_show's name of a UHS-I timing (nil for the others). }
function UhsTimingName(Timing: TMmcTiming): PChar;
begin
  case Timing of
    MmcTimingUhsSdr12: Result := 'sd uhs SDR12';
    MmcTimingUhsSdr25: Result := 'sd uhs SDR25';
    MmcTimingUhsSdr50: Result := 'sd uhs SDR50';
    MmcTimingUhsSdr104: Result := 'sd uhs SDR104';
    MmcTimingUhsDdr50: Result := 'sd uhs DDR50';
  else
    Result := nil;
  end;
end;

{ The card in the mmc classes: the bus as it was set, then the card. }
procedure AddCard(Host: PMmcHost; constref Card: TMmcCard; CardHost: PCardHost);
var
  Info: TMemoryCardInfo;
  Width: LongWord;
begin
  ZeroMemory(@Info, SizeOf(Info));
  Info.Rca := Card.Rca;
  CopyMemory(@Info.Cid[0], @Card.Cid[0], SizeOf(Info.Cid));
  CopyMemory(@Info.Csd[0], @Card.Csd[0], SizeOf(Info.Csd));
  CopyMemory(@Info.Scr[0], @Card.Scr[0], SizeOf(Info.Scr));
  Info.BlockCount := Card.BlockCount;
  Info.HighCapacity := Card.HighCapacity;
  Info.FourBitBus := Card.FourBitBus;
  Info.HighSpeed := Card.HighSpeed;
  Info.IsMmc := Card.IsMmc;
  Info.ExtendedCsdRevision := Card.ExtendedCsdRevision;
  case Host^.Ios.BusWidth of
    MmcBusWidth8: Width := 8;
    MmcBusWidth4: Width := 4;
  else
    Width := 1;
  end;
  SetCardHostBus(CardHost, Host^.Ios.ClockHertz, Width, Card.HighSpeed, Card.IsMmc);
  SetCardHostSignalling(CardHost, UhsTimingName(Host^.Ios.Timing), Host^.Signal180);
  RegisterMemoryCard(CardHost, Info);
end;

function MmcCreateDisk(Host: PMmcHost; constref Card: TMmcCard; CardHost: PCardHost): PMmcDisk;
var
  Disk: PMmcDisk;
  Name: array[0..BlockDeviceNameLength - 1] of Char;
begin
  Result := nil;
  Disk := PMmcDisk(AllocateZeroedKernelMemory(SizeOf(TMmcDisk)));
  if Disk = nil then
    Exit;
  Disk^.Host := Host;
  Disk^.Card := Card;
  CreateBlockDriver;
  Disk^.Device := CreateDevice(BlockDriver, nil, DeviceKindBlock, 0, 0);
  if Disk^.Device = nil then
  begin
    FreeKernelMemory(Disk);
    Exit;
  end;
  Disk^.Device^.Extension := Disk;
  Disk^.Device^.SizeInBytes := Card.BlockCount * SdBlockSize;
  GenerateDiskNameForMedium(@Name[0], CardIdentity(Card));
  Disk^.BlockDevice := CreateBlockDevice(@Name[0]);
  if Disk^.BlockDevice = nil then
  begin
    MmcFreeDisk(Disk);
    Exit;
  end;
  Disk^.BlockDevice^.MediumIdentity := CardIdentity(Card);
  { The model: "SD card <product name>" ("eMMC <product name>", "MMC
    ..." for a removable one). }
  if not Card.IsMmc then
    CopyText(@Disk^.BlockDevice^.Model[0], 'SD card ', BlockDeviceModelLength)
  else if (Host^.Capabilities and MmcCapNonRemovable) <> 0 then
    CopyText(@Disk^.BlockDevice^.Model[0], 'eMMC ', BlockDeviceModelLength)
  else
    CopyText(@Disk^.BlockDevice^.Model[0], 'MMC ', BlockDeviceModelLength);
  if TextLength(@Disk^.BlockDevice^.Model[0]) + 7 < BlockDeviceModelLength then
    CopyText(@Disk^.BlockDevice^.Model[0] + TextLength(@Disk^.BlockDevice^.Model[0]), @Disk^.Card.ProductName[0],
      BlockDeviceModelLength - TextLength(@Disk^.BlockDevice^.Model[0]));
  Disk^.BlockDevice^.BlockSize := SdBlockSize;
  Disk^.BlockDevice^.BlockCount := Card.BlockCount;
  Disk^.BlockDevice^.WriteProtected := MmcCardIsReadOnly(Host);
  Disk^.BlockDevice^.IsRemovable := (Host^.Capabilities and MmcCapNonRemovable) = 0;
  Disk^.BlockDevice^.StorageDevice := Disk^.Device;
  RegisterBlockDevice(Disk^.BlockDevice);
  WriteBlockDeviceDescription(Disk^.BlockDevice);
  AddCard(Host, Card, CardHost);
  Result := Disk;
end;

procedure MmcDiskIsGone(Disk: PMmcDisk);
begin
  if Disk <> nil then
    Disk^.IsGone := True;
end;

procedure MmcFreeDisk(Disk: PMmcDisk);
begin
  if Disk = nil then
    Exit;
  if Disk^.Device <> nil then
  begin
    Disk^.Device^.Extension := nil;
    DereferenceObject(Disk^.Device);
  end;
  FreeKernelMemory(Disk);
end;

end.
