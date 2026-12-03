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
  DTD validation of a document as it is read: the validity constraints
  of XML 1.0 that concern the document's content (those of the
  declarations themselves are Xml.DtdParser's).

  - Root Element Type: the root is named as the document type.
  - Element Valid: every element is declared and its content matches:
    EMPTY has none at all, element content only elements (and white
    space, comments and PIs) in an order the model allows, mixed
    content only the names listed, ANY anything declared.
  - Attribute Value Type, Required Attribute, Fixed Attribute Default,
    Enumeration, Notation Attributes, Name Token, ID (unique), IDREF
    (each names an ID of the document, checked at the end) and Entity
    Name (an unparsed entity).
  - Standalone Document Declaration: no defaults or element content
    white space that depend on declarations outside the document.

  Errors go to the context, which raises them or collects them.
}
unit Xml.Validation;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Xml.Characters,
  Xml.NameMaps,
  Xml.ContentModels,
  Xml.Dtd,
  Xml.Events,
  Xml.ParserContext;

type
  TXmlValidatedElement = record
    Name: string;
    Declaration: TXmlElementDeclaration;
    State: TXmlContentState;
  end;

  PXmlValidatedElement = ^TXmlValidatedElement;

  TXmlPendingReference = record
    Name: string;
    Line, Column: Integer;
  end;

  TXmlValidator = class
  private
    FContext: TXmlParserContext;
    FElements: array of TXmlValidatedElement;
    FDepth: Integer;
    FIds: TXmlNameMap;
    FReferences: array of TXmlPendingReference;
    FReferenceCount: Integer;
    FRootChecked: Boolean;
    function Dtd: TXmlDtd; inline;
    procedure Error(const Reason: string);
    procedure ErrorAt(const Reason: string; Line, Column: Integer);
    function IsName(const Value: string): Boolean;
    function IsNameList(const Value: string): Boolean;
    procedure CheckAttribute(const Element: TXmlElementDeclaration; const Attribute: TXmlAttributeData);
    procedure CheckEntityNames(const Value: string; Multiple: Boolean; const Attribute: TXmlAttributeData);
    procedure AddReference(const Name: string; Line, Column: Integer);
  public
    constructor Create(Context: TXmlParserContext);
    destructor Destroy; override;
    procedure StartElement(const Event: TXmlEvent);
    procedure EndElement;
    { Character data in the current element (WhitespaceOnly: nothing but
      white space; IsCData: a CDATA section). }
    procedure CharacterData(WhitespaceOnly, IsCData: Boolean);
    { A comment or PI in the current element. }
    procedure Markup;
    { A reference to an entity in the current element (EMPTY content
      may not have one even when it expands to nothing). }
    procedure EntityReference;
    procedure EndDocument;
  end;

implementation

constructor TXmlValidator.Create(Context: TXmlParserContext);
begin
  inherited Create;
  FContext := Context;
  FIds := TXmlNameMap.Create;
end;

destructor TXmlValidator.Destroy;
begin
  FIds.Free;
  inherited Destroy;
end;

function TXmlValidator.Dtd: TXmlDtd;
begin
  Result := FContext.Dtd;
end;

procedure TXmlValidator.Error(const Reason: string);
begin
  FContext.ValidityError(Reason);
end;

procedure TXmlValidator.ErrorAt(const Reason: string; Line, Column: Integer);
begin
  FContext.ValidityErrorAt(Reason, Line, Column);
end;

procedure TXmlValidator.AddReference(const Name: string; Line, Column: Integer);
begin
  if FReferenceCount = Length(FReferences) then
    SetLength(FReferences, FReferenceCount * 2 + 16);
  FReferences[FReferenceCount].Name := Name;
  FReferences[FReferenceCount].Line := Line;
  FReferences[FReferenceCount].Column := Column;
  Inc(FReferenceCount);
end;

procedure TXmlValidator.CheckEntityNames(const Value: string; Multiple: Boolean;
  const Attribute: TXmlAttributeData);
var
  Start, Position: Integer;
  Part: string;
  Entity: TXmlEntity;
begin
  Start := 1;
  for Position := 1 to Length(Value) + 1 do
    if (Position > Length(Value)) or (Value[Position] = ' ') then
    begin
      Part := Copy(Value, Start, Position - Start);
      Start := Position + 1;
      if Part = '' then
        Continue;
      Entity := Dtd.FindEntity(Part, False);
      if (Entity = nil) or not Entity.IsUnparsed then
        ErrorAt('the attribute "' + Attribute.QualifiedName + '" names "' + Part +
          '", which is not an unparsed entity', Attribute.Line, Attribute.Column);
    end;
end;

