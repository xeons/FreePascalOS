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

  The cases marked "uBO" are uBlock Origin's own tests
  (platform/npm/tests/snfe.js, https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, GPLv3.
}

{
  Network filters: parsing, the options, and matching.
}
unit ContentBlockingTest.Network;

{$mode objfpc}
{$H+}

interface

procedure RunNetworkTests;

implementation

uses
  SysUtils,
  TestChecks,
  ContentBlocking.NetworkFilters,
  ContentBlocking.NetworkParser,
  ContentBlocking.RequestTypes,
  ContentBlockingTest.Engine;

procedure CheckMatch(const Lists, Url, DocumentUrl, TypeName: string; Expected: Integer; const Name: string;
  const Method: string = 'GET');
var
  Engine: TTestEngine;
  Actual: Integer;
begin
  Engine := TTestEngine.Create(Lists);
  try
    Actual := Engine.Match(Url, DocumentUrl, TypeName, Method);
    if Actual <> Expected then
      WriteLn('  ', Name, ': got ', Actual, ' expected ', Expected, ' (filter ', Engine.LastFilterText, ')');
    Check(Actual = Expected, Name);
  finally
    Engine.Free;
  end;
end;

procedure TestUboCases;
begin
  CheckMatch('||example.net^', 'https://www.example.net/', 'https://www.example.com/', 'image', 1,
    'uBO: pure-hostname block filter');
  CheckMatch('||example.net^'#10'@@||example.net^', 'https://www.example.net/', 'https://www.example.com/',
    'image', 2, 'uBO: pure-hostname exception filter');
  CheckMatch('@@||example.net^'#10'||example.net^$important', 'https://www.example.net/',
    'https://www.example.com/', 'image', 1, 'uBO: pure-hostname block-important filter');
  CheckMatch('||example.com^$~stylesheet,all', 'https://www.example.com/', 'https://www.example.com/',
    'stylesheet', 0, 'uBO: block all except stylesheets #1');
  CheckMatch('||example.com^$all,~stylesheet', 'https://www.example.com/', 'https://www.example.com/',
    'stylesheet', 0, 'uBO: block all except stylesheets #2');
  CheckMatch('.js$domain=foo.*|bar.*'#10'/^/$domain=example.*|foo.*', 'https://localhost/baz.js',
    'https://localhost/', 'script', 0, 'uBO: not match on localhost');
  CheckMatch('/\.com\/[a-z]{9,}\/[a-z]{9,}\.js$/$script,1p',
    'https://example.com/LQMDQSMLDAZAEHERE/LQMDQSMLDAZAEHERE.js', 'https://example.com/', 'script', 1,
    'uBO: regex-based filter without match-case');
  CheckMatch('/\.com\/[a-z]{9,}\/[a-z]{9,}\.js$/$script,1p,match-case',
    'https://example.com/LQMDQSMLDAZAEHERE/LQMDQSMLDAZAEHERE.js', 'https://example.com/', 'script', 0,
    'uBO: regex-based filter with match-case');
  CheckMatch('||example.com^$third-party', 'https://example.com/', 'https://example.org/', 'script', 1,
    'uBO: 3p hostname filter, third party');
  CheckMatch('||example.com^$third-party', 'https://example.com/', 'https://www.example.com/', 'script', 0,
    'uBO: 3p hostname filter, first party');
end;

