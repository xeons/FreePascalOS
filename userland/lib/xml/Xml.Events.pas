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
  What the parser reports, one event at a time: the XML declaration,
  the document type, start and end tags (with attributes resolved:
  values normalized, defaults from the DTD added, namespaces looked
  up), character data (merged across references and entities),
  ignorable white space (in element content, by the DTD), CDATA
  sections, comments, processing instructions, entities the parser
  did not read, and the end. The pull reader, the SAX interface and
  the DOM builder are all built from these.
}
unit Xml.Events;

{$mode objfpc}
{$H+}

interface

uses
  Xml.Dtd;

type
  TXmlEventKind = (xevNone, xevXmlDeclaration, xevDocumentType, xevStartElement, xevEndElement, xevText,
    xevWhitespace, xevCData, xevComment, xevProcessingInstruction, xevSkippedEntity, xevEndDocument);

  TXmlAttributeData = record
    QualifiedName, LocalName, Prefix, NamespaceUri: string;
    Value: string;
    { False for a default the DTD supplied. }
    Specified: Boolean;
    { Declared in the DTD (AttributeType is then its type). }
    Declared: Boolean;
    AttributeType: TXmlAttributeType;
    { xmlns or xmlns:prefix. }
    IsNamespaceDeclaration: Boolean;
    Line, Column: Integer;
  end;
  TXmlAttributeList = array of TXmlAttributeData;

  TXmlEvent = record
    Kind: TXmlEventKind;
    { An element's names; a PI's target in Name; a skipped entity's
      name; the document type's name. }
    Name, LocalName, Prefix, NamespaceUri: string;
    { Character data, a comment, a PI's data. }
    Value: string;
    Attributes: TXmlAttributeList;
    AttributeCount: Integer;
    IsEmptyElement: Boolean;
    { Elements open around the event (0 for the root's start tag). }
    Depth: Integer;
    Line, Column: Integer;
    { The XML declaration. }
    Version, Encoding, Standalone: string;
    { The document type declaration. }
    PublicId, SystemId, InternalSubset: string;
  end;

{ The attribute's index in Event, -1 when it has none so named. }
function FindEventAttribute(const Event: TXmlEvent; const QualifiedName: string): Integer;
function FindEventAttributeNS(const Event: TXmlEvent; const NamespaceUri, LocalName: string): Integer;

implementation

function FindEventAttribute(const Event: TXmlEvent; const QualifiedName: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Event.AttributeCount - 1 do
    if Event.Attributes[Index].QualifiedName = QualifiedName then
      Exit(Index);
  Result := -1;
end;

function FindEventAttributeNS(const Event: TXmlEvent; const NamespaceUri, LocalName: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Event.AttributeCount - 1 do
    if (Event.Attributes[Index].LocalName = LocalName) and (Event.Attributes[Index].NamespaceUri = NamespaceUri) then
      Exit(Index);
  Result := -1;
end;

end.
