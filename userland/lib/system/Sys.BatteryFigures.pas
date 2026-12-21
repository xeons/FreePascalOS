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
  The batteries' figures in words, for the taskbar's battery icon and
  pop-up, the Control Panel's Power page and powerstat: the batteries
  taken together (the level, charging or not, the time left or until
  full: from the rate and the capacity, none when the rate is not known
  or zero), each one's health (its full charge against its design
  capacity: Good from 80 %, Fair from 60 %, else Poor), capacities in Wh
  or mAh, the voltage and the rate. A figure the battery does not know
  (BatteryValueUnknown) is never shown as a number.

  Plain Pascal over Abi.SystemCalls: tools/SystemPanelsTest checks it on
  the host.
}
unit Sys.BatteryFigures;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

const
  { At or under this level (percent), on battery, it is low. }
  BatteryLowPercent = 10;
  { Health from these (percent) is Good, Fair; under them Poor. }
  BatteryGoodHealthPercent = 80;
  BatteryFairHealthPercent = 60;
  { Longer than this the rate is not to be believed: no time shown. }
  BatteryLongestMinutes = 99 * 60;

type
  { The batteries taken together. }
  TBatterySummary = record
    { How many batteries are in their slots (0: none, nothing else is
      meaningful). }
    Count: Integer;
    { 0-100, or -1 when not known. }
    Percent: LongInt;
    Charging: Boolean;
    { On battery (the adapter is not plugged in). }
    Discharging: Boolean;
    Critical: Boolean;
    { -1 when not known (or not discharging, not charging). }
    MinutesLeft: LongInt;
    MinutesToFull: LongInt;
  end;

  { What the battery icon shows. }
  TBatteryLook = record
    { 0-10, or -1 when the level is not known. }
    Tenths: LongInt;
    { Plugged in: the charging bolt. }
    OnMains: Boolean;
    { On battery and low (or critical): the warning look. }
    Low: Boolean;
  end;

{ ChargeLimitPercent: where charging stops (50-99), or 0 or 100 for no
  limit: the time until full is the time until there. }
function SummarizeBatteries(const Batteries: array of TAbiBattery; ChargeLimitPercent: LongWord): TBatterySummary;
function BatteryLookOf(const Summary: TBatterySummary): TBatteryLook;

{ Minutes until one battery is empty (discharging) or at the limit
  (charging); -1 when not known. }
function BatteryMinutesLeft(constref Battery: TAbiBattery): LongInt;
function BatteryMinutesToFull(constref Battery: TAbiBattery; ChargeLimitPercent: LongWord): LongInt;

{ "1 h 05 min", "12 min". }
function BatteryDurationText(Minutes: LongInt): string;
{ "72%" or "level not known". }
function BatteryPercentText(Percent: LongInt): string;
{ "charging, 1 h 10 min until full", "2 h 30 min left", "on battery",
  "fully charged", "plugged in, not charging" (", critically low" added
  on battery when the battery says so); "no battery". }
