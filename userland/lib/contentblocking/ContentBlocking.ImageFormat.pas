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
  The filter image: every enabled list compiled into one block of bytes
  that is matched where it lies - read from a file, mapped shared and
  read-only into every content process - without being taken apart
  first. Everything in it is an offset from its start, little-endian,
  aligned to 8 bytes per section:

    header         magic, version, size, a section table
    strings        UTF-8 bytes; a string is (offset, length); equal
                   strings are stored once, and a filter's pattern
                   lies inside its raw text when it can
    filters        TImageFilter records, one per network filter (32
                   bytes: what few filters have is in an extra record)
    extras         TImageFilterExtra records (method, excluded types,
                   "$to=", "$denyallow=", a modifier's value, "$header=")
    domain lists   per list: a count, then TImageDomainEntry records
    index lists    per bucket of more than one item: the count, then
                   the item numbers (32 bits each)
    token table    open-addressed slots (key, reference): key =
                   category bits and a URL token's hash; the reference
                   is the one item itself (top bit set) or the offset
                   of its bucket in the index lists
    host table     the same for pure hostname filters, keyed by the
                   category and a hostname's 64-bit hash (the hash is
                   their whole test: the hostname is not stored); its
                   items are host records
    host records   TImageHostRecord: a pure hostname filter's flags and
                   list
    origin table   the same for "*$domain=..." filters, keyed by the
                   category and the document's hostname
    cosmetic       hiding, scriptlet and HTML filters (records, keyed by
                   hostname and entity, and the generic selectors)
    lists          the names of the compiled lists, by number

  A key is never 0 (an empty slot). Hash tables have a power of two
  slots, at most half full, probed linearly.
}
unit ContentBlocking.ImageFormat;

{$mode objfpc}
{$H+}
{$packrecords c}
{$R-}{$Q-}

interface

