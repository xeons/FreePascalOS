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
  The Memory Stick slot of Realtek's USB card readers: when the core's
  check runs (Linux's memstick_detect_change from rtsx_usb_ms) and what
  becomes of the stick.

  The check runs at the probe when the card status shows a stick
  (memstick_add_host's detect), when the status's MS bit changes (Linux
  learns of an insertion through runtime resume, which our USB stack
  does not do) and when the powered slot's CARD_INT_PEND has its MS bit
  (rtsx_usb_ms_poll_card). A Memory Stick PRO, or a legacy one
  (ms_block), becomes a disk (Drivers.Memstick.Disk) and arrives; one
  taken out has its disk go. Each watcher round runs the legacy write
  cache's flush when it is due (ms_block's cache_flush_timer).
  After waking the stick is brought up afresh (its interface mode is
  lost with the chip's reset; Linux keeps the old card unless built
  with CONFIG_MEMSTICK_UNSAFE_RESUME).
}
unit Drivers.RtsxUsb.MsSlot;

{$mode objfpc}

interface

uses
  Drivers.Memstick.Disk,
  Drivers.RtsxUsb.Chip,
  Drivers.RtsxUsb.MsHost;

const
  RetiredStickCapacity = 4;

type
  PRtsxMsSlot = ^TRtsxMsSlot;
  TRtsxMsSlot = record
    Chip: PRtsxUsbChip;
    Ms: PRtsxMsHost;
    Disk: PMemstickDisk;
    Retired: array[0..RetiredStickCapacity - 1] of PMemstickDisk;
    WasPresent: Boolean;
  end;

