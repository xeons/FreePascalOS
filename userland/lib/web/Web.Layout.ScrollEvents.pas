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
  Scroll events (CSSOM View, "run the scroll steps"). Whatever moves a
  scroll offset - the wheel, the keyboard, a scroll bar, a script, a
  fragment - goes through TDocumentLayout.SetScrollOffset, which lists
  what scrolled: the viewport, or an element. With a frame's rendering
  events (TDocumentLayout.QueueRenderingEvents) the list is taken and
  fired in one task of the document's event loop, in the order things
  first scrolled: "scroll" at the document for the viewport (it bubbles
  to the window), at the element for an element (it does not bubble,
  and only while the element is in the document). A target is listed
  once until it fires, however often it moved.
}
unit Web.Layout.ScrollEvents;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom, Web.EventLoop;

type
  TPendingScrollTargets = class
  private
    { The elements that scrolled (retained until they fire). }
    FElements: TNodeArray;
    FCount: Integer;
    FViewport: Boolean;
    { How many elements had scrolled when the viewport first did. }
    FViewportPlace: Integer;
  public
    destructor Destroy; override;
    { Node scrolled (nil: the viewport). }
    procedure Add(Node: TNode);
    procedure Clear;
    function Pending: Boolean;
    { Queues the events at Document's targets on Loop and empties the
      list. }
    procedure Queue(Loop: TEventLoop; Document: TDocument);
  end;

implementation

uses
  Web.EventLoop.Tasks, Web.Dom.Events;

type
  TScrollEventTask = class(TWebTask)
  private
    FDocument: TDocument;
    FElements: TNodeArray;
    { Where the document's event comes among the elements' (-1: none). }
    FViewportPlace: Integer;
    procedure Fire(Target: TNode; Bubbles: Boolean);
  public
    constructor Create(Document: TDocument; const Elements: TNodeArray; ViewportPlace: Integer);
    destructor Destroy; override;
    procedure Run; override;
  end;

constructor TScrollEventTask.Create(Document: TDocument; const Elements: TNodeArray; ViewportPlace: Integer);
begin
  inherited Create;
  FDocument := Document;
  FDocument.Retain;
  FElements := Elements;
  FViewportPlace := ViewportPlace;
end;

destructor TScrollEventTask.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(FElements) do
    FElements[Index].Release;
  FDocument.Release;
  inherited Destroy;
end;

procedure TScrollEventTask.Fire(Target: TNode; Bubbles: Boolean);
var
  Event: TEvent;
begin
  Event := TEvent.Create('scroll', Bubbles, False);
  try
    Event.IsTrusted := True;
    Target.DispatchEvent(Event);
  finally
    Event.Release;
  end;
end;

procedure TScrollEventTask.Run;
var
  Index: Integer;
begin
  for Index := 0 to High(FElements) do
  begin
    if Index = FViewportPlace then
      Fire(FDocument, True);
    if FElements[Index].IsConnected and (FElements[Index].NodeDocument = FDocument) then
      Fire(FElements[Index], False);
  end;
  if FViewportPlace >= Length(FElements) then
    Fire(FDocument, True);
end;

destructor TPendingScrollTargets.Destroy;
begin
  Clear;
  inherited Destroy;
end;

procedure TPendingScrollTargets.Add(Node: TNode);
var
  Index: Integer;
begin
  if Node = nil then
  begin
    if not FViewport then
    begin
      FViewport := True;
      FViewportPlace := FCount;
    end;
    Exit;
  end;
  for Index := 0 to FCount - 1 do
    if FElements[Index] = Node then
      Exit;
  if FCount = Length(FElements) then
    SetLength(FElements, FCount * 2 + 4);
  Node.Retain;
  FElements[FCount] := Node;
  Inc(FCount);
end;

procedure TPendingScrollTargets.Clear;
var
  Index: Integer;
begin
  for Index := 0 to FCount - 1 do
    FElements[Index].Release;
  FElements := nil;
  FCount := 0;
  FViewport := False;
end;

function TPendingScrollTargets.Pending: Boolean;
begin
  Result := FViewport or (FCount > 0);
end;

procedure TPendingScrollTargets.Queue(Loop: TEventLoop; Document: TDocument);
var
  Elements: TNodeArray;
  ViewportPlace: Integer;
begin
  if not Pending then
    Exit;
  if Document = nil then
  begin
    Clear;
    Exit;
  end;
  { The task takes over the elements' references. }
  Elements := Copy(FElements, 0, FCount);
  ViewportPlace := -1;
  if FViewport then
    ViewportPlace := FViewportPlace;
  FElements := nil;
  FCount := 0;
  FViewport := False;
  Loop.QueueTask(TScrollEventTask.Create(Document, Elements, ViewportPlace), TaskSourceDomManipulation, Document);
end;

end.
