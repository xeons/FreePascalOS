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
  Procedural cosmetic filters (WebView.ProceduralCompiler,
  WebView.ProceduralSelectors) on sample pages, with uBO's examples of
  each operator; and HTML filters (WebView.HtmlFilters) on documents.
}
unit ContentBlockingTest.Procedural;

{$mode objfpc}
{$H+}

interface

procedure RunProceduralTests;

implementation

uses
  SysUtils,
  TestChecks,
  Web.Dom,
  Web.Html.Parser,
  WebView.ProceduralCompiler,
  WebView.ProceduralSelectors,
  WebView.HtmlFilters,
  ContentBlockingTest.Engine;

const
  SamplePage =
    '<!DOCTYPE html><html><head><title>t</title></head><body>' +
    '<div id="feed">' +
      '<div class="post" id="p1"><span>Hello</span></div>' +
      '<div class="post" id="p2"><span class="tag">Sponsored</span><a href="/x">ad</a></div>' +
      '<div class="post" id="p3" data-ad-slot="12"><p>Long text here for length</p></div>' +
      '<div class="post promoted big" id="p4"><b><i id="deep">Promoted</i></b></div>' +
    '</div>' +
    '<aside id="side"><div id="s1">side</div></aside>' +
    '<footer id="foot">foot</footer>' +
    '</body></html>';

type
  TTestEnvironment = class(TProceduralEnvironment)
  public
    function ComputedValue(Element: TElement; const Prop, Pseudo: string): string; override;
    function PathAndQuery: string; override;
    function PropertyValue(Element: TElement; const Path: string; out Value: string): Boolean; override;
  end;

function TTestEnvironment.ComputedValue(Element: TElement; const Prop, Pseudo: string): string;
begin
  { p3 is "positioned": a stand-in for layout. }
  Result := '';
  if (Prop = 'position') and (Pseudo = '') then
    if Element.GetAttribute('id') = 'p3' then
      Result := 'absolute'
    else
      Result := 'static';
  if (Prop = 'content') and (Pseudo = '::before') and (Element.GetAttribute('id') = 'p1') then
    Result := '"Ad"';
end;

function TTestEnvironment.PathAndQuery: string;
begin
  Result := '/news/article?id=5';
end;

{ A stand-in for the page's script: p2 has "adData.kind" = "sponsored". }
function TTestEnvironment.PropertyValue(Element: TElement; const Path: string; out Value: string): Boolean;
begin
  Value := '';
  Result := (Path = 'adData.kind') and (Element.GetAttribute('id') = 'p2');
  if Result then
    Value := 'sponsored';
end;

function IdsOf(const Nodes: TNodeArray): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Nodes) do
  begin
    if Result <> '' then
      Result := Result + ' ';
    if Nodes[Index] is TElement then
      Result := Result + TElement(Nodes[Index]).GetAttribute('id');
  end;
end;

function Picked(const Raw: string): string;
var
  Document: TDocument;
  Selector: TProceduralSelector;
  Environment: TTestEnvironment;
begin
  Selector := CompileProceduralSelector(Raw);
  if Selector = nil then
    Exit('(invalid)');
  Document := ParseHtmlText(SamplePage);
  Environment := TTestEnvironment.Create;
  try
    Result := IdsOf(ExecProceduralSelector(Selector, Document, Environment));
  finally
    Environment.Free;
    Document.Free;
    Selector.Free;
  end;
end;

