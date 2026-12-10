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
  The modifier filters (ContentBlocking.Modifiers): redirect resources
  and their priorities, "$removeparam", "$csp", "$permissions",
  "$header", "$urlskip", "$uritransform", "$replace", the trusted-only
  rules; and uBO's resources read from its sources when they are there.
}
unit ContentBlockingTest.Modifiers;

{$mode objfpc}
{$H+}

interface

procedure RunModifierTests(const UboDirectory: string);

implementation

uses
  SysUtils,
  TestChecks,
  ContentBlocking.ImageFormat,
  ContentBlocking.RequestTypes,
  ContentBlocking.RequestDetails,
  ContentBlocking.NetworkMatcher,
  ContentBlocking.Resources,
  ContentBlocking.ResourceLoader,
  ContentBlocking.Modifiers,
  ContentBlockingTest.Engine;

function TestResources: TFilterResourceArray;

  procedure Add(const Name, Aliases, MimeType, Body: string; Flags: LongWord);
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Default(TFilterResource);
    Result[High(Result)].Name := Name;
    Result[High(Result)].Aliases := Aliases;
    Result[High(Result)].MimeType := MimeType;
    Result[High(Result)].Body := Body;
    Result[High(Result)].Flags := Flags;
  end;

begin
  Result := nil;
  Add('noop.js', 'noopjs,abp-resource:blank-js', 'text/javascript', '(function() {})();', ResourceRedirectable);
  Add('noop.txt', 'nooptext', 'text/plain', '', ResourceRedirectable);
  Add('1x1.gif', '1x1-transparent.gif', 'image/gif', 'GIF89a', ResourceRedirectable);
  Add('google-ima-dai.js', '', 'text/javascript', '/* dai */', ResourceRedirectable or ResourceRequiresTrust);
end;

function Redirected(const Lists, Url, DocumentUrl, TypeName: string; Trusted: Boolean = True): string;
var
  Engine: TTestEngine;
  Catalog: TResourceCatalog;
  Details: TRequestDetails;
  Directive: TModifierDirective;
  Index: Integer;
begin
  Result := '';
  Engine := TTestEngine.CreateWith(Lists, Trusted, TestResources);
  Catalog := TResourceCatalog.Create(Engine.Image);
  try
    Engine.Prepare(Details, Url, DocumentUrl, TypeName);
    if Engine.Matcher.MatchRequest(Details) <> MatchBlock then
      Exit('(not blocked)');
    Index := ChooseRedirect(Engine.Matcher, Catalog, Details, Directive);
    if Index >= 0 then
      Result := Catalog.Name(Index);
  finally
    Catalog.Free;
    Engine.Free;
  end;
end;

procedure TestRedirects;
var
  Engine: TTestEngine;
  Catalog: TResourceCatalog;
begin
  CheckEquals('noop.js', Redirected('||ads.example/*.js$script,redirect=noop.js', 'https://ads.example/a.js',
    'https://site.example/', 'script'), 'redirect: $redirect= blocks and serves the resource');
  CheckEquals('noop.js', Redirected('||ads.example^$script,redirect=noopjs', 'https://ads.example/a.js',
    'https://site.example/', 'script'), 'redirect: an alias names the resource');
  CheckEquals('(not blocked)', Redirected('||ads.example^$script,redirect-rule=noop.js',
    'https://ads.example/a.js', 'https://site.example/', 'script'), 'redirect: $redirect-rule= alone does not block');
  CheckEquals('noop.js', Redirected('||ads.example^'#10'||ads.example^$script,redirect-rule=noop.js',
    'https://ads.example/a.js', 'https://site.example/', 'script'), 'redirect: $redirect-rule= serves a blocked request');
  CheckEquals('1x1.gif', Redirected('||ads.example^$image,redirect=noop.txt:5'#10'||ads.example^$image,redirect=1x1.gif:10',
    'https://ads.example/a.gif', 'https://site.example/', 'image'), 'redirect: the higher priority wins');
  CheckEquals('', Redirected('||ads.example^$script,redirect=noop.js'#10'@@||ads.example^$redirect-rule=noop.js',
    'https://ads.example/a.js', 'https://site.example/', 'script'), 'redirect: an exception cancels it');
  CheckEquals('', Redirected('||ads.example^$script,redirect=noop.js'#10'@@||ads.example^$redirect',
    'https://ads.example/a.js', 'https://site.example/', 'script'), 'redirect: @@$redirect cancels every redirect');
  CheckEquals('noop.js', Redirected('||127.0.0.1^*/ads.js$script,redirect=noop.js', 'http://127.0.0.1:8765/ads.js',
    'http://127.0.0.1:8765/page.html', 'script'), 'redirect: an address with a port');
  CheckEquals('', Redirected('||ads.example^$script,redirect=none', 'https://ads.example/a.js',
    'https://site.example/', 'script'), 'redirect: "none" serves nothing');
  CheckEquals('google-ima-dai.js', Redirected('||ads.example^$script,redirect=google-ima-dai.js',
    'https://ads.example/a.js', 'https://site.example/', 'script'), 'redirect: trusted list may name a trusted resource');
  CheckEquals('', Redirected('||ads.example^$script,redirect=google-ima-dai.js', 'https://ads.example/a.js',
    'https://site.example/', 'script', False), 'redirect: an untrusted list may not');
  Engine := TTestEngine.CreateWith('', True, TestResources);
  Catalog := TResourceCatalog.Create(Engine.Image);
  try
    CheckEquals('data:image/gif;base64,R0lGODlh', Catalog.DataUrl(Catalog.FindRedirect('1x1.gif')),
      'redirect: a data: URL in base64');
  finally
    Catalog.Free;
    Engine.Free;
  end;
