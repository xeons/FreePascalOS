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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  A laptop's platform as the kernel reports it (CallGetPlatformState:
  the lid, the AC adapter, the backlight, the embedded controller's
  battery health, charge limit, fans and temperatures, the keyboard
  backlight, the ambient light, the USB-C ports, the last suspend to
  idle) and its controls: the backlight's level (anyone) and the charge
  limit, the fans, the lid's action, the keyboard backlight and
  automatic brightness (CallSetPlatformControl, root: the system
  settings service sets and keeps them for the others). With the words
  to show them.
}
unit Sys.Platform;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls;

const
  LidActionNames: array[LidActionNothing..LidActionLast] of string = ('nothing', 'blank', 'suspend');

{ 0 or an error number. }
function GetPlatformState(out State: TAbiPlatformState): LongInt;
{ Level: 0 to BacklightLevelScale. 0 or an error number (ErrorNotFound:
  no backlight). }
function SetBacklightLevel(Level: LongWord): LongInt;
{ Root only: 0 or an error number. }
function SetPlatformControl(Control: LongWord; Value: QWord): LongInt;

{ "60%" (levels are tenths of a percent). }
function BacklightPercentText(Level: LongWord): string;
{ A level in percent as the scale's, and back. }
function BacklightLevelOfPercent(Percent: LongInt): LongWord;
function BacklightPercentOfLevel(Level: LongWord): LongInt;
{ "nothing", "blank", "suspend" to LidAction*; False if not one. }
function ParseLidAction(const Name: string; out Action: LongWord): Boolean;
{ What closing the lid does, in words. }
function LidActionText(Action: LongWord): string;
{ "open", "closed", "not known". }
function LidStateText(State: LongWord): string;
{ "plugged in", "on battery", "not known". }
function AdapterStateText(State: LongWord): string;
{ "45.2 C", "-" when not known. }
function SensorTemperatureText(MilliCelsius: LongInt): string;
{ The battery's health: full charge of design, in percent (-1 if not
  known). }
