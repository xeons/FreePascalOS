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
  A fetched page rendered end to end: a navigable whose sink is the
  layout's (Web.Loading.LayoutSink) loads a page with an external style
  sheet, an @import from a <style>, an <img>, a url() background and a
  web font (TrueType and WOFF) from the in-process site; the layout
  tree then has the sizes those resources give, the background's
  pixels are painted, and the web font measures as DejaVu Sans Mono.
}
unit WebLoadTest.Rendering;

{$mode objfpc}
{$H+}

interface

procedure RunRenderingTests;

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Image.Model,
  Image.Codecs,
  Image.Files,
  Drawing.Surfaces,
  Drawing.Rectangles,
  Web.Dom,
  Web.Loading.Contexts,
  Web.Loading.LayoutSink,
  Web.Navigation.Navigables,
  Web.Layout.Resources,
  Web.Layout.Document,
  Web.Layout.Dump,
  Web.Paint.Painter,
  Web.Frames.Views,
  Web.Text.Fonts,
  Web.Text.Woff,
  WebLoadTest.Server;

type
  TTestClock = class
  public
    Time: Double;
    function Now: Double;
  end;

  TRenderConditions = class
  public
    Navigable: TNavigable;
    Sink: TLayoutResourceSink;
    Document: TDocument;
    Layout: TDocumentLayout;
    function Complete: Boolean;
    function BackgroundArrived: Boolean;
    function RelativeBackgroundsArrived: Boolean;
    function ImportApplied: Boolean;
    function FrameLoaded: Boolean;
    function WebFontsJoined: Boolean;
    function InlineFontsArrived: Boolean;
  end;

var
  Environment: TTestEnvironment;
  Conditions: TRenderConditions;

function TTestClock.Now: Double;
begin
  Result := Time;
end;

function TRenderConditions.FrameLoaded: Boolean;
begin
  Result := Complete and (Navigable.ChildCount > 0) and (Navigable.Child(0).State = LoadingComplete) and
    (Navigable.Child(0).ActiveDocument <> nil) and (Navigable.Child(0).ActiveDocument.GetElementById('b') <> nil);
end;

{ The faces start when layout first measures text with them. }
function TRenderConditions.WebFontsJoined: Boolean;
begin
  Result := (WebFontLibrary.ResolveFamily('testface', False) = 'testface') and
    (WebFontLibrary.ResolveFamily('woffface', False) = 'woffface');
end;

{ The faces of the page's <style> elements (one with an @import, one
  without) joined the library. }
function TRenderConditions.InlineFontsArrived: Boolean;
begin
  Result := (WebFontLibrary.ResolveFamily('inlineface', False) = 'inlineface') and
    (WebFontLibrary.ResolveFamily('plainface', False) = 'plainface');
end;

function TRenderConditions.Complete: Boolean;
begin
  Result := (Navigable.State = LoadingComplete) and Navigable.Loader.LoadFired;
end;

function TRenderConditions.BackgroundArrived: Boolean;
begin
  Result := (Sink.PendingStyleImageCount = 0) and (DocumentResourcesOf(Document).UrlImage('bg.png', '') <> nil);
end;

