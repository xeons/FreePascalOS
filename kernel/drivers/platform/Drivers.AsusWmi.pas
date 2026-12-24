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
  asus-nb-wmi: Asus notebooks' WMI hotkeys and platform controls, as
  Linux 7.3.7's asus-wmi.c with asus-nb-wmi.c's driver does them
  (asus_wmi_probe, asus_wmi_add), for a model with no DMI quirk
  (quirk_asus_unknown: wapf 0, wmi_backlight_set_devstate; the VivoBook
  E210MA has none). It binds the notebook event GUID's block
  (0B3CBB35-...) and calls the management GUID's (97845ED0-...) WMNB
  with a 24-byte argument buffer (bios_args), in this order:
    INIT(0, 0), SPEC(0, 9), SFUN(0, 0) (logged); DSTS, or DCTS when the
    WMI device's _UID is "ASUSWMI"; DEVS CWAP 0 (wapf);
    the fan: CPU_FAN_CTRL present (DSTS) is a "SPEC83" fan, set to
    automatic (DEVS CPU_FAN_CTRL 0, answer 1), shown as hardware
    monitor "asus" fan1 "cpu_fan" (DSTS & FFFFh times 100 rpm);
    the keyboard backlight, if DSTS KBD_BACKLIGHT answers (levels 0-3;
    DEVS 80h | level);
    WLAN with the presence and user bits: the BIOS cannot keep its
    state, so it is set through WLAN_LED (wlan_ctrl_by_user); unless
    that holds and an ATK4001/ATK4002 device is there (ashs_present),
    the radios WLAN, Bluetooth, WiMAX, WWAN, GPS and UWB that DSTS says
    are there become radio switches asus-wlan, asus-bluetooth, ...
    (DEVS id, 1 on, 0 off);
    DEVS BACKLIGHT 2 (wmi_backlight_set_devstate: ACPI video drives the
    panel here);
    the Fn lock, when FNLOCK is present and not disabled by the BIOS
    (bit 0): locked (fnlock_default), DEVS FNLOCK 1; its toggle event
    (4Eh) flips it;
    the battery's charge_control_end_threshold, when RSOC is present:
    100 at start (DEVS RSOC 100, answer 1), set by anyone after that.
  Events: the integer of _WED masked to FFFFh, asus_nb_wmi_key_filter,
  then asus_wmi_handle_event_code: the keyboard light's up, down and
  toggle (C4h, C5h, C7h), the Fn lock (4Eh), fan mode keys (99h, AEh:
  nothing without fan boost or a throttle policy), keystone (B4h),
  else asus_nb_wmi_keymap (Drivers.AsusWmiKeys), pressed and released.
  The brightness keys (2Eh-2Fh, 20h-2Fh range of the keymap) are left
  out while the ACPI video outputs report them (Io.AcpiVideoKeys), the
  volume keys (30h-32h) once the PS/2 keyboard sent them itself (the
  i8042 filter's atkbd_reports_vol_keys). The charge threshold extends
  only BAT0, BAT1, BATC or BATT. Resume sends the keyboard light and the
  Fn lock again (asus_hotk_resume).
  Left out (absent on the E210MA, whose ATKD answers only for the ids
  00010011h, 00010013h, 00110013h, 00120057h, 00100023h, 00010003h and
  00050011h): throttle thermal policy and fan boost, fan curves, the
  GPU MUX and dGPU, screenpad, TUF RGB, the tablet switch, the PCI
  hotplug of hotplug_wireless, the ROG tunables.
}
unit Drivers.AsusWmi;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterAsusWmiDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Memory.KernelHeap,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiNamespace,
  Io.RadioSwitches,
  Io.KeyboardBacklight,
  Io.HardwareMonitorChannels,
  Io.HardwareMonitors,
  Io.PowerSupplyProperties,
  Io.PowerSupplies,
  Io.PlatformKeys,
  Io.AcpiVideoKeys,
  Io.PowerManagement,
  Drivers.Ps2Keyboard,
  Drivers.WmiBlocks,
  Drivers.AsusWmiKeys,
  Debug.Output;