end;

function Filtered(const Lists, Url: string; Trusted: Boolean = True): string;
var
  Engine: TTestEngine;
  Details: TRequestDetails;
begin
  Engine := TTestEngine.CreateWith(Lists, Trusted, nil);
  try
    Engine.Prepare(Details, Url, 'https://site.example/', 'xhr');
    if not FilterQuery(Engine.Matcher, Details, Url, Result) then
      Result := Url;
  finally
    Engine.Free;
  end;
end;

procedure TestRemoveParam;
begin
  CheckEquals('https://a.example/p?b=2', Filtered('$removeparam=utm_source', 'https://a.example/p?utm_source=x&b=2'),
    'removeparam: by name');
  CheckEquals('https://a.example/p?b=2#h', Filtered('||a.example^$removeparam=/^utm_/',
    'https://a.example/p?utm_a=1&b=2&utm_c=3#h'), 'removeparam: by regex, the hash kept');
  CheckEquals('https://a.example/p?keep=1', Filtered('||a.example^$removeparam=~keep',
    'https://a.example/p?keep=1&x=2&y=3'), 'removeparam: ~name keeps only it');
  CheckEquals('http://127.0.0.1:8765/page.html?k=1', Filtered('||127.0.0.1^$removeparam=utm_source',
    'http://127.0.0.1:8765/page.html?utm_source=x&k=1'), 'removeparam: an address with a port');
  CheckEquals('https://a.example/p', Filtered('||a.example^$removeparam', 'https://a.example/p?x=1&y=2'),
    'removeparam: no value drops them all');
  CheckEquals('https://a.example/p?utm_source=x', Filtered('$removeparam=utm_source'#10 +
    '@@||a.example^$removeparam=utm_source', 'https://a.example/p?utm_source=x'),
    'removeparam: an exception keeps it');
end;

function Policies(const Lists, Url, TypeName: string; Kind: TModifierKind): string;
var
  Engine: TTestEngine;
  Details: TRequestDetails;
  Values: TCosmeticStringList;
  Index: Integer;
begin
  Result := '';
  Engine := TTestEngine.CreateWith(Lists, True, nil);
  try
    Engine.Prepare(Details, Url, '', TypeName);
    Values := PolicyValues(Engine.Matcher, Details, Kind);
    for Index := 0 to High(Values) do
    begin
      if Result <> '' then
        Result := Result + ' | ';
      Result := Result + Values[Index];
    end;
  finally
    Engine.Free;
  end;
end;

