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

  The filter semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  Which token of a pattern a filter is filed under. Tokens that are in
  most URLs ("https", "com", "js", "www"...) make poor keys: a filter
  filed under one is tried for nearly every request. uBO's table of how
  common each is (counted over real traffic) ranks them; any other
  token of two or more characters is best, a one-character token comes
  next, the common ones last.
}
unit ContentBlocking.TokenChoice;

{$mode objfpc}
{$H+}

interface

{ 0 for a good token, higher for worse ones. }
function TokenBadness(const Token: string): Integer;
{ The best token of a plain or generic pattern (lower case) and where it
  starts (1-based); False when every token touches a "*". }
function BestTokenOfPattern(const Pattern: string; out Token: string; out Start: Integer): Boolean;

implementation

uses
  ContentBlocking.Hashing;

type
  TBadToken = record
    Text: string;
    Count: Integer;
  end;

const
  BadTokens: array[0..99] of TBadToken = (
    (Text: 'https'; Count: 123617), (Text: 'com'; Count: 76987), (Text: 'js'; Count: 43620),
    (Text: 'www'; Count: 33129), (Text: 'jpg'; Count: 32221), (Text: 'images'; Count: 31812),
    (Text: 'css'; Count: 19715), (Text: 'png'; Count: 19140), (Text: 'static'; Count: 15724),
    (Text: 'net'; Count: 15239), (Text: 'de'; Count: 13155), (Text: 'img'; Count: 11109),
    (Text: 'assets'; Count: 10746), (Text: 'min'; Count: 7807), (Text: 'cdn'; Count: 7568),
    (Text: 'content'; Count: 6900), (Text: 'wp'; Count: 6444), (Text: 'fonts'; Count: 6095),
    (Text: 'svg'; Count: 5976), (Text: 'http'; Count: 5813), (Text: 'ssl'; Count: 5735),
    (Text: 'amazon'; Count: 5440), (Text: 'ru'; Count: 5427), (Text: 'fr'; Count: 5199),
    (Text: 'facebook'; Count: 5178), (Text: 'en'; Count: 5146), (Text: 'image'; Count: 5028),
    (Text: 'html'; Count: 4837), (Text: 'media'; Count: 4833), (Text: 'co'; Count: 4783),
    (Text: 'php'; Count: 3972), (Text: '2019'; Count: 3943), (Text: 'org'; Count: 3924),
    (Text: 'jquery'; Count: 3531), (Text: '02'; Count: 3438), (Text: 'api'; Count: 3382),
    (Text: 'gif'; Count: 3350), (Text: 'eu'; Count: 3322), (Text: 'prod'; Count: 3289),
    (Text: 'woff2'; Count: 3200), (Text: 'logo'; Count: 3194), (Text: 'themes'; Count: 3107),
    (Text: 'icon'; Count: 3048), (Text: 'google'; Count: 3026), (Text: 'v1'; Count: 3019),
    (Text: 'uploads'; Count: 2963), (Text: 'googleapis'; Count: 2860), (Text: 'v3'; Count: 2816),
    (Text: 'tv'; Count: 2762), (Text: 'icons'; Count: 2748), (Text: 'core'; Count: 2601),
    (Text: 'gstatic'; Count: 2581), (Text: 'ac'; Count: 2509), (Text: 'utag'; Count: 2466),
    (Text: 'id'; Count: 2459), (Text: 'ver'; Count: 2448), (Text: 'rsrc'; Count: 2387),
    (Text: 'files'; Count: 2361), (Text: 'uk'; Count: 2357), (Text: 'us'; Count: 2271),
    (Text: 'pl'; Count: 2262), (Text: 'common'; Count: 2205), (Text: 'public'; Count: 2076),
    (Text: '01'; Count: 2016), (Text: 'na'; Count: 1957), (Text: 'v2'; Count: 1954),
    (Text: '12'; Count: 1914), (Text: 'thumb'; Count: 1895), (Text: 'web'; Count: 1853),
    (Text: 'ui'; Count: 1841), (Text: 'default'; Count: 1825), (Text: 'main'; Count: 1737),
    (Text: 'false'; Count: 1715), (Text: '2018'; Count: 1697), (Text: 'embed'; Count: 1639),
    (Text: 'player'; Count: 1634), (Text: 'dist'; Count: 1599), (Text: 'woff'; Count: 1593),
    (Text: 'global'; Count: 1593), (Text: 'json'; Count: 1572), (Text: '11'; Count: 1566),
    (Text: '600'; Count: 1559), (Text: 'app'; Count: 1556), (Text: 'styles'; Count: 1533),
    (Text: 'plugins'; Count: 1526), (Text: '274'; Count: 1512), (Text: 'random'; Count: 1505),
    (Text: 'sites'; Count: 1505), (Text: 'imasdk'; Count: 1501), (Text: 'bridge3'; Count: 1501),
    (Text: 'news'; Count: 1496), (Text: 'width'; Count: 1494), (Text: 'thumbs'; Count: 1485),
    (Text: 'ttf'; Count: 1470), (Text: 'ajax'; Count: 1463), (Text: 'user'; Count: 1454),
    (Text: 'scripts'; Count: 1446), (Text: 'twitter'; Count: 1440), (Text: 'crop'; Count: 1431),
    (Text: 'new'; Count: 1412));

function TokenBadness(const Token: string): Integer;
var
  Index: Integer;
begin
  if Length(Token) <= 1 then
    Exit(1);
  for Index := Low(BadTokens) to High(BadTokens) do
    if BadTokens[Index].Text = Token then
      Exit(BadTokens[Index].Count);
  Result := 0;
end;

function BestTokenOfPattern(const Pattern: string; out Token: string; out Start: Integer): Boolean;
var
  Index, RunStart, RunLength, Badness, BestBadness: Integer;
  Candidate: string;
begin
  Token := '';
  Start := 0;
  Result := False;
  BestBadness := MaxInt;
  Index := 1;
  while Index <= Length(Pattern) do
  begin
    if not IsTokenChar(Pattern[Index]) then
    begin
      Inc(Index);
      Continue;
    end;
    RunStart := Index;
    while (Index <= Length(Pattern)) and IsTokenChar(Pattern[Index]) do
      Inc(Index);
    RunLength := Index - RunStart;
    Candidate := Copy(Pattern, RunStart, RunLength);
    Badness := TokenBadness(Candidate);
    if Badness >= BestBadness then
      Continue;
    if (RunStart > 1) and (Pattern[RunStart - 1] = '*') then
      Continue;
    if (RunLength < MaximumTokenLength) and (Index <= Length(Pattern)) and (Pattern[Index] = '*') then
      Continue;
    Token := Candidate;
    Start := RunStart;
    Result := True;
    if Badness = 0 then
      Break;
    BestBadness := Badness;
  end;
end;

end.