const
  ErrorIo = -5;
  ErrorNoDevice = -19;
  RadioCount = 6;
  RadioIds: array[0..RadioCount - 1] of LongWord = (AsusDeviceWlan, AsusDeviceBluetooth, AsusDeviceWimax,
    AsusDeviceWwan3g, AsusDeviceGps, AsusDeviceUwb);
  RadioNames: array[0..RadioCount - 1] of PChar = ('asus-wlan', 'asus-bluetooth', 'asus-wimax', 'asus-wwan3g',
    'asus-gps', 'asus-uwb');
  RadioTypes: array[0..RadioCount - 1] of LongWord = (RadioTypeWlan, RadioTypeBluetooth, RadioTypeWimax,
    RadioTypeWwan, RadioTypeGps, RadioTypeUwb);

type
  PAsusWmi = ^TAsusWmi;
  PAsusRadio = ^TAsusRadio;
  TAsusRadio = record
    Asus: PAsusWmi;
    DeviceId: LongWord;
    Switch: PRadioSwitch;
  end;

  TAsusWmi = record
    Management: PWmiBlock;
    Node: PDeviceNode;
    DstsId: LongWord;
    WlanControlByUser: Boolean;
    Radios: array[0..RadioCount - 1] of TAsusRadio;
    Monitor: PHardwareMonitor;
    FanChannel: LongInt;
    KeyboardLight: Boolean;
    KeyboardLevel: LongInt;
    FnLockPresent: Boolean;
    FnLocked: Boolean;
    BatteryLimit: Boolean;
    ChargeEndThreshold: LongInt;
    Extension: TPowerSupplyExtension;
    Keys: TPlatformKeys;
  end;

var
  { asus_wmi_eval_lock. }
  EvaluationLock: TMutex;
  EvaluationLockReady: Boolean;
  { One instance, as Linux's asus_wmi (the battery extension's). }
  Instance: PAsusWmi;

{ --- Calls ------------------------------------------------------------------------- }

{ asus_wmi_evaluate_method3: 0, ErrorIo, or ErrorNoDevice when it answers
  ASUS_WMI_UNSUPPORTED_METHOD. }
function Evaluate(Asus: PAsusWmi; MethodId, Argument0, Argument1: LongWord; out Value: LongWord): LongInt;
var
  Arguments: array[0..5] of LongWord;
  Output: TWmiData;
  Done: Boolean;
begin
  Value := 0;
  ZeroMemory(@Arguments[0], SizeOf(Arguments));
  Arguments[0] := Argument0;
  Arguments[1] := Argument1;
  AcquireMutex(EvaluationLock);
  Done := WmiEvaluateMethod(Asus^.Management, 0, MethodId, @Arguments[0], SizeOf(Arguments), Output);
  ReleaseMutex(EvaluationLock);
  if not Done then
    Exit(ErrorIo);
  if Output.Kind = WmiDataInteger then
    Value := LongWord(Output.Integer);
  if Value = AsusUnsupportedMethod then
    Exit(ErrorNoDevice);
  Result := 0;
end;

function GetDeviceState(Asus: PAsusWmi; DeviceId: LongWord; out Value: LongWord): LongInt;
begin
  Result := Evaluate(Asus, Asus^.DstsId, DeviceId, 0, Value);
  if (Result = 0) and (Value = $FFFFFFFF) then
    Result := ErrorNoDevice;
end;

function SetDeviceState(Asus: PAsusWmi; DeviceId, Parameter: LongWord; out Value: LongWord): LongInt;
begin
  Result := Evaluate(Asus, AsusMethodDevs, DeviceId, Parameter, Value);
end;

function DeviceIsPresent(Asus: PAsusWmi; DeviceId: LongWord): Boolean;
var
  Value: LongWord;
begin
  Result := (GetDeviceState(Asus, DeviceId, Value) = 0) and ((Value and AsusPresenceBit) <> 0);
end;

function SimpleState(Asus: PAsusWmi; DeviceId: LongWord): LongInt;
var
  Value: LongWord;
begin
  if GetDeviceState(Asus, DeviceId, Value) <> 0 then
    Exit(-1);
  Result := AsusSimpleState(Value);
end;

procedure LogValue(Text: PChar; Value: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('asus-wmi');
  DebugWrite(Text);
  DebugWrite('0x');
  DebugWriteHex(Value, 1);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- asus_wmi_platform_init ----------------------------------------------------------- }

function ManagementUidIsAsusWmi(Asus: PAsusWmi): Boolean;
var
  Value: TAmlValue;
