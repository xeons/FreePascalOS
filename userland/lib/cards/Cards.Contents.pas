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
  The contents of libcards.so: what the card games share - cards as
  numbers and shuffling, the faces and backs drawn from vectors, their
  pictures kept at the size in use, the table they are dealt on, moving
  cards (dragging, gliding) and the card back dialog. Compiling this
  unit compiles all of them.
}
unit Cards.Contents;

{$mode objfpc}

interface

uses
  Cards.Random,
  Cards.Deck,
  Cards.PipLayout,
  Cards.Geometry,
  Cards.Dragging,
  Cards.VectorPen,
  Cards.Pips,
  Cards.RankGlyphs,
  Cards.Faces,
  Cards.Backs,
  Cards.Images,
  Cards.Table,
  Cards.BackDialog;

implementation

end.
