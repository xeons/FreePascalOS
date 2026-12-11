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
  CMaps (ISO 32000-1, 9.7.5 and 9.10.3): how a composite font's string
  splits into character codes and which CID each code selects, and
  ToUnicode maps from codes to text.

  A CMap is PostScript, read here with the PDF lexer: the codespace
  ranges (codes of 1 to 4 bytes, each byte within its range's bounds),
  cidrange and cidchar (codes to CIDs), notdefrange and notdefchar (the
  CID of a code in the codespace that has no other), bfrange (with a
  destination string incremented along the range, or an array of
  them) and bfchar (codes to UTF-16BE text, a ligature being several
  characters; a glyph name is taken through the glyph list), /WMode
  and usecmap. Anything else is skipped; a broken entry is dropped.

  A CMap may use another (usecmap, or a stream's /UseCMap): its codes
  are looked up in the CMap itself first, then in the one it uses,
  whose codespace ranges it shares. Predefined CMaps are read from
  CMapDirectory, either flat or with a folder for each character
  collection (as poppler-data has them: Adobe-Japan1/UniJIS-UCS2-H),
  each when a document first uses it, parsed once and shared;
  Identity-H and Identity-V are built in. A file there may be text or
  a compact CMap (Pdf.CompactCMaps, as the system installs them),
  told apart by its first bytes; a compact one names the CMap it uses,
  which is loaded the same way.

  Limits keep a broken file small: 1M mappings a CMap, 65536 codes a
  bfrange, usecmap at most 8 deep (which also ends a cycle), 512 UTF-16
  units of text a code, predefined files of at most 16 MB.

  CidToUnicodeMap gives a character collection's CID to Unicode CMap
  (Adobe-Japan1-UCS2 and so on): its codes are CIDs as 2 bytes, so
  UnicodeOf(Cid, 2) gives a CID's text.
}
unit Pdf.CMaps;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.Objects,
  Pdf.Document,
  Pdf.CMapRanges,
  Pdf.CompactCMaps;

const
  MaximumCMapEntries = 1000000;
  MaximumBfRangeSpan = 65536;
  MaximumCMapDepth = 8;
  MaximumUnicodeUnits = 512;
  MaximumCMapFileSize = 16 * 1024 * 1024;

type
  TCodespaceRange = Pdf.CMapRanges.TCodespaceRange;
  TCMapSourceLengths = set of 1..4;

  TPdfCMap = class
  private
    FCodespaces: array of TCodespaceRange;
    FCids: TCMapRangeList;
    FNotdefs: TCMapRangeList;
    FUnicodes: TCMapRangeList;
    { For each FUnicodes range: whether its value counts strings (an
      array's) rather than adding to one string. }
    FUnicodeArrays: array of Boolean;
    FStrings: array of RawByteString;
    FStringCount: LongInt;
    FEntryCount: LongInt;
    FWritingMode: LongInt;
    FIdentity: Boolean;
    FParent: TPdfCMap;
    FOwnsParent: Boolean;
    FSourceLengths: TCMapSourceLengths;
    FName: string;
    function AddString(const Text: RawByteString): LongInt;
    procedure AddCodespace(const FirstCode, LastCode: RawByteString);
    procedure AddCidRange(const FirstCode, LastCode: RawByteString; Cid: Int64; Notdef: Boolean);
    procedure AddUnicodeRange(const FirstCode, LastCode: RawByteString; const Destination: RawByteString);
    procedure AddUnicodeArray(const FirstCode, LastCode: RawByteString;
      const Destinations: array of RawByteString; DestinationCount: LongInt);
    procedure Finish;
    procedure SortCodespaces;
    procedure LoadCompact(const Contents: TCompactCMap);
    procedure UseParent(Parent: TPdfCMap; Owned: Boolean);
    function MatchCodespace(const Text: RawByteString; Position: LongInt): LongInt;
    function GuessCodeLength(const Text: RawByteString; Position: LongInt): LongInt;
    function FindCid(Key: QWord; out Cid: LongInt): Boolean;
    function FindNotdef(Key: QWord; out Cid: LongInt): Boolean;
    function FindUnicode(Key: QWord; out Text: RawByteString): Boolean;
    function HasUnicodeEntries: Boolean;
    function HasCodespaces: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    { Reads the next character code from Text at Position (0-based byte
      index) using the codespace ranges; advances Position. False at
      the end. }
    function NextCode(const Text: RawByteString; var Position: LongInt; out Code: LongWord;
      out ByteCount: LongInt): Boolean;
    { The CID for a code (cidrange, cidchar, then notdefrange); -1 if
      unmapped. }
    function CidOf(Code: LongWord; ByteCount: LongInt): LongInt;
    { The text of a code as UTF-8 (bfrange, bfchar; a map of cidranges
      alone is taken as code to code point); '' if none. }
    function UnicodeOf(Code: LongWord; ByteCount: LongInt): string;
    function IsVertical: Boolean;
    function IsIdentity: Boolean;
    { Its own mappings (not those of the CMap it uses, which is named
      only if it was loaded by name), as a compact CMap holds them. }
    procedure GetCompactContents(out Contents: TCompactCMap);
    { The name it was loaded by (predefined CMaps), '' for others. }
    property Name: string read FName;
  end;

var
  CMapDirectory: string = '/lib/pdf/cmaps';

{ Value: a name (Identity-H/V built in, others from CMapDirectory) or an
  embedded CMap stream (with /UseCMap or usecmap to a name or stream).
  nil if unreadable. The caller frees it. }
function LoadCMap(Document: TPdfDocument; Value: TPdfObject): TPdfCMap;
{ A predefined CMap by name; nil if absent. The caller frees it. }
function LoadPredefinedCMap(const Name: string): TPdfCMap;
{ A CMap from its PostScript text (usecmap to predefined names). nil if
  it holds nothing. The caller frees it. }
function LoadCMapData(const Data: TBytes): TPdfCMap;
{ The CID to Unicode map of a character collection: Adobe-<Ordering>-UCS2
  from CMapDirectory; nil if absent. Shared: never freed by callers. }
function CidToUnicodeMap(const Registry, Ordering: string): TPdfCMap;
{ UTF-16BE bytes as UTF-8 (unpaired surrogates and NUL dropped; a single
  byte taken as a character code). }
function Utf16ToUtf8(const Text: RawByteString): string;

implementation

uses
  Classes,
  Pdf.Lexer,
  Pdf.Encodings;

type
  TSharedCMap = record
    Name: string;
    CMap: TPdfCMap;
  end;

var
  SharedLock: TRTLCriticalSection;
  SharedCMaps: array of TSharedCMap;
  SharedCount: LongInt;

function LoadSharedCMap(const Name: string; Depth: LongInt): TPdfCMap; forward;
function ParseCMap(const Data: TBytes; Depth: LongInt): TPdfCMap; forward;

{ Text }

procedure AppendUtf8(var Text: string; CodePoint: LongWord);
begin
  if CodePoint < $80 then
    Text := Text + Chr(CodePoint)
  else if CodePoint < $800 then
    Text := Text + Chr($C0 or (CodePoint shr 6)) + Chr($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
    Text := Text + Chr($E0 or (CodePoint shr 12)) + Chr($80 or ((CodePoint shr 6) and $3F)) +
      Chr($80 or (CodePoint and $3F))
  else if CodePoint <= $10FFFF then
    Text := Text + Chr($F0 or (CodePoint shr 18)) + Chr($80 or ((CodePoint shr 12) and $3F)) +
      Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F));
end;

function Utf16ToUtf8(const Text: RawByteString): string;
var
  Index: LongInt;
  UnitCount: LongInt;
  Value: LongWord;
  Next: LongWord;
begin
  Result := '';
  if Length(Text) = 1 then
  begin
    if Ord(Text[1]) <> 0 then
      AppendUtf8(Result, Ord(Text[1]));
    Exit;
  end;
  UnitCount := Length(Text) div 2;
  if UnitCount > MaximumUnicodeUnits then
    UnitCount := MaximumUnicodeUnits;
  Index := 0;
  while Index < UnitCount do
  begin
    Value := (LongWord(Ord(Text[2 * Index + 1])) shl 8) or Ord(Text[2 * Index + 2]);
    Inc(Index);
    if (Value >= $D800) and (Value <= $DBFF) then
    begin
      if Index >= UnitCount then
        Break;
      Next := (LongWord(Ord(Text[2 * Index + 1])) shl 8) or Ord(Text[2 * Index + 2]);
      if (Next < $DC00) or (Next > $DFFF) then
        Continue;
      Inc(Index);
      Value := $10000 + ((Value - $D800) shl 10) + (Next - $DC00);
    end
    else if (Value >= $DC00) and (Value <= $DFFF) then
      Continue;
    if Value <> 0 then
      AppendUtf8(Result, Value);
  end;
end;

{ A code point as UTF-16BE bytes. }
function CodePointToUtf16(CodePoint: LongWord): RawByteString;
var
  High: LongWord;
  Low: LongWord;
begin
  if CodePoint < $10000 then
    Result := Chr(CodePoint shr 8) + Chr(CodePoint and $FF)
  else
  begin
    High := $D800 + ((CodePoint - $10000) shr 10);
    Low := $DC00 + ((CodePoint - $10000) and $3FF);
    Result := Chr(High shr 8) + Chr(High and $FF) + Chr(Low shr 8) + Chr(Low and $FF);
  end;
end;

function CodeOfBytes(const Text: RawByteString): LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 1 to Length(Text) do
    Result := (Result shl 8) or Ord(Text[Index]);
end;

{ The keys of a source range, False if its codes are unusable. }
function SourceKeys(const FirstCode, LastCode: RawByteString; out LowKey, HighKey: QWord): Boolean;
var
  ByteCount: LongInt;
begin
  ByteCount := Length(FirstCode);
  Result := (ByteCount >= 1) and (ByteCount <= 4) and (Length(LastCode) = ByteCount);
  if not Result then
    Exit;
  LowKey := CodeKey(CodeOfBytes(FirstCode), ByteCount);
  HighKey := CodeKey(CodeOfBytes(LastCode), ByteCount);
  Result := LowKey <= HighKey;
end;

{ TPdfCMap }

constructor TPdfCMap.Create;
begin
  inherited Create;
  ClearRanges(FCids);
  ClearRanges(FNotdefs);
  ClearRanges(FUnicodes);
  FWritingMode := -1;
end;

destructor TPdfCMap.Destroy;
begin
  if FOwnsParent then
    FParent.Free;
  inherited Destroy;
end;

function TPdfCMap.AddString(const Text: RawByteString): LongInt;
begin
  if FStringCount = Length(FStrings) then
    SetLength(FStrings, 2 * FStringCount + 64);
  FStrings[FStringCount] := Copy(Text, 1, 2 * MaximumUnicodeUnits);
  Result := FStringCount;
  Inc(FStringCount);
end;

procedure TPdfCMap.AddCodespace(const FirstCode, LastCode: RawByteString);
var
  Range: TCodespaceRange;
  Index: LongInt;
begin
  if (Length(FirstCode) < 1) or (Length(FirstCode) > 4) or (Length(LastCode) <> Length(FirstCode)) or
     (Length(FCodespaces) >= 1024) then
    Exit;
  Range.ByteCount := Length(FirstCode);
  for Index := 0 to 3 do
  begin
    Range.Low[Index] := 0;
    Range.High[Index] := 0;
  end;
  for Index := 0 to Range.ByteCount - 1 do
  begin
    Range.Low[Index] := Ord(FirstCode[Index + 1]);
    Range.High[Index] := Ord(LastCode[Index + 1]);
  end;
  SetLength(FCodespaces, Length(FCodespaces) + 1);
  FCodespaces[High(FCodespaces)] := Range;
end;

procedure TPdfCMap.AddCidRange(const FirstCode, LastCode: RawByteString; Cid: Int64; Notdef: Boolean);
var
  LowKey, HighKey: QWord;
begin
  if (FEntryCount >= MaximumCMapEntries) or (Cid < 0) or (Cid > High(LongInt)) or
     not SourceKeys(FirstCode, LastCode, LowKey, HighKey) then
    Exit;
  Inc(FEntryCount);
  Include(FSourceLengths, Length(FirstCode));
  if Notdef then
    AddRange(FNotdefs, LowKey, HighKey, Cid)
  else
  begin
    { A range running CIDs past the largest is cut there. }
    if Int64(HighKey - LowKey) > High(LongInt) - Cid then
      HighKey := LowKey + QWord(High(LongInt) - Cid);
    AddRange(FCids, LowKey, HighKey, Cid);
  end;
end;

procedure TPdfCMap.AddUnicodeRange(const FirstCode, LastCode: RawByteString; const Destination: RawByteString);
var
  LowKey, HighKey: QWord;
begin
  if (FEntryCount >= MaximumCMapEntries) or (Destination = '') or
     not SourceKeys(FirstCode, LastCode, LowKey, HighKey) then
    Exit;
  if HighKey - LowKey >= MaximumBfRangeSpan then
    HighKey := LowKey + MaximumBfRangeSpan - 1;
  Inc(FEntryCount);
  Include(FSourceLengths, Length(FirstCode));
  AddRange(FUnicodes, LowKey, HighKey, AddString(Destination));
  SetLength(FUnicodeArrays, FUnicodes.Count);
  FUnicodeArrays[FUnicodes.Count - 1] := False;
end;

procedure TPdfCMap.AddUnicodeArray(const FirstCode, LastCode: RawByteString;
  const Destinations: array of RawByteString; DestinationCount: LongInt);
var
  LowKey, HighKey: QWord;
  First: LongInt;
  Index: LongInt;
begin
  if (FEntryCount >= MaximumCMapEntries) or (DestinationCount = 0) or
     not SourceKeys(FirstCode, LastCode, LowKey, HighKey) then
    Exit;
  if HighKey - LowKey >= QWord(DestinationCount) then
    HighKey := LowKey + QWord(DestinationCount) - 1;
  Inc(FEntryCount, DestinationCount);
  Include(FSourceLengths, Length(FirstCode));
  First := FStringCount;
  for Index := 0 to HighKey - LowKey do
    AddString(Destinations[Index]);
  AddRange(FUnicodes, LowKey, HighKey, First);
  SetLength(FUnicodeArrays, FUnicodes.Count);
  FUnicodeArrays[FUnicodes.Count - 1] := True;
end;

procedure TPdfCMap.Finish;
var
  Index: LongInt;
begin
  FinishRanges(FCids);
  FinishRanges(FNotdefs);
  { The array flags travel with the ranges: kept in the range's Order. }
  for Index := 0 to FUnicodes.Count - 1 do
    FUnicodes.Items[Index].Order := Index;
  FinishRanges(FUnicodes);
  for Index := 0 to FUnicodes.Count - 1 do
    if FUnicodeArrays[FUnicodes.Items[Index].Order] then
      FUnicodes.Items[Index].Order := -1 - FUnicodes.Items[Index].Order;
  SetLength(FStrings, FStringCount);
  SortCodespaces;
end;

{ Codespaces shortest first (insertion sort; there are few). }
procedure TPdfCMap.SortCodespaces;
var
  Index: LongInt;
  Temporary: TCodespaceRange;
  Other: LongInt;
begin
  for Index := 1 to High(FCodespaces) do
  begin
    Temporary := FCodespaces[Index];
    Other := Index - 1;
    while (Other >= 0) and (FCodespaces[Other].ByteCount > Temporary.ByteCount) do
    begin
      FCodespaces[Other + 1] := FCodespaces[Other];
      Dec(Other);
    end;
    FCodespaces[Other + 1] := Temporary;
  end;
end;

{ Ranges of a compact CMap into a range list (they are in order and
  apart already). }
procedure LoadCidRanges(const Ranges: TCompactCidRanges; var List: TCMapRangeList;
  var SourceLengths: TCMapSourceLengths);
var
  Index: LongInt;
begin
  SetLength(List.Items, Length(Ranges));
  List.Count := Length(Ranges);
  for Index := 0 to High(Ranges) do
  begin
    List.Items[Index].Low := Ranges[Index].Low;
    List.Items[Index].High := Ranges[Index].High;
    List.Items[Index].Origin := Ranges[Index].Low;
    List.Items[Index].Value := Ranges[Index].Cid;
    List.Items[Index].Order := Index;
    Include(SourceLengths, LongInt(Ranges[Index].Low shr 32));
  end;
end;

procedure TPdfCMap.LoadCompact(const Contents: TCompactCMap);
var
  Index: LongInt;
  TextIndex: LongInt;
  First: LongInt;
begin
  FWritingMode := Contents.WritingMode;
  FCodespaces := Copy(Contents.Codespaces);
  SortCodespaces;
  LoadCidRanges(Contents.Cids, FCids, FSourceLengths);
  LoadCidRanges(Contents.Notdefs, FNotdefs, FSourceLengths);
  SetLength(FUnicodes.Items, Length(Contents.Unicodes));
  FUnicodes.Count := Length(Contents.Unicodes);
  for Index := 0 to High(Contents.Unicodes) do
  begin
    First := FStringCount;
    for TextIndex := 0 to High(Contents.Unicodes[Index].Texts) do
      AddString(Contents.Unicodes[Index].Texts[TextIndex]);
    FUnicodes.Items[Index].Low := Contents.Unicodes[Index].Low;
    FUnicodes.Items[Index].High := Contents.Unicodes[Index].High;
    FUnicodes.Items[Index].Origin := Contents.Unicodes[Index].Low;
    FUnicodes.Items[Index].Value := First;
    if Contents.Unicodes[Index].IsArray then
      FUnicodes.Items[Index].Order := -1 - Index
    else
      FUnicodes.Items[Index].Order := Index;
    Include(FSourceLengths, LongInt(Contents.Unicodes[Index].Low shr 32));
  end;
  SetLength(FStrings, FStringCount);
  FEntryCount := FCids.Count + FNotdefs.Count + FUnicodes.Count;
end;

procedure TPdfCMap.GetCompactContents(out Contents: TCompactCMap);
var
  Index: LongInt;
  TextIndex: LongInt;
  StringIndex: Int64;
begin
  ClearCompactCMap(Contents);
  Contents.WritingMode := FWritingMode;
  if FParent <> nil then
    Contents.ParentName := FParent.FName;
  Contents.Codespaces := Copy(FCodespaces);
  SetLength(Contents.Cids, FCids.Count);
  for Index := 0 to FCids.Count - 1 do
  begin
    Contents.Cids[Index].Low := FCids.Items[Index].Low;
    Contents.Cids[Index].High := FCids.Items[Index].High;
    Contents.Cids[Index].Cid := RangeValue(FCids, Index, FCids.Items[Index].Low);
  end;
  SetLength(Contents.Notdefs, FNotdefs.Count);
  for Index := 0 to FNotdefs.Count - 1 do
  begin
    Contents.Notdefs[Index].Low := FNotdefs.Items[Index].Low;
    Contents.Notdefs[Index].High := FNotdefs.Items[Index].High;
    Contents.Notdefs[Index].Cid := FNotdefs.Items[Index].Value;
  end;
  SetLength(Contents.Unicodes, FUnicodes.Count);
  for Index := 0 to FUnicodes.Count - 1 do
  begin
    Contents.Unicodes[Index].Low := FUnicodes.Items[Index].Low;
    Contents.Unicodes[Index].High := FUnicodes.Items[Index].High;
    Contents.Unicodes[Index].IsArray := FUnicodes.Items[Index].Order < 0;
    if Contents.Unicodes[Index].IsArray then
    begin
      SetLength(Contents.Unicodes[Index].Texts, FUnicodes.Items[Index].High - FUnicodes.Items[Index].Low + 1);
      for TextIndex := 0 to High(Contents.Unicodes[Index].Texts) do
      begin
        StringIndex := RangeValue(FUnicodes, Index, FUnicodes.Items[Index].Low + QWord(TextIndex));
        if (StringIndex >= 0) and (StringIndex < FStringCount) then
          Contents.Unicodes[Index].Texts[TextIndex] := FStrings[StringIndex]
        else
          Contents.Unicodes[Index].Texts[TextIndex] := '';
      end;
    end
    else
    begin
      SetLength(Contents.Unicodes[Index].Texts, 1);
      Contents.Unicodes[Index].Texts[0] := IncrementedText(FStrings[FUnicodes.Items[Index].Value],
        FUnicodes.Items[Index].Low - FUnicodes.Items[Index].Origin);
    end;
  end;
end;

procedure TPdfCMap.UseParent(Parent: TPdfCMap; Owned: Boolean);
begin
  if Parent = nil then
    Exit;
  if FOwnsParent then
    FParent.Free;
  FParent := Parent;
  FOwnsParent := Owned;
end;

function TPdfCMap.HasCodespaces: Boolean;
begin
  Result := (Length(FCodespaces) > 0) or FIdentity or ((FParent <> nil) and FParent.HasCodespaces);
end;

{ The length of the codespace range the bytes at Position fall in, 0
  if none: this CMap's ranges, then those of the CMap it uses. }
function TPdfCMap.MatchCodespace(const Text: RawByteString; Position: LongInt): LongInt;
var
  Index: LongInt;
  ByteIndex: LongInt;
  Matches: Boolean;
  Value: Byte;
begin
  Result := 0;
  if FIdentity and (Position + 2 <= Length(Text)) then
    Exit(2);
  for Index := 0 to High(FCodespaces) do
  begin
    if Position + FCodespaces[Index].ByteCount > Length(Text) then
      Continue;
    Matches := True;
    for ByteIndex := 0 to FCodespaces[Index].ByteCount - 1 do
    begin
      Value := Ord(Text[Position + ByteIndex + 1]);
      if (Value < FCodespaces[Index].Low[ByteIndex]) or (Value > FCodespaces[Index].High[ByteIndex]) then
      begin
        Matches := False;
        Break;
      end;
    end;
    if Matches then
      Exit(FCodespaces[Index].ByteCount);
  end;
  if FParent <> nil then
    Result := FParent.MatchCodespace(Text, Position);
end;

{ No full match: the shortest range whose first byte the byte at
  Position could start (0 if none). }
function TPdfCMap.GuessCodeLength(const Text: RawByteString; Position: LongInt): LongInt;
var
  Index: LongInt;
  Value: Byte;
  ParentLength: LongInt;
begin
  Result := 0;
  if FIdentity then
    Exit(2);
  Value := Ord(Text[Position + 1]);
  for Index := 0 to High(FCodespaces) do
    if (Value >= FCodespaces[Index].Low[0]) and (Value <= FCodespaces[Index].High[0]) then
      Exit(FCodespaces[Index].ByteCount);
  if FParent <> nil then
  begin
    ParentLength := FParent.GuessCodeLength(Text, Position);
    if ParentLength > 0 then
      Result := ParentLength;
  end;
end;

function TPdfCMap.NextCode(const Text: RawByteString; var Position: LongInt; out Code: LongWord;
  out ByteCount: LongInt): Boolean;
var
  Index: LongInt;
  Length: LongInt;
begin
  Code := 0;
  ByteCount := 0;
  if (Position < 0) or (Position >= System.Length(Text)) then
    Exit(False);
  Length := 0;
  if HasCodespaces then
  begin
    Length := MatchCodespace(Text, Position);
    if Length = 0 then
      Length := GuessCodeLength(Text, Position);
  end
  else
    { No codespace at all (a careless ToUnicode CMap): the shortest
      code its mappings have. }
    for Index := 4 downto 1 do
      if Index in FSourceLengths then
        Length := Index;
  if Length <= 0 then
    Length := 1;
  if Position + Length > System.Length(Text) then
    Length := System.Length(Text) - Position;
  for Index := 1 to Length do
    Code := (Code shl 8) or Ord(Text[Position + Index]);
  ByteCount := Length;
  Inc(Position, Length);
  Result := True;
end;

function TPdfCMap.FindCid(Key: QWord; out Cid: LongInt): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  Cid := -1;
  if FIdentity then
  begin
    Cid := LongInt(Key and $7FFFFFFF);
    Exit(True);
  end;
  if FindRange(FCids, Key, Index) then
  begin
    Cid := RangeValue(FCids, Index, Key);
    Exit(True);
  end;
  if FParent <> nil then
    Result := FParent.FindCid(Key, Cid);
end;

function TPdfCMap.FindNotdef(Key: QWord; out Cid: LongInt): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  Cid := -1;
  if FindRange(FNotdefs, Key, Index) then
  begin
    { Every code of a notdef range selects the same CID. }
    Cid := FNotdefs.Items[Index].Value;
    Exit(True);
  end;
  if FParent <> nil then
    Result := FParent.FindNotdef(Key, Cid);
end;

function TPdfCMap.FindUnicode(Key: QWord; out Text: RawByteString): Boolean;
var
  Index: LongInt;
  Offset: QWord;
  StringIndex: Int64;
begin
  Result := False;
  Text := '';
  if FindRange(FUnicodes, Key, Index) then
  begin
    if FUnicodes.Items[Index].Order < 0 then
    begin
      StringIndex := RangeValue(FUnicodes, Index, Key);
      if (StringIndex >= 0) and (StringIndex < FStringCount) then
        Text := FStrings[StringIndex];
    end
    else
    begin
      Offset := Key - FUnicodes.Items[Index].Origin;
      Text := IncrementedText(FStrings[FUnicodes.Items[Index].Value], Offset);
    end;
    Exit(True);
  end;
  if FParent <> nil then
    Result := FParent.FindUnicode(Key, Text);
end;

function TPdfCMap.HasUnicodeEntries: Boolean;
begin
  Result := (FUnicodes.Count > 0) or ((FParent <> nil) and FParent.HasUnicodeEntries);
end;

function TPdfCMap.CidOf(Code: LongWord; ByteCount: LongInt): LongInt;
var
  Key: QWord;
begin
  if (ByteCount < 1) or (ByteCount > 4) then
    Exit(-1);
  Key := CodeKey(Code, ByteCount);
  if not FindCid(Key, Result) and not FindNotdef(Key, Result) then
    Result := -1;
end;

function TPdfCMap.UnicodeOf(Code: LongWord; ByteCount: LongInt): string;
var
  Text: RawByteString;
  Other: LongInt;
  Cid: LongInt;
begin
  Result := '';
  if (ByteCount < 1) or (ByteCount > 4) then
    Exit;
  if HasUnicodeEntries then
  begin
    if FindUnicode(CodeKey(Code, ByteCount), Text) then
      Exit(Utf16ToUtf8(Text));
    { A code read with other lengths than the map's: the same number
      at another length. }
    for Other := 1 to 4 do
      if (Other <> ByteCount) and ((Other = 4) or (Code < (LongWord(1) shl (8 * Other)))) and
         FindUnicode(CodeKey(Code, Other), Text) then
        Exit(Utf16ToUtf8(Text));
    Exit;
  end;
  { A map written with cidrange and cidchar: the CIDs are code points. }
  if FindCid(CodeKey(Code, ByteCount), Cid) and (Cid > 0) and (Cid <= $10FFFF) and
     not ((Cid >= $D800) and (Cid <= $DFFF)) then
    AppendUtf8(Result, Cid);
end;

function TPdfCMap.IsVertical: Boolean;
begin
  if FWritingMode >= 0 then
    Result := FWritingMode = 1
  else
    Result := (FParent <> nil) and FParent.IsVertical;
end;

function TPdfCMap.IsIdentity: Boolean;
begin
  Result := FIdentity or ((FParent <> nil) and FParent.IsIdentity and (FCids.Count = 0) and
    (Length(FCodespaces) = 0));
end;

{ Parsing }

type
  TCMapParser = record
    Lexer: TPdfLexer;
    CMap: TPdfCMap;
    Depth: LongInt;
    { The last two operands before a keyword. }
    Previous: TPdfToken;
    BeforePrevious: TPdfToken;
  end;

function IsCodeToken(const Token: TPdfToken): Boolean;
begin
  Result := Token.Kind in [TokenHexString, TokenString];
end;

{ A bfchar destination as UTF-16BE: a string as it is, a glyph name
  through the glyph list ('' if neither). }
function DestinationText(const Token: TPdfToken): RawByteString;
var
  CodePoint: LongWord;
begin
  Result := '';
  if IsCodeToken(Token) then
    Result := Token.Text
  else if Token.Kind = TokenName then
  begin
    CodePoint := GlyphNameToUnicode(Token.Text);
    if CodePoint <> 0 then
      Result := CodePointToUtf16(CodePoint);
  end;
end;

{ Reads the entries of a section, Width tokens each, until any keyword
  (its end, or a keyword of a section left open, which is passed back
  in Stop for the main loop). }
procedure ReadCodespaceSection(var Parser: TCMapParser; out Stop: TPdfToken);
var
  Token: TPdfToken;
  Low: RawByteString;
  HaveLow: Boolean;
begin
  HaveLow := False;
  Low := '';
  while NextToken(Parser.Lexer, Token) do
  begin
    if Token.Kind = TokenKeyword then
      Break;
    if not IsCodeToken(Token) then
    begin
      HaveLow := False;
      Continue;
    end;
    if HaveLow then
    begin
      Parser.CMap.AddCodespace(Low, Token.Text);
      HaveLow := False;
    end
    else
    begin
      Low := Token.Text;
      HaveLow := True;
    end;
  end;
  Stop := Token;
end;

{ cidrange and notdefrange (Ranged), cidchar and notdefchar. }
procedure ReadCidSection(var Parser: TCMapParser; Ranged, Notdef: Boolean; out Stop: TPdfToken);
var
  Token: TPdfToken;
  Codes: array[0..1] of RawByteString;
  CodeCount: LongInt;
  Needed: LongInt;
begin
  CodeCount := 0;
  if Ranged then
    Needed := 2
  else
    Needed := 1;
  while NextToken(Parser.Lexer, Token) do
  begin
    if Token.Kind = TokenKeyword then
      Break;
    if IsCodeToken(Token) and (CodeCount < Needed) then
    begin
      Codes[CodeCount] := Token.Text;
      Inc(CodeCount);
    end
    else if (Token.Kind in [TokenInteger, TokenReal]) and (CodeCount = Needed) then
    begin
      if not Ranged then
        Codes[1] := Codes[0];
      if (Token.Number >= 0) and (Token.Number < High(LongInt)) then
        Parser.CMap.AddCidRange(Codes[0], Codes[1], Trunc(Token.Number), Notdef);
      CodeCount := 0;
    end
    else
      CodeCount := 0;
  end;
  Stop := Token;
end;

{ A bfrange's array of destinations, up to the closing bracket. }
procedure ReadDestinationArray(var Parser: TCMapParser; var Destinations: array of RawByteString;
  out Count: LongInt);
var
  Token: TPdfToken;
begin
  Count := 0;
  while NextToken(Parser.Lexer, Token) do
  begin
    if Token.Kind in [TokenArrayClose, TokenKeyword] then
      Break;
    if Count <= High(Destinations) then
    begin
      Destinations[Count] := DestinationText(Token);
      Inc(Count);
    end;
  end;
  if Token.Kind = TokenKeyword then
    { A keyword inside the array ends it; step back so the section sees it. }
    Parser.Lexer.Position := Token.Position;
end;

procedure ReadBfSection(var Parser: TCMapParser; Ranged: Boolean; out Stop: TPdfToken);
var
  Token: TPdfToken;
  Codes: array[0..1] of RawByteString;
  CodeCount: LongInt;
  Needed: LongInt;
  Destinations: array of RawByteString;
  DestinationCount: LongInt;
begin
  CodeCount := 0;
  Destinations := nil;
  if Ranged then
    Needed := 2
  else
    Needed := 1;
  while NextToken(Parser.Lexer, Token) do
  begin
    if Token.Kind = TokenKeyword then
      Break;
    if CodeCount < Needed then
    begin
      if IsCodeToken(Token) then
      begin
        Codes[CodeCount] := Token.Text;
        Inc(CodeCount);
      end
      else
        CodeCount := 0;
      Continue;
    end;
    if not Ranged then
      Codes[1] := Codes[0];
    if Token.Kind = TokenArrayOpen then
    begin
      if Destinations = nil then
        SetLength(Destinations, MaximumBfRangeSpan);
      ReadDestinationArray(Parser, Destinations, DestinationCount);
      Parser.CMap.AddUnicodeArray(Codes[0], Codes[1], Destinations, DestinationCount);
    end
    else if IsCodeToken(Token) or (Token.Kind = TokenName) then
      Parser.CMap.AddUnicodeRange(Codes[0], Codes[1], DestinationText(Token));
    CodeCount := 0;
  end;
  Stop := Token;
end;

procedure HandleKeyword(var Parser: TCMapParser; const Keyword: RawByteString; out Stop: TPdfToken;
  out HaveStop: Boolean);
var
  Parent: TPdfCMap;
begin
  HaveStop := True;
  if Keyword = 'begincodespacerange' then
    ReadCodespaceSection(Parser, Stop)
  else if Keyword = 'begincidrange' then
    ReadCidSection(Parser, True, False, Stop)
  else if Keyword = 'begincidchar' then
    ReadCidSection(Parser, False, False, Stop)
  else if Keyword = 'beginnotdefrange' then
    ReadCidSection(Parser, True, True, Stop)
  else if Keyword = 'beginnotdefchar' then
    ReadCidSection(Parser, False, True, Stop)
  else if Keyword = 'beginbfrange' then
    ReadBfSection(Parser, True, Stop)
  else if Keyword = 'beginbfchar' then
    ReadBfSection(Parser, False, Stop)
  else
  begin
    HaveStop := False;
    if (Keyword = 'usecmap') and (Parser.Previous.Kind = TokenName) then
    begin
      Parent := LoadSharedCMap(Parser.Previous.Text, Parser.Depth + 1);
      Parser.CMap.UseParent(Parent, False);
    end
    else if (Keyword = 'def') and (Parser.BeforePrevious.Kind = TokenName) and
      (Parser.BeforePrevious.Text = 'WMode') and (Parser.Previous.Kind = TokenInteger) then
      Parser.CMap.FWritingMode := Ord(Parser.Previous.IntegerValue = 1);
  end;
end;

function ParseCMap(const Data: TBytes; Depth: LongInt): TPdfCMap;
var
  Parser: TCMapParser;
  Token: TPdfToken;
  Stop: TPdfToken;
  HaveStop: Boolean;
begin
  Result := nil;
  if (Depth > MaximumCMapDepth) or (Length(Data) = 0) then
    Exit;
  Parser.CMap := TPdfCMap.Create;
  Parser.Depth := Depth;
  Parser.Previous.Kind := TokenEnd;
  Parser.BeforePrevious.Kind := TokenEnd;
  StartLexer(Parser.Lexer, @Data[0], Length(Data));
  Stop.Kind := TokenEnd;
  Stop.Text := '';
  try
    HaveStop := False;
    while True do
    begin
      if HaveStop then
        Token := Stop
      else if not NextToken(Parser.Lexer, Token) then
        Break;
      HaveStop := False;
      if Token.Kind = TokenKeyword then
        HandleKeyword(Parser, Token.Text, Stop, HaveStop);
      if HaveStop and (Stop.Kind <> TokenKeyword) then
        HaveStop := False;
      { The end keyword of a section is done with; only others go round. }
      if HaveStop and (Copy(Stop.Text, 1, 3) = 'end') then
        HaveStop := False;
      Parser.BeforePrevious := Parser.Previous;
      Parser.Previous := Token;
    end;
    Parser.CMap.Finish;
  except
    FreeAndNil(Parser.CMap);
    raise;
  end;
  Result := Parser.CMap;
end;

{ Predefined CMaps }

function IsSafeCMapName(const Name: string): Boolean;
var
  Index: LongInt;
begin
  Result := (Name <> '') and (Length(Name) <= 127) and (Name[1] <> '.');
  if not Result then
    Exit;
  for Index := 1 to Length(Name) do
    if not (Name[Index] in ['A'..'Z', 'a'..'z', '0'..'9', '-', '_', '.', '+']) then
      Exit(False);
end;

{ The file of a predefined CMap: CMapDirectory/Name, else
  CMapDirectory/<collection>/Name; '' if none. }
function FindCMapFile(const Name: string): string;
var
  Directory: string;
  Search: TSearchRec;
begin
  Result := '';
  Directory := IncludeTrailingPathDelimiter(CMapDirectory);
  if FileExists(Directory + Name) then
    Exit(Directory + Name);
  if FindFirst(Directory + '*', faDirectory, Search) <> 0 then
    Exit;
  try
    repeat
      if ((Search.Attr and faDirectory) <> 0) and (Search.Name <> '.') and (Search.Name <> '..') and
         FileExists(Directory + Search.Name + PathDelim + Name) then
        Exit(Directory + Search.Name + PathDelim + Name);
    until FindNext(Search) <> 0;
  finally
    FindClose(Search);
  end;
end;

function ReadCMapFile(const Path: string): TBytes;
var
  Stream: TFileStream;
  Size: Int64;
begin
  Result := nil;
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      Size := Stream.Size;
      if (Size <= 0) or (Size > MaximumCMapFileSize) then
        Exit;
      SetLength(Result, Size);
      Stream.ReadBuffer(Result[0], Size);
    finally
      Stream.Free;
    end;
  except
    Result := nil;
  end;
end;

{ A compact CMap's file: its mappings, then the CMap it uses by name. }
function LoadCompactCMap(const Data: TBytes; Depth: LongInt): TPdfCMap;
var
  Contents: TCompactCMap;
begin
  Result := nil;
  if not DecodeCompactCMap(Data, Contents) then
    Exit;
  Result := TPdfCMap.Create;
  try
    Result.LoadCompact(Contents);
    if Contents.ParentName <> '' then
      Result.UseParent(LoadSharedCMap(Contents.ParentName, Depth + 1), False);
  except
    FreeAndNil(Result);
    raise;
  end;
end;

{ A predefined CMap's file, text or compact. }
function LoadCMapFile(const Path: string; Depth: LongInt): TPdfCMap;
var
  Data: TBytes;
begin
  Data := ReadCMapFile(Path);
  if IsCompactCMap(Data) then
    Result := LoadCompactCMap(Data, Depth)
  else
    Result := ParseCMap(Data, Depth);
end;

function MakeIdentityCMap(Vertical: Boolean): TPdfCMap;
begin
  Result := TPdfCMap.Create;
  Result.FIdentity := True;
  Result.AddCodespace(#0#0, #255#255);
  Result.FWritingMode := Ord(Vertical);
  Result.Finish;
end;

{ A predefined CMap parsed once, shared, never freed while running. A
  file is read outside the lock (it may use other CMaps); when two
  threads read the same one, the first kept wins. }
function LoadSharedCMap(const Name: string; Depth: LongInt): TPdfCMap;
var
  Index: LongInt;
  Path: string;
  Loaded: TPdfCMap;
  Key: string;
begin
  Result := nil;
  if (Depth > MaximumCMapDepth) or not IsSafeCMapName(Name) then
    Exit;
  { Keyed by folder too: an absent one is remembered as absent there. }
  Key := CMapDirectory + '|' + Name;
  EnterCriticalSection(SharedLock);
  try
    for Index := 0 to SharedCount - 1 do
      if SharedCMaps[Index].Name = Key then
        Exit(SharedCMaps[Index].CMap);
  finally
    LeaveCriticalSection(SharedLock);
  end;
  if (Name = 'Identity-H') or (Name = 'Identity-V') then
    Loaded := MakeIdentityCMap(Name = 'Identity-V')
  else
  begin
    Path := FindCMapFile(Name);
    if Path = '' then
      Loaded := nil
    else
      Loaded := LoadCMapFile(Path, Depth);
  end;
  if Loaded <> nil then
    Loaded.FName := Name;
  EnterCriticalSection(SharedLock);
  try
    for Index := 0 to SharedCount - 1 do
      if SharedCMaps[Index].Name = Key then
      begin
        Loaded.Free;
        Exit(SharedCMaps[Index].CMap);
      end;
    if SharedCount = Length(SharedCMaps) then
      SetLength(SharedCMaps, 2 * SharedCount + 16);
    SharedCMaps[SharedCount].Name := Key;
    SharedCMaps[SharedCount].CMap := Loaded;
    Inc(SharedCount);
    Result := Loaded;
  finally
    LeaveCriticalSection(SharedLock);
  end;
end;

function LoadPredefinedCMap(const Name: string): TPdfCMap;
var
  Shared: TPdfCMap;
begin
  Result := nil;
  Shared := LoadSharedCMap(Name, 0);
  if Shared = nil then
    Exit;
  Result := TPdfCMap.Create;
  Result.FName := Name;
  Result.UseParent(Shared, False);
end;

function LoadCMapData(const Data: TBytes): TPdfCMap;
begin
  try
    Result := ParseCMap(Data, 0);
  except
    on EOutOfMemory do
      Result := nil;
  end;
end;

function CidToUnicodeMap(const Registry, Ordering: string): TPdfCMap;
begin
  Result := LoadSharedCMap(Registry + '-' + Ordering + '-UCS2', 0);
end;

{ Embedded CMaps }

function LoadCMapObject(Document: TPdfDocument; Value: TPdfObject; Depth: LongInt): TPdfCMap;
var
  Parent: TPdfCMap;
  Shared: TPdfCMap;
  WritingMode: TPdfObject;
begin
  Result := nil;
  if Depth > MaximumCMapDepth then
    Exit;
  if Document <> nil then
    Value := Document.Resolve(Value);
  if Value = nil then
    Exit;
  if Value.Kind = PdfName then
  begin
    Shared := LoadSharedCMap(Value.Text, Depth);
    if Shared = nil then
      Exit;
    Result := TPdfCMap.Create;
    Result.FName := Value.Text;
    Result.UseParent(Shared, False);
    Exit;
  end;
  if (Value.Kind <> PdfStream) or (Document = nil) then
    Exit;
  Result := ParseCMap(Document.StreamData(Value), Depth);
  if Result = nil then
    Exit;
  if Result.FParent = nil then
  begin
    Parent := LoadCMapObject(Document, Value.Find('UseCMap'), Depth + 1);
    Result.UseParent(Parent, True);
  end;
  WritingMode := Document.Get(Value, 'WMode');
  if (WritingMode <> nil) and WritingMode.IsNumber then
    Result.FWritingMode := Ord(WritingMode.IntegerValue = 1);
end;

function LoadCMap(Document: TPdfDocument; Value: TPdfObject): TPdfCMap;
begin
  try
    Result := LoadCMapObject(Document, Value, 0);
  except
    on EOutOfMemory do
      Result := nil;
  end;
end;

procedure FreeSharedCMaps;
var
  Index: LongInt;
begin
  for Index := 0 to SharedCount - 1 do
    SharedCMaps[Index].CMap.Free;
  SharedCMaps := nil;
  SharedCount := 0;
end;

initialization
  InitCriticalSection(SharedLock);

finalization
  FreeSharedCMaps;
  DoneCriticalSection(SharedLock);

end.
