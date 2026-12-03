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
  The DOM (navigation, namespace lookup, editing: create, insert,
  remove, replace, clone, import; refused insertions), the streaming
  writer (escaping, indentation, namespace declarations, refused
  misuse), serialization round trips, and Canonical XML (the examples
  of the C14N recommendation, compared with what libxml2 makes of them,
  inclusive and exclusive, and subtrees).
}
unit XmlTest.Trees;

{$mode objfpc}
{$H+}

interface

procedure RunTreeTests;

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Xml.Errors,
  Xml.Characters,
  Xml.Options,
  Xml.Resolvers,
  Xml.Dom,
  Xml.DomBuilder,
  Xml.Writer,
  Xml.Serializer,
  Xml.Canonical;

function Refuses(Node: TXmlNode; Child, Reference: TXmlNode): Boolean;
begin
  try
    Node.InsertBefore(Child, Reference);
    Result := False;
  except
    on Error: EXmlError do
      Result := Error.Kind = xeUsage;
  end;
end;

procedure TestNavigation;
var
  Document: TXmlDocument;
  Root, Item: TXmlElement;
  Items: TXmlNodeArray;
begin
  Document := ParseXmlDocument('<?xml version="1.0" standalone="yes"?>' +
    '<root xmlns="urn:r" xmlns:p="urn:p"><item p:n="1">one</item><!--c--><p:item>two</p:item>' +
    '<item><?pi x?>three<![CDATA[!]]></item></root>');
  try
    Check(Document.XmlStandalone = 'yes', 'DOM: the declaration''s standalone kept');
    Root := Document.DocumentElement;
    Check((Root.LocalName = 'root') and (Root.NamespaceUri = 'urn:r'), 'DOM: the root''s names');
    Check(Root.ChildCount = 4, 'DOM: child count');
    Item := Root.FirstChildElement;
    Check((Item <> nil) and (Item.TextContent = 'one'), 'DOM: first child element');
    Check(Item.GetAttributeNS('urn:p', 'n') = '1', 'DOM: an attribute by namespace');
    Check(Item.NextSibling is TXmlComment, 'DOM: a comment sibling');
    Check(Item.NextSiblingElement.NamespaceUri = 'urn:p', 'DOM: next sibling element');
    Check(Root.FirstChildElementNS('urn:p', 'item').TextContent = 'two', 'DOM: a child element by namespace');
    Check(Root.LastChild.TextContent = 'three!', 'DOM: text content leaves PIs out, takes CDATA');
    Items := Root.GetElementsByTagNameNS('urn:r', 'item');
    Check(Length(Items) = 2, 'DOM: elements by namespace and local name');
    Check(Length(Root.GetElementsByTagName('*')) = 3, 'DOM: all descendant elements');
    Check(Item.LookupNamespaceUri('p') = 'urn:p', 'DOM: a prefix looked up');
    Check(Item.LookupNamespaceUri('') = 'urn:r', 'DOM: the default namespace looked up');
    Check(Item.LookupNamespaceUri('xml') = XmlNamespaceUri, 'DOM: the xml prefix');
  finally
    Document.Free;
  end;
end;

procedure TestEditing;
var
  Document: TXmlDocument;
  Root, First, Second, Clone: TXmlElement;
  Fragment: TXmlDocumentFragment;
  Other: TXmlDocument;
  Removed, Imported: TXmlNode;