{ The same relative url() text in a sheet of another folder and in the
  page's <style>: two images, each relative to its own sheet. }
function TRenderConditions.RelativeBackgroundsArrived: Boolean;
var
  Resources: TDocumentResources;
begin
  Resources := DocumentResourcesOf(Document);
  Result := (Sink.PendingStyleImageCount = 0) and (Resources.UrlImage('img/dot.png', '') <> nil) and
    (Resources.UrlImage('img/dot.png', 'https://r.test/css/deep.css') <> nil);
end;

{ The <style> sheet's import is asked for when the styler parses it
  (the first layout) and applies once loaded. }
function TRenderConditions.ImportApplied: Boolean;
var
  X, Y, Width, Height: Single;
begin
  Layout.Update;
  Result := Layout.NodeBounds(Document.GetElementById('imported'), X, Y, Width, Height) and (Abs(Width - 77) < 0.01);
end;

function PngText(Width, Height: Integer; Color: LongWord): string;
var
  Image: TImage;
  Bytes: TBytes;
begin
  Image := TImage.Create(Width, Height);
  try
    Image.Fill(Color);
    Bytes := EncodeImage(Image, ImageFormatPng);
  finally
    Image.Free;
  end;
  SetString(Result, PChar(@Bytes[0]), Length(Bytes));
end;

function BytesToText(const Bytes: TBytes): string;
begin
  Result := '';
  if Length(Bytes) > 0 then
    SetString(Result, PChar(@Bytes[0]), Length(Bytes));
end;

function ReadBig32(const Data: TBytes; Offset: Integer): LongWord;
begin
  Result := (LongWord(Data[Offset]) shl 24) or (LongWord(Data[Offset + 1]) shl 16) or
    (LongWord(Data[Offset + 2]) shl 8) or LongWord(Data[Offset + 3]);
end;

procedure PutBig32(var Data: TBytes; Offset: Integer; Value: LongWord);
begin
  Data[Offset] := Byte(Value shr 24);
  Data[Offset + 1] := Byte(Value shr 16);
  Data[Offset + 2] := Byte(Value shr 8);
  Data[Offset + 3] := Byte(Value);
end;

{ A WOFF 1 file of the sfnt's tables, stored (not compressed). }
function StoredWoff(const Sfnt: TBytes): TBytes;
var
  TableCount, Index, Entry, Source: Integer;
  Offset, Length_: LongWord;
  Position: Integer;
begin
  TableCount := (Sfnt[4] shl 8) or Sfnt[5];
  Position := 44 + TableCount * 20;
  Result := nil;
  SetLength(Result, Position);
  for Index := 0 to TableCount - 1 do
  begin
    Source := 12 + Index * 16;
    Offset := ReadBig32(Sfnt, Source + 8);
    Length_ := ReadBig32(Sfnt, Source + 12);
    Entry := 44 + Index * 20;
    SetLength(Result, Position + Integer((Length_ + 3) and not 3));
    FillChar(Result[Position], Integer((Length_ + 3) and not 3), 0);
    Move(Sfnt[Offset], Result[Position], Length_);
    Move(Sfnt[Source], Result[Entry], 4);
    PutBig32(Result, Entry + 4, Position);
    PutBig32(Result, Entry + 8, Length_);
    PutBig32(Result, Entry + 12, Length_);
    PutBig32(Result, Entry + 16, ReadBig32(Sfnt, Source + 4));
    Position := Length(Result);
  end;
  PutBig32(Result, 0, $774F4646);
  PutBig32(Result, 4, ReadBig32(Sfnt, 0));
  PutBig32(Result, 8, Length(Result));
  Result[12] := Byte(TableCount shr 8);
  Result[13] := Byte(TableCount);
  PutBig32(Result, 16, Length(Sfnt) + 16);
end;

procedure CheckWoff(const Sfnt: TBytes);
var
  Woff, Back: TBytes;
begin
  Woff := StoredWoff(Sfnt);
  Check(DetectWebFontKind(Woff) = WebFontWoff, 'woff: recognized');
  Back := WebFontToSfnt(Woff);
  Check((Length(Back) > 0) and (ReadBig32(Back, 0) = ReadBig32(Sfnt, 0)), 'woff: unwrapped to sfnt');
  Check(WebFontToSfnt(Sfnt) = Sfnt, 'woff: TrueType data passes as it is');
end;

function WidthOf(Layout: TDocumentLayout; Document: TDocument; const Id: string; out Height: Single): Single;
var
  X, Y: Single;
begin
  Result := -1;
  Height := -1;
  if not Layout.NodeBounds(Document.GetElementById(Id), X, Y, Result, Height) then
    Result := -1;
end;

procedure CheckRenderedPage;
var
  Navigable: TNavigable;
  Sink: TLayoutResourceSink;
  Document: TDocument;
  Layout: TDocumentLayout;
  Painter: TDocumentPainter;
  Surface: TSurface;
  Dump: string;
  Width, Height, MonoWidth, SansWidth, WoffWidth, BoxX, BoxY: Single;
  Pixel: LongWord;
  FontBytes: TBytes;
begin
  FontBytes := ReadFileBytes('userland/data/fonts/dejavu-sans-mono/DejaVuSansMono.ttf');
  CheckWoff(FontBytes);
  Environment.Site.AddRoute('r.test/page.html', 200, 'Content-Type: text/html; charset=utf-8',
    '<!DOCTYPE html><html><head><link rel=stylesheet href=r.css><link rel=stylesheet href=css/deep.css>' +
    '<style>@import "imp.css"; #bg { width: 10px; height: 10px; background-image: url(bg.png) } ' +
    '#near { width: 10px; height: 10px; background-image: url(img/dot.png) } ' +
    '@media screen { @font-face { font-family: Inlineface; src: url(face.ttf) format("truetype") } } ' +
    '#imono { font-family: Inlineface, sans-serif }</style>' +
    '<style>@font-face { font-family: Plainface; src: url(face.woff) } #pmono { font-family: Plainface, sans-serif }' +
    '</style>' +
    '</head><body style="margin:0"><div id=box>x</div><img id=pic src=pic.png><div id=bg></div>' +
    '<div id=near></div><div id=deep></div>' +
    '<p id=imported>i</p><span id=sans>iiii</span> <span id=mono>iiii</span> <span id=wmono>iiii</span>' +
    ' <span id=imono>iiii</span> <span id=pmono>iiii</span>' +
    '</body></html>');
  Environment.Site.AddRoute('r.test/r.css', 200, 'Content-Type: text/css',
    '#box { width: 123px; height: 45px } span { display: inline-block } ' +
    '@font-face { font-family: Testface; src: url(nothing.woff2) format("woff2"), url(face.ttf) format("truetype") } ' +
    '@font-face { font-family: Woffface; src: url(face.woff) format("woff") } ' +
    '@font-face { font-family: Unused; src: url(unused.ttf) format("truetype") } ' +
    '@font-face { font-family: Testface; font-weight: 700; src: url(bold.ttf) format("truetype") } ' +
    '#mono { font-family: Testface, sans-serif } #wmono { font-family: Woffface, sans-serif }');
  { url() in a sheet resolves against the sheet's address, not the
    page's (weather.gov's backgrounds: url(images/bg.png) in /css/). }
  Environment.Site.AddRoute('r.test/css/deep.css', 200, 'Content-Type: text/css',
    '#deep { width: 10px; height: 10px; background-image: url(img/dot.png) }');
  Environment.Site.AddRoute('r.test/css/img/dot.png', 200, 'Content-Type: image/png', PngText(4, 4, $FF0000FF));
  Environment.Site.AddRoute('r.test/img/dot.png', 200, 'Content-Type: image/png', PngText(4, 4, $FFFFFF00));
  Environment.Site.AddRoute('r.test/imp.css', 200, 'Content-Type: text/css', '#imported { width: 77px }');
  Environment.Site.AddRoute('r.test/pic.png', 200, 'Content-Type: image/png', PngText(40, 30, $FF00FF00));
  Environment.Site.AddRoute('r.test/bg.png', 200, 'Content-Type: image/png', PngText(4, 4, $FFFF0000));
  Environment.Site.AddRoute('r.test/face.ttf', 200, 'Content-Type: font/ttf', BytesToText(FontBytes));
  Environment.Site.AddRoute('r.test/face.woff', 200, 'Content-Type: font/woff', BytesToText(StoredWoff(FontBytes)));
  Sink := TLayoutResourceSink.Create;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Sink.AttachNavigable(Navigable);
  Conditions.Navigable := Navigable;
  Conditions.Sink := Sink;
  Layout := nil;
  Painter := nil;
  try
    Navigable.NavigateTo('https://r.test/page.html');
    Check(Environment.RunUntil(@Conditions.Complete), 'render: the page loads');
    Document := Navigable.ActiveDocument;
    Conditions.Document := Document;
    Sink.PrepareDocument(Document);
    Layout := TDocumentLayout.Create(Document);
    Layout.SetViewport(800, 600, 1);
    Layout.Update;
    Width := WidthOf(Layout, Document, 'box', Height);
    Check((Abs(Width - 123) < 0.01) and (Abs(Height - 45) < 0.01), 'render: the linked sheet applies (' +
      FloatToStr(Width) + 'x' + FloatToStr(Height) + ')');
    Conditions.Layout := Layout;
    Check(Environment.RunUntil(@Conditions.ImportApplied), 'render: the <style> sheet''s import applies');
    Width := WidthOf(Layout, Document, 'pic', Height);
    Check((Abs(Width - 40) < 0.01) and (Abs(Height - 30) < 0.01), 'render: the image has its natural size (' +
      FloatToStr(Width) + 'x' + FloatToStr(Height) + ')');
    Dump := DumpLayoutTree(Layout.Root);
    Check(Pos('replaced <img> at (0,45) size 40x30', Dump) > 0, 'render: the layout dump has the image');
    Check(Pos('block <div> at (0,0) size 123x45', Dump) > 0, 'render: the layout dump has the styled box');
    { The background was asked for by the layout; it comes later. }
    Check(Environment.RunUntil(@Conditions.BackgroundArrived), 'render: the url() image is fetched');
    Check(Environment.RunUntil(@Conditions.RelativeBackgroundsArrived),
      'render: the relative url() images of two sheets are fetched');
    Layout.Update;
    Painter := TDocumentPainter.Create(Layout);
    CreateSurface(Surface, 200, 200, $FFFFFFFF);
    try
      Painter.Paint(Surface, MakeRectangle(0, 0, 200, 200));
      Layout.NodeBounds(Document.GetElementById('bg'), BoxX, BoxY, Width, Height);
      Pixel := GetSurfacePixel(Surface, Round(BoxX + 5), Round(BoxY + 5));
      Check(Pixel and $FFFFFF = $FF0000, 'render: the background painted (' + IntToHex(Pixel, 8) + ')');
      Layout.NodeBounds(Document.GetElementById('pic'), BoxX, BoxY, Width, Height);
      Pixel := GetSurfacePixel(Surface, Round(BoxX + 20), Round(BoxY + 15));
      Check(Pixel and $FFFFFF = $00FF00, 'render: the image painted (' + IntToHex(Pixel, 8) + ')');
      Layout.NodeBounds(Document.GetElementById('deep'), BoxX, BoxY, Width, Height);
      Pixel := GetSurfacePixel(Surface, Round(BoxX + 5), Round(BoxY + 5));
      Check(Pixel and $FFFFFF = $0000FF, 'render: a sheet''s url() is relative to the sheet (' +
        IntToHex(Pixel, 8) + ')');
      Layout.NodeBounds(Document.GetElementById('near'), BoxX, BoxY, Width, Height);
      Pixel := GetSurfacePixel(Surface, Round(BoxX + 5), Round(BoxY + 5));
      Check(Pixel and $FFFFFF = $FFFF00, 'render: the same url() in the page''s <style> is relative to the page (' +
        IntToHex(Pixel, 8) + ')');
    finally
      FreeSurface(Surface);
    end;
    Check(Environment.RunUntil(@Conditions.WebFontsJoined), 'render: the web fonts text uses are fetched');
    Check(WebFontLibrary.ResolveFamily('testface', False) = 'testface', 'render: the web font joined the library');
    Check(WebFontLibrary.ResolveFamily('woffface', False) = 'woffface', 'render: the WOFF font joined the library');
    Layout.Update;
    SansWidth := WidthOf(Layout, Document, 'sans', Height);
    MonoWidth := WidthOf(Layout, Document, 'mono', Height);
    WoffWidth := WidthOf(Layout, Document, 'wmono', Height);
    Check(MonoWidth > SansWidth + 4, 'render: text measured with the web font (' + FloatToStr(SansWidth) + ' ' +
      FloatToStr(MonoWidth) + ')');
    Check(Abs(WoffWidth - MonoWidth) < 0.01, 'render: the WOFF face measures the same (' + FloatToStr(WoffWidth) + ')');
    Check((Environment.Site.RequestCount('unused.ttf') = 0) and (Environment.Site.RequestCount('bold.ttf') = 0),
      'render: @font-face faces no text uses are not fetched (' + IntToStr(Environment.Site.RequestCount('unused.ttf')) + ' ' + IntToStr(Environment.Site.RequestCount('bold.ttf')) + ')');
    { @font-face in <style> elements (inside @media, and in a sheet
      without imports) loads as in linked sheets. }
    Check(Environment.RunUntil(@Conditions.InlineFontsArrived), 'render: the <style> elements'' web fonts load');
    Layout.Update;
    Check(Abs(WidthOf(Layout, Document, 'imono', Height) - MonoWidth) < 0.01,
      'render: text in a <style> sheet''s web font (inside @media)');
    Check(Abs(WidthOf(Layout, Document, 'pmono', Height) - MonoWidth) < 0.01,
      'render: text in a <style> sheet''s web font (no imports)');
  finally
    Painter.Free;
    Layout.Free;
    if Navigable.ActiveDocument <> nil then
    begin
      Sink.DocumentGoing(Navigable.ActiveDocument);
      FreeDocumentResources(Navigable.ActiveDocument);
    end;
    Navigable.Free;
    Sink.Free;
  end;
end;

{ A transition in a frame's document moves on with the top-level
  document's frames (the web view and webbrowse advance only the
  top-level layout), and its transitionend is queued at the frame's
  document. hCaptcha's challenge shows a tile's selection (a badge
  fading in, the image shrinking) and fades itself in that way. }
