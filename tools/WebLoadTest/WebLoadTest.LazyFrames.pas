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
  Lazy images in frames (WebView.LazyImages, as the web view drives it):
  a page loaded for a view (LazyImagesByView) whose frames inherit it.
  An image near the top of a frame at the top of the page loads; one far
  down in that frame waits until the frame is scrolled near it; a frame
  far down the page loads nothing until the page is scrolled near it.
}
unit WebLoadTest.LazyFrames;

{$mode objfpc}
{$H+}

interface

procedure RunLazyFrameTests;

implementation

uses
  SysUtils,
  TestChecks,
  Web.Dom,
  Web.Loading.Contexts,
  Web.Loading.LayoutSink,
  Web.Loading.Images,
  Web.Navigation.Navigables,
  Web.Layout.Resources,
  Web.Layout.Document,
  Web.Paint.Painter,
  Web.Script.Layout,
  Web.Frames.Views,
  WebView.LazyImages,
  WebLoadTest.Server;

const
  TopPage = '<!DOCTYPE html><body style="margin:0">' +
    '<iframe id=first src="tall.html" style="border:0;display:block;width:200px;height:100px"></iframe>' +
    '<div style="height:5000px"></div>' +
    '<iframe id=second src="short.html" style="border:0;display:block;width:200px;height:100px"></iframe></body>';
  TallFrame = '<!DOCTYPE html><body style="margin:0">' +
    '<img id=near loading=lazy src="a.png" width=20 height=20 style="display:block">' +
    '<div style="height:4000px"></div>' +
    '<img id=far loading=lazy src="b.png" width=20 height=20 style="display:block"></body>';
  ShortFrame = '<!DOCTYPE html><body style="margin:0">' +
    '<img id=low loading=lazy src="c.png" width=20 height=20 style="display:block"></body>';

type
  TLazyConditions = class
  public
    Navigable: TNavigable;
    function FramesLoaded: Boolean;
  end;

function TLazyConditions.FramesLoaded: Boolean;
begin
  Result := (Navigable.State = LoadingComplete) and (Navigable.ChildCount = 2) and
    (Navigable.Child(0).State = LoadingComplete) and (Navigable.Child(1).State = LoadingComplete) and
    (Navigable.Child(0).ActiveDocument <> nil) and (Navigable.Child(1).ActiveDocument <> nil);
end;

{ Whether the element in Navigable's document still waits as a lazy image. }
function StillLazy(Navigable: TNavigable; const Id: string): Boolean;
var
  Lazy: TLazyImageArray;
  Element: TElement;
  Index: Integer;
begin
  Result := False;
  if (Navigable.Loader = nil) or (Navigable.ActiveDocument = nil) then
    Exit;
  Element := Navigable.ActiveDocument.GetElementById(Id);
  Lazy := Navigable.Loader.Images.LazyImages;
  for Index := 0 to High(Lazy) do
    if Lazy[Index] = Element then
      Exit(True);
end;

procedure CheckLazyImagesInFrames;
var
  Environment: TTestEnvironment;
  Conditions: TLazyConditions;
  Sink: TLayoutResourceSink;
  Navigable: TNavigable;
  Settings: TLoadingSettings;
  Document: TDocument;
  Layout: TDocumentLayout;
  Painter: TDocumentPainter;
  ScriptLayout: TDocumentScriptLayout;
  First, Second: TNavigable;
  View: TFrameView;

  procedure UpdateAndLoad;
  begin
    if Layout.NeedsUpdate then
      Layout.Update;
    Painter.Refresh;
    LoadLazyImagesNear(Navigable, Layout, ScriptLayout, 300, 200);
  end;

begin
  Environment := TTestEnvironment.Create;
  Conditions := TLazyConditions.Create;
  Sink := TLayoutResourceSink.Create;
  Settings := DefaultLoadingSettings;
  Settings.LoadIcons := False;
  Settings.LazyImagesByView := True;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, Settings);
  Sink.AttachNavigable(Navigable);
  Conditions.Navigable := Navigable;
  Layout := nil;
  Painter := nil;
  ScriptLayout := TDocumentScriptLayout.Create;
  try
    Environment.Site.AddRoute('l.test/top.html', 200, 'Content-Type: text/html', TopPage);
    Environment.Site.AddRoute('l.test/tall.html', 200, 'Content-Type: text/html', TallFrame);
    Environment.Site.AddRoute('l.test/short.html', 200, 'Content-Type: text/html', ShortFrame);
    Navigable.NavigateTo('https://l.test/top.html');
    Check(Environment.RunUntil(@Conditions.FramesLoaded), 'lazy frames: the page and its frames load');
    if not Conditions.FramesLoaded then
      Exit;
    First := Navigable.Child(0);
    Second := Navigable.Child(1);
    Check(First.Loader.Images.ViewportDriven and Second.Loader.Images.ViewportDriven,
      'lazy frames: the frames inherit the view''s lazy images');
    Check(StillLazy(First, 'near') and StillLazy(First, 'far') and StillLazy(Second, 'low'),
      'lazy frames: the frames'' load events load no lazy image');
    Document := Navigable.ActiveDocument;
    Sink.PrepareDocument(Document);
    Layout := TDocumentLayout.Create(Document);
    Layout.SetViewport(300, 200, 1);
    Painter := TDocumentPainter.Create(Layout);
    ScriptLayout.Layout := Layout;
    ScriptLayout.Painter := Painter;
    UpdateAndLoad;
    Check(not StillLazy(First, 'near'), 'lazy frames: an image near the frame''s viewport loads');
    Check(StillLazy(First, 'far'), 'lazy frames: one far down the frame waits');
    Check(StillLazy(Second, 'low'), 'lazy frames: a frame far down the page loads nothing');
    Check(WaitsForLazyImages(Navigable), 'lazy frames: the view knows lazy images wait');
    { The frame scrolled near its far image. }
    View := FrameViewOfDocument(First.ActiveDocument);
    Check((View <> nil) and View.ScrollViewportBy(0, 3000), 'lazy frames: the frame scrolls');
    UpdateAndLoad;
    Check(not StillLazy(First, 'far'), 'lazy frames: scrolled near, the frame''s far image loads');
    Check(StillLazy(Second, 'low'), 'lazy frames: ... and the frame far down still waits');
    { The page scrolled to the second frame (a frame far from the
      viewport is not laid out, so its images wait until it comes near). }
    Layout.SetScrollOffset(nil, 0, 5000);
    UpdateAndLoad;
    Check(not StillLazy(Second, 'low'), 'lazy frames: the page scrolled near a frame loads its image');
    Check(not WaitsForLazyImages(Navigable), 'lazy frames: nothing waits after');
  finally
    ScriptLayout.Layout := nil;
    ScriptLayout.Painter := nil;
    Painter.Free;
    Layout.Free;
    if Navigable.ActiveDocument <> nil then
    begin
      Sink.DocumentGoing(Navigable.ActiveDocument);
      FreeDocumentResources(Navigable.ActiveDocument);
    end;
    Navigable.Free;
    Sink.Free;
    ScriptLayout.Free;
    Conditions.Free;
    Environment.Free;
  end;
end;

procedure RunLazyFrameTests;
begin
  CheckLazyImagesInFrames;
end;

end.