begin
  Document := TXmlDocument.Create;
  try
    Root := Document.CreateElementNS('urn:x', 'x:root');
    Document.AppendChild(Root);
    First := Document.CreateElement('first');
    Second := Document.CreateElement('second');
    Root.AppendChild(Second);
    Root.InsertBefore(First, Second);
    Check((Root.FirstChild = First) and (First.NextSibling = Second) and (Second.PreviousSibling = First),
      'DOM: InsertBefore links siblings');
    First.SetAttribute('a', '1');
    First.SetAttributeNS('urn:y', 'y:b', '2');
    First.AppendChild(Document.CreateTextNode('text'));
    Clone := TXmlElement(First.CloneNode(True));
    Check((Clone.GetAttribute('a') = '1') and (Clone.GetAttributeNS('urn:y', 'b') = '2') and
      (Clone.TextContent = 'text') and (Clone.ParentNode = nil), 'DOM: a deep clone');
    Root.AppendChild(Clone);
    Check(Root.ChildCount = 3, 'DOM: the clone inserted');
    Removed := Root.RemoveChild(Second);
    Check((Removed = Second) and (Root.ChildCount = 2) and (Second.ParentNode = nil), 'DOM: RemoveChild');
    Removed.Free;
    Removed := Root.ReplaceChild(Document.CreateComment('was a copy'), Clone);
    Check((Removed = Clone) and (Root.LastChild is TXmlComment), 'DOM: ReplaceChild');
    Removed.Free;
    Fragment := Document.CreateDocumentFragment;
    Fragment.AppendChild(Document.CreateElement('f1'));
    Fragment.AppendChild(Document.CreateElement('f2'));
    Root.AppendChild(Fragment);
    Check((Root.ChildCount = 4) and (Fragment.ChildCount = 0), 'DOM: a fragment''s children inserted');
    Fragment.Free;
    First.RemoveAttribute('a');
    Check(not First.HasAttribute('a') and (First.AttributeCount = 1), 'DOM: RemoveAttribute');
    First.TextContent := 'replaced';
    Check((First.ChildCount = 1) and (First.TextContent = 'replaced'), 'DOM: setting text content');
    Check(Refuses(Document, Document.CreateElement('second-root'), nil), 'DOM: a second root refused');
    Check(Refuses(Document, Document.CreateTextNode('x'), nil), 'DOM: text in the document refused');
    Check(Refuses(First, Root, nil), 'DOM: a node inside itself refused');
    Other := TXmlDocument.Create;
    try
      Check(Refuses(Root, Other.CreateElement('alien'), nil), 'DOM: a node of another document refused');
      Imported := Document.ImportNode(First, True);
      Check(Imported.OwnerDocument = Document, 'DOM: ImportNode copies into the document');
      Imported.Free;
      Imported := Other.ImportNode(First, True);
      Other.AppendChild(Imported);
      Check(Other.DocumentElement.TextContent = 'replaced', 'DOM: ImportNode into another document');
    finally
      Other.Free;
    end;
    try
      Document.CreateElement('1bad');
      Check(False, 'DOM: a bad name refused');
    except
      on EXmlError do
        Check(True, 'DOM: a bad name refused');
    end;
    Check(SerializeXml(Root) = '<x:root xmlns:x="urn:x"><first xmlns:y="urn:y" y:b="2">replaced</first>' +
      '<!--was a copy--><f1/><f2/></x:root>', 'DOM: serialized with its namespaces declared (' + SerializeXml(Root) + ')');
  finally
    Document.Free;
  end;
end;

function Written(Indent: Boolean): string;
var
  Writer: TXmlWriter;
begin
  Writer := TXmlWriter.CreateText;
  try
    Writer.Indent := Indent;
    Writer.StartDocument;
    Writer.Comment(' made by the writer ');
    Writer.StartElementNS('', 'feed', 'http://www.w3.org/2005/Atom');
    Writer.Attribute('version', '1 < 2 & "3"');
    Writer.StartElement('title');
    Writer.Text('Tom & Jerry <cartoons> ]]>');
    Writer.EndElement;
    Writer.StartElementNS('dc', 'creator', 'http://purl.org/dc/elements/1.1/');
    Writer.AttributeNS('', 'lang', 'urn:attr', 'en');
    Writer.Text('me');
    Writer.EndElement;
    Writer.StartElementNS('', 'empty', '');
    Writer.EndElement;
    Writer.StartElement('code');
    Writer.CData('a ]]> b');
    Writer.EndElement;
    Writer.ProcessingInstruction('app', 'run');
    Writer.EndDocument;
    Result := Writer.Output;
  finally
    Writer.Free;
  end;
end;

function WriterRefuses(Step: Integer): Boolean;
var
  Writer: TXmlWriter;
