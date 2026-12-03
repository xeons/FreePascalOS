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
  The DTD parser: markup declarations of the internal subset, the
  external subset and external parameter entities, into a TXmlDtd.

  It reads the input stack character by character, across the frames
  of parameter entities: a reference between declarations opens the
  entity's text as more declarations; inside a declaration (allowed in
  external text only, a well-formedness error in the internal subset)
  its text is read padded with a space on each side, as XML 4.4.8
  says; inside an entity value literal it is read as it is. A frame
  that ends is closed and reading goes on in the one below, so a
  declaration or a group that does not nest properly within entities
  is a validity error found by comparing the frames where it began and
  ended.

  Conditional sections (INCLUDE and IGNORE, external text only) nest.
  An external parameter entity that is not read (no resolver, or it
  refused) stops entity and attribute-list declarations from being
  processed after it, unless the document is standalone (XML 5.1).

  Validity constraints of declarations are checked here when the parse
  validates: unique element types, one ID and one NOTATION attribute per
  element type, ID defaults, duplicate tokens, default values of their
  type, and at the end the notations that unparsed entities and
  NOTATION attributes name.
}
unit Xml.DtdParser;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Xml.Errors,
  Xml.Characters,
  Xml.Tokenizer,
  Xml.Input,
  Xml.ContentModels,
  Xml.Dtd,
  Xml.Resolvers,
  Xml.ParserContext;

