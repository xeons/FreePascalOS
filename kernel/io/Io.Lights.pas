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
  The lights class (Linux's drivers/leds/led-class.c and led-triggers.c):
  every light a driver has (a keyboard's lock lights, a keyboard
  backlight, a charging light, a mute light) as a class device named
  as Linux names them ("input3::capslock", "chromeos::kbd_backlight"),
  with brightness (0 to max_brightness; root), max_brightness and
  trigger (root): what drives the light (Io.LightTriggerRules).

  The triggers are told from wherever their state changes, at any level
  but an interrupt's: SetLightTriggerState for the state ones (a lock
  key, a mute), NoteDiskActivity for the disk ones (counted only), and
  the power supply class's listener for the supply ones. The "Lights"
  thread works out what each light shows and calls its driver's setter
  there, at passive level (setting a light may wait: a USB control
  transfer, an embedded controller command). A blink is timed by the
  thread (30 ms for the disk's, 500 ms on and off for charging-blink).

  Across a driver's restart the light is held: its brightness and
  trigger are applied again when the driver registers it once more.
  Setting a brightness of 0 takes the trigger away, as on Linux.
}
unit Io.Lights;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.ClassDevices,
  Io.LightTriggerRules;

type
  { Shows Brightness (0 to the light's maximum); False if it failed. }
  TLightSetter = function(Context: Pointer; Brightness: LongWord): Boolean;

  PLight = ^TLight;
  TLight = record
    Device: PClassDevice;
    MaxBrightness: LongWord;
    { The level set (brightness written, or the driver's own). }
    Brightness: LongWord;
    { Last shown. }
    Shown: LongWord;
    Setter: TLightSetter;
    Context: Pointer;
    Trigger: array[0..LightTriggerNameLength - 1] of Char;
    TriggerKind: TLightTriggerKind;
    SupplyName: array[0..LightTriggerNameLength - 1] of Char;
    SupplyRule: TSupplyTriggerRule;
    { The disk blink: the count seen, and when the phase ends. }
    DiskSeen: Int64;
    BlinkPhase: LongInt;
    BlinkEnds: QWord;
    { The level the keys changed it to themselves (brightness_hw_changed),
      -1 never. }
    ChangedByHardware: Int64;
  end;

{ Registers a light (Name in Linux's "device::function" form) with its
  default trigger (nil: none). Passive level. }
function RegisterLight(Node: PDeviceNode; Name: PChar; MaxBrightness, Brightness: LongWord; DefaultTrigger: PChar;
  Setter: TLightSetter; Context: Pointer): PLight;
procedure UnregisterLight(Light: PLight);
{ The light's level changed without the class: by its own keys
  (ByHardware: brightness_hw_changed) or set by an older interface. }
procedure NoteLightBrightness(Light: PLight; Brightness: LongWord; ByHardware: Boolean);
{ A state trigger's state ("kbd-capslock", "audio-mute"); any level but
  an interrupt's. }
procedure SetLightTriggerState(Name: PChar; IsOn: Boolean);
{ A disk request (Write: a write); counted only, any level. }
procedure NoteDiskActivity(Write: Boolean);

implementation

uses
  Abi.SystemCalls,
  Runtime.Atomic,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Kernel.Threads,
  Processes.Thread,
  Io.ClassAttributes,
  Io.PowerSupplyProperties,
  Io.PowerSupplies,
  Debug.Output;

const
  MaximumLights = 48;
  SupplyBlinkMilliseconds = 500;
  IdleWaitMilliseconds = 1000;
  StateTriggerCount = 9;
  StateTriggerNames: array[0..StateTriggerCount - 1] of PChar = ('kbd-capslock', 'kbd-numlock',
    'kbd-scrolllock', 'audio-mute', 'audio-micmute', 'rfkill-any', 'rfkill-none', 'mmc0', 'panic');
  BlinkIdle = 0;
  BlinkOn = 1;
  BlinkOff = 2;

var
  Lock: TMutex;
  { Held while a light's setter runs: a light being taken away waits. }
  SetLock: TMutex;
  Started: Boolean;
  Wake: TEvent;
  Lights: array[0..MaximumLights - 1] of PLight;
  LightCount: LongInt;
  StateTriggers: array[0..StateTriggerCount - 1] of PtrUInt;
  DiskReads: Int64;
  DiskWrites: Int64;
  SupplyChanged: PtrUInt;
  SupplyReadings: PPowerSupplyReading;
  SupplyNames: PPowerSupplyText;
  SupplyCount: LongInt;
  Routines: TClassDeviceRoutines;

function StateTriggerIndex(Name: PChar): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to StateTriggerCount - 1 do
    if TextIsEqual(Name, StateTriggerNames[Index]) then
      Exit(Index);
  Result := -1;
end;

procedure SetLightTriggerState(Name: PChar; IsOn: Boolean);
var
  Index: LongInt;
begin
  Index := StateTriggerIndex(Name);
  if Index < 0 then
    Exit;
  if AtomicExchange(StateTriggers[Index], PtrUInt(Ord(IsOn))) = PtrUInt(Ord(IsOn)) then
    Exit;
  if Started then
    SignalEvent(Wake);
end;

procedure NoteDiskActivity(Write: Boolean);
begin
  if Write then
    AtomicIncrement(DiskWrites)
  else
    AtomicIncrement(DiskReads);
end;

procedure SupplyListener(Supply: PPowerSupply);
begin
  AtomicStore(SupplyChanged, 1);
  if Started then
    SignalEvent(Wake);
end;

{ Under Lock: Light's trigger becomes Name. False if there is no such
  trigger. }
function TakeTrigger(Light: PLight; Name: PChar): Boolean;
var
  Kind: TLightTriggerKind;
  Rule: TSupplyTriggerRule;
  Supply: array[0..LightTriggerNameLength - 1] of Char;
begin
  Kind := LightTriggerKindOf(Name);
  Supply[0] := #0;
  Rule := SupplyCharging;
  if (Kind = TriggerState) and (StateTriggerIndex(Name) < 0) then
    Exit(False);
  if Kind = TriggerSupply then
    ParseSupplyTrigger(Name, @Supply[0], SizeOf(Supply), Rule);
  Light^.TriggerKind := Kind;
  if Kind = TriggerNone then
    CopyText(@Light^.Trigger[0], 'none', SizeOf(Light^.Trigger))
  else
    CopyText(@Light^.Trigger[0], Name, SizeOf(Light^.Trigger));
  CopyText(@Light^.SupplyName[0], @Supply[0], SizeOf(Light^.SupplyName));
  Light^.SupplyRule := Rule;
  Light^.DiskSeen := -1;
  Light^.BlinkPhase := BlinkIdle;
  Result := True;
end;

function DiskCount(Light: PLight): Int64;
begin
  if TextIsEqual(@Light^.Trigger[0], 'disk-read') then
    Result := AtomicFetchAndAdd(DiskReads, 0)
  else if TextIsEqual(@Light^.Trigger[0], 'disk-write') then
    Result := AtomicFetchAndAdd(DiskWrites, 0)
  else
    Result := AtomicFetchAndAdd(DiskReads, 0) + AtomicFetchAndAdd(DiskWrites, 0);
end;

function SupplyOutput(Light: PLight): TTriggerOutput;
var
  Index: LongInt;
  Status: LongInt;
  Online: Boolean;
begin
  Result := TriggerOff;
  for Index := 0 to SupplyCount - 1 do
    if TextIsEqual(@SupplyNames[Index][0], @Light^.SupplyName[0]) then
    begin
      Status := LongInt(SupplyReadings[Index].Values.Values[PowerStatus]);
      Online := SupplyReadings[Index].Values.Values[PowerOnline] <> 0;
      Exit(SupplyTriggerOutput(Light^.SupplyRule, Status, Online));
    end;
end;

{ Under Lock: what Light shows now; Due lowered to when it changes by
  itself next (a blink). }
function LevelOf(Light: PLight; Now: QWord; var Due: QWord): LongWord;
var
  Count: Int64;
  Output: TTriggerOutput;
begin
  Result := 0;
  case Light^.TriggerKind of
    TriggerNone:
      Result := Light^.Brightness;
    TriggerDefaultOn:
      Result := Light^.MaxBrightness;
    TriggerState:
      if AtomicLoad(StateTriggers[StateTriggerIndex(@Light^.Trigger[0])]) <> 0 then
        Result := Light^.MaxBrightness;
    TriggerBlink:
      begin
        Count := DiskCount(Light);
        if (Light^.BlinkPhase <> BlinkIdle) and (Now >= Light^.BlinkEnds) then
        begin
          if Light^.BlinkPhase = BlinkOn then
          begin
            Light^.BlinkPhase := BlinkOff;
            Light^.BlinkEnds := Now + DiskBlinkMilliseconds;
          end
          else
            Light^.BlinkPhase := BlinkIdle;
        end;
        { led_trigger_blink_oneshot: a request while a blink runs is
          not another blink. }
        if (Light^.BlinkPhase = BlinkIdle) and (Light^.DiskSeen >= 0) and (Count <> Light^.DiskSeen) then
        begin
          Light^.BlinkPhase := BlinkOn;
          Light^.BlinkEnds := Now + DiskBlinkMilliseconds;
        end;
        if Light^.BlinkPhase = BlinkIdle then
          Light^.DiskSeen := Count;
        if Light^.BlinkPhase = BlinkOn then
          Result := Light^.MaxBrightness;
        if Light^.BlinkPhase <> BlinkIdle then
        begin
          if Light^.BlinkEnds < Due then
            Due := Light^.BlinkEnds;
        end
        else if Now + DiskBlinkMilliseconds < Due then
          { Watching the counts. }
          Due := Now + DiskBlinkMilliseconds;
      end;
    TriggerSupply:
      begin
        Output := SupplyOutput(Light);
        if Output = TriggerOn then
          Result := Light^.MaxBrightness
        else if Output = TriggerBlinking then
        begin
          if (Now div SupplyBlinkMilliseconds) mod 2 = 0 then
            Result := Light^.MaxBrightness;
          if (Now div SupplyBlinkMilliseconds + 1) * SupplyBlinkMilliseconds < Due then
            Due := (Now div SupplyBlinkMilliseconds + 1) * SupplyBlinkMilliseconds;
        end;
      end;
  end;
end;

procedure ReadSupplies;
begin
  if AtomicExchange(SupplyChanged, 0) = 0 then
    Exit;
  SupplyCount := CopyPowerSupplyReadings(SupplyReadings, SupplyNames, MaximumPowerSupplies);
end;

procedure ShowLights(out Due: QWord);
var
  Index: LongInt;
  Light: PLight;
  Level: LongWord;
  Now: QWord;
begin
  ReadSupplies;
  Now := UptimeMilliseconds;
  Due := Now + IdleWaitMilliseconds;
  Index := 0;
  AcquireMutex(SetLock);
  while True do
  begin
    AcquireMutex(Lock);
    if Index >= LightCount then
    begin
      ReleaseMutex(Lock);
      Break;
    end;
    Light := Lights[Index];
    Inc(Index);
    Level := LevelOf(Light, Now, Due);
    if (Level = Light^.Shown) or not Assigned(Light^.Setter) or ClassDeviceIsHeld(Light^.Device) then
    begin
      ReleaseMutex(Lock);
      Continue;
    end;
    Light^.Shown := Level;
    ReleaseMutex(Lock);
    Light^.Setter(Light^.Context, Level);
  end;
  ReleaseMutex(SetLock);
end;

procedure RunLights(Context: Pointer);
var
  Due: QWord;
  Now: QWord;
begin
  while True do
  begin
    ShowLights(Due);
    Now := UptimeMilliseconds;
    if Due > Now then
      WaitForEventWithOptions(Wake, Due - Now, False);
  end;
end;

procedure Describe(Device: PClassDevice; var List: TClassAttributeList);
var
  Light: PLight;
  Copy: TLight;
begin
  Light := PLight(Device^.ClassData);
  AcquireMutex(Lock);
  Copy := Light^;
  ReleaseMutex(Lock);
  AddIntegerAttribute(List, 'brightness', Copy.Shown, ClassAttributeWritable);
  AddIntegerAttribute(List, 'max_brightness', Copy.MaxBrightness);
  AddTextAttribute(List, 'trigger', @Copy.Trigger[0], ClassAttributeWritable);
  if Copy.ChangedByHardware >= 0 then
    AddIntegerAttribute(List, 'brightness_hw_changed', Copy.ChangedByHardware);
end;

function Store(Device: PClassDevice; constref Attribute: TAbiClassAttribute): LongInt;
var
  Light: PLight;
  Name: array[0..ClassAttributeTextLength] of Char;
begin
  Light := PLight(Device^.ClassData);
  Result := ErrorNone;
  AcquireMutex(Lock);
  if AttributeIs(Attribute, 'brightness') then
  begin
    if (Attribute.Value < 0) then
      Result := ErrorInvalidArgument
    else
    begin
      { led_set_brightness: past the maximum is the maximum; 0 takes
        the trigger away. }
      if Attribute.Value > Light^.MaxBrightness then
        Light^.Brightness := Light^.MaxBrightness
      else
        Light^.Brightness := LongWord(Attribute.Value);
      if (Light^.Brightness = 0) or (Light^.TriggerKind = TriggerDefaultOn) then
        TakeTrigger(Light, 'none');
    end;
  end
  else if AttributeIs(Attribute, 'trigger') then
  begin
    CopyMemory(@Name[0], @Attribute.Text[0], ClassAttributeTextLength);
    Name[ClassAttributeTextLength] := #0;
    if not TakeTrigger(Light, @Name[0]) then
      Result := ErrorInvalidArgument;
  end
  else
    Result := ErrorNotFound;
  ReleaseMutex(Lock);
  if (Result = ErrorNone) and Started then
  begin
    AtomicStore(SupplyChanged, 1);
    SignalEvent(Wake);
  end;
end;

procedure Replay(Device: PClassDevice);
var
  Light: PLight;
begin
  Light := PLight(Device^.ClassData);
  AcquireMutex(Lock);
  { Shown again by the thread: the driver's light starts dark. }
  Light^.Shown := High(LongWord);
  ReleaseMutex(Lock);
  if Started then
    SignalEvent(Wake);
end;

procedure Release(Device: PClassDevice);
begin
  FreeKernelMemory(Device^.ClassData);
end;

function StartLights: Boolean;
var
  PreviousOwner: TLedgerOwner;
  Thread: Pointer;
begin
  if Started then
    Exit(True);
  InitializeMutex(Lock);
  InitializeMutex(SetLock);
  InitializeEvent(Wake, EventKindSynchronization, False);
  Routines.Describe := @Describe;
  Routines.Store := @Store;
  Routines.Replay := @Replay;
  Routines.Release := @Release;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  SupplyReadings := AllocateZeroedKernelMemory(SizeOf(TPowerSupplyReading) * MaximumPowerSupplies);
  SupplyNames := AllocateZeroedKernelMemory(SizeOf(TPowerSupplyText) * MaximumPowerSupplies);
  Thread := nil;
  if (SupplyReadings <> nil) and (SupplyNames <> nil) then
    Thread := CreateSystemThread(@RunLights, nil, DefaultThreadPriority, 'Lights', False);
  LeaveLedgerOwner(PreviousOwner);
  if Thread = nil then
  begin
    DebugWriteLine('[leds] no thread for the lights');
    Exit(False);
  end;
  AddPowerSupplyListener(@SupplyListener);
  SupplyChanged := 1;
  Started := True;
  Result := True;
end;

function RegisterLight(Node: PDeviceNode; Name: PChar; MaxBrightness, Brightness: LongWord; DefaultTrigger: PChar;
  Setter: TLightSetter; Context: Pointer): PLight;
var
  Fresh: PLight;
  Device: PClassDevice;
  Claimed: Boolean;
  PreviousOwner: TLedgerOwner;
begin
  Result := nil;
  if not StartLights then
    Exit;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Fresh := AllocateZeroedKernelMemory(SizeOf(TLight));
  LeaveLedgerOwner(PreviousOwner);
  if Fresh = nil then
    Exit;
  Fresh^.MaxBrightness := MaxBrightness;
  Fresh^.Setter := Setter;
  Fresh^.Context := Context;
  Fresh^.Brightness := Brightness;
  Fresh^.Shown := Brightness;
  Fresh^.ChangedByHardware := -1;
  if (DefaultTrigger = nil) or not TakeTrigger(Fresh, DefaultTrigger) then
    TakeTrigger(Fresh, 'none');
  Device := RegisterClassDevice(Node, DeviceClassLight, Name, 'led', @Routines, Fresh, Claimed);
  if Device = nil then
  begin
    FreeKernelMemory(Fresh);
    Exit;
  end;
  Result := PLight(Device^.ClassData);
  AcquireMutex(Lock);
  Result^.Device := Device;
  if Claimed then
  begin
    { Its brightness and trigger kept; the new driver's routine. }
    Result^.Setter := Setter;
    Result^.Context := Context;
    Result^.MaxBrightness := MaxBrightness;
    Result^.Shown := High(LongWord);
  end;
  if LightCount < MaximumLights then
  begin
    Lights[LightCount] := Result;
    Inc(LightCount);
  end;
  ReleaseMutex(Lock);
  if Claimed then
    FreeKernelMemory(Fresh);
  SignalEvent(Wake);
end;

procedure UnregisterLight(Light: PLight);
var
  Index: LongInt;
  Last: LongInt;
begin
  if (Light = nil) or not Started then
    Exit;
  { Not while its setter runs. }
  AcquireMutex(SetLock);
  AcquireMutex(Lock);
  for Index := LightCount - 1 downto 0 do
    if Lights[Index] = Light then
    begin
      for Last := Index to LightCount - 2 do
        Lights[Last] := Lights[Last + 1];
      Dec(LightCount);
    end;
  Light^.Setter := nil;
  ReleaseMutex(Lock);
  ReleaseMutex(SetLock);
  UnregisterClassDevice(Light^.Device);
end;

procedure NoteLightBrightness(Light: PLight; Brightness: LongWord; ByHardware: Boolean);
begin
  if (Light = nil) or not Started then
    Exit;
  AcquireMutex(Lock);
  Light^.Brightness := Brightness;
  Light^.Shown := Brightness;
  if ByHardware then
    Light^.ChangedByHardware := Brightness;
  ReleaseMutex(Lock);
  if ByHardware then
    NoteClassDeviceChanged(Light^.Device, 'brightness_hw_changed');
end;

end.
