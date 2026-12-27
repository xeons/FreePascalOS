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
  Corrected error storms, as Linux tracks them
  (arch/x86/kernel/cpu/mce/threshold.c, mce_track_storm): each bank keeps
  a 64-bit history, one bit per second, set when a look at the bank found
  a corrected error. Five in the history start a storm: the bank's
  interrupt is turned down (Intel: the CMCI threshold to 32749; AMD: the
  threshold interrupt off) and the bank is polled once a second instead;
  thirty seconds of polls without one end it. Plain Pascal (host test).
}
unit Kernel.Arch.MachineCheckStorms;

{$mode objfpc}

interface

const
  StormBeginThreshold = 5;
  StormEndQuietPolls = 30;
  NanosecondsPerSecond = QWord(1000000000);

type
  TStormHistory = record
    History: QWord;
    LastLook: QWord;
    InStorm: Boolean;
  end;

  TStormChange = (StormUnchanged, StormBegan, StormEnded);

{ A look at the bank at Now (ClockNanoseconds); Corrected if it held a
  corrected error. }
function TrackStorm(var Storm: TStormHistory; Now: QWord; Corrected: Boolean): TStormChange;

implementation

function CountBits(Value: QWord): LongWord;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Value := Value and (Value - 1);
    Inc(Result);
  end;
end;

function TrackStorm(var Storm: TStormHistory; Now: QWord; Corrected: Boolean): TStormChange;
var
  Shift: QWord;
  History: QWord;
begin
  Result := StormUnchanged;
  Shift := 1;
  { Outside a storm the bank is looked at when it interrupts: shift by
    the seconds since the last look. }
  if not Storm.InStorm then
  begin
    if Now >= Storm.LastLook then
      Shift := (Now - Storm.LastLook + NanosecondsPerSecond) div NanosecondsPerSecond
    else
      Shift := 64;
  end;
  History := 0;
  if Shift < 64 then
    History := Storm.History shl Shift;
  Storm.LastLook := Now;
  if Corrected then
    History := History or 1;
  Storm.History := History;
  if Storm.InStorm then
  begin
    if (History and ((QWord(1) shl StormEndQuietPolls) - 1)) = 0 then
    begin
      Storm.InStorm := False;
      Storm.History := 0;
      Result := StormEnded;
    end;
  end
  else if CountBits(History) >= StormBeginThreshold then
  begin
    Storm.InStorm := True;
    Result := StormBegan;
  end;
end;

end.
