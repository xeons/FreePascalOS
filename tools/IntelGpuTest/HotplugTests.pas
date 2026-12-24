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
  The hotplug pulses (Drivers.IntelHotplugPulses) against Linux 7.3.7's
  intel_hpd_irq_storm_detect and intel_dp_short_pulse.
}
unit HotplugTests;

{$mode objfpc}

interface

procedure RunHotplugTests;

implementation

uses
  Drivers.IntelHotplugPulses,
  IntelTestSupport;

procedure RunStormChecks;
var
  Count: LongWord;
  Start: QWord;
  Pulse: LongInt;
  Storm: Boolean;
  StormAt: LongInt;
begin
  Count := 0;
  Start := 0;
  Check(not CountHotplugStorm(Count, Start, 5000, False), 'a short pulse never counts (short storms off with DP MST)');
  CheckNumber(Count, 0, 'and adds nothing');
  StormAt := -1;
  for Pulse := 1 to 10 do
  begin
    Storm := CountHotplugStorm(Count, Start, 5000 + QWord(Pulse) * 1000000, True);
    if Storm and (StormAt < 0) then
      StormAt := Pulse;
  end;
  CheckNumber(StormAt, 6, 'the sixth long pulse in a second is a storm (60 > 50)');
  Count := 0;
  Start := 0;
  Check(not CountHotplugStorm(Count, Start, 1000000000, True), 'one long pulse');
  for Pulse := 1 to 5 do
    CountHotplugStorm(Count, Start, 1000000000 + QWord(Pulse) * 300000000, True);
  CheckNumber(Count, 10, 'a pulse more than 1000 ms after its period began starts a new count');
end;

procedure RunShortPulseChecks;
var
  Esi: array[0..3] of Byte;
  Reprobe: Boolean;
begin
  CheckNumber(DpSinkCountOf($81), $41, 'DP_GET_SINK_COUNT: bit 7 to bit 6, bits 0-5 kept');
  Esi[0] := 1;
  Esi[1] := $FF;
  Esi[2] := 0;
  Esi[3] := $FF;
  DecodeDpShortPulse(Esi, 1, Reprobe);
  CheckNumber(Esi[1], $46, 'the device service vector masked to the SST bits');
  CheckNumber(Esi[3], $3B, 'the link service vector masked to the SST bits');
  Check(Reprobe, 'RX_CAP_CHANGED asks for a detection');
  Esi[0] := 1;
  Esi[1] := 0;
  Esi[3] := 0;
  DecodeDpShortPulse(Esi, 1, Reprobe);
  Check(not Reprobe, 'the same sink count, no vector bits: no detection');
  CheckNumber(Esi[3], LinkStatusChanged, 'but the link status is checked (forced, as for DPCD < 1.2)');
  Esi[0] := 0;
  DecodeDpShortPulse(Esi, 1, Reprobe);
  Check(Reprobe, 'a changed sink count asks for a detection');
  Esi[0] := 0;
  Esi[3] := 0;
  DecodeDpShortPulse(Esi, -1, Reprobe);
  Check(not Reprobe, 'no sink count kept: not compared');
end;

procedure RunHotplugTests;
begin
  RunStormChecks;
  RunShortPulseChecks;
end;

end.
