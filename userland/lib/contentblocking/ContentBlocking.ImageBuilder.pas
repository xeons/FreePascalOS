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
  Writes the filter image (ContentBlocking.ImageFormat): the compiler
  hands it records and (key, record) pairs, Finish lays the sections
  out and fills the hash tables.
}
unit ContentBlocking.ImageBuilder;

{$mode objfpc}
{$H+}
{$modeswitch advancedrecords}

interface

uses
  SysUtils,
  ContentBlocking.ImageFormat,
  ContentBlocking.ByteBuffers;

type
  TImageAtom = record
    Key: QWord;
    Item: LongWord;
  end;

  TImageAtomList = record
    Items: array of TImageAtom;
    Count: Integer;
    procedure Add(Key: QWord; Item: LongWord);
  end;

  TImageBuilder = class
  private
    FStrings: TStringPool;
    FFilters: TByteBuffer;
    FFilterCount: LongWord;
    FExtras: TByteBuffer;
    FHostRecords: TByteBuffer;
    FHostRecordCount: LongWord;
    FDomainLists: TByteBuffer;
    FCosmetics: TByteBuffer;
    FCosmeticCount: LongWord;
    FGeneric: TByteBuffer;
    FLists: TByteBuffer;
    FResources: TByteBuffer;
    FTokenAtoms, FHostAtoms, FOriginAtoms, FCosmeticAtoms: TImageAtomList;
    FIndexLists: TByteBuffer;
    FPresence: TByteBuffer;
    procedure WriteTable(var Atoms: TImageAtomList; var Output: TByteBuffer; out SlotCount: LongWord);
  public
    constructor Create;
    destructor Destroy; override;
    { Equal strings are stored once. }
    function AddString(const Text: string): TImageString;
    function AddLongString(const Text: string): TImageString;
    { Text, inside Within (whose text is WithinText) when it is there. }
    function AddStringWithin(const Text: string; constref Within: TImageString; const WithinText: string): TImageString;
    function AddFilter(constref Filter: TImageFilter): LongWord;
    function AddHostRecord(Flags, ListNumber: Word): LongWord;
    { An extra record (0 when Extra is all zeros). }
    function AddFilterExtra(constref Extra: TImageFilterExtra): LongWord;
    { Entries as the options give them ("~x", "x.*", "/re/"); 0 for none. }
    function AddDomainList(const Entries: array of string): LongWord;
    { A token or site hash that lookups may find. }
    procedure MarkPresent(Hash: QWord);
    procedure AddTokenAtom(Key: QWord; Filter: LongWord);
    procedure AddHostAtom(Key: QWord; Filter: LongWord);
    procedure AddOriginAtom(Key: QWord; Filter: LongWord);
    function AddCosmetic(constref Cosmetic: TImageCosmetic): LongWord;
    procedure AddCosmeticAtom(Key: QWord; Cosmetic: LongWord);
    procedure AddGenericSelector(Cosmetic: LongWord);
    procedure AddListName(const Name: string);
    { A redirect or scriptlet resource (ContentBlocking.ImageFormat's
      TImageResource; Aliases and Dependencies comma-separated). }
    procedure AddResource(const Name, Aliases, MimeType, Body, Dependencies, FunctionName: string; Flags: LongWord);
    function Finish: TBytes;
    property FilterCount: LongWord read FFilterCount;
    property CosmeticCount: LongWord read FCosmeticCount;
  end;

implementation

uses
  ContentBlocking.Hashing;

procedure TImageAtomList.Add(Key: QWord; Item: LongWord);
begin
  if Count = Length(Items) then
    if Count < 1024 then
      SetLength(Items, 1024)
    else
      SetLength(Items, Count * 2);
  Items[Count].Key := Key;
  Items[Count].Item := Item;
  Inc(Count);
end;

procedure SortAtoms(var Items: array of TImageAtom; Low, High: Integer);
var
  Left, Right: Integer;
  Pivot, Swap: TImageAtom;
begin
  while Low < High do
  begin
    Left := Low;
    Right := High;
    Pivot := Items[(Low + High) shr 1];
    repeat
      while (Items[Left].Key < Pivot.Key) or (Items[Left].Key = Pivot.Key) and (Items[Left].Item < Pivot.Item) do
        Inc(Left);
      while (Items[Right].Key > Pivot.Key) or (Items[Right].Key = Pivot.Key) and (Items[Right].Item > Pivot.Item) do
        Dec(Right);
      if Left <= Right then
      begin
        Swap := Items[Left];
        Items[Left] := Items[Right];
        Items[Right] := Swap;
        Inc(Left);
        Dec(Right);
      end;
    until Left > Right;
    if Right - Low < High - Left then
    begin
      SortAtoms(Items, Low, Right);
      Low := Left;
    end
    else
    begin
      SortAtoms(Items, Left, High);
      High := Right;
    end;
  end;
end;

constructor TImageBuilder.Create;
begin
  inherited Create;
  FStrings := TStringPool.Create;
  { Offset 0 of the domain lists means "none". }
  FDomainLists.AppendZeros(8);
  FIndexLists.AppendZeros(8);
  FExtras.AppendZeros(SizeOf(TImageFilterExtra));
  FPresence.AppendZeros(PresenceBitCount div 8);
