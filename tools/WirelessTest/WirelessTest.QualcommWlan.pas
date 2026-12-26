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
  ath11k after firmware ready against Linux: every record of
  QualcommWireless.HalDefinitions and QualcommWireless.WmiDefinitions
  (made by make-qualcomm-wlan.py) against gcc's sizes and offsets for
  Linux's headers (WirelessTest.QualcommWlanLayouts.inc).
}
unit WirelessTest.QualcommWlan;

{$mode objfpc}{$H+}

interface

procedure TestQualcommWlan;

implementation

uses
  SysUtils,
  TestChecks,
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions;

{$I WirelessTest.QualcommWlanLayouts.inc}

procedure TestQualcommWlan;
begin
  CheckAth11kWlanLayouts;
end;

end.