{ The probe's look (the card status read). }
procedure StartMsSlot(Slot: PRtsxMsSlot; Announce: Boolean);
{ The watcher's look, after the card status was read this round. }
procedure WatchMsSlot(Slot: PRtsxMsSlot);
{ After waking: the stick's disk goes, the slot is checked again. }
procedure RestartMsSlot(Slot: PRtsxMsSlot);
{ The driver stops: a legacy stick's cache written back, the disk
  fails from now, the slot powered off. }
procedure StopMsSlot(Slot: PRtsxMsSlot);
{ The disks freed (FreeRtsxUsb), or handed to the kernel (Unplugged). }
procedure FreeMsSlot(Slot: PRtsxMsSlot; Unplugged: Boolean);

implementation

uses
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.DiskArrival,
  Drivers.UsbCore,
  Drivers.Memstick.Host,
  Drivers.Memstick.Core,
  Drivers.Memstick.Protocol,
  Drivers.Memstick.LegacyFormat,
  Drivers.RtsxUsb.Registers,
  Debug.Output;

procedure BeginLine(Slot: PRtsxMsSlot);
begin
  DebugBeginMessage;
  DebugWriteTag('rtsx_usb');
  WriteUsbDeviceLocation(Slot^.Chip^.Usb);
  DebugWrite(': ');
end;

procedure ReportDisk(Slot: PRtsxMsSlot; Disk: PMemstickDisk);
begin
  BeginLine(Slot);
  DebugWrite(@Disk^.BlockDevice^.Name[0]);
  if Disk^.Legacy <> nil then
    DebugWrite(': Memory Stick (legacy)')
  else
    DebugWrite(': Memory Stick PRO');
  if (Disk^.Legacy = nil) and (Disk^.Card.ModelName[0] <> #0) then
  begin
    DebugWrite(' "');
    DebugWrite(@Disk^.Card.ModelName[0]);
    DebugWrite('"');
  end;
  DebugWrite(', ');
  DebugWriteDecimal(MemstickDiskSectors(Disk) div 2048);
  DebugWrite(' MiB, ');
  if Disk^.Legacy <> nil then
  begin
    if (Disk^.Legacy^.Parameter.System and MsSystemParallel) = 0 then
      DebugWrite('serial')
    else
      DebugWrite('4-bit parallel');
  end
  else if Disk^.Card.System = MemstickSystemSerial then
    DebugWrite('serial')
  else
    DebugWrite('4-bit parallel');
  DebugWrite(' at ');
  DebugWriteDecimal(Slot^.Ms^.ClockHertz div 1000000);
  DebugWrite(' MHz');
  if MemstickDiskReadOnly(Disk) then
    DebugWrite(', write protected');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ReportFailure(Slot: PRtsxMsSlot; constref Outcome: TMemstickCheckOutcome);
begin
  BeginLine(Slot);
  if Outcome.CardFound then
  begin
    DebugWrite(MemstickKindText(Outcome.Id));
    DebugWrite(' (type ');
    DebugWriteHex(Outcome.Id.CardType, 2);
    DebugWrite(', category ');
    DebugWriteHex(Outcome.Id.Category, 2);
    DebugWrite(', class ');
    DebugWriteHex(Outcome.Id.CardClass, 2);
    DebugWrite(') not taken: ');
  end
  else
    DebugWrite('Memory Stick: ');
  DebugWriteLine(Outcome.Failure);
  DebugEndMessage;
end;

procedure RetireStick(Slot: PRtsxMsSlot; Disk: PMemstickDisk);
var
  Index: Integer;
begin
  for Index := 0 to High(Slot^.Retired) do
    if Slot^.Retired[Index] = nil then
    begin
      Slot^.Retired[Index] := Disk;
      Exit;
    end;
  SetKernelMemoryOwner(Disk, LedgerOwnerKernel);
end;

procedure TakeStickAway(Slot: PRtsxMsSlot; Announce: Boolean);
var
  Disk: PMemstickDisk;
begin
  Disk := Slot^.Disk;
  Slot^.Disk := nil;
  if Disk = nil then
    Exit;
  MemstickDiskIsGone(Disk);
  if Announce then
  begin
    BeginLine(Slot);
    DebugWriteLine('Memory Stick removed');
    DebugEndMessage;
    AnnounceDiskRemoval(Disk^.BlockDevice);
  end;
  RetireStick(Slot, Disk);
end;

procedure RunCheck(Slot: PRtsxMsSlot; Announce: Boolean);
var
  Outcome: TMemstickCheckOutcome;
begin
  if Slot^.Ms^.Eject then
    Exit;
  CheckMemstickSlot(@Slot^.Ms^.Memstick, Slot^.Disk, Outcome);
  if Outcome.KnownGone then
    TakeStickAway(Slot, True);
  if Outcome.NewDisk <> nil then
  begin
    Slot^.Disk := Outcome.NewDisk;
    ReportDisk(Slot, Outcome.NewDisk);
    if Announce then
      AnnounceDiskArrival(Outcome.NewDisk^.BlockDevice);
  end
  else if Outcome.Failure <> nil then
    ReportFailure(Slot, Outcome);
end;

function StickIsPresent(Slot: PRtsxMsSlot): Boolean;
begin
  Result := Slot^.Chip^.CardStatusValid and ((Slot^.Chip^.CardStatus and StatusMsCard) <> 0);
end;

procedure StartMsSlot(Slot: PRtsxMsSlot; Announce: Boolean);
begin
  { memstick_add_host: the slot powered off first. }
  MemstickPowerOffSlot(@Slot^.Ms^.Memstick);
  Slot^.WasPresent := StickIsPresent(Slot);
  if Slot^.WasPresent then
    RunCheck(Slot, Announce);
end;

procedure WatchMsSlot(Slot: PRtsxMsSlot);
var
  Present: Boolean;
  Changed: Boolean;
begin
  MemstickDiskService(Slot^.Disk);
  Present := StickIsPresent(Slot);
  Changed := PollMsCardChange(Slot^.Ms);
  if (Present = Slot^.WasPresent) and not Changed then
    Exit;
  Slot^.WasPresent := Present;
  RunCheck(Slot, True);
end;

procedure RestartMsSlot(Slot: PRtsxMsSlot);
begin
  TakeStickAway(Slot, True);
  Slot^.Ms^.PowerMode := MemstickPowerOff;
  Slot^.WasPresent := StickIsPresent(Slot);
  if Slot^.WasPresent then
    RunCheck(Slot, True);
end;

procedure StopMsSlot(Slot: PRtsxMsSlot);
begin
  { A legacy stick still in has its write cache written back first
    (the watcher has ended, the chip still answers). }
  if StickIsPresent(Slot) then
    MemstickDiskWriteBack(Slot^.Disk);
  MemstickDiskIsGone(Slot^.Disk);
  { memstick_remove_host: the power off. }
  MemstickPowerOffSlot(@Slot^.Ms^.Memstick);
  Slot^.Ms^.Eject := True;
end;

procedure FreeMsSlot(Slot: PRtsxMsSlot; Unplugged: Boolean);
var
  Index: Integer;
begin
  if Unplugged then
  begin
    TakeStickAway(Slot, True);
    for Index := 0 to High(Slot^.Retired) do
      if Slot^.Retired[Index] <> nil then
        SetKernelMemoryOwner(Slot^.Retired[Index], LedgerOwnerKernel);
    Exit;
  end;
  FreeMemstickDisk(Slot^.Disk);
  Slot^.Disk := nil;
  for Index := 0 to High(Slot^.Retired) do
  begin
    FreeMemstickDisk(Slot^.Retired[Index]);
    Slot^.Retired[Index] := nil;
  end;
end;

end.
