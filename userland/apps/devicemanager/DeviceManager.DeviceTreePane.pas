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
  The tree on the left: the view chosen (Devices.Views) with a picture
  for each class and the status of each device at a glance: a mark over
  the picture (waiting, failed, disabled, no driver), the state in
  words after the name, a device that is not connected greyed; a group
  shows the worst mark among its devices. Filling it again
  (a refresh, another filter) keeps the item chosen and the open
  branches by their keys.
}
unit DeviceManager.DeviceTreePane;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Controls.Base,
  Controls.Icons,
  Controls.TreeView,
  Controls.ImageList,
  Devices.Model,
  Devices.Views;

type
  TDeviceTreePane = class
  private
    FTree: TTreeView;
    FImages: TImageList;
    FIconIndexes: array[TDeviceClassGroup] of LongInt;
    FResourceIcon: LongInt;
    FMachineIcon: LongInt;
    FRoot: TDeviceViewItem;
    FView: TDeviceView;
    procedure AddItems(Parent: TTreeNode; Item: TDeviceViewItem; Open: TStrings);
    procedure CollectOpen(Node: TTreeNode; Open: TStrings);
    function FindKey(Node: TTreeNode; const Key: string): TTreeNode;
    function IconFor(Item: TDeviceViewItem): LongInt;
    function CaptionOf(Item: TDeviceViewItem): string;
    function OverlayOf(Item: TDeviceViewItem): TIconOverlay;
  public
    constructor Create(Parent: TControl);
    destructor Destroy; override;
    { Shows Root (taken over) as View. }
    procedure Fill(Root: TDeviceViewItem; View: TDeviceView);
    { The item chosen, or nil. }
    function Chosen: TDeviceViewItem;
    { Chooses the item with Key; False if there is none. }
    function Choose(const Key: string): Boolean;
    procedure ExpandAll;
    property Tree: TTreeView read FTree;
  end;

{ The mark of a status (OverlayNone for a working device). }
function StatusOverlay(Status: TDeviceStatus): TIconOverlay;

implementation

uses
  Controls.IconTheme,
  Devices.ManagerOutput;

function StatusOverlay(Status: TDeviceStatus): TIconOverlay;
begin
  case Status of
    StatusWaiting, StatusStarting, StatusRemoving, StatusRestarting: Result := OverlayWaiting;
    StatusFailed: Result := OverlayFailed;
    StatusDisabled: Result := OverlayDisabled;
    StatusNoDriver: Result := OverlayNoDriver;
    StatusGone, StatusWarning: Result := OverlayAttention;
  else
    Result := OverlayNone;
  end;
end;

