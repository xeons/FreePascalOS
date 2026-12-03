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
  The document type definition as declared: element types with their
  content models and attribute lists, general and parameter entities,
  and notations, each remembering whether it was declared outside the
  document entity (in the external subset or an external parameter
  entity: what standalone="yes" cares about).

  The first declaration of an entity or an attribute binds; later ones
  are ignored, as XML says. Attribute lists may come before the element
  type they belong to, so an element's entry exists as soon as either
  is declared (Declared says whether its ELEMENT declaration came).

  The model is filled by Xml.DtdParser and read by the parser (default
  attribute values, attribute types for normalization, entities to
  expand) and the validator.
}
unit Xml.Dtd;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Xml.NameMaps,
  Xml.ContentModels;

type
  TXmlContentType = (ctUndeclared, ctEmpty, ctAny, ctMixed, ctChildren);

  TXmlAttributeType = (atCData, atId, atIdRef, atIdRefs, atEntity, atEntities, atNmtoken, atNmtokens,
    atNotation, atEnumeration);

  TXmlDefaultKind = (dkImplied, dkRequired, dkFixed, dkDefault);

  TXmlAttributeDeclaration = class
  public
    ElementName, Name: string;
    AttributeType: TXmlAttributeType;
    { The names of a NOTATION type, the tokens of an enumeration. }
    Values: array of string;
    DefaultKind: TXmlDefaultKind;
    { Normalized for the type. }
    DefaultValue: string;
    DeclaredExternally: Boolean;
    function AllowsValue(const Value: string): Boolean;
    function TypeName: string;
  end;

  TXmlElementDeclaration = class
  private
    FAttributes: TList;
    FAttributeMap: TXmlNameMap;
    FAutomaton: TXmlContentAutomaton;
    function GetAttribute(Index: Integer): TXmlAttributeDeclaration;
  public
    Name: string;
    { The ELEMENT declaration came (an ATTLIST alone makes an entry). }
    Declared: Boolean;
    ContentType: TXmlContentType;
    MixedNames: array of string;
    Particle: TXmlContentParticle;
    DeclaredExternally: Boolean;
    { The name of its ID attribute, of its NOTATION attribute. }
    IdAttributeName, NotationAttributeName: string;
    constructor Create(const AName: string);
    destructor Destroy; override;
    { False when the attribute was declared already (Declaration is
      then the caller's to free). }
    function AddAttribute(Declaration: TXmlAttributeDeclaration): Boolean;
    function FindAttribute(const AttributeName: string): TXmlAttributeDeclaration;
    function AttributeCount: Integer;
    function AllowsMixedChild(const ChildName: string): Boolean;
    { Built on first use. }
    function Automaton: TXmlContentAutomaton;
    function DescribeContent: string;
    property Attributes[Index: Integer]: TXmlAttributeDeclaration read GetAttribute;
  end;

  TXmlEntity = class
  public
    Name: string;
    IsParameter: Boolean;
    IsExternal: Boolean;
    { An internal entity's replacement text. }
    Value: string;
    PublicId, SystemId: string;
    { An unparsed entity's notation, '' for parsed entities. }
    NotationName: string;
    { The base URI system identifiers are relative to. }
    BaseUri: string;
    DeclaredExternally: Boolean;
    { Being expanded now (a reference to it again is recursion). }
    InUse: Boolean;
    { An external entity's text, once loaded. }
    Loaded: Boolean;
    LoadedText, LoadedUri: string;
    function IsUnparsed: Boolean;
  end;

  TXmlNotation = class
  public
    Name, PublicId, SystemId: string;
    DeclaredExternally: Boolean;
  end;

  TXmlDtd = class
  private
    FElements, FGeneralEntities, FParameterEntities, FNotations: TList;
    FElementMap, FGeneralEntityMap, FParameterEntityMap, FNotationMap: TXmlNameMap;
    function GetElement(Index: Integer): TXmlElementDeclaration;
    function GetGeneralEntity(Index: Integer): TXmlEntity;
    function GetNotation(Index: Integer): TXmlNotation;
  public
    Name, PublicId, SystemId: string;
    InternalSubset: string;
    HasInternalSubset: Boolean;
    { The external subset was read. }
    ExternalSubsetRead: Boolean;
    { The internal subset referred to parameter entities. }
    HasParameterEntityReferences: Boolean;
    { A parameter entity was not read, so the declarations after it
      were not processed (XML 5.1). }
    SkippedDeclarations: Boolean;
    constructor Create;
    destructor Destroy; override;
    function FindElement(const ElementName: string): TXmlElementDeclaration;
    { The element's entry, made when missing. }
    function ElementEntry(const ElementName: string): TXmlElementDeclaration;
    function FindAttribute(const ElementName, AttributeName: string): TXmlAttributeDeclaration;
    function FindEntity(const EntityName: string; Parameter: Boolean): TXmlEntity;
    { False when the entity was declared already (Entity is then the
      caller's to free). }
    function AddEntity(Entity: TXmlEntity): Boolean;
    function FindNotation(const NotationName: string): TXmlNotation;
    function AddNotation(Notation: TXmlNotation): Boolean;
    function ElementCount: Integer;
    function GeneralEntityCount: Integer;
    function NotationCount: Integer;
    property Elements[Index: Integer]: TXmlElementDeclaration read GetElement;
    property GeneralEntities[Index: Integer]: TXmlEntity read GetGeneralEntity;
    property Notations[Index: Integer]: TXmlNotation read GetNotation;
  end;

function AttributeTypeName(AttributeType: TXmlAttributeType): string;

implementation

function AttributeTypeName(AttributeType: TXmlAttributeType): string;
const
  Names: array[TXmlAttributeType] of string = ('CDATA', 'ID', 'IDREF', 'IDREFS', 'ENTITY', 'ENTITIES',
    'NMTOKEN', 'NMTOKENS', 'NOTATION', 'enumeration');
begin
  Result := Names[AttributeType];
end;

function TXmlAttributeDeclaration.AllowsValue(const Value: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Values) do
    if Values[Index] = Value then
      Exit(True);
  Result := False;
end;

function TXmlAttributeDeclaration.TypeName: string;
begin
  Result := AttributeTypeName(AttributeType);
end;

constructor TXmlElementDeclaration.Create(const AName: string);
begin
  inherited Create;
  Name := AName;
  FAttributes := TList.Create;
  FAttributeMap := TXmlNameMap.Create;
end;

destructor TXmlElementDeclaration.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FAttributes.Count - 1 do
    TXmlAttributeDeclaration(FAttributes[Index]).Free;
  FAttributes.Free;
  FAttributeMap.Free;
  FAutomaton.Free;
  Particle.Free;
  inherited Destroy;
end;

function TXmlElementDeclaration.GetAttribute(Index: Integer): TXmlAttributeDeclaration;
begin
  Result := TXmlAttributeDeclaration(FAttributes[Index]);
end;

function TXmlElementDeclaration.AddAttribute(Declaration: TXmlAttributeDeclaration): Boolean;
begin
  Result := FAttributeMap.Add(Declaration.Name, Declaration);
  if Result then
    FAttributes.Add(Declaration);
end;

function TXmlElementDeclaration.FindAttribute(const AttributeName: string): TXmlAttributeDeclaration;
begin
  Result := TXmlAttributeDeclaration(FAttributeMap.Find(AttributeName));
end;

function TXmlElementDeclaration.AttributeCount: Integer;
begin
  Result := FAttributes.Count;
end;

function TXmlElementDeclaration.AllowsMixedChild(const ChildName: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(MixedNames) do
    if MixedNames[Index] = ChildName then
      Exit(True);
  Result := False;
end;

function TXmlElementDeclaration.Automaton: TXmlContentAutomaton;
begin
  if (FAutomaton = nil) and (Particle <> nil) then
    FAutomaton := TXmlContentAutomaton.Create(Particle);
  Result := FAutomaton;
end;

function TXmlElementDeclaration.DescribeContent: string;
var
  Index: Integer;
begin
  case ContentType of
    ctEmpty: Result := 'EMPTY';
    ctAny: Result := 'ANY';
    ctMixed:
      begin
        Result := '(#PCDATA';
        for Index := 0 to High(MixedNames) do
          Result := Result + '|' + MixedNames[Index];
        Result := Result + ')';
        if MixedNames <> nil then
          Result := Result + '*';
      end;
    ctChildren:
      if Particle <> nil then
        Result := Particle.Describe
      else
        Result := '()';
  else
    Result := 'undeclared';
  end;
end;

function TXmlEntity.IsUnparsed: Boolean;
begin
  Result := NotationName <> '';
end;

constructor TXmlDtd.Create;
begin
  inherited Create;
  FElements := TList.Create;
  FGeneralEntities := TList.Create;
  FParameterEntities := TList.Create;
  FNotations := TList.Create;
  FElementMap := TXmlNameMap.Create;
  FGeneralEntityMap := TXmlNameMap.Create;
  FParameterEntityMap := TXmlNameMap.Create;
  FNotationMap := TXmlNameMap.Create;
end;

destructor TXmlDtd.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FElements.Count - 1 do
    TXmlElementDeclaration(FElements[Index]).Free;
  for Index := 0 to FGeneralEntities.Count - 1 do
    TXmlEntity(FGeneralEntities[Index]).Free;
  for Index := 0 to FParameterEntities.Count - 1 do
    TXmlEntity(FParameterEntities[Index]).Free;
  for Index := 0 to FNotations.Count - 1 do
    TXmlNotation(FNotations[Index]).Free;
  FElements.Free;
  FGeneralEntities.Free;
  FParameterEntities.Free;
  FNotations.Free;
  FElementMap.Free;
  FGeneralEntityMap.Free;
  FParameterEntityMap.Free;
  FNotationMap.Free;
  inherited Destroy;
end;

function TXmlDtd.GetElement(Index: Integer): TXmlElementDeclaration;
begin
  Result := TXmlElementDeclaration(FElements[Index]);
end;

function TXmlDtd.GetGeneralEntity(Index: Integer): TXmlEntity;
begin
  Result := TXmlEntity(FGeneralEntities[Index]);
end;

function TXmlDtd.GetNotation(Index: Integer): TXmlNotation;
begin
  Result := TXmlNotation(FNotations[Index]);
end;

function TXmlDtd.FindElement(const ElementName: string): TXmlElementDeclaration;
begin
  Result := TXmlElementDeclaration(FElementMap.Find(ElementName));
end;

function TXmlDtd.ElementEntry(const ElementName: string): TXmlElementDeclaration;
begin
  Result := FindElement(ElementName);
  if Result = nil then
  begin
    Result := TXmlElementDeclaration.Create(ElementName);
    FElementMap.Add(ElementName, Result);
    FElements.Add(Result);
  end;
end;

function TXmlDtd.FindAttribute(const ElementName, AttributeName: string): TXmlAttributeDeclaration;
var
  Element: TXmlElementDeclaration;
begin
  Element := FindElement(ElementName);
  if Element = nil then
    Result := nil
  else
    Result := Element.FindAttribute(AttributeName);
end;

function TXmlDtd.FindEntity(const EntityName: string; Parameter: Boolean): TXmlEntity;
begin
  if Parameter then
    Result := TXmlEntity(FParameterEntityMap.Find(EntityName))
  else
    Result := TXmlEntity(FGeneralEntityMap.Find(EntityName));
end;

function TXmlDtd.AddEntity(Entity: TXmlEntity): Boolean;
begin
  if Entity.IsParameter then
  begin
    Result := FParameterEntityMap.Add(Entity.Name, Entity);
    if Result then
      FParameterEntities.Add(Entity);
  end
  else
  begin
    Result := FGeneralEntityMap.Add(Entity.Name, Entity);
    if Result then
      FGeneralEntities.Add(Entity);
  end;
end;

function TXmlDtd.FindNotation(const NotationName: string): TXmlNotation;
begin
  Result := TXmlNotation(FNotationMap.Find(NotationName));
end;

function TXmlDtd.AddNotation(Notation: TXmlNotation): Boolean;
begin
  Result := FNotationMap.Add(Notation.Name, Notation);
  if Result then
    FNotations.Add(Notation);
end;

function TXmlDtd.ElementCount: Integer;
begin
  Result := FElements.Count;
end;

function TXmlDtd.GeneralEntityCount: Integer;
begin
  Result := FGeneralEntities.Count;
end;

function TXmlDtd.NotationCount: Integer;
begin
  Result := FNotations.Count;
end;

end.
