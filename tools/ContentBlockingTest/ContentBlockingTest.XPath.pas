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
  libweb's XPath 1.0 (Web.Dom.XPath) on a small page: axes, predicates,
  the functions and operators, the conversions, errors; and the
  ":xpath()" expressions uBO's own lists use, through procedural
  filters.
}
unit ContentBlockingTest.XPath;

{$mode objfpc}
{$H+}

interface

procedure RunXPathTests;

implementation

uses
  SysUtils,
  TestChecks,
  Web.Dom,
  Web.Html.Parser,
  Web.Dom.XPath.Values,
  Web.Dom.XPath,
  WebView.ProceduralCompiler,
  WebView.ProceduralSelectors;

const
  Page =
    '<!DOCTYPE html><html><head><title>t</title></head><body>' +
    '<div id="a" class="box"><span id="s1">Advertisement</span><p id="p1">one <b id="b1">two</b></p></div>' +
    '<div id="b" class="box" data-test="homepage-section-1"><section id="sec" data-container="1">' +
      '<img id="i1" alt="Promoted" src="/x.png"><strong id="st">Get a VPN now</strong></section></div>' +
    '<ul id="list"><li id="l1">1</li><li id="l2">2</li><li id="l3">3</li></ul>' +
    '<!-- a comment -->' +
    '</body></html>';

var
  Document: TDocument;

procedure CheckEquals(const Expected, Actual, Name: string);
begin
  Check(Expected = Actual, Name + ' (expected "' + Expected + '", got "' + Actual + '")');
end;

function Ids(const Nodes: TXPathNodes): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Nodes) do
  begin
    if Result <> '' then
      Result := Result + ' ';
    if Nodes[Index].Attribute >= 0 then
      Result := Result + '@' + XPathNodeString(Nodes[Index])
    else if Nodes[Index].Node is TElement then
      Result := Result + TElement(Nodes[Index].Node).Id
    else
      Result := Result + '#' + IntToStr(Nodes[Index].Node.NodeType);
  end;
end;

function ById(const Id: string): TNode;
var
  Value: TXPathValue;
begin
  Value := EvaluateXPath('//*[@id="' + Id + '"]', Document);
  Result := Value.Nodes[0].Node;
end;