function BatteryHealthPercent(constref State: TAbiPlatformState): LongInt;
{ "345 lux", "0.5 lux". }
function AmbientLightText(MilliLux: LongWord): string;
{ One USB-C port: "Port 1: charger 20.0 V 3.25 A (65.0 W, USB PD),
  DisplayPort" or "Port 2: nothing connected". }
function UsbCPortText(Index: LongWord; constref Port: TAbiUsbCPort): string;
{ "65.0 W". }
function MilliwattsText(Milliwatts: LongWord): string;
{ The last suspend to idle: "slept 1 h 5 min, woken by the lid; deep
  sleep (S0i3) 98%"; '' when it has not slept. }
function IdleSleepText(constref State: TAbiPlatformState): string;
{ The reasons' words ("the power button, a key"). }
function SleepWakeReasonText(Reasons: LongWord): string;

implementation

function GetPlatformState(out State: TAbiPlatformState): LongInt;
var
  Status: Int64;
begin
  FillChar(State, SizeOf(State), 0);
  Status := SystemCall(CallGetPlatformState, QWord(@State), 0, 0, 0, 0, 0);
  if Status < 0 then
    Result := LongInt(-Status)
  else
    Result := 0;
end;

function SetBacklightLevel(Level: LongWord): LongInt;
var
  Status: Int64;
begin
  Status := SystemCall(CallSetBacklight, Level, 0, 0, 0, 0, 0);
  if Status < 0 then
    Result := LongInt(-Status)
  else
    Result := 0;
end;

function SetPlatformControl(Control: LongWord; Value: QWord): LongInt;
var
  Status: Int64;
begin
  Status := SystemCall(CallSetPlatformControl, Control, Value, 0, 0, 0, 0);
  if Status < 0 then
    Result := LongInt(-Status)
  else
    Result := 0;
end;

function BacklightPercentText(Level: LongWord): string;
begin
  Result := IntToStr(BacklightPercentOfLevel(Level)) + '%';
end;

function BacklightLevelOfPercent(Percent: LongInt): LongWord;
begin
  if Percent < 0 then
    Percent := 0;
  if Percent > 100 then
    Percent := 100;
  Result := LongWord(Percent) * (BacklightLevelScale div 100);
end;

function BacklightPercentOfLevel(Level: LongWord): LongInt;
begin
  if Level > BacklightLevelScale then
    Level := BacklightLevelScale;
  Result := (Level + 5) div (BacklightLevelScale div 100);
end;

function ParseLidAction(const Name: string; out Action: LongWord): Boolean;
var
  Index: LongWord;
begin
  for Index := LidActionNothing to LidActionLast do
    if SameText(Name, LidActionNames[Index]) then
    begin
      Action := Index;
      Exit(True);
    end;
  Action := LidActionSuspend;
  Result := False;
end;

function LidActionText(Action: LongWord): string;
begin
  case Action of
    LidActionNothing: Result := 'Do nothing';
    LidActionBlank: Result := 'Turn off the display';
  else
    Result := 'Sleep';
  end;
end;

function LidStateText(State: LongWord): string;
begin
  case State of
    LidOpen: Result := 'open';
    LidClosed: Result := 'closed';
  else
    Result := 'not known';
  end;
end;

function AdapterStateText(State: LongWord): string;
begin
  case State of
    AdapterOnline: Result := 'plugged in';
    AdapterOffline: Result := 'on battery';
  else
    Result := 'not known';
  end;
end;

function SensorTemperatureText(MilliCelsius: LongInt): string;
begin
  if MilliCelsius = PlatformTemperatureUnknown then
    Exit('-');
  Result := Format('%d.%d C', [MilliCelsius div 1000, Abs(MilliCelsius mod 1000) div 100]);
end;

function BatteryHealthPercent(constref State: TAbiPlatformState): LongInt;
begin
  if ((State.Flags and PlatformHasControllerBattery) = 0) or (State.BatteryDesignCapacity = 0) or
     (State.BatteryDesignCapacity = BatteryValueUnknown) or (State.BatteryFullCapacity = BatteryValueUnknown) then
    Exit(-1);
  Result := LongInt(QWord(State.BatteryFullCapacity) * 100 div State.BatteryDesignCapacity);
end;

function AmbientLightText(MilliLux: LongWord): string;
begin
  if MilliLux >= 10000 then
    Result := IntToStr(MilliLux div 1000) + ' lux'
  else
    Result := Format('%d.%d lux', [MilliLux div 1000, (MilliLux mod 1000) div 100]);
end;

function MilliwattsText(Milliwatts: LongWord): string;
begin
  Result := Format('%d.%d W', [Milliwatts div 1000, (Milliwatts mod 1000) div 100]);
end;

function ChargerText(ChargerType: LongWord): string;
begin
  case ChargerType of
    UsbCChargerPd: Result := 'USB PD';
    UsbCChargerTypeC: Result := 'USB-C';
    UsbCChargerProprietary: Result := 'proprietary';
    UsbCChargerBc12Dcp, UsbCChargerBc12Cdp, UsbCChargerBc12Sdp: Result := 'USB BC 1.2';
    UsbCChargerVbus: Result := 'VBUS';
    UsbCChargerDedicated: Result := 'dedicated';
  else
    Result := '';
  end;
end;

function UsbCPortText(Index: LongWord; constref Port: TAbiUsbCPort): string;
var
  Extras: string;
begin
  Result := Format('Port %d: ', [Index + 1]);
  if (Port.Flags and UsbCPortConnected) = 0 then
    Exit(Result + 'nothing connected');
  if (Port.Flags and UsbCPortPowerSink) <> 0 then
    Result := Result + 'charger'
  else if (Port.Flags and UsbCPortPowerSource) <> 0 then
    Result := Result + 'powers a device'
  else
    Result := Result + 'connected';
  if Port.VoltageMillivolts > 0 then
  begin
    Result := Result + Format(' %d.%d V %d.%.2d A (%s', [Port.VoltageMillivolts div 1000,
      (Port.VoltageMillivolts mod 1000) div 100, Port.CurrentMilliamps div 1000,
      (Port.CurrentMilliamps mod 1000) div 10, MilliwattsText(Port.PowerMilliwatts)]);
    if ((Port.Flags and UsbCPortPowerSink) <> 0) and (ChargerText(Port.ChargerType) <> '') then
      Result := Result + ', ' + ChargerText(Port.ChargerType);
    Result := Result + ')';
  end;
  if ((Port.Flags and UsbCPortPowerSink) <> 0) and ((Port.Flags and UsbCPortCharging) = 0) then
    Result := Result + ', not charging';
  Extras := '';
  if (Port.Flags and UsbCPortDisplayPort) <> 0 then
    Extras := Extras + ', DisplayPort';
  if (Port.Flags and UsbCPortUsb4) <> 0 then
    Extras := Extras + ', USB4';
  if (Port.Flags and UsbCPortThunderbolt) <> 0 then
    Extras := Extras + ', Thunderbolt';
  if ((Port.Flags and UsbCPortUsb) <> 0) and (Extras = '') then
    Extras := ', USB data';
  Result := Result + Extras;
end;

function SleepWakeReasonText(Reasons: LongWord): string;

  procedure Add(const Words: string);
  begin
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + Words;
  end;

begin
  Result := '';
  if (Reasons and SleepWokeByPowerButton) <> 0 then
    Add('the power button');
  if (Reasons and SleepWokeBySleepButton) <> 0 then
    Add('the sleep button');
  if (Reasons and SleepWokeByLid) <> 0 then
    Add('the lid');
  if (Reasons and SleepWokeByAlarm) <> 0 then
    Add('the alarm');
  if (Reasons and SleepWokeByKeyboard) <> 0 then
    Add('a key');
  if (Reasons and SleepWokeByDevice) <> 0 then
    Add('a device');
  if (Reasons and SleepWokeByOther) <> 0 then
    Add('a timer');
  if Result = '' then
    Result := 'something not known';
end;

function DurationText(Milliseconds: LongWord): string;
var
  Seconds: LongWord;
begin
  Seconds := Milliseconds div 1000;
  if Seconds < 60 then
    Result := Format('%d s', [Seconds])
  else if Seconds < 3600 then
    Result := Format('%d min %d s', [Seconds div 60, Seconds mod 60])
  else
    Result := Format('%d h %d min', [Seconds div 3600, (Seconds mod 3600) div 60]);
end;

function IdleSleepText(constref State: TAbiPlatformState): string;
begin
  if State.IdleSleepCount = 0 then
    Exit('');
  Result := 'slept ' + DurationText(State.IdleSleepMilliseconds) + ', woken by ' +
    SleepWakeReasonText(State.IdleSleepWakeReasons);
  case State.IdleSleepS0i3 of
    S0i3Reached:
      if State.IdleSleepMilliseconds > 0 then
        Result := Result + Format('; deep sleep (S0i3) %d%% of it',
          [QWord(State.IdleSleepS0i3Milliseconds) * 100 div State.IdleSleepMilliseconds])
      else
        Result := Result + '; deep sleep (S0i3) reached';
    S0i3NotReached:
      Result := Result + '; deep sleep (S0i3) NOT reached (see the boot log''s [pmc] line)';
  end;
end;

end.
