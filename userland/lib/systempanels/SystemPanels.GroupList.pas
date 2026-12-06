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
  The named scheduling groups in a list view, as a tree: each group
  under its parent, indented by its depth, with its weight, its cap, how
  much of a processor it used lately, its members (processes and
  groups) and whether its cap holds it back now (and how often it did).
  Refresh reads them again (CallListSchedulingGroups) and keeps the
  chosen group chosen. The Control Panel's Processors page and the task
  manager's Groups tab both show it.
}
unit SystemPanels.GroupList;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Controls.Base,
  Controls.ListView,
  Sys.SchedulingGroups;

type
  TSchedulingGroupList = class(TListView)
  private
    FGroups: TSchedulingGroupArray;
    FRowGroups: array of Integer;
  public
    constructor Create(AParent: TControl); override;
    { Reads the groups again and shows them. }
    procedure Refresh;
    { The group of the chosen row; False if none is chosen. }
    function ChosenGroup(out Group: TAbiSchedulingGroup): Boolean;
    { The row of group Id (-1: none). }
    function RowOfGroup(Id: LongWord): LongInt;
    property Groups: TSchedulingGroupArray read FGroups;
  end;

{ "web (3)" for a combo box of groups: every group's name in tree order
  with its id, the top first ("(none)"). Ids[i] is item i's group. }
procedure ListGroupChoices(const Groups: TSchedulingGroupArray; out Captions: TStringArray;
  out Ids: TStringArray);

implementation

uses
  SystemPanels.SchedulingText;

const
  ColumnName = 0;
  ColumnUsage = 1;
  ColumnWeight = 2;
  ColumnCap = 3;
  ColumnMembers = 4;
  ColumnThrottled = 5;

constructor TSchedulingGroupList.Create(AParent: TControl);
begin
  inherited Create(AParent);
  AddColumn('Group', 70);
  AddColumn('CPU', 40);
  AddColumn('Weight', 56);
  AddColumn('Cap', 126);
  AddColumn('Members', 64);
  AddColumn('Throttled', 66);
  { The group's name takes the width the list has over. }
  SpringColumn := 0;
end;

function ThrottledText(const Group: TAbiSchedulingGroup): string;
begin
  if Group.Throttled <> 0 then
    Result := 'now (' + IntToStr(Group.ThrottleCount) + ')'
  else if Group.ThrottleCount > 0 then
    Result := IntToStr(Group.ThrottleCount) + ' times'
  else
    Result := 'no';
end;

function CapCellText(const Group: TAbiSchedulingGroup): string;
begin
  if Group.QuotaNanoseconds = 0 then
    Result := 'none'
  else
    Result := IntToStr(CapPercent(Group.QuotaNanoseconds, Group.PeriodNanoseconds)) + '% (' +
      CapText(Group.QuotaNanoseconds, Group.PeriodNanoseconds) + ')';
end;

procedure TSchedulingGroupList.Refresh;
var
  Chosen: LongWord;
  Tree: TGroupTree;
  Index: Integer;
  Group: TAbiSchedulingGroup;
  Row: LongInt;
begin
  Chosen := 0;
  if (ItemIndex >= 0) and (ItemIndex <= High(FRowGroups)) and (FRowGroups[ItemIndex] <= High(FGroups)) then
    Chosen := FGroups[FRowGroups[ItemIndex]].Id;
  FGroups := ListSchedulingGroups;
  Tree := OrderGroupsAsTree(FGroups);
  { Rows are reused, so a refresh does not flicker or lose the scroll. }
  while RowCount > Length(Tree) do
    DeleteRow(RowCount - 1);
  while RowCount < Length(Tree) do
    AddRow(['']);
  SetLength(FRowGroups, Length(Tree));
  for Index := 0 to High(Tree) do
  begin
    Group := FGroups[Tree[Index].Index];
    FRowGroups[Index] := Tree[Index].Index;
    Cells[Index, ColumnName] := StringOfChar(' ', 4 * Tree[Index].Depth) + StrPas(@Group.Name[0]);
    Cells[Index, ColumnUsage] := GroupUsageText(Group.UsedThousandths);
    Cells[Index, ColumnWeight] := IntToStr(Group.Weight);
    Cells[Index, ColumnCap] := CapCellText(Group);
    Cells[Index, ColumnMembers] := IntToStr(Group.Members + Group.Children);
    Cells[Index, ColumnThrottled] := ThrottledText(Group);
  end;
  Row := -1;
  if Chosen <> 0 then
    Row := RowOfGroup(Chosen);
  if (Row < 0) and (ItemIndex >= RowCount) then
    ItemIndex := -1
  else if Row >= 0 then
    ItemIndex := Row;
end;

function TSchedulingGroupList.RowOfGroup(Id: LongWord): LongInt;
var
  Index: Integer;
begin
  for Index := 0 to High(FRowGroups) do
    if FGroups[FRowGroups[Index]].Id = Id then
      Exit(Index);
  Result := -1;
end;

function TSchedulingGroupList.ChosenGroup(out Group: TAbiSchedulingGroup): Boolean;
begin
  Result := (ItemIndex >= 0) and (ItemIndex <= High(FRowGroups));
  if Result then
    Group := FGroups[FRowGroups[ItemIndex]]
  else
    Group := Default(TAbiSchedulingGroup);
end;

procedure ListGroupChoices(const Groups: TSchedulingGroupArray; out Captions: TStringArray;
  out Ids: TStringArray);
var
  Tree: TGroupTree;
  Index: Integer;
  Group: TAbiSchedulingGroup;
begin
  Tree := OrderGroupsAsTree(Groups);
  SetLength(Captions, Length(Tree) + 1);
  SetLength(Ids, Length(Tree) + 1);
  Captions[0] := '(none)';
  Ids[0] := '0';
  for Index := 0 to High(Tree) do
  begin
    Group := Groups[Tree[Index].Index];
    Captions[Index + 1] := StringOfChar(' ', 3 * Tree[Index].Depth) + StrPas(@Group.Name[0]);
    Ids[Index + 1] := IntToStr(Group.Id);
  end;
end;

end.