end;

destructor TImageBuilder.Destroy;
begin
  FStrings.Free;
  inherited Destroy;
end;

function TImageBuilder.AddString(const Text: string): TImageString;
begin
  Result := FStrings.Add(Text);
end;

function TImageBuilder.AddLongString(const Text: string): TImageString;
begin
  Result := FStrings.Add(Text);
end;

function TImageBuilder.AddStringWithin(const Text: string; constref Within: TImageString;
  const WithinText: string): TImageString;
var
  Place: Integer;
begin
  Place := Pos(Text, WithinText);
  if (Text = '') or (Place = 0) then
    Exit(FStrings.Add(Text));
  Result.Offset := Within.Offset + LongWord(Place - 1);
  Result.Length := Length(Text);
end;

function TImageBuilder.AddHostRecord(Flags, ListNumber: Word): LongWord;
var
  Rec: TImageHostRecord;
begin
  Rec.Flags := Flags;
  Rec.ListNumber := ListNumber;
  FHostRecords.Append(Rec, SizeOf(Rec));
  Result := FHostRecordCount;
  Inc(FHostRecordCount);
end;

function TImageBuilder.AddFilterExtra(constref Extra: TImageFilterExtra): LongWord;
var
  Empty: TImageFilterExtra;
begin
  Empty := Default(TImageFilterExtra);
  if CompareByte(Extra, Empty, SizeOf(Extra)) = 0 then
    Exit(0);
  Result := FExtras.Append(Extra, SizeOf(Extra));
end;

function TImageBuilder.AddFilter(constref Filter: TImageFilter): LongWord;
begin
  FFilters.Append(Filter, SizeOf(Filter));
  Result := FFilterCount;
  Inc(FFilterCount);
end;

function TImageBuilder.AddDomainList(const Entries: array of string): LongWord;
var
  Head: TImageDomainListHead;
  Entry: TImageDomainEntry;
  Index: Integer;
  Text: string;
begin
  if Length(Entries) = 0 then
    Exit(0);
  Head.Count := Length(Entries);
  Head.Reserved := 0;
  Result := FDomainLists.Append(Head, SizeOf(Head));
  for Index := 0 to High(Entries) do
  begin
    Entry := Default(TImageDomainEntry);
    Text := Entries[Index];
    if (Text <> '') and (Text[1] = '~') then
    begin
      Entry.Negated := 1;
      Delete(Text, 1, 1);
    end;
    if (Length(Text) > 2) and (Text[1] = '/') and (Text[Length(Text)] = '/') then
    begin
      Entry.Kind := DomainKindRegex;
      Text := Copy(Text, 2, Length(Text) - 2);
    end
    else if (Length(Text) > 2) and (Text[Length(Text)] = '*') and (Text[Length(Text) - 1] = '.') then
      Entry.Kind := DomainKindEntity
    else
      Entry.Kind := DomainKindHostname;
    if Entry.Kind <> DomainKindRegex then
      Entry.Hash := HashString64(Text);
    Entry.Text := FStrings.Add(Text);
    FDomainLists.Append(Entry, SizeOf(Entry));
  end;
end;

procedure TImageBuilder.MarkPresent(Hash: QWord);
var
  Bit: LongWord;
begin
  Bit := PresenceBit(Hash);
  FPresence.Bytes[Bit shr 3] := FPresence.Bytes[Bit shr 3] or (1 shl (Bit and 7));
end;

procedure TImageBuilder.AddTokenAtom(Key: QWord; Filter: LongWord);
begin
  FTokenAtoms.Add(Key, Filter);
end;

procedure TImageBuilder.AddHostAtom(Key: QWord; Filter: LongWord);
begin
  FHostAtoms.Add(Key, Filter);
end;

procedure TImageBuilder.AddOriginAtom(Key: QWord; Filter: LongWord);
begin
  FOriginAtoms.Add(Key, Filter);
end;

function TImageBuilder.AddCosmetic(constref Cosmetic: TImageCosmetic): LongWord;
begin
  FCosmetics.Append(Cosmetic, SizeOf(Cosmetic));
  Result := FCosmeticCount;
  Inc(FCosmeticCount);
end;

procedure TImageBuilder.AddCosmeticAtom(Key: QWord; Cosmetic: LongWord);
begin
  FCosmeticAtoms.Add(Key, Cosmetic);
end;

procedure TImageBuilder.AddGenericSelector(Cosmetic: LongWord);
begin
  FGeneric.Append(Cosmetic, SizeOf(Cosmetic));
end;

procedure TImageBuilder.AddListName(const Name: string);
var
  Ref: TImageString;
begin
  Ref := FStrings.Add(Name);
  FLists.Append(Ref, SizeOf(Ref));
end;

procedure TImageBuilder.AddResource(const Name, Aliases, MimeType, Body, Dependencies, FunctionName: string;
  Flags: LongWord);
var
  Resource: TImageResource;
