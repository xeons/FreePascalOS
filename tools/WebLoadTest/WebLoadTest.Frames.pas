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
  Child navigables (iframes) through a real loader and the in-process
  site: a same-origin frame loads (its load event, the parent's load
  waiting for it, contentDocument, frames[0], the frame's own location
  and viewport), a cross-origin frame's document and properties are
  out of reach while postMessage goes both ways with the right origin
  and source, X-Frame-Options and frame-ancestors keep a page out of a
  frame, a sandbox without allow-scripts runs no script, srcdoc, named
  targets, and a frame's navigation after the load joins the top-level
  history (Back traverses the frame). The frame policy rules are also
  checked on their own.
}
unit WebLoadTest.Frames;

{$mode objfpc}
{$H+}

interface

procedure RunFrameTests;

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Js.Values,
  Url.Records,
  Url.Parser,
  Url.Origins,
  Web.Dom,
  Web.Loading.Contexts,
  Web.Loading.ResourceSink,
  Web.Navigation.Navigables,
  Web.Navigation.FramePolicy,
  Web.Script.PageScripting,
  Web.MemoryPressure,
  DateUtils,
  Http.Cookies,
  WebLoadTest.Server;

type
  TFrameConditions = class
  public
    Navigable: TNavigable;
    Console: string;
    procedure ConsoleMessage(const Level, Text: string);
    function OutputDone: Boolean;
    function FrameAtTall: Boolean;
    function FrameAtPosted: Boolean;
    function FrameBack: Boolean;
    function FrameDone: Boolean;
    function SecondShown: Boolean;
  end;

procedure TFrameConditions.ConsoleMessage(const Level, Text: string);
begin
  Console := Console + Level + ': ' + Text + LineEnding;
end;

function OutputText(Navigable: TNavigable): string;
var
  Output: TElement;
begin
  Result := '';
  if Navigable.ActiveDocument = nil then
    Exit;
  Output := Navigable.ActiveDocument.GetElementById('out');
  if Output <> nil then
    Result := Output.TextContent;
end;

function TFrameConditions.OutputDone: Boolean;
begin
  Result := Pos('done', OutputText(Navigable)) > 0;
end;

function ChildUrl(Navigable: TNavigable; Index: Integer): string;
begin
  if Index < Navigable.ChildCount then
    Result := Navigable.Child(Index).CurrentUrlText
  else
    Result := '';
end;

function TFrameConditions.FrameAtTall: Boolean;
begin
  Result := (Pos('tall.html', ChildUrl(Navigable, 0)) > 0) and (Navigable.Child(0).State = LoadingComplete);
end;

function TFrameConditions.FrameAtPosted: Boolean;
begin
  Result := (Pos('posted.html', ChildUrl(Navigable, 0)) > 0) and (Navigable.Child(0).State = LoadingComplete);
end;

function TFrameConditions.FrameBack: Boolean;
begin
  Result := (Pos('child.html', ChildUrl(Navigable, 0)) > 0) and (Navigable.Child(0).State = LoadingComplete);
end;

function ChildText(Navigable: TNavigable; Index: Integer): string;
begin
  Result := '';
  if (Index < Navigable.ChildCount) and (Navigable.Child(Index).ActiveDocument <> nil) and
     (Navigable.Child(Index).ActiveDocument.Body <> nil) then
    Result := Navigable.Child(Index).ActiveDocument.Body.TextContent;
end;

function TFrameConditions.FrameDone: Boolean;
begin
  Result := Pos('done', ChildText(Navigable, 0)) > 0;
end;

function TFrameConditions.SecondShown: Boolean;
begin
  Result := (Pos('second.html', Navigable.CurrentUrlText) > 0) and (Navigable.State = LoadingComplete);
end;

