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
  acer-wmi: Acer's WMI hotkeys, radios and mail LED, as Linux 7.3.7's
  acer-wmi.c (acer_wmi_init, acer_platform_probe) does them, on all four
  of its interfaces: AMW0 (AMW0_GUID1 alone: Drivers.AcerWmiAmw0), AMW0
  v2 (AMW0_GUID1 with WMID_GUID1), WMID (WMID_GUID1 alone) and WMID v2
  (WMID_GUID3: Drivers.AcerWmiWmid). The model tables are
  Drivers.AcerWmiQuirks': the blacklist stops it ("Blacklisted hardware
  detected - not loading"), AMW0_GUID1 needs an Acer, Gateway or Packard
  Bell machine or a quirk. Capabilities: SMBIOS's OEM type AAh, else
  WMID_GUID2's block (with WMID_GUID2 the brightness too), AMW0's own
  probing, the mail LED (AMW0_find_mailled), the quirks, the brightness
  taken out again (the ACPI video or native backlight drives the panel:
  acpi_video_get_backlight_type is never vendor here), the function mode
  with WMID_GUID3, then a forced set (the Switch 10 models: only the
  keyboard dock). With WMID_GUID3 and the function mode: the RF button
  on (app status 10h), then Launch Manager mode (01h), without which the
  driver does not load. With ACERWMID_EVENT_GUID: the hotkeys "Acer WMI
  hotkeys" (failing to install its handler fails the driver), the
  keyboard dock's first state. Then the mail LED acer-wmi::mail, the
  radios acer-wireless, acer-bluetooth and acer-threeg (get_u32 and
  set_u32 by interface: AMW0 v2 sets WLAN and Bluetooth through WMID and
  then AMW0), read every second when there are no events
  (acer_rfkill_update; quirk 3's WLAN as a hardware block). Events: an
  8-byte buffer: function 1 a key (acer_wmi_keymap; the WLAN and
  Bluetooth keys report the radios' states, the touchpad toggle on or
  off by bit 1), 4 backlight (acpi-video's), 5 the keyboard dock (with
  that capability), 7 the gaming turbo key (nothing without the gaming
  capabilities), 8 AC; others "Unknown function number - f - k".
  The BST0001 accelerometer (acer_wmi_accel_setup, with the event
  GUID): its _INI at the start and resume (acer_gsensor_init), and on
  event 5 RDVL's four-element package, its first three as signed 16-bit
  axes (acer_gsensor_event). Linux reports them as an input device's
  ABS_X/Y/Z (-16384 to 16384, "Acer BMA150 accelerometer"); here the
  sensor class has them as accel_x/y/z of a sensor of that name, the
  scale taking 16384 as 1 g (Linux gives none).
  Suspend turns the mail LED off and keeps its state, resume sets it
  again (acer_suspend, acer_resume); removal turns it off.
  Left out, with reasons: the Predator/Nitro gaming features (turbo,
  fans, LEDs, platform profile, hwmon: not these laptops), EC raw mode and the module
  options (off by default), the vendor backlight (see above).
}
unit Drivers.AcerWmi;

{$mode objfpc}

interface

procedure RegisterAcerWmiDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Mutex,
  Kernel.Events,
  Memory.KernelHeap,
  Processes.Thread,
  Firmware.SystemIdentity,
  Io.DeviceNodes,
  Io.RadioSwitches,
  Io.SparseKeymaps,
  Io.PlatformKeys,
  Io.Lights,
  Io.PowerManagement,
  Io.PlatformDevices,
  Io.AcpiNamespace,
  Io.Sensors,
  Io.SensorMountMatrix,
  Firmware.AmlNamespace,
  Firmware.AmlValues,
  Firmware.AmlInterpreter,
  Drivers.WmiBlocks,
  Drivers.AcerWmiKeys,
  Drivers.AcerWmiQuirks,
  Drivers.AcerWmiAmw0,
  Drivers.AcerWmiWmid,
  Debug.Output;