procedure TestOperators;
begin
  CheckEquals('p2', Picked('.post:has-text(Sponsored)'), 'procedural: :has-text(text)');
  CheckEquals('p2 p4', Picked('.post:has-text(/^(Sponsored|Promoted)/)'), 'procedural: :has-text(/regex/)');
  CheckEquals('p2', Picked('.post:-abp-contains(Sponsored)'), 'procedural: :-abp-contains()');
  CheckEquals('p2', Picked('.post:has(span:has-text(Sponsored))'), 'procedural: :has() holding a procedural one');
  CheckEquals('p1 p3 p4', Picked('.post:not(:has-text(Sponsored))'), 'procedural: :not() holding a procedural one');
  CheckEquals('p2', Picked('.post:has(> a[href="/x"])'), 'procedural: plain :has() stays CSS');
  CheckEquals('p4', Picked('#deep:upward(2)'), 'procedural: :upward(n)');
  CheckEquals('p4', Picked('#deep:upward(.post)'), 'procedural: :upward(selector)');
  CheckEquals('p4', Picked('#deep:nth-ancestor(2)'), 'procedural: :nth-ancestor()');
  CheckEquals('p3', Picked('.post:matches-attr(/data-ad-/)'), 'procedural: :matches-attr(/name/)');
  CheckEquals('p3', Picked('.post:matches-attr("data-ad-slot"="12")'), 'procedural: :matches-attr(name=value)');
  CheckEquals('', Picked('.post:matches-attr(data-ad-slot=13)'), 'procedural: :matches-attr() wrong value');
  CheckEquals('p3', Picked('.post:matches-css(position: absolute)'), 'procedural: :matches-css()');
  CheckEquals('p3', Picked('.post:matches-css(position: /^abs/)'), 'procedural: :matches-css(/regex/)');
  CheckEquals('p1', Picked('.post:matches-css-before(content: /Ad/)'), 'procedural: :matches-css-before()');
  CheckEquals('p2', Picked('.post:matches-prop(adData.kind)'), 'procedural: :matches-prop(name) defined');
  CheckEquals('p2', Picked('.post:matches-prop(adData.kind=sponsored)'), 'procedural: :matches-prop(name=value)');
  CheckEquals('p2', Picked('.post:matches-prop(adData.kind=/^spon/)'), 'procedural: :matches-prop(name=/regex/)');
  CheckEquals('', Picked('.post:matches-prop(adData.kind=other)'), 'procedural: :matches-prop() wrong value');
  CheckEquals('p3', Picked('.post:min-text-length(20)'), 'procedural: :min-text-length()');
  CheckEquals('p1 p2 p3 p4', Picked('.post:matches-path(/^\/news\//)'), 'procedural: :matches-path() on the page');
  CheckEquals('', Picked('.post:matches-path(/shop)'), 'procedural: :matches-path() elsewhere');
  CheckEquals('p2', Picked('.post:has-text(Sponsored):watch-attr(class)'), 'procedural: :watch-attr() passes');
  CheckEquals('p2 p3 p4 side foot', Picked('#p1:others()'), 'procedural: :others()');
  CheckEquals('p3', Picked('.post:has-text(Sponsored) + .post'), 'procedural: CSS after an operator (spath)');
  CheckEquals('p2', Picked('.post:has-text(Sponsored) > span:upward(1)'), 'procedural: spath then :upward()');
  CheckEquals('(invalid)', Picked('.post:has-text(x):remove():upward(1)'), 'procedural: nothing after the action');
  CheckEquals('(invalid)', Picked('> .post:has-text(x)'), 'procedural: no relative selector at the top');
  CheckEquals('(invalid)', Picked('.post:style(background: url(x))'), 'procedural: :style() without url()');
end;

procedure TestActions;
var
  Document: TDocument;
  Selector: TProceduralSelector;
  Environment: TProceduralEnvironment;
begin
  Environment := TProceduralEnvironment.Create;
  Document := ParseHtmlText(SamplePage);
  try
    Selector := CompileProceduralSelector('.post:has-text(Sponsored):remove()');
    Check((Selector <> nil) and (Selector.Action = ActionRemove), 'action: :remove() compiled');
    ApplyRemovalAction(Selector, ExecProceduralSelector(Selector, Document, Environment));
    Selector.Free;
    Check(Document.GetElementById('p2') = nil, 'action: :remove() removes');
    Selector := CompileProceduralSelector('.post:remove-attr(/^data-/)');
    ApplyRemovalAction(Selector, ExecProceduralSelector(Selector, Document, Environment));
    Selector.Free;
    Check(not Document.GetElementById('p3').HasAttribute('data-ad-slot'), 'action: :remove-attr()');
    Selector := CompileProceduralSelector('#p4:remove-class(/^pro/)');
    ApplyRemovalAction(Selector, ExecProceduralSelector(Selector, Document, Environment));
    Selector.Free;
    CheckEquals('post big', Document.GetElementById('p4').GetAttribute('class'), 'action: :remove-class()');
    Selector := CompileProceduralSelector('.post:has-text(Long):style(color: red !important)');
    Check((Selector <> nil) and (Selector.Action = ActionStyle) and (Selector.ActionText = 'color: red !important'),
      'action: :style()');
    Selector.Free;
  finally
    Document.Free;
    Environment.Free;
  end;
end;

procedure TestHtmlFilters;
var
  Filtered: string;
  Selectors: array of string;
begin
  Selectors := ['script:has-text(adsbygoogle)', 'div.banner', '.post:has-text(Sponsored)'];
  Filtered := FilterHtmlDocument('<!doctype html><html><head><script>var a=1</script>' +
    '<script>(adsbygoogle=[]).push({})</script></head><body><div class="banner">x</div>' +
    '<div class="post">Sponsored</div><p>kept</p></body></html>', Selectors, '');
  Check(Pos('adsbygoogle', Filtered) = 0, 'html filter: script:has-text() removed');
  Check(Pos('var a=1', Filtered) > 0, 'html filter: other scripts kept');
  Check(Pos('banner', Filtered) = 0, 'html filter: CSS selector removed');
  Check(Pos('Sponsored', Filtered) = 0, 'html filter: procedural removed');
  Check(Pos('<p>kept</p>', Filtered) > 0, 'html filter: the rest kept');
  Check(Pos('<!DOCTYPE html>', Filtered) = 1, 'html filter: the doctype kept');
  CheckEquals('', FilterHtmlDocument('<p>nothing</p>', ['div.none'], ''), 'html filter: unchanged gives nothing');
end;

procedure RunProceduralTests;
begin
  TestOperators;
  TestActions;
  TestHtmlFilters;
end;

end.
