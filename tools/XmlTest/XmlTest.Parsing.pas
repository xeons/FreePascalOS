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
  The parsing interfaces: the pull reader (node by node, attributes,
  namespaces, Skip, ReadSubtree, ReadInnerXml and ReadOuterXml), SAX,
  push parsing in chunks of every size giving the same events, and
  documents that are not well-formed refused with the right line and
  column.
}
unit XmlTest.Parsing;

{$mode objfpc}
{$H+}

interface

procedure RunParsingTests;
{ The document's events as text, fed in chunks of ChunkSize bytes
  (0: all at once); 'ERROR: message' when it is refused. }
function DescribeEvents(const Document: RawByteString; ChunkSize: Integer): string;

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Xml.Errors,
  Xml.Options,
  Xml.Events,
  Xml.Parser,
  Xml.Reader,
  Xml.Sax;

function DescribeEvents(const Document: RawByteString; ChunkSize: Integer): string;
var
  Parser: TXmlParser;
  Event: TXmlEvent;
  Offset: Integer;
  Output: TStringList;

  procedure Drain;
  var
    Line: string;
    Index: Integer;
  begin
    while Parser.NextEvent(Event) = srEvent do
    begin
      Line := IntToStr(Ord(Event.Kind)) + ' ' + IntToStr(Event.Depth) + ' ' + Event.Name + ' {' + Event.NamespaceUri +
        '} "' + Event.Value + '"';
      for Index := 0 to Event.AttributeCount - 1 do
        Line := Line + ' ' + Event.Attributes[Index].QualifiedName + '=' + Event.Attributes[Index].Value;
      if Event.IsEmptyElement then
        Line := Line + ' /';
      Output.Add(Line);
    end;
  end;

begin
  Output := TStringList.Create;
  Parser := TXmlParser.Create(DefaultXmlParserOptions);
  try
    try
      if ChunkSize <= 0 then
        Parser.FeedBytes(Document)
      else
      begin
        Offset := 1;
        while Offset <= Length(Document) do
        begin
          Parser.FeedBytes(Copy(Document, Offset, ChunkSize));
          Drain;
          Inc(Offset, ChunkSize);
        end;
      end;
      Parser.FinishInput;
      Drain;
      Result := Output.Text;
    except
      on Error: EXmlError do
        Result := 'ERROR: ' + Error.Message;
    end;
  finally
    Parser.Free;
    Output.Free;
  end;
end;

function ErrorOf(const Document: RawByteString): string;
begin
  Result := DescribeEvents(Document, 0);
  if Copy(Result, 1, 7) = 'ERROR: ' then
    Result := Copy(Result, 8, MaxInt)
  else
    Result := '(accepted)';
end;

procedure CheckRefused(const Document: RawByteString; const Expected, Name: string);
var
  Error: string;
begin
  Error := ErrorOf(Document);
  Check(Pos(Expected, Error) > 0, Name + ' (' + Error + ')');
end;

procedure TestReader;
const
  Document = '<?xml version="1.0" encoding="UTF-8"?>' + #10 +
    '<!DOCTYPE root [<!ATTLIST item kind CDATA "plain">]>' + #10 +
    '<root xmlns="urn:default" xmlns:x="urn:x" xml:lang="en">' + #10 +
    '  <item id="1" x:flag="yes">first &amp; <![CDATA[<raw>]]></item>' + #10 +
    '  <!-- note -->' + #10 +
    '  <x:empty/>' + #10 +
    '  <?app do this?>' + #10 +
    '</root>';
var
  Reader, Subtree: TXmlReader;
  Kinds: string;
