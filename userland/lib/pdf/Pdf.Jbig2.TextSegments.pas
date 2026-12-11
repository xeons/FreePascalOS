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
  Decoding JBIG2 symbol dictionary and text region segments (ITU-T T.88,
  7.4.2 and 7.4.3): their data headers, the symbols they take from the
  dictionaries they refer to, the Huffman tables they select (standard
  ones, or the code table segments they refer to, in order), and the
  run-length coded symbol ID table of a Huffman text region.
}
unit Pdf.Jbig2.TextSegments;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Jbig2.Document;

procedure DecodeSymbolDictionarySegment(Document: TJbig2Document; Index: LongInt);
procedure DecodeTextRegionSegment(Document: TJbig2Document; Index: LongInt);

implementation

uses
  Pdf.ArithmeticDecoder,
  Pdf.Jbig2.Bitmaps,
  Pdf.Jbig2.Readers,
  Pdf.Jbig2.Segments,
  Pdf.Jbig2.Huffman,
  Pdf.Jbig2.IntegerDecoder,
  Pdf.Jbig2.Symbols,
  Pdf.Jbig2.TextRegions,
  Pdf.Jbig2.Regions;

type
  { The symbols and code tables of the segments a segment refers to. }
  TReferredData = record
    Symbols: TJbig2BitmapList;
    Tables: array of TJbig2HuffmanTable;
    NextTable: LongInt;
    LastDictionary: PJbig2Segment;
  end;

function GatherReferred(Document: TJbig2Document; Segment: PJbig2Segment): TReferredData;
var
  Place, Count, Index: LongInt;
  Referred: PJbig2Segment;
begin
  Result := Default(TReferredData);
  Count := 0;
  for Place := 0 to High(Segment^.ReferredTo) do
  begin
    Referred := Document.FindSegment(Segment^.ReferredTo[Place]);
    if Referred = nil then
      Continue;
    if Referred^.HasSymbols then
    begin
      if Count + Length(Referred^.Symbols) > MostSymbols then
        Jbig2Fail('too many symbols');
      SetLength(Result.Symbols, Count + Length(Referred^.Symbols));
      for Index := 0 to High(Referred^.Symbols) do
        Result.Symbols[Count + Index] := Referred^.Symbols[Index];
      Inc(Count, Length(Referred^.Symbols));
      Result.LastDictionary := Referred;
    end;
    if Referred^.HasTable then
    begin
      SetLength(Result.Tables, Length(Result.Tables) + 1);
      Result.Tables[High(Result.Tables)] := Referred^.Table;
    end;
  end;
end;

function NextCustomTable(var Referred: TReferredData): TJbig2HuffmanTable;
begin
  if Referred.NextTable > High(Referred.Tables) then
    Jbig2Fail('missing code table');
  Result := Referred.Tables[Referred.NextTable];
  Inc(Referred.NextTable);
end;

