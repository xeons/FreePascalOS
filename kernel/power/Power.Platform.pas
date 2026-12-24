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
  A laptop's platform: the lid, the AC adapter, ACPI's backlight and the
  Framework embedded controller, on a thread of their own ("Platform",
  with the large stack AML needs).

  At start the thread finds the ACPI devices (Firmware.AcpiLaptopDevices)
  and reads the lid and the adapters; a display output with _BCL and
  _BCM becomes the "acpi-video" backlight (Io.Backlight: a graphics
  driver's own control wins over it); then the Framework embedded
  controller is looked for (Drivers.FrameworkEc, on Framework machines
  only). Then it waits: a Notify on the lid or an adapter (noted by the
  handler while AML runs) has it read them again; every 5 seconds the
  controller's memory map is read again (and, without an ACPI lid, its
  lid switch is the lid). Machines without these (QEMU's) have nothing
  to find, and nothing happens.

  The lid closing (an input event, InputEventSwitch, for the display
  server, and a log line "[lid] closed") does what the lid action says
  (PlatformControlLidAction, kept by the system settings service):
    LidActionSuspend  suspend the way the machine prefers
                      (Processes.Suspend): to RAM if the firmware offers
                      S3 and does not ask for modern standby, to idle
                      otherwise (the Framework Laptop 16); if suspending
                      fails the backlight goes off instead (the
                      default);
    LidActionBlank    the backlight goes off until the lid opens;
    LidActionNothing  only the log line.
  Opening it turns the backlight back on. Suspended to idle, the lid's
  Notify asks to wake (Io.IdleWake), and the wake is checked with _LID:
  a lid still closed (the controller's chatter) sends the machine back
  to sleep.

  At start the AMD PMC (Drivers.AmdPmc) and the LPS0 device
  (Io.LowPowerStandby) are looked for too, so the boot log says what
  suspend to idle will have.

  GetPlatformState gathers all of it for CallGetPlatformState.

  The ac and button drivers can stop and start again
  (docs/architecture/stop-and-start.md): told so, the thread takes the
  lid and adapters they have now (a stopped lid is no lid: its state
  unknown, no events; one started again is read as at start), the
  fixed buttons are enabled as the button driver has them
  (Io.AcpiEvents), suspend to idle finds its LPS0 device again, and the
  AMD PMC is let go of (its mappings) and found again.
}
unit Power.Platform;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

{ After the ACPI events are set up (the thread runs with or without
  ACPI: the controller needs none). }
procedure StartPlatform;
procedure GetPlatformState(out State: TAbiPlatformState);
{ CallSetPlatformControl: 0 or an Error* code. }
function SetPlatformControl(Control: LongWord; Value: QWord): LongInt;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Io.PlatformDevices,
  Io.DeviceNodes,
  Io.AcpiCoreDrivers,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Clock,
  Kernel.Scheduler,
  Firmware.AmlNamespace,
  Firmware.AcpiLaptopDevices,
  Io.AcpiNamespace,
  Io.AcpiEvents,
  Io.AcpiSleep,
  Io.Backlight,
  Io.AcpiVideoKeys,
  Io.InputEvents,
  Drivers.ChromeEcCommands,
  Drivers.FrameworkEc,
  Drivers.ChromeEcCellDrivers,
  Io.IdleWake,
  Io.LowPowerStandby,
  Io.PowerManagement,
  Io.KeyboardBacklight,
  Io.AmbientLight,
  Drivers.AmdPmc,
  Drivers.FrameworkUsbPorts,
  Power.AcpiSupplies,
  Processes.SuspendToIdle,
  AmbientBrightness,
  Usb4.Domains,
  Processes.Thread,
  Processes.Suspend,
  BacklightLevels,
  Debug.Output;

const
  PlatformStackSize = 256 * 1024;
  PlatformPriority = 18;
  PollMilliseconds = 5000;
  NotifyStatusChanged = $80;

var
  Devices: TAcpiLaptopDevices;
  BacklightNode: PAmlNode;
  FirmwareLevels: TFirmwareLevels;
  StateLock: TSpinLock;
  LidState: LongWord = PlatformStateUnknown;
  AdapterState: LongWord = PlatformStateUnknown;
  LidAction: LongWord = LidActionSuspend;
  CanSuspend: Boolean;
  { Automatic brightness (PlatformControlAutoBrightness, off by
    default): the ambient light read every second sets the backlight. }
  AutoBrightness: Boolean = False;
  Ambient: TAmbientBrightness;
  { Noted by the Notify handler. }
  LidChanged: Boolean;
  AdapterChanged: Boolean;
  WorkArrived: TEvent;
  InputSource: Word;
  { The ac or button driver's list changed (noted by their hook). }
  BoundDevicesChanged: Boolean;
  ThreadStarted: Boolean;
  { Each change noted and the last one the thread followed (under
    StateLock): the hook waits for its own, so a stop and the start
    after it are not followed as one. }
  ChangesNoted: LongWord;
  ChangesFollowed: LongWord;

{ --- Log ------------------------------------------------------------------------- }

procedure Say(Tag, Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag(Tag);
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure SayNode(Tag, Text: PChar; Node: PAmlNode);
var
  Path: array[0..79] of Char;
begin
  NodePathText(Node, @Path[0], SizeOf(Path));
  DebugBeginMessage;
  DebugWriteTag(Tag);
  DebugWrite(Text);
  DebugWriteLine(@Path[0]);
  DebugEndMessage;
end;

{ --- The ACPI backlight ------------------------------------------------------------------ }

function SetAcpiBacklight(Context: Pointer; Level: LongWord): Boolean;
begin
  LockAmlInterpreter;
  Result := WriteBacklightLevel(BacklightNode, FirmwareLevelOf(FirmwareLevels, Level));
  UnlockAmlInterpreter;
end;

{ The first output whose _BCL has levels; AML lock held. False if none. }
function ChooseBacklightOutput(out Current: LongWord; out HasCurrent: Boolean): Boolean;
var
  Index: Integer;
  FirmwareLevel: LongWord;
begin
  Current := BacklightLevelScale;
  HasCurrent := False;
  for Index := 0 to Devices.BacklightCount - 1 do
    if ReadBacklightLevels(Devices.Backlights[Index], FirmwareLevels) then
    begin
      BacklightNode := Devices.Backlights[Index];
      HasCurrent := ReadBacklightLevel(BacklightNode, FirmwareLevel);
      if HasCurrent then
        Current := ScaleLevelOf(FirmwareLevels, FirmwareLevel);
      Exit(True);
    end;
  Result := False;
end;

procedure WriteBacklightFound(HasCurrent: Boolean);
var
  Path: array[0..79] of Char;
begin
  NodePathText(BacklightNode, @Path[0], SizeOf(Path));
  DebugBeginMessage;
  DebugWriteTag('backlight');
  DebugWrite('ACPI video output ');
  DebugWrite(@Path[0]);
  DebugWrite(': ');
  DebugWriteDecimal(FirmwareLevels.Count);
  DebugWrite(' levels, ');
  DebugWriteDecimal(FirmwareLevels.Levels[0]);
  DebugWrite('-');
  DebugWriteDecimal(FirmwareLevels.Levels[FirmwareLevels.Count - 1]);
  if not HasCurrent then
    DebugWrite(', no _BQC (the level now is not known)');
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Lid and adapter -------------------------------------------------------------------------- }

procedure SendSwitch(Code: LongWord; Closed: Boolean);
var
  Event: TAbiInputEvent;
begin
  FillMemory(@Event, SizeOf(Event), 0);
  Event.Kind := InputEventSwitch;
  Event.Source := InputSource;
  Event.Code := Code;
  if Closed then
    Event.Value := 1;
  AddInputEvent(Event);
end;

procedure BlankForLid(Reason: PChar);
begin
  if not BacklightIsPresent then
  begin
    Say('lid', 'no backlight to turn off: nothing done');
    Exit;
  end;
  Say('lid', Reason);
  SetBacklightBlanked(True);
end;

procedure HandleLidClosed;
begin
  case LidAction of
    LidActionNothing:
      Say('lid', 'closed: nothing to do (lid action: nothing)');
    LidActionBlank:
      BlankForLid('closed: the backlight goes off (lid action: blank)');
    LidActionSuspend:
      if not CanSuspend then
        BlankForLid('closed: the machine cannot suspend: the backlight goes off instead')
      else
      begin
        if PreferredSuspendWay = SuspendWayIdle then
          Say('lid', 'closed: suspending to idle (lid action: suspend)')
        else
          Say('lid', 'closed: suspending to RAM (lid action: suspend)');
        if SuspendSystem(SuspendWayAutomatic, 0) <> 0 then
          BlankForLid('suspending failed: the backlight goes off instead')
        else
        begin
          { Woken: the lid is looked at again. }
          LidChanged := True;
          SignalEvent(WorkArrived);
        end;
      end;
  end;
end;

procedure HandleLidOpened;
begin
  Say('lid', 'open');
  if BacklightIsBlanked then
    SetBacklightBlanked(False);
end;

procedure TakeLidState(Open: Boolean);
var
  NewState: LongWord;
  PreviousLevel: TPriorityLevel;
  Previous: LongWord;
begin
  if Open then
    NewState := LidOpen
  else
    NewState := LidClosed;
  PreviousLevel := AcquireSpinLock(StateLock);
  Previous := LidState;
  LidState := NewState;
  ReleaseSpinLock(StateLock, PreviousLevel);
  if Previous = NewState then
    Exit;
  SendSwitch(InputSwitchLid, not Open);
  { The state found at start is only logged. }
  if Previous = PlatformStateUnknown then
  begin
    if Open then
      Say('lid', 'open at start')
    else
      Say('lid', 'closed at start (nothing done)');
    Exit;
  end;
  if Open then
    HandleLidOpened
  else
    HandleLidClosed;
end;

procedure ReadLid;
var
  Open: Boolean;
  Answered: Boolean;
begin
  if Devices.Lid = nil then
    Exit;
  LockAmlInterpreter;
  Answered := ReadLidOpen(Devices.Lid, Open);
  UnlockAmlInterpreter;
  if Answered then
    TakeLidState(Open)
  else
    Say('lid', '_LID did not answer');
end;

procedure ReadAdapters;
var
  Each: array[0..MaximumAcpiAdapters - 1] of Boolean;
  EachOnline: array[0..MaximumAcpiAdapters - 1] of Boolean;
  Index: Integer;
  Online: Boolean;
  AnyOnline: Boolean;
  Answered: Boolean;
  NewState: LongWord;
  Previous: LongWord;
  PreviousLevel: TPriorityLevel;
begin
  if Devices.AdapterCount = 0 then
    Exit;
  AnyOnline := False;
  Answered := False;
  LockAmlInterpreter;
  for Index := 0 to Devices.AdapterCount - 1 do
  begin
    Each[Index] := ReadAdapterOnline(Devices.Adapters[Index], Online);
    EachOnline[Index] := Each[Index] and Online;
    if Each[Index] then
    begin
      Answered := True;
      AnyOnline := AnyOnline or Online;
    end;
  end;
  UnlockAmlInterpreter;
  { The power supply class's mains supplies. }
  SyncAcpiAdapterSupplies(@Devices.Adapters[0], @EachOnline[0], @Each[0], Devices.AdapterCount);
  if not Answered then
    Exit;
  if AnyOnline then
    NewState := AdapterOnline
  else
    NewState := AdapterOffline;
  PreviousLevel := AcquireSpinLock(StateLock);
  Previous := AdapterState;
  AdapterState := NewState;
  ReleaseSpinLock(StateLock, PreviousLevel);
  if Previous = NewState then
    Exit;
  SendSwitch(InputSwitchAdapter, AnyOnline);
  if AnyOnline then
    Say('ac', 'adapter online')
  else
    Say('ac', 'adapter offline (on battery)');
end;

{ While AML runs: only notes it. }
function NoteNotify(Node: Pointer; Value: QWord): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if Value <> NotifyStatusChanged then
    Exit;
  if (Node <> nil) and (Node = Devices.Lid) then
  begin
    LidChanged := True;
    Result := True;
    { Suspended to idle (this thread may be the one waiting in it). }
    RequestIdleWake(IdleWakeLid, 0);
  end;
  for Index := 0 to Devices.AdapterCount - 1 do
    if Node = Devices.Adapters[Index] then
    begin
      AdapterChanged := True;
      Result := True;
    end;
  if Result then
    SignalEvent(WorkArrived);
end;

{ Suspended to idle: a wake for the lid alone counts only if the lid is
  open (the suspend thread asks; AML may run). }
function CheckIdleWake(Reason: LongWord): Boolean;
var
  Open: Boolean;
  Answered: Boolean;
begin
  Result := True;
  if (Reason <> IdleWakeLid) or (Devices.Lid = nil) then
    Exit;
  LockAmlInterpreter;
  Answered := ReadLidOpen(Devices.Lid, Open);
  UnlockAmlInterpreter;
  Result := not Answered or Open;
end;

{ --- The controller ---------------------------------------------------------------------------- }

{ Without an ACPI lid, the controller's lid switch. }
procedure TakeControllerLid;
var
  Ec: TFrameworkEcState;
begin
  if (Devices.Lid <> nil) or not FrameworkEcIsPresent then
    Exit;
  GetFrameworkEcState(Ec);
  if Ec.LidKnown then
    TakeLidState(Ec.LidOpen);
end;

{ --- The thread -------------------------------------------------------------------------------------- }

{ The lid, the adapters and the ChromeOS EC are the ones their drivers
  have (Io.AcpiCoreDrivers); the walk finds the backlight outputs. }
procedure TakeBoundDevices;
var
  Index: Integer;
  Lid: PPlatformDevice;
begin
  Devices.Lid := nil;
  Lid := AcpiDriverDeviceWithId(AcpiDriverButton, 'PNP0C0D');
  if Lid <> nil then
    Devices.Lid := PAmlNode(Lid^.Node);
  Devices.AdapterCount := 0;
  for Index := 0 to AcpiDriverDeviceCount(AcpiDriverAc) - 1 do
    if Devices.AdapterCount < MaximumAcpiAdapters then
    begin
      Devices.Adapters[Devices.AdapterCount] := PAmlNode(AcpiDriverDevice(AcpiDriverAc, Index)^.Node);
      Inc(Devices.AdapterCount);
    end;
  Devices.HasChromeEc := AcpiDriverDeviceCount(AcpiDriverChromeEcLpc) > 0;
end;

procedure FindAcpiDevices;
var
  Current: LongWord;
  HasCurrent: Boolean;
  HasBacklight: Boolean;
begin
  if not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  FindAcpiLaptopDevices(Devices);
  TakeBoundDevices;
  HasBacklight := ChooseBacklightOutput(Current, HasCurrent);
  UnlockAmlInterpreter;
  { Suspend to idle needs nothing of the firmware. }
  CanSuspend := True;
  if Devices.Lid <> nil then
    SayNode('lid', 'lid switch ', Devices.Lid);
  if Devices.AdapterCount > 0 then
    SayNode('ac', 'AC adapter ', Devices.Adapters[0]);
  StartAcpiVideoKeys(PPointer(@Devices.Backlights[0]), Devices.BacklightCount);
  if HasBacklight then
  begin
    WriteBacklightFound(HasCurrent);
    RegisterBacklight('acpi-video', BacklightPriorityFirmware, FirmwareLevels.Count, Current, @SetAcpiBacklight, nil);
  end
  else if Devices.BacklightCount > 0 then
    Say('backlight', 'ACPI video outputs found, but none lists levels (_BCL)');
  if Devices.Lid <> nil then
  begin
    if PreferredSuspendWay = SuspendWayIdle then
    begin
      if SuspendToRamIsOffered then
        Say('lid', 'the firmware asks for modern standby: the lid action suspend suspends to idle')
      else
        Say('lid', 'no suspend to RAM (S3) in the firmware: the lid action suspend suspends to idle');
    end;
    SetIdleWakeCheck(@CheckIdleWake);
  end;
  FindLowPowerStandbyDevice;
end;

{ What was found, in one line: "[platform] lid yes, AC adapters 1,
  backlight yes, embedded controller none". A desktop or a virtual
  machine has none of them. }
procedure WriteSummary;
begin
  DebugBeginMessage;
  DebugWriteTag('platform');
  if (Devices.Lid <> nil) or (LidState <> PlatformStateUnknown) then
    DebugWrite('lid yes')
  else
    DebugWrite('lid no');
  DebugWrite(', AC adapters ');
  DebugWriteDecimal(Devices.AdapterCount);
  DebugWrite(', backlight ');
  if BacklightIsPresent then
    DebugWrite('yes')
  else
    DebugWrite('no');
  DebugWrite(', embedded controller ');
  if FrameworkEcIsPresent then
    DebugWriteLine('Framework')
  else
    DebugWriteLine('none');
  DebugEndMessage;
end;

{ --- Automatic brightness ------------------------------------------------------------------------------ }

{ Every second while it is on: a fresh reading moves the backlight
  along the curve (shared/AmbientBrightness); a level the user set since
  (it is not the one applied) becomes the offset from the curve. }
procedure ApplyAmbientLight;
var
  MilliLux: LongWord;
  Age: QWord;
  Level: LongWord;
  Current: LongWord;
const
  FreshMilliseconds = 3000;
begin
  if not AutoBrightness or not BacklightIsPresent or BacklightIsBlanked then
    Exit;
  if not GetAmbientLight(MilliLux, Age) or (Age > FreshMilliseconds) then
    Exit;
  Current := BacklightLevel;
  if (Ambient.Applied >= 0) and (LongInt(Current) <> Ambient.Applied) then
    NoteUserLevel(Ambient, Current);
  if TakeAmbientReading(Ambient, MilliLux, Level) then
  begin
    SetBacklightLevel(Level);
    { What the backlight took (its steps may round it). }
    Ambient.Applied := LongInt(BacklightLevel);
  end;
end;

function SetAutoBrightness(Value: QWord): LongInt;
begin
  if Value > 1 then
    Exit(ErrorInvalidArgument);
  { Without a sensor yet (an I2C sensor hub may come up after the
    settings are given) it is kept, and works once one reports. }
  if (Value = 1) <> AutoBrightness then
  begin
    ResetAmbientBrightness(Ambient);
    AutoBrightness := Value = 1;
    if AutoBrightness then
      Say('light', 'automatic brightness on: the ambient light sets the backlight')
    else
      Say('light', 'automatic brightness off');
    SignalEvent(WorkArrived);
  end;
  Result := 0;
end;

{ After the ac or button driver's list changed. }
procedure FollowBoundDevices;
var
  PreviousLevel: TPriorityLevel;
  HadLid: Boolean;
  Noted: LongWord;
begin
  PreviousLevel := AcquireSpinLock(StateLock);
  BoundDevicesChanged := False;
  Noted := ChangesNoted;
  ReleaseSpinLock(StateLock, PreviousLevel);
  HadLid := Devices.Lid <> nil;
  LockAmlInterpreter;
  TakeBoundDevices;
  UnlockAmlInterpreter;
  if Devices.Lid = nil then
  begin
    PreviousLevel := AcquireSpinLock(StateLock);
    LidState := PlatformStateUnknown;
    ReleaseSpinLock(StateLock, PreviousLevel);
    if HadLid then
      Say('lid', 'its driver stopped: no lid switch');
  end
  else
  begin
    if not HadLid then
      SayNode('lid', 'lid switch again: ', Devices.Lid);
    ReadLid;
  end;
  if Devices.AdapterCount = 0 then
  begin
    SyncAcpiAdapterSupplies(nil, nil, nil, 0);
    PreviousLevel := AcquireSpinLock(StateLock);
    if AdapterState <> PlatformStateUnknown then
      Say('ac', 'its driver stopped: no AC adapter');
    AdapterState := PlatformStateUnknown;
    ReleaseSpinLock(StateLock, PreviousLevel);
  end
  else
  begin
    if AdapterState = PlatformStateUnknown then
      SayNode('ac', 'AC adapter again: ', Devices.Adapters[0]);
    ReadAdapters;
  end;
  PreviousLevel := AcquireSpinLock(StateLock);
  ChangesFollowed := Noted;
  ReleaseSpinLock(StateLock, PreviousLevel);
end;

{ The ac and button drivers' hook (Io.AcpiCoreDrivers): waits (a while
  at most) until the thread followed this change. }
procedure NoteBoundDevicesChanged;
const
  FollowMilliseconds = 3000;
var
  PreviousLevel: TPriorityLevel;
  Noted: LongWord;
  Followed: LongWord;
  Deadline: QWord;
begin
  PreviousLevel := AcquireSpinLock(StateLock);
  BoundDevicesChanged := True;
  {$push}{$Q-}{$R-} { a count that wraps }
  Inc(ChangesNoted);
  {$pop}
  Noted := ChangesNoted;
  ReleaseSpinLock(StateLock, PreviousLevel);
  if not ThreadStarted then
    Exit;
  SignalEvent(WorkArrived);
  Deadline := UptimeMilliseconds + FollowMilliseconds;
  repeat
    PreviousLevel := AcquireSpinLock(StateLock);
    Followed := ChangesFollowed;
    ReleaseSpinLock(StateLock, PreviousLevel);
    {$push}{$Q-}{$R-} { the counts wrap; their difference does not }
    if LongInt(Followed - Noted) >= 0 then
      Exit;
    {$pop}
    SleepMilliseconds(10);
  until UptimeMilliseconds >= Deadline;
end;

procedure ButtonsChanged;
begin
  FollowFixedButtons;
  NoteBoundDevicesChanged;
end;

function StopPmc(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
begin
  StopAmdPmc;
  Result := True;
end;

function PmcStarted(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
begin
  { At boot this thread looks for it (StartAmdPmc in RunPlatform). }
  if Node^.StopCount > 0 then
    StartAmdPmc;
  Result := True;
end;

var
  { The Framework controller's ACPI node (cros-ec-lpc's), for its cells. }
  ChromeEcNode: PDeviceNode;

{ cros-ec-lpc stops (its cells stopped before): nothing touches the
  controller until it starts again. }
function StopChromeEc(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
begin
  ReleaseFrameworkEc;
  Result := True;
end;

{ At boot this thread looks for the controller (StartFrameworkEc in
  RunPlatform) and makes its cells; after a stop the cells come back
  here. }
function ChromeEcStarted(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
begin
  ChromeEcNode := Node;
  if (Node^.StopCount > 0) and RetakeFrameworkEc then
    CreateChromeEcCells(Node);
  Result := True;
end;

procedure SetDriverHooks;
var
  Hooks: TAcpiCoreHooks;
begin
  Hooks.Stop := nil;
  Hooks.Started := nil;
  Hooks.Changed := @NoteBoundDevicesChanged;
  SetAcpiCoreDriverHooks(AcpiDriverAc, Hooks);
  Hooks.Changed := @ButtonsChanged;
  SetAcpiCoreDriverHooks(AcpiDriverButton, Hooks);
  Hooks.Changed := @ForgetLowPowerStandbyDevice;
  SetAcpiCoreDriverHooks(AcpiDriverLps0, Hooks);
  Hooks.Stop := @StopPmc;
  Hooks.Started := @PmcStarted;
  Hooks.Changed := nil;
  SetAcpiCoreDriverHooks(AcpiDriverAmdPmc, Hooks);
  Hooks.Stop := @StopChromeEc;
  Hooks.Started := @ChromeEcStarted;
  Hooks.Changed := @NoteBoundDevicesChanged;
  SetAcpiCoreDriverHooks(AcpiDriverChromeEcLpc, Hooks);
end;

procedure RunPlatform(Context: Pointer);
const
  AmbientMilliseconds = 1000;
var
  CheckLid: Boolean;
  CheckAdapters: Boolean;
  Wait: QWord;
  NextSlowPoll: QWord;
begin
  FindAcpiDevices;
  RegisterNotifyHandler(@NoteNotify);
  ReadLid;
  ReadAdapters;
  if StartFrameworkEc(Devices.HasChromeEc) then
    CreateChromeEcCells(ChromeEcNode);
  StartFrameworkUsbPorts;
  StartAmdPmc;
  TakeControllerLid;
  WriteSummary;
  ResetAmbientBrightness(Ambient);
  NextSlowPoll := UptimeMilliseconds + PollMilliseconds;
  while True do
  begin
    if AutoBrightness then
      Wait := AmbientMilliseconds
    else
      Wait := PollMilliseconds;
    WaitForEventWithOptions(WorkArrived, Wait, False);
    CheckLid := LidChanged;
    LidChanged := False;
    CheckAdapters := AdapterChanged;
    AdapterChanged := False;
    if BoundDevicesChanged then
      FollowBoundDevices;
    if CheckLid then
      ReadLid;
    if CheckAdapters then
      ReadAdapters;
    { Suspended to idle, this thread runs on: the devices are left alone. }
    if DevicesAreSuspended then
      Continue;
    ApplyAmbientLight;
    if UptimeMilliseconds < NextSlowPoll then
      Continue;
    NextSlowPoll := UptimeMilliseconds + PollMilliseconds;
    PollFrameworkEc;
    PollFrameworkUsbPorts;
    RefreshKeyboardBacklight;
    TakeControllerLid;
  end;
end;

procedure StartPlatform;
begin
  InitializeEvent(WorkArrived, EventKindSynchronization, False);
  InputSource := NewInputSource;
  SetDriverHooks;
  ThreadStarted := CreateSystemThread(@RunPlatform, nil, PlatformPriority, 'Platform', False,
    PlatformStackSize) <> nil;
end;

{ --- The system calls' side ----------------------------------------------------------------------------- }

procedure AddControllerState(var State: TAbiPlatformState);
var
  Ec: TFrameworkEcState;
  Index: Integer;
  Sensor: Integer;
begin
  GetFrameworkEcState(Ec);
  if not Ec.Present then
    Exit;
  State.Flags := State.Flags or PlatformHasController;
  CopyText(@State.ControllerName[0], 'Framework (ChromeOS EC)', AbiPlatformNameCapacity);
  if Ec.Version.CurrentImage = 1 then
    CopyText(@State.ControllerVersion[0], @Ec.Version.ReadOnlyVersion[0], AbiPlatformNameCapacity)
  else
    CopyText(@State.ControllerVersion[0], @Ec.Version.ReadWriteVersion[0], AbiPlatformNameCapacity);
  if Ec.HasChargeLimit then
  begin
    State.Flags := State.Flags or PlatformHasChargeLimit;
    State.ChargeLimitPercent := Ec.ChargeLimitPercent;
  end;
  if Ec.Battery.Present and not Ec.Battery.Invalid then
  begin
    State.Flags := State.Flags or PlatformHasControllerBattery;
    State.BatteryCycleCount := Ec.Battery.CycleCount;
    State.BatteryDesignCapacity := Ec.Battery.DesignCapacity;
    State.BatteryFullCapacity := Ec.Battery.LastFullCapacity;
    State.BatteryRemainingCapacity := Ec.Battery.RemainingCapacity;
    State.BatteryVoltage := Ec.Battery.Voltage;
    State.BatteryCurrent := LongInt(Ec.Battery.Rate);
    if Ec.Battery.Discharging then
      State.BatteryCurrent := -State.BatteryCurrent;
    if Ec.Battery.Charging then
      State.BatteryState := State.BatteryState or BatteryCharging;
    if Ec.Battery.Discharging then
      State.BatteryState := State.BatteryState or BatteryDischarging;
    if Ec.Battery.Critical then
      State.BatteryState := State.BatteryState or BatteryCritical;
  end;
  if (State.AdapterState = PlatformStateUnknown) and Ec.Battery.Present then
  begin
    State.Flags := State.Flags or PlatformHasAdapter;
    if Ec.Battery.AcPresent then
      State.AdapterState := AdapterOnline
    else
      State.AdapterState := AdapterOffline;
  end;
  State.FanCount := Ec.Sensors.FanCount;
  for Index := 0 to Ec.Sensors.FanCount - 1 do
    if Index < AbiPlatformFanCapacity then
    begin
      State.FanRpm[Index] := Ec.Sensors.FanRpm[Index];
      State.FanDuty[Index] := Ec.FanDuty;
    end;
  if Ec.FanDuty <> EcFanAutomatic then
    State.Flags := State.Flags or PlatformFanManual;
  Sensor := 0;
  for Index := 0 to Ec.Sensors.TemperatureCount - 1 do
    if Ec.Sensors.Present[Index] and (Sensor < AbiPlatformSensorCapacity) then
    begin
      CopyText(@State.Sensors[Sensor].Name[0], @Ec.SensorNames[Index][0], AbiPlatformNameCapacity);
      State.Sensors[Sensor].TemperatureMilliCelsius := Ec.Sensors.MilliCelsius[Index];
      Inc(Sensor);
    end;
  State.SensorCount := Sensor;
end;

{ The keyboard backlight, the ambient light, the USB-C ports and the
  last suspend to idle. }
procedure AddLaptopExtras(var State: TAbiPlatformState);
var
  Age: QWord;
  Sleep: TIdleSleepReport;
begin
  State.KeyboardBacklightCount := GetKeyboardBacklight(State.KeyboardBacklightPercent,
    @State.KeyboardBacklightName[0], AbiPlatformLongNameCapacity);
  if State.KeyboardBacklightCount > 0 then
    State.Flags := State.Flags or PlatformHasKeyboardBacklight;
  if AmbientLightIsPresent then
  begin
    State.Flags := State.Flags or PlatformHasAmbientLight;
    GetAmbientLightName(@State.AmbientLightName[0], AbiPlatformLongNameCapacity);
    if GetAmbientLight(State.AmbientMilliLux, Age) then
      State.AmbientAgeMilliseconds := LongWord(Age)
    else
      State.AmbientAgeMilliseconds := High(LongWord);
  end;
  if AutoBrightness then
    State.Flags := State.Flags or PlatformAutoBrightness;
  if GetUsbCPorts(State.UsbCPortCount, State.UsbCPorts, State.ChargerInputMilliwatts) then
    State.Flags := State.Flags or PlatformHasUsbCPorts;
  if CanSuspend and (PreferredSuspendWay = SuspendWayIdle) then
    State.Flags := State.Flags or PlatformSuspendsToIdle;
  GetIdleSleepReport(Sleep);
  State.IdleSleepCount := Sleep.Count;
  State.IdleSleepMilliseconds := LongWord(Sleep.LastMilliseconds);
  State.IdleSleepWakeReasons := Sleep.LastReasons;
  if not Sleep.S0i3Known then
    State.IdleSleepS0i3 := S0i3NotKnown
  else if Sleep.S0i3Reached then
    State.IdleSleepS0i3 := S0i3Reached
  else
    State.IdleSleepS0i3 := S0i3NotReached;
  State.IdleSleepS0i3Milliseconds := LongWord(Sleep.S0i3Milliseconds);
end;

procedure GetPlatformState(out State: TAbiPlatformState);
var
  PreviousLevel: TPriorityLevel;
begin
  ZeroMemory(@State, SizeOf(State));
  State.BatteryCycleCount := BatteryValueUnknown;
  State.BatteryDesignCapacity := BatteryValueUnknown;
  State.BatteryFullCapacity := BatteryValueUnknown;
  State.BatteryRemainingCapacity := BatteryValueUnknown;
  State.BatteryVoltage := BatteryValueUnknown;
  PreviousLevel := AcquireSpinLock(StateLock);
  State.LidState := LidState;
  State.AdapterState := AdapterState;
  State.LidAction := LidAction;
  ReleaseSpinLock(StateLock, PreviousLevel);
  if (Devices.Lid <> nil) or (State.LidState <> PlatformStateUnknown) then
    State.Flags := State.Flags or PlatformHasLid;
  if Devices.AdapterCount > 0 then
    State.Flags := State.Flags or PlatformHasAdapter;
  if CanSuspend then
    State.Flags := State.Flags or PlatformCanSuspend;
  if BacklightIsPresent then
  begin
    State.Flags := State.Flags or PlatformHasBacklight;
    State.BacklightLevel := BacklightLevel;
    DescribeBacklight(@State.BacklightName[0], AbiPlatformNameCapacity, State.BacklightSteps);
    if BacklightIsBlanked then
      State.Flags := State.Flags or PlatformBacklightBlanked;
  end;
  AddControllerState(State);
  AddLaptopExtras(State);
end;

function SetLidAction(Action: QWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
begin
  if Action > LidActionLast then
    Exit(ErrorInvalidArgument);
  PreviousLevel := AcquireSpinLock(StateLock);
  LidAction := LongWord(Action);
  ReleaseSpinLock(StateLock, PreviousLevel);
  DebugBeginMessage;
  DebugWriteTag('lid');
  DebugWrite('lid action: ');
  case Action of
    LidActionNothing: DebugWriteLine('nothing');
    LidActionBlank: DebugWriteLine('backlight off');
  else
    DebugWriteLine('suspend (backlight off where the machine cannot)');
  end;
  DebugEndMessage;
  Result := 0;
end;

function SetPlatformControl(Control: LongWord; Value: QWord): LongInt;
begin
  case Control of
    PlatformControlChargeLimit:
      if Value > 100 then
        Result := ErrorInvalidArgument
      else
        Result := SetFrameworkChargeLimit(LongWord(Value));
    PlatformControlFanDuty:
      if (Value and $FF) = PlatformFanAutomatic then
        Result := SetFrameworkFanDuty(EcFanAutomatic)
      else
        Result := SetFrameworkFanDuty(LongWord(Value and $FF));
    PlatformControlLidAction:
      Result := SetLidAction(Value);
    PlatformControlKeyboardBacklight:
      if Value > 100 then
        Result := ErrorInvalidArgument
      else
        Result := SetKeyboardBacklightPercent(LongWord(Value));
    PlatformControlAutoBrightness:
      Result := SetAutoBrightness(Value);
    PlatformControlUsb4Policy:
      Result := SetUsb4TunnelPolicy(Value);
    PlatformControlUsb4Approve:
      Result := ApproveUsb4Device(Value);
  else
    Result := ErrorInvalidArgument;
  end;
end;

end.
