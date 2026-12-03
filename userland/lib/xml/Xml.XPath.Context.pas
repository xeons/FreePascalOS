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
  What an XPath expression is evaluated in: the context (a node, its
  position and the size of the set it is in) and the environment, which
  outlives single evaluations: the prefixes the expression's names may
  use (bound by the caller, not by the document), the variables, extra
  functions, and the namespace nodes XPath's data model has but the DOM
  does not (made on first use, one per binding in scope on an element,
  and kept until the environment is freed, so node-sets that hold them
  stay valid as long as it lives).

  EXPathError is how an expression that does not parse or cannot be
  evaluated is refused (EXmlError of kind xeXPath).
}
unit Xml.XPath.Context;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Xml.Errors,
  Xml.Characters,
  Xml.NameMaps,
  Xml.Dom,
  Xml.XPath.Values;

type
  EXPathError = class(EXmlError)
  public
    constructor CreateXPath(const Description: string);
  end;

  TXPathEnvironment = class;

  TXPathContext = record
    Node: TXmlNode;
    Position, Size: Integer;
    Environment: TXPathEnvironment;
  end;

  TXPathArguments = array of TXPathValue;

  TXPathFunction = function(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;

  TXPathEnvironment = class
  private
    FPrefixes, FUris: TStringList;
    FVariableNames: TStringList;
    FVariables: array of TXPathValue;
    FFunctionNames: TStringList;
    FFunctions: array of TXPathFunction;
    FNamespaceNodes: TXmlNameMap;
    FOwnedNodes: TList;
  public
    constructor Create;
    destructor Destroy; override;
    { Binds Prefix for names in expressions. }
    procedure RegisterNamespace(const Prefix, Uri: string);
    { The namespace Prefix is bound to; raises for an unbound prefix. }
    function ResolvePrefix(const Prefix: string): string;
    procedure SetVariable(const Name: string; const Value: TXPathValue);
    procedure SetStringVariable(const Name, Value: string);
    procedure SetNumberVariable(const Name: string; Value: Double);
    procedure SetBooleanVariable(const Name: string; Value: Boolean);
    procedure SetNodeSetVariable(const Name: string; const Nodes: TXmlNodeArray);
    { Raises for an unknown variable. }
    function GetVariable(const Name: string): TXPathValue;
    { An extra function (by its name as written, e.g. "my:f"). }
    procedure RegisterFunction(const Name: string; Implementation_: TXPathFunction);
    function FindFunction(const Name: string): TXPathFunction;
    { The namespace nodes of Element, in a stable order (xml first),
      kept for the environment's life (an environment is meant for one
      document that does not change meanwhile). }
    function NamespaceNodes(Element: TXmlElement): TXmlNodeArray;
  end;

function MakeContext(Node: TXmlNode; Position, Size: Integer; Environment: TXPathEnvironment): TXPathContext;

implementation

constructor EXPathError.CreateXPath(const Description: string);
begin
  CreateKind(xeXPath, Description);
end;

function MakeContext(Node: TXmlNode; Position, Size: Integer; Environment: TXPathEnvironment): TXPathContext;
begin
  Result.Node := Node;
  Result.Position := Position;
  Result.Size := Size;
  Result.Environment := Environment;
end;

type
  TNamespaceNodeList = class
  public
    Nodes: TXmlNodeArray;
  end;

constructor TXPathEnvironment.Create;
begin
  inherited Create;
  FPrefixes := TStringList.Create;
  FUris := TStringList.Create;
  FVariableNames := TStringList.Create;
  FFunctionNames := TStringList.Create;
  FPrefixes.CaseSensitive := True;
  FVariableNames.CaseSensitive := True;
  FFunctionNames.CaseSensitive := True;
  FNamespaceNodes := TXmlNameMap.Create;
  FOwnedNodes := TList.Create;
  RegisterNamespace('xml', XmlNamespaceUri);
end;

destructor TXPathEnvironment.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FOwnedNodes.Count - 1 do
    TObject(FOwnedNodes[Index]).Free;
  FOwnedNodes.Free;
  FNamespaceNodes.Free;
  FPrefixes.Free;
  FUris.Free;
  FVariableNames.Free;
  FFunctionNames.Free;
  inherited Destroy;
end;

procedure TXPathEnvironment.RegisterNamespace(const Prefix, Uri: string);
var
  Index: Integer;
begin
  Index := FPrefixes.IndexOf(Prefix);
  if Index >= 0 then
    FUris[Index] := Uri
  else
  begin
    FPrefixes.Add(Prefix);
    FUris.Add(Uri);
  end;
end;

function TXPathEnvironment.ResolvePrefix(const Prefix: string): string;
var
  Index: Integer;
begin
  Index := FPrefixes.IndexOf(Prefix);
  if Index < 0 then
    raise EXPathError.CreateXPath('the prefix "' + Prefix + '" is not bound to a namespace');
  Result := FUris[Index];
end;

