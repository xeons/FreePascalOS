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
    known card kept if it is the same and active. A legacy stick or a
    Duo (ms_block's table) is brought up by Drivers.Memstick.LegacyBlock
    (msb_init_card, then msb_init_disk's capacity: pages in a block
    times logical blocks); others are named, not taken; a card that
    did not come up has the slot powered off (Linux keeps the power
    and the driverless card until the next check).
  - reads and writes: PRO at most 256 pages a transfer (the parameter
    register counts pages in 16 bits), legacy through ms_block's write
    cache, with the host's lock; a card gone fails what comes after.
    The legacy cache is written back when its time is due (checked
    before each request and by the slot's watcher, MemstickDiskService),
    when the check keeps the stick (msb_start), on a flush request
    (Linux declares no write cache, so it never gets one) and when the
    driver stops with the stick in (MemstickDiskWriteBack; Linux's
    msb_stop only stops the timer, and what was cached is lost).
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
  Drivers.Memstick.ProBlock,
  Drivers.Memstick.LegacyState;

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
    { A legacy stick (ms_block): its driver state; Card unused. }
    Legacy: PMsbCard;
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
{ The flush timer's work for a legacy stick's cache (the watcher's). }
procedure MemstickDiskService(Disk: PMemstickDisk);
{ A legacy stick's cache written back now (the driver stops). }
procedure MemstickDiskWriteBack(Disk: PMemstickDisk);
{ Its size in 512-byte sectors and whether it is write protected. }
function MemstickDiskSectors(Disk: PMemstickDisk): QWord;
function MemstickDiskReadOnly(Disk: PMemstickDisk): Boolean;
{ "Memory Stick PRO", "Memory Stick (legacy)" or "Memory Stick". }
function MemstickKindText(constref Id: TMemstickId): PChar;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.Random,
  Io.TextBuffers,
  Objects.Manager,
  Debug.Output,
  Drivers.Memstick.LegacyFormat,
  Drivers.Memstick.LegacyBlock;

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

function LegacyResult(Error: Integer): LongInt;
begin
  case Error of
    MemstickErrorNone: Result := ErrorNone;
    MsbErrorReadOnly: Result := ErrorReadOnly;
  else
    Result := ErrorIo;
  end;
end;

function TransferLegacySectors(Disk: PMemstickDisk; var Request: TIoRequest): LongInt;
var
  Msb: PMsbCard;
  PageSize: LongWord;
begin
  Msb := Disk^.Legacy;
  PageSize := LongWord(Msb^.PageSize);
  if Request.Operation = IoFunctionFlush then
    Exit(LegacyResult(MsbFlushIfDue(Msb, True)));
  { msb_io_work: a due flush before the request. }
  MsbFlushIfDue(Msb, False);
  if (Request.Operation = IoFunctionWrite) and Msb^.ReadOnly then
    Exit(ErrorReadOnly);
  if (Request.Length = 0) or (Request.Length mod PageSize <> 0) or (Request.Offset mod PageSize <> 0) or
     ((Request.Offset + Request.Length) div 512 > MsbCapacitySectors(Msb)) then
    Exit(ErrorInvalidArgument);
  Result := LegacyResult(MsbTransfer(Msb, Request.Operation = IoFunctionWrite, Request.Offset, Request.Length,
    PByte(Request.Buffer)));
  if Result = ErrorNone then
    Request.Information := Int64(Request.Length);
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
  if Disk^.Legacy <> nil then
  begin
    if Disk^.IsGone or not Disk^.Active then
      Result := ErrorIo
    else
      Result := TransferLegacySectors(Disk, Request);
    ReleaseMutex(Disk^.Host^.Lock);
    Exit;
  end;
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

{ A legacy stick's identity: its boot page folded, never 0. }
function LegacyIdentity(Msb: PMsbCard): QWord;
var
  Index: Integer;
begin
  Result := QWord(Msb^.BlockCount) shl 48;
  for Index := 0 to MsBootPageBytes - 1 do
    Result := (Result xor Msb^.BootPageBytes[0][Index]) * QWord(1099511628211);
  if Result = 0 then
    Result := 1;
end;

{ mspro_block_init_disk's disk, or msb_init_disk's (Legacy set). }
function CreateDisk(Host: PMemstickHost; constref Card: TMsproCard; Legacy: PMsbCard): PMemstickDisk;
var
  Disk: PMemstickDisk;
  Name: array[0..BlockDeviceNameLength - 1] of Char;
  Identity: QWord;
  PageSize: LongWord;
begin
  Result := nil;
  Disk := PMemstickDisk(AllocateZeroedKernelMemory(SizeOf(TMemstickDisk)));
  if Disk = nil then
    Exit;
  Disk^.Host := Host;
  Disk^.Card := Card;
  Disk^.Legacy := Legacy;
  CreateBlockDriver;
  Disk^.Device := CreateDevice(BlockDriver, nil, DeviceKindBlock, 0, 0);
  if Disk^.Device = nil then
  begin
    FreeKernelMemory(Disk);
    Exit;
  end;
  Disk^.Device^.Extension := Disk;
  Disk^.Device^.SizeInBytes := MemstickDiskSectors(Disk) * 512;
  if Legacy <> nil then
  begin
    Identity := LegacyIdentity(Legacy);
    PageSize := LongWord(Legacy^.PageSize);
  end
  else
  begin
    Identity := CardIdentity(Card);
    PageSize := Card.PageSize;
  end;
  GenerateDiskNameForMedium(@Name[0], Identity);
  Disk^.BlockDevice := CreateBlockDevice(@Name[0]);
  if Disk^.BlockDevice = nil then
  begin
    FreeMemstickDisk(Disk);
    Exit;
  end;
  Disk^.BlockDevice^.MediumIdentity := Identity;
  if Legacy <> nil then
    CopyText(@Disk^.BlockDevice^.Model[0], 'Memory Stick', BlockDeviceModelLength)
  else
    CopyText(@Disk^.BlockDevice^.Model[0], 'Memory Stick PRO', BlockDeviceModelLength);
  if (Legacy = nil) and (Card.ModelName[0] <> #0) and
     (TextLength(@Disk^.BlockDevice^.Model[0]) + 2 < BlockDeviceModelLength) then
  begin
    AppendText(@Disk^.BlockDevice^.Model[0], BlockDeviceModelLength, ' ');
    AppendText(@Disk^.BlockDevice^.Model[0], BlockDeviceModelLength, @Disk^.Card.ModelName[0]);
  end;
  Disk^.BlockDevice^.BlockSize := PageSize;
  Disk^.BlockDevice^.BlockCount := MemstickDiskSectors(Disk) * 512 div PageSize;
  Disk^.BlockDevice^.WriteProtected := MemstickDiskReadOnly(Disk);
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
    Outcome.NewDisk := CreateDisk(Host, Card^, nil);
    if Outcome.NewDisk = nil then
      Outcome.Failure := 'no memory for the disk';
    Result := Outcome.NewDisk <> nil;
  end;
  FreeKernelMemory(Card);
end;

function LegacyClock: QWord;
begin
  Result := ClockNanoseconds div 1000000;
end;

function LegacyRandom: Word;
begin
  Result := 0;
  FillRandom(@Result, SizeOf(Result));
end;

{ ms_block's pr_err and pr_notice. }
procedure LegacyNotice(Context: Pointer; Text: PChar; Number, Other: LongInt);
begin
  DebugBeginMessage;
  DebugWriteTag('ms_block');
  DebugWrite(Text);
  DebugWrite(' (');
  DebugWriteSignedDecimal(Number);
  DebugWrite(', ');
  DebugWriteSignedDecimal(Other);
  DebugWriteLine(')');
  DebugEndMessage;
end;

{ msb_probe: msb_init_card, then the disk. }
function ProbeLegacyCard(Host: PMemstickHost; constref Found: TMemstickCard; var Outcome: TMemstickCheckOutcome): Boolean;
var
  Msb: PMsbCard;
  Unused: TMsproCard;
begin
  Result := False;
  Msb := PMsbCard(AllocateZeroedKernelMemory(SizeOf(TMsbCard)));
  if Msb = nil then
  begin
    Outcome.Failure := 'no memory';
    Exit;
  end;
  Msb^.Card := Found;
  Msb^.Clock := @LegacyClock;
  Msb^.Random := @LegacyRandom;
  Msb^.Notice := @LegacyNotice;
  MsbInvalidateWindow(Msb);
  if MsbInitializeCard(Msb) <> MemstickErrorNone then
    Outcome.Failure := 'the legacy stick did not come up (ms_block)'
  else
  begin
    ZeroMemory(@Unused, SizeOf(Unused));
    Outcome.NewDisk := CreateDisk(Host, Unused, Msb);
    if Outcome.NewDisk = nil then
      Outcome.Failure := 'no memory for the disk';
    Result := Outcome.NewDisk <> nil;
  end;
  if not Result then
    FreeKernelMemory(Msb);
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
    if Known^.Legacy <> nil then
      KnownCard := @Known^.Legacy^.Card
    else
      KnownCard := @Known^.Card.Card;
  Check := MemstickCheck(Host, KnownCard, (Known <> nil) and Known^.Active, Found);
  if Check = MemstickCheckSameCard then
  begin
    { card->start: ms_block's msb_start. }
    if Known^.Legacy <> nil then
      MsbStart(Known^.Legacy);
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
        ProbeLegacyCard(Host, Found, Outcome);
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
  if Disk^.Legacy <> nil then
    FreeKernelMemory(Disk^.Legacy);
  FreeKernelMemory(Disk);
end;

procedure MemstickDiskService(Disk: PMemstickDisk);
begin
  if (Disk = nil) or (Disk^.Legacy = nil) then
    Exit;
  AcquireMutex(Disk^.Host^.Lock);
  if Disk^.Active and not Disk^.IsGone then
    MsbFlushIfDue(Disk^.Legacy, False);
  ReleaseMutex(Disk^.Host^.Lock);
end;

procedure MemstickDiskWriteBack(Disk: PMemstickDisk);
begin
  if (Disk = nil) or (Disk^.Legacy = nil) then
    Exit;
  AcquireMutex(Disk^.Host^.Lock);
  if Disk^.Active and not Disk^.IsGone then
    MsbFlushIfDue(Disk^.Legacy, True);
  ReleaseMutex(Disk^.Host^.Lock);
end;

function MemstickDiskSectors(Disk: PMemstickDisk): QWord;
begin
  if Disk^.Legacy <> nil then
    Result := MsbCapacitySectors(Disk^.Legacy)
  else
    Result := Disk^.Card.CapacitySectors;
end;

function MemstickDiskReadOnly(Disk: PMemstickDisk): Boolean;
begin
  if Disk^.Legacy <> nil then
    Result := Disk^.Legacy^.ReadOnly
  else
    Result := Disk^.Card.ReadOnly;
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
