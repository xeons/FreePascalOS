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
  The mmc core's classes (Linux's drivers/mmc/core/host.c and bus.c):
  each SD host controller is a card host "mmcN" (class mmc_host) with
  its driver ("sdhci-pci", "sdhci-brcmstb", "sdhci") and the bus as it
  is set now (clock, bus width, timing, signal voltage: debugfs' ios),
  and the card in it a memory card "mmcN:RRRR" (its relative address)
  with sd.c's attributes: type, name, manfid, oemid, serial, date,
  hwrev, fwrev, cid, csd, scr and the size in 512-byte sectors.

  The host's driver registers the host when it starts, the card when
  it comes up, and takes them away again. Passive level.
}
unit Io.MemoryCards;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.ClassDevices;

type
  TMemoryCardInfo = record
    Rca: LongWord;
    Cid: array[0..3] of LongWord;
    Csd: array[0..3] of LongWord;
    Scr: array[0..7] of Byte;
    BlockCount: QWord;
    HighCapacity: Boolean;
    FourBitBus: Boolean;
    HighSpeed: Boolean;
    { An MMC or eMMC (type "MMC", its CID laid out as MMC's). }
    IsMmc: Boolean;
    ExtendedCsdRevision: Byte;
  end;

  PCardHost = ^TCardHost;
  TCardHost = record
    Host: PClassDevice;
    Card: PClassDevice;
    Driver: array[0..23] of Char;
    ClockHertz: LongWord;
    BusWidth: LongWord;
    HighSpeed: Boolean;
    MmcTiming: Boolean;
    { A UHS-I timing's debugfs name ("sd uhs SDR50"; nil: the above)
      and 1.8 V signalling. }
    UhsTiming: PChar;
    Signal180: Boolean;
    CardInfo: TMemoryCardInfo;
  end;

function RegisterCardHost(Node: PDeviceNode; Driver: PChar): PCardHost;
procedure UnregisterCardHost(Host: PCardHost);
procedure SetCardHostBus(Host: PCardHost; ClockHertz, BusWidth: LongWord; HighSpeed: Boolean;
  MmcTiming: Boolean = False);
{ UHS-I's timing name (mmc_ios_show's "sd uhs SDR12" .. "sd uhs DDR50";
  nil for the others) and signalling, set after SetCardHostBus. }
procedure SetCardHostSignalling(Host: PCardHost; UhsTiming: PChar; Signal180: Boolean);
procedure RegisterMemoryCard(Host: PCardHost; constref Info: TMemoryCardInfo);
procedure UnregisterMemoryCard(Host: PCardHost);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.TextBuffers,
  Io.ClassAttributes,
  Io.MmcCardRegisters;

var
  Lock: TMutex;
  Ready: Boolean;
  HostRoutines: TClassDeviceRoutines;
  CardRoutines: TClassDeviceRoutines;

procedure DescribeHost(Device: PClassDevice; var List: TClassAttributeList);
var
  Copy: TCardHost;
begin
  AcquireMutex(Lock);
  Copy := PCardHost(Device^.ClassData)^;
  ReleaseMutex(Lock);
  AddTextAttribute(List, 'driver', @Copy.Driver[0]);
  AddIntegerAttribute(List, 'clock', Copy.ClockHertz);
  AddIntegerAttribute(List, 'bus_width', Copy.BusWidth);
  if Copy.UhsTiming <> nil then
    AddTextAttribute(List, 'timing', Copy.UhsTiming)
  else if Copy.HighSpeed and Copy.MmcTiming then
    AddTextAttribute(List, 'timing', 'mmc high-speed')
  else if Copy.HighSpeed then
    AddTextAttribute(List, 'timing', 'sd high-speed')
  else
    AddTextAttribute(List, 'timing', 'legacy');
  if Copy.Signal180 then
    AddTextAttribute(List, 'signal_voltage', '1.80 V')
  else
    AddTextAttribute(List, 'signal_voltage', '3.30 V');
  AddIntegerAttribute(List, 'card_present', Ord(Copy.Card <> nil));
end;

procedure DescribeCard(Device: PClassDevice; var List: TClassAttributeList);
var
  Copy: TCardHost;
  Identity: TSdCardIdentity;
  Text: array[0..ClassAttributeTextLength - 1] of Char;
begin
  AcquireMutex(Lock);
  Copy := PCardHost(Device^.ClassData)^;
  ReleaseMutex(Lock);
  if Copy.CardInfo.IsMmc then
  begin
    DecodeMmcCid(Copy.CardInfo.Cid, Copy.CardInfo.ExtendedCsdRevision, Identity);
    AddTextAttribute(List, 'type', 'MMC');
  end
  else
  begin
    DecodeSdCid(Copy.CardInfo.Cid, Identity);
    AddTextAttribute(List, 'type', 'SD');
  end;
  AddTextAttribute(List, 'name', @Identity.Name[0]);
  Text[0] := #0;
  AppendText(@Text[0], SizeOf(Text), '0x');
  AppendHexText(@Text[0], SizeOf(Text), Identity.ManufacturerId, 6);
  AddNamedAttribute(List, 'manfid', Identity.ManufacturerId, @Text[0]);
  Text[0] := #0;
  AppendText(@Text[0], SizeOf(Text), '0x');
  AppendHexText(@Text[0], SizeOf(Text), Identity.OemId, 4);
  AddNamedAttribute(List, 'oemid', Identity.OemId, @Text[0]);
  Text[0] := #0;
  AppendText(@Text[0], SizeOf(Text), '0x');
  AppendHexText(@Text[0], SizeOf(Text), Identity.Serial, 8);
  AddNamedAttribute(List, 'serial', Identity.Serial, @Text[0]);
  FormatSdDate(Identity, @Text[0], SizeOf(Text));
  AddTextAttribute(List, 'date', @Text[0]);
  AddIntegerAttribute(List, 'hwrev', Identity.HardwareRevision);
  AddIntegerAttribute(List, 'fwrev', Identity.FirmwareRevision);
  if Copy.CardInfo.IsMmc then
  begin
    Text[0] := #0;
    AppendText(@Text[0], SizeOf(Text), '0x');
    AppendHexText(@Text[0], SizeOf(Text), Identity.ProductRevision, 1);
    AddNamedAttribute(List, 'prv', Identity.ProductRevision, @Text[0]);
  end;
  FormatSdRegister(Copy.CardInfo.Cid, @Text[0], SizeOf(Text));
  AddTextAttribute(List, 'cid', @Text[0]);
  FormatSdRegister(Copy.CardInfo.Csd, @Text[0], SizeOf(Text));
  AddTextAttribute(List, 'csd', @Text[0]);
  if not Copy.CardInfo.IsMmc then
  begin
    FormatSdScr(Copy.CardInfo.Scr, @Text[0], SizeOf(Text));
    AddTextAttribute(List, 'scr', @Text[0]);
  end;
  AddIntegerAttribute(List, 'size', Int64(Copy.CardInfo.BlockCount));
  if Copy.CardInfo.IsMmc then
  begin
    if Copy.CardInfo.HighCapacity then
      AddTextAttribute(List, 'capacity', 'sector addressed')
    else
      AddTextAttribute(List, 'capacity', 'byte addressed');
  end
  else if Copy.CardInfo.HighCapacity then
    AddTextAttribute(List, 'capacity', 'SDHC/SDXC')
  else
    AddTextAttribute(List, 'capacity', 'SDSC');
end;

procedure ReleaseHost(Device: PClassDevice);
begin
  FreeKernelMemory(Device^.ClassData);
end;

procedure EnsureReady;
begin
  if Ready then
    Exit;
  InitializeMutex(Lock);
  HostRoutines.Describe := @DescribeHost;
  HostRoutines.Release := @ReleaseHost;
  CardRoutines.Describe := @DescribeCard;
  Ready := True;
end;

function RegisterCardHost(Node: PDeviceNode; Driver: PChar): PCardHost;
var
  Device: PClassDevice;
  Name: array[0..ClassDeviceNameLength - 1] of Char;
  Claimed: Boolean;
  PreviousOwner: TLedgerOwner;
begin
  EnsureReady;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Result := AllocateZeroedKernelMemory(SizeOf(TCardHost));
  LeaveLedgerOwner(PreviousOwner);
  if Result = nil then
    Exit;
  CopyText(@Result^.Driver[0], Driver, SizeOf(Result^.Driver));
  Result^.BusWidth := 1;
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'mmc');
  AppendDecimalText(@Name[0], SizeOf(Name), NextClassDeviceNumber(DeviceClassCardHost, 'mmc'));
  Device := RegisterClassDevice(Node, DeviceClassCardHost, @Name[0], 'mmc_host', @HostRoutines, Result, Claimed);
  if Device = nil then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  Result^.Host := Device;
