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
  Documents as bytes and DTDs: encodings (UTF-8 with and without a
  byte order mark, UTF-16 both ways, ISO-8859-1, US-ASCII, windows-1252,
  an unsupported encoding named, bytes not in the encoding), DTD
  defaults and attribute normalization, validation, external parts read
  only through a resolver, and the limits: a billion laughs document
  refused fast, quadratic blowup, deep nesting, long names and text.
}
unit XmlTest.Documents;

{$mode objfpc}
{$H+}

interface

procedure RunDocumentTests;

implementation

uses
  Classes,
  SysUtils,
  DateUtils,
  TestChecks,
  Xml.Errors,
  Xml.Limits,
  Xml.Options,
  Xml.Resolvers,
  Xml.Dtd,
  Xml.Dom,
  Xml.DomBuilder;

type
  TMemoryResolver = class
  public
    Names, Contents: TStringList;
    Asked: Integer;
    constructor Create;
    destructor Destroy; override;
    function Resolve(Kind: TXmlResourceKind; const PublicId, SystemId, BaseUri: string;
      out Content: RawByteString; out ResolvedUri: string): Boolean;
  end;

constructor TMemoryResolver.Create;
begin
  inherited Create;
  Names := TStringList.Create;
  Contents := TStringList.Create;
end;

destructor TMemoryResolver.Destroy;
begin
  Names.Free;
  Contents.Free;
  inherited Destroy;
end;

function TMemoryResolver.Resolve(Kind: TXmlResourceKind; const PublicId, SystemId, BaseUri: string;
  out Content: RawByteString; out ResolvedUri: string): Boolean;
var
  Index: Integer;
begin
  Inc(Asked);
  Index := Names.IndexOf(SystemId);
  Result := Index >= 0;
  if Result then
    Content := Contents[Index]
  else
    Content := '';
  ResolvedUri := 'memory:' + SystemId;
end;