{ With namespaces, names in ID, IDREF, ENTITY and NOTATION values are
  NCNames (Namespaces in XML 1.0, section 7). }
function TXmlValidator.IsName(const Value: string): Boolean;
begin
  if FContext.Options.Namespaces then
    Result := IsValidNCName(Value)
  else
    Result := IsValidName(Value);
end;

function TXmlValidator.IsNameList(const Value: string): Boolean;
var
  Start, Position: Integer;
begin
  if not IsValidNameList(Value, False) then
    Exit(False);
  if not FContext.Options.Namespaces then
    Exit(True);
  Start := 1;
  for Position := 1 to Length(Value) + 1 do
    if (Position > Length(Value)) or (Value[Position] = ' ') then
    begin
      if not IsValidNCName(Copy(Value, Start, Position - Start)) then
        Exit(False);
      Start := Position + 1;
    end;
  Result := True;
end;

procedure TXmlValidator.CheckAttribute(const Element: TXmlElementDeclaration; const Attribute: TXmlAttributeData);
var
  Declaration: TXmlAttributeDeclaration;
  Value, Part: string;
  Correct: Boolean;
  Start, Position: Integer;
begin
  Declaration := Element.FindAttribute(Attribute.QualifiedName);
  if Declaration = nil then
  begin
    ErrorAt('the attribute "' + Attribute.QualifiedName + '" of "' + Element.Name + '" is not declared',
      Attribute.Line, Attribute.Column);
    Exit;
  end;
  Value := Attribute.Value;
  case Declaration.AttributeType of
    atId:
      begin
        Correct := IsName(Value);
        if Correct and not FIds.Add(Value, Element) then
          ErrorAt('the ID "' + Value + '" is used twice', Attribute.Line, Attribute.Column);
      end;
    atIdRef:
      begin
        Correct := IsName(Value);
        if Correct then
          AddReference(Value, Attribute.Line, Attribute.Column);
      end;
    atIdRefs:
      begin
        Correct := IsNameList(Value);
        if Correct then
        begin
          Start := 1;
          for Position := 1 to Length(Value) + 1 do
            if (Position > Length(Value)) or (Value[Position] = ' ') then
            begin
              Part := Copy(Value, Start, Position - Start);
              Start := Position + 1;
              if Part <> '' then
                AddReference(Part, Attribute.Line, Attribute.Column);
            end;
        end;
      end;
    atEntity:
      begin
        Correct := IsName(Value);
        if Correct then
          CheckEntityNames(Value, False, Attribute);
      end;
    atEntities:
      begin
        Correct := IsNameList(Value);
        if Correct then
          CheckEntityNames(Value, True, Attribute);
      end;
    atNmtoken: Correct := IsValidNmtoken(Value);
    atNmtokens: Correct := IsValidNameList(Value, True);
    atEnumeration: Correct := Declaration.AllowsValue(Value);
    atNotation: Correct := Declaration.AllowsValue(Value) and IsName(Value);
  else
    Correct := True;
  end;
  if not Correct then
    ErrorAt('the value "' + Value + '" of "' + Attribute.QualifiedName + '" is not a ' + Declaration.TypeName +
      ' value', Attribute.Line, Attribute.Column);
  if (Declaration.DefaultKind = dkFixed) and (Value <> Declaration.DefaultValue) then
    ErrorAt('the attribute "' + Attribute.QualifiedName + '" must have its fixed value "' +
      Declaration.DefaultValue + '"', Attribute.Line, Attribute.Column);
  if FContext.Standalone and Declaration.DeclaredExternally and not Attribute.Specified then
    ErrorAt('the attribute "' + Attribute.QualifiedName + '" has a default from outside the document, ' +
      'which is standalone', Attribute.Line, Attribute.Column);
end;

procedure TXmlValidator.StartElement(const Event: TXmlEvent);
var
  Declaration: TXmlElementDeclaration;
  Index: Integer;
  Found: Boolean;
  Attribute: TXmlAttributeDeclaration;
  Parent: PXmlValidatedElement;
