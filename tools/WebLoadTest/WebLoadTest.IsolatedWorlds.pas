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
  An isolated world over a loaded page (Web.Script.IsolatedWorlds): the
  page's patches to prototypes, its globals and its expandos are not
  seen there and the world's are not seen by the page; both see the
  same DOM changes; a listener added from the world is called for the
  page's events with an event object of its own; a timer of the world
  fires; collecting garbage keeps it all working; the world goes with
  its page. A frame's world with listeners on the frame's window and a
  timer outlives the frame's document (the frame navigates): it shares
  the frame's new window, not the freed one, and is closed, so the
  collector marks nothing freed (a YouTube page with the content
  blocker's scriptlets crashed this way).
}
unit WebLoadTest.IsolatedWorlds;

{$mode objfpc}
{$H+}

interface

procedure RunIsolatedWorldTests;

implementation

uses
  SysUtils,
  TestChecks,
  Js.Values,
  Web.Dom,
  Web.Loading.Contexts,
  Web.Loading.ResourceSink,
  Web.Navigation.Navigables,
  Web.Bindings.Context,
  Web.Script.Context,
  Web.Script.PageScripting,
  Web.Script.IsolatedWorlds,
  WebLoadTest.Server;

const
  PageHtml = '<!DOCTYPE html><title>Iso</title><p id="x">text</p><script>' +
    'Element.prototype.pagePatch = 1; window.pageGlobal = 2;' +
    'var x = document.getElementById("x"); x.pageExpando = 3;' +
    'x.addEventListener("click", function (e) { e.pageMark = 1; x.setAttribute("data-page", "clicked"); });' +
    'var nativeAppend = Element.prototype.append; Element.prototype.append = function () { throw "patched"; };' +
    '</script>';
  WorldScript =
    'var x = document.getElementById("x"); var seen = [];' +
    'seen.push(typeof Element.prototype.pagePatch, typeof window.pageGlobal, typeof x.pageExpando, x.textContent);' +
    'var s = document.createElement("span"); s.textContent = "added"; x.append(s);' +
    'x.worldExpando = 4; window.worldGlobal = 5; Element.prototype.worldPatch = 6;' +
    'x.addEventListener("click", function (e) { x.setAttribute("data-world", "clicked " + typeof e.pageMark); });' +
    'setTimeout(function () { x.setAttribute("data-timer", "fired"); }, 0);' +
    'x.setAttribute("data-seen", seen.join(","));';

  FramePageHtml = '<!DOCTYPE html><title>Framed</title><iframe src="frame-one.html"></iframe>';
  FrameOneHtml = '<!DOCTYPE html><title>One</title><p>one</p>';
  FrameTwoHtml = '<!DOCTYPE html><title>Two</title><p id="two">two</p>';
  FrameWorldScript =
    'window.addEventListener("message", function () {});' +
    'window.addEventListener("resize", function () {}, true);' +
    'setTimeout(function () {}, 100000);';

type
  TIsolatedConditions = class
  public
    Navigable: TNavigable;
    function Loaded: Boolean;
    function TimerFired: Boolean;
    function FrameLoaded: Boolean;
    function FrameNavigated: Boolean;
  end;

function TIsolatedConditions.Loaded: Boolean;
begin
  Result := (Navigable.ActiveDocument <> nil) and (Navigable.State = LoadingComplete) and
    (Navigable.ActiveDocument.GetElementById('x') <> nil);
end;

function TIsolatedConditions.TimerFired: Boolean;
begin
  Result := (Navigable.ActiveDocument <> nil) and
    (Navigable.ActiveDocument.GetElementById('x').GetAttribute('data-timer') = 'fired');
end;

function FrameDocumentHas(Navigable: TNavigable; const Text: string): Boolean;
var
  Page: TScriptContext;
  Value: TJsValue;
  ErrorText: string;
begin
  Result := False;
  if (Navigable.ActiveDocument = nil) or (Navigable.State <> LoadingComplete) then
    Exit;
  Page := nil;
  if Navigable.Executor is TPageScriptExecutor then
    Page := TPageScriptExecutor(Navigable.Executor).ContextOf(Navigable.ActiveDocument);
  if Page = nil then
    Exit;
  if Page.Engine.TryEvaluate('var f = document.querySelector("iframe"); ' +
    'f && f.contentDocument && f.contentDocument.readyState === "complete" ? f.contentDocument.title : ""',
    'test', Value, ErrorText) then
    Result := Page.Engine.ToText(Value) = Text;
end;

function TIsolatedConditions.FrameLoaded: Boolean;
begin
  Result := FrameDocumentHas(Navigable, 'One');
end;

function TIsolatedConditions.FrameNavigated: Boolean;
begin
  Result := FrameDocumentHas(Navigable, 'Two');
end;

function PageText(Context: TScriptContext; const Code: string): string;
var
  Value: TJsValue;
  ErrorText: string;
begin
  if Context.Engine.TryEvaluate(Code, 'test', Value, ErrorText) then
    Result := Context.Engine.ToText(Value)
  else
    Result := 'error: ' + ErrorText;
end;

procedure CheckIsolatedWorld;
var
  Environment: TTestEnvironment;
  Conditions: TIsolatedConditions;
  Sink: TNullResourceSink;
  Navigable: TNavigable;
  Executor: TPageScriptExecutor;
  Page: TScriptContext;
  Paragraph: TElement;
  ErrorText: string;