const
  EventGuid = '676AA15E-6A47-4D9F-A2CC-1E6D18D14026';

  HotkeyEvent = 1;
  BacklightEvent = 4;
  AccelerometerOrDockEvent = 5;
  GamingTurboKeyEvent = 7;
  AcEvent = 8;

  RadioCount = 3;
  RadioCapabilities: array[0..RadioCount - 1] of LongWord = (AcerCapWireless, AcerCapBluetooth, AcerCapThreeG);
  RadioNames: array[0..RadioCount - 1] of PChar = ('acer-wireless', 'acer-bluetooth', 'acer-threeg');
  RadioTypes: array[0..RadioCount - 1] of LongWord = (RadioTypeWlan, RadioTypeBluetooth, RadioTypeWwan);
  RadioDevices: array[0..RadioCount - 1] of Word = (AcerDeviceWireless, AcerDeviceBluetooth, AcerDeviceThreeG);

type
  PAcerWmi = ^TAcerWmi;
  PAcerRadio = ^TAcerRadio;
  TAcerRadio = record
    Acer: PAcerWmi;
    Index: Integer;
    Switch: PRadioSwitch;
  end;

  TAcerWmi = record
    Node: PDeviceNode;
    State: TAcerInterface;
    Radios: array[0..RadioCount - 1] of TAcerRadio;
    RadiosReady: Boolean;
    Events: Boolean;
    Keys: TPlatformKeys;
    MailLight: PLight;
    SavedMailLed: LongWord;
    Stopping: Boolean;
    PollWake: TEvent;
    PollEnded: TEvent;
    Polling: Boolean;
    { The BST0001 accelerometer's device and sensor. }
    Gsensor: PPlatformDevice;
    GsensorSensor: PSensor;
  end;

var
  Instance: PAcerWmi;
  CallLock: TMutex;
  CallLockReady: Boolean;

function HasCap(Acer: PAcerWmi; Capability: LongWord): Boolean;
begin
  Result := (Acer^.State.Capability and Capability) <> 0;
end;

{ --- get_u32 and set_u32 ------------------------------------------------------------- }

function GetValue(Acer: PAcerWmi; Capability: LongWord; out Value: LongWord): Boolean;
begin
  Value := 0;
  Result := False;
  AcquireMutex(CallLock);
  case Acer^.State.Kind of
    AcerInterfaceAmw0: Result := GetAmw0Value(@Acer^.State, Capability, Value);
    AcerInterfaceAmw0Version2:
      if Capability = AcerCapMailLed then
        Result := GetAmw0Value(@Acer^.State, Capability, Value)
      else
        Result := GetWmidValue(@Acer^.State, Capability, Value);
    AcerInterfaceWmid: Result := GetWmidValue(@Acer^.State, Capability, Value);
    AcerInterfaceWmidVersion2:
      if (Capability and (AcerCapWireless or AcerCapBluetooth or AcerCapThreeG)) <> 0 then
        Result := GetWmidVersion2Value(@Acer^.State, Capability, Value)
      else if WmiHasGuid(AcerWmidGuid2) then
        Result := GetWmidValue(@Acer^.State, Capability, Value);
  end;
  ReleaseMutex(CallLock);
end;

function SetValueLocked(Acer: PAcerWmi; Capability, Value: LongWord): Boolean;
begin
  Result := False;
  if not HasCap(Acer, Capability) then
    Exit;
  case Acer^.State.Kind of
    AcerInterfaceAmw0: Result := SetAmw0Value(@Acer^.State, Capability, Value);
    AcerInterfaceAmw0Version2:
      if Capability = AcerCapMailLed then
        Result := SetAmw0Value(@Acer^.State, Capability, Value)
      { Some models' WMID methods do not toggle properly: AMW0 after. }
      else if (Capability = AcerCapWireless) or (Capability = AcerCapBluetooth) then
        Result := SetWmidValue(@Acer^.State, Capability, Value) and SetAmw0Value(@Acer^.State, Capability, Value)
      else
        Result := SetWmidValue(@Acer^.State, Capability, Value);
    AcerInterfaceWmid: Result := SetWmidValue(@Acer^.State, Capability, Value);
    AcerInterfaceWmidVersion2:
      if (Capability and (AcerCapWireless or AcerCapBluetooth or AcerCapThreeG)) <> 0 then
        Result := SetWmidVersion2Value(@Acer^.State, Capability, Value)
      else if WmiHasGuid(AcerWmidGuid2) then
        Result := SetWmidValue(@Acer^.State, Capability, Value);
  end;
end;

function SetValue(Acer: PAcerWmi; Capability, Value: LongWord): Boolean;
begin
  AcquireMutex(CallLock);
  Result := SetValueLocked(Acer, Capability, Value);
  ReleaseMutex(CallLock);
end;

{ --- The mail LED ---------------------------------------------------------------------- }

function SetMailLight(Context: Pointer; Brightness: LongWord): Boolean;
begin
  SetValue(PAcerWmi(Context), AcerCapMailLed, Ord(Brightness <> 0));
  Result := True;
end;

procedure SuspendAcer(Context: Pointer);
var
  Acer: PAcerWmi;
  Value: LongWord;
begin
  Acer := PAcerWmi(Context);
  if HasCap(Acer, AcerCapMailLed) then
  begin
    GetValue(Acer, AcerCapMailLed, Value);
    SetValue(Acer, AcerCapMailLed, 0);
    Acer^.SavedMailLed := Value;
  end;
end;

function GsensorInit(Acer: PAcerWmi): Boolean; forward;

procedure ResumeAcer(Context: Pointer);
var
  Acer: PAcerWmi;
begin
  Acer := PAcerWmi(Context);
  if HasCap(Acer, AcerCapMailLed) then
    SetValue(Acer, AcerCapMailLed, Acer^.SavedMailLed);
  if Acer^.GsensorSensor <> nil then
    GsensorInit(Acer);
end;

{ --- The BST0001 accelerometer --------------------------------------------------------- }

function GsensorInit(Acer: PAcerWmi): Boolean;
var
  Value: TAmlValue;
begin
  Result := False;
  if (Acer^.Gsensor = nil) or (Acer^.Gsensor^.Node = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  Result := EvaluatePath(PAmlNode(Acer^.Gsensor^.Node), '_INI', nil, 0, Value);
  if Result then
    ReleaseValue(Value);
  UnlockAmlInterpreter;
end;

procedure GsensorEvent(Acer: PAcerWmi);
var
  Value: TAmlValue;
  Axes: array[0..2] of LongInt;
  Index: LongInt;
  Good: Boolean;
begin
  if (Acer^.GsensorSensor = nil) or (Acer^.Gsensor^.Node = nil) then
    Exit;
  Good := False;
  LockAmlInterpreter;
  if EvaluatePath(PAmlNode(Acer^.Gsensor^.Node), 'RDVL', nil, 0, Value) then
  begin
    if (Value.Kind = AmlPackage) and (Value.Package^.Count = 4) then
    begin
      Good := True;
      for Index := 0 to 2 do
        if Value.Package^.Elements[Index].Kind = AmlInteger then
          Axes[Index] := SmallInt(Word(Value.Package^.Elements[Index].Integer))
        else
          Good := False;
    end;
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
  if not Good then
    Exit;
  ReportSensorValue(Acer^.GsensorSensor, 0, Axes[0], False);
  ReportSensorValue(Acer^.GsensorSensor, 1, Axes[1], False);
  ReportSensorValue(Acer^.GsensorSensor, 2, Axes[2], True);
end;

{ acer_wmi_accel_setup: the first present BST0001. }
procedure SetUpGsensor(Acer: PAcerWmi);
var
  Index: Integer;
  Device: PPlatformDevice;
begin
  Index := FindPlatformDevice('BST0001', 0);
  while Index >= 0 do
  begin
    Device := PlatformDeviceAt(Index);
    if (Device <> nil) and ((Device^.Status and DeviceStatusPresent) <> 0) then
    begin
      Acer^.Gsensor := Device;
      Break;
    end;
    Index := FindPlatformDevice('BST0001', Index + 1);
  end;
  if Acer^.Gsensor = nil then
    Exit;
  Acer^.GsensorSensor := RegisterSensor(Acer^.Node, 'Acer BMA150 accelerometer');
  if Acer^.GsensorSensor = nil then
  begin
    DebugWriteLine('[acer-wmi] Cannot enable accelerometer');
    Acer^.Gsensor := nil;
    Exit;
  end;
  { 9.80665 / 16384 m/s^2 }
  AddSensorChannel(Acer^.GsensorSensor, 'accel_x', '0.000599');
  AddSensorChannel(Acer^.GsensorSensor, 'accel_y', '0.000599');
  AddSensorChannel(Acer^.GsensorSensor, 'accel_z', '0.000599');
  SetSensorMountMatrix(Acer^.GsensorSensor, IdentityMountMatrixText, 'identity');
  { acer_gsensor_open }
  GsensorInit(Acer);
  DebugBeginMessage;
  DebugWrite('[acer-wmi] Acer BMA150 accelerometer at ');
  DebugWrite(@Acer^.Gsensor^.Path[0]);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Radios ------------------------------------------------------------------------------ }

function SetRadio(Context: Pointer; Blocked: Boolean): LongInt;
var
  Radio: PAcerRadio;
begin
  Radio := PAcerRadio(Context);
  Result := 0;
  if not Radio^.Acer^.RadiosReady then
    Exit;
  if not SetValue(Radio^.Acer, RadioCapabilities[Radio^.Index], Ord(not Blocked)) then
    Result := -19;
end;

procedure NoteRadioStates(Acer: PAcerWmi; States: Word);
var
  Index: Integer;
begin
  for Index := 0 to RadioCount - 1 do
    if Acer^.Radios[Index].Switch <> nil then
      NoteRadioSwitchSoft(Acer^.Radios[Index].Switch, (States and RadioDevices[Index]) = 0);
end;

{ acer_rfkill_update: WLAN and Bluetooth. Linux asks for 3G with the
  device bit (40h) where the capability (10h) is wanted, which no
  interface answers, so 3G is not read there and is not here. }
procedure UpdateRadios(Acer: PAcerWmi);
var
  Value: LongWord;
begin
  if (Acer^.Radios[0].Switch <> nil) and GetValue(Acer, AcerCapWireless, Value) then
  begin
    if Acer^.State.Quirks.Wireless = 3 then
    begin
      if Value = 0 then
        SetRadioSwitchHardBlocked(Acer^.Radios[0].Switch, HardBlockSignal)
      else
        SetRadioSwitchHardBlocked(Acer^.Radios[0].Switch, 0);
    end
    else
      NoteRadioSwitchSoft(Acer^.Radios[0].Switch, Value = 0);
  end;
  if (Acer^.Radios[1].Switch <> nil) and GetValue(Acer, AcerCapBluetooth, Value) then
    NoteRadioSwitchSoft(Acer^.Radios[1].Switch, Value = 0);
end;

procedure RunRadioPoll(Context: Pointer);
var
  Acer: PAcerWmi;
begin
  Acer := PAcerWmi(Context);
  while not Acer^.Stopping do
  begin
    WaitForEventWithOptions(Acer^.PollWake, 1000, False);
    if not Acer^.Stopping then
      UpdateRadios(Acer);
  end;
  SignalEvent(Acer^.PollEnded);
end;

procedure InitializeRadios(Acer: PAcerWmi);
var
  Index: Integer;
  Value: LongWord;
  Blocked: Boolean;
begin
  for Index := 0 to RadioCount - 1 do
  begin
    if not HasCap(Acer, RadioCapabilities[Index]) then
      Continue;
    Acer^.Radios[Index].Acer := Acer;
    Acer^.Radios[Index].Index := Index;
    Blocked := False;
    if GetValue(Acer, RadioCapabilities[Index], Value) then
      Blocked := Value = 0;
    Acer^.Radios[Index].Switch := RegisterRadioSwitch(Acer^.Node, RadioNames[Index], RadioTypes[Index], False,
      @SetRadio, @Acer^.Radios[Index], Blocked);
  end;
  Acer^.RadiosReady := True;
  if not Acer^.Events and HasCap(Acer, AcerCapWireless or AcerCapBluetooth or AcerCapThreeG) then
  begin
    InitializeEvent(Acer^.PollWake, EventKindSynchronization, False);
    InitializeEvent(Acer^.PollEnded, EventKindNotification, False);
    Acer^.Polling := CreateSystemThread(@RunRadioPoll, Acer, 18, 'acer-rfkill', False, 128 * 1024) <> nil;
  end;
end;

{ --- Events ------------------------------------------------------------------------------ }

procedure WarnEvent(Text: PChar; First, Second: LongWord; Count: Integer);
begin
  DebugBeginMessage;
  DebugWriteTag('acer-wmi');
  DebugWrite(Text);
  DebugWriteDecimal(First);
  if Count >= 2 then
  begin
    DebugWrite(' - ');
    DebugWriteDecimal(Second);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure NoteHotkey(Acer: PAcerWmi; constref Data: TWmiData);
var
  Key: PSparseKey;
  Code: LongWord;
  States: Word;
begin
  States := Word(Data.Bytes[2]) or (Word(Data.Bytes[3]) shl 8);
  Key := FindSparseKey(@AcerWmiKeymap[0], Data.Bytes[1]);
  if Key = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('acer-wmi');
    DebugWrite('Unknown key number - 0x');
    DebugWriteHex(Data.Bytes[1], 1);
    DebugWriteLine('');
    DebugEndMessage;
    Exit;
  end;
  Code := Data.Bytes[1];
  case Key^.LinuxCode of
    LinuxKeyWlan, LinuxKeyBluetooth: NoteRadioStates(Acer, States);
    LinuxKeyTouchpadToggle:
      if (States and AcerDeviceTouchpad) <> 0 then
        Code := LinuxKeyTouchpadOn
      else
        Code := LinuxKeyTouchpadOff;
  end;
  ReportSparseKeyEvent(Acer^.Keys, @AcerWmiKeymap[0], Code, 1, True);
end;

procedure NoteAcerEvent(Block: PWmiBlock; constref Data: TWmiData; Context: Pointer);
var
  Acer: PAcerWmi;
begin
  Acer := PAcerWmi(Context);
  if Data.Kind = WmiDataNone then
    Exit;
  if Data.Kind <> WmiDataBuffer then
  begin
    WarnEvent('Unknown response received ', Ord(Data.Kind), 0, 1);
    Exit;
  end;
  if Data.Length <> 8 then
  begin
    WarnEvent('Unknown buffer length ', Data.Length, 0, 1);
    Exit;
  end;
  case Data.Bytes[0] of
    HotkeyEvent: NoteHotkey(Acer, Data);
    { acpi-video's. }
    BacklightEvent: ;
    { acer_gsensor_event, then the dock's state: byte 6 (kbd_dock_state). }
    AccelerometerOrDockEvent:
    begin
      GsensorEvent(Acer);
      if HasCap(Acer, AcerCapKeyboardDock) then
        ReportPlatformSwitch(Acer^.Keys, InputSwitchTabletMode, Ord(KeyboardDockIsTablet(Data.Bytes[6])));
    end;
    { The turbo key (4) and the mode key (5) do something only with the
      gaming capabilities, which are not driven. }
    GamingTurboKeyEvent: ;
    AcEvent: ;
  else
    WarnEvent('Unknown function number - ', Data.Bytes[0], Data.Bytes[1], 2);
  end;
end;

{ --- The driver ------------------------------------------------------------------------ }

{ acer_wmi_init up to the platform device: False to not load. }
function DetectInterface(Acer: PAcerWmi): Boolean;
var
  Identity: TSystemIdentity;
  Name: PChar;
  HasAmw0, HasWmid, HasWmid3, HasWmid2: Boolean;
begin
  Result := False;
  Acer^.State.MaxBrightness := $F;
  ReadSystemIdentity(Identity);
  Name := AcerBlacklistMatch(Identity);
  if Name <> nil then
  begin
    DebugWriteLine('[acer-wmi] Blacklisted hardware detected - not loading');
    Exit;
  end;
  FindAcerQuirks(Identity, @Acer^.State);
  if Acer^.State.ForcedName <> nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('acer-wmi');
    DebugWrite('Found ');
    DebugWrite(Acer^.State.ForcedName);
    DebugWrite(', set force_caps to 0x');
    DebugWriteHex(LongWord(Acer^.State.ForcedCaps), 1);
    DebugWriteLine('');
    DebugEndMessage;
  end;
  HasAmw0 := WmiHasGuid(AcerAmw0Guid1);
  HasWmid := WmiHasGuid(AcerWmidGuid1);
  HasWmid2 := WmiHasGuid(AcerWmidGuid2);
  HasWmid3 := WmiHasGuid(AcerWmidGuid3);
  if HasAmw0 and not AcerAmw0Whitelisted(Identity) and not Acer^.State.QuirksKnown then
  begin
    DebugWriteLine('[acer-wmi] Unsupported machine has AMW0_GUID1, unable to load');
    Exit;
  end;
  if HasAmw0 and HasWmid then
    Acer^.State.Kind := AcerInterfaceAmw0Version2;
  if not HasAmw0 and HasWmid then
    Acer^.State.Kind := AcerInterfaceWmid;
  if HasWmid3 then
    Acer^.State.Kind := AcerInterfaceWmidVersion2;
  if Acer^.State.Kind <> AcerInterfaceNone then
    ReadTypeAa(@Acer^.State);
  if HasWmid2 and (Acer^.State.Kind <> AcerInterfaceNone) then
  begin
    if not Acer^.State.HasTypeAa and not SetWmidCapabilities(@Acer^.State) then
    begin
      DebugWriteLine('[acer-wmi] Unable to detect available WMID devices');
      Exit;
    end;
    { WMID always provides brightness methods. }
    Acer^.State.Capability := Acer^.State.Capability or AcerCapBrightness;
  end
  else if not HasWmid2 and (Acer^.State.Kind <> AcerInterfaceNone) and not Acer^.State.HasTypeAa and
    (Acer^.State.ForcedCaps = AcerNoForcedCaps) then
  begin
    DebugWriteLine('[acer-wmi] No WMID device detection method found');
    Exit;
  end;
  if HasAmw0 and not HasWmid then
  begin
    Acer^.State.Kind := AcerInterfaceAmw0;
    if not SetAmw0Capabilities(@Acer^.State) then
    begin
      DebugWriteLine('[acer-wmi] Unable to detect available AMW0 devices');
      Exit;
    end;
  end;
  if HasAmw0 then
    FindAmw0MailLed(@Acer^.State);
  if Acer^.State.Kind = AcerInterfaceNone then
  begin
    DebugWriteLine('[acer-wmi] No or unsupported WMI interface, unable to load');
    Exit;
  end;
  ApplyAcerQuirks(@Acer^.State);
  { acpi_video_get_backlight_type is not vendor: the panel is ACPI
    video's or the GPU's. }
  Acer^.State.Capability := Acer^.State.Capability and not AcerCapBrightness;
  if HasWmid3 then
    Acer^.State.Capability := Acer^.State.Capability or AcerCapSetFunctionMode;
  if Acer^.State.ForcedCaps <> AcerNoForcedCaps then
    Acer^.State.Capability := LongWord(Acer^.State.ForcedCaps);
  if HasWmid3 and HasCap(Acer, AcerCapSetFunctionMode) then
  begin
    if not SetFunctionMode($10, $10, 'RF Button') then
      DebugWriteLine('[acer-wmi] Cannot enable RF Button Driver');
    if not SetFunctionMode($01, $01, 'Launch Manager') then
    begin
      DebugWriteLine('[acer-wmi] Cannot enable Launch Manager mode');
      Exit;
    end;
  end;
  Result := True;
end;

procedure StopAcer(Acer: PAcerWmi);
var
  Index: Integer;
begin
  Acer^.Stopping := True;
  UnregisterPowerHandlersWith(Acer);
  if Acer^.Polling then
  begin
    SignalEvent(Acer^.PollWake);
    WaitForEvent(Acer^.PollEnded);
  end;
  if Acer^.Events then
    WmiRemoveNotifyHandler(EventGuid);
  if Acer^.GsensorSensor <> nil then
  begin
    UnregisterSensor(Acer^.GsensorSensor);
    Acer^.GsensorSensor := nil;
  end;
  { Its tablet-mode switch goes with it. }
  ForgetPlatformKeys(Acer^.Keys);
  for Index := 0 to RadioCount - 1 do
    if Acer^.Radios[Index].Switch <> nil then
      UnregisterRadioSwitch(Acer^.Radios[Index].Switch);
  if Acer^.MailLight <> nil then
  begin
    { acer_led_exit. }
    SetValue(Acer, AcerCapMailLed, 0);
    UnregisterLight(Acer^.MailLight);
  end;
end;

function ProbeAcer(Block: PWmiBlock; out Context: Pointer): Boolean;
var
  Acer: PAcerWmi;
  Tablet: Boolean;
begin
  Context := nil;
  Result := False;
  if Instance <> nil then
    Exit;
  if not CallLockReady then
  begin
    InitializeMutex(CallLock);
    CallLockReady := True;
  end;
  Acer := AllocateZeroedKernelMemory(SizeOf(TAcerWmi));
  if Acer = nil then
    Exit;
  DebugWriteLine('[acer-wmi] Acer Laptop ACPI-WMI Extras');
  Acer^.Node := Block^.Node;
  if not DetectInterface(Acer) then
  begin
    FreeKernelMemory(Acer);
    Exit;
  end;
  InitializePlatformKeys(Acer^.Keys, 'Acer WMI hotkeys');
  if WmiHasGuid(EventGuid) then
  begin
    Acer^.Events := WmiInstallNotifyHandler(EventGuid, @NoteAcerEvent, Acer);
    if not Acer^.Events then
    begin
      FreeKernelMemory(Acer);
      Exit;
    end;
    if HasCap(Acer, AcerCapKeyboardDock) and ReadKeyboardDockState(Tablet) then
      ReportPlatformSwitch(Acer^.Keys, InputSwitchTabletMode, Ord(Tablet));
    SetUpGsensor(Acer);
  end;
  if HasCap(Acer, AcerCapMailLed) then
    Acer^.MailLight := RegisterLight(Acer^.Node, 'acer-wmi::mail', 1, 0, nil, @SetMailLight, Acer);
  InitializeRadios(Acer);
  RegisterPowerHandler('acer-wmi', PowerStageDevices, @SuspendAcer, @ResumeAcer, Acer);
  if Acer^.Node <> nil then
  begin
    SetNodeIntegerProperty(Acer^.Node, 'acer.capability', Acer^.State.Capability);
    SetNodeIntegerProperty(Acer^.Node, 'acer.interface', Ord(Acer^.State.Kind));
  end;
  DebugBeginMessage;
  DebugWriteTag('acer-wmi');
  DebugWrite('interface ');
  DebugWriteDecimal(Ord(Acer^.State.Kind));
  DebugWrite(', capabilities 0x');
  DebugWriteHex(Acer^.State.Capability, 1);
  if Acer^.State.QuirkName <> nil then
  begin
    DebugWrite(', quirks of ');
    DebugWrite(Acer^.State.QuirkName);
  end;
  DebugWriteLine('');
  DebugEndMessage;
  Instance := Acer;
  Context := Acer;
  Result := True;
end;

procedure RemoveAcer(Block: PWmiBlock; Context: Pointer);
var
  Acer: PAcerWmi;
begin
  Acer := PAcerWmi(Context);
  if Acer = nil then
    Exit;
  StopAcer(Acer);
  if Instance = Acer then
    Instance := nil;
  FreeKernelMemory(Acer);
end;

const
  AcerGuids: array[0..3] of PChar = (AcerWmidGuid1, AcerWmidGuid3, AcerAmw0Guid1, nil);
  AcerDriver: TWmiDriver = (Name: 'acer-wmi'; Guids: @AcerGuids[0]; Probe: @ProbeAcer; Remove: @RemoveAcer;
    Notify: nil; NoSingleton: False);

procedure RegisterAcerWmiDriver;
begin
  RegisterWmiDriver(AcerDriver);
end;

end.
