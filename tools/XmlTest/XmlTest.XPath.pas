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
  XPath 1.0: every axis, node tests, predicates by position and value,
  the operators with XPath's comparison rules, the core function
  library, numbers written and read, namespace prefixes bound by the
  caller, variables, extra functions, and expressions refused.
}
unit XmlTest.XPath;

{$mode objfpc}
{$H+}

interface

procedure RunXPathTests;

implementation

uses
  SysUtils,
  Math,
  TestChecks,
  Xml.Errors,
  Xml.Dom,
  Xml.DomBuilder,
  Xml.XPath.Values,
  Xml.XPath.Context,
  Xml.XPath;

const
  Library_ =
    '<?xml version="1.0"?>' +
    '<!DOCTYPE library [<!ATTLIST book code ID #IMPLIED>]>' +
    '<library xmlns:x="urn:extra" xml:lang="en-GB">' +
      '<book code="b1" year="1951" price="7.5"><title>Foundation</title><author>Asimov</author></book>' +
      '<book code="b2" year="1965" price="9"><title>Dune</title><author>Herbert</author>' +
        '<x:note>classic</x:note></book>' +
      '<!-- shelf two -->' +
      '<book code="b3" year="1969" price="12.25"><title xml:lang="fr">Ubik</title><author>Dick</author></book>' +
      '<?catalog updated?>' +
      '<magazine year="2001">  Spaced   out  </magazine>' +
    '</library>';

var
  Document: TXmlDocument;
  Evaluator: TXPathEvaluator;

{ The value as text: a node-set as its nodes' names (or values for
  text), space separated. }
function Describe(const Value: TXPathValue): string;
var
  Index: Integer;
  Node: TXmlNode;
begin
  if Value.Kind <> xvNodeSet then
    Exit(XPathToString(Value));
  Result := '';
  for Index := 0 to High(Value.Nodes) do
  begin
    Node := Value.Nodes[Index];
    if Index > 0 then
      Result := Result + ' ';
    case Node.NodeType of
      xntText, xntComment: Result := Result + '"' + Node.NodeValue + '"';
      xntAttribute: Result := Result + '@' + Node.NodeName + '=' + Node.NodeValue;
      xntNamespace: Result := Result + 'ns:' + Node.LocalName;
      xntDocument: Result := Result + '/';
    else
      Result := Result + Node.NodeName;
    end;
  end;
end;

procedure Expect(const Expression, Expected: string; Context: TXmlNode = nil);
var
  Actual: string;
begin
  if Context = nil then
    Context := Document;
  try
    Actual := Describe(Evaluator.Evaluate(Expression, Context));
  except
    on Error: EXmlError do
      Actual := 'ERROR: ' + Error.Message;
  end;
  Check(Actual = Expected, 'XPath: ' + Expression);
  if Actual <> Expected then
  begin
    WriteLn('     expected ', Expected);
    WriteLn('     got      ', Actual);
  end;
end;

procedure ExpectError(const Expression, Part: string);
var
  Message: string;
begin
  Message := '(no error)';
  try
    Evaluator.Evaluate(Expression, Document);
  except
    on Error: EXmlError do
      if Error.Kind = xeXPath then
        Message := Error.Message;
  end;
  Check(Pos(Part, Message) > 0, 'XPath refused: ' + Expression + ' (' + Message + ')');
end;