function BatteryStateWords(const Summary: TBatterySummary): string;
{ The tooltip: "72%, charging, 1 h 10 min until full", "45%, 2 h 30 min
  left". }
function BatteryTooltipText(const Summary: TBatterySummary): string;

{ The full charge against the design capacity in percent (at most 100),
  -1 when either is not known. }
function BatteryHealthOf(constref Battery: TAbiBattery): LongInt;
{ "Good", "Fair", "Poor"; "not known" for -1. }
function BatteryHealthWord(HealthPercent: LongInt): string;
{ "87% (Good)", "not known". }
function BatteryHealthText(constref Battery: TAbiBattery): string;
{ A capacity: "45.2 Wh" (mWh) or "4500 mAh"; "not known". }
function BatteryCapacityText(Value, PowerUnit: LongWord): string;
{ "41.0 of 52.5 Wh (design 57.0 Wh)": the charge (BatteryChargeText)
  and the design capacity where known. }
function BatteryCapacitiesText(constref Battery: TAbiBattery): string;
{ The charge alone: "41.0 of 52.5 Wh", "2900 mAh when full" (the
  remaining not known), "4.1 Wh left"; "not known". }
function BatteryChargeText(constref Battery: TAbiBattery): string;
{ "11.4 V", "not known". }
function BatteryVoltageText(Millivolts: LongWord): string;
{ "12.3 W" (mW) or "1.25 A" (mA), with which way: "charging at 12.3 W",
  "discharging at 1.25 A", "idle"; "not known". }
function BatteryRateText(constref Battery: TAbiBattery): string;
{ "512" or "not known". }
function BatteryCycleText(CycleCount: LongWord): string;
{ "Model (LION)", the model and the chemistry; "Battery 2" (Index + 1)
  when the battery names neither. }
function BatteryTitle(constref Battery: TAbiBattery; Index: Integer): string;

implementation

uses
  SysUtils;

function Known(Value: LongWord): Boolean;
begin
  Result := Value <> BatteryValueUnknown;
end;

{ Rate in capacity units per hour: minutes for Amount. }
function MinutesFor(Amount, Rate: QWord): LongInt;
var
  Minutes: QWord;
begin
  if Rate = 0 then
    Exit(-1);
  Minutes := (Amount * 60 + Rate div 2) div Rate;
  if Minutes > BatteryLongestMinutes then
    Exit(-1);
  Result := LongInt(Minutes);
end;

{ Where charging stops for a battery of Full. }
function ChargeTarget(Full: QWord; ChargeLimitPercent: LongWord): QWord;
begin
  if (ChargeLimitPercent > 0) and (ChargeLimitPercent < 100) then
    Result := Full * ChargeLimitPercent div 100
  else
    Result := Full;
end;

function BatteryMinutesLeft(constref Battery: TAbiBattery): LongInt;
begin
  Result := -1;
  if (Battery.Present = 0) or ((Battery.State and BatteryDischarging) = 0) or not Known(Battery.PresentRate) or
     not Known(Battery.RemainingCapacity) then
    Exit;
  Result := MinutesFor(Battery.RemainingCapacity, Battery.PresentRate);
end;

function BatteryMinutesToFull(constref Battery: TAbiBattery; ChargeLimitPercent: LongWord): LongInt;
var
  Target: QWord;
begin
  Result := -1;
  if (Battery.Present = 0) or ((Battery.State and BatteryCharging) = 0) or not Known(Battery.PresentRate) or
     not Known(Battery.RemainingCapacity) or not Known(Battery.FullChargeCapacity) then
    Exit;
  Target := ChargeTarget(Battery.FullChargeCapacity, ChargeLimitPercent);
  if Target <= Battery.RemainingCapacity then
    Exit;
  Result := MinutesFor(Target - Battery.RemainingCapacity, Battery.PresentRate);
end;

function SummarizeBatteries(const Batteries: array of TAbiBattery; ChargeLimitPercent: LongWord): TBatterySummary;
var
  Index, KnownPercents, PercentTotal: LongInt;
  Remaining, Full, Target, Rate: QWord;
  Unit_: LongWord;
  Summable, RatesKnown: Boolean;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Percent := -1;
  Result.MinutesLeft := -1;
  Result.MinutesToFull := -1;
  KnownPercents := 0;
  PercentTotal := 0;
  Remaining := 0;
  Full := 0;
  Target := 0;
  Rate := 0;
  Unit_ := BatteryValueUnknown;
  Summable := True;
  RatesKnown := True;
  for Index := 0 to High(Batteries) do
  begin
    if Batteries[Index].Present = 0 then
      Continue;
    Inc(Result.Count);
    if (Batteries[Index].State and BatteryCharging) <> 0 then
      Result.Charging := True
    else if (Batteries[Index].State and BatteryDischarging) <> 0 then
      Result.Discharging := True;
    if (Batteries[Index].State and BatteryCritical) <> 0 then
      Result.Critical := True;
    if Known(Batteries[Index].Percent) then
    begin
      Inc(KnownPercents);
      PercentTotal := PercentTotal + LongInt(Batteries[Index].Percent);
    end;
    { Added up only when every battery gives its figures in one unit. }
    if (Unit_ <> BatteryValueUnknown) and (Batteries[Index].PowerUnit <> Unit_) then
      Summable := False;
    Unit_ := Batteries[Index].PowerUnit;
    if not Known(Batteries[Index].RemainingCapacity) or not Known(Batteries[Index].FullChargeCapacity) then
      Summable := False
    else
    begin
      Remaining := Remaining + Batteries[Index].RemainingCapacity;
      Full := Full + Batteries[Index].FullChargeCapacity;
      Target := Target + ChargeTarget(Batteries[Index].FullChargeCapacity, ChargeLimitPercent);
    end;
    if (Batteries[Index].State and (BatteryCharging or BatteryDischarging)) <> 0 then
    begin
      if Known(Batteries[Index].PresentRate) then
        Rate := Rate + Batteries[Index].PresentRate
      else
        RatesKnown := False;
    end;
  end;
  if Result.Count = 0 then
    Exit;
  { Charging wins: a battery charging means the adapter is in. }
  if Result.Charging then
    Result.Discharging := False;
  if Summable and (Full > 0) then
  begin
    Result.Percent := LongInt(Remaining * 100 div Full);
    if Result.Percent > 100 then
      Result.Percent := 100;
  end
  else if KnownPercents > 0 then
    Result.Percent := PercentTotal div KnownPercents;
  if not Summable or not RatesKnown then
    Exit;
  if Result.Discharging then
    Result.MinutesLeft := MinutesFor(Remaining, Rate)
  else if Result.Charging and (Target > Remaining) then
    Result.MinutesToFull := MinutesFor(Target - Remaining, Rate);
end;

function BatteryLookOf(const Summary: TBatterySummary): TBatteryLook;
begin
  Result.OnMains := not Summary.Discharging;
  if Summary.Percent < 0 then
    Result.Tenths := -1
  else
    Result.Tenths := (Summary.Percent + 5) div 10;
  if (Result.Tenths = 0) and (Summary.Percent > 0) then
    Result.Tenths := 1;
  Result.Low := Summary.Discharging and (Summary.Critical or
    ((Summary.Percent >= 0) and (Summary.Percent <= BatteryLowPercent)));
end;

function BatteryDurationText(Minutes: LongInt): string;
begin
  if Minutes >= 60 then
    Result := Format('%d h %.2d min', [Minutes div 60, Minutes mod 60])
  else
    Result := IntToStr(Minutes) + ' min';
end;

function BatteryPercentText(Percent: LongInt): string;
begin
  if Percent < 0 then
    Result := 'level not known'
  else
    Result := IntToStr(Percent) + '%';
end;

function BatteryStateWords(const Summary: TBatterySummary): string;
begin
  if Summary.Count = 0 then
    Exit('no battery');
  if Summary.Charging then
  begin
    Result := 'charging';
    if Summary.MinutesToFull >= 0 then
      Result := Result + ', ' + BatteryDurationText(Summary.MinutesToFull) + ' until full';
  end
  else if Summary.Discharging then
  begin
    if Summary.MinutesLeft >= 0 then
      Result := BatteryDurationText(Summary.MinutesLeft) + ' left'
    else
      Result := 'on battery';
    if Summary.Critical then
      Result := Result + ', critically low';
  end
  else if (Summary.Percent < 0) or (Summary.Percent >= 99) then
    Result := 'fully charged'
  else
    Result := 'plugged in, not charging';
end;

function BatteryTooltipText(const Summary: TBatterySummary): string;
begin
  if Summary.Count = 0 then
    Exit('No battery');
  Result := BatteryPercentText(Summary.Percent) + ', ' + BatteryStateWords(Summary);
end;

function BatteryHealthOf(constref Battery: TAbiBattery): LongInt;
begin
  if not Known(Battery.FullChargeCapacity) or not Known(Battery.DesignCapacity) or
     (Battery.DesignCapacity = 0) then
    Exit(-1);
  Result := LongInt(QWord(Battery.FullChargeCapacity) * 100 div Battery.DesignCapacity);
  if Result > 100 then
    Result := 100;
end;

function BatteryHealthWord(HealthPercent: LongInt): string;
begin
  if HealthPercent < 0 then
    Result := 'not known'
  else if HealthPercent >= BatteryGoodHealthPercent then
    Result := 'Good'
  else if HealthPercent >= BatteryFairHealthPercent then
    Result := 'Fair'
  else
    Result := 'Poor';
end;

function BatteryHealthText(constref Battery: TAbiBattery): string;
var
  Health: LongInt;
begin
  Health := BatteryHealthOf(Battery);
  if Health < 0 then
    Result := 'not known'
  else
    Result := Format('%d%% (%s)', [Health, BatteryHealthWord(Health)]);
end;

{ Thousandths as "12.3" (tenths, rounded). }
function TenthsText(Thousandths: QWord): string;
var
  Tenths: QWord;
begin
  Tenths := (Thousandths + 50) div 100;
  Result := Format('%d.%d', [Tenths div 10, Tenths mod 10]);
end;

function BatteryCapacityText(Value, PowerUnit: LongWord): string;
begin
  if not Known(Value) then
    Result := 'not known'
  else if PowerUnit = BatteryUnitCurrent then
    Result := IntToStr(Value) + ' mAh'
  else
    Result := TenthsText(Value) + ' Wh';
end;

{ A capacity's number alone ("41.0", "4100"). }
function CapacityNumber(Value, PowerUnit: LongWord): string;
begin
  if PowerUnit = BatteryUnitCurrent then
    Result := IntToStr(Value)
  else
    Result := TenthsText(Value);
end;

function BatteryCapacitiesText(constref Battery: TAbiBattery): string;
begin
  Result := BatteryChargeText(Battery);
  if not Known(Battery.DesignCapacity) then
    Exit;
  if Result = 'not known' then
    Result := 'design ' + BatteryCapacityText(Battery.DesignCapacity, Battery.PowerUnit)
  else
    Result := Result + ' (design ' + BatteryCapacityText(Battery.DesignCapacity, Battery.PowerUnit) + ')';
end;

function BatteryChargeText(constref Battery: TAbiBattery): string;
var
  UnitName: string;
begin
  if Battery.PowerUnit = BatteryUnitCurrent then
    UnitName := ' mAh'
  else
    UnitName := ' Wh';
  if Known(Battery.RemainingCapacity) and Known(Battery.FullChargeCapacity) then
    Result := CapacityNumber(Battery.RemainingCapacity, Battery.PowerUnit) + ' of ' +
      CapacityNumber(Battery.FullChargeCapacity, Battery.PowerUnit) + UnitName
  else if Known(Battery.FullChargeCapacity) then
    Result := BatteryCapacityText(Battery.FullChargeCapacity, Battery.PowerUnit) + ' when full'
  else if Known(Battery.RemainingCapacity) then
    Result := BatteryCapacityText(Battery.RemainingCapacity, Battery.PowerUnit) + ' left'
  else
    Result := 'not known';
end;

function BatteryVoltageText(Millivolts: LongWord): string;
begin
  if not Known(Millivolts) or (Millivolts = 0) then
    Result := 'not known'
  else
    Result := TenthsText(Millivolts) + ' V';
end;

function BatteryRateText(constref Battery: TAbiBattery): string;
var
  Amount: string;
  Hundredths: LongWord;
begin
  if not Known(Battery.PresentRate) then
    Exit('not known');
  if (Battery.PresentRate = 0) or ((Battery.State and (BatteryCharging or BatteryDischarging)) = 0) then
    Exit('idle');
  if Battery.PowerUnit = BatteryUnitCurrent then
  begin
    Hundredths := (Battery.PresentRate + 5) div 10;
    Amount := Format('%d.%.2d A', [Hundredths div 100, Hundredths mod 100]);
  end
  else
    Amount := TenthsText(Battery.PresentRate) + ' W';
  if (Battery.State and BatteryCharging) <> 0 then
    Result := 'charging at ' + Amount
  else
    Result := 'discharging at ' + Amount;
end;

function BatteryCycleText(CycleCount: LongWord): string;
begin
  if Known(CycleCount) then
    Result := IntToStr(CycleCount)
  else
    Result := 'not known';
end;

function BatteryTitle(constref Battery: TAbiBattery; Index: Integer): string;
var
  Model, Technology: string;
begin
  Model := Trim(StrPas(PChar(@Battery.Model[0])));
  Technology := Trim(StrPas(PChar(@Battery.Technology[0])));
  if (Model <> '') and (Technology <> '') then
    Result := Model + ' (' + Technology + ')'
  else if Model <> '' then
    Result := Model
  else if Technology <> '' then
    Result := 'Battery ' + IntToStr(Index + 1) + ' (' + Technology + ')'
  else
    Result := 'Battery ' + IntToStr(Index + 1);
end;

end.
