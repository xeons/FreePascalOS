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
  The lock lights of USB keyboards.

  A lock key is handled at dispatch level (in the report's deferred
  call), but telling the keyboard to light up takes a control transfer
  (SET_REPORT), which waits. So the keyboard only notes the lights it
  wants (SetWantedLights) and wakes the "UsbLights" thread, which sends
  each keyboard whose lights differ from the last ones sent what it now
  wants, through the routine the HID driver gave (it knows the report's
  layout and the interface). A keyboard that refuses is not asked again
  until its lights change once more.
}
unit Drivers.UsbKeyboardLights;

{$mode objfpc}

interface

const
  NothingSent = High(PtrUInt);

type
  { Sends Lights (HidLight* bits) to the keyboard; False if it failed. }
  TSendLightsRoutine = function(Context: Pointer; Lights: Byte): Boolean;

  PKeyboardLights = ^TKeyboardLights;
  { One of the keyboard's lights in the lights class. }
  TKeyboardLockLight = record
    Owner: PKeyboardLights;
    Bit: Byte;
    { Its class light (a PLight) while a keyboard uses the record. }
    Light: Pointer;
  end;

  TKeyboardLights = record
    Routine: TSendLightsRoutine;
    Context: Pointer;
    { What the keyboard should show, and what it was last sent
      (NothingSent: nothing yet, or forgotten after waking). }
    Wanted: PtrUInt;
    Sent: PtrUInt;
    IsRegistered: Boolean;
    { The keyboard's input device, for the log. }
    Name: array[0..15] of Char;
    { With the lights class (input-leds): its lights' triggers say what
      is shown (HidLight* bits in ClassShown), not the keyboard's own
      lock state. }
    UsesClass: Boolean;
    ClassShown: PtrUInt;
    LockLights: array[0..2] of TKeyboardLockLight;
  end;

{ Registers Lights (kept by the caller for good) with the thread, which
  is started the first time. Passive level. }
procedure RegisterKeyboardLights(Lights: PKeyboardLights);
{ The keyboard's lock lights in the lights class, under Node (the
  interface's node; nil: the system's), and taken away when the
  keyboard stops (held, with its node, across a driver's restart).
  Passive level. }
procedure AttachLockLights(Lights: PKeyboardLights; Node: Pointer);
procedure DetachLockLights(Lights: PKeyboardLights);
{ Sets the routine that sends the lights (nil: the keyboard has none).
  Passive level: waits while the old routine is sending, so its context
  may be freed once this returns. }
procedure SetSendLightsRoutine(Lights: PKeyboardLights; Routine: TSendLightsRoutine; Context: Pointer);
{ The keyboard should show Wanted (HidLight* bits); any level. }
procedure SetWantedLights(Lights: PKeyboardLights; Wanted: Byte);
{ The keyboard forgot what it showed (woken from suspend to RAM): it is
  sent its lights again. }
procedure ResendLights(Lights: PKeyboardLights);
{ Lights reports sent so far (for coretest's input check). }
function LightsReportsSent: QWord;

implementation

uses
  Runtime.Atomic,
  Drivers.HidReports,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Kernel.Threads,
  Processes.Thread,
  Runtime.Text,
  Io.DeviceNodes,
  Io.Lights,
  Debug.Output;

const
  { As many as Drivers.UsbKeyboard keeps. }
  MaximumKeyboards = 16;

var
  Keyboards: array[0..MaximumKeyboards - 1] of PKeyboardLights;
  KeyboardCount: PtrUInt;
  LightsChanged: TEvent;
  { Held while a routine sends: a routine changed (its keyboard gone,
    its context about to be freed) is not running any more. }
  SendLock: TMutex;
  ThreadStarted: Boolean;
  ReportsSent: Int64;

function LightsReportsSent: QWord;
begin
  Result := QWord(AtomicFetchAndAdd(ReportsSent, 0));
end;

procedure WriteLightsSent(Lights: PKeyboardLights; Wanted: Byte; Sent: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('input');
  DebugWrite(@Lights^.Name[0]);
  if Sent then
    DebugWrite(' lights:')
  else
    DebugWrite(' refused the lights:');
  if Wanted = 0 then
    DebugWrite(' off');
  if (Wanted and HidLightNumLock) <> 0 then
    DebugWrite(' Num Lock');
  if (Wanted and HidLightCapsLock) <> 0 then
    DebugWrite(' Caps Lock');
  if (Wanted and HidLightScrollLock) <> 0 then
    DebugWrite(' Scroll Lock');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SendWhatChanged;
var
  Index: PtrUInt;
  Lights: PKeyboardLights;
  Wanted: PtrUInt;
  Sent: Boolean;
begin
  Index := 0;
  while Index < AtomicLoad(KeyboardCount) do
  begin
    Lights := Keyboards[Index];
    Inc(Index);
    if Lights^.UsesClass then
      Wanted := AtomicLoad(Lights^.ClassShown)
    else
      Wanted := AtomicLoad(Lights^.Wanted);
    if (Lights^.Routine = nil) or (Wanted = Lights^.Sent) then
      Continue;
    { Noted first: a change while sending is sent next time round. }
    Lights^.Sent := Wanted;
    AcquireMutex(SendLock);
    Sent := (Lights^.Routine <> nil) and Lights^.Routine(Lights^.Context, Byte(Wanted));
    ReleaseMutex(SendLock);
    if Sent then
      AtomicIncrement(ReportsSent);
    WriteLightsSent(Lights, Byte(Wanted), Sent);
  end;
end;

procedure RunLightsThread(Context: Pointer);
begin
  while True do
  begin
    WaitForEvent(LightsChanged);
    SendWhatChanged;
  end;
end;

const
  LockLightBits: array[0..2] of Byte = (HidLightNumLock, HidLightCapsLock, HidLightScrollLock);
  LockLightSuffixes: array[0..2] of PChar = ('::numlock', '::capslock', '::scrolllock');
  LockLightTriggers: array[0..2] of PChar = ('kbd-numlock', 'kbd-capslock', 'kbd-scrolllock');

{ The lights thread's setter of one lock light. }
function SetLockLight(Context: Pointer; Brightness: LongWord): Boolean;
var
  Light: ^TKeyboardLockLight;
  Shown: PtrUInt;
begin
  Light := Context;
  repeat
    Shown := AtomicLoad(Light^.Owner^.ClassShown);
  until AtomicCompareExchange(Light^.Owner^.ClassShown,
    (Shown and not PtrUInt(Light^.Bit)) or PtrUInt(Ord(Brightness <> 0) * Light^.Bit), Shown) = Shown;
  SignalEvent(LightsChanged);
  Result := True;
end;

{ The keyboard's three lights as input-leds names them. }
procedure AttachLockLights(Lights: PKeyboardLights; Node: Pointer);
var
  Index: LongInt;
  Name: array[0..31] of Char;
  Registered: LongInt;
begin
  Registered := 0;
  Lights^.ClassShown := Lights^.Wanted;
  for Index := 0 to 2 do
  begin
    Lights^.LockLights[Index].Owner := Lights;
    Lights^.LockLights[Index].Bit := LockLightBits[Index];
    CopyText(@Name[0], @Lights^.Name[0], 16);
    CopyText(@Name[TextLength(@Name[0])], LockLightSuffixes[Index], 16);
    if Lights^.LockLights[Index].Light = nil then
      Lights^.LockLights[Index].Light := RegisterLight(PDeviceNode(Node), @Name[0], 1,
        Ord(Lights^.Wanted and LockLightBits[Index] <> 0), LockLightTriggers[Index], @SetLockLight,
        @Lights^.LockLights[Index]);
    if Lights^.LockLights[Index].Light <> nil then
      Inc(Registered);
  end;
  Lights^.UsesClass := Registered = 3;
  SetLightTriggerState('kbd-numlock', (Lights^.Wanted and HidLightNumLock) <> 0);
  SetLightTriggerState('kbd-capslock', (Lights^.Wanted and HidLightCapsLock) <> 0);
  SetLightTriggerState('kbd-scrolllock', (Lights^.Wanted and HidLightScrollLock) <> 0);
end;

procedure DetachLockLights(Lights: PKeyboardLights);
var
  Index: LongInt;
begin
  Lights^.UsesClass := False;
  for Index := 0 to 2 do
    if Lights^.LockLights[Index].Light <> nil then
    begin
      UnregisterLight(PLight(Lights^.LockLights[Index].Light));
      Lights^.LockLights[Index].Light := nil;
    end;
end;

procedure RegisterKeyboardLights(Lights: PKeyboardLights);
var
  PreviousOwner: TLedgerOwner;
  Thread: Pointer;
begin
  if not ThreadStarted then
  begin
    InitializeEvent(LightsChanged, EventKindSynchronization, False);
    InitializeMutex(SendLock);
    { Every keyboard's: the kernel's. }
    PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
    Thread := CreateSystemThread(@RunLightsThread, nil, DefaultThreadPriority, 'UsbLights', False);
    LeaveLedgerOwner(PreviousOwner);
    if Thread = nil then
    begin
      DebugWriteLine('[usb] no thread for the keyboard lights');
      Exit;
    end;
    ThreadStarted := True;
  end;
  if AtomicLoad(KeyboardCount) = MaximumKeyboards then
    Exit;
  Lights^.Sent := NothingSent;
  Keyboards[KeyboardCount] := Lights;
  AtomicStore(KeyboardCount, KeyboardCount + 1);
  Lights^.IsRegistered := True;
end;

procedure SetSendLightsRoutine(Lights: PKeyboardLights; Routine: TSendLightsRoutine; Context: Pointer);
begin
  if ThreadStarted then
    AcquireMutex(SendLock);
  Lights^.Routine := nil;
  Lights^.Context := Context;
  Lights^.Routine := Routine;
  if ThreadStarted then
    ReleaseMutex(SendLock);
  if Lights^.IsRegistered then
    SignalEvent(LightsChanged);
end;

procedure SetWantedLights(Lights: PKeyboardLights; Wanted: Byte);
begin
  AtomicStore(Lights^.Wanted, PtrUInt(Wanted));
  { The keyboard triggers (drivers/tty/vt/keyboard.c's kbd-*lock): the
    lights class shows them on every light that follows them. }
  SetLightTriggerState('kbd-numlock', (Wanted and HidLightNumLock) <> 0);
  SetLightTriggerState('kbd-capslock', (Wanted and HidLightCapsLock) <> 0);
  SetLightTriggerState('kbd-scrolllock', (Wanted and HidLightScrollLock) <> 0);
  if Lights^.IsRegistered then
    SignalEvent(LightsChanged);
end;

procedure ResendLights(Lights: PKeyboardLights);
begin
  Lights^.Sent := NothingSent;
  if Lights^.IsRegistered then
    SignalEvent(LightsChanged);
end;

end.
