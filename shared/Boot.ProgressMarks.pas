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
  Boot progress marks: small white squares along the bottom of the
  screen, one per step between the loader's "Starting kernel..." and
  the kernel's first line of text. Until the kernel's console and
  fault handlers are in place nothing else can tell where a machine
  stopped: a fault there goes to the firmware's handlers, which on
  most laptops just hang. The number of squares on a frozen screen is
  the last step reached:

    1  the loader drew into the framebuffer itself (if this one is
       missing, the framebuffer the firmware named is not the screen)
    2  the loader left the firmware's boot services
    3  the kernel entry point ran
    4  the kernel's debug output is set up
    5  the boot information was checked and the options read; next the
       kernel's console starts, clears the screen and writes its banner

  Drawing needs nothing but the framebuffer: no memory, no locks.
}
unit Boot.ProgressMarks;

{$mode objfpc}{$H-}

interface

uses
  Boot.Information;

const
  BootMarkLoaderDrew = 1;
  BootMarkLeftFirmware = 2;
  BootMarkKernelEntry = 3;
  BootMarkDebugOutput = 4;
  BootMarkOptionsRead = 5;

{ Draws square number Mark (1 the leftmost) on the framebuffer whose
  first pixel is at Pixels. Does nothing without a framebuffer. }
procedure DrawBootMark(const Framebuffer: TFramebufferInformation; Pixels: PByte;
  Mark: LongWord);

implementation

procedure DrawBootMark(const Framebuffer: TFramebufferInformation; Pixels: PByte;
  Mark: LongWord);
var
  Size: LongWord;
  Left: LongWord;
  Top: LongWord;
  Row: LongWord;
  Column: LongWord;
  BytesPerPixel: LongWord;
  Line: PByte;
begin
  if (Pixels = nil) or (Mark = 0) or (Framebuffer.Width < 64) or (Framebuffer.Height < 64) then
    Exit;
  Size := Framebuffer.Width div 80;
  if Size < 8 then
    Size := 8;
  Left := Size + (Mark - 1) * (Size + Size div 2);
  Top := Framebuffer.Height - 2 * Size;
  if Left + Size > Framebuffer.Width then
    Exit;
  if Framebuffer.PixelFormat = PixelFormatRedGreenBlue565 then
    BytesPerPixel := 2
  else
    BytesPerPixel := 4;

  for Row := Top to Top + Size - 1 do { unsigned-loop: Size is at least 8 }
  begin
    Line := Pixels + (QWord(Row) * Framebuffer.PixelsPerScanLine + Left) * BytesPerPixel;
    for Column := 0 to Size - 1 do { unsigned-loop: Size is at least 8 }
      if BytesPerPixel = 2 then
        PWord(Line + Column * 2)^ := $FFFF
      else
        PLongWord(Line + Column * 4)^ := $00FFFFFF;
  end;
end;

end.
