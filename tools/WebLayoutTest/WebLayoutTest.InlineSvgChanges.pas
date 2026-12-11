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
  Inline SVG drawn again when its subtree changes after the first
  layout: an attribute, a class on a group, a style property, the svg
  element's own opacity, and CSS animations of the svg (opacity) and of
  a path in it (stroke-dashoffset, as Turnstile's success mark draws its
  check). The outermost svg's opacity is drawn once, by its box.
}
unit WebLayoutTest.InlineSvgChanges;

{$mode objfpc}
{$H+}

interface

procedure CheckInlineSvgChanges;

implementation

uses
  SysUtils, TestChecks, Drawing.Colors, Drawing.Surfaces, Drawing.Rectangles, Web.Dom, Web.Layout.Document,
  Web.Paint.Painter, Web.Html.Parser, Web.Layout.Resources, WebLayoutTest.Pages;

const
  { Five rows of 40 px squares: each svg starts grey (or hidden) and a
    change makes it green. }
  SvgPage =
    '<!doctype html><head><style>' +
    'body { margin: 0; background: #ffffff }' +
    'svg { width: 40px; height: 40px; display: block; fill: #c0c0c0 }' +
    '.green { fill: #008000 }' +
    '@keyframes appear { from { opacity: 0 } to { opacity: 1 } }' +
    '@keyframes draw { to { stroke-dashoffset: 0 } }' +
    '.appear { animation: appear 0.3s 0.1s both }' +
    '.draw path { animation: draw 0.3s 0.1s forwards; stroke-dasharray: 100; stroke-dashoffset: 100;' +
    ' stroke: #000000; stroke-width: 4; fill: none }' +
    '</style></head><body>' +
    '<svg viewBox="0 0 10 10"><rect id=attribute width=10 height=10 /></svg>' +
    '<svg viewBox="0 0 10 10"><g id=group><rect width=10 height=10 /></g></svg>' +
    '<svg id=own viewBox="0 0 10 10" style="opacity: 0"><rect width=10 height=10 fill="#008000" /></svg>' +
    '<svg class=appear viewBox="0 0 10 10"><rect width=10 height=10 fill="#008000" /></svg>' +
    '<svg class=draw viewBox="0 0 10 10"><path d="M0 5 L10 5" /></svg>' +
    '<svg viewBox="0 0 10 10" style="opacity: 0.5"><rect width=10 height=10 fill="#000000" /></svg>' +
    '</body>';

type
  TTestClock = class
  public
    Time: Double;
    function Now: Double;
  end;

function TTestClock.Now: Double;
begin
  Result := Time;
end;

function PixelAt(const Surface: TSurface; X, Y: Integer): TColor;
begin
  Result := SurfaceLine(Surface, Y)[X];
end;

function IsGreen(Color: TColor): Boolean;
begin
  Result := (RedOf(Color) < 40) and (GreenOf(Color) > 100) and (BlueOf(Color) < 40);
end;

procedure CheckInlineSvgChanges;
var
  Document: TDocument;
  Layout: TDocumentLayout;
  Painter: TDocumentPainter;
  Surface: TSurface;
  Clock: TTestClock;

  procedure Frame(Time: Double);
  begin
    Clock.Time := Time;
    Layout.AdvanceAnimations;
    if Layout.NeedsUpdate then
      Layout.Update;
    Painter.Paint(Surface, MakeRectangle(0, 0, 200, 260));
    Layout.AcknowledgePaint;
  end;

begin
  Clock := TTestClock.Create;
  Document := ParseHtmlText(SvgPage);
  Layout := TDocumentLayout.Create(Document, DocumentResourcesOf(Document));
  Layout.SetAnimationClock(@Clock.Now);
  Layout.SetViewport(200, 260, 1);
  Painter := TDocumentPainter.Create(Layout);
  CreateSurface(Surface, 200, 260, ColorWhite);
  try
    Frame(1000);
    Check(not IsGreen(PixelAt(Surface, 20, 20)), 'inline svg: the first square starts grey');
    Check(PixelAt(Surface, 20, 100) = ColorWhite, 'inline svg: an svg of opacity 0 draws nothing');
    Check(PixelAt(Surface, 20, 140) = ColorWhite, 'inline svg: an animation from opacity 0 starts invisible');
    Check(PixelAt(Surface, 20, 180) = ColorWhite, 'inline svg: a dashed path starts undrawn');
    { The outermost svg's opacity once: half of black over white. }
    Check(Abs(Integer(RedOf(PixelAt(Surface, 20, 220))) - 127) <= 2,
      'inline svg: the svg element''s opacity is drawn once (' + IntToStr(RedOf(PixelAt(Surface, 20, 220))) + ')');

    Document.GetElementById('attribute').SetAttribute('fill', '#008000');
    Document.GetElementById('group').SetAttribute('class', 'green');
    Document.GetElementById('own').SetAttribute('style', 'opacity: 1');
    Frame(1050);
    Check(IsGreen(PixelAt(Surface, 20, 20)), 'inline svg: a new fill attribute is drawn');
    Check(IsGreen(PixelAt(Surface, 20, 60)), 'inline svg: a class on a group is drawn');
    Check(IsGreen(PixelAt(Surface, 20, 100)), 'inline svg: the svg element''s new opacity is drawn');

    Frame(1600);
    Check(IsGreen(PixelAt(Surface, 20, 140)), 'inline svg: an opacity animation of the svg ends shown');
    Check(PixelAt(Surface, 20, 180) <> ColorWhite, 'inline svg: a stroke-dashoffset animation ends with the path drawn');
  finally
    FreeSurface(Surface);
    Painter.Free;
    FreeLayout(Layout, Document);
    Clock.Free;
  end;
end;

end.
