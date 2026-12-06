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
  Where the system calls find the simulated radio (Drivers.SimulatedRadio)
  when it runs: the requests of its access points and their event queue.
  Without the simradio boot option both stay nil and the simulator's
  requests fail with ErrorNoDevice.
}
unit Wireless.SimulatorHooks;

{$mode objfpc}

interface

uses
  Wireless.EventQueues;

type
  TSimulatorRequest = function(Operation: LongWord; Argument: QWord; Data: Pointer; Length: QWord): Int64;

var
  SimulatorRequest: TSimulatorRequest = nil;
  SimulatorEvents: PWirelessEventQueue = nil;

implementation

end.
