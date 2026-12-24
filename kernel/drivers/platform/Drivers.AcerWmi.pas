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
  acer-wmi: Acer's WMI hotkeys and radios, as Linux 7.3.7's acer-wmi.c
  does them on its WMID interfaces, for a model with no DMI quirk
  (quirk_unknown). The interface: WMID_GUID1 (6AF4F258-...) without
  AMW0_GUID1 is WMID, WMID_GUID3 (61EF69EA-...) makes it WMID v2.
  Capabilities: SMBIOS's OEM type AAh (the communication button's
  bitmap: WLAN bit 0, 3G bit 6, Bluetooth bit 11, the RF button bit 14
  taken out; its key number), else WMID_GUID2's block (95764E09-...: 07h
  WLAN, 40h 3G, 10h Bluetooth); without either the driver does not
  load. With WMID_GUID3: the RF button on (app status 10h), then Launch
  Manager mode (app status 01h), function 1 of WMID_GUID3 method 1. The
  radios acer-wireless, acer-bluetooth and acer-threeg (WMID: methods 1,
  2, 10 to get and 4, 5, 11 to set on WMID_GUID1; v2: Get and Set Device
  Status, methods 2 and 1 of WMID_GUID3, by the device bits), and the
  hotkey events of ACERWMID_EVENT_GUID (676AA15E-...): an 8-byte buffer,
  function 1 (a key: acer_wmi_keymap; the WLAN and Bluetooth keys
  report the radios' states; the touchpad toggle reports on or off by
  bit 1), 4 (backlight) and 8 (AC) ignored. Without the event GUID the
  radios are read every second (acer_rfkill_update).
  Left out, with reasons: the AMW0 and AMW0 v2 interfaces (machines from
  before WMID: not on these laptops), the mail LED, the vendor
  backlight (ACPI video drives the panel), the accelerometer and
  keyboard dock (no such parts), the Predator/Nitro gaming features
  (turbo, fans, LEDs, platform profile, hwmon), EC raw mode (a module
  option, off by default), and the blacklist and AMW0 whitelist (they
  only matter with AMW0_GUID1).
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
  Kernel.Scheduler,
  Memory.KernelHeap,
  Processes.Thread,
  Firmware.SmbiosStrings,
  Firmware.ReportTables,
  Io.DeviceNodes,
  Io.RadioSwitches,
  Io.SparseKeymaps,
  Io.PlatformKeys,
  Drivers.WmiBlocks,
  Drivers.AcerWmiKeys,
  Debug.Output;

const
  Amw0Guid1 = '67C3371D-95A3-4C37-BB61-DD47B491DAAB';
  WmidGuid1 = '6AF4F258-B401-42FD-BE91-3D4AC2D7C0D3';
  WmidGuid2 = '95764E09-FB56-4E83-B31A-37761F60994A';
  WmidGuid3 = '61EF69EA-865C-4BC3-A502-A0DEBA0CB531';
  EventGuid = '676AA15E-6A47-4D9F-A2CC-1E6D18D14026';

  CapabilityWireless = $02;
  CapabilityBluetooth = $04;
  CapabilityThreeG = $10;
  CapabilitySetFunctionMode = $20;

  DeviceWireless = $0001;
  DeviceTouchpad = $0002;
  DeviceThreeG = $0040;
  DeviceBluetooth = $0800;
  DeviceRfButton = $4000;

  HotkeyEvent = 1;
  BacklightEvent = 4;
  AcEvent = 8;

  RadioCount = 3;
  RadioCapabilities: array[0..RadioCount - 1] of LongWord = (CapabilityWireless, CapabilityBluetooth,
    CapabilityThreeG);
  RadioNames: array[0..RadioCount - 1] of PChar = ('acer-wireless', 'acer-bluetooth', 'acer-threeg');
  RadioTypes: array[0..RadioCount - 1] of LongWord = (RadioTypeWlan, RadioTypeBluetooth, RadioTypeWwan);
  GetMethods: array[0..RadioCount - 1] of LongWord = (1, 2, 10);
  SetMethods: array[0..RadioCount - 1] of LongWord = (4, 5, 11);
  RadioDevices: array[0..RadioCount - 1] of Word = (DeviceWireless, DeviceBluetooth, DeviceThreeG);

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
    Wmid: PWmiBlock;
    Wmid3: PWmiBlock;
    Version2: Boolean;
    Capability: LongWord;
    FunctionBitmap: Word;
    KeyNumber: Byte;
    Radios: array[0..RadioCount - 1] of TAcerRadio;
    RadiosReady: Boolean;
    Events: Boolean;
    Keys: TPlatformKeys;
    Stopping: Boolean;
    PollWake: TEvent;
    PollEnded: TEvent;
    Polling: Boolean;
  end;