begin
  Reader := TXmlReader.CreateFromString(Document);
  try
    Check(Reader.Read and (Reader.NodeType = xnkXmlDeclaration), 'reader: the XML declaration first');
    Check(Pos('encoding="UTF-8"', Reader.Value) > 0, 'reader: the declaration''s value');
    Check(Reader.Read and (Reader.NodeType = xnkDocumentType) and (Reader.Name = 'root'), 'reader: the document type');
    Check(Reader.Read and (Reader.NodeType = xnkElement) and (Reader.Name = 'root') and (Reader.Depth = 0),
      'reader: the root element');
    Check(Reader.NamespaceUri = 'urn:default', 'reader: the root''s default namespace');
    Check(Reader.AttributeCount = 3, 'reader: the root''s attributes (namespace declarations count)');
    Check(Reader.LookupNamespace('x') = 'urn:x', 'reader: a prefix looked up');
    Check(Reader.XmlLang = 'en', 'reader: xml:lang');
    Check(Reader.LineNumber = 3, 'reader: the root''s line');
    Check(Reader.Read and (Reader.NodeType = xnkText) and (Reader.Depth = 1), 'reader: white space as text');
    Check(Reader.Read and (Reader.LocalName = 'item') and (Reader.Prefix = ''), 'reader: item');
    Check(Reader.GetAttribute('id') = '1', 'reader: GetAttribute by name');
    Check(Reader.GetAttributeNS('flag', 'urn:x') = 'yes', 'reader: GetAttributeNS');
    Check(Reader.GetAttribute('kind') = 'plain', 'reader: a default from the DTD');
    Check(Reader.MoveToAttribute('kind') and Reader.IsDefault and (Reader.Depth = 2) and
      (Reader.NodeType = xnkAttribute), 'reader: on a defaulted attribute');
    Check(Reader.MoveToFirstAttribute and (Reader.Name = 'id') and (Reader.Value = '1'), 'reader: the first attribute');
    Check(Reader.MoveToNextAttribute and (Reader.Name = 'x:flag') and (Reader.NamespaceUri = 'urn:x'),
      'reader: the next attribute');
    Check(Reader.MoveToNextAttribute and Reader.MoveToElement and (Reader.Name = 'item'), 'reader: back to the element');
    Check(Reader.Read and (Reader.NodeType = xnkText) and (Reader.Value = 'first & '), 'reader: text with a reference');
    Check(Reader.Read and (Reader.NodeType = xnkCData) and (Reader.Value = '<raw>'), 'reader: CDATA');
    Check(Reader.Read and (Reader.NodeType = xnkEndElement) and (Reader.Name = 'item') and (Reader.Depth = 1),
      'reader: the end of item');
    Reader.Read;
    Check(Reader.Read and (Reader.NodeType = xnkComment) and (Reader.Value = ' note '), 'reader: a comment');
    Reader.Read;
    Check(Reader.Read and Reader.IsEmptyElement and (Reader.Name = 'x:empty') and (Reader.NamespaceUri = 'urn:x'),
      'reader: an empty element');
    Reader.Read;
    Check(Reader.Read and (Reader.NodeType = xnkProcessingInstruction) and (Reader.Name = 'app') and
      (Reader.Value = 'do this'), 'reader: a processing instruction');
    Reader.Read;
    Check(Reader.Read and (Reader.NodeType = xnkEndElement) and (Reader.Name = 'root'), 'reader: the end of root');
    Check(not Reader.Read and (Reader.ReadState = rsEndOfFile), 'reader: the end of the document');
  finally
    Reader.Free;
  end;
  { Skip, ReadSubtree, inner and outer markup, ReadString. }
  Reader := TXmlReader.CreateFromString('<a><b x="1"><c>one</c><c>two</c></b><d>t<e/>u</d><f>3</f></a>');
  try
    Reader.Read;
    Reader.Read;
    Check(Reader.Skip and (Reader.Name = 'd'), 'reader: Skip passes a subtree');
    Check(Reader.ReadInnerXml = 't<e/>u', 'reader: ReadInnerXml');
    Check((Reader.NodeType = xnkEndElement) and (Reader.Name = 'd'), 'reader: left on the end after ReadInnerXml');
    Reader.Read;
    Check(Reader.ReadOuterXml = '<f>3</f>', 'reader: ReadOuterXml');
  finally
    Reader.Free;
  end;
  Reader := TXmlReader.CreateFromString('<a><b x="1"><c>one</c><c>two</c></b><z/></a>');
  try
    Reader.Read;
    Reader.Read;
    Kinds := '';
    Subtree := Reader.ReadSubtree;
    try
      while Subtree.Read do
        Kinds := Kinds + Subtree.Name + IntToStr(Subtree.Depth) + ' ';
    finally
      Subtree.Free;
    end;
    Check(Kinds = 'b0 c1 #text2 c1 c1 #text2 c1 b0 ', 'reader: ReadSubtree (' + Kinds + ')');
    Check(Reader.Read and (Reader.Name = 'z'), 'reader: after the subtree');
  finally
    Reader.Free;
  end;
  Reader := TXmlReader.CreateFromString('<a>one <b>two</b> three</a>');
  try
    Reader.Read;
    Check(Reader.ReadString = 'one two three', 'reader: ReadString');
  finally
    Reader.Free;
  end;
