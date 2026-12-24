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
  intel_modeset_setup.c (intel_sanitize_crtc), skl_universal_plane.c
  (skl_plane_disable_arm), intel_cursor.c (i9xx_cursor_disable_arm) and
  intel_color.c (skl_color_commit_arm):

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
  intel_sanitize_crtc for the Gen9 LP pipes the firmware left lit
  (docs/architecture/intel-graphics-gen9.md, "Display takeover"): every
  sprite plane it left on is turned off with its watermarks and DDB
  share cleared (what the first commit gives a plane that is off), a
  cursor it left on is turned off, and the background colour is made
  black. The primary plane stays as it is.
}
unit Drivers.IntelGen9Sanitize;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Logged when it turned something off. }
procedure SanitizeGen9FirmwarePipes(Gpu: PIntelGpu);

implementation

uses
  Debug.Output,
  Drivers.IntelMmio,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelGen9State,
  Drivers.IntelGen9Watermarks,
  Drivers.IntelGen9Sprites;

const
  { PLANE_NV12_BUF_CFG (display 9 and 10) and SKL_BOTTOM_COLOR. }
  PlaneNv12BufferConfiguration = $70278;
  SkylakeBottomColor = $70034;

{ skl_plane_disable_arm, with the plane's watermarks as a plane that is
  off has them. }
procedure DisablePlane(Gpu: PIntelGpu; Pipe, Plane: LongInt);
var
  Level: LongInt;
begin
  for Level := 0 to Gen9WatermarkLevels - 1 do
    IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneWatermark0, Pipe, Plane) + LongWord(Level) * 4, 0);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneWatermarkTransition, Pipe, Plane), 0);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneBufferConfiguration, Pipe, Plane), 0);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneNv12BufferConfiguration, Pipe, Plane), 0);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneControl, Pipe, Plane), 0);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneSurface, Pipe, Plane), 0);
end;

procedure SanitizeGen9FirmwarePipes(Gpu: PIntelGpu);
var
  Pipe: LongInt;
  Plane: LongInt;
  Disabled: LongInt;
  Cursor: Boolean;
begin
  for Pipe := 0 to Gen9Pipes - 1 do
  begin
    if not Gpu^.Pipes[Pipe].Readout.Lit then
      Continue;
    Disabled := 0;
    for Plane := 1 to Gen9SpriteCount(Gpu^.Facts.DisplayVersion, Pipe) do
      if (IntelRead32(Gpu^.Mmio, PlaneRegister(PlaneControl, Pipe, Plane)) and PlaneEnable) <> 0 then
      begin
        DisablePlane(Gpu, Pipe, Plane);
        Inc(Disabled);
      end;
    { i9xx_cursor_disable_arm: CURCNTR, CURPOS, then CURBASE arms it. }
    Cursor := not Gpu^.Pipes[Pipe].CursorOn and
      ((IntelRead32(Gpu^.Mmio, CursorRegister(CursorControl, Pipe)) and CursorModeMask) <> CursorModeDisabled);
    if Cursor then
    begin
      IntelWrite32(Gpu^.Mmio, CursorRegister(CursorControl, Pipe), CursorModeDisabled);
      IntelWrite32(Gpu^.Mmio, CursorRegister(CursorPosition, Pipe), 0);
      IntelWrite32(Gpu^.Mmio, CursorRegister(CursorBase, Pipe), 0);
    end;
    IntelWrite32(Gpu^.Mmio, PipeRegister(SkylakeBottomColor, Pipe),
      Gen9SanitizedBottomColor(IntelRead32(Gpu^.Mmio, PipeRegister(SkylakeBottomColor, Pipe))));
    if (Disabled = 0) and not Cursor then
      Continue;
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite('pipe ');
    DebugWrite(PipeLetter(Pipe));
    DebugWrite(': the firmware''s ');
    DebugWriteDecimal(Disabled);
    DebugWrite(' sprite planes');
    if Cursor then
      DebugWrite(' and cursor');
    DebugWriteLine(' turned off (intel_sanitize_crtc)');
    DebugEndMessage;
  end;
end;

end.