procedure TestPatterns;
begin
  CheckMatch('/banner/*/img^', 'http://example.com/banner/foo/img', 'http://example.com/', 'image', 1,
    'generic: separator at the end of the URL');
  CheckMatch('/banner/*/img^', 'http://example.com/banner/foo/bar/img?param', 'http://example.com/', 'image', 1,
    'generic: separator then a query');
  CheckMatch('/banner/*/img^', 'http://example.com/banner//img/foo', 'http://example.com/', 'image', 1,
    'generic: empty wildcard');
  CheckMatch('/banner/*/img^', 'http://example.com/banner/img', 'http://example.com/', 'image', 0,
    'generic: the wildcard needs its slashes');
  CheckMatch('/banner/*/img^', 'http://example.com/banner/foo/imgraph', 'http://example.com/', 'image', 0,
    'generic: no separator');
  CheckMatch('||ads.example.com^', 'http://ads.example.com/foo.gif', '', 'image', 1, 'hostname: exact');
  CheckMatch('||ads.example.com^', 'http://server1.ads.example.com/foo.gif', '', 'image', 1, 'hostname: subdomain');
  CheckMatch('||ads.example.com^', 'https://ads.example.com:8000/', '', 'image', 1, 'hostname: port');
  CheckMatch('||ads.example.com^', 'http://ads.example.com.ua/foo.gif', '', 'image', 0, 'hostname: longer TLD');
  CheckMatch('||ads.example.com^', 'http://example.com/redirect/http://ads.example.com/', '', 'image', 0,
    'hostname: only in the path');
  CheckMatch('|http://example.com/|', 'http://example.com/', '', 'image', 1, 'anchors: both');
  CheckMatch('|http://example.com/|', 'http://example.com/foo.gif', '', 'image', 0, 'anchors: right fails');
  CheckMatch('.swf|', 'http://example.com/annoyingflash.swf', '', 'object', 1, 'anchors: right');
  CheckMatch('.swf|', 'http://example.com/swf/index.html', '', 'object', 0, 'anchors: right, not at the end');
  { uBO: a pattern that looks like a hostname is one ("swf|" names the
    host "swf"). }
  CheckMatch('swf|', 'http://example.com/annoyingflash.swf', '', 'object', 0, 'anchors: a bare word is a hostname');
  CheckMatch('||example.com/ads/', 'https://cdn.example.com/ads/a.png', '', 'image', 1, 'hostname anchor with path');
  CheckMatch('||example.com/ads/', 'https://badexample.com/ads/a.png', '', 'image', 0,
    'hostname anchor needs a dot boundary');
  CheckMatch('&ad_type=', 'https://example.com/x?a=1&ad_type=2', '', 'image', 1, 'plain: query part');
  CheckMatch('0.0.0.0 tracker.example', 'https://www.tracker.example/p', '', 'script', 1, 'hosts file line');
  CheckMatch('127.0.0.1 localhost', 'https://localhost/', '', 'script', 0, 'hosts file: localhost ignored');
  CheckMatch('tracker.example.org', 'https://a.tracker.example.org/x.js', '', 'script', 1, 'bare hostname');
  CheckMatch('*$script,domain=example.com', 'https://cdn.other.net/a.js', 'https://www.example.com/', 'script', 1,
    'just origin: script from example.com');
  CheckMatch('*$script,domain=example.com', 'https://cdn.other.net/a.png', 'https://www.example.com/', 'image', 0,
    'just origin: not an image');
  CheckMatch('|https://$domain=example.*', 'https://x.net/a', 'https://www.example.co.uk/', 'image', 1,
    'just origin: entity');
end;

