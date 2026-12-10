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
  What a change costs: a spinner turning, a placeholder shimmering, an
  animation in a subtree that is not displayed, a scroll under a fixed
  header; nested flex boxes laid out once each. The parts painted again
  must give the same pixels as painting everything.
}
unit WebLayoutTest.Damage;

{$mode objfpc}
{$H+}

interface

procedure CheckPaintDamage;
procedure CheckScrollDamage;
procedure CheckNestedFlexCost;

implementation

uses
  SysUtils, Math, TestChecks, Drawing.Colors, Drawing.Surfaces, Drawing.Rectangles, Web.Dom, Web.Layout.Document,
  Web.Layout.Damage, Web.Layout.Dispatch, Web.Style.Animations, Web.Paint.Painter, Web.Paint.ScrollDamage,
  Web.Html.Parser, Web.Layout.Resources, Web.Style.Resolver, WebLayoutTest.Pages;

const
  { A turning spinner and a shimmering placeholder (as a shop's page
    while its reviews load), a spinner inside a menu that is not
    displayed, and text below. }
  SpinnerPage =
    '<!doctype html><head><style>' +
    '@keyframes turn { to { transform: rotate(360deg) } }' +
    '@keyframes shimmer { from { background-position: -40px 0 } to { background-position: 140px 0 } }' +
    '.spinner { animation: turn 1s linear infinite; width: 20px; height: 20px; margin: 10px;' +
    ' border-top: 4px solid #0000ff; border-radius: 50% }' +
    '#shimmer { animation: shimmer 1.5s linear infinite; width: 100px; height: 16px; margin: 10px;' +
    ' background: linear-gradient(to right, #eeeeee, #999999, #eeeeee) no-repeat; background-size: 40px 16px;' +
    ' background-color: #eeeeee }' +
    '#menu { display: none }' +
    '</style></head><body style="margin:0;background:#ffffff;font:14px sans-serif">' +
    '<div id=spinner class=spinner></div><div id=shimmer></div>' +
    '<div id=menu><div id=hidden class=spinner></div><span id=label>label</span></div>' +
    '<p>Text below the placeholders.</p><div style="height:400px;background:#ffe0c0"></div></body>';

  { A fixed header and a sticky bar over a long page of stripes. }
  ScrollPage =
    '<!doctype html><body style="margin:0;background:#ffffff;font:14px sans-serif">' +
    '<div style="position:fixed;top:0;left:0;right:0;height:30px;background:#202080;color:#ffffff">header</div>' +
    '<div style="height:60px"></div>' +
    '<div style="position:sticky;top:30px;height:20px;background:#20a020">sticky</div>' +
    '<div style="height:2000px;background:repeating-linear-gradient(#ffffff 0 17px, #c0c0ff 17px 23px)"></div>' +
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

function SameSurfaces(const First, Second: TSurface): Boolean;
var
  Row, Column: Integer;
begin
  for Row := 0 to First.Height - 1 do
    for Column := 0 to First.Width - 1 do
      if SurfaceLine(First, Row)[Column] <> SurfaceLine(Second, Row)[Column] then
      begin
        WriteLn('first differing pixel at ', Column, ', ', Row);
        Exit(False);
      end;
  Result := True;
end;