begin
  Environment := TTestEnvironment.Create;
  Conditions := TIsolatedConditions.Create;
  Sink := TNullResourceSink.Create;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Executor := TPageScriptExecutor.Create(Navigable);
  Navigable.Executor := Executor;
  Conditions.Navigable := Navigable;
  try
    Environment.Site.AddRoute('i.test/page.html', 200, 'Content-Type: text/html', PageHtml);
    Navigable.NavigateTo('https://i.test/page.html');
    Check(Environment.RunUntil(@Conditions.Loaded), 'isolated world: the page loaded');
    if Navigable.ActiveDocument = nil then
      Exit;
    Page := Executor.ContextOf(Navigable.ActiveDocument);
    Paragraph := Navigable.ActiveDocument.GetElementById('x');
    Check(RunInIsolatedWorld(Page, WorldScript, 'world', ErrorText), 'isolated world: its script ran (' +
      ErrorText + ')');
    Check(Paragraph.GetAttribute('data-seen') = 'undefined,undefined,undefined,text',
      'isolated world: the page''s patches, globals and expandos are not seen (' +
      Paragraph.GetAttribute('data-seen') + ')');
    Check(Paragraph.TextContent = 'textadded', 'isolated world: its DOM change is the page''s (native append)');
    Check(PageText(Page, 'typeof window.worldGlobal + "," + typeof x.worldExpando + "," + ' +
      'typeof Element.prototype.worldPatch + "," + x.lastChild.textContent') = 'undefined,undefined,undefined,added',
      'isolated world: its globals, expandos and patches are not the page''s, its DOM change is');
    Check(IsolatedWorldOf(Page, False) <> nil, 'isolated world: one per page, kept');
    Page.Engine.CollectGarbage;
    IsolatedWorldOf(Page, False).Engine.CollectGarbage;
    PageText(Page, 'x.click(); ""');
    Check(Paragraph.GetAttribute('data-page') = 'clicked', 'isolated world: the page''s listener ran');
    Check(Paragraph.GetAttribute('data-world') = 'clicked undefined',
      'isolated world: its listener ran with an event object of its own (' + Paragraph.GetAttribute('data-world') + ')');
    Check(Environment.RunUntil(@Conditions.TimerFired), 'isolated world: its timer fired');
    Navigable.NavigateTo('about:blank');
    Environment.RunFor(200);
    Check(IsolatedWorldOf(Page, False) = nil, 'isolated world: gone with its page');
  finally
    Navigable.Free;
    Executor.Free;
    Sink.Free;
    Conditions.Free;
    Environment.Free;
  end;
end;

procedure CheckFrameWorldOutlivesDocument;
var
  Environment: TTestEnvironment;
  Conditions: TIsolatedConditions;
  Sink: TNullResourceSink;
  Navigable: TNavigable;
  Executor: TPageScriptExecutor;
  Page: TScriptContext;
  Frame: TBindingContext;
  ErrorText: string;
begin
  Environment := TTestEnvironment.Create;
  Conditions := TIsolatedConditions.Create;
  Sink := TNullResourceSink.Create;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Executor := TPageScriptExecutor.Create(Navigable);
  Navigable.Executor := Executor;
  Conditions.Navigable := Navigable;
  try
    Environment.Site.AddRoute('i.test/framed.html', 200, 'Content-Type: text/html', FramePageHtml);
    Environment.Site.AddRoute('i.test/frame-one.html', 200, 'Content-Type: text/html', FrameOneHtml);
    Environment.Site.AddRoute('i.test/frame-two.html', 200, 'Content-Type: text/html', FrameTwoHtml);
    Navigable.NavigateTo('https://i.test/framed.html');
    Check(Environment.RunUntil(@Conditions.FrameLoaded), 'frame world: the page and its frame loaded');
    if Navigable.ActiveDocument = nil then
      Exit;
    Page := Executor.ContextOf(Navigable.ActiveDocument);
    Frame := Page.FrameAt(0);
    Check(Frame <> nil, 'frame world: the frame has a context');
    if Frame = nil then
      Exit;
    Check(RunInIsolatedWorld(Frame, FrameWorldScript, 'world', ErrorText), 'frame world: its script ran (' +
      ErrorText + ')');
    PageText(Page, 'document.querySelector("iframe").src = "frame-two.html"; ""');
    Check(Environment.RunUntil(@Conditions.FrameNavigated), 'frame world: the frame navigated');
    { The old document's window is gone: marking its listeners faulted. }
    Page.Engine.CollectGarbage;
    Check(PageText(Page, 'document.querySelector("iframe").contentDocument.getElementById("two").textContent') =
      'two', 'frame world: the page goes on after a collection');
    Environment.RunFor(100);
    Page.Engine.CollectGarbage;
    Check(True, 'frame world: collecting twice did not fault');
  finally
    Navigable.Free;
    Executor.Free;
    Sink.Free;
    Conditions.Free;
    Environment.Free;
  end;
end;

procedure RunIsolatedWorldTests;
begin
  CheckIsolatedWorld;
  CheckFrameWorldOutlivesDocument;
end;

end.