{ The table of a selection field: Choices[Selection] is a standard
  table's number, 0 meaning a custom table, -1 not allowed. }
function SelectTable(var Referred: TReferredData; Selection: LongInt; const Choices: array of LongInt): TJbig2HuffmanTable;
begin
  if (Selection < 0) or (Selection > High(Choices)) or (Choices[Selection] < 0) then
    Jbig2Fail('bad table selection');
  if Choices[Selection] = 0 then
    Result := NextCustomTable(Referred)
  else
    Result := StandardHuffmanTable(Choices[Selection]);
end;

procedure DecodeSymbolDictionarySegment(Document: TJbig2Document; Index: LongInt);
var
  Segment: PJbig2Segment;
  Reader: TJbig2Reader;
  Flags: LongWord;
  Parameters: TJbig2SymbolDictionaryParameters;
  Referred: TReferredData;
  Pair: LongInt;
  GenericContexts, RefinementContexts: TBytes;
begin
  Segment := Document.SegmentAt(Index);
  StartReader(Reader, Segment^.Data, Segment^.DataStart, Segment^.DataFinish);
  Flags := ReadWord(Reader);
  Parameters := Default(TJbig2SymbolDictionaryParameters);
  Parameters.Huffman := (Flags and 1) <> 0;
  Parameters.RefineAggregate := (Flags and 2) <> 0;
  Parameters.Template := (Flags shr 10) and 3;
  Parameters.RefinementTemplate := (Flags shr 12) and 1;
  if not Parameters.Huffman then
    for Pair := 0 to 3 do
      if (Pair = 0) or (Parameters.Template = 0) then
      begin
        Parameters.AdaptiveX[Pair] := ReadSignedByte(Reader);
        Parameters.AdaptiveY[Pair] := ReadSignedByte(Reader);
      end;
  if Parameters.RefineAggregate and (Parameters.RefinementTemplate = 0) then
    for Pair := 0 to 1 do
    begin
      Parameters.RefinementAdaptiveX[Pair] := ReadSignedByte(Reader);
      Parameters.RefinementAdaptiveY[Pair] := ReadSignedByte(Reader);
    end;
  Parameters.ExportCount := ReadLongWord(Reader);
  Parameters.NewSymbolCount := ReadLongWord(Reader);
  Referred := GatherReferred(Document, Segment);
  Parameters.InputSymbols := Referred.Symbols;
  if Parameters.Huffman then
  begin
    Parameters.TableHeight := SelectTable(Referred, (Flags shr 2) and 3, [4, 5, -1, 0]);
    Parameters.TableWidth := SelectTable(Referred, (Flags shr 4) and 3, [2, 3, -1, 0]);
    Parameters.TableBitmapSize := SelectTable(Referred, (Flags shr 6) and 1, [1, 0]);
    Parameters.TableAggregateCount := SelectTable(Referred, (Flags shr 7) and 1, [1, 0]);
  end;
  GenericContexts := nil;
  RefinementContexts := nil;
  { Statistics retained by the last dictionary referred to. }
  if ((Flags and $100) <> 0) and (Referred.LastDictionary <> nil) then
  begin
    GenericContexts := Copy(Referred.LastDictionary^.GenericContexts);
    RefinementContexts := Copy(Referred.LastDictionary^.RefinementContexts);
  end;
  Segment^.Symbols := DecodeSymbolDictionary(Parameters, Segment^.Data, Reader.Position, Segment^.DataFinish,
    GenericContexts, RefinementContexts);
  Segment^.HasSymbols := True;
  if (Flags and $200) <> 0 then
  begin
    Segment^.GenericContexts := GenericContexts;
    Segment^.RefinementContexts := RefinementContexts;
  end;
end;

{ The symbol ID Huffman table of a text region (7.4.3.1.7). }
function DecodeSymbolCodes(var Bits: TJbig2BitReader; SymbolCount: LongInt): TJbig2HuffmanTable;
var
  RunCodes: TJbig2HuffmanTable;
  Lengths: array of LongInt;
  Index, Filled, Repeats, Value: LongInt;
  Code: Int64;
begin
  RunCodes := Default(TJbig2HuffmanTable);
  SetLength(RunCodes.Lines, 35);
  for Index := 0 to 34 do
  begin
    RunCodes.Lines[Index].PrefixLength := ReadBits(Bits, 4);
    RunCodes.Lines[Index].RangeLow := Index;
  end;
  PrepareHuffmanTable(RunCodes);
  Lengths := nil;
  SetLength(Lengths, SymbolCount);
  Filled := 0;
  while Filled < SymbolCount do
  begin
    Code := DecodeHuffmanValue(Bits, RunCodes);
    if Code < 32 then
    begin
      Lengths[Filled] := Code;
      Inc(Filled);
      Continue;
    end;
    case Code of
      32:
        begin
          if Filled = 0 then
            Jbig2Fail('bad symbol code lengths');
          Value := Lengths[Filled - 1];
          Repeats := ReadBits(Bits, 2) + 3;
        end;
      33:
        begin
          Value := 0;
          Repeats := ReadBits(Bits, 3) + 3;
        end;
    else
      begin
        Value := 0;
        Repeats := ReadBits(Bits, 7) + 11;
      end;
    end;
    if Repeats > SymbolCount - Filled then
      Jbig2Fail('bad symbol code lengths');
    while Repeats > 0 do
    begin
      Lengths[Filled] := Value;
      Inc(Filled);
      Dec(Repeats);
    end;
  end;
  AlignBitReader(Bits);
  Result := Default(TJbig2HuffmanTable);
  SetLength(Result.Lines, SymbolCount);
  for Index := 0 to SymbolCount - 1 do
  begin
    Result.Lines[Index].PrefixLength := Lengths[Index];
    Result.Lines[Index].RangeLow := Index;
  end;
  PrepareHuffmanTable(Result);
end;

procedure DecodeTextRegionSegment(Document: TJbig2Document; Index: LongInt);
var
  Segment: PJbig2Segment;
  Reader: TJbig2Reader;
  Info: TJbig2RegionInfo;
  Flags, HuffmanFlags: LongWord;
  Parameters: TJbig2TextRegionParameters;
  Referred: TReferredData;
  Offset: LongInt;
  Decoder: TArithmeticDecoder;
  Bits: TJbig2BitReader;
  Contexts: TJbig2TextContexts;
  Source: TJbig2TextSource;
  Region: TJbig2Bitmap;
  Pair: LongInt;
begin
  Segment := Document.SegmentAt(Index);
  StartReader(Reader, Segment^.Data, Segment^.DataStart, Segment^.DataFinish);
  Info := ReadCheckedRegionInfo(Reader);
  if Info.Height = UnknownLength then
    Jbig2Fail('text region of unknown height');
  Segment^.RegionInfo := Info;
  Flags := ReadWord(Reader);
  Parameters := Default(TJbig2TextRegionParameters);
  Parameters.Width := Info.Width;
  Parameters.Height := VisibleHeight(Document, Segment^.Kind = SegmentIntermediateText, Info, Info.Height);
  Parameters.Huffman := (Flags and 1) <> 0;
  Parameters.Refine := (Flags and 2) <> 0;
  Parameters.LogStripSize := (Flags shr 2) and 3;
  Parameters.ReferenceCorner := (Flags shr 4) and 3;
  Parameters.Transposed := (Flags and $40) <> 0;
  Parameters.Combination := CombinationOf((Flags shr 7) and 3);
  Parameters.DefaultPixel := (Flags shr 9) and 1;
  Offset := (Flags shr 10) and $1F;
  if Offset >= 16 then
    Offset := Offset - 32;
  Parameters.DeltaSOffset := Offset;
  Parameters.RefinementTemplate := (Flags shr 15) and 1;
  Parameters.SymbolCodeBits := -1;
  HuffmanFlags := 0;
  if Parameters.Huffman then
    HuffmanFlags := ReadWord(Reader);
  if Parameters.Refine and (Parameters.RefinementTemplate = 0) then
    for Pair := 0 to 1 do
    begin
      Parameters.RefinementAdaptiveX[Pair] := ReadSignedByte(Reader);
      Parameters.RefinementAdaptiveY[Pair] := ReadSignedByte(Reader);
    end;
  Parameters.InstanceCount := ReadLongWord(Reader);
  Referred := GatherReferred(Document, Segment);
  Parameters.Symbols := Referred.Symbols;
  Parameters.SymbolCount := Length(Referred.Symbols);
  StartTextContexts(Contexts, CeilingLog2(Parameters.SymbolCount));
  Source.Arithmetic := @Decoder;
  Source.Contexts := @Contexts;
  Source.Bits := @Bits;
  if Parameters.Huffman then
  begin
    Parameters.TableFirstS := SelectTable(Referred, HuffmanFlags and 3, [6, 7, -1, 0]);
    Parameters.TableDeltaS := SelectTable(Referred, (HuffmanFlags shr 2) and 3, [8, 9, 10, 0]);
    Parameters.TableDeltaT := SelectTable(Referred, (HuffmanFlags shr 4) and 3, [11, 12, 13, 0]);
    Parameters.TableRefineWidth := SelectTable(Referred, (HuffmanFlags shr 6) and 3, [14, 15, -1, 0]);
    Parameters.TableRefineHeight := SelectTable(Referred, (HuffmanFlags shr 8) and 3, [14, 15, -1, 0]);
    Parameters.TableRefineX := SelectTable(Referred, (HuffmanFlags shr 10) and 3, [14, 15, -1, 0]);
    Parameters.TableRefineY := SelectTable(Referred, (HuffmanFlags shr 12) and 3, [14, 15, -1, 0]);
    Parameters.TableRefineSize := SelectTable(Referred, (HuffmanFlags shr 14) and 1, [1, 0]);
    StartBitReader(Bits, Segment^.Data, Reader.Position, Segment^.DataFinish);
    Parameters.SymbolCodes := DecodeSymbolCodes(Bits, Parameters.SymbolCount);
  end
  else
    StartArithmeticDecoder(Decoder, Segment^.Data, Reader.Position, Segment^.DataFinish);
  Region := DecodeTextRegion(Parameters, Source);
  FinishRegion(Document, Index, Segment^.Kind = SegmentIntermediateText, Region);
end;

end.
