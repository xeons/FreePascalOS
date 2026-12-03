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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Canonical XML: the one byte sequence equal documents (or subtrees)
  give, for comparing and signing them.

    Canonical XML 1.0 (W3C, 2001), with or without comments
    Exclusive XML Canonicalization 1.0 (W3C, 2002), with an optional
    InclusiveNamespaces prefix list

  Over the DOM: a whole document, or an element and what is in it (a
  document subset whose apex is that element). What the parser did is
  already part of the form (line breaks, normalized attribute values,
  expanded references, defaults); here the declaration and the document
  type go, CDATA sections become text, empty elements get end tags,
  attributes are in double quotes and sorted (by namespace URI, then
  local name), namespace declarations are sorted (by prefix, the default
  first) and only those not already in effect in the output are written,
  and text and values are escaped as the specifications say. The xml
  namespace is never declared.

  Inclusive canonicalization writes every namespace in scope that the
  output does not have yet (on a subtree's apex: all of those of its
  ancestors, and their xml: attributes too); exclusive canonicalization
  writes only the namespaces an element or its attributes use, plus the
  prefixes listed as inclusive.
}
unit Xml.Canonical;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Xml.Dom;

type
  TXmlCanonicalMethod = (cmInclusive, cmExclusive);

{ Node: a document or an element. Prefixes: exclusive canonicalization's
  inclusive prefixes ('#default' for the default namespace). }
function CanonicalizeXml(Node: TXmlNode; Method: TXmlCanonicalMethod; WithComments: Boolean;
  const InclusivePrefixes: array of string): string; overload;
function CanonicalizeXml(Node: TXmlNode; Method: TXmlCanonicalMethod = cmInclusive;
  WithComments: Boolean = False): string; overload;

implementation

uses
  Xml.Characters;

type
  TBinding = record
    Prefix, Uri: string;
  end;
  TBindings = array of TBinding;

  TCanonicalizer = class
  private
    FMethod: TXmlCanonicalMethod;
    FWithComments: Boolean;
    FInclusive: array of string;
    FOutput: TXmlTextBuffer;
    FApex: TXmlElement;
    function IsInclusivePrefix(const Prefix: string): Boolean;
    procedure WriteNode(Node: TXmlNode; const Rendered: TBindings);
    procedure WriteElement(Element: TXmlElement; const Rendered: TBindings);
    procedure WriteText(const Text: string);
  public
    function Run(Node: TXmlNode; Method: TXmlCanonicalMethod; WithComments: Boolean;
      const InclusivePrefixes: array of string): string;
  end;

function EscapeCanonicalText(const Text: string): string;
var
  Buffer: TXmlTextBuffer;
  Index: Integer;
begin
  Buffer.Clear;
  for Index := 1 to Length(Text) do
    case Text[Index] of
      '&': Buffer.Append('&amp;');
      '<': Buffer.Append('&lt;');
      '>': Buffer.Append('&gt;');
      #13: Buffer.Append('&#xD;');
    else
      Buffer.AppendChar(Text[Index]);
    end;
  Result := Buffer.ToString;
end;

function EscapeCanonicalAttribute(const Value: string): string;
var
  Buffer: TXmlTextBuffer;
  Index: Integer;
begin
  Buffer.Clear;
  for Index := 1 to Length(Value) do
    case Value[Index] of
      '&': Buffer.Append('&amp;');
      '<': Buffer.Append('&lt;');
      '"': Buffer.Append('&quot;');
      #9: Buffer.Append('&#x9;');
      #10: Buffer.Append('&#xA;');
      #13: Buffer.Append('&#xD;');
    else
      Buffer.AppendChar(Value[Index]);
    end;
  Result := Buffer.ToString;
end;

function FindBinding(const Bindings: TBindings; const Prefix: string; out Uri: string): Boolean;
var
  Index: Integer;
begin
  for Index := High(Bindings) downto 0 do
    if Bindings[Index].Prefix = Prefix then
    begin
      Uri := Bindings[Index].Uri;
      Exit(True);
    end;
  Uri := '';
  Result := False;
end;

procedure SetBinding(var Bindings: TBindings; const Prefix, Uri: string);
var
  Index: Integer;
begin
  for Index := 0 to High(Bindings) do
    if Bindings[Index].Prefix = Prefix then
    begin
      Bindings[Index].Uri := Uri;
      Exit;
    end;
  SetLength(Bindings, Length(Bindings) + 1);
  Bindings[High(Bindings)].Prefix := Prefix;
  Bindings[High(Bindings)].Uri := Uri;
end;

{ The namespaces in scope on Element (the xml prefix left out; an
  undeclared default namespace as ''), from its ancestors and itself. }
function InScopeBindings(Element: TXmlElement): TBindings;
var
  Chain: array of TXmlElement;
  Node: TXmlNode;
  Index, AttributeIndex: Integer;
  Attribute: TXmlAttribute;
  Current: TXmlElement;