procedure AddRoutes(Site: TTestSite);
begin
  Site.AddRoute('p.test/posted.html', 200, 'Content-Type: text/html', '<!DOCTYPE html><p>posted');
  Site.AddRoute('p.test/page.html', 200, 'Content-Type: text/html',
    '<!DOCTYPE html><title>Top</title><p id="out">x</p>' +
    '<iframe id="a" src="child.html" name="kid"></iframe>' +
    '<iframe id="c" src="https://q.test/other.html"></iframe>' +
    '<iframe id="deny" src="https://q.test/deny.html"></iframe>' +
    '<iframe id="fa" src="https://q.test/ancestors.html"></iframe>' +
    '<iframe id="sb" sandbox src="sandboxed.html"></iframe>' +
    '<iframe id="sd" srcdoc="<p>from srcdoc</p>"></iframe>' +
    '<script>var parts = []; var aLoaded = false;' +
    'document.getElementById("a").onload = function () { aLoaded = true; };' +
    'window.addEventListener("message", function (e) { parts.push("msg " + e.data + " " + e.origin + " " +' +
    ' (e.source === document.getElementById("c").contentWindow)); finish(); });' +
    'window.onload = function () { var a = document.getElementById("a"); var c = document.getElementById("c");' +
    ' parts.push("aLoaded " + aLoaded + " " + a.contentDocument.title + " " + (frames[0] === a.contentWindow) +' +
    ' " " + frames.length);' +
    ' parts.push("cdoc " + c.contentDocument);' +
    ' try { c.contentWindow.document; parts.push("cross readable"); } catch (e) { parts.push("cross " + e.name); }' +
    ' parts.push("sandboxed " + (window.sandboxRan === true));' +
    ' c.contentWindow.postMessage("ping", "https://q.test"); };' +
    'function finish() { document.getElementById("out").textContent = parts.join("|") + "|done"; }</script>');
  Site.AddRoute('p.test/child.html', 200, 'Content-Type: text/html',
    '<!DOCTYPE html><title>Child</title><a id="l" href="tall.html">t</a>' +
    '<script>parent.childSaw = location.href + " " + innerWidth + " " + (frameElement.id);</script>');
  Site.AddRoute('p.test/tall.html', 200, 'Content-Type: text/html', '<!DOCTYPE html><title>Tall</title><p>tall</p>');
  Site.AddRoute('p.test/sandboxed.html', 200, 'Content-Type: text/html',
    '<!DOCTYPE html><p>sb</p><script>parent.sandboxRan = true;</script>');
  Site.AddRoute('q.test/other.html', 200, 'Content-Type: text/html',
    '<!DOCTYPE html><p>other</p><script>window.addEventListener("message", function (e) {' +
    ' var blocked; try { parent.document; blocked = "no"; } catch (x) { blocked = x.name; }' +
    ' e.source.postMessage("pong " + e.data + " " + blocked, e.origin); });</script>');
  Site.AddRoute('q.test/deny.html', 200, 'Content-Type: text/html|X-Frame-Options: DENY', '<p>secret</p>');
  Site.AddRoute('q.test/ancestors.html', 200,
    'Content-Type: text/html|Content-Security-Policy: frame-ancestors https://elsewhere.test', '<p>secret</p>');
end;

procedure CheckFramedPage;
var
  Environment: TTestEnvironment;
  Conditions: TFrameConditions;
  Sink: TNullResourceSink;
  Navigable: TNavigable;
  Executor: TPageScriptExecutor;
  Text: string;
  Entries: Integer;