{ The layout's damage painted into Surface; how many pixels that was. }
function PaintDamage(Layout: TDocumentLayout; Painter: TDocumentPainter; var Surface: TSurface;
  out Whole: Boolean): Int64;
var
  Rectangles: TDamageRectangleArray;
  Index: Integer;
  Area, Shown: TRectangle;
  ScrollX, ScrollY: Single;
begin
  Result := 0;
  Whole := not Layout.PaintDamage(Rectangles);
  if Whole then
  begin
    Painter.Paint(Surface, MakeRectangle(0, 0, Surface.Width, Surface.Height));
    Result := Int64(Surface.Width) * Surface.Height;
  end
  else
  begin
    Layout.GetScrollOffset(nil, ScrollX, ScrollY);
    for Index := 0 to High(Rectangles) do
    begin
      Area.Left := Floor(Rectangles[Index].Left - ScrollX) - 1;
      Area.Top := Floor(Rectangles[Index].Top - ScrollY) - 1;
      Area.Right := Ceil(Rectangles[Index].Right - ScrollX) + 1;
      Area.Bottom := Ceil(Rectangles[Index].Bottom - ScrollY) + 1;
      if IntersectRectangles(Area, MakeRectangle(0, 0, Surface.Width, Surface.Height), Shown) then
      begin
        Painter.Paint(Surface, Shown);
        Inc(Result, Int64(RectangleWidth(Shown)) * RectangleHeight(Shown));
      end;
    end;
  end;
  Layout.AcknowledgePaint;
end;

procedure CheckPaintDamage;
var
  Document: TDocument;
  Layout: TDocumentLayout;
  Painter: TDocumentPainter;
  Surface, Fresh: TSurface;
  Clock: TTestClock;
  LaidOut, Pixels: Int64;
  Version: LongWord;
  Whole: Boolean;
  Events: TPendingAnimationEventArray;
  Index: Integer;
  SawCancel: Boolean;

  procedure Frame(Time: Double);
  begin
    Clock.Time := Time;
    Layout.AdvanceAnimations;
    if Layout.NeedsUpdate then
      Layout.Update;
  end;

begin
  Clock := TTestClock.Create;
  Document := ParseHtmlText(SpinnerPage);
  Layout := TDocumentLayout.Create(Document, DocumentResourcesOf(Document));
  Layout.SetAnimationClock(@Clock.Now);
  Layout.SetViewport(300, 200, 1);
  Painter := TDocumentPainter.Create(Layout);
  CreateSurface(Surface, 300, 200, ColorBlack);
  CreateSurface(Fresh, 300, 200, ColorBlack);
  try
    Frame(1000);
    Painter.Paint(Surface, MakeRectangle(0, 0, 300, 200));
    Layout.AcknowledgePaint;
    { A frame later the spinner turned and the shimmer moved: nothing is
      laid out, and only their corners are painted again. }
    LaidOut := BoxesLaidOut;
    Frame(1250);
    Check(BoxesLaidOut = LaidOut, 'damage: a turning spinner lays nothing out');
    Pixels := PaintDamage(Layout, Painter, Surface, Whole);
    Check(not Whole, 'damage: a turning spinner damages a part of the page');
    Check((Pixels > 0) and (Pixels < 300 * 200 div 4), 'damage: a small part (' + IntToStr(Pixels) + ' pixels)');
    Painter.Paint(Fresh, MakeRectangle(0, 0, 300, 200));
    Check(SameSurfaces(Surface, Fresh), 'damage: painting the damage gives the page painted whole');
    Frame(1600);
    PaintDamage(Layout, Painter, Surface, Whole);
    Painter.Paint(Fresh, MakeRectangle(0, 0, 300, 200));
    Check(SameSurfaces(Surface, Fresh), 'damage: and again a frame later');
    { The spinner inside the menu that is not displayed does not run. }
    Check((Length(Layout.Styler.Animations.Describe(Document.GetElementById('hidden'))) = 0),
      'damage: no animation for an element that is not displayed');
    { A change inside the menu changes nothing drawn. }
    Version := Layout.PaintVersion;
    Document.GetElementById('hidden').SetAttribute('class', 'spinner other');
    TText(Document.GetElementById('label').FirstChild).Data := 'another label';
    Document.GetElementById('menu').AppendChild(Document.CreateElement('b'));
    Layout.Update;
    Check(Layout.PaintVersion = Version, 'damage: changes in a subtree that is not displayed draw nothing');
    { The spinner hidden: its animation is cancelled (CSS Animations 1,
      4.2), and the whole page may change. }
    Layout.TakeAnimationEvents;
    Document.GetElementById('spinner').SetAttribute('style', 'display: none');
    Frame(1700);
    Events := Layout.TakeAnimationEvents;
    SawCancel := False;
    for Index := 0 to High(Events) do
      if (Events[Index].Kind = aeAnimationCancel) and (Events[Index].Name = 'turn') then
        SawCancel := True;
    Check(SawCancel, 'damage: animationcancel when the element is no longer displayed');
    Check(Length(Layout.Styler.Animations.Describe(Document.GetElementById('spinner'))) = 0,
      'damage: the hidden spinner stops');
    PaintDamage(Layout, Painter, Surface, Whole);
    Painter.Paint(Fresh, MakeRectangle(0, 0, 300, 200));
    Check(SameSurfaces(Surface, Fresh), 'damage: a box gone repaints right');
  finally
    FreeSurface(Surface);
    FreeSurface(Fresh);
    Painter.Free;
    FreeLayout(Layout, Document);
    Clock.Free;
  end;
end;

procedure ShiftRows(var Surface: TSurface; Delta: Integer);
var
  Row: Integer;
  RowBytes: PtrUInt;
begin
  RowBytes := Surface.Width * SizeOf(LongWord);
  if Delta > 0 then
  begin
    for Row := 0 to Surface.Height - Delta - 1 do
      Move(SurfaceLine(Surface, Row + Delta)^, SurfaceLine(Surface, Row)^, RowBytes);
  end
  else
  begin
    Row := Surface.Height - 1;
    while Row >= -Delta do
    begin
      Move(SurfaceLine(Surface, Row + Delta)^, SurfaceLine(Surface, Row)^, RowBytes);
      Dec(Row);
    end;
  end;
end;

procedure CheckScrollDamage;
const
  Steps: array[0..4] of Integer = (37, 25, 100, -45, 5);
var
  Document: TDocument;
  Layout: TDocumentLayout;
  Painter: TDocumentPainter;
  Surface, Fresh: TSurface;
  Areas: TScrollDamageAreas;
  Step, Index: Integer;
  OldX, OldY, NewX, NewY: Single;
  Area, Shown: TRectangle;
  Known: Boolean;
begin
  Layout := LayoutText(ScrollPage, 300, Document);
  Painter := TDocumentPainter.Create(Layout);
  CreateSurface(Surface, 300, 600, ColorBlack);
  CreateSurface(Fresh, 300, 600, ColorBlack);
  try
    Painter.Paint(Surface, MakeRectangle(0, 0, 300, 600));
    for Step := 0 to High(Steps) do
    begin
      Painter.Refresh;
      Layout.GetScrollOffset(nil, OldX, OldY);
      Layout.SetScrollOffset(nil, 0, OldY + Steps[Step]);
      Layout.GetScrollOffset(nil, NewX, NewY);
      Known := ScrollDamageAreas(Painter.DisplayList, OldX, OldY, NewX, NewY, Layout.ViewportWidth,
        Layout.ViewportHeight, Areas);
      Check(Known, 'scroll damage: known under a fixed header and a sticky bar');
      if not Known then
        Break;
      ShiftRows(Surface, Round(NewY - OldY));
      if NewY > OldY then
        Painter.Paint(Surface, MakeRectangle(0, 600 - Round(NewY - OldY), 300, Round(NewY - OldY)))
      else
        Painter.Paint(Surface, MakeRectangle(0, 0, 300, Round(OldY - NewY)));
      for Index := 0 to High(Areas) do
      begin
        Area.Left := Floor(Areas[Index].Left) - 1;
        Area.Top := Floor(Areas[Index].Top) - 1;
        Area.Right := Ceil(Areas[Index].Right) + 1;
        Area.Bottom := Ceil(Areas[Index].Bottom) + 1;
        if IntersectRectangles(Area, MakeRectangle(0, 0, 300, 600), Shown) then
          Painter.Paint(Surface, Shown);
      end;
      Painter.Paint(Fresh, MakeRectangle(0, 0, 300, 600));
      Check(SameSurfaces(Surface, Fresh), 'scroll damage: moved pixels and the areas painted give the page ' +
        'painted whole (scrolled by ' + IntToStr(Steps[Step]) + ')');
    end;
  finally
    FreeSurface(Surface);
    FreeSurface(Fresh);
    Painter.Free;
    FreeLayout(Layout, Document);
  end;
end;

{ Flex boxes nested deep (a shop's reviews widget nests twenty): a
  measuring layout of an item that gave the size its final layout gets
  is kept, so each box is laid out a few times, not twice per level. }
procedure CheckNestedFlexCost;
const
  Depth = 16;
var
  Html: string;
  Level: Integer;
  Document: TDocument;
  Layout: TDocumentLayout;
  Before: Int64;
begin
  Html := '<!doctype html><body style="margin:0;font:14px sans-serif">';
  for Level := 1 to Depth do
    if Odd(Level) then
      Html := Html + '<div style="display:flex;flex-direction:column">'
    else
      Html := Html + '<div style="display:flex;align-items:center;position:relative">';
  Html := Html + '<span id=deep>deep</span><span style="position:absolute;width:1px;height:1px;overflow:hidden">' +
    'hidden label</span>';
  for Level := 1 to Depth do
    Html := Html + '</div>';
  Html := Html + '<p id=after>after</p></body>';
  Before := BoxesLaidOut;
  Layout := LayoutText(Html, 600, Document);
  try
    Check(BoxesLaidOut - Before < 40 * Depth, 'nested flex: laid out ' + IntToStr(BoxesLaidOut - Before) +
      ' times for ' + IntToStr(Depth) + ' levels');
    { A change after them leaves them alone, their escaping positioned
      box handed on to its containing block. }
    Before := BoxesLaidOut;
    TText(Document.GetElementById('after').FirstChild).Data := 'after, changed';
    Layout.Update;
    Check(BoxesLaidOut - Before < 10, 'nested flex: a change beside them lays out ' +
      IntToStr(BoxesLaidOut - Before) + ' boxes');
  finally
    FreeLayout(Layout, Document);
  end;
end;

end.
