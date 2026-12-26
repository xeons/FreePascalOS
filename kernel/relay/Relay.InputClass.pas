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
  The input class through the relay (DriverClassInput,
  docs/architecture/driver-framework-user-mode-u5.md): a user-mode
  driver of an input device (virtio-input) hands up Linux's input
  events (EV_KEY, EV_REL, EV_ABS with their KEY_*, BTN_*, REL_*, ABS_*
  codes) in input reports; the relay feeds them to the kernel's input
  as a keyboard of its own (relaykeyboardN: the console's input too,
  set 1 scan codes through the keyboard layouts, key repeat as the
  USB keyboards have it) and a pointing device (motion, positions
  scaled from the device's ABS_X and ABS_Y ranges, buttons, wheels).

  The relay keeps InputReads reads of DriverControlInputEvent posted.
  The first report publishes what the device has (DriverInputPublished:
  keys, relative or absolute axes, buttons, wheel; its name and axes);
  later ones bring events, each report one of Linux's EV_SYN frames.
  After a restart (and after the device goes) keys and buttons held are
  let go, so nothing stays pressed for programs.

  A device published with lock lights (DriverInputLights, 1.6) is sent
  the state of its keyboard's (DriverControlInputLights: Num, Caps and
  Scroll Lock as Linux's LED codes) when a lock key changes it, once it
  is published (as Linux's keyboard handler does at kbd_start) and
  again after a restart: one request at a time from the relay's worker,
  the newest state replacing one not yet sent.

  Linux's key codes 1-88 are set 1 scan codes; the rest of a keyboard's
  (the navigation block, the right-hand modifiers, the keypad's Enter
  and slash, the logo keys, the media keys) are E0 codes, as
  drivers/input/keyboard/atkbd.c's translation has them.
}
unit Relay.InputClass;

{$mode objfpc}

interface

uses
  Relay.Types;

function InitializeInputClass(Relay: PRelay): Boolean;
procedure InputInstanceRunning(Relay: PRelay);
procedure ServeInputClass(Relay: PRelay);
procedure WithdrawInputClass(Relay: PRelay);

{ Linux's key code as a set 1 scan code ($100 or'ed for an E0 one; 0:
  none). For the tests too. }
function ScanCodeOfLinuxKey(Code: Word): Word;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Kernel.LedgerOwners,
  Io.Manager,
  Io.TextBuffers,
  Io.InputDevice,
  Io.InputEvents,
  Io.ConsoleInput,
  Io.IdleWake,
  Io.PointerDevices,
  Drivers.KeyboardTranslation,
  Drivers.KeyboardRepeat,
  Relay.Requests,
  PendingDriversAbi,
  Debug.Output;

const
  InputReads = 4;
  ExtendedKey = $100;
  ScanCapsLock = $3A;
  ScanNumLock = $45;
  ScanScrollLock = $46;
  LinuxButtonFirst = $110;
  LinuxButtonLast = $117;
  LinuxButtonTouch = $14A;
  LinuxRelativeX = 0;
  LinuxRelativeY = 1;
  LinuxRelativeHorizontalWheel = 6;
  LinuxRelativeWheel = 8;
  LinuxAbsoluteX = 0;
  LinuxAbsoluteY = 1;
  MaximumButtons = 8;

type
  PInputRelay = ^TInputRelay;

  TInputRead = record
    Request: TIoRequest;
    Report: TAbiDriverInputReport;
    Owner: PInputRelay;
    Posted: Boolean;
  end;
  PInputRead = ^TInputRead;

  TInputRelay = record
    Relay: PRelay;
    Lock: TSpinLock;
    Reads: array[0..InputReads - 1] of TInputRead;
    Capabilities: LongWord;
    AxisX: TAbiDriverInputAxis;
    AxisY: TAbiDriverInputAxis;
    Published: Boolean;
    { The keyboard: its input device, translation and repeat. }
    Keyboard: PInputDevice;
    Keys: TKeyboardState;
    RepeatScanCode: Word;
    RepeatTimer: TTimer;
    RepeatCall: TDeferredCall;
    { The pointing device. }
    PointerSource: Word;
    PointerNoted: Boolean;
    ButtonsHeld: LongWord;
    LastX: LongInt;
    LastY: LongInt;
    Running: Boolean;
    Withdrawn: Boolean;
    Name: array[0..23] of Char;
    { The lock lights for the device (DriverInputLight* bits), owed
      when not yet sent; one request in flight at a time. }
    LightsWanted: LongWord;
    LightsOwed: Boolean;
    LightsInFlight: Boolean;
    LightsRequest: TIoRequest;
  end;

