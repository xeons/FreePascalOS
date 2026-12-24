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
  A display's settings (Drivers.DisplayDevice, Drivers.DisplayHolds): its
  physical size and DPI, its list of modes, and setting one - through
  its driver, which a display without one (held while its driver stops)
  does not have.

  The DPI follows the mode: the display's physical width (from its EDID)
  against the mode's width in pixels; else 96. The kernel option dpi=N
  gives the first display's DPI at its boot mode instead (other modes
  have it in proportion to their width). The scale is the DPI against
  96, to the nearest quarter, at least 100%.
}
unit Drivers.DisplaySettings;

{$mode objfpc}

interface

uses
  Drivers.DisplayRecords;

procedure ChoosePhysicalSize(Display: PDisplay);
procedure ChooseDpi(Display: PDisplay);
procedure ReadDpiOption(Display: PDisplay);
procedure ListModes(Display: PDisplay);
{ Sets Width x Height through the display's driver: an Error* code
  (ErrorNoDevice while it has none). }
function SetMode(Display: PDisplay; Width, Height: LongWord): LongInt;
{ Width x Height is in its list of modes. }
function DisplayModeIsAvailable(Display: PDisplay; Width, Height: LongWord): Boolean;
{ The mode it had when it was opened, set again. }
procedure GiveBackOpenedMode(Display: PDisplay);

implementation

uses
  Abi.SystemCalls,
  Kernel.Options,
  Drivers.Edid,
  Drivers.DisplayModes;

const
  MinimumDpi = 48;
  MaximumDpi = 960;
  ScaleStepPercent = 25;

procedure ChoosePhysicalSize(Display: PDisplay);
var
  Size: TEdidSize;
begin
  if not Display^.Adapter.HasEdid or not ParseEdid(@Display^.Adapter.Edid[0], Size) then
    Exit;
  Display^.WidthMillimetres := Size.WidthMillimetres;
  Display^.HeightMillimetres := Size.HeightMillimetres;
end;

procedure ChooseDpi(Display: PDisplay);
var
  Width: QWord;
begin
  Width := Display^.Adapter.Width;
  Display^.Dpi := DisplayBaseDpi;
  if Display^.OptionDpi > 0 then
    Display^.Dpi := LongWord((QWord(Display^.OptionDpi) * Width + Display^.BootWidth div 2) div Display^.BootWidth)
  else if Display^.WidthMillimetres > 0 then
    { Pixels per millimetre times 25.4, rounded. }
    Display^.Dpi := LongWord((Width * 254 + QWord(Display^.WidthMillimetres) * 5) div
      (QWord(Display^.WidthMillimetres) * 10));
  if (Display^.Dpi < MinimumDpi) or (Display^.Dpi > MaximumDpi) then
    Display^.Dpi := DisplayBaseDpi;
  Display^.ScalePercent := (Display^.Dpi * 100 + DisplayBaseDpi * ScaleStepPercent div 2) div
    (DisplayBaseDpi * ScaleStepPercent) * ScaleStepPercent;
  if Display^.ScalePercent < 100 then
    Display^.ScalePercent := 100;
end;

procedure ReadDpiOption(Display: PDisplay);
var
  Number: QWord;
begin
  Display^.BootWidth := Display^.Adapter.Width;
  if (Display^.Number = 0) and GetKernelOptionNumber('dpi', Number) and (Number >= MinimumDpi) and
     (Number <= MaximumDpi) then
    Display^.OptionDpi := LongWord(Number);
end;

procedure ListModes(Display: PDisplay);
var
  Limits: TDisplayModeLimits;
begin
  Limits.MaximumWidth := Display^.Adapter.MaximumWidth;
  Limits.MaximumHeight := Display^.Adapter.MaximumHeight;
  Limits.FramebufferBytes := Display^.Adapter.FramebufferBytes;
  BeginModeList(Display^.Modes, Limits);
  if Display^.Adapter.SetMode <> nil then
  begin
    if Display^.Adapter.HasEdid then
      AddEdidModes(@Display^.Adapter.Edid[0], Display^.Modes);
    AddCommonDisplayModes(Display^.Modes);
  end;
  AddCurrentDisplayMode(Display^.Modes, Display^.Adapter.Width, Display^.Adapter.Height);
  SortDisplayModes(Display^.Modes);
end;

function SetMode(Display: PDisplay; Width, Height: LongWord): LongInt;
var
  Pitch: QWord;
  Taken: Boolean;
begin
  if (Width = Display^.Adapter.Width) and (Height = Display^.Adapter.Height) then
    Exit(ErrorNone);
  if Display^.Adapter.SetMode = nil then
    Exit(ErrorUnsupported);
  if not DisplayModeIsListed(Display^.Modes, Width, Height) then
    Exit(ErrorInvalidArgument);
  if not EnterDisplayDriver(Display) then
    Exit(ErrorNoDevice);
  Taken := Display^.Adapter.SetMode(@Display^.Adapter, Width, Height, Pitch);
  LeaveDisplayDriver(Display);
  if not Taken then
    Exit(ErrorIo);
  Display^.Adapter.Width := Width;
  Display^.Adapter.Height := Height;
  Display^.Adapter.Pitch := Pitch;
  ChooseDpi(Display);
  Result := ErrorNone;
end;

procedure GiveBackOpenedMode(Display: PDisplay);
begin
  if Display <> nil then
    SetMode(Display, Display^.OpenedWidth, Display^.OpenedHeight);
end;

function DisplayModeIsAvailable(Display: PDisplay; Width, Height: LongWord): Boolean;
begin
  Result := DisplayModeIsListed(Display^.Modes, Width, Height);
end;

end.