begin
  Environment := TTestEnvironment.Create;
  Conditions := TFrameConditions.Create;
  Sink := TNullResourceSink.Create;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Executor := TPageScriptExecutor.Create(Navigable);
  Executor.OnConsoleMessage := @Conditions.ConsoleMessage;
  Navigable.Executor := Executor;
  Conditions.Navigable := Navigable;
  try
    AddRoutes(Environment.Site);
    Navigable.NavigateTo('https://p.test/page.html');
    Check(Environment.RunUntil(@Conditions.OutputDone), 'frames: the page finished (' + Trim(Conditions.Console) +
      ')');
    Text := OutputText(Navigable);
    Check(Text = 'aLoaded true Child true 5|cdoc null|cross SecurityError|sandboxed false|' +
      'msg pong ping SecurityError https://q.test true|done',
      'frames: load events, contentDocument, frames[], cross-origin limits, postMessage, sandbox (' + Text + ')');
    Check(Navigable.ChildCount = 6, 'frames: a child navigable per iframe');
    Check(Pos('refuses', ChildText(Navigable, 2)) > 0, 'frames: X-Frame-Options DENY keeps the page out');
    Check(Pos('refuses', ChildText(Navigable, 3)) > 0, 'frames: frame-ancestors keeps the page out');
    Check(Pos('from srcdoc', ChildText(Navigable, 5)) > 0, 'frames: srcdoc');
    Check(Navigable.FindByName('kid') = Navigable.Child(0), 'frames: a frame by its name');
    Check(Navigable.Child(0).ChooseNavigable('_top') = Navigable, 'frames: _top from a frame');
    Check(Executor.ContextOf(Navigable.ActiveDocument).Engine.Evaluate('childSaw', 'test') <> 0,
      'frames: the frame''s script ran');
    Entries := Navigable.History.Count;
    Executor.ContextOf(Navigable.Child(0).ActiveDocument).Engine.Evaluate('location.href = "tall.html"', 'test');
    Check(Environment.RunUntil(@Conditions.FrameAtTall), 'frames: a frame navigates itself (' + ChildUrl(Navigable, 0) + ' ' + Trim(Conditions.Console) + ')');
    Check(Navigable.History.Count = Entries + 1, 'frames: the frame''s navigation joins the top-level history');
    Navigable.Back;
    Check(Environment.RunUntil(@Conditions.FrameBack), 'frames: Back traverses the frame');
    Check(Pos('page.html', Navigable.CurrentUrlText) > 0, 'frames: the top-level document stays');
    Executor.ContextOf(Navigable.ActiveDocument).Engine.Evaluate('var form = document.createElement("form");' +
      ' form.action = "tall.html"; form.target = "kid"; document.body.appendChild(form); form.submit();', 'test');
    Check(Environment.RunUntil(@Conditions.FrameAtTall), 'frames: a scripted submit goes to the frame its target ' +
      'names (' + ChildUrl(Navigable, 0) + ')');
    Check(Pos('page.html', Navigable.CurrentUrlText) > 0, 'frames: ... and the top-level document stays');
    Executor.ContextOf(Navigable.ActiveDocument).Engine.Evaluate('var post = document.createElement("form");' +
      ' post.method = "post"; post.enctype = "multipart/form-data"; post.action = "posted.html";' +
      ' post.target = "kid"; var field = document.createElement("input"); field.name = "q"; field.value = "x";' +
      ' post.appendChild(field); document.body.appendChild(post); post.submit();', 'test');
    Check(Environment.RunUntil(@Conditions.FrameAtPosted) and
      (Environment.Site.RequestCount('POST https://p.test/posted.html') = 1) and
      (Pos('multipart/form-data; boundary=', Environment.Site.LastHead('POST https://p.test/posted.html')) > 0),
      'frames: a scripted multipart POST submit (' + Environment.Site.LastHead('posted.html') + ')');
    Executor.ContextOf(Navigable.ActiveDocument).Engine.Evaluate('document.getElementById("a").remove()', 'test');
    Check(Navigable.ChildCount = 5, 'frames: removing the element drops its navigable');
  finally
    Navigable.Free;
    Executor.Free;
    Sink.Free;
    Conditions.Free;
    Environment.Free;
  end;
end;

{ A process near its memory limit starts new frames without scripts
  (Web.MemoryPressure); the top-level document's scripts still run. A
  frame inside a frame whose document goes keeps a window of its own,
  so freeing the page later does not reach the freed one. }
procedure CheckFramesUnderMemoryPressure;
var
  Environment: TTestEnvironment;
  Conditions: TFrameConditions;
  Sink: TNullResourceSink;
  Navigable: TNavigable;
  Executor: TPageScriptExecutor;
  Text: string;
  SavedLoadShare: Integer;
