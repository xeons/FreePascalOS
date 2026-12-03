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
  The document parser: the one core under the pull reader, the SAX
  interface and the DOM builder. It turns the tokenizer's tokens into
  events (Xml.Events), doing what XML 1.0 and Namespaces in XML 1.0
  ask of a conforming processor:

  - the document's structure: an XML declaration only at the very
    start, one document type declaration before the root, one root,
    nothing but comments, PIs and white space around it, end tags that
    match and elements that begin and end in the same entity;
  - the DTD (Xml.DtdParser): the internal subset, and the external
    subset when a resolver lets it be read;
  - entity references: the predefined ones, character references and
    declared entities expanded (internal ones always, external ones
    through the resolver; one not read is reported as skipped), with
    recursion refused and every expansion counted against the limits;
  - attributes: values normalized for their declared type, defaults
    added, duplicates refused;
  - namespaces: declarations in scope, prefixes resolved and the rules
    for xml and xmlns kept;
  - validation against the DTD when asked (Xml.Validation).

  Input is pushed in: Feed hands it bytes as they arrive and
  FinishInput says there are no more; NextEvent then gives the next
  event, says it needs more input, or that the document ended. A
  document that is not well-formed raises EXmlError with its line and
  column, and every later call raises it again.
}
unit Xml.Parser;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Xml.Errors,
  Xml.Characters,
  Xml.NameMaps,
  Xml.Encodings,
  Xml.Input,
  Xml.Tokenizer,
  Xml.Dtd,
  Xml.DtdParser,
  Xml.Options,
  Xml.Resolvers,
  Xml.Events,
  Xml.Namespaces,
  Xml.ParserContext,
  Xml.Validation;

