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
  The symbol dictionary decoding procedure of JBIG2 (ITU-T T.88, 6.5):
  the symbols (character shapes) text regions draw, in height classes
  of symbols of one height, each symbol's width a step from the one
  before. A symbol's bitmap is coded on its own with the generic
  procedure, or as a refinement of one earlier symbol, or as an
  aggregate of several drawn with the text region procedure; in Huffman
  dictionaries without refinement, a height class's symbols are one
  collective bitmap, MMR coded or stored. Last come run lengths saying
  which of the input and new symbols the dictionary exports.
}
unit Pdf.Jbig2.Symbols;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.ArithmeticDecoder,
  Pdf.Jbig2.Bitmaps,
  Pdf.Jbig2.Readers,
  Pdf.Jbig2.IntegerDecoder,
  Pdf.Jbig2.Huffman,
  Pdf.Jbig2.GenericRegions,
  Pdf.Jbig2.Refinement,
  Pdf.Jbig2.TextRegions,
  Pdf.Jbig2.Mmr;

const
  MostSymbols = 1 shl 20;

type
  TJbig2SymbolDictionaryParameters = record
    Huffman: Boolean;
    RefineAggregate: Boolean;
    InputSymbols: TJbig2BitmapList;
    NewSymbolCount: Int64;
    ExportCount: Int64;
    TableHeight: TJbig2HuffmanTable;
    TableWidth: TJbig2HuffmanTable;
    TableBitmapSize: TJbig2HuffmanTable;
    TableAggregateCount: TJbig2HuffmanTable;
    Template: LongInt;
    AdaptiveX: array[0..3] of LongInt;
    AdaptiveY: array[0..3] of LongInt;
    RefinementTemplate: LongInt;
    RefinementAdaptiveX: array[0..1] of LongInt;
    RefinementAdaptiveY: array[0..1] of LongInt;
  end;

{ Decodes the dictionary coded in Data[Start..Finish); the generic and
  refinement statistics come in (zero, or retained from an earlier
  dictionary) and go out as they end. Returns the exported symbols. }
function DecodeSymbolDictionary(constref Parameters: TJbig2SymbolDictionaryParameters; Data: PByte;
  Start, Finish: SizeInt; var GenericContexts, RefinementContexts: TBytes): TJbig2BitmapList;

implementation

type
  TSymbolDecoding = record
    Decoder: TArithmeticDecoder;
    Bits: TJbig2BitReader;
    HeightContexts: TJbig2IntegerContexts;
    WidthContexts: TJbig2IntegerContexts;
    ExportContexts: TJbig2IntegerContexts;
    AggregateContexts: TJbig2IntegerContexts;
    Text: TJbig2TextContexts;
  end;

{ The height class collective bitmap of a Huffman dictionary (6.5.9). }
function DecodeCollectiveBitmap(constref Parameters: TJbig2SymbolDictionaryParameters; var Bits: TJbig2BitReader;
  Width, Height: Int64): TJbig2Bitmap;
var
  Size: Int64;
  Used: SizeInt;
  RowBytes, Row: Int64;
begin
  Size := DecodeHuffmanValue(Bits, Parameters.TableBitmapSize);
  AlignBitReader(Bits);
  if (Size < 0) or (Size > Bits.Finish - Bits.Position) then
    Jbig2Fail('collective bitmap too long');
  if Size = 0 then
  begin
    Result := NewBitmap(Width, Height);
    RowBytes := (Width + 7) div 8;
    if RowBytes * Height > Bits.Finish - Bits.Position then
      Jbig2Fail('data ends early');
    for Row := 0 to Height - 1 do
      if RowBytes > 0 then
        Move(Bits.Data[Bits.Position + Row * RowBytes], Result.Bits[Row * Result.Stride], RowBytes);
    Inc(Bits.Position, RowBytes * Height);
  end
  else
  begin
    Result := DecodeMmrBitmap(@Bits.Data[Bits.Position], Size, Width, Height, Used);
    Inc(Bits.Position, Size);
  end;
end;

function DecodeSymbolDictionary(constref Parameters: TJbig2SymbolDictionaryParameters; Data: PByte;
  Start, Finish: SizeInt; var GenericContexts, RefinementContexts: TBytes): TJbig2BitmapList;
