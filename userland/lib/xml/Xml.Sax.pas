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
  SAX: the parser's events delivered as calls on a handler object. A
  program derives from TXmlSaxHandler and overrides what it wants
  (every method does nothing by default), then gives it to
  TXmlSaxParser, which parses a string, a stream or a file, or is fed
  in chunks (Feed, Finish) and calls the handler as events become
  known.

  A start tag's namespace declarations are announced first with
  StartPrefixMapping, and their ends after its EndElement; an empty
  element's tag gives StartElement and EndElement.
}
unit Xml.Sax;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Xml.Errors,
  Xml.Options,
  Xml.Events,
  Xml.Parser;

type
  TXmlSaxHandler = class
  public
    procedure StartDocument; virtual;
    procedure EndDocument; virtual;
    procedure XmlDeclaration(const Version, Encoding, Standalone: string); virtual;
    procedure DocumentType(const Name, PublicId, SystemId, InternalSubset: string); virtual;
    procedure StartPrefixMapping(const Prefix, Uri: string); virtual;
    procedure EndPrefixMapping(const Prefix: string); virtual;
    { Element: the start tag's event (names, attributes). }
    procedure StartElement(const Element: TXmlEvent); virtual;
    procedure EndElement(const QualifiedName, LocalName, NamespaceUri: string); virtual;
    procedure Characters(const Text: string); virtual;
    procedure IgnorableWhitespace(const Text: string); virtual;
    procedure CData(const Text: string); virtual;
    procedure Comment(const Text: string); virtual;
    procedure ProcessingInstruction(const Target, Data: string); virtual;
    { An entity the parser did not read. }
    procedure SkippedEntity(const Name: string); virtual;
  end;

  TXmlSaxParser = class
  private
    FParser: TXmlParser;
    FHandler: TXmlSaxHandler;
    FStarted: Boolean;
    FPrefixes: array of array of string;
    FDepth: Integer;
    procedure Deliver(const Event: TXmlEvent);
    procedure Pump;
  public
    constructor Create(Handler: TXmlSaxHandler; const Options: TXmlParserOptions);
    destructor Destroy; override;
    procedure Feed(Data: PByte; Count: Integer);
    procedure FeedBytes(const Bytes: RawByteString);
    { Ends the input; raises EXmlError when the document is not
      well-formed. }
    procedure Finish;
    procedure ParseString(const Text: RawByteString);
    procedure ParseStream(Stream: TStream);
    procedure ParseFile(const FileName: string);
    function Diagnostics: TXmlDiagnostics;
  end;

{ Parses Text with Handler under the default options. }
procedure ParseXmlWithSax(const Text: RawByteString; Handler: TXmlSaxHandler);

implementation

procedure TXmlSaxHandler.StartDocument; begin end;
procedure TXmlSaxHandler.EndDocument; begin end;
procedure TXmlSaxHandler.XmlDeclaration(const Version, Encoding, Standalone: string); begin end;
procedure TXmlSaxHandler.DocumentType(const Name, PublicId, SystemId, InternalSubset: string); begin end;
procedure TXmlSaxHandler.StartPrefixMapping(const Prefix, Uri: string); begin end;
procedure TXmlSaxHandler.EndPrefixMapping(const Prefix: string); begin end;
procedure TXmlSaxHandler.StartElement(const Element: TXmlEvent); begin end;
procedure TXmlSaxHandler.EndElement(const QualifiedName, LocalName, NamespaceUri: string); begin end;
procedure TXmlSaxHandler.Characters(const Text: string); begin end;
procedure TXmlSaxHandler.IgnorableWhitespace(const Text: string); begin end;
procedure TXmlSaxHandler.CData(const Text: string); begin end;
procedure TXmlSaxHandler.Comment(const Text: string); begin end;
procedure TXmlSaxHandler.ProcessingInstruction(const Target, Data: string); begin end;
procedure TXmlSaxHandler.SkippedEntity(const Name: string); begin end;

constructor TXmlSaxParser.Create(Handler: TXmlSaxHandler; const Options: TXmlParserOptions);
begin
  inherited Create;
  FHandler := Handler;
  FParser := TXmlParser.Create(Options);
end;

destructor TXmlSaxParser.Destroy;
begin
  FParser.Free;
  inherited Destroy;
end;

function TXmlSaxParser.Diagnostics: TXmlDiagnostics;
begin
  Result := FParser.Diagnostics;
end;

procedure TXmlSaxParser.Deliver(const Event: TXmlEvent);
var
  Index, Count: Integer;
  Prefixes: array of string;
begin
  if not FStarted then
  begin
    FStarted := True;
    FHandler.StartDocument;
  end;
  case Event.Kind of
    xevXmlDeclaration:
      FHandler.XmlDeclaration(Event.Version, Event.Encoding, Event.Standalone);
    xevDocumentType:
      FHandler.DocumentType(Event.Name, Event.PublicId, Event.SystemId, Event.InternalSubset);
    xevStartElement:
      begin
        Prefixes := nil;
        Count := 0;
        for Index := 0 to Event.AttributeCount - 1 do
          if Event.Attributes[Index].IsNamespaceDeclaration then
          begin
            SetLength(Prefixes, Count + 1);
            if Event.Attributes[Index].QualifiedName = 'xmlns' then
              Prefixes[Count] := ''
            else
              Prefixes[Count] := Event.Attributes[Index].LocalName;
            FHandler.StartPrefixMapping(Prefixes[Count], Event.Attributes[Index].Value);
            Inc(Count);
          end;
        FHandler.StartElement(Event);
        if Event.IsEmptyElement then
        begin
          FHandler.EndElement(Event.Name, Event.LocalName, Event.NamespaceUri);
          for Index := 0 to Count - 1 do
            FHandler.EndPrefixMapping(Prefixes[Index]);
        end
        else
        begin
          if FDepth = Length(FPrefixes) then
            SetLength(FPrefixes, FDepth * 2 + 8);
          FPrefixes[FDepth] := Prefixes;
          Inc(FDepth);
        end;
      end;
    xevEndElement:
      begin
        FHandler.EndElement(Event.Name, Event.LocalName, Event.NamespaceUri);
        if FDepth > 0 then
        begin
          Dec(FDepth);
          for Index := 0 to High(FPrefixes[FDepth]) do
            FHandler.EndPrefixMapping(FPrefixes[FDepth][Index]);
          FPrefixes[FDepth] := nil;
        end;
      end;
    xevText:
      FHandler.Characters(Event.Value);
    xevWhitespace:
      FHandler.IgnorableWhitespace(Event.Value);
    xevCData:
      FHandler.CData(Event.Value);
    xevComment:
      FHandler.Comment(Event.Value);
    xevProcessingInstruction:
      FHandler.ProcessingInstruction(Event.Name, Event.Value);
    xevSkippedEntity:
      FHandler.SkippedEntity(Event.Name);
    xevEndDocument:
      FHandler.EndDocument;
  end;
end;

procedure TXmlSaxParser.Pump;
var
  Event: TXmlEvent;
begin
  while FParser.NextEvent(Event) = srEvent do
    Deliver(Event);
end;

procedure TXmlSaxParser.Feed(Data: PByte; Count: Integer);
begin
  FParser.Feed(Data, Count);
  Pump;
end;

procedure TXmlSaxParser.FeedBytes(const Bytes: RawByteString);
begin
  FParser.FeedBytes(Bytes);
  Pump;
end;

procedure TXmlSaxParser.Finish;
begin
  FParser.FinishInput;
  Pump;
end;

procedure TXmlSaxParser.ParseString(const Text: RawByteString);
begin
  FeedBytes(Text);
  Finish;
end;

procedure TXmlSaxParser.ParseStream(Stream: TStream);
var
  Buffer: array[0..65535] of Byte;
  Count: Integer;
begin
  repeat
    Count := Stream.Read(Buffer[0], SizeOf(Buffer));
    if Count > 0 then
      Feed(@Buffer[0], Count);
  until Count <= 0;
  Finish;
end;

procedure TXmlSaxParser.ParseFile(const FileName: string);
var
  Stream: TFileStream;
begin
  try
    Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  except
    on Error: EStreamError do
      raise EXmlError.CreateKind(xeResource, 'cannot open "' + FileName + '": ' + Error.Message);
  end;
  try
    ParseStream(Stream);
  finally
    Stream.Free;
  end;
end;

procedure ParseXmlWithSax(const Text: RawByteString; Handler: TXmlSaxHandler);
var
  Parser: TXmlSaxParser;
begin
  Parser := TXmlSaxParser.Create(Handler, DefaultXmlParserOptions);
  try
    Parser.ParseString(Text);
  finally
    Parser.Free;
  end;
end;

end.
