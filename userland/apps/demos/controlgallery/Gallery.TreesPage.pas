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
  The Trees page: a tree view of folders (System open, with bin, lib
  and its fonts, etc; Home with user, whose children are made only when
  it is first opened) and a breadcrumb bar following the node chosen -
  its segments go back up the tree, its chevrons list a node's
  children, and typing a path in it (a click right of the segments)
  goes there. The options show the tree's lines, enable or disable it,
  and add a node under the chosen one or delete it.

  It prints, besides the tree's own changes:

    tree TEXT             a node was chosen
    expanded TEXT 0|1     a node was opened or closed
    activated TEXT        a node without children double-clicked
    navigate PATH         the breadcrumb bar went to PATH
    place tree-line-1 X Y the tree's first row
}
unit Gallery.TreesPage;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Controls.Base,
  Controls.Panels,
  Controls.TreeView,
  Controls.BreadcrumbBar,
  Gallery.PageBase;

type
  TTreesPage = class(TGalleryPage)
  private
    FTree: TTreeView;
    FBar: TBreadcrumbBar;
    FAdded: LongInt;
    procedure BuildTree;
    procedure BuildOptions;
    function NodePath(Node: TTreeNode): string;
    function NodeAtPath(const Path: string): TTreeNode;
    procedure ShowPathOf(Node: TTreeNode);
    procedure TreeChanged(Sender: TControl);
    procedure NodeExpanded(Sender: TTreeView; Node: TTreeNode);
    procedure NodeActivated(Sender: TTreeView; Node: TTreeNode);
    procedure BarNavigated(Sender: TControl; const Path: string);
    procedure BarListsChildren(Sender: TControl; const Path: string; Names: TStrings);
    procedure LinesChanged(Sender: TControl);
    procedure AddClicked(Sender: TControl);
    procedure DeleteClicked(Sender: TControl);
  protected
    procedure Build; override;
  public
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Windowing.Connection,
  Controls.Icons,
  Controls.Toggles;

procedure TTreesPage.Build;
begin
  FBar := TBreadcrumbBar.Create(Self);
  FBar.SetBounds(PageMargin, PageMargin, 524, 26);
  FBar.OnNavigate := @BarNavigated;
  FBar.OnPathEntered := @BarNavigated;
  FBar.OnListChildren := @BarListsChildren;
  FBar.Hint := 'A breadcrumb bar: a click on a segment goes there, on a chevron lists what is inside';
  AddToEnabled(FBar);
  BuildTree;
  BuildOptions;
  ShowPathOf(FTree.Selected);
end;

procedure TTreesPage.BuildTree;
var
  System: TTreeNode;
  Node: TTreeNode;
begin
  FTree := TTreeView.Create(Self);
  FTree.SetBounds(PageMargin, 42, 260, 230);
  System := FTree.AddRoot('System');
  System.SetIcon(StockIconFixedDisk);
  System.Add('bin').SetIcon(StockIconFolder);
  Node := System.Add('lib');
  Node.SetIcon(StockIconFolder);
  Node.Add('fonts').SetIcon(StockIconFolder);
  System.Add('etc').SetIcon(StockIconFolder);
  System.Add('readme.txt').SetIcon(StockIconDocument);
  System.Expanded := True;
  Node := FTree.AddRoot('Home');
  Node.SetIcon(StockIconFolder);
  Node := Node.Add('user');
  Node.SetIcon(StockIconFolder);
  { Its children come when it is first opened (NodeExpanded). }
  Node.MayHaveChildren := True;
  FTree.Selected := System;
  FTree.OnChange := @TreeChanged;
  FTree.OnExpandChanged := @NodeExpanded;
  FTree.OnActivate := @NodeActivated;
  FTree.Hint := 'A tree view: arrows move and open, a click on a box opens';
  WatchFocus(FTree, 'tree');
  AddToEnabled(FTree);
end;

procedure TTreesPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', 280, 42, 252, 130);
  AddEnabledOption(Group, 10, 22);
  AddOption(Group, 'Show &lines', 10, 46, FTree.ShowLines, @LinesChanged);
  AddToEnabled(AddCommand(Group, '&Add a node', 10, 74, 110, @AddClicked));
  AddToEnabled(AddCommand(Group, '&Delete it', 128, 74, 110, @DeleteClicked));
  AddNote(Self, 'User''s folders are made when it is first opened, as a disk''s are listed.',
    280, 182, 252, 60);
end;

function TTreesPage.NodePath(Node: TTreeNode): string;
begin
  Result := '';
  while (Node <> nil) and (Node.Depth >= 0) do
  begin
    Result := '/' + Node.Text + Result;
    Node := Node.Parent;
  end;
