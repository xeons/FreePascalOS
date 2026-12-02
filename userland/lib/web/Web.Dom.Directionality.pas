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
  The directionality of elements (HTML Standard 3.2.6.4, the dir
  attribute), which :dir() matches and the user agent sheet turns into
  the direction property.

  dir=ltr and dir=rtl give theirs; dir=auto (and a bdi element without a
  valid dir) takes the direction of the first strong character of its
  text: a text control's value, a slot's assigned nodes in a shadow
  tree (when it has some), else the element's descendant text, skipping bdi, script,
  style and textarea elements and elements with a dir of their own. With
  no strong character it is ltr. An element without a valid dir takes
  its parent's, a shadow tree's top elements their host's.

  Strong characters are told by Unicode block (the scripts written right
  to left, the letters of the others), close enough to the Bidi_Class
  values L, R and AL for finding the first one.
}
unit Web.Dom.Directionality;

{$mode objfpc}
{$H+}

interface

uses
  Web.Atoms, Web.Dom;

type
  TTextDirectionality = (tdLeftToRight, tdRightToLeft);

{ The element's directionality. }
function ElementDirectionality(Element: TElement): TTextDirectionality;
{ Whether the element's directionality comes from its text (dir=auto, or
  a bdi element without a valid dir). }
function IsAutoDirectional(Element: TElement): Boolean;
{ Whether the element's text and that of its descendants is not looked
  at by an auto-directional ancestor (bdi, script, style, textarea, or a
  dir attribute in a valid state). }
function HidesTextFromAutoDirection(Element: TElement): Boolean;

implementation

uses
  SysUtils, Web.Encoding.Utf8, Web.Dom.FormControls;

type
  TDirAttributeState = (dsUndefined, dsLeftToRight, dsRightToLeft, dsAuto);
  TStrongDirection = (sdNone, sdLeftToRight, sdRightToLeft);

function DirAttributeState(Element: TElement): TDirAttributeState;
var
  Value: string;
begin
  if not Element.HasAttributeAtom(AtomDir) then
    Exit(dsUndefined);
  Value := LowerCase(Element.AttributeValueOf(AtomDir));
  if Value = 'ltr' then
    Result := dsLeftToRight
  else if Value = 'rtl' then
    Result := dsRightToLeft
  else if Value = 'auto' then
    Result := dsAuto
  else
    Result := dsUndefined;
end;

function InRange(CodePoint, First, Last: LongWord): Boolean; inline;
begin
  Result := (CodePoint >= First) and (CodePoint <= Last);
end;

{ The scripts written right to left: Hebrew, Arabic, Syriac, Thaana, NKo,
  Samaritan, Mandaic and their presentation forms, and the right to left
  ranges of the supplementary planes; less their combining marks and
  digits, which are not strong. }
function IsRightToLeftCharacter(CodePoint: LongWord): Boolean;
begin
  Result := False;
  if (CodePoint = $200F) or (CodePoint = $061C) then
    Exit(True);
  if InRange(CodePoint, $0590, $08FF) then
  begin
    if InRange(CodePoint, $0591, $05BD) or (CodePoint = $05BF) or InRange(CodePoint, $05C1, $05C2) or
      InRange(CodePoint, $05C4, $05C5) or (CodePoint = $05C7) or InRange(CodePoint, $0600, $0605) or
      InRange(CodePoint, $0610, $061A) or InRange(CodePoint, $064B, $066C) or (CodePoint = $0670) or
      InRange(CodePoint, $06D6, $06E4) or InRange(CodePoint, $06E7, $06ED) or InRange(CodePoint, $06F0, $06F9) or
      (CodePoint = $0711) or InRange(CodePoint, $0730, $074A) or InRange(CodePoint, $07A6, $07B0) or
      InRange(CodePoint, $07EB, $07F3) or InRange(CodePoint, $0816, $082D) or InRange(CodePoint, $0859, $085B) or
      InRange(CodePoint, $0890, $089F) or InRange(CodePoint, $08CA, $08FF) then
      Exit(False);
    Exit(True);
  end;
  Result := InRange(CodePoint, $FB1D, $FDFF) or InRange(CodePoint, $FE70, $FEFE) or
    InRange(CodePoint, $10800, $10FFF) or InRange(CodePoint, $1E800, $1EFFF);
end;

{ Letters of the scripts written left to right (Latin, Greek, Cyrillic,
  Armenian, the Indic and other scripts of the BMP, CJK, Hangul ...) and
  the left-to-right mark. }
function IsLeftToRightCharacter(CodePoint: LongWord): Boolean;
begin
  if CodePoint < $80 then
    Exit(InRange(CodePoint, Ord('A'), Ord('Z')) or InRange(CodePoint, Ord('a'), Ord('z')));
  Result := (CodePoint = $200E) or (CodePoint = $00AA) or (CodePoint = $00B5) or (CodePoint = $00BA) or
    InRange(CodePoint, $00C0, $00D6) or InRange(CodePoint, $00D8, $00F6) or InRange(CodePoint, $00F8, $02B8) or
    InRange(CodePoint, $0370, $0373) or InRange(CodePoint, $0376, $037D) or InRange(CodePoint, $0386, $03F5) or
    InRange(CodePoint, $03F7, $0482) or InRange(CodePoint, $048A, $058F) or InRange(CodePoint, $0900, $1FFF) or
    InRange(CodePoint, $2C00, $2DFF) or InRange(CodePoint, $3041, $3096) or InRange(CodePoint, $30A1, $30FA) or
    InRange(CodePoint, $3105, $9FFF) or InRange(CodePoint, $A000, $D7FF) or InRange(CodePoint, $F900, $FB17) or
    InRange(CodePoint, $FF21, $FF3A) or InRange(CodePoint, $FF41, $FF5A) or InRange(CodePoint, $FF66, $FFDC) or
    InRange(CodePoint, $10000, $107FF) or InRange(CodePoint, $11000, $1E7FF) or InRange(CodePoint, $20000, $3FFFF);
