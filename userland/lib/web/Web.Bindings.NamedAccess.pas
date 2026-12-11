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
  Named access by the name and id attributes (HTML Standard):

  - the window's named properties (7.2.2.3): embed, form, img and object
    by name, any element by id (Web.Bindings.WindowNames asks);
  - the document's (3.1.6): embed, form, iframe, img and object by name,
    object (and img with a name) by id, an iframe's window for a single
    iframe (HTMLDocument's named getter);
  - a form's (4.10.3): its listed elements by id or name, then its img
    elements, a RadioNodeList when several share the name (the form's
    named getter, and HTMLFormControlsCollection.namedItem).

  One element is answered as itself, several as a live collection whose
  filter is the same rule. The document keeps the name map that makes
  the window's and document's lookups cheap (Web.Dom.NamedElements.inc).
  Not done: a form's past names map (a control renamed or moved out
  stays reachable by its old name).
}
unit Web.Bindings.NamedAccess;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Js.Values,
  Web.Dom,
  Web.Bindings.Context;

type
  { form.elements: the listed elements whose form owner is the form,
    without image buttons. }
  TFormElementsCollection = class(THtmlCollection)
  protected
    function Matches(Element: TElement): Boolean; override;
    function TraversalRoot: TNode; override;
  end;

  { The elements a document or a window is named by Name (several). }
  TNamedElementsCollection = class(THtmlCollection)
  private
    FName: string;
    FForWindow: Boolean;
  protected
    function Matches(Element: TElement): Boolean; override;
  public
    constructor Create(Document: TDocument; const Name: string; ForWindow: Boolean);
  end;

  { RadioNodeList: the listed elements of a form (or of its elements
    collection) with an id or name, live. }
  TRadioNodeList = class(TNodeList)
  private
    FForm: TElement;
    FName: string;
    FVersion: LongWord;
    FNodes: TNodeArray;
    procedure Refresh;
  public
    constructor Create(Form: TElement; const Name: string);
    destructor Destroy; override;
    function GetLength: Integer; override;
    function Item(Index: Integer): TNode; override;
    property Form: TElement read FForm;
  end;

{ Listed elements: the form controls and form-associated custom
  elements. }
function IsListedElement(Element: TElement): Boolean;