procedure TestPolicies;
begin
  CheckEquals('script-src ''none''', Policies('||site.example^$csp=script-src ''none''', 'https://site.example/',
    'main_frame', ModifierCsp), 'csp: added to the document');
  CheckEquals('', Policies('||site.example^$csp=script-src ''none'''#10'@@||site.example^$csp',
    'https://site.example/', 'main_frame', ModifierCsp), 'csp: @@$csp cancels them');
  CheckEquals('worker-src ''none''', Policies('||site.example^$csp=script-src ''none'''#10 +
    '||site.example^$csp=worker-src ''none'''#10'@@||site.example^$csp=script-src ''none''',
    'https://site.example/', 'main_frame', ModifierCsp), 'csp: an exception cancels its own value');
  CheckEquals('camera=()', Policies('||site.example^$permissions=camera=()', 'https://site.example/',
    'main_frame', ModifierPermissions), 'permissions: added to the document');
end;

procedure TestHeaders;
var
  Engine: TTestEngine;
  Details: TRequestDetails;
begin
  Engine := TTestEngine.CreateWith('||cdn.example^$header=via:1.1 google'#10 +
    '||other.example^$header=x-ad'#10'@@||other.example/ok^$header=x-ad', True, nil);
  try
    Engine.Prepare(Details, 'https://cdn.example/a.js', 'https://site.example/', 'script');
    Check(Engine.Matcher.MatchHeaders(Details, ['Via'], ['1.1 google']) = MatchBlock, 'header: name and value match');
    Engine.Prepare(Details, 'https://cdn.example/a.js', 'https://site.example/', 'script');
    Check(Engine.Matcher.MatchHeaders(Details, ['Via'], ['1.1 varnish']) = MatchNone, 'header: another value');
    Engine.Prepare(Details, 'https://cdn.example/a.js', 'https://site.example/', 'script');
    Check(Engine.Matcher.MatchRequest(Details) = MatchNone, 'header: not a filter for the request itself');
    Engine.Prepare(Details, 'https://other.example/x', 'https://site.example/', 'script');
    Check(Engine.Matcher.MatchHeaders(Details, ['X-Ad'], ['1']) = MatchBlock, 'header: by name alone');
    Engine.Prepare(Details, 'https://other.example/ok/x', 'https://site.example/', 'script');
    Check(Engine.Matcher.MatchHeaders(Details, ['X-Ad'], ['1']) = MatchAllow, 'header: an exception');
  finally
    Engine.Free;
  end;
end;

function Skipped(const Lists, Url: string; Trusted: Boolean; Blocked: Boolean = False): string;
var
  Engine: TTestEngine;
  Details: TRequestDetails;
begin
  Engine := TTestEngine.CreateWith(Lists, Trusted, nil);
  try
    Engine.Prepare(Details, Url, '', 'main_frame');
    if not SkipUrl(Engine.Matcher, Details, Url, Blocked, Result) then
      Result := '';
  finally
    Engine.Free;
  end;
end;

procedure TestUrlSkip;
var
  Parsed: TRegexReplacement;
  Engine: TTestEngine;
  Details: TRequestDetails;
  Values: TCosmeticStringList;
  NewUrl: string;
begin
  CheckEquals('https://dest.example/page?x=1', Skipped('||track.example/out$urlskip=?url',
    'https://track.example/out?url=https%3A%2F%2Fdest.example%2Fpage%3Fx%3D1', True), 'urlskip: ?param');
  CheckEquals('', Skipped('||track.example/out$urlskip=?url',
    'https://track.example/out?url=https%3A%2F%2Fdest.example%2F', False), 'urlskip: needs a trusted list');
  CheckEquals('https://dest.example/', Skipped('||track.example/out$urlskip=?u -base64',
    'https://track.example/out?u=aHR0cHM6Ly9kZXN0LmV4YW1wbGUv', True), 'urlskip: ?param -base64');
  CheckEquals('https://dest.example/a.mp3', Skipped('||pod.example/redirect.mp3/$urlskip=/\/redirect\.mp3\/(.*?\.mp3\b)/ +https',
    'https://pod.example/redirect.mp3/dest.example/a.mp3', True), 'urlskip: /regex/ +https');
  CheckEquals('', Skipped('||track.example/out$urlskip=?url', 'https://track.example/out?url=https%3A%2F%2Fd.example%2F',
    True, True), 'urlskip: not for a blocked request');
  CheckEquals('https://d.example/', ApplyUrlSkipSteps('https://t.example/?url=https%3A%2F%2Fd.example%2F', '?url -blocked',
    True), 'urlskip: -blocked allows it');
  CheckEquals('https://d.example/', ApplyUrlSkipSteps('https://t.example/x?https%3A%2F%2Fd.example%2F', '&1 -uricomponent',
    False), 'urlskip: &1 -uricomponent');
  Check(ParseRegexReplacement('/ad(s)?/x$1\/y/gi', Parsed) and (Parsed.Pattern = 'ad(s)?') and
    (Parsed.Replacement = 'x$1/y') and (Parsed.Flags = 'gi'), 'replace: value parsed');
  CheckEquals('[xs/y] and [x/y]', ApplyRegexReplacement('[ads] and [ad]', Parsed), 'replace: groups, global');
  Engine := TTestEngine.CreateWith('||api.example^$xhr,replace=/"ads":\[[^\]]*\]/"ads":[]/'#10 +
    '||api.example^$uritransform=/\/v1\//\/v2\//', True, nil);
  try
    Engine.Prepare(Details, 'https://api.example/v1/feed', 'https://site.example/', 'xhr');
    Values := ReplaceValues(Engine.Matcher, Details);
    Check((Length(Values) = 1) and ParseRegexReplacement(Values[0], Parsed) and
      (ApplyRegexReplacement('{"ads":[1,2],"x":1}', Parsed) = '{"ads":[],"x":1}'), 'replace: a response body');
    Engine.Prepare(Details, 'https://api.example/v1/feed', 'https://site.example/', 'xhr');
    Check(TransformUrl(Engine.Matcher, Details, 'https://api.example/v1/feed', NewUrl) and
      (NewUrl = 'https://api.example/v2/feed'), 'uritransform: the URL rewritten');
  finally
    Engine.Free;
  end;
  Engine := TTestEngine.CreateWith('||api.example^$xhr,replace=/a/b/', False, nil);
  try
    Engine.Prepare(Details, 'https://api.example/v1/feed', 'https://site.example/', 'xhr');
    Check(Length(ReplaceValues(Engine.Matcher, Details)) = 0, 'replace: dropped from an untrusted list');
  finally
    Engine.Free;
  end;
end;

procedure TestUboResources(const UboDirectory: string);
var
  Resources: TFilterResourceArray;
  ErrorText: string;
  Engine: TTestEngine;
  Catalog: TResourceCatalog;
begin
  if not DirectoryExists(UboDirectory) then
  begin
    WriteLn('  (uBO''s sources are not in ', UboDirectory, ': its resources are not checked)');
    Exit;
  end;
  Check(LoadUboResources(UboDirectory, Resources, ErrorText), 'resources: uBO''s read (' + ErrorText + ')');
  Engine := TTestEngine.CreateWith('', True, Resources);
  Catalog := TResourceCatalog.Create(Engine.Image);
  try
    WriteLn('  ', Catalog.Count, ' resources from uBO');
    Check(Catalog.FindRedirect('noop.js') >= 0, 'resources: noop.js');
    Check(Catalog.FindRedirect('1x1.gif') >= 0, 'resources: 1x1.gif');
    Check(Catalog.FindRedirect('2x2.png') >= 0, 'resources: 2x2.png');
    Check(Catalog.FindRedirect('noopframe') >= 0, 'resources: noop.html by its alias');
    Check(Catalog.FindRedirect('googlesyndication.com/adsbygoogle.js') >= 0, 'resources: adsbygoogle stub');
    Check(Catalog.FindRedirect('googletagservices_gpt.js') >= 0, 'resources: gpt stub');
    Check(Catalog.FindRedirect('google-analytics_ga.js') >= 0, 'resources: ga stub');
    Check(Catalog.FindScriptlet('set-constant') >= 0, 'resources: set-constant scriptlet');
    Check(Catalog.FindScriptlet('aopr') >= 0, 'resources: aopr alias');
    Check((Catalog.FindScriptlet('trusted-set-constant') >= 0) and
      ((Catalog.Flags(Catalog.FindScriptlet('trusted-set-constant')) and ResourceRequiresTrust) <> 0),
      'resources: trusted-set-constant needs trust');
    Check(Pos('function', Catalog.Body(Catalog.FindScriptlet('set-constant'))) = 1, 'resources: scriptlet source');
  finally
    Catalog.Free;
    Engine.Free;
  end;
end;

procedure RunModifierTests(const UboDirectory: string);
begin
  TestRedirects;
  TestRemoveParam;
  TestPolicies;
  TestHeaders;
  TestUrlSkip;
  TestUboResources(UboDirectory);
end;

end.