var
  Instance: PAcerWmi;
  CallLock: TMutex;
  CallLockReady: Boolean;

procedure SayAcer(Text: PChar; Value: LongWord; HasValue: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('acer-wmi');
  DebugWrite(Text);
  if HasValue then
  begin
    DebugWrite('0x');
    DebugWriteHex(Value, 1);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Calls ---------------------------------------------------------------------- }

function Call(Block: PWmiBlock; MethodId: LongWord; Input: PByte; Length: LongWord; out Output: TWmiData): Boolean;
begin
  AcquireMutex(CallLock);
  Result := WmiEvaluateMethod(Block, 0, MethodId, Input, Length, Output);
  ReleaseMutex(CallLock);
end;

{ WMI_execute_u32: a buffer of 4 or 8 bytes or an integer; anything else 0. }
function ExecuteValue(Acer: PAcerWmi; MethodId, Input: LongWord; out Value: LongWord): Boolean;
var
  Output: TWmiData;
  Bytes: array[0..3] of Byte;
begin
  Value := 0;
  Bytes[0] := Byte(Input);
  Bytes[1] := Byte(Input shr 8);
  Bytes[2] := Byte(Input shr 16);
  Bytes[3] := Byte(Input shr 24);
  Result := Call(Acer^.Wmid, MethodId, @Bytes[0], 4, Output);
  if not Result then
    Exit;
  if (Output.Kind = WmiDataBuffer) and ((Output.Length = 4) or (Output.Length = 8)) then
    Value := LongWord(Output.Bytes[0]) or (LongWord(Output.Bytes[1]) shl 8) or
      (LongWord(Output.Bytes[2]) shl 16) or (LongWord(Output.Bytes[3]) shl 24)
  else if Output.Kind = WmiDataInteger then
    Value := LongWord(Output.Integer);
end;

{ Get Device Status (method 2 of WMID_GUID3): the 8-byte answer's
  devices; False on a failed call, a wrong answer or an error code. }
function GetDeviceStatus(Acer: PAcerWmi; Devices: Word; out Status: Word): Boolean;
var
  Input: array[0..3] of Byte;
  Output: TWmiData;
begin
  Status := 0;
  Input[0] := 1;
  Input[1] := Acer^.KeyNumber;
  Input[2] := Byte(Devices);
  Input[3] := Byte(Devices shr 8);
  Result := Call(Acer^.Wmid3, 2, @Input[0], SizeOf(Input), Output) and (Output.Kind = WmiDataBuffer);
  if not Result then
    Exit;
  if Output.Length <> 8 then
  begin
    SayAcer('Unknown buffer length ', Output.Length, True);
    Exit(False);
  end;
  if (Output.Bytes[0] <> 0) or (Output.Bytes[1] <> 0) then
  begin
    SayAcer('Get Device Status failed: ', LongWord(Output.Bytes[0]) shl 8 or Output.Bytes[1], True);
    Exit(False);
  end;
  Status := Word(Output.Bytes[2]) or (Word(Output.Bytes[3]) shl 8);
end;

{ wmid3_set_device_status: the current devices, Device set or cleared. }
function SetDeviceStatus(Acer: PAcerWmi; Device: Word; On: Boolean): Boolean;
var
  Current: Word;
  Input: array[0..4] of Byte;
  Output: TWmiData;
