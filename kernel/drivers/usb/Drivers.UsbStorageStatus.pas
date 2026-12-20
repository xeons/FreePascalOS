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
  USB mass storage's decisions, kept apart from the hardware so the
  host test (tools/UsbDescriptorTest) can check them:

  - whether a Bulk-Only command status wrapper may be used (Bulk-Only
    Transport 6.3): all 13 bytes came, its signature, the tag of the
    command it answers, a residue no larger than the data asked for,
    and a status of 0 (passed) or 1 (failed); a phase error (2) or
    anything else calls for reset recovery;
  - the residue a command is taken to have left: the larger of what
    the status says and what the data stage did not move (some devices
    say 0 after a short data stage);
  - what follows a command whose transport failed (a stage that timed
    out or failed, or a status that may not be used), as Linux's error
    handling climbs: the first time a Bulk-Only reset recovery (the
    class's reset, both bulk endpoints' halts cleared), the second time
    the device reset on its port and set up again, the third time the
    command fails; and a device that fails a command that way twice in
    a row (nothing working in between) is given up;
  - which sense data makes a failed command worth sending again (a unit
    attention, which a device says once after a reset, and an aborted
    command), and how often;
  - the names of the SCSI commands, for the log.
}
unit Drivers.UsbStorageStatus;

{$mode objfpc}

interface

const
  CommandStatusSignature = LongWord($53425355);
  CommandStatusSize = 13;

  { Tries of one command whose transport failed (recovered from in
    between), and of one that a device answered with a unit attention
    or an aborted command. }
  TransportAttempts = 3;
  SenseRetries = 3;
  { Commands that failed every try in a row before the device is given
    up. }
  FailedCommandsBeforeGivingUp = 2;

  SenseKeyNotReady = $02;
  SenseKeyUnitAttention = $06;
  SenseKeyAbortedCommand = $0B;

  ScsiTestUnitReady = $00;
  ScsiRequestSense = $03;
  ScsiInquiry = $12;
  ScsiModeSense6 = $1A;
  ScsiStartStopUnit = $1B;
  ScsiReadCapacity10 = $25;
  ScsiRead10 = $28;
  ScsiWrite10 = $2A;
  ScsiSynchronizeCache10 = $35;
  ScsiRead16 = $88;
  ScsiWrite16 = $8A;
  ScsiServiceActionIn16 = $9E;

type
  TCommandStatus = packed record
    Signature: LongWord;
    Tag: LongWord;
    Residue: LongWord;
    Status: Byte;
  end;

  TStatusVerdict = (
    { Passed (0) or failed (1): the device's answer. }
    StatusPassed,
    StatusFailed,
    { Not to be used: reset recovery. }
    StatusShort,
    StatusBadSignature,
    StatusWrongTag,
    StatusResidueTooLarge,
    StatusPhaseError);

  TRecoveryStep = (
    RecoveryBulkOnlyReset,
    RecoveryDeviceReset,
    RecoveryGiveUp);

{ What the status wrapper Status (Received bytes of it came) says of the
  command tagged Tag that asked for DataLength bytes. }
function JudgeCommandStatus(const Status: TCommandStatus; Received, Tag, DataLength: LongWord): TStatusVerdict;
{ True for the verdicts that call for reset recovery. }
function StatusNeedsRecovery(Verdict: TStatusVerdict): Boolean;
{ The residue taken: the larger of the status' and what the data stage
  left (DataLength less Transferred). }
function CommandResidue(StatusResidue, DataLength, Transferred: LongWord): LongWord;
{ What to do after try Attempt (from 1) of a command failed in its
  transport. }
function RecoveryAfterFailedAttempt(Attempt: Integer): TRecoveryStep;
{ True if a command the device failed with this sense data is sent
  again (Retried times so far). }
function SenseCallsForRetry(Key: Byte; Retried: Integer): Boolean;

function ScsiCommandName(Operation: Byte): PChar;
function StatusVerdictText(Verdict: TStatusVerdict): PChar;
function RecoveryStepText(Step: TRecoveryStep): PChar;

implementation

function JudgeCommandStatus(const Status: TCommandStatus; Received, Tag, DataLength: LongWord): TStatusVerdict;
begin
  if Received < CommandStatusSize then
    Exit(StatusShort);
  if Status.Signature <> CommandStatusSignature then
    Exit(StatusBadSignature);
  if Status.Tag <> Tag then
    Exit(StatusWrongTag);
  if Status.Residue > DataLength then
    Exit(StatusResidueTooLarge);
  case Status.Status of
    0: Result := StatusPassed;
    1: Result := StatusFailed;
  else
    Result := StatusPhaseError;
  end;
end;

function StatusNeedsRecovery(Verdict: TStatusVerdict): Boolean;
begin
  Result := not (Verdict in [StatusPassed, StatusFailed]);
end;

function CommandResidue(StatusResidue, DataLength, Transferred: LongWord): LongWord;
begin
  Result := StatusResidue;
  if Transferred > DataLength then
    Transferred := DataLength;
  if DataLength - Transferred > Result then
    Result := DataLength - Transferred;
end;

function RecoveryAfterFailedAttempt(Attempt: Integer): TRecoveryStep;
begin
  if Attempt <= 1 then
    Result := RecoveryBulkOnlyReset
  else if Attempt < TransportAttempts then
    Result := RecoveryDeviceReset
  else
    Result := RecoveryGiveUp;
end;

function SenseCallsForRetry(Key: Byte; Retried: Integer): Boolean;
begin
  Result := ((Key = SenseKeyUnitAttention) or (Key = SenseKeyAbortedCommand)) and (Retried < SenseRetries);
end;

function ScsiCommandName(Operation: Byte): PChar;
begin
  case Operation of
    ScsiTestUnitReady: Result := 'TEST UNIT READY';
    ScsiRequestSense: Result := 'REQUEST SENSE';
    ScsiInquiry: Result := 'INQUIRY';
    ScsiModeSense6: Result := 'MODE SENSE(6)';
    ScsiStartStopUnit: Result := 'START STOP UNIT';
    ScsiReadCapacity10: Result := 'READ CAPACITY(10)';
    ScsiRead10: Result := 'READ(10)';
    ScsiWrite10: Result := 'WRITE(10)';
    ScsiSynchronizeCache10: Result := 'SYNCHRONIZE CACHE(10)';
    ScsiRead16: Result := 'READ(16)';
    ScsiWrite16: Result := 'WRITE(16)';
    ScsiServiceActionIn16: Result := 'READ CAPACITY(16)';
  else
    Result := 'SCSI command';
  end;
end;

function StatusVerdictText(Verdict: TStatusVerdict): PChar;
begin
  case Verdict of
    StatusPassed: Result := 'passed';
    StatusFailed: Result := 'failed';
    StatusShort: Result := 'the status came short or not at all';
    StatusBadSignature: Result := 'the status has no status signature';
    StatusWrongTag: Result := 'the status is another command''s (its tag)';
    StatusResidueTooLarge: Result := 'the status says more is left than was asked for';
  else
    Result := 'the status says phase error';
  end;
end;

function RecoveryStepText(Step: TRecoveryStep): PChar;
begin
  case Step of
    RecoveryBulkOnlyReset: Result := 'Bulk-Only reset recovery, then the command again';
    RecoveryDeviceReset: Result := 'the device reset on its port, then the command again';
  else
    Result := 'Bulk-Only reset recovery, and the command fails';
  end;
end;

end.
