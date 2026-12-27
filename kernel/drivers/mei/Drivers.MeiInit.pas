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
  Starting, resetting and stopping the MEI link (Linux 7.3.7's
  init.c): the reset (the hardware reset, the software state dropped,
  the link started again and the version request sent), the start at
  probe (up to three resets, then the version handshake), the restart
  after resume, the reset work and the stop. Called with the device
  lock held, except MeiStop, MeiStart, MeiRestart and MeiResetWork,
  which take it.
}
unit Drivers.MeiInit;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

function MeiReset(Device: PMeiDevice): LongInt;
function MeiStart(Device: PMeiDevice): LongInt;
function MeiRestart(Device: PMeiDevice; out RetryReset: Boolean): LongInt;
{ mei_reset_work: True when it should be tried again. }
function MeiResetWork(Device: PMeiDevice): Boolean;
procedure MeiStop(Device: PMeiDevice);
{ The parts of mei_device_init the record needs. }
procedure MeiInitializeDevice(Device: PMeiDevice);
{ mei_write_is_idle (Linux's runtime suspend asks it). }
function MeiWriteIsIdle(Device: PMeiDevice): Boolean;

implementation

uses
  Runtime.Memory,
  Drivers.MeiHardware,
  Drivers.MeiHbm,
  Drivers.MeiClients,
  Drivers.MeiRequests;

{ Text, then the number or state name, then " fw status = " and the
  firmware status registers, as one line. }
procedure SayWithStatus(Device: PMeiDevice; Text: PChar; Number: LongInt; Name: PChar);
var
  Line: array[0..159] of Char;
  Status: array[0..MeiFirmwareStatusMaximum * 9 + 1] of Char;
  Position: Integer;
begin
  Position := 0;
  MeiAppendText(Line, Position, Text);
  if Name <> nil then
    MeiAppendText(Line, Position, Name)
  else
    MeiAppendDecimal(Line, Position, Number);
  MeiAppendText(Line, Position, ' fw status = ');
  MeiFirmwareStatusText(Device, Status);
  MeiAppendText(Line, Position, @Status[0]);
  MeiSay(Device, @Line[0]);
end;

function MeiReset(Device: PMeiDevice): LongInt;
var
  State: TMeiDeviceState;
  WithInterrupts: Boolean;
begin
  State := Device^.State;
  if not (State in [MeiStateInitializing, MeiStateDisabled, MeiStatePowerDown, MeiStatePowerUp]) then
  begin
    SayWithStatus(Device, 'unexpected reset: dev_state = ', 0, MeiStateName(State));
  end;
  MeiClearInterrupts(Device);
  { The handshake's watchdog must not fire into the reset. }
  MeiHbmIdle(Device);
  WithInterrupts := State <> MeiStatePowerDown;
  MeiSetState(Device, MeiStateResetting);
  Inc(Device^.ResetCount);
  if Device^.ResetCount > MeiMaximumConsecutiveResets then
  begin
    MeiSay(Device, 'reset: reached maximal consecutive resets: disabling the device');
    MeiSetState(Device, MeiStateDisabled);
    Exit(MeiErrorNoDevice);
  end;
  Result := MeiHardwareReset(Device, WithInterrupts);
  { The software state goes even if the hardware reset failed. }
  if not (State in [MeiStateInitializing, MeiStatePowerUp]) then
    MeiDisconnectAllClients(Device);
  MeiHbmReset(Device);
  Device^.FirmwareVersionReceived := False;
  ZeroMemory(@Device^.ReadHeader, SizeOf(Device^.ReadHeader));
  Device^.ReadHeaderCount := 0;
  if Result <> 0 then
  begin
    MeiSayNumber(Device, 'hw_reset failed ret = ', Result);
    Exit;
  end;
  if State = MeiStatePowerDown then
  begin
    MeiSetState(Device, MeiStateDisabled);
    Exit(0);
  end;
  Result := MeiHardwareStart(Device);
  if Result <> 0 then
  begin
    SayWithStatus(Device, 'hw_start failed ret = ', Result, nil);
    Exit;
  end;
  if Device^.State <> MeiStateResetting then
    { Something else moved the state on while the link came up. }
    Exit(0);
  MeiSetState(Device, MeiStateInitClients);
  Result := MeiHbmStartRequest(Device);
  if Result <> 0 then
  begin
    MeiSayNumber(Device, 'hbm_start failed ret = ', Result);
    MeiSetState(Device, MeiStateResetting);
  end;
end;

function MeiStart(Device: PMeiDevice): LongInt;
var
  Status: LongInt;
begin
  Device^.Lock(Device);
  MeiClearInterrupts(Device);
  if MeiHardwareConfig(Device) = 0 then
  begin
    Device^.ResetCount := 0;
    repeat
      MeiSetState(Device, MeiStateInitializing);
      Status := MeiReset(Device);
      if (Status = MeiErrorNoDevice) or (Device^.State = MeiStateDisabled) then
      begin
        MeiSayNumber(Device, 'reset failed ret = ', Status);
        Break;
      end;
    until Status = 0;
    if Status = 0 then
    begin
      if MeiHbmStartWait(Device) <> 0 then
        MeiSay(Device, 'HBM haven''t started')
      else if MeiHbmVersionIsSupported(Device) then
      begin
        Device^.Unlock(Device);
        Exit(0);
      end;
    end;
  end;
  MeiSay(Device, 'link layer initialization failed.');
  MeiSetState(Device, MeiStateDisabled);
  Device^.Unlock(Device);
  Result := MeiErrorNoDevice;
end;

function MeiRestart(Device: PMeiDevice; out RetryReset: Boolean): LongInt;
var
  Status: LongInt;
begin
  Device^.Lock(Device);
  MeiSetState(Device, MeiStatePowerUp);
  Device^.ResetCount := 0;
  Status := MeiReset(Device);
  Device^.Unlock(Device);
  RetryReset := False;
  if (Status = MeiErrorNoDevice) or (Device^.State = MeiStateDisabled) then
  begin
    MeiSayNumber(Device, 'device disabled = ', Status);
    Exit(MeiErrorNoDevice);
  end;
  { Started again by the reset work. }
  RetryReset := Status <> 0;
  Result := 0;
end;

function MeiResetWork(Device: PMeiDevice): Boolean;
var
  Status: LongInt;
begin
  MeiClearInterrupts(Device);
  Device^.SynchronizeInterrupt(Device);
  Device^.Lock(Device);
  Status := MeiReset(Device);
  Device^.Unlock(Device);
  if Device^.State = MeiStateDisabled then
  begin
    MeiSayNumber(Device, 'device disabled = ', Status);
    Exit(False);
  end;
  Result := Status <> 0;
end;

procedure MeiStop(Device: PMeiDevice);
begin
  Device^.Lock(Device);
  MeiSetState(Device, MeiStatePoweringDown);
  Device^.Unlock(Device);
  Device^.RemoveBusDevices(Device);
  Device^.Lock(Device);
  MeiSetState(Device, MeiStatePowerDown);
  Device^.Unlock(Device);
  Device^.CancelWork(Device);
  MeiClearInterrupts(Device);
  Device^.SynchronizeInterrupt(Device);
  { A reset the firmware started meanwhile. }
  Device^.CancelWork(Device);
  Device^.Lock(Device);
  MeiReset(Device);
  { Disabled whatever the reset did. }
  MeiSetState(Device, MeiStateDisabled);
  Device^.Unlock(Device);
end;

procedure MeiInitializeDevice(Device: PMeiDevice);
begin
  Device^.State := MeiStateUninitialized;
  Device^.ResetCount := 0;
  Device^.HostClients := nil;
  Device^.OpenHandleCount := 0;
  MeiInitializeList(Device^.ControlWriteList);
  MeiInitializeList(Device^.ControlReadList);
  MeiInitializeList(Device^.WriteList);
  MeiInitializeList(Device^.WriteWaitingList);
  Device^.TransmitQueueLimit := MeiTransmitQueueLimit;
  ZeroMemory(@Device^.HostClientMap, SizeOf(Device^.HostClientMap));
  { Host client 0 is the bus messages'. }
  Device^.HostClientMap[0] := 1;
  Device^.PowerGateEvent := MeiPgEventIdle;
end;

function MeiWriteIsIdle(Device: PMeiDevice): Boolean;
begin
  Result := (Device^.State = MeiStateEnabled) and not Device^.PowerGateBlocked and
    MeiListIsEmpty(Device^.ControlWriteList) and MeiListIsEmpty(Device^.WriteList) and
    MeiListIsEmpty(Device^.WriteWaitingList);
end;

end.
