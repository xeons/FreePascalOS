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
  intel-vbtn: Intel's virtual buttons and switches (INT33D6), as Linux
  7.3.7's intel/vbtn.c. The device has buttons if it has VBDL, and
  switches if it has VGBS on a machine that is a convertible or
  detachable (chassis 31, 32) or one of the listed models, and is not a
  dual-accelerometer one (dual_accel_detect: KIOX010A with KIOX020A,
  DUAL250E, or a BOSC0200 with two I2C clients). After the notify
  handler is in, VBDL is evaluated (it tells the firmware a driver
  listens), then VGBS gives the tablet mode (bit 40h or 10h clear:
  tablet). A Notify is an even code pressed, an odd one released,
  through intel_vbtn_keymap (power, the Windows key, volume, rotate
  lock) or intel_vbtn_switchmap (tablet and laptop mode; the dock
  codes ignored); a press is released at once when the odd code has no
  entry or an ignored one. A switch event on a device without switches
  registers them, as Linux does. Left out: the wake-up mode around
  suspend (button wake events not reported) and VGBS again after
  resume: this system has no suspend hook for platform drivers yet.
}
unit Drivers.IntelVirtualButtons;

{$mode objfpc}

interface

procedure RegisterIntelVirtualButtonsDriver;

implementation

uses
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Mutex,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.SystemIdentity,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiNamespace,
  Io.AcpiPlatformDrivers,
  Io.AcpiDeviceNotify,
  Io.SparseKeymaps,
  Io.PlatformKeys,
  Debug.Output;

