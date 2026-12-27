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
  Recovery from an uncorrectable PCI Express error, Linux's
  pcie_do_recovery (drivers/pci/pcie/err.c, behaviour only), for the
  functions below a port (or the function itself, when it is an
  integrated endpoint):

  1. Each bound driver's ErrorDetected is told the channel state
     (normal after a non-fatal error, frozen after a fatal one or
     containment); its vote is merged (Linux's merge_result). A driver
     without the routine votes PciRecoveryNoRoutine: recovery fails, as
     in Linux; a function without a driver votes nothing.
  2. Frozen: the link is reset - containment released (DPC), else a
     secondary bus reset of the port - with every function's
     configuration saved before and written back after.
  3. A vote to recover: MemoryAccessEnabled; a vote to reset:
     LinkReset (Linux does not reset here either, only on frozen).
  4. Recovered: ResumeAfterError, and the AER status of the functions
     cleared.

  What needs a driver to stop and start - recovering a device whose
  driver has no error routines - is migration phase 3's: a restart
  routine can be installed (SetPciRecoveryRestart: stop the drivers
  below the port, reset the link, start them again); until then such a
  recovery fails and the device stays as the error left it
  (docs/architecture/hardware-errors.md).
}
unit Io.PciErrorRecovery;

{$mode objfpc}

interface

uses
  Io.Pci,
  Io.DeviceNodes;

type
  { Stops the drivers below Port, resets the link and starts them again;
    True if they came back. Migration phase 3 installs it. }
  TPciRecoveryRestart = function(Port: PPciDevice; Frozen: Boolean): Boolean;

  TPciRecoveryOutcome = (
    PciRecoveredWithoutAction,
    PciRecovered,
    PciRecoveryFailed,
    PciRecoveryNeedsRestart);

