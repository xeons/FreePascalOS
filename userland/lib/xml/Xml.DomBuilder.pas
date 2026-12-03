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
  Parsing into the DOM: TXmlDomBuilder builds a TXmlDocument from the
  parser's events, fed in chunks (push parsing) or all at once, and the
  ParseXml* functions do it for a string, a stream or a file.

  The document keeps the XML declaration's values, the document type
  (with the parsed DTD), every element, attribute (default ones marked
  not Specified, ID ones IsId), text, CDATA section, comment and PI,
  with their source lines and columns. Entities the parser did not
  read leave nothing in the tree. Ignorable white space (in element
  content, by the DTD) is kept unless DropIgnorableWhitespace is set.
}
unit Xml.DomBuilder;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Xml.Errors,
  Xml.Dtd,
  Xml.Options,
  Xml.Events,
  Xml.Parser,
  Xml.Dom;

type
  TXmlDomBuilder = class
  private
    FParser: TXmlParser;
    FDocument: TXmlDocument;
    FCurrent: TXmlNode;
    FDocumentType: TXmlDocumentType;
    FDropIgnorableWhitespace: Boolean;
    FCoalesceCData: Boolean;
    FFinished: Boolean;
    procedure Consume;
    procedure Handle(const Event: TXmlEvent);
    procedure AddText(const Text: string; Line, Column: Integer);
  public
    constructor Create(const Options: TXmlParserOptions);
    destructor Destroy; override;
    procedure Feed(Data: PByte; Count: Integer);
    procedure FeedBytes(const Bytes: RawByteString);
    { Ends the input and hands over the document (the caller frees
      it). Raises EXmlError when the document is not well-formed. }
    function Finish: TXmlDocument;
    function Diagnostics: TXmlDiagnostics;
    property DropIgnorableWhitespace: Boolean read FDropIgnorableWhitespace write FDropIgnorableWhitespace;
    { CDATA sections become (and merge with) text. }
    property CoalesceCData: Boolean read FCoalesceCData write FCoalesceCData;
  end;