procedure TestOptions;
begin
  CheckMatch('127.0.0.1 amazon-adsystem.com'#10'@@||amazon-adsystem.com/$script,domain=avclub.com|gizmodo.com|jalopnik.com',
    'https://c.amazon-adsystem.com/aax2/apstag.js', 'https://gizmodo.com/', 'script', 2,
    'exception with a trailing slash and sites');
  CheckMatch('||svonm.com/hd-main.js$script,redirect=hd-main.js,domain=kicker.de|myspass.de'#10 +
    '@@||svonm.com/hd-main.js$script,domain=kicker.de|kino.de'#10 +
    '@@||svonm.com/hd-main.js$script,domain=kicker.de|kino.de,badfilter', 'https://hgc.svonm.com/hd-main.js?c=1',
    'https://www.kicker.de/', 'script', 1, 'badfilter: cancels an exception');
  CheckMatch('$image,script,stylesheet,subdocument,third-party,xmlhttprequest,domain=pirateproxy.live|thepiratebay.org',
    'https://torrindex.net/static/tinysort.min.js', 'https://thepiratebay.org/top.php', 'script', 1,
    'just origin: types and party');
  CheckMatch('$image,script,stylesheet,third-party,domain=a.org|b.org'#10'*$image,css,3p,domain=b.org,badfilter',
    'https://x.net/a.css', 'https://b.org/', 'stylesheet', 0, 'badfilter: cancels a type at one site');
  CheckMatch('$image,script,stylesheet,third-party,domain=a.org|b.org'#10'*$image,css,3p,domain=b.org,badfilter',
    'https://x.net/a.js', 'https://b.org/', 'script', 1, 'badfilter: leaves the other types');
  CheckMatch('$image,script,stylesheet,third-party,domain=a.org|b.org'#10'*$image,css,3p,domain=b.org,badfilter',
    'https://x.net/a.css', 'https://a.org/', 'stylesheet', 1, 'badfilter: leaves the other sites');
  CheckMatch('||x.com^$script,image'#10'||x.com^$script,badfilter', 'https://x.com/a.png', '', 'image', 1,
    'badfilter: one type of a typed filter');
  CheckMatch('/ads/$domain=a.com|~b.a.com', 'https://x.net/ads/1', 'https://a.com/', 'image', 1, 'domain: hit');
  CheckMatch('/ads/$domain=a.com|~b.a.com', 'https://x.net/ads/1', 'https://b.a.com/', 'image', 0, 'domain: miss');
  CheckMatch('/ads/$domain=a.com|~b.a.com', 'https://x.net/ads/1', 'https://c.com/', 'image', 0, 'domain: none');
  CheckMatch('/ads/$domain=~a.com', 'https://x.net/ads/1', 'https://c.com/', 'image', 1, 'domain: only negated');
  CheckMatch('/ads/$to=x.net', 'https://cdn.x.net/ads/1', 'https://c.com/', 'image', 1, 'to: hit');
  CheckMatch('/ads/$to=~x.net', 'https://cdn.x.net/ads/1', 'https://c.com/', 'image', 0, 'to: negated');
  CheckMatch('*$3p,script,denyallow=cdn.net|x.org,domain=site.com', 'https://a.cdn.net/j.js', 'https://site.com/',
    'script', 0, 'denyallow: allowed host');
  CheckMatch('*$3p,script,denyallow=cdn.net|x.org,domain=site.com', 'https://evil.com/j.js', 'https://site.com/',
    'script', 1, 'denyallow: other host');
  CheckMatch('/api/$method=post', 'https://x.com/api/v', 'https://x.com/', 'xmlhttprequest', 1, 'method: post',
    'POST');
  CheckMatch('/api/$method=post', 'https://x.com/api/v', 'https://x.com/', 'xmlhttprequest', 0, 'method: get',
    'GET');
  CheckMatch('/api/$method=~get', 'https://x.com/api/v', 'https://x.com/', 'xmlhttprequest', 0, 'method: ~get');
  CheckMatch('||cdn.x.com^$strict1p', 'https://cdn.x.com/a', 'https://www.x.com/', 'script', 0,
    'strict1p: same site, other host');
  CheckMatch('||cdn.x.com^$strict3p', 'https://cdn.x.com/a', 'https://www.x.com/', 'script', 1,
    'strict3p: same site, other host');
  CheckMatch('||x.com^$1p', 'https://cdn.x.com/a', 'https://www.x.com/', 'script', 1, '1p: same site');
  CheckMatch('||x.com^$popup', 'https://x.com/', 'https://y.com/', 'popup', 1, 'popup: named');
  CheckMatch('||x.com^', 'https://x.com/', 'https://y.com/', 'popup', 0, 'popup: not without the option');
  CheckMatch('||x.com^$document', 'https://x.com/', '', 'main_frame', 1, 'document: named');
  CheckMatch('||x.com^', 'https://x.com/', '', 'main_frame', 0, 'document: not without the option');
  CheckMatch('||x.com^$script'#10'||x.com^$badfilter', 'https://x.com/a.js', '', 'script', 1,
    'badfilter: other options stay');
  CheckMatch('||x.com^$script'#10'||x.com^$script,badfilter', 'https://x.com/a.js', '', 'script', 0,
    'badfilter: cancels');
  CheckMatch('/Ads/$match-case', 'https://x.com/ads/1', '', 'image', 0, 'match-case: lower case URL');
  CheckMatch('||x.com^$image,css', 'https://x.com/a.css', '', 'stylesheet', 1, 'types: css');
  CheckMatch('||x.com^$image,css', 'https://x.com/a.js', '', 'script', 0, 'types: not script');
  CheckMatch('||x.com^$xhr', 'https://x.com/api', '', 'xmlhttprequest', 1, 'types: xhr');
  CheckMatch('||x.com^$websocket', 'wss://x.com/s', '', 'websocket', 1, 'types: websocket');
  CheckMatch('||x.com^$ping', 'https://x.com/b', '', 'beacon', 1, 'types: ping');
  CheckMatch('||x.com^$frame', 'https://x.com/b', '', 'sub_frame', 1, 'types: frame');
