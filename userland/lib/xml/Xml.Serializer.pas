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
  The DOM written out as XML: a document or any node, compact or
  indented, through the streaming writer (so namespaces the tree uses
  but does not declare are declared, and everything is escaped). A
  document gets its XML declaration (UTF-8) unless asked not to; the
  DTD's internal subset is written back as it was read.
}
unit Xml.Serializer;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Xml.Errors,
  Xml.Dom,
  Xml.Writer;

type
  TXmlSerializeOptions = record
    Indent: Boolean;
    IndentText: string;
    OmitXmlDeclaration: Boolean;
  end;

function DefaultXmlSerializeOptions: TXmlSerializeOptions;
function IndentedXmlSerializeOptions: TXmlSerializeOptions;
{ Node (a document, an element, any node) as XML text. }
function SerializeXml(Node: TXmlNode): string; overload;
function SerializeXml(Node: TXmlNode; const Options: TXmlSerializeOptions): string; overload;
procedure SaveXmlToStream(Node: TXmlNode; Stream: TStream; const Options: TXmlSerializeOptions);
procedure SaveXmlToFile(Node: TXmlNode; const FileName: string; const Options: TXmlSerializeOptions);
{ Writes Node through Writer. }
procedure WriteXmlNode(Writer: TXmlWriter; Node: TXmlNode);

implementation

uses
  Xml.Characters;

function DefaultXmlSerializeOptions: TXmlSerializeOptions;
begin
  Result.Indent := False;
  Result.IndentText := '  ';
  Result.OmitXmlDeclaration := False;
end;

function IndentedXmlSerializeOptions: TXmlSerializeOptions;
begin
  Result := DefaultXmlSerializeOptions;
  Result.Indent := True;
end;

procedure WriteElement(Writer: TXmlWriter; Element: TXmlElement);
var
  Index: Integer;
  Attribute: TXmlAttribute;
  Child: TXmlNode;
begin
  if (Element.NamespaceUri = '') and (Element.Prefix <> '') then
    { A name with a colon read without namespaces. }
    Writer.StartElement(Element.Name)
  else
    Writer.StartElementNS(Element.Prefix, Element.LocalName, Element.NamespaceUri);
  { Declarations first, so the names after them find them in scope. }
  for Index := 0 to Element.AttributeCount - 1 do
  begin
    Attribute := Element.Attributes[Index];
    if Attribute.IsNamespaceDeclaration then
      Writer.Attribute(Attribute.Name, Attribute.Value);
  end;
  for Index := 0 to Element.AttributeCount - 1 do
  begin
    Attribute := Element.Attributes[Index];
    if Attribute.IsNamespaceDeclaration then
      Continue;
    if Attribute.NamespaceUri <> '' then
      Writer.AttributeNS(Attribute.Prefix, Attribute.LocalName, Attribute.NamespaceUri, Attribute.Value)
    else
      Writer.Attribute(Attribute.Name, Attribute.Value);
  end;
  Child := Element.FirstChild;
  while Child <> nil do
  begin
    WriteXmlNode(Writer, Child);
    Child := Child.NextSibling;
  end;
  Writer.EndElement;
end;

procedure WriteXmlNode(Writer: TXmlWriter; Node: TXmlNode);
var
  Child: TXmlNode;
  DocumentType: TXmlDocumentType;
begin
  case Node.NodeType of
    xntDocument, xntDocumentFragment:
      begin
        Child := Node.FirstChild;
        while Child <> nil do
        begin
          WriteXmlNode(Writer, Child);
          Child := Child.NextSibling;
        end;
      end;
    xntElement:
      WriteElement(Writer, TXmlElement(Node));
    xntText:
      Writer.Text(TXmlText(Node).Data);
    xntCData:
      Writer.CData(TXmlCData(Node).Data);
    xntComment:
      Writer.Comment(TXmlComment(Node).Data);
    xntProcessingInstruction:
      Writer.ProcessingInstruction(TXmlProcessingInstruction(Node).Target, TXmlProcessingInstruction(Node).Data);
    xntDocumentType:
      begin
        DocumentType := TXmlDocumentType(Node);
        Writer.DocumentType(DocumentType.Name, DocumentType.PublicId, DocumentType.SystemId,
          DocumentType.InternalSubset);
      end;
    xntAttribute:
      Writer.Raw(TXmlAttribute(Node).Name + '="' + TXmlAttribute(Node).Value + '"');
  end;
end;

procedure WriteDocument(Writer: TXmlWriter; Node: TXmlNode; const Options: TXmlSerializeOptions);
var
  Document: TXmlDocument;
  Standalone: TXmlStandalone;
  Version: string;
begin
  Writer.Indent := Options.Indent;
  Writer.IndentText := Options.IndentText;
  if Node is TXmlDocument then
  begin
    Document := TXmlDocument(Node);
    if not Options.OmitXmlDeclaration then
    begin
      Version := Document.XmlVersion;
      if Version = '' then
        Version := '1.0';
      if Document.XmlStandalone = 'yes' then
        Standalone := xsYes
      else if Document.XmlStandalone = 'no' then
        Standalone := xsNo
      else
        Standalone := xsOmit;
      Writer.StartDocument(Version, 'UTF-8', Standalone);
    end;
    WriteXmlNode(Writer, Node);
    Writer.EndDocument;
  end
  else
  begin
    WriteXmlNode(Writer, Node);
    Writer.Flush;
  end;
end;

function SerializeXml(Node: TXmlNode; const Options: TXmlSerializeOptions): string;
var
  Writer: TXmlWriter;
begin
  Writer := TXmlWriter.CreateText;
  try
    WriteDocument(Writer, Node, Options);
    Result := Writer.Output;
  finally
    Writer.Free;
  end;
end;

function SerializeXml(Node: TXmlNode): string;
begin
  Result := SerializeXml(Node, DefaultXmlSerializeOptions);
end;

procedure SaveXmlToStream(Node: TXmlNode; Stream: TStream; const Options: TXmlSerializeOptions);
var
  Writer: TXmlWriter;
begin
  Writer := TXmlWriter.Create(Stream);
  try
    WriteDocument(Writer, Node, Options);
  finally
    Writer.Free;
  end;
end;

procedure SaveXmlToFile(Node: TXmlNode; const FileName: string; const Options: TXmlSerializeOptions);
var
  Stream: TFileStream;
begin
  try
    Stream := TFileStream.Create(FileName, fmCreate);
  except
    on Error: EStreamError do
      raise EXmlError.CreateKind(xeResource, 'cannot write "' + FileName + '": ' + Error.Message);
  end;
  try
    SaveXmlToStream(Node, Stream, Options);
  finally
    Stream.Free;
  end;
end;

end.