end;

procedure TestPushReader;
var
  Reader: TXmlReader;
  Names: string;
  Index: Integer;
const
  Document = '<list><item>1</item><item>2</item></list>';
begin
  Reader := TXmlReader.CreatePush(DefaultXmlParserOptions);
  try
    Names := '';
    for Index := 1 to Length(Document) do
    begin
      Reader.FeedBytes(Document[Index]);
      while Reader.Read do
        Names := Names + Reader.Name + ',';
    end;
    Reader.FinishInput;
    while Reader.Read do
      Names := Names + Reader.Name + ',';
    Check(Names = 'list,item,#text,item,item,#text,item,list,', 'push reader: fed a byte at a time (' + Names + ')');
  finally
    Reader.Free;
  end;
end;

procedure TestChunks;
const
  Documents: array[0..3] of string = (
    '<?xml version="1.0"?><!DOCTYPE d [<!ENTITY e "<i>x</i>">]><d a="1 &amp; 2">t&e;<![CDATA[c]]]]><!--x--><?p q?></d>',
    '<r xmlns:p="urn:p"><p:s p:a="v">text]]&gt;</p:s>' + #13#10 + '<t/></r>',
    #$EF#$BB#$BF'<doc>caf'#$C3#$A9' '#$E2#$82#$AC' '#$F0#$9F#$98#$80'</doc>',
    '<a><!-- a comment that is long enough to be split many times over --><b/></a>');
var
  Index, Size: Integer;
  Whole, Chunked: string;
  Same: Boolean;
begin
  for Index := 0 to High(Documents) do
  begin
    Whole := DescribeEvents(Documents[Index], 0);
    Same := Copy(Whole, 1, 6) <> 'ERROR:';
    for Size := 1 to 7 do
    begin
      Chunked := DescribeEvents(Documents[Index], Size);
      if Chunked <> Whole then
      begin
        Same := False;
        WriteLn('     chunks of ', Size, ': ', Chunked);
        WriteLn('     whole: ', Whole);
      end;
    end;
    Check(Same, 'push parsing: document ' + IntToStr(Index + 1) + ' gives the same events in chunks of 1 to 7 bytes');
  end;
  Check(Pos('"tx', DescribeEvents(Documents[0], 0)) = 0, 'push parsing: entity text merges');
  Check(Pos('"c]]"', DescribeEvents(Documents[0], 3)) > 0, 'push parsing: CDATA with "]]" in it');
end;

