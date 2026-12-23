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
  The three views of the Device Manager and the devices command, as
  trees of items any front end can show (a tree control, indented text,
  JSON):

  - By type: the class groups in their order, then the devices of each
    (a device in several groups is under each; USB interfaces are parts
    of their device, not devices of their own).
  - By connection: the machine, its buses, and what is on each, as the
    hardware connects them.
  - By resource: memory ranges, I/O ports, interrupts (each vector with
    its count and owners), bus numbers and GPIO pins, sorted by address.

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
  Devices.Model;

type
  TDeviceView = (ViewByType, ViewByConnection, ViewByResource);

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
  else
    Result := 'By resource';
  end;
end;

function ViewKey(View: TDeviceView): string;
begin
  case View of
    ViewByType: Result := 'type';
    ViewByConnection: Result := 'connection';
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

function BuildView(Tree: TDeviceTree; View: TDeviceView; constref Filter: TDeviceFilter): TDeviceViewItem;
begin
  Result := TDeviceViewItem.Create;
  case View of
    ViewByType: BuildByType(Tree, Result, Filter);
    ViewByConnection: AddConnection(Result, Tree.Root, Filter);
    ViewByResource: BuildByResource(Tree, Result, Filter);
  end;
end;

end.
