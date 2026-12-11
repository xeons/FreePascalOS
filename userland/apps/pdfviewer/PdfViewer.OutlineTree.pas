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
}

{
  The document's outline (bookmarks, Pdf.Navigation) in the sidebar's
  tree view: a node per item, expanded as the document asks (Open),
  each node's Data the item it shows (the items stay the caller's).
}
unit PdfViewer.OutlineTree;

{$mode objfpc}
{$H+}

interface

uses
  Controls.TreeView,
  Pdf.Navigation;

{ Fills Tree with Root's children (and theirs); clears it for nil. }
procedure FillOutline(Tree: TTreeView; Root: TPdfOutlineItem);
function OutlineItemOf(Node: TTreeNode): TPdfOutlineItem;

implementation

const
  { A title cut to this many bytes. }
  LongestTitle = 200;

function ShownTitle(const Title: string): string;
begin
  Result := Title;
  if Length(Result) > LongestTitle then
    Result := Copy(Result, 1, LongestTitle) + '...';
  if Result = '' then
    Result := '(untitled)';
end;

procedure AddChildren(Tree: TTreeView; Parent: TTreeNode; Item: TPdfOutlineItem; Depth: LongInt);
var
  Index: LongInt;
  Child: TPdfOutlineItem;
  Node: TTreeNode;
begin
  for Index := 0 to Item.ChildCount - 1 do
  begin
    Child := Item[Index];
    if Parent = nil then
      Node := Tree.AddRoot(ShownTitle(Child.Title))
    else
      Node := Parent.Add(ShownTitle(Child.Title));
    Node.Data := Child;
    if (Child.ChildCount > 0) and (Depth < 64) then
    begin
      AddChildren(Tree, Node, Child, Depth + 1);
      Node.Expanded := Child.Open;
    end;
  end;
end;

procedure FillOutline(Tree: TTreeView; Root: TPdfOutlineItem);
begin
  Tree.Clear;
  if Root <> nil then
    AddChildren(Tree, nil, Root, 0);
end;

function OutlineItemOf(Node: TTreeNode): TPdfOutlineItem;
begin
  if Node = nil then
    Exit(nil);
  Result := TPdfOutlineItem(Node.Data);
end;

end.