begin
  Environment := TTestEnvironment.Create;
  Conditions := TFrameConditions.Create;
  Sink := TNullResourceSink.Create;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Executor := TPageScriptExecutor.Create(Navigable);
  Executor.OnConsoleMessage := @Conditions.ConsoleMessage;
  Navigable.Executor := Executor;
  Conditions.Navigable := Navigable;
  try
    Environment.Site.AddRoute('m.test/outer.html', 200, 'Content-Type: text/html',
      '<!DOCTYPE html><p>outer</p><iframe src="inner.html"></iframe>' +
      '<script>parent.outerRan = true;</script>');
    Environment.Site.AddRoute('m.test/inner.html', 200, 'Content-Type: text/html',
      '<!DOCTYPE html><p>inner</p><script>top.innerRan = true; addEventListener("x", function () {});</script>');
    Environment.Site.AddRoute('m.test/late.html', 200, 'Content-Type: text/html',
      '<!DOCTYPE html><p>late</p><script>parent.lateRan = true;</script>');
    Environment.Site.AddRoute('m.test/pressure.html', 200, 'Content-Type: text/html',
      '<!DOCTYPE html><p id="out">x</p><iframe id="o" src="outer.html"></iframe><script>' +
      'var o = document.getElementById("o");' +
      'o.onload = function () { setTimeout(function () {' +
      '  o.src = "late.html"; o.onload = function () {' +
      '  document.getElementById("out").textContent = "outer " + (window.outerRan === true) +' +
      '  " inner " + (window.innerRan === true) + " late " + (window.lateRan === true) + " done"; }; }, 0); };' +
      '</script>');
    Navigable.NavigateTo('https://m.test/pressure.html');
    { The outer and inner frames run; the limit is set (as if most of it
      were in use) before the outer frame navigates. }
    Check(Environment.RunUntil(@Conditions.OutputDone), 'memory pressure: the page finished');
    Text := OutputText(Navigable);
    Check(Text = 'outer true inner true late true done',
      'memory pressure: frames run scripts without a limit (' + Text + ' ' + Trim(Conditions.Console) + ')');
    { Scripts refused at once, loads only past gigabytes. }
    ProcessMemoryLimit := 16;
    FrameScriptsRefusedCount := 0;
    SavedLoadShare := FrameLoadShareEighths;
    FrameLoadShareEighths := MaxInt;
    try
      Executor.ContextOf(Navigable.ActiveDocument).Engine.Evaluate('window.lateRan = false;' +
        'document.getElementById("out").textContent = "x";' +
        'var o = document.getElementById("o"); o.onload = function () {' +
        '  document.getElementById("out").textContent = "late " + window.lateRan + " done"; };' +
        'o.src = "late.html?again";', 'test');
      Check(Environment.RunUntil(@Conditions.OutputDone), 'memory pressure: the frame loads');
      Text := OutputText(Navigable);
      Check(Text = 'late false done', 'memory pressure: a new frame document runs no scripts (' + Text + ')');
      Check(FrameScriptsRefusedCount >= 1, 'memory pressure: counted');
      Check(Executor.ContextOf(Navigable.ActiveDocument).Engine.Evaluate('1 + 1', 'test') = JsNumber(2),
        'memory pressure: the top-level document''s scripts still run');
      FrameLoadShareEighths := SavedLoadShare;
      FrameLoadsRefusedCount := 0;
      Executor.ContextOf(Navigable.ActiveDocument).Engine.Evaluate('o.src = "outer.html?empty";', 'test');
      Environment.RunUntil(@Conditions.FrameBack, 500);
      Check((FrameLoadsRefusedCount >= 1) and (Pos('empty', ChildUrl(Navigable, 0)) = 0),
        'memory pressure: closer to the limit a frame navigates no more (' + ChildUrl(Navigable, 0) + ')');
    finally
      ProcessMemoryLimit := 0;
      FrameLoadShareEighths := SavedLoadShare;
    end;
  finally
    Navigable.Free;
    Executor.Free;
    Sink.Free;
    Conditions.Free;
    Environment.Free;
  end;
  Check(True, 'memory pressure: a page whose frame''s frames outlived their document is freed');
