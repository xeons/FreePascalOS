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
  USB mass storage's Bulk-Only Transport: every SCSI command goes out as
  a 31-byte command block wrapper on the bulk OUT endpoint, its data (if
  any) follows on the bulk IN or OUT endpoint, and a 13-byte status
  wrapper comes back on bulk IN. Each stage's transfer has the xHCI
  driver's deadline (5 s), so no command waits for ever.

  Within one try (Bulk-Only Transport 5.3): a stalled data stage has
  its endpoint's halt cleared and the status is still read; a stalled
  status read is cleared and read once more. A status is used only if
  Drivers.UsbStorageStatus says it may be (all of it, its signature,
  this command's tag, a residue that fits, status 0 or 1).

  A try whose transport failed (a stage that timed out or failed, a
  status that may not be used) is written to the log - the command, its
  tag and length, the stage and what went wrong - and recovered from as
  Linux's error handling climbs, the command sent again each time: first
  Bulk-Only reset recovery (the class's Bulk-Only Mass Storage Reset,
  then both bulk endpoints' halts cleared, which also starts the
  controller's side of them afresh), then (or if that recovery fails)
  the device reset on its port and set up again in place
  (Drivers.Xhci.UsbResetDevice), then the command fails. A device that
  fails two commands that way in a row is given up: its requests fail
  at once from then on (until it is plugged in again).

  So a write is never reported done unless the status of that very try
  (its tag) says it passed with nothing left over; a try cut short by a
  reset is sent again whole, to the same blocks, from the caller's
  buffer.

  A command the device fails (status 1) has its sense data read at once
  (REQUEST SENSE, as Linux's usb-storage does: the device keeps it only
  until the next command), kept in the disk record for the caller; one
  failed with a unit attention (a device says so once after a reset) or
  an aborted command is sent again, up to three times (not TEST UNIT
  READY, whose caller looks at the sense itself).

  A command that takes longer than a second is written to the log with
  its time.

  A disk driven by USB Attached SCSI (the uas driver: Drivers.UasTransport)
  goes the same way, with its own transport underneath: a try is a
  COMMAND IU and its SENSE IU, the sense data comes with the status (no
  REQUEST SENSE), and the recovery is uas's host reset alone (the device
  reset on its port, its UAS setting and streams set up again).

  The kernel option usbstoragefaults=N (for the tests) drops the status
  of the first N tries of READ commands without reading it, as if it
  had not come, so the recovery runs against a real device.
}
unit Drivers.UsbStorageTransport;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Mutex,
  Io.Manager,
  Io.BlockDevice,
  Drivers.UsbCore;

type
  TScsiCommand = array[0..15] of Byte;

  PUsbDisk = ^TUsbDisk;
  TUsbDisk = record
    Usb: PUsbDevice;
    InterfaceNumber: Byte;
    BulkIn: Byte;
    BulkOut: Byte;
    NextTag: LongWord;
    BlockSize: LongWord;
    BlockCount: QWord;
    Lock: TMutex;
    Device: PDeviceObject;
    BlockDevice: PBlockDevice;
    { Unplugged: requests fail. }
    IsGone: Boolean;
    { It failed commands even after resets: requests fail. }
    IsGivenUp: Boolean;
    { The last command's transport failed every try (not the device's
      answer): it does not answer. }
    TransportGaveUp: Boolean;
    { Commands that failed every try, in a row. }
    FailedInARow: Integer;
    { The sense data of the last command the device failed (0 if it
      could not be read). }
    SenseKey: Byte;
    SenseCode: Byte;
    SenseQualifier: Byte;
    { Its logical unit in the SCSI class (Io.ScsiDevices, a
      PScsiDevice), once INQUIRY answered. }
    Scsi: Pointer;
    { USB Attached SCSI (Drivers.UasTransport, a PUasLink): its pipes,
      streams and buffers; nil for Bulk-Only Transport. }
    Uas: Pointer;
    { What the transport's quirks tell the disk (uas_sdev_configure; all
      zero for Bulk-Only): the blocks a command at most (0: no limit of
      its own), no READ CAPACITY(16), a capacity one block too large
      (or, guessing, an odd one), no MODE SENSE for the write
      protection, a READ of block 0 before MODE SENSE. }
    MaximumBlocksPerCommand: LongWord;
    NoReadCapacity16: Boolean;
    FixCapacity: Boolean;
    GuessCapacity: Boolean;
    SkipWriteProtect: Boolean;
    ReadBeforeModeSense: Boolean;
  end;

