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
  SCSI devices (Linux's drivers/scsi/scsi_sysfs.c): each logical unit a
  driver speaks SCSI to (a USB stick over Bulk-Only, an ATAPI drive on
  AHCI) is a class device "H:C:T:L" (host, channel, target, lun; the
  host a number per driver instance, scsi_host's hostN) with Linux's
  attributes: type, vendor, model, rev, scsi_level, removable, state
  ("running", "offline"), iorequest_cnt, iodone_cnt, ioerr_cnt, and
  the transport ("usb-storage", "ahci"); plus the last sense the
  device gave (key, asc, ascq and their texts) and how many commands
  the midlayer's rules sent again (Io.ScsiSense).

  The drivers keep their own transports; they hand the device's INQUIRY
  data over once it is known, count each command, and ask Io.ScsiSense
  what a CHECK CONDITION calls for (NoteScsiSense keeps it here).
}
unit Io.ScsiDevices;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.ClassDevices,
  Io.ScsiSense;

type
  PScsiDevice = ^TScsiDevice;
  TScsiDevice = record
    Device: PClassDevice;
    Host, Channel, Target, Lun: LongWord;
    DeviceType: Byte;
    Removable: Boolean;
    ScsiLevel: Byte;
    Vendor: array[0..8] of Char;
    Model: array[0..16] of Char;
    Revision: array[0..4] of Char;
    Transport: array[0..15] of Char;
    Offline: Boolean;
    Requests, Done, Errors, Retries: Int64;
    LastSense: TScsiSense;
  end;

{ A new host number (scsi_host's hostN). }
function AllocateScsiHost: LongWord;
{ The host number of Node's host Key (an AHCI port, a USB interface):
  the one it had when its driver restarts (its devices held), else a
  new one. Kept until the host's last device is freed. }
function AllocateScsiHostFor(Node: PDeviceNode; Key: LongWord): LongWord;
{ Inquiry: the standard INQUIRY data (at least 36 bytes for the names). }
function RegisterScsiDevice(Node: PDeviceNode; Host, Channel, Target, Lun: LongWord; Inquiry: PByte;
  InquiryLength: LongWord; Transport: PChar): PScsiDevice;
procedure UnregisterScsiDevice(Device: PScsiDevice);
{ A command sent, and how it ended (Failed: an error the caller saw). }
procedure NoteScsiCommand(Device: PScsiDevice; Failed: Boolean);
{ The sense of a CHECK CONDITION, and what the rules make of it. }
function NoteScsiSense(Device: PScsiDevice; constref Sense: TScsiSense): TScsiAction;
procedure SetScsiDeviceOffline(Device: PScsiDevice; Offline: Boolean);

implementation

uses
  Abi.SystemCalls,
  Runtime.Atomic,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.TextBuffers,
  Io.ClassAttributes;

var
  Lock: TMutex;
  Ready: Boolean;
  NextHost: Int64 = -1;
  Routines: TClassDeviceRoutines;

const
  MaximumHostNumbers = 64;

type
  THostNumber = record
    InUse: Boolean;
    NodeId: QWord;
    Key: LongWord;
    Host: LongWord;
  end;

var
  HostNumbers: array[0..MaximumHostNumbers - 1] of THostNumber;

procedure EnsureReady; forward;

function AllocateScsiHost: LongWord;
begin
  Result := LongWord(AtomicIncrement(NextHost));
end;

function AllocateScsiHostFor(Node: PDeviceNode; Key: LongWord): LongWord;
var
  Index: LongInt;
  Free: LongInt;
begin
  if Node = nil then
    Exit(AllocateScsiHost);
  EnsureReady;
  AcquireMutex(Lock);
  Free := -1;
  for Index := 0 to MaximumHostNumbers - 1 do
    if HostNumbers[Index].InUse then
    begin
      if (HostNumbers[Index].NodeId = Node^.Id) and (HostNumbers[Index].Key = Key) then
      begin
        Result := HostNumbers[Index].Host;
        ReleaseMutex(Lock);
        Exit;
      end;
    end
    else if Free < 0 then
      Free := Index;
  Result := AllocateScsiHost;
  if Free >= 0 then
  begin
    HostNumbers[Free].InUse := True;
    HostNumbers[Free].NodeId := Node^.Id;
    HostNumbers[Free].Key := Key;
    HostNumbers[Free].Host := Result;
  end;
  ReleaseMutex(Lock);
end;

{ Host's number is no longer Node's (its last device freed). Lock held. }
procedure ForgetHostNumber(Host: LongWord);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumHostNumbers - 1 do
    if HostNumbers[Index].InUse and (HostNumbers[Index].Host = Host) then
      HostNumbers[Index].InUse := False;
end;

procedure Describe(Device: PClassDevice; var List: TClassAttributeList);
var
  Copy: TScsiDevice;
  Text: PChar;
begin
  AcquireMutex(Lock);
  Copy := PScsiDevice(Device^.ClassData)^;
  ReleaseMutex(Lock);
  AddNamedAttribute(List, 'type', Copy.DeviceType, ScsiDeviceTypeName(Copy.DeviceType));
  AddTextAttribute(List, 'vendor', @Copy.Vendor[0]);
  AddTextAttribute(List, 'model', @Copy.Model[0]);
  AddTextAttribute(List, 'rev', @Copy.Revision[0]);
  AddIntegerAttribute(List, 'scsi_level', Copy.ScsiLevel);
  AddIntegerAttribute(List, 'removable', Ord(Copy.Removable));
  if Copy.Offline then
    AddTextAttribute(List, 'state', 'offline')
  else
    AddTextAttribute(List, 'state', 'running');
  AddIntegerAttribute(List, 'iorequest_cnt', Copy.Requests);
  AddIntegerAttribute(List, 'iodone_cnt', Copy.Done);
  AddIntegerAttribute(List, 'ioerr_cnt', Copy.Errors);
  AddIntegerAttribute(List, 'retries', Copy.Retries);
  AddTextAttribute(List, 'transport', @Copy.Transport[0]);
  if Copy.LastSense.Valid then
  begin
    AddNamedAttribute(List, 'sense_key', Copy.LastSense.Key, ScsiSenseKeyName(Copy.LastSense.Key));
    AddIntegerAttribute(List, 'sense_asc', Copy.LastSense.Code);
    AddIntegerAttribute(List, 'sense_ascq', Copy.LastSense.Qualifier);
    Text := ScsiAdditionalSenseText(Copy.LastSense.Code, Copy.LastSense.Qualifier);
    if Text <> nil then
      AddTextAttribute(List, 'sense_text', Text);
  end;
end;

procedure Release(Device: PClassDevice);
begin
  AcquireMutex(Lock);
  ForgetHostNumber(PScsiDevice(Device^.ClassData)^.Host);
  ReleaseMutex(Lock);
  FreeKernelMemory(Device^.ClassData);
end;

procedure EnsureReady;
begin
  if Ready then
    Exit;
  InitializeMutex(Lock);
  Routines.Describe := @Describe;
  Routines.Release := @Release;
  Ready := True;
end;

{ An INQUIRY field: spaces at the end dropped. }
procedure TakeField(Target: PChar; Source: PByte; Count: LongInt);
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if Source[Index] in [32..126] then
      Target[Index] := Char(Source[Index])
    else
      Target[Index] := ' ';
  Target[Count] := #0;
  Index := Count - 1;
  while (Index >= 0) and (Target[Index] = ' ') do
  begin
    Target[Index] := #0;
    Dec(Index);
  end;
end;

function RegisterScsiDevice(Node: PDeviceNode; Host, Channel, Target, Lun: LongWord; Inquiry: PByte;
  InquiryLength: LongWord; Transport: PChar): PScsiDevice;
var
  Fresh: PScsiDevice;
  Name: array[0..ClassDeviceNameLength - 1] of Char;
  Claimed: Boolean;
  Device: PClassDevice;
  PreviousOwner: TLedgerOwner;
begin
  EnsureReady;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Fresh := AllocateZeroedKernelMemory(SizeOf(TScsiDevice));
  LeaveLedgerOwner(PreviousOwner);
  if Fresh = nil then
    Exit(nil);
  Fresh^.Host := Host;
  Fresh^.Channel := Channel;
  Fresh^.Target := Target;
  Fresh^.Lun := Lun;
  CopyText(@Fresh^.Transport[0], Transport, SizeOf(Fresh^.Transport));
  if (Inquiry <> nil) and (InquiryLength >= 3) then
  begin
    Fresh^.DeviceType := Inquiry[0] and $1F;
    Fresh^.Removable := (Inquiry[1] and $80) <> 0;
    { scsi_device's scsi_level: the version plus one (SCSI_2 is 3). }
    Fresh^.ScsiLevel := (Inquiry[2] and $07) + 1;
  end;
  if (Inquiry <> nil) and (InquiryLength >= 36) then
  begin
    TakeField(@Fresh^.Vendor[0], Inquiry + 8, 8);
    TakeField(@Fresh^.Model[0], Inquiry + 16, 16);
    TakeField(@Fresh^.Revision[0], Inquiry + 32, 4);
  end;
  Name[0] := #0;
  AppendDecimalText(@Name[0], SizeOf(Name), Host);
  AppendText(@Name[0], SizeOf(Name), ':');
  AppendDecimalText(@Name[0], SizeOf(Name), Channel);
  AppendText(@Name[0], SizeOf(Name), ':');
  AppendDecimalText(@Name[0], SizeOf(Name), Target);
  AppendText(@Name[0], SizeOf(Name), ':');
  AppendDecimalText(@Name[0], SizeOf(Name), Lun);
  Device := RegisterClassDevice(Node, DeviceClassScsiDevice, @Name[0], ScsiDeviceTypeName(Fresh^.DeviceType),
    @Routines, Fresh, Claimed);
  if Device = nil then
  begin
    FreeKernelMemory(Fresh);
    Exit(nil);
  end;
  Result := PScsiDevice(Device^.ClassData);
  AcquireMutex(Lock);
  if Claimed then
  begin
    { The same unit again (its node, host and address): what it says
      of itself now. }
    Result^.Offline := False;
    Result^.DeviceType := Fresh^.DeviceType;
    Result^.Removable := Fresh^.Removable;
    Result^.ScsiLevel := Fresh^.ScsiLevel;
    Result^.Vendor := Fresh^.Vendor;
    Result^.Model := Fresh^.Model;
    Result^.Revision := Fresh^.Revision;
    FreeKernelMemory(Fresh);
  end;
  Result^.Device := Device;
  ReleaseMutex(Lock);
end;

procedure UnregisterScsiDevice(Device: PScsiDevice);
begin
  if Device <> nil then
    UnregisterClassDevice(Device^.Device);
end;

procedure NoteScsiCommand(Device: PScsiDevice; Failed: Boolean);
begin
  if Device = nil then
    Exit;
  AtomicIncrement(Device^.Requests);
  AtomicIncrement(Device^.Done);
  if Failed then
    AtomicIncrement(Device^.Errors);
end;

function NoteScsiSense(Device: PScsiDevice; constref Sense: TScsiSense): TScsiAction;
begin
  Result := ScsiSenseAction(Sense, (Device <> nil) and Device^.Removable);
  if Device = nil then
    Exit;
  AcquireMutex(Lock);
  Device^.LastSense := Sense;
  if Result in [ScsiActionRetry, ScsiActionDelayedRetry] then
    Inc(Device^.Retries);
  ReleaseMutex(Lock);
end;

procedure SetScsiDeviceOffline(Device: PScsiDevice; Offline: Boolean);
begin
  if Device = nil then
    Exit;
  AcquireMutex(Lock);
  Device^.Offline := Offline;
  ReleaseMutex(Lock);
  NoteClassDeviceChanged(Device^.Device, 'state');
end;

end.
