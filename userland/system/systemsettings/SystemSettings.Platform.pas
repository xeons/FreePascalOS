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
  The system settings service's requests about a laptop's platform
  (codes 24-29 of Sys.SystemSettings) and what it keeps of them, in the
  system's settings:

    Display/Brightness       the backlight's level, 0-1000
    Display/AutoBrightness   1: the ambient light sets the backlight
    Keyboard/Backlight       the keyboard backlight, 0-100 (percent)
    Power/ChargeLimit        the battery's charge limit, 50-100 (percent)
    Power/LidAction          nothing, blank or suspend
    Devices/Usb4Tunnels      never, ask or always: which USB4 and
                             Thunderbolt tunnels are set up (codes 30,
                             31; a device's approval is for while it
                             stays plugged in and is not kept)

  ApplyPlatformSettings gives them to the kernel at start (the embedded
  controller keeps its charge limit only while it has power, the kernel
  starts with the lid suspending and the backlight where the firmware
  left it; the keyboard modules start at their own saved level, and a
  module put in later gets the kernel's kept level). The fans' duty is
  for this boot only.
}
unit SystemSettings.Platform;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.Settings,
  Sys.SystemSettings;

function SetBrightnessRequest(const Request: TSystemSettingsRequest): LongInt;
function SetChargeLimitRequest(const Request: TSystemSettingsRequest): LongInt;
function SetLidActionRequest(const Request: TSystemSettingsRequest): LongInt;
function SetFanDutyRequest(const Request: TSystemSettingsRequest): LongInt;
function SetKeyboardBacklightRequest(const Request: TSystemSettingsRequest): LongInt;
function SetAutoBrightnessRequest(const Request: TSystemSettingsRequest): LongInt;
function SetUsb4PolicyRequest(const Request: TSystemSettingsRequest): LongInt;
function ApproveUsb4DeviceRequest(const Request: TSystemSettingsRequest): LongInt;
{ The kept brightness, charge limit and lid action, given to the kernel. }
procedure ApplyPlatformSettings(Store: TSettings);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Configuration.Locations,
  Sys.Platform,
  Sys.Usb4,
  SystemSettings.Report;

const
  BrightnessSetting = 'Display/Brightness';
  ChargeLimitSetting = 'Power/ChargeLimit';
  LidActionSetting = 'Power/LidAction';
  KeyboardBacklightSetting = 'Keyboard/Backlight';
  AutoBrightnessSetting = 'Display/AutoBrightness';
  Usb4PolicySetting = 'Devices/Usb4Tunnels';

function Keep(const Key: string; Value: Int64): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  Store.WriteInteger(Key, Value, ScopeSystem);
  Result := Store.Flush;
  Store.Free;
end;

function KeepText(const Key, Value: string): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  Store.WriteString(Key, Value, ScopeSystem);
  Result := Store.Flush;
  Store.Free;
end;

function SetBrightnessRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if Request.PlatformValue > BacklightLevelScale then
    Exit(ErrorInvalidArgument);
  Result := SetBacklightLevel(Request.PlatformValue);
  if Result = ErrorNone then
    Result := Keep(BrightnessSetting, Request.PlatformValue);
  if Result = ErrorNone then
    Say('brightness ' + BacklightPercentText(Request.PlatformValue) + ' kept');
end;

function SetChargeLimitRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if (Request.PlatformValue < PlatformChargeLimitMinimum) or (Request.PlatformValue > 100) then
    Exit(ErrorInvalidArgument);
  Result := SetPlatformControl(PlatformControlChargeLimit, Request.PlatformValue);
  if Result = ErrorNone then
    Result := Keep(ChargeLimitSetting, Request.PlatformValue);
  if Result = ErrorNone then
    Say(Format('charge limit %d%% kept', [Request.PlatformValue]));
end;

function SetLidActionRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if Request.PlatformValue > LidActionLast then
    Exit(ErrorInvalidArgument);
  Result := SetPlatformControl(PlatformControlLidAction, Request.PlatformValue);
  if Result = ErrorNone then
    Result := KeepText(LidActionSetting, LidActionNames[Request.PlatformValue]);
  if Result = ErrorNone then
    Say('lid action ' + LidActionNames[Request.PlatformValue] + ' kept');
end;

function SetFanDutyRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if (Request.PlatformValue > 100) and (Request.PlatformValue <> PlatformFanAutomatic) then
    Exit(ErrorInvalidArgument);
  Result := SetPlatformControl(PlatformControlFanDuty, (PlatformAllFans shl 8) or Request.PlatformValue);
  if Result <> ErrorNone then
    Exit;
  if Request.PlatformValue = PlatformFanAutomatic then
    Say('fans automatic')
  else
    Say(Format('fans at %d%% (this boot only)', [Request.PlatformValue]));
end;

