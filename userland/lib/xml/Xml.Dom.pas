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
  The document object model: a tree of nodes, every string UTF-8.

    TXmlDocument            the document; makes every other node
      TXmlDocumentType      name, identifiers, internal subset, the DTD
      TXmlElement           with its TXmlAttribute list
      TXmlText, TXmlCData, TXmlComment (TXmlCharacterData)
      TXmlProcessingInstruction
      TXmlDocumentFragment  a parentless list of nodes to insert at once
    TXmlNamespaceNode       XPath's namespace nodes (Xml.XPath makes them)

  Children are kept as a doubly linked list. A node belongs to the
  parent it is in and is freed with it; a node made by the document or
  taken out of the tree (RemoveChild, ReplaceChild) belongs to the
  caller until it is inserted somewhere. Insertions keep the tree
  well-formed: nothing goes inside itself or into a node that cannot
  have it (a document has one element and one document type, no text),
  nodes of another document are refused (ImportNode copies them), and
  EXmlError (xeUsage) says why.

  Nodes remember where in the source they came from (Line, Column), and
  the document numbers its nodes in document order on demand, which
  XPath sorts by; any change to the tree makes the numbering be
  renewed.
}
unit Xml.Dom;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Xml.Errors,
  Xml.Characters,
  Xml.Dtd;

