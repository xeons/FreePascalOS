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
  A filter image read where it lies (ContentBlocking.ImageFormat): in
  bytes it owns, or in memory someone else mapped (a shared read-only
  section). Opening it checks the header and that every section and
  table lies inside it; the records are trusted after that only as far
  as each access checks its offsets (a damaged image misses filters, it
  does not read outside itself).
}
unit ContentBlocking.Images;

{$mode objfpc}
{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  ContentBlocking.ImageFormat;

type
  TFilterImage = class
  private
    FOwned: TBytes;
    { FData is a mapping of a file (released with the image). }
    FMapped: Boolean;
    FData: PByte;
    FPresence: PByte;
    FSize: PtrUInt;
    FHeader: PImageHeader;
    FFilters: PImageFilter;
    FCosmetics: PImageCosmetic;
    FStrings: PByte;
    FStringsSize: LongWord;
    function CheckLayout: Boolean;
    function TablePointer(Section: TImageSection): PImageSlot; inline;
  public
    { nil when Bytes is no filter image. }
    class function FromBytes(const Bytes: TBytes): TFilterImage;
    { Memory that stays valid as long as the image (not owned). }
    class function FromMemory(Data: Pointer; Size: PtrUInt): TFilterImage;
    { Mapped on FreePascalOS, read on the host. nil when the file is no
      image (or another version's). }
    class function FromFile(const FileName: string): TFilterImage;
    { The file open as Handle, mapped (FreePascalOS: a content process
      is given the user's image this way); nil on the host. The handle
      stays the caller's. }
    class function FromHandle(Handle: Int64): TFilterImage;
    destructor Destroy; override;
    function Text(constref Ref: TImageString): string;
    function TextPointer(constref Ref: TImageString): PChar; inline;
    { False when no filter is filed under the token or site hash. }
    function MayHave(Hash: QWord): Boolean; inline;
    function Filter(Number: LongWord): PImageFilter; inline;
    function Cosmetic(Number: LongWord): PImageCosmetic; inline;
    { The slot of Key in a table section, nil when absent. }
    function FindSlot(Section: TImageSection; Key: QWord): PImageSlot;
    function ListItem(constref Slot: TImageSlot; Index: LongWord): LongWord; inline;
    function DomainListHead(Offset: LongWord): PImageDomainListHead;
    function DomainEntry(Offset: LongWord; Index: LongWord): PImageDomainEntry; inline;
    function GenericSelectorCount: LongWord;
    function GenericSelector(Index: LongWord): LongWord;
    function ListCount: LongWord;
    function ListName(Number: LongWord): string;
    function ResourceCount: LongWord;
    procedure GetResource(Index: LongWord; out Name, MimeType, Body: string);
    property Header: PImageHeader read FHeader;
    property Data: PByte read FData;
    property Size: PtrUInt read FSize;
  end;

implementation

uses
  {$ifdef FREEPASCALOS}
  Abi.SystemCalls,
  Sys.Files,
  Sys.Memory,
  {$endif}
  Classes;

class function TFilterImage.FromBytes(const Bytes: TBytes): TFilterImage;
begin
  Result := nil;
  if Length(Bytes) < SizeOf(TImageHeader) then
    Exit;
  Result := TFilterImage.Create;
  Result.FOwned := Bytes;
  Result.FData := @Result.FOwned[0];
  Result.FSize := Length(Bytes);
  if not Result.CheckLayout then
    FreeAndNil(Result);
end;

class function TFilterImage.FromMemory(Data: Pointer; Size: PtrUInt): TFilterImage;
begin
  Result := nil;
  if (Data = nil) or (Size < SizeOf(TImageHeader)) then
    Exit;
  Result := TFilterImage.Create;
  Result.FData := Data;
  Result.FSize := Size;
  if not Result.CheckLayout then
    FreeAndNil(Result);
end;

{$ifdef FREEPASCALOS}
{ The file mapped read-only and shared: every process using the same
  image shares its pages. }
class function TFilterImage.FromHandle(Handle: Int64): TFilterImage;
var
  Information: TFileInformation;
  Address: Pointer;
begin
  Result := nil;
  if (GetHandleInformation(Handle, Information) <> 0) or (Information.SizeInBytes < SizeOf(TImageHeader)) or
     (MapFile(Handle, 0, Information.SizeInBytes, 0, Address) <> 0) then
    Exit;
  Result := FromMemory(Address, Information.SizeInBytes);
  if Result = nil then
    ReleaseMemory(Address)
  else
    Result.FMapped := True;
end;

class function TFilterImage.FromFile(const FileName: string): TFilterImage;
var
  Handle: Int64;
begin
  Handle := OpenFile(PChar(FileName), OpenRead);
  if Handle < 0 then
    Exit(nil);
  try
    Result := FromHandle(Handle);
  finally
    CloseFile(Handle);
  end;
end;
{$else}
class function TFilterImage.FromHandle(Handle: Int64): TFilterImage;
begin
  Result := nil;
end;

class function TFilterImage.FromFile(const FileName: string): TFilterImage;
var
  Stream: TFileStream;
  Bytes: TBytes;
begin
  Result := nil;
  Bytes := nil;
  try
    Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Bytes, Stream.Size);
      if Length(Bytes) > 0 then
        Stream.ReadBuffer(Bytes[0], Length(Bytes));
    finally
      Stream.Free;
    end;
  except
    on Exception do
      Exit;
  end;
  Result := FromBytes(Bytes);
end;
{$endif}

destructor TFilterImage.Destroy;
begin
  {$ifdef FREEPASCALOS}
  if FMapped then
    ReleaseMemory(FData);
  {$endif}
  inherited Destroy;
end;

function TFilterImage.MayHave(Hash: QWord): Boolean;
var
  Bit: LongWord;
begin
  Bit := PresenceBit(Hash);
  Result := (FPresence[Bit shr 3] and (1 shl (Bit and 7))) <> 0;
end;

function TFilterImage.CheckLayout: Boolean;
var
  Section: TImageSection;
  Entry: TImageSectionEntry;

  function TableFits(Section: TImageSection; SlotCount: LongWord): Boolean;
  begin
    Result := (QWord(SlotCount) * SizeOf(TImageSlot) = FHeader^.Sections[Section].Size) and
      ((SlotCount = 0) or (SlotCount and (SlotCount - 1) = 0));
  end;

begin
  Result := False;
  FHeader := PImageHeader(FData);
  if (FHeader^.Magic <> ImageMagic) or (FHeader^.Version <> ImageVersion) or (FHeader^.ByteCount > FSize) then
    Exit;
  for Section := Low(TImageSection) to High(TImageSection) do
  begin
    Entry := FHeader^.Sections[Section];
    if (QWord(Entry.Offset) + Entry.Size > FHeader^.ByteCount) or (Entry.Offset and 7 <> 0) then
      Exit;
  end;
  if QWord(FHeader^.FilterCount) * SizeOf(TImageFilter) > FHeader^.Sections[SectionFilters].Size then
    Exit;
  if not TableFits(SectionTokenTable, FHeader^.TokenSlotCount) or
     not TableFits(SectionHostTable, FHeader^.HostSlotCount) or
     not TableFits(SectionOriginTable, FHeader^.OriginSlotCount) or
     not TableFits(SectionCosmeticTable, FHeader^.CosmeticSlotCount) or
    (FHeader^.Sections[SectionPresence].Size <> PresenceBitCount div 8) then
    Exit;
  FPresence := FData + FHeader^.Sections[SectionPresence].Offset;
  FFilters := PImageFilter(FData + FHeader^.Sections[SectionFilters].Offset);
  FCosmetics := PImageCosmetic(FData + FHeader^.Sections[SectionCosmeticRecords].Offset);
  FStrings := FData + FHeader^.Sections[SectionStrings].Offset;
  FStringsSize := FHeader^.Sections[SectionStrings].Size;
  Result := True;
end;

function TFilterImage.TextPointer(constref Ref: TImageString): PChar;
begin
  Result := PChar(FStrings + Ref.Offset);
end;

function TFilterImage.Text(constref Ref: TImageString): string;
begin
  if (Ref.Length = 0) or (QWord(Ref.Offset) + Ref.Length > FStringsSize) then
    Exit('');
  SetLength(Result, Ref.Length);
  Move((FStrings + Ref.Offset)^, Result[1], Ref.Length);
end;

function TFilterImage.Filter(Number: LongWord): PImageFilter;
begin
  Result := FFilters + Number;
end;

function TFilterImage.Cosmetic(Number: LongWord): PImageCosmetic;
begin
  Result := FCosmetics + Number;
end;

function TFilterImage.TablePointer(Section: TImageSection): PImageSlot;
begin
  Result := PImageSlot(FData + FHeader^.Sections[Section].Offset);
end;

function TFilterImage.FindSlot(Section: TImageSection; Key: QWord): PImageSlot;
var
  SlotCount: LongWord;
  Slots: PImageSlot;
  Mask, Place: PtrUInt;
begin
  case Section of
    SectionTokenTable: SlotCount := FHeader^.TokenSlotCount;
    SectionHostTable: SlotCount := FHeader^.HostSlotCount;
    SectionOriginTable: SlotCount := FHeader^.OriginSlotCount;
    SectionCosmeticTable: SlotCount := FHeader^.CosmeticSlotCount;
  else
    SlotCount := 0;
  end;
  if SlotCount = 0 then
    Exit(nil);
  Slots := TablePointer(Section);
  Mask := SlotCount - 1;
  Place := PtrUInt(Key) and Mask;
  while Slots[Place].Key <> 0 do
  begin
    if Slots[Place].Key = Key then
      Exit(@Slots[Place]);
    Place := (Place + 1) and Mask;
  end;
  Result := nil;
end;

function TFilterImage.ListItem(constref Slot: TImageSlot; Index: LongWord): LongWord;
begin
  Result := PLongWord(FData + FHeader^.Sections[SectionIndexLists].Offset + Slot.ListOffset)[Index];
end;

function TFilterImage.DomainListHead(Offset: LongWord): PImageDomainListHead;
begin
  if (Offset = 0) or (Offset + SizeOf(TImageDomainListHead) > FHeader^.Sections[SectionDomainLists].Size) then
    Exit(nil);
  Result := PImageDomainListHead(FData + FHeader^.Sections[SectionDomainLists].Offset + Offset);
end;

function TFilterImage.DomainEntry(Offset: LongWord; Index: LongWord): PImageDomainEntry;
begin
  Result := PImageDomainEntry(FData + FHeader^.Sections[SectionDomainLists].Offset + Offset +
    SizeOf(TImageDomainListHead)) + Index;
end;

function TFilterImage.GenericSelectorCount: LongWord;
begin
  Result := FHeader^.Sections[SectionGenericSelectors].Size div SizeOf(LongWord);
end;

function TFilterImage.GenericSelector(Index: LongWord): LongWord;
begin
  Result := PLongWord(FData + FHeader^.Sections[SectionGenericSelectors].Offset)[Index];
end;

function TFilterImage.ListCount: LongWord;
begin
  Result := FHeader^.Sections[SectionLists].Size div SizeOf(TImageString);
end;

function TFilterImage.ListName(Number: LongWord): string;
begin
  if Number >= ListCount then
    Exit('');
  Result := Text(PImageString(FData + FHeader^.Sections[SectionLists].Offset)[Number]);
end;

function TFilterImage.ResourceCount: LongWord;
begin
  Result := FHeader^.Sections[SectionResources].Size div (3 * SizeOf(TImageString));
end;

procedure TFilterImage.GetResource(Index: LongWord; out Name, MimeType, Body: string);
var
  Refs: PImageString;
begin
  Refs := PImageString(FData + FHeader^.Sections[SectionResources].Offset) + Index * 3;
  Name := Text(Refs[0]);
  MimeType := Text(Refs[1]);
  Body := Text(Refs[2]);
end;

end.
