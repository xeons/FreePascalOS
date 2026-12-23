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
  The panic screen's picture: a smiling devil in the top right corner,
  16 by 16 cells scaled to the screen. It is drawn straight into the
  framebuffer with rectangles, so it is safe on the panic path (no heap,
  no locks).
}
unit Debug.PanicPicture;

{$mode objfpc}{$H-}

interface

procedure DrawPanicPicture;

implementation

uses
  Debug.FramebufferConsole;

const
  PictureSize = 16;
  { Narrower screens leave the corner to the text. }
  MinimumScreenWidth = 800;
  MinimumScale = 4;
  MaximumScale = 16;

  { One character per cell: '.' is left as it is, H horn, D outline,
    R face, K black, W teeth, Y eyes. }
  Picture: array[0..PictureSize - 1] of string[PictureSize] = (
    'H..............H',
    'HH............HH',
    '.HHD........DHH.',
    '..HDDDDDDDDDDH..',
    '..DRRRRRRRRRRD..',
    '..DRRRRRRRRRRD..',
    '.DRKKRRRRRRKKRD.',
    '.DRRYKRRRRKYRRD.',
    '.DRRYYRRRRYYRRD.',
    '.DRRRRRRRRRRRRD.',
    '.DRKRRRRRRRRKRD.',
    '.DRRKWWWWWWKRRD.',
    '..DRRKKKKKKRRD..',
    '...DRRRRRRRRD...',
    '....DDRRRRDD....',
    '......DKKD......');

  HornColor: TColor = (Red: $F0; Green: $A0; Blue: $30);
  OutlineColor: TColor = (Red: $20; Green: $00; Blue: $00);
  FaceColor: TColor = (Red: $E8; Green: $28; Blue: $20);
  EyeColor: TColor = (Red: $FF; Green: $E0; Blue: $30);

function CellColor(Cell: Char; out Color: TColor): Boolean;
begin
  Result := True;
  case Cell of
    'H': Color := HornColor;
    'D': Color := OutlineColor;
    'R': Color := FaceColor;
    'K': Color := ColorBlack;
    'W': Color := ColorWhite;
    'Y': Color := EyeColor;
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
  Scale := ScreenWidth div 160;
  if Scale < MinimumScale then
    Scale := MinimumScale;
  if Scale > MaximumScale then
    Scale := MaximumScale;
  if ConsoleHeightInPixels < (PictureSize + 4) * Scale then
    Exit;
  Left := ScreenWidth - (PictureSize + 2) * Scale;
  Top := 2 * Scale;
  for Row := 0 to PictureSize - 1 do
    for Column := 0 to PictureSize - 1 do
      if CellColor(Picture[Row][Column + 1], Color) then
        ConsoleFillPixels(Left + LongWord(Column) * Scale, Top + LongWord(Row) * Scale, Scale, Scale, Color);
end;

end.
