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
  The DOM changes the media element algorithms react to (HTML Standard
  4.8.11.5), watched in a context's document: a media element's src
  attribute set or changed (the load algorithm), a media element
  connected (resource selection when its networkState is empty) or
  disconnected (the internal pause steps), and a source element
  inserted into a media element (resource selection, or the next
  candidate when it waits for one). They are gathered and handed to the
  platform script in a task as onMediaMutation(element, kind) with kind
  'src', 'connected', 'disconnected' or 'source', never in the middle of
  a DOM algorithm (the parser's insertions included).
}
unit Web.Media.Mutations;

{$mode objfpc}
{$H+}

interface

uses
  Web.Bindings.Context;

{ Starts watching Context's document (once per context). }
procedure WatchMediaMutations(Context: TBindingContext);

implementation

uses
  Classes,
  SysUtils,
  Js.Values,
  Web.Atoms,
  Web.Namespaces,
  Web.Dom,
  Web.EventLoop,
  Web.EventLoop.Tasks,
  Web.Script.ContextTasks;

type
  TMediaMutationKind = (MutationSource, MutationConnected, MutationDisconnected, MutationSourceInserted);

  TMediaMutation = record
    Element: TElement;
    Kind: TMediaMutationKind;
  end;

  TMediaMutationWatcher = class(TDocumentObserver)
  private
    FContext: TBindingContext;
    FDocument: TDocument;
    FPending: array of TMediaMutation;
    FTaskQueued: Boolean;
    procedure Add(Element: TElement; Kind: TMediaMutationKind);
    procedure Deliver;
  public
    constructor Create(AContext: TBindingContext);
    destructor Destroy; override;
    procedure NodeConnected(Node: TNode); override;
    procedure NodeDisconnected(Node: TNode); override;
    procedure AttributeChanged(Element: TElement; LocalName: TAtom; NamespaceId: TNamespaceId;
      const OldValue: string; HadValue: Boolean); override;
  end;

var
  Watchers: TList;
  AtomAudio, AtomVideo, AtomSource, AtomSrc: TAtom;

function IsMediaElement(Node: TNode): Boolean; inline;
begin
  Result := Node.IsElement and (TElement(Node).IsHtmlElement(AtomVideo) or TElement(Node).IsHtmlElement(AtomAudio));
end;

constructor TMediaMutationWatcher.Create(AContext: TBindingContext);
begin
  inherited Create;
  FContext := AContext;
  FDocument := AContext.Document;
  FDocument.AddObserver(Self);
end;

destructor TMediaMutationWatcher.Destroy;
var
  Index: Integer;
begin
  if FDocument <> nil then
    FDocument.RemoveObserver(Self);
  for Index := 0 to High(FPending) do
    FPending[Index].Element.Release;
  inherited Destroy;
end;

procedure TMediaMutationWatcher.Add(Element: TElement; Kind: TMediaMutationKind);
var
  Loop: TEventLoop;
  Index, Kept: Integer;
begin
  { A src change runs the load algorithm, which selects a resource
    itself: an insertion still waiting is dropped, or the element
    would load twice (once for the insertion, again for src). }
  if Kind = MutationSource then
  begin
    Kept := 0;
    for Index := 0 to High(FPending) do
      if (FPending[Index].Element = Element) and (FPending[Index].Kind = MutationConnected) then
        Element.Release
      else
      begin
        FPending[Kept] := FPending[Index];
        Inc(Kept);
      end;
    SetLength(FPending, Kept);
  end;
  Element.Retain;
  SetLength(FPending, Length(FPending) + 1);
  FPending[High(FPending)].Element := Element;
  FPending[High(FPending)].Kind := Kind;
  if FTaskQueued then
    Exit;
  Loop := ContextLoop(FContext);
  if Loop = nil then
    Exit;
  FTaskQueued := True;
  Loop.QueueMethod(@Deliver, TaskSourceDomManipulation, FContext);
end;

procedure TMediaMutationWatcher.Deliver;
const
  KindNames: array[TMediaMutationKind] of string = ('src', 'connected', 'disconnected', 'source');
var
  Batch: array of TMediaMutation;
  Index: Integer;
begin
  FTaskQueued := False;
  Batch := FPending;
  FPending := nil;
  for Index := 0 to High(Batch) do
  begin
    if not FContext.Closed and not FContext.Destroying then
      FContext.CallPlatform('onMediaMutation', [FContext.WrapNode(Batch[Index].Element),
        FContext.TextValue(KindNames[Batch[Index].Kind])]);
    Batch[Index].Element.Release;
  end;
end;

procedure TMediaMutationWatcher.NodeConnected(Node: TNode);
begin
  if IsMediaElement(Node) then
    Add(TElement(Node), MutationConnected)
  else if Node.IsElement and TElement(Node).IsHtmlElement(AtomSource) and (Node.ParentNode <> nil) and
    IsMediaElement(Node.ParentNode) then
    Add(TElement(Node.ParentNode), MutationSourceInserted);
end;

procedure TMediaMutationWatcher.NodeDisconnected(Node: TNode);
begin
  if IsMediaElement(Node) then
    Add(TElement(Node), MutationDisconnected);
end;

procedure TMediaMutationWatcher.AttributeChanged(Element: TElement; LocalName: TAtom; NamespaceId: TNamespaceId;
  const OldValue: string; HadValue: Boolean);
begin
  if (LocalName = AtomSrc) and (NamespaceId = NamespaceNone) and IsMediaElement(Element) then
    Add(Element, MutationSource);
end;

procedure WatchMediaMutations(Context: TBindingContext);
var
  Index: Integer;
begin
  if (Context = nil) or (Context.Document = nil) then
    Exit;
  for Index := 0 to Watchers.Count - 1 do
    if TMediaMutationWatcher(Watchers[Index]).FContext = Context then
      Exit;
  Watchers.Add(TMediaMutationWatcher.Create(Context));
end;

procedure ContextGoing(Context: TBindingContext);
var
  Index: Integer;
begin
  for Index := Watchers.Count - 1 downto 0 do
    if TMediaMutationWatcher(Watchers[Index]).FContext = Context then
    begin
      TMediaMutationWatcher(Watchers[Index]).Free;
      Watchers.Delete(Index);
    end;
end;

initialization
  Watchers := TList.Create;
  AtomAudio := Atomize('audio');
  AtomVideo := Atomize('video');
  AtomSource := Atomize('source');
  AtomSrc := Atomize('src');
  AddContextGoingHook(@ContextGoing);
finalization
  FreeAndNil(Watchers);
end.
