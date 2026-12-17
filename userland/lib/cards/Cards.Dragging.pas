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
  Dragging cards with the pointer: a press on a card remembers where the
  card was grabbed, the drag starts once the pointer has gone a few
  pixels (so a click or a double click never moves anything), and the
  card's top left then follows the pointer, keeping the grab offset.
}
unit Cards.Dragging;

{$mode objfpc}
{$H+}

interface

type
  TCardDragState = (DragIdle, DragPressed, DragMoving);

  TCardDrag = record
    State: TCardDragState;
    PressX: LongInt;
    PressY: LongInt;
    { The pointer's offset from the grabbed card's top left. }
    GrabX: LongInt;
    GrabY: LongInt;
    PointerX: LongInt;
    PointerY: LongInt;
  end;

procedure ResetDrag(out Drag: TCardDrag);
{ A press at (X, Y) on a card whose top left is (CardLeft, CardTop). }
procedure PressDrag(var Drag: TCardDrag; X, Y, CardLeft, CardTop: LongInt);
{ The pointer moved to (X, Y): True when this move starts the drag
  (it went further than Threshold pixels from the press). }
function MoveDrag(var Drag: TCardDrag; X, Y, Threshold: LongInt): Boolean;
{ Where the grabbed card's top left is now. }
function DraggedLeft(const Drag: TCardDrag): LongInt;
function DraggedTop(const Drag: TCardDrag): LongInt;

implementation

procedure ResetDrag(out Drag: TCardDrag);
begin
  Drag.State := DragIdle;
  Drag.PressX := 0;
  Drag.PressY := 0;
  Drag.GrabX := 0;
  Drag.GrabY := 0;
  Drag.PointerX := 0;
  Drag.PointerY := 0;
end;

procedure PressDrag(var Drag: TCardDrag; X, Y, CardLeft, CardTop: LongInt);
begin
  Drag.State := DragPressed;
  Drag.PressX := X;
  Drag.PressY := Y;
  Drag.PointerX := X;
  Drag.PointerY := Y;
  Drag.GrabX := X - CardLeft;
  Drag.GrabY := Y - CardTop;
end;

function MoveDrag(var Drag: TCardDrag; X, Y, Threshold: LongInt): Boolean;
begin
  Result := False;
  if Drag.State = DragIdle then
    Exit;
  Drag.PointerX := X;
  Drag.PointerY := Y;
  if (Drag.State = DragPressed) and ((Abs(X - Drag.PressX) > Threshold) or (Abs(Y - Drag.PressY) > Threshold)) then
  begin
    Drag.State := DragMoving;
    Result := True;
  end;
end;

function DraggedLeft(const Drag: TCardDrag): LongInt;
begin
  Result := Drag.PointerX - Drag.GrabX;
end;

function DraggedTop(const Drag: TCardDrag): LongInt;
begin
  Result := Drag.PointerY - Drag.GrabY;
end;

end.