const
  ImageMagic = $31424354; { 'TCB1' }
  ImageVersion = 5;
  { The presence bitmap: a bit per hash of a token or a site that some
    filter is filed under, so most lookups of the tables (whose slots
    rarely sit in the processor's cache) are not made. 64 KB. }
  PresenceBitCount = 1 shl 19;
  PresenceShift = 64 - 19;

type
  TImageSection = (SectionStrings, SectionFilters, SectionDomainLists, SectionIndexLists, SectionTokenTable,
    SectionHostTable, SectionOriginTable, SectionCosmeticRecords, SectionCosmeticTable,
    SectionGenericSelectors, SectionLists, SectionResources, SectionPresence, SectionFilterExtras,
    SectionHostRecords);

  TImageSectionEntry = record
    Offset: LongWord;
    Size: LongWord;
  end;

  TImageHeader = record
    Magic: LongWord;
    Version: LongWord;
    ByteCount: LongWord;
    FilterCount: LongWord;
    TokenSlotCount: LongWord;
    HostSlotCount: LongWord;
    OriginSlotCount: LongWord;
    CosmeticSlotCount: LongWord;
    Sections: array[TImageSection] of TImageSectionEntry;
  end;
  PImageHeader = ^TImageHeader;

  TImageString = record
    Offset: LongWord;
    Length: LongWord;
  end;
  PImageString = ^TImageString;

  { A table slot: Key 0 is empty. Ref: SlotSingleItem or'd with the one
    item, else the offset of the bucket (count, items) in the index
    lists. }
  TImageSlot = packed record
    Key: QWord;
    Ref: LongWord;
  end;
  PImageSlot = ^TImageSlot;

const
  SlotSingleItem = LongWord($80000000);

  { TImageFilter.Flags. }
  FilterAllow = 1;
  FilterImportant = 2;
  FilterAnchorHostname = 4;
  FilterAnchorLeft = 8;
  FilterAnchorRight = 16;
  FilterTrailingSeparator = 32;
  FilterHostnameExact = 64;     { the pattern ends where the hostname does }
  FilterMatchCase = 128;
  FilterKindShift = 8;          { bits 8-10: the pattern kind }
  FilterKindMask = 7 shl FilterKindShift;
  FilterHasNotTypes = 1 shl 11;
  FilterHeaderNegated = 1 shl 12;
  FilterTrustedSource = 1 shl 13;
  FilterException = 1 shl 14;   { for modifier filters: an @@ one }
  { Bits 15-16: "$strict1p" (1) or "$strict3p" (2). }
  FilterStrictShift = 15;
  FilterStrictMask = 3 shl FilterStrictShift;
  { Bits 17-20: the modifier kind (TModifierKind). }
  FilterModifierShift = 17;
  FilterModifierMask = 15 shl FilterModifierShift;

  { Pattern kinds. }
  KindAny = 0;
  KindPlain = 1;
  KindGeneric = 2;
  KindRegex = 3;
  KindHostname = 4;             { pure hostname, from the host table }

type
  TImageFilter = record
    Flags: LongWord;
    Pattern: TImageString;
    { Where the filter's token starts in Pattern (0-based; plain ones). }
    TokenStart: SmallInt;
    ListNumber: Word;
    { Offset into the domain lists ("$domain="); 0: none. }
    FromList: LongWord;
    { Offset into the extras; 0: none. }
    Extra: LongWord;
    { The filter's line; length 0: rebuilt from the pattern. }
    Raw: TImageString;
  end;
  PImageFilter = ^TImageFilter;

  { A pure hostname filter ("||example.com^", a hosts file's line):
    FilterAllow and FilterImportant, and its list. }
  TImageHostRecord = record
    Flags: Word;
    ListNumber: Word;
  end;
  PImageHostRecord = ^TImageHostRecord;

  TImageFilterExtra = record
    NotTypeBits: LongWord;
    MethodBits: Byte;
    NotMethodBits: Byte;
    Reserved: Word;
    { Offsets into the domain lists; 0: none. }
    ToList: LongWord;
    DenyAllowList: LongWord;
    Modifier: TImageString;
    Header: TImageString;
  end;
  PImageFilterExtra = ^TImageFilterExtra;

const
  DomainKindHostname = 0;
  DomainKindEntity = 1;
  DomainKindRegex = 2;

type
  TImageDomainEntry = record
    Hash: QWord;
    Text: TImageString;
    Kind: Byte;
    Negated: Byte;
    Reserved: Word;
    Reserved2: LongWord;
  end;
  PImageDomainEntry = ^TImageDomainEntry;

  { The filters of a domain list section: a count, then the entries. }
  TImageDomainListHead = record
    Count: LongWord;
    Reserved: LongWord;
  end;
  PImageDomainListHead = ^TImageDomainListHead;

const
  { Cosmetic record kinds. }
  CosmeticHide = 0;            { a CSS selector to hide }
  CosmeticProcedural = 1;      { a procedural selector (JSON-free text form) }
  CosmeticStyle = 2;           { selector + ":style(...)" }
  CosmeticScriptlet = 3;       { "+js(...)" arguments }
  CosmeticHtml = 4;            { "^selector" HTML filter }
  CosmeticResponseHeader = 5;  { "^responseheader(name)" }

  { Cosmetic record flags. }
  CosmeticFlagException = 1;
  CosmeticFlagTrusted = 2;
  { Raw holds the sites and anchor only; the body is rebuilt after it. }
  CosmeticFlagRawPrefix = 4;

type
  TImageCosmetic = record
    Kind: Byte;
    Flags: Byte;
    ListNumber: Word;
    Reserved: LongWord;
    Body: TImageString;
    Raw: TImageString;
  end;
  PImageCosmetic = ^TImageCosmetic;

const
  { TImageResource.Flags. }
  ResourceScriptlet = 1;        { a scriptlet function (else a redirect) }
  ResourceRequiresTrust = 2;    { only trusted lists may use it }
  ResourceIsolatedWorld = 4;    { uBO runs it in the isolated world }
  ResourceRedirectable = 8;     { "$redirect=" may serve it }

type
  { Aliases and Dependencies are comma-separated names. For a
    scriptlet, Body is the source of its function (FunctionName). }
  TImageResource = record
    Name: TImageString;
    Aliases: TImageString;
    MimeType: TImageString;
    Body: TImageString;
    Dependencies: TImageString;
    FunctionName: TImageString;
    Flags: LongWord;
    Reserved: LongWord;
  end;
  PImageResource = ^TImageResource;

function AlignedSize(Count: PtrUInt): PtrUInt; inline;

function PresenceBit(Hash: QWord): LongWord; inline;
{ Where a key's probe starts in a table of SlotCount slots. }
function SlotPlace(Key: QWord; SlotCount: LongWord): LongWord; inline;
{ The slots a table of GroupCount keys has (at most 70% full). }
function TableSlotCount(GroupCount: LongWord): LongWord;

implementation

function AlignedSize(Count: PtrUInt): PtrUInt;
begin
  Result := (Count + 7) and not PtrUInt(7);
end;

function SlotPlace(Key: QWord; SlotCount: LongWord): LongWord;
begin
  Result := LongWord((((Key * QWord($9E3779B97F4A7C15)) shr 32) * SlotCount) shr 32);
end;

function TableSlotCount(GroupCount: LongWord): LongWord;
begin
  if GroupCount = 0 then
    Exit(0);
  Result := GroupCount + (GroupCount * 3) div 7 + 1;
end;

function PresenceBit(Hash: QWord): LongWord;
begin
  Result := LongWord((Hash * QWord($9E3779B97F4A7C15)) shr PresenceShift);
end;

end.
