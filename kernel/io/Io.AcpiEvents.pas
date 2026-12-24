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
  ACPI events: the power and sleep buttons and general purpose events.

  Every ACPI event raises the SCI (Io.AcpiHardware). Its handler reads
  the fixed events' status: the power and sleep buttons are cleared and
  noted; each general purpose event that fired is disabled (it may be
  level triggered) and noted. Then a deferred call wakes the event
  thread (RunAcpiEvents), which does what may take long or run AML:
  - a GPE runs its handler method, \_GPE._Lnn (level: then its status is
    cleared) or _Enn (edge: cleared first), and is enabled again; a GPE
    a driver took (RegisterGpeHandler: the embedded controller's) runs
    the driver's routine instead;
  - a button press goes to the power policy (the handler the kernel
    gave), and so does a Notify of 0x80 to a power or sleep button
    device the button driver has (PNP0C0C, PNP0C0E: buttons with
    control methods; Io.AcpiCoreDrivers); the fixed buttons are enabled
    when the button driver has their nodes (LNXPWRBN, LNXSLPBN); other
    notifications go to the handlers registered for them
    (RegisterNotifyHandler: thermal zones, processors), each of which
    may only note it (AML is running), and are logged.

  The SCI is the ISA IRQ the FADT names, routed through the MADT's
  overrides; without one it is level triggered, active low (ACPI's
  rule). It may be shared.
}
unit Io.AcpiEvents;

{$mode objfpc}
{$pointermath on}

interface