var
  KeyboardDriver: PDriverObject = nil;
  KeyboardsMade: LongWord = 0;

function PartOf(Relay: PRelay): PInputRelay;
begin
  Result := PInputRelay(Relay^.ClassPart);
end;

function ScanCodeOfLinuxKey(Code: Word): Word;
begin
  case Code of
    1..83, 86..88: Result := Code;
    89: Result := $73;  { KEY_RO }
    92: Result := $79;  { KEY_HENKAN }
    93: Result := $70;  { KEY_KATAKANAHIRAGANA }
    94: Result := $7B;  { KEY_MUHENKAN }
    96: Result := ExtendedKey or $1C;  { KEY_KPENTER }
    97: Result := ExtendedKey or $1D;  { KEY_RIGHTCTRL }
    98: Result := ExtendedKey or $35;  { KEY_KPSLASH }
    99: Result := ExtendedKey or $37;  { KEY_SYSRQ }
    100: Result := ExtendedKey or $38; { KEY_RIGHTALT }
    102: Result := ExtendedKey or $47; { KEY_HOME }
    103: Result := ExtendedKey or $48; { KEY_UP }
    104: Result := ExtendedKey or $49; { KEY_PAGEUP }
    105: Result := ExtendedKey or $4B; { KEY_LEFT }
    106: Result := ExtendedKey or $4D; { KEY_RIGHT }
    107: Result := ExtendedKey or $4F; { KEY_END }
    108: Result := ExtendedKey or $50; { KEY_DOWN }
    109: Result := ExtendedKey or $51; { KEY_PAGEDOWN }
    110: Result := ExtendedKey or $52; { KEY_INSERT }
    111: Result := ExtendedKey or $53; { KEY_DELETE }
    113: Result := ExtendedKey or $20; { KEY_MUTE }
    114: Result := ExtendedKey or $2E; { KEY_VOLUMEDOWN }
    115: Result := ExtendedKey or $30; { KEY_VOLUMEUP }
    116: Result := ExtendedKey or $5E; { KEY_POWER }
    117: Result := $59;                { KEY_KPEQUAL }
    121: Result := $7E;                { KEY_KPCOMMA }
    124: Result := $7D;                { KEY_YEN }
    125: Result := ExtendedKey or $5B; { KEY_LEFTMETA }
    126: Result := ExtendedKey or $5C; { KEY_RIGHTMETA }
    127: Result := ExtendedKey or $5D; { KEY_COMPOSE }
    142: Result := ExtendedKey or $5F; { KEY_SLEEP }
    143: Result := ExtendedKey or $63; { KEY_WAKEUP }
    163: Result := ExtendedKey or $19; { KEY_NEXTSONG }
    164: Result := ExtendedKey or $22; { KEY_PLAYPAUSE }
    165: Result := ExtendedKey or $10; { KEY_PREVIOUSSONG }
    166: Result := ExtendedKey or $24; { KEY_STOPCD }
  else
    Result := 0;
  end;
end;

function KeyRepeats(ScanCode: Word): Boolean;
begin
  Result := (ScanCode <> 0) and (ScanCode <> ScanCapsLock) and (ScanCode <> ScanNumLock) and
    (ScanCode <> ScanScrollLock);
end;

{ The keyboard's lock lights (Drivers.KeyboardTranslation's Light*
  bits) as DriverInputLight* bits. }
function DeviceLights(Lights: Byte): LongWord;
begin
  Result := 0;
  if (Lights and LightNumLock) <> 0 then
    Result := Result or DriverInputLightNumLock;
  if (Lights and LightCapsLock) <> 0 then
    Result := Result or DriverInputLightCapsLock;
  if (Lights and LightScrollLock) <> 0 then
    Result := Result or DriverInputLightScrollLock;
end;

