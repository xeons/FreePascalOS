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
  The functions of a ChromeOS embedded controller, as Linux's
  cros_ec_dev.c splits it into MFD cells by the controller's feature
  flags (EC_CMD_GET_FEATURES, include/linux/platform_data/
  cros_ec_commands.h): each becomes a function sub-node of the
  controller's node (Io.SubFunctions), with a driver of its own
  (Drivers.ChromeEcCellDrivers) that can be stopped and started without
  the others. The cells this system drives:

  - cros-ec.hwmon (Linux's platform cell cros-ec-hwmon, always): the
    fans' speeds and duty, the temperature sensors;
  - cros-ec.charge-control (EC_FEATURE_CHARGER, 16; on a Framework
    machine also when the controller answers its charge limit command
    though it does not say the feature): the battery's charge limit and
    health;
  - cros-ec.keyboard-leds (EC_FEATURE_PWM_KEYB, 3): the keyboard
    backlight;
  - cros-ec.led (EC_FEATURE_LED, 5; Linux's cros-ec-led): the
    controller's lights (charging, power, ...; Drivers.ChromeEcLeds);
  - cros-ec.usbpd-charger (EC_FEATURE_USB_PD, 22, as Linux's
    cros-usbpd-charger when the controller has no UCSI PPM, and its
    cros_ec_ucsi otherwise): the USB-C chargers, and the Type-C ports
    when the firmware has the GOOG0014 device Linux's cros_ec_typec
    binds to (the Framework laptops have none: their ports are the
    UCSI device's, Drivers.UcsiAcpi);

  The rest of Linux's cells (RTC, GPIO, the watchdog, CEC,
  sensors hub, the character device) are not made: no driver here would
  take them. Plain Pascal (tools/LaptopPlatformTest).
}
unit Drivers.ChromeEcCells;

{$mode objfpc}

interface

const
  EcCommandGetFeatures = $000D;
  EcFeaturePwmKeyboard = 3;
  EcFeatureLed = 5;
  EcFeatureCharger = 16;
  EcFeatureUsbPd = 22;
  EcFeatureUcsiPpm = 54;

type
  TEcCell = (EcCellHwmon, EcCellChargeControl, EcCellKeyboardLeds, EcCellLeds, EcCellUsbPdCharger);
  TEcCells = set of TEcCell;
  TEcFeatures = array[0..1] of LongWord;

{ Linux's cros_ec_check_features. }
function EcHasFeature(constref Features: TEcFeatures; Feature: LongWord): Boolean;
{ The cells of a controller with Features (FeaturesKnown False: it did
  not answer GET_FEATURES, as an old controller: the hwmon cell only);
  HasChargeLimit: it answered the Framework charge limit command. }
function EcCellsOf(constref Features: TEcFeatures; FeaturesKnown, HasChargeLimit: Boolean): TEcCells;
{ "cros-ec.hwmon" (the sub-node's function) and "hwmon" (its place). }
function EcCellFunction(Cell: TEcCell): PChar;
function EcCellInstance(Cell: TEcCell): PChar;
function EcCellName(Cell: TEcCell): PChar;

implementation

function EcHasFeature(constref Features: TEcFeatures; Feature: LongWord): Boolean;
begin
  if Feature >= 64 then
    Exit(False);
  Result := (Features[Feature div 32] and (LongWord(1) shl (Feature mod 32))) <> 0;
end;

function EcCellsOf(constref Features: TEcFeatures; FeaturesKnown, HasChargeLimit: Boolean): TEcCells;
begin
  Result := [EcCellHwmon];
  if HasChargeLimit or (FeaturesKnown and EcHasFeature(Features, EcFeatureCharger)) then
    Include(Result, EcCellChargeControl);
  if not FeaturesKnown then
    Exit;
  if EcHasFeature(Features, EcFeaturePwmKeyboard) then
    Include(Result, EcCellKeyboardLeds);
  if EcHasFeature(Features, EcFeatureLed) then
    Include(Result, EcCellLeds);
  if EcHasFeature(Features, EcFeatureUsbPd) then
    Include(Result, EcCellUsbPdCharger);
end;

function EcCellFunction(Cell: TEcCell): PChar;
begin
  case Cell of
    EcCellHwmon: Result := 'cros-ec.hwmon';
    EcCellChargeControl: Result := 'cros-ec.charge-control';
    EcCellKeyboardLeds: Result := 'cros-ec.keyboard-leds';
    EcCellLeds: Result := 'cros-ec.led';
  else
    Result := 'cros-ec.usbpd-charger';
  end;
end;

function EcCellInstance(Cell: TEcCell): PChar;
begin
  case Cell of
    EcCellHwmon: Result := 'hwmon';
    EcCellChargeControl: Result := 'charge-control';
    EcCellKeyboardLeds: Result := 'keyboard-leds';
    EcCellLeds: Result := 'led';
  else
    Result := 'usbpd-charger';
  end;
end;

function EcCellName(Cell: TEcCell): PChar;
begin
  case Cell of
    EcCellHwmon: Result := 'Embedded controller fans and temperatures';
    EcCellChargeControl: Result := 'Embedded controller battery charge control';
    EcCellKeyboardLeds: Result := 'Embedded controller keyboard backlight';
    EcCellLeds: Result := 'Embedded controller lights';
  else
    Result := 'Embedded controller USB-C ports';
  end;
end;

end.