procedure CheckFrameTransition;
var
  Navigable: TNavigable;
  Sink: TLayoutResourceSink;
  Document, ChildDocument: TDocument;
  Layout: TDocumentLayout;
  Painter: TDocumentPainter;
  View: TFrameView;
  Surface: TSurface;
  Clock: TTestClock;
  Pixel: LongWord;
  Settings: TLoadingSettings;

  procedure Frame(Time: Double);
  begin
    Clock.Time := Time;
    Layout.AdvanceAnimations;
    if Layout.NeedsUpdate then
      Layout.Update;
    Painter.Paint(Surface, MakeRectangle(0, 0, 100, 100));
  end;

begin
  Environment.Site.AddRoute('f.test/top.html', 200, 'Content-Type: text/html',
    '<!DOCTYPE html><body style="margin:0"><iframe src="kid.html" style="border:0;width:80px;height:80px">' +
    '</iframe></body>');
  Environment.Site.AddRoute('f.test/kid.html', 200, 'Content-Type: text/html',
    '<!DOCTYPE html><style>#b { width: 50px; height: 50px; background: black;' +
    ' transition: background-color 1s linear } #b.on { background: white }</style>' +
    '<body style="margin:0"><div id=b></div></body>');
  Clock := TTestClock.Create;
  Sink := TLayoutResourceSink.Create;
  { No favicon: its answer, whenever it came, was a ready task where the
    check below wants none. }
  Settings := DefaultLoadingSettings;
  Settings.LoadIcons := False;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, Settings);
  Sink.AttachNavigable(Navigable);
  Conditions.Navigable := Navigable;
  Layout := nil;
  Painter := nil;
  CreateSurface(Surface, 100, 100, $FF808080);
  try
    Navigable.NavigateTo('https://f.test/top.html');
    Check(Environment.RunUntil(@Conditions.FrameLoaded), 'frame transition: the page and its frame load');
    Document := Navigable.ActiveDocument;
    ChildDocument := Navigable.Child(0).ActiveDocument;
    Sink.PrepareDocument(Document);
    Layout := TDocumentLayout.Create(Document);
    Layout.SetViewport(100, 100, 1);
    Layout.Update;
    Painter := TDocumentPainter.Create(Layout);
    View := FrameViewOfDocument(ChildDocument);
    Check((View <> nil) and (View.Layout <> nil), 'frame transition: the frame has a view');
    if (View = nil) or (View.Layout = nil) then
      Exit;
    View.Layout.SetAnimationClock(@Clock.Now);
    Frame(1000);
    ChildDocument.GetElementById('b').SetAttribute('class', 'on');
    Frame(1000);
    Pixel := GetSurfacePixel(Surface, 25, 25);
    Check(Pixel and $FFFFFF = 0, 'frame transition: starts from the old value (' + IntToHex(Pixel, 8) + ')');
    Check(Layout.AnimationsRunning, 'frame transition: the top-level layout knows a frame animates');
    Frame(1500);
    Pixel := GetSurfacePixel(Surface, 25, 25);
    Check(Abs(Integer(Pixel and $FF) - 128) <= 4, 'frame transition: half way with the top-level frames (' +
      IntToHex(Pixel, 8) + ')');
    Frame(2100);
    Pixel := GetSurfacePixel(Surface, 25, 25);
    Check(Pixel and $FFFFFF = $FFFFFF, 'frame transition: at the new value after it (' + IntToHex(Pixel, 8) + ')');
    Check(not Layout.AnimationsRunning, 'frame transition: nothing runs after it');
    Check(not Environment.Loop.HasReadyTask, 'frame transition: no task before the events are queued');
    Layout.FramesQueueAnimationEvents(Environment.Loop);
    Check(Environment.Loop.HasReadyTask, 'frame transition: transitionend queued for the frame''s document');
    Environment.Loop.RunPendingTasks;
  finally
    FreeSurface(Surface);
    Painter.Free;
    Layout.Free;
    if Navigable.ActiveDocument <> nil then
    begin
      Sink.DocumentGoing(Navigable.ActiveDocument);
      FreeDocumentResources(Navigable.ActiveDocument);
    end;
    Navigable.Free;
    Sink.Free;
    Clock.Free;
  end;
end;

procedure RunRenderingTests;
begin
  WebFontDirectory := TestFontDirectory;
  ResetWebFontLibrary;
  Environment := TTestEnvironment.Create;
  Conditions := TRenderConditions.Create;
  try
    CheckRenderedPage;
    CheckFrameTransition;
  finally
    Conditions.Free;
    Environment.Free;
  end;
end;

end.
