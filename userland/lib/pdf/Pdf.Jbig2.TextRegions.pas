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
  The text region decoding procedure of JBIG2 (ITU-T T.88, 6.4): a
  bitmap drawn from symbol instances, each a symbol of the dictionaries
  (perhaps refined) at a place given by its strip (T), its offset from
  the instance before it in the strip (S) and the corner of the symbol
  the place refers to. TRANSPOSED swaps the roles of X and Y.

  The values come from the integer arithmetic decoder (IADT, IAFS, ...)
  or from Huffman tables; a refined instance's bitmap from the generic
  refinement procedure, in Huffman text regions over its own run of
  bytes. Symbol dictionaries decode aggregate symbols with this
  procedure too.
}
unit Pdf.Jbig2.TextRegions;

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
  Pdf.Jbig2.Refinement;

const
  CornerBottomLeft = 0;
  CornerTopLeft = 1;
  CornerBottomRight = 2;
  CornerTopRight = 3;

type
  TJbig2TextRegionParameters = record
    Huffman: Boolean;
    Refine: Boolean;
    Width: LongInt;
    Height: LongInt;
    InstanceCount: Int64;
    LogStripSize: LongInt;
    Symbols: TJbig2BitmapList;
    { How many of Symbols may be used (the rest are not decoded yet). }
    SymbolCount: Int64;
    { Huffman: symbol IDs are SymbolCodeBits bits if that is 0 or more,
      else codes of SymbolCodes. }
    SymbolCodes: TJbig2HuffmanTable;
    SymbolCodeBits: LongInt;
    DefaultPixel: LongInt;
    Combination: TJbig2Combination;
    Transposed: Boolean;
    ReferenceCorner: LongInt;
    DeltaSOffset: LongInt;
    TableFirstS: TJbig2HuffmanTable;
    TableDeltaS: TJbig2HuffmanTable;
    TableDeltaT: TJbig2HuffmanTable;
    TableRefineWidth: TJbig2HuffmanTable;
    TableRefineHeight: TJbig2HuffmanTable;
    TableRefineX: TJbig2HuffmanTable;
    TableRefineY: TJbig2HuffmanTable;
    TableRefineSize: TJbig2HuffmanTable;
    RefinementTemplate: LongInt;
    RefinementAdaptiveX: array[0..1] of LongInt;
    RefinementAdaptiveY: array[0..1] of LongInt;
  end;

  { The statistics of an arithmetic text region (or of the aggregate
    symbols of a symbol dictionary). }
  TJbig2TextContexts = record
    DeltaT: TJbig2IntegerContexts;
    FirstS: TJbig2IntegerContexts;
    DeltaS: TJbig2IntegerContexts;
    InstanceT: TJbig2IntegerContexts;
    RefineFlag: TJbig2IntegerContexts;
    RefineWidth: TJbig2IntegerContexts;
    RefineHeight: TJbig2IntegerContexts;
    RefineX: TJbig2IntegerContexts;
    RefineY: TJbig2IntegerContexts;
    Id: TJbig2IdContexts;
    Refinement: TBytes;
  end;

  { Where the coded values come from: the arithmetic decoder and its
    contexts, or the bits (Huffman), whose bytes refinements also use. }
  TJbig2TextSource = record
    Arithmetic: ^TArithmeticDecoder;
    Contexts: ^TJbig2TextContexts;
    Bits: ^TJbig2BitReader;
  end;

procedure StartTextContexts(out Contexts: TJbig2TextContexts; SymbolCodeLength: LongInt);
function DecodeTextRegion(constref Parameters: TJbig2TextRegionParameters; var Source: TJbig2TextSource): TJbig2Bitmap;
{ The refinement of Symbol in a Huffman coded stream: the data size,
  then that many bytes of arithmetic coded refinement, from the next
  whole byte; Reader ends past them. }
function DecodeHuffmanRefinement(var Reader: TJbig2BitReader; Size: Int64; var Contexts: TBytes; Width, Height: LongInt;
  constref Symbol: TJbig2Bitmap; constref Refinement: TJbig2RefinementParameters): TJbig2Bitmap;

implementation

const
  { What decoding one instance costs at least, in pixels of budget. }
  InstanceCharge = 64;

