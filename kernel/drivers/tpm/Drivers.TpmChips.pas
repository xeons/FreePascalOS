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
  TPM chips (Linux 7.3.7's tpm-chip.c, tpm-interface.c, tpm-dev.c and
  tpm-dev-common.c) over a transport driver's routines
  (Drivers.TpmTransport):

  - Registering (tpm_chip_register): the chip bootstrapped (started,
    tpm2_auto_startup, the PCR banks, stopped), then its random number
    generator "tpm-rng-N" as an entropy source unless the chip is in
    field upgrade mode or the driver turned it off (TPM2_GetRandom, at
    most 128 bytes a read: tpm_hwrng_read), then the character device
    tpmN.
  - Every use takes the chip's mutex and starts it (tpm_try_get_ops),
    refused while suspended, and stops it after (tpm_put_ops).
  - /dev/tpmN (tpm-dev.c): one open at a time; a write is one whole
    command (at most 4096 bytes, at least 6 and its header's length)
    sent at once, refused while an answer is unread (EBUSY), then the
    answer read in parts; a failed chip start is EPIPE. No resource
    manager (tpmrm) and no non-blocking writes.
  - Suspend (tpm_pm_suspend): TPM2_Shutdown(STATE), errors ignored
    ("Ignoring error"); resume clears the suspended state (for TIS
    after starting the chip: tpm_tis_resume). Unregistering
    (tpm_del_char_device, tpm_class_shutdown): TPM2_Shutdown(CLEAR).
  - An answer left unread 120 s is dropped (user_read_timer); write
    errors are tpm_dev_transmit's errno values.
  - Properties of the node: tpm.version 2, tpm.manufacturer (the four
    characters of TPM_PT_MANUFACTURER), tpm.firmware-version
    (TPM_PT_FIRMWARE_VERSION_1 and _2), tpm.pcr-banks, tpm.commands,
    tpm.firmware-upgrade.

  No event log, IMA, PPI or HMAC sessions.
}
unit Drivers.TpmChips;

{$mode objfpc}

interface

uses
  Kernel.Mutex,
  Io.Manager,
  Io.DeviceNodes,
  Io.EntropySources,
  Firmware.TpmCommands,
  Drivers.TpmTransport;

