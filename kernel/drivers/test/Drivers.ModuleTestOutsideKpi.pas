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
  A test module that calls a kernel routine outside the KPI (the
  initial program's start, Processes.Init): the loader must refuse it,
  naming the unit, as kpi-check refuses such a driver at build time.
  The routine is named by its symbol, not through a uses clause, as a
  module built against another kernel's interface would name it.
}
unit Drivers.ModuleTestOutsideKpi;

{$mode objfpc}

interface

procedure StartOutsideKpiTest;

implementation

function RunInitialProgram: LongInt; external name 'PROCESSES.INIT_$$_RUNINITIALPROGRAM$$LONGINT';

procedure StartOutsideKpiTest;
begin
  RunInitialProgram;
end;

end.