procedure StartTextContexts(out Contexts: TJbig2TextContexts; SymbolCodeLength: LongInt);
begin
  ClearIntegerContexts(Contexts.DeltaT);
  ClearIntegerContexts(Contexts.FirstS);
  ClearIntegerContexts(Contexts.DeltaS);
  ClearIntegerContexts(Contexts.InstanceT);
  ClearIntegerContexts(Contexts.RefineFlag);
  ClearIntegerContexts(Contexts.RefineWidth);
  ClearIntegerContexts(Contexts.RefineHeight);
  ClearIntegerContexts(Contexts.RefineX);
  ClearIntegerContexts(Contexts.RefineY);
  StartIdContexts(Contexts.Id, SymbolCodeLength);
  Contexts.Refinement := NewRefinementContexts;
end;

function DecodeHuffmanRefinement(var Reader: TJbig2BitReader; Size: Int64; var Contexts: TBytes; Width, Height: LongInt;
  constref Symbol: TJbig2Bitmap; constref Refinement: TJbig2RefinementParameters): TJbig2Bitmap;
var
  Decoder: TArithmeticDecoder;
  Start: SizeInt;
begin
  AlignBitReader(Reader);
  Start := Reader.Position;
  if (Size < 0) or (Size > Reader.Finish - Start) then
    Jbig2Fail('refinement data too long');
  StartArithmeticDecoder(Decoder, Reader.Data, Start, Start + Size);
  Result := DecodeRefinementBitmap(Decoder, Contexts, Width, Height, Symbol, Refinement);
  Reader.Position := Start + Size;
  Reader.Bit := 0;
end;

function DecodeTextRegion(constref Parameters: TJbig2TextRegionParameters; var Source: TJbig2TextSource): TJbig2Bitmap;
var
  Region: TJbig2Bitmap;
  StripT, FirstS, CurrentS, Value, InstanceT, Instances: Int64;
  StripSize: LongInt;
  FirstInStrip: Boolean;
  SymbolId: Int64;
  Refined: Boolean;
  Instance: TJbig2Bitmap;
  RefineWidth, RefineHeight, RefineX, RefineY, RefineSize: Int64;
  Refinement: TJbig2RefinementParameters;
  Corner: LongInt;
  InstanceWidth, InstanceHeight, PlaceX, PlaceY: Int64;

  function Decoded(var Contexts: TJbig2IntegerContexts; constref Table: TJbig2HuffmanTable; out Number: Int64): Boolean;
  begin
    if Parameters.Huffman then
      Result := DecodeHuffman(Source.Bits^, Table, Number)
    else
      Result := DecodeInteger(Source.Arithmetic^, Contexts, Number);
  end;

  function DecodedValue(var Contexts: TJbig2IntegerContexts; constref Table: TJbig2HuffmanTable): Int64;
  begin
    if not Decoded(Contexts, Table, Result) then
      Jbig2Fail('unexpected out-of-band value');
  end;