const
  TabletModeFlag = $40;
  TabletModeFlagAlternative = $10;
  TabletModeFlags = TabletModeFlag or TabletModeFlagAlternative;

  ButtonMap: array[0..10] of TSparseKey = (
    (Kind: SparseKeyKey; Code: $C0; LinuxCode: LinuxKeyPower; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $C1; LinuxCode: LinuxKeyPower; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $C2; LinuxCode: LinuxKeyLeftMeta; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $C3; LinuxCode: LinuxKeyLeftMeta; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $C4; LinuxCode: LinuxKeyVolumeUp; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $C5; LinuxCode: LinuxKeyVolumeUp; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $C6; LinuxCode: LinuxKeyVolumeDown; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $C7; LinuxCode: LinuxKeyVolumeDown; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $C8; LinuxCode: LinuxKeyRotateLockToggle; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $C9; LinuxCode: LinuxKeyRotateLockToggle; SwitchValue: 0),
    (Kind: SparseKeyEnd; Code: 0; LinuxCode: 0; SwitchValue: 0));
  SwitchMap: array[0..4] of TSparseKey = (
    (Kind: SparseKeyIgnore; Code: $CA; LinuxCode: LinuxSwitchDock; SwitchValue: 1),
    (Kind: SparseKeyIgnore; Code: $CB; LinuxCode: LinuxSwitchDock; SwitchValue: 0),
    (Kind: SparseKeySwitch; Code: $CC; LinuxCode: LinuxSwitchTabletMode; SwitchValue: 1),
    (Kind: SparseKeySwitch; Code: $CD; LinuxCode: LinuxSwitchTabletMode; SwitchValue: 0),
    (Kind: SparseKeyEnd; Code: 0; LinuxCode: 0; SwitchValue: 0));

  { dmi_switches_allow_list's models (vendor, product; substrings). }
  AllowedModelCount = 4;
  AllowedVendors: array[0..AllowedModelCount - 1] of PChar = ('Dell Inc.', 'Hewlett-Packard', 'Acer', 'Dell Inc.');
  AllowedProducts: array[0..AllowedModelCount - 1] of PChar = ('Venue 11 Pro 7130', 'HP Pavilion 13 x360 PC',
    'Switch SA5-271', 'Inspiron 7352');

type
  PVirtualButtons = ^TVirtualButtons;
  TVirtualButtons = record
    Device: PPlatformDevice;
    { Linux's priv->mutex: one event at a time. }
    Lock: TMutex;
    DualAccelerometer: Boolean;
    HasButtons: Boolean;
    HasSwitches: Boolean;
    Buttons: TPlatformKeys;
    Switches: TPlatformKeys;
  end;

function HasMethod(Device: PPlatformDevice; Name: PChar): Boolean;
var
  Node: PAmlNode;
begin
  LockAmlInterpreter;
  Node := FindChild(PAmlNode(Device^.Node), SegmentOf(Name));
  Result := (Node <> nil) and (Node^.Kind = NodeMethod);
  UnlockAmlInterpreter;
end;

function DevicePresent(Id: PChar): Boolean;
begin
  Result := FindPlatformDevice(Id, 0) >= 0;
end;

function DetectDualAccelerometer: Boolean;
var
  Index: Integer;
begin
  if DevicePresent('KIOX010A') and DevicePresent('KIOX020A') then
    Exit(True);
  if DevicePresent('DUAL250E') then
    Exit(True);
  Index := FindPlatformDevice('BOSC0200', 0);
  Result := (Index >= 0) and (PlatformDeviceAt(Index)^.Resources.SerialBusCount = 2);
end;

function SwitchesAllowed: Boolean;
var
  Identity: TSystemIdentity;
  Index: Integer;
begin
  Result := False;
  if not ReadSystemIdentity(Identity) then
    Exit;
  if (Identity.ChassisType = ChassisConvertible) or (Identity.ChassisType = ChassisDetachable) then
    Exit(True);
  for Index := 0 to AllowedModelCount - 1 do
    if TextContains(@Identity.Vendor[0], AllowedVendors[Index]) and
       TextContains(@Identity.Product[0], AllowedProducts[Index]) then
      Exit(True);
end;

procedure DetectTabletMode(Buttons: PVirtualButtons);
var
  Value: TAmlValue;
  State: QWord;
  Known: Boolean;
begin
  State := 0;
  LockAmlInterpreter;
  Known := EvaluatePath(PAmlNode(Buttons^.Device^.Node), 'VGBS', nil, 0, Value);
  if Known then
  begin
    Known := ValueToInteger(Value, True, State);
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
  if not Known then
    Exit;
  ReportPlatformSwitch(Buttons^.Switches, InputSwitchTabletMode, Ord((State and TabletModeFlags) = 0));
  { SW_DOCK has no switch here. }
end;

procedure NoteVirtualButton(Context: Pointer; Value: LongWord);
var
  Buttons: PVirtualButtons;
  Pressed: LongInt;
  Map: PSparseKey;
  Entry, Release: PSparseKey;
  Keys: ^TPlatformKeys;
  AutoRelease: Boolean;
begin
  Buttons := PVirtualButtons(Context);
  Pressed := Ord((Value and 1) = 0);
  AcquireMutex(Buttons^.Lock);
  Map := @ButtonMap[0];
  Keys := @Buttons^.Buttons;
  Entry := FindSparseKey(Map, Value);
  if Entry <> nil then
  begin
    if not Buttons^.HasButtons then
    begin
      DebugBeginMessage;
      DebugWriteTag('intel-vbtn');
      DebugWrite('Warning: received 0x');
      DebugWriteHex(Value, 2);
      DebugWriteLine(' button event on a device without buttons');
      DebugEndMessage;
      ReleaseMutex(Buttons^.Lock);
      Exit;
    end;
  end
  else
  begin
    Map := @SwitchMap[0];
    Keys := @Buttons^.Switches;
    Entry := FindSparseKey(Map, Value);
    if Entry = nil then
    begin
      ReleaseMutex(Buttons^.Lock);
      Exit;
    end;
    if not Buttons^.HasSwitches then
    begin
      if Buttons^.DualAccelerometer then
      begin
        ReleaseMutex(Buttons^.Lock);
        Exit;
      end;
      DebugWriteLine('[intel-vbtn] Registering Intel Virtual Switches input-dev after receiving a switch event');
      Buttons^.HasSwitches := True;
    end;
  end;
  Release := FindSparseKey(Map, Value or 1);
  AutoRelease := (Pressed <> 0) and ((Release = nil) or (Release^.Kind = SparseKeyIgnore));
  ReportSparseKeyEvent(Keys^, Map, Value, Pressed, AutoRelease);
  ReleaseMutex(Buttons^.Lock);
end;

function ProbeVirtualButtons(Device: PPlatformDevice): Boolean;
var
  Buttons: PVirtualButtons;
  Value: TAmlValue;
  DualAccelerometer, HasButtons, HasSwitches: Boolean;
begin
  Result := False;
  if Device^.Node = nil then
    Exit;
  DualAccelerometer := DetectDualAccelerometer;
  HasButtons := HasMethod(Device, 'VBDL');
  HasSwitches := not DualAccelerometer and SwitchesAllowed and HasMethod(Device, 'VGBS');
  if not HasButtons and not HasSwitches then
  begin
    DebugWriteLine('[intel-vbtn] failed to read Intel Virtual Button driver');
    Exit;
  end;
  Buttons := AllocateZeroedKernelMemory(SizeOf(TVirtualButtons));
  if Buttons = nil then
    Exit;
  Buttons^.Device := Device;
  InitializeMutex(Buttons^.Lock);
  Buttons^.DualAccelerometer := DualAccelerometer;
  Buttons^.HasButtons := HasButtons;
  Buttons^.HasSwitches := HasSwitches;
  InitializePlatformKeys(Buttons^.Buttons, 'Intel Virtual Buttons');
  InitializePlatformKeys(Buttons^.Switches, 'Intel Virtual Switches');
  if not InstallAcpiDeviceNotify(Device^.Node, @NoteVirtualButton, Buttons) then
  begin
    FreeKernelMemory(Buttons);
    Exit;
  end;
  if HasButtons then
  begin
    LockAmlInterpreter;
    if EvaluatePath(PAmlNode(Device^.Node), 'VBDL', nil, 0, Value) then
      ReleaseValue(Value)
    else
      DebugWriteLine('[intel-vbtn] Error VBDL failed');
    UnlockAmlInterpreter;
  end;
  { After the buttons: VBDL may change it. }
  if HasSwitches then
    DetectTabletMode(Buttons);
  if Device^.DeviceNode <> nil then
  begin
    PDeviceNode(Device^.DeviceNode)^.DriverContext := Buttons;
    SetNodeIntegerProperty(PDeviceNode(Device^.DeviceNode), 'vbtn.buttons', Ord(HasButtons));
    SetNodeIntegerProperty(PDeviceNode(Device^.DeviceNode), 'vbtn.switches', Ord(HasSwitches));
  end;
  DebugBeginMessage;
  DebugWriteTag('intel-vbtn');
  DebugWrite('Intel Virtual Buttons');
  if HasButtons then
    DebugWrite(', buttons (VBDL)');
  if HasSwitches then
    DebugWrite(', switches (VGBS)');
  DebugWriteLine('');
  DebugEndMessage;
  Result := True;
end;

function StopVirtualButtons(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  RemoveAcpiDeviceNotify(Device^.Node);
  Result := True;
end;

procedure RemoveVirtualButtons(Device: PPlatformDevice; Node: PDeviceNode);
begin
  if (Node <> nil) and (Node^.DriverContext <> nil) then
  begin
    FreeKernelMemory(Node^.DriverContext);
    Node^.DriverContext := nil;
  end;
end;

const
  VirtualButtonIds: array[0..1] of PChar = ('INT33D6', nil);
  VirtualButtonsDriver: TPlatformDriver = (Name: 'intel-vbtn'; Ids: @VirtualButtonIds[0];
    Probe: @ProbeVirtualButtons);

procedure RegisterIntelVirtualButtonsDriver;
begin
  PrepareAcpiDeviceNotify;
  RegisterAcpiPlatformDriver(VirtualButtonsDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(VirtualButtonsDriver, @StopVirtualButtons, @RemoveVirtualButtons, nil, nil);
end;

end.
