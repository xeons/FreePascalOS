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

{ The system's version, in one place: the kernel's start message, the
  release the system information call reports (uname -r), and the name
  of the release images (the Makefile reads SystemVersionText from here).
  The minor number moves once a milestone (docs/architecture/versions.md
  lists them), the patch number between them; 1.0 is kept for the first
  release that installs on, and is checked against, real machines. }
unit SystemVersion;

interface

const
  SystemVersionMajor = 0;
  SystemVersionMinor = 26;
  SystemVersionPatch = 0;
  SystemVersionText = '0.26.0';

implementation

end.