type
  PTpmChip = ^TTpmChip;
  TTpmChip = record
    Number: Integer;
    Node: PDeviceNode;
    Tag: array[0..15] of Char;
    Name: array[0..15] of Char;
    Transport: TTpmTransport;
    Lock: TMutex;
    Suspended: Boolean;
    Gone: Boolean;
    Entropy: PEntropySource;
    Device: PDeviceObject;
    { /dev/tpmN's command and answer. }
    FileBuffer: TTpmBuffer;
    ResponseLength: LongWord;
    ResponseOffset: LongWord;
    ResponseRead: Boolean;
    { When the answer came (tpm_common_write's user_read_timer). }
    ResponseTime: QWord;
    { tpm_tis_resume: the chip started and stopped before commands are
      let through again. }
    StartOnResume: Boolean;
  end;

{ Bootstraps and registers a chip of Operations over Context; Tag names
  the driver in the log. nil and Status an error when it fails.
  Passive level. }
function RegisterTpmChip(Node: PDeviceNode; Tag: PChar; constref Operations: TTpmTransportOperations;
  Context: Pointer; RandomDisabled: Boolean; out Status: LongInt): PTpmChip;
{ tpm_chip_unregister: TPM2_Shutdown(CLEAR) first (tpm_del_char_device,
  and tpm_class_shutdown when the machine goes down). }
procedure UnregisterTpmChip(Chip: PTpmChip);
{ After RegisterTpmChip: resume starts and stops the chip first
  (tpm_tis_resume). }
procedure SetTpmChipStartOnResume(Chip: PTpmChip; Value: Boolean);
{ The transport (its log routine's Context is the driver's). }
function TpmChipTransport(Chip: PTpmChip): PTpmTransport;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Kernel.Clock,
  Kernel.Scheduler,
  Memory.KernelHeap,
  Io.PowerManagement,
  Debug.Output;

const
  MaximumChips = 4;
  { tpm_common_write's user_read_timer: an answer not read in 120 s is
    dropped. }
  UnreadAnswerMilliseconds = 120000;


var
  Chips: array[0..MaximumChips - 1] of PTpmChip;
  DeviceDriver: PDriverObject;

procedure CopyText(Destination: PChar; Capacity: Integer; Source: PChar);
var
  Index: Integer;
begin
  Index := 0;
  while (Source <> nil) and (Source[Index] <> #0) and (Index < Capacity - 1) do
  begin
    Destination[Index] := Source[Index];
    Inc(Index);
  end;
  Destination[Index] := #0;
end;

procedure LogChip(Context: Pointer; Text: PChar; HasNumber: Boolean; Number: Int64);
var
  Chip: PTpmChip;
begin
  Chip := PTpmChip(Context);
  DebugBeginMessage;
  DebugWriteTag(@Chip^.Tag[0]);
  DebugWrite(Text);
  if HasNumber then
  begin
    DebugWrite(' ');
    DebugWriteSignedDecimal(Number);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

function Clock: QWord;
begin
  Result := UptimeMilliseconds;
end;

procedure Pause(Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

{ tpm_try_get_ops. }
function GetOperations(Chip: PTpmChip): LongInt;
begin
  AcquireMutex(Chip^.Lock);
  if Chip^.Gone or Chip^.Suspended then
  begin
    ReleaseMutex(Chip^.Lock);
    Exit(TpmErrorIo);
  end;
  Result := TpmStartChip(Chip^.Transport);
  if Result <> 0 then
    ReleaseMutex(Chip^.Lock);
end;

procedure PutOperations(Chip: PTpmChip);
begin
  TpmStopChip(Chip^.Transport);
  ReleaseMutex(Chip^.Lock);
end;

function TpmChipTransport(Chip: PTpmChip): PTpmTransport;
begin
  Result := @Chip^.Transport;
end;

{ tpm_hwrng_read. }
function ReadChipRandom(Context: Pointer; Buffer: PByte; Capacity: LongWord; Wait: Boolean): LongInt;
var
  Chip: PTpmChip;
begin
  Chip := PTpmChip(Context);
  if Capacity > TpmMaximumRandomBytes then
    Capacity := TpmMaximumRandomBytes;
  if Capacity = 0 then
    Exit(0);
  Result := GetOperations(Chip);
  if Result <> 0 then
    Exit;
  Result := TpmGetRandom(Chip^.Transport, Buffer, Capacity);
  PutOperations(Chip);
end;

procedure SuspendChip(Context: Pointer);
var
  Chip: PTpmChip;
  Status: LongInt;
begin
  Chip := PTpmChip(Context);
  Status := GetOperations(Chip);
  if Status <> 0 then
  begin
    Chip^.Suspended := True;
    LogChip(Chip, 'Ignoring error while suspending:', True, Status);
    Exit;
  end;
  TpmShutdown(Chip^.Transport, TpmStartupState);
  Chip^.Suspended := True;
  PutOperations(Chip);
end;

procedure ResumeChip(Context: Pointer);
var
  Chip: PTpmChip;
  Status: LongInt;
begin
  Chip := PTpmChip(Context);
  if Chip^.StartOnResume then
  begin
    { tpm_tis_resume: a chip that does not start stays suspended, as
      tpm_pm_resume is not reached. }
    AcquireMutex(Chip^.Lock);
    Status := TpmStartChip(Chip^.Transport);
    if Status = 0 then
      TpmStopChip(Chip^.Transport);
    ReleaseMutex(Chip^.Lock);
    if Status <> 0 then
      Exit;
  end;
  Chip^.Suspended := False;
end;

procedure SetTpmChipStartOnResume(Chip: PTpmChip; Value: Boolean);
begin
  if Chip <> nil then
    Chip^.StartOnResume := Value;
end;

{ tpm_timeout_work, run when the answer is next looked at. }
procedure DropStaleAnswer(Chip: PTpmChip);
begin
  if (Chip^.ResponseLength <> 0) and (UptimeMilliseconds - Chip^.ResponseTime >= UnreadAnswerMilliseconds) then
  begin
    LogChip(Chip, 'TPM user space timeout is deprecated', False, 0);
    Chip^.ResponseRead := True;
    Chip^.ResponseLength := 0;
    Chip^.ResponseOffset := 0;
    ZeroMemory(@Chip^.FileBuffer.Data[0], SizeOf(Chip^.FileBuffer.Data));
  end;
end;

function ChipOf(Device: PDeviceObject): PTpmChip;
begin
  Result := PTpmChip(Device^.Extension);
end;

function OpenTpmDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Chip: PTpmChip;
begin
  Chip := ChipOf(Device);
  if (Chip = nil) or Chip^.Gone then
    Exit(ErrorNoDevice);
  AcquireMutex(Chip^.Lock);
  Chip^.ResponseLength := 0;
  Chip^.ResponseOffset := 0;
  Chip^.ResponseRead := True;
  ReleaseMutex(Chip^.Lock);
  Result := ErrorNone;
end;

{ tpm_common_write. }
function WriteTpmDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Chip: PTpmChip;
  Length: LongInt;
  Size: QWord;
begin
  Chip := ChipOf(Device);
  if (Chip = nil) or Chip^.Gone then
    Exit(ErrorNoDevice);
  Size := Request.Length;
  if Size > TpmBufferSize then
    Exit(ErrorArgumentListTooLong);
  AcquireMutex(Chip^.Lock);
  DropStaleAnswer(Chip);
  if not Chip^.ResponseRead and (Chip^.ResponseLength <> 0) then
  begin
    ReleaseMutex(Chip^.Lock);
    Exit(ErrorBusy);
  end;
  CopyMemory(@Chip^.FileBuffer.Data[0], Request.Buffer, Size);
  Chip^.FileBuffer.Length := LongWord(Size);
  if (Size < 6) or (Size < TpmBufferLength(Chip^.FileBuffer)) then
  begin
    ReleaseMutex(Chip^.Lock);
    Exit(ErrorInvalidArgument);
  end;
  Chip^.ResponseLength := 0;
  Chip^.ResponseOffset := 0;
  Chip^.ResponseRead := False;
  if Chip^.Suspended or (TpmStartChip(Chip^.Transport) <> 0) then
  begin
    ReleaseMutex(Chip^.Lock);
    Exit(ErrorBrokenPipe);
  end;
  Length := TpmTransmit(Chip^.Transport, Chip^.FileBuffer);
  TpmStopChip(Chip^.Transport);
  if Length > 0 then
  begin
    Chip^.ResponseLength := LongWord(Length);
    Chip^.ResponseTime := UptimeMilliseconds;
    Request.Information := Int64(Size);
    Result := ErrorNone;
  end
  { tpm_dev_transmit's error as it is (ETIME, ECANCELED, EFAULT...). }
  else if Length < 0 then
    Result := -Length
  else
    Result := ErrorNone;
  ReleaseMutex(Chip^.Lock);
end;

{ tpm_common_read. }
function ReadTpmDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Chip: PTpmChip;
  Count: LongWord;
begin
  Chip := ChipOf(Device);
  Request.Information := 0;
  if (Chip = nil) or Chip^.Gone then
    Exit(ErrorNoDevice);
  if Request.Length = 0 then
    Exit(ErrorNone);
  AcquireMutex(Chip^.Lock);
  DropStaleAnswer(Chip);
  if Chip^.ResponseLength <> 0 then
  begin
    Chip^.ResponseRead := True;
    Count := Chip^.ResponseLength;
    if Request.Length < Count then
      Count := LongWord(Request.Length);
    CopyMemory(Request.Buffer, @Chip^.FileBuffer.Data[Chip^.ResponseOffset], Count);
    ZeroMemory(@Chip^.FileBuffer.Data[Chip^.ResponseOffset], Count);
    Inc(Chip^.ResponseOffset, Count);
    Dec(Chip^.ResponseLength, Count);
    Request.Information := Count;
  end;
  if Chip^.ResponseLength = 0 then
    Chip^.ResponseOffset := 0;
  ReleaseMutex(Chip^.Lock);
  Result := ErrorNone;
end;

function CreateChipDevice(Chip: PTpmChip): Boolean;
const
  OwnerReadWrite = $180;
var
  Dispatch: TDispatchTable;
begin
  if DeviceDriver = nil then
  begin
    ZeroMemory(@Dispatch, SizeOf(Dispatch));
    Dispatch[IoFunctionOpen] := @OpenTpmDevice;
    Dispatch[IoFunctionRead] := @ReadTpmDevice;
    Dispatch[IoFunctionWrite] := @WriteTpmDevice;
    DeviceDriver := CreateDriver('tpm', Dispatch);
    if DeviceDriver = nil then
      Exit(False);
  end;
  Chip^.Device := CreateDevice(DeviceDriver, @Chip^.Name[0], DeviceKindCharacter, OwnerReadWrite, 0);
  if Chip^.Device = nil then
    Exit(False);
  Chip^.Device^.Extension := Chip;
  Chip^.Device^.IsExclusive := True;
  Result := True;
end;

procedure AppendDecimal(Text: PChar; var Length: Integer; Value: LongWord);
var
  Digits: array[0..9] of Char;
  Count: Integer;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  while Count > 0 do
  begin
    Dec(Count);
    Text[Length] := Digits[Count];
    Inc(Length);
  end;
end;

{ The node's properties and the log line (with the chip started). }
procedure DescribeChip(Chip: PTpmChip);
var
  Manufacturer, Version1, Version2: LongWord;
  Text: array[0..31] of Char;
  Length, Index: Integer;
  HasManufacturer, HasVersion: Boolean;
begin
  HasManufacturer := TpmReadProperty(Chip^.Transport, TpmPropertyManufacturer, Manufacturer, nil) = 0;
  HasVersion := (TpmReadProperty(Chip^.Transport, TpmPropertyFirmwareVersion1, Version1, nil) = 0) and
    (TpmReadProperty(Chip^.Transport, TpmPropertyFirmwareVersion2, Version2, nil) = 0);
  if Chip^.Node = nil then
    Exit;
  SetNodeIntegerProperty(Chip^.Node, 'tpm.version', 2);
  SetNodeIntegerProperty(Chip^.Node, 'tpm.pcr-banks', Chip^.Transport.Banks.Count);
  SetNodeIntegerProperty(Chip^.Node, 'tpm.commands', Chip^.Transport.CommandCount);
  SetNodeIntegerProperty(Chip^.Node, 'tpm.firmware-upgrade', Ord(Chip^.Transport.FirmwareUpgrade));
  if HasManufacturer then
  begin
    Length := 0;
    for Index := 3 downto 0 do
    begin
      Text[Length] := Char((Manufacturer shr (8 * Index)) and $FF);
      if (Text[Length] >= ' ') and (Text[Length] <= '~') then
        Inc(Length);
    end;
    Text[Length] := #0;
    SetNodeTextProperty(Chip^.Node, 'tpm.manufacturer', @Text[0]);
  end;
  if HasVersion then
  begin
    { As tpm2-tools shows it: the two halves of each word. }
    Length := 0;
    AppendDecimal(@Text[0], Length, Version1 shr 16);
    Text[Length] := '.';
    Inc(Length);
    AppendDecimal(@Text[0], Length, Version1 and $FFFF);
    Text[Length] := '.';
    Inc(Length);
    AppendDecimal(@Text[0], Length, Version2 shr 16);
    Text[Length] := '.';
    Inc(Length);
    AppendDecimal(@Text[0], Length, Version2 and $FFFF);
    Text[Length] := #0;
    SetNodeTextProperty(Chip^.Node, 'tpm.firmware-version', @Text[0]);
  end;
end;

procedure LogRegistered(Chip: PTpmChip);
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag(@Chip^.Tag[0]);
  DebugWrite(@Chip^.Name[0]);
  DebugWrite(': TPM 2.0, ');
  DebugWriteDecimal(Chip^.Transport.CommandCount);
  DebugWrite(' commands, PCR banks');
  for Index := 0 to Chip^.Transport.Banks.Count - 1 do
  begin
    DebugWrite(' 0x');
    DebugWriteHex(Chip^.Transport.Banks.Banks[Index].Algorithm, 4);
    DebugWrite('/');
    DebugWriteDecimal(Chip^.Transport.Banks.Banks[Index].DigestBytes);
  end;
  if Chip^.Transport.FirmwareUpgrade then
    DebugWrite(', firmware upgrade mode');
  if Chip^.Entropy <> nil then
    DebugWrite(', random numbers as tpm-rng-');
  if Chip^.Entropy <> nil then
    DebugWriteDecimal(Chip^.Number);
  DebugWriteLine('');
  DebugEndMessage;
end;

function RegisterTpmChip(Node: PDeviceNode; Tag: PChar; constref Operations: TTpmTransportOperations;
  Context: Pointer; RandomDisabled: Boolean; out Status: LongInt): PTpmChip;
var
  Chip: PTpmChip;
  Number, Length: Integer;
  RandomName: array[0..15] of Char;
begin
  Result := nil;
  Status := TpmErrorNoMemory;
  Number := 0;
  while (Number < MaximumChips) and (Chips[Number] <> nil) do
    Inc(Number);
  if Number = MaximumChips then
    Exit;
  Chip := PTpmChip(AllocateZeroedKernelMemory(SizeOf(TTpmChip)));
  if Chip = nil then
    Exit;
  Chip^.Number := Number;
  Chip^.Node := Node;
  CopyText(@Chip^.Tag[0], SizeOf(Chip^.Tag), Tag);
  CopyText(@Chip^.Name[0], SizeOf(Chip^.Name), 'tpm');
  Chip^.Name[3] := Char(Ord('0') + Number);
  Chip^.Name[4] := #0;
  InitializeMutex(Chip^.Lock);
  InitializeTpmTransport(Chip^.Transport, Operations, Context, @Clock, @Pause, @LogChip);
  { The transport's own messages carry the chip's tag. }
  Chip^.Transport.Context := Context;
  AcquireMutex(Chip^.Lock);
  Status := TpmBootstrap(Chip^.Transport);
  if (Status = 0) and (TpmStartChip(Chip^.Transport) = 0) then
  begin
    DescribeChip(Chip);
    TpmStopChip(Chip^.Transport);
  end;
  ReleaseMutex(Chip^.Lock);
  if Status <> 0 then
  begin
    FreeKernelMemory(Chip);
    Exit;
  end;
  if not RandomDisabled and not Chip^.Transport.FirmwareUpgrade then
  begin
    CopyText(@RandomName[0], SizeOf(RandomName), 'tpm-rng-');
    Length := 8;
    RandomName[Length] := Char(Ord('0') + Number);
    RandomName[Length + 1] := #0;
    Chip^.Entropy := RegisterEntropySource(Node, @RandomName[0], 0, @ReadChipRandom, Chip);
    if Chip^.Entropy = nil then
    begin
      Status := TpmErrorNoMemory;
      FreeKernelMemory(Chip);
      Exit;
    end;
  end;
  if not CreateChipDevice(Chip) then
  begin
    if Chip^.Entropy <> nil then
      UnregisterEntropySource(Chip^.Entropy);
    Status := TpmErrorNoMemory;
    FreeKernelMemory(Chip);
    Exit;
  end;
  RegisterPowerHandler(@Chip^.Name[0], PowerStageDevices, @SuspendChip, @ResumeChip, Chip);
  Chips[Number] := Chip;
  LogRegistered(Chip);
  Status := 0;
  Result := Chip;
end;

procedure UnregisterTpmChip(Chip: PTpmChip);
begin
  if Chip = nil then
    Exit;
  UnregisterPowerHandlersWith(Chip);
  if Chip^.Entropy <> nil then
    UnregisterEntropySource(Chip^.Entropy);
  Chip^.Entropy := nil;
  AcquireMutex(Chip^.Lock);
  if TpmStartChip(Chip^.Transport) = 0 then
  begin
    TpmShutdown(Chip^.Transport, TpmStartupClear);
    TpmStopChip(Chip^.Transport);
  end;
  Chip^.Gone := True;
  ReleaseMutex(Chip^.Lock);
  { The device object stays (devices are not freed); it answers
    ENODEV from now on, and so does its chip record. }
  if Chip^.Device <> nil then
    UnlistDevice(Chip^.Device);
  Chips[Chip^.Number] := nil;
end;

end.