procedure TestErrors;
begin
  CheckRefused('<a><b></a>', 'line 1, column 7: the end tag "</a>" does not match', 'not well-formed: mismatched tags');
  CheckRefused('<a>' + #10 + '  <b x="1" x="2"/></a>', 'line 2, column 3', 'not well-formed: a repeated attribute''s line');
  CheckRefused('<a x="<"/>', '"<" is not allowed in an attribute value', 'not well-formed: "<" in a value');
  CheckRefused('<a>&nope;</a>', 'the entity "nope" is not declared', 'not well-formed: an undeclared entity');
  CheckRefused('<a/><b/>', 'one root element', 'not well-formed: two roots');
  CheckRefused('', 'no root element', 'not well-formed: empty');
  CheckRefused('<a>', 'ends before the end tag of "a"', 'not well-formed: unclosed');
  CheckRefused(' <?xml version="1.0"?><a/>', 'only at the very start', 'not well-formed: a late XML declaration');
  CheckRefused('<a><!-- x -- y --></a>', '"--" is not allowed inside a comment', 'not well-formed: "--" in a comment');
  CheckRefused('<a>]]></a>', '"]]>" is not allowed in text', 'not well-formed: "]]>" in text');
  CheckRefused('<!DOCTYPE a [<!ENTITY e "<b">]><a>&e;></a>', 'does not end inside the entity',
    'entities: a tag across an entity''s end');
  CheckRefused('<a>&#1;</a>', 'not a reference to an XML character', 'not well-formed: &#1;');
  CheckRefused('<a>&#x110000;</a>', 'not a reference to an XML character', 'not well-formed: a reference past U+10FFFF');
  CheckRefused('<a b="1"c="2"/>', 'white space is needed before an attribute', 'not well-formed: attributes run together');
  CheckRefused('<?xml version="2.0"?><a/>', 'is not 1.x', 'not well-formed: version 2.0');
  CheckRefused('<?xml encoding="UTF-8" version="1.0"?><a/>', 'version must come first',
    'not well-formed: the declaration''s order');
  CheckRefused('<p:a/>', 'the prefix "p" of "p:a" is not bound', 'namespaces: an unbound prefix');
  CheckRefused('<a xmlns:p=""/>', 'cannot be bound to the empty namespace name', 'namespaces: xmlns:p=""');
  CheckRefused('<a xmlns:xml="urn:other"/>', 'the prefix "xml" is bound', 'namespaces: rebinding xml');
  CheckRefused('<a xmlns:p="urn:p" xmlns:q="urn:p" p:x="1" q:x="2"/>', 'is given twice (by namespace',
    'namespaces: the same expanded attribute twice');
  CheckRefused('<a:b:c/>', 'is not a qualified name', 'namespaces: two colons');
  CheckRefused('<!DOCTYPE a [<!ENTITY e "&e;">]><a>&e;</a>', 'refers to itself', 'entities: recursion');
  CheckRefused('<!DOCTYPE a [<!ENTITY e "<b>">]><a>&e;</b></a>', 'do not begin and end in it',
    'entities: markup across an entity''s end');
  CheckRefused('<!DOCTYPE a [<!ENTITY e SYSTEM "x" NDATA n><!NOTATION n SYSTEM "n">]><a>&e;</a>',
    'unparsed entity', 'entities: an unparsed entity in content');
  CheckRefused('<!DOCTYPE a [<!ENTITY % p "<!ELEMENT a ANY>"> <!ELEMENT b %p;>]><a/>', 'inside a markup declaration',
    'DTD: a parameter entity inside a declaration of the internal subset');
  Check(ErrorOf('<a xmlns:p="urn:p"><p:b/></a>') = '(accepted)', 'namespaces: a bound prefix');
  Check(ErrorOf('<!DOCTYPE a [<!ENTITY % p "<!ELEMENT a ANY>"> %p;]><a/>') = '(accepted)',
    'DTD: a parameter entity between declarations');
end;

type
  TRecordingHandler = class(TXmlSaxHandler)
  public
    Log: string;
    procedure StartDocument; override;
    procedure EndDocument; override;
    procedure StartPrefixMapping(const Prefix, Uri: string); override;
    procedure EndPrefixMapping(const Prefix: string); override;
    procedure StartElement(const Element: TXmlEvent); override;
    procedure EndElement(const QualifiedName, LocalName, NamespaceUri: string); override;
    procedure Characters(const Text: string); override;
    procedure Comment(const Text: string); override;
    procedure ProcessingInstruction(const Target, Data: string); override;
  end;

procedure TRecordingHandler.StartDocument; begin Log := Log + '[doc'; end;
procedure TRecordingHandler.EndDocument; begin Log := Log + ']'; end;
procedure TRecordingHandler.StartPrefixMapping(const Prefix, Uri: string); begin Log := Log + '(+' + Prefix + '=' + Uri + ')'; end;
procedure TRecordingHandler.EndPrefixMapping(const Prefix: string); begin Log := Log + '(-' + Prefix + ')'; end;
procedure TRecordingHandler.StartElement(const Element: TXmlEvent);
begin
  Log := Log + '<' + Element.LocalName + '{' + Element.NamespaceUri + '}' + IntToStr(Element.AttributeCount) + '>';
end;
procedure TRecordingHandler.EndElement(const QualifiedName, LocalName, NamespaceUri: string); begin Log := Log + '</' + QualifiedName + '>'; end;
procedure TRecordingHandler.Characters(const Text: string); begin Log := Log + Text; end;
procedure TRecordingHandler.Comment(const Text: string); begin Log := Log + '#' + Text; end;
procedure TRecordingHandler.ProcessingInstruction(const Target, Data: string); begin Log := Log + '?' + Target + ':' + Data; end;

procedure TestSax;
var
  Handler: TRecordingHandler;
begin
  Handler := TRecordingHandler.Create;
  try
    ParseXmlWithSax('<p:a xmlns:p="urn:p">x<b/><!--c--><?t d?></p:a>', Handler);
    Check(Handler.Log = '[doc(+p=urn:p)<a{urn:p}1>x<b{}0></b>#c?t:d</p:a>(-p)]', 'SAX: the calls (' + Handler.Log + ')');
  finally
    Handler.Free;
  end;
end;

procedure RunParsingTests;
begin
  TestReader;
  TestPushReader;
  TestChunks;
  TestErrors;
  TestSax;
end;

end.
