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
  The web view's backing (WebView.ViewportBacking) while a page loads
  and the user scrolls fast: many wheel steps between paints, nodes
  appended and inserted, text, colours and sizes changed by script,
  layouts put off to a later frame, the list built again by hit
  testing, an inner scroll container scrolled, a fixed header and a
  sticky bar. After every paint the picture must be the page painted
  whole; and what a layout changed out of view is not painted at all.
  The same with a display port: the port must be what scrolls painted
  whole around the viewport (less the sticky bar, drawn apart), the
  fixed layer the fixed boxes, and the picture put together as the web
  view does (the port and the sticky layer where its offset puts it)
  what scrolls painted whole.
}
unit WebLayoutTest.BackingScroll;

{$mode objfpc}
{$H+}

interface

procedure CheckBackingWhileLoading;

implementation

uses
  SysUtils, Math, TestChecks, Drawing.Colors, Drawing.Surfaces, Drawing.Rectangles, Drawing.Canvas, Web.Dom, Web.Layout.Document,
  Web.Paint.Painter, Web.Paint.DisplayList, Web.Paint.Raster, Web.Paint.Builder, Web.Paint.ListSignatures, WebView.ViewportBacking,
  WebLayoutTest.Pages;

const
  ViewWidth = 300;
  ViewHeight = 200;
  PortMargin = 70;
  Blocks = 40;
  Colors: array[0..5] of string = ('#ffe0c0', '#c0e0ff', '#e0ffc0', '#ffc0e0', '#d0d0d0', '#fff0a0');
  { Borders square and rounded, and clips (overflow), resized. }
  Decorations: array[0..5] of string = ('border-top:1px solid #808080', 'border:3px solid #404040;border-radius:8px',
    'overflow:hidden;border:1px dashed #000000', 'overflow:hidden;border-radius:12px;box-shadow:0 0 4px #000000',
    'text-decoration:underline', 'text-decoration:line-through;color:#a00000');

function LoadingPage: string;
var
  Index: Integer;
begin
  Result := '<!doctype html><body style="margin:0;background:#fafaf0;font:14px sans-serif">' +
    '<div style="position:fixed;top:0;left:0;right:0;height:24px;background:#202080;color:#ffffff">header</div>' +
    '<div style="height:30px"></div>' +
    '<div style="position:sticky;top:24px;z-index:1;height:16px;background:#20a020;color:#ffffff">sticky</div>' +
    '<div id=inner style="height:60px;overflow:auto;border:1px solid #000000">' +
    '<div style="height:300px;background:linear-gradient(#ff0000,#0000ff)">inner</div></div>' +
    '<div id=list>';
  for Index := 0 to Blocks - 1 do
    Result := Result + Format('<div id=b%d style="height:%dpx;background:%s;border-top:1px solid #808080">' +
      'block %d</div>', [Index, 30 + (Index mod 5) * 7, Colors[Index mod Length(Colors)], Index]);
  Result := Result + '</div><div id=end style="height:40px">end</div>' +
    '<div id=box style="position:absolute;left:150px;top:60px;width:80px;height:50px;border:4px solid #803030;' +
    'border-radius:6px"></div>' +
    '<div id=clip style="position:absolute;left:20px;top:120px;width:90px;height:40px;overflow:hidden">' +
    '<div style="height:200px;background:linear-gradient(#00ff00,#ff00ff)"></div></div></body>';
end;

function SameSurfaces(const First, Second: TSurface; out Column, Row: Integer): Boolean;
var
  X, Y: Integer;
begin
  Column := -1;
  Row := -1;
  for Y := 0 to First.Height - 1 do
    for X := 0 to First.Width - 1 do
      if SurfaceLine(First, Y)[X] <> SurfaceLine(Second, Y)[X] then
      begin
        Column := X;
        Row := Y;
        Exit(False);
      end;
  Result := True;
end;

