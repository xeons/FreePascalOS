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
  MSI WMI hotkeys (Linux 7.3.7's msi-wmi.c): on a machine with the MSI
  or the MSI Wind event GUID (the first found, in that order) the
  events become keys by msi_wmi_keymap (Drivers.MsiWmiKeys), as
  "MSI WMI hotkeys"; the MSI GUID's events within 50 ms of the last
  one taken dropped (quirk_last_pressed). The BIOS block's backlight
  (instances 1 and 0, six levels) is Linux's only when the ACPI video
  backlight type is vendor (acpi_backlight=vendor or a quirk), which
  it never is here, as in acer-wmi: so, as in Linux then, the
  brightness keys are left to ACPI video and not reported. With
  neither, the driver declines ("This machine doesn't have neither
  MSI-hotkeys nor backlight through WMI").

  Linux loads it by its WMI aliases; here it binds the first of the
  three GUIDs' blocks and sets itself up from there once.
}
unit Drivers.MsiWmi;

{$mode objfpc}

interface

procedure RegisterMsiWmiDriver;

implementation

uses
  Kernel.Clock,
  Io.SparseKeymaps,
  Io.PlatformKeys,
  Drivers.WmiBlocks,
  Drivers.MsiWmiKeys,
  Debug.Output;

var
  Bound: PWmiBlock;
  EventGuid: PChar;
  QuirkLastPressed: Boolean;
  LastPressed: QWord;
  Keys: TPlatformKeys;

procedure NoteMsiEvent(Block: PWmiBlock; constref Data: TWmiData; Context: Pointer);
var
  Kind: TMsiWmiEventKind;
  Code: LongWord;
  Key: PSparseKey;
begin
  case Data.Kind of
    WmiDataNone: Exit;
    WmiDataInteger: Kind := MsiWmiEventInteger;
    WmiDataBuffer: Kind := MsiWmiEventBuffer;
  else
    Kind := MsiWmiEventOther;
  end;
  if not MsiWmiEventCode(Kind, Data.Integer, Data.Length, Data.Bytes[0], Code) then
  begin
    if Kind = MsiWmiEventOther then
      DebugWriteLine('[msi-wmi] Unknown event received');
    Exit;
  end;
  Key := FindSparseKey(@MsiWmiKeymap[0], Code);
  if Key = nil then
  begin
    DebugBeginMessage;
    DebugWrite('[msi-wmi] Unknown key pressed - 0x');
    DebugWriteHex(Code, 1);
    DebugWriteLine('');
    DebugEndMessage;
    Exit;
  end;
  if QuirkLastPressed and not MsiWmiTakePress(LastPressed, ClockNanoseconds div 1000) then
    Exit;
  if not MsiWmiReportsKey(Key, Code, False) then
    Exit;
  ReportSparseKeyEvent(Keys, @MsiWmiKeymap[0], Code, 1, True);
end;

function ProbeMsiWmi(Block: PWmiBlock; out Context: Pointer): Boolean;
begin
  Context := nil;
  Result := False;
  if Bound <> nil then
    Exit;
  { msi_wmi_init: the first event GUID there. }
  EventGuid := nil;
  if WmiHasGuid(MsiWmiMsiEventGuid) then
  begin
    EventGuid := MsiWmiMsiEventGuid;
    QuirkLastPressed := True;
  end
  else if WmiHasGuid(MsiWmiWindEventGuid) then
  begin
    EventGuid := MsiWmiWindEventGuid;
    QuirkLastPressed := False;
  end;
  if EventGuid = nil then
  begin
    { The BIOS GUID alone: its backlight is not used (not vendor). }
    DebugWriteLine('[msi-wmi] This machine doesn''t have neither MSI-hotkeys nor backlight through WMI');
    Exit;
  end;
  InitializePlatformKeys(Keys, 'MSI WMI hotkeys');
  LastPressed := 0;
  if not WmiInstallNotifyHandler(EventGuid, @NoteMsiEvent, nil) then
  begin
    DebugWriteLine('[msi-wmi] Unable to setup WMI notify handler');
    Exit;
  end;
  Bound := Block;
  DebugBeginMessage;
  DebugWrite('[msi-wmi] MSI WMI hotkeys on ');
  DebugWrite(EventGuid);
  DebugWriteLine('');
  DebugEndMessage;
  Result := True;
end;

procedure RemoveMsiWmi(Block: PWmiBlock; Context: Pointer);
begin
  if Block <> Bound then
    Exit;
  WmiRemoveNotifyHandler(EventGuid);
  ForgetPlatformKeys(Keys);
  Bound := nil;
  EventGuid := nil;
end;

const
  MsiWmiGuids: array[0..3] of PChar = (MsiWmiBiosGuid, MsiWmiMsiEventGuid, MsiWmiWindEventGuid, nil);
  MsiWmiDriver: TWmiDriver = (Name: 'msi-wmi'; Guids: @MsiWmiGuids[0]; Probe: @ProbeMsiWmi;
    Remove: @RemoveMsiWmi; Notify: nil; NoSingleton: False);

procedure RegisterMsiWmiDriver;
begin
  RegisterWmiDriver(MsiWmiDriver);
end;

end.