{ The document's root text, or 'ERROR: ...'. }
function RootText(const Bytes: RawByteString; const Options: TXmlParserOptions): string;
var
  Document: TXmlDocument;
begin
  try
    Document := ParseXmlDocument(Bytes, Options);
    try
      Result := Document.DocumentElement.TextContent;
    finally
      Document.Free;
    end;
  except
    on Error: EXmlError do
      Result := 'ERROR: ' + Error.Message;
  end;
end;

function Utf16(const Ascii: string; BigEndian, Mark: Boolean): RawByteString;
var
  Index: Integer;
begin
  Result := '';
  if Mark then
  begin
    if BigEndian then
      Result := #$FE#$FF
    else
      Result := #$FF#$FE;
  end;
  for Index := 1 to Length(Ascii) do
    if BigEndian then
      Result := Result + #0 + Ascii[Index]
    else
      Result := Result + Ascii[Index] + #0;
end;

procedure TestEncodings;
var
  Options: TXmlParserOptions;
  Text: string;
begin
  Options := DefaultXmlParserOptions;
  Check(RootText(#$EF#$BB#$BF'<a>caf'#$C3#$A9'</a>', Options) = 'caf'#$C3#$A9, 'encodings: UTF-8 with a byte order mark');
  Check(RootText('<a>'#$E2#$82#$AC'</a>', Options) = #$E2#$82#$AC, 'encodings: UTF-8 without a mark');
  Check(RootText(Utf16('<a>hi</a>', False, True), Options) = 'hi', 'encodings: UTF-16LE by its byte order mark');
  Check(RootText(Utf16('<a>hi</a>', True, True), Options) = 'hi', 'encodings: UTF-16BE by its byte order mark');
  Check(RootText(Utf16('<?xml version="1.0" encoding="UTF-16"?><a>x</a>', True, False), Options) = 'x',
    'encodings: UTF-16BE by "<?" without a mark');
  Check(RootText(Utf16('<a>', False, True) + #$AC#$20 + Utf16('</a>', False, False), Options) = #$E2#$82#$AC,
    'encodings: UTF-16 to UTF-8');
  Check(RootText(Utf16('<a>', False, True) + #$3D#$D8#$00#$DE + Utf16('</a>', False, False), Options) =
    #$F0#$9F#$98#$80, 'encodings: a UTF-16 surrogate pair');
  Check(RootText('<?xml version="1.0" encoding="ISO-8859-1"?><a>caf'#$E9' '#$80'</a>', Options) =
    'caf'#$C3#$A9' '#$C2#$80, 'encodings: ISO-8859-1');
  Check(RootText('<?xml version="1.0" encoding="windows-1252"?><a>'#$80'</a>', Options) = #$E2#$82#$AC,
    'encodings: windows-1252');
  Check(RootText('<?xml version="1.0" encoding="US-ASCII"?><a>plain</a>', Options) = 'plain', 'encodings: US-ASCII');
  Text := RootText('<?xml version="1.0" encoding="US-ASCII"?><a>'#$E9'</a>', Options);
  Check(Pos('not US-ASCII', Text) > 0, 'encodings: a byte that is not US-ASCII (' + Text + ')');
  Text := RootText('<?xml version="1.0" encoding="Shift_JIS"?><a/>', Options);
  Check(Pos('the encoding "Shift_JIS" is not supported', Text) > 0, 'encodings: an unsupported encoding named (' +
    Text + ')');
  Text := RootText('<a>'#10'b'#$C3'('#10'</a>', Options);
  Check((Pos('not UTF-8', Text) > 0) and (Pos('line 2', Text) > 0), 'encodings: bytes that are not UTF-8, placed (' +
    Text + ')');
  Text := RootText('<a>'#$C0#$80'</a>', Options);
  Check(Pos('not UTF-8', Text) > 0, 'encodings: an overlong sequence');
  Text := RootText(#$EF#$BB#$BF'<?xml version="1.0" encoding="ISO-8859-1"?><a/>', Options);
  Check(Pos('byte order mark', Text) > 0, 'encodings: a UTF-8 mark with another encoding declared');
  Text := RootText(#0#0#0'<'#0#0#0'a'#0#0#0'/'#0#0#0'>', Options);
  Check(Pos('UCS-4', Text) > 0, 'encodings: UCS-4 named as unsupported');
  Check(RootText('<a>x'#13#10'y'#13'z</a>', Options) = 'x'#10'y'#10'z', 'encodings: line breaks normalized');
  Text := RootText('<a>'#1'</a>', Options);
  Check(Pos('U+0001 is not allowed', Text) > 0, 'encodings: a control character refused');
  Options.ForcedEncoding := 'ISO-8859-1';
  Check(RootText('<a>'#$E9'</a>', Options) = #$C3#$A9, 'encodings: an encoding given from outside');
end;

procedure TestDefaultsAndNormalization;
var
  Document: TXmlDocument;
  Root, Item: TXmlElement;
  Options: TXmlParserOptions;
begin
  Options := DefaultXmlParserOptions;
  Document := ParseXmlDocument(
    '<!DOCTYPE r [' +
    '<!ELEMENT r (i*)>' +
    '<!ATTLIST r version CDATA #FIXED "2" lang NMTOKEN "en">' +
    '<!ATTLIST i key ID #IMPLIED refs IDREFS #IMPLIED note CDATA #IMPLIED kind (a|b) "a">' +
    '<!ENTITY who "World">' +
    ']>' +
    '<r><i key=" k1 " refs="  k1   k2 " note=" x  &#9;y'#9'&who; "/><i key="k2" kind="b"/></r>', Options);
  try
    Root := Document.DocumentElement;
    Check(Root.GetAttribute('version') = '2', 'DTD: a #FIXED default added');
    Check(Root.GetAttribute('lang') = 'en', 'DTD: a default added');
    Check(not Root.FindAttribute('lang').Specified, 'DTD: a default is not specified');
    Item := Root.FirstChildElement('i');
    Check(Item.GetAttribute('key') = 'k1', 'DTD: an ID value normalized');
    Check(Item.GetAttribute('refs') = 'k1 k2', 'DTD: IDREFS collapsed');
    Check(Item.GetAttribute('note') = ' x  '#9'y World ', 'DTD: CDATA keeps spaces, a tab reference, an entity (' +
      Item.GetAttribute('note') + ')');
    Check(Item.GetAttribute('kind') = 'a', 'DTD: an enumeration''s default');
    Check(Item.FindAttribute('key').IsId, 'DTD: an ID attribute marked');
    Check(Document.GetElementById('k2') = Item.NextSiblingElement('i'), 'DOM: GetElementById by a DTD ID');
    Check(Document.DocumentType.Dtd.FindEntity('who', False).Value = 'World', 'DTD: kept by the document type');
  finally
    Document.Free;
  end;
end;

{ '' when valid, else the first validity error. }
function ValidityOf(const Text: RawByteString): string;
var
  Options: TXmlParserOptions;
  Document: TXmlDocument;
begin
  Options := DefaultXmlParserOptions;
  Options.Validate := True;
  try
    Document := ParseXmlDocument(Text, Options);
    Document.Free;
    Result := '';
  except
    on Error: EXmlError do
      if Error.Kind = xeInvalid then
        Result := Error.Reason
      else
        Result := 'not well-formed: ' + Error.Reason;
  end;
end;

procedure TestValidation;
const
  Dtd = '<!DOCTYPE book [' +
    '<!ELEMENT book (title, chapter+, appendix?)>' +
    '<!ELEMENT title (#PCDATA)>' +
    '<!ELEMENT chapter (#PCDATA|em)*>' +
    '<!ELEMENT em (#PCDATA)>' +
    '<!ELEMENT appendix EMPTY>' +
    '<!ATTLIST book id ID #REQUIRED ref IDREF #IMPLIED>' +
    '<!ATTLIST chapter n NMTOKEN #IMPLIED>' +
    ']>';
var
  Options: TXmlParserOptions;
  Builder: TXmlDomBuilder;
  Message: string;
begin
  Check(ValidityOf(Dtd + '<book id="b"><title>T</title><chapter>a <em>b</em></chapter><appendix/></book>') = '',
    'validation: a valid document');
  Message := ValidityOf(Dtd + '<book id="b"><chapter/></book>');
  Check(Pos('"chapter" is not allowed here', Message) > 0, 'validation: an element out of order (' + Message + ')');
  Message := ValidityOf(Dtd + '<book id="b"><title/></book>');
  Check(Pos('ends early', Message) > 0, 'validation: missing content (' + Message + ')');
  Message := ValidityOf(Dtd + '<book><title/><chapter/></book>');
  Check(Pos('required attribute "id"', Message) > 0, 'validation: a required attribute (' + Message + ')');
  Message := ValidityOf(Dtd + '<book id="b" ref="c"><title/><chapter/></book>');
  Check(Pos('no element has the ID "c"', Message) > 0, 'validation: a dangling IDREF (' + Message + ')');
  Message := ValidityOf(Dtd + '<book id="b"><title/><chapter><title/></chapter></book>');
  Check(Pos('mixed content', Message) > 0, 'validation: an element not listed in mixed content (' + Message + ')');
  Message := ValidityOf(Dtd + '<book id="b"><title/><chapter/><appendix>x</appendix></book>');
  Check(Pos('EMPTY', Message) > 0, 'validation: content in an EMPTY element (' + Message + ')');
  Message := ValidityOf(Dtd + '<book id="b">text<title/><chapter/></book>');
  Check(Pos('text is not allowed in the element content', Message) > 0, 'validation: text in element content');
  Message := ValidityOf(Dtd + '<book id="b"><title/><chapter n="a b"/></book>');
  Check(Pos('NMTOKEN', Message) > 0, 'validation: a bad NMTOKEN (' + Message + ')');
  Message := ValidityOf(Dtd + '<other/>');
  Check(Pos('is not the document type', Message) > 0, 'validation: the root''s name');
  Message := ValidityOf('<a/>');
  Check(Pos('no document type declaration', Message) > 0, 'validation: no DTD');
  Message := ValidityOf(Dtd + '<book id="b"><title/><chapter/></book');
  Check(Pos('not well-formed', Message) > 0, 'validation: well-formedness first');
  { All errors collected. }
  Options := DefaultXmlParserOptions;
  Options.Validate := True;
  Options.CollectValidityErrors := True;
  Builder := TXmlDomBuilder.Create(Options);
  try
    Builder.FeedBytes(Dtd + '<book><chapter n="!"/><undeclared/></book>');
    Builder.Finish.Free;
    Check(Length(Builder.Diagnostics) >= 4, 'validation: errors collected (' + IntToStr(Length(Builder.Diagnostics)) +
      ')');
  finally
    Builder.Free;
  end;
end;

procedure TestExternalParts;
var
  Options: TXmlParserOptions;
  Resolver: TMemoryResolver;
  Text: string;
begin
  Resolver := TMemoryResolver.Create;
  try
    Resolver.Names.Add('ext.dtd');
    Resolver.Contents.Add('<!ENTITY greeting "hello">');
    Resolver.Names.Add('part.xml');
    Resolver.Contents.Add('<?xml version="1.0" encoding="UTF-8"?><b>from a file</b>');
    Options := DefaultXmlParserOptions;
    Text := RootText('<!DOCTYPE a SYSTEM "ext.dtd"><a>&greeting;</a>', Options);
    Check(Resolver.Asked = 0, 'external: nothing is fetched by default');
    Check(Text = '', 'external: an entity of an unread subset is skipped (' + Text + ')');
    Options.Resolver := @Resolver.Resolve;
    Check(RootText('<!DOCTYPE a SYSTEM "ext.dtd"><a>&greeting;</a>', Options) = 'hello',
      'external: the external subset through a resolver');
    Check(RootText('<!DOCTYPE a [<!ENTITY p SYSTEM "part.xml">]><a>&p;</a>', Options) = 'from a file',
      'external: an external entity through a resolver, its text declaration taken off');
    Options.LoadExternalSubset := False;
    Check(RootText('<!DOCTYPE a SYSTEM "ext.dtd"><a>&greeting;</a>', Options) = '',
      'external: the subset left out when asked');
    Check(Pos('not declared', RootText('<!DOCTYPE a [<!ENTITY x "y">]><a>&greeting;</a>', Options)) > 0,
      'external: an undeclared entity of a document with only an internal subset');
  finally
    Resolver.Free;
  end;
end;

function BillionLaughs: string;
var
  Level: Integer;
  Name, Previous: string;
begin
  Result := '<?xml version="1.0"?><!DOCTYPE lolz [<!ENTITY lol "lol">';
  Previous := 'lol';
  for Level := 1 to 9 do
  begin
    Name := 'lol' + IntToStr(Level);
    Result := Result + '<!ENTITY ' + Name + ' "' + StringReplace(StringOfChar('*', 10), '*', '&' + Previous + ';',
      [rfReplaceAll]) + '">';
    Previous := Name;
  end;
  Result := Result + ']><lolz>&lol9;</lolz>';
end;

procedure TestLimits;
var
  Options: TXmlParserOptions;
  Started: TDateTime;
  Text, Big, Deep: string;
  Milliseconds: Int64;
  Index: Integer;
begin
  Options := DefaultXmlParserOptions;
  Started := Now;
  Text := RootText(BillionLaughs, Options);
  Milliseconds := MilliSecondsBetween(Now, Started);
  Check(Pos('entity expansion', Text) > 0, 'limits: billion laughs refused (' + Copy(Text, 1, 100) + ')');
  Check(Milliseconds < 2000, 'limits: billion laughs refused fast (' + IntToStr(Milliseconds) + ' ms)');
  { Quadratic blowup: one big entity referred to many times. }
  Big := StringOfChar('x', 100000);
  Text := '<!DOCTYPE a [<!ENTITY big "' + Big + '">]><a>';
  for Index := 1 to 2000 do
    Text := Text + '&big;';
  Text := RootText(Text + '</a>', Options);
  Check(Pos('entity expansion', Text) > 0, 'limits: quadratic blowup refused');
  { In attribute values too. }
  Text := '<!DOCTYPE a [<!ENTITY big "' + Big + '">]><a v="';
  for Index := 1 to 2000 do
    Text := Text + '&big;';
  Text := RootText(Text + '"/>', Options);
  Check(Pos('entity expansion', Text) > 0, 'limits: blowup in an attribute value refused');
  Deep := '';
  for Index := 1 to 2000 do
    Deep := Deep + '<d>';
  Text := RootText(Deep, Options);
  Check(Pos('nest more than 1024', Text) > 0, 'limits: elements nested too deep');
  Options.Limits.MaximumNameLength := 100;
  Text := RootText('<' + StringOfChar('n', 200) + '/>', Options);
  Check(Pos('name is longer', Text) > 0, 'limits: a name too long');
  Options := DefaultXmlParserOptions;
  Options.Limits.MaximumTextLength := 1000;
  Text := RootText('<a>' + StringOfChar('t', 2000) + '</a>', Options);
  Check(Pos('text node is longer', Text) > 0, 'limits: text too long');
  Options := DefaultXmlParserOptions;
  Options.Limits.MaximumEntityDepth := 3;
  Text := RootText('<!DOCTYPE a [<!ENTITY e1 "1"><!ENTITY e2 "&e1;"><!ENTITY e3 "&e2;"><!ENTITY e4 "&e3;">]>' +
    '<a>&e4;</a>', Options);
  Check(Pos('nest more than 3', Text) > 0, 'limits: entities nested too deep (' + Text + ')');
  Options := DefaultXmlParserOptions;
  Options.Limits.MaximumAttributeCount := 10;
  Text := '<a';
  for Index := 1 to 20 do
    Text := Text + ' a' + IntToStr(Index) + '="v"';
  Text := RootText(Text + '/>', Options);
  Check(Pos('more than 10 attributes', Text) > 0, 'limits: too many attributes');
  Options := DefaultXmlParserOptions;
  Text := RootText('<!DOCTYPE a [<!ELEMENT a ' + StringOfChar('(', 300) + 'b' + StringOfChar(')', 300) + '>]><a/>',
    Options);
  Check(Pos('groups nest more than 256', Text) > 0, 'limits: content model groups nested too deep');
  Check(RootText('<!DOCTYPE a [<!ENTITY e "' + StringOfChar('e', 500) + '">]><a>&e;&e;&e;</a>', Options) =
    StringOfChar('e', 1500), 'limits: ordinary entities are fine');
end;

procedure RunDocumentTests;
begin
  TestEncodings;
  TestDefaultsAndNormalization;
  TestValidation;
  TestExternalParts;
  TestLimits;
end;

end.