begin
  Result := GetDeviceStatus(Acer, Acer^.FunctionBitmap, Current);
  if not Result then
    Exit;
  if On then
    Current := Current or Device
  else
    Current := Current and not Device;
  Input[0] := 2;
  Input[1] := Acer^.KeyNumber;
  Input[2] := Byte(Current);
  Input[3] := Byte(Current shr 8);
  Input[4] := 0;
  Result := Call(Acer^.Wmid3, 1, @Input[0], SizeOf(Input), Output) and (Output.Kind = WmiDataBuffer) and
    (Output.Length = 4);
  if Result and ((Output.Bytes[0] <> 0) or (Output.Bytes[1] <> 0)) then
    SayAcer('Set Device Status failed: ', LongWord(Output.Bytes[0]) shl 8 or Output.Bytes[1], True);
end;

function GetRadio(Acer: PAcerWmi; Index: Integer; out On: Boolean): Boolean;
var
  Value: LongWord;
  Status: Word;
begin
  On := False;
  if Acer^.Version2 then
  begin
    Result := GetDeviceStatus(Acer, RadioDevices[Index], Status);
    On := (Status and RadioDevices[Index]) <> 0;
  end
  else
  begin
    Result := ExecuteValue(Acer, GetMethods[Index], 0, Value);
    On := Byte(Value) <> 0;
  end;
end;

function SetRadio(Context: Pointer; Blocked: Boolean): LongInt;
var
  Radio: PAcerRadio;
  Value: LongWord;
  Done: Boolean;
begin
  Radio := PAcerRadio(Context);
  Result := 0;
  if not Radio^.Acer^.RadiosReady then
    Exit;
  if Radio^.Acer^.Version2 then
    Done := SetDeviceStatus(Radio^.Acer, RadioDevices[Radio^.Index], not Blocked)
  else
    Done := ExecuteValue(Radio^.Acer, SetMethods[Radio^.Index], Ord(not Blocked), Value);
  if not Done then
    Result := -19;
end;

{ --- Finding what it has ------------------------------------------------------------- }

