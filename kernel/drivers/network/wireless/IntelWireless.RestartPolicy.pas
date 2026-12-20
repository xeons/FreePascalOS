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
  How often the Intel driver restarts the firmware by itself after a
  firmware error (iwlwifi's restart work, iwl_mvm_nic_restart, which
  gives up after IWL_MAX_INIT_RETRY in a row): at most RestartLimit
  restarts; a firmware that has run RestartQuietMilliseconds since the
  last one earns the full count back. Beyond that the adapter stays off
  until the radio is turned off and on again (which also resets the
  count). Pure.
}
unit IntelWireless.RestartPolicy;

{$mode objfpc}

interface

const
  RestartLimit = 3;
  RestartQuietMilliseconds = 5 * 60 * 1000;

type
  TRestartBudget = record
    Count: Integer;
    LastRestart: QWord;
  end;

procedure ResetRestartBudget(out Budget: TRestartBudget);
{ Whether a restart at Now is allowed; counts it when it is. }
function TakeRestart(var Budget: TRestartBudget; Now: QWord): Boolean;

implementation

procedure ResetRestartBudget(out Budget: TRestartBudget);
begin
  Budget.Count := 0;
  Budget.LastRestart := 0;
end;

function TakeRestart(var Budget: TRestartBudget; Now: QWord): Boolean;
begin
  if (Budget.Count > 0) and (Now >= Budget.LastRestart + RestartQuietMilliseconds) then
    Budget.Count := 0;
  Result := Budget.Count < RestartLimit;
  if not Result then
    Exit;
  Inc(Budget.Count);
  Budget.LastRestart := Now;
end;

end.