end;

procedure TestParser;
var
  Filter: TNetworkFilter;
begin
  Check(ParseNetworkFilter('||example.com^$third-party,script', Filter) = ParsedFilter, 'parse: hostname options');
  Check((Filter.Flavor = PatternHostname) and (Filter.Pattern = 'example.com') and
    (Filter.Party = ThirdPartyRealm) and (Filter.TypeBits = TypeBit(RequestScript)), 'parse: hostname fields');
  Check(ParseNetworkFilter('@@||example.com/ads/*.js|', Filter) = ParsedFilter, 'parse: exception');
  Check(Filter.IsException and (Filter.Anchor = AnchorHostname or AnchorRight) and (Filter.Pattern = 'example.com/ads/*.js'),
    'parse: exception fields');
  Check(ParseNetworkFilter('*$removeparam=/^(utm_|ref)/,doc', Filter) = ParsedFilter, 'parse: removeparam regex');
  Check(Filter.ModifierValue = '/^(utm_|ref)/', 'parse: removeparam value');
  Check(ParseNetworkFilter('||x.com^$removeparam=/a{1,2}/', Filter) = ParsedFilter, 'parse: comma in a value');
  Check(Filter.ModifierValue = '/a{1,2}/', 'parse: comma in a value kept');
  Check(ParseNetworkFilter('||x.com^$script,unknownoption', Filter) <> ParsedFilter, 'parse: an unknown option');
  Check(ParseNetworkFilter('example.com##.ad', Filter) = ParsedFilter, 'parse: (a network filter by itself)');
  Check(ParseNetworkFilter('||x.com^$csp=script-src ''none''', Filter) = ParsedFilter, 'parse: csp');
  Check((Filter.Modifier = ModifierCsp) and (Filter.TypeBits = TypeBit(RequestMainFrame) or TypeBit(RequestSubFrame)),
    'parse: csp applies to documents');
  Check(ParseNetworkFilter('||x.com/a.js$script,redirect=noop.js:5', Filter) = ParsedFilter, 'parse: redirect');
  Check(Filter.Modifier = ModifierRedirect, 'parse: redirect kind');
  Check(ParseNetworkFilter('/ads$important,~third-party', Filter) = ParsedFilter, 'parse: negated party');
  Check(Filter.Important and (Filter.Party = FirstPartyRealm), 'parse: important first party');
  Check(ParseNetworkFilter('@@||x.com^$important', Filter) = ParsedInvalid, 'parse: important exception');
  Check(ParseNetworkFilter('/ads/ foo', Filter) = ParsedInvalid, 'parse: whitespace');
  Check(ParseNetworkFilter('||x.com^$domain=a.com|b.*|~c.a.com', Filter) = ParsedFilter, 'parse: domains');
  Check((Length(Filter.FromDomains) = 3) and (Filter.FromDomains[2] = '~c.a.com'), 'parse: domain entries');
end;

procedure RunNetworkTests;
begin
  WriteLn('network filters');
  TestUboCases;
  TestPatterns;
  TestOptions;
  TestParser;
end;

end.
