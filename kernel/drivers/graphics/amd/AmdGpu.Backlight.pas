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
  The AMD driver's panel backlight as the system's (Io.Backlight, ahead
  of ACPI's video output): once the display stage has found the eDP
  panel (AmdGpu.Panel), its brightness through the DPCD ("amd-dpcd")
  when the panel takes it so, else through DMCUB's ABM on the PWM pin
  ("amd-abm") when the firmware left DMCUB running. With amdgpu.stage
  below the display stage (the default on laptops) the driver never
  gets here and ACPI's backlight, if any, is the one used.
}
unit AmdGpu.Backlight;

{$mode objfpc}

interface

uses
  AmdGpu.Device;

{ Offers the panel's backlight, if the driver can set it. }
procedure RegisterAmdBacklight(Gpu: PAmdGpu);
{ Withdraws it (backlight_device_unregister): ACPI's takes over. }
procedure UnregisterAmdBacklight(Gpu: PAmdGpu);

implementation

uses
  Abi.SystemCalls,
  BacklightLevels,
  Io.Backlight,
  AmdGpu.Log,
  AmdGpu.DpMessages,
  AmdGpu.Dmcub,
  AmdGpu.Panel;

function SetPanelLevel(Context: Pointer; Level: LongWord): Boolean;
begin
  Result := SetAmdPanelBrightness(PAmdGpu(Context), SixteenBitLevelOf(Level));
end;

procedure RegisterAmdBacklight(Gpu: PAmdGpu);
var
  Backlight: TEdpBacklightCaps;
begin
  if Gpu^.PanelSink < 0 then
    Exit;
  ParseEdpBacklightCaps(@Gpu^.Sinks[Gpu^.PanelSink].EdpCaps[0], Backlight);
  { The level now is not read back: the panel is taken as full, and the
    system settings service gives the kept level after start. }
  if Backlight.AuxBrightness then
    RegisterBacklight('amd-dpcd', BacklightPriorityNative, 0, BacklightLevelScale, @SetPanelLevel, Gpu)
  else if OpenAmdDmcub(Gpu) then
    RegisterBacklight('amd-abm', BacklightPriorityNative, 0, BacklightLevelScale, @SetPanelLevel, Gpu)
  else
    AmdLog(Gpu, 'backlight: the panel takes no DPCD brightness and DMCUB is not running: left to ACPI');
end;

procedure UnregisterAmdBacklight(Gpu: PAmdGpu);
begin
  UnregisterBacklight(@SetPanelLevel, Gpu);
end;

end.