{ How bad a status is, for the worst among a group's devices. }
function Severity(Status: TDeviceStatus): Integer;
begin
  case Status of
    StatusFailed: Result := 5;
    StatusWaiting, StatusRestarting: Result := 4;
    StatusDisabled: Result := 3;
    StatusNoDriver: Result := 2;
    StatusGone, StatusStarting, StatusRemoving, StatusWarning: Result := 1;
  else
    Result := 0;
  end;
end;

function WorstStatus(Item: TDeviceViewItem; var Worst: TDeviceStatus): Boolean;
var
  Index: Integer;
begin
  if (Item.Node <> nil) and not Item.Node.Remembered and NodeNeedsAttention(Item.Node) and
     (Severity(Item.Node.Status) > Severity(Worst)) then
    Worst := Item.Node.Status;
  for Index := 0 to Item.Count - 1 do
    WorstStatus(Item[Index], Worst);
  Result := Worst <> StatusStarted;
end;

const
  GroupIcons: array[TDeviceClassGroup] of string = ('device-display', 'network', 'device-audio', 'drive',
    'device-keyboard', 'device-camera', 'drive-usb', 'device-bluetooth', 'device-processor', 'status-battery-good',
    'status-security-ok', 'computer', 'file-unknown');

constructor TDeviceTreePane.Create(Parent: TControl);
var
  Group: TDeviceClassGroup;
begin
  inherited Create;
  FImages := TImageList.Create(16, 16);
  for Group := Low(TDeviceClassGroup) to High(TDeviceClassGroup) do
    FIconIndexes[Group] := AddThemeIcon(FImages, GroupIcons[Group]);
  FResourceIcon := AddThemeIcon(FImages, 'device-processor');
  FMachineIcon := AddThemeIcon(FImages, 'computer');
  FTree := TTreeView.Create(Parent);
  FTree.Images := FImages;
  FTree.Hint := 'The devices: choose one to see it on the right';
end;

destructor TDeviceTreePane.Destroy;
begin
  FRoot.Free;
  FImages.Free;
  inherited Destroy;
end;

function TDeviceTreePane.IconFor(Item: TDeviceViewItem): LongInt;
var
  Group: TDeviceClassGroup;
begin
  if (Item.Node <> nil) and (Item.Node.Bus = BusSystem) then
    Exit(FMachineIcon);
  if Item.IsGroup and (FView = ViewByType) then
  begin
    for Group := Low(TDeviceClassGroup) to High(TDeviceClassGroup) do
      if Item.Key = 'group/' + GroupKey(Group) then
        Exit(FIconIndexes[Group]);
  end;
  if FView = ViewByResource then
    Exit(FResourceIcon);
  if Item.Node <> nil then
    for Group := Low(TDeviceClassGroup) to High(TDeviceClassGroup) do
      if Group in Item.Node.Groups then
        Exit(FIconIndexes[Group]);
  Result := FIconIndexes[GroupOther];
end;

function TDeviceTreePane.CaptionOf(Item: TDeviceViewItem): string;
begin
  if Item.IsGroup then
    Exit(Format('%s (%s)', [Item.Text, Item.Detail]));
  if (FView = ViewByResource) or (Item.Node = nil) then
  begin
    Result := Item.Text;
    if Item.Detail <> '' then
      Result := Result + ' - ' + Item.Detail;
    Exit;
  end;
  Result := Item.Text;
  if StatusShortText(Item.Node) <> '' then
    Result := Result + '  (' + StatusShortText(Item.Node) + ')';
end;

function TDeviceTreePane.OverlayOf(Item: TDeviceViewItem): TIconOverlay;
var
  Worst: TDeviceStatus;
begin
  if (Item.Node <> nil) and (FView <> ViewByResource) and NodeNeedsAttention(Item.Node) then
    Exit(StatusOverlay(Item.Node.Status));
  if not Item.IsGroup or (FView = ViewByResource) then
    Exit(OverlayNone);
  Worst := StatusStarted;
  if WorstStatus(Item, Worst) then
    Result := StatusOverlay(Worst)
  else
    Result := OverlayNone;
end;

procedure TDeviceTreePane.AddItems(Parent: TTreeNode; Item: TDeviceViewItem; Open: TStrings);
var
  Index: Integer;
  Child: TDeviceViewItem;
  Node: TTreeNode;
begin
  for Index := 0 to Item.Count - 1 do
  begin
    Child := Item[Index];
    if Parent = nil then
      Node := FTree.AddRoot(CaptionOf(Child))
    else
      Node := Parent.Add(CaptionOf(Child));
    Node.Data := Child;
    Node.ImageIndex := IconFor(Child);
    Node.Overlay := OverlayOf(Child);
    Node.Dimmed := (Child.Node <> nil) and Child.Node.Remembered;
    AddItems(Node, Child, Open);
    { Open at first: the top two levels; afterwards what was open. }
    if Open = nil then
      Node.Expanded := (Parent = nil) or (Node.Depth < 2) and (FView = ViewByConnection)
    else
      Node.Expanded := Open.IndexOf(Child.Key) >= 0;
  end;
end;

procedure TDeviceTreePane.CollectOpen(Node: TTreeNode; Open: TStrings);
var
  Index: Integer;
begin
  for Index := 0 to Node.Count - 1 do
  begin
    if Node[Index].Expanded and (Node[Index].Data <> nil) then
      Open.Add(TDeviceViewItem(Node[Index].Data).Key);
    CollectOpen(Node[Index], Open);
  end;
end;

function TDeviceTreePane.FindKey(Node: TTreeNode; const Key: string): TTreeNode;
var
  Index: Integer;
begin
  for Index := 0 to Node.Count - 1 do
  begin
    if (Node[Index].Data <> nil) and (TDeviceViewItem(Node[Index].Data).Key = Key) then
      Exit(Node[Index]);
    Result := FindKey(Node[Index], Key);
    if Result <> nil then
      Exit;
  end;
  Result := nil;
end;

function FindRootKey(Tree: TTreeView; const Key: string): TTreeNode;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to Tree.RootCount - 1 do
  begin
    if (Tree.Roots[Index].Data <> nil) and (TDeviceViewItem(Tree.Roots[Index].Data).Key = Key) then
      Exit(Tree.Roots[Index]);
  end;
end;

procedure TDeviceTreePane.Fill(Root: TDeviceViewItem; View: TDeviceView);
var
  Open: TStringList;
  ChosenKey: string;
  Index: Integer;
  SameView: Boolean;
begin
  SameView := (FRoot <> nil) and (View = FView);
  Open := nil;
  ChosenKey := '';
  if SameView then
  begin
    Open := TStringList.Create;
    for Index := 0 to FTree.RootCount - 1 do
    begin
      if FTree.Roots[Index].Expanded and (FTree.Roots[Index].Data <> nil) then
        Open.Add(TDeviceViewItem(FTree.Roots[Index].Data).Key);
      CollectOpen(FTree.Roots[Index], Open);
    end;
  end;
  if Chosen <> nil then
    ChosenKey := Chosen.Key;
  try
    FTree.Clear;
    FRoot.Free;
    FRoot := Root;
    FView := View;
    AddItems(nil, Root, Open);
  finally
    Open.Free;
  end;
  if (ChosenKey = '') or not Choose(ChosenKey) then
    if FTree.RootCount > 0 then
      FTree.Selected := FTree.Roots[0];
end;

function TDeviceTreePane.Chosen: TDeviceViewItem;
begin
  if (FTree.Selected = nil) or (FTree.Selected.Data = nil) then
    Exit(nil);
  Result := TDeviceViewItem(FTree.Selected.Data);
end;

function TDeviceTreePane.Choose(const Key: string): Boolean;
var
  Node: TTreeNode;
  Index: Integer;
  Above: TTreeNode;
begin
  Node := FindRootKey(FTree, Key);
  Index := 0;
  while (Node = nil) and (Index < FTree.RootCount) do
  begin
    Node := FindKey(FTree.Roots[Index], Key);
    Inc(Index);
  end;
  Result := Node <> nil;
  if not Result then
    Exit;
  Above := Node.Parent;
  while (Above <> nil) and (Above.Depth >= 0) do
  begin
    Above.Expanded := True;
    Above := Above.Parent;
  end;
  FTree.Selected := Node;
end;

procedure TDeviceTreePane.ExpandAll;

  procedure Expand(Node: TTreeNode);
  var
    Index: Integer;
  begin
    if Node.Count > 0 then
      Node.Expanded := True;
    for Index := 0 to Node.Count - 1 do
      Expand(Node[Index]);
  end;

var
  Index: Integer;
begin
  for Index := 0 to FTree.RootCount - 1 do
    Expand(FTree.Roots[Index]);
end;

end.
