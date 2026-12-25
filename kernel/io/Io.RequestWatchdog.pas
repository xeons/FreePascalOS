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
  The request watchdog (migration phase 9; docs/architecture/driver-
  framework-recovery.md, "What counts as a failure": a hang, a request
  not completed in time). Each framework registers a check with its own
  limit (the block class: 30 s for a disk's command, as Linux's SCSI
  disks' SD_TIMEOUT and the block layer's default); the watchdog's
  thread runs every check once a second, as Linux's dev_watchdog runs
  per network device. A check looks at its device queues
  (DeviceQueueStalled: no completion for the limit while the driver has
  requests) and reports a stalled one with ReportRequestHang, which
  goes to the recovery ladder.

  The limit is a quarter of the framework's for a driver in checking
  mode (driver.check=), and request.watchdog=MILLISECONDS sets every
  framework's (the tests' short one).
}
unit Io.RequestWatchdog;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

const
  DiskRequestLimitMilliseconds = 30000;

type
  { Looks at the framework's queues once (the watchdog's thread,
    passive level). }
  TRequestWatchCheck = procedure;

procedure InitializeRequestWatchdog;
procedure RegisterRequestWatch(Check: TRequestWatchCheck);
{ The limit for Node's requests of a framework whose own is
  Milliseconds. }
function RequestLimitFor(Node: PDeviceNode; Milliseconds: QWord): QWord;
{ A request of Node's (What: the queue) did not complete in Waited
  milliseconds. }
procedure ReportRequestHang(Node: PDeviceNode; What: PChar; Waited: QWord);
{ Hangs reported this boot. }
function RequestHangCount: LongWord;

implementation

uses
  Runtime.Text,
  Kernel.Options,
  Kernel.Scheduler,
  Kernel.LedgerOwners,
  Processes.Thread,
  Debug.Output,
  Io.TextBuffers,
  Io.RecoveryPolicy,
  Io.DeviceRecovery;

const
  MaximumChecks = 8;
  PeriodMilliseconds = 1000;
  ThreadPriority = 18;

var
  Checks: array[0..MaximumChecks - 1] of TRequestWatchCheck;
  CheckCount: LongInt;
  OverrideMilliseconds: QWord;
  Hangs: LongWord;

procedure RegisterRequestWatch(Check: TRequestWatchCheck);
begin
  if CheckCount < MaximumChecks then
  begin
    Checks[CheckCount] := Check;
    Inc(CheckCount);
  end;
end;

function RequestLimitFor(Node: PDeviceNode; Milliseconds: QWord): QWord;
begin
  Result := Milliseconds;
  if OverrideMilliseconds > 0 then
    Result := OverrideMilliseconds;
  if (Node <> nil) and (Node^.Driver <> nil) and Node^.Driver^.Checked then
    Result := Result div 4;
end;

procedure ReportRequestHang(Node: PDeviceNode; What: PChar; Waited: QWord);
var
  Text: array[0..95] of Char;
  Number: TNumberText;
begin
  if Node = nil then
    Exit;
  Inc(Hangs);
  CopyText(@Text[0], What, SizeOf(Text));
  AppendText(@Text[0], SizeOf(Text), ': no request completed in ');
  AppendText(@Text[0], SizeOf(Text), FormatDecimal(Waited, Number));
  AppendText(@Text[0], SizeOf(Text), ' ms');
  DebugBeginMessage;
  DebugWriteTag('watchdog');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': ');
  DebugWriteLine(@Text[0]);
  DebugEndMessage;
  ReportDeviceFailure(Node, DeviceFailureRequestHang, @Text[0]);
end;

function RequestHangCount: LongWord;
begin
  Result := Hangs;
end;

procedure RunWatchdog(Context: Pointer);
var
  Index: LongInt;
begin
  repeat
    SleepMilliseconds(PeriodMilliseconds);
    for Index := 0 to CheckCount - 1 do
      Checks[Index]();
  until False;
end;

procedure InitializeRequestWatchdog;
var
  Value: QWord;
  Previous: TLedgerOwner;
begin
  OverrideMilliseconds := 0;
  if GetKernelOptionNumber('request.watchdog', Value) and (Value > 0) then
    OverrideMilliseconds := Value;
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  CreateSystemThread(@RunWatchdog, nil, ThreadPriority, 'RequestWatchdog', False);
  LeaveLedgerOwner(Previous);
end;

end.
