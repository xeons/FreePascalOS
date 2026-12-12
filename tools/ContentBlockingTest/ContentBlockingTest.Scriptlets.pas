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
  Scriptlets (ContentBlocking.Scriptlets): uBO's argument splitting, the
  trust rule, exceptions, and uBO's own scriptlets run by libjavascript
  against a page's globals (set-constant, abort-on-property-read,
  abort-current-script's neighbours, json-prune, no-setTimeout-if,
  prevent-addEventListener) when its sources are there.
}
unit ContentBlockingTest.Scriptlets;

{$mode objfpc}
{$H+}

interface

procedure RunScriptletTests(const UboDirectory: string);

implementation

uses
  SysUtils,
  TestChecks,
  Js.Engine,
  Js.Values,
  ContentBlocking.Images,
  ContentBlocking.CosmeticMatcher,
  ContentBlocking.Resources,
  ContentBlocking.ResourceLoader,
  ContentBlocking.Scriptlets,
  ContentBlockingTest.Engine;

function Joined(const List: TCosmeticStringList): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(List) do
    Result := Result + '[' + List[Index] + ']';
end;

procedure TestArguments;
begin
  CheckEquals('[set-constant][ads][false]', Joined(ParseScriptletArguments('set-constant.js, ads, false')),
    'scriptlet: name and arguments');
  CheckEquals('[aopr][a, b][c]', Joined(ParseScriptletArguments('aopr, ''a, b'', c')), 'scriptlet: quoted argument');
  CheckEquals('[x][a,b][c]', Joined(ParseScriptletArguments('x, a\,b, c')), 'scriptlet: escaped comma');
  CheckEquals('[x][say "hi"]', Joined(ParseScriptletArguments('x, `say "hi"`')), 'scriptlet: backquotes');
  CheckEquals('[x]["a" b][c]', Joined(ParseScriptletArguments('x, "a" b, c')), 'scriptlet: a quote not ending the argument');
  CheckEquals('"a\"b\\c\n<"', JsStringLiteral('a"b\c'#10'<'), 'scriptlet: JS string literal');
end;

{ The page's globals scriptlets reach for, as plain objects. }
const
  PageGlobals =
    'globalThis.self = globalThis; globalThis.window = globalThis;' + LineEnding +
    'globalThis.location = { href: "https://site.example/a", hostname: "site.example", origin: "https://site.example",' +
    ' pathname: "/a", search: "" };' + LineEnding +
    'globalThis.document = { location: globalThis.location, currentScript: null, readyState: "loading",' +
    ' addEventListener() {}, removeEventListener() {}, querySelectorAll() { return []; },' +
    ' querySelector() { return null; }, documentElement: {} };' + LineEnding +
    'globalThis.EventTarget = function EventTarget() {};' + LineEnding +
    'EventTarget.prototype.addEventListener = function(type, fn) { (this.__l = this.__l || []).push(type); };' +
    LineEnding + 'globalThis.addEventListener = EventTarget.prototype.addEventListener;' + LineEnding +
    'globalThis.requestAnimationFrame = function() {};' + LineEnding +
    'globalThis.Request = function Request() {}; Request.prototype.clone = function() {};' + LineEnding +
    'globalThis.XMLHttpRequest = function XMLHttpRequest() {};' +
    ' XMLHttpRequest.prototype.open = function() {}; XMLHttpRequest.prototype.send = function() {};' + LineEnding +
    'globalThis.fetch = function() {}; EventTarget.prototype.removeEventListener = function() {};' + LineEnding +
    'if (typeof structuredClone === "undefined") globalThis.structuredClone = function(v) { return v; };' + LineEnding +
    'globalThis.setTimeout = function(fn, ms) { (globalThis.__timers = globalThis.__timers || []).push(String(fn)); return 1; };' +
    LineEnding;

function RunPage(Catalog: TResourceCatalog; const Bodies: array of string; const PageScript: string;
  Trusted: Boolean = False): string;
var
  Engine: TJsEngine;
  Calls: TScriptletCalls;
  Index: Integer;
  Value: TJsValue;
  ErrorText, Code: string;
begin
  SetLength(Calls, Length(Bodies));
  for Index := 0 to High(Bodies) do
  begin
    Calls[Index].Body := Bodies[Index];
    Calls[Index].Trusted := Trusted;
  end;
  Code := AssembleScriptlets(Catalog, Calls);
  Engine := TJsEngine.Create(TJsEngine.DefaultOptions);
  try
    if not Engine.TryEvaluate(PageGlobals, '<globals>', Value, ErrorText) then
      Exit('globals: ' + ErrorText);
    if (Code <> '') and not Engine.TryEvaluate(Code, '<scriptlets>', Value, ErrorText) then
      Exit('scriptlets: ' + ErrorText);
    if not Engine.TryEvaluate(PageScript, '<page>', Value, ErrorText) then
      Exit('error: ' + ErrorText);
    Result := Engine.ToText(Value);
  finally
    Engine.Free;
  end;
end;

{ uBO's isolated-world scriptlets (set-attr, remove-class) go to the
  isolated world's script, the others to the page's. }
procedure CheckIsolatedSplit(Catalog: TResourceCatalog);
var
  Calls: TScriptletCalls;
  Main, Isolated: string;
begin
  SetLength(Calls, 3);
  Calls[0].Body := 'set-attr, a.ad, href, #';
  Calls[1].Body := 'set-constant, ads, false';
  Calls[2].Body := 'remove-class, banner, div';
  Check(ScriptletWorldOf(Catalog, Catalog.FindScriptlet('set-attr')) = ScriptletWorldIsolated,
    'scriptlet: set-attr runs in the isolated world');
  Check(ScriptletWorldOf(Catalog, Catalog.FindScriptlet('set-constant')) = ScriptletWorldMain,
    'scriptlet: set-constant runs in the page''s world');
  Main := AssembleScriptlets(Catalog, Calls, ScriptletWorldMain);
  Isolated := AssembleScriptlets(Catalog, Calls, ScriptletWorldIsolated);
  Check((Pos('setConstant', Main) > 0) and (Pos('setAttr(', Main) = 0) and (Pos('removeClass(', Main) = 0),
    'scriptlet: the page''s script has only its own calls');
  Check((Pos('setAttr(', Isolated) > 0) and (Pos('removeClass(', Isolated) > 0) and (Pos('setConstant(', Isolated) = 0),
    'scriptlet: the isolated world''s script has the isolated calls');
end;

procedure TestUboScriptlets(const UboDirectory: string);
var
  Resources: TFilterResourceArray;
  ErrorText: string;
  Engine: TTestEngine;
  Catalog: TResourceCatalog;
begin
  if not DirectoryExists(UboDirectory) or not LoadUboResources(UboDirectory, Resources, ErrorText) then
  begin
    WriteLn('  (uBO''s sources are not in ', UboDirectory, ': its scriptlets are not run)');
    Exit;
  end;
  Engine := TTestEngine.CreateWith('', True, Resources);
  Catalog := TResourceCatalog.Create(Engine.Image);
  try
    CheckIsolatedSplit(Catalog);
    CheckEquals('false', RunPage(Catalog, ['set-constant, ads.enabled, false'],
      'window.ads = { enabled: true }; String(window.ads.enabled)'), 'uBO scriptlet: set-constant');
    CheckEquals('undefined', RunPage(Catalog, ['set-constant.js, adBlockDetected, undefined'],
      'window.adBlockDetected = 1; String(window.adBlockDetected)'), 'uBO scriptlet: set-constant undefined');
    CheckEquals('threw', RunPage(Catalog, ['abort-on-property-read, detector'],
      'window.detector = 5; let r; try { r = window.detector; r = "read"; } catch (e) { r = "threw"; } r'),
      'uBO scriptlet: abort-on-property-read');
    CheckEquals('threw', RunPage(Catalog, ['aopw, adsShown'],
      'let r = "set"; try { window.adsShown = true; } catch (e) { r = "threw"; } r'),
      'uBO scriptlet: abort-on-property-write (alias)');
    CheckEquals('{"content":1}', RunPage(Catalog, ['json-prune, ads'],
      'JSON.stringify(JSON.parse(''{"content":1,"ads":[1,2]}''))'), 'uBO scriptlet: json-prune');
    { jsonpath.fn is a class without a constructor of its own: its source
      text (the class's toString) goes into the script. }
    CheckEquals('{"content":1}', RunPage(Catalog, ['json-edit, .ads'],
      'JSON.stringify(JSON.parse(''{"content":1,"ads":[1,2]}''))'), 'uBO scriptlet: json-edit (the JSONPath class)');
    CheckEquals('ok', RunPage(Catalog, ['json-prune-fetch-response, adPlacements, , propsToMatch, /player',
      'trusted-edit-inbound-object, JSON.stringify, 0, [?.x].y=1', 'set-constant, ytInitialPlayerResponse.adSlots, undefined'],
      '"ok"', True), 'uBO scriptlet: YouTube''s set compiles together');
    CheckEquals('function(){}', RunPage(Catalog, ['no-setTimeout-if, adblock'],
      'setTimeout(function() { "adblock check" }, 10); globalThis.__timers[0]'),
      'uBO scriptlet: no-setTimeout-if (a class among its helpers)');
    CheckEquals('function() { "fine" }', RunPage(Catalog, ['no-setTimeout-if, adblock'],
      'setTimeout(function() { "fine" }, 10); globalThis.__timers[0]'),
      'uBO scriptlet: no-setTimeout-if lets others through');
    CheckEquals('7', RunPage(Catalog, ['trusted-set-constant, answer, 7'],
      'window.answer = 1; String(window.answer)', True), 'uBO scriptlet: trusted one from a trusted list');
    CheckEquals('1', RunPage(Catalog, ['trusted-set-constant, answer, 7'],
      'window.answer = 1; String(window.answer)', False), 'uBO scriptlet: trusted one not from another list');
    CheckEquals('ok', RunPage(Catalog, ['no-such-scriptlet, x'], '"ok"'), 'uBO scriptlet: unknown name ignored');
  finally
    Catalog.Free;
    Engine.Free;
  end;
end;

procedure TestPageFilters;
var
  Engine: TTestEngine;
  Filters: TPageFilters;
begin
  Engine := TTestEngine.CreateWith('site.example##+js(set-constant, a, 1)'#10 +
    'site.example##+js(set-constant, b, 1)'#10'site.example#@#+js(set-constant, b, 1)'#10 +
    'other.example##+js(set-constant, a, 1)'#10'other.example#@#+js()', True, nil);
  try
    FiltersForPage(Engine.Image, 'www.site.example', Filters);
    CheckEquals('set-constant, a, 1', string.Join('|', Filters.Scriptlets), 'scriptlet: an exception cancels its call');
    Check((Length(Filters.ScriptletsTrusted) = 1) and Filters.ScriptletsTrusted[0], 'scriptlet: trusted flag kept');
    FiltersForPage(Engine.Image, 'other.example', Filters);
    Check(Length(Filters.Scriptlets) = 0, 'scriptlet: #@#+js() cancels them all');
  finally
    Engine.Free;
  end;
end;

{ "host>>##+js()": the scriptlet runs in the frames inside host's pages. }
procedure TestAncestorScriptlets;
var
  Engine: TTestEngine;
  Filters: TPageFilters;
begin
  Engine := TTestEngine.CreateWith('site.example>>##+js(set-constant, a, 1)'#10 +
    'site.example>>##+js(set-constant, b, 1)'#10'ads.example#@#+js(set-constant, b, 1)'#10 +
    'site.example>>##.banner', True, nil);
  try
    FiltersForPage(Engine.Image, 'ads.example', [], Filters);
    Check(Length(Filters.Scriptlets) = 0, 'scriptlet: >> not for a frame elsewhere');
    FiltersForPage(Engine.Image, 'ads.example', ['www.site.example'], Filters);
    CheckEquals('set-constant, a, 1', string.Join('|', Filters.Scriptlets),
      'scriptlet: >> for a frame inside the site (its exception kept)');
    Check(Length(Filters.Hide) = 0, 'scriptlet: >> brings scriptlets only');
    FiltersForPage(Engine.Image, 'site.example', [], Filters);
    Check(Length(Filters.Scriptlets) = 0, 'scriptlet: >> not for the site itself');
  finally
    Engine.Free;
  end;
end;

{ What a page costs the content blocker before its first byte is
  parsed, with the default lists: its extended filters looked up and its
  scriptlets put together. }
procedure MeasurePageCosts;
const
  ImageFile = 'build/amd64/user/filters/default-filters.image';
  Hostnames: array[0..4] of string = ('www.youtube.com', 'www.cnn.com', 'www.reddit.com', 'www.bbc.com',
    'example.com');
  Rounds = 200;
var
  Image: TFilterImage;
  Catalog: TResourceCatalog;
  Filters: TPageFilters;
  Calls: TScriptletCalls;
  Index, Round, Call: Integer;
  Started: TDateTime;
  Code, ErrorText: string;
  Lookup, Running: Double;
  Engine: TJsEngine;
  Value: TJsValue;
begin
  if not FileExists(ImageFile) then
    Exit;
  Image := TFilterImage.FromFile(ImageFile);
  if Image = nil then
    Exit;
  Catalog := TResourceCatalog.Create(Image);
  try
    for Index := 0 to High(Hostnames) do
    begin
      Started := Now;
      for Round := 1 to Rounds do
      begin
        FiltersForPage(Image, Hostnames[Index], Filters);
        SetLength(Calls, Length(Filters.Scriptlets));
        for Call := 0 to High(Calls) do
        begin
          Calls[Call].Body := Filters.Scriptlets[Call];
          Calls[Call].Trusted := Filters.ScriptletsTrusted[Call];
        end;
        Code := AssembleScriptlets(Catalog, Calls);
      end;
      Lookup := (Now - Started) * 86400000 / Rounds;
      Engine := TJsEngine.Create(TJsEngine.DefaultOptions);
      try
        Engine.TryEvaluate(PageGlobals, '<globals>', Value, ErrorText);
        Started := Now;
        if Code <> '' then
          Engine.TryEvaluate(Code, '<scriptlets>', Value, ErrorText);
        Running := (Now - Started) * 86400000;
      finally
        Engine.Free;
      end;
      WriteLn(Format('  page costs: %s: %d hiding, %d procedural, %d scriptlets (%d bytes of script): ' +
        'lookup %.3f ms, scriptlets run %.2f ms', [Hostnames[Index], Length(Filters.Hide), Length(Filters.Procedural),
        Length(Filters.Scriptlets), Length(Code), Lookup, Running]));
    end;
  finally
    Catalog.Free;
    Image.Free;
  end;
end;

procedure RunScriptletTests(const UboDirectory: string);
begin
  TestArguments;
  TestPageFilters;
  TestAncestorScriptlets;
  TestUboScriptlets(UboDirectory);
  MeasurePageCosts;
end;

end.
