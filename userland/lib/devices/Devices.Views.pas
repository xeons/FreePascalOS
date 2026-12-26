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
  The views of the Device Manager and the devices command, as trees of
  items any front end can show (a tree control, indented text, JSON):

  - By type: the class groups in their order, then the devices of each
    (a device in several groups is under each; USB interfaces are parts
    of their device, not devices of their own).
  - By connection: the machine, its buses, and what is on each, as the
    hardware connects them.
  - By resource: memory ranges, I/O ports, interrupts (each vector with
    its count and owners), bus numbers and GPIO pins, sorted by address.
  - By driver: each driver and the devices it holds, then the devices
    with no driver ("what would unloading it stop?").
  - By dependency: each supplier (a parent bus is left out: By
    connection shows those) and the devices that need it, with the
    link's kind ("why is this waiting?").
  - By power: active, idle and powered down, kept up, not managed by
    its bus, each device with what holds it (Devices.PowerTexts).
  - Problems: only the devices that need attention, the most recent
    change first.

  The filter keeps the devices whose name, identifier, driver, location
  or a property contains the search text, and those with the asked
  status; By connection keeps the ancestors of what matches, so the
  matches stay where they are.
}
unit Devices.Views;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Contnrs,
  Devices.Model,
  Devices.PowerTexts;

