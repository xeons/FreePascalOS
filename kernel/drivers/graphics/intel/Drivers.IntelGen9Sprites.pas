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

  The sanitizing follows Linux's drivers/gpu/drm/i915/display/
  intel_modeset_setup.c (intel_sanitize_crtc), intel_display_device.c
  (the Broxton and Gemini Lake sprite counts) and intel_color.c
  (skl_color_commit_arm):

  Copyright 2006-2023 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}
{
  What a lit pipe the firmware left is cleaned of before it is taken
  over (pure: tested on the host): the universal planes above the
  primary the driver offers (Broxton two on pipes A and B and one on C,
  the topmost kept back for the cursor; Gemini Lake three on each) and
  the background colour (SKL_BOTTOM_COLOR's colour made black, its gamma
  and CSC enables kept).
}
unit Drivers.IntelGen9Sprites;

{$mode objfpc}

interface

const
  SkylakeBottomColorGammaEnable = LongWord(1) shl 31;
  SkylakeBottomColorCscEnable = LongWord(1) shl 30;

{ num_sprites[pipe] for display 9 LP (Broxton) and 10 (Gemini Lake). }
function Gen9SpriteCount(DisplayVersion, Pipe: LongInt): LongInt;
{ skl_color_commit_arm with the default background colour (black). }
function Gen9SanitizedBottomColor(Value: LongWord): LongWord;

implementation

function Gen9SpriteCount(DisplayVersion, Pipe: LongInt): LongInt;
begin
  if DisplayVersion >= 10 then
    Exit(3);
  if Pipe = 2 then
    Result := 1
  else
    Result := 2;
end;

function Gen9SanitizedBottomColor(Value: LongWord): LongWord;
begin
  Result := Value and (SkylakeBottomColorGammaEnable or SkylakeBottomColorCscEnable);
end;

end.
