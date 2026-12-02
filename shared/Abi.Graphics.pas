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
  The graphics devices' interface (docs/Graphics.md): Linux's DRM ioctls,
  records and constants (Abi.Graphics.inc, Abi.GraphicsModes.inc), the
  virtio GPU's own (Abi.GraphicsVirtio.inc), the i915 driver's
  (Abi.GraphicsIntel.inc) and this system's additions
  (Abi.GraphicsSystem.inc). The C headers <freepascalos/drm/*.h> are
  generated from the include files.

  Compiled into the kernel and libsystem: only explicitly sized types.
}
unit Abi.Graphics;

{$mode objfpc}

interface

{$include Abi.Graphics.inc}
{$include Abi.GraphicsModes.inc}
{$include Abi.GraphicsVirtio.inc}
{$include Abi.GraphicsIntel.inc}
{$include Abi.GraphicsSystem.inc}

implementation

end.
