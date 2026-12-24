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
  A Memory Stick PRO as a disk (Linux's mspro_block.c: probe, init_disk,
  the request queue, remove) and the slot's check that finds it
  (memstick.c's memstick_check with the drivers' match tables):

  - the check (host's lock held): the card identified; a PRO or PRO Duo
    (type 01h, category 00h, class 00h) brought up
    (Drivers.Memstick.ProBlock) and made a disk of its page size (the
    unit size) and capacity, write protected by the card's switch; the
    known card kept if it is the same and active. Legacy sticks
    (ms_block) and others are named, not taken; a card that did not
    come up has the slot powered off (Linux keeps the power and the
    driverless card until the next check).
  - reads and writes: at most 256 pages a transfer (the parameter
    register counts pages in 16 bits), with the host's lock; a card
    gone fails what comes after.
}
unit Drivers.Memstick.Disk;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Manager,
  Io.BlockDevice,
  Drivers.Memstick.Host,
  Drivers.Memstick.Protocol,
  Drivers.Memstick.Core,
  Drivers.Memstick.ProBlock;

type
  PMemstickDisk = ^TMemstickDisk;
  TMemstickDisk = record
    Host: PMemstickHost;
    Card: TMsproCard;
    Device: PDeviceObject;
    BlockDevice: PBlockDevice;
    IsGone: Boolean;
    { mspro_block's active: requests go and the check keeps it. }
    Active: Boolean;
  end;

  TMemstickCheckOutcome = record
    { The known disk's card is gone (the caller retires it). }
    KnownGone: Boolean;
    { A new disk (registered, not announced). }
    NewDisk: PMemstickDisk;
    { A card was found (Id) but no disk made of it: Failure says why. }
    CardFound: Boolean;
    Id: TMemstickId;
    Failure: PChar;
  end;

{ memstick_check for Host with Known (nil none); the host's lock is
  taken here. }
procedure CheckMemstickSlot(Host: PMemstickHost; Known: PMemstickDisk; out Outcome: TMemstickCheckOutcome);
{ The card went: requests fail from now. }
procedure MemstickDiskIsGone(Disk: PMemstickDisk);
{ Its device given back and the record freed. }
procedure FreeMemstickDisk(Disk: PMemstickDisk);
{ "Memory Stick PRO", "Memory Stick (legacy)" or "Memory Stick". }
function MemstickKindText(constref Id: TMemstickId): PChar;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Mutex,
  Io.TextBuffers,
  Objects.Manager;

const
  MostPagesPerTransfer = 256;

var
  BlockDriver: PDriverObject;

function MoveSectors(Disk: PMemstickDisk; IsWrite: Boolean; Offset, Length: QWord; Buffer: PByte): Boolean;
var
  PageSize: LongWord;
  FirstPage: QWord;
  PageCount: QWord;
  Done: QWord;
  Piece: LongWord;
  Command: Byte;
begin
  Result := False;
  PageSize := Disk^.Card.PageSize;
  FirstPage := Offset div PageSize;
  PageCount := Length div PageSize;
  if IsWrite then
    Command := MsproCommandWriteData
  else
    Command := MsproCommandReadData;
  Done := 0;
  while Done < PageCount do
  begin
    Piece := MostPagesPerTransfer;
    if PageCount - Done < Piece then
      Piece := LongWord(PageCount - Done);
    if FirstPage + Done > High(LongWord) then
      Exit;
    if MsproTransferPages(@Disk^.Card, not IsWrite, Command, LongWord(FirstPage + Done), Word(Piece),
      Buffer + Done * PageSize) <> MemstickErrorNone then
      Exit;
    Done := Done + Piece;
  end;
  Result := True;
end;

function TransferMemstickSectors(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Disk: PMemstickDisk;
  PageSize: LongWord;
begin
  Disk := PMemstickDisk(Device^.Extension);
  if Disk = nil then
    Exit(ErrorIo);
  AcquireMutex(Disk^.Host^.Lock);
  PageSize := Disk^.Card.PageSize;
  Result := ErrorNone;
  if Disk^.IsGone or not Disk^.Active then
    Result := ErrorIo
  else if Request.Operation = IoFunctionFlush then
    Result := ErrorNone
  else if (Request.Operation = IoFunctionWrite) and Disk^.Card.ReadOnly then
    Result := ErrorReadOnly
  else if (Request.Length = 0) or (Request.Length mod PageSize <> 0) or (Request.Offset mod PageSize <> 0) or
          ((Request.Offset + Request.Length) div 512 > Disk^.Card.CapacitySectors) then
    Result := ErrorInvalidArgument
  else if MoveSectors(Disk, Request.Operation = IoFunctionWrite, Request.Offset, Request.Length,
    PByte(Request.Buffer)) then
    Request.Information := Int64(Request.Length)
  else
    Result := ErrorIo;
  ReleaseMutex(Disk^.Host^.Lock);
end;

procedure CreateBlockDriver;
var
  Dispatch: TDispatchTable;
begin
  if BlockDriver <> nil then
    Exit;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionRead] := @TransferMemstickSectors;
  Dispatch[IoFunctionWrite] := @TransferMemstickSectors;
  Dispatch[IoFunctionFlush] := @TransferMemstickSectors;
  BlockDriver := CreateDriver('mspblk', Dispatch);
end;

{ The card's identity for its parked disk: its serial number and system
  information folded, never 0. }
function CardIdentity(constref Card: TMsproCard): QWord;
var
  Index: Integer;
begin
  Result := QWord(Card.SystemInfo.SerialNumber) shl 32;
  for Index := 0 to MsproSystemInfoBytes - 1 do
    Result := Result xor (QWord(Card.SystemInfoBytes[Index]) shl ((Index mod 4) * 8));
  if Result = 0 then
    Result := 1;
end;

{ mspro_block_init_disk's disk. }
function CreateDisk(Host: PMemstickHost; constref Card: TMsproCard): PMemstickDisk;
var
  Disk: PMemstickDisk;
  Name: array[0..BlockDeviceNameLength - 1] of Char;
begin
  Result := nil;
  Disk := PMemstickDisk(AllocateZeroedKernelMemory(SizeOf(TMemstickDisk)));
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
  Disk^.Device^.SizeInBytes := Card.CapacitySectors * 512;
  GenerateDiskNameForMedium(@Name[0], CardIdentity(Card));
  Disk^.BlockDevice := CreateBlockDevice(@Name[0]);
  if Disk^.BlockDevice = nil then
  begin
    FreeMemstickDisk(Disk);
    Exit;
  end;
  Disk^.BlockDevice^.MediumIdentity := CardIdentity(Card);
  CopyText(@Disk^.BlockDevice^.Model[0], 'Memory Stick PRO', BlockDeviceModelLength);
  if (Card.ModelName[0] <> #0) and
     (TextLength(@Disk^.BlockDevice^.Model[0]) + 2 < BlockDeviceModelLength) then
  begin
    AppendText(@Disk^.BlockDevice^.Model[0], BlockDeviceModelLength, ' ');
    AppendText(@Disk^.BlockDevice^.Model[0], BlockDeviceModelLength, @Disk^.Card.ModelName[0]);
  end;
  Disk^.BlockDevice^.BlockSize := Card.PageSize;
  Disk^.BlockDevice^.BlockCount := Card.CapacitySectors * 512 div Card.PageSize;
  Disk^.BlockDevice^.WriteProtected := Card.ReadOnly;
  Disk^.BlockDevice^.IsRemovable := True;
  Disk^.BlockDevice^.StorageDevice := Disk^.Device;
  Disk^.Active := True;
  RegisterBlockDevice(Disk^.BlockDevice);
  WriteBlockDeviceDescription(Disk^.BlockDevice);
  Result := Disk;
end;

{ mspro_block_probe. }
function ProbeProCard(Host: PMemstickHost; constref Found: TMemstickCard; var Outcome: TMemstickCheckOutcome): Boolean;
var
  Card: PMsproCard;
  Failure: PChar;
begin
  Result := False;
  Card := PMsproCard(AllocateZeroedKernelMemory(SizeOf(TMsproCard)));
  if Card = nil then
  begin
    Outcome.Failure := 'no memory';
    Exit;
  end;
  Card^.Card := Found;
  if MsproInitializeCard(Card, Failure) <> MemstickErrorNone then
    Outcome.Failure := Failure
  else if MsproPrepareDisk(Card) <> MemstickErrorNone then
    Outcome.Failure := 'no system or device information'
  else
  begin
    Outcome.NewDisk := CreateDisk(Host, Card^);
    if Outcome.NewDisk = nil then
      Outcome.Failure := 'no memory for the disk';
    Result := Outcome.NewDisk <> nil;
  end;
  FreeKernelMemory(Card);
end;

procedure CheckMemstickSlot(Host: PMemstickHost; Known: PMemstickDisk; out Outcome: TMemstickCheckOutcome);
var
  Found: TMemstickCard;
  KnownCard: PMemstickCard;
  Check: TMemstickCheckResult;
begin
  ZeroMemory(@Outcome, SizeOf(Outcome));
  AcquireMutex(Host^.Lock);
  KnownCard := nil;
  if (Known <> nil) and not Known^.IsGone then
    KnownCard := @Known^.Card.Card;
  Check := MemstickCheck(Host, KnownCard, (Known <> nil) and Known^.Active, Found);
  if Check = MemstickCheckSameCard then
  begin
    ReleaseMutex(Host^.Lock);
    Exit;
  end;
  Outcome.KnownGone := KnownCard <> nil;
  if Outcome.KnownGone then
    Known^.IsGone := True;
  if Check = MemstickCheckNewCard then
  begin
    Outcome.CardFound := True;
    Outcome.Id := Found.Id;
    Host^.CardType := Found.Id.CardType;
    case MemstickCardKind(Found.Id) of
      MemstickCardPro:
        ProbeProCard(Host, Found, Outcome);
      MemstickCardLegacy:
        Outcome.Failure := 'a legacy Memory Stick (ms_block), which is not read here';
    else
      Outcome.Failure := 'no driver for its type, category and class';
    end;
    if Outcome.NewDisk = nil then
      MemstickPowerOffSlot(Host);
  end
  else if Check = MemstickCheckPowerFailed then
    Outcome.Failure := 'the slot did not power on';
  ReleaseMutex(Host^.Lock);
end;

procedure MemstickDiskIsGone(Disk: PMemstickDisk);
begin
  if Disk = nil then
    Exit;
  AcquireMutex(Disk^.Host^.Lock);
  Disk^.IsGone := True;
  Disk^.Active := False;
  ReleaseMutex(Disk^.Host^.Lock);
end;

procedure FreeMemstickDisk(Disk: PMemstickDisk);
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

function MemstickKindText(constref Id: TMemstickId): PChar;
begin
  case MemstickCardKind(Id) of
    MemstickCardPro: Result := 'Memory Stick PRO';
    MemstickCardLegacy: Result := 'Memory Stick (legacy)';
  else
    Result := 'Memory Stick';
  end;
end;

end.
