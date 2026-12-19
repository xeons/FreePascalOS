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

  The register encodings follow Linux's
  drivers/gpu/drm/i915/display/intel_display.c (intel_get_transcoder_timings,
  intel_get_pipe_src_size) and intel_dp.c (the link M/N):

  Copyright 2006-2007 Intel Corporation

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
  A transcoder's timing registers as a KMS mode, and back (docs/architecture/intel-graphics.md,
  "Display takeover"). Each register holds two fields minus one: TRANS_HTOTAL
  the total (31:16) and the active pixels (15:0), TRANS_HSYNC the sync's
  end (31:16) and start (15:0), the same for the vertical ones; PIPESRC the
  pipe's source width (31:16) and height (15:0), each minus one. The pixel
  clock is not in these registers: it is given (from the EDID, the VBT,
  the link M/N or a measured refresh rate). Pure: tested on the host.
}
unit Drivers.IntelModeTimings;

{$mode objfpc}

interface

uses
  Abi.Graphics;

type
  TIntelTimingRegisters = record
    Htotal: LongWord;
    Hblank: LongWord;
    Hsync: LongWord;
    Vtotal: LongWord;
    Vblank: LongWord;
    Vsync: LongWord;
    PipeSource: LongWord;
  end;

{ The mode of Registers at ClockKilohertz, with the sync polarities of a
  DDI function control value (DdiFunction); named WIDTHxHEIGHT. }
procedure TimingRegistersToMode(const Registers: TIntelTimingRegisters; DdiFunction: LongWord;
  ClockKilohertz: LongWord; out Mode: TDrmModeModeinfo);
{ The registers that make Mode (the pipe source its active size). }
procedure ModeToTimingRegisters(const Mode: TDrmModeModeinfo; out Registers: TIntelTimingRegisters);
{ The pipe source size of PIPESRC. }
procedure DecodePipeSource(PipeSource: LongWord; out Width, Height: LongWord);
{ The pixel clock of a mode whose frames come FramesPerSecondMilli/1000
  times a second. }
function ClockFromRefresh(Htotal, Vtotal: LongWord; RefreshMillihertz: QWord): LongWord;
{ The pixel clock of a DP link: LinkClockKilohertz (the symbol clock of
  one lane: 162000 for 1.62 Gbit/s ... as the link rate in kHz) times
  LinkM / LinkN, as Linux's intel_dotclock_calculate. 0 when N is 0. }
function ClockFromLinkMn(LinkClockKilohertz, LinkM, LinkN: LongWord): LongWord;
{ The refresh rate in Hz of Mode, rounded (DRM's drm_mode_vrefresh). }
function ModeRefreshHertz(const Mode: TDrmModeModeinfo): LongWord;

implementation

uses
  Runtime.Memory,
  Drivers.IntelDisplayRegisters;

function LowField(Value: LongWord): LongWord;
begin
  Result := (Value and $FFFF) + 1;
end;

function HighField(Value: LongWord): LongWord;
begin
  Result := ((Value shr 16) and $FFFF) + 1;
end;

function PackFields(High, Low: LongWord): LongWord;
begin
  Result := ((High - 1) shl 16) or (Low - 1);
end;

procedure WriteDecimal(Value: LongWord; var Text: array of Char; var Position: LongInt);
var
  Digits: array[0..9] of Char;
  Count: LongInt;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  while (Count > 0) and (Position < High(Text)) do
  begin
    Dec(Count);
    Text[Position] := Digits[Count];
    Inc(Position);
  end;
end;

procedure NameMode(var Mode: TDrmModeModeinfo);
var
  Position: LongInt;
begin
  ZeroMemory(@Mode.Name[0], SizeOf(Mode.Name));
  Position := 0;
  WriteDecimal(Mode.Hdisplay, Mode.Name, Position);
  Mode.Name[Position] := 'x';
  Inc(Position);
  WriteDecimal(Mode.Vdisplay, Mode.Name, Position);
end;

function ModeRefreshHertz(const Mode: TDrmModeModeinfo): LongWord;
var
  PixelsPerFrame: QWord;
begin
  PixelsPerFrame := QWord(Mode.Htotal) * Mode.Vtotal;
  if PixelsPerFrame = 0 then
    Exit(0);
  Result := LongWord((QWord(Mode.Clock) * 1000 + PixelsPerFrame div 2) div PixelsPerFrame);
end;

procedure TimingRegistersToMode(const Registers: TIntelTimingRegisters; DdiFunction: LongWord;
  ClockKilohertz: LongWord; out Mode: TDrmModeModeinfo);
begin
  ZeroMemory(@Mode, SizeOf(Mode));
  Mode.Clock := ClockKilohertz;
  Mode.Hdisplay := LowField(Registers.Htotal);
  Mode.Htotal := HighField(Registers.Htotal);
  Mode.HsyncStart := LowField(Registers.Hsync);
  Mode.HsyncEnd := HighField(Registers.Hsync);
  Mode.Vdisplay := LowField(Registers.Vtotal);
  Mode.Vtotal := HighField(Registers.Vtotal);
  Mode.VsyncStart := LowField(Registers.Vsync);
  Mode.VsyncEnd := HighField(Registers.Vsync);
  if (DdiFunction and DdiFunctionPositiveHsync) <> 0 then
    Mode.Flags := Mode.Flags or DrmModeFlagPhsync
  else
    Mode.Flags := Mode.Flags or DrmModeFlagNhsync;
  if (DdiFunction and DdiFunctionPositiveVsync) <> 0 then
    Mode.Flags := Mode.Flags or DrmModeFlagPvsync
  else
    Mode.Flags := Mode.Flags or DrmModeFlagNvsync;
  Mode.Vrefresh := ModeRefreshHertz(Mode);
  Mode.ModeType := DrmModeTypeDriver;
  NameMode(Mode);
end;

procedure ModeToTimingRegisters(const Mode: TDrmModeModeinfo; out Registers: TIntelTimingRegisters);
begin
  Registers.Htotal := PackFields(Mode.Htotal, Mode.Hdisplay);
  Registers.Hblank := PackFields(Mode.Htotal, Mode.Hdisplay);
  Registers.Hsync := PackFields(Mode.HsyncEnd, Mode.HsyncStart);
  Registers.Vtotal := PackFields(Mode.Vtotal, Mode.Vdisplay);
  Registers.Vblank := PackFields(Mode.Vtotal, Mode.Vdisplay);
  Registers.Vsync := PackFields(Mode.VsyncEnd, Mode.VsyncStart);
  Registers.PipeSource := PackFields(Mode.Hdisplay, Mode.Vdisplay);
end;

procedure DecodePipeSource(PipeSource: LongWord; out Width, Height: LongWord);
begin
  Width := HighField(PipeSource);
  Height := LowField(PipeSource);
end;

function ClockFromRefresh(Htotal, Vtotal: LongWord; RefreshMillihertz: QWord): LongWord;
begin
  { pixels a frame * frames a second / 1000 (kHz), the millihertz making
    another 1000. }
  Result := LongWord((QWord(Htotal) * Vtotal * RefreshMillihertz + 500000) div 1000000);
end;

function ClockFromLinkMn(LinkClockKilohertz, LinkM, LinkN: LongWord): LongWord;
begin
  if LinkN = 0 then
    Exit(0);
  Result := LongWord((QWord(LinkClockKilohertz) * (LinkM and LinkMnValueMask) + (LinkN and LinkMnValueMask) div 2) div
    (LinkN and LinkMnValueMask));
end;

end.
