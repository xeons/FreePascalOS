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
  The brightness keys of ACPI video outputs, as Linux 7.3.7's
  acpi_video.c reports them (acpi_video_device_notify, the "Video Bus"
  input device): a Notify of an output is a key pressed and released at
  once,
    85h  KEY_BRIGHTNESS_CYCLE       86h  KEY_BRIGHTNESSUP
    87h  KEY_BRIGHTNESSDOWN         88h  KEY_BRIGHTNESS_ZERO
    89h  KEY_DISPLAY_OFF
  (report_key_events's default reports them all; hw_changes_brightness
  is off by default). Linux's brightness_switch_enabled step is the
  desktop's here: it changes the backlight on the brightness keys.
  acpi_video_handles_brightness_key_presses is true once an output with
  _BCL and _BCM was found or a brightness Notify came: vendor drivers
  (asus-nb-wmi) then leave their own brightness events out, so a key is
  not reported twice. Passive level; the Notify routines run on the
  AcpiNotify thread.
}
unit Io.AcpiVideoKeys;

{$mode objfpc}

interface

{ The outputs (PAmlNode each) with _BCL and _BCM: their Notify reports
  the keys. From the Platform thread at start. }
procedure StartAcpiVideoKeys(Outputs: PPointer; Count: Integer);
function AcpiVideoHandlesBrightnessKeys: Boolean;
{ The key acpi_video_device_notify reports for Value, 0 for none. }
function AcpiVideoKeyOf(Value: LongWord): Word;

implementation

uses
  Io.AcpiDeviceNotify,
  Io.SparseKeymaps,
  Io.PlatformKeys;

const
  NotifyCycleBrightness = $85;
  NotifyIncreaseBrightness = $86;
  NotifyDecreaseBrightness = $87;
  NotifyZeroBrightness = $88;
  NotifyDisplayOff = $89;

var
  Keys: TPlatformKeys;
  KeysReady: Boolean;
  MayReportBrightnessKeys: Boolean;

function AcpiVideoKeyOf(Value: LongWord): Word;
begin
  case Value of
    NotifyCycleBrightness: Result := LinuxKeyBrightnessCycle;
    NotifyIncreaseBrightness: Result := LinuxKeyBrightnessUp;
    NotifyDecreaseBrightness: Result := LinuxKeyBrightnessDown;
    NotifyZeroBrightness: Result := LinuxKeyBrightnessZero;
    NotifyDisplayOff: Result := LinuxKeyDisplayOff;
  else
    Result := 0;
  end;
end;

procedure NoteOutput(Context: Pointer; Value: LongWord);
var
  Key: Word;
begin
  Key := AcpiVideoKeyOf(Value);
  if Key = 0 then
    Exit;
  MayReportBrightnessKeys := True;
  ReportPlatformKey(Keys, Key, Value, 1, True);
end;

procedure StartAcpiVideoKeys(Outputs: PPointer; Count: Integer);
var
  Index: Integer;
begin
  if Count <= 0 then
    Exit;
  if not KeysReady then
  begin
    InitializePlatformKeys(Keys, 'Video Bus');
    KeysReady := True;
  end;
  { acpi_video_bus_add_notify_handler: each output's device notify. }
  for Index := 0 to Count - 1 do
    InstallAcpiDeviceNotify(Outputs[Index], @NoteOutput, nil);
  MayReportBrightnessKeys := True;
end;

function AcpiVideoHandlesBrightnessKeys: Boolean;
begin
  Result := MayReportBrightnessKeys;
end;

end.