begin
  Result := nil;
  Chain := nil;
  Node := Element;
  while (Node <> nil) and (Node is TXmlElement) do
  begin
    SetLength(Chain, Length(Chain) + 1);
    Chain[High(Chain)] := TXmlElement(Node);
    Node := Node.ParentNode;
  end;
  for Index := High(Chain) downto 0 do
  begin
    Current := Chain[Index];
    { The element's own name and namespaced attributes count even when
      the tree was built without xmlns attributes. }
    if Current.NamespaceUri <> '' then
      SetBinding(Result, Current.Prefix, Current.NamespaceUri);
    for AttributeIndex := 0 to Current.AttributeCount - 1 do
    begin
      Attribute := Current.Attributes[AttributeIndex];
      if Attribute.Name = 'xmlns' then
        SetBinding(Result, '', Attribute.Value)
      else if Attribute.IsNamespaceDeclaration then
        SetBinding(Result, Attribute.LocalName, Attribute.Value)
      else if (Attribute.NamespaceUri <> '') and (Attribute.Prefix <> '') and (Attribute.Prefix <> 'xml') then
        SetBinding(Result, Attribute.Prefix, Attribute.NamespaceUri);
    end;
  end;
end;

procedure SortBindings(var Bindings: TBindings);
var
  Index, Other: Integer;
  Swap: TBinding;
begin
  for Index := 1 to High(Bindings) do
  begin
    Swap := Bindings[Index];
    Other := Index - 1;
    while (Other >= 0) and (CompareStr(Bindings[Other].Prefix, Swap.Prefix) > 0) do
    begin
      Bindings[Other + 1] := Bindings[Other];
      Dec(Other);
    end;
    Bindings[Other + 1] := Swap;
  end;
end;

function CompareAttributes(A, B: TXmlAttribute): Integer;
begin
  Result := CompareStr(A.NamespaceUri, B.NamespaceUri);
  if Result = 0 then
    Result := CompareStr(A.LocalName, B.LocalName);
end;

function TCanonicalizer.IsInclusivePrefix(const Prefix: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FInclusive) do
    if (FInclusive[Index] = Prefix) or ((Prefix = '') and (FInclusive[Index] = '#default')) then
      Exit(True);
  Result := False;
end;

procedure TCanonicalizer.WriteText(const Text: string);
begin
  FOutput.Append(EscapeCanonicalText(Text));
end;

procedure TCanonicalizer.WriteElement(Element: TXmlElement; const Rendered: TBindings);
var
  InScope, ToWrite, Inner: TBindings;
  Index, Other, Count: Integer;
  Uri, RenderedUri, Prefix: string;
  Utilized: Boolean;
  Attributes: array of TXmlAttribute;
  Attribute, Swap: TXmlAttribute;
  Node: TXmlNode;
  Child: TXmlNode;
begin
  InScope := InScopeBindings(Element);
  ToWrite := nil;
  Inner := Copy(Rendered);
  for Index := 0 to High(InScope) do
  begin
    Prefix := InScope[Index].Prefix;
    Uri := InScope[Index].Uri;
    if FMethod = cmExclusive then
    begin
      Utilized := IsInclusivePrefix(Prefix) or (Element.Prefix = Prefix);
      if not Utilized then
        for Other := 0 to Element.AttributeCount - 1 do
          if not Element.Attributes[Other].IsNamespaceDeclaration and (Element.Attributes[Other].Prefix = Prefix) and
            (Prefix <> '') then
            Utilized := True;
      if not Utilized then
        Continue;
    end;
    if not FindBinding(Rendered, Prefix, RenderedUri) then
      RenderedUri := '';
    if RenderedUri = Uri then
      Continue;
    SetLength(ToWrite, Length(ToWrite) + 1);
    ToWrite[High(ToWrite)].Prefix := Prefix;
    ToWrite[High(ToWrite)].Uri := Uri;
    SetBinding(Inner, Prefix, Uri);
  end;
  { An element in no namespace under an output default namespace. }
  if not FindBinding(InScope, '', Uri) then
    Uri := '';
  if (Uri = '') and FindBinding(Rendered, '', RenderedUri) and (RenderedUri <> '') then
  begin
    Count := Length(ToWrite);
    Utilized := True;
    for Index := 0 to Count - 1 do
      if ToWrite[Index].Prefix = '' then
        Utilized := False;
    if Utilized and ((FMethod = cmInclusive) or (Element.Prefix = '') or IsInclusivePrefix('')) then
    begin
      SetLength(ToWrite, Count + 1);
      ToWrite[Count].Prefix := '';
      ToWrite[Count].Uri := '';
      SetBinding(Inner, '', '');
    end;
  end;
  SortBindings(ToWrite);
  { The attributes, sorted; on an apex of inclusive canonicalization
    also the xml: attributes of its ancestors. }
  Attributes := nil;
  for Index := 0 to Element.AttributeCount - 1 do
    if not Element.Attributes[Index].IsNamespaceDeclaration then
    begin
      SetLength(Attributes, Length(Attributes) + 1);
      Attributes[High(Attributes)] := Element.Attributes[Index];
    end;
  if (Element = FApex) and (FMethod = cmInclusive) then
  begin
    Node := Element.ParentNode;
    while (Node <> nil) and (Node is TXmlElement) do
    begin
      for Index := 0 to TXmlElement(Node).AttributeCount - 1 do
      begin
        Attribute := TXmlElement(Node).Attributes[Index];
        if Attribute.NamespaceUri <> XmlNamespaceUri then
          Continue;
        Utilized := False;
        for Other := 0 to High(Attributes) do
          if (Attributes[Other].NamespaceUri = XmlNamespaceUri) and
            (Attributes[Other].LocalName = Attribute.LocalName) then
            Utilized := True;
        if not Utilized then
        begin
          SetLength(Attributes, Length(Attributes) + 1);
          Attributes[High(Attributes)] := Attribute;
        end;
      end;
      Node := Node.ParentNode;
    end;
  end;
  for Index := 1 to High(Attributes) do
  begin
    Swap := Attributes[Index];
    Other := Index - 1;
    while (Other >= 0) and (CompareAttributes(Attributes[Other], Swap) > 0) do
    begin
      Attributes[Other + 1] := Attributes[Other];
      Dec(Other);
    end;
    Attributes[Other + 1] := Swap;
  end;
  FOutput.Append('<' + Element.Name);
  for Index := 0 to High(ToWrite) do
    if ToWrite[Index].Prefix = '' then
      FOutput.Append(' xmlns="' + EscapeCanonicalAttribute(ToWrite[Index].Uri) + '"')
    else
      FOutput.Append(' xmlns:' + ToWrite[Index].Prefix + '="' + EscapeCanonicalAttribute(ToWrite[Index].Uri) + '"');
  for Index := 0 to High(Attributes) do
    FOutput.Append(' ' + Attributes[Index].Name + '="' + EscapeCanonicalAttribute(Attributes[Index].Value) + '"');
  FOutput.Append('>');
  Child := Element.FirstChild;
  while Child <> nil do
  begin
    WriteNode(Child, Inner);
    Child := Child.NextSibling;
  end;
  FOutput.Append('</' + Element.Name + '>');
