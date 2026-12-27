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
  What every game controller transport shares: a controller's protocol
  state (Drivers.GamepadProtocols) behind a spin lock, its slot in
  /dev/gamepads (Io.Gamepads), and the "Gamepads" thread that sends
  what its protocol queued.

  A transport (USB, or the virtual controllers of tests) keeps a
  TGamepadHost per controller and gives it a send routine: it is called
  by the thread, at passive level, one message at a time, so it may
  wait for its transfer. Reports come in at dispatch level
  (TakeHostReport); programs' rumble and lights come in through
  Io.Gamepads with its lock held. Neither waits: both change the
  protocol state under the host's lock, and wake the thread if a
  message was queued.

  Lock order: Io.Gamepads' lock, then a host's. So a host's lock is
  never held while Io.Gamepads is called.
}
unit Drivers.GamepadHosts;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Kernel.SpinLock,
  Drivers.GamepadMessages,
  Drivers.GamepadProtocols;

type
  PGamepadHost = ^TGamepadHost;
  { Sends Message to the controller; False if it could not. }
  TGamepadSendRoutine = function(Host: PGamepadHost; const Message: TGamepadMessage): Boolean;

  TGamepadHost = record
    Lock: TSpinLock;
    Device: TGamepadDevice;
    { Its slot in /dev/gamepads, -1 while it has none. }
    Slot: LongInt;
    Send: TGamepadSendRoutine;
    { The transport's own state. }
    Transport: Pointer;
    { Stopped: nothing more is sent or reported. }
    IsStopped: Boolean;
    { The thread is sending one of its messages. }
    IsSending: Boolean;
    MessagesSent: QWord;
    MessagesFailed: QWord;
  end;

{ Sets Host up for a device StartGamepadDevice prepared (Device is
  copied), registers it with the thread and, if a pad is there, gives it
  a slot and the lights of that player. False if there is no room for
  another controller. Passive level. }
function StartGamepadHost(Host: PGamepadHost; const Device: TGamepadDevice; Send: TGamepadSendRoutine;
  Transport: Pointer): Boolean;
{ One report from the controller. Dispatch level or below. }
procedure TakeHostReport(Host: PGamepadHost; Report: PByte; Length: LongWord);
{ The controller went away: its slot is given up, nothing more is sent.
  The host stays registered (and must stay allocated) until
  HostIsIdle says the thread is done with it. }
procedure StopGamepadHost(Host: PGamepadHost);
function HostIsIdle(Host: PGamepadHost): Boolean;
{ After StopGamepadHost, for a transport that frees the host: its place
  is given up and this returns once the thread can no longer be using
  it (a pass of the thread begun before has ended). Passive level. }
procedure UnregisterGamepadHost(Host: PGamepadHost);
{ Woken from suspend to RAM: the setup is sent again. }
procedure RestartGamepadHost(Host: PGamepadHost);
{ Before any transport starts a host: the built-in virtual controllers
  call it at the input stage, the USB and Bluetooth transports (modules,
  loaded later) again, which does nothing once done. }
procedure InitializeGamepadHosts;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Threads,
  Processes.Thread,
  Kernel.Scheduler,
  Kernel.LedgerOwners,
  Kernel.Clock,
  Io.Gamepads,
  Io.EventLatency,
  Debug.Output;

const
  MaximumHosts = 32;

var
  { Kernel mode's interrupt to event latency (Io.EventLatency). }
  LatencyPath: LongInt = NoLatencyPath;
  Hosts: array[0..MaximumHosts - 1] of PGamepadHost;
  HostCount: PtrUInt;
  HostsLock: TSpinLock;
  WorkQueued: TEvent;
  ThreadStarted: PtrUInt;
  HostsInitialized: PtrUInt;
  { The thread's passes over the hosts, begun and ended. }
  PassesBegun: Int64;
  PassesEnded: Int64;
  { Stands in the place of a host given up (stopped, idle). }
  GoneHost: TGamepadHost;

procedure WakeThread;
begin
  SignalEvent(WorkQueued);
end;

{ --- Output routines (Io.Gamepads' lock held) ------------------------------------- }

procedure HostRumble(Context: Pointer; const Rumble: TAbiGamepadRumble);
var
  Host: PGamepadHost;
begin
  Host := PGamepadHost(Context);
  AcquireSpinLockAtCurrentLevel(Host^.Lock);
  if not Host^.IsStopped then
    SetGamepadRumble(Host^.Device, Rumble);
  ReleaseSpinLockAtCurrentLevel(Host^.Lock);
  WakeThread;
end;

procedure HostLights(Context: Pointer; const Lights: TAbiGamepadLights);
var
  Host: PGamepadHost;
begin
  Host := PGamepadHost(Context);
  AcquireSpinLockAtCurrentLevel(Host^.Lock);
  if not Host^.IsStopped then
    SetGamepadLights(Host^.Device, Lights);
  ReleaseSpinLockAtCurrentLevel(Host^.Lock);
  WakeThread;
end;

{ --- Slots ------------------------------------------------------------------------ }

{ Gives the pad a slot, and the player lights of that slot. }
procedure ConnectPad(Host: PGamepadHost);
var
  Description: TAbiGamepadDescription;
  State: TAbiGamepadState;
  Routines: TGamepadOutputRoutines;
  Lights: TAbiGamepadLights;
  PreviousLevel: TPriorityLevel;
  Slot: LongInt;
begin
  PreviousLevel := AcquireSpinLock(Host^.Lock);
  DescribeGamepadDevice(Host^.Device, Description);
  State := Host^.Device.State;
  ReleaseSpinLock(Host^.Lock, PreviousLevel);
  Routines.Rumble := @HostRumble;
  Routines.Lights := @HostLights;
  if (Description.Features and GamepadFeatureRumble) = 0 then
    Routines.Rumble := nil;
  Slot := ConnectGamepad(Description, State, Routines, Host);
  if Slot < 0 then
    Exit;
  ZeroMemory(@Lights, SizeOf(Lights));
  Lights.Slot := LongWord(Slot);
  Lights.Flags := GamepadLightsPlayer;
  Lights.Player := Slot;
  PreviousLevel := AcquireSpinLock(Host^.Lock);
  Host^.Slot := Slot;
  SetGamepadLights(Host^.Device, Lights);
  ReleaseSpinLock(Host^.Lock, PreviousLevel);
  WakeThread;
end;

procedure DisconnectPad(Host: PGamepadHost);
var
  Slot: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Host^.Lock);
  Slot := Host^.Slot;
  Host^.Slot := -1;
  ReleaseSpinLock(Host^.Lock, PreviousLevel);
  if Slot >= 0 then
    DisconnectGamepad(Slot);
end;

procedure TakeHostReport(Host: PGamepadHost; Report: PByte; Length: LongWord);
var
  Outcomes: TGamepadReportOutcomes;
  State: TAbiGamepadState;
  Slot: LongInt;
  HasMessages: Boolean;
  PreviousLevel: TPriorityLevel;
  Stamp: QWord;
begin
  Stamp := ClockNanoseconds div 1000;
  PreviousLevel := AcquireSpinLock(Host^.Lock);
  if Host^.IsStopped then
  begin
    ReleaseSpinLock(Host^.Lock, PreviousLevel);
    Exit;
  end;
  Outcomes := TakeGamepadReport(Host^.Device, Report, Length);
  State := Host^.Device.State;
  Slot := Host^.Slot;
  HasMessages := Host^.Device.Queue.Count > 0;
  ReleaseSpinLock(Host^.Lock, PreviousLevel);
  if GamepadPadLeft in Outcomes then
    DisconnectPad(Host);
  if GamepadPadArrived in Outcomes then
    ConnectPad(Host)
  else if (GamepadStateChanged in Outcomes) and (Slot >= 0) then
  begin
    UpdateGamepad(Slot, State);
    { Interrupt to event latency, kernel mode: the report to its state
      in /dev/gamepads. }
    RecordLatency(LatencyPath, MicrosecondsSince(Stamp));
  end;
  if HasMessages then
    WakeThread;
end;

{ --- The thread ------------------------------------------------------------------ }

{ Takes the host's next message (False: none, or stopped) and notes it
  is being sent. }
function TakeNextMessage(Host: PGamepadHost; out Message: TGamepadMessage): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Host^.Lock);
  Result := not Host^.IsStopped and TakeGamepadMessage(Host^.Device.Queue, Message);
  Host^.IsSending := Result;
  ReleaseSpinLock(Host^.Lock, PreviousLevel);
end;

procedure SendWhatIsQueued;
var
  Index: PtrUInt;
  Host: PGamepadHost;
  Message: TGamepadMessage;
  Sent: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  AtomicIncrement(PassesBegun);
  Index := 0;
  while Index < AtomicLoad(HostCount) do
  begin
    Host := Hosts[Index];
    Inc(Index);
    while TakeNextMessage(Host, Message) do
    begin
      Sent := Host^.Send(Host, Message);
      PreviousLevel := AcquireSpinLock(Host^.Lock);
      if Sent then
        Inc(Host^.MessagesSent)
      else
        Inc(Host^.MessagesFailed);
      Host^.IsSending := False;
      ReleaseSpinLock(Host^.Lock, PreviousLevel);
    end;
  end;
  AtomicIncrement(PassesEnded);
end;

procedure RunGamepadThread(Context: Pointer);
begin
  while True do
  begin
    WaitForEvent(WorkQueued);
    SendWhatIsQueued;
  end;
end;

function RegisterHost(Host: PGamepadHost): Boolean;
var
  Index: PtrUInt;
  PreviousLevel: TPriorityLevel;
  PreviousOwner: TLedgerOwner;
begin
  { Started by the first controller, the kernel's (every controller's). }
  if AtomicExchange(ThreadStarted, 1) = 0 then
  begin
    PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
    if CreateSystemThread(@RunGamepadThread, nil, DefaultThreadPriority, 'Gamepads', False) = nil then
      DebugWriteLine('[input] no thread for the game controllers');
    LeaveLedgerOwner(PreviousOwner);
  end;
  PreviousLevel := AcquireSpinLock(HostsLock);
  Result := False;
  { A stopped host the thread is done with gives its place. }
  Index := 0;
  while Index < HostCount do
  begin
    if HostIsIdle(Hosts[Index]) then
    begin
      Hosts[Index] := Host;
      Result := True;
      Break;
    end;
    Inc(Index);
  end;
  if not Result and (HostCount < MaximumHosts) then
  begin
    Hosts[HostCount] := Host;
    AtomicStore(HostCount, HostCount + 1);
    Result := True;
  end;
  ReleaseSpinLock(HostsLock, PreviousLevel);
end;

function StartGamepadHost(Host: PGamepadHost; const Device: TGamepadDevice; Send: TGamepadSendRoutine;
  Transport: Pointer): Boolean;
begin
  ZeroMemory(Host, SizeOf(TGamepadHost));
  InitializeSpinLock(Host^.Lock);
  Host^.Device := Device;
  Host^.Slot := -1;
  Host^.Send := Send;
  Host^.Transport := Transport;
  Result := RegisterHost(Host);
  if not Result then
    Exit;
  if Host^.Device.PadPresent then
    ConnectPad(Host);
  WakeThread;
end;

procedure StopGamepadHost(Host: PGamepadHost);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Host^.Lock);
  Host^.IsStopped := True;
  ClearGamepadMessages(Host^.Device.Queue);
  ReleaseSpinLock(Host^.Lock, PreviousLevel);
  DisconnectPad(Host);
end;

procedure UnregisterGamepadHost(Host: PGamepadHost);
const
  PollMilliseconds = 5;
var
  Index: PtrUInt;
  PreviousLevel: TPriorityLevel;
  Begun: Int64;
begin
  PreviousLevel := AcquireSpinLock(HostsLock);
  GoneHost.IsStopped := True;
  GoneHost.Slot := -1;
  Index := 0;
  while Index < HostCount do
  begin
    if Hosts[Index] = Host then
      Hosts[Index] := @GoneHost;
    Inc(Index);
  end;
  ReleaseSpinLock(HostsLock, PreviousLevel);
  { A pass that read the old pointer began before now. }
  Begun := AtomicFetchAndAdd(PassesBegun, 0);
  while AtomicFetchAndAdd(PassesEnded, 0) < Begun do
    SleepMilliseconds(PollMilliseconds);
end;

function HostIsIdle(Host: PGamepadHost): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Host^.Lock);
  Result := Host^.IsStopped and not Host^.IsSending and (Host^.Slot < 0);
  ReleaseSpinLock(Host^.Lock, PreviousLevel);
end;

procedure RestartGamepadHost(Host: PGamepadHost);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Host^.Lock);
  if not Host^.IsStopped then
    RestartGamepadDevice(Host^.Device);
  ReleaseSpinLock(Host^.Lock, PreviousLevel);
  WakeThread;
end;

procedure InitializeGamepadHosts;
begin
  { Once: a second call would reset the event the thread waits on. }
  if AtomicExchange(HostsInitialized, 1) <> 0 then
    Exit;
  InitializeSpinLock(HostsLock);
  InitializeEvent(WorkQueued, EventKindSynchronization, False);
  LatencyPath := FindLatencyPath('gamepad', EventLatencyKernelMode);
end;

end.