{ Port: the port (or integrated endpoint) whose functions are
  recovered. Contained: DPC took Port's link down. }
function RecoverFromPciError(Port: PPciDevice; Frozen, Contained: Boolean; out Reason: PChar): TPciRecoveryOutcome;
procedure SetPciRecoveryRestart(Restart: TPciRecoveryRestart);
{ Clears a function's AER status (after an error was taken). }
procedure ClearPciErrorStatus(Device: PPciDevice);
{ The port's DPC status cleared, its link given back (after a trigger);
  True if the link came back. }
function ReleasePortContainment(Port: PPciDevice): Boolean;

implementation

uses
  Abi.SystemCalls,
  Kernel.Scheduler,
  Io.PciHotplug,
  Io.PciErrorDecode;

const
  MaximumFunctions = 64;
  BridgeControlRegister = $3E;
  BridgeControlSecondaryReset = $40;
  SecondaryResetHoldMilliseconds = 2;
  { Linux's PCIE_RESET_READY_POLL_MS is a minute; a second after the
    100 ms of PCIe 6.0, 6.6.1, here. }
  ReadyWaitMilliseconds = 1000;
  LinkSettleMilliseconds = 100;
  PciExtendedCapabilityErrors = $0001;
  PciExtendedCapabilityContainment = $001D;

type
  TFunctionBelow = record
    Device: PPciDevice;
    Node: PDeviceNode;
    Driver: PDriverDescription;
  end;

var
  InstalledRestart: TPciRecoveryRestart = nil;

procedure SetPciRecoveryRestart(Restart: TPciRecoveryRestart);
begin
  InstalledRestart := Restart;
end;

procedure ClearPciErrorStatus(Device: PPciDevice);
var
  Offset: Word;
  Express: Word;
begin
  Offset := FindPciExtendedCapability(Device, PciExtendedCapabilityErrors);
  if Offset <> 0 then
  begin
    PciWrite32(Device, Offset + AerCorrectableStatus, PciRead32(Device, Offset + AerCorrectableStatus));
    PciWrite32(Device, Offset + AerUncorrectableStatus, PciRead32(Device, Offset + AerUncorrectableStatus));
  end;
  Express := FindPciCapability(Device, PciCapabilityExpress);
  if Express <> 0 then
    PciWrite16(Device, Express + ExpressDeviceStatus, PciRead16(Device, Express + ExpressDeviceStatus));
end;

function CollectBelow(Port: PPciDevice; var Functions: array of TFunctionBelow): Integer;
var
  PortNode: PDeviceNode;
  Index: LongInt;
  Node: PDeviceNode;
begin
  Result := 0;
  PortNode := FindDeviceNodeOfBusDevice(DeviceBusPci, Port);
  if PortNode = nil then
    Exit;
  LockDeviceTree;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if (Node = nil) or (Node^.Bus <> DeviceBusPci) or (Node^.BusDevice = nil) then
      Continue;
    { The port itself only when nothing is below it (an integrated
      endpoint reports its own errors). }
    if not NodeIsBelow(Node, PortNode) and not ((Node = PortNode) and (PortNode^.FirstChild = nil)) then
      Continue;
    if Result > High(Functions) then
      Break;
    Functions[Result].Device := PPciDevice(Node^.BusDevice);
    Functions[Result].Node := Node;
    Functions[Result].Driver := Node^.Driver;
    Inc(Result);
  end;
  UnlockDeviceTree;
end;

{ Linux's merge_result. }
function Merge(Current, Vote: TPciRecoveryVote): TPciRecoveryVote;
begin
  if Vote = PciRecoveryNoRoutine then
    Exit(PciRecoveryNoRoutine);
  if Vote = PciRecoveryNone then
    Exit(Current);
  case Current of
    PciRecoveryNone, PciRecoveryCanRecover, PciRecoveryRecovered:
      Result := Vote;
    PciRecoveryDisconnect:
      if Vote = PciRecoveryNeedReset then
        Result := PciRecoveryNeedReset
      else
        Result := Current;
  else
    Result := Current;
  end;
end;

function TellDetected(var Functions: array of TFunctionBelow; Count: Integer; State: TPciChannelState): TPciRecoveryVote;
var
  Index: Integer;
  Vote: TPciRecoveryVote;
begin
  Result := PciRecoveryCanRecover;
  for Index := 0 to Count - 1 do
  begin
    if Functions[Index].Driver = nil then
      Continue;
    if Assigned(Functions[Index].Driver^.ErrorDetected) then
      Vote := Functions[Index].Driver^.ErrorDetected(Functions[Index].Node, State)
    else if Functions[Index].Node^.PciHeaderType and $7F = 1 then
      { Bridges' drivers (this kernel's pci-bridge) need nothing. }
      Vote := PciRecoveryNone
    else
      Vote := PciRecoveryNoRoutine;
    Result := Merge(Result, Vote);
  end;
end;

function TellRoutine(var Functions: array of TFunctionBelow; Count: Integer; LinkWasReset: Boolean): TPciRecoveryVote;
var
  Index: Integer;
  Routine: TErrorRecoveryRoutine;
begin
  Result := PciRecoveryRecovered;
  for Index := 0 to Count - 1 do
  begin
    if Functions[Index].Driver = nil then
      Continue;
    if LinkWasReset then
      Routine := Functions[Index].Driver^.LinkReset
    else
      Routine := Functions[Index].Driver^.MemoryAccessEnabled;
    if Assigned(Routine) then
      Result := Merge(Result, Routine(Functions[Index].Node));
  end;
end;

procedure TellResume(var Functions: array of TFunctionBelow; Count: Integer);
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
  begin
    ClearPciErrorStatus(Functions[Index].Device);
    if (Functions[Index].Driver <> nil) and Assigned(Functions[Index].Driver^.ResumeAfterError) then
      Functions[Index].Driver^.ResumeAfterError(Functions[Index].Node);
  end;
end;

function WaitForFunctions(var Functions: array of TFunctionBelow; Count: Integer): Boolean;
var
  Waited: LongWord;
begin
  SleepMilliseconds(LinkSettleMilliseconds);
  if Count = 0 then
    Exit(True);
  Waited := 0;
  while PciRead16(Functions[0].Device, 0) = $FFFF do
  begin
    if Waited >= ReadyWaitMilliseconds then
      Exit(False);
    SleepMilliseconds(10);
    Inc(Waited, 10);
  end;
  Result := True;
end;

function ReleasePortContainment(Port: PPciDevice): Boolean;
var
  Offset: Word;
begin
  Offset := FindPciExtendedCapability(Port, PciExtendedCapabilityContainment);
  if Offset = 0 then
    Exit(False);
  { Linux's dpc_reset_link: the trigger (and interrupt) status written
    back lets the link train again. }
  PciWrite16(Port, Offset + DpcStatus, DpcStatusTrigger or DpcStatusInterrupt);
  Result := True;
end;

function ResetLink(Port: PPciDevice; Contained: Boolean; var Functions: array of TFunctionBelow;
  Count: Integer): Boolean;
var
  Saved: array[0..MaximumFunctions - 1] of TPciSavedConfiguration;
  Index: Integer;
  Control: Word;
begin
  for Index := 0 to Count - 1 do
    if Functions[Index].Device <> Port then
      SavePciFunctionConfiguration(Functions[Index].Device, Saved[Index]);
  { The link is down until the functions answer: not a removal for a
    hot plug port's rescan (Io.PciHotplug). }
  BeginPciLinkReset;
  if Contained then
    ReleasePortContainment(Port)
  else
  begin
    Control := PciRead16(Port, BridgeControlRegister);
    PciWrite16(Port, BridgeControlRegister, Control or BridgeControlSecondaryReset);
    SleepMilliseconds(SecondaryResetHoldMilliseconds);
    PciWrite16(Port, BridgeControlRegister, Control and not BridgeControlSecondaryReset);
  end;
  Result := WaitForFunctions(Functions, Count);
  EndPciLinkReset;
  if Result then
    for Index := 0 to Count - 1 do
      if Functions[Index].Device <> Port then
        RestorePciFunctionConfiguration(Functions[Index].Device, Saved[Index]);
end;

function RecoverFromPciError(Port: PPciDevice; Frozen, Contained: Boolean; out Reason: PChar): TPciRecoveryOutcome;
var
  Functions: array[0..MaximumFunctions - 1] of TFunctionBelow;
  Count: Integer;
  Vote: TPciRecoveryVote;
  State: TPciChannelState;
  LinkWasReset: Boolean;
begin
  Reason := nil;
  Count := CollectBelow(Port, Functions);
  if Frozen then
    State := PciChannelFrozen
  else
    State := PciChannelNormal;
  Vote := TellDetected(Functions, Count, State);
  if Vote in [PciRecoveryNoRoutine, PciRecoveryDisconnect] then
  begin
    if Assigned(InstalledRestart) and InstalledRestart(Port, Frozen) then
    begin
      Reason := 'the drivers were restarted';
      Exit(PciRecovered);
    end;
    if Vote = PciRecoveryDisconnect then
      Reason := 'a driver gave its device up'
    else
      Reason := 'a driver has no error routines (recovery by restarting it comes with migration phase 3)';
    if Frozen or Contained then
      Exit(PciRecoveryNeedsRestart);
    Exit(PciRecoveryFailed);
  end;

  LinkWasReset := False;
  if Frozen or Contained then
  begin
    if not ResetLink(Port, Contained, Functions, Count) then
    begin
      Reason := 'the link did not come back after its reset';
      Exit(PciRecoveryFailed);
    end;
    LinkWasReset := True;
    Vote := PciRecoveryNeedReset;
  end;
  if Vote = PciRecoveryCanRecover then
    Vote := TellRoutine(Functions, Count, False);
  if Vote = PciRecoveryNeedReset then
    Vote := TellRoutine(Functions, Count, True);
  if Vote in [PciRecoveryRecovered, PciRecoveryCanRecover, PciRecoveryNone] then
  begin
    TellResume(Functions, Count);
    if LinkWasReset then
    begin
      Reason := 'the link was reset and the devices set up again';
      Exit(PciRecovered);
    end;
    if Count = 0 then
      Exit(PciRecoveredWithoutAction);
    Exit(PciRecovered);
  end;
  Reason := 'a driver could not recover its device';
  Result := PciRecoveryFailed;
end;

end.