type
  TXmlStepResult = (srEvent, srNeedInput, srEnd);

  TXmlParserState = (psStart, psProlog, psContent, psEpilog, psDone, psFailed);

  TXmlOpenElement = record
    QualifiedName: string;
    { The input frames open when the start tag was read. }
    FrameCount: Integer;
    Declaration: TXmlElementDeclaration;
  end;

  TXmlParser = class
  private
    FContext: TXmlParserContext;
    FTokenizer: TXmlTokenizer;
    FToken: TXmlToken;
    FDocumentFrame: TXmlInputFrame;
    FState: TXmlParserState;
    FOpen: array of TXmlOpenElement;
    FDepth: Integer;
    FScope: TXmlNamespaceScope;
    FValidator: TXmlValidator;
    FQueue: array of TXmlEvent;
    FQueueHead, FQueueCount: Integer;
    FText: TXmlTextBuffer;
    FHasText, FTextHasReference: Boolean;
    FTextLine, FTextColumn: Integer;
    FSeenDoctype: Boolean;
    FFailureKind: TXmlErrorKind;
    FFailureReason, FFailureSystemId: string;
    FFailureLine, FFailureColumn: Integer;
    FXmlVersion, FXmlEncoding, FXmlStandalone: string;
    function NewEvent(Kind: TXmlEventKind): Integer;
    procedure Fail(Kind: TXmlErrorKind; const Reason: string);
    procedure TakeDecodedText;
    procedure FlushText;
    procedure AppendText(const Text: string; IsReference: Boolean);
    procedure ProcessToken(Kind: TXmlTokenKind);
    procedure ProcessXmlDeclaration;
    procedure ProcessDocumentType;
    procedure ProcessStartTag;
    procedure ProcessEndTag;
    procedure ProcessEntityReference;
    procedure ProcessEndOfFrame;
    procedure ResolveNamespaces(var Event: TXmlEvent);
    function CurrentDeclaration: TXmlElementDeclaration;
  public
    constructor Create(const Options: TXmlParserOptions);
    destructor Destroy; override;
    procedure Feed(Data: PByte; Count: Integer);
    procedure FeedBytes(const Bytes: RawByteString);
    { No more input will come. }
    procedure FinishInput;
    { The next event, or why there is none. }
    function NextEvent(out Event: TXmlEvent): TXmlStepResult;
    { Hands the DTD over (the caller frees it then). }
    function TakeDtd: TXmlDtd;
    function Dtd: TXmlDtd;
    { Validity errors collected (TXmlParserOptions.CollectValidityErrors). }
    function Diagnostics: TXmlDiagnostics;
    function Options: TXmlParserOptions;
    { The open elements. }
    property Depth: Integer read FDepth;
    property State: TXmlParserState read FState;
    { The XML declaration's values ('' when there was none). }
    property XmlVersion: string read FXmlVersion;
    property XmlEncoding: string read FXmlEncoding;
    property XmlStandalone: string read FXmlStandalone;
  end;

implementation

constructor TXmlParser.Create(const Options: TXmlParserOptions);
begin
  inherited Create;
  FContext := TXmlParserContext.Create(Options);
  FDocumentFrame := TXmlInputFrame.Create(fkDocument, '', False);
  FDocumentFrame.IsExternal := True;
  FDocumentFrame.BaseUri := Options.BaseUri;
  FDocumentFrame.Decoder := TXmlByteDecoder.Create(Options.ForcedEncoding);
  FContext.Stack.Push(FDocumentFrame);
  FTokenizer := TXmlTokenizer.Create(FContext.Stack, Options.Limits);
  if Options.Namespaces then
    FScope := TXmlNamespaceScope.Create;
  if Options.Validate then
    FValidator := TXmlValidator.Create(FContext);
  FText.Clear;
  FState := psStart;
end;

destructor TXmlParser.Destroy;
begin
  FValidator.Free;
  FScope.Free;
  FTokenizer.Free;
  FContext.Free;
  inherited Destroy;
end;

function TXmlParser.Dtd: TXmlDtd;
begin
  Result := FContext.Dtd;
end;

function TXmlParser.TakeDtd: TXmlDtd;
begin
  Result := FContext.TakeDtd;
end;

function TXmlParser.Diagnostics: TXmlDiagnostics;
begin
  Result := FContext.Diagnostics;
end;

function TXmlParser.Options: TXmlParserOptions;
begin
  Result := FContext.Options;
end;

procedure TXmlParser.Fail(Kind: TXmlErrorKind; const Reason: string);
var
  Frame: TXmlInputFrame;
  SystemId: string;
begin
  { At the token that is wrong, when it was read from real text (inside
    an internal entity's text: at the reference, the stack's place). }
  Frame := FContext.Stack.PositionFrame;
  if (Frame = FContext.Stack.Top) and (FToken.Line > 0) then
  begin
    if Frame.Kind = fkDocument then
      SystemId := ''
    else
      SystemId := Frame.SystemId;
    raise EXmlError.CreateAt(Kind, Reason, FToken.Line, FToken.Column, SystemId);
  end;
  FContext.Fail(Kind, Reason);
end;

procedure TXmlParser.TakeDecodedText;
begin
  FDocumentFrame.AppendText(FDocumentFrame.Decoder.TakeText);
end;

procedure TXmlParser.Feed(Data: PByte; Count: Integer);
begin
  if FDocumentFrame.Complete or (Count <= 0) then
    Exit;
  FDocumentFrame.Decoder.Feed(Data, Count);
  TakeDecodedText;
end;

procedure TXmlParser.FeedBytes(const Bytes: RawByteString);
begin
  if Bytes <> '' then
    Feed(PByte(PChar(Bytes)), Length(Bytes));
end;

procedure TXmlParser.FinishInput;
begin
  if FDocumentFrame.Complete then
    Exit;
  FDocumentFrame.Decoder.Finish;
  TakeDecodedText;
  { After bytes that went wrong the frame stays open: the error is
    raised where the text ends. }
  if not FDocumentFrame.Decoder.Failed then
    FDocumentFrame.Complete := True;
end;

function TXmlParser.NewEvent(Kind: TXmlEventKind): Integer;
begin
  if FQueueHead = FQueueCount then
  begin
    FQueueHead := 0;
    FQueueCount := 0;
  end;
  if FQueueCount = Length(FQueue) then
    SetLength(FQueue, FQueueCount * 2 + 4);
  Result := FQueueCount;
  Inc(FQueueCount);
  FQueue[Result].Kind := Kind;
  FQueue[Result].Name := '';
  FQueue[Result].LocalName := '';
  FQueue[Result].Prefix := '';
  FQueue[Result].NamespaceUri := '';
  FQueue[Result].Value := '';
  FQueue[Result].Attributes := nil;
  FQueue[Result].AttributeCount := 0;
  FQueue[Result].IsEmptyElement := False;
  FQueue[Result].Depth := FDepth;
  FQueue[Result].Line := FToken.Line;
  FQueue[Result].Column := FToken.Column;
  FQueue[Result].Version := '';
  FQueue[Result].Encoding := '';
  FQueue[Result].Standalone := '';
  FQueue[Result].PublicId := '';
  FQueue[Result].SystemId := '';
  FQueue[Result].InternalSubset := '';
end;

function TXmlParser.NextEvent(out Event: TXmlEvent): TXmlStepResult;
begin
  if FState = psFailed then
    raise EXmlError.CreateAt(FFailureKind, FFailureReason, FFailureLine, FFailureColumn, FFailureSystemId);
  try
    while FQueueHead = FQueueCount do
    begin
      if FState = psDone then
        Exit(srEnd);
      FTokenizer.AllowXmlDeclaration := FState = psStart;
      if FContext.Stack.Top = FDocumentFrame then
        FDocumentFrame.Compact;
      FToken.Kind := tkNone;
      FToken.Line := FDocumentFrame.Line;
      FToken.Column := FDocumentFrame.Column;
      case FTokenizer.Next(FToken) of
        tkNeedMoreInput:
          begin
            if FDocumentFrame.Decoder.Failed then
              Fail(xeEncoding, FDocumentFrame.Decoder.FailureMessage);
            Exit(srNeedInput);
          end;
      else
        ProcessToken(FToken.Kind);
      end;
    end;
  except
    on Error: EXmlError do
    begin
      FState := psFailed;
      FFailureKind := Error.Kind;
      FFailureReason := Error.Reason;
      FFailureLine := Error.Line;
      FFailureColumn := Error.Column;
      FFailureSystemId := Error.SystemId;
      raise;
    end;
  end;
  Event := FQueue[FQueueHead];
  FQueue[FQueueHead].Attributes := nil;
  Inc(FQueueHead);
  Result := srEvent;
end;

function TXmlParser.CurrentDeclaration: TXmlElementDeclaration;
begin
  if FDepth = 0 then
    Result := nil
  else
    Result := FOpen[FDepth - 1].Declaration;
end;

procedure TXmlParser.AppendText(const Text: string; IsReference: Boolean);
begin
  if not FHasText then
  begin
    FHasText := True;
    FTextHasReference := False;
    FTextLine := FToken.Line;
    FTextColumn := FToken.Column;
    FText.Clear;
  end;
  if IsReference then
    FTextHasReference := True;
  FText.Append(Text);
  if FText.Length > FContext.Options.Limits.MaximumTextLength then
    Fail(xeLimit, 'a text node is longer than ' + IntToStr(FContext.Options.Limits.MaximumTextLength) + ' bytes');
end;

procedure TXmlParser.FlushText;
var
  Index: Integer;
  Text: string;
  WhitespaceOnly: Boolean;
  Declaration: TXmlElementDeclaration;
begin
  if not FHasText then
    Exit;
  FHasText := False;
  Text := FText.ToString;
  FText.Clear;
  if Text = '' then
    Exit;
  WhitespaceOnly := not FTextHasReference and IsAllWhitespace(Text);
  if FValidator <> nil then
    FValidator.CharacterData(WhitespaceOnly, False);
  Declaration := CurrentDeclaration;
  if WhitespaceOnly and (Declaration <> nil) and (Declaration.ContentType = ctChildren) then
    Index := NewEvent(xevWhitespace)
  else
    Index := NewEvent(xevText);
  FQueue[Index].Value := Text;
  FQueue[Index].Line := FTextLine;
  FQueue[Index].Column := FTextColumn;
end;

procedure TXmlParser.ProcessToken(Kind: TXmlTokenKind);
var
  Index: Integer;
begin
  case Kind of
    tkXmlDeclaration:
      ProcessXmlDeclaration;
    tkDocumentType:
      ProcessDocumentType;
    tkStartTag:
      ProcessStartTag;
    tkEndTag:
      ProcessEndTag;
    tkText:
      if FState = psContent then
        AppendText(FToken.Text, False)
      else
      begin
        if not IsAllWhitespace(FToken.Text) then
        begin
          { Placed at the first character that is not white space. }
          Index := 1;
          while IsXmlWhitespace(FToken.Text[Index]) do
            Inc(Index);
          AdvancePosition(FToken.Text, 1, Index, FToken.Line, FToken.Column);
          if FState = psEpilog then
            Fail(xeNotWellFormed, 'text is not allowed after the root element')
          else
            Fail(xeNotWellFormed, 'text is not allowed before the root element');
        end;
        if FState = psStart then
          FState := psProlog;
      end;
    tkCharacterReference:
      begin
        if FState <> psContent then
          Fail(xeNotWellFormed, 'a character reference is not allowed outside the root element');
        AppendText(EncodeUtf8(FToken.CodePoint), True);
      end;
    tkEntityReference:
      begin
        if FState <> psContent then
          Fail(xeNotWellFormed, 'an entity reference is not allowed outside the root element');
        ProcessEntityReference;
      end;
    tkCData:
      begin
        if FState <> psContent then
          Fail(xeNotWellFormed, 'a CDATA section is not allowed outside the root element');
        FlushText;
        if FValidator <> nil then
          FValidator.CharacterData(IsAllWhitespace(FToken.Text), True);
        Index := NewEvent(xevCData);
        FQueue[Index].Value := FToken.Text;
      end;
    tkComment:
      begin
        FlushText;
        if (FValidator <> nil) and (FState = psContent) then
          FValidator.Markup;
        if FState = psStart then
          FState := psProlog;
        Index := NewEvent(xevComment);
        FQueue[Index].Value := FToken.Text;
      end;
    tkProcessingInstruction:
      begin
        FlushText;
        if FContext.Options.Namespaces and (Pos(':', FToken.Name) > 0) then
          Fail(xeNamespace, 'the processing instruction target "' + FToken.Name + '" contains a colon');
        if (FValidator <> nil) and (FState = psContent) then
          FValidator.Markup;
        if FState = psStart then
          FState := psProlog;
        Index := NewEvent(xevProcessingInstruction);
        FQueue[Index].Name := FToken.Name;
        FQueue[Index].LocalName := FToken.Name;
        FQueue[Index].Value := FToken.Text;
      end;
    tkEndOfFrame:
      ProcessEndOfFrame;
  end;
end;

procedure TXmlParser.ProcessXmlDeclaration;
var
  Index: Integer;
begin
  FState := psProlog;
  FXmlVersion := FToken.Declaration.Version;
  FXmlEncoding := FToken.Declaration.Encoding;
  FXmlStandalone := FToken.Declaration.Standalone;
  FContext.Standalone := FXmlStandalone = 'yes';
  FContext.DocumentVersion := FXmlVersion;
  Index := NewEvent(xevXmlDeclaration);
  FQueue[Index].Version := FXmlVersion;
  FQueue[Index].Encoding := FXmlEncoding;
  FQueue[Index].Standalone := FXmlStandalone;
end;

procedure TXmlParser.ProcessDocumentType;
var
  NewDtd: TXmlDtd;
  DtdParser: TXmlDtdParser;
  Text, Uri: string;
  Index: Integer;
begin
  if FState in [psContent, psEpilog] then
    Fail(xeNotWellFormed, 'the document type declaration must come before the root element');
  if FSeenDoctype then
    Fail(xeNotWellFormed, 'a document has one document type declaration');
  FSeenDoctype := True;
  FState := psProlog;
  if FContext.Options.Namespaces and not IsValidQName(FToken.Name) then
    Fail(xeNamespace, 'the document type name "' + FToken.Name + '" is not a qualified name');
  NewDtd := TXmlDtd.Create;
  NewDtd.Name := FToken.Name;
  NewDtd.PublicId := FToken.PublicId;
  NewDtd.SystemId := FToken.SystemId;
  NewDtd.HasInternalSubset := FToken.HasInternalSubset;
  NewDtd.InternalSubset := FToken.InternalSubset;
  FContext.SetDtd(NewDtd);
  DtdParser := TXmlDtdParser.Create(FContext, NewDtd);
  try
    if FToken.HasInternalSubset then
      DtdParser.ParseInternalSubset(FToken.InternalSubset, FToken.SubsetLine, FToken.SubsetColumn);
    if FToken.HasExternalId and (FToken.SystemId <> '') then
      if FContext.LoadExternalText(xrExternalSubset, FToken.PublicId, FToken.SystemId, FContext.CurrentBaseUri,
        Text, Uri) then
      begin
        DtdParser.ParseExternalSubset(Text, Uri);
        NewDtd.ExternalSubsetRead := True;
      end;
    DtdParser.FinishValidation;
  finally
    DtdParser.Free;
  end;
  Index := NewEvent(xevDocumentType);
  FQueue[Index].Name := FToken.Name;
  FQueue[Index].LocalName := FToken.Name;
  FQueue[Index].PublicId := FToken.PublicId;
  FQueue[Index].SystemId := FToken.SystemId;
  FQueue[Index].InternalSubset := FToken.InternalSubset;
end;

procedure TXmlParser.ResolveNamespaces(var Event: TXmlEvent);
var
  Index, Other: Integer;
  Prefix, LocalName, Uri: string;
  Map: TXmlNameMap;
  Key: string;
  Attribute: ^TXmlAttributeData;
begin
  FScope.PushElement;
  { The declarations first: they apply to the element's own name and
    attributes. }
  for Index := 0 to Event.AttributeCount - 1 do
  begin
    Attribute := @Event.Attributes[Index];
    if Attribute^.QualifiedName = 'xmlns' then
    begin
      Attribute^.IsNamespaceDeclaration := True;
      Attribute^.Prefix := '';
      Attribute^.LocalName := 'xmlns';
      Attribute^.NamespaceUri := XmlnsNamespaceUri;
      if (Attribute^.Value = XmlNamespaceUri) or (Attribute^.Value = XmlnsNamespaceUri) then
        Fail(xeNamespace, 'the namespace "' + Attribute^.Value + '" cannot be the default namespace');
      FScope.Declare('', Attribute^.Value);
    end
    else if Copy(Attribute^.QualifiedName, 1, 6) = 'xmlns:' then
    begin
      Attribute^.IsNamespaceDeclaration := True;
      Attribute^.Prefix := 'xmlns';
      Attribute^.LocalName := Copy(Attribute^.QualifiedName, 7, MaxInt);
      Attribute^.NamespaceUri := XmlnsNamespaceUri;
      if not IsValidNCName(Attribute^.LocalName) then
        Fail(xeNamespace, '"' + Attribute^.QualifiedName + '" does not declare a valid prefix');
      if Attribute^.LocalName = 'xmlns' then
        Fail(xeNamespace, 'the prefix "xmlns" cannot be declared');
      if (Attribute^.LocalName = 'xml') <> (Attribute^.Value = XmlNamespaceUri) then
        Fail(xeNamespace, 'the prefix "xml" is bound to "' + XmlNamespaceUri + '" and nothing else is');
      if Attribute^.Value = XmlnsNamespaceUri then
        Fail(xeNamespace, 'the namespace "' + XmlnsNamespaceUri + '" cannot be bound to a prefix');
      if Attribute^.Value = '' then
        Fail(xeNamespace, 'the prefix "' + Attribute^.LocalName + '" cannot be bound to the empty namespace name');
      FScope.Declare(Attribute^.LocalName, Attribute^.Value);
    end;
  end;
  if not IsValidQName(Event.Name) then
    Fail(xeNamespace, 'the element name "' + Event.Name + '" is not a qualified name');
  SplitQualifiedName(Event.Name, Prefix, LocalName);
  if Prefix = 'xmlns' then
    Fail(xeNamespace, 'an element cannot have the prefix "xmlns"');
  if not FScope.Lookup(Prefix, Uri) then
    Fail(xeNamespace, 'the prefix "' + Prefix + '" of "' + Event.Name + '" is not bound to a namespace');
  Event.Prefix := Prefix;
  Event.LocalName := LocalName;
  Event.NamespaceUri := Uri;
  for Index := 0 to Event.AttributeCount - 1 do
  begin
    Attribute := @Event.Attributes[Index];
    if Attribute^.IsNamespaceDeclaration then
      Continue;
    if not IsValidQName(Attribute^.QualifiedName) then
      Fail(xeNamespace, 'the attribute name "' + Attribute^.QualifiedName + '" is not a qualified name');
    SplitQualifiedName(Attribute^.QualifiedName, Prefix, LocalName);
    Attribute^.Prefix := Prefix;
    Attribute^.LocalName := LocalName;
    if Prefix = '' then
      Attribute^.NamespaceUri := ''
    else
    begin
      if not FScope.Lookup(Prefix, Uri) then
        Fail(xeNamespace, 'the prefix "' + Prefix + '" of the attribute "' + Attribute^.QualifiedName +
          '" is not bound to a namespace');
      Attribute^.NamespaceUri := Uri;
    end;
  end;
  { No two attributes with the same expanded name. }
  if Event.AttributeCount > 8 then
  begin
    Map := TXmlNameMap.Create;
    try
      for Index := 0 to Event.AttributeCount - 1 do
        if Event.Attributes[Index].NamespaceUri <> '' then
        begin
          Key := Event.Attributes[Index].NamespaceUri + #0 + Event.Attributes[Index].LocalName;
          if not Map.Add(Key, nil) then
            Fail(xeNamespace, 'the attribute "' + Event.Attributes[Index].QualifiedName +
              '" is given twice (by namespace and local name)');
        end;
    finally
      Map.Free;
    end;
  end
  else
    for Index := 0 to Event.AttributeCount - 1 do
      if Event.Attributes[Index].NamespaceUri <> '' then
        for Other := 0 to Index - 1 do
          if (Event.Attributes[Other].NamespaceUri = Event.Attributes[Index].NamespaceUri) and
            (Event.Attributes[Other].LocalName = Event.Attributes[Index].LocalName) then
            Fail(xeNamespace, 'the attribute "' + Event.Attributes[Index].QualifiedName +
              '" is given twice (by namespace and local name)');
end;

procedure TXmlParser.ProcessStartTag;
var
  Index, Other, EventIndex, Count: Integer;
  Declaration: TXmlElementDeclaration;
  AttributeDeclaration: TXmlAttributeDeclaration;
  AttributeType: TXmlAttributeType;
  Event: TXmlEvent;
  Map: TXmlNameMap;
  AsCData: string;
begin
  if FState = psEpilog then
    Fail(xeNotWellFormed, 'a document has one root element ("' + FToken.Name + '" comes after it)');
  FState := psContent;
  FlushText;
  if FDepth >= FContext.Options.Limits.MaximumDepth then
    Fail(xeLimit, 'elements nest more than ' + IntToStr(FContext.Options.Limits.MaximumDepth) + ' deep');
  Declaration := nil;
  if FContext.Dtd <> nil then
    Declaration := FContext.Dtd.FindElement(FToken.Name);
  Event.Kind := xevStartElement;
  Event.Name := FToken.Name;
  Event.LocalName := FToken.Name;
  Event.Prefix := '';
  Event.NamespaceUri := '';
  Event.Value := '';
  Event.IsEmptyElement := FToken.SelfClosing;
  Event.Depth := FDepth;
  Event.Line := FToken.Line;
  Event.Column := FToken.Column;
  Count := FToken.AttributeCount;
  Event.Attributes := nil;
  SetLength(Event.Attributes, Count);
  for Index := 0 to Count - 1 do
  begin
    AttributeDeclaration := nil;
    if Declaration <> nil then
      AttributeDeclaration := Declaration.FindAttribute(FToken.Attributes[Index].Name);
    if AttributeDeclaration <> nil then
      AttributeType := AttributeDeclaration.AttributeType
    else
      AttributeType := atCData;
    Event.Attributes[Index].QualifiedName := FToken.Attributes[Index].Name;
    Event.Attributes[Index].LocalName := FToken.Attributes[Index].Name;
    Event.Attributes[Index].Prefix := '';
    Event.Attributes[Index].NamespaceUri := '';
    Event.Attributes[Index].Value := FContext.NormalizeAttributeValue(FToken.Attributes[Index].Value,
      FToken.Attributes[Index].Name, AttributeType, AttributeDeclaration <> nil);
    Event.Attributes[Index].Specified := True;
    Event.Attributes[Index].Declared := AttributeDeclaration <> nil;
    Event.Attributes[Index].AttributeType := AttributeType;
    Event.Attributes[Index].IsNamespaceDeclaration := False;
    Event.Attributes[Index].Line := FToken.Attributes[Index].Line;
    Event.Attributes[Index].Column := FToken.Attributes[Index].Column;
    if (FValidator <> nil) and FContext.Standalone and (AttributeDeclaration <> nil) and
      AttributeDeclaration.DeclaredExternally and (AttributeType <> atCData) then
    begin
      AsCData := FContext.NormalizeAttributeValue(FToken.Attributes[Index].Value, FToken.Attributes[Index].Name,
        atCData, False);
      if AsCData <> Event.Attributes[Index].Value then
        FContext.ValidityErrorAt('the value of "' + FToken.Attributes[Index].Name + '" is normalized by a ' +
          'declaration outside the document, which is standalone', FToken.Attributes[Index].Line,
          FToken.Attributes[Index].Column);
    end;
  end;
  { No attribute twice. }
  if Count > 8 then
  begin
    Map := TXmlNameMap.Create;
    try
      for Index := 0 to Count - 1 do
        if not Map.Add(Event.Attributes[Index].QualifiedName, nil) then
          Fail(xeNotWellFormed, 'the attribute "' + Event.Attributes[Index].QualifiedName + '" is given twice');
    finally
      Map.Free;
    end;
  end
  else
    for Index := 1 to Count - 1 do
      for Other := 0 to Index - 1 do
        if Event.Attributes[Other].QualifiedName = Event.Attributes[Index].QualifiedName then
          Fail(xeNotWellFormed, 'the attribute "' + Event.Attributes[Index].QualifiedName + '" is given twice');
  Event.AttributeCount := Count;
  { Defaults from the DTD. }
  if Declaration <> nil then
    for Index := 0 to Declaration.AttributeCount - 1 do
    begin
      AttributeDeclaration := Declaration.Attributes[Index];
      if not (AttributeDeclaration.DefaultKind in [dkDefault, dkFixed]) then
        Continue;
      if FindEventAttribute(Event, AttributeDeclaration.Name) >= 0 then
        Continue;
      if Count = Length(Event.Attributes) then
        SetLength(Event.Attributes, Count * 2 + 2);
      Event.Attributes[Count].QualifiedName := AttributeDeclaration.Name;
      Event.Attributes[Count].LocalName := AttributeDeclaration.Name;
      Event.Attributes[Count].Prefix := '';
      Event.Attributes[Count].NamespaceUri := '';
      Event.Attributes[Count].Value := AttributeDeclaration.DefaultValue;
      Event.Attributes[Count].Specified := False;
      Event.Attributes[Count].Declared := True;
      Event.Attributes[Count].AttributeType := AttributeDeclaration.AttributeType;
      Event.Attributes[Count].IsNamespaceDeclaration := False;
      Event.Attributes[Count].Line := FToken.Line;
      Event.Attributes[Count].Column := FToken.Column;
      Inc(Count);
      Event.AttributeCount := Count;
    end;
  Event.AttributeCount := Count;
  SetLength(Event.Attributes, Count);
  if FScope <> nil then
    ResolveNamespaces(Event)
  else
    for Index := 0 to Count - 1 do
      Event.Attributes[Index].IsNamespaceDeclaration := (Event.Attributes[Index].QualifiedName = 'xmlns') or
        (Copy(Event.Attributes[Index].QualifiedName, 1, 6) = 'xmlns:');
  if FValidator <> nil then
    FValidator.StartElement(Event);
  EventIndex := NewEvent(xevStartElement);
  FQueue[EventIndex] := Event;
  if FToken.SelfClosing then
  begin
    if FValidator <> nil then
      FValidator.EndElement;
    if FScope <> nil then
      FScope.PopElement;
    if FDepth = 0 then
      FState := psEpilog;
    Exit;
  end;
  if FDepth = Length(FOpen) then
    SetLength(FOpen, FDepth * 2 + 16);
  FOpen[FDepth].QualifiedName := FToken.Name;
  FOpen[FDepth].FrameCount := FContext.Stack.Count;
  FOpen[FDepth].Declaration := Declaration;
  Inc(FDepth);
end;

procedure TXmlParser.ProcessEndTag;
var
  Index: Integer;
  Open: TXmlOpenElement;
  Prefix, LocalName, Uri: string;
begin
  if FDepth = 0 then
    Fail(xeNotWellFormed, 'the end tag "</' + FToken.Name + '>" has no start tag');
  Open := FOpen[FDepth - 1];
  if Open.QualifiedName <> FToken.Name then
    Fail(xeNotWellFormed, 'the end tag "</' + FToken.Name + '>" does not match the start tag "<' +
      Open.QualifiedName + '>"');
  if Open.FrameCount <> FContext.Stack.Count then
    Fail(xeNotWellFormed, 'the element "' + Open.QualifiedName + '" does not begin and end in the same entity');
  FlushText;
  if FValidator <> nil then
    FValidator.EndElement;
  Index := NewEvent(xevEndElement);
  FQueue[Index].Name := FToken.Name;
  if FScope <> nil then
  begin
    SplitQualifiedName(FToken.Name, Prefix, LocalName);
    FScope.Lookup(Prefix, Uri);
    FQueue[Index].Prefix := Prefix;
    FQueue[Index].LocalName := LocalName;
    FQueue[Index].NamespaceUri := Uri;
    FScope.PopElement;
  end
  else
    FQueue[Index].LocalName := FToken.Name;
  Dec(FDepth);
  FQueue[Index].Depth := FDepth;
  FOpen[FDepth].Declaration := nil;
  if FDepth = 0 then
    FState := psEpilog;
end;

procedure TXmlParser.ProcessEntityReference;
var
  Name, Text: string;
  Entity: TXmlEntity;
  Frame: TXmlInputFrame;
  Index: Integer;
begin
  Name := FToken.Name;
  if Name = 'lt' then AppendText('<', True)
  else if Name = 'gt' then AppendText('>', True)
  else if Name = 'amp' then AppendText('&', True)
  else if Name = 'apos' then AppendText('''', True)
  else if Name = 'quot' then AppendText('"', True)
  else
  begin
    Entity := nil;
    if FContext.Dtd <> nil then
      Entity := FContext.Dtd.FindEntity(Name, False);
    if Entity = nil then
    begin
      if FContext.EntitiesMustBeDeclared then
        Fail(xeNotWellFormed, 'the entity "' + Name + '" is not declared');
      FContext.ValidityError('the entity "' + Name + '" is not declared');
      FlushText;
      Index := NewEvent(xevSkippedEntity);
      FQueue[Index].Name := Name;
      Exit;
    end;
    if FContext.Standalone and Entity.DeclaredExternally then
      Fail(xeNotWellFormed, 'the entity "' + Name + '" is declared outside the document, which is standalone');
    if Entity.IsUnparsed then
      Fail(xeNotWellFormed, 'the unparsed entity "' + Name + '" cannot be referred to in content');
    if FValidator <> nil then
      FValidator.EntityReference;
    FContext.CheckEntityCanExpand(Entity);
    Frame := TXmlInputFrame.Create(fkGeneralEntity, '', True);
    if Entity.IsExternal then
    begin
      if not FContext.LoadExternalEntity(Entity) then
      begin
        Frame.Free;
        FlushText;
        Index := NewEvent(xevSkippedEntity);
        FQueue[Index].Name := Name;
        Exit;
      end;
      Text := Entity.LoadedText;
      Frame.IsExternal := True;
      Frame.SystemId := Entity.LoadedUri;
      Frame.BaseUri := Entity.LoadedUri;
    end
    else
      Text := Entity.Value;
    FContext.CountExpansion(Length(Text));
    Frame.Text := Text;
    Frame.EntityName := Name;
    Frame.Entity := Entity;
    Frame.StartDepth := FDepth;
    Entity.InUse := True;
    FContext.Stack.Push(Frame);
  end;
end;

procedure TXmlParser.ProcessEndOfFrame;
var
  Frame: TXmlInputFrame;
  Index: Integer;
begin
  Frame := FContext.Stack.Top;
  if Frame <> FDocumentFrame then
  begin
    if FDepth <> Frame.StartDepth then
      Fail(xeNotWellFormed, 'the elements in the entity "' + Frame.EntityName + '" do not begin and end in it');
    if Frame.Entity <> nil then
      TXmlEntity(Frame.Entity).InUse := False;
    FContext.Stack.Pop;
    Exit;
  end;
  FlushText;
  if FDepth > 0 then
    Fail(xeNotWellFormed, 'the document ends before the end tag of "' + FOpen[FDepth - 1].QualifiedName + '"');
  if FState <> psEpilog then
    Fail(xeNotWellFormed, 'the document has no root element');
  if FValidator <> nil then
    FValidator.EndDocument;
  Index := NewEvent(xevEndDocument);
  FQueue[Index].Depth := 0;
  FState := psDone;
end;

end.
