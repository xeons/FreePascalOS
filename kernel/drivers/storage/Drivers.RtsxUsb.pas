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
  Realtek's USB card readers (Linux's rtsx_usb, rtsx_usb_sdmmc and
  rtsx_usb_ms): RTS5129 (0BDA:0129), RTS5139 (0139) and RTS5140 (0140),
  each one vendor specific interface with a bulk OUT, a bulk IN and an
  interrupt IN endpoint (the last unused, as in Linux).

  The probe (rtsx_usb_probe) opens the bulk endpoints, starts the chip
  (Drivers.RtsxUsb.Chip), reads the card status once, and sets up its
  two hosts: the SD host as an mmc host (Drivers.RtsxUsb.SdHost: a card
  host "mmcN" in the mmc classes, its light "mmcN::" with trigger
  "mmcN") and the Memory Stick host (Drivers.RtsxUsb.MsHost) with its
  slot (Drivers.RtsxUsb.MsSlot: the Memory Stick core, a Memory Stick
  PRO becomes a disk). An SD card in the slot is brought up by the mmc
  core (Drivers.Mmc.Rescan, UHS-I where the card has it) and becomes a
  disk there and then.

  The card detect is polled (Linux's MMC_CAP_NEEDS_POLL: once a second)
  by the reader's "SdCards" thread: a card put in is brought up and
  arrives (Io.DiskArrival), one taken out has its disk go; the Memory
  Stick slot is looked at in the same round.

  After waking (the device set up again, as reset_resume) the chip is
  reset and the card brought up again in place; the same card (its CID)
  keeps its disk, another one replaces it.

  Stopping (rebind, restart): the thread ends, a running request
  finishes, the disk fails from then on, the card is powered off; the
  removal gives back the light, the card host, the disk's device and the
  records. Unplugged, its removal handler does the same, the records
  handed to the kernel (a volume may still hold the disk).
}
unit Drivers.RtsxUsb;

{$mode objfpc}

interface

procedure RegisterRtsxUsbDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Scheduler,
  Kernel.Threads,
  Processes.Thread,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Io.DriverRecords,
  Io.DiskArrival,
  Io.MemoryCards,
  Io.TextBuffers,
  Io.Lights,
  Drivers.UsbCore,
  Drivers.UsbDescriptors,
  Drivers.UsbInterfaces,
  Drivers.Mmc.Host,
  Drivers.Mmc.SdCard,
  Drivers.Mmc.Rescan,
  Drivers.Mmc.Block,
  Drivers.RtsxUsb.Registers,
  Drivers.RtsxUsb.Commands,
  Drivers.RtsxUsb.Chip,
  Drivers.RtsxUsb.SdCommands,
  Drivers.RtsxUsb.SdHost,
  Drivers.RtsxUsb.MsHost,
  Drivers.RtsxUsb.MsSlot,
  Debug.Output;

