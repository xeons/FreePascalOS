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
  Positioned inline boxes as containing blocks (CSS 2.2 10.1, item 4).

  A relatively positioned (or sticky) inline box is the containing
  block of the absolutely positioned boxes inside it: the rectangle from
  the top left padding edge of its first fragment to the bottom right
  padding edge of its last. The inline layout sends such boxes here, and
  those that blocks, floats and atomic inlines inside the inline box let
  escape, and lays them out once the lines are made. A part of the
  inline box that holds nothing (before or after a block inside it, CSS
  2.2 9.2.1.1) is an empty fragment at the start of the line where that
  part would be: above the first block, below the last.
}
unit Web.Layout.InlinePositioned;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Web.Layout.Context, Web.Layout.InlineItems;

type
  TInlineContainingBlocks = class
  private
    FBoxes: array of TLayoutBox;
    FLists: array of TPositionedList;
    FCount: Integer;
    procedure Bounds(Container: TLayoutBox; Items: TInlineItems; InlineBox: TLayoutBox;
      out Left, Top, Right, Bottom: Single);
  public
    destructor Destroy; override;
    { The list of the positioned inline box nearest to Box (Box itself
      excluded) below Container; nil when there is none. }
    function ListFor(Box, Container: TLayoutBox): TPositionedList;
    { Lays out every inline box's absolutely positioned boxes. }
    procedure LayOut(Container: TLayoutBox; Items: TInlineItems; const Input: TLayoutInput);
  end;

{ Whether an inline box is a containing block for absolutely positioned
  boxes. }
function IsContainingInline(Box: TLayoutBox): Boolean;

implementation

uses
  Css.PropertyIds, Web.Layout.Positioned;

{ An inline box's border width on one side (its Border is not filled:
  inline boxes are drawn from fragments). }
function BorderWidth(Box: TLayoutBox; Id: TCssPropertyId): Single;
begin
  Result := Box.Style.Value(Id)^.Number;
end;

function IsContainingInline(Box: TLayoutBox): Boolean;
begin
  Result := (Box.Kind = bkInline) and (Box.IsPositioned or (bfSticky in Box.Flags));
end;

destructor TInlineContainingBlocks.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FCount - 1 do
    FLists[Index].Free;
  inherited Destroy;
end;

function TInlineContainingBlocks.ListFor(Box, Container: TLayoutBox): TPositionedList;
var
  Current: TLayoutBox;
  Index: Integer;
begin
  Result := nil;
  Current := Box.Parent;
  while (Current <> nil) and (Current <> Container) and (Current.Kind = bkInline) do
  begin
    if IsContainingInline(Current) then
    begin
      for Index := 0 to FCount - 1 do
        if FBoxes[Index] = Current then
          Exit(FLists[Index]);
      if FCount >= Length(FBoxes) then
      begin
        SetLength(FBoxes, FCount * 2 + 2);
        SetLength(FLists, FCount * 2 + 2);
      end;
      FBoxes[FCount] := Current;
      FLists[FCount] := TPositionedList.Create;
      Result := FLists[FCount];
      Inc(FCount);
      Exit;
    end;
    Current := Current.Parent;
  end;
end;

{ The edges of InlineBox's padding boxes: Left and Top from its first
  fragment, Right and Bottom from its last, relative to Container's
  border box. }
procedure TInlineContainingBlocks.Bounds(Container: TLayoutBox; Items: TInlineItems; InlineBox: TLayoutBox;
  out Left, Top, Right, Bottom: Single);
var
  Index: Integer;
  Fragment: PLineFragment;
  Found, Inside, HasBlock: Boolean;
  Item: PInlineItem;
  Block: TLayoutBox;
  BlockTop, BlockBottom: Single;
begin
  Found := False;
  Left := Container.ContentLeft;
  Top := Container.ContentTop;
  Right := Left;
  Bottom := Top;
  for Index := 0 to Container.Inline.FragmentCount - 1 do
  begin
    Fragment := @Container.Inline.Fragments[Index];
    if (Fragment^.Kind <> fkInlineBox) or (TLayoutBox(Fragment^.Box) <> InlineBox) then
      Continue;
    if not Found then
    begin
      Left := Fragment^.X;
      if Fragment^.HasStart then
        Left := Left + BorderWidth(InlineBox, cpBorderLeftWidth);
      Top := Fragment^.Y + BorderWidth(InlineBox, cpBorderTopWidth);
      Found := True;
    end;
    Right := Fragment^.X + Fragment^.Width;
    if Fragment^.HasEnd then
      Right := Right - BorderWidth(InlineBox, cpBorderRightWidth);
    Bottom := Fragment^.Y + Fragment^.Height - BorderWidth(InlineBox, cpBorderBottomWidth);
  end;
  { Blocks inside it: an empty part before the first and after the last. }
  HasBlock := False;
  BlockTop := 0;
  BlockBottom := 0;
  Inside := False;
  for Index := 0 to Items.Count - 1 do
  begin
    Item := @Items.Items[Index];
    if Item^.Box = InlineBox then
    begin
      if Item^.Kind = ikOpen then
        Inside := True
      else if Item^.Kind = ikClose then
        Break;
      Continue;
    end;
    if Inside and (Item^.Kind = ikBlock) then
    begin
      Block := Item^.Box;
      if not HasBlock then
        BlockTop := Block.Y - Block.Margin[sideTop];
      BlockBottom := Block.Y + Block.Height + Block.Margin[sideBottom];
      HasBlock := True;
    end;
  end;
  if not HasBlock then
    Exit;
  if not Found then
  begin
    Top := BlockTop;
    Bottom := BlockBottom;
  end
  else if BlockBottom > Bottom then
  begin
    Right := Container.ContentLeft;
    Bottom := BlockBottom;
  end;
end;

procedure TInlineContainingBlocks.LayOut(Container: TLayoutBox; Items: TInlineItems; const Input: TLayoutInput);
var
  Index: Integer;
  Left, Top, Right, Bottom, Width, Height: Single;
begin
  for Index := 0 to FCount - 1 do
  begin
    Bounds(Container, Items, FBoxes[Index], Left, Top, Right, Bottom);
    Width := Right - Left;
    if Width < 0 then
      Width := 0;
    Height := Bottom - Top;
    if Height < 0 then
      Height := 0;
    LayoutPositionedBoxesInRectangle(Container, Left, Top, Width, Height, FLists[Index], Input);
  end;
end;

end.
