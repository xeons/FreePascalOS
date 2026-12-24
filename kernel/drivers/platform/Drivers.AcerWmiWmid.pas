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
  acer-wmi's WMID interfaces, as Linux 7.3.7's acer-wmi.c has them:
  WMI_execute_u32 (a method of WMID_GUID1 with a 32-bit input: a 4- or
  8-byte buffer or an integer back), WMID_get_u32 and WMID_set_u32
  (methods 1, 2, 3, 10 to get and 4, 5, 6, 11 to set WLAN, Bluetooth,
  brightness and 3G; the mail LED of quirk 1 through the controller's
  9Fh bit 0, set by i8042 command 1059h with 92h on, 93h off), the v2
  Get and Set Device Status (methods 2 and 1 of WMID_GUID3:
  wmid3_get_device_status, wmid3_set_device_status), type_aa_dmi_decode,
  WMID_set_capabilities (wmi_query_block of WMID_GUID2: 07h WLAN, 40h
  3G, 10h Bluetooth; without 20h the brightness has 9 steps),
  wmid3_set_function_mode, and acer_kbd_dock_get_initial_state.
  Passive level.
}
unit Drivers.AcerWmiWmid;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.AcerWmiQuirks;

const
  AcerWmidGuid1 = '6AF4F258-B401-42FD-BE91-3D4AC2D7C0D3';
  AcerWmidGuid2 = '95764E09-FB56-4E83-B31A-37761F60994A';
  AcerWmidGuid3 = '61EF69EA-865C-4BC3-A502-A0DEBA0CB531';

  { The Get Device Status bits (ACER_WMID3_GDS_*). }
  AcerDeviceWireless = $0001;
  AcerDeviceTouchpad = $0002;
  AcerDeviceThreeG = $0040;
  AcerDeviceBluetooth = $0800;
  AcerDeviceRfButton = $4000;

function GetWmidValue(Acer: PAcerInterface; Capability: LongWord; out Value: LongWord): Boolean;
function SetWmidValue(Acer: PAcerInterface; Capability, Value: LongWord): Boolean;
{ wmid_v2_get_u32 and wmid_v2_set_u32: WLAN, Bluetooth and 3G only. }
function GetWmidVersion2Value(Acer: PAcerInterface; Capability: LongWord; out Value: LongWord): Boolean;
function SetWmidVersion2Value(Acer: PAcerInterface; Capability, Value: LongWord): Boolean;
{ type_aa_dmi_decode: False without a type AAh structure. }
function ReadTypeAa(Acer: PAcerInterface): Boolean;
function SetWmidCapabilities(Acer: PAcerInterface): Boolean;
{ wmid3_set_function_mode with commun_devices and devices FFFFh: the
  call's success (a 4-byte answer); an error code in the answer is
  reported as "Enabling <What> failed". }
