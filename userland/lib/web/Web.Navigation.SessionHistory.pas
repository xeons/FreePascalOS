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
  A navigable's session history (HTML Standard 7.4.1): its entries in
  order and the current one. An entry has the URL, the title shown in
  the history menus, a scroll position (the web view saves it before
  leaving and gets it back when returning), the document it belongs to
  (entries made by fragment navigation or pushState share one; going
  between them does not load anything) and a slot for the serialized
  state of history.pushState. Adding an entry drops the ones after the
  current one; the oldest go beyond MaximumEntries.

  The joint session history of a page lives in its top-level
  navigable's: a navigation that adds an entry in a child navigable
  (an iframe) also adds a top-level entry of the same top-level
  document that names the child (FrameId) and the child's entry index
  (FrameIndex); traversing over it traverses the child.
}
unit Web.Navigation.SessionHistory;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Url.Records;

const
  MaximumSessionHistoryEntries = 50;

type
  TSessionHistoryEntry = class
  public
    Url: TUrlRecord;
    Title: string;
    HasScrollPosition: Boolean;
    ScrollX, ScrollY: Double;
    { Entries of one document share it. }
    DocumentId: QWord;
    { history.pushState's serialized state (the bindings own it). }
    State: Pointer;
    { A top-level entry for a child navigable's step: the child's
      identity (0: a top-level step) and its entry index. }
    FrameId: QWord;
    FrameIndex: Integer;
    function UrlText: string;
  end;

  { An entry given back to a navigable (session restore). }
  TSessionRestoreEntry = record
    Url: TUrlRecord;
    Title: string;
  end;

  TSessionHistory = class
  private
    FEntries: TList;
    FIndex: Integer;
    function GetEntry(Position: Integer): TSessionHistoryEntry;
    function GetCount: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    { Adds Entry after the current one (dropping those after it); it
      becomes current. }
    procedure Push(Entry: TSessionHistoryEntry);
    { Entry takes the current one's place. }
    procedure ReplaceCurrent(Entry: TSessionHistoryEntry);
    function Current: TSessionHistoryEntry;
    { The entries become these (owned from now on; the old ones are
      freed), Index the current one. }
    procedure ReplaceAll(const NewEntries: array of TSessionHistoryEntry; NewIndex: Integer);
    { Drops the joint entries of a child navigable that went (the
      current one moves with the entries before it). }
    procedure RemoveFrameEntries(FrameId: QWord);
    function CanTraverse(Delta: Integer): Boolean;
    function CanGoBack: Boolean;
    function CanGoForward: Boolean;
    property Count: Integer read GetCount;
    property Index: Integer read FIndex write FIndex;
    property Entries[Position: Integer]: TSessionHistoryEntry read GetEntry; default;
  end;

implementation

function TSessionHistoryEntry.UrlText: string;
begin
  Result := SerializeUrl(Url);
end;

constructor TSessionHistory.Create;
begin
  inherited Create;
  FEntries := TList.Create;
  FIndex := -1;
end;

destructor TSessionHistory.Destroy;
var
  Position: Integer;
begin
  for Position := 0 to FEntries.Count - 1 do
    TSessionHistoryEntry(FEntries[Position]).Free;
  FEntries.Free;
  inherited Destroy;
end;

function TSessionHistory.GetEntry(Position: Integer): TSessionHistoryEntry;
begin
  Result := TSessionHistoryEntry(FEntries[Position]);
end;

function TSessionHistory.GetCount: Integer;
begin
  Result := FEntries.Count;
end;

procedure TSessionHistory.Push(Entry: TSessionHistoryEntry);
begin
  while FEntries.Count > FIndex + 1 do
  begin
    TSessionHistoryEntry(FEntries[FEntries.Count - 1]).Free;
    FEntries.Delete(FEntries.Count - 1);
  end;
  FEntries.Add(Entry);
  while FEntries.Count > MaximumSessionHistoryEntries do
  begin
    TSessionHistoryEntry(FEntries[0]).Free;
    FEntries.Delete(0);
  end;
  FIndex := FEntries.Count - 1;
end;

procedure TSessionHistory.ReplaceCurrent(Entry: TSessionHistoryEntry);
begin
  if FIndex < 0 then
  begin
    Push(Entry);
    Exit;
  end;
  TSessionHistoryEntry(FEntries[FIndex]).Free;
  FEntries[FIndex] := Entry;
end;

function TSessionHistory.Current: TSessionHistoryEntry;
begin
  if (FIndex < 0) or (FIndex >= FEntries.Count) then
    Exit(nil);
  Result := TSessionHistoryEntry(FEntries[FIndex]);
end;

procedure TSessionHistory.ReplaceAll(const NewEntries: array of TSessionHistoryEntry; NewIndex: Integer);
var
  Position: Integer;
begin
  for Position := 0 to FEntries.Count - 1 do
    TSessionHistoryEntry(FEntries[Position]).Free;
  FEntries.Clear;
  for Position := 0 to High(NewEntries) do
    FEntries.Add(NewEntries[Position]);
  while FEntries.Count > MaximumSessionHistoryEntries do
  begin
    TSessionHistoryEntry(FEntries[0]).Free;
    FEntries.Delete(0);
    Dec(NewIndex);
  end;
  if FEntries.Count = 0 then
    FIndex := -1
  else if NewIndex < 0 then
    FIndex := 0
  else if NewIndex >= FEntries.Count then
    FIndex := FEntries.Count - 1
  else
    FIndex := NewIndex;
end;

procedure TSessionHistory.RemoveFrameEntries(FrameId: QWord);
var
  Position: Integer;
begin
  if FrameId = 0 then
    Exit;
  Position := FEntries.Count - 1;
  while Position >= 0 do
  begin
    if TSessionHistoryEntry(FEntries[Position]).FrameId = FrameId then
    begin
      TSessionHistoryEntry(FEntries[Position]).Free;
      FEntries.Delete(Position);
      if FIndex >= Position then
        Dec(FIndex);
    end;
    Dec(Position);
  end;
  if (FIndex < 0) and (FEntries.Count > 0) then
    FIndex := 0;
end;

function TSessionHistory.CanTraverse(Delta: Integer): Boolean;
begin
  Result := (Delta <> 0) and (FIndex + Delta >= 0) and (FIndex + Delta < FEntries.Count);
end;

function TSessionHistory.CanGoBack: Boolean;
begin
  Result := CanTraverse(-1);
end;

function TSessionHistory.CanGoForward: Boolean;
begin
  Result := CanTraverse(1);
end;

end.