type
  TDeviceView = (ViewByType, ViewByConnection, ViewByResource, ViewByDriver, ViewByDependency, ViewByPower,
    ViewProblems, ViewByHost);

  TDeviceFilter = record
    { Words that must all appear (any case). }
    Text: string;
    { Only devices that need attention: waiting, failed, disabled, no
      driver, gone. }
    ProblemsOnly: Boolean;
    { The hidden devices too (empty buses, remembered devices that are
      not connected). }
    ShowHidden: Boolean;
  end;

  TDeviceViewItem = class
  private
    FChildren: TObjectList;
    function GetChild(Index: Integer): TDeviceViewItem;
    function GetCount: Integer;
  public
    Text: string;
    { The second column: the driver, or a resource's owner. }
    Detail: string;
    { The device the item is (nil for a group). }
    Node: TDeviceNode;
    Resource: TDeviceResource;
    Interrupt: TInterruptSource;
    IsGroup: Boolean;
    { A stable key for keeping the selection and expansion across
      refreshes ("group/display", a node's identifier). }
    Key: string;
    constructor Create;
    destructor Destroy; override;
    function Add(const ItemText: string): TDeviceViewItem;
    property Count: Integer read GetCount;
    property Children[Index: Integer]: TDeviceViewItem read GetChild; default;
  end;

{ The view's items under a root item that is not shown (the caller
  frees it). }
function BuildView(Tree: TDeviceTree; View: TDeviceView; constref Filter: TDeviceFilter): TDeviceViewItem;
function NodeMatches(Node: TDeviceNode; constref Filter: TDeviceFilter): Boolean;
function NoFilter: TDeviceFilter;
function ViewName(View: TDeviceView): string;
{ "type", "connection", "resource" }
function ViewKey(View: TDeviceView): string;
function NodeNeedsAttention(Node: TDeviceNode): Boolean;
{ The line an item shows: "[ok] Intel HD Audio controller". }
function NodeTitle(Node: TDeviceNode): string;

implementation

function NoFilter: TDeviceFilter;
begin
  Result := Default(TDeviceFilter);
end;

function ViewName(View: TDeviceView): string;
begin
  case View of
    ViewByType: Result := 'By type';
    ViewByConnection: Result := 'By connection';
    ViewByDriver: Result := 'By driver';
    ViewByDependency: Result := 'By dependency';
    ViewByPower: Result := 'By power';
    ViewProblems: Result := 'Problems';
    ViewByHost: Result := 'By host';
  else
    Result := 'By resource';
  end;
end;

function ViewKey(View: TDeviceView): string;
begin
  case View of
    ViewByType: Result := 'type';
    ViewByConnection: Result := 'connection';
    ViewByDriver: Result := 'driver';
    ViewByDependency: Result := 'dependency';
    ViewByPower: Result := 'power';
    ViewProblems: Result := 'problems';
    ViewByHost: Result := 'host';
  else
    Result := 'resource';
  end;
end;

function NodeNeedsAttention(Node: TDeviceNode): Boolean;
begin
  Result := (Node.Status in ProblemStatuses) and not Node.Remembered and
    (not Node.IsBus or (Node.Status in [StatusWaiting, StatusFailed, StatusDisabled]));
end;

function NodeTitle(Node: TDeviceNode): string;
begin
  Result := Node.Name;
end;

constructor TDeviceViewItem.Create;
begin
  inherited Create;
  FChildren := TObjectList.Create(True);
end;

destructor TDeviceViewItem.Destroy;
begin
  FChildren.Free;
  inherited Destroy;
end;

function TDeviceViewItem.Add(const ItemText: string): TDeviceViewItem;
begin
  Result := TDeviceViewItem.Create;
  Result.Text := ItemText;
  FChildren.Add(Result);
end;

function TDeviceViewItem.GetChild(Index: Integer): TDeviceViewItem;
begin
  Result := TDeviceViewItem(FChildren[Index]);
end;

function TDeviceViewItem.GetCount: Integer;
begin
  Result := FChildren.Count;
end;

function NodeText(Node: TDeviceNode): string;
var
  Index: Integer;
begin
  Result := Node.Name + #10 + Node.Id + #10 + Node.Driver + #10 + Node.Location + #10 + Node.StatusText + #10 +
    Node.StatusCode;
  if Node.KernelId <> 0 then
    Result := Result + #10'#' + IntToStr(Node.KernelId);
  if Node.KernelName <> '' then
    Result := Result + #10 + Node.KernelName;
  for Index := 0 to Node.Identifiers.Count - 1 do
    Result := Result + #10 + Node.Identifiers[Index];
  for Index := 0 to High(Node.Properties) do
    if not Node.Properties[Index].Sensitive then
      Result := Result + #10 + Node.Properties[Index].Value;
  Result := LowerCase(Result);
end;

function NodeMatches(Node: TDeviceNode; constref Filter: TDeviceFilter): Boolean;
var
  Words: TStringList;
  Word: string;
  Haystack: string;
begin
  if Node.IsHidden and not Filter.ShowHidden then
    Exit(False);
  if Filter.ProblemsOnly and not NodeNeedsAttention(Node) then
    Exit(False);
  if Trim(Filter.Text) = '' then
    Exit(True);
  Haystack := NodeText(Node);
  Words := TStringList.Create;
  try
    Words.Delimiter := ' ';
    Words.StrictDelimiter := True;
    Words.DelimitedText := LowerCase(Trim(Filter.Text));
    for Word in Words do
      if (Word <> '') and (Pos(Word, Haystack) = 0) then
        Exit(False);
  finally
    Words.Free;
  end;
  Result := True;
end;

function NodeItem(Parent: TDeviceViewItem; Node: TDeviceNode): TDeviceViewItem;
begin
  Result := Parent.Add(NodeTitle(Node));
  Result.Node := Node;
  Result.Key := Node.Id;
  if Node.Driver <> '' then
    Result.Detail := Node.Driver
  else
    Result.Detail := StatusName(Node.Status);
end;

{ By type: is Node one of the devices listed (not the machine, a group
  of the views' own, a root bus or a part)? }
function IsListedDevice(Tree: TDeviceTree; Node: TDeviceNode): Boolean;
begin
  Result := (Node <> Tree.Root) and (Node.Bus <> BusGroup) and not Node.IsPart;
end;

function CompareItems(First, Second: Pointer): Integer;
begin
  Result := CompareText(TDeviceViewItem(First).Text, TDeviceViewItem(Second).Text);
  if Result = 0 then
    Result := CompareStr(TDeviceViewItem(First).Key, TDeviceViewItem(Second).Key);
end;

procedure SortChildren(Item: TDeviceViewItem);
begin
  Item.FChildren.Sort(@CompareItems);
end;

procedure BuildByType(Tree: TDeviceTree; Root: TDeviceViewItem; constref Filter: TDeviceFilter);
var
  Group: TDeviceClassGroup;
  GroupItem: TDeviceViewItem;
  Index: Integer;
  Node: TDeviceNode;
begin
  for Group := Low(TDeviceClassGroup) to High(TDeviceClassGroup) do
  begin
    GroupItem := nil;
    for Index := 0 to Tree.Count - 1 do
    begin
      Node := Tree[Index];
      if not (Group in Node.Groups) or not IsListedDevice(Tree, Node) or not NodeMatches(Node, Filter) then
        Continue;
      if GroupItem = nil then
      begin
        GroupItem := Root.Add(GroupName(Group));
        GroupItem.IsGroup := True;
        GroupItem.Key := 'group/' + GroupKey(Group);
      end;
      NodeItem(GroupItem, Node);
    end;
    if GroupItem <> nil then
    begin
      SortChildren(GroupItem);
      GroupItem.Detail := IntToStr(GroupItem.Count);
    end;
  end;
end;

{ Adds Node and what is under it; False (and nothing added) if neither
  it nor anything under it matches. }
function AddConnection(Parent: TDeviceViewItem; Node: TDeviceNode; constref Filter: TDeviceFilter): Boolean;
var
  Item: TDeviceViewItem;
  Index: Integer;
  AnyChild: Boolean;
begin
  if Node.IsHidden and not Filter.ShowHidden then
    Exit(False);
  Item := NodeItem(Parent, Node);
  AnyChild := False;
  for Index := 0 to Node.ChildCount - 1 do
    if AddConnection(Item, Node.Children[Index], Filter) then
      AnyChild := True;
  Result := AnyChild or NodeMatches(Node, Filter);
  if not Result then
    Parent.FChildren.Remove(Item);
end;

function CompareResources(First, Second: Pointer): Integer;
var
  A, B: TDeviceViewItem;
begin
  A := TDeviceViewItem(First);
  B := TDeviceViewItem(Second);
  if (A.Resource <> nil) and (B.Resource <> nil) then
  begin
    if A.Resource.Start < B.Resource.Start then
      Exit(-1);
    if A.Resource.Start > B.Resource.Start then
      Exit(1);
  end;
  if (A.Interrupt <> nil) and (B.Interrupt <> nil) then
  begin
    if A.Interrupt.Vector < B.Interrupt.Vector then
      Exit(-1);
    if A.Interrupt.Vector > B.Interrupt.Vector then
      Exit(1);
  end;
  Result := CompareText(A.Text, B.Text);
end;

procedure BuildByResource(Tree: TDeviceTree; Root: TDeviceViewItem; constref Filter: TDeviceFilter);
var
  Kind: TDeviceResourceKind;
  KindItem: TDeviceViewItem;
  Item: TDeviceViewItem;
  Index: Integer;
  Position: Integer;
  Node: TDeviceNode;
  Resource: TDeviceResource;
  Source: TInterruptSource;
  AnyOwnerMatches: Boolean;
  Owner: Integer;
begin
  for Kind := Low(TDeviceResourceKind) to High(TDeviceResourceKind) do
  begin
    KindItem := TDeviceViewItem.Create;
    KindItem.Text := ResourceKindName(Kind);
    KindItem.IsGroup := True;
    KindItem.Key := 'group/' + ResourceKindKey(Kind);
    if Kind = ResourceInterrupt then
      for Index := 0 to Tree.InterruptCount - 1 do
      begin
        Source := Tree.Interrupts[Index];
        AnyOwnerMatches := Trim(Filter.Text) = '';
        for Owner := 0 to High(Source.Owners) do
          if (Source.Owners[Owner].Node <> nil) and NodeMatches(Source.Owners[Owner].Node, Filter) then
            AnyOwnerMatches := True
          else if (Source.Owners[Owner].Node = nil) and (Trim(Filter.Text) <> '') and
                  (Pos(LowerCase(Trim(Filter.Text)), LowerCase(Source.Owners[Owner].Text)) > 0) then
            AnyOwnerMatches := True;
        if not AnyOwnerMatches or Filter.ProblemsOnly then
          Continue;
        Item := KindItem.Add(Format('%s: %d interrupts', [Source.Title, Source.Count]));
        Item.Interrupt := Source;
        Item.Detail := Source.OwnerText;
        Item.Key := Format('vector/%d', [Source.Vector]);
        for Owner := 0 to High(Source.Owners) do
          if Source.Owners[Owner].Node <> nil then
          begin
            Item.Node := Source.Owners[Owner].Node;
            Break;
          end;
      end;
    for Index := 0 to Tree.Count - 1 do
    begin
      Node := Tree[Index];
      if not NodeMatches(Node, Filter) then
        Continue;
      for Position := 0 to Node.ResourceCount - 1 do
      begin
        Resource := Node.Resources[Position];
        if Resource.Kind <> Kind then
          Continue;
        { Connected interrupts are listed by vector above. }
        if (Kind = ResourceInterrupt) and (Resource.Count >= 0) then
          Continue;
        if Kind = ResourceInterrupt then
          Item := KindItem.Add(Resource.Text + ' (declared, not connected)')
        else
          Item := KindItem.Add(Resource.Text);
        Item.Resource := Resource;
        Item.Node := Node;
        Item.Detail := Node.Name;
        Item.Key := Format('%s/%s/%d', [ResourceKindKey(Kind), Node.Id, Position]);
      end;
    end;
    if KindItem.Count = 0 then
    begin
      KindItem.Free;
      Continue;
    end;
    KindItem.FChildren.Sort(@CompareResources);
    KindItem.Detail := IntToStr(KindItem.Count);
    Root.FChildren.Add(KindItem);
  end;
end;

{ A group item under Root, found by key or made. }
function GroupItemOf(Root: TDeviceViewItem; const Key, Title: string): TDeviceViewItem;
var
  Index: Integer;
begin
  for Index := 0 to Root.Count - 1 do
    if Root[Index].Key = Key then
      Exit(Root[Index]);
  Result := Root.Add(Title);
  Result.IsGroup := True;
  Result.Key := Key;
end;

procedure CountGroups(Root: TDeviceViewItem);
var
  Index: Integer;
begin
  for Index := 0 to Root.Count - 1 do
  begin
    SortChildren(Root[Index]);
    Root[Index].Detail := IntToStr(Root[Index].Count);
  end;
end;

procedure BuildByDriver(Tree: TDeviceTree; Root: TDeviceViewItem; constref Filter: TDeviceFilter);
var
  Index: Integer;
  Node: TDeviceNode;
  Group: TDeviceViewItem;
  NoDriver: TDeviceViewItem;
begin
  NoDriver := nil;
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if not IsListedDevice(Tree, Node) or not NodeMatches(Node, Filter) then
      Continue;
    if (Node.Driver <> '') and not Node.DriverImplied then
    begin
      Group := GroupItemOf(Root, 'driver/' + Node.Driver, Node.Driver);
      NodeItem(Group, Node).Detail := StatusName(Node.Status);
    end
    else if Node.Status in [StatusNoDriver, StatusDisabled, StatusFailed, StatusWaiting] then
    begin
      if NoDriver = nil then
      begin
        NoDriver := TDeviceViewItem.Create;
        NoDriver.Text := 'No driver';
        NoDriver.IsGroup := True;
        NoDriver.Key := 'group/no-driver';
      end;
      NodeItem(NoDriver, Node);
    end;
  end;
  SortChildren(Root);
  if NoDriver <> nil then
    Root.FChildren.Add(NoDriver);
  CountGroups(Root);
end;

procedure BuildByDependency(Tree: TDeviceTree; Root: TDeviceViewItem; constref Filter: TDeviceFilter);
var
  Index: Integer;
  Link: Integer;
  Node: TDeviceNode;
  Supplier: TDeviceNode;
  Group: TDeviceViewItem;
  Item: TDeviceViewItem;
  Title: string;
begin
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if not NodeMatches(Node, Filter) then
      Continue;
    for Link := 0 to High(Node.Links) do
    begin
      if not Node.Links[Link].Supplier or (Node.Links[Link].Kind = 'parent') then
        Continue;
      Supplier := nil;
      if Node.Links[Link].OtherId <> '' then
        Supplier := Tree.Find(Node.Links[Link].OtherId);
      if Supplier <> nil then
        Title := NodeTitle(Supplier)
      else if Node.Links[Link].OtherName <> '' then
        Title := Node.Links[Link].OtherName + ' (no node)'
      else
        Title := 'an unknown supplier';
      Group := GroupItemOf(Root, 'supplier/' + Node.Links[Link].OtherId + '/' + Node.Links[Link].OtherName, Title);
      Group.IsGroup := Supplier = nil;
      Group.Node := Supplier;
      Item := NodeItem(Group, Node);
      Item.Detail := Node.Links[Link].Kind;
      if Node.Links[Link].Notes <> '' then
        Item.Detail := Item.Detail + ', ' + Node.Links[Link].Notes;
      Item.Key := Node.Id + '/' + Group.Key;
    end;
  end;
  SortChildren(Root);
  for Index := 0 to Root.Count - 1 do
  begin
    SortChildren(Root[Index]);
    if Root[Index].Node <> nil then
      Root[Index].Detail := Format('%d needing it', [Root[Index].Count])
    else
      Root[Index].Detail := IntToStr(Root[Index].Count);
  end;
end;

procedure BuildByPower(Tree: TDeviceTree; Root: TDeviceViewItem; constref Filter: TDeviceFilter);
var
  Group: TPowerGroup;
  GroupItem: TDeviceViewItem;
  Index: Integer;
  Node: TDeviceNode;
  Item: TDeviceViewItem;
begin
  for Group := Low(TPowerGroup) to High(TPowerGroup) do
  begin
    GroupItem := nil;
    for Index := 0 to Tree.Count - 1 do
    begin
      Node := Tree[Index];
      if (Node.KernelId = 0) or not IsListedDevice(Tree, Node) or not NodeMatches(Node, Filter) or
         (PowerGroupOf(Node) <> Group) then
        Continue;
      if GroupItem = nil then
      begin
        GroupItem := Root.Add(PowerGroupName(Group));
        GroupItem.IsGroup := True;
        GroupItem.Key := 'power/' + PowerGroupKey(Group);
      end;
      Item := NodeItem(GroupItem, Node);
      if Group in [PowerGroupActive, PowerGroupKeptUp] then
        Item.Detail := Node.Power.Holders
      else
        Item.Detail := PowerStateText(Node);
    end;
    if GroupItem <> nil then
    begin
      SortChildren(GroupItem);
      GroupItem.Detail := IntToStr(GroupItem.Count);
    end;
  end;
end;

function CompareRecent(First, Second: Pointer): Integer;
var
  A, B: TDeviceNode;
begin
  A := TDeviceViewItem(First).Node;
  B := TDeviceViewItem(Second).Node;
  if A.StateTime > B.StateTime then
    Exit(-1);
  if A.StateTime < B.StateTime then
    Exit(1);
  Result := CompareText(A.Name, B.Name);
end;

procedure BuildProblems(Tree: TDeviceTree; Root: TDeviceViewItem; constref Filter: TDeviceFilter);
var
  Index: Integer;
  Node: TDeviceNode;
  Item: TDeviceViewItem;
begin
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if (Node = Tree.Root) or (Node.Bus = BusGroup) or not NodeNeedsAttention(Node) or
       not NodeMatches(Node, Filter) then
      Continue;
    Item := NodeItem(Root, Node);
    Item.Detail := StatusName(Node.Status);
    if Node.StatusCode <> '' then
      Item.Detail := Item.Detail + ' ' + Node.StatusCode;
  end;
  Root.FChildren.Sort(@CompareRecent);
end;

{ Where each driver runs: the kernel, or each user-mode host process
  with the devices its drivers drive there (a host can serve several),
  then those waiting for a host. }
procedure BuildByHost(Tree: TDeviceTree; Root: TDeviceViewItem; constref Filter: TDeviceFilter);
var
  Index: Integer;
  Node: TDeviceNode;
  Group: TDeviceViewItem;
begin
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if not IsListedDevice(Tree, Node) or not NodeMatches(Node, Filter) or (Node.Driver = '') or
       Node.DriverImplied then
      Continue;
    if Node.DriverMode <> 'user' then
      Group := GroupItemOf(Root, 'host/kernel', 'In the kernel')
    else if Node.HostProcessId = 0 then
      Group := GroupItemOf(Root, 'host/waiting', 'User mode, waiting for a host')
    else
      Group := GroupItemOf(Root, Format('host/%d', [Node.HostProcessId]),
        Format('Host process %d (user mode)', [Node.HostProcessId]));
    NodeItem(Group, Node).Detail := Node.Driver;
  end;
  SortChildren(Root);
  CountGroups(Root);
end;

function BuildView(Tree: TDeviceTree; View: TDeviceView; constref Filter: TDeviceFilter): TDeviceViewItem;
begin
  Result := TDeviceViewItem.Create;
  case View of
    ViewByType: BuildByType(Tree, Result, Filter);
    ViewByConnection: AddConnection(Result, Tree.Root, Filter);
    ViewByResource: BuildByResource(Tree, Result, Filter);
    ViewByDriver: BuildByDriver(Tree, Result, Filter);
    ViewByDependency: BuildByDependency(Tree, Result, Filter);
    ViewByPower: BuildByPower(Tree, Result, Filter);
    ViewProblems: BuildProblems(Tree, Result, Filter);
    ViewByHost: BuildByHost(Tree, Result, Filter);
  end;
end;

end.