end;

procedure UnregisterMemoryCard(Host: PCardHost);
var
  Card: PClassDevice;
begin
  if (Host = nil) or (Host^.Card = nil) then
    Exit;
  AcquireMutex(Lock);
  Card := Host^.Card;
  Host^.Card := nil;
  ReleaseMutex(Lock);
  UnregisterClassDevice(Card);
  NoteClassDeviceChanged(Host^.Host, 'card removed');
end;

procedure UnregisterCardHost(Host: PCardHost);
var
  Device: PClassDevice;
begin
  if Host = nil then
    Exit;
  UnregisterMemoryCard(Host);
  Device := Host^.Host;
  { The record goes with the host's class device (ReleaseHost), at once
    or when a parked one is let go. }
  UnregisterClassDevice(Device);
end;

procedure SetCardHostBus(Host: PCardHost; ClockHertz, BusWidth: LongWord; HighSpeed: Boolean;
  MmcTiming: Boolean);
begin
  if Host = nil then
    Exit;
  AcquireMutex(Lock);
  Host^.ClockHertz := ClockHertz;
  Host^.BusWidth := BusWidth;
  Host^.HighSpeed := HighSpeed;
  Host^.MmcTiming := MmcTiming;
  Host^.UhsTiming := nil;
  Host^.Signal180 := False;
  ReleaseMutex(Lock);