{ The value from Context as text: a node-set's ids, else its string. }
function Eval(const Expression: string; Context: TNode = nil): string;
var
  Value: TXPathValue;
begin
  if Context = nil then
    Context := Document;
  try
    Value := EvaluateXPath(Expression, Context);
  except
    on E: EXPathError do
      Exit('(error)');
  end;
  if Value.Kind = XPathNodeSet then
    Result := Ids(Value.Nodes)
  else
    Result := XPathToString(Value);
end;

function Picked(const Raw: string): string;
var
  Selector: TProceduralSelector;
  Environment: TProceduralEnvironment;
  Nodes: TNodeArray;
  Index: Integer;
begin
  Selector := CompileProceduralSelector(Raw);
  if Selector = nil then
    Exit('(invalid)');
  Environment := TProceduralEnvironment.Create;
  try
    Nodes := ExecProceduralSelector(Selector, Document, Environment);
  finally
    Environment.Free;
    Selector.Free;
  end;
  Result := '';
  for Index := 0 to High(Nodes) do
  begin
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + TElement(Nodes[Index]).Id;
  end;
end;

procedure TestPaths;
begin
  CheckEquals('a b', Eval('//div'), 'xpath: //div');
  CheckEquals('a b', Eval('/html/body/div'), 'xpath: an absolute path');
  CheckEquals('a b', Eval('//DIV'), 'xpath: HTML names in any case');
  CheckEquals('s1', Eval('//span[text()="Advertisement"]'), 'xpath: text() compared');
  CheckEquals('a', Eval('//span[(text()=''Advertisement'')]/..'), 'xpath: .. after a predicate');
  CheckEquals('body', Eval('name(//span/../..)'), 'xpath: ../.. and name()');
  CheckEquals('l2', Eval('//li[2]'), 'xpath: a position');
  CheckEquals('l3', Eval('//li[last()]'), 'xpath: last()');
  CheckEquals('l1 l2', Eval('//li[position() < 3]'), 'xpath: position() compared');
  CheckEquals('l2', Eval('id("l3")/preceding-sibling::li[1] | //li[2]'), 'xpath: id() is empty, union');
  CheckEquals('l2', Eval('//li[3]/preceding-sibling::li[1]'), 'xpath: a reverse axis counts back');
  CheckEquals('list', Eval('//li[1]/ancestor::*[1]'), 'xpath: ancestor::*[1] is the parent');
  CheckEquals('l2 l3', Eval('//li[1]/following-sibling::li'), 'xpath: following-sibling');
  CheckEquals('b sec i1 st list l1 l2 l3', Eval('//p/following::*'), 'xpath: following');
  CheckEquals('s1', Eval('//b/preceding::span'), 'xpath: preceding (not the ancestors)');
  CheckEquals('', Eval('//b/preceding::p'), 'xpath: preceding leaves the ancestors out');
  CheckEquals('a b list', Eval('/html/body/*[@id]'), 'xpath: an attribute as a test');
  CheckEquals('@/x.png', Eval('//img/@src'), 'xpath: an attribute node');
  CheckEquals('#8', Eval('/html/body/comment()'), 'xpath: comment()');
  CheckEquals('a', Eval('//*[contains(text(),"Advert")]/..'), 'xpath: contains()');
  CheckEquals('b', Eval('//strong[contains(text(),"VPN")]/../..'), 'xpath: uBO''s VPN filter');
  CheckEquals('b', Eval('//div[starts-with(@data-test,"homepage-section-")]'), 'xpath: starts-with()');
  CheckEquals('p1', Eval('//p[b]'), 'xpath: a path as a predicate');
  CheckEquals('a', Eval('//div[.//b = "two"]'), 'xpath: a node-set compared to a string');
  CheckEquals('a b', Eval('//div[@class="box"][1] | //div[@id="b"]'), 'xpath: predicates in a row');
  CheckEquals('b', Eval('(//div)[2]'), 'xpath: a filter expression with a predicate');
  CheckEquals('st', Eval('(//section)[1]/strong'), 'xpath: a path after a filter');
  CheckEquals('a', Eval('.', ById('a')), 'xpath: . is the context node');
  CheckEquals('p1', Eval('child::p', ById('a')), 'xpath: an axis by name');
  CheckEquals('b1', Eval('descendant::b', ById('a')), 'xpath: descendant from the context');
  CheckEquals('a', Eval('self::*[.//span]', ById('a')), 'xpath: self::* with a predicate');
end;

procedure TestValues;
begin
  CheckEquals('3', Eval('count(//li)'), 'xpath: count()');
  CheckEquals('6', Eval('sum(//li)'), 'xpath: sum()');
  CheckEquals('one two', Eval('string(//p)'), 'xpath: string value of an element');
  CheckEquals('one two', Eval('normalize-space("  one   two ")'), 'xpath: normalize-space()');
  CheckEquals('Get', Eval('substring(//strong, 1, 3)'), 'xpath: substring()');
  CheckEquals('234', Eval('substring("12345", 1.5, 2.6)'), 'xpath: substring() rounds');
  CheckEquals('a VPN now', Eval('substring-after(//strong, "Get ")'), 'xpath: substring-after()');
  CheckEquals('Get a', Eval('substring-before(//strong, " VPN")'), 'xpath: substring-before()');
  CheckEquals('13', Eval('string-length(//strong)'), 'xpath: string-length()');
  CheckEquals('BAr', Eval('translate("bar", "abc", "AB")'), 'xpath: translate()');
  CheckEquals('ab1', Eval('concat("a", "b", 1)'), 'xpath: concat()');
  CheckEquals('true', Eval('contains("0123456789", substring(normalize-space(//li[3]), 1, 1))'),
    'xpath: the digits test of uBO''s list');
  CheckEquals('3.5', Eval('7 div 2'), 'xpath: div');
  CheckEquals('1', Eval('7 mod 2'), 'xpath: mod');
  CheckEquals('-1', Eval('-7 mod 2'), 'xpath: mod keeps the sign');
  CheckEquals('Infinity', Eval('1 div 0'), 'xpath: division by zero');
  CheckEquals('NaN', Eval('number("x")'), 'xpath: number() of text');
  CheckEquals('3', Eval('round(2.5)'), 'xpath: round()');
  CheckEquals('-2', Eval('floor(-1.5)'), 'xpath: floor()');
  CheckEquals('2', Eval('ceiling(1.2)'), 'xpath: ceiling()');
  CheckEquals('true', Eval('1 < 2 and not(2 < 1) or false()'), 'xpath: and, or, not()');
  CheckEquals('true', Eval('//li = 2'), 'xpath: a node-set equals a number');
  CheckEquals('true', Eval('//li != 2'), 'xpath: and differs from it too');
  CheckEquals('false', Eval('//nothing = //nothing'), 'xpath: empty node-sets');
  CheckEquals('true', Eval('boolean(//li) = true()'), 'xpath: boolean()');
  CheckEquals('img', Eval('local-name(//@src/..)'), 'xpath: an attribute''s parent');
  CheckEquals('6', Eval('2 * 3'), 'xpath: * as multiplication');
  CheckEquals('div', Eval('name(//div[1])'), 'xpath: a name that is an operator elsewhere');
  CheckEquals('(error)', Eval('//div['), 'xpath: an unclosed predicate');
  CheckEquals('(error)', Eval('foo()'), 'xpath: an unknown function');
  CheckEquals('(error)', Eval('$x'), 'xpath: variables cannot be bound');
  CheckEquals('(error)', Eval('count()'), 'xpath: the wrong number of arguments');
end;

procedure TestFilters;
const
  { uBO's longest ":xpath()" list filter, as it is. }
  Promoted = 'div:xpath(self::*[.//img[@alt="Promoted"]/@src != //div[starts-with(@data-test,' +
    '"homepage-section-")]/section[@data-container][substring(normalize-space(.),1,1) != ""]' +
    '[contains("0123456789", substring(normalize-space(.),1,1))]//img[@alt="Promoted"]/@src])';
begin
  CheckEquals('a', Picked(':xpath(//span[(text()=''Advertisement'')]/..)'), 'xpath: a procedural filter');
  CheckEquals('b', Picked(':xpath(//strong[contains(text(),"VPN")]/../..)'), 'xpath: uBO''s VPN filter as a filter');
  CheckEquals('a', Picked('#s1:xpath(..)'), 'xpath: from the nodes so far');
  CheckEquals('a', Picked('#b1:xpath(../..)'), 'xpath: ../..');
  CheckEquals('a', Picked(':xpath(''//*[(text()="Advertisement")]''):upward(1)'), 'xpath: quoted, then upward');
  { The section's text starts with a letter: no promoted section, so the
    node-set compared is empty and "!=" holds for none. }
  CheckEquals('', Picked(Promoted), 'xpath: uBO''s longest list filter');
  CheckEquals('b', Picked('div:xpath(self::*[.//img[@alt="Promoted"]/@src = //div[starts-with(@data-test,' +
    '"homepage-section-")]/section[@data-container][not(contains("0123456789", ' +
    'substring(normalize-space(.),1,1)))]//img[@alt="Promoted"]/@src])'), 'xpath: the same turned round');
end;

procedure RunXPathTests;
begin
  Document := ParseHtmlText(Page);
  try
    TestPaths;
    TestValues;
    TestFilters;
  finally
    FreeAndNil(Document);
  end;
end;

end.
