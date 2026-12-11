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
  Members an object makes the first time they are looked up.

  An embedder's interfaces have thousands of members, of which a page
  uses a few: making each as a function or accessor pair in every realm
  was most of a new window's script heap. A TJsMemberTable lists members
  by name and makes one on request; an object made by
  NewLazyMembersObject carries tables (AddMemberTable) and makes a
  member when a lookup first asks for its key (TJsObject.PrepareKey, from
  the internal methods and the interpreter's property and global paths),
  and every member left when its keys are listed or it stops being
  extensible (MaterializeLazy). A member is made once: deleted or
  redefined afterwards, it stays so.

  Property caches: a lookup prepares its key on every object of the chain
  before it fills a cache, so a member made later never hides a cached
  lookup, and making members does not bump the prototype epochs.

  Property order: the members made on demand come in the order they were
  first asked for, the rest in table order after them.
}
unit Js.LazyMembers;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Values,
  Js.Heap,
  Js.Strings,
  Js.Shapes,
  Js.Runtime,
  Js.Objects;

type
  TJsLazyMemberSet = record
    { The TJsMemberTable. }
    Table: TObject;
    { A bit per member: made (or given up by MarkMemberMade). }
    Made: array of Byte;
    Remaining: Integer;
    { What the table's members are made from in this object (a class's
      environment and its member list), kept alive by the object. }
    Cells: array[0..1] of TJsCell;
    { Members are made enumerable (platform interfaces' members). }
    Enumerable: Boolean;
  end;

  { The members of one kind of object by name (ASCII, unique). One table
    serves every realm and runtime: it is filled before first use and
    only read afterwards. }
  TJsMemberTable = class
  private
    FNames: array of AnsiString;
    FHashes: array of LongWord;
    { Open addressing: a member's index plus one, 0 for empty. }
    FBuckets: array of Integer;
    FCount: Integer;
    procedure InsertBucket(Index: Integer);
  public
    { Adds a member; returns its index. }
    function AddName(const Name: AnsiString): Integer;
    { The index of Key's member, -1 when it has none. }
    function Find(Key: TJsValue): Integer;
    { The index of the member called Name, -1 when there is none. }
    function IndexOfName(const Name: AnsiString): Integer;
    function NameOf(Index: Integer): AnsiString;
    { Defines member Index on Target, in Target's realm R, from what
      Target keeps for the table (Members). }
    procedure Make(R: TJsRealm; Target: TJsObject; Index: Integer; const Members: TJsLazyMemberSet); virtual;
      abstract;
    property Count: Integer read FCount;
  end;

  TJsLazyMembersObject = class(TJsObject)
  private
    FSets: array of TJsLazyMemberSet;
    function IsMade(SetIndex, MemberIndex: Integer): Boolean; inline;
    procedure NoteMade(SetIndex, MemberIndex: Integer);
    procedure MakeMember(SetIndex, MemberIndex: Integer);
    procedure UpdateFlag;
  public
    { The realm the members are made in (not necessarily the one looking
      them up: another frame's script may). }
    Realm: TJsRealm;
    function MemorySize: SizeInt; override;
    procedure Trace(Tracer: TJsTracer); override;
    procedure AddMemberTable(Table: TJsMemberTable; First: TJsCell = nil; Second: TJsCell = nil);
    { The members made from now on are enumerable, and so are the
      properties made so far but "constructor" (WebIDL's operations and
      attributes, for interfaces written as classes). }
    procedure MakeMembersEnumerable(R: TJsRealm);
    { Key's member will not be made: the caller defines the property. }
    procedure MarkMemberMade(Key: TJsValue);
    procedure MakeLazyMember(R: TJsRealm; Key: TJsValue); override;
    procedure MaterializeLazy(R: TJsRealm); override;
  end;

{ An ordinary object that can carry member tables. }
function NewLazyMembersObject(R: TJsRealm; Prototype: TJsObject): TJsLazyMembersObject;

implementation

function NewLazyMembersObject(R: TJsRealm; Prototype: TJsObject): TJsLazyMembersObject;
begin
  Result := TJsLazyMembersObject(R.NewObjectOfClass(TJsLazyMembersObject, Prototype, ocObject));
  Result.Realm := R;
end;

{ TJsMemberTable }

procedure TJsMemberTable.InsertBucket(Index: Integer);
var
  Bucket, Mask: Integer;
begin
  Mask := System.Length(FBuckets) - 1;
  Bucket := FHashes[Index] and Mask;
  while FBuckets[Bucket] <> 0 do
    Bucket := (Bucket + 1) and Mask;
  FBuckets[Bucket] := Index + 1;
end;

function TJsMemberTable.AddName(const Name: AnsiString): Integer;
var
  Capacity, Index: Integer;
begin
  Result := FCount;
  if FCount = System.Length(FNames) then
  begin
    SetLength(FNames, FCount * 2 + 16);
    SetLength(FHashes, FCount * 2 + 16);
  end;
  FNames[FCount] := Name;
  FHashes[FCount] := HashUnits8(PByte(PAnsiChar(Name)), System.Length(Name));
  Inc(FCount);
  if FCount * 2 <= System.Length(FBuckets) then
  begin
    InsertBucket(Result);
    Exit;
  end;
  Capacity := 16;
  while Capacity < FCount * 2 do
    Capacity := Capacity * 2;
  FBuckets := nil;
  SetLength(FBuckets, Capacity);
  for Index := 0 to FCount - 1 do
    InsertBucket(Index);
end;

function TJsMemberTable.Find(Key: TJsValue): Integer;
var
  Text: TJsString;
  Hash: LongWord;
  Bucket, Entry, Position: Integer;
  Name: PAnsiChar;
  Matches: Boolean;
begin
  if (FCount = 0) or not JsIsString(Key) then
    Exit(-1);
  Text := TJsString(JsAsCell(Key));
  if Text.IsRope then
    Exit(-1);
  Hash := Text.Hash;
  Bucket := Hash and (System.Length(FBuckets) - 1);
  repeat
    Entry := FBuckets[Bucket];
    if Entry = 0 then
      Exit(-1);
    Dec(Entry);
    if (FHashes[Entry] = Hash) and (System.Length(FNames[Entry]) = Text.Length) then
    begin
      Name := PAnsiChar(FNames[Entry]);
      Matches := True;
      if Text.IsWide then
      begin
        for Position := 0 to Text.Length - 1 do
          if Text.Chars16[Position] <> Ord(Name[Position]) then
          begin
            Matches := False;
            Break;
          end;
      end
      else if Text.Length > 0 then
        Matches := CompareByte(Text.Chars8^, Name^, Text.Length) = 0;
      if Matches then
        Exit(Entry);
    end;
    Bucket := (Bucket + 1) and (System.Length(FBuckets) - 1);
  until False;
end;

function TJsMemberTable.IndexOfName(const Name: AnsiString): Integer;
var
  Hash: LongWord;
  Bucket, Entry: Integer;
begin
  if FCount = 0 then
    Exit(-1);
  Hash := HashUnits8(PByte(PAnsiChar(Name)), System.Length(Name));
  Bucket := Hash and (System.Length(FBuckets) - 1);
  repeat
    Entry := FBuckets[Bucket];
    if Entry = 0 then
      Exit(-1);
    if FNames[Entry - 1] = Name then
      Exit(Entry - 1);
    Bucket := (Bucket + 1) and (System.Length(FBuckets) - 1);
  until False;
end;

function TJsMemberTable.NameOf(Index: Integer): AnsiString;
begin
  Result := FNames[Index];
end;

{ TJsLazyMembersObject }

function TJsLazyMembersObject.MemorySize: SizeInt;
var
  Index: Integer;
begin
  Result := inherited MemorySize + System.Length(FSets) * SizeOf(TJsLazyMemberSet);
  for Index := 0 to High(FSets) do
    Inc(Result, System.Length(FSets[Index].Made));
end;

function TJsLazyMembersObject.IsMade(SetIndex, MemberIndex: Integer): Boolean;
begin
  Result := (FSets[SetIndex].Made[MemberIndex shr 3] and (1 shl (MemberIndex and 7))) <> 0;
end;

procedure TJsLazyMembersObject.NoteMade(SetIndex, MemberIndex: Integer);
begin
  FSets[SetIndex].Made[MemberIndex shr 3] := FSets[SetIndex].Made[MemberIndex shr 3] or
    (1 shl (MemberIndex and 7));
  Dec(FSets[SetIndex].Remaining);
end;

procedure TJsLazyMembersObject.Trace(Tracer: TJsTracer);
var
  Index: Integer;
begin
  inherited Trace(Tracer);
  for Index := 0 to High(FSets) do
  begin
    if FSets[Index].Cells[0] <> nil then
      Tracer.MarkCell(FSets[Index].Cells[0]);
    if FSets[Index].Cells[1] <> nil then
      Tracer.MarkCell(FSets[Index].Cells[1]);
  end;
end;

procedure TJsLazyMembersObject.AddMemberTable(Table: TJsMemberTable; First: TJsCell; Second: TJsCell);
var
  Index: Integer;
begin
  if Table.Count = 0 then
    Exit;
  Index := System.Length(FSets);
  SetLength(FSets, Index + 1);
  FSets[Index].Table := Table;
  FSets[Index].Cells[0] := First;
  FSets[Index].Cells[1] := Second;
  FSets[Index].Enumerable := False;
  SetLength(FSets[Index].Made, (Table.Count + 7) div 8);
  FillChar(FSets[Index].Made[0], System.Length(FSets[Index].Made), 0);
  FSets[Index].Remaining := Table.Count;
  UpdateFlag;
end;

{ The flag while members are left. The sets stay (a Make may be running
  over them). }
procedure TJsLazyMembersObject.UpdateFlag;
var
  Index: Integer;
begin
  for Index := 0 to High(FSets) do
    if FSets[Index].Remaining > 0 then
    begin
      ObjectFlags := ObjectFlags or ObjectLazyMembers;
      Exit;
    end;
  ObjectFlags := ObjectFlags and not ObjectLazyMembers;
end;

procedure TJsLazyMembersObject.MakeMembersEnumerable(R: TJsRealm);
var
  Index: Integer;
  Entries: TJsShapeEntryList;
  Desc: TJsPropertyDescriptor;
begin
  for Index := 0 to High(FSets) do
    FSets[Index].Enumerable := True;
  Entries := Shape.Entries;
  FillChar(Desc, SizeOf(Desc), 0);
  Desc.Flags := PropertyEnumerable;
  Desc.Present := HasEnumerable;
  for Index := 0 to High(Entries) do
    if JsIsString(Entries[Index].Key) and (Entries[Index].Key <> R.ConstructorKey) then
      DefineOwnProperty(R, Entries[Index].Key, Desc, False);
end;

procedure TJsLazyMembersObject.MarkMemberMade(Key: TJsValue);
var
  SetIndex, MemberIndex: Integer;
begin
  for SetIndex := 0 to High(FSets) do
  begin
    MemberIndex := TJsMemberTable(FSets[SetIndex].Table).Find(Key);
    if (MemberIndex >= 0) and not IsMade(SetIndex, MemberIndex) then
      NoteMade(SetIndex, MemberIndex);
  end;
  UpdateFlag;
end;

{ Notes the member made first, so that what Make itself looks up or
  defines on the object does not make it again. }
procedure TJsLazyMembersObject.MakeMember(SetIndex, MemberIndex: Integer);
var
  Runtime: TJsRuntime;
begin
  NoteMade(SetIndex, MemberIndex);
  Runtime := Realm.Runtime;
  Inc(Runtime.MakingLazyMembers);
  try
    TJsMemberTable(FSets[SetIndex].Table).Make(Realm, Self, MemberIndex, FSets[SetIndex]);
  finally
    Dec(Runtime.MakingLazyMembers);
  end;
end;

procedure TJsLazyMembersObject.MakeLazyMember(R: TJsRealm; Key: TJsValue);
var
  SetIndex, MemberIndex: Integer;
  Made: Boolean;
begin
  Made := False;
  SetIndex := 0;
  while SetIndex < System.Length(FSets) do
  begin
    if FSets[SetIndex].Remaining > 0 then
    begin
      MemberIndex := TJsMemberTable(FSets[SetIndex].Table).Find(Key);
      if (MemberIndex >= 0) and not IsMade(SetIndex, MemberIndex) then
      begin
        MakeMember(SetIndex, MemberIndex);
        Made := True;
      end;
    end;
    Inc(SetIndex);
  end;
  if Made then
    UpdateFlag;
end;

procedure TJsLazyMembersObject.MaterializeLazy(R: TJsRealm);
var
  SetIndex, MemberIndex: Integer;
begin
  inherited MaterializeLazy(R);
  SetIndex := 0;
  while SetIndex < System.Length(FSets) do
  begin
    MemberIndex := 0;
    while MemberIndex < TJsMemberTable(FSets[SetIndex].Table).Count do
    begin
      if not IsMade(SetIndex, MemberIndex) then
        MakeMember(SetIndex, MemberIndex);
      Inc(MemberIndex);
    end;
    Inc(SetIndex);
  end;
  UpdateFlag;
end;

end.