var
  State: TSymbolDecoding;
  InputCount, NewCount, Total, Decoded, FirstInClass, Index, Run, Exported: Int64;
  ClassHeight, SymbolWidth, TotalWidth, Value, Place: Int64;
  CodeLength: LongInt;
  AllSymbols: TJbig2BitmapList;
  Widths: array of Int64;
  Generic: TJbig2GenericParameters;
  Refinement: TJbig2RefinementParameters;
  Text: TJbig2TextRegionParameters;
  Source: TJbig2TextSource;
  Symbol, Collective: TJbig2Bitmap;
  ExportFlag: Boolean;

  function NextValue(var Contexts: TJbig2IntegerContexts; constref Table: TJbig2HuffmanTable; out Number: Int64): Boolean;
  begin
    if Parameters.Huffman then
      Result := DecodeHuffman(State.Bits, Table, Number)
    else
      Result := DecodeInteger(State.Decoder, Contexts, Number);
  end;

  function NextNumber(var Contexts: TJbig2IntegerContexts; constref Table: TJbig2HuffmanTable): Int64;
  begin
    if not NextValue(Contexts, Table, Result) then
      Jbig2Fail('unexpected out-of-band value');
  end;

  { The bitmap of a symbol refined from, or aggregated of, symbols. }
  function DecodeAggregate(Width, Height: Int64): TJbig2Bitmap;
  var
    InstanceCount, SymbolId, OffsetX, OffsetY, Size: Int64;
  begin
    InstanceCount := NextNumber(State.AggregateContexts, Parameters.TableAggregateCount);
    if InstanceCount < 1 then
      Jbig2Fail('bad aggregate');
    if InstanceCount > 1 then
    begin
      Text.Width := Width;
      Text.Height := Height;
      Text.InstanceCount := InstanceCount;
      Text.SymbolCount := InputCount + Decoded;
      Exit(DecodeTextRegion(Text, Source));
    end;
    if Parameters.Huffman then
      SymbolId := ReadBits(State.Bits, Text.SymbolCodeBits)
    else
      SymbolId := DecodeId(State.Decoder, State.Text.Id);
    if (SymbolId < 0) or (SymbolId >= InputCount + Decoded) then
      Jbig2Fail('symbol ID out of range');
    OffsetX := NextNumber(State.Text.RefineX, Text.TableRefineX);
    OffsetY := NextNumber(State.Text.RefineY, Text.TableRefineY);
    if (Abs(OffsetX) > MostBitmapSide) or (Abs(OffsetY) > MostBitmapSide) then
      Jbig2Fail('bad refinement offset');
    Refinement.ReferenceOffsetX := OffsetX;
    Refinement.ReferenceOffsetY := OffsetY;
    if Parameters.Huffman then
    begin
      Size := DecodeHuffmanValue(State.Bits, Text.TableRefineSize);
      Result := DecodeHuffmanRefinement(State.Bits, Size, State.Text.Refinement, Width, Height, AllSymbols[SymbolId],
        Refinement);
    end
    else
      Result := DecodeRefinementBitmap(State.Decoder, State.Text.Refinement, Width, Height, AllSymbols[SymbolId],
        Refinement);
  end;

