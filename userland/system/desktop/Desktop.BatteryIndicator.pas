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
  The battery's notification icon: shown while the computer has a
  battery in its slot (none without one), a case filled to the level
  (to the tenth; the batteries taken together, Sys.BatteryFigures), a
  bolt across it while plugged in, red with a warning mark when low on
  battery; its tooltip says the level and the time ("72%, charging,
  1 h 05 min until full", "45%, 2 h 30 min left"). The kernel reads the
  batteries every few seconds and has no notification for them: the
  icon looks again every second (Refresh, from the taskbar's clock). A
  click opens the battery's pop-up (Desktop.BatteryPopup).

  It says "battery-icon PICTURE TOOLTIP" when what it shows changes.
}
unit Desktop.BatteryIndicator;

{$mode objfpc}
{$H+}

interface

uses
  Sys.BatteryFigures;

type
  TBatteryIndicator = class
  private
    FShown: Boolean;
    FShownTooltip: string;
    FShownPicture: LongWord;
  public
    procedure Refresh;
  end;

{ The picture for how the batteries are. }
function BatteryPictureOf(const Summary: TBatterySummary): LongWord;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Power,
  Sys.PowerSupplies,
  Sys.Platform,
  Windowing.Protocol,
  Windowing.Notifications,
  Desktop.Report;

const
  BatteryIconNumber = 6;

function BatteryPictureOf(const Summary: TBatterySummary): LongWord;
var
  Look: TBatteryLook;
begin
  Look := BatteryLookOf(Summary);
  if Look.Tenths < 0 then
    Result := NotificationPictureBatteryUnknown
  else if Look.Low then
    Result := NotificationPictureBatteryLow
  else if Look.OnMains then
    Result := NotificationPictureBatteryCharging0 + LongWord(Look.Tenths)
  else
    Result := NotificationPictureBattery0 + LongWord(Look.Tenths);
end;

{ Where charging stops (0: no limit, or not one the platform has). }
function CurrentChargeLimit: LongWord;
var
  State: TAbiPlatformState;
begin
  Result := 0;
  if (GetPlatformState(State) = 0) and ((State.Flags and PlatformHasChargeLimit) <> 0) then
    Result := State.ChargeLimitPercent;
end;

procedure TBatteryIndicator.Refresh;
var
  Summary: TBatterySummary;
  Tooltip: string;
  Picture: LongWord;
begin
  Summary := SummarizeBatteries(ListClassBatteries, 0);
  if Summary.Count = 0 then
  begin
    if FShown then
      RemoveNotificationIcon(BatteryIconNumber);
    FShown := False;
    Exit;
  end;
  if Summary.Charging then
    Summary := SummarizeBatteries(ListClassBatteries, CurrentChargeLimit);
  Tooltip := 'Battery: ' + BatteryTooltipText(Summary);
  Picture := BatteryPictureOf(Summary);
  if FShown and (Tooltip = FShownTooltip) and (Picture = FShownPicture) then
    Exit;
  FShown := True;
  FShownTooltip := Tooltip;
  FShownPicture := Picture;
  ShowNotificationIcon(BatteryIconNumber, Picture, Tooltip);
  Say(Format('battery-icon %d %s', [Picture, Tooltip]));
end;

end.