procedure CheckBackingWhileLoading;
var
  Document: TDocument;
  Layout: TDocumentLayout;
  Painter: TDocumentPainter;
  Backing: TViewportBacking;
  Fresh: TSurface;
  Step, Wheel, Wheels, Column, Row, Serial, Mismatches, Paints, ListMismatches: Integer;
  Pass, Margin, FixedMismatches, FixedPaints, ComposedMismatches, StickyLayerPaints: Integer;
  FreshFixed, Composed, Whole: TSurface;
  CopiedTotal: Int64;
  ScrollX, ScrollY: Single;
  Element, Block: TElement;
  Painted, AppendedPixels: Int64;
  Hit: THitTestResult;

  { The list built from the last one (copying what did not change) is
    the list built anew. }
  procedure CheckListAsBuiltAnew;
  var
    Fresh: TDisplayList;
    FreshSignature: TListSignature;
    Index: Integer;
    Same: Boolean;
  begin
    { Only a list built after the last layout is the boxes' now. }
    if not Painter.Built or Layout.NeedsUpdate or (Painter.BuiltVersion <> Layout.DisplayListVersion) then
      Exit;
    Inc(CopiedTotal, Painter.History.CopiedItems);
    Fresh := TDisplayList.Create;
    try
      BuildDisplayList(Layout.Root, Layout.Resources, Fresh);
      FreshSignature := SignDisplayList(Fresh);
      Same := (FreshSignature.Count = Painter.Signature.Count) and (Fresh.Count = Painter.DisplayList.Count);
      if Same then
        for Index := 0 to FreshSignature.Count - 1 do
          if FreshSignature.Units[Index].Hash <> Painter.Signature.Units[Index].Hash then
          begin
            Same := False;
            Break;
          end;
    finally
      Fresh.Free;
    end;
    if not Same then
    begin
      Inc(ListMismatches);
      if ListMismatches <= 3 then
        Check(False, Format('backing: step %d: the list built from the last differs from one built anew', [Step]));
    end;
  end;

  { The port with the sticky layers where their offsets put them is
    what scrolls painted whole with the sticky boxes in it (the fixed
    layer goes over both). }
  procedure CheckComposed;
  var
    Canvas: TCanvas;
  begin
    if Length(Backing.StickyLayers) > 0 then
      Inc(StickyLayerPaints);
    BeginCanvas(Canvas, Composed);
    DrawSurface(Canvas, Backing.Surface, Backing.ViewportArea, 0, 0, False, 255);
    Backing.DrawStickyLayers(Canvas, 0);
    Painter.PaintLayerAreasAsBuilt(Whole, [MakeRectangle(0, 0, ViewWidth, ViewHeight)], 0, rlScrolled);
    if not SameSurfaces(Composed, Whole, Column, Row) then
    begin
      Inc(ComposedMismatches);
      if ComposedMismatches <= 3 then
        Check(False, Format('backing: step %d: the picture put together differs at %d, %d', [Step, Column, Row]));
    end;
  end;

  procedure Paint;
  begin
    Backing.Sync(Layout, Painter, 1, not Layout.NeedsUpdate);
    CheckListAsBuiltAnew;
    Backing.PaintDirty(Painter);
    Inc(Paints);
    { The reference: the list the backing paints from, painted whole
      (with a port: what scrolls, from Margin rows above the viewport). }
    if Margin = 0 then
      Painter.PaintAsBuilt(Fresh, MakeRectangle(0, 0, ViewWidth, ViewHeight))
    else
      Painter.PaintLayerAreasAsBuilt(Fresh, [MakeRectangle(0, 0, ViewWidth, ViewHeight + 2 * Margin)], -Margin,
        rlScrolled, Backing.LeftOut);
    if not SameSurfaces(Backing.Surface, Fresh, Column, Row) then
    begin
      Inc(Mismatches);
      if Mismatches <= 3 then
        Check(False, Format('backing: margin %d: step %d differs from the page painted whole at %d, %d',
          [Margin, Step, Column, Row]));
    end;
    if (Margin > 0) and Backing.HasFixedLayer then
    begin
      Inc(FixedPaints);
      Painter.PaintLayerAreasAsBuilt(FreshFixed, [MakeRectangle(0, 0, ViewWidth, ViewHeight)], 0, rlFixed);
      if not SameSurfaces(Backing.FixedLayer, FreshFixed, Column, Row) then
      begin
        Inc(FixedMismatches);
        if FixedMismatches <= 3 then
          Check(False, Format('backing: step %d: the fixed layer differs at %d, %d', [Step, Column, Row]));
      end;
    end;
    if Margin > 0 then
      CheckComposed;
  end;

  function RandomBlock: TElement;
  begin
    Result := Document.GetElementById(Format('b%d', [Random(Blocks)]));
  end;

begin
  FixedMismatches := 0;
  FixedPaints := 0;
  ComposedMismatches := 0;
  StickyLayerPaints := 0;
  CreateSurface(FreshFixed, ViewWidth, ViewHeight, 0);
  CreateSurface(Composed, ViewWidth, ViewHeight, ColorBlack);
  CreateSurface(Whole, ViewWidth, ViewHeight, ColorBlack);
  { First with a display port (its page and backing then go), then
    without, going on to the checks after. }
  for Pass := 0 to 1 do
  begin
    if Pass = 0 then
      Margin := PortMargin
    else
      Margin := 0;
    RandSeed := 20261210;
    Layout := LayoutText(LoadingPage, ViewWidth, Document);
    Layout.SetViewport(ViewWidth, ViewHeight, 1);
    Layout.Update;
    Painter := TDocumentPainter.Create(Layout);
    Backing := TViewportBacking.Create;
    CreateSurface(Fresh, ViewWidth, ViewHeight + 2 * Margin, ColorBlack);
    Mismatches := 0;
    ListMismatches := 0;
    CopiedTotal := 0;
    Paints := 0;
    Serial := 0;
    try
      Backing.EnsureSize(ViewWidth, ViewHeight, Margin);
      Paint;
      for Step := 1 to 400 do
      begin
        { Fast scrolling: several wheel steps before the next paint. }
        Wheels := Random(4);
        for Wheel := 1 to Wheels do
        begin
          Layout.GetScrollOffset(nil, ScrollX, ScrollY);
          Layout.SetScrollOffset(nil, 0, ScrollY + (Random(9) - 3) * 20 + Random(3));
        end;
        { What scripts and the parser do meanwhile. }
        case Random(10) of
          0:
            begin
              Inc(Serial);
              Element := Document.CreateElement('div');
              Element.SetAttribute('style', 'height:25px;background:#a0a0ff');
              Element.AppendChild(Document.CreateTextNode('appended ' + IntToStr(Serial)));
              Document.GetElementById('list').AppendChild(Element);
            end;
          1:
            begin
              Inc(Serial);
              Element := Document.CreateElement('p');
              Element.AppendChild(Document.CreateTextNode('inserted ' + IntToStr(Serial)));
              Block := RandomBlock;
              if Block <> nil then
                Block.ParentNode.InsertBefore(Element, Block);
            end;
          2:
            begin
              Block := RandomBlock;
              if (Block <> nil) and (Block.FirstChild <> nil) then
                TText(Block.FirstChild).Data := 'changed ' + IntToStr(Step);
            end;
          3:
            begin
              Block := RandomBlock;
              if Block <> nil then
                Block.SetAttribute('style', Format('height:%dpx;background:%s;%s', [20 + Random(40),
                  Colors[Random(Length(Colors))], Decorations[Random(Length(Decorations))]]));
            end;
          4: Layout.SetScrollOffset(Document.GetElementById('inner'), 0, Random(200));
          5:
            begin
              Block := RandomBlock;
              if (Block <> nil) and (Block.ParentNode <> nil) and (Random(3) = 0) then
                Block.ParentNode.RemoveChild(Block);
            end;
        end;
        { The layout runs at a frame, or waits for a later one; something
          else may build the list again meanwhile (hit testing). }
        if Random(3) > 0 then
          Layout.Update;
        if Random(5) = 0 then
        begin
          Painter.Refresh;
          Hit := Painter.HitTest(Random(ViewWidth), Random(ViewHeight));
        end;
        if Random(4) > 0 then
          Paint;
      end;
      Layout.Update;
      Paint;
      Check(Mismatches = 0, Format('backing: every one of %d paints is the page painted whole (%d differ)',
        [Paints, Mismatches]));
      Check(ListMismatches = 0, Format('backing: every list built from the last is one built anew (%d differ)',
        [ListMismatches]));
      Check(CopiedTotal > 0, Format('backing: lists built again copy what did not change (%d items)', [CopiedTotal]));
      if Pass = 0 then
      begin
        Check((FixedPaints > 0) and (FixedMismatches = 0), Format(
          'backing: with a display port, every fixed layer is the fixed boxes painted whole (%d of %d differ)',
          [FixedMismatches, FixedPaints]));
        Check((StickyLayerPaints > 0) and (ComposedMismatches = 0), Format(
          'backing: the sticky bar drawn apart, the port with its layer is what scrolls painted whole ' +
          '(%d of %d differ)', [ComposedMismatches, StickyLayerPaints]));
        Continue;
      end;
      { A block appended far below the viewport draws nothing in view: the
        layout that places it paints nothing. }
      Layout.SetScrollOffset(nil, 0, 0);
      Layout.Update;
      Paint;
      Element := Document.CreateElement('div');
      Element.SetAttribute('style', 'height:25px;background:#a0a0ff');
      Document.GetElementById('end').AppendChild(Element);
      Layout.Update;
      Backing.Sync(Layout, Painter, 1, True);
      AppendedPixels := Backing.PaintDirty(Painter);
      Check(AppendedPixels = 0, 'backing: content appended out of view paints nothing (' +
        IntToStr(AppendedPixels) + ' pixels)');
      { Boxes with nothing after them resized: a border and a clip. }
      Layout.SetScrollOffset(nil, 0, 0);
      for Step := 1 to 12 do
      begin
        Document.GetElementById('box').SetAttribute('style', Format('position:absolute;left:%dpx;top:60px;' +
          'width:%dpx;height:%dpx;border:4px solid #803030;border-radius:6px',
          [140 + Random(20), 40 + Random(80), 30 + Random(60)]));
        Document.GetElementById('clip').SetAttribute('style', Format('position:absolute;left:20px;top:120px;' +
          'width:%dpx;height:%dpx;overflow:hidden', [50 + Random(80), 20 + Random(60)]));
        Layout.Update;
        Paint;
      end;
      Check(Mismatches = 0, Format('backing: borders and clips resized paint as whole (%d differ)', [Mismatches]));
      { A large border grown a little paints its edges, not what it holds. }
      Document.GetElementById('box').SetAttribute('style', 'position:absolute;left:40px;top:40px;width:200px;' +
        'height:120px;border:3px solid #803030');
      Layout.Update;
      Paint;
      Document.GetElementById('box').SetAttribute('style', 'position:absolute;left:40px;top:40px;width:204px;' +
        'height:124px;border:3px solid #803030');
      Layout.Update;
      Backing.Sync(Layout, Painter, 1, True);
      Painted := Backing.PaintDirty(Painter);
      Check((Painted > 0) and (Painted < 206 * 126 div 3), 'backing: a border grown paints its edges (' +
        IntToStr(Painted) + ' pixels)');
      Painter.PaintAsBuilt(Fresh, MakeRectangle(0, 0, ViewWidth, ViewHeight));
      Check(SameSurfaces(Backing.Surface, Fresh, Column, Row), 'backing: and is the page painted whole after it');
      { A colour changed in view paints about that box, not everything. }
      Block := Document.GetElementById('box');
      Block.SetAttribute('style', Block.GetAttribute('style') + ';border-color:#000000');
      Layout.Update;
      Backing.Sync(Layout, Painter, 1, True);
      Painted := Backing.PaintDirty(Painter);
      Check((Painted > 0) and (Painted < ViewWidth * ViewHeight div 2), 'backing: a block changed paints its part (' +
        IntToStr(Painted) + ' pixels)');
      Painter.PaintAsBuilt(Fresh, MakeRectangle(0, 0, ViewWidth, ViewHeight));
      Check(SameSurfaces(Backing.Surface, Fresh, Column, Row), 'backing: and is the page painted whole');
    finally
      FreeSurface(Fresh);
      Backing.Free;
      Painter.Free;
      FreeLayout(Layout, Document);
    end;
  end;
  FreeSurface(FreshFixed);
  FreeSurface(Composed);
  FreeSurface(Whole);
end;

end.