begin
  if Dtd = nil then
  begin
    if not FRootChecked then
      Error('the document has no document type declaration to validate against');
    FRootChecked := True;
    Exit;
  end;
  if not FRootChecked then
  begin
    FRootChecked := True;
    if Event.Name <> Dtd.Name then
      Error('the root element "' + Event.Name + '" is not the document type "' + Dtd.Name + '"');
  end;
  { The parent's content. }
  if FDepth > 0 then
  begin
    Parent := @FElements[FDepth - 1];
    if Parent^.Declaration <> nil then
      case Parent^.Declaration.ContentType of
        ctEmpty:
          Error('the EMPTY element "' + Parent^.Name + '" contains the element "' + Event.Name + '"');
        ctMixed:
          if not Parent^.Declaration.AllowsMixedChild(Event.Name) then
            Error('"' + Event.Name + '" is not allowed in the mixed content of "' + Parent^.Name + '"');
        ctChildren:
          if (Parent^.Declaration.Automaton <> nil) and not Parent^.State.Failed then
            if not Parent^.Declaration.Automaton.Step(Parent^.State, Event.Name) then
              Error('"' + Event.Name + '" is not allowed here in "' + Parent^.Name + '", whose content is ' +
                Parent^.Declaration.DescribeContent);
      end;
  end;
  Declaration := Dtd.FindElement(Event.Name);
  if (Declaration <> nil) and not Declaration.Declared then
    Declaration := nil;
  if Declaration = nil then
    Error('the element "' + Event.Name + '" is not declared');
  if FDepth = Length(FElements) then
    SetLength(FElements, FDepth * 2 + 16);
  FElements[FDepth].Name := Event.Name;
  FElements[FDepth].Declaration := Declaration;
  if (Declaration <> nil) and (Declaration.ContentType = ctChildren) and (Declaration.Automaton <> nil) then
    FElements[FDepth].State := Declaration.Automaton.Start
  else
  begin
    FElements[FDepth].State.AtStart := True;
    FElements[FDepth].State.Failed := False;
    FElements[FDepth].State.Positions := nil;
  end;
  Inc(FDepth);
  Declaration := Dtd.FindElement(Event.Name);
  if Declaration = nil then
  begin
    for Index := 0 to Event.AttributeCount - 1 do
      ErrorAt('the attribute "' + Event.Attributes[Index].QualifiedName + '" of "' + Event.Name +
        '" is not declared', Event.Attributes[Index].Line, Event.Attributes[Index].Column);
    Exit;
  end;
  for Index := 0 to Event.AttributeCount - 1 do
    CheckAttribute(Declaration, Event.Attributes[Index]);
  for Index := 0 to Declaration.AttributeCount - 1 do
  begin
    Attribute := Declaration.Attributes[Index];
    if Attribute.DefaultKind <> dkRequired then
      Continue;
    Found := FindEventAttribute(Event, Attribute.Name) >= 0;
    if not Found then
      Error('the required attribute "' + Attribute.Name + '" of "' + Event.Name + '" is missing');
  end;
end;

procedure TXmlValidator.EndElement;
var
  Element: PXmlValidatedElement;
begin
  if FDepth = 0 then
    Exit;
  Dec(FDepth);
  Element := @FElements[FDepth];
  if (Element^.Declaration <> nil) and (Element^.Declaration.ContentType = ctChildren) and
    (Element^.Declaration.Automaton <> nil) and not Element^.State.Failed and
    not Element^.Declaration.Automaton.Accepts(Element^.State) then
    Error('the content of "' + Element^.Name + '" ends early: ' +
      Element^.Declaration.Automaton.Expected(Element^.State) + ' expected (its content is ' +
      Element^.Declaration.DescribeContent + ')');
end;

procedure TXmlValidator.CharacterData(WhitespaceOnly, IsCData: Boolean);
var
  Element: PXmlValidatedElement;
begin
  if (FDepth = 0) or (Dtd = nil) then
    Exit;
  Element := @FElements[FDepth - 1];
  if Element^.Declaration <> nil then
    case Element^.Declaration.ContentType of
      ctEmpty:
        Error('the EMPTY element "' + Element^.Name + '" has content');
      ctChildren:
        if IsCData then
          Error('a CDATA section is not allowed in the element content of "' + Element^.Name + '"')
        else if not WhitespaceOnly then
          Error('text is not allowed in the element content of "' + Element^.Name + '"')
        else if FContext.Standalone and Element^.Declaration.DeclaredExternally then
          Error('white space in the element content of "' + Element^.Name +
            '", declared outside the document, which is standalone');
    end;
end;

procedure TXmlValidator.Markup;
var
  Element: PXmlValidatedElement;
begin
  if (FDepth = 0) or (Dtd = nil) then
    Exit;
  Element := @FElements[FDepth - 1];
  if (Element^.Declaration <> nil) and (Element^.Declaration.ContentType = ctEmpty) then
    Error('the EMPTY element "' + Element^.Name + '" has content');
end;

procedure TXmlValidator.EntityReference;
begin
  Markup;
end;

procedure TXmlValidator.EndDocument;
var
  Index: Integer;
begin
  for Index := 0 to FReferenceCount - 1 do
    if not FIds.Contains(FReferences[Index].Name) then
      ErrorAt('no element has the ID "' + FReferences[Index].Name + '"', FReferences[Index].Line,
        FReferences[Index].Column);
end;

end.