type
  TXmlNodeType = (xntElement, xntAttribute, xntText, xntCData, xntProcessingInstruction, xntComment,
    xntDocument, xntDocumentType, xntDocumentFragment, xntNamespace);

  TXmlDocument = class;
  TXmlElement = class;
  TXmlNode = class;
  TXmlNodeArray = array of TXmlNode;

  TXmlNode = class
  private
    FOwnerDocument: TXmlDocument;
    FParent, FFirstChild, FLastChild, FPrevious, FNext: TXmlNode;
    FChildCount: Integer;
    FOrderIndex: Int64;
    FOrderStamp: LongWord;
    function GetParentElement: TXmlElement;
  protected
    function GetNodeName: string; virtual; abstract;
    function GetNodeValue: string; virtual;
    procedure SetNodeValue(const Value: string); virtual;
    function GetTextContent: string; virtual;
    procedure SetTextContent(const Value: string); virtual;
    function GetLocalName: string; virtual;
    function GetPrefix: string; virtual;
    function GetNamespaceUri: string; virtual;
    function AllowsChild(Child: TXmlNode): Boolean; virtual;
    procedure CheckInsertion(Child: TXmlNode; Reference: TXmlNode);
    procedure Changed;
    procedure LinkChild(Child, Reference: TXmlNode);
    procedure UnlinkChild(Child: TXmlNode);
    procedure CopyChildrenTo(Target: TXmlNode);
    procedure CollectText(var Buffer: TXmlTextBuffer); virtual;
  public
    Line, Column: Integer;
    constructor Create(Document: TXmlDocument);
    destructor Destroy; override;
    function NodeType: TXmlNodeType; virtual; abstract;
    function ChildAt(Index: Integer): TXmlNode;
    function HasChildNodes: Boolean;
    function AppendChild(Child: TXmlNode): TXmlNode;
    { Inserts Child before Reference (at the end when nil). A fragment's
      children are inserted instead of it (it is left empty). }
    function InsertBefore(Child, Reference: TXmlNode): TXmlNode;
    { Takes Child out; the caller owns it then. }
    function RemoveChild(Child: TXmlNode): TXmlNode;
    { Puts NewChild where OldChild was and gives OldChild to the caller. }
    function ReplaceChild(NewChild, OldChild: TXmlNode): TXmlNode;
    { Takes the node out of its parent (the caller owns it then). }
    procedure Detach;
    procedure RemoveAllChildren;
    { A copy owned by the caller (with the children when Deep). }
    function CloneNode(Deep: Boolean): TXmlNode; virtual; abstract;
    { The namespace Prefix is bound to here ('' for the default), '' when
      none. }
    function LookupNamespaceUri(const APrefix: string): string; virtual;
    { A prefix bound to Uri here; False when none. }
    function LookupPrefix(const Uri: string; out APrefix: string): Boolean; virtual;
    { The first child element (named Name, by qualified name, when it is
      not ''). }
    function FirstChildElement(const Name: string = ''): TXmlElement;
    function NextSiblingElement(const Name: string = ''): TXmlElement;
    function FirstChildElementNS(const ANamespaceUri, ALocalName: string): TXmlElement;
    { The node's place in document order (for sorting). }
    function DocumentOrder: Int64; virtual;
    { The node is Ancestor or inside it. }
    function IsInside(Ancestor: TXmlNode): Boolean;
    property NodeName: string read GetNodeName;
    property NodeValue: string read GetNodeValue write SetNodeValue;
    { The text of the node and everything in it (comments and PIs left
      out); setting it replaces the children with one text node. }
    property TextContent: string read GetTextContent write SetTextContent;
    property LocalName: string read GetLocalName;
    property Prefix: string read GetPrefix;
    property NamespaceUri: string read GetNamespaceUri;
    property OwnerDocument: TXmlDocument read FOwnerDocument;
    property ParentNode: TXmlNode read FParent;
    property ParentElement: TXmlElement read GetParentElement;
    property FirstChild: TXmlNode read FFirstChild;
    property LastChild: TXmlNode read FLastChild;
    property PreviousSibling: TXmlNode read FPrevious;
    property NextSibling: TXmlNode read FNext;
    property ChildCount: Integer read FChildCount;
  end;

  TXmlAttribute = class(TXmlNode)
  private
    FName, FLocalName, FPrefix, FNamespaceUri, FValue: string;
    FOwnerElement: TXmlElement;
  protected
    function GetNodeName: string; override;
    function GetNodeValue: string; override;
    procedure SetNodeValue(const Value: string); override;
    function GetTextContent: string; override;
    procedure SetTextContent(const Value: string); override;
    function GetLocalName: string; override;
    function GetPrefix: string; override;
    function GetNamespaceUri: string; override;
  public
    { False for a default the DTD supplied. }
    Specified: Boolean;
    { Declared of type ID in the DTD (or xml:id). }
    IsId: Boolean;
    function NodeType: TXmlNodeType; override;
    function CloneNode(Deep: Boolean): TXmlNode; override;
    function DocumentOrder: Int64; override;
    function IsNamespaceDeclaration: Boolean;
    property Name: string read FName;
    property Value: string read FValue write FValue;
    property OwnerElement: TXmlElement read FOwnerElement;
  end;

  TXmlElement = class(TXmlNode)
  private
    FName, FLocalName, FPrefix, FNamespaceUri: string;
    FAttributes: TList;
    function GetAttributeNode(Index: Integer): TXmlAttribute;
  protected
    function GetNodeName: string; override;
    function GetLocalName: string; override;
    function GetPrefix: string; override;
    function GetNamespaceUri: string; override;
    function AllowsChild(Child: TXmlNode): Boolean; override;
  public
    constructor Create(Document: TXmlDocument; const ANamespaceUri, QualifiedName: string);
    destructor Destroy; override;
    function NodeType: TXmlNodeType; override;
    function CloneNode(Deep: Boolean): TXmlNode; override;
    function AttributeCount: Integer;
    function FindAttribute(const QualifiedName: string): TXmlAttribute;
    function FindAttributeNS(const ANamespaceUri, ALocalName: string): TXmlAttribute;
    { '' when the attribute is not there. }
    function GetAttribute(const QualifiedName: string): string;
    function GetAttributeNS(const ANamespaceUri, ALocalName: string): string;
    function HasAttribute(const QualifiedName: string): Boolean;
    function HasAttributeNS(const ANamespaceUri, ALocalName: string): Boolean;
    { Sets the attribute, made when missing; the name must be a valid
      name (a QName when NamespaceUri is given). }
    function SetAttribute(const QualifiedName, Value: string): TXmlAttribute;
    function SetAttributeNS(const ANamespaceUri, QualifiedName, Value: string): TXmlAttribute;
    procedure RemoveAttribute(const QualifiedName: string);
    procedure RemoveAttributeNS(const ANamespaceUri, ALocalName: string);
    { Adds Attribute (owned by the element from now on), replacing the
      one with its name, which is freed. }
    procedure AddAttributeNode(Attribute: TXmlAttribute);
    { Takes Attribute out; the caller owns it then. }
    procedure RemoveAttributeNode(Attribute: TXmlAttribute);
    function LookupNamespaceUri(const APrefix: string): string; override;
    function LookupPrefix(const Uri: string; out APrefix: string): Boolean; override;
    { The elements inside, in document order, by qualified name ('*'
      for all). }
    function GetElementsByTagName(const Name: string): TXmlNodeArray;
    function GetElementsByTagNameNS(const ANamespaceUri, ALocalName: string): TXmlNodeArray;
    property Name: string read FName;
    property Attributes[Index: Integer]: TXmlAttribute read GetAttributeNode;
  end;

  TXmlCharacterData = class(TXmlNode)
  private
    FData: string;
  protected
    function GetNodeValue: string; override;
    procedure SetNodeValue(const Value: string); override;
    function GetTextContent: string; override;
    procedure SetTextContent(const Value: string); override;
  public
    constructor Create(Document: TXmlDocument; const Data: string);
    property Data: string read FData write FData;
  end;

  TXmlText = class(TXmlCharacterData)
  protected
    function GetNodeName: string; override;
    procedure CollectText(var Buffer: TXmlTextBuffer); override;
  public
    function NodeType: TXmlNodeType; override;
    function CloneNode(Deep: Boolean): TXmlNode; override;
    { The text is all white space. }
    function IsWhitespace: Boolean;
  end;

  TXmlCData = class(TXmlCharacterData)
  protected
    function GetNodeName: string; override;
    procedure CollectText(var Buffer: TXmlTextBuffer); override;
  public
    function NodeType: TXmlNodeType; override;
    function CloneNode(Deep: Boolean): TXmlNode; override;
  end;

  TXmlComment = class(TXmlCharacterData)
  protected
    function GetNodeName: string; override;
  public
    function NodeType: TXmlNodeType; override;
    function CloneNode(Deep: Boolean): TXmlNode; override;
  end;

  TXmlProcessingInstruction = class(TXmlNode)
  private
    FTarget, FData: string;
  protected
    function GetNodeName: string; override;
    function GetNodeValue: string; override;
    procedure SetNodeValue(const Value: string); override;
    function GetTextContent: string; override;
    procedure SetTextContent(const Value: string); override;
  public
    constructor Create(Document: TXmlDocument; const Target, Data: string);
    function NodeType: TXmlNodeType; override;
    function CloneNode(Deep: Boolean): TXmlNode; override;
    property Target: string read FTarget;
    property Data: string read FData write FData;
  end;

  TXmlDocumentType = class(TXmlNode)
  private
    FName, FPublicId, FSystemId, FInternalSubset: string;
    FDtd: TXmlDtd;
  protected
    function GetNodeName: string; override;
    function GetTextContent: string; override;
  public
    constructor Create(Document: TXmlDocument; const Name, PublicId, SystemId: string);
    destructor Destroy; override;
    function NodeType: TXmlNodeType; override;
    function CloneNode(Deep: Boolean): TXmlNode; override;
    { Owned from now on. }
    procedure SetDtd(Dtd: TXmlDtd);
    property Name: string read FName;
    property PublicId: string read FPublicId;
    property SystemId: string read FSystemId;
    property InternalSubset: string read FInternalSubset write FInternalSubset;
    { The declarations, when the document was parsed (nil otherwise). }
    property Dtd: TXmlDtd read FDtd;
  end;

  TXmlDocumentFragment = class(TXmlNode)
  protected
    function GetNodeName: string; override;
    function AllowsChild(Child: TXmlNode): Boolean; override;
  public
    function NodeType: TXmlNodeType; override;
    function CloneNode(Deep: Boolean): TXmlNode; override;
  end;

  { A namespace node of XPath: a binding in scope on Element. }
  TXmlNamespaceNode = class(TXmlNode)
  private
    FNamespacePrefix, FUri: string;
    FElement: TXmlElement;
    FIndex: Integer;
  protected
    function GetNodeName: string; override;
    function GetNodeValue: string; override;
    function GetTextContent: string; override;
    function GetLocalName: string; override;
  public
    constructor Create(Element: TXmlElement; const NamespacePrefix, Uri: string; Index: Integer);
    function NodeType: TXmlNodeType; override;
    function CloneNode(Deep: Boolean): TXmlNode; override;
    function DocumentOrder: Int64; override;
    property Element: TXmlElement read FElement;
    property NamespacePrefix: string read FNamespacePrefix;
    property Uri: string read FUri;
  end;

  TXmlDocument = class(TXmlNode)
  private
    FMutationStamp, FOrderedStamp: LongWord;
    FDocumentUri: string;
    function GetDocumentElement: TXmlElement;
    function GetDocumentType: TXmlDocumentType;
    procedure Renumber;
  protected
    function GetNodeName: string; override;
    function GetTextContent: string; override;
    procedure SetTextContent(const Value: string); override;
    function AllowsChild(Child: TXmlNode): Boolean; override;
  public
    XmlVersion, XmlEncoding: string;
    { '', 'yes' or 'no'. }
    XmlStandalone: string;
    constructor Create;
    function NodeType: TXmlNodeType; override;
    function CloneNode(Deep: Boolean): TXmlNode; override;
    function CreateElement(const QualifiedName: string): TXmlElement;
    function CreateElementNS(const ANamespaceUri, QualifiedName: string): TXmlElement;
    function CreateAttribute(const QualifiedName: string): TXmlAttribute;
    function CreateAttributeNS(const ANamespaceUri, QualifiedName: string): TXmlAttribute;
    function CreateTextNode(const Data: string): TXmlText;
    function CreateCDataSection(const Data: string): TXmlCData;
    function CreateComment(const Data: string): TXmlComment;
    function CreateProcessingInstruction(const Target, Data: string): TXmlProcessingInstruction;
    function CreateDocumentType(const Name, PublicId, SystemId: string): TXmlDocumentType;
    function CreateDocumentFragment: TXmlDocumentFragment;
    { A copy of a node of any document, owned by this one (and the
      caller until inserted). }
    function ImportNode(Node: TXmlNode; Deep: Boolean): TXmlNode;
    { The element with this ID (an attribute of type ID, or xml:id). }
    function GetElementById(const Id: string): TXmlElement;
    { Numbers the nodes in document order if the tree changed. }
    procedure EnsureDocumentOrder;
    property DocumentElement: TXmlElement read GetDocumentElement;
    property DocumentType: TXmlDocumentType read GetDocumentType;
    property DocumentUri: string read FDocumentUri write FDocumentUri;
  end;

function XmlNodeTypeName(NodeType: TXmlNodeType): string;
{ Compares A and B in document order (both in the same document):
  negative when A comes first. }
function CompareDocumentOrder(A, B: TXmlNode): Integer;

implementation

procedure UsageError(const Reason: string);
begin
  raise EXmlError.CreateKind(xeUsage, Reason);
end;

function XmlNodeTypeName(NodeType: TXmlNodeType): string;
const
  Names: array[TXmlNodeType] of string = ('element', 'attribute', 'text', 'CDATA section',
    'processing instruction', 'comment', 'document', 'document type', 'document fragment', 'namespace');
begin
  Result := Names[NodeType];
end;

function CompareDocumentOrder(A, B: TXmlNode): Integer;
var
  OrderA, OrderB: Int64;
begin
  if A = B then
    Exit(0);
  OrderA := A.DocumentOrder;
  OrderB := B.DocumentOrder;
  if OrderA < OrderB then
    Result := -1
  else if OrderA > OrderB then
    Result := 1
  else if PtrUInt(A) < PtrUInt(B) then
    Result := -1
  else
    Result := 1;
end;

{ TXmlNode }

constructor TXmlNode.Create(Document: TXmlDocument);
begin
  inherited Create;
  FOwnerDocument := Document;
end;

destructor TXmlNode.Destroy;
var
  Child, Next: TXmlNode;
begin
  Child := FFirstChild;
  while Child <> nil do
  begin
    Next := Child.FNext;
    Child.FParent := nil;
    Child.Free;
    Child := Next;
  end;
  FFirstChild := nil;
  FLastChild := nil;
  inherited Destroy;
end;

function TXmlNode.GetNodeValue: string;
begin
  Result := '';
end;

procedure TXmlNode.SetNodeValue(const Value: string);
begin
end;

procedure TXmlNode.CollectText(var Buffer: TXmlTextBuffer);
var
  Child: TXmlNode;
begin
  Child := FFirstChild;
  while Child <> nil do
  begin
    Child.CollectText(Buffer);
    Child := Child.FNext;
  end;
end;

function TXmlNode.GetTextContent: string;
var
  Buffer: TXmlTextBuffer;
begin
  Buffer.Clear;
  CollectText(Buffer);
  Result := Buffer.ToString;
end;

procedure TXmlNode.SetTextContent(const Value: string);
begin
  RemoveAllChildren;
  if Value <> '' then
    AppendChild(FOwnerDocument.CreateTextNode(Value));
end;

function TXmlNode.GetLocalName: string;
begin
  Result := '';
end;

function TXmlNode.GetPrefix: string;
begin
  Result := '';
end;

function TXmlNode.GetNamespaceUri: string;
begin
  Result := '';
end;

function TXmlNode.GetParentElement: TXmlElement;
begin
  if (FParent <> nil) and (FParent is TXmlElement) then
    Result := TXmlElement(FParent)
  else
    Result := nil;
end;

function TXmlNode.AllowsChild(Child: TXmlNode): Boolean;
begin
  Result := False;
end;

procedure TXmlNode.Changed;
begin
  if FOwnerDocument <> nil then
    Inc(FOwnerDocument.FMutationStamp)
  else if Self is TXmlDocument then
    Inc(TXmlDocument(Self).FMutationStamp);
end;

function TXmlNode.IsInside(Ancestor: TXmlNode): Boolean;
var
  Node: TXmlNode;
begin
  Node := Self;
  while Node <> nil do
  begin
    if Node = Ancestor then
      Exit(True);
    Node := Node.FParent;
  end;
  Result := False;
end;

procedure TXmlNode.CheckInsertion(Child: TXmlNode; Reference: TXmlNode);
var
  Document: TXmlDocument;
begin
  if Child = nil then
    UsageError('no node to insert');
  if (Reference <> nil) and (Reference.FParent <> Self) then
    UsageError('the reference node is not a child of the node inserted into');
  if Self is TXmlDocument then
    Document := TXmlDocument(Self)
  else
    Document := FOwnerDocument;
  if Child.FOwnerDocument <> Document then
    UsageError('the node belongs to another document (import it first)');
  if IsInside(Child) then
    UsageError('a node cannot be inserted inside itself');
  if Child is TXmlDocumentFragment then
    Exit;
  if not AllowsChild(Child) then
    UsageError('a ' + XmlNodeTypeName(Child.NodeType) + ' cannot be a child of a ' +
      XmlNodeTypeName(NodeType));
end;

procedure TXmlNode.LinkChild(Child, Reference: TXmlNode);
begin
  if Child.FParent <> nil then
    Child.FParent.UnlinkChild(Child);
  Child.FParent := Self;
  if Reference = nil then
  begin
    Child.FPrevious := FLastChild;
    Child.FNext := nil;
    if FLastChild <> nil then
      FLastChild.FNext := Child
    else
      FFirstChild := Child;
    FLastChild := Child;
  end
  else
  begin
    Child.FNext := Reference;
    Child.FPrevious := Reference.FPrevious;
    if Reference.FPrevious <> nil then
      Reference.FPrevious.FNext := Child
    else
      FFirstChild := Child;
    Reference.FPrevious := Child;
  end;
  Inc(FChildCount);
  Changed;
end;

procedure TXmlNode.UnlinkChild(Child: TXmlNode);
begin
  if Child.FPrevious <> nil then
    Child.FPrevious.FNext := Child.FNext
  else
    FFirstChild := Child.FNext;
  if Child.FNext <> nil then
    Child.FNext.FPrevious := Child.FPrevious
  else
    FLastChild := Child.FPrevious;
  Child.FPrevious := nil;
  Child.FNext := nil;
  Child.FParent := nil;
  Dec(FChildCount);
  Changed;
end;

function TXmlNode.ChildAt(Index: Integer): TXmlNode;
begin
  Result := FFirstChild;
  while (Result <> nil) and (Index > 0) do
  begin
    Result := Result.FNext;
    Dec(Index);
  end;
end;

function TXmlNode.HasChildNodes: Boolean;
begin
  Result := FFirstChild <> nil;
end;

function TXmlNode.AppendChild(Child: TXmlNode): TXmlNode;
begin
  Result := InsertBefore(Child, nil);
end;

function TXmlNode.InsertBefore(Child, Reference: TXmlNode): TXmlNode;
var
  Moving, Next: TXmlNode;
begin
  if Child = Reference then
    Exit(Child);
  CheckInsertion(Child, Reference);
  if Child is TXmlDocumentFragment then
  begin
    Moving := Child.FFirstChild;
    while Moving <> nil do
      begin
        Next := Moving.FNext;
        CheckInsertion(Moving, Reference);
        Moving := Next;
      end;
    Moving := Child.FFirstChild;
    while Moving <> nil do
    begin
      Next := Moving.FNext;
      LinkChild(Moving, Reference);
      Moving := Next;
    end;
    Exit(Child);
  end;
  LinkChild(Child, Reference);
  Result := Child;
end;

function TXmlNode.RemoveChild(Child: TXmlNode): TXmlNode;
begin
  if (Child = nil) or (Child.FParent <> Self) then
    UsageError('the node to remove is not a child of this node');
  UnlinkChild(Child);
  Result := Child;
end;

function TXmlNode.ReplaceChild(NewChild, OldChild: TXmlNode): TXmlNode;
var
  Reference: TXmlNode;
begin
  if (OldChild = nil) or (OldChild.FParent <> Self) then
    UsageError('the node to replace is not a child of this node');
  if NewChild = OldChild then
    Exit(OldChild);
  Reference := OldChild.FNext;
  if Reference = NewChild then
    Reference := NewChild.FNext;
  UnlinkChild(OldChild);
  try
    InsertBefore(NewChild, Reference);
  except
    LinkChild(OldChild, Reference);
    raise;
  end;
  Result := OldChild;
end;

procedure TXmlNode.Detach;
begin
  if FParent <> nil then
    FParent.UnlinkChild(Self);
end;

procedure TXmlNode.RemoveAllChildren;
var
  Child: TXmlNode;
begin
  while FFirstChild <> nil do
  begin
    Child := FFirstChild;
    UnlinkChild(Child);
    Child.Free;
  end;
end;

procedure TXmlNode.CopyChildrenTo(Target: TXmlNode);
var
  Child: TXmlNode;
begin
  Child := FFirstChild;
  while Child <> nil do
  begin
    Target.LinkChild(Child.CloneNode(True), nil);
    Child := Child.FNext;
  end;
end;

function TXmlNode.LookupNamespaceUri(const APrefix: string): string;
begin
  if FParent <> nil then
    Result := FParent.LookupNamespaceUri(APrefix)
  else
    Result := '';
end;

function TXmlNode.LookupPrefix(const Uri: string; out APrefix: string): Boolean;
begin
  if FParent <> nil then
    Result := FParent.LookupPrefix(Uri, APrefix)
  else
  begin
    APrefix := '';
    Result := False;
  end;
end;

function TXmlNode.FirstChildElement(const Name: string): TXmlElement;
var
  Child: TXmlNode;
begin
  Child := FFirstChild;
  while Child <> nil do
  begin
    if (Child is TXmlElement) and ((Name = '') or (TXmlElement(Child).FName = Name)) then
      Exit(TXmlElement(Child));
    Child := Child.FNext;
  end;
  Result := nil;
end;

function TXmlNode.NextSiblingElement(const Name: string): TXmlElement;
var
  Sibling: TXmlNode;
begin
  Sibling := FNext;
  while Sibling <> nil do
  begin
    if (Sibling is TXmlElement) and ((Name = '') or (TXmlElement(Sibling).FName = Name)) then
      Exit(TXmlElement(Sibling));
    Sibling := Sibling.FNext;
  end;
  Result := nil;
end;

function TXmlNode.FirstChildElementNS(const ANamespaceUri, ALocalName: string): TXmlElement;
var
  Child: TXmlNode;
begin
  Child := FFirstChild;
  while Child <> nil do
  begin
    if (Child is TXmlElement) and (TXmlElement(Child).FLocalName = ALocalName) and
      (TXmlElement(Child).FNamespaceUri = ANamespaceUri) then
      Exit(TXmlElement(Child));
    Child := Child.FNext;
  end;
  Result := nil;
end;

function TXmlNode.DocumentOrder: Int64;
begin
  if FOwnerDocument <> nil then
  begin
    FOwnerDocument.EnsureDocumentOrder;
    if FOrderStamp = FOwnerDocument.FOrderedStamp then
      Exit(FOrderIndex);
  end
  else if Self is TXmlDocument then
    Exit(0);
  { Not in the document's tree: after everything that is. }
  Result := High(Int64) div 2;
end;

{ TXmlAttribute }

function TXmlAttribute.GetNodeName: string;
begin
  Result := FName;
end;

function TXmlAttribute.GetNodeValue: string;
begin
  Result := FValue;
end;

procedure TXmlAttribute.SetNodeValue(const Value: string);
begin
  FValue := Value;
end;

function TXmlAttribute.GetTextContent: string;
begin
  Result := FValue;
end;

procedure TXmlAttribute.SetTextContent(const Value: string);
begin
  FValue := Value;
end;

function TXmlAttribute.GetLocalName: string;
begin
  Result := FLocalName;
end;

function TXmlAttribute.GetPrefix: string;
begin
  Result := FPrefix;
end;

function TXmlAttribute.GetNamespaceUri: string;
begin
  Result := FNamespaceUri;
end;

function TXmlAttribute.NodeType: TXmlNodeType;
begin
  Result := xntAttribute;
end;

function TXmlAttribute.CloneNode(Deep: Boolean): TXmlNode;
var
  Copy: TXmlAttribute;
begin
  Copy := TXmlAttribute.Create(FOwnerDocument);
  Copy.FName := FName;
  Copy.FLocalName := FLocalName;
  Copy.FPrefix := FPrefix;
  Copy.FNamespaceUri := FNamespaceUri;
  Copy.FValue := FValue;
  Copy.Specified := True;
  Copy.IsId := IsId;
  Copy.Line := Line;
  Copy.Column := Column;
  Result := Copy;
end;

function TXmlAttribute.DocumentOrder: Int64;
begin
  if (FOwnerElement <> nil) and (FOwnerDocument <> nil) then
  begin
    FOwnerDocument.EnsureDocumentOrder;
    if FOrderStamp = FOwnerDocument.FOrderedStamp then
      Exit(FOrderIndex);
  end;
  Result := High(Int64) div 2;
end;

function TXmlAttribute.IsNamespaceDeclaration: Boolean;
begin
  Result := FNamespaceUri = XmlnsNamespaceUri;
end;

{ TXmlElement }

constructor TXmlElement.Create(Document: TXmlDocument; const ANamespaceUri, QualifiedName: string);
begin
  inherited Create(Document);
  FName := QualifiedName;
  FNamespaceUri := ANamespaceUri;
  SplitQualifiedName(QualifiedName, FPrefix, FLocalName);
  FAttributes := TList.Create;
end;

destructor TXmlElement.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FAttributes.Count - 1 do
    TXmlAttribute(FAttributes[Index]).Free;
  FAttributes.Free;
  inherited Destroy;
end;

function TXmlElement.GetNodeName: string;
begin
  Result := FName;
end;

function TXmlElement.GetLocalName: string;
begin
  Result := FLocalName;
end;

function TXmlElement.GetPrefix: string;
begin
  Result := FPrefix;
end;

function TXmlElement.GetNamespaceUri: string;
begin
  Result := FNamespaceUri;
end;

function TXmlElement.AllowsChild(Child: TXmlNode): Boolean;
begin
  Result := Child.NodeType in [xntElement, xntText, xntCData, xntComment, xntProcessingInstruction];
end;

function TXmlElement.NodeType: TXmlNodeType;
begin
  Result := xntElement;
end;

function TXmlElement.CloneNode(Deep: Boolean): TXmlNode;
var
  Copy: TXmlElement;
  Index: Integer;
  Attribute: TXmlAttribute;
begin
  Copy := TXmlElement.Create(FOwnerDocument, FNamespaceUri, FName);
  Copy.Line := Line;
  Copy.Column := Column;
  for Index := 0 to FAttributes.Count - 1 do
  begin
    Attribute := TXmlAttribute(TXmlAttribute(FAttributes[Index]).CloneNode(False));
    Attribute.Specified := TXmlAttribute(FAttributes[Index]).Specified;
    Attribute.FOwnerElement := Copy;
    Copy.FAttributes.Add(Attribute);
  end;
  if Deep then
    CopyChildrenTo(Copy);
  Result := Copy;
end;

function TXmlElement.GetAttributeNode(Index: Integer): TXmlAttribute;
begin
  Result := TXmlAttribute(FAttributes[Index]);
end;

function TXmlElement.AttributeCount: Integer;
begin
  Result := FAttributes.Count;
end;

function TXmlElement.FindAttribute(const QualifiedName: string): TXmlAttribute;
var
  Index: Integer;
begin
  for Index := 0 to FAttributes.Count - 1 do
    if TXmlAttribute(FAttributes[Index]).FName = QualifiedName then
      Exit(TXmlAttribute(FAttributes[Index]));
  Result := nil;
end;

function TXmlElement.FindAttributeNS(const ANamespaceUri, ALocalName: string): TXmlAttribute;
var
  Index: Integer;
  Attribute: TXmlAttribute;
begin
  for Index := 0 to FAttributes.Count - 1 do
  begin
    Attribute := TXmlAttribute(FAttributes[Index]);
    if (Attribute.FLocalName = ALocalName) and (Attribute.FNamespaceUri = ANamespaceUri) then
      Exit(Attribute);
  end;
  Result := nil;
end;

function TXmlElement.GetAttribute(const QualifiedName: string): string;
var
  Attribute: TXmlAttribute;
begin
  Attribute := FindAttribute(QualifiedName);
  if Attribute = nil then
    Result := ''
  else
    Result := Attribute.FValue;
end;

function TXmlElement.GetAttributeNS(const ANamespaceUri, ALocalName: string): string;
var
  Attribute: TXmlAttribute;
begin
  Attribute := FindAttributeNS(ANamespaceUri, ALocalName);
  if Attribute = nil then
    Result := ''
  else
    Result := Attribute.FValue;
end;

function TXmlElement.HasAttribute(const QualifiedName: string): Boolean;
begin
  Result := FindAttribute(QualifiedName) <> nil;
end;

function TXmlElement.HasAttributeNS(const ANamespaceUri, ALocalName: string): Boolean;
begin
  Result := FindAttributeNS(ANamespaceUri, ALocalName) <> nil;
end;

function TXmlElement.SetAttribute(const QualifiedName, Value: string): TXmlAttribute;
begin
  Result := FindAttribute(QualifiedName);
  if Result = nil then
  begin
    Result := FOwnerDocument.CreateAttribute(QualifiedName);
    Result.FOwnerElement := Self;
    FAttributes.Add(Result);
    Changed;
  end;
  Result.FValue := Value;
  Result.Specified := True;
end;

function TXmlElement.SetAttributeNS(const ANamespaceUri, QualifiedName, Value: string): TXmlAttribute;
var
  APrefix, ALocalName: string;
begin
  SplitQualifiedName(QualifiedName, APrefix, ALocalName);
  Result := FindAttributeNS(ANamespaceUri, ALocalName);
  if Result = nil then
  begin
    Result := FOwnerDocument.CreateAttributeNS(ANamespaceUri, QualifiedName);
    Result.FOwnerElement := Self;
    FAttributes.Add(Result);
    Changed;
  end
  else if Result.FName <> QualifiedName then
  begin
    Result.FName := QualifiedName;
    Result.FPrefix := APrefix;
  end;
  Result.FValue := Value;
  Result.Specified := True;
end;

procedure TXmlElement.RemoveAttribute(const QualifiedName: string);
var
  Attribute: TXmlAttribute;
begin
  Attribute := FindAttribute(QualifiedName);
  if Attribute <> nil then
  begin
    RemoveAttributeNode(Attribute);
    Attribute.Free;
  end;
end;

procedure TXmlElement.RemoveAttributeNS(const ANamespaceUri, ALocalName: string);
var
  Attribute: TXmlAttribute;
begin
  Attribute := FindAttributeNS(ANamespaceUri, ALocalName);
  if Attribute <> nil then
  begin
    RemoveAttributeNode(Attribute);
    Attribute.Free;
  end;
end;

procedure TXmlElement.AddAttributeNode(Attribute: TXmlAttribute);
var
  Existing: TXmlAttribute;
begin
  if Attribute.FOwnerDocument <> FOwnerDocument then
    UsageError('the attribute belongs to another document');
  if Attribute.FOwnerElement = Self then
    Exit;
  if Attribute.FOwnerElement <> nil then
    UsageError('the attribute belongs to another element');
  if Attribute.FNamespaceUri <> '' then
    Existing := FindAttributeNS(Attribute.FNamespaceUri, Attribute.FLocalName)
  else
    Existing := FindAttribute(Attribute.FName);
  if Existing <> nil then
  begin
    FAttributes[FAttributes.IndexOf(Existing)] := Attribute;
    Existing.FOwnerElement := nil;
    Existing.Free;
  end
  else
    FAttributes.Add(Attribute);
  Attribute.FOwnerElement := Self;
  Changed;
end;

procedure TXmlElement.RemoveAttributeNode(Attribute: TXmlAttribute);
var
  Index: Integer;
begin
  Index := FAttributes.IndexOf(Attribute);
  if Index < 0 then
    UsageError('the attribute is not one of this element''s');
  FAttributes.Delete(Index);
  Attribute.FOwnerElement := nil;
  Changed;
end;

function TXmlElement.LookupNamespaceUri(const APrefix: string): string;
var
  Index: Integer;
  Attribute: TXmlAttribute;
begin
  if APrefix = 'xml' then
    Exit(XmlNamespaceUri);
  if APrefix = 'xmlns' then
    Exit(XmlnsNamespaceUri);
  if (FPrefix = APrefix) and (FNamespaceUri <> '') then
    Exit(FNamespaceUri);
  for Index := 0 to FAttributes.Count - 1 do
  begin
    Attribute := TXmlAttribute(FAttributes[Index]);
    if APrefix = '' then
    begin
      if Attribute.FName = 'xmlns' then
        Exit(Attribute.FValue);
    end
    else if (Attribute.FPrefix = 'xmlns') and (Attribute.FLocalName = APrefix) then
      Exit(Attribute.FValue);
  end;
  if (APrefix = '') and (FPrefix = '') then
    Exit(FNamespaceUri);
  Result := inherited LookupNamespaceUri(APrefix);
end;

function TXmlElement.LookupPrefix(const Uri: string; out APrefix: string): Boolean;
var
  Node: TXmlNode;
  Element: TXmlElement;
  Index: Integer;
  Attribute: TXmlAttribute;
begin
  APrefix := '';
  if Uri = '' then
    Exit(False);
  if Uri = XmlNamespaceUri then
  begin
    APrefix := 'xml';
    Exit(True);
  end;
  Node := Self;
  while (Node <> nil) and (Node is TXmlElement) do
  begin
    Element := TXmlElement(Node);
    if (Element.FNamespaceUri = Uri) and (Element.FPrefix <> '') and
      (LookupNamespaceUri(Element.FPrefix) = Uri) then
    begin
      APrefix := Element.FPrefix;
      Exit(True);
    end;
    for Index := 0 to Element.FAttributes.Count - 1 do
    begin
      Attribute := TXmlAttribute(Element.FAttributes[Index]);
      if (Attribute.FPrefix = 'xmlns') and (Attribute.FValue = Uri) and
        (LookupNamespaceUri(Attribute.FLocalName) = Uri) then
      begin
        APrefix := Attribute.FLocalName;
        Exit(True);
      end;
    end;
    Node := Node.FParent;
  end;
  Result := False;
end;

procedure CollectElements(Node: TXmlNode; const NamespaceUri, Name: string; ByNamespace: Boolean;
  var Found: TXmlNodeArray; var Count: Integer);
var
  Child: TXmlNode;
  Matches: Boolean;
begin
  Child := Node.FirstChild;
  while Child <> nil do
  begin
    if Child is TXmlElement then
    begin
      if ByNamespace then
        Matches := ((NamespaceUri = '*') or (TXmlElement(Child).NamespaceUri = NamespaceUri)) and
          ((Name = '*') or (TXmlElement(Child).LocalName = Name))
      else
        Matches := (Name = '*') or (TXmlElement(Child).Name = Name);
      if Matches then
      begin
        if Count = Length(Found) then
          SetLength(Found, Count * 2 + 8);
        Found[Count] := Child;
        Inc(Count);
      end;
      CollectElements(Child, NamespaceUri, Name, ByNamespace, Found, Count);
    end;
    Child := Child.NextSibling;
  end;
end;

function TXmlElement.GetElementsByTagName(const Name: string): TXmlNodeArray;
var
  Count: Integer;
begin
  Result := nil;
  Count := 0;
  CollectElements(Self, '', Name, False, Result, Count);
  SetLength(Result, Count);
end;

function TXmlElement.GetElementsByTagNameNS(const ANamespaceUri, ALocalName: string): TXmlNodeArray;
var
  Count: Integer;
begin
  Result := nil;
  Count := 0;
  CollectElements(Self, ANamespaceUri, ALocalName, True, Result, Count);
  SetLength(Result, Count);
end;

{ TXmlCharacterData }

constructor TXmlCharacterData.Create(Document: TXmlDocument; const Data: string);
begin
  inherited Create(Document);
  FData := Data;
end;

function TXmlCharacterData.GetNodeValue: string;
begin
  Result := FData;
end;

procedure TXmlCharacterData.SetNodeValue(const Value: string);
begin
  FData := Value;
end;

function TXmlCharacterData.GetTextContent: string;
begin
  Result := FData;
end;

procedure TXmlCharacterData.SetTextContent(const Value: string);
begin
  FData := Value;
end;

function TXmlText.GetNodeName: string;
begin
  Result := '#text';
end;

procedure TXmlText.CollectText(var Buffer: TXmlTextBuffer);
begin
  Buffer.Append(FData);
end;

function TXmlText.NodeType: TXmlNodeType;
begin
  Result := xntText;
end;

function TXmlText.CloneNode(Deep: Boolean): TXmlNode;
begin
  Result := TXmlText.Create(FOwnerDocument, FData);
  Result.Line := Line;
  Result.Column := Column;
end;

function TXmlText.IsWhitespace: Boolean;
begin
  Result := IsAllWhitespace(FData);
end;

function TXmlCData.GetNodeName: string;
begin
  Result := '#cdata-section';
end;

procedure TXmlCData.CollectText(var Buffer: TXmlTextBuffer);
begin
  Buffer.Append(FData);
end;

function TXmlCData.NodeType: TXmlNodeType;
begin
  Result := xntCData;
end;

function TXmlCData.CloneNode(Deep: Boolean): TXmlNode;
begin
  Result := TXmlCData.Create(FOwnerDocument, FData);
  Result.Line := Line;
  Result.Column := Column;
end;

function TXmlComment.GetNodeName: string;
begin
  Result := '#comment';
end;

function TXmlComment.NodeType: TXmlNodeType;
begin
  Result := xntComment;
end;

function TXmlComment.CloneNode(Deep: Boolean): TXmlNode;
begin
  Result := TXmlComment.Create(FOwnerDocument, FData);
  Result.Line := Line;
  Result.Column := Column;
end;

{ TXmlProcessingInstruction }

constructor TXmlProcessingInstruction.Create(Document: TXmlDocument; const Target, Data: string);
begin
  inherited Create(Document);
  FTarget := Target;
  FData := Data;
end;

function TXmlProcessingInstruction.GetNodeName: string;
begin
  Result := FTarget;
end;

function TXmlProcessingInstruction.GetNodeValue: string;
begin
  Result := FData;
end;

procedure TXmlProcessingInstruction.SetNodeValue(const Value: string);
begin
  FData := Value;
end;

function TXmlProcessingInstruction.GetTextContent: string;
begin
  Result := FData;
end;

procedure TXmlProcessingInstruction.SetTextContent(const Value: string);
begin
  FData := Value;
end;

function TXmlProcessingInstruction.NodeType: TXmlNodeType;
begin
  Result := xntProcessingInstruction;
end;

function TXmlProcessingInstruction.CloneNode(Deep: Boolean): TXmlNode;
begin
  Result := TXmlProcessingInstruction.Create(FOwnerDocument, FTarget, FData);
  Result.Line := Line;
  Result.Column := Column;
end;

{ TXmlDocumentType }

constructor TXmlDocumentType.Create(Document: TXmlDocument; const Name, PublicId, SystemId: string);
begin
  inherited Create(Document);
  FName := Name;
  FPublicId := PublicId;
  FSystemId := SystemId;
end;

destructor TXmlDocumentType.Destroy;
begin
  FDtd.Free;
  inherited Destroy;
end;

function TXmlDocumentType.GetNodeName: string;
begin
  Result := FName;
end;

function TXmlDocumentType.GetTextContent: string;
begin
  Result := '';
end;

function TXmlDocumentType.NodeType: TXmlNodeType;
begin
  Result := xntDocumentType;
end;

function TXmlDocumentType.CloneNode(Deep: Boolean): TXmlNode;
var
  Copy: TXmlDocumentType;
begin
  Copy := TXmlDocumentType.Create(FOwnerDocument, FName, FPublicId, FSystemId);
  Copy.FInternalSubset := FInternalSubset;
  Copy.Line := Line;
  Copy.Column := Column;
  Result := Copy;
end;

procedure TXmlDocumentType.SetDtd(Dtd: TXmlDtd);
begin
  if Dtd <> FDtd then
    FDtd.Free;
  FDtd := Dtd;
end;

{ TXmlDocumentFragment }

function TXmlDocumentFragment.GetNodeName: string;
begin
  Result := '#document-fragment';
end;

function TXmlDocumentFragment.AllowsChild(Child: TXmlNode): Boolean;
begin
  Result := Child.NodeType in [xntElement, xntText, xntCData, xntComment, xntProcessingInstruction];
end;

function TXmlDocumentFragment.NodeType: TXmlNodeType;
begin
  Result := xntDocumentFragment;
end;

function TXmlDocumentFragment.CloneNode(Deep: Boolean): TXmlNode;
begin
  Result := TXmlDocumentFragment.Create(FOwnerDocument);
  if Deep then
    CopyChildrenTo(Result);
end;

{ TXmlNamespaceNode }

constructor TXmlNamespaceNode.Create(Element: TXmlElement; const NamespacePrefix, Uri: string; Index: Integer);
begin
  inherited Create(Element.OwnerDocument);
  FElement := Element;
  FNamespacePrefix := NamespacePrefix;
  FUri := Uri;
  FIndex := Index;
end;

function TXmlNamespaceNode.GetNodeName: string;
begin
  Result := FNamespacePrefix;
end;

function TXmlNamespaceNode.GetNodeValue: string;
begin
  Result := FUri;
end;

function TXmlNamespaceNode.GetTextContent: string;
begin
  Result := FUri;
end;

function TXmlNamespaceNode.GetLocalName: string;
begin
  Result := FNamespacePrefix;
end;

function TXmlNamespaceNode.NodeType: TXmlNodeType;
begin
  Result := xntNamespace;
end;

function TXmlNamespaceNode.CloneNode(Deep: Boolean): TXmlNode;
begin
  Result := TXmlNamespaceNode.Create(FElement, FNamespacePrefix, FUri, FIndex);
end;

function TXmlNamespaceNode.DocumentOrder: Int64;
begin
  { Right after the element, before its attributes (which are numbered
    with room for the element's namespace nodes). }
  Result := FElement.DocumentOrder + 1 + FIndex;
end;

{ TXmlDocument }

constructor TXmlDocument.Create;
begin
  inherited Create(nil);
  FMutationStamp := 1;
end;

function TXmlDocument.GetNodeName: string;
begin
  Result := '#document';
end;

function TXmlDocument.GetTextContent: string;
begin
  Result := '';
end;

procedure TXmlDocument.SetTextContent(const Value: string);
begin
end;

function TXmlDocument.AllowsChild(Child: TXmlNode): Boolean;
var
  Node: TXmlNode;
begin
  case Child.NodeType of
    xntComment, xntProcessingInstruction:
      Result := True;
    xntElement:
      begin
        Node := FFirstChild;
        while Node <> nil do
        begin
          if (Node is TXmlElement) and (Node <> Child) then
            Exit(False);
          Node := Node.FNext;
        end;
        Result := True;
      end;
    xntDocumentType:
      begin
        Result := (DocumentType = nil) or (DocumentType = Child);
        if Result and (DocumentElement <> nil) then
          Result := False;
      end;
  else
    Result := False;
  end;
end;

function TXmlDocument.NodeType: TXmlNodeType;
begin
  Result := xntDocument;
end;

function TXmlDocument.CloneNode(Deep: Boolean): TXmlNode;
var
  Copy: TXmlDocument;
  Child: TXmlNode;
begin
  Copy := TXmlDocument.Create;
  Copy.XmlVersion := XmlVersion;
  Copy.XmlEncoding := XmlEncoding;
  Copy.XmlStandalone := XmlStandalone;
  Copy.FDocumentUri := FDocumentUri;
  if Deep then
  begin
    Child := FFirstChild;
    while Child <> nil do
    begin
      Copy.LinkChild(Copy.ImportNode(Child, True), nil);
      Child := Child.FNext;
    end;
  end;
  Result := Copy;
end;

function TXmlDocument.GetDocumentElement: TXmlElement;
begin
  Result := FirstChildElement;
end;

function TXmlDocument.GetDocumentType: TXmlDocumentType;
var
  Child: TXmlNode;
begin
  Child := FFirstChild;
  while Child <> nil do
  begin
    if Child is TXmlDocumentType then
      Exit(TXmlDocumentType(Child));
    Child := Child.FNext;
  end;
  Result := nil;
end;

function TXmlDocument.CreateElement(const QualifiedName: string): TXmlElement;
begin
  if not IsValidName(QualifiedName) then
    UsageError('"' + QualifiedName + '" is not a valid element name');
  Result := TXmlElement.Create(Self, '', QualifiedName);
end;

function TXmlDocument.CreateElementNS(const ANamespaceUri, QualifiedName: string): TXmlElement;
var
  APrefix, ALocalName: string;
begin
  if not IsValidQName(QualifiedName) then
    UsageError('"' + QualifiedName + '" is not a valid qualified name');
  SplitQualifiedName(QualifiedName, APrefix, ALocalName);
  if (APrefix <> '') and (ANamespaceUri = '') then
    UsageError('the prefix "' + APrefix + '" needs a namespace');
  if (APrefix = 'xml') and (ANamespaceUri <> XmlNamespaceUri) then
    UsageError('the prefix "xml" is for the XML namespace');
  Result := TXmlElement.Create(Self, ANamespaceUri, QualifiedName);
end;

function TXmlDocument.CreateAttribute(const QualifiedName: string): TXmlAttribute;
begin
  if not IsValidName(QualifiedName) then
    UsageError('"' + QualifiedName + '" is not a valid attribute name');
  Result := TXmlAttribute.Create(Self);
  Result.FName := QualifiedName;
  Result.FLocalName := QualifiedName;
  Result.Specified := True;
  { xmlns attributes made without a namespace still declare one. }
  if QualifiedName = 'xmlns' then
    Result.FNamespaceUri := XmlnsNamespaceUri
  else if Copy(QualifiedName, 1, 6) = 'xmlns:' then
  begin
    Result.FNamespaceUri := XmlnsNamespaceUri;
    Result.FPrefix := 'xmlns';
    Result.FLocalName := Copy(QualifiedName, 7, MaxInt);
  end;
end;

function TXmlDocument.CreateAttributeNS(const ANamespaceUri, QualifiedName: string): TXmlAttribute;
var
  APrefix, ALocalName: string;
begin
  if not IsValidQName(QualifiedName) then
    UsageError('"' + QualifiedName + '" is not a valid qualified name');
  SplitQualifiedName(QualifiedName, APrefix, ALocalName);
  if (APrefix <> '') and (ANamespaceUri = '') then
    UsageError('the prefix "' + APrefix + '" needs a namespace');
  if ((QualifiedName = 'xmlns') or (APrefix = 'xmlns')) <> (ANamespaceUri = XmlnsNamespaceUri) then
    UsageError('xmlns attributes, and only they, are in the namespace ' + XmlnsNamespaceUri);
  Result := TXmlAttribute.Create(Self);
  Result.FName := QualifiedName;
  Result.FPrefix := APrefix;
  Result.FLocalName := ALocalName;
  Result.FNamespaceUri := ANamespaceUri;
  Result.Specified := True;
end;

function TXmlDocument.CreateTextNode(const Data: string): TXmlText;
begin
  Result := TXmlText.Create(Self, Data);
end;

function TXmlDocument.CreateCDataSection(const Data: string): TXmlCData;
begin
  Result := TXmlCData.Create(Self, Data);
end;

function TXmlDocument.CreateComment(const Data: string): TXmlComment;
begin
  Result := TXmlComment.Create(Self, Data);
end;

function TXmlDocument.CreateProcessingInstruction(const Target, Data: string): TXmlProcessingInstruction;
begin
  if not IsValidName(Target) or (LowerCase(Target) = 'xml') then
    UsageError('"' + Target + '" cannot be a processing instruction target');
  Result := TXmlProcessingInstruction.Create(Self, Target, Data);
end;

function TXmlDocument.CreateDocumentType(const Name, PublicId, SystemId: string): TXmlDocumentType;
begin
  if not IsValidName(Name) then
    UsageError('"' + Name + '" is not a valid document type name');
  Result := TXmlDocumentType.Create(Self, Name, PublicId, SystemId);
end;

function TXmlDocument.CreateDocumentFragment: TXmlDocumentFragment;
begin
  Result := TXmlDocumentFragment.Create(Self);
end;

function TXmlDocument.ImportNode(Node: TXmlNode; Deep: Boolean): TXmlNode;
var
  Source: TXmlElement;
  Copy: TXmlElement;
  Attribute: TXmlAttribute;
  Index: Integer;
  Child: TXmlNode;
begin
  case Node.NodeType of
    xntElement:
      begin
        Source := TXmlElement(Node);
        Copy := TXmlElement.Create(Self, Source.FNamespaceUri, Source.FName);
        Copy.Line := Source.Line;
        Copy.Column := Source.Column;
        for Index := 0 to Source.FAttributes.Count - 1 do
        begin
          Attribute := TXmlAttribute(ImportNode(TXmlAttribute(Source.FAttributes[Index]), False));
          Attribute.Specified := TXmlAttribute(Source.FAttributes[Index]).Specified;
          Attribute.FOwnerElement := Copy;
          Copy.FAttributes.Add(Attribute);
        end;
        if Deep then
        begin
          Child := Node.FirstChild;
          while Child <> nil do
          begin
            Copy.LinkChild(ImportNode(Child, True), nil);
            Child := Child.NextSibling;
          end;
        end;
        Result := Copy;
      end;
    xntAttribute:
      begin
        Attribute := TXmlAttribute.Create(Self);
        Attribute.FName := TXmlAttribute(Node).FName;
        Attribute.FLocalName := TXmlAttribute(Node).FLocalName;
        Attribute.FPrefix := TXmlAttribute(Node).FPrefix;
        Attribute.FNamespaceUri := TXmlAttribute(Node).FNamespaceUri;
        Attribute.FValue := TXmlAttribute(Node).FValue;
        Attribute.IsId := TXmlAttribute(Node).IsId;
        Attribute.Specified := True;
        Result := Attribute;
      end;
    xntText: Result := CreateTextNode(TXmlText(Node).Data);
    xntCData: Result := CreateCDataSection(TXmlCData(Node).Data);
    xntComment: Result := CreateComment(TXmlComment(Node).Data);
    xntProcessingInstruction:
      Result := TXmlProcessingInstruction.Create(Self, TXmlProcessingInstruction(Node).Target,
        TXmlProcessingInstruction(Node).Data);
    xntDocumentType:
      begin
        Result := TXmlDocumentType.Create(Self, TXmlDocumentType(Node).Name, TXmlDocumentType(Node).PublicId,
          TXmlDocumentType(Node).SystemId);
        TXmlDocumentType(Result).FInternalSubset := TXmlDocumentType(Node).FInternalSubset;
      end;
    xntDocumentFragment:
      begin
        Result := CreateDocumentFragment;
        if Deep then
        begin
          Child := Node.FirstChild;
          while Child <> nil do
          begin
            Result.LinkChild(ImportNode(Child, True), nil);
            Child := Child.NextSibling;
          end;
        end;
      end;
  else
    UsageError('a ' + XmlNodeTypeName(Node.NodeType) + ' cannot be imported');
    Result := nil;
  end;
  if Result <> nil then
  begin
    Result.Line := Node.Line;
    Result.Column := Node.Column;
  end;
end;

function FindById(Node: TXmlNode; const Id: string): TXmlElement;
var
  Child: TXmlNode;
  Element: TXmlElement;
  Index: Integer;
  Attribute: TXmlAttribute;
begin
  Child := Node.FirstChild;
  while Child <> nil do
  begin
    if Child is TXmlElement then
    begin
      Element := TXmlElement(Child);
      for Index := 0 to Element.FAttributes.Count - 1 do
      begin
        Attribute := TXmlAttribute(Element.FAttributes[Index]);
        if (Attribute.IsId or ((Attribute.FLocalName = 'id') and (Attribute.FNamespaceUri = XmlNamespaceUri))) and
          (Attribute.FValue = Id) then
          Exit(Element);
      end;
      Result := FindById(Element, Id);
      if Result <> nil then
        Exit;
    end;
    Child := Child.NextSibling;
  end;
  Result := nil;
end;

function TXmlDocument.GetElementById(const Id: string): TXmlElement;
begin
  Result := FindById(Self, Id);
end;

procedure TXmlDocument.Renumber;
var
  Counter: Int64;

  procedure Visit(Node: TXmlNode);
  var
    Child: TXmlNode;
    Index: Integer;
    Element: TXmlElement;
  begin
    Node.FOrderIndex := Counter;
    Node.FOrderStamp := FMutationStamp;
    Inc(Counter);
    if Node is TXmlElement then
    begin
      Element := TXmlElement(Node);
      { Room for the namespace nodes XPath may make. }
      Inc(Counter, 1024);
      for Index := 0 to Element.FAttributes.Count - 1 do
      begin
        TXmlAttribute(Element.FAttributes[Index]).FOrderIndex := Counter;
        TXmlAttribute(Element.FAttributes[Index]).FOrderStamp := FMutationStamp;
        Inc(Counter);
      end;
    end;
    Child := Node.FFirstChild;
    while Child <> nil do
    begin
      Visit(Child);
      Child := Child.FNext;
    end;
  end;

begin
  Counter := 0;
  Visit(Self);
  FOrderedStamp := FMutationStamp;
end;

procedure TXmlDocument.EnsureDocumentOrder;
begin
  if FOrderedStamp <> FMutationStamp then
    Renumber;
end;

end.