function SetUsb4PolicyRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if Request.PlatformValue > Usb4TunnelPolicyAlways then
    Exit(ErrorInvalidArgument);
  Result := SetPlatformControl(PlatformControlUsb4Policy, Request.PlatformValue);
  if Result = ErrorNone then
    Result := KeepText(Usb4PolicySetting, Usb4PolicyNames[Request.PlatformValue]);
  if Result = ErrorNone then
    Say('USB4 tunnel policy ' + Usb4PolicyNames[Request.PlatformValue] + ' kept');
end;

function ApproveUsb4DeviceRequest(const Request: TSystemSettingsRequest): LongInt;
var
  Text: string;
  Uid: QWord;
begin
  Text := Trim(string(PChar(@Request.Text[0])));
  if Text = '' then
    Uid := 0
  else if not ParseUsb4Uid(Text, Uid) then
    Exit(ErrorInvalidArgument);
  Result := SetPlatformControl(PlatformControlUsb4Approve, Uid);
  if Result = ErrorNone then
    if Uid = 0 then
      Say('USB4: PCIe tunnels approved for every device connected now')
    else
      Say('USB4: PCIe tunnel approved for ' + Usb4UidText(Uid));
end;

procedure ApplyUsb4Policy(Store: TSettings);
var
  Name: string;
  Policy: LongWord;
begin
  Name := Store.ReadString(Usb4PolicySetting, '');
  if Name = '' then
    Exit;
  if ParseUsb4Policy(Name, Policy) and (SetPlatformControl(PlatformControlUsb4Policy, Policy) = ErrorNone) then
    Say('USB4 tunnel policy ' + Name)
  else
    Say('the kept USB4 tunnel policy ' + Name + ' is not known');
end;

function SetKeyboardBacklightRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if Request.PlatformValue > 100 then
    Exit(ErrorInvalidArgument);
  Result := SetPlatformControl(PlatformControlKeyboardBacklight, Request.PlatformValue);
  if Result = ErrorNone then
    Result := Keep(KeyboardBacklightSetting, Request.PlatformValue);
  if Result = ErrorNone then
    Say(Format('keyboard backlight %d%% kept', [Request.PlatformValue]));
end;

function SetAutoBrightnessRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if Request.PlatformValue > 1 then
    Exit(ErrorInvalidArgument);
  Result := SetPlatformControl(PlatformControlAutoBrightness, Request.PlatformValue);
  if Result = ErrorNone then
    Result := Keep(AutoBrightnessSetting, Request.PlatformValue);
  if Result = ErrorNone then
    if Request.PlatformValue = 1 then
      Say('automatic brightness on, kept')
    else
      Say('automatic brightness off, kept');
end;

procedure ApplyPlatformSettings(Store: TSettings);
var
  State: TAbiPlatformState;
  Level: Int64;
  Limit: Int64;
  Keyboard: Int64;
  Action: LongWord;
  Name: string;
begin
  ApplyUsb4Policy(Store);
  if GetPlatformState(State) <> ErrorNone then
    Exit;
  Level := Store.ReadIntegerWithin(BrightnessSetting, -1, -1, BacklightLevelScale);
  if (Level >= 0) and ((State.Flags and PlatformHasBacklight) <> 0) then
  begin
    if SetBacklightLevel(LongWord(Level)) = ErrorNone then
      Say('brightness ' + BacklightPercentText(LongWord(Level)))
    else
      Say('the kept brightness could not be set');
  end;
  Limit := Store.ReadIntegerWithin(ChargeLimitSetting, -1, -1, 100);
  if (Limit >= PlatformChargeLimitMinimum) and ((State.Flags and PlatformHasChargeLimit) <> 0) then
  begin
    if SetPlatformControl(PlatformControlChargeLimit, LongWord(Limit)) = ErrorNone then
      Say(Format('charge limit %d%%', [Limit]))
    else
      Say(Format('the kept charge limit %d%% was refused', [Limit]));
  end;
  Keyboard := Store.ReadIntegerWithin(KeyboardBacklightSetting, -1, -1, 100);
  if Keyboard >= 0 then
  begin
    { Kept by the kernel for keyboard modules put in later, too. }
    if SetPlatformControl(PlatformControlKeyboardBacklight, LongWord(Keyboard)) = ErrorNone then
      Say(Format('keyboard backlight %d%%', [Keyboard]))
    else if (State.Flags and PlatformHasKeyboardBacklight) <> 0 then
      Say('the kept keyboard backlight could not be set');
  end;
  if Store.ReadIntegerWithin(AutoBrightnessSetting, 0, 0, 1) = 1 then
    if SetPlatformControl(PlatformControlAutoBrightness, 1) = ErrorNone then
      Say('automatic brightness on');
  Name := Store.ReadString(LidActionSetting, '');
  if Name = '' then
    Exit;
  if ParseLidAction(Name, Action) and (SetPlatformControl(PlatformControlLidAction, Action) = ErrorNone) then
    Say('lid action ' + Name)
  else
    Say('the kept lid action ' + Name + ' is not known');
end;

end.