end;

{ The direction of the first strong character of Text. }
function FirstStrongDirection(const Text: string): TStrongDirection;
var
  Index: SizeInt;
  CodePoint: LongWord;
begin
  Index := 1;
  while Index <= Length(Text) do
  begin
    CodePoint := NextCodePoint(Text, Index);
    if IsRightToLeftCharacter(CodePoint) then
      Exit(sdRightToLeft);
    if IsLeftToRightCharacter(CodePoint) then
      Exit(sdLeftToRight);
  end;
  Result := sdNone;
end;

function HidesTextFromAutoDirection(Element: TElement): Boolean;
begin
  Result := Element.IsHtmlElement(AtomBdi) or Element.IsHtmlElement(AtomScript) or
    Element.IsHtmlElement(AtomStyle) or Element.IsHtmlElement(AtomTextarea) or
    (DirAttributeState(Element) <> dsUndefined);
end;

function IsInShadowTree(Element: TElement): Boolean;
begin
  Result := Element.GetRootNode is TShadowRoot;
end;

{ "Contained text auto directionality": the first strong character of
  the descendant text the element's own direction depends on. }
function ContainedTextDirection(Element: TElement): TStrongDirection;
var
  Node: TNode;
begin
  Node := Element.FirstChild;
  while Node <> nil do
  begin
    if Node.IsElement and (HidesTextFromAutoDirection(TElement(Node)) or
      (TElement(Node).IsSlot and IsInShadowTree(TElement(Node)))) then
    begin
      Node := Node.NextInTreeSkippingChildren(Element);
      Continue;
    end;
    if Node.IsText then
    begin
      Result := FirstStrongDirection(TText(Node).Data);
      if Result <> sdNone then
        Exit;
    end;
    Node := Node.NextInTree(Element);
  end;
  Result := sdNone;
end;

{ An input whose value its auto directionality reads ("auto-directionality
  form-associated elements"). }
function IsAutoDirectionalityInput(Element: TElement): Boolean;
var
  TypeName: string;
begin
  if not Element.IsHtmlElement(AtomInput) then
    Exit(False);
  TypeName := InputType(Element);
  Result := (TypeName = 'hidden') or (TypeName = 'text') or (TypeName = 'search') or (TypeName = 'tel') or
    (TypeName = 'url') or (TypeName = 'email') or (TypeName = 'password') or (TypeName = 'submit') or
    (TypeName = 'reset') or (TypeName = 'button');
end;

{ "Auto directionality": sdNone when nothing strong decides. }
function AutoDirection(Element: TElement): TStrongDirection;
var
  Value: string;
  Nodes: TNodeArray;
  Index: Integer;
begin
  if Element.IsHtmlElement(AtomTextarea) or IsAutoDirectionalityInput(Element) then
  begin
    if Element.IsHtmlElement(AtomTextarea) then
      Value := TextAreaValue(Element)
    else
      Value := InputValue(Element);
    Result := FirstStrongDirection(Value);
    if (Result = sdNone) and (Value <> '') then
      Result := sdLeftToRight;
    Exit;
  end;
  { A slot with assigned nodes reads them (an assigned element that hides
    its text from auto-directional ancestors counts for nothing), one
    without its own children, the default content. }
  if Element.IsSlot and IsInShadowTree(Element) then
  begin
    Nodes := Element.AssignedNodes;
    if Length(Nodes) > 0 then
    begin
      for Index := 0 to High(Nodes) do
      begin
        Result := sdNone;
        if Nodes[Index].IsText then
          Result := FirstStrongDirection(TText(Nodes[Index]).Data)
        else if Nodes[Index].IsElement and not HidesTextFromAutoDirection(TElement(Nodes[Index])) then
          Result := ContainedTextDirection(TElement(Nodes[Index]));
        if Result <> sdNone then
          Exit;
      end;
      Exit(sdNone);
    end;
  end;
  Result := ContainedTextDirection(Element);
end;

function IsAutoDirectional(Element: TElement): Boolean;
var
  State: TDirAttributeState;
begin
  State := DirAttributeState(Element);
  Result := (State = dsAuto) or ((State = dsUndefined) and Element.IsHtmlElement(AtomBdi));
end;

function ElementDirectionality(Element: TElement): TTextDirectionality;
var
  Node: TElement;
  ParentNode: TNode;
begin
  Node := Element;
  while Node <> nil do
  begin
    case DirAttributeState(Node) of
      dsLeftToRight: Exit(tdLeftToRight);
      dsRightToLeft: Exit(tdRightToLeft);
      dsAuto:
        if AutoDirection(Node) = sdRightToLeft then
          Exit(tdRightToLeft)
        else
          Exit(tdLeftToRight);
      dsUndefined:
        if Node.IsHtmlElement(AtomBdi) then
        begin
          if AutoDirection(Node) = sdRightToLeft then
            Exit(tdRightToLeft)
          else
            Exit(tdLeftToRight);
        end
        else if Node.IsHtmlElement(AtomInput) and (InputType(Node) = 'tel') then
          Exit(tdLeftToRight);
    end;
    ParentNode := Node.ParentNode;
    if ParentNode is TShadowRoot then
      Node := TShadowRoot(ParentNode).Host
    else if (ParentNode <> nil) and ParentNode.IsElement then
      Node := TElement(ParentNode)
    else
      Node := nil;
  end;
  Result := tdLeftToRight;
end;

end.