type
  TPowerEvent = (PowerEventPowerButton, PowerEventSleepButton);
  TPowerEventHandler = procedure(Event: TPowerEvent);
  { A GPE's routine, in the event thread (interpreter unlocked). }
  TGpeHandler = procedure(Number: LongWord);
  { Told of a Notify while AML runs: True if it was for it. }
  TNotifyHandler = function(Node: Pointer; Value: QWord): Boolean;

{ Takes GPE Number (before InitializeAcpiEvents). }
procedure RegisterGpeHandler(Number: LongWord; Handler: TGpeHandler);
procedure RegisterNotifyHandler(Handler: TNotifyHandler);

{ After the namespace is loaded: ACPI mode, the SCI, the buttons and the
  GPEs that have methods. False if there is no ACPI fixed hardware. }
function InitializeAcpiEvents(Handler: TPowerEventHandler): Boolean;
{ The event thread (it runs AML: give it a large stack). }
procedure RunAcpiEvents(Context: Pointer);

{ Suspend to idle: every GPE off but the wake sources' (Io.AcpiWake)
  and those drivers took (the embedded controller's, whose events come
  through while asleep), the fixed power and sleep buttons on, and the
  clock's event with an alarm set. Then each wake source that fires
  asks to wake (Io.IdleWake) instead of going to the power policy. }
procedure EnterIdleWakeEnables;
{ Back to the enables of a running machine. }
procedure LeaveIdleWakeEnables;
{ The button driver's list changed (docs/architecture/stop-and-start.md):
  the fixed power and sleep buttons enabled as it has them now (a
  stopped one's event is off, as Linux removes its fixed event
  handler). }
procedure FollowFixedButtons;

implementation

uses
  Io.AcpiCoreDrivers,
  Runtime.Atomic,
  Kernel.Arch.TrapFrame,
  Kernel.DeferredCalls,
  Kernel.Events,
  Firmware.Madt,
  Firmware.AmlHost,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceIds,
  Firmware.AcpiSleepStates,
  Io.AcpiHardware,
  Io.AcpiNamespace,
  Io.InterruptRouting,
  Io.PowerManagement,
  Io.AcpiSleep,
  Io.AcpiWake,
  Io.IdleWake,
  Debug.Output,
  Debug.RepeatGate;

const
  MaximumGpes = 256;
  MaximumNotifyHandlers = 16;
  { Notify values. }
  NotifyButtonPressed = $80;

var
  PowerPolicy: TPowerEventHandler;
  WakeCall: TDeferredCall;
  WorkArrived: TEvent;
  { Noted by the SCI's handler, taken by the event thread. }
  PendingFixed: PtrUInt;
  PendingGpes: array[0..MaximumGpes div 64 - 1] of PtrUInt;
  { GPEs with a handler method (only those are ever enabled). }
  HandledGpes: array[0..MaximumGpes div 32 - 1] of LongWord;
  GpeCount: LongWord;
  { Button presses that came as Notify while AML ran. }
  NotifiedButtons: PtrUInt;
  GpeHandlers: array[0..MaximumGpes - 1] of TGpeHandler;
  NotifyHandlers: array[0..MaximumNotifyHandlers - 1] of TNotifyHandler;
  NotifyHandlerCount: Integer = 0;

procedure RegisterGpeHandler(Number: LongWord; Handler: TGpeHandler);
begin
  if Number < MaximumGpes then
    GpeHandlers[Number] := Handler;
end;

procedure RegisterNotifyHandler(Handler: TNotifyHandler);
begin
  if NotifyHandlerCount < MaximumNotifyHandlers then
  begin
    NotifyHandlers[NotifyHandlerCount] := Handler;
    Inc(NotifyHandlerCount);
  end;
end;

{ --- The SCI -------------------------------------------------------------------- }

var
  { Suspend to idle's enables are in place (EnterIdleWakeEnables). }
  IdleWakeMode: Boolean = False;

function GpeIsHandled(Number: LongWord): Boolean;
begin
  Result := (HandledGpes[Number div 32] and (LongWord(1) shl (Number mod 32))) <> 0;
end;

{ Suspended to idle: the buttons and the alarm wake the machine. }
procedure TakeIdleFixedEvents;
var
  Status: Word;
  Reasons: LongWord;
begin
  Status := ReadPm1Status and ReadPm1Enable and (Pm1PowerButton or Pm1SleepButton or Pm1RealTimeClock);
  if Status = 0 then
    Exit;
  ClearPm1Status(Status);
  Reasons := 0;
  if (Status and Pm1PowerButton) <> 0 then
    Reasons := Reasons or IdleWakePowerButton;
  if (Status and Pm1SleepButton) <> 0 then
    Reasons := Reasons or IdleWakeSleepButton;
  if (Status and Pm1RealTimeClock) <> 0 then
    Reasons := Reasons or IdleWakeAlarm;
  RequestIdleWake(Reasons, 0);
end;

procedure HandleSci(Frame: PTrapFrame; Context: Pointer);
var
  Status: Word;
  Number: Integer;
  Noticed: Boolean;
begin
  Noticed := False;
  if IdleWakeMode then
    TakeIdleFixedEvents
  else
  begin
    Status := ReadPm1Status and ReadPm1Enable and (Pm1PowerButton or Pm1SleepButton);
    if Status <> 0 then
    begin
      ClearPm1Status(Status);
      AtomicOr(PendingFixed, Status);
      Noticed := True;
    end;
  end;
  if GpeCount > 0 then
    for Number := 0 to GpeCount - 1 do
      if GpeIsEnabled(Number) and GpeIsSet(Number) then
      begin
        if IdleWakeMode and GpeIsArmedForIdleWake(Number) then
          RequestIdleWake(IdleWakeDevice, Number);
        if GpeIsHandled(Number) then
        begin
          { Off until its method has run: a level triggered one would
            fire again at once. }
          EnableGpe(Number, False);
          AtomicOr(PendingGpes[Number div 64], PtrUInt(1) shl (Number mod 64));
          Noticed := True;
        end
        else if IdleWakeMode then
        begin
          { A wake source without a method: it did its part. }
          EnableGpe(Number, False);
          ClearGpe(Number);
        end;
      end;
  if Noticed then
    QueueDeferredCall(WakeCall);
end;

procedure WakeEventThread(Context: Pointer);
begin
  SignalEvent(WorkArrived);
end;

{ --- Notify ------------------------------------------------------------------------ }

var
  { Written under the AML interpreter's lock (Notify runs in AML). }
  NotifyLogGate: TRepeatGate;

procedure HandleNotify(Node: Pointer; Value: QWord);
var
  Path: array[0..79] of Char;
  Index: Integer;
  Handled: Boolean;
  LeftOut: LongWord;
begin
  if Value = NotifyButtonPressed then
  begin
    if DeviceHasId(PAmlNode(Node), 'PNP0C0C') and AcpiDriverHasNode(AcpiDriverButton, Node) then
    begin
      { Suspended to idle, the press only wakes the machine. }
      if IdleWakeIsArmed then
        RequestIdleWake(IdleWakePowerButton, 0)
      else
        AtomicOr(NotifiedButtons, Pm1PowerButton);
      Exit;
    end;
    if DeviceHasId(PAmlNode(Node), 'PNP0C0E') and AcpiDriverHasNode(AcpiDriverButton, Node) then
    begin
      if IdleWakeIsArmed then
        RequestIdleWake(IdleWakeSleepButton, 0)
      else
        AtomicOr(NotifiedButtons, Pm1SleepButton);
      Exit;
    end;
  end;
  Handled := False;
  for Index := 0 to NotifyHandlerCount - 1 do
    if NotifyHandlers[Index](Node, Value) then
      Handled := True;
  NodePathText(PAmlNode(Node), @Path[0], SizeOf(Path));
  { A notification the firmware sends over and over (a battery's while
    it charges) is written once a minute. }
  if not PassRepeatGate(NotifyLogGate, RepeatGateTextKey(@Path[0]) xor Value, LeftOut) then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('acpi');
  if Handled then
    DebugWrite('notify (handled) ')
  else
    DebugWrite('notify ');
  DebugWrite(@Path[0]);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 2);
  DebugWriteLeftOut(LeftOut);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- The event thread ------------------------------------------------------------- }

procedure RunGpeMethod(Number: LongWord);
var
  Method: PAmlNode;
  LevelTriggered: Boolean;
  Ignored: TAmlValue;
begin
  if (Number < MaximumGpes) and Assigned(GpeHandlers[Number]) then
  begin
    ClearGpe(Number);
    GpeHandlers[Number](Number);
    EnableGpe(Number, True);
    Exit;
  end;
  Method := GpeMethodOf(Number, LevelTriggered);
  if not LevelTriggered then
    ClearGpe(Number);
  if Method <> nil then
  begin
    LockAmlInterpreter;
    if EvaluateNode(Method, nil, 0, Ignored) then
      ReleaseValue(Ignored);
    UnlockAmlInterpreter;
  end;
  if LevelTriggered then
    ClearGpe(Number);
  EnableGpe(Number, True);
end;

procedure ReportButton(Bits: PtrUInt);
begin
  if (Bits and Pm1PowerButton) <> 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('acpi');
    DebugWriteLine('power button pressed');
    DebugEndMessage;
    PowerPolicy(PowerEventPowerButton);
  end;
  if (Bits and Pm1SleepButton) <> 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('acpi');
    DebugWriteLine('sleep button pressed');
    DebugEndMessage;
    PowerPolicy(PowerEventSleepButton);
  end;
end;

procedure RunAcpiEvents(Context: Pointer);
var
  Index: Integer;
  Bits: PtrUInt;
  Bit: Integer;
begin
  while True do
  begin
    WaitForEvent(WorkArrived);
    for Index := 0 to High(PendingGpes) do
    begin
      Bits := AtomicExchange(PendingGpes[Index], 0);
      for Bit := 0 to 63 do
        if (Bits and (PtrUInt(1) shl Bit)) <> 0 then
          RunGpeMethod(LongWord(Index) * 64 + LongWord(Bit));
    end;
    ReportButton(AtomicExchange(PendingFixed, 0) or AtomicExchange(NotifiedButtons, 0));
  end;
end;

{ --- Setting up ------------------------------------------------------------------- }

function ConnectSci: Boolean;
var
  Irq: Byte;
  Routing: TIsaInterruptRouting;
begin
  Irq := Byte(AcpiHardware.SciInterrupt);
  if IsaInterruptIsOverridden(Irq) then
  begin
    Routing := RoutingOfIsaInterrupt(Irq);
    Result := ConnectOwnedGlobalInterrupt(Routing.GlobalInterrupt, Routing.LevelTriggered, Routing.ActiveLow,
      @HandleSci, nil, NamedInterruptOwner('acpi'));
  end
  else
    Result := ConnectOwnedGlobalInterrupt(Irq, True, True, @HandleSci, nil, NamedInterruptOwner('acpi'));
end;

{ Every GPE off and cleared; those with a method on. }
function EnableHandledGpes: Integer;
var
  Number: Integer;
  LevelTriggered: Boolean;
begin
  Result := 0;
  GpeCount := AcpiHardware.GpeCount;
  if GpeCount > MaximumGpes then
    GpeCount := MaximumGpes;
  if GpeCount = 0 then
    Exit;
  for Number := 0 to GpeCount - 1 do
  begin
    EnableGpe(Number, False);
    ClearGpe(Number);
    if (GpeMethodOf(Number, LevelTriggered) <> nil) or Assigned(GpeHandlers[Number]) then
    begin
      HandledGpes[Number div 32] := HandledGpes[Number div 32] or (LongWord(1) shl (Number mod 32));
      EnableGpe(Number, True);
      Inc(Result);
    end;
  end;
end;

procedure ReportEvents(Gpes: Integer);
begin
  DebugBeginMessage;
  DebugWriteTag('acpi');
  DebugWrite('events: SCI on IRQ ');
  DebugWriteDecimal(AcpiHardware.SciInterrupt);
  if AcpiHardware.FixedPowerButton then
    DebugWrite(', power button');
  if AcpiHardware.FixedSleepButton then
    DebugWrite(', sleep button');
  DebugWrite(', ');
  DebugWriteDecimal(Gpes);
  DebugWriteLine(' GPEs with methods');
  DebugEndMessage;
end;

{ The enables of the buttons and handled GPEs, as set up. }
var
  EnabledFixed: Word;

procedure WriteEnables;
var
  Number: Integer;
begin
  WritePm1Enable(0);
  ClearPm1Status(Pm1StatusBits);
  if GpeCount > 0 then
    for Number := 0 to GpeCount - 1 do
    begin
      EnableGpe(Number, False);
      ClearGpe(Number);
      if (HandledGpes[Number div 32] and (LongWord(1) shl (Number mod 32))) <> 0 then
        EnableGpe(Number, True);
    end;
  WritePm1Enable(EnabledFixed);
end;

{ After suspend to RAM: ACPI mode and \_WAK, then the enables again
  (the hardware was reset). Suspend to idle kept them, and puts its own
  back itself (LeaveIdleWakeEnables). }
procedure ResumeAcpi(Context: Pointer);
begin
  if SuspendingToIdle then
    Exit;
  FinishResumeFromRam;
  WriteEnables;
end;

procedure EnterIdleWakeEnables;
var
  Number: Integer;
  Enables: Word;
begin
  if GpeCount > 0 then
    for Number := 0 to GpeCount - 1 do
      if GpeIsArmedForIdleWake(Number) then
      begin
        ClearGpe(Number);
        EnableGpe(Number, True);
      end
      else if not Assigned(GpeHandlers[Number]) then
        EnableGpe(Number, False);
  Enables := EnabledFixed;
  if IdleWakeAlarmIsArmed then
    Enables := Enables or Pm1RealTimeClock;
  ClearPm1Status(Pm1RealTimeClock);
  IdleWakeMode := True;
  WritePm1Enable(Enables);
end;

procedure LeaveIdleWakeEnables;
begin
  IdleWakeMode := False;
  WriteEnables;
end;

var
  EventsInitialized: Boolean;

{ The fixed buttons' enables the button driver's list asks for. }
function BoundFixedEnables: Word;
var
  PowerBound: Boolean;
  SleepBound: Boolean;
begin
  { The fixed buttons the button driver has (their nodes, LNXPWRBN and
    LNXSLPBN, are the FADT's: Io.AcpiBus). }
  FixedButtonsBound(PowerBound, SleepBound);
  Result := 0;
  if AcpiHardware.FixedPowerButton and PowerBound then
    Result := Result or Pm1PowerButton;
  if AcpiHardware.FixedSleepButton and SleepBound then
    Result := Result or Pm1SleepButton;
end;

procedure FollowFixedButtons;
begin
  if not EventsInitialized then
    Exit;
  EnabledFixed := BoundFixedEnables;
  if not IdleWakeMode then
    WritePm1Enable(EnabledFixed);
end;

function InitializeAcpiEvents(Handler: TPowerEventHandler): Boolean;
var
  Enabled: Word;
  Gpes: Integer;
begin
  Result := False;
  if not AcpiNamespaceIsLoaded or not InitializeAcpiHardware or not EnableAcpiMode then
    Exit;
  PowerPolicy := Handler;
  InitializeEvent(WorkArrived, EventKindSynchronization, False);
  InitializeDeferredCall(WakeCall, @WakeEventThread, nil);
  { Fixed events off and cleared, then the buttons on. }
  WritePm1Enable(0);
  ClearPm1Status(Pm1StatusBits);
  LockAmlInterpreter;
  Gpes := EnableHandledGpes;
  AmlHost.Notify := @HandleNotify;
  UnlockAmlInterpreter;
  if not ConnectSci then
    Exit;
  Enabled := BoundFixedEnables;
  WritePm1Enable(Enabled);
  EnabledFixed := Enabled;
  EventsInitialized := True;
  RegisterPowerHandler('ACPI', PowerStageFirmware, nil, @ResumeAcpi, nil);
  ReportEvents(Gpes);
  Result := True;
end;

end.