type
  TXmlDtdParser = class
  private
    FContext: TXmlParserContext;
    FDtd: TXmlDtd;
    FBaseIndex: Integer;
    FConditionalDepth: Integer;
    FGroupDepth: Integer;
    function Stack: TXmlInputStack; inline;
    procedure Fail(const Reason: string);
    procedure NamespaceFail(const Reason: string);
    function InExternal: Boolean;
    function Current: Char;
    function Peek(Offset: Integer): Char;
    procedure Advance(Count: Integer);
    function Matches(const Text: string): Boolean;
    function AtRegionEnd: Boolean;
    procedure Expect(const Text, What: string);
    function SkipPlainSpace: Boolean;
    function SkipSpace(InDeclaration: Boolean): Boolean;
    procedure RequireSpace(const What: string);
    procedure ExpandParameterEntity(InDeclaration: Boolean);
    function ReadName(const What: string): string;
    function ReadNmtoken(const What: string): string;
    function ReadKeyword: string;
    function ReadSystemLiteral: string;
    function ReadPublicIdLiteral: string;
    function ReadEntityValue: string;
    function ReadAttributeDefault: string;
    procedure ReadExternalId(out PublicId, SystemId: string; AllowPublicOnly: Boolean; out HasSystemId: Boolean);
    procedure CheckDeclarationEnd(StartSerial: Int64; StartBetween: Boolean);
    procedure ParseDeclarations;
    procedure ParseElementDeclaration;
    function ParseContentParticle: TXmlContentParticle;
    function ParseGroup(OpenSerial: Int64): TXmlContentParticle;
    procedure ParseOccurrence(Particle: TXmlContentParticle);
    procedure ParseAttributeListDeclaration;
    procedure ParseEntityDeclaration;
    procedure ParseNotationDeclaration;
    procedure ParseComment;
    procedure ParseProcessingInstruction;
    procedure ParseConditionalSection;
    procedure SkipIgnoredSection;
    procedure CheckAttributeDefault(Declaration: TXmlAttributeDeclaration);
  public
    constructor Create(Context: TXmlParserContext; Dtd: TXmlDtd);
    { Parses the internal subset (its text, placed at Line and Column of
      the document). }
    procedure ParseInternalSubset(const Text: string; Line, Column: Integer);
    { Parses an external subset's text. }
    procedure ParseExternalSubset(const Text, Uri: string);
    { The validity checks that need the whole DTD. }
    procedure FinishValidation;
  end;

implementation

const
  { Content model groups and conditional sections nest at most this
    deep (they are parsed recursively). }
  MaximumDeclarationNesting = 256;

constructor TXmlDtdParser.Create(Context: TXmlParserContext; Dtd: TXmlDtd);
begin
  inherited Create;
  FContext := Context;
  FDtd := Dtd;
end;

function TXmlDtdParser.Stack: TXmlInputStack;
begin
  Result := FContext.Stack;
end;

procedure TXmlDtdParser.Fail(const Reason: string);
begin
  FContext.Fail(xeNotWellFormed, Reason);
end;

procedure TXmlDtdParser.NamespaceFail(const Reason: string);
begin
  FContext.Fail(xeNamespace, Reason);
end;

function TXmlDtdParser.InExternal: Boolean;
begin
  Result := Stack.InExternalText(FBaseIndex);
end;

{ The character at the position: frames of parameter entities that
  ended are closed first; #0 at the end of the subset. }
function TXmlDtdParser.Current: Char;
var
  Frame: TXmlInputFrame;
begin
  while True do
  begin
    Frame := Stack.Top;
    if not Frame.AtEnd then
      Exit(Frame.Text[Frame.Position]);
    if Stack.Count - 1 <= FBaseIndex then
      Exit(#0);
    if Frame.Entity <> nil then
      TXmlEntity(Frame.Entity).InUse := False;
    Stack.Pop;
  end;
end;

function TXmlDtdParser.Peek(Offset: Integer): Char;
var
  Frame: TXmlInputFrame;
begin
  Current;
  Frame := Stack.Top;
  if Frame.Position + Offset <= Length(Frame.Text) then
    Result := Frame.Text[Frame.Position + Offset]
  else
    Result := #0;
end;

procedure TXmlDtdParser.Advance(Count: Integer);
begin
  Stack.Top.Advance(Count);
end;

function TXmlDtdParser.Matches(const Text: string): Boolean;
var
  Frame: TXmlInputFrame;
begin
  Current;
  Frame := Stack.Top;
  Result := (Frame.Position + Length(Text) - 1 <= Length(Frame.Text)) and
    (CompareByte(Frame.Text[Frame.Position], Text[1], Length(Text)) = 0);
end;

function TXmlDtdParser.AtRegionEnd: Boolean;
begin
  Result := Current = #0;
end;

procedure TXmlDtdParser.Expect(const Text, What: string);
begin
  if not Matches(Text) then
    Fail('"' + Text + '" expected ' + What);
  Advance(Length(Text));
end;

function TXmlDtdParser.SkipPlainSpace: Boolean;
begin
  Result := False;
  while IsXmlWhitespace(Current) do
  begin
    Advance(1);
    Result := True;
  end;
end;

{ White space, with parameter entity references expanded where they
  may appear; True when there was any (an expanded reference counts,
  being padded with spaces). }
function TXmlDtdParser.SkipSpace(InDeclaration: Boolean): Boolean;
begin
  Result := False;
  while True do
  begin
    if SkipPlainSpace then
      Result := True;
    if (Current = '%') and IsNameStartCodePoint(Ord(Peek(1))) or ((Current = '%') and (Ord(Peek(1)) >= $80)) then
    begin
      ExpandParameterEntity(InDeclaration);
      Result := True;
    end
    else
      Break;
  end;
end;

procedure TXmlDtdParser.RequireSpace(const What: string);
begin
  if not SkipSpace(True) then
    Fail('white space is needed ' + What);
end;

procedure TXmlDtdParser.ExpandParameterEntity(InDeclaration: Boolean);
var
  Name, Text, Uri: string;
  Entity: TXmlEntity;
  Frame: TXmlInputFrame;
begin
  if InDeclaration and not InExternal then
    Fail('a parameter entity reference cannot be inside a markup declaration in the internal subset');
  Advance(1);
  Name := ReadName('after "%"');
  if Current <> ';' then
    Fail('the reference to "%' + Name + '" must end with ";"');
  Advance(1);
  if FContext.Options.Namespaces and (Pos(':', Name) > 0) then
    NamespaceFail('the entity name "' + Name + '" contains a colon');
  if Stack.Top.Kind = fkInternalSubset then
    FDtd.HasParameterEntityReferences := True;
  Entity := FDtd.FindEntity(Name, True);
  if Entity = nil then
  begin
    if FContext.Standalone and not InExternal then
      Fail('the parameter entity "' + Name + '" is not declared');
    if (FDtd.SystemId = '') and not FDtd.HasParameterEntityReferences and not InExternal then
      Fail('the parameter entity "' + Name + '" is not declared');
    FContext.ValidityError('the parameter entity "' + Name + '" is not declared');
    if not FContext.Standalone then
      FDtd.SkippedDeclarations := True;
    Exit;
  end;
  FContext.CheckEntityCanExpand(Entity);
  if Entity.IsExternal then
  begin
    if not FContext.LoadExternalEntity(Entity) then
    begin
      if not FContext.Standalone then
        FDtd.SkippedDeclarations := True;
      Exit;
    end;
    Text := Entity.LoadedText;
    Uri := Entity.LoadedUri;
  end
  else
  begin
    Text := Entity.Value;
    Uri := '';
  end;
  FContext.CountExpansion(Length(Text));
  Frame := TXmlInputFrame.Create(fkParameterEntity, ' ' + Text + ' ', True);
  Frame.EntityName := Name;
  Frame.Entity := Entity;
  Frame.IsExternal := Entity.IsExternal;
  Frame.SystemId := Uri;
  Frame.BaseUri := Uri;
  if Entity.IsExternal then
  begin
    { Positions count in the entity's own text. }
    Frame.SetOrigin(1, 0);
  end;
  Frame.BetweenDeclarations := not InDeclaration;
  Entity.InUse := True;
  Stack.Push(Frame);
end;

function TXmlDtdParser.ReadName(const What: string): string;
var
  Frame: TXmlInputFrame;
  Index: Integer;
  CodePoint: LongWord;
  First: Boolean;
begin
  Current;
  Frame := Stack.Top;
  Index := Frame.Position;
  First := True;
  while Index <= Length(Frame.Text) do
  begin
    if (Ord(Frame.Text[Index]) >= $80) and (Index + Utf8SequenceLength(Frame.Text[Index]) - 1 > Length(Frame.Text)) then
      Break;
    CodePoint := DecodeUtf8(Frame.Text, Index);
    if (First and not IsNameStartCodePoint(CodePoint)) or (not First and not IsNameCodePoint(CodePoint)) then
    begin
      if CodePoint < $80 then
        Dec(Index)
      else
        Dec(Index, Length(EncodeUtf8(CodePoint)));
      Break;
    end;
    First := False;
    if Index - Frame.Position > FContext.Options.Limits.MaximumNameLength then
      FContext.Fail(xeLimit, 'a name is longer than ' + IntToStr(FContext.Options.Limits.MaximumNameLength) + ' bytes');
  end;
  if Index = Frame.Position then
    Fail('a name expected ' + What);
  Result := Copy(Frame.Text, Frame.Position, Index - Frame.Position);
  Frame.MoveTo(Index);
end;

function TXmlDtdParser.ReadNmtoken(const What: string): string;
var
  Frame: TXmlInputFrame;
  Index: Integer;
  CodePoint: LongWord;
begin
  Current;
  Frame := Stack.Top;
  Index := Frame.Position;
  while Index <= Length(Frame.Text) do
  begin
    if (Ord(Frame.Text[Index]) >= $80) and (Index + Utf8SequenceLength(Frame.Text[Index]) - 1 > Length(Frame.Text)) then
      Break;
    CodePoint := DecodeUtf8(Frame.Text, Index);
    if not IsNameCodePoint(CodePoint) then
    begin
      if CodePoint < $80 then
        Dec(Index)
      else
        Dec(Index, Length(EncodeUtf8(CodePoint)));
      Break;
    end;
  end;
  if Index = Frame.Position then
    Fail('a name token expected ' + What);
  Result := Copy(Frame.Text, Frame.Position, Index - Frame.Position);
  Frame.MoveTo(Index);
end;

function TXmlDtdParser.ReadKeyword: string;
var
  Frame: TXmlInputFrame;
  Index: Integer;
begin
  Current;
  Frame := Stack.Top;
  Index := Frame.Position;
  while (Index <= Length(Frame.Text)) and (Frame.Text[Index] in ['A'..'Z', '#']) do
    Inc(Index);
  Result := Copy(Frame.Text, Frame.Position, Index - Frame.Position);
  Frame.MoveTo(Index);
end;

function TXmlDtdParser.ReadSystemLiteral: string;
var
  Frame: TXmlInputFrame;
  Quote: Char;
  Found: Integer;
begin
  Quote := Current;
  if not (Quote in ['"', '''']) then
    Fail('a quoted system identifier expected');
  Frame := Stack.Top;
  Found := Pos(Quote, Frame.Text, Frame.Position + 1);
  if Found = 0 then
    Fail('the system identifier does not end');
  Result := Copy(Frame.Text, Frame.Position + 1, Found - Frame.Position - 1);
  Frame.MoveTo(Found + 1);
end;

function TXmlDtdParser.ReadPublicIdLiteral: string;
var
  Frame: TXmlInputFrame;
  Quote: Char;
  Index: Integer;
begin
  Quote := Current;
  if not (Quote in ['"', '''']) then
    Fail('a quoted public identifier expected');
  Frame := Stack.Top;
  Index := Frame.Position + 1;
  while (Index <= Length(Frame.Text)) and (Frame.Text[Index] <> Quote) do
  begin
    if not IsPublicIdCharacter(Frame.Text[Index]) then
    begin
      Frame.MoveTo(Index);
      Fail('the character "' + Frame.Text[Index] + '" is not allowed in a public identifier');
    end;
    Inc(Index);
  end;
  if Index > Length(Frame.Text) then
    Fail('the public identifier does not end');
  Result := Copy(Frame.Text, Frame.Position + 1, Index - Frame.Position - 1);
  Frame.MoveTo(Index + 1);
end;

{ An entity value: character references expanded, parameter entity
  references expanded (external text only), general entity references
  kept as written. The closing quote is the one in the frame the
  literal opened in. }
function TXmlDtdParser.ReadEntityValue: string;
var
  Quote, Character: Char;
  OpenFrame: TXmlInputFrame;
  Buffer: TXmlTextBuffer;
  Frame: TXmlInputFrame;
  Index, Close, Value: Integer;
  Reference: string;
begin
  Quote := Current;
  if not (Quote in ['"', '''']) then
    Fail('a quoted entity value or an external identifier expected');
  OpenFrame := Stack.Top;
  Advance(1);
  Buffer.Clear;
  while True do
  begin
    Frame := Stack.Top;
    if Frame.AtEnd then
    begin
      if Frame = OpenFrame then
        Fail('the entity value does not end');
      if Frame.Entity <> nil then
        TXmlEntity(Frame.Entity).InUse := False;
      Stack.Pop;
      Continue;
    end;
    Character := Frame.Text[Frame.Position];
    if (Character = Quote) and (Frame = OpenFrame) then
    begin
      Advance(1);
      Break;
    end;
    if Character = '%' then
    begin
      if not InExternal then
        Fail('a parameter entity reference cannot be inside an entity value in the internal subset');
      { Read as it is, not padded. }
      ExpandParameterEntity(False);
      if Stack.Top <> Frame then
      begin
        Stack.Top.Text := Copy(Stack.Top.Text, 2, Length(Stack.Top.Text) - 2);
        Stack.Top.SetOrigin(1, 1);
      end;
      Continue;
    end;
    if Character = '&' then
    begin
      Index := Frame.Position;
      Close := Index + 1;
      while (Close <= Length(Frame.Text)) and (Frame.Text[Close] <> ';') and (Close - Index < 1024) do
        Inc(Close);
      if (Close > Length(Frame.Text)) or (Frame.Text[Close] <> ';') then
        Fail('a reference in an entity value must end with ";"');
      Reference := Copy(Frame.Text, Index + 1, Close - Index - 1);
      if (Reference <> '') and (Reference[1] = '#') then
      begin
        Value := DecodeCharacterReference(Copy(Reference, 2, MaxInt));
        if Value < 0 then
          Fail('"&' + Reference + ';" is not a reference to an XML character');
        Buffer.AppendCodePoint(LongWord(Value));
      end
      else
      begin
        if not IsValidName(Reference) then
          Fail('"&' + Reference + ';" is not a reference');
        Buffer.Append('&' + Reference + ';');
      end;
      Frame.MoveTo(Close + 1);
      Continue;
    end;
    Buffer.AppendChar(Character);
    Advance(1);
    if Buffer.Length > FContext.Options.Limits.MaximumTextLength then
      FContext.Fail(xeLimit, 'an entity value is longer than ' + IntToStr(FContext.Options.Limits.MaximumTextLength) +
        ' bytes');
  end;
  Result := Buffer.ToString;
end;

{ An attribute default as written; its references are checked when
  it is normalized. }
function TXmlDtdParser.ReadAttributeDefault: string;
var
  Frame: TXmlInputFrame;
  Quote: Char;
  Index: Integer;
begin
  Quote := Current;
  if not (Quote in ['"', '''']) then
    Fail('a quoted default value expected');
  Frame := Stack.Top;
  Index := Frame.Position + 1;
  while (Index <= Length(Frame.Text)) and (Frame.Text[Index] <> Quote) do
  begin
    if Frame.Text[Index] = '<' then
    begin
      Frame.MoveTo(Index);
      Fail('"<" is not allowed in an attribute value');
    end;
    Inc(Index);
  end;
  if Index > Length(Frame.Text) then
    Fail('the default value does not end');
  Result := Copy(Frame.Text, Frame.Position + 1, Index - Frame.Position - 1);
  Frame.MoveTo(Index + 1);
end;

procedure TXmlDtdParser.ReadExternalId(out PublicId, SystemId: string; AllowPublicOnly: Boolean;
  out HasSystemId: Boolean);
var
  Keyword: string;
begin
  PublicId := '';
  SystemId := '';
  HasSystemId := False;
  Keyword := ReadKeyword;
  if Keyword = 'SYSTEM' then
  begin
    RequireSpace('after "SYSTEM"');
    SystemId := ReadSystemLiteral;
    HasSystemId := True;
  end
  else if Keyword = 'PUBLIC' then
  begin
    RequireSpace('after "PUBLIC"');
    PublicId := ReadPublicIdLiteral;
    if AllowPublicOnly then
    begin
      if SkipSpace(True) and (Current in ['"', '''']) then
      begin
        SystemId := ReadSystemLiteral;
        HasSystemId := True;
      end;
    end
    else
    begin
      RequireSpace('before the system identifier');
      SystemId := ReadSystemLiteral;
      HasSystemId := True;
    end;
  end
  else
    Fail('"SYSTEM" or "PUBLIC" expected');
end;

procedure TXmlDtdParser.CheckDeclarationEnd(StartSerial: Int64; StartBetween: Boolean);
begin
  if Stack.Top.Serial <> StartSerial then
  begin
    { Begun in the text of a parameter entity referred to between
      declarations, ended outside it. }
    if StartBetween and not Stack.HasFrame(StartSerial) then
      Fail('a markup declaration begins in a parameter entity''s text and ends outside it')
    else if InExternal then
      FContext.ValidityError('a markup declaration does not nest properly within a parameter entity')
    else
      Fail('a markup declaration does not nest properly within a parameter entity');
  end;
end;

procedure TXmlDtdParser.ParseInternalSubset(const Text: string; Line, Column: Integer);
var
  Frame: TXmlInputFrame;
begin
  Frame := TXmlInputFrame.Create(fkInternalSubset, Text, True);
  Frame.SetOrigin(Line, Column);
  Stack.Push(Frame);
  FBaseIndex := Stack.Count - 1;
  try
    ParseDeclarations;
  finally
    while Stack.Count > FBaseIndex do
    begin
      if Stack.Top.Entity <> nil then
        TXmlEntity(Stack.Top.Entity).InUse := False;
      Stack.Pop;
    end;
  end;
end;

procedure TXmlDtdParser.ParseExternalSubset(const Text, Uri: string);
var
  Frame: TXmlInputFrame;
begin
  Frame := TXmlInputFrame.Create(fkExternalSubset, Text, True);
  Frame.IsExternal := True;
  Frame.SystemId := Uri;
  Frame.BaseUri := Uri;
  Stack.Push(Frame);
  FBaseIndex := Stack.Count - 1;
  try
    ParseDeclarations;
  finally
    while Stack.Count > FBaseIndex do
    begin
      if Stack.Top.Entity <> nil then
        TXmlEntity(Stack.Top.Entity).InUse := False;
      Stack.Pop;
    end;
  end;
end;

procedure TXmlDtdParser.ParseDeclarations;
begin
  while True do
  begin
    SkipSpace(False);
    if AtRegionEnd then
    begin
      if FConditionalDepth > 0 then
        Fail('a conditional section does not end');
      Break;
    end;
    if Matches('<!ELEMENT') then
      ParseElementDeclaration
    else if Matches('<!ATTLIST') then
      ParseAttributeListDeclaration
    else if Matches('<!ENTITY') then
      ParseEntityDeclaration
    else if Matches('<!NOTATION') then
      ParseNotationDeclaration
    else if Matches('<!--') then
      ParseComment
    else if Matches('<?') then
      ParseProcessingInstruction
    else if Matches('<![') then
    begin
      if not InExternal then
        Fail('conditional sections are allowed only in the external subset and external parameter entities');
      ParseConditionalSection;
    end
    else if Matches(']]>') and (FConditionalDepth > 0) then
      Exit
    else
      Fail('a markup declaration expected');
  end;
end;

procedure TXmlDtdParser.ParseElementDeclaration;
var
  StartSerial: Int64;
  StartBetween: Boolean;
  Name, Keyword, ChildName: string;
  Declaration: TXmlElementDeclaration;
  ContentType: TXmlContentType;
  MixedNames: array of string;
  Particle: TXmlContentParticle;
  OpenSerial: Int64;
  Index: Integer;
begin
  StartSerial := Stack.Top.Serial;
  StartBetween := Stack.Top.BetweenDeclarations;
  Advance(9);
  RequireSpace('after "<!ELEMENT"');
  Name := ReadName('in the element type declaration');
  if FContext.Options.Namespaces and not IsValidQName(Name) then
    NamespaceFail('the element type name "' + Name + '" is not a qualified name');
  RequireSpace('after the element type name');
  Particle := nil;
  MixedNames := nil;
  try
    if Current = '(' then
    begin
      OpenSerial := Stack.Top.Serial;
      Advance(1);
      SkipSpace(True);
      if Matches('#PCDATA') then
      begin
        Advance(7);
        ContentType := ctMixed;
        SkipSpace(True);
        while Current = '|' do
        begin
          Advance(1);
          SkipSpace(True);
          ChildName := ReadName('in mixed content');
          for Index := 0 to High(MixedNames) do
            if MixedNames[Index] = ChildName then
              FContext.ValidityError('"' + ChildName + '" is named twice in the mixed content of "' + Name + '"');
          SetLength(MixedNames, Length(MixedNames) + 1);
          MixedNames[High(MixedNames)] := ChildName;
          SkipSpace(True);
        end;
        if Current <> ')' then
          Fail('")" expected to end mixed content');
        if Stack.Top.Serial <> OpenSerial then
          FContext.ValidityError('a content model group does not nest properly within a parameter entity');
        Advance(1);
        if Current = '*' then
          Advance(1)
        else if MixedNames <> nil then
          Fail('mixed content with element names must end with ")*"');
      end
      else
      begin
        ContentType := ctChildren;
        Particle := ParseGroup(OpenSerial);
        ParseOccurrence(Particle);
      end;
    end
    else
    begin
      Keyword := ReadKeyword;
      if Keyword = 'EMPTY' then
        ContentType := ctEmpty
      else if Keyword = 'ANY' then
        ContentType := ctAny
      else
        Fail('"EMPTY", "ANY" or a content model expected for "' + Name + '"');
    end;
    SkipSpace(True);
    if Current <> '>' then
      Fail('">" expected to end the element type declaration of "' + Name + '"');
    CheckDeclarationEnd(StartSerial, StartBetween);
    Advance(1);
    Declaration := FDtd.ElementEntry(Name);
    if Declaration.Declared then
    begin
      FContext.ValidityError('the element type "' + Name + '" is declared twice');
      Exit;
    end;
    Declaration.Declared := True;
    Declaration.ContentType := ContentType;
    Declaration.MixedNames := MixedNames;
    Declaration.Particle := Particle;
    Declaration.DeclaredExternally := InExternal;
    Particle := nil;
  finally
    Particle.Free;
  end;
end;

{ A group whose "(" was read (in the frame OpenSerial): a sequence or a
  choice. }
function TXmlDtdParser.ParseGroup(OpenSerial: Int64): TXmlContentParticle;
var
  Separator: Char;
begin
  Inc(FGroupDepth);
  if FGroupDepth > MaximumDeclarationNesting then
    FContext.Fail(xeLimit, 'content model groups nest more than ' + IntToStr(MaximumDeclarationNesting) + ' deep');
  Result := TXmlContentParticle.Create(pkSequence);
  try
    SkipSpace(True);
    Result.AddChild(ParseContentParticle);
    Separator := #0;
    while True do
    begin
      SkipSpace(True);
      if Current = ')' then
        Break;
      if not (Current in [',', '|']) then
        Fail('",", "|" or ")" expected in a content model');
      if Separator = #0 then
        Separator := Current
      else if Current <> Separator then
        Fail('"," and "|" cannot be mixed in one group of a content model');
      Advance(1);
      SkipSpace(True);
      Result.AddChild(ParseContentParticle);
    end;
    if Separator = '|' then
      Result.Kind := pkChoice;
    if Stack.Top.Serial <> OpenSerial then
      FContext.ValidityError('a content model group does not nest properly within a parameter entity');
    Advance(1);
  except
    Result.Free;
    raise;
  end;
  Dec(FGroupDepth);
end;

function TXmlDtdParser.ParseContentParticle: TXmlContentParticle;
var
  OpenSerial: Int64;
begin
  if Current = '(' then
  begin
    OpenSerial := Stack.Top.Serial;
    Advance(1);
    Result := ParseGroup(OpenSerial);
  end
  else
  begin
    if Matches('#PCDATA') then
      Fail('#PCDATA is allowed only first in mixed content');
    Result := TXmlContentParticle.Create(pkName, ReadName('in a content model'));
  end;
  try
    ParseOccurrence(Result);
  except
    Result.Free;
    raise;
  end;
end;

procedure TXmlDtdParser.ParseOccurrence(Particle: TXmlContentParticle);
var
  Frame: TXmlInputFrame;
begin
  { Right after the name or ")", in the same text. }
  Frame := Stack.Top;
  if Frame.AtEnd then
    Exit;
  case Frame.Text[Frame.Position] of
    '?': Particle.Occurrence := occOptional;
    '*': Particle.Occurrence := occZeroOrMore;
    '+': Particle.Occurrence := occOneOrMore;
  else
    Exit;
  end;
  Advance(1);
end;

procedure TXmlDtdParser.ParseAttributeListDeclaration;
var
  StartSerial: Int64;
  StartBetween: Boolean;
  ElementName, Keyword: string;
  Element: TXmlElementDeclaration;
  Declaration: TXmlAttributeDeclaration;
  Index: Integer;
  HadSpace, Process: Boolean;
begin
  StartSerial := Stack.Top.Serial;
  StartBetween := Stack.Top.BetweenDeclarations;
  Advance(9);
  RequireSpace('after "<!ATTLIST"');
  ElementName := ReadName('in the attribute-list declaration');
  if FContext.Options.Namespaces and not IsValidQName(ElementName) then
    NamespaceFail('the element type name "' + ElementName + '" is not a qualified name');
  Process := not FDtd.SkippedDeclarations;
  while True do
  begin
    HadSpace := SkipSpace(True);
    if Current = '>' then
      Break;
    if not HadSpace then
      Fail('white space is needed before an attribute definition');
    Declaration := TXmlAttributeDeclaration.Create;
    try
      Declaration.ElementName := ElementName;
      Declaration.Name := ReadName('in an attribute definition');
      if FContext.Options.Namespaces and not IsValidQName(Declaration.Name) then
        NamespaceFail('the attribute name "' + Declaration.Name + '" is not a qualified name');
      RequireSpace('after the attribute name "' + Declaration.Name + '"');
      if Current = '(' then
      begin
        Declaration.AttributeType := atEnumeration;
        Advance(1);
        repeat
          SkipSpace(True);
          SetLength(Declaration.Values, Length(Declaration.Values) + 1);
          Declaration.Values[High(Declaration.Values)] := ReadNmtoken('in an enumeration');
          for Index := 0 to High(Declaration.Values) - 1 do
            if Declaration.Values[Index] = Declaration.Values[High(Declaration.Values)] then
              FContext.ValidityError('the token "' + Declaration.Values[Index] + '" is listed twice for "' +
                Declaration.Name + '"');
          SkipSpace(True);
          if Current = '|' then
            Advance(1)
          else if Current <> ')' then
            Fail('"|" or ")" expected in an enumeration');
        until Current = ')';
        Advance(1);
      end
      else
      begin
        Keyword := ReadKeyword;
        if Keyword = 'CDATA' then Declaration.AttributeType := atCData
        else if Keyword = 'ID' then Declaration.AttributeType := atId
        else if Keyword = 'IDREF' then Declaration.AttributeType := atIdRef
        else if Keyword = 'IDREFS' then Declaration.AttributeType := atIdRefs
        else if Keyword = 'ENTITY' then Declaration.AttributeType := atEntity
        else if Keyword = 'ENTITIES' then Declaration.AttributeType := atEntities
        else if Keyword = 'NMTOKEN' then Declaration.AttributeType := atNmtoken
        else if Keyword = 'NMTOKENS' then Declaration.AttributeType := atNmtokens
        else if Keyword = 'NOTATION' then
        begin
          Declaration.AttributeType := atNotation;
          RequireSpace('after "NOTATION"');
          if Current <> '(' then
            Fail('"(" expected after "NOTATION"');
          Advance(1);
          repeat
            SkipSpace(True);
            SetLength(Declaration.Values, Length(Declaration.Values) + 1);
            Declaration.Values[High(Declaration.Values)] := ReadName('in a notation type');
            for Index := 0 to High(Declaration.Values) - 1 do
              if Declaration.Values[Index] = Declaration.Values[High(Declaration.Values)] then
                FContext.ValidityError('the notation "' + Declaration.Values[Index] + '" is listed twice for "' +
                  Declaration.Name + '"');
            SkipSpace(True);
            if Current = '|' then
              Advance(1)
            else if Current <> ')' then
              Fail('"|" or ")" expected in a notation type');
          until Current = ')';
          Advance(1);
        end
        else
          Fail('an attribute type expected for "' + Declaration.Name + '"');
      end;
      RequireSpace('before the default of "' + Declaration.Name + '"');
      if Current = '#' then
      begin
        Keyword := ReadKeyword;
        if Keyword = '#REQUIRED' then
          Declaration.DefaultKind := dkRequired
        else if Keyword = '#IMPLIED' then
          Declaration.DefaultKind := dkImplied
        else if Keyword = '#FIXED' then
        begin
          Declaration.DefaultKind := dkFixed;
          RequireSpace('after "#FIXED"');
        end
        else
          Fail('"#REQUIRED", "#IMPLIED", "#FIXED" or a default value expected');
      end
      else
        Declaration.DefaultKind := dkDefault;
      if Declaration.DefaultKind in [dkFixed, dkDefault] then
        Declaration.DefaultValue := FContext.NormalizeAttributeValue(ReadAttributeDefault, Declaration.Name,
          Declaration.AttributeType, True);
      Declaration.DeclaredExternally := InExternal;
      if not Process then
        Continue;
      Element := FDtd.ElementEntry(ElementName);
      if FContext.Options.Validate and (Element.FindAttribute(Declaration.Name) = nil) then
      begin
        if Declaration.AttributeType = atId then
        begin
          if Element.IdAttributeName <> '' then
            FContext.ValidityError('the element type "' + ElementName + '" has two ID attributes');
          if not (Declaration.DefaultKind in [dkImplied, dkRequired]) then
            FContext.ValidityError('the ID attribute "' + Declaration.Name + '" must be #IMPLIED or #REQUIRED');
        end;
        if (Declaration.AttributeType = atNotation) and (Element.NotationAttributeName <> '') then
          FContext.ValidityError('the element type "' + ElementName + '" has two NOTATION attributes');
        CheckAttributeDefault(Declaration);
      end;
      if Element.AddAttribute(Declaration) then
      begin
        if (Declaration.AttributeType = atId) and (Element.IdAttributeName = '') then
          Element.IdAttributeName := Declaration.Name;
        if (Declaration.AttributeType = atNotation) and (Element.NotationAttributeName = '') then
          Element.NotationAttributeName := Declaration.Name;
        Declaration := nil;
      end;
    finally
      Declaration.Free;
    end;
  end;
  CheckDeclarationEnd(StartSerial, StartBetween);
  Advance(1);
end;

{ The default value fits the attribute's type (the validity constraint
  "Attribute Default Value Syntactically Correct"; xml:space too). }
procedure TXmlDtdParser.CheckAttributeDefault(Declaration: TXmlAttributeDeclaration);
var
  Value: string;
  Correct: Boolean;
  Index: Integer;
begin
  if Declaration.Name = 'xml:space' then
  begin
    Correct := Declaration.AttributeType = atEnumeration;
    for Index := 0 to High(Declaration.Values) do
      if (Declaration.Values[Index] <> 'default') and (Declaration.Values[Index] <> 'preserve') then
        Correct := False;
    if not Correct then
      FContext.ValidityError('xml:space must be declared as an enumeration of "default" and "preserve"');
  end;
  if not (Declaration.DefaultKind in [dkFixed, dkDefault]) then
    Exit;
  Value := Declaration.DefaultValue;
  case Declaration.AttributeType of
    atId, atIdRef, atEntity: Correct := IsValidName(Value);
    atIdRefs, atEntities: Correct := IsValidNameList(Value, False);
    atNmtoken: Correct := IsValidNmtoken(Value);
    atNmtokens: Correct := IsValidNameList(Value, True);
    atEnumeration, atNotation: Correct := Declaration.AllowsValue(Value);
  else
    Correct := True;
  end;
  if not Correct then
    FContext.ValidityError('the default "' + Value + '" of "' + Declaration.Name + '" is not a ' +
      Declaration.TypeName + ' value');
end;

procedure TXmlDtdParser.ParseEntityDeclaration;
var
  StartSerial: Int64;
  StartBetween: Boolean;
  Entity: TXmlEntity;
  IsParameter, HasSystemId: Boolean;
  Keyword: string;
begin
  StartSerial := Stack.Top.Serial;
  StartBetween := Stack.Top.BetweenDeclarations;
  Advance(8);
  if not SkipPlainSpace then
  begin
    if not ((Current = '%') and InExternal) then
      Fail('white space is needed after "<!ENTITY"');
  end;
  IsParameter := False;
  if (Current = '%') and (IsXmlWhitespace(Peek(1))) then
  begin
    IsParameter := True;
    Advance(1);
    RequireSpace('after "%" in a parameter entity declaration');
  end
  else
    SkipSpace(True);
  Entity := TXmlEntity.Create;
  try
    Entity.IsParameter := IsParameter;
    Entity.Name := ReadName('in the entity declaration');
    if FContext.Options.Namespaces and (Pos(':', Entity.Name) > 0) then
      NamespaceFail('the entity name "' + Entity.Name + '" contains a colon');
    RequireSpace('after the entity name "' + Entity.Name + '"');
    Entity.BaseUri := FContext.CurrentBaseUri;
    Entity.DeclaredExternally := InExternal;
    if Current in ['"', ''''] then
      Entity.Value := ReadEntityValue
    else
    begin
      Entity.IsExternal := True;
      ReadExternalId(Entity.PublicId, Entity.SystemId, False, HasSystemId);
      if not IsParameter then
      begin
        if SkipSpace(True) and Matches('NDATA') then
        begin
          Keyword := ReadKeyword;
          if Keyword <> 'NDATA' then
            Fail('"NDATA" or ">" expected');
          RequireSpace('after "NDATA"');
          Entity.NotationName := ReadName('after "NDATA"');
          if FContext.Options.Namespaces and (Pos(':', Entity.NotationName) > 0) then
            NamespaceFail('the notation name "' + Entity.NotationName + '" contains a colon');
        end;
      end;
    end;
    SkipSpace(True);
    if Current <> '>' then
      Fail('">" expected to end the declaration of the entity "' + Entity.Name + '"');
    CheckDeclarationEnd(StartSerial, StartBetween);
    Advance(1);
    if FDtd.SkippedDeclarations then
      Exit;
    if FDtd.AddEntity(Entity) then
      Entity := nil;
  finally
    Entity.Free;
  end;
end;

procedure TXmlDtdParser.ParseNotationDeclaration;
var
  StartSerial: Int64;
  StartBetween: Boolean;
  Notation: TXmlNotation;
  HasSystemId: Boolean;
begin
  StartSerial := Stack.Top.Serial;
  StartBetween := Stack.Top.BetweenDeclarations;
  Advance(10);
  RequireSpace('after "<!NOTATION"');
  Notation := TXmlNotation.Create;
  try
    Notation.Name := ReadName('in the notation declaration');
    if FContext.Options.Namespaces and (Pos(':', Notation.Name) > 0) then
      NamespaceFail('the notation name "' + Notation.Name + '" contains a colon');
    RequireSpace('after the notation name "' + Notation.Name + '"');
    ReadExternalId(Notation.PublicId, Notation.SystemId, True, HasSystemId);
    Notation.DeclaredExternally := InExternal;
    SkipSpace(True);
    if Current <> '>' then
      Fail('">" expected to end the notation declaration');
    CheckDeclarationEnd(StartSerial, StartBetween);
    Advance(1);
    if FDtd.AddNotation(Notation) then
      Notation := nil
    else
      FContext.ValidityError('the notation "' + Notation.Name + '" is declared twice');
  finally
    Notation.Free;
  end;
end;

procedure TXmlDtdParser.ParseComment;
var
  Frame: TXmlInputFrame;
  Found: Integer;
begin
  Frame := Stack.Top;
  Found := Pos('--', Frame.Text, Frame.Position + 4);
  if Found = 0 then
    Fail('a comment does not end');
  if (Found + 2 > Length(Frame.Text)) or (Frame.Text[Found + 2] <> '>') then
  begin
    Frame.MoveTo(Found);
    Fail('"--" is not allowed inside a comment');
  end;
  Frame.MoveTo(Found + 3);
end;

procedure TXmlDtdParser.ParseProcessingInstruction;
var
  Frame: TXmlInputFrame;
  Target: string;
  Found: Integer;
begin
  Frame := Stack.Top;
  Advance(2);
  Target := ReadName('as a processing instruction target');
  if LowerCase(Target) = 'xml' then
    Fail('the processing instruction target "' + Target + '" is reserved');
  if FContext.Options.Namespaces and (Pos(':', Target) > 0) then
    NamespaceFail('the processing instruction target "' + Target + '" contains a colon');
  if not Matches('?>') and not IsXmlWhitespace(Current) then
    Fail('white space is needed after the processing instruction target');
  Found := Pos('?>', Frame.Text, Frame.Position);
  if Found = 0 then
    Fail('a processing instruction does not end');
  Frame.MoveTo(Found + 2);
end;

procedure TXmlDtdParser.ParseConditionalSection;
var
  StartSerial: Int64;
  Keyword: string;
begin
  StartSerial := Stack.Top.Serial;
  Advance(3);
  SkipSpace(True);
  Keyword := ReadKeyword;
  if (Keyword <> 'INCLUDE') and (Keyword <> 'IGNORE') then
    Fail('"INCLUDE" or "IGNORE" expected in a conditional section');
  SkipSpace(True);
  if Current <> '[' then
    Fail('"[" expected in a conditional section');
  if Stack.Top.Serial <> StartSerial then
    FContext.ValidityError('a conditional section does not nest properly within a parameter entity');
  Advance(1);
  if Keyword = 'IGNORE' then
  begin
    SkipIgnoredSection;
    Exit;
  end;
  Inc(FConditionalDepth);
  if FConditionalDepth > MaximumDeclarationNesting then
    FContext.Fail(xeLimit, 'conditional sections nest more than ' + IntToStr(MaximumDeclarationNesting) + ' deep');
  ParseDeclarations;
  Dec(FConditionalDepth);
  if not Matches(']]>') then
    Fail('"]]>" expected to end a conditional section');
  if Stack.Top.Serial <> StartSerial then
    FContext.ValidityError('a conditional section does not nest properly within a parameter entity');
  Advance(3);
end;

procedure TXmlDtdParser.SkipIgnoredSection;
var
  Frame: TXmlInputFrame;
  Depth, Index: Integer;
begin
  Frame := Stack.Top;
  Depth := 1;
  Index := Frame.Position;
  while Index <= Length(Frame.Text) - 2 do
  begin
    if (Frame.Text[Index] = '<') and (Frame.Text[Index + 1] = '!') and (Frame.Text[Index + 2] = '[') then
    begin
      Inc(Depth);
      Inc(Index, 3);
    end
    else if (Frame.Text[Index] = ']') and (Frame.Text[Index + 1] = ']') and (Frame.Text[Index + 2] = '>') then
    begin
      Dec(Depth);
      Inc(Index, 3);
      if Depth = 0 then
      begin
        Frame.MoveTo(Index);
        Exit;
      end;
    end
    else
      Inc(Index);
  end;
  Frame.MoveTo(Length(Frame.Text) + 1);
  Fail('an IGNORE section does not end');
end;

procedure TXmlDtdParser.FinishValidation;
var
  Index, AttributeIndex, ValueIndex: Integer;
  Entity: TXmlEntity;
  Element: TXmlElementDeclaration;
  Declaration: TXmlAttributeDeclaration;
begin
  if not FContext.Options.Validate then
    Exit;
  for Index := 0 to FDtd.GeneralEntityCount - 1 do
  begin
    Entity := FDtd.GeneralEntities[Index];
    if Entity.IsUnparsed and (FDtd.FindNotation(Entity.NotationName) = nil) then
      FContext.ValidityError('the notation "' + Entity.NotationName + '" of the entity "' + Entity.Name +
        '" is not declared');
  end;
  for Index := 0 to FDtd.ElementCount - 1 do
  begin
    Element := FDtd.Elements[Index];
    for AttributeIndex := 0 to Element.AttributeCount - 1 do
    begin
      Declaration := Element.Attributes[AttributeIndex];
      if Declaration.AttributeType = atNotation then
      begin
        if Element.ContentType = ctEmpty then
          FContext.ValidityError('the EMPTY element type "' + Element.Name + '" cannot have a NOTATION attribute');
        for ValueIndex := 0 to High(Declaration.Values) do
          if FDtd.FindNotation(Declaration.Values[ValueIndex]) = nil then
            FContext.ValidityError('the notation "' + Declaration.Values[ValueIndex] + '" is not declared');
      end;
    end;
  end;
end;

end.