end;

procedure SetCardHostSignalling(Host: PCardHost; UhsTiming: PChar; Signal180: Boolean);
begin
  if Host = nil then
    Exit;
  AcquireMutex(Lock);
  Host^.UhsTiming := UhsTiming;
  Host^.Signal180 := Signal180;
  ReleaseMutex(Lock);
end;

procedure RegisterMemoryCard(Host: PCardHost; constref Info: TMemoryCardInfo);
var
  Name: array[0..ClassDeviceNameLength - 1] of Char;
  Claimed: Boolean;
  Card: PClassDevice;
  Digit: LongInt;
  Length_: PtrUInt;
begin
  if Host = nil then
    Exit;
  UnregisterMemoryCard(Host);
  AcquireMutex(Lock);
  Host^.CardInfo := Info;
  ReleaseMutex(Lock);
  { mmc_add_card's "%s:%04x" (the host and the card's address). }
  CopyText(@Name[0], @Host^.Host^.Name[0], SizeOf(Name));
  AppendText(@Name[0], SizeOf(Name), ':');
  Length_ := TextLength(@Name[0]);
  AppendHexText(@Name[0], SizeOf(Name), Info.Rca and $FFFF, 4);
  for Digit := Length_ to Length_ + 3 do
    if Name[Digit] in ['A'..'F'] then
      Name[Digit] := Char(Ord(Name[Digit]) + 32);
  Card := RegisterClassDevice(PDeviceNode(Host^.Host^.Node), DeviceClassMemoryCard, @Name[0], 'SD', @CardRoutines,
    Host, Claimed);
  AcquireMutex(Lock);
  Host^.Card := Card;
  ReleaseMutex(Lock);
  NoteClassDeviceChanged(Host^.Host, 'card inserted');
end;

end.