function ParseXmlDocument(const Text: RawByteString): TXmlDocument; overload;
function ParseXmlDocument(const Text: RawByteString; const Options: TXmlParserOptions): TXmlDocument; overload;
function ParseXmlStream(Stream: TStream; const Options: TXmlParserOptions): TXmlDocument;
{ The base URI defaults to the file's path. }
function ParseXmlFile(const FileName: string; const Options: TXmlParserOptions): TXmlDocument; overload;
function ParseXmlFile(const FileName: string): TXmlDocument; overload;

implementation

constructor TXmlDomBuilder.Create(const Options: TXmlParserOptions);
begin
  inherited Create;
  FParser := TXmlParser.Create(Options);
  FDocument := TXmlDocument.Create;
  FDocument.DocumentUri := Options.BaseUri;
  FCurrent := FDocument;
end;

destructor TXmlDomBuilder.Destroy;
begin
  FParser.Free;
  FDocument.Free;
  inherited Destroy;
end;

function TXmlDomBuilder.Diagnostics: TXmlDiagnostics;
begin
  Result := FParser.Diagnostics;
end;

procedure TXmlDomBuilder.AddText(const Text: string; Line, Column: Integer);
var
  Node: TXmlText;
begin
  if (FCurrent.LastChild <> nil) and (FCurrent.LastChild is TXmlText) then
  begin
    TXmlText(FCurrent.LastChild).Data := TXmlText(FCurrent.LastChild).Data + Text;
    Exit;
  end;
  Node := FDocument.CreateTextNode(Text);
  Node.Line := Line;
  Node.Column := Column;
  FCurrent.AppendChild(Node);
end;

procedure TXmlDomBuilder.Handle(const Event: TXmlEvent);
var
  Element: TXmlElement;
  Attribute: TXmlAttribute;
  Node: TXmlNode;
  Index: Integer;
begin
  case Event.Kind of
    xevXmlDeclaration:
      begin
        FDocument.XmlVersion := Event.Version;
        FDocument.XmlEncoding := Event.Encoding;
        FDocument.XmlStandalone := Event.Standalone;
      end;
    xevDocumentType:
      begin
        FDocumentType := TXmlDocumentType.Create(FDocument, Event.Name, Event.PublicId, Event.SystemId);
        FDocumentType.InternalSubset := Event.InternalSubset;
        FDocumentType.Line := Event.Line;
        FDocumentType.Column := Event.Column;
        FDocument.AppendChild(FDocumentType);
      end;
    xevStartElement:
      begin
        Element := TXmlElement.Create(FDocument, Event.NamespaceUri, Event.Name);
        Element.Line := Event.Line;
        Element.Column := Event.Column;
        for Index := 0 to Event.AttributeCount - 1 do
        begin
          if Event.Attributes[Index].NamespaceUri <> '' then
            Attribute := FDocument.CreateAttributeNS(Event.Attributes[Index].NamespaceUri,
              Event.Attributes[Index].QualifiedName)
          else
            Attribute := FDocument.CreateAttribute(Event.Attributes[Index].QualifiedName);
          Attribute.Value := Event.Attributes[Index].Value;
          Attribute.Specified := Event.Attributes[Index].Specified;
          Attribute.IsId := Event.Attributes[Index].Declared and (Event.Attributes[Index].AttributeType = atId);
          Attribute.Line := Event.Attributes[Index].Line;
          Attribute.Column := Event.Attributes[Index].Column;
          Element.AddAttributeNode(Attribute);
        end;
        FCurrent.AppendChild(Element);
        if not Event.IsEmptyElement then
          FCurrent := Element;
      end;
    xevEndElement:
      if FCurrent.ParentNode <> nil then
        FCurrent := FCurrent.ParentNode;
    xevText:
      AddText(Event.Value, Event.Line, Event.Column);
    xevWhitespace:
      if not FDropIgnorableWhitespace then
        AddText(Event.Value, Event.Line, Event.Column);
    xevCData:
      if FCoalesceCData then
        AddText(Event.Value, Event.Line, Event.Column)
      else
      begin
        Node := FDocument.CreateCDataSection(Event.Value);
        Node.Line := Event.Line;
        Node.Column := Event.Column;
        FCurrent.AppendChild(Node);
      end;
    xevComment:
      begin
        Node := FDocument.CreateComment(Event.Value);
        Node.Line := Event.Line;
        Node.Column := Event.Column;
        FCurrent.AppendChild(Node);
      end;
    xevProcessingInstruction:
      begin
        Node := TXmlProcessingInstruction.Create(FDocument, Event.Name, Event.Value);
        Node.Line := Event.Line;
        Node.Column := Event.Column;
        FCurrent.AppendChild(Node);
      end;
    xevEndDocument:
      FFinished := True;
  end;
end;

procedure TXmlDomBuilder.Consume;
var
  Event: TXmlEvent;
begin
  while FParser.NextEvent(Event) = srEvent do
    Handle(Event);
end;

procedure TXmlDomBuilder.Feed(Data: PByte; Count: Integer);
begin
  FParser.Feed(Data, Count);
  Consume;
end;

procedure TXmlDomBuilder.FeedBytes(const Bytes: RawByteString);
begin
  FParser.FeedBytes(Bytes);
  Consume;
end;

function TXmlDomBuilder.Finish: TXmlDocument;
begin
  FParser.FinishInput;
  Consume;
  if not FFinished then
    raise EXmlError.CreateKind(xeNotWellFormed, 'the document is incomplete');
  { The parser needs the DTD to the end; the document keeps it now. }
  if FDocumentType <> nil then
    FDocumentType.SetDtd(FParser.TakeDtd);
  Result := FDocument;
  FDocument := nil;
end;

function ParseXmlDocument(const Text: RawByteString; const Options: TXmlParserOptions): TXmlDocument;
var
  Builder: TXmlDomBuilder;
begin
  Builder := TXmlDomBuilder.Create(Options);
  try
    Builder.FeedBytes(Text);
    Result := Builder.Finish;
  finally
    Builder.Free;
  end;
end;

function ParseXmlDocument(const Text: RawByteString): TXmlDocument;
begin
  Result := ParseXmlDocument(Text, DefaultXmlParserOptions);
end;

function ParseXmlStream(Stream: TStream; const Options: TXmlParserOptions): TXmlDocument;
var
  Builder: TXmlDomBuilder;
  Buffer: array[0..65535] of Byte;
  Count: Integer;
begin
  Builder := TXmlDomBuilder.Create(Options);
  try
    repeat
      Count := Stream.Read(Buffer[0], SizeOf(Buffer));
      if Count > 0 then
        Builder.Feed(@Buffer[0], Count);
    until Count <= 0;
    Result := Builder.Finish;
  finally
    Builder.Free;
  end;
end;

function ParseXmlFile(const FileName: string; const Options: TXmlParserOptions): TXmlDocument;
var
  Stream: TFileStream;
  FileOptions: TXmlParserOptions;
begin
  FileOptions := Options;
  if FileOptions.BaseUri = '' then
    FileOptions.BaseUri := FileName;
  try
    Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  except
    on Error: EStreamError do
      raise EXmlError.CreateKind(xeResource, 'cannot open "' + FileName + '": ' + Error.Message);
  end;
  try
    Result := ParseXmlStream(Stream, FileOptions);
  finally
    Stream.Free;
  end;
end;

function ParseXmlFile(const FileName: string): TXmlDocument;
begin
  Result := ParseXmlFile(FileName, DefaultXmlParserOptions);
end;

end.
