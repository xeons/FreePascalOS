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

  The register programming follows Linux's
  drivers/gpu/drm/i915/display/skl_universal_plane.c (skl_program_plane_arm,
  skl_plane_disable_arm, the format bits of skl_plane_ctl_format),
  intel_cursor.c (i9xx_cursor_update_arm) and intel_crtc.c (the vblank
  evasion of intel_pipe_update_start):

  Copyright 2020 Intel Corporation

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
  The first universal plane and the cursor of a pipe (docs/architecture/intel-graphics.md,
  "Display"). A plane's registers are double-buffered: they take effect
  at the vblank after PLANE_SURF (CURBASE for the cursor) is written,
  which is written last. Writing them just before a vblank could split
  an update over two frames, so the writes wait while the scan line is
  in the last 100 microseconds before the vblank (vblank evasion). What
  was written is waited for in PLANE_SURFLIVE before a commit counts as
  shown (PipeCommitLatched, the framework's CommitLatched).

  The plane keeps the firmware's size, position, DDB share and
  watermarks; only the surface, stride, offset, format and alpha change,
  which the watermarks of a same-sized linear 32-bit plane do not depend
  on.
}
unit Drivers.IntelPlanes;

{$mode objfpc}

interface

uses
  Graphics.Types,
  Drivers.IntelGpuState;

{ Whether the primary plane can show PixelFormat. }
function PrimaryFormatSupported(PixelFormat: LongWord): Boolean;
{ Shows Framebuffer (already checked) from source pixel (SourceX,
  SourceY); False if it could not be bound. }
function ShowPrimaryPlane(Gpu: PIntelGpu; Pipe: LongInt; Framebuffer: PKmsFramebuffer;
  SourceX, SourceY: LongWord): Boolean;
