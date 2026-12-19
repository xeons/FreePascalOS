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
  Whether this boot keeps a boot log, and how many (Io.BootLogFile):

    bootlog=off   no file
    bootlog=N     keep the logs of the last N boots (default 10)

  The test runs (test-exit) keep none unless bootlog= asks. Apart, so
  that Io.LiveMedium can ask before the volumes are mounted: a live
  system keeps its logs on the medium's EFI system partition.
}
unit Io.BootLogOptions;

{$mode objfpc}

interface

const
  DefaultKeptBootLogs = 10;
  MaximumKeptBootLogs = 1000;

{ True if the options ask for a boot log; KeptLogs is how many to keep. }
function BootLogIsWanted(out KeptLogs: QWord): Boolean;

implementation

uses
  Runtime.Text,
  Kernel.Options;

const
  OptionBootLog = 'bootlog';

function BootLogIsWanted(out KeptLogs: QWord): Boolean;
var
  Value: array[0..15] of Char;
  Number: QWord;
begin
  KeptLogs := DefaultKeptBootLogs;
  if not GetKernelOptionValue(OptionBootLog, @Value[0], SizeOf(Value)) then
    Exit(not KernelOptionIsSet(OptionTestExit));
  if TextIsEqual(@Value[0], 'off') or TextIsEqual(@Value[0], '0') then
    Exit(False);
  if GetKernelOptionNumber(OptionBootLog, Number) and (Number > 0) then
  begin
    KeptLogs := Number;
    if KeptLogs > MaximumKeptBootLogs then
      KeptLogs := MaximumKeptBootLogs;
  end;
  Result := True;
end;

end.