procedure ClearCommand(out Command: TScsiCommand);

{ Runs one SCSI command: Command (CommandLength bytes), then DataLength
  bytes in (IsIn) or out of Data, then the status, recovered from and
  sent again as the unit's header says. True if the device reports
  success (status 0); Residue is then what of DataLength it did not
  move. Caller holds the disk's lock (or is the probe). }
function RunScsiCommandWithResidue(Disk: PUsbDisk; const Command: TScsiCommand; CommandLength: Byte;
  Data: Pointer; DataLength: LongWord; IsIn: Boolean; out Residue: LongWord): Boolean;
{ A command that must move all of its data (a read or write). }
function RunScsiCommand(Disk: PUsbDisk; const Command: TScsiCommand; CommandLength: Byte;
  Data: Pointer; DataLength: LongWord; IsIn: Boolean): Boolean;
{ A command whose answer may be shorter than asked: True if it
  succeeded with at least Needed bytes of it. }
function RunScsiQuery(Disk: PUsbDisk; const Command: TScsiCommand; CommandLength: Byte;
  Data: Pointer; DataLength, Needed: LongWord): Boolean;

{ Reads the kernel options (usbstoragefaults). }
procedure InitializeUsbStorageTransport;

implementation

uses
  Runtime.Memory,
  Kernel.Clock,
  Kernel.Options,
  Kernel.Scheduler,
  Io.ScsiSense,
  Io.ScsiDevices,
  Drivers.UsbStorageStatus,
  Drivers.UasProtocol,
  Drivers.UasTransport,
  Debug.Output;

const
  CommandBlockSignature = LongWord($43425355);
  CommandBlockSize = 31;
  DirectionIn = $80;
  SlowCommandMilliseconds = 1000;
  { ACTION_DELAYED_RETRY's wait ("not ready, in progress"). }
  DelayedRetryMilliseconds = 100;

type
  TCommandBlock = packed record
    Signature: LongWord;
    Tag: LongWord;
    DataLength: LongWord;
    Flags: Byte;
    LogicalUnit: Byte;
    CommandLength: Byte;
    Command: array[0..15] of Byte;
  end;

  TBulkOnlyStage = (StageCommand, StageData, StageStatus);

  { How a try went. }
  TTryOutcome = record
    { The transport worked: Verdict is the device's answer. }
    Answered: Boolean;
    Stage: TBulkOnlyStage;
    Transfer: TUsbTransferStatus;
    Verdict: TStatusVerdict;
    Tag: LongWord;
    Residue: LongWord;
  end;

var
  InjectedFaultsLeft: QWord = 0;

procedure ClearCommand(out Command: TScsiCommand);
begin
  FillMemory(@Command[0], SizeOf(Command), 0);
end;

procedure InitializeUsbStorageTransport;
var
  Count: QWord;
begin
  if GetKernelOptionNumber('usbstoragefaults', Count) then
    InjectedFaultsLeft := Count;
end;

function IsReadCommand(Operation: Byte): Boolean;
begin
  Result := (Operation = ScsiRead10) or (Operation = ScsiRead16);
end;

{ --- The log ------------------------------------------------------------------- }

procedure WriteCommand(Disk: PUsbDisk; Operation: Byte; DataLength: LongWord; IsIn: Boolean);
begin
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Disk^.Usb);
  DebugWrite(': mass storage ');
  DebugWrite(ScsiCommandName(Operation));
  if DataLength > 0 then
  begin
    DebugWrite(' of ');
    DebugWriteDecimal(DataLength);
    if IsIn then
      DebugWrite(' bytes in')
    else
      DebugWrite(' bytes out');
  end;
end;

function TransferText(Transfer: TUsbTransferStatus): PChar;
begin
  case Transfer of
    UsbTransferStalled: Result := 'stalled';
    UsbTransferTimedOut: Result := 'timed out';
    UsbTransferDone: Result := 'came short';
  else
    Result := 'failed';
  end;
end;

function StageText(Stage: TBulkOnlyStage): PChar;
begin
  case Stage of
    StageCommand: Result := 'command stage ';
    StageData: Result := 'data stage ';
  else
    Result := 'status stage ';
  end;
end;

procedure ReportFailedTry(Disk: PUsbDisk; Operation: Byte; DataLength: LongWord; IsIn: Boolean;
  const Outcome: TTryOutcome; Attempt: Integer; Step: TRecoveryStep);
begin
  DebugBeginMessage;
  WriteCommand(Disk, Operation, DataLength, IsIn);
  DebugWrite(' (tag ');
  DebugWriteDecimal(Outcome.Tag);
  DebugWrite(', try ');
  DebugWriteDecimal(Attempt);
  DebugWrite('): ');
  if (Outcome.Stage = StageStatus) and (Outcome.Transfer = UsbTransferDone) then
    DebugWrite(StatusVerdictText(Outcome.Verdict))
  else
  begin
    DebugWrite(StageText(Outcome.Stage));
    DebugWrite(TransferText(Outcome.Transfer));
  end;
  DebugWrite('; ');
  DebugWriteLine(RecoveryStepText(Step));
  DebugEndMessage;
end;

procedure ReportDisk(Disk: PUsbDisk; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Disk^.Usb);
  DebugWrite(': mass storage: ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure ReportSlowCommand(Disk: PUsbDisk; Operation: Byte; DataLength: LongWord; IsIn: Boolean;
  Milliseconds: QWord);
begin
  DebugBeginMessage;
  WriteCommand(Disk, Operation, DataLength, IsIn);
  DebugWrite(' took ');
  DebugWriteDecimal(Milliseconds);
  DebugWriteLine(' ms');
  DebugEndMessage;
end;

{ --- Recovery ---------------------------------------------------------------------- }

{ Bulk-Only reset recovery: the device's Bulk-Only state machine reset,
  then both endpoints' halts cleared (each side of each starting
  afresh). True if all three were taken. }
function ResetRecovery(Disk: PUsbDisk): Boolean;
const
  ClassToInterface = $21;
  RequestBulkOnlyReset = $FF;
var
  InCleared: Boolean;
  OutCleared: Boolean;
begin
  Result := UsbControlTransfer(Disk^.Usb, ClassToInterface, RequestBulkOnlyReset, 0, Disk^.InterfaceNumber, nil, 0);
  InCleared := UsbClearEndpointHalt(Disk^.Usb, Disk^.BulkIn);
  OutCleared := UsbClearEndpointHalt(Disk^.Usb, Disk^.BulkOut);
  Result := Result and InCleared and OutCleared;
end;

{ Climbs from Step: True if the device may be tried again (never after
  the last try, which still leaves the device reset for the next
  command). }
function Recover(Disk: PUsbDisk; Step: TRecoveryStep): Boolean;
begin
  if Disk^.IsGone or Disk^.Usb^.IsGone then
    Exit(False);
  if Disk^.Uas <> nil then
  begin
    { uas has one error handler, the host reset: the device reset and
      its UAS setting and streams set up again. }
    if Step = RecoveryGiveUp then
      Exit(False);
    Result := ResetUasLink(PUasLink(Disk^.Uas));
    if not Result then
      ReportDisk(Disk, 'the device could not be reset; its commands fail');
    Exit;
  end;
  if Step = RecoveryBulkOnlyReset then
  begin
    if ResetRecovery(Disk) then
      Exit(True);
    ReportDisk(Disk, 'Bulk-Only reset recovery failed; the device is reset on its port');
    Step := RecoveryDeviceReset;
  end;
  if Step = RecoveryGiveUp then
  begin
    { The device left in a known state for the next command. }
    ResetRecovery(Disk);
    Exit(False);
  end;
  Result := UsbResetDevice(Disk^.Usb);
  if not Result then
    ReportDisk(Disk, 'the device could not be reset; its commands fail');
end;

{ --- One try ----------------------------------------------------------------------- }

{ Reads the status wrapper; a stall is cleared and the read tried once
  more. }
procedure ReadCommandStatus(Disk: PUsbDisk; out Status: TCommandStatus; out Received: LongWord;
  var Outcome: TTryOutcome);
begin
  FillMemory(@Status, SizeOf(Status), 0);
  Outcome.Stage := StageStatus;
  Outcome.Transfer := UsbBulkTransfer(Disk^.Usb, Disk^.BulkIn, @Status, CommandStatusSize, Received);
  if Outcome.Transfer = UsbTransferStalled then
  begin
    UsbClearEndpointHalt(Disk^.Usb, Disk^.BulkIn);
    Outcome.Transfer := UsbBulkTransfer(Disk^.Usb, Disk^.BulkIn, @Status, CommandStatusSize, Received);
  end;
  if Outcome.Transfer <> UsbTransferDone then
    Received := 0;
end;

{ One try over USB Attached SCSI: the SENSE IU's status is the answer
  (its sense data kept in the link for ReadSense). }
procedure TryUasCommand(Disk: PUsbDisk; const Command: TScsiCommand; CommandLength: Byte; Data: Pointer;
  DataLength: LongWord; IsIn: Boolean; out Outcome: TTryOutcome);
var
  Link: PUasLink;
  Answer: TUasResult;
begin
  FillMemory(@Outcome, SizeOf(Outcome), 0);
  Link := PUasLink(Disk^.Uas);
  Outcome.Tag := 1;
  if ((Link^.Flags and UsFlagNoAta1x) <> 0) and ((Command[0] = ScsiAta12) or (Command[0] = ScsiAta16)) then
  begin
    { uas_queuecommand: the device's ATA pass-through is broken; the
      command fails as an invalid field in the CDB without being sent. }
    FillInvalidCdbSense(@Link^.Sense[0]);
    Link^.SenseLength := 18;
    Outcome.Answered := True;
    Outcome.Verdict := StatusFailed;
    Outcome.Residue := DataLength;
    Exit;
  end;
  RunUasCommand(Link, @Command[0], CommandLength, Data, DataLength, IsIn, Answer);
  Outcome.Stage := StageStatus;
  case Answer.Outcome of
    UasAnswered:
      begin
        Outcome.Answered := True;
        Outcome.Transfer := UsbTransferDone;
        if Answer.Status = 0 then
          Outcome.Verdict := StatusPassed
        else
          Outcome.Verdict := StatusFailed;
        Outcome.Residue := Answer.Residue;
      end;
    UasTimedOut:
      Outcome.Transfer := UsbTransferTimedOut;
  else
    Outcome.Transfer := UsbTransferFailed;
  end;
  if not Outcome.Answered then
  begin
    DebugBeginMessage;
    WriteCommand(Disk, Command[0], DataLength, IsIn);
    DebugWrite(' over UAS: ');
    DebugWriteLine(Answer.What);
    DebugEndMessage;
  end;
end;

procedure TryCommand(Disk: PUsbDisk; const Command: TScsiCommand; CommandLength: Byte; Data: Pointer;
  DataLength: LongWord; IsIn: Boolean; out Outcome: TTryOutcome);
var
  Block: TCommandBlock;
  Status: TCommandStatus;
  Transferred: LongWord;
  Received: LongWord;
  Endpoint: Byte;
  Transfer: TUsbTransferStatus;
begin
  if Disk^.Uas <> nil then
  begin
    TryUasCommand(Disk, Command, CommandLength, Data, DataLength, IsIn, Outcome);
    Exit;
  end;
  FillMemory(@Outcome, SizeOf(Outcome), 0);
  FillMemory(@Block, SizeOf(Block), 0);
  Inc(Disk^.NextTag);
  Block.Signature := CommandBlockSignature;
  Block.Tag := Disk^.NextTag;
  Block.DataLength := DataLength;
  if IsIn then
    Block.Flags := DirectionIn;
  Block.CommandLength := CommandLength;
  CopyMemory(@Block.Command[0], @Command[0], CommandLength);
  Outcome.Tag := Block.Tag;
  Outcome.Stage := StageCommand;
  Outcome.Transfer := UsbBulkTransfer(Disk^.Usb, Disk^.BulkOut, @Block, CommandBlockSize, Transferred);
  if (Outcome.Transfer <> UsbTransferDone) or (Transferred <> CommandBlockSize) then
  begin
    if Outcome.Transfer = UsbTransferDone then
      Outcome.Transfer := UsbTransferFailed;
    Exit;
  end;
  Transferred := 0;
  if DataLength > 0 then
  begin
    if IsIn then
      Endpoint := Disk^.BulkIn
    else
      Endpoint := Disk^.BulkOut;
    Outcome.Stage := StageData;
    Transfer := UsbBulkTransfer(Disk^.Usb, Endpoint, Data, DataLength, Transferred);
    Outcome.Transfer := Transfer;
    if Transfer = UsbTransferStalled then
      { The device ends the data stage early: its status still follows. }
      UsbClearEndpointHalt(Disk^.Usb, Endpoint)
    else if Transfer <> UsbTransferDone then
      Exit;
  end;
  if IsReadCommand(Command[0]) and (InjectedFaultsLeft > 0) then
  begin
    { For the tests: the status taken as never come. }
    Dec(InjectedFaultsLeft);
    Outcome.Stage := StageStatus;
    Outcome.Transfer := UsbTransferTimedOut;
    Exit;
  end;
  ReadCommandStatus(Disk, Status, Received, Outcome);
  if Outcome.Transfer <> UsbTransferDone then
    Exit;
  Outcome.Verdict := JudgeCommandStatus(Status, Received, Block.Tag, DataLength);
  if StatusNeedsRecovery(Outcome.Verdict) then
    Exit;
  Outcome.Answered := True;
  Outcome.Residue := CommandResidue(Status.Residue, DataLength, Transferred);
end;

{ --- Commands with recovery ---------------------------------------------------------- }

{ Tries the command until its transport works (recovering in between,
  at most TransportAttempts tries). True if the device answered;
  Outcome is its answer. }
function SendCommand(Disk: PUsbDisk; const Command: TScsiCommand; CommandLength: Byte; Data: Pointer;
  DataLength: LongWord; IsIn: Boolean; out Outcome: TTryOutcome): Boolean;
var
  Attempt: Integer;
  Step: TRecoveryStep;
  Started: QWord;
  Elapsed: QWord;
begin
  FillMemory(@Outcome, SizeOf(Outcome), 0);
  Result := False;
  for Attempt := 1 to TransportAttempts do
  begin
    if Disk^.IsGone or Disk^.IsGivenUp or Disk^.Usb^.IsGone then
      Exit(False);
    Started := UptimeMilliseconds;
    TryCommand(Disk, Command, CommandLength, Data, DataLength, IsIn, Outcome);
    Elapsed := UptimeMilliseconds - Started;
    if Elapsed > SlowCommandMilliseconds then
      ReportSlowCommand(Disk, Command[0], DataLength, IsIn, Elapsed);
    if Outcome.Answered then
      Exit(True);
    if Disk^.IsGone or Disk^.Usb^.IsGone then
      Exit(False);
    Step := RecoveryAfterFailedAttempt(Attempt);
    ReportFailedTry(Disk, Command[0], DataLength, IsIn, Outcome, Attempt, Step);
    if not Recover(Disk, Step) then
      Exit(False);
  end;
end;

{ After a command the device failed: its sense data, kept in the disk
  record (zeros if it could not be read). }
procedure ReadSense(Disk: PUsbDisk; out Decoded: TScsiSense);
var
  Command: TScsiCommand;
  Sense: array[0..17] of Byte;
  Outcome: TTryOutcome;
begin
  DecodeScsiSense(nil, 0, Decoded);
  Disk^.SenseKey := 0;
  Disk^.SenseCode := 0;
  Disk^.SenseQualifier := 0;
  if Disk^.Uas <> nil then
  begin
    { The SENSE IU brought it (uas_sense). }
    if not DecodeScsiSense(@PUasLink(Disk^.Uas)^.Sense[0], PUasLink(Disk^.Uas)^.SenseLength, Decoded) then
      Exit;
    Disk^.SenseKey := Decoded.Key;
    Disk^.SenseCode := Decoded.Code;
    Disk^.SenseQualifier := Decoded.Qualifier;
    Exit;
  end;
  ClearCommand(Command);
  Command[0] := ScsiRequestSense;
  Command[4] := SizeOf(Sense);
  FillMemory(@Sense[0], SizeOf(Sense), 0);
  if not SendCommand(Disk, Command, 6, @Sense[0], SizeOf(Sense), True, Outcome) or
     (Outcome.Verdict <> StatusPassed) then
    Exit;
  { Fixed or descriptor format (scsi_normalize_sense). }
  if not DecodeScsiSense(@Sense[0], SizeOf(Sense) - Outcome.Residue, Decoded) then
    Exit;
  Disk^.SenseKey := Decoded.Key;
  Disk^.SenseCode := Decoded.Code;
  Disk^.SenseQualifier := Decoded.Qualifier;
end;

function RunScsiCommandWithResidue(Disk: PUsbDisk; const Command: TScsiCommand; CommandLength: Byte;
  Data: Pointer; DataLength: LongWord; IsIn: Boolean; out Residue: LongWord): Boolean;
var
  Outcome: TTryOutcome;
  Retried: Integer;
  Sense: TScsiSense;
  Action: TScsiAction;
begin
  Residue := DataLength;
  Disk^.TransportGaveUp := False;
  Retried := 0;
  while True do
  begin
    if not SendCommand(Disk, Command, CommandLength, Data, DataLength, IsIn, Outcome) then
    begin
      Disk^.TransportGaveUp := True;
      if Disk^.IsGone or Disk^.IsGivenUp or Disk^.Usb^.IsGone then
        Exit(False);
      Inc(Disk^.FailedInARow);
      if Disk^.FailedInARow >= FailedCommandsBeforeGivingUp then
      begin
        Disk^.IsGivenUp := True;
        ReportDisk(Disk, 'it fails its commands even after resets: given up until it is plugged in again');
      end;
      NoteScsiCommand(PScsiDevice(Disk^.Scsi), True);
      Exit(False);
    end;
    Disk^.FailedInARow := 0;
    Residue := Outcome.Residue;
    if Outcome.Verdict = StatusPassed then
    begin
      NoteScsiCommand(PScsiDevice(Disk^.Scsi), False);
      Exit(True);
    end;
    { Failed by the device: its sense, and what the midlayer's rules
      make of it (Io.ScsiSense). }
    if Command[0] = ScsiRequestSense then
      Exit(False);
    ReadSense(Disk, Sense);
    Action := NoteScsiSense(PScsiDevice(Disk^.Scsi), Sense);
    { scsi_check_sense: a TEST UNIT READY's answer is its caller's. }
    if Command[0] = ScsiTestUnitReady then
      Exit(False);
    case Action of
      ScsiActionSucceed:
        begin
          NoteScsiCommand(PScsiDevice(Disk^.Scsi), False);
          Exit(True);
        end;
      ScsiActionRetry, ScsiActionDelayedRetry:
        if Retried >= SenseRetries then
        begin
          NoteScsiCommand(PScsiDevice(Disk^.Scsi), True);
          Exit(False);
        end;
    else
      begin
        NoteScsiCommand(PScsiDevice(Disk^.Scsi), True);
        Exit(False);
      end;
    end;
    if Action = ScsiActionDelayedRetry then
      SleepMilliseconds(DelayedRetryMilliseconds);
    Inc(Retried);
  end;
end;

function RunScsiCommand(Disk: PUsbDisk; const Command: TScsiCommand; CommandLength: Byte;
  Data: Pointer; DataLength: LongWord; IsIn: Boolean): Boolean;
var
  Residue: LongWord;
begin
  Result := RunScsiCommandWithResidue(Disk, Command, CommandLength, Data, DataLength, IsIn, Residue) and
    (Residue = 0);
end;

function RunScsiQuery(Disk: PUsbDisk; const Command: TScsiCommand; CommandLength: Byte;
  Data: Pointer; DataLength, Needed: LongWord): Boolean;
var
  Residue: LongWord;
begin
  FillMemory(Data, DataLength, 0);
  Result := RunScsiCommandWithResidue(Disk, Command, CommandLength, Data, DataLength, True, Residue) and
    (DataLength - Residue >= Needed);
end;

end.
