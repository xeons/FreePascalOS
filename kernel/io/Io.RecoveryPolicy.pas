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
  The recovery ladder's decisions (docs/architecture/driver-framework-
  recovery.md, "What recovery does" and "Health reporters"), pure so
  that make recovery-host-test checks them:

  - the budget: at most RecoveryLimit recoveries of one device in
    RecoveryWindowMilliseconds, each after a doubling delay (1 s, 2 s,
    4 s); past that the device is fenced and disabled until reboot;
  - the reset for each attempt: the first recovery in the window resets
    the function alone (Linux's pci_reset_function order: the firmware's
    _RST, a function level reset, the advanced features' one, a D3hot
    and back), later ones the strongest the bus offers (a secondary bus
    reset of the bridge above it, or of its USB port);
  - what a failure kind lets the ladder do: a driver that faulted or did
    not return is not called to stop (its state is not to be trusted,
    or its thread is still inside), and its module would be loaded
    afresh (which needs unloading: migration phase 7).
}
unit Io.RecoveryPolicy;

{$mode objfpc}

interface

const
  RecoveryLimit = 3;
  RecoveryWindowMilliseconds = 10 * 60 * 1000;
  RecoveryFirstDelayMilliseconds = 1000;

type
  { What was detected (driver-framework-recovery.md, "What counts as a
    failure"). }
  TDeviceFailureKind = (
    { A request not completed in time (the request watchdog). }
    DeviceFailureRequestHang,
    { A driver routine that did not return (the device manager's
      deadline on StartDevice, StopDevice and the power routines). }
    DeviceFailureCallHang,
    { The driver's own report (ReportDeviceFailure): a firmware error, a
      controller's fatal status, a device that answers all ones. }
    DeviceFailureDeviceError,
    { A health reporter whose own recovery failed or fired again within
      its grace period. }
    DeviceFailureHealthEscalation,
    { A fault in the driver's code, survived at a recovery point. }
    DeviceFailureDriverFault,
    { A bus error (PCI Express AER) the driver's routines could not
      recover. }
    DeviceFailureBusError,
    { Its interrupt line fired with nothing handled until masked. }
    DeviceFailureInterruptStorm,
    { Fault injection's (driver.inject=). }
    DeviceFailureInjected);

  TRecoveryResetKind = (
    { No hardware reset: the bus has none for this node. }
    RecoveryResetNone,
    { The function alone. }
    RecoveryResetFunction,
    { The bus around it: the bridge's secondary bus, the hub port. }
    RecoveryResetBus);

  TRecoveryBudget = record
    { When each recovery of the window began, oldest first. }
    Times: array[0..RecoveryLimit - 1] of QWord;
    Count: LongInt;
    { Disabled until reboot. }
    GaveUp: Boolean;
    { Recoveries this boot, and the ones that brought the device back. }
    Total: LongWord;
    Succeeded: LongWord;
  end;

  TRecoveryDecision = record
    Proceed: Boolean;
    { Before the recovery begins. }
    DelayMilliseconds: QWord;
    { 1 for the first recovery in the window. }
    Attempt: LongInt;
    Reset: TRecoveryResetKind;
  end;

procedure ResetRecoveryBudget(out Budget: TRecoveryBudget);
{ Recoveries still counted at Now (inside the window). }
function RecoveriesInWindow(var Budget: TRecoveryBudget; Now: QWord): LongInt;
{ Whether a failure at Now is recovered (counted when it is) or ends
  in the device disabled; how long to wait first and which reset. }
function DecideRecovery(var Budget: TRecoveryBudget; Now: QWord): TRecoveryDecision;
procedure NoteRecoveryOutcome(var Budget: TRecoveryBudget; Succeeded: Boolean);
{ A device the system volume is on, past its budget (DecideRecovery said
  no): recovered again anyway, never given up (migration phase 7), after
  the longest delay of the budget and with the bus's reset; counted in
  Total, not in the window. }
function DecideBeyondBudget(var Budget: TRecoveryBudget): TRecoveryDecision;

{ The driver's StopDevice may be called and what it took reclaimed: no
  thread of the device is still inside it. A fault was unwound at its
  recovery point (the module's code can be called again, and a fault in
  its stop is caught the same way); a routine that did not return still
  runs in the driver, whose memory cannot be freed under it: a fresh
  copy of the module takes over, the old one kept until that routine
  returns (Modules.Unload, migration phase 7). }
function FailureAllowsStop(Kind: TDeviceFailureKind): Boolean;
{ The failure may have damaged the driver's data: a fresh copy of its
  module is wanted. }
function FailureWantsFreshModule(Kind: TDeviceFailureKind): Boolean;
function DeviceFailureKindName(Kind: TDeviceFailureKind): PChar;
function RecoveryResetKindName(Kind: TRecoveryResetKind): PChar;

implementation

procedure ResetRecoveryBudget(out Budget: TRecoveryBudget);
var
  Index: LongInt;
begin
  for Index := 0 to RecoveryLimit - 1 do
    Budget.Times[Index] := 0;
  Budget.Count := 0;
  Budget.GaveUp := False;
  Budget.Total := 0;
  Budget.Succeeded := 0;
end;

{ Drops the recoveries older than the window. }
procedure ForgetOld(var Budget: TRecoveryBudget; Now: QWord);
var
  Kept: LongInt;
  Index: LongInt;
begin
  Kept := 0;
  for Index := 0 to Budget.Count - 1 do
    if (Now < Budget.Times[Index]) or (Now - Budget.Times[Index] < RecoveryWindowMilliseconds) then
    begin
      Budget.Times[Kept] := Budget.Times[Index];
      Inc(Kept);
    end;
  Budget.Count := Kept;
end;

function RecoveriesInWindow(var Budget: TRecoveryBudget; Now: QWord): LongInt;
begin
  ForgetOld(Budget, Now);
  Result := Budget.Count;
end;

function DecideRecovery(var Budget: TRecoveryBudget; Now: QWord): TRecoveryDecision;
begin
  Result.Proceed := False;
  Result.DelayMilliseconds := 0;
  Result.Attempt := 0;
  Result.Reset := RecoveryResetNone;
  if Budget.GaveUp then
    Exit;
  ForgetOld(Budget, Now);
  if Budget.Count >= RecoveryLimit then
  begin
    Budget.GaveUp := True;
    Exit;
  end;
  Result.Proceed := True;
  Result.DelayMilliseconds := QWord(RecoveryFirstDelayMilliseconds) shl Budget.Count;
  Result.Attempt := Budget.Count + 1;
  if Result.Attempt = 1 then
    Result.Reset := RecoveryResetFunction
  else
    Result.Reset := RecoveryResetBus;
  Budget.Times[Budget.Count] := Now;
  Inc(Budget.Count);
  Inc(Budget.Total);
end;

function DecideBeyondBudget(var Budget: TRecoveryBudget): TRecoveryDecision;
begin
  Budget.GaveUp := False;
  Result.Proceed := True;
  Result.DelayMilliseconds := QWord(RecoveryFirstDelayMilliseconds) shl (RecoveryLimit - 1);
  Result.Attempt := RecoveryLimit;
  Result.Reset := RecoveryResetBus;
  Inc(Budget.Total);
end;

procedure NoteRecoveryOutcome(var Budget: TRecoveryBudget; Succeeded: Boolean);
begin
  if Succeeded then
    Inc(Budget.Succeeded);
end;

function FailureAllowsStop(Kind: TDeviceFailureKind): Boolean;
begin
  Result := Kind <> DeviceFailureCallHang;
end;

function FailureWantsFreshModule(Kind: TDeviceFailureKind): Boolean;
begin
  Result := Kind in [DeviceFailureCallHang, DeviceFailureDriverFault, DeviceFailureRequestHang];
end;

function DeviceFailureKindName(Kind: TDeviceFailureKind): PChar;
begin
  case Kind of
    DeviceFailureRequestHang: Result := 'a request did not complete in time';
    DeviceFailureCallHang: Result := 'its driver did not return';
    DeviceFailureDeviceError: Result := 'its driver reported a device error';
    DeviceFailureHealthEscalation: Result := 'a health reporter could not recover it';
    DeviceFailureDriverFault: Result := 'a fault in its driver';
    DeviceFailureBusError: Result := 'a bus error';
    DeviceFailureInterruptStorm: Result := 'an interrupt storm';
    DeviceFailureInjected: Result := 'an injected failure';
  else
    Result := 'a failure';
  end;
end;

function RecoveryResetKindName(Kind: TRecoveryResetKind): PChar;
begin
  case Kind of
    RecoveryResetFunction: Result := 'function';
    RecoveryResetBus: Result := 'bus';
  else
    Result := 'none';
  end;
end;

end.