begin
  Resource := Default(TImageResource);
  Resource.Name := FStrings.Add(Name);
  Resource.Aliases := FStrings.Add(Aliases);
  Resource.MimeType := FStrings.Add(MimeType);
  Resource.Body := FStrings.Add(Body);
  Resource.Dependencies := FStrings.Add(Dependencies);
  Resource.FunctionName := FStrings.Add(FunctionName);
  Resource.Flags := Flags;
  FResources.Append(Resource, SizeOf(Resource));
end;

procedure TImageBuilder.WriteTable(var Atoms: TImageAtomList; var Output: TByteBuffer; out SlotCount: LongWord);
var
  Index, First, GroupCount, ItemCount: Integer;
  Slots: array of TImageSlot;
  Place: LongWord;
  CountOffset, Item: LongWord;
begin
  if Atoms.Count > 1 then
    SortAtoms(Atoms.Items, 0, Atoms.Count - 1);
  GroupCount := 0;
  for Index := 0 to Atoms.Count - 1 do
    if (Index = 0) or (Atoms.Items[Index].Key <> Atoms.Items[Index - 1].Key) then
      Inc(GroupCount);
  SlotCount := TableSlotCount(GroupCount);
  Slots := nil;
  SetLength(Slots, SlotCount);
  if SlotCount > 0 then
    FillChar(Slots[0], SlotCount * SizeOf(TImageSlot), 0);
  Index := 0;
  while Index < Atoms.Count do
  begin
    First := Index;
    ItemCount := 0;
    while (Index < Atoms.Count) and (Atoms.Items[Index].Key = Atoms.Items[First].Key) do
    begin
      if (Index = First) or (Atoms.Items[Index].Item <> Atoms.Items[Index - 1].Item) then
        Inc(ItemCount);
      Inc(Index);
    end;
    Place := SlotPlace(Atoms.Items[First].Key, SlotCount);
    while Slots[Place].Key <> 0 do
    begin
      Inc(Place);
      if Place = SlotCount then
        Place := 0;
    end;
    Slots[Place].Key := Atoms.Items[First].Key;
    if ItemCount = 1 then
      Slots[Place].Ref := SlotSingleItem or Atoms.Items[First].Item
    else
    begin
      Item := ItemCount;
      CountOffset := FIndexLists.Append(Item, SizeOf(Item));
      Slots[Place].Ref := CountOffset;
      for ItemCount := First to Index - 1 do
        if (ItemCount = First) or (Atoms.Items[ItemCount].Item <> Atoms.Items[ItemCount - 1].Item) then
        begin
          Item := Atoms.Items[ItemCount].Item;
          FIndexLists.Append(Item, SizeOf(Item));
        end;
    end;
  end;
  if SlotCount > 0 then
    Output.Append(Slots[0], SlotCount * SizeOf(TImageSlot));
  Atoms.Items := nil;
  Atoms.Count := 0;
end;

function TImageBuilder.Finish: TBytes;
var
  Header: TImageHeader;
  Output: TByteBuffer;
  TokenTable, HostTable, OriginTable, CosmeticTable: TByteBuffer;

  procedure PutSection(Section: TImageSection; const Buffer: TByteBuffer);
  begin
    Output.Align;
    Header.Sections[Section].Offset := Output.Count;
    Header.Sections[Section].Size := Buffer.Count;
    if Buffer.Count > 0 then
      Output.Append(Buffer.Bytes[0], Buffer.Count);
  end;

begin
  Header := Default(TImageHeader);
  TokenTable.Clear;
  HostTable.Clear;
  OriginTable.Clear;
  CosmeticTable.Clear;
  Header.Magic := ImageMagic;
  Header.Version := ImageVersion;
  Header.FilterCount := FFilterCount;
  WriteTable(FTokenAtoms, TokenTable, Header.TokenSlotCount);
  WriteTable(FHostAtoms, HostTable, Header.HostSlotCount);
  WriteTable(FOriginAtoms, OriginTable, Header.OriginSlotCount);
  WriteTable(FCosmeticAtoms, CosmeticTable, Header.CosmeticSlotCount);
  Output.Clear;
  Output.AppendZeros(SizeOf(Header));
  PutSection(SectionStrings, FStrings.Buffer);
  PutSection(SectionFilters, FFilters);
  PutSection(SectionDomainLists, FDomainLists);
  PutSection(SectionIndexLists, FIndexLists);
  PutSection(SectionTokenTable, TokenTable);
  PutSection(SectionHostTable, HostTable);
  PutSection(SectionOriginTable, OriginTable);
  PutSection(SectionCosmeticRecords, FCosmetics);
  PutSection(SectionCosmeticTable, CosmeticTable);
  PutSection(SectionGenericSelectors, FGeneric);
  PutSection(SectionLists, FLists);
  PutSection(SectionResources, FResources);
  PutSection(SectionPresence, FPresence);
  PutSection(SectionFilterExtras, FExtras);
  PutSection(SectionHostRecords, FHostRecords);
  Output.Align;
  Header.ByteCount := Output.Count;
  Move(Header, Output.Bytes[0], SizeOf(Header));
  Result := nil;
  SetLength(Result, Output.Count);
  if Output.Count > 0 then
    Move(Output.Bytes[0], Result[0], Output.Count);
end;

end.
