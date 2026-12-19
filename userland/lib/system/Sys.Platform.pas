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
  battery health, charge limit, fans and temperatures) and its controls:
  the backlight's level (anyone) and the charge limit, the fans and the
  lid's action (CallSetPlatformControl, root: the system settings
  service sets and keeps them for the others). With the words to show
  them.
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

end.