function Shout(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Result := StringXPathValue(UpperCase(XPathToString(Arguments[0])) + '!');
end;

procedure TestPaths;
var
  Second: TXmlNode;
begin
  Expect('/library/book/title', 'title title title');
  Expect('//title/text()', '"Foundation" "Dune" "Ubik"');
  Expect('/library/*', 'book book book magazine');
  Expect('/library/node()', 'book book "' + ' shelf two ' + '" book catalog magazine');
  Expect('//comment()', '" shelf two "');
  Expect('//processing-instruction()', 'catalog');
  Expect('//processing-instruction("catalog")', 'catalog');
  Expect('//processing-instruction("other")', '');
  Expect('//book[2]/title/text()', '"Dune"');
  Expect('//book[last()]/@code', '@code=b3');
  Expect('//book[position() < 3]/@code', '@code=b1 @code=b2');
  Expect('//book[@year > 1960][1]/@code', '@code=b2');
  Expect('//book[author = "Dick"]/@code', '@code=b3');
  Expect('//book[title/@xml:lang]/@code', '@code=b3');
  Expect('//book[title/@lang]/@code', '');
  Expect('/library/book[1]/@*', '@code=b1 @year=1951 @price=7.5');
  Expect('(//book)[2]/author/text()', '"Herbert"');
  Expect('//book/title[1]', 'title title title');
  Expect('(//book/title)[1]', 'title');
  Expect('//x:note', 'ERROR: the prefix "x" is not bound to a namespace');
  Expect('//*[local-name() = "note"]', 'x:note');
  Expect('/', '/');
  Expect('/library/..', '/');
  Expect('//title | //author', 'title author title author title author');
  Expect('//author[. = "Asimov"]/../title', 'title');
  Expect('id("b2 b3")/title/text()', '"Dune" "Ubik"');
  Expect('id(//book[1]/@code)/@year', '@year=1951');
  Second := Document.DocumentElement.FirstChildElement.NextSiblingElement;
  Expect('ancestor::*', 'library', Second);
  Expect('ancestor-or-self::*', 'library book', Second);
  Expect('ancestor::node()[1]', 'library', Second);
  Expect('following-sibling::*', 'book magazine', Second);
  Expect('following-sibling::node()[1]', '" shelf two "', Second);
  Expect('preceding-sibling::*', 'book', Second);
  Expect('preceding-sibling::node()[1]', 'book', Second);
  Expect('following::title', 'title', Second);
  Expect('preceding::title', 'title', Second);
  Expect('preceding::*[1]', 'author', Second);
  Expect('following::*[1]', 'book', Second);
  Expect('descendant::*', 'title author x:note', Second);
  Expect('descendant-or-self::*[1]', 'book', Second);
  Expect('child::title/following-sibling::*', 'author x:note', Second);
  Expect('self::book/@code', '@code=b2', Second);
  Expect('parent::library', 'library', Second);
  Expect('attribute::year', '@year=1965', Second);
  Expect('@year/parent::*/@code', '@code=b2', Second);
  Expect('@year/following::*[1]', 'title', Second);
  Expect('@year/ancestor::*', 'library book', Second);
  Expect('namespace::*', 'ns:xml ns:x', Second);
  Expect('namespace::x', 'ns:x', Second);
  Expect('count(//namespace::*)', '24');
  Expect('.', 'book', Second);
  Expect('..', 'library', Second);
end;

procedure TestOperators;
begin
  Expect('1 + 2 * 3', '7');
  Expect('(1 + 2) * 3', '9');
  Expect('10 div 4', '2.5');
  Expect('10 mod 3', '1');
  Expect('-10 mod 3', '-1');
  Expect('10 mod -3', '1');
  Expect('5.5 mod 2', '1.5');
  Expect('1 div 0', 'Infinity');
  Expect('-1 div 0', '-Infinity');
  Expect('0 div 0', 'NaN');
  Expect('- - 3', '3');
  Expect('3 - -2', '5');
  Expect('1 = 1', 'true');
  Expect('1 != 1', 'false');
  Expect('"a" = "a"', 'true');
  Expect('1 = "1"', 'true');
  Expect('true() = "x"', 'true');
  Expect('0 = false()', 'true');
  Expect('2 < 10', 'true');
  Expect('"2" < "10"', 'true');
  Expect('0 div 0 = 0 div 0', 'false');
  Expect('0 div 0 != 0 div 0', 'true');
  Expect('//book/@year = 1965', 'true');
  Expect('//book/@year = 1966', 'false');
  Expect('//book/@year != 1965', 'true');
  Expect('//book/@year > 1968', 'true');
  Expect('//book/@year > 1970', 'false');
  Expect('1968 < //book/@year', 'true');
  Expect('//title = //author', 'false');
  Expect('//title = "Dune"', 'true');
  Expect('//nothing = //nothing', 'false');
  Expect('//nothing != "x"', 'false');
  Expect('//book = true()', 'true');
  Expect('//nothing = false()', 'true');
  Expect('1 and 0', 'false');
  Expect('1 or 0', 'true');
  Expect('"" or "x"', 'true');
  Expect('//book and //nothing', 'false');
  Expect('1 < 2 < 3', 'true');
  Expect('3 > 2 > 1', 'false');
end;

procedure TestFunctions;
begin
  Expect('count(//book)', '3');
  Expect('count(//@*)', '12');
  Expect('last()', '1');
  Expect('position()', '1');
  Expect('local-name(//*[local-name() = "note"])', 'note');
  Expect('namespace-uri(//*[local-name() = "note"])', 'urn:extra');
  Expect('name(//*[local-name() = "note"])', 'x:note');
  Expect('name(//@year)', 'year');
  Expect('local-name(//processing-instruction())', 'catalog');
  Expect('name(//nothing)', '');
  Expect('string(//book[1]/title)', 'Foundation');
  Expect('string(//book[1])', 'FoundationAsimov');
  Expect('string(1 div 3)', '0.3333333333333333');
  Expect('string(123456789012)', '123456789012');
  Expect('string(0.000001)', '0.000001');
  Expect('string(-0)', '0');
  Expect('string(true())', 'true');
  Expect('concat("a", 1, true())', 'a1true');
  Expect('starts-with("Foundation", "Found")', 'true');
  Expect('contains("Foundation", "dat")', 'true');
  Expect('contains("Foundation", "")', 'true');
  Expect('substring-before("1999/04/01", "/")', '1999');
  Expect('substring-after("1999/04/01", "/")', '04/01');
  Expect('substring-after("abc", "")', 'abc');
  Expect('substring("12345", 2, 3)', '234');
  Expect('substring("12345", 2)', '2345');
  Expect('substring("12345", 1.5, 2.6)', '234');
  Expect('substring("12345", 0, 3)', '12');
  Expect('substring("12345", 0 div 0, 3)', '');
  Expect('substring("12345", 1, 0 div 0)', '');
  Expect('substring("12345", -42, 1 div 0)', '12345');
  Expect('substring("12345", -1 div 0, 1 div 0)', '');
  Expect('substring("caf' + #$C3#$A9 + 's", 4, 1)', #$C3#$A9);
  Expect('string-length("caf' + #$C3#$A9 + '")', '4');
  Expect('string-length(//magazine)', '16');
  Expect('normalize-space(//magazine)', 'Spaced out');
  Expect('translate("bar", "abc", "ABC")', 'BAr');
  Expect('translate("--aaa--", "abc-", "ABC")', 'AAA');
  Expect('boolean(//book)', 'true');
  Expect('boolean("")', 'false');
  Expect('boolean(0 div 0)', 'false');
  Expect('not(1)', 'false');
  Expect('true()', 'true');
  Expect('false()', 'false');
  Expect('number("  12.5  ")', '12.5');
  Expect('number("12e2")', 'NaN');
  Expect('number("-.5")', '-0.5');
  Expect('number("")', 'NaN');
  Expect('number(true())', '1');
  Expect('sum(//book/@price)', '28.75');
  Expect('sum(//book/@code)', 'NaN');
  Expect('floor(2.6)', '2');
  Expect('floor(-2.5)', '-3');
  Expect('ceiling(2.1)', '3');
  Expect('ceiling(-2.5)', '-2');
  Expect('round(2.5)', '3');
  Expect('round(-2.5)', '-2');
  Expect('round(-0.4)', '0');
  Expect('round(1 div 0)', 'Infinity');
  Expect('//book[lang("en")][1]/@code', '@code=b1');
  Expect('//title[lang("fr")]/text()', '"Ubik"');
  Expect('(//title[lang("en-gb")])[1]/text()', '"Foundation"');
  Expect('//title[lang("en-gb")]/text()', '"Foundation" "Dune"');
  Expect('//title[lang("de")]', '');
end;

procedure TestEnvironment;
begin
  Evaluator.RegisterNamespace('e', 'urn:extra');
  Expect('//e:note', 'x:note');
  Expect('//e:*', 'x:note');
  Expect('count(//e:note/ancestor::*)', '2');
  Evaluator.SetNumberVariable('limit', 1960);
  Evaluator.SetStringVariable('who', 'Dick');
  Expect('//book[@year > $limit]/@code', '@code=b2 @code=b3');
  Expect('//book[author = $who]/title/text()', '"Ubik"');
  Evaluator.SetNodeSetVariable('books', Evaluator.SelectNodes('//book', Document));
  Expect('count($books)', '3');
  Expect('$books[2]/@code', '@code=b2');
  Expect('$books/title[. = "Dune"]', 'title');
  Evaluator.RegisterFunction('my:shout', @Shout);
  Expect('my:shout("hi")', 'HI!');
  Check(Evaluator.EvaluateNumber('count(//book)', Document) = 3, 'XPath: EvaluateNumber');
  Check(Evaluator.EvaluateBoolean('//magazine', Document), 'XPath: EvaluateBoolean');
  Check(Evaluator.EvaluateString('//book[3]/title', Document) = 'Ubik', 'XPath: EvaluateString');
  Check(Evaluator.SelectSingleNode('//author', Document).TextContent = 'Asimov', 'XPath: SelectSingleNode');
end;

procedure TestRefused;
begin
  ExpectError('//book[', 'expected at 8');
  ExpectError('1 +', 'a location step expected');
  ExpectError('string(1e3)', 'an operator expected');
  ExpectError('//unknown:thing', 'the prefix "unknown" is not bound');
  ExpectError('nosuch()', 'no function nosuch()');
  ExpectError('$missing', 'is not set');
  ExpectError('count(1)', 'needs a node-set');
  ExpectError('concat("a")', 'does not take 1 arguments');
  ExpectError('1 | //book', 'node-sets only');
  ExpectError('"abc', 'does not end');
  ExpectError('bogus::node()', 'no axis');
  ExpectError('//book book', 'an operator expected');
  ExpectError(StringOfChar('(', 2000) + '1' + StringOfChar(')', 2000), 'nests too deeply');
  ExpectError('', 'an expression expected');
end;

procedure RunXPathTests;
begin
  Document := ParseXmlDocument(Library_);
  Evaluator := TXPathEvaluator.Create;
  try
    TestPaths;
    TestOperators;
    TestFunctions;
    TestEnvironment;
    TestRefused;
  finally
    Evaluator.Free;
    Document.Free;
  end;
end;

end.
