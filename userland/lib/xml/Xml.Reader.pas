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
  The pull reader, like libxml2's xmlTextReader: the program asks for
  the next node (Read) and looks at it (NodeType, Name, LocalName,
  Prefix, NamespaceUri, Value, Depth, IsEmptyElement), moves over its
  attributes (MoveToFirstAttribute, MoveToNextAttribute,
  MoveToAttribute, MoveToElement, GetAttribute), looks prefixes up,
  skips a subtree (Skip), reads one through a reader of its own
  (ReadSubtree) or takes it as markup (ReadInnerXml, ReadOuterXml) or
  as text (ReadString).

  Elements are reported once with IsEmptyElement for <e/> and as an
  element and an end element otherwise. Depth counts the elements
  around a node (an element's attributes are one deeper than it).

  The input is a string, a stream (read in chunks as the reader needs
  them), a file, or pushed: a reader made with CreatePush answers False
  from Read with NeedsInput set when it has used what it was fed;
  Feed and FinishInput hand it more.
}
unit Xml.Reader;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Xml.Errors,
  Xml.Characters,
  Xml.Escaping,
  Xml.Dtd,
  Xml.Options,
  Xml.Events,
  Xml.Namespaces,
  Xml.Parser;

type
  TXmlNodeKind = (xnkNone, xnkElement, xnkAttribute, xnkText, xnkCData, xnkEntityReference,
    xnkProcessingInstruction, xnkComment, xnkDocumentType, xnkWhitespace, xnkEndElement, xnkXmlDeclaration);

  TXmlReadState = (rsInitial, rsInteractive, rsEndOfFile, rsError);

  TXmlPullResult = (prEvent, prNeedInput, prEnd);

  TXmlReader = class
  private
    FParser: TXmlParser;
    FSource: TStream;
    FOwnsSource: Boolean;
    FSourceEnded: Boolean;
    FPushed: Boolean;
    FNeedsInput: Boolean;
    FEvent: TXmlEvent;
    FAttributeIndex: Integer;
    FState: TXmlReadState;
    FScope: TXmlNamespaceScope;
    FLanguages: array of string;
    FPopPending: Boolean;
    function GetNodeType: TXmlNodeKind;
    function GetName: string;
    function GetLocalName: string;
    function GetPrefix: string;
    function GetNamespaceUri: string;
    function GetValue: string;
    function GetDepth: Integer;
    function GetIsDefault: Boolean;
    function FeedFromSource: Boolean;
    procedure Enter(const Event: TXmlEvent);
    function SubtreeMarkup(Outer: Boolean): string;
  protected
    { The next event: from the parser here, from the parent reader in a
      subtree's reader. }
    function PullEvent(out Event: TXmlEvent): TXmlPullResult; virtual;
  public
    { A reader without input, for readers that get their events
      elsewhere (TXmlSubtreeReader). }
    constructor CreateBare;
    constructor CreateFromString(const Text: RawByteString); overload;
    constructor CreateFromString(const Text: RawByteString; const Options: TXmlParserOptions); overload;
    constructor CreateFromStream(Stream: TStream; OwnsStream: Boolean; const Options: TXmlParserOptions);
    constructor CreateFromFile(const FileName: string; const Options: TXmlParserOptions);
    constructor CreatePush(const Options: TXmlParserOptions);
    destructor Destroy; override;
    procedure Feed(Data: PByte; Count: Integer);
    procedure FeedBytes(const Bytes: RawByteString);
    procedure FinishInput;
    { Moves to the next node; False at the end (or, pushed, when it
      needs input). Raises EXmlError for a document that is not
      well-formed. }
    function Read: Boolean;
    { The attribute's value ('' when there is none). }
    function GetAttribute(Index: Integer): string; overload;
    function GetAttribute(const QualifiedName: string): string; overload;
    function GetAttributeNS(const ALocalName, ANamespaceUri: string): string;
    function HasAttribute(const QualifiedName: string): Boolean;
    function MoveToAttribute(Index: Integer): Boolean; overload;
    function MoveToAttribute(const QualifiedName: string): Boolean; overload;
    function MoveToAttributeNS(const ALocalName, ANamespaceUri: string): Boolean;
    function MoveToFirstAttribute: Boolean;
    function MoveToNextAttribute: Boolean;
    { Back from an attribute to its element. }
    function MoveToElement: Boolean;
    { The namespace Prefix ('' for the default) is bound to here. }
    function LookupNamespace(const APrefix: string): string; virtual;
    { Moves past the current node and, for an element, everything in
      it, onto the node after; False at the end. }
    function Skip: Boolean;
    { A reader over the current element and what is in it; reading it
      moves this reader along, which is left on the element's end. The
      caller frees it. }
    function ReadSubtree: TXmlReader;
    { The markup inside the current element (ReadInnerXml) or of it
      (ReadOuterXml); the reader is left on the element's end. }
    function ReadInnerXml: string;
    function ReadOuterXml: string;
    { The text in the current element (the text of a text node); the
      reader is left on the element's end. }
    function ReadString: string;
    function AttributeCount: Integer;
    function HasValue: Boolean;
    function Dtd: TXmlDtd;
    property NodeType: TXmlNodeKind read GetNodeType;
    property Name: string read GetName;
    property LocalName: string read GetLocalName;
    property Prefix: string read GetPrefix;
    property NamespaceUri: string read GetNamespaceUri;
    property Value: string read GetValue;
    property Depth: Integer read GetDepth;
    function IsEmptyElement: Boolean;
    { On an attribute the DTD supplied as a default. }
    property IsDefault: Boolean read GetIsDefault;
    { The xml:lang in effect. }
    function XmlLang: string; virtual;
    function LineNumber: Integer;
    function LinePosition: Integer;
    property ReadState: TXmlReadState read FState;
    property NeedsInput: Boolean read FNeedsInput;
  end;

  { The reader ReadSubtree gives. }
  TXmlSubtreeReader = class(TXmlReader)
  private
    FParent: TXmlReader;
    FStartDepth: Integer;
    FStarted, FEnded: Boolean;
  protected
    function PullEvent(out Event: TXmlEvent): TXmlPullResult; override;
  public
    constructor Create(Parent: TXmlReader);
    function LookupNamespace(const APrefix: string): string; override;
    function XmlLang: string; override;
  end;

implementation

const
  SourceChunk = 64 * 1024;

constructor TXmlReader.CreateBare;
begin
  inherited Create;
  FAttributeIndex := -1;
  FScope := TXmlNamespaceScope.Create;
end;

constructor TXmlReader.CreateFromString(const Text: RawByteString);
begin
  CreateFromString(Text, DefaultXmlParserOptions);
end;

constructor TXmlReader.CreateFromString(const Text: RawByteString; const Options: TXmlParserOptions);
begin
  CreateBare;
  FParser := TXmlParser.Create(Options);
  FParser.FeedBytes(Text);
  FParser.FinishInput;
end;

constructor TXmlReader.CreateFromStream(Stream: TStream; OwnsStream: Boolean; const Options: TXmlParserOptions);
begin
  CreateBare;
  FParser := TXmlParser.Create(Options);
  FSource := Stream;
  FOwnsSource := OwnsStream;
end;

constructor TXmlReader.CreateFromFile(const FileName: string; const Options: TXmlParserOptions);
var
  FileOptions: TXmlParserOptions;
  Stream: TFileStream;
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
  CreateFromStream(Stream, True, FileOptions);
end;

constructor TXmlReader.CreatePush(const Options: TXmlParserOptions);
begin
  CreateBare;
  FParser := TXmlParser.Create(Options);
  FPushed := True;
end;

destructor TXmlReader.Destroy;
begin
  FParser.Free;
  if FOwnsSource then
    FSource.Free;
  FScope.Free;
  inherited Destroy;
end;

procedure TXmlReader.Feed(Data: PByte; Count: Integer);
begin
  if FParser <> nil then
    FParser.Feed(Data, Count);
end;

procedure TXmlReader.FeedBytes(const Bytes: RawByteString);
begin
  if FParser <> nil then
    FParser.FeedBytes(Bytes);
end;

procedure TXmlReader.FinishInput;
begin
  if FParser <> nil then
    FParser.FinishInput;
end;

function TXmlReader.Dtd: TXmlDtd;
begin
  if FParser <> nil then
    Result := FParser.Dtd
  else
    Result := nil;
end;

function TXmlReader.FeedFromSource: Boolean;
var
  Buffer: array of Byte;
  Count: Integer;
begin
  if (FSource = nil) or FSourceEnded then
    Exit(False);
  Buffer := nil;
  SetLength(Buffer, SourceChunk);
  Count := FSource.Read(Buffer[0], SourceChunk);
  if Count > 0 then
    FParser.Feed(@Buffer[0], Count)
  else
  begin
    FSourceEnded := True;
    FParser.FinishInput;
  end;
  Result := True;
end;

function TXmlReader.PullEvent(out Event: TXmlEvent): TXmlPullResult;
begin
  while True do
    case FParser.NextEvent(Event) of
      srEvent: Exit(prEvent);
      srEnd: Exit(prEnd);
      srNeedInput:
        if not FeedFromSource then
          Exit(prNeedInput);
    end;
end;

procedure TXmlReader.Enter(const Event: TXmlEvent);
var
  Index: Integer;
  Language: string;
begin
  if FPopPending then
  begin
    FScope.PopElement;
    if Length(FLanguages) > 0 then
      SetLength(FLanguages, Length(FLanguages) - 1);
    FPopPending := False;
  end;
  FEvent := Event;
  FAttributeIndex := -1;
  case Event.Kind of
    xevStartElement:
      begin
        FScope.PushElement;
        if Length(FLanguages) > 0 then
          Language := FLanguages[High(FLanguages)]
        else
          Language := '';
        for Index := 0 to Event.AttributeCount - 1 do
        begin
          if Event.Attributes[Index].IsNamespaceDeclaration then
          begin
            if Event.Attributes[Index].QualifiedName = 'xmlns' then
              FScope.Declare('', Event.Attributes[Index].Value)
            else
              FScope.Declare(Event.Attributes[Index].LocalName, Event.Attributes[Index].Value);
          end;
          if Event.Attributes[Index].QualifiedName = 'xml:lang' then
            Language := Event.Attributes[Index].Value;
        end;
        SetLength(FLanguages, Length(FLanguages) + 1);
        FLanguages[High(FLanguages)] := Language;
        FPopPending := Event.IsEmptyElement;
      end;
    xevEndElement:
      FPopPending := True;
  end;
end;

function TXmlReader.Read: Boolean;
var
  Event: TXmlEvent;
begin
  FNeedsInput := False;
  if FState in [rsEndOfFile, rsError] then
    Exit(False);
  try
    repeat
      case PullEvent(Event) of
        prNeedInput:
          begin
            FNeedsInput := True;
            Exit(False);
          end;
        prEnd:
          begin
            FState := rsEndOfFile;
            FEvent.Kind := xevNone;
            Exit(False);
          end;
      end;
    until Event.Kind <> xevEndDocument;
  except
    FState := rsError;
    raise;
  end;
  FState := rsInteractive;
  Enter(Event);
  Result := True;
end;

function TXmlReader.GetNodeType: TXmlNodeKind;
begin
  if FAttributeIndex >= 0 then
    Exit(xnkAttribute);
  case FEvent.Kind of
    xevXmlDeclaration: Result := xnkXmlDeclaration;
    xevDocumentType: Result := xnkDocumentType;
    xevStartElement: Result := xnkElement;
    xevEndElement: Result := xnkEndElement;
    xevText: Result := xnkText;
    xevWhitespace: Result := xnkWhitespace;
    xevCData: Result := xnkCData;
    xevComment: Result := xnkComment;
    xevProcessingInstruction: Result := xnkProcessingInstruction;
    xevSkippedEntity: Result := xnkEntityReference;
  else
    Result := xnkNone;
  end;
end;

function TXmlReader.GetName: string;
begin
  if FAttributeIndex >= 0 then
    Exit(FEvent.Attributes[FAttributeIndex].QualifiedName);
  case FEvent.Kind of
    xevText: Result := '#text';
    xevWhitespace: Result := '#whitespace';
    xevCData: Result := '#cdata-section';
    xevComment: Result := '#comment';
    xevXmlDeclaration: Result := 'xml';
  else
    Result := FEvent.Name;
  end;
end;

function TXmlReader.GetLocalName: string;
begin
  if FAttributeIndex >= 0 then
    Exit(FEvent.Attributes[FAttributeIndex].LocalName);
  if FEvent.Kind in [xevStartElement, xevEndElement] then
    Result := FEvent.LocalName
  else
    Result := GetName;
end;

function TXmlReader.GetPrefix: string;
begin
  if FAttributeIndex >= 0 then
    Exit(FEvent.Attributes[FAttributeIndex].Prefix);
  Result := FEvent.Prefix;
end;

function TXmlReader.GetNamespaceUri: string;
begin
  if FAttributeIndex >= 0 then
    Exit(FEvent.Attributes[FAttributeIndex].NamespaceUri);
  Result := FEvent.NamespaceUri;
end;

function TXmlReader.GetValue: string;
begin
  if FAttributeIndex >= 0 then
    Exit(FEvent.Attributes[FAttributeIndex].Value);
  case FEvent.Kind of
    xevDocumentType: Result := FEvent.InternalSubset;
    xevXmlDeclaration:
      begin
        Result := 'version="' + FEvent.Version + '"';
        if FEvent.Encoding <> '' then
          Result := Result + ' encoding="' + FEvent.Encoding + '"';
        if FEvent.Standalone <> '' then
          Result := Result + ' standalone="' + FEvent.Standalone + '"';
      end;
  else
    Result := FEvent.Value;
  end;
end;

function TXmlReader.HasValue: Boolean;
begin
  Result := (FAttributeIndex >= 0) or (FEvent.Kind in [xevText, xevWhitespace, xevCData, xevComment,
    xevProcessingInstruction, xevDocumentType, xevXmlDeclaration]);
end;

function TXmlReader.GetDepth: Integer;
begin
  Result := FEvent.Depth;
  if FAttributeIndex >= 0 then
    Inc(Result);
end;

function TXmlReader.IsEmptyElement: Boolean;
begin
  Result := (FAttributeIndex < 0) and (FEvent.Kind = xevStartElement) and FEvent.IsEmptyElement;
end;

function TXmlReader.GetIsDefault: Boolean;
begin
  Result := (FAttributeIndex >= 0) and not FEvent.Attributes[FAttributeIndex].Specified;
end;

function TXmlReader.AttributeCount: Integer;
begin
  if FEvent.Kind = xevStartElement then
    Result := FEvent.AttributeCount
  else
    Result := 0;
end;

function TXmlReader.GetAttribute(Index: Integer): string;
begin
  if (Index >= 0) and (Index < AttributeCount) then
    Result := FEvent.Attributes[Index].Value
  else
    Result := '';
end;

function TXmlReader.GetAttribute(const QualifiedName: string): string;
var
  Index: Integer;
begin
  Index := -1;
  if FEvent.Kind = xevStartElement then
    Index := FindEventAttribute(FEvent, QualifiedName);
  if Index >= 0 then
    Result := FEvent.Attributes[Index].Value
  else
    Result := '';
end;

function TXmlReader.GetAttributeNS(const ALocalName, ANamespaceUri: string): string;
var
  Index: Integer;
begin
  Index := -1;
  if FEvent.Kind = xevStartElement then
    Index := FindEventAttributeNS(FEvent, ANamespaceUri, ALocalName);
  if Index >= 0 then
    Result := FEvent.Attributes[Index].Value
  else
    Result := '';
end;

function TXmlReader.HasAttribute(const QualifiedName: string): Boolean;
begin
  Result := (FEvent.Kind = xevStartElement) and (FindEventAttribute(FEvent, QualifiedName) >= 0);
end;

function TXmlReader.MoveToAttribute(Index: Integer): Boolean;
begin
  Result := (Index >= 0) and (Index < AttributeCount);
  if Result then
    FAttributeIndex := Index;
end;

function TXmlReader.MoveToAttribute(const QualifiedName: string): Boolean;
begin
  if FEvent.Kind <> xevStartElement then
    Exit(False);
  Result := MoveToAttribute(FindEventAttribute(FEvent, QualifiedName));
end;

function TXmlReader.MoveToAttributeNS(const ALocalName, ANamespaceUri: string): Boolean;
begin
  if FEvent.Kind <> xevStartElement then
    Exit(False);
  Result := MoveToAttribute(FindEventAttributeNS(FEvent, ANamespaceUri, ALocalName));
end;

function TXmlReader.MoveToFirstAttribute: Boolean;
begin
  Result := MoveToAttribute(0);
end;

function TXmlReader.MoveToNextAttribute: Boolean;
begin
  if FEvent.Kind <> xevStartElement then
    Exit(False);
  if FAttributeIndex < 0 then
    Exit(MoveToFirstAttribute);
  Result := MoveToAttribute(FAttributeIndex + 1);
end;

function TXmlReader.MoveToElement: Boolean;
begin
  Result := FAttributeIndex >= 0;
  FAttributeIndex := -1;
end;

function TXmlReader.LookupNamespace(const APrefix: string): string;
begin
  if not FScope.Lookup(APrefix, Result) then
    Result := '';
end;

function TXmlReader.XmlLang: string;
begin
  if Length(FLanguages) > 0 then
    Result := FLanguages[High(FLanguages)]
  else
    Result := '';
end;

function TXmlReader.LineNumber: Integer;
begin
  Result := FEvent.Line;
end;

function TXmlReader.LinePosition: Integer;
begin
  Result := FEvent.Column;
end;

function TXmlReader.Skip: Boolean;
var
  StartDepth: Integer;
begin
  MoveToElement;
  if (FEvent.Kind = xevStartElement) and not FEvent.IsEmptyElement then
  begin
    StartDepth := FEvent.Depth;
    repeat
      if not Read then
        Exit(False);
    until (FEvent.Kind = xevEndElement) and (FEvent.Depth = StartDepth);
  end;
  Result := Read;
end;

function TXmlReader.ReadSubtree: TXmlReader;
begin
  MoveToElement;
  if FEvent.Kind <> xevStartElement then
    raise EXmlError.CreateKind(xeUsage, 'ReadSubtree needs the reader on an element');
  Result := TXmlSubtreeReader.Create(Self);
end;

function StartTagMarkup(const Event: TXmlEvent): string;
var
  Index: Integer;
begin
  Result := '<' + Event.Name;
  for Index := 0 to Event.AttributeCount - 1 do
    if Event.Attributes[Index].Specified then
      Result := Result + ' ' + Event.Attributes[Index].QualifiedName + '="' +
        EscapeXmlAttribute(Event.Attributes[Index].Value) + '"';
  if Event.IsEmptyElement then
    Result := Result + '/>'
  else
    Result := Result + '>';
end;

function EventMarkup(const Event: TXmlEvent): string;
begin
  case Event.Kind of
    xevStartElement: Result := StartTagMarkup(Event);
    xevEndElement: Result := '</' + Event.Name + '>';
    xevText, xevWhitespace: Result := EscapeXmlText(Event.Value);
    xevCData: Result := '<![CDATA[' + Event.Value + ']]>';
    xevComment: Result := '<!--' + Event.Value + '-->';
    xevProcessingInstruction:
      if Event.Value = '' then
        Result := '<?' + Event.Name + '?>'
      else
        Result := '<?' + Event.Name + ' ' + Event.Value + '?>';
    xevSkippedEntity: Result := '&' + Event.Name + ';';
  else
    Result := '';
  end;
end;

function TXmlReader.SubtreeMarkup(Outer: Boolean): string;
var
  Buffer: TXmlTextBuffer;
  StartDepth: Integer;
begin
  MoveToElement;
  Buffer.Clear;
  case FEvent.Kind of
    xevStartElement:
      begin
        if Outer then
          Buffer.Append(StartTagMarkup(FEvent));
        if not FEvent.IsEmptyElement then
        begin
          StartDepth := FEvent.Depth;
          while Read do
          begin
            if (FEvent.Kind = xevEndElement) and (FEvent.Depth = StartDepth) then
              Break;
            Buffer.Append(EventMarkup(FEvent));
          end;
          if Outer then
            Buffer.Append(EventMarkup(FEvent));
        end;
      end;
  else
    if Outer then
      Buffer.Append(EventMarkup(FEvent));
  end;
  Result := Buffer.ToString;
end;

function TXmlReader.ReadInnerXml: string;
begin
  Result := SubtreeMarkup(False);
end;

function TXmlReader.ReadOuterXml: string;
begin
  Result := SubtreeMarkup(True);
end;

function TXmlReader.ReadString: string;
var
  Buffer: TXmlTextBuffer;
  StartDepth: Integer;
begin
  MoveToElement;
  if FEvent.Kind in [xevText, xevWhitespace, xevCData] then
    Exit(FEvent.Value);
  if (FEvent.Kind <> xevStartElement) or FEvent.IsEmptyElement then
    Exit('');
  Buffer.Clear;
  StartDepth := FEvent.Depth;
  while Read do
  begin
    if (FEvent.Kind = xevEndElement) and (FEvent.Depth = StartDepth) then
      Break;
    if FEvent.Kind in [xevText, xevWhitespace, xevCData] then
      Buffer.Append(FEvent.Value);
  end;
  Result := Buffer.ToString;
end;

{ TXmlSubtreeReader }

constructor TXmlSubtreeReader.Create(Parent: TXmlReader);
begin
  CreateBare;
  FParent := Parent;
  FStartDepth := Parent.FEvent.Depth;
end;

function TXmlSubtreeReader.PullEvent(out Event: TXmlEvent): TXmlPullResult;
begin
  if FEnded then
    Exit(prEnd);
  if not FStarted then
  begin
    FStarted := True;
    Event := FParent.FEvent;
  end
  else if not FParent.Read then
  begin
    if FParent.NeedsInput then
      Exit(prNeedInput);
    FEnded := True;
    Exit(prEnd);
  end
  else
    Event := FParent.FEvent;
  if ((Event.Kind = xevEndElement) and (Event.Depth = FStartDepth)) or
    ((Event.Kind = xevStartElement) and Event.IsEmptyElement and (Event.Depth = FStartDepth)) then
    FEnded := True;
  Dec(Event.Depth, FStartDepth);
  Result := prEvent;
end;

function TXmlSubtreeReader.LookupNamespace(const APrefix: string): string;
begin
  Result := FParent.LookupNamespace(APrefix);
end;

function TXmlSubtreeReader.XmlLang: string;
begin
  Result := FParent.XmlLang;
end;

end.
