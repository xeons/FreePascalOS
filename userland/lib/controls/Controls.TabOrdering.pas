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
  The order Tab goes through a control's children (TControl.TabOrder).

  Each child has a tab order: a number, or -1 (the default) for "where
  it was made". A child's place is its number if it has one, else its
  index among the children; children at the same place keep the order
  they were made in. So a window whose controls set no numbers is gone
  through in the order its controls were made, as always, and one that
  numbers them all (a toolkit giving each its place) in that order.

  Built on nothing but the runtime, so it is checked on the host.
}
unit Controls.TabOrdering;

{$mode objfpc}
{$H+}

interface

type
  TTabOrders = array of LongInt;
  TChildIndexes = array of LongInt;

{ The children's indexes in the order Tab visits them, given each
  child's tab order (Orders[Index], -1 for none). }
function TabSequence(const Orders: TTabOrders): TChildIndexes;

implementation

function PlaceOf(const Orders: TTabOrders; Index: LongInt): LongInt;
begin
  if Orders[Index] >= 0 then
    Result := Orders[Index]
  else
    Result := Index;
end;

function TabSequence(const Orders: TTabOrders): TChildIndexes;
var
  Index: LongInt;
  Position: LongInt;
  Place: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Orders));
  { An insertion sort: stable, and windows have few children. }
  for Index := 0 to High(Orders) do
  begin
    Place := PlaceOf(Orders, Index);
    Position := Index;
    while (Position > 0) and (PlaceOf(Orders, Result[Position - 1]) > Place) do
    begin
      Result[Position] := Result[Position - 1];
      Dec(Position);
    end;
    Result[Position] := Index;
  end;
end;

end.
