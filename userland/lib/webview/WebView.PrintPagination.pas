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
  Cutting a document laid out for print into pages (a simple form of
  CSS Fragmentation 3). The layout is one long page at the page's
  width; the pages are slices of it, each at most a page high, cut:

  - where a forced break is: break-before or break-after (and the
    legacy page-break-*) of page, always, left, right, recto or verso on
    a box in the flow;
  - else as low as it can be without cutting through a line box, a
    replaced element (an image) or a box with break-inside: avoid (or
    page-break-inside: avoid) that would fit on a page by itself;
  - else (nothing fits) at the page's height, through whatever is there.

  A slice that would hold less than a fifth of a page is not made: the
  cut goes at the page's height instead. break-before/after: avoid is
  not followed.
}
unit WebView.PrintPagination;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes;

type
  TPageTops = array of Single;

{ The top of each page in document CSS pixels, the first 0, for a layout
  whose tree is Root and whose content is DocumentHeight high. }
function PaginateLayout(Root: TLayoutBox; DocumentHeight, PageHeight: Single): TPageTops;

implementation

uses
  Css.Keywords,
  Css.PropertyIds,
  Css.ComputedStyle;

type
  TSpan = record
    Top, Bottom: Single;
  end;

  TPaginationInput = record
    PageHeight: Single;
    Unbreakable: array of TSpan;
    UnbreakableCount: Integer;
    Forced: array of Single;
    ForcedCount: Integer;
  end;

function IsForcedBreak(Value: TCssKeyword): Boolean;
begin
  Result := (Value = kwPage) or (Value = kwAlways) or (Value = kwLeft) or (Value = kwRight) or (Value = kwRecto) or
    (Value = kwVerso);
end;

procedure AddUnbreakable(var Input: TPaginationInput; Top, Bottom: Single);
begin
  if (Bottom - Top <= 0.5) or (Bottom - Top >= Input.PageHeight) then
    Exit;
  if Input.UnbreakableCount >= Length(Input.Unbreakable) then
    SetLength(Input.Unbreakable, Input.UnbreakableCount * 2 + 64);
  Input.Unbreakable[Input.UnbreakableCount].Top := Top;
  Input.Unbreakable[Input.UnbreakableCount].Bottom := Bottom;
  Inc(Input.UnbreakableCount);
end;

procedure AddForced(var Input: TPaginationInput; Y: Single);
begin
  if Input.ForcedCount >= Length(Input.Forced) then
    SetLength(Input.Forced, Input.ForcedCount * 2 + 8);
  Input.Forced[Input.ForcedCount] := Y;
  Inc(Input.ForcedCount);
end;

procedure Collect(var Input: TPaginationInput; Box: TLayoutBox);
var
  Child: TLayoutBox;
  X, Y: Single;
  Line: Integer;
begin
  if Box.IsOutOfFlow and (Box.Style <> nil) and (Box.Style.Keyword(cpPosition) = kwFixed) then
    Exit;
  Box.AbsolutePosition(X, Y);
  if (Box.Style <> nil) and not Box.IsOutOfFlow and not Box.IsInlineLevel then
  begin
    if IsForcedBreak(Box.Style.Keyword(cpBreakBefore)) then
      AddForced(Input, Y);
    if IsForcedBreak(Box.Style.Keyword(cpBreakAfter)) then
      AddForced(Input, Y + Box.Height);
    if (Box.Style.Keyword(cpBreakInside) = kwAvoid) or (Box.Style.Keyword(cpBreakInside) = kwAvoidPage) then
      AddUnbreakable(Input, Y, Y + Box.Height);
  end;
  if Box is TReplacedBox then
    AddUnbreakable(Input, Y, Y + Box.Height);
  if Box.Inline <> nil then
    for Line := 0 to Box.Inline.LineCount - 1 do
      AddUnbreakable(Input, Y + Box.Inline.Lines[Line].Top,
        Y + Box.Inline.Lines[Line].Top + Box.Inline.Lines[Line].Height);
  { An atomic inline (an inline-block) breaks only around its line. }
  if Box.IsAtomicInline and not (Box is TReplacedBox) then
    Exit;
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    Collect(Input, Child);
    Child := Child.NextSibling;
  end;
end;

function NextBreak(constref Input: TPaginationInput; Top, DocumentHeight: Single): Single;
var
  Limit, Candidate, Earliest: Single;
  Index: Integer;
  Moved: Boolean;
begin
  Limit := Top + Input.PageHeight;
  { The first forced break on the page. }
  Earliest := Limit;
  for Index := 0 to Input.ForcedCount - 1 do
    if (Input.Forced[Index] > Top + 1) and (Input.Forced[Index] < Earliest) and
      (Input.Forced[Index] < DocumentHeight - 1) then
      Earliest := Input.Forced[Index];
  if Earliest < Limit then
    Exit(Earliest);
  if Limit >= DocumentHeight then
    Exit(DocumentHeight);
  Candidate := Limit;
  repeat
    Moved := False;
    for Index := 0 to Input.UnbreakableCount - 1 do
      if (Input.Unbreakable[Index].Top < Candidate - 0.01) and (Input.Unbreakable[Index].Bottom > Candidate + 0.01) and
        (Input.Unbreakable[Index].Top > Top + 1) then
      begin
        Candidate := Input.Unbreakable[Index].Top;
        Moved := True;
      end;
  until not Moved;
  if Candidate < Top + Input.PageHeight / 5 then
    Candidate := Limit;
  Result := Candidate;
end;

function PaginateLayout(Root: TLayoutBox; DocumentHeight, PageHeight: Single): TPageTops;
var
  Input: TPaginationInput;
  Top, Next: Single;
  Count: Integer;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := 0;
  if (Root = nil) or (PageHeight < 1) then
    Exit;
  Input := Default(TPaginationInput);
  Input.PageHeight := PageHeight;
  Collect(Input, Root);
  Top := 0;
  Count := 1;
  while Top < DocumentHeight - 1 do
  begin
    Next := NextBreak(Input, Top, DocumentHeight);
    if Next >= DocumentHeight - 1 then
      Break;
    if Next <= Top then
      Next := Top + PageHeight;
    SetLength(Result, Count + 1);
    Result[Count] := Next;
    Inc(Count);
    Top := Next;
    { A runaway document. }
    if Count > 5000 then
      Break;
  end;
end;

end.