begin
  Result := False;
  LockAmlInterpreter;
  if EvaluatePath(PAmlNode(Asus^.Management^.Device), '_UID', nil, 0, Value) then
  begin
    Result := (Value.Kind = AmlString) and (ValueLength(Value) = 7) and
      MemoryIsEqual(ValueData(Value), PChar(AsusUidAsusWmi), 7);
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
end;

procedure InitializePlatform(Asus: PAsusWmi);
var
  Value: LongWord;
begin
  if Evaluate(Asus, AsusMethodInit, 0, 0, Value) = 0 then
    LogValue('Initialization: ', Value);
  if Evaluate(Asus, AsusMethodSpec, 0, 9, Value) = 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('asus-wmi');
    DebugWrite('BIOS WMI version: ');
    DebugWriteDecimal(Value shr 16);
    DebugWrite('.');
    DebugWriteDecimal(Value and $FF);
    DebugWriteLine('');
    DebugEndMessage;
  end;
  if Evaluate(Asus, AsusMethodSfun, 0, 0, Value) = 0 then
    LogValue('SFUN value: ', Value);
  if ManagementUidIsAsusWmi(Asus) then
  begin
    DebugWriteLine('[asus-wmi] Detected ASUSWMI, use DCTS');
    Asus^.DstsId := AsusMethodDcts;
  end
  else
  begin
    DebugWriteLine('[asus-wmi] Detected a _UID other than ASUSWMI, use DSTS');
    Asus^.DstsId := AsusMethodDsts;
  end;
  { quirk_asus_unknown's wapf is 0 (>= 0: set). }
  SetDeviceState(Asus, AsusDeviceCwap, 0, Value);
end;

{ --- The fan --------------------------------------------------------------------------- }

procedure RefreshFan(Monitor: PHardwareMonitor);
var
  Asus: PAsusWmi;
  Value: LongWord;
begin
  Asus := PAsusWmi(Monitor^.Context);
  if GetDeviceState(Asus, AsusDeviceCpuFanControl, Value) = 0 then
    SetHwmonReading(Monitor, Asus^.FanChannel, Int64(Value and $FFFF) * 100, True)
  else
    SetHwmonReading(Monitor, Asus^.FanChannel, 0, False);
end;

procedure InitializeFan(Asus: PAsusWmi);
var
  Value: LongWord;
begin
  if not DeviceIsPresent(Asus, AsusDeviceCpuFanControl) then
    Exit;
  { asus_fan_set_auto. }
  if (SetDeviceState(Asus, AsusDeviceCpuFanControl, 0, Value) <> 0) or (Value <> 1) then
    DebugWriteLine('[asus-wmi] the fan did not take automatic control');
  if DeviceIsPresent(Asus, AsusDeviceGpuFanControl) then
    SetDeviceState(Asus, AsusDeviceGpuFanControl, 0, Value);
  Asus^.Monitor := RegisterHardwareMonitor(Asus^.Node, 'asus', @RefreshFan, Asus);
  if Asus^.Monitor <> nil then
    Asus^.FanChannel := AddHwmonSensor(Asus^.Monitor, HwmonFan, 'cpu_fan');
  DebugWriteLine('[asus-wmi] CPU fan (SPEC83) in automatic mode');
end;

{ --- The keyboard light -------------------------------------------------------------- }

function ReadKeyboardLevel(Asus: PAsusWmi; out Level: LongInt): Boolean;
var
  Value: LongWord;
begin
  Result := False;
  Level := 0;
  if (GetDeviceState(Asus, AsusDeviceKeyboardBacklight, Value) <> 0) or ((Value and AsusPresenceBit) = 0) then
    Exit;
  Value := Value and $FFFF;
  { Unknown status is considered as off. }
  if Value = $8000 then
    Value := 0;
  Level := LongInt(Value and $7F);
  Result := True;
end;

procedure WriteKeyboardLevel(Asus: PAsusWmi; Level: LongInt);
var
  Value: LongWord;
begin
  Level := ClampAsusKeyboardLevel(Level);
  if Level < 0 then
    Exit;
  Asus^.KeyboardLevel := Level;
  SetDeviceState(Asus, AsusDeviceKeyboardBacklight, $80 or (LongWord(Level) and $7F), Value);
end;

function SetKeyboardLight(Context: Pointer; Percent: LongWord): Boolean;
begin
  WriteKeyboardLevel(PAsusWmi(Context), (LongInt(Percent) * AsusKeyboardMaximumLevel + 50) div 100);
  Result := True;
end;

function GetKeyboardLight(Context: Pointer; out Percent: LongWord): Boolean;
var
  Level: LongInt;
begin
  Result := ReadKeyboardLevel(PAsusWmi(Context), Level);
  Percent := LongWord(ClampAsusKeyboardLevel(Level)) * 100 div AsusKeyboardMaximumLevel;
end;

procedure InitializeKeyboardLight(Asus: PAsusWmi);
var
  Level: LongInt;
begin
  Asus^.KeyboardLight := ReadKeyboardLevel(Asus, Level);
  if not Asus^.KeyboardLight then
    Exit;
  Asus^.KeyboardLevel := ClampAsusKeyboardLevel(Level);
  RegisterKeyboardLight('asus::kbd_backlight', @SetKeyboardLight, @GetKeyboardLight, Asus,
    LongWord(Asus^.KeyboardLevel) * 100 div AsusKeyboardMaximumLevel);
end;

{ --- The radios ------------------------------------------------------------------------ }

function SetRadio(Context: Pointer; Blocked: Boolean): LongInt;
var
  Radio: PAsusRadio;
  DeviceId: LongWord;
  Value: LongWord;
begin
  Radio := PAsusRadio(Context);
  DeviceId := Radio^.DeviceId;
  { The BIOS cannot keep the WLAN state when the user bit is set: it is
    kept in WLAN_LED, as the Windows application does. }
  if (DeviceId = AsusDeviceWlan) and Radio^.Asus^.WlanControlByUser then
    DeviceId := AsusDeviceWlanLed;
  if SetDeviceState(Radio^.Asus, DeviceId, Ord(not Blocked), Value) <> 0 then
    Exit(ErrorIo);
  Result := 0;
end;

{ ashs_present: the ATK4001 or ATK4002 wireless device is there. }
function WirelessDevicePresent: Boolean;
begin
  Result := (FindPlatformDevice('ATK4001', 0) >= 0) or (FindPlatformDevice('ATK4002', 0) >= 0);
end;

procedure InitializeRadios(Asus: PAsusWmi);
var
  Index: Integer;
  State: LongInt;
  Blocked: Boolean;
  Value: LongWord;
begin
  GetDeviceState(Asus, AsusDeviceWlan, Value);
  if (Value and (AsusPresenceBit or AsusUserBit)) = (AsusPresenceBit or AsusUserBit) then
    Asus^.WlanControlByUser := True;
  if Asus^.WlanControlByUser and WirelessDevicePresent then
    Exit;
  for Index := 0 to RadioCount - 1 do
  begin
    State := SimpleState(Asus, RadioIds[Index]);
    if State < 0 then
      Continue;
    Asus^.Radios[Index].Asus := Asus;
    Asus^.Radios[Index].DeviceId := RadioIds[Index];
    Blocked := State = 0;
    Asus^.Radios[Index].Switch := RegisterRadioSwitch(Asus^.Node, RadioNames[Index], RadioTypes[Index], True,
      @SetRadio, @Asus^.Radios[Index], Blocked);
  end;
end;

{ --- The battery ----------------------------------------------------------------------- }

procedure ReadChargeLimit(Extension: PPowerSupplyExtension; var Values: TPowerSupplyValues);
var
  Asus: PAsusWmi;
begin
  Asus := PAsusWmi(Extension^.Context);
  if (Asus^.ChargeEndThreshold >= 0) and (Asus^.ChargeEndThreshold <= 100) then
    SetPowerValue(Values, PowerChargeControlEndThreshold, Asus^.ChargeEndThreshold);
end;

function SetChargeLimit(Extension: PPowerSupplyExtension; Prop: TPowerSupplyProperty; Value: Int64): LongInt;
var
  Asus: PAsusWmi;
  Answer: LongWord;
begin
  Asus := PAsusWmi(Extension^.Context);
  if Prop <> PowerChargeControlEndThreshold then
    Exit(ErrorNotPermitted);
  if (Value < 0) or (Value > 100) then
    Exit(ErrorInvalidArgument);
  Result := SetDeviceState(Asus, AsusDeviceBatteryChargeLimit, LongWord(Value), Answer);
  if Result <> 0 then
    Exit;
  if Answer <> 1 then
    Exit(ErrorIo);
  { Nothing in the firmware reads it back: it is kept. }
  Asus^.ChargeEndThreshold := LongInt(Value);
end;

{ asus_wmi_battery_add: the WMI method names no battery, so only the
  first one's names are taken (BAT0, BAT1, BATC, BATT). }
function AcceptsBattery(Extension: PPowerSupplyExtension; SupplyName: PChar): Boolean;
begin
  Result := (SupplyName <> nil) and (TextIsEqual(SupplyName, 'BAT0') or TextIsEqual(SupplyName, 'BAT1') or
    TextIsEqual(SupplyName, 'BATC') or TextIsEqual(SupplyName, 'BATT'));
end;

procedure InitializeBattery(Asus: PAsusWmi);
var
  Answer: LongWord;
begin
  if not DeviceIsPresent(Asus, AsusDeviceBatteryChargeLimit) then
    Exit;
  Asus^.ChargeEndThreshold := 100;
  if SetDeviceState(Asus, AsusDeviceBatteryChargeLimit, 100, Answer) <> 0 then
  begin
    DebugWriteLine('[asus-wmi] Failed to reset battery charge threshold');
    Exit;
  end;
  if Answer <> 1 then
  begin
    DebugWriteLine('[asus-wmi] Error in battery charge threshold reset');
    Exit;
  end;
  Asus^.BatteryLimit := True;
  Asus^.Extension.Name := 'ASUS Battery Extension';
  Asus^.Extension.Writable := [PowerChargeControlEndThreshold];
  Asus^.Extension.Read := @ReadChargeLimit;
  Asus^.Extension.Setter := @SetChargeLimit;
  Asus^.Extension.Context := Asus;
  Asus^.Extension.Accepts := @AcceptsBattery;
  RegisterPowerSupplyExtension(@Asus^.Extension);
  DebugWriteLine('[asus-wmi] battery charge threshold 100% (charge_control_end_threshold)');
end;

{ --- Events ----------------------------------------------------------------------------- }

procedure UpdateFnLock(Asus: PAsusWmi);
var
  Value: LongWord;
begin
  SetDeviceState(Asus, AsusDeviceFnLock, Ord(Asus^.FnLocked), Value);
end;

procedure HandleEventCode(Asus: PAsusWmi; Code: LongInt);
begin
  Code := FilterAsusEventCode(LongWord(Code), AcpiVideoHandlesBrightnessKeys, Ps2KeyboardReportsVolumeKeys);
  if Code < 0 then
    Exit;
  case AsusEventActionOf(LongWord(Code)) of
    AsusEventKeyboardUp:
      if Asus^.KeyboardLight then
        WriteKeyboardLevel(Asus, Asus^.KeyboardLevel + 1);
    AsusEventKeyboardDown:
      if Asus^.KeyboardLight then
        WriteKeyboardLevel(Asus, Asus^.KeyboardLevel - 1);
    AsusEventKeyboardToggle:
      if Asus^.KeyboardLight then
      begin
        if Asus^.KeyboardLevel >= AsusKeyboardMaximumLevel then
          WriteKeyboardLevel(Asus, 0)
        else
          WriteKeyboardLevel(Asus, Asus^.KeyboardLevel + 1);
      end;
    AsusEventFnLockToggle:
      begin
        Asus^.FnLocked := not Asus^.FnLocked;
        UpdateFnLock(Asus);
      end;
    AsusEventFanMode, AsusEventKeystone, AsusEventIgnore:
      { No fan boost, throttle policy or keystone here. };
    AsusEventKey:
      if not ReportSparseKeyEvent(Asus^.Keys, @AsusNotebookKeymap[0], LongWord(Code), 1, True) then
        LogValue('Unknown key code ', LongWord(Code));
  end;
end;

procedure NoteAsusEvent(Block: PWmiBlock; constref Data: TWmiData; Context: Pointer);
begin
  if Data.Kind <> WmiDataInteger then
  begin
    DebugWriteLine('[asus-wmi] Failed to get notify code');
    Exit;
  end;
  HandleEventCode(PAsusWmi(Context), LongInt(Data.Integer and AsusEventMask));
end;

{ --- The driver ------------------------------------------------------------------------- }

{ asus_hotk_resume (and restore): the keyboard light's level and the Fn
  lock sent again (the tablet switch is not driven). }
procedure ResumeAsus(Context: Pointer);
var
  Asus: PAsusWmi;
  Value: LongWord;
begin
  Asus := PAsusWmi(Context);
  if Asus^.KeyboardLight then
    SetDeviceState(Asus, AsusDeviceKeyboardBacklight, $80 or (LongWord(Asus^.KeyboardLevel) and $7F), Value);
  if Asus^.FnLockPresent then
    UpdateFnLock(Asus);
end;

procedure ReleaseAsus(Asus: PAsusWmi);
var
  Index: Integer;
begin
  UnregisterPowerHandlersWith(Asus);
  if Asus^.BatteryLimit then
    UnregisterPowerSupplyExtension(@Asus^.Extension);
  for Index := 0 to RadioCount - 1 do
    if Asus^.Radios[Index].Switch <> nil then
      UnregisterRadioSwitch(Asus^.Radios[Index].Switch);
  if Asus^.KeyboardLight then
    RemoveKeyboardLight(Asus);
  if Asus^.Monitor <> nil then
    UnregisterHardwareMonitor(Asus^.Monitor);
  FreeKernelMemory(Asus);
end;

function ProbeAsus(Block: PWmiBlock; out Context: Pointer): Boolean;
var
  Asus: PAsusWmi;
  Value: LongWord;
begin
  Context := nil;
  Result := False;
  if Instance <> nil then
    Exit;
  if not EvaluationLockReady then
  begin
    InitializeMutex(EvaluationLock);
    EvaluationLockReady := True;
  end;
  Asus := AllocateZeroedKernelMemory(SizeOf(TAsusWmi));
  if Asus = nil then
    Exit;
  Asus^.Management := WmiFindBlock(AsusWmiManagementGuid);
  if Asus^.Management = nil then
  begin
    DebugWriteLine('[asus-wmi] ASUS Management GUID not found');
    FreeKernelMemory(Asus);
    Exit;
  end;
  Asus^.Node := Block^.Node;
  Asus^.FanChannel := -1;
  InitializePlatform(Asus);
  if DeviceIsPresent(Asus, AsusDeviceThrottleThermalPolicy) or
     DeviceIsPresent(Asus, AsusDeviceThrottleThermalPolicyVivo) or DeviceIsPresent(Asus, AsusDeviceFanBoostMode) then
    DebugWriteLine('[asus-wmi] a throttle thermal policy or fan boost mode is present (not driven)');
  InitializePlatformKeys(Asus^.Keys, 'asus-nb-wmi');
  InitializeFan(Asus);
  InitializeKeyboardLight(Asus);
  InitializeRadios(Asus);
  { wmi_backlight_set_devstate: the panel is ACPI video's. }
  SetDeviceState(Asus, AsusDeviceBacklight, 2, Value);
  if (GetDeviceState(Asus, AsusDeviceFnLock, Value) = 0) and ((Value and AsusPresenceBit) <> 0) and
     ((Value and AsusFnLockBiosDisabled) = 0) then
  begin
    Asus^.FnLockPresent := True;
    Asus^.FnLocked := True;
    UpdateFnLock(Asus);
    DebugWriteLine('[asus-wmi] Fn lock on');
  end;
  InitializeBattery(Asus);
  RegisterPowerHandler('asus-nb-wmi', PowerStageDevices, nil, @ResumeAsus, Asus);
  if Asus^.Node <> nil then
  begin
    SetNodeIntegerProperty(Asus^.Node, 'asus.fn-lock', Ord(Asus^.FnLockPresent));
    SetNodeIntegerProperty(Asus^.Node, 'asus.wlan-by-user', Ord(Asus^.WlanControlByUser));
    SetNodeIntegerProperty(Asus^.Node, 'asus.charge-limit', Ord(Asus^.BatteryLimit));
  end;
  Instance := Asus;
  Context := Asus;
  Result := True;
end;

procedure RemoveAsus(Block: PWmiBlock; Context: Pointer);
begin
  if Context = nil then
    Exit;
  if Instance = PAsusWmi(Context) then
    Instance := nil;
  ReleaseAsus(PAsusWmi(Context));
end;

const
  AsusGuids: array[0..1] of PChar = (AsusNotebookEventGuid, nil);
  AsusDriver: TWmiDriver = (Name: 'asus-nb-wmi'; Guids: @AsusGuids[0]; Probe: @ProbeAsus; Remove: @RemoveAsus;
    Notify: @NoteAsusEvent; NoSingleton: False);

procedure RegisterAsusWmiDriver;
begin
  RegisterWmiDriver(AsusDriver);
end;

end.
