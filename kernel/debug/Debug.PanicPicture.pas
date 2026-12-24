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
  The panic screen's picture: a little daemon with horns, a grin, a
  pitchfork and a pointed tail, standing to the left of the text (an
  original drawing in the spirit of the BSD daemon, not a copy of it).
  24 by 28 cells scaled to the screen; the console's text is moved to its
  right. It is drawn straight into the framebuffer with rectangles, so it
  is safe on the panic path (no heap, no locks).
}
unit Debug.PanicPicture;

{$mode objfpc}{$H-}

interface

{ Draws the picture at the left and moves the text to its right; does
  nothing on a screen too small for both. }
procedure DrawPanicPicture;

implementation

uses
  Debug.FramebufferConsole;

const
  PictureWidth = 24;
  PictureHeight = 28;
  { Narrower screens keep the whole width for the text. }
  MinimumScreenWidth = 800;
  MinimumScale = 4;
  MaximumScale = 12;
  { Cells of space around the picture. }
  PictureMargin = 2;

  { One character per cell: '.' is left as it is, H horn, D outline,
    R body, K black, W teeth, Y eyes, P pitchfork, T the tail's tip. }
  Picture: array[0..PictureHeight - 1] of string[PictureWidth] = (
    '....H........H.....P.P.P',
    '....HH......HH.....P.P.P',
    '.....HDDDDDDH......PPPPP',
    '....DRRRRRRRRD.......P..',
    '...DRKKRRRRKKRD......P..',
    '...DRYKRRRRKYRD......P..',
    '...DRRRRRRRRRRD......P..',
    '...DRKRRRRRRKRD......P..',
    '...DRRKWWWWKRRD......P..',
    '....DRRKKKKRRD.......P..',
    '.....DDRRRRDD........P..',
    '.......DKKD..........P..',
    '.....DDRRRRRDDDDDDDD.P..',
    '....DRRRRRRRRRRRRRRRDP..',
    '....DRRRRRRRRDDDDDDDDP..',
    '...DRDRRRRRRRD.......P..',
    'TT.DRDRRRRRRRD.......P..',
    'TT.DKDRRRRRRRD.......P..',
    '.R..DDRRRRRRRD.......P..',
    '.R...DRRRRRRRD.......P..',
    '..RR.DRRRRRRRD.......P..',
    '....RRRRRRRRRD.......P..',
    '.....DRRRDRRRD.......P..',
    '.....DRRD.DRRD.......P..',
    '.....DRRD.DRRD.......P..',
    '.....DRRD.DRRD.......P..',
    '....DKKKD.DKKKD......P..',
    '....DDDDD.DDDDD......P..');

  HornColor: TColor = (Red: $F0; Green: $A0; Blue: $30);
  OutlineColor: TColor = (Red: $20; Green: $00; Blue: $00);
  BodyColor: TColor = (Red: $E8; Green: $28; Blue: $20);
  EyeColor: TColor = (Red: $FF; Green: $E0; Blue: $30);
  ForkColor: TColor = (Red: $C8; Green: $C8; Blue: $D0);
  TailTipColor: TColor = (Red: $B0; Green: $10; Blue: $10);

function CellColor(Cell: Char; out Color: TColor): Boolean;
begin
  Result := True;
  case Cell of
    'H': Color := HornColor;
    'D': Color := OutlineColor;
    'R': Color := BodyColor;
    'K': Color := ColorBlack;
    'W': Color := ColorWhite;
    'Y': Color := EyeColor;
    'P': Color := ForkColor;
    'T': Color := TailTipColor;
  else
    Result := False;
  end;
end;

procedure DrawPanicPicture;
var
  ScreenWidth: LongWord;
  Scale: LongWord;
  Left: LongWord;
  Top: LongWord;
  Row: Integer;
  Column: Integer;
  Color: TColor;
begin
  ScreenWidth := ConsoleWidthInPixels;
  if ScreenWidth < MinimumScreenWidth then
    Exit;
  Scale := ScreenWidth div 240;
  if Scale < MinimumScale then
    Scale := MinimumScale;
  if Scale > MaximumScale then
    Scale := MaximumScale;
  if ConsoleHeightInPixels < (PictureHeight + 2 * PictureMargin) * Scale then
    Exit;
  Left := PictureMargin * Scale;
  Top := PictureMargin * Scale;
  for Row := 0 to PictureHeight - 1 do
    for Column := 0 to PictureWidth - 1 do
      if CellColor(Picture[Row][Column + 1], Color) then
        ConsoleFillPixels(Left + LongWord(Column) * Scale, Top + LongWord(Row) * Scale, Scale, Scale, Color);
  ConsoleSetTextLeft(Left + (PictureWidth + PictureMargin) * Scale);
end;

end.
