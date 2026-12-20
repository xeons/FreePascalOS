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
  USB mass storage's decisions (Drivers.UsbStorageStatus): which status
  wrappers may be used (a short one, another command's, one with a
  residue larger than asked or a phase error call for reset recovery,
  so a write is only done when its own status says so), the residue
  taken after a short data stage, the recovery ladder of a command whose
  transport fails (reset recovery, device reset, then the command
  fails: three tries), and which sense data sends a command again.
}
unit UsbStorageStatusTests;

{$mode objfpc}

interface

procedure TestUsbStorageStatus;

implementation

uses
  Drivers.UsbStorageStatus,
  UsbTestChecks;

function MakeStatus(Signature, Tag, Residue: LongWord; Status: Byte): TCommandStatus;
begin
  Result.Signature := Signature;
  Result.Tag := Tag;
  Result.Residue := Residue;
  Result.Status := Status;
end;

procedure TestVerdicts;
begin
  Check(SizeOf(TCommandStatus) = CommandStatusSize, 'a status wrapper is 13 bytes');
  Check(JudgeCommandStatus(MakeStatus(CommandStatusSignature, 7, 0, 0), 13, 7, 512) = StatusPassed,
    'a status of the command, passed');
  Check(JudgeCommandStatus(MakeStatus(CommandStatusSignature, 7, 512, 1), 13, 7, 512) = StatusFailed,
    'a status of the command, failed, all of it left');
  Check(JudgeCommandStatus(MakeStatus(CommandStatusSignature, 7, 0, 0), 12, 7, 512) = StatusShort,
    'twelve bytes are no status');
  Check(JudgeCommandStatus(MakeStatus(CommandStatusSignature, 7, 0, 0), 0, 7, 512) = StatusShort,
    'nothing is no status');
  Check(JudgeCommandStatus(MakeStatus($43425355, 7, 0, 0), 13, 7, 512) = StatusBadSignature,
    'a command block wrapper read back is no status');
  Check(JudgeCommandStatus(MakeStatus(CommandStatusSignature, 6, 0, 0), 13, 7, 512) = StatusWrongTag,
    'the previous command''s status is not this one''s');
  Check(JudgeCommandStatus(MakeStatus(CommandStatusSignature, 7, 513, 0), 13, 7, 512) = StatusResidueTooLarge,
    'a residue past the length asked is refused');
  Check(JudgeCommandStatus(MakeStatus(CommandStatusSignature, 7, 0, 2), 13, 7, 512) = StatusPhaseError,
    'status 2 is a phase error');
  Check(JudgeCommandStatus(MakeStatus(CommandStatusSignature, 7, 0, 9), 13, 7, 512) = StatusPhaseError,
    'status 9 is no answer either');
  Check(not StatusNeedsRecovery(StatusPassed) and not StatusNeedsRecovery(StatusFailed),
    'passed and failed are answers');
  Check(StatusNeedsRecovery(StatusShort) and StatusNeedsRecovery(StatusBadSignature) and
    StatusNeedsRecovery(StatusWrongTag) and StatusNeedsRecovery(StatusResidueTooLarge) and
    StatusNeedsRecovery(StatusPhaseError), 'the others call for reset recovery');
end;

procedure TestResidues;
begin
  CheckNumber(CommandResidue(0, 16384, 16384), 0, 'all moved, nothing left');
  CheckNumber(CommandResidue(0, 16384, 12288), 4096, 'a short data stage with a status saying 0 still leaves 4096');
  CheckNumber(CommandResidue(4096, 16384, 16384), 4096, 'the status'' residue when it says more');
  CheckNumber(CommandResidue(0, 512, 600), 0, 'more moved than asked counts as all');
  CheckNumber(CommandResidue(0, 0, 0), 0, 'no data, no residue');
end;

procedure TestRecoveryLadder;
begin
  Check(RecoveryAfterFailedAttempt(1) = RecoveryBulkOnlyReset, 'first failure: Bulk-Only reset recovery');
  Check(RecoveryAfterFailedAttempt(2) = RecoveryDeviceReset, 'second failure: the device reset on its port');
  Check(RecoveryAfterFailedAttempt(TransportAttempts) = RecoveryGiveUp, 'the last try''s failure fails the command');
  Check(RecoveryAfterFailedAttempt(TransportAttempts + 5) = RecoveryGiveUp, 'and so does any later one');
  CheckNumber(TransportAttempts, 3, 'three tries of a command in all');
  Check(FailedCommandsBeforeGivingUp >= 2, 'one failed command does not give a device up');
end;

procedure TestSenseRetries;
begin
  Check(SenseCallsForRetry(SenseKeyUnitAttention, 0), 'a unit attention sends the command again');
  Check(SenseCallsForRetry(SenseKeyAbortedCommand, 1), 'an aborted command is sent again');
  Check(not SenseCallsForRetry(SenseKeyUnitAttention, SenseRetries), 'but not for ever');
  Check(not SenseCallsForRetry(SenseKeyNotReady, 0), 'not ready is the caller''s to wait for');
  Check(not SenseCallsForRetry($03, 0), 'a medium error is not tried again here');
  Check(not SenseCallsForRetry(0, 0), 'no sense read, no retry');
end;

procedure TestNames;
begin
  Check(ScsiCommandName(ScsiRead10) = 'READ(10)', 'READ(10) by name');
  Check(ScsiCommandName(ScsiWrite16) = 'WRITE(16)', 'WRITE(16) by name');
  Check(ScsiCommandName($FF) = 'SCSI command', 'an unknown command');
end;

procedure TestUsbStorageStatus;
begin
  TestVerdicts;
  TestResidues;
  TestRecoveryLadder;
  TestSenseRetries;
  TestNames;
end;

end.