end;

procedure TCanonicalizer.WriteNode(Node: TXmlNode; const Rendered: TBindings);
begin
  case Node.NodeType of
    xntElement:
      WriteElement(TXmlElement(Node), Rendered);
    xntText, xntCData:
      WriteText(TXmlCharacterData(Node).Data);
    xntComment:
      if FWithComments then
        FOutput.Append('<!--' + TXmlComment(Node).Data + '-->');
    xntProcessingInstruction:
      if TXmlProcessingInstruction(Node).Data = '' then
        FOutput.Append('<?' + TXmlProcessingInstruction(Node).Target + '?>')
      else
        FOutput.Append('<?' + TXmlProcessingInstruction(Node).Target + ' ' + TXmlProcessingInstruction(Node).Data +
          '?>');
  end;
end;

function TCanonicalizer.Run(Node: TXmlNode; Method: TXmlCanonicalMethod; WithComments: Boolean;
  const InclusivePrefixes: array of string): string;
var
  Index: Integer;
  Child: TXmlNode;
  SeenRoot, Rendered: Boolean;
  Empty: TBindings;
begin
  FMethod := Method;
  FWithComments := WithComments;
  SetLength(FInclusive, Length(InclusivePrefixes));
  for Index := 0 to High(InclusivePrefixes) do
    FInclusive[Index] := InclusivePrefixes[Index];
  FOutput.Clear;
  Empty := nil;
  if Node is TXmlDocument then
  begin
    SeenRoot := False;
    Child := Node.FirstChild;
    while Child <> nil do
    begin
      Rendered := (Child is TXmlElement) or (Child is TXmlProcessingInstruction) or
        ((Child is TXmlComment) and WithComments);
      if Rendered then
      begin
        { Between the nodes outside the root: a line feed. }
        if SeenRoot then
          FOutput.AppendChar(#10);
        WriteNode(Child, Empty);
        if (not SeenRoot) and not (Child is TXmlElement) then
          FOutput.AppendChar(#10);
      end;
      if Child is TXmlElement then
        SeenRoot := True;
      Child := Child.NextSibling;
    end;
  end
  else if Node is TXmlElement then
  begin
    FApex := TXmlElement(Node);
    WriteElement(FApex, Empty);
  end
  else
    WriteNode(Node, Empty);
  Result := FOutput.ToString;
end;

function CanonicalizeXml(Node: TXmlNode; Method: TXmlCanonicalMethod; WithComments: Boolean;
  const InclusivePrefixes: array of string): string;
var
  Canonicalizer: TCanonicalizer;
begin
  Canonicalizer := TCanonicalizer.Create;
  try
    Result := Canonicalizer.Run(Node, Method, WithComments, InclusivePrefixes);
  finally
    Canonicalizer.Free;
  end;
end;

function CanonicalizeXml(Node: TXmlNode; Method: TXmlCanonicalMethod; WithComments: Boolean): string;
begin
  Result := CanonicalizeXml(Node, Method, WithComments, []);
end;

end.