procedure TXPathEnvironment.SetVariable(const Name: string; const Value: TXPathValue);
var
  Index: Integer;
begin
  Index := FVariableNames.IndexOf(Name);
  if Index < 0 then
  begin
    Index := FVariableNames.Add(Name);
    SetLength(FVariables, FVariableNames.Count);
  end;
  FVariables[Index] := Value;
end;

procedure TXPathEnvironment.SetStringVariable(const Name, Value: string);
begin
  SetVariable(Name, StringXPathValue(Value));
end;

procedure TXPathEnvironment.SetNumberVariable(const Name: string; Value: Double);
begin
  SetVariable(Name, NumberXPathValue(Value));
end;

procedure TXPathEnvironment.SetBooleanVariable(const Name: string; Value: Boolean);
begin
  SetVariable(Name, BooleanXPathValue(Value));
end;

procedure TXPathEnvironment.SetNodeSetVariable(const Name: string; const Nodes: TXmlNodeArray);
var
  Sorted: TXmlNodeArray;
begin
  Sorted := Copy(Nodes);
  SortDocumentOrder(Sorted);
  SetVariable(Name, NodeSetValue(Sorted));
end;

function TXPathEnvironment.GetVariable(const Name: string): TXPathValue;
var
  Index: Integer;
begin
  Index := FVariableNames.IndexOf(Name);
  if Index < 0 then
    raise EXPathError.CreateXPath('the variable $' + Name + ' is not set');
  Result := FVariables[Index];
end;

procedure TXPathEnvironment.RegisterFunction(const Name: string; Implementation_: TXPathFunction);
var
  Index: Integer;
begin
  Index := FFunctionNames.IndexOf(Name);
  if Index < 0 then
  begin
    Index := FFunctionNames.Add(Name);
    SetLength(FFunctions, FFunctionNames.Count);
  end;
  FFunctions[Index] := Implementation_;
end;

function TXPathEnvironment.FindFunction(const Name: string): TXPathFunction;
var
  Index: Integer;
begin
  Index := FFunctionNames.IndexOf(Name);
  if Index < 0 then
    Result := nil
  else
    Result := FFunctions[Index];
end;

function TXPathEnvironment.NamespaceNodes(Element: TXmlElement): TXmlNodeArray;
var
  Key: string;
  List: TNamespaceNodeList;
  Prefixes, Uris: TStringList;
  Chain: array of TXmlElement;
  Node: TXmlNode;
  Index, AttributeIndex, Found: Integer;
  Attribute: TXmlAttribute;
  Prefix: string;
  Namespace: TXmlNamespaceNode;
begin
  Key := IntToHex(PtrUInt(Element), 16);
  List := TNamespaceNodeList(FNamespaceNodes.Find(Key));
  if List <> nil then
    Exit(List.Nodes);
  Prefixes := TStringList.Create;
  Uris := TStringList.Create;
  try
    Prefixes.CaseSensitive := True;
    Prefixes.Add('xml');
    Uris.Add(XmlNamespaceUri);
    Chain := nil;
    Node := Element;
    while (Node <> nil) and (Node is TXmlElement) do
    begin
      SetLength(Chain, Length(Chain) + 1);
      Chain[High(Chain)] := TXmlElement(Node);
      Node := Node.ParentNode;
    end;
    for Index := High(Chain) downto 0 do
    begin
      if (Chain[Index].NamespaceUri <> '') and (Prefixes.IndexOf(Chain[Index].Prefix) < 0) then
      begin
        Prefixes.Add(Chain[Index].Prefix);
        Uris.Add(Chain[Index].NamespaceUri);
      end;
      for AttributeIndex := 0 to Chain[Index].AttributeCount - 1 do
      begin
        Attribute := Chain[Index].Attributes[AttributeIndex];
        if not Attribute.IsNamespaceDeclaration then
          Continue;
        if Attribute.Name = 'xmlns' then
          Prefix := ''
        else
          Prefix := Attribute.LocalName;
        Found := Prefixes.IndexOf(Prefix);
        if Found >= 0 then
          Uris[Found] := Attribute.Value
        else
        begin
          Prefixes.Add(Prefix);
          Uris.Add(Attribute.Value);
        end;
      end;
    end;
    List := TNamespaceNodeList.Create;
    FOwnedNodes.Add(List);
    for Index := 0 to Prefixes.Count - 1 do
    begin
      { An undeclared default namespace has no node. }
      if Uris[Index] = '' then
        Continue;
      Namespace := TXmlNamespaceNode.Create(Element, Prefixes[Index], Uris[Index], Length(List.Nodes));
      FOwnedNodes.Add(Namespace);
      SetLength(List.Nodes, Length(List.Nodes) + 1);
      List.Nodes[High(List.Nodes)] := Namespace;
    end;
    FNamespaceNodes.Add(Key, List);
    Result := List.Nodes;
  finally
    Prefixes.Free;
    Uris.Free;
  end;
end;

end.