begin
  Result := nil;
  InputCount := Length(Parameters.InputSymbols);
  NewCount := Parameters.NewSymbolCount;
  if (NewCount < 0) or (NewCount > MostSymbols) or (InputCount + NewCount > MostSymbols) then
    Jbig2Fail('too many symbols');
  Total := InputCount + NewCount;
  State := Default(TSymbolDecoding);
  if Parameters.Huffman then
    StartBitReader(State.Bits, Data, Start, Finish)
  else
    StartArithmeticDecoder(State.Decoder, Data, Start, Finish);
  CodeLength := CeilingLog2(Total);
  StartTextContexts(State.Text, CodeLength);
  if Length(GenericContexts) <> GenericContextCount then
    GenericContexts := NewGenericContexts;
  if Length(RefinementContexts) <> RefinementContextCount then
    RefinementContexts := NewRefinementContexts;
  State.Text.Refinement := RefinementContexts;
  Source.Arithmetic := @State.Decoder;
  Source.Contexts := @State.Text;
  Source.Bits := @State.Bits;

  Generic := Default(TJbig2GenericParameters);
  Generic.Template := Parameters.Template;
  for Index := 0 to 3 do
  begin
    Generic.AdaptiveX[Index] := Parameters.AdaptiveX[Index];
    Generic.AdaptiveY[Index] := Parameters.AdaptiveY[Index];
  end;
  Refinement := Default(TJbig2RefinementParameters);
  Refinement.Template := Parameters.RefinementTemplate;
  Refinement.AdaptiveX[0] := Parameters.RefinementAdaptiveX[0];
  Refinement.AdaptiveY[0] := Parameters.RefinementAdaptiveY[0];
  Refinement.AdaptiveX[1] := Parameters.RefinementAdaptiveX[1];
  Refinement.AdaptiveY[1] := Parameters.RefinementAdaptiveY[1];

  { The text region parameters of aggregates (Table 17). }
  Text := Default(TJbig2TextRegionParameters);
  Text.Huffman := Parameters.Huffman;
  Text.Refine := True;
  Text.LogStripSize := 0;
  Text.SymbolCodeBits := CodeLength;
  if Text.SymbolCodeBits < 1 then
    Text.SymbolCodeBits := 1;
  Text.Combination := CombineOr;
  Text.ReferenceCorner := CornerTopLeft;
  Text.TableFirstS := StandardHuffmanTable(6);
  Text.TableDeltaS := StandardHuffmanTable(8);
  Text.TableDeltaT := StandardHuffmanTable(11);
  Text.TableRefineWidth := StandardHuffmanTable(15);
  Text.TableRefineHeight := StandardHuffmanTable(15);
  Text.TableRefineX := StandardHuffmanTable(15);
  Text.TableRefineY := StandardHuffmanTable(15);
  Text.TableRefineSize := StandardHuffmanTable(1);
  Text.RefinementTemplate := Parameters.RefinementTemplate;
  Text.RefinementAdaptiveX[0] := Parameters.RefinementAdaptiveX[0];
  Text.RefinementAdaptiveY[0] := Parameters.RefinementAdaptiveY[0];
  Text.RefinementAdaptiveX[1] := Parameters.RefinementAdaptiveX[1];
  Text.RefinementAdaptiveY[1] := Parameters.RefinementAdaptiveY[1];

  AllSymbols := nil;
  SetLength(AllSymbols, Total);
  for Index := 0 to InputCount - 1 do
    AllSymbols[Index] := Parameters.InputSymbols[Index];
  Text.Symbols := AllSymbols;
  Widths := nil;
  if Parameters.Huffman and not Parameters.RefineAggregate then
    SetLength(Widths, NewCount);

  ClassHeight := 0;
  Decoded := 0;
  while Decoded < NewCount do
  begin
    ClassHeight := ClassHeight + NextNumber(State.HeightContexts, Parameters.TableHeight);
    if (ClassHeight < 0) or (ClassHeight > MostBitmapSide) then
      Jbig2Fail('bad symbol height');
    SymbolWidth := 0;
    TotalWidth := 0;
    FirstInClass := Decoded;
    repeat
      ChargePixels(LeastBitmapCharge);
      if not NextValue(State.WidthContexts, Parameters.TableWidth, Value) then
        Break;
      if Decoded >= NewCount then
        Jbig2Fail('too many symbols in a height class');
      SymbolWidth := SymbolWidth + Value;
      TotalWidth := TotalWidth + SymbolWidth;
      if (SymbolWidth < 0) or (SymbolWidth > MostBitmapSide) or (TotalWidth > MostBitmapSide) then
        Jbig2Fail('bad symbol width');
      if Parameters.Huffman and not Parameters.RefineAggregate then
        Widths[Decoded] := SymbolWidth
      else
      begin
        if not Parameters.RefineAggregate then
        begin
          if Parameters.Huffman then
            Jbig2Fail('generic symbols need arithmetic coding');
          Symbol := DecodeGenericBitmap(State.Decoder, GenericContexts, SymbolWidth, ClassHeight, Generic);
        end
        else
          Symbol := DecodeAggregate(SymbolWidth, ClassHeight);
        AllSymbols[InputCount + Decoded] := Symbol;
      end;
      Inc(Decoded);
    until False;
    if Parameters.Huffman and not Parameters.RefineAggregate then
    begin
      Collective := DecodeCollectiveBitmap(Parameters, State.Bits, TotalWidth, ClassHeight);
      Place := 0;
      for Index := FirstInClass to Decoded - 1 do
      begin
        AllSymbols[InputCount + Index] := ExtractBitmap(Collective, Place, 0, Widths[Index], ClassHeight);
        Place := Place + Widths[Index];
      end;
    end;
  end;

  { The exported symbols (6.5.10). }
  SetLength(Result, Total);
  Exported := 0;
  Index := 0;
  ExportFlag := False;
  while Index < Total do
  begin
    ChargePixels(LeastBitmapCharge);
    if Parameters.Huffman then
      Run := DecodeHuffmanValue(State.Bits, StandardHuffmanTable(1))
    else
      Run := DecodeIntegerValue(State.Decoder, State.ExportContexts);
    if (Run < 0) or (Run > Total - Index) then
      Jbig2Fail('bad export run');
    if ExportFlag then
      while Run > 0 do
      begin
        Result[Exported] := AllSymbols[Index];
        Inc(Exported);
        Inc(Index);
        Dec(Run);
      end
    else
      Inc(Index, Run);
    ExportFlag := not ExportFlag;
  end;
  SetLength(Result, Exported);
  RefinementContexts := State.Text.Refinement;
end;

end.