procedure HidePrimaryPlane(Gpu: PIntelGpu; Pipe: LongInt);
{ Plane 1 back on the firmware's framebuffer, as the firmware had it
  (its surface in the GGTT range kept for it, its stride, format and
  size; at the top left if the pipe was unscaled). False (the plane
  hidden) when the firmware's plane was off or tiled. }
function ShowFirmwarePlane(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
function ShowCursorPlane(Gpu: PIntelGpu; Pipe: LongInt; Framebuffer: PKmsFramebuffer; X, Y: LongInt): Boolean;
procedure HideCursorPlane(Gpu: PIntelGpu; Pipe: LongInt);
{ Whether the surfaces last written are being scanned. Dispatch level. }
function PipeCommitLatched(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
{ Whether the firmware left the cursor a DDB share and a watermark, so
  it can be turned on without reprogramming them. }
function CursorIsUsable(const Readout: TIntelPipeReadout): Boolean;

implementation

uses
  Abi.Graphics,
  Kernel.Clock,
  Debug.Output,
  Drivers.IntelMmio,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelPipeUnscale,
  Drivers.IntelBuffers;

const
  EvasionMicroseconds = 100;
  EvasionTimeoutNanoseconds = QWord(2) * 1000 * 1000;
  LinearStrideUnit = 64;
  CursorStrideBytes = 256;
  { A commit whose surface has not shown after this many vblanks counts
    as shown anyway, so a program waiting for its flip never hangs. }
  MaximumLatchWaits = 4;

function PrimaryFormatSupported(PixelFormat: LongWord): Boolean;
begin
  Result := (PixelFormat = DrmFormatXrgb8888) or (PixelFormat = DrmFormatArgb8888) or
    (PixelFormat = DrmFormatXbgr8888) or (PixelFormat = DrmFormatAbgr8888);
end;

{ PLANE_CTL's format bits and PLANE_COLOR_CTL's alpha bits for a format. }
procedure FormatBits(PixelFormat: LongWord; out Control, ColorAlpha: LongWord);
begin
  Control := LongWord(PlaneFormatXrgb8888) shl PlaneFormatShift;
  ColorAlpha := PlaneColorAlphaDisable;
  if (PixelFormat = DrmFormatXbgr8888) or (PixelFormat = DrmFormatAbgr8888) then
    Control := Control or PlaneOrderRgbx;
  if (PixelFormat = DrmFormatArgb8888) or (PixelFormat = DrmFormatAbgr8888) then
    ColorAlpha := PlaneColorAlphaPremultiplied;
end;

{ Waits while the pipe's scan line is in the last 100 microseconds before
  its vblank starts (at the line after the active ones). }
procedure EvadeVblank(Gpu: PIntelGpu; Pipe: LongInt);
var
  Mode: ^TDrmModeModeinfo;
  EvasionLines: LongWord;
  Line: LongWord;
  Deadline: QWord;
begin
  Mode := @Gpu^.Pipes[Pipe].Readout.Mode;
  if (Mode^.Htotal = 0) or (Mode^.Vdisplay = 0) then
    Exit;
  EvasionLines := LongWord(QWord(Mode^.Clock) * EvasionMicroseconds div (QWord(Mode^.Htotal) * 1000)) + 1;
  if EvasionLines >= Mode^.Vdisplay then
    Exit;
  Deadline := ClockNanoseconds + EvasionTimeoutNanoseconds;
  repeat
    Line := IntelRead32(Gpu^.Mmio, PipeRegister(PipeScanline, Pipe)) and PipeScanlineMask;
    if (Line < Mode^.Vdisplay - EvasionLines) or (Line >= Mode^.Vdisplay) then
      Exit;
  until ClockNanoseconds > Deadline;
end;

function ShowPrimaryPlane(Gpu: PIntelGpu; Pipe: LongInt; Framebuffer: PKmsFramebuffer;
  SourceX, SourceY: LongWord): Boolean;
var
  Readout: ^TIntelPipeReadout;
  Surface: QWord;
  Control: LongWord;
  ColorControl: LongWord;
  FormatControl: LongWord;
  FormatMask: LongWord;
  ColorAlpha: LongWord;
begin
  Readout := @Gpu^.Pipes[Pipe].Readout;
  Surface := BindBufferForScanout(Gpu, Framebuffer^.Buffers[0], IntelScanoutAlignment);
  if Surface = 0 then
    Exit(False);
  Surface := Surface + Framebuffer^.Offsets[0];
  FormatBits(Framebuffer^.PixelFormat, FormatControl, ColorAlpha);
  if Gpu^.Facts.DisplayVersion >= 11 then
    FormatMask := LongWord(PlaneFormatMask) shl PlaneFormatShift
  else
    FormatMask := LongWord(PlaneFormatSkylakeMask) shl PlaneFormatSkylakeShift;
  Control := Readout^.PlaneControl and not (FormatMask or PlaneOrderRgbx or
    (LongWord(PlaneTilingMask) shl PlaneTilingShift) or PlaneAsyncFlip or PlaneRotationMask or
    PlaneRenderDecompression);
  Control := Control or PlaneEnable or FormatControl;
  { skl_plane_ctl_alpha on display 9, glk_plane_color_ctl_alpha after. }
  if Gpu^.Facts.DisplayVersion < 10 then
    Control := (Control and not LongWord(PlaneControlAlphaMask)) or ColorAlpha;
  ColorControl := (Readout^.PlaneColorControl and not LongWord(PlaneColorAlphaMask)) or ColorAlpha;
  EvadeVblank(Gpu, Pipe);
  ApplyIntelPipeUnscale(Gpu, Pipe);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneStride, Pipe, 0), Framebuffer^.Pitches[0] div LinearStrideUnit);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneOffset, Pipe, 0), (SourceY shl 16) or SourceX);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlanePosition, Pipe, 0), 0);
  if Gpu^.Facts.DisplayVersion >= 10 then
    IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneColorControl, Pipe, 0), ColorControl);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneControl, Pipe, 0), Control);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneSurface, Pipe, 0), LongWord(Surface));
  Gpu^.Pipes[Pipe].ExpectedSurface := LongWord(Surface) and PlaneSurfaceAddressMask;
  Gpu^.Pipes[Pipe].LatchWaits := 0;
  Gpu^.Pipes[Pipe].PlaneOn := True;
  Result := True;
end;

procedure HidePrimaryPlane(Gpu: PIntelGpu; Pipe: LongInt);
begin
  EvadeVblank(Gpu, Pipe);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneControl, Pipe, 0), 0);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneSurface, Pipe, 0), 0);
  Gpu^.Pipes[Pipe].ExpectedSurface := 0;
  Gpu^.Pipes[Pipe].PlaneOn := False;
end;