const
  { mmc_rescan's poll (MMC_CAP_NEEDS_POLL: HZ). }
  CardPollMilliseconds = 1000;
  CardSettleMilliseconds = 100;
  WatcherEndMilliseconds = 5000;
  RetiredDiskCapacity = 8;
  LightMaximum = 255;

type
  PRtsxUsbReader = ^TRtsxUsbReader;
  TRtsxUsbReader = record
    Chip: TRtsxUsbChip;
    Sd: TRtsxSdHost;
    Ms: TRtsxMsHost;
    MsSlot: TRtsxMsSlot;
    Mmc: TMmcHost;
    Node: PDeviceNode;
    CardHost: PCardHost;
    Light: PLight;
    LightName: array[0..23] of Char;
    Disk: PMmcDisk;
    { Disks of cards taken out (their records may still be reached by a
      request that read them before; freed at the removal). }
    Retired: array[0..RetiredDiskCapacity - 1] of PMmcDisk;
    CardWasPresent: Boolean;
    { Set after waking: the chip and card set up again. }
    NeedsReset: Boolean;
    HasWatcher: Boolean;
    WatcherStopping: Boolean;
    Wake: TEvent;
    WatcherEnded: TEvent;
  end;

function ChipName(ProductId: Word): PChar;
begin
  case ProductId of
    Rts5129ProductId: Result := 'RTS5129';
    Rts5139ProductId: Result := 'RTS5139';
    Rts5140ProductId: Result := 'RTS5140';
  else
    Result := 'card reader';
  end;
end;

procedure BeginLine(Reader: PRtsxUsbReader);
begin
  DebugBeginMessage;
  DebugWriteTag('rtsx_usb');
  WriteUsbDeviceLocation(Reader^.Chip.Usb);
  DebugWrite(': ');
end;

procedure Report(Reader: PRtsxUsbReader; What: PChar);
begin
  BeginLine(Reader);
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure ReportCard(Reader: PRtsxUsbReader; Disk: PMmcDisk);
begin
  BeginLine(Reader);
  DebugWrite(@Disk^.BlockDevice^.Name[0]);
  DebugWrite(': ');
  DebugWrite(MmcCardKindText(Disk^.Card));
  DebugWrite(' card "');
  DebugWrite(@Disk^.Card.ProductName[0]);
  DebugWrite('", ');
  DebugWriteDecimal(Disk^.Card.BlockCount div 2048);
  DebugWrite(' MiB, on ');
  DebugWrite(@Reader^.CardHost^.Host^.Name[0]);
  if Disk^.Card.EightBitBus then
    DebugWrite(', 8-bit')
  else if Disk^.Card.FourBitBus then
    DebugWrite(', 4-bit')
  else
    DebugWrite(', 1-bit');
  if Disk^.Card.Timing >= MmcTimingUhsSdr12 then
  begin
    DebugWrite(' ');
    DebugWrite(MmcTimingText(Disk^.Card.Timing));
  end
  else if Disk^.Card.HighSpeed then
    DebugWrite(' high speed');
  DebugWrite(' at ');
  DebugWriteDecimal(Reader^.Mmc.ActualHertz div 1000000);
  DebugWrite(' MHz');
  if Reader^.Mmc.Signal180 then
    DebugWrite(', 1.8 V');
  if Disk^.BlockDevice^.WriteProtected then
    DebugWrite(', write protected');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ReportAttachFailure(Reader: PRtsxUsbReader; constref Failure: TMmcAttachFailure);
begin
  BeginLine(Reader);
  DebugWrite('the card did not come up (');
  if Failure.Power <> nil then
  begin
    DebugWrite('power: ');
    DebugWrite(Failure.Power);
  end
  else
  begin
    DebugWrite('SD: ');
    DebugWrite(Failure.Sd);
    DebugWrite('; MMC: ');
    DebugWrite(Failure.Mmc);
  end;
  DebugWriteLine('); tried again when a card is put in');
  DebugEndMessage;
end;

{ --- The card ---------------------------------------------------------------- }

{ The card in the slot brought up and made a disk (registered, not
  announced); host claimed. }
function BringUpCard(Reader: PRtsxUsbReader; Quiet: Boolean): PMmcDisk;
var
  Card: TMmcCard;
  Failure: TMmcAttachFailure;
  Register: array[0..15] of Byte;
begin
  Result := nil;
  if not MmcCardIsPresent(@Reader^.Mmc) then
  begin
    if not Quiet then
      Report(Reader, 'no SD card');
    Exit;
  end;
  if not MmcAttachCard(@Reader^.Mmc, Card, Failure) then
  begin
    ReportAttachFailure(Reader, Failure);
    Exit;
  end;
  MmcRegisterBytes(Card.Cid, Register);
  AddNodeRecord(DriverRecordSdCid, Reader^.Node, 'card', Card.Rca, @Register[0], SizeOf(Register));
  MmcRegisterBytes(Card.Csd, Register);
  AddNodeRecord(DriverRecordSdCsd, Reader^.Node, 'card', Card.Rca, @Register[0], SizeOf(Register));
  if not Card.IsMmc then
    AddNodeRecord(DriverRecordSdScr, Reader^.Node, 'card', Card.Rca, @Card.Scr[0], SizeOf(Card.Scr));
  Result := MmcCreateDisk(@Reader^.Mmc, Card, Reader^.CardHost);
  if Result <> nil then
    ReportCard(Reader, Result);
end;

procedure RetireDisk(Reader: PRtsxUsbReader; Disk: PMmcDisk);
var
  Index: Integer;
begin
  for Index := 0 to High(Reader^.Retired) do
    if Reader^.Retired[Index] = nil then
    begin
      Reader^.Retired[Index] := Disk;
      Exit;
    end;
  { No room: the record stays, the kernel's. }
  SetKernelMemoryOwner(Disk, LedgerOwnerKernel);
end;

{ The card went (Announce: its disk leaves the system). }
procedure TakeCardAway(Reader: PRtsxUsbReader; Announce: Boolean);
var
  Disk: PMmcDisk;
begin
  ClaimMmcHost(@Reader^.Mmc);
  Disk := Reader^.Disk;
  Reader^.Disk := nil;
  Reader^.Sd.CardInUse := False;
  MmcDiskIsGone(Disk);
  MmcPowerOff(@Reader^.Mmc);
  ReleaseMmcHost(@Reader^.Mmc);
  if Disk = nil then
    Exit;
  UnregisterMemoryCard(Reader^.CardHost);
  if Announce then
  begin
    Report(Reader, 'SD card removed');
    AnnounceDiskRemoval(Disk^.BlockDevice);
  end;
  RetireDisk(Reader, Disk);
end;

procedure TakeCardIn(Reader: PRtsxUsbReader);
var
  Disk: PMmcDisk;
begin
  ClaimMmcHost(@Reader^.Mmc);
  Disk := BringUpCard(Reader, True);
  Reader^.Disk := Disk;
  Reader^.Sd.CardInUse := Disk <> nil;
  ReleaseMmcHost(@Reader^.Mmc);
  if Disk <> nil then
    AnnounceDiskArrival(Disk^.BlockDevice);
end;

{ After waking: the chip reset (rtsx_usb_reset_resume), the card brought
  up again; the same card (mmc_sd_init_card's CID check) keeps its disk. }
procedure SetUpAgain(Reader: PRtsxUsbReader);
var
  Card: TMmcCard;
  Failure: TMmcAttachFailure;
  Same: Boolean;
  Status: Word;
begin
  AcquireMutex(Reader^.Chip.Lock);
  ResetChip(@Reader^.Chip);
  Reader^.Chip.CurrentClock := 0;
  Reader^.Sd.PowerMode := RtsxPowerOff;
  GetCardStatus(@Reader^.Chip, Status);
  ReleaseMutex(Reader^.Chip.Lock);
  RestartMsSlot(@Reader^.MsSlot);
  if Reader^.Disk = nil then
    Exit;
  ClaimMmcHost(@Reader^.Mmc);
  Reader^.Mmc.Ios.PowerMode := MmcPowerModeOff;
  Reader^.Sd.CardInUse := False;
  Same := MmcCardIsPresent(@Reader^.Mmc) and MmcAttachCard(@Reader^.Mmc, Card, Failure) and
    MemoryIsEqual(@Card.Cid[0], @Reader^.Disk^.Card.Cid[0], SizeOf(Card.Cid));
  Reader^.Sd.CardInUse := Same;
  if Same then
    Reader^.Disk^.Card := Card;
  ReleaseMmcHost(@Reader^.Mmc);
  if Same then
    Exit;
  TakeCardAway(Reader, True);
  { The watcher brings up whatever is in the slot now. }
  Reader^.CardWasPresent := False;
end;

{ The reader's thread: the card detect polled, a change acted on. }
procedure WatchReader(Context: Pointer);
var
  Reader: PRtsxUsbReader;
  Present: Boolean;
begin
  Reader := PRtsxUsbReader(Context);
  while not Reader^.WatcherStopping do
  begin
    WaitForEventWithOptions(Reader^.Wake, CardPollMilliseconds, False);
    if Reader^.WatcherStopping then
      Break;
    if Reader^.NeedsReset then
    begin
      Reader^.NeedsReset := False;
      SetUpAgain(Reader);
    end;
    Present := MmcCardIsPresent(@Reader^.Mmc);
    { The card status just read has the stick's bit too. }
    WatchMsSlot(@Reader^.MsSlot);
    if Present = Reader^.CardWasPresent then
      Continue;
    SleepMilliseconds(CardSettleMilliseconds);
    Present := MmcCardIsPresent(@Reader^.Mmc);
    if Present = Reader^.CardWasPresent then
      Continue;
    Reader^.CardWasPresent := Present;
    if Present then
    begin
      if Reader^.Disk = nil then
        TakeCardIn(Reader);
    end
    else if Reader^.Disk <> nil then
      TakeCardAway(Reader, True);
  end;
  SignalEvent(Reader^.WatcherEnded);
end;

{ --- Start ------------------------------------------------------------------- }

procedure ReportFound(Reader: PRtsxUsbReader);
begin
  BeginLine(Reader);
  DebugWrite('Realtek ');
  DebugWrite(ChipName(Reader^.Chip.ProductId));
  DebugWrite(' card reader (');
  DebugWriteHex(Reader^.Chip.VendorId, 4);
  DebugWrite(':');
  DebugWriteHex(Reader^.Chip.ProductId, 4);
  DebugWrite('), IC version ');
  DebugWriteDecimal(Reader^.Chip.IcVersion);
  if Reader^.Chip.Package = PackageLqfp48 then
    DebugWrite(', LQFP48')
  else
    DebugWrite(', QFN24');
  if Reader^.Chip.IsRts5179 then
    DebugWrite(', RTS5179');
  DebugWrite(', bulk ');
  DebugWriteHex(Reader^.Chip.BulkOut, 2);
  DebugWrite('/');
  DebugWriteHex(Reader^.Chip.BulkIn, 2);
  DebugWrite(', SD host ');
  if Reader^.CardHost <> nil then
    DebugWrite(@Reader^.CardHost^.Host^.Name[0]);
  DebugWrite(', Memory Stick host');
  if Reader^.Chip.PollByControl then
    DebugWrite(', status by endpoint 0');
  DebugWriteLine('');
  DebugEndMessage;
end;

{ The card host, its light trigger and light. }
procedure SetUpSdHost(Reader: PRtsxUsbReader);
begin
  Reader^.Sd.Chip := @Reader^.Chip;
  InitializeMmcHost(@Reader^.Mmc);
  SetUpRtsxSdMmcHost(@Reader^.Sd, @Reader^.Mmc);
  Reader^.CardHost := RegisterCardHost(Reader^.Node, 'rtsx_usb_sdmmc');
  if Reader^.CardHost = nil then
    Exit;
  CopyText(@Reader^.Mmc.LightTrigger[0], @Reader^.CardHost^.Host^.Name[0], SizeOf(Reader^.Mmc.LightTrigger));
  CopyText(@Reader^.LightName[0], @Reader^.CardHost^.Host^.Name[0], SizeOf(Reader^.LightName));
  AppendText(@Reader^.LightName[0], SizeOf(Reader^.LightName), '::');
  Reader^.Light := RegisterLight(Reader^.Node, @Reader^.LightName[0], LightMaximum, 0, @Reader^.Mmc.LightTrigger[0],
    @SetRtsxSdLight, @Reader^.Sd);
end;

procedure ResumeReader(Usb: PUsbDevice; Context: Pointer);
var
  Reader: PRtsxUsbReader;
begin
  Reader := PRtsxUsbReader(Context);
  Reader^.NeedsReset := True;
  SignalEvent(Reader^.Wake);
end;

{ The thread ended (True) or given up on. }
function EndWatcher(Reader: PRtsxUsbReader): Boolean;
begin
  Result := True;
  if not Reader^.HasWatcher then
    Exit;
  Reader^.WatcherStopping := True;
  SignalEvent(Reader^.Wake);
  if WaitForEventWithOptions(Reader^.WatcherEnded, WatcherEndMilliseconds, False) <> WaitSignaled then
    Exit(False);
  Reader^.HasWatcher := False;
end;

{ What the reader holds: the light, the card host, the disks. }
procedure FreeReaderParts(Reader: PRtsxUsbReader);
var
  Index: Integer;
begin
  if Reader^.Light <> nil then
    UnregisterLight(Reader^.Light);
  Reader^.Light := nil;
  UnregisterCardHost(Reader^.CardHost);
  Reader^.CardHost := nil;
  MmcFreeDisk(Reader^.Disk);
  Reader^.Disk := nil;
  for Index := 0 to High(Reader^.Retired) do
  begin
    MmcFreeDisk(Reader^.Retired[Index]);
    Reader^.Retired[Index] := nil;
  end;
end;

{ Unplugged: everything fails from now; the records are the kernel's
  (a volume or request may still reach the disk). }
procedure RemoveReader(Usb: PUsbDevice; Context: Pointer);
var
  Reader: PRtsxUsbReader;
  Index: Integer;
begin
  Reader := PRtsxUsbReader(Context);
  Reader^.Chip.IsGone := True;
  Reader^.Sd.HostRemoval := True;
  Reader^.Ms.Eject := True;
  EndWatcher(Reader);
  TakeCardAway(Reader, True);
  FreeMsSlot(@Reader^.MsSlot, True);
  if Reader^.Light <> nil then
    UnregisterLight(Reader^.Light);
  Reader^.Light := nil;
  UnregisterCardHost(Reader^.CardHost);
  Reader^.CardHost := nil;
  for Index := 0 to High(Reader^.Retired) do
    if Reader^.Retired[Index] <> nil then
      SetKernelMemoryOwner(Reader^.Retired[Index], LedgerOwnerKernel);
  SetKernelMemoryOwner(Reader, LedgerOwnerKernel);
end;

function ProbeRtsxUsb(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  BulkIn, BulkOut: TUsbEndpointInfo;
  Reader: PRtsxUsbReader;
  Status: Word;
begin
  Result := False;
  if not FindUsbEndpoint(UsbInterface^, UsbTransferBulk, True, BulkIn) or
     not FindUsbEndpoint(UsbInterface^, UsbTransferBulk, False, BulkOut) then
    Exit;
  if not UsbOpenBulkEndpoints(Usb, BulkIn.Address, BulkOut.Address, BulkIn.MaximumPacket, BulkOut.MaximumPacket) then
    Exit;
  Reader := PRtsxUsbReader(AllocateZeroedKernelMemory(SizeOf(TRtsxUsbReader)));
  if Reader = nil then
    Exit;
  { The interface is the driver's from here (its endpoints are open). }
  Result := True;
  Reader^.Node := Usb^.ProbingNode;
  Reader^.Chip.Usb := Usb;
  Reader^.Chip.VendorId := Usb^.DeviceDescriptor[8] or (Word(Usb^.DeviceDescriptor[9]) shl 8);
  Reader^.Chip.ProductId := Usb^.DeviceDescriptor[10] or (Word(Usb^.DeviceDescriptor[11]) shl 8);
  Reader^.Chip.BulkIn := BulkIn.Address;
  Reader^.Chip.BulkOut := BulkOut.Address;
  InitializeMutex(Reader^.Chip.Lock);
  InitializeEvent(Reader^.Wake, EventKindSynchronization, False);
  InitializeEvent(Reader^.WatcherEnded, EventKindNotification, False);
  if not InitializeChip(@Reader^.Chip) then
  begin
    Report(Reader, 'Realtek card reader: the chip did not start, left alone');
    FreeKernelMemory(Reader);
    Exit;
  end;
  { The status primed (rtsx_usb_get_card_status at probe). }
  GetCardStatus(@Reader^.Chip, Status);
  SetUpSdHost(Reader);
  Reader^.Ms.Chip := @Reader^.Chip;
  SetUpRtsxMsHost(@Reader^.Ms);
  Reader^.MsSlot.Chip := @Reader^.Chip;
  Reader^.MsSlot.Ms := @Reader^.Ms;
  ReportFound(Reader);
  UsbAddResumeHandler(Usb, @ResumeReader, Reader);
  UsbAddRemovalHandler(Usb, @RemoveReader, Reader);
  UsbSetInterfaceContext(Usb, Reader);
  ClaimMmcHost(@Reader^.Mmc);
  Reader^.CardWasPresent := MmcCardIsPresent(@Reader^.Mmc);
  Reader^.Disk := BringUpCard(Reader, False);
  Reader^.Sd.CardInUse := Reader^.Disk <> nil;
  ReleaseMmcHost(@Reader^.Mmc);
  if (Reader^.Disk <> nil) and DiskArrivalIsEnabled then
    AnnounceDiskArrival(Reader^.Disk^.BlockDevice);
  StartMsSlot(@Reader^.MsSlot, DiskArrivalIsEnabled);
  Reader^.HasWatcher := CreateSystemThread(@WatchReader, Reader, DefaultThreadPriority + 4, 'SdCards', False) <> nil;
end;

{ rtsx_usb_disconnect with rtsx_usb_sdmmc_drv_remove and
  rtsx_usb_ms_drv_remove: no request after this. }
function StopRtsxUsb(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
var
  Reader: PRtsxUsbReader;
begin
  Reader := PRtsxUsbReader(Context);
  if not EndWatcher(Reader) then
    Exit(False);
  StopMsSlot(@Reader^.MsSlot);
  { The card powered off (mmc_remove_host), then requests refused. }
  ClaimMmcHost(@Reader^.Mmc);
  MmcDiskIsGone(Reader^.Disk);
  MmcPowerOff(@Reader^.Mmc);
  Reader^.Sd.HostRemoval := True;
  ReleaseMmcHost(@Reader^.Mmc);
  AcquireMutex(Reader^.Chip.Lock);
  Reader^.Chip.IsGone := True;
  ReleaseMutex(Reader^.Chip.Lock);
  Result := True;
end;

procedure FreeRtsxUsb(Usb: PUsbDevice; Context: Pointer);
var
  Reader: PRtsxUsbReader;
begin
  Reader := PRtsxUsbReader(Context);
  FreeReaderParts(Reader);
  FreeMsSlot(@Reader^.MsSlot, False);
  if Reader^.HasWatcher then
    { Its thread did not end: the record stays, the kernel's. }
    SetKernelMemoryOwner(Reader, LedgerOwnerKernel)
  else
    FreeKernelMemory(Reader);
end;

var
  RtsxMatches: array[0..3] of TDeviceMatch;
  RtsxDriver: TDriverDescription;

{ rtsx_usb_usb_ids. }
procedure RegisterRtsxUsbDriver;
begin
  RtsxMatches[0] := UsbDeviceMatch(RealtekVendorId, Rts5129ProductId, nil);
  RtsxMatches[1] := UsbDeviceMatch(RealtekVendorId, Rts5139ProductId, nil);
  RtsxMatches[2] := UsbDeviceMatch(RealtekVendorId, Rts5140ProductId, nil);
  RtsxMatches[3] := EndOfMatches;
  RegisterUsbInterfaceDriver(RtsxDriver, 'rtsx_usb', @RtsxMatches[0], @ProbeRtsxUsb);
  SetUsbInterfaceDriverStop(RtsxDriver, @StopRtsxUsb, @FreeRtsxUsb);
end;

end.
