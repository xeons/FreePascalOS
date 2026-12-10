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
  CSS Scroll Snap 1: where a user's scroll of a snap container rests.
}
unit WebLayoutTest.ScrollSnap;

{$mode objfpc}
{$H+}

interface

procedure CheckScrollSnap;

implementation

uses
  SysUtils, TestChecks, Web.Dom, Web.Layout.Document, Web.Layout.Boxes, Web.Layout.ScrollSnap, WebLayoutTest.Pages;

const
  Area = '<div style="height:100px;scroll-snap-align:start"></div>';

{ Scrolls the container with id Name from Old by Delta; the rest
  position. }
function RestAfter(Layout: TDocumentLayout; Document: TDocument; const Name: string; Old, Delta: Single): Single;
var
  Box: TLayoutBox;
  ClientHeight, TargetX, TargetY: Single;
begin
  Result := -1;
  Box := Layout.BoxOf(Document.GetElementById(Name));
  if Box = nil then
    Exit;
  ClientHeight := Box.Height - Box.Border[sideTop] - Box.Border[sideBottom];
  TargetX := 0;
  TargetY := Old + Delta;
  SnapScrollTarget(Box, Box.Style, Box.Width, ClientHeight, 0, Box.ScrollHeight - ClientHeight, 0, Old, TargetX,
    TargetY);
  Result := TargetY;
end;

procedure CheckRest(Actual, Expected: Single; const Name: string);
begin
  Check(Abs(Actual - Expected) < 0.01, 'scroll snap: ' + Name + ' (' + FloatToStr(Actual) + ')');
end;

procedure CheckScrollSnap;
var
  Document: TDocument;
  Layout: TDocumentLayout;
begin
  Layout := LayoutText('<!doctype html><body style="margin:0">' +
    '<div id=mandatory style="overflow-y:auto;height:100px;scroll-snap-type:y mandatory;scroll-padding-top:10px">' +
    Area + Area + Area + Area + Area + '</div>' +
    '<div id=proximity style="overflow-y:auto;height:100px;scroll-snap-type:y">' +
    Area + '<div style="height:600px"></div>' + Area + '</div>' +
    '<div id=large style="overflow-y:auto;height:100px;scroll-snap-type:y mandatory">' +
    '<div style="height:400px;scroll-snap-align:start"></div>' + Area + '</div>' +
    '<div id=plain style="overflow-y:auto;height:100px">' + Area + Area + '</div></body>', 400, Document);
  try
    CheckRest(RestAfter(Layout, Document, 'mandatory', 0, 60), 90, 'mandatory: the next area under the padding');
    CheckRest(RestAfter(Layout, Document, 'mandatory', 90, -60), 0, 'mandatory: back to the previous one');
    CheckRest(RestAfter(Layout, Document, 'mandatory', 90, 160), 290, 'mandatory: nearest where it was going');
    CheckRest(RestAfter(Layout, Document, 'proximity', 0, 60), 60, 'proximity: no snap position near');
    CheckRest(RestAfter(Layout, Document, 'proximity', 500, 60), 700, 'proximity: a near snap position');
    CheckRest(RestAfter(Layout, Document, 'large', 0, 60), 60, 'an area larger than the snapport scrolls freely');
    CheckRest(RestAfter(Layout, Document, 'plain', 0, 60), 60, 'no snap container');
  finally
    FreeLayout(Layout, Document);
  end;
end;

end.
