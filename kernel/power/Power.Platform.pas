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
  controller is looked for (the controller a driver registered,
  Power.PlatformProviders: Drivers.FrameworkPlatform, on Framework
  machines only). Then it waits: a Notify on the lid or an adapter (noted by the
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

  At start the low-power idle device (AMD's PMC, Drivers.AmdPmc,
  registered with Power.PlatformProviders) and the LPS0 device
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
  Io.IdleWake,
  Power.PlatformProviders,
  Io.LowPowerStandby,
  Io.PowerManagement,
  Io.KeyboardBacklight,
  Io.AmbientLight,
  Power.AcpiSupplies,
  Processes.SuspendToIdle,
  AmbientBrightness,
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
  { A provider registered after the thread's start (a module's), and
    whether each kind was started. }
  ProvidersAdded: Boolean;
  { The controller's registration started (Power.PlatformProviders'
    generation; 0: none yet). }
  StartedControllerGeneration: QWord;
  IdleDeviceWasStarted: Boolean;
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
  Controller: TPlatformControllerOperations;
  Open: Boolean;
  Known: Boolean;
begin
  if (Devices.Lid <> nil) or not AcquirePlatformController(Controller) then
    Exit;
  Known := Assigned(Controller.ReadLid) and Controller.ReadLid(Open);
  ReleasePlatformController(Controller);
  if Known then
    TakeLidState(Open);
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
  { Device Manager's Power tab shows each device's constraint before any
    suspend. }
  ReadStandbyConstraints;
end;


{ Before the summary's message: the controller's routine may log. }
function ControllerIsPresent: Boolean;
var
  Controller: TPlatformControllerOperations;
begin
  Result := False;
  if not AcquirePlatformController(Controller) then
    Exit;
  Result := Assigned(Controller.IsPresent) and Controller.IsPresent();
  ReleasePlatformController(Controller);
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
  if ControllerIsPresent then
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

{ The low-power idle device's driver (AMD's PMC) stops and starts. }
function StopPmc(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
begin
  if Assigned(LowPowerIdleDevice.Stop) then
    LowPowerIdleDevice.Stop();
  Result := True;
end;

function PmcStarted(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
begin
  { At boot this thread looks for it (the device's Start in RunPlatform). }
  if Assigned(LowPowerIdleDevice.Started) then
    LowPowerIdleDevice.Started(Node);
  Result := True;
end;

{ cros-ec-lpc stops (its cells stopped before) and starts: the
  controller's driver (Power.PlatformProviders) lets go of it and takes
  it back with its cells. }
function StopChromeEc(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
var
  Controller: TPlatformControllerOperations;
begin
  if AcquirePlatformController(Controller) then
  begin
    if Assigned(Controller.Stop) then
      Controller.Stop();
    ReleasePlatformController(Controller);
  end;
  Result := True;
end;

function ChromeEcStarted(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
var
  Controller: TPlatformControllerOperations;
begin
  if AcquirePlatformController(Controller) then
  begin
    if Assigned(Controller.Started) then
      Controller.Started(Node);
    ReleasePlatformController(Controller);
  end;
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

{ The controller and the idle device not started yet, if registered
  now; True if one was. }
function StartNewProviders: Boolean;
var
  Controller: TPlatformControllerOperations;
  Generation: QWord;
begin
  Result := False;
  Generation := PlatformControllerGeneration;
  if (Generation <> StartedControllerGeneration) and AcquirePlatformController(Controller) then
  begin
    StartedControllerGeneration := Generation;
    Controller.Start(Devices.HasChromeEc);
    ReleasePlatformController(Controller);
    TakeControllerLid;
    Result := True;
  end;
  if not IdleDeviceWasStarted and Assigned(LowPowerIdleDevice.Start) then
  begin
    IdleDeviceWasStarted := True;
    LowPowerIdleDevice.Start();
    Result := True;
  end;
end;

procedure NoteProviderAdded;
begin
  ProvidersAdded := True;
  SignalEvent(WorkArrived);
end;

{ The controller's poll, counted in its table's calls (its module may
  be unloading). }
procedure PollController;
var
  Controller: TPlatformControllerOperations;
begin
  if not AcquirePlatformController(Controller) then
    Exit;
  if Assigned(Controller.Poll) then
    Controller.Poll();
  ReleasePlatformController(Controller);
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
  StartNewProviders;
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
    if ProvidersAdded then
    begin
      ProvidersAdded := False;
      if StartNewProviders then
        WriteSummary;
    end;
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
    PollController;
    RefreshKeyboardBacklight;
    TakeControllerLid;
  end;
end;

procedure StartPlatform;
begin
  InitializeEvent(WorkArrived, EventKindSynchronization, False);
  InputSource := NewInputSource;
  SetDriverHooks;
  SetProviderAddedHook(@NoteProviderAdded);
  ThreadStarted := CreateSystemThread(@RunPlatform, nil, PlatformPriority, 'Platform', False,
    PlatformStackSize) <> nil;
end;

{ --- The system calls' side ----------------------------------------------------------------------------- }


{ The keyboard backlight, the ambient light, the USB-C ports and the
  last suspend to idle. }
procedure AddLaptopExtras(var State: TAbiPlatformState);
var
  Age: QWord;
  Sleep: TIdleSleepReport;
  Controller: TPlatformControllerOperations;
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
  if AcquirePlatformController(Controller) then
  begin
    if Assigned(Controller.GetUsbCPorts) and
       Controller.GetUsbCPorts(State.UsbCPortCount, State.UsbCPorts, State.ChargerInputMilliwatts) then
      State.Flags := State.Flags or PlatformHasUsbCPorts;
    ReleasePlatformController(Controller);
  end;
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
  Controller: TPlatformControllerOperations;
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
  if AcquirePlatformController(Controller) then
  begin
    if Assigned(Controller.AddState) then
      Controller.AddState(State);
    ReleasePlatformController(Controller);
  end;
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
var
  Controller: TPlatformControllerOperations;
  Usb4: TUsb4ControlOperations;
  Held: Boolean;
begin
  Held := AcquirePlatformController(Controller);
  Usb4 := Usb4Controls;
  case Control of
    PlatformControlChargeLimit:
      if Value > 100 then
        Result := ErrorInvalidArgument
      else if not Assigned(Controller.SetChargeLimit) then
        Result := ErrorUnsupported
      else
        Result := Controller.SetChargeLimit(LongWord(Value));
    PlatformControlFanDuty:
      if not Assigned(Controller.SetFanDuty) then
        Result := ErrorUnsupported
      else
        Result := Controller.SetFanDuty(LongWord(Value and $FF));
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
      if not Assigned(Usb4.SetTunnelPolicy) then
        Result := ErrorUnsupported
      else
        Result := Usb4.SetTunnelPolicy(Value);
    PlatformControlUsb4Approve:
      if not Assigned(Usb4.ApproveDevice) then
        Result := ErrorUnsupported
      else
        Result := Usb4.ApproveDevice(Value);
  else
    Result := ErrorInvalidArgument;
  end;
  if Held then
    ReleasePlatformController(Controller);
end;

end.