{ type_aa_dmi_decode: SMBIOS's OEM type AAh. }
function ReadTypeAa(Acer: PAcerWmi): Boolean;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Low, High, Key: Byte;
begin
  Result := False;
  Table := ReportedSmbiosTable(Header);
  if (Table = nil) or not FindSmbiosByte(Table, Header.TableLength, $AA, 4, Low) or
     not FindSmbiosByte(Table, Header.TableLength, $AA, 5, High) then
    Exit;
  Result := True;
  Acer^.FunctionBitmap := Word(Low) or (Word(High) shl 8);
  SayAcer('Function bitmap for Communication Button: ', Acer^.FunctionBitmap, True);
  if (Acer^.FunctionBitmap and DeviceWireless) <> 0 then
    Acer^.Capability := Acer^.Capability or CapabilityWireless;
  if (Acer^.FunctionBitmap and DeviceThreeG) <> 0 then
    Acer^.Capability := Acer^.Capability or CapabilityThreeG;
  if (Acer^.FunctionBitmap and DeviceBluetooth) <> 0 then
    Acer^.Capability := Acer^.Capability or CapabilityBluetooth;
  Acer^.FunctionBitmap := Acer^.FunctionBitmap and not DeviceRfButton;
  if FindSmbiosByte(Table, Header.TableLength, $AA, 14, Key) then
    Acer^.KeyNumber := Key;
end;

{ WMID_set_capabilities. }
function ReadDeviceBlock(Acer: PAcerWmi): Boolean;
var
  Block: PWmiBlock;
  Data: TWmiData;
  Devices: LongWord;
begin
  Result := False;
  Block := WmiFindBlock(WmidGuid2);
  if (Block = nil) or not WmiQueryBlock(Block, 0, Data) then
    Exit;
  if (Data.Kind = WmiDataBuffer) and ((Data.Length = 4) or (Data.Length = 8)) then
    Devices := LongWord(Data.Bytes[0]) or (LongWord(Data.Bytes[1]) shl 8) or (LongWord(Data.Bytes[2]) shl 16) or
      (LongWord(Data.Bytes[3]) shl 24)
  else if Data.Kind = WmiDataInteger then
    Devices := LongWord(Data.Integer)
  else
    Exit;
  SayAcer('Function bitmap for Communication Device: ', Devices, True);
  if (Devices and $07) <> 0 then
    Acer^.Capability := Acer^.Capability or CapabilityWireless;
  if (Devices and $40) <> 0 then
    Acer^.Capability := Acer^.Capability or CapabilityThreeG;
  if (Devices and $10) <> 0 then
    Acer^.Capability := Acer^.Capability or CapabilityBluetooth;
  Result := True;
end;

{ wmid3_set_function_mode with function 1, all devices FFFFh: False
  when the call fails or answers other than a 4-byte buffer; an error
  in the answer is only reported. }
function SetFunctionMode(Acer: PAcerWmi; Status, Mask: Byte; What: PChar): Boolean;
var
  Input: array[0..7] of Byte;
  Output: TWmiData;
begin
  ZeroMemory(@Input[0], SizeOf(Input));
  Input[0] := 1;
  Input[1] := $FF;
  Input[2] := $FF;
  Input[3] := $FF;
  Input[4] := $FF;
  Input[5] := Status;
  Input[6] := Mask;
  Result := Call(Acer^.Wmid3, 1, @Input[0], SizeOf(Input), Output) and (Output.Kind = WmiDataBuffer);
  if Result and (Output.Length <> 4) then
  begin
    SayAcer('Unknown buffer length ', Output.Length, True);
    Result := False;
  end;
  if Result and ((Output.Bytes[0] <> 0) or (Output.Bytes[1] <> 0)) then
  begin
    DebugBeginMessage;
    DebugWrite('[acer-wmi] Enabling ');
    DebugWrite(What);
    DebugWrite(' failed: 0x');
    DebugWriteHex(Output.Bytes[0], 1);
    DebugWrite(' - 0x');
    DebugWriteHex(Output.Bytes[1], 1);
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

{ --- Radios and events ---------------------------------------------------------------- }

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
  Index: Integer;
  On: Boolean;
begin
  for Index := 0 to 1 do
    if (Acer^.Radios[Index].Switch <> nil) and GetRadio(Acer, Index, On) then
      NoteRadioSwitchSoft(Acer^.Radios[Index].Switch, not On);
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
  On, Blocked: Boolean;
begin
  for Index := 0 to RadioCount - 1 do
  begin
    if (Acer^.Capability and RadioCapabilities[Index]) = 0 then
      Continue;
    Acer^.Radios[Index].Acer := Acer;
    Acer^.Radios[Index].Index := Index;
    Blocked := False;
    if GetRadio(Acer, Index, On) then
      Blocked := not On;
    Acer^.Radios[Index].Switch := RegisterRadioSwitch(Acer^.Node, RadioNames[Index], RadioTypes[Index], False,
      @SetRadio, @Acer^.Radios[Index], Blocked);
  end;
  Acer^.RadiosReady := True;
end;

procedure NoteAcerEvent(Block: PWmiBlock; constref Data: TWmiData; Context: Pointer);
var
  Acer: PAcerWmi;
  Key: PSparseKey;
  Code: LongWord;
  States: Word;
begin
  Acer := PAcerWmi(Context);
  if Data.Kind <> WmiDataBuffer then
  begin
    SayAcer('Unknown response received ', Ord(Data.Kind), True);
    Exit;
  end;
  if Data.Length <> 8 then
  begin
    SayAcer('Unknown buffer length ', Data.Length, True);
    Exit;
  end;
  case Data.Bytes[0] of
    HotkeyEvent:
      begin
        States := Word(Data.Bytes[2]) or (Word(Data.Bytes[3]) shl 8);
        Key := FindSparseKey(@AcerWmiKeymap[0], Data.Bytes[1]);
        if Key = nil then
        begin
          SayAcer('Unknown key number - ', Data.Bytes[1], True);
          Exit;
        end;
        Code := Data.Bytes[1];
        case Key^.LinuxCode of
          LinuxKeyWlan, LinuxKeyBluetooth: NoteRadioStates(Acer, States);
          LinuxKeyTouchpadToggle:
            if (States and DeviceTouchpad) <> 0 then
              Code := LinuxKeyTouchpadOn
            else
              Code := LinuxKeyTouchpadOff;
        end;
        ReportSparseKeyEvent(Acer^.Keys, @AcerWmiKeymap[0], Code, 1, True);
      end;
    BacklightEvent, AcEvent: ;
  else
    SayAcer('Unknown function number - ', Data.Bytes[0], True);
  end;
end;

{ --- The driver ------------------------------------------------------------------------ }

function ProbeAcer(Block: PWmiBlock; out Context: Pointer): Boolean;
var
  Acer: PAcerWmi;
begin
  Context := nil;
  Result := False;
  if Instance <> nil then
    Exit;
  if WmiHasGuid(Amw0Guid1) then
  begin
    DebugWriteLine('[acer-wmi] AMW0 interface: not supported here');
    Exit;
  end;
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
  Acer^.Wmid := WmiFindBlock(WmidGuid1);
  Acer^.Wmid3 := WmiFindBlock(WmidGuid3);
  Acer^.Version2 := Acer^.Wmid3 <> nil;
  if (Acer^.Wmid = nil) and not Acer^.Version2 then
  begin
    FreeKernelMemory(Acer);
    Exit;
  end;
  if not ReadTypeAa(Acer) and not ReadDeviceBlock(Acer) then
  begin
    if WmiHasGuid(WmidGuid2) then
      DebugWriteLine('[acer-wmi] Unable to detect available WMID devices')
    else
      DebugWriteLine('[acer-wmi] No WMID device detection method found');
    FreeKernelMemory(Acer);
    Exit;
  end;
  if Acer^.Version2 then
  begin
    Acer^.Capability := Acer^.Capability or CapabilitySetFunctionMode;
    if not SetFunctionMode(Acer, $10, $10, 'RF Button') then
      DebugWriteLine('[acer-wmi] Cannot enable RF Button Driver');
    if not SetFunctionMode(Acer, $01, $01, 'Launch Manager') then
    begin
      DebugWriteLine('[acer-wmi] Cannot enable Launch Manager mode');
      FreeKernelMemory(Acer);
      Exit;
    end;
  end;
  InitializePlatformKeys(Acer^.Keys, 'Acer WMI hotkeys');
  InitializeRadios(Acer);
  Acer^.Events := WmiInstallNotifyHandler(EventGuid, @NoteAcerEvent, Acer);
  if not Acer^.Events and (Acer^.Capability and (CapabilityWireless or CapabilityBluetooth or CapabilityThreeG) <> 0)
    then
  begin
    InitializeEvent(Acer^.PollWake, EventKindSynchronization, False);
    InitializeEvent(Acer^.PollEnded, EventKindNotification, False);
    Acer^.Polling := CreateSystemThread(@RunRadioPoll, Acer, 18, 'acer-rfkill', False, 128 * 1024) <> nil;
  end;
  if Acer^.Node <> nil then
  begin
    SetNodeIntegerProperty(Acer^.Node, 'acer.capability', Acer^.Capability);
    SetNodeIntegerProperty(Acer^.Node, 'acer.wmid-v2', Ord(Acer^.Version2));
  end;
  SayAcer('capabilities ', Acer^.Capability, True);
  Instance := Acer;
  Context := Acer;
  Result := True;
end;

procedure RemoveAcer(Block: PWmiBlock; Context: Pointer);
var
  Acer: PAcerWmi;
  Index: Integer;
begin
  Acer := PAcerWmi(Context);
  if Acer = nil then
    Exit;
  Acer^.Stopping := True;
  if Acer^.Polling then
  begin
    SignalEvent(Acer^.PollWake);
    WaitForEvent(Acer^.PollEnded);
  end;
  if Acer^.Events then
    WmiRemoveNotifyHandler(EventGuid);
  for Index := 0 to RadioCount - 1 do
    if Acer^.Radios[Index].Switch <> nil then
      UnregisterRadioSwitch(Acer^.Radios[Index].Switch);
  if Instance = Acer then
    Instance := nil;
  FreeKernelMemory(Acer);
end;

const
  AcerGuids: array[0..2] of PChar = (WmidGuid1, WmidGuid3, nil);
  AcerDriver: TWmiDriver = (Name: 'acer-wmi'; Guids: @AcerGuids[0]; Probe: @ProbeAcer; Remove: @RemoveAcer;
    Notify: nil; NoSingleton: False);

procedure RegisterAcerWmiDriver;
begin
  RegisterWmiDriver(AcerDriver);
end;

end.