{ The values of named access; JsUndefined when nothing has the name. }
function WindowNamedValue(Context: TBindingContext; Document: TDocument; const Name: string): TJsValue;
function DocumentNamedValue(Context: TBindingContext; Document: TDocument; const Name: string): TJsValue;
function FormNamedValue(Context: TBindingContext; Form: TElement; const Name: string): TJsValue;
{ form.elements.namedItem: nil, the element, or a RadioNodeList. }
function FormControlsNamedValue(Context: TBindingContext; Form: TElement; const Name: string): TJsValue;
{ The names a form supports (its controls' ids and names, then its
  images'), in tree order. }
function FormSupportedNames(Form: TElement): TStringArray;
{ RadioNodeList.value: the checked radio button's value, and checking
  the first radio button with a value. }
function RadioNodeListValue(Context: TBindingContext; List: TRadioNodeList): string;
procedure SetRadioNodeListValue(Context: TBindingContext; List: TRadioNodeList; const Value: string);

implementation

uses
  Web.Atoms,
  Web.Bindings.Types,
  Web.Bindings.FormControls,
  Web.Bindings.CustomElementRegistry,
  Web.Bindings.CrossOrigin;

type
  { A form's img elements by id or name (several). }
  TNamedImagesCollection = class(THtmlCollection)
  private
    FName: string;
  protected
    function Matches(Element: TElement): Boolean; override;
  public
    constructor Create(Form: TElement; const Name: string);
  end;

function IsListedElement(Element: TElement): Boolean;
begin
  Result := Element.IsHtml and ((Element.LocalNameAtom = AtomButton) or (Element.LocalNameAtom = AtomFieldset) or
    (Element.LocalNameAtom = AtomInput) or (Element.LocalNameAtom = AtomObject) or
    (Element.LocalNameAtom = AtomOutput) or (Element.LocalNameAtom = AtomSelect) or
    (Element.LocalNameAtom = AtomTextarea) or IsFormAssociatedCustomElement(Element));
end;

function IsFormControlOf(Form, Element: TElement): Boolean;
begin
  Result := IsListedElement(Element) and not (Element.IsHtmlElement(AtomInput) and (InputType(Element) = 'image')) and
    (FormOwner(Element) = Form);
end;

function HasIdOrName(Element: TElement; const Name: string): Boolean;
begin
  Result := (Name <> '') and ((Element.AttributeValueOf(AtomId) = Name) or (Element.AttributeValueOf(AtomName) = Name));
end;

{ The form's controls in tree order. Script reads form members in
  bursts (form.action, form.submit ... each asks the named getter
  first), so the last form's list is kept until the DOM changes. }
threadvar
  CachedForm: TElement;
  CachedVersion: LongWord;
  CachedControls: TNodeArray;

function FormControlsOf(Form: TElement): TNodeArray;
var
  Root, Node: TNode;
  Count: Integer;
begin
  if (CachedForm = Form) and (CachedVersion = DomVersion) then
    Exit(CachedControls);
  Result := nil;
  Count := 0;
  Root := Form.GetRootNode;
  Node := Root;
  while Node <> nil do
  begin
    if (Node.NodeType = NodeTypeElement) and IsFormControlOf(Form, TElement(Node)) then
    begin
      if Count >= Length(Result) then
        SetLength(Result, Count * 2 + 8);
      Result[Count] := Node;
      Inc(Count);
    end;
    Node := Node.NextInTree(Root);
  end;
  SetLength(Result, Count);
  CachedForm := Form;
  CachedVersion := DomVersion;
  CachedControls := Result;
end;

{ TFormElementsCollection }

function TFormElementsCollection.Matches(Element: TElement): Boolean;
begin
  Result := IsFormControlOf(TElement(Root), Element);
end;

function TFormElementsCollection.TraversalRoot: TNode;
begin
  Result := Root.GetRootNode;
end;

{ TNamedElementsCollection }

constructor TNamedElementsCollection.Create(Document: TDocument; const Name: string; ForWindow: Boolean);
begin
  inherited Create(Document);
  FName := Name;
  FForWindow := ForWindow;
end;

function TNamedElementsCollection.Matches(Element: TElement): Boolean;
begin
  if FForWindow then
    Result := IsWindowNamedElement(Element, FName)
  else
    Result := IsDocumentNamedElement(Element, FName);
end;

{ TNamedImagesCollection }

constructor TNamedImagesCollection.Create(Form: TElement; const Name: string);
begin
  inherited Create(Form);
  FName := Name;
end;

function TNamedImagesCollection.Matches(Element: TElement): Boolean;
begin
  Result := Element.IsHtmlElement(AtomImg) and HasIdOrName(Element, FName);
end;

{ TRadioNodeList }

constructor TRadioNodeList.Create(Form: TElement; const Name: string);
begin
  inherited Create;
  FForm := Form;
  FForm.Retain;
  FName := Name;
  FVersion := DomVersion - 1;
end;

destructor TRadioNodeList.Destroy;
begin
  FForm.Release;
  inherited Destroy;
end;

procedure TRadioNodeList.Refresh;
var
  Controls: TNodeArray;
  Index, Count: Integer;
begin
  if FVersion = DomVersion then
    Exit;
  FVersion := DomVersion;
  FNodes := nil;
  Count := 0;
  Controls := FormControlsOf(FForm);
  for Index := 0 to High(Controls) do
    if HasIdOrName(TElement(Controls[Index]), FName) then
    begin
      System.SetLength(FNodes, Count + 1);
      FNodes[Count] := Controls[Index];
      Inc(Count);
    end;
end;

function TRadioNodeList.GetLength: Integer;
begin
  Refresh;
  Result := System.Length(FNodes);
end;

function TRadioNodeList.Item(Index: Integer): TNode;
begin
  Refresh;
  if (Index < 0) or (Index >= System.Length(FNodes)) then
    Exit(nil);
  Result := FNodes[Index];
end;

function IsRadioButton(Node: TNode): Boolean;
begin
  Result := (Node.NodeType = NodeTypeElement) and TElement(Node).IsHtmlElement(AtomInput) and
    (InputType(TElement(Node)) = 'radio');
end;

function RadioNodeListValue(Context: TBindingContext; List: TRadioNodeList): string;
var
  Index: Integer;
  Node: TNode;
begin
  for Index := 0 to List.Length - 1 do
  begin
    Node := List.Item(Index);
    if IsRadioButton(Node) and InputChecked(Context, TElement(Node)) then
    begin
      if TElement(Node).HasAttributeAtom(AtomValue) then
        Exit(TElement(Node).AttributeValueOf(AtomValue));
      Exit('on');
    end;
  end;
  Result := '';
end;

procedure SetRadioNodeListValue(Context: TBindingContext; List: TRadioNodeList; const Value: string);
var
  Index: Integer;
  Node: TNode;
  Own: string;
begin
  for Index := 0 to List.Length - 1 do
  begin
    Node := List.Item(Index);
    if not IsRadioButton(Node) then
      Continue;
    if TElement(Node).HasAttributeAtom(AtomValue) then
      Own := TElement(Node).AttributeValueOf(AtomValue)
    else
      Own := 'on';
    if Own = Value then
    begin
      SetInputChecked(Context, TElement(Node), True);
      Exit;
    end;
  end;
end;

{ The window's and the document's values. }

function WindowNamedValue(Context: TBindingContext; Document: TDocument; const Name: string): TJsValue;
var
  Single: TElement;
begin
  case Document.WindowNamedElement(Name, Single) of
    0: Result := JsUndefined;
    1: Result := Context.WrapNode(Single);
  else
    Result := Context.WrapObject(TNamedElementsCollection.Create(Document, Name, True), InterfaceHTMLCollection,
      True, JsUndefined);
  end;
end;

function DocumentNamedValue(Context: TBindingContext; Document: TDocument; const Name: string): TJsValue;
var
  Single: TElement;
  Frame: TBindingContext;
begin
  case Document.DocumentNamedElement(Name, Single) of
    0: Result := JsUndefined;
    1:
      begin
        { A single iframe: its window. }
        if Single.IsHtmlElement(AtomIframe) then
        begin
          Frame := Context.FrameOf(Single);
          if Frame <> nil then
            Exit(WindowValueFor(Context, Frame));
        end;
        Result := Context.WrapNode(Single);
      end;
  else
    Result := Context.WrapObject(TNamedElementsCollection.Create(Document, Name, False), InterfaceHTMLCollection,
      True, JsUndefined);
  end;
end;

{ A form's values. }

{ How many of the form's controls have Name as id or name (0, 1 with
  First, or 2 for several). }
function CountFormControls(Form: TElement; const Name: string; out First: TElement): Integer;
var
  Controls: TNodeArray;
  Index: Integer;
begin
  First := nil;
  Result := 0;
  if Name = '' then
    Exit;
  Controls := FormControlsOf(Form);
  for Index := 0 to High(Controls) do
    if HasIdOrName(TElement(Controls[Index]), Name) then
    begin
      Inc(Result);
      if Result = 1 then
        First := TElement(Controls[Index])
      else
        Exit(2);
    end;
end;

{ The form's img elements (those inside it) with Name as id or name. }
function CountFormImages(Form: TElement; const Name: string; out First: TElement): Integer;
var
  Node: TNode;
begin
  First := nil;
  Result := 0;
  Node := Form.FirstChild;
  while Node <> nil do
  begin
    if (Node.NodeType = NodeTypeElement) and TElement(Node).IsHtmlElement(AtomImg) and
      HasIdOrName(TElement(Node), Name) then
    begin
      Inc(Result);
      if Result = 1 then
        First := TElement(Node)
      else
        Exit(2);
    end;
    Node := Node.NextInTree(Form);
  end;
end;

function FormControlsNamedValue(Context: TBindingContext; Form: TElement; const Name: string): TJsValue;
var
  First: TElement;
begin
  case CountFormControls(Form, Name, First) of
    0: Result := JsNull;
    1: Result := Context.WrapNode(First);
  else
    Result := Context.WrapObject(TRadioNodeList.Create(Form, Name), InterfaceRadioNodeList, True, JsUndefined);
  end;
end;

function FormNamedValue(Context: TBindingContext; Form: TElement; const Name: string): TJsValue;
var
  First: TElement;
begin
  Result := FormControlsNamedValue(Context, Form, Name);
  if not JsIsNull(Result) then
    Exit;
  case CountFormImages(Form, Name, First) of
    0: Result := JsUndefined;
    1: Result := Context.WrapNode(First);
  else
    Result := Context.WrapObject(TNamedImagesCollection.Create(Form, Name), InterfaceHTMLCollection, True,
      JsUndefined);
  end;
end;

procedure AddName(var Names: TStringArray; var Count: Integer; const Name: string);
var
  Index: Integer;
begin
  if Name = '' then
    Exit;
  for Index := 0 to Count - 1 do
    if Names[Index] = Name then
      Exit;
  if Count >= Length(Names) then
    SetLength(Names, Count * 2 + 8);
  Names[Count] := Name;
  Inc(Count);
end;

function FormSupportedNames(Form: TElement): TStringArray;
var
  Controls: TNodeArray;
  Node: TNode;
  Index, Count: Integer;
begin
  Result := nil;
  Count := 0;
  Controls := FormControlsOf(Form);
  for Index := 0 to High(Controls) do
  begin
    AddName(Result, Count, TElement(Controls[Index]).AttributeValueOf(AtomId));
    AddName(Result, Count, TElement(Controls[Index]).AttributeValueOf(AtomName));
  end;
  Node := Form.FirstChild;
  while Node <> nil do
  begin
    if (Node.NodeType = NodeTypeElement) and TElement(Node).IsHtmlElement(AtomImg) then
    begin
      AddName(Result, Count, TElement(Node).AttributeValueOf(AtomId));
      AddName(Result, Count, TElement(Node).AttributeValueOf(AtomName));
    end;
    Node := Node.NextInTree(Form);
  end;
  SetLength(Result, Count);
end;

end.
