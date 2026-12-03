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
  What the document parser and the DTD parser share while a document is
  read: the input stack, the options, the DTD, the standalone
  declaration, and the work they both do:

  - entity expansion accounting, against the limits (total size,
    amplification over the document read so far, depth);
  - loading external entities through the resolver: decoded with the
    encoding found in their bytes, their text declaration checked and
    taken off;
  - attribute value normalization (XML 3.3.3): references expanded
    (internal entities only, never one with "<" in its text), white
    space characters made spaces, and for types other than CDATA the
    spaces collapsed;
  - validity errors, raised or collected as the options say.
}
unit Xml.ParserContext;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Xml.Errors,
  Xml.Characters,
  Xml.Encodings,
  Xml.Declarations,
  Xml.Tokenizer,
  Xml.Input,
  Xml.Dtd,
  Xml.Resolvers,
  Xml.Options;

type
  TXmlParserContext = class
  private
    FStack: TXmlInputStack;
    FOptions: TXmlParserOptions;
    FDtd: TXmlDtd;
    FStandalone: Boolean;
    FExpandedBytes: Int64;
    FExternalBytes: Int64;
    FDiagnostics: TXmlDiagnostics;
    FDocumentVersion: string;
    procedure NormalizeInto(var Buffer: TXmlTextBuffer; const Raw: string; Depth: Integer;
      const AttributeName: string);
  public
    constructor Create(const Options: TXmlParserOptions);
    destructor Destroy; override;
    procedure Fail(Kind: TXmlErrorKind; const Reason: string);
    { A validity error: raised, or kept when the options collect them;
      nothing when not validating. }
    procedure ValidityError(const Reason: string);
    procedure ValidityErrorAt(const Reason: string; Line, Column: Integer);
    { Counts Bytes of replacement text an expansion produces. }
    procedure CountExpansion(Bytes: Int64);
    { The entity frames open now. }
    function EntityDepth: Integer;
    { Opens a frame for Entity's replacement text; refuses recursion and
      too deep nesting. }
    procedure CheckEntityCanExpand(Entity: TXmlEntity);
    { An external entity's text, loaded through the resolver (cached on
      the entity); False when no resolver is set or it refused. }
    function LoadExternalEntity(Entity: TXmlEntity): Boolean;
    { An external resource's bytes decoded, its text declaration taken
      off. False when there is no resolver or it refused. }
    function LoadExternalText(Kind: TXmlResourceKind; const PublicId, SystemId, BaseUri: string;
      out Text, ResolvedUri: string): Boolean;
    { The base URI where the input stands now. }
    function CurrentBaseUri: string;
    { Whether every general entity must be declared (XML's well-formedness
      constraint "Entity Declared"): no DTD, standalone, or nothing
      outside the internal subset. }
    function EntitiesMustBeDeclared: Boolean;
    { An attribute value as written (between the quotes) normalized for
      its type. }
    function NormalizeAttributeValue(const Raw, AttributeName: string; AttributeType: TXmlAttributeType;
      Tokenized: Boolean): string;
    procedure SetDtd(Dtd: TXmlDtd);
    { Hands the DTD to the caller (the DOM's document type keeps it). }
    function TakeDtd: TXmlDtd;
    property Stack: TXmlInputStack read FStack;
    property Options: TXmlParserOptions read FOptions;
    property Dtd: TXmlDtd read FDtd;
    property Standalone: Boolean read FStandalone write FStandalone;
    { The document's XML version ('1.0' when it does not say). }
    property DocumentVersion: string read FDocumentVersion write FDocumentVersion;
    property ExpandedBytes: Int64 read FExpandedBytes;
    property Diagnostics: TXmlDiagnostics read FDiagnostics;
  end;

implementation

constructor TXmlParserContext.Create(const Options: TXmlParserOptions);
begin
  inherited Create;
  FOptions := Options;
  FStack := TXmlInputStack.Create;
  FDocumentVersion := '1.0';
end;

destructor TXmlParserContext.Destroy;
begin
  FStack.Free;
  FDtd.Free;
  inherited Destroy;
end;

procedure TXmlParserContext.SetDtd(Dtd: TXmlDtd);
begin
  FDtd.Free;
  FDtd := Dtd;
end;

function TXmlParserContext.TakeDtd: TXmlDtd;
begin
  Result := FDtd;
  FDtd := nil;
end;

procedure TXmlParserContext.Fail(Kind: TXmlErrorKind; const Reason: string);
begin
  FStack.Fail(Kind, Reason);
end;

procedure TXmlParserContext.ValidityError(const Reason: string);
var
  Line, Column: Integer;
  SystemId: string;
begin
  if not FOptions.Validate then
    Exit;
  FStack.GetPosition(Line, Column, SystemId);
  ValidityErrorAt(Reason, Line, Column);
end;

procedure TXmlParserContext.ValidityErrorAt(const Reason: string; Line, Column: Integer);
begin
  if not FOptions.Validate then
    Exit;
  if not FOptions.CollectValidityErrors then
    raise EXmlError.CreateAt(xeInvalid, Reason, Line, Column);
  SetLength(FDiagnostics, Length(FDiagnostics) + 1);
  FDiagnostics[High(FDiagnostics)].Kind := xeInvalid;
  FDiagnostics[High(FDiagnostics)].Line := Line;
  FDiagnostics[High(FDiagnostics)].Column := Column;
  FDiagnostics[High(FDiagnostics)].Message := Reason;
end;

procedure TXmlParserContext.CountExpansion(Bytes: Int64);
var
  Read: Int64;
begin
  Inc(FExpandedBytes, Bytes);
  if FExpandedBytes > FOptions.Limits.MaximumEntityExpansion then
    Fail(xeLimit, 'entity expansion produced more than ' + IntToStr(FOptions.Limits.MaximumEntityExpansion) +
      ' bytes (a document that expands without bound?)');
  if FExpandedBytes > FOptions.Limits.AmplificationThreshold then
  begin
    Read := FExternalBytes;
    if FStack.Count > 0 then
      Inc(Read, FStack[0].Dropped + FStack[0].Position);
    if FExpandedBytes > Read * FOptions.Limits.MaximumAmplification then
      Fail(xeLimit, 'entity expansion grew the document more than ' +
        IntToStr(FOptions.Limits.MaximumAmplification) + ' times (a document that expands without bound?)');
  end;
end;

function TXmlParserContext.EntityDepth: Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to FStack.Count - 1 do
    if FStack[Index].Entity <> nil then
      Inc(Result);
end;

procedure TXmlParserContext.CheckEntityCanExpand(Entity: TXmlEntity);
var
  Name: string;
begin
  if Entity.IsParameter then
    Name := '%' + Entity.Name
  else
    Name := '&' + Entity.Name;
  if Entity.InUse then
    Fail(xeNotWellFormed, 'the entity "' + Entity.Name + '" refers to itself (' + Name + '; inside its own text)');
  if EntityDepth >= FOptions.Limits.MaximumEntityDepth then
    Fail(xeLimit, 'entities nest more than ' + IntToStr(FOptions.Limits.MaximumEntityDepth) + ' deep');
end;

function TXmlParserContext.CurrentBaseUri: string;
var
  Index: Integer;
begin
  for Index := FStack.Count - 1 downto 0 do
    if FStack[Index].IsExternal and (FStack[Index].BaseUri <> '') then
      Exit(FStack[Index].BaseUri);
  Result := FOptions.BaseUri;
end;

function TXmlParserContext.LoadExternalText(Kind: TXmlResourceKind; const PublicId, SystemId, BaseUri: string;
  out Text, ResolvedUri: string): Boolean;
var
  Content: RawByteString;
  Decoder: TXmlByteDecoder;
  Declaration: TXmlDeclaration;
  Consumed, ErrorOffset, Line, Column: Integer;
  Error: string;
begin
  Text := '';
  ResolvedUri := '';
  if not Assigned(FOptions.Resolver) then
    Exit(False);
  if (Kind = xrExternalSubset) and not FOptions.LoadExternalSubset then
    Exit(False);
  if (Kind <> xrExternalSubset) and not FOptions.LoadExternalEntities then
    Exit(False);
  if not FOptions.Resolver(Kind, PublicId, SystemId, BaseUri, Content, ResolvedUri) then
    Exit(False);
  if ResolvedUri = '' then
    ResolvedUri := ResolveXmlUri(BaseUri, SystemId);
  Inc(FExternalBytes, Length(Content));
  Decoder := TXmlByteDecoder.Create;
  try
    Decoder.FeedBytes(Content);
    Decoder.Finish;
    Text := Decoder.TakeText;
    if Decoder.Failed then
    begin
      Line := 1;
      Column := 1;
      AdvancePosition(Text, 1, Length(Text) + 1, Line, Column);
      raise EXmlError.CreateAt(xeEncoding, Decoder.FailureMessage, Line, Column, ResolvedUri);
    end;
  finally
    Decoder.Free;
  end;
  if StartsXmlDeclaration(Text, 1) then
  begin
    if ParseXmlDeclaration(Text, 1, True, Declaration, Consumed, Error, ErrorOffset) <> drComplete then
    begin
      if Error = '' then
        Error := 'the text declaration does not end';
      Line := 1;
      Column := 1;
      AdvancePosition(Text, 1, 1 + ErrorOffset, Line, Column);
      raise EXmlError.CreateAt(xeNotWellFormed, Error, Line, Column, ResolvedUri);
    end;
    { An XML 1.0 document cannot include an entity of a later version. }
    if (Declaration.Version <> '') and (Declaration.Version <> '1.0') and (FDocumentVersion = '1.0') then
      raise EXmlError.CreateAt(xeNotWellFormed, 'an XML ' + FDocumentVersion + ' document cannot include an ' +
        'entity of XML ' + Declaration.Version, 1, 1, ResolvedUri);
    Delete(Text, 1, Consumed);
  end;
  if Length(Text) > FOptions.Limits.MaximumTextLength then
    raise EXmlError.CreateAt(xeLimit, 'an external entity is longer than ' +
      IntToStr(FOptions.Limits.MaximumTextLength) + ' bytes', 0, 0, ResolvedUri);
  Result := True;
end;

function TXmlParserContext.LoadExternalEntity(Entity: TXmlEntity): Boolean;
var
  Kind: TXmlResourceKind;
  Text, Uri: string;
begin
  if Entity.Loaded then
    Exit(True);
  if Entity.IsParameter then
    Kind := xrParameterEntity
  else
    Kind := xrGeneralEntity;
  Result := LoadExternalText(Kind, Entity.PublicId, Entity.SystemId, Entity.BaseUri, Text, Uri);
  if Result then
  begin
    Entity.Loaded := True;
    Entity.LoadedText := Text;
    Entity.LoadedUri := Uri;
  end;
end;

function TXmlParserContext.EntitiesMustBeDeclared: Boolean;
begin
  Result := (FDtd = nil) or FStandalone or ((FDtd.SystemId = '') and not FDtd.HasParameterEntityReferences);
end;

procedure TXmlParserContext.NormalizeInto(var Buffer: TXmlTextBuffer; const Raw: string; Depth: Integer;
  const AttributeName: string);
var
  Index, Close, Value: Integer;
  Name: string;
  Entity: TXmlEntity;
begin
  Index := 1;
  while Index <= Length(Raw) do
  begin
    case Raw[Index] of
      #9, #10, #13:
        begin
          Buffer.AppendChar(' ');
          Inc(Index);
        end;
      '<':
        Fail(xeNotWellFormed, 'the replacement text of an entity in the attribute "' + AttributeName +
          '" contains "<"');
      '&':
        begin
          Close := Index + 1;
          while (Close <= Length(Raw)) and (Raw[Close] <> ';') do
            Inc(Close);
          if Close > Length(Raw) then
            Fail(xeNotWellFormed, 'a reference in the attribute "' + AttributeName + '" does not end with ";"');
          Name := Copy(Raw, Index + 1, Close - Index - 1);
          Index := Close + 1;
          if (Name <> '') and (Name[1] = '#') then
          begin
            Value := DecodeCharacterReference(Copy(Name, 2, MaxInt));
            if Value < 0 then
              Fail(xeNotWellFormed, '"&' + Name + ';" is not a reference to an XML character');
            Buffer.AppendCodePoint(LongWord(Value));
            Continue;
          end;
          if not IsValidName(Name) then
            Fail(xeNotWellFormed, '"&' + Name + ';" is not a reference (write "&amp;" for the character)');
          if Name = 'lt' then Buffer.AppendChar('<')
          else if Name = 'gt' then Buffer.AppendChar('>')
          else if Name = 'amp' then Buffer.AppendChar('&')
          else if Name = 'apos' then Buffer.AppendChar('''')
          else if Name = 'quot' then Buffer.AppendChar('"')
          else
          begin
            if FDtd <> nil then
              Entity := FDtd.FindEntity(Name, False)
            else
              Entity := nil;
            if Entity = nil then
            begin
              if EntitiesMustBeDeclared then
                Fail(xeNotWellFormed, 'the entity "' + Name + '" is not declared');
              ValidityError('the entity "' + Name + '" is not declared');
              Continue;
            end;
            if FStandalone and Entity.DeclaredExternally then
              Fail(xeNotWellFormed, 'the entity "' + Name + '" is declared outside the document, ' +
                'which is standalone');
            if Entity.IsUnparsed then
              Fail(xeNotWellFormed, 'the unparsed entity "' + Name + '" cannot be referred to in an attribute');
            if Entity.IsExternal then
              Fail(xeNotWellFormed, 'the external entity "' + Name + '" cannot be referred to in an attribute');
            if Entity.InUse then
              Fail(xeNotWellFormed, 'the entity "' + Name + '" refers to itself');
            if Depth >= FOptions.Limits.MaximumEntityDepth then
              Fail(xeLimit, 'entities nest more than ' + IntToStr(FOptions.Limits.MaximumEntityDepth) + ' deep');
            CountExpansion(Length(Entity.Value));
            Entity.InUse := True;
            try
              NormalizeInto(Buffer, Entity.Value, Depth + 1, AttributeName);
            finally
              Entity.InUse := False;
            end;
          end;
        end;
    else
      begin
        Close := Index;
        while (Close <= Length(Raw)) and not (Raw[Close] in [#9, #10, #13, '<', '&']) do
          Inc(Close);
        Buffer.Append(@Raw[Index], Close - Index);
        Index := Close;
      end;
    end;
    if Buffer.Length > FOptions.Limits.MaximumTextLength then
      Fail(xeLimit, 'the value of the attribute "' + AttributeName + '" is longer than ' +
        IntToStr(FOptions.Limits.MaximumTextLength) + ' bytes');
  end;
end;

function TXmlParserContext.NormalizeAttributeValue(const Raw, AttributeName: string;
  AttributeType: TXmlAttributeType; Tokenized: Boolean): string;
var
  Buffer: TXmlTextBuffer;
begin
  if (Pos('&', Raw) = 0) and (Pos(#9, Raw) = 0) and (Pos(#10, Raw) = 0) and (Pos(#13, Raw) = 0) then
    Result := Raw
  else
  begin
    Buffer.Clear;
    NormalizeInto(Buffer, Raw, 0, AttributeName);
    Result := Buffer.ToString;
  end;
  if Tokenized and (AttributeType <> atCData) then
    Result := CollapseSpaces(Result);
end;

end.