begin
  if (Parameters.LogStripSize < 0) or (Parameters.LogStripSize > 3) then
    Jbig2Fail('bad strip size');
  if (Parameters.InstanceCount < 0) then
    Jbig2Fail('bad instance count');
  StripSize := 1 shl Parameters.LogStripSize;
  Corner := Parameters.ReferenceCorner;
  Region := NewBitmap(Parameters.Width, Parameters.Height, Parameters.DefaultPixel);
  Refinement := Default(TJbig2RefinementParameters);
  Refinement.Template := Parameters.RefinementTemplate;
  Refinement.AdaptiveX[0] := Parameters.RefinementAdaptiveX[0];
  Refinement.AdaptiveY[0] := Parameters.RefinementAdaptiveY[0];
  Refinement.AdaptiveX[1] := Parameters.RefinementAdaptiveX[1];
  Refinement.AdaptiveY[1] := Parameters.RefinementAdaptiveY[1];
  StripT := -DecodedValue(Source.Contexts^.DeltaT, Parameters.TableDeltaT) * StripSize;
  FirstS := 0;
  CurrentS := 0;
  Instances := 0;
  while Instances < Parameters.InstanceCount do
  begin
    StripT := StripT + DecodedValue(Source.Contexts^.DeltaT, Parameters.TableDeltaT) * StripSize;
    FirstInStrip := True;
    repeat
      ChargePixels(InstanceCharge);
      if FirstInStrip then
      begin
        FirstS := FirstS + DecodedValue(Source.Contexts^.FirstS, Parameters.TableFirstS);
        CurrentS := FirstS;
        FirstInStrip := False;
      end
      else
      begin
        if not Decoded(Source.Contexts^.DeltaS, Parameters.TableDeltaS, Value) then
          Break;
        CurrentS := CurrentS + Value + Parameters.DeltaSOffset;
      end;
      if Instances >= Parameters.InstanceCount then
        Break;
      if StripSize = 1 then
        InstanceT := 0
      else if Parameters.Huffman then
        InstanceT := ReadBits(Source.Bits^, Parameters.LogStripSize)
      else
        InstanceT := DecodeIntegerValue(Source.Arithmetic^, Source.Contexts^.InstanceT);
      InstanceT := StripT + InstanceT;
      if not Parameters.Huffman then
        SymbolId := DecodeId(Source.Arithmetic^, Source.Contexts^.Id)
      else if Parameters.SymbolCodeBits >= 0 then
        SymbolId := ReadBits(Source.Bits^, Parameters.SymbolCodeBits)
      else
        SymbolId := DecodeHuffmanValue(Source.Bits^, Parameters.SymbolCodes);
      if (SymbolId < 0) or (SymbolId >= Length(Parameters.Symbols)) or (SymbolId >= Parameters.SymbolCount) then
        Jbig2Fail('symbol ID out of range');
      Refined := False;
      if Parameters.Refine then
      begin
        if Parameters.Huffman then
          Refined := ReadBit(Source.Bits^) <> 0
        else
          Refined := DecodeIntegerValue(Source.Arithmetic^, Source.Contexts^.RefineFlag) <> 0;
      end;
      if Refined then
      begin
        RefineWidth := DecodedValue(Source.Contexts^.RefineWidth, Parameters.TableRefineWidth);
        RefineHeight := DecodedValue(Source.Contexts^.RefineHeight, Parameters.TableRefineHeight);
        RefineX := DecodedValue(Source.Contexts^.RefineX, Parameters.TableRefineX);
        RefineY := DecodedValue(Source.Contexts^.RefineY, Parameters.TableRefineY);
        if (Abs(RefineWidth) > MostBitmapSide) or (Abs(RefineHeight) > MostBitmapSide) or
          (Abs(RefineX) > MostBitmapSide) or (Abs(RefineY) > MostBitmapSide) then
          Jbig2Fail('bad refinement');
        Instance := Parameters.Symbols[SymbolId];
        Refinement.ReferenceOffsetX := SarInt64(RefineWidth, 1) + RefineX;
        Refinement.ReferenceOffsetY := SarInt64(RefineHeight, 1) + RefineY;
        if Parameters.Huffman then
        begin
          RefineSize := DecodeHuffmanValue(Source.Bits^, Parameters.TableRefineSize);
          Instance := DecodeHuffmanRefinement(Source.Bits^, RefineSize, Source.Contexts^.Refinement,
            Instance.Width + RefineWidth, Instance.Height + RefineHeight, Instance, Refinement);
        end
        else
          Instance := DecodeRefinementBitmap(Source.Arithmetic^, Source.Contexts^.Refinement,
            Instance.Width + RefineWidth, Instance.Height + RefineHeight, Instance, Refinement);
      end
      else
        Instance := Parameters.Symbols[SymbolId];
      InstanceWidth := Instance.Width;
      InstanceHeight := Instance.Height;
      if not Parameters.Transposed and ((Corner = CornerTopRight) or (Corner = CornerBottomRight)) then
        CurrentS := CurrentS + InstanceWidth - 1
      else if Parameters.Transposed and ((Corner = CornerBottomLeft) or (Corner = CornerBottomRight)) then
        CurrentS := CurrentS + InstanceHeight - 1;
      if not Parameters.Transposed then
      begin
        PlaceX := CurrentS;
        PlaceY := InstanceT;
      end
      else
      begin
        PlaceX := InstanceT;
        PlaceY := CurrentS;
      end;
      if (Corner = CornerTopRight) or (Corner = CornerBottomRight) then
        PlaceX := PlaceX - InstanceWidth + 1;
      if (Corner = CornerBottomLeft) or (Corner = CornerBottomRight) then
        PlaceY := PlaceY - InstanceHeight + 1;
      ChargePixels(InstanceWidth * InstanceHeight);
      ComposeBitmap(Region, Instance, PlaceX, PlaceY, Parameters.Combination);
      if not Parameters.Transposed and ((Corner = CornerTopLeft) or (Corner = CornerBottomLeft)) then
        CurrentS := CurrentS + InstanceWidth - 1
      else if Parameters.Transposed and ((Corner = CornerTopLeft) or (Corner = CornerTopRight)) then
        CurrentS := CurrentS + InstanceHeight - 1;
      Inc(Instances);
      { Keep the coordinates where the arithmetic cannot overflow. }
      if (Abs(CurrentS) > (Int64(1) shl 40)) or (Abs(StripT) > (Int64(1) shl 40)) or (Abs(FirstS) > (Int64(1) shl 40)) then
        Jbig2Fail('coordinates out of range');
    until False;
  end;
  Result := Region;
end;

end.
