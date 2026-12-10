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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, under the GNU General Public
  License version 3 (contentscript.js: domCollapser;
  scriptlets/load-large-media-interactive.js).
}

{
  What happens to elements whose resource the content blocker refused
  (Web.Loading.BlockedElements):

  - A blocked image or frame collapses (uBO's domCollapser): it gets an
    attribute of its own, random per process, which the user sheet of
    every page with blocker sheets gives display:none. Only the elements
    uBO collapses: img, iframe, frame, embed, object, <input type=image>.
  - An image or media held back by "no-large-media" gets another
    attribute, styled as uBO's placeholder (a dotted red border, a zoom
    cursor, at least 1em square), and so does its <picture>. A click on
    it (the engine's pointer code) lets large media through for a few
    seconds and sets its source again (ReloadHeldMedia).
}
unit WebView.BlockedElements;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom,
  Web.Loading.BlockedElements;

type
  TBlockedElements = class(TBlockedElementHandler)
  public
    procedure Collapse(Element: TElement); override;
    procedure HoldLargeMedia(Element: TElement); override;
  end;

{ The attribute a collapsed element gets. }
function CollapseToken: string;
{ The attribute of a placeholder for held back media. }
function LargeMediaToken: string;
{ The user sheet rules for both. }
function BlockedElementsCss: string;
{ The placeholder Element is or is inside (nil: none). }
function HeldMediaOf(Element: TElement): TElement;
{ Loads a placeholder's media again (once large media are allowed for a
  moment: TContentBlocker.AllowLargeMediaBriefly). }
procedure ReloadHeldMedia(Target: TElement);
procedure StartBlockedElements;
procedure StopBlockedElements;

implementation

uses
  SysUtils,
  WebView.ProceduralHiding;

var
  Handler: TBlockedElements;

function CollapseToken: string;
begin
  { Other names than the procedural filters' tokens: their filterer
    takes its master token off what it no longer picks. }
  Result := MasterToken + 'c';
end;

function LargeMediaToken: string;
begin
  Result := MasterToken + 'm';
end;

function BlockedElementsCss: string;
begin
  Result := '[' + CollapseToken + ']{' + HideStyle + '}' + LineEnding +
    '[' + LargeMediaToken + ']{border:2px dotted red!important;box-sizing:border-box!important;' +
    'cursor:zoom-in!important;display:inline-block;filter:none!important;font-size:1rem!important;' +
    'min-height:1em!important;min-width:1em!important;opacity:1!important;outline:none!important;' +
    'transform:none!important;visibility:visible!important;z-index:2147483647}' + LineEnding;
end;

procedure Mark(Element: TElement; const Token: string);
begin
  if not Element.HasAttribute(Token) then
    Element.SetAttribute(Token, '');
end;

procedure TBlockedElements.Collapse(Element: TElement);
var
  Name: string;
begin
  Name := LowerCase(Element.LocalName);
  if (Name = 'img') or (Name = 'iframe') or (Name = 'frame') or (Name = 'embed') or (Name = 'object') or
     ((Name = 'input') and SameText(Element.GetAttribute('type'), 'image')) then
    Mark(Element, CollapseToken);
end;

procedure TBlockedElements.HoldLargeMedia(Element: TElement);
var
  Name: string;
  Parent: TNode;
begin
  Name := LowerCase(Element.LocalName);
  if (Name <> 'img') and (Name <> 'audio') and (Name <> 'video') then
    Exit;
  Mark(Element, LargeMediaToken);
  Parent := Element.ParentNode;
  if (Name = 'img') and (Parent is TElement) and SameText(TElement(Parent).LocalName, 'picture') then
    Mark(TElement(Parent), LargeMediaToken);
end;

{ Sets an attribute again so its loader starts over. }
procedure Reset(Element: TElement; const Name: string);
var
  Value: string;
begin
  if not Element.HasAttribute(Name) then
    Exit;
  Value := Element.GetAttribute(Name);
  Element.RemoveAttribute(Name);
  Element.SetAttribute(Name, Value);
end;

function HeldMediaOf(Element: TElement): TElement;
var
  Node: TNode;
begin
  Result := nil;
  Node := Element;
  while Node is TElement do
  begin
    if TElement(Node).HasAttribute(LargeMediaToken) then
      Exit(TElement(Node));
    Node := Node.ParentNode;
  end;
end;

procedure ReloadHeldMedia(Target: TElement);
var
  Node: TNode;
begin
  Target.RemoveAttribute(LargeMediaToken);
  { A <picture>: its image. }
  if SameText(Target.LocalName, 'picture') then
  begin
    Node := Target.FirstChild;
    while (Node <> nil) and not ((Node is TElement) and SameText(TElement(Node).LocalName, 'img')) do
      Node := Node.NextSibling;
    if Node = nil then
      Exit;
    Target := TElement(Node);
    Target.RemoveAttribute(LargeMediaToken);
  end;
  if Target.HasAttribute('src') then
    Reset(Target, 'src')
  else
    Reset(Target, 'srcset');
end;

procedure StartBlockedElements;
begin
  if Handler = nil then
    Handler := TBlockedElements.Create;
  BlockedElementHandler := Handler;
end;

procedure StopBlockedElements;
begin
  if BlockedElementHandler = Handler then
    BlockedElementHandler := nil;
  FreeAndNil(Handler);
end;

end.
