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
  The host test's Sys.Information: no kernel, so no release
  (Devices.BootSets' RunningModuleIndexPath is then '').
}
unit Sys.Information;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls;

type
  TSystemInformation = TAbiSystemInformation;

function GetSystemInformation(out Information: TSystemInformation): LongInt;

implementation

function GetSystemInformation(out Information: TSystemInformation): LongInt;
begin
  Information := Default(TSystemInformation);
  Result := ErrorUnsupported;
end;

end.
