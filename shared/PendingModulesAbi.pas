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
  PENDING ABI: the kernel's copy of PendingModulesAbi.inc (the module
  unloading additions to Abi.Devices.inc), until they are applied there;
  then the commit marked "ABI-DEPENDENT" removes this unit and its uses.
}
unit PendingModulesAbi;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

{$include PendingModulesAbi.inc}

implementation

end.
