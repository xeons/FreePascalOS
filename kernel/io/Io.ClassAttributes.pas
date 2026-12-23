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
  A class device's attributes as its class writes them out
  (TAbiClassAttribute, ControlDevicesDescribeClassDevice): the class's
  describe routine adds every attribute in a fixed order; the list keeps
  the page asked for (Skip, then up to Capacity) and counts the rest,
  so a client pages through them as through the node lists.

  Plain Pascal; the host test (make device-classes-test) builds it.
}
unit Io.ClassAttributes;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

type
  TClassAttributeList = record
    Items: PAbiClassAttribute;
    Capacity: LongInt;
    Skip: LongInt;
    { How many were added (all, the skipped ones too) and kept. }
    Total: LongInt;
    Count: LongInt;
  end;

procedure StartAttributeList(out List: TClassAttributeList; Items: PAbiClassAttribute; Capacity, Skip: LongInt);
procedure AddIntegerAttribute(var List: TClassAttributeList; Name: PChar; Value: Int64; Flags: LongWord = 0);
procedure AddTextAttribute(var List: TClassAttributeList; Name, Text: PChar; Flags: LongWord = 0);
{ Both: an enumerated value with its number (a status, a type). }
procedure AddNamedAttribute(var List: TClassAttributeList; Name: PChar; Value: Int64; Text: PChar;
  Flags: LongWord = 0);
function AttributeListHasMore(constref List: TClassAttributeList): Boolean;
{ Name is Attribute's (for a class's store routine). }
function AttributeIs(constref Attribute: TAbiClassAttribute; Name: PChar): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text;

procedure StartAttributeList(out List: TClassAttributeList; Items: PAbiClassAttribute; Capacity, Skip: LongInt);
begin
  List.Items := Items;
  List.Capacity := Capacity;
  List.Skip := Skip;
  List.Total := 0;
  List.Count := 0;
end;

function NextSlot(var List: TClassAttributeList): PAbiClassAttribute;
begin
  Result := nil;
  Inc(List.Total);
  if (List.Total <= List.Skip) or (List.Count >= List.Capacity) or (List.Items = nil) then
    Exit;
  Result := @List.Items[List.Count];
  Inc(List.Count);
  ZeroMemory(Result, SizeOf(TAbiClassAttribute));
end;

procedure AddIntegerAttribute(var List: TClassAttributeList; Name: PChar; Value: Int64; Flags: LongWord);
var
  Slot: PAbiClassAttribute;
begin
  Slot := NextSlot(List);
  if Slot = nil then
    Exit;
  CopyText(@Slot^.Name[0], Name, ClassAttributeNameLength);
  Slot^.Kind := ClassAttributeKindInteger;
  Slot^.Flags := Flags;
  Slot^.Value := Value;
end;

procedure AddTextAttribute(var List: TClassAttributeList; Name, Text: PChar; Flags: LongWord);
var
  Slot: PAbiClassAttribute;
begin
  Slot := NextSlot(List);
  if Slot = nil then
    Exit;
  CopyText(@Slot^.Name[0], Name, ClassAttributeNameLength);
  Slot^.Kind := ClassAttributeKindText;
  Slot^.Flags := Flags;
  if Text <> nil then
    CopyText(@Slot^.Text[0], Text, ClassAttributeTextLength);
end;

procedure AddNamedAttribute(var List: TClassAttributeList; Name: PChar; Value: Int64; Text: PChar; Flags: LongWord);
var
  Slot: PAbiClassAttribute;
begin
  Slot := NextSlot(List);
  if Slot = nil then
    Exit;
  CopyText(@Slot^.Name[0], Name, ClassAttributeNameLength);
  Slot^.Kind := ClassAttributeKindText;
  Slot^.Flags := Flags;
  Slot^.Value := Value;
  if Text <> nil then
    CopyText(@Slot^.Text[0], Text, ClassAttributeTextLength);
end;

function AttributeListHasMore(constref List: TClassAttributeList): Boolean;
begin
  Result := List.Total > List.Skip + List.Count;
end;

function AttributeIs(constref Attribute: TAbiClassAttribute; Name: PChar): Boolean;
var
  Copy: array[0..ClassAttributeNameLength] of Char;
begin
  CopyMemory(@Copy[0], @Attribute.Name[0], ClassAttributeNameLength);
  Copy[ClassAttributeNameLength] := #0;
  Result := TextIsEqual(@Copy[0], Name);
end;

end.
