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
  Stackwell: a falling-piece puzzle.

    stackwell

  Pieces of four cells fall into a well ten cells wide; the player moves
  and turns them as they fall, and a row filled from wall to wall
  clears. The next three pieces show beside the well, one piece can be
  held back for later, and the falling piece's landing place is
  outlined. Levels come every ten rows, each faster than the last.
  Scores, chains of clears and a clean well's bonus are in
  Stackwell.Rules; the best ten scores are kept in the user's settings.

  The units are in userland/apps/stackwell: Stackwell.Pieces (shapes,
  turns, the bag), Stackwell.Well, Stackwell.Rules (turning with nudges,
  scoring, speed), Stackwell.Game (a game, step by step), Stackwell.Tiles
  and Stackwell.Scene (the look), Stackwell.Sounds, Stackwell.Board (the
  control played on), Stackwell.Settings and Stackwell.MainWindow; the
  score dialogs are shared with Shardfield (userland/apps/arcadekit).
}
program Stackwell;

{$mode objfpc}
{$H+}

uses
  Windowing.Windows,
  Stackwell.MainWindow;

var
  Window: TStackwellWindow;
begin
  Window := TStackwellWindow.Create;
  Window.Show;
  RunMessageLoop;
end.
