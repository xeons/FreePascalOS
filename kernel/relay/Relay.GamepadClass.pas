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
  A game controller published by a user-mode driver (an Xbox or
  PlayStation pad's): its slot in /dev/gamepads (Io.Gamepads), as the
  kernel's own game controller hosts have (Drivers.GamepadHosts).

  The driver publishes the controller (DriverClassEventGamepadConnected:
  what it is and its state), its state after every report
  (DriverClassEventGamepadState, with when the report came, which is
  where the interrupt to event latency of the user-mode path is
  measured: the state handed to Io.Gamepads), and its going
  (DriverClassEventGamepadDisconnected: a receiver's pad link).

  Rumble and lights come from Io.Gamepads with its lock held, at up to
  dispatch level: they are noted (the latest of each replaces one not
  yet sent) and the worker sends them as writes (DriverControlGamepad*),
  one of each at a time. When the controller connects it is given the
  lights of its player, as the kernel's hosts do.

  After a restart the new instance publishes the controller again: it
  keeps its slot (programs see no disconnect), its state is read again,
  and the last rumble and lights are sent again. A controller the new
  instance does not publish within ConfirmMilliseconds is disconnected.
  After a removal the slot is given up.
}
unit Relay.GamepadClass;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Relay.Types;

function InitializeGamepadClass(Relay: PRelay): Boolean;
procedure TakeGamepadEvent(Relay: PRelay; const Event: TAbiDriverClassEvent);
procedure GamepadInstanceRunning(Relay: PRelay);
procedure ServeGamepadClass(Relay: PRelay);
procedure WithdrawGamepadClass(Relay: PRelay);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Io.Manager,
  Io.Gamepads,
  Relay.Latency,
  Relay.Requests;

const
  ConfirmMilliseconds = 3000;

type
  PGamepadState = ^TGamepadState;
  TGamepadState = record
    Relay: PRelay;
    { Guards the slot and what is owed (the output routines come at
      dispatch level). }
    Lock: TSpinLock;
    Slot: LongInt;
    HasRumble: Boolean;
    HasLights: Boolean;
    Rumble: TAbiGamepadRumble;
    Lights: TAbiGamepadLights;
    RumbleOwed: Boolean;
    LightsOwed: Boolean;
    { The new instance has not published the controller yet. }
    Unconfirmed: Boolean;
    ConfirmBy: QWord;
    RumbleRequest: TIoRequest;
    RumbleBuffer: TAbiGamepadRumble;
    RumbleInFlight: Boolean;
    LightsRequest: TIoRequest;
    LightsBuffer: TAbiGamepadLights;
    LightsInFlight: Boolean;
  end;

function PadOf(Relay: PRelay): PGamepadState;
begin
  Result := PGamepadState(Relay^.ClassPart);
end;

function InitializeGamepadClass(Relay: PRelay): Boolean;
var
  Pad: PGamepadState;
begin
  if Relay^.ClassPart = nil then
    Relay^.ClassPart := AllocateZeroedKernelMemory(SizeOf(TGamepadState))
  else
    FillMemory(Relay^.ClassPart, SizeOf(TGamepadState), 0);
  Pad := PadOf(Relay);
  if Pad = nil then
    Exit(False);
  Pad^.Relay := Relay;
  InitializeSpinLock(Pad^.Lock);
  Pad^.Slot := -1;
  Result := True;
end;

{ --- Io.Gamepads' routines (its lock held) ------------------------------ }

procedure PadRumble(Context: Pointer; const Rumble: TAbiGamepadRumble);
var
  Pad: PGamepadState;
begin
  Pad := PGamepadState(Context);
  AcquireSpinLockAtCurrentLevel(Pad^.Lock);
  Pad^.Rumble := Rumble;
  Pad^.HasRumble := True;
  Pad^.RumbleOwed := True;
  ReleaseSpinLockAtCurrentLevel(Pad^.Lock);
  SignalEvent(Pad^.Relay^.Work);
end;

procedure PadLights(Context: Pointer; const Lights: TAbiGamepadLights);
var
  Pad: PGamepadState;
begin
  Pad := PGamepadState(Context);
  AcquireSpinLockAtCurrentLevel(Pad^.Lock);
  Pad^.Lights := Lights;
  Pad^.HasLights := True;
  Pad^.LightsOwed := True;
  ReleaseSpinLockAtCurrentLevel(Pad^.Lock);
  SignalEvent(Pad^.Relay^.Work);
end;

{ --- Events (the worker) ------------------------------------------------- }

procedure Connect(Pad: PGamepadState; const Event: TAbiDriverClassEvent);
var
  Routines: TGamepadOutputRoutines;
  Slot: LongInt;
  Lights: TAbiGamepadLights;
  PreviousLevel: TPriorityLevel;
  State: TAbiGamepadState;
begin
  State := Event.State;
  if Pad^.Slot >= 0 then
  begin
    { The same controller, published by a new instance. }
    Pad^.Unconfirmed := False;
    State.Slot := LongWord(Pad^.Slot);
    UpdateGamepad(Pad^.Slot, State);
    Exit;
  end;
  Routines.Rumble := @PadRumble;
  Routines.Lights := @PadLights;
  if (Event.Gamepad.Features and GamepadFeatureRumble) = 0 then
    Routines.Rumble := nil;
  Slot := ConnectGamepad(Event.Gamepad, State, Routines, Pad);
  if Slot < 0 then
    Exit;
  FillMemory(@Lights, SizeOf(Lights), 0);
  Lights.Slot := LongWord(Slot);
  Lights.Flags := GamepadLightsPlayer;
  Lights.Player := Slot;
  PreviousLevel := AcquireSpinLock(Pad^.Lock);
  Pad^.Slot := Slot;
  Pad^.Unconfirmed := False;
  Pad^.Lights := Lights;
  Pad^.HasLights := True;
  Pad^.LightsOwed := True;
  ReleaseSpinLock(Pad^.Lock, PreviousLevel);
end;

procedure Disconnect(Pad: PGamepadState);
var
  Slot: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Pad^.Lock);
  Slot := Pad^.Slot;
  Pad^.Slot := -1;
  Pad^.Unconfirmed := False;
  Pad^.RumbleOwed := False;
  Pad^.LightsOwed := False;
  ReleaseSpinLock(Pad^.Lock, PreviousLevel);
  if Slot >= 0 then
    DisconnectGamepad(Slot);
end;

procedure TakeGamepadEvent(Relay: PRelay; const Event: TAbiDriverClassEvent);
var
  Pad: PGamepadState;
  State: TAbiGamepadState;
begin
  Pad := PadOf(Relay);
  if Pad = nil then
    Exit;
  case Event.Kind of
    DriverClassEventGamepadConnected:
      Connect(Pad, Event);
    DriverClassEventGamepadState:
      if Pad^.Slot >= 0 then
      begin
        State := Event.State;
        State.Slot := LongWord(Pad^.Slot);
        UpdateGamepad(Pad^.Slot, State);
        if Event.ReportTime <> 0 then
          RecordRelayLatency(Relay, Event.ReportTime);
      end;
    DriverClassEventGamepadDisconnected:
      Disconnect(Pad);
  end;
end;

{ --- Requests ------------------------------------------------------------ }

procedure RumbleDone(Request: PIoRequest);
var
  Pad: PGamepadState;
begin
  Pad := PGamepadState(Request^.CompletionContext);
  Pad^.RumbleInFlight := False;
  SignalEvent(Pad^.Relay^.Work);
end;

procedure LightsDone(Request: PIoRequest);
var
  Pad: PGamepadState;
begin
  Pad := PGamepadState(Request^.CompletionContext);
  Pad^.LightsInFlight := False;
  SignalEvent(Pad^.Relay^.Work);
end;

procedure SendWrite(Pad: PGamepadState; var Request: TIoRequest; Code: QWord; Buffer: Pointer; Length: LongWord;
  Done: TCompletionRoutine; var InFlight: Boolean);
begin
  FillMemory(@Request, SizeOf(TIoRequest), 0);
  Request.Operation := IoFunctionWrite;
  Request.Device := Pad^.Relay^.ClassDevice;
  Request.ControlCode := Code;
  Request.Buffer := Buffer;
  Request.Length := Length;
  Request.Status := StatusPending;
  Request.CompletionRoutine := Done;
  Request.CompletionContext := Pad;
  InFlight := True;
  if SendRelayRequest(Pad^.Relay, Request) <> StatusPending then
    InFlight := False;
end;

procedure ServeGamepadClass(Relay: PRelay);
var
  Pad: PGamepadState;
  PreviousLevel: TPriorityLevel;
  SendRumble: Boolean;
  SendLights: Boolean;
  Expired: Boolean;
begin
  Pad := PadOf(Relay);
  if Pad = nil then
    Exit;
  SendRumble := False;
  SendLights := False;
  PreviousLevel := AcquireSpinLock(Pad^.Lock);
  Expired := Pad^.Unconfirmed and (UptimeMilliseconds > Pad^.ConfirmBy);
  if (Pad^.Slot >= 0) and not Pad^.Unconfirmed and (Relay^.Phase = PhaseRunning) then
  begin
    if Pad^.RumbleOwed and not Pad^.RumbleInFlight then
    begin
      Pad^.RumbleOwed := False;
      Pad^.RumbleBuffer := Pad^.Rumble;
      SendRumble := True;
    end;
    if Pad^.LightsOwed and not Pad^.LightsInFlight then
    begin
      Pad^.LightsOwed := False;
      Pad^.LightsBuffer := Pad^.Lights;
      SendLights := True;
    end;
  end;
  ReleaseSpinLock(Pad^.Lock, PreviousLevel);
  if Expired then
  begin
    Disconnect(Pad);
    Exit;
  end;
  if SendRumble then
    SendWrite(Pad, Pad^.RumbleRequest, DriverControlGamepadRumble, @Pad^.RumbleBuffer, SizeOf(TAbiGamepadRumble),
      @RumbleDone, Pad^.RumbleInFlight);
  if SendLights then
    SendWrite(Pad, Pad^.LightsRequest, DriverControlGamepadLights, @Pad^.LightsBuffer, SizeOf(TAbiGamepadLights),
      @LightsDone, Pad^.LightsInFlight);
end;

procedure GamepadInstanceRunning(Relay: PRelay);
var
  Pad: PGamepadState;
  PreviousLevel: TPriorityLevel;
begin
  Pad := PadOf(Relay);
  if Pad = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Pad^.Lock);
  if Pad^.Slot >= 0 then
  begin
    Pad^.Unconfirmed := True;
    Pad^.ConfirmBy := UptimeMilliseconds + ConfirmMilliseconds;
    Pad^.RumbleOwed := Pad^.HasRumble;
    Pad^.LightsOwed := Pad^.HasLights;
  end;
  ReleaseSpinLock(Pad^.Lock, PreviousLevel);
end;

procedure WithdrawGamepadClass(Relay: PRelay);
var
  Pad: PGamepadState;
begin
  Pad := PadOf(Relay);
  if Pad <> nil then
    Disconnect(Pad);
end;

end.