end;

{ The node a path names, or nil. }
function TTreesPage.NodeAtPath(const Path: string): TTreeNode;
var
  Names: TStringList;
  Index: LongInt;
  Child: LongInt;
  Found: TTreeNode;
begin
  Result := nil;
  Names := TStringList.Create;
  try
    Names.Delimiter := '/';
    Names.StrictDelimiter := True;
    Names.DelimitedText := Path;
    for Index := 0 to Names.Count - 1 do
    begin
      if Names[Index] = '' then
        Continue;
      Found := nil;
      if Result = nil then
      begin
        for Child := 0 to FTree.RootCount - 1 do
          if FTree.Roots[Child].Text = Names[Index] then
            Found := FTree.Roots[Child];
      end
      else
        for Child := 0 to Result.Count - 1 do
          if Result.Children[Child].Text = Names[Index] then
            Found := Result.Children[Child];
      if Found = nil then
        Exit(nil);
      Result := Found;
    end;
  finally
    Names.Free;
  end;
end;

procedure TTreesPage.ShowPathOf(Node: TTreeNode);
var
  Captions: array of string;
  Paths: array of string;
  Count: LongInt;
  Index: LongInt;
begin
  if Node = nil then
    Count := 0
  else
    Count := Node.Depth + 1;
  SetLength(Captions, Count);
  SetLength(Paths, Count);
  for Index := Count - 1 downto 0 do
  begin
    Captions[Index] := Node.Text;
    Paths[Index] := NodePath(Node);
    Node := Node.Parent;
  end;
  FBar.SetSegments(Captions, Paths);
  if Count > 0 then
    FBar.EditText := Paths[Count - 1]
  else
    FBar.EditText := '/';
end;

procedure TTreesPage.TreeChanged(Sender: TControl);
begin
  if FTree.Selected = nil then
    Exit;
  Log('tree ' + FTree.Selected.Text);
  ShowPathOf(FTree.Selected);
end;

procedure TTreesPage.NodeExpanded(Sender: TTreeView; Node: TTreeNode);
begin
  Log(Format('expanded %s %d', [Node.Text, Ord(Node.Expanded)]));
  if Node.Expanded and Node.MayHaveChildren and (Node.Count = 0) then
  begin
    Node.MayHaveChildren := False;
    Node.Add('Documents').SetIcon(StockIconFolder);
    Node.Add('Pictures').SetIcon(StockIconFolder);
    Node.Add('notes.txt').SetIcon(StockIconDocument);
    Log('filled ' + Node.Text);
  end;
end;

procedure TTreesPage.NodeActivated(Sender: TTreeView; Node: TTreeNode);
begin
  Log('activated ' + Node.Text);
end;

procedure TTreesPage.BarNavigated(Sender: TControl; const Path: string);
var
  Node: TTreeNode;
begin
  Log('navigate ' + Path);
  Node := NodeAtPath(Path);
  if Node = nil then
  begin
    Log('no node ' + Path);
    ShowPathOf(FTree.Selected);
    Exit;
  end;
  if Node.Depth > 0 then
    Node.Parent.Expanded := True;
  FTree.Selected := Node;
end;

procedure TTreesPage.BarListsChildren(Sender: TControl; const Path: string; Names: TStrings);
var
  Node: TTreeNode;
  Index: LongInt;
begin
  Node := NodeAtPath(Path);
  if Node = nil then
    Exit;
  for Index := 0 to Node.Count - 1 do
    if Node.Children[Index].Count > 0 then
      Names.Add(Node.Children[Index].Text);
end;

procedure TTreesPage.LinesChanged(Sender: TControl);
begin
  FTree.ShowLines := TCheckBox(Sender).Checked;
end;

procedure TTreesPage.AddClicked(Sender: TControl);
var
  Node: TTreeNode;
begin
  if FTree.Selected = nil then
    Node := FTree.AddRoot('New root')
  else
  begin
    Inc(FAdded);
    Node := FTree.Selected.Add('New ' + IntToStr(FAdded));
    FTree.Selected.Expanded := True;
  end;
  Node.SetIcon(StockIconFolder);
  FTree.Selected := Node;
end;

procedure TTreesPage.DeleteClicked(Sender: TControl);
var
  Node: TTreeNode;
begin
  Node := FTree.Selected;
  if Node = nil then
    Exit;
  Log('deleted ' + Node.Text);
  FTree.DeleteNode(Node);
  ShowPathOf(FTree.Selected);
end;

procedure TTreesPage.TellPlaces;
begin
  TellPlace('tree-line-1', FTree, Scaled(40), FTree.RowMiddle(0));
end;

end.
