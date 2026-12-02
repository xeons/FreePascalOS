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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The FreePascalOS part of the generic dynlibs unit (rtl/inc/dynlibs.pas),
  which includes this file: TLibHandle, NilHandle, SharedSuffix ('so'),
  LoadLibrary, SafeLoadLibrary, GetProcedureAddress, GetProcAddress,
  UnloadLibrary, FreeLibrary and GetLoadErrorStr all go through System's
  dynamic library manager, which System installs itself when it starts
  (sysdl.inc: the kernel's loader, with the new libraries' initializers
  run before LoadLibrary returns). There is nothing left to set up.
}

procedure InitDynLibs;
begin
end;