function ShowFirmwarePlane(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
var
  Readout: ^TIntelPipeReadout;
  Width: LongWord;
  Height: LongWord;
begin
  Readout := @Gpu^.Pipes[Pipe].Readout;
  Width := Gpu^.Pipes[Pipe].FirmwarePlaneWidth;
  Height := Gpu^.Pipes[Pipe].FirmwarePlaneHeight;
  Result := Readout^.Lit and ((Readout^.PlaneControl and PlaneEnable) <> 0) and
    (((Readout^.PlaneControl shr PlaneTilingShift) and PlaneTilingMask) = 0) and (Width > 0) and (Height > 0) and
    (Readout^.PlaneStrideBytes >= LinearStrideUnit);
  if not Result then
  begin
    HidePrimaryPlane(Gpu, Pipe);
    Exit;
  end;
  EvadeVblank(Gpu, Pipe);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneStride, Pipe, 0), Readout^.PlaneStrideBytes div LinearStrideUnit);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneOffset, Pipe, 0), 0);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlanePosition, Pipe, 0), 0);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneSize, Pipe, 0), ((Height - 1) shl 16) or (Width - 1));
  if Gpu^.Facts.DisplayVersion >= 10 then
    IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneColorControl, Pipe, 0), Readout^.PlaneColorControl);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneControl, Pipe, 0), Readout^.PlaneControl);
  IntelWrite32(Gpu^.Mmio, PlaneRegister(PlaneSurface, Pipe, 0), Readout^.PlaneSurface);
  Gpu^.Pipes[Pipe].ExpectedSurface := Readout^.PlaneSurface and PlaneSurfaceAddressMask;
  Gpu^.Pipes[Pipe].LatchWaits := 0;
  Gpu^.Pipes[Pipe].PlaneOn := True;
end;

function CursorIsUsable(const Readout: TIntelPipeReadout): Boolean;
begin
  Result := (Readout.CursorBufferEnd > Readout.CursorBufferStart) and
    ((Readout.CursorWatermark0 and WatermarkEnable) <> 0);
end;

function CursorPositionValue(X, Y: LongInt): LongWord;
begin
  Result := 0;
  if X < 0 then
  begin
    Result := Result or CursorPositionXSign;
    X := -X;
  end;
  if Y < 0 then
  begin
    Result := Result or CursorPositionYSign;
    Y := -Y;
  end;
  Result := Result or (LongWord(X) and $7FFF) or ((LongWord(Y) and $7FFF) shl 16);
end;

function ShowCursorPlane(Gpu: PIntelGpu; Pipe: LongInt; Framebuffer: PKmsFramebuffer; X, Y: LongInt): Boolean;
var
  Base: QWord;
begin
  if Framebuffer^.Pitches[0] <> CursorStrideBytes then
    Exit(False);
  Base := BindBufferForScanout(Gpu, Framebuffer^.Buffers[0], IntelCursorAlignment);
  if Base = 0 then
    Exit(False);
  Base := Base + Framebuffer^.Offsets[0];
  IntelWrite32(Gpu^.Mmio, CursorRegister(CursorControl, Pipe), CursorMode64Argb);
  IntelWrite32(Gpu^.Mmio, CursorRegister(CursorPosition, Pipe), CursorPositionValue(X, Y));
  IntelWrite32(Gpu^.Mmio, CursorRegister(CursorBase, Pipe), LongWord(Base));
  Gpu^.Pipes[Pipe].ExpectedCursor := LongWord(Base);
  Gpu^.Pipes[Pipe].CursorOn := True;
  Result := True;
end;

procedure HideCursorPlane(Gpu: PIntelGpu; Pipe: LongInt);
begin
  IntelWrite32(Gpu^.Mmio, CursorRegister(CursorControl, Pipe), CursorModeDisabled);
  IntelWrite32(Gpu^.Mmio, CursorRegister(CursorBase, Pipe), 0);
  Gpu^.Pipes[Pipe].ExpectedCursor := 0;
  Gpu^.Pipes[Pipe].CursorOn := False;
end;

function PipeCommitLatched(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
var
  Expected: LongWord;
begin
  Expected := Gpu^.Pipes[Pipe].ExpectedSurface;
  Result := (Expected = 0) or
    ((IntelRead32(Gpu^.Mmio, PlaneRegister(PlaneSurfaceLive, Pipe, 0)) and PlaneSurfaceAddressMask) = Expected);
  if Result then
  begin
    Gpu^.Pipes[Pipe].LatchWaits := 0;
    Exit;
  end;
  Inc(Gpu^.Pipes[Pipe].LatchWaits);
  if Gpu^.Pipes[Pipe].LatchWaits < MaximumLatchWaits then
    Exit;
  if not Gpu^.Pipes[Pipe].LatchGiveUpLogged then
  begin
    Gpu^.Pipes[Pipe].LatchGiveUpLogged := True;
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite('pipe ');
    DebugWrite(PipeLetter(Pipe));
    DebugWriteLine(': PLANE_SURFLIVE never showed the new surface; flips count as shown at the vblank');
    DebugEndMessage;
  end;
  Gpu^.Pipes[Pipe].LatchWaits := 0;
  Result := True;
end;

end.