function SetFunctionMode(Status, Mask: Byte; What: PChar): Boolean;
{ acer_kbd_dock_get_initial_state: True with the switch's state. }
function ReadKeyboardDockState(out TabletMode: Boolean): Boolean;
{ acer_kbd_dock_state_to_sw_tablet_mode (warns on an unknown state). }
function KeyboardDockIsTablet(State: Byte): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Firmware.SmbiosStrings,
  Firmware.ReportTables,
  Io.AcpiNamespace,
  Io.AcpiEmbeddedController,
  Drivers.Ps2Controller,
  Drivers.WmiBlocks,
  Debug.Output;

const
  GetMethods: array[0..3] of LongWord = (1, 2, 3, 10);
  SetMethods: array[0..3] of LongWord = (4, 5, 6, 11);
  { i8042_command(&param, 0x1059): command 59h, one byte out. }
  MailLedCommand = $59;

var
  MailLedParameter: Byte;

{ "Unknown buffer length %d", in decimal as Linux prints it. }
procedure WarnLength(Length: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('acer-wmi');
  DebugWrite('Unknown buffer length ');
  DebugWriteDecimal(Length);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure Warn(Text: PChar; First, Second: LongWord; Count: Integer);
begin
  DebugBeginMessage;
  DebugWriteTag('acer-wmi');
  DebugWrite(Text);
  if Count >= 1 then
  begin
    DebugWrite('0x');
    DebugWriteHex(First, 1);
  end;
  if Count >= 2 then
  begin
    DebugWrite(' - 0x');
    DebugWriteHex(Second, 1);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

function TakeValue(Bytes: PByte): LongWord;
begin
  Result := LongWord(Bytes[0]) or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or
    (LongWord(Bytes[3]) shl 24);
end;

{ WMI_execute_u32. }
function ExecuteValue(MethodId, Input: LongWord; out Value: LongWord): Boolean;
var
  Output: TWmiData;
  Bytes: array[0..3] of Byte;
begin
  Value := 0;
  Bytes[0] := Byte(Input);
  Bytes[1] := Byte(Input shr 8);
  Bytes[2] := Byte(Input shr 16);
  Bytes[3] := Byte(Input shr 24);
  Result := WmiEvaluateMethodByGuid(AcerWmidGuid1, 0, MethodId, @Bytes[0], 4, Output);
  if not Result then
    Exit;
  if (Output.Kind = WmiDataBuffer) and ((Output.Length = 4) or (Output.Length = 8)) then
    Value := TakeValue(@Output.Bytes[0])
  else if Output.Kind = WmiDataInteger then
    Value := LongWord(Output.Integer);
end;

function MethodIndex(Capability: LongWord): Integer;
begin
  case Capability of
    AcerCapWireless: Result := 0;
    AcerCapBluetooth: Result := 1;
    AcerCapBrightness: Result := 2;
    AcerCapThreeG: Result := 3;
  else
    Result := -1;
  end;
end;

function GetWmidValue(Acer: PAcerInterface; Capability: LongWord; out Value: LongWord): Boolean;
var
  Index: Integer;
  Wide: QWord;
  Raw: LongWord;
begin
  Value := 0;
  if (Capability = AcerCapMailLed) and (Acer^.Quirks.MailLed = 1) then
  begin
    LockAmlInterpreter;
    ReadEmbeddedControllerAddress($9F, 8, Wide);
    UnlockAmlInterpreter;
    Value := Wide and 1;
    Exit(True);
  end;
  Index := MethodIndex(Capability);
  if Index < 0 then
    Exit(False);
  Result := ExecuteValue(GetMethods[Index], 0, Raw);
  if Result then
    Value := Byte(Raw);
end;

procedure SendMailLedCommand;
begin
  Ps2SendCommand(MailLedCommand);
  Ps2WriteData(MailLedParameter);
end;

function SetWmidValue(Acer: PAcerInterface; Capability, Value: LongWord): Boolean;
var
  Index: Integer;
  Ignored: LongWord;
begin
  Result := False;
  case Capability of
    AcerCapBrightness:
      if Value > Acer^.MaxBrightness then
        Exit;
    AcerCapWireless, AcerCapBluetooth, AcerCapThreeG:
      if Value > 1 then
        Exit;
    AcerCapMailLed:
      begin
        if Value > 1 then
          Exit;
        if Acer^.Quirks.MailLed = 1 then
        begin
          if Value <> 0 then
            MailLedParameter := $92
          else
            MailLedParameter := $93;
          Ps2RunInTurnWithInterrupts(@SendMailLedCommand);
          Exit(True);
        end;
        { Linux goes on to method 0 here, which no machine answers. }
        Exit(ExecuteValue(0, Value, Ignored));
      end;
  else
    Exit;
  end;
  Index := MethodIndex(Capability);
  Result := ExecuteValue(SetMethods[Index], Value, Ignored);
end;

function DeviceOf(Capability: LongWord): Word;
begin
  case Capability of
    AcerCapWireless: Result := AcerDeviceWireless;
    AcerCapBluetooth: Result := AcerDeviceBluetooth;
    AcerCapThreeG: Result := AcerDeviceThreeG;
  else
    Result := 0;
  end;
end;

{ Method 2 of WMID_GUID3 with function 1: the 8-byte answer. }
function GetDeviceStatus(Acer: PAcerInterface; Devices: Word; out Error, EcValue: Byte; out Status: Word): Boolean;
var
  Input: array[0..3] of Byte;
  Output: TWmiData;
begin
  Error := 0;
  EcValue := 0;
  Status := 0;
  Input[0] := 1;
  Input[1] := Acer^.KeyNumber;
  Input[2] := Byte(Devices);
  Input[3] := Byte(Devices shr 8);
  Result := WmiEvaluateMethodByGuid(AcerWmidGuid3, 0, 2, @Input[0], SizeOf(Input), Output) and
    (Output.Kind = WmiDataBuffer);
  if not Result then
    Exit;
  if Output.Length <> 8 then
  begin
    WarnLength(Output.Length);
    Exit(False);
  end;
  Error := Output.Bytes[0];
  EcValue := Output.Bytes[1];
  Status := Word(Output.Bytes[2]) or (Word(Output.Bytes[3]) shl 8);
end;

function GetWmidVersion2Value(Acer: PAcerInterface; Capability: LongWord; out Value: LongWord): Boolean;
var
  Device, Status: Word;
  Error, EcValue: Byte;
begin
  Value := 0;
  Device := DeviceOf(Capability);
  if Device = 0 then
    Exit(False);
  Result := GetDeviceStatus(Acer, Device, Error, EcValue, Status);
  if not Result then
    Exit;
  if (Error <> 0) or (EcValue <> 0) then
  begin
    DebugBeginMessage;
    DebugWriteTag('acer-wmi');
    DebugWrite('Get 0x');
    DebugWriteHex(Device, 1);
    DebugWrite(' Device Status failed: 0x');
    DebugWriteHex(Error, 1);
    DebugWrite(' - 0x');
    DebugWriteHex(EcValue, 1);
    DebugWriteLine('');
    DebugEndMessage;
    { Linux answers success with the value untouched: nothing is
      known, so nothing is reported. }
    Exit(False);
  end;
  Value := Ord((Status and Device) <> 0);
end;

function SetWmidVersion2Value(Acer: PAcerInterface; Capability, Value: LongWord): Boolean;
var
  Device, Current: Word;
  Error, EcValue: Byte;
  Input: array[0..4] of Byte;
  Output: TWmiData;
begin
  Device := DeviceOf(Capability);
  if Device = 0 then
    Exit(False);
  Result := GetDeviceStatus(Acer, Acer^.FunctionBitmap, Error, EcValue, Current);
  if not Result then
    Exit;
  if (Error <> 0) or (EcValue <> 0) then
  begin
    Warn('Get Current Device Status failed: ', Error, EcValue, 2);
    Exit(True);
  end;
  if Value <> 0 then
    Current := Current or Device
  else
    Current := Current and not Device;
  Input[0] := 2;
  Input[1] := Acer^.KeyNumber;
  Input[2] := Byte(Current);
  Input[3] := Byte(Current shr 8);
  Input[4] := 0;
  Result := WmiEvaluateMethodByGuid(AcerWmidGuid3, 0, 1, @Input[0], SizeOf(Input), Output) and
    (Output.Kind = WmiDataBuffer);
  if not Result then
    Exit;
  if Output.Length <> 4 then
  begin
    WarnLength(Output.Length);
    Exit(False);
  end;
  if (Output.Bytes[0] <> 0) or (Output.Bytes[1] <> 0) then
    Warn('Set Device Status failed: ', Output.Bytes[0], Output.Bytes[1], 2);
end;

function ReadTypeAa(Acer: PAcerInterface): Boolean;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Low, High, Key: Byte;
begin
  Result := False;
  Table := ReportedSmbiosTable(Header);
  { struct hotkey_function_type_aa: commun_func_bitmap at 4, the key
    number at 14. }
  if (Table = nil) or not FindSmbiosByte(Table, Header.TableLength, $AA, 4, Low) or
     not FindSmbiosByte(Table, Header.TableLength, $AA, 5, High) then
    Exit;
  Result := True;
  Acer^.HasTypeAa := True;
  Acer^.FunctionBitmap := Word(Low) or (Word(High) shl 8);
  Warn('Function bitmap for Communication Button: ', Acer^.FunctionBitmap, 0, 1);
  if (Acer^.FunctionBitmap and AcerDeviceWireless) <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapWireless;
  if (Acer^.FunctionBitmap and AcerDeviceThreeG) <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapThreeG;
  if (Acer^.FunctionBitmap and AcerDeviceBluetooth) <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapBluetooth;
  Acer^.FunctionBitmap := Acer^.FunctionBitmap and not AcerDeviceRfButton;
  if FindSmbiosByte(Table, Header.TableLength, $AA, 14, Key) then
    Acer^.KeyNumber := Key;
end;

function SetWmidCapabilities(Acer: PAcerInterface): Boolean;
var
  Data: TWmiData;
  Devices: LongWord;
begin
  Result := WmiQueryBlockByGuid(AcerWmidGuid2, 0, Data);
  if not Result then
    Exit;
  if (Data.Kind = WmiDataBuffer) and ((Data.Length = 4) or (Data.Length = 8)) then
    Devices := TakeValue(@Data.Bytes[0])
  else if Data.Kind = WmiDataInteger then
    Devices := LongWord(Data.Integer)
  else
    Exit(False);
  Warn('Function bitmap for Communication Device: ', Devices, 0, 1);
  if (Devices and $07) <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapWireless;
  if (Devices and $40) <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapThreeG;
  if (Devices and $10) <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapBluetooth;
  if (Devices and $20) = 0 then
    Acer^.MaxBrightness := 9;
end;

function SetFunctionMode(Status, Mask: Byte; What: PChar): Boolean;
var
  Input: array[0..7] of Byte;
  Output: TWmiData;
begin
  ZeroMemory(@Input, SizeOf(Input));
  Input[0] := 1;
  Input[1] := $FF;
  Input[2] := $FF;
  Input[3] := $FF;
  Input[4] := $FF;
  Input[5] := Status;
  Input[6] := Mask;
  Result := WmiEvaluateMethodByGuid(AcerWmidGuid3, 0, 1, @Input[0], SizeOf(Input), Output) and
    (Output.Kind = WmiDataBuffer);
  if Result and (Output.Length <> 4) then
  begin
    WarnLength(Output.Length);
    Result := False;
  end;
  if Result and ((Output.Bytes[0] <> 0) or (Output.Bytes[1] <> 0)) then
  begin
    DebugBeginMessage;
    DebugWriteTag('acer-wmi');
    DebugWrite('Enabling ');
    DebugWrite(What);
    DebugWrite(' failed: 0x');
    DebugWriteHex(Output.Bytes[0], 1);
    DebugWrite(' - 0x');
    DebugWriteHex(Output.Bytes[1], 1);
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

function KeyboardDockIsTablet(State: Byte): Boolean;
begin
  case State of
    $01: Result := False;
    $04, $40: Result := True;
  else
    Warn('Unknown kbd_dock_state ', State, 0, 1);
    Result := False;
  end;
end;

function ReadKeyboardDockState(out TabletMode: Boolean): Boolean;
var
  Input: array[0..7] of Byte;
  Output: TWmiData;
begin
  TabletMode := False;
  ZeroMemory(@Input, SizeOf(Input));
  Input[0] := $05;
  Result := WmiEvaluateMethodByGuid(AcerWmidGuid3, 0, 2, @Input[0], SizeOf(Input), Output);
  if not Result then
  begin
    DebugWriteLine('[acer-wmi] Error getting keyboard-dock initial status');
    Exit;
  end;
  if (Output.Kind <> WmiDataBuffer) or (Output.Length <> 8) then
  begin
    DebugWriteLine('[acer-wmi] Unexpected output format getting keyboard-dock initial status');
    Exit(False);
  end;
  if (Output.Bytes[0] <> 0) or ((Output.Bytes[3] <> $05) and (Output.Bytes[3] <> $45)) then
  begin
    Warn('Unexpected output getting keyboard-dock initial status: ', Output.Bytes[0], Output.Bytes[3], 2);
    Exit(False);
  end;
  TabletMode := KeyboardDockIsTablet(Output.Bytes[4]);
end;

end.