begin
  Writer := TXmlWriter.CreateText;
  try
    try
      case Step of
        0: begin Writer.StartElement('a'); Writer.Text('x'); Writer.Attribute('b', '1'); end;
        1: begin Writer.StartElement('a'); Writer.EndElement; Writer.StartElement('b'); end;
        2: Writer.EndElement;
        3: Writer.Text('outside');
        4: begin Writer.StartElement('a'); Writer.Comment('a -- b'); end;
        5: begin Writer.StartElement('a'); Writer.ProcessingInstruction('xml', 'x'); end;
        6: Writer.StartElement('1a');
        7: begin Writer.StartElement('a'); Writer.Text('bad '#1); end;
        8: begin Writer.StartElement('a'); Writer.EndElement; Writer.DocumentType('a', '', 's'); end;
        9: begin Writer.StartElement('a'); Writer.Attribute('x', '1'); Writer.Attribute('x', '2'); end;
        10: begin Writer.StartElement('a'); Writer.EndElement; Writer.EndDocument; Writer.Comment('late'); end;
        11: Writer.EndDocument;
        12: begin Writer.StartElement('a'); Writer.Text('bad '#$C3); end;
      end;
      Result := False;
    except
      on Error: EXmlError do
        Result := Error.Kind = xeUsage;
    end;
  finally
    Writer.Free;
  end;
end;

procedure TestWriter;
const
  Compact = '<?xml version="1.0" encoding="UTF-8"?><!-- made by the writer -->' +
    '<feed xmlns="http://www.w3.org/2005/Atom" version="1 &lt; 2 &amp; &quot;3&quot;">' +
    '<title>Tom &amp; Jerry &lt;cartoons&gt; ]]&gt;</title>' +
    '<dc:creator xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:ns1="urn:attr" ns1:lang="en">me</dc:creator>' +
    '<empty xmlns=""/><code><![CDATA[a ]]]]><![CDATA[> b]]></code><?app run?></feed>';
  Indented = '<?xml version="1.0" encoding="UTF-8"?>'#10'<!-- made by the writer -->'#10 +
    '<feed xmlns="http://www.w3.org/2005/Atom" version="1 &lt; 2 &amp; &quot;3&quot;">'#10 +
    '  <title>Tom &amp; Jerry &lt;cartoons&gt; ]]&gt;</title>'#10 +
    '  <dc:creator xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:ns1="urn:attr" ns1:lang="en">me</dc:creator>'#10 +
    '  <empty xmlns=""/>'#10'  <code><![CDATA[a ]]]]><![CDATA[> b]]></code>'#10'  <?app run?>'#10'</feed>'#10;
var
  Output: string;
  Step: Integer;
  AllRefused: Boolean;
  Document: TXmlDocument;
begin
  Output := Written(False);
  Check(Output = Compact, 'writer: compact output');
  if Output <> Compact then
    WriteLn('     got ', Output);
  Output := Written(True);
  Check(Output = Indented, 'writer: indented output');
  if Output <> Indented then
    WriteLn('     got ', Output);
  Document := ParseXmlDocument(Written(True));
  try
    Check(Document.DocumentElement.FirstChildElement('title').TextContent = 'Tom & Jerry <cartoons> ]]>',
      'writer: what it wrote parses back');
  finally
    Document.Free;
  end;
  AllRefused := True;
  for Step := 0 to 12 do
    if not WriterRefuses(Step) then
    begin
      AllRefused := False;
      WriteLn('     misuse ', Step, ' was not refused');
    end;
  Check(AllRefused, 'writer: misuse refused (attribute after content, second root, stray end, text outside, ' +
    '"--", reserved PI, bad name, bad characters, late doctype, repeated attribute, after the end, no root)');
end;

procedure TestRoundTrip;
const
  Source = '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<!DOCTYPE doc [<!ENTITY e "entity text">]>'#10 +
    '<doc xmlns="urn:d" xmlns:q="urn:q"><q:a q:x="&lt;&amp;&quot;&#9;">text &amp; more</q:a>' +
    '<b><![CDATA[<cdata>]]><!--comment--><?pi data?></b>&e;<c/></doc>';
var
  First, Second: TXmlDocument;
  OnceText, TwiceText: string;
begin
  First := ParseXmlDocument(Source);
  try
    OnceText := SerializeXml(First);
    Second := ParseXmlDocument(OnceText);
    try
      TwiceText := SerializeXml(Second);
      Check(OnceText = TwiceText, 'round trip: serialize, parse, serialize gives the same text');
      Check(CanonicalizeXml(First, cmInclusive, True) = CanonicalizeXml(Second, cmInclusive, True),
        'round trip: the same canonical form');
      Check(Pos('<q:a q:x="&lt;&amp;&quot;&#9;">', OnceText) > 0, 'round trip: attribute escaping (' + OnceText + ')');
      Check(Pos('entity text<c/>', OnceText) > 0, 'round trip: entities expanded');
      Check(Pos('<!DOCTYPE doc [<!ENTITY e "entity text">]>', OnceText) > 0, 'round trip: the internal subset kept');
    finally
      Second.Free;
    end;
    OnceText := SerializeXml(First.DocumentElement, IndentedXmlSerializeOptions);
    Check(Pos(#10'  <b>', OnceText) > 0, 'serialization: indented');
  finally
    First.Free;
  end;
end;

function ReadFileText(const Path: string): string;
var
  Stream: TStringStream;
begin
  Stream := TStringStream.Create('');
  try
    Stream.LoadFromFile(Path);
    Result := Stream.DataString;
  finally
    Stream.Free;
  end;
end;

procedure TestCanonical;
const
  Folder = 'tools/XmlTest/c14n/';
var
  Index: Integer;
  Name: string;
  Options: TXmlParserOptions;
  Resolver: TXmlFileResolver;
  Document: TXmlDocument;
  Inclusive, Exclusive: string;
  Element: TXmlElement;
begin
  if not DirectoryExists(Folder) then
  begin
    WriteLn('skip c14n: ', Folder, ' is not here (run from the source tree)');
    Exit;
  end;
  Resolver := TXmlFileResolver.Create(Folder);
  try
    for Index := 1 to 7 do
    begin
      Name := 'e' + IntToStr(Index);
      Options := DefaultXmlParserOptions;
      Options.Resolver := @Resolver.Resolve;
      Options.LoadExternalSubset := False;
      Document := ParseXmlFile(Folder + Name + '.xml', Options);
      try
        Inclusive := CanonicalizeXml(Document, cmInclusive, True);
        Exclusive := CanonicalizeXml(Document, cmExclusive, True);
        Check(Inclusive = ReadFileText(Folder + Name + '.c14n'), 'C14N: example ' + Name + ' as libxml2 makes it');
        if Inclusive <> ReadFileText(Folder + Name + '.c14n') then
          WriteLn('     got ', Inclusive);
        Check(Exclusive = ReadFileText(Folder + Name + '.exc-c14n'), 'exclusive C14N: example ' + Name +
          ' as libxml2 makes it');
        if Exclusive <> ReadFileText(Folder + Name + '.exc-c14n') then
          WriteLn('     got ', Exclusive);
      finally
        Document.Free;
      end;
    end;
  finally
    Resolver.Free;
  end;
  Document := ParseXmlFile(Folder + 'e1.xml');
  try
    Inclusive := CanonicalizeXml(Document, cmInclusive, False);
    Check(Inclusive = '<?xml-stylesheet href="doc.xsl"'#10'   type="text/xsl"   ?>'#10'<doc>Hello, world!</doc>'#10 +
      '<?pi-without-data?>', 'C14N: without comments');
  finally
    Document.Free;
  end;
  { Subtrees: the apex gets what is in scope (inclusive) or what it uses
    (exclusive). }
  Document := ParseXmlDocument('<a xmlns="urn:a" xmlns:u="urn:u" xmlns:v="urn:v" xml:lang="fr"><b u:k="1"><v:c/></b></a>');
  try
    Element := Document.DocumentElement.FirstChildElement;
    Check(CanonicalizeXml(Element, cmInclusive, False) =
      '<b xmlns="urn:a" xmlns:u="urn:u" xmlns:v="urn:v" xml:lang="fr" u:k="1"><v:c></v:c></b>',
      'C14N: a subtree takes its ancestors'' namespaces and xml: attributes (' +
      CanonicalizeXml(Element, cmInclusive, False) + ')');
    Check(CanonicalizeXml(Element, cmExclusive, False) =
      '<b xmlns="urn:a" xmlns:u="urn:u" u:k="1"><v:c xmlns:v="urn:v"></v:c></b>',
      'exclusive C14N: a subtree declares only what it uses (' + CanonicalizeXml(Element, cmExclusive, False) + ')');
    Check(CanonicalizeXml(Element, cmExclusive, False, ['v']) =
      '<b xmlns="urn:a" xmlns:u="urn:u" xmlns:v="urn:v" u:k="1"><v:c></v:c></b>',
      'exclusive C14N: an inclusive prefix');
  finally
    Document.Free;
  end;
end;

procedure RunTreeTests;
begin
  TestNavigation;
  TestEditing;
  TestWriter;
  TestRoundTrip;
  TestCanonical;
end;

end.
