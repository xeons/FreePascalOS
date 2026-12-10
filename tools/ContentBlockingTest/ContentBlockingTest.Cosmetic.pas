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
  Extended filters: what a page gets of hiding, style, procedural,
  scriptlet and HTML filters, with their exceptions, and the CSS made
  from them.
}
unit ContentBlockingTest.Cosmetic;

{$mode objfpc}
{$H+}

interface

procedure RunCosmeticTests;

implementation

uses
  SysUtils,
  TestChecks,
  ContentBlocking.Images,
  ContentBlocking.ListCompiler,
  ContentBlocking.CosmeticMatcher;

const
  Lists =
    '##.banner-ad'#10 +
    '##.generic-excepted'#10 +
    '##.sidebar-ad'#10 +
    'example.com#@#.generic-excepted'#10 +
    'example.com,~shop.example.com##.promo'#10 +
    'example.*##.entity-ad'#10 +
    'example.com##.page:style(margin-top: 0 !important)'#10 +
    'example.com##.box:has-text(Sponsored)'#10 +
    'example.com#?#.item:-abp-contains(Advert)'#10 +
    'example.com##+js(set-constant, adsAllowed, true)'#10 +
    'example.com##^script:has-text(adblock)'#10 +
    'example.com##^responseheader(X-Tracking)'#10 +
    'other.org##+js(trusted-set-cookie, a, b)'#10 +
    'other.org#@#+js()'#10 +
    'other.org##+js(nowebrtc)'#10 +
    '*##.everywhere:style(color: red)'#10 +
    '##.generic:style(color: red)'#10;

function Has(const List: TCosmeticStrings; const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(List) do
    if List[Index] = Text then
      Exit(True);
  Result := False;
end;

procedure RunCosmeticTests;
var
  Image: TFilterImage;
  Filters: TPageFilters;
  Css: string;
begin
  WriteLn('cosmetic filters');
  { Not trusted: "trusted-" scriptlets are dropped. }
  Image := TFilterImage.FromBytes(CompileFilterLists(['test'], [Lists], [False]));
  try
    FiltersForPage(Image, 'www.example.com', Filters);
    Check(Has(Filters.Hide, '.promo'), 'specific: parent domain');
    Check(Has(Filters.Hide, '.entity-ad'), 'specific: entity');
    Check(Has(Filters.Styles, '.page:style(margin-top: 0 !important)'), 'style filter');
    Check(Has(Filters.Styles, '.everywhere:style(color: red)'), 'style filter for every site ("*##")');
    Check(Has(Filters.Procedural, '.box:has-text(Sponsored)'), 'procedural: :has-text');
    Check(Has(Filters.Procedural, '.item:has-text(Advert)'), 'procedural: ABP spelling converted');
    Check(Has(Filters.Scriptlets, 'set-constant, adsAllowed, true'), 'scriptlet');
    Check(Has(Filters.HtmlFilters, 'script:has-text(adblock)'), 'HTML filter');
    Check(Has(Filters.ResponseHeaders, 'x-tracking'), 'response header filter');
    Check(Has(Filters.GenericExceptions, '.generic-excepted'), 'generic exception of the page');
    FiltersForPage(Image, 'shop.example.com', Filters);
    Check(not Has(Filters.Hide, '.promo'), 'specific: "~" site excepted');
    FiltersForPage(Image, 'other.org', Filters);
    Check(Length(Filters.Scriptlets) = 0, '"#@#+js()" cancels the page''s scriptlets');
    Check(not Has(Filters.Hide, '.promo'), 'specific: other site');
    Css := GenericHidingCss(Image, nil);
    Check(Pos('.banner-ad{display:none!important}', Css) > 0, 'generic CSS');
    Check(Pos('.generic{', Css) = 0, 'no generic style filters');
    Css := GenericHidingCss(Image, ['.generic-excepted']);
    Check((Pos('.generic-excepted', Css) = 0) and (Pos('.sidebar-ad', Css) > 0), 'generic CSS less exceptions');
    Css := SpecificCss(['.a', '.b{x}'], ['.c:style(color: red)']);
    Check(Css = '.a{display:none!important}'#10'.c{color: red}'#10, 'specific CSS (unsafe selector dropped)');
  finally
    Image.Free;
  end;
end;

end.