end;

{ A document the page navigated away from is freed. Here script keeps a
  removed subtree whose loaded image let go of its element while the
  subtree was being removed: that reference must leave the old ancestors
  with the rest (it once stayed on them for good and kept the whole
  document alive, as cnn.com's home page after a click). }
procedure CheckNavigatedAwayDocumentFreed;
var
  Environment: TTestEnvironment;
  Conditions: TFrameConditions;
  Sink: TNullResourceSink;
  Navigable: TNavigable;
  Executor: TPageScriptExecutor;
begin
  Environment := TTestEnvironment.Create;
  Conditions := TFrameConditions.Create;
  Sink := TNullResourceSink.Create;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Executor := TPageScriptExecutor.Create(Navigable);
  Executor.OnConsoleMessage := @Conditions.ConsoleMessage;
  Navigable.Executor := Executor;
  Conditions.Navigable := Navigable;
  try
    Environment.Site.AddRoute('n.test/first.html', 200, 'Content-Type: text/html',
      '<!DOCTYPE html><p id="out">x</p><section><div id="w"><div><img src="data:image/png;base64,' +
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="></div></div>' +
      '</section><script>onload = function () { window.kept = document.getElementById("w"); kept.remove();' +
      ' document.getElementById("out").textContent = "done"; };</script>');
    Environment.Site.AddRoute('n.test/second.html', 200, 'Content-Type: text/html',
      '<!DOCTYPE html><p id="out">done</p>');
    Navigable.NavigateTo('https://n.test/first.html');
    Check(Environment.RunUntil(@Conditions.OutputDone), 'navigated away: the first page finished (' +
      Trim(Conditions.Console) + ')');
    Check(LiveDocumentCount('https://n.test/first.html') = 1, 'navigated away: the first document is alive');
    Navigable.NavigateTo('https://n.test/second.html');
    Check(Environment.RunUntil(@Conditions.SecondShown), 'navigated away: the second page loaded');
    Environment.RunFor(200);
    Check(LiveDocumentCount('https://n.test/first.html') = 0, 'navigated away: the first document is freed (' +
      IntToStr(LiveDocumentCount('https://n.test/first.html')) + ' left)');
  finally
    Navigable.Free;
    Executor.Free;
    Sink.Free;
    Conditions.Free;
    Environment.Free;
  end;
end;

function UrlOf(const Text: string): TUrlRecord;
begin
  if not ParseUrl(Text, Result) then
    raise Exception.Create('bad test URL');
end;

function PartitionOf(Jar: TCookieJar; const Name: string): string;
var
  Index: Integer;
begin
  Result := '(none)';
  for Index := 0 to Jar.Count - 1 do
    if Jar.Snapshot[Index].Name = Name then
      Exit(Jar.Snapshot[Index].PartitionKey);
end;

{ A cross-site frame's cookies (CHIPS and state partitioning): what its
  response and its script set is kept under the top-level site, and it
  sees neither its site's own cookies nor a Lax one. }
procedure CheckPartitionedFrameCookies;
var
  Environment: TTestEnvironment;
  Conditions: TFrameConditions;
  Sink: TNullResourceSink;
  Navigable: TNavigable;
  Executor: TPageScriptExecutor;
  Jar: TCookieJar;
  Text: string;
begin
  Environment := TTestEnvironment.Create;
  Conditions := TFrameConditions.Create;
  Sink := TNullResourceSink.Create;
  Jar := TCookieJar.Create;
  Environment.Client.Cookies := Jar;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Executor := TPageScriptExecutor.Create(Navigable);
  Executor.OnConsoleMessage := @Conditions.ConsoleMessage;
  Navigable.Executor := Executor;
  Conditions.Navigable := Navigable;
  try
    Jar.SetCookieFromResponse(UrlOf('https://emb.test/'), 'own=1; Secure; SameSite=None; Path=/',
      DirectRequestContext(True), DateTimeToUnix(LocalTimeToUniversal(Now)));
    Environment.Site.AddRoute('top.test/page.html', 200, 'Content-Type: text/html',
      '<!DOCTYPE html><p>top</p><iframe src="https://emb.test/frame.html"></iframe>');
    Environment.Site.AddRoute('emb.test/frame.html', 200, 'Content-Type: text/html|' +
      'Set-Cookie: chips=1; Partitioned; Secure; SameSite=None; Path=/|' +
      'Set-Cookie: third=1; Secure; SameSite=None; Path=/|Set-Cookie: lax=1; Secure; SameSite=Lax; Path=/',
      '<!DOCTYPE html><body><script>document.cookie = "script=1; Secure; SameSite=None";' +
      'document.body.textContent = document.cookie + " done";</script></body>');
    Navigable.NavigateTo('https://top.test/page.html');
    Check(Environment.RunUntil(@Conditions.FrameDone), 'frame cookies: the frame ran');
    Text := ChildText(Navigable, 0);
    Check(Text = 'chips=1; third=1; script=1 done',
      'frame cookies: the frame sees its partition only (' + Text + ' ' + Trim(Conditions.Console) + ')');
    Check((PartitionOf(Jar, 'chips') = 'https://top.test') and (PartitionOf(Jar, 'third') = 'https://top.test') and
      (PartitionOf(Jar, 'script') = 'https://top.test') and (PartitionOf(Jar, 'own') = '') and
      (PartitionOf(Jar, 'lax') = '(none)'),
      'frame cookies: kept under the top-level site; a Lax cookie refused');
  finally
    Navigable.Free;
    Executor.Free;
    Sink.Free;
    Environment.Client.Cookies := nil;
    Jar.Free;
    Conditions.Free;
    Environment.Free;
  end;
end;

function Origin(const Text: string): TUrlOrigin;
var
  Url: TUrlRecord;
begin
  ParseUrl(Text, Url);
  Result := OriginOfUrl(Url);
end;

procedure CheckFramePolicy;
var
  Url: TUrlRecord;
  Ancestors: TOriginArray;
  Allowances: TFrameAllowances;
begin
  ParseUrl('https://a.test/x', Url);
  Ancestors := nil;
  SetLength(Ancestors, 1);
  Ancestors[0] := Origin('https://a.test/');
  Check(MayBeFramed(Url, '', '', Ancestors), 'frame policy: no rules');
  Check(not MayBeFramed(Url, '', 'DENY', Ancestors), 'frame policy: DENY');
  Check(MayBeFramed(Url, '', 'sameorigin', Ancestors), 'frame policy: SAMEORIGIN, same origin');
  Ancestors[0] := Origin('https://b.test/');
  Check(not MayBeFramed(Url, '', 'SAMEORIGIN', Ancestors), 'frame policy: SAMEORIGIN, another origin');
  Check(MayBeFramed(Url, '', 'DENY, SAMEORIGIN', Ancestors), 'frame policy: conflicting values are invalid');
  Check(MayBeFramed(Url, 'frame-ancestors https://*.test', 'DENY', Ancestors),
    'frame policy: frame-ancestors decides over X-Frame-Options');
  Check(not MayBeFramed(Url, 'frame-ancestors ''self''', '', Ancestors), 'frame policy: frame-ancestors self');
  Check(not MayBeFramed(Url, 'frame-ancestors ''none''', '', Ancestors), 'frame policy: frame-ancestors none');
  Check(MayBeFramed(Url, 'frame-ancestors https:', '', Ancestors), 'frame policy: a scheme source');
  Check(MayBeFramed(Url, 'default-src ''self''', 'SAMEORIGIN', Ancestors) = False,
    'frame policy: other directives leave X-Frame-Options');
  Allowances := ParseSandboxAllowances('allow-scripts  ALLOW-FORMS bogus');
  Check(Allowances = [AllowScripts, AllowForms], 'frame policy: sandbox tokens');
end;

procedure RunFrameTests;
begin
  CheckFramePolicy;
  CheckFramedPage;
  CheckFramesUnderMemoryPressure;
  CheckNavigatedAwayDocumentFreed;
  CheckPartitionedFrameCookies;
end;

end.