{ Part's lock held: the lights owed to a device that has them. }
procedure OweLights(Part: PInputRelay);
begin
  if ((Part^.Capabilities and DriverInputLights) = 0) or (Part^.Keyboard = nil) then
    Exit;
  Part^.LightsWanted := DeviceLights(KeyboardLights(Part^.Keys));
  Part^.LightsOwed := True;
end;

{ Part's lock held. }
procedure SendKey(Part: PInputRelay; ScanCode: Word; Released: Boolean);
begin
  if (ScanCode = 0) or (Part^.Keyboard = nil) then
    Exit;
  if not Released then
    RequestIdleWake(IdleWakeKeyboard, ScanCode);
  if TranslateKey(Part^.Keys, Byte(ScanCode), (ScanCode and ExtendedKey) <> 0, Released) then
    OweLights(Part);
end;

{ The repeat timer's call (dispatch level). }
procedure RepeatHeldKey(Context: Pointer);
var
  Part: PInputRelay;
  PreviousLevel: TPriorityLevel;
  Rate: LongWord;
begin
  Part := PInputRelay(Context);
  PreviousLevel := AcquireSpinLock(Part^.Lock);
  if (Part^.RepeatScanCode <> 0) and not Part^.Withdrawn and not Part^.RepeatTimer.IsSet then
  begin
    SendKey(Part, Part^.RepeatScanCode, False);
    Rate := KeyRepeatRate;
    if Rate = 0 then
      Rate := 1;
    SetTimer(Part^.RepeatTimer, 1000 div Rate, Part^.RepeatCall);
  end;
  ReleaseSpinLock(Part^.Lock, PreviousLevel);
end;

procedure SendPointerEvent(Part: PInputRelay; Kind: Word; Code: LongWord; Value, X, Y: LongInt);
var
  Event: TAbiInputEvent;
begin
  FillMemory(@Event, SizeOf(Event), 0);
  Event.Kind := Kind;
  Event.Source := Part^.PointerSource;
  Event.Code := Code;
  Event.Value := Value;
  Event.X := X;
  Event.Y := Y;
  AddInputEvent(Event);
end;

function Scaled(constref Axis: TAbiDriverInputAxis; Value: LongInt): LongInt;
var
  Span: Int64;
begin
  Span := Int64(Axis.Maximum) - Axis.Minimum;
  if Span <= 0 then
    Exit(0);
  Result := LongInt((Int64(Value) - Axis.Minimum) * InputPositionMaximum div Span);
  if Result < 0 then
    Result := 0;
  if Result > InputPositionMaximum then
    Result := InputPositionMaximum;
end;

{ Every key and button held let go (a restart, a removal). }
procedure ReleaseEverything(Part: PInputRelay);
var
  PreviousLevel: TPriorityLevel;
  Button: LongWord;
begin
  PreviousLevel := AcquireSpinLock(Part^.Lock);
  Part^.RepeatScanCode := 0;
  CancelTimer(Part^.RepeatTimer);
  if Part^.Keyboard <> nil then
    ReleaseHeldKeys(Part^.Keys);
  ReleaseSpinLock(Part^.Lock, PreviousLevel);
  for Button := 1 to MaximumButtons do
    if (Part^.ButtonsHeld and (LongWord(1) shl Button)) <> 0 then
      SendPointerEvent(Part, InputEventButton, Button, 0, 0, 0);
  Part^.ButtonsHeld := 0;
end;

function CreateKeyboard(Part: PInputRelay): Boolean;
const
  OwnerReadWrite = $180;
var
  Dispatch: TDispatchTable;
  Device: PDeviceObject;
  PreviousOwner: TLedgerOwner;
begin
  Result := False;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  if KeyboardDriver = nil then
  begin
    FillMemory(@Dispatch, SizeOf(Dispatch), 0);
    Dispatch[IoFunctionRead] := @ReadInputDevice;
    KeyboardDriver := CreateDriver('relaykeyboard', Dispatch);
  end;
  CopyText(@Part^.Name[0], 'relaykeyboard', SizeOf(Part^.Name));
  AppendDecimalText(@Part^.Name[0], SizeOf(Part^.Name), KeyboardsMade);
  Device := nil;
  if KeyboardDriver <> nil then
    Device := CreateDevice(KeyboardDriver, @Part^.Name[0], DeviceKindCharacter, OwnerReadWrite, SizeOf(TInputDevice));
  LeaveLedgerOwner(PreviousOwner);
  if Device = nil then
    Exit;
  Inc(KeyboardsMade);
  Device^.IsExclusive := True;
  Part^.Keyboard := PInputDevice(Device^.Extension);
  InitializeInputDevice(Part^.Keyboard^);
  InitializeKeyboardState(Part^.Keys, Part^.Keyboard);
  AttachConsoleInput(@Part^.Name[0]);
  Result := True;
end;

procedure TakePublished(Part: PInputRelay; constref Report: TAbiDriverInputReport);
var
  Name: array[0..DriverInputNameLength - 1] of Char;
  PreviousLevel: TPriorityLevel;
begin
  if Part^.Published then
    Exit;
  Part^.Published := True;
  Part^.Capabilities := Report.Capabilities;
  Part^.AxisX := Report.AxisX;
  Part^.AxisY := Report.AxisY;
  CopyMemory(@Name[0], @Report.Name[0], SizeOf(Name));
  Name[DriverInputNameLength - 1] := #0;
  if ((Report.Capabilities and DriverInputKeys) <> 0) and (Part^.Keyboard = nil) then
    CreateKeyboard(Part);
  if (Report.Capabilities and (DriverInputRelative or DriverInputAbsolute or DriverInputButtons)) <> 0 then
  begin
    Part^.PointerSource := NewInputSource;
    NotePointerDeviceArrived;
    Part^.PointerNoted := True;
  end;
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Part^.Relay^.DriverName[0]);
  DebugWrite(': input device "');
  DebugWrite(@Name[0]);
  DebugWrite('"');
  if Part^.Keyboard <> nil then
  begin
    DebugWrite(', keyboard ');
    DebugWrite(@Part^.Name[0]);
  end;
  if Part^.PointerNoted then
    DebugWrite(', pointing device');
  if (Part^.Capabilities and DriverInputLights) <> 0 then
    DebugWrite(', lock lights');
  DebugWriteLine('');
  DebugEndMessage;
  { kbd_start: the device shown the lights as they are. }
  PreviousLevel := AcquireSpinLock(Part^.Lock);
  OweLights(Part);
  ReleaseSpinLock(Part^.Lock, PreviousLevel);
  if Part^.LightsOwed then
    SignalEvent(Part^.Relay^.Work);
end;

procedure TakeKey(Part: PInputRelay; Code: Word; Value: LongInt);
var
  ScanCode: Word;
  Button: LongWord;
  PreviousLevel: TPriorityLevel;
begin
  if ((Code >= LinuxButtonFirst) and (Code <= LinuxButtonLast)) or (Code = LinuxButtonTouch) then
  begin
    if Code = LinuxButtonTouch then
      Button := 1
    else
      Button := Code - LinuxButtonFirst + 1;
    if Value = 2 then
      Exit;
    if Value <> 0 then
      Part^.ButtonsHeld := Part^.ButtonsHeld or (LongWord(1) shl Button)
    else
      Part^.ButtonsHeld := Part^.ButtonsHeld and not (LongWord(1) shl Button);
    SendPointerEvent(Part, InputEventButton, Button, Ord(Value <> 0), 0, 0);
    Exit;
  end;
  ScanCode := ScanCodeOfLinuxKey(Code);
  if ScanCode = 0 then
    Exit;
  PreviousLevel := AcquireSpinLock(Part^.Lock);
  if Value = 0 then
  begin
    SendKey(Part, ScanCode, True);
    if Part^.RepeatScanCode = ScanCode then
    begin
      Part^.RepeatScanCode := 0;
      CancelTimer(Part^.RepeatTimer);
    end;
  end
  else if Value = 1 then
  begin
    SendKey(Part, ScanCode, False);
    { The kernel repeats (the device's own repeats, value 2, are taken
      as presses only when the kernel does not). }
    if KeyRepeats(ScanCode) then
    begin
      Part^.RepeatScanCode := ScanCode;
      SetTimer(Part^.RepeatTimer, KeyRepeatDelay, Part^.RepeatCall);
    end;
  end
  else if Part^.RepeatScanCode <> ScanCode then
    SendKey(Part, ScanCode, False);
  ReleaseSpinLock(Part^.Lock, PreviousLevel);
  if Part^.LightsOwed then
    SignalEvent(Part^.Relay^.Work);
end;

procedure TakeEvents(Part: PInputRelay; constref Report: TAbiDriverInputReport);
var
  Index: LongWord;
  Count: LongWord;
  MotionX: LongInt;
  MotionY: LongInt;
  NewX: LongInt;
  NewY: LongInt;
  Moved: Boolean;
  Item: TAbiDriverInputEventItem;
begin
  if not Part^.Published then
    Exit;
  Count := Report.Count;
  if Count > DriverInputMaximumEvents then
    Count := DriverInputMaximumEvents;
  MotionX := 0;
  MotionY := 0;
  NewX := Part^.LastX;
  NewY := Part^.LastY;
  Moved := False;
  for Index := 1 to Count do
  begin
    Item := Report.Events[Index - 1];
    case Item.Kind of
      DriverInputEventKey: TakeKey(Part, Item.Code, Item.Value);
      DriverInputEventRelative:
        case Item.Code of
          LinuxRelativeX: Inc(MotionX, Item.Value);
          LinuxRelativeY: Inc(MotionY, Item.Value);
          LinuxRelativeWheel: SendPointerEvent(Part, InputEventWheel, 0, Item.Value, 0, 0);
          LinuxRelativeHorizontalWheel: SendPointerEvent(Part, InputEventWheel, 1, Item.Value, 0, 0);
        end;
      DriverInputEventAbsolute:
        case Item.Code of
          LinuxAbsoluteX:
            begin
              NewX := Scaled(Part^.AxisX, Item.Value);
              Moved := True;
            end;
          LinuxAbsoluteY:
            begin
              NewY := Scaled(Part^.AxisY, Item.Value);
              Moved := True;
            end;
        end;
    end;
  end;
  { The frame's motion as one event (EV_SYN ends it). }
  if (MotionX <> 0) or (MotionY <> 0) then
    SendPointerEvent(Part, InputEventMotion, 0, 0, MotionX, MotionY);
  if Moved and ((NewX <> Part^.LastX) or (NewY <> Part^.LastY)) then
  begin
    SendPointerEvent(Part, InputEventPosition, 0, 0, NewX, NewY);
    Part^.LastX := NewX;
    Part^.LastY := NewY;
  end;
end;

procedure PostRead(Read: PInputRead); forward;

procedure TakeReport(Request: PIoRequest);
var
  Read: PInputRead;
  Part: PInputRelay;
begin
  Read := PInputRead(Request^.CompletionContext);
  Part := Read^.Owner;
  Read^.Posted := False;
  if Part^.Withdrawn then
    Exit;
  if (Request^.Status = ErrorNone) and (Request^.Information >= 8) and
     (Read^.Report.Size >= SizeOf(TAbiDriverInputReport)) then
    case Read^.Report.Kind of
      DriverInputPublished: TakePublished(Part, Read^.Report);
      DriverInputEvents: TakeEvents(Part, Read^.Report);
    end;
  if Request^.Status <> ErrorNoDevice then
    PostRead(Read);
end;

procedure PostRead(Read: PInputRead);
var
  Part: PInputRelay;
begin
  Part := Read^.Owner;
  if Read^.Posted or Part^.Withdrawn then
    Exit;
  FillMemory(@Read^.Request, SizeOf(TIoRequest), 0);
  FillMemory(@Read^.Report, SizeOf(TAbiDriverInputReport), 0);
  Read^.Request.Operation := IoFunctionRead;
  Read^.Request.Device := Part^.Relay^.ClassDevice;
  Read^.Request.Buffer := @Read^.Report;
  Read^.Request.Length := SizeOf(TAbiDriverInputReport);
  Read^.Request.ControlCode := DriverControlInputEvent;
  Read^.Request.Status := StatusPending;
  Read^.Request.CompletionRoutine := @TakeReport;
  Read^.Request.CompletionContext := Read;
  Read^.Posted := True;
  if SendRelayRequest(Part^.Relay, Read^.Request) <> StatusPending then
    Read^.Posted := False;
end;

function InitializeInputClass(Relay: PRelay): Boolean;
var
  Part: PInputRelay;
  Index: LongInt;
  Keyboard: PInputDevice;
  Name: array[0..23] of Char;
begin
  Keyboard := nil;
  if Relay^.ClassPart = nil then
    Relay^.ClassPart := AllocateZeroedKernelMemory(SizeOf(TInputRelay))
  else
  begin
    { The record's keyboard stays its own (its device is never
      deleted: programs may hold it), for the next device. }
    Keyboard := PartOf(Relay)^.Keyboard;
    CopyMemory(@Name[0], @PartOf(Relay)^.Name[0], SizeOf(Name));
    FillMemory(Relay^.ClassPart, SizeOf(TInputRelay), 0);
  end;
  Part := PartOf(Relay);
  if Part = nil then
    Exit(False);
  Part^.Keyboard := Keyboard;
  if Keyboard <> nil then
  begin
    CopyMemory(@Part^.Name[0], @Name[0], SizeOf(Name));
    InitializeKeyboardState(Part^.Keys, Keyboard);
  end;
  Part^.Relay := Relay;
  InitializeSpinLock(Part^.Lock);
  InitializeTimer(Part^.RepeatTimer);
  InitializeDeferredCall(Part^.RepeatCall, @RepeatHeldKey, Part);
  for Index := 0 to InputReads - 1 do
    Part^.Reads[Index].Owner := Part;
  Result := True;
end;

procedure InputInstanceRunning(Relay: PRelay);
var
  Part: PInputRelay;
  Index: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  Part := PartOf(Relay);
  if (Part = nil) or Part^.Withdrawn then
    Exit;
  { The last instance's keys are not held any more; its lights are sent
    to the new one. }
  if Part^.Running then
  begin
    ReleaseEverything(Part);
    PreviousLevel := AcquireSpinLock(Part^.Lock);
    OweLights(Part);
    ReleaseSpinLock(Part^.Lock, PreviousLevel);
  end;
  Part^.Running := True;
  for Index := 0 to InputReads - 1 do
    PostRead(@Part^.Reads[Index]);
end;

procedure LightsDone(Request: PIoRequest);
var
  Part: PInputRelay;
begin
  Part := PInputRelay(Request^.CompletionContext);
  Part^.LightsInFlight := False;
  { Not taken (the instance ended first): the next one is sent them at
    its start. }
  if (Request^.Status <> ErrorNone) and (Request^.Status <> ErrorNoDevice) then
    Part^.LightsOwed := True;
  if Part^.LightsOwed then
    SignalEvent(Part^.Relay^.Work);
end;

procedure ServeInputClass(Relay: PRelay);
var
  Part: PInputRelay;
  PreviousLevel: TPriorityLevel;
  Lights: LongWord;
  Send: Boolean;
begin
  Part := PartOf(Relay);
  if (Part = nil) or Part^.Withdrawn then
    Exit;
  Send := False;
  Lights := 0;
  PreviousLevel := AcquireSpinLock(Part^.Lock);
  if Part^.LightsOwed and not Part^.LightsInFlight and Part^.Running then
  begin
    Part^.LightsOwed := False;
    Part^.LightsInFlight := True;
    Lights := Part^.LightsWanted;
    Send := True;
  end;
  ReleaseSpinLock(Part^.Lock, PreviousLevel);
  if not Send then
    Exit;
  FillMemory(@Part^.LightsRequest, SizeOf(TIoRequest), 0);
  Part^.LightsRequest.Operation := IoFunctionControl;
  Part^.LightsRequest.Device := Relay^.ClassDevice;
  Part^.LightsRequest.ControlCode := DriverControlInputLights;
  Part^.LightsRequest.ControlArgument := Lights;
  Part^.LightsRequest.Status := StatusPending;
  Part^.LightsRequest.CompletionRoutine := @LightsDone;
  Part^.LightsRequest.CompletionContext := Part;
  if SendRelayRequest(Relay, Part^.LightsRequest) <> StatusPending then
    Part^.LightsInFlight := False;
end;

procedure WithdrawInputClass(Relay: PRelay);
var
  Part: PInputRelay;
begin
  Part := PartOf(Relay);
  if (Part = nil) or Part^.Withdrawn then
    Exit;
  ReleaseEverything(Part);
  Part^.Withdrawn := True;
  if Part^.PointerNoted then
    NotePointerDeviceGone;
  Part^.PointerNoted := False;
  if Part^.PointerSource <> 0 then
    ForgetInputSource(Part^.PointerSource);
end;

end.
