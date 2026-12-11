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
  Reads the JPEG 2000 marker segments that set coding parameters (T.800
  A.6 and A.9): COD, COC, QCD, QCC, RGN and POC, for the main header or
  a tile. A COC beats a COD at the same level and a tile's markers beat
  the main header's, so each component remembers whether a COC set it.
  Also the bounds-checked big-endian reader the marker units share.
}
unit Pdf.Jpx.Parameters;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Pdf.Jpx.Types;

type
  TJpxReader = record
    Data: PByte;
    Position: SizeInt;
    Finish: SizeInt;
  end;

procedure StartReader(out Reader: TJpxReader; Data: PByte; Start, Finish: SizeInt);
function ReadByte(var Reader: TJpxReader): LongWord;
function ReadWord(var Reader: TJpxReader): LongWord;
function ReadLong(var Reader: TJpxReader): LongWord;
function BytesLeft(const Reader: TJpxReader): SizeInt; inline;

{ Starts the main header's parameters for ComponentCount components. }
procedure InitParameters(out Parameters: TJpxParameters; ComponentCount: LongInt);
{ A tile's parameters start as the main header's, COC/QCC marks cleared. }
procedure CopyParameters(const Main: TJpxParameters; out Tile: TJpxParameters);
{ Applies one marker segment (the body after its length field). }
procedure ApplyParameterMarker(var Parameters: TJpxParameters; const Codestream: TJpxCodestream;
  Marker: Word; Offset, Length: SizeInt; InTile: Boolean);

const
  MarkerCodingStyle = $FF52;
  MarkerComponentCodingStyle = $FF53;
  MarkerRegionOfInterest = $FF5E;
  MarkerQuantization = $FF5C;
  MarkerComponentQuantization = $FF5D;
  MarkerProgressionChange = $FF5F;

implementation

procedure StartReader(out Reader: TJpxReader; Data: PByte; Start, Finish: SizeInt);
begin
  Reader.Data := Data;
  Reader.Position := Start;
  Reader.Finish := Finish;
end;

function ReadByte(var Reader: TJpxReader): LongWord;
begin
  if (Reader.Position < 0) or (Reader.Position >= Reader.Finish) then
    JpxFail('JPEG 2000 marker segment ends early');
  Result := Reader.Data[Reader.Position];
  Inc(Reader.Position);
end;

function ReadWord(var Reader: TJpxReader): LongWord;
begin
  Result := ReadByte(Reader) shl 8;
  Result := Result or ReadByte(Reader);
end;

function ReadLong(var Reader: TJpxReader): LongWord;
begin
  Result := ReadWord(Reader) shl 16;
  Result := Result or ReadWord(Reader);
end;

function BytesLeft(const Reader: TJpxReader): SizeInt;
begin
  Result := Reader.Finish - Reader.Position;
end;

procedure InitParameters(out Parameters: TJpxParameters; ComponentCount: LongInt);
var
  Index: LongInt;
begin
  Parameters := Default(TJpxParameters);
  Parameters.LayerCount := 1;
  SetLength(Parameters.CodingStyles, ComponentCount);
  SetLength(Parameters.Quantizations, ComponentCount);
  SetLength(Parameters.RegionShifts, ComponentCount);
  for Index := 0 to ComponentCount - 1 do
  begin
    Parameters.CodingStyles[Index] := Default(TJpxCodingStyle);
    Parameters.Quantizations[Index] := Default(TJpxQuantization);
    Parameters.RegionShifts[Index] := 0;
  end;
end;

procedure CopyParameters(const Main: TJpxParameters; out Tile: TJpxParameters);
var
  Index: LongInt;
begin
  Tile := Main;
  Tile.CodingStyles := Copy(Main.CodingStyles);
  Tile.Quantizations := Copy(Main.Quantizations);
  Tile.RegionShifts := Copy(Main.RegionShifts);
  Tile.ProgressionChanges := Copy(Main.ProgressionChanges);
  Tile.ProgressionChangesFromTile := False;
  for Index := 0 to High(Tile.CodingStyles) do
    Tile.CodingStyles[Index].FromComponentMarker := False;
  for Index := 0 to High(Tile.Quantizations) do
    Tile.Quantizations[Index].FromComponentMarker := False;
end;

function ReadComponentIndex(var Reader: TJpxReader; const Codestream: TJpxCodestream): LongInt;
begin
  if Codestream.ComponentCount < 257 then
    Result := ReadByte(Reader)
  else
    Result := ReadWord(Reader);
  if Result >= Codestream.ComponentCount then
    JpxFail('JPEG 2000 component index out of range');
end;

{ SPcod / SPcoc: decomposition levels, code-block size and style, wavelet,
  precinct sizes. }
procedure ReadStyleParameters(var Reader: TJpxReader; var Style: TJpxCodingStyle; PrecinctsDefined: Boolean);
var
  Level, Value: LongInt;
begin
  Style.DecompositionLevels := ReadByte(Reader);
  if Style.DecompositionLevels > JpxMaxDecompositionLevels then
    JpxFail('JPEG 2000 has too many decomposition levels');
  Style.CodeBlockWidthExponent := ReadByte(Reader) + 2;
  Style.CodeBlockHeightExponent := ReadByte(Reader) + 2;
  if (Style.CodeBlockWidthExponent > 10) or (Style.CodeBlockHeightExponent > 10) or
    (Style.CodeBlockWidthExponent + Style.CodeBlockHeightExponent > 12) then
    JpxFail('JPEG 2000 code-block size out of range');
  Style.CodeBlockStyle := ReadByte(Reader);
  Style.Reversible := ReadByte(Reader) = 1;
  for Level := 0 to Style.DecompositionLevels do
  begin
    if PrecinctsDefined then
    begin
      Value := ReadByte(Reader);
      Style.PrecinctWidthExponents[Level] := Value and $0F;
      Style.PrecinctHeightExponents[Level] := Value shr 4;
      { Only the lowest resolution may have one-sample precincts. }
      if Level > 0 then
      begin
        if Style.PrecinctWidthExponents[Level] = 0 then
          Style.PrecinctWidthExponents[Level] := 1;
        if Style.PrecinctHeightExponents[Level] = 0 then
          Style.PrecinctHeightExponents[Level] := 1;
      end;
    end
    else
    begin
      Style.PrecinctWidthExponents[Level] := 15;
      Style.PrecinctHeightExponents[Level] := 15;
    end;
  end;
  Style.Defined := True;
end;

procedure ApplyCodingStyle(var Parameters: TJpxParameters; var Reader: TJpxReader);
var
  Flags, Index: LongInt;
  Style: TJpxCodingStyle;
begin
  Flags := ReadByte(Reader);
  Parameters.ProgressionOrder := ReadByte(Reader);
  if Parameters.ProgressionOrder > 4 then
    JpxFail('JPEG 2000 progression order unknown');
  Parameters.LayerCount := ReadWord(Reader);
  if Parameters.LayerCount = 0 then
    JpxFail('JPEG 2000 has no quality layers');
  Parameters.MultipleComponentTransform := ReadByte(Reader) <> 0;
  Parameters.UseStartOfPacketMarkers := (Flags and 2) <> 0;
  Parameters.UseEndOfPacketHeaderMarkers := (Flags and 4) <> 0;
  Style := Default(TJpxCodingStyle);
  ReadStyleParameters(Reader, Style, (Flags and 1) <> 0);
  Parameters.CodingStyleDefined := True;
  for Index := 0 to High(Parameters.CodingStyles) do
    if not Parameters.CodingStyles[Index].FromComponentMarker then
      Parameters.CodingStyles[Index] := Style;
end;

procedure ApplyComponentCodingStyle(var Parameters: TJpxParameters; const Codestream: TJpxCodestream;
  var Reader: TJpxReader);
var
  Component, Flags: LongInt;
  Style: TJpxCodingStyle;
begin
  Component := ReadComponentIndex(Reader, Codestream);
  Flags := ReadByte(Reader);
  Style := Default(TJpxCodingStyle);
  ReadStyleParameters(Reader, Style, (Flags and 1) <> 0);
  Style.FromComponentMarker := True;
  Parameters.CodingStyles[Component] := Style;
end;

procedure ReadQuantization(var Reader: TJpxReader; var Quantization: TJpxQuantization);
var
  Value, Count: LongInt;
begin
  Value := ReadByte(Reader);
  Quantization.Style := Value and $1F;
  Quantization.GuardBits := Value shr 5;
  Count := 0;
  case Quantization.Style of
    0:
      while (BytesLeft(Reader) > 0) and (Count < JpxMaxQuantizationSteps) do
      begin
        Quantization.Exponents[Count] := ReadByte(Reader) shr 3;
        Quantization.Mantissas[Count] := 0;
        Inc(Count);
      end;
    1, 2:
      while (BytesLeft(Reader) >= 2) and (Count < JpxMaxQuantizationSteps) do
      begin
        Value := ReadWord(Reader);
        Quantization.Exponents[Count] := Value shr 11;
        Quantization.Mantissas[Count] := Value and $7FF;
        Inc(Count);
        if Quantization.Style = 1 then
          Break;
      end;
  else
    JpxFail('JPEG 2000 quantization style unknown');
  end;
  if Count = 0 then
    JpxFail('JPEG 2000 quantization has no step sizes');
  Quantization.StepCount := Count;
  Quantization.Defined := True;
end;

procedure ApplyQuantization(var Parameters: TJpxParameters; var Reader: TJpxReader);
var
  Quantization: TJpxQuantization;
  Index: LongInt;
begin
  Quantization := Default(TJpxQuantization);
  ReadQuantization(Reader, Quantization);
  for Index := 0 to High(Parameters.Quantizations) do
    if not Parameters.Quantizations[Index].FromComponentMarker then
      Parameters.Quantizations[Index] := Quantization;
end;

procedure ApplyComponentQuantization(var Parameters: TJpxParameters; const Codestream: TJpxCodestream;
  var Reader: TJpxReader);
var
  Component: LongInt;
  Quantization: TJpxQuantization;
begin
  Component := ReadComponentIndex(Reader, Codestream);
  Quantization := Default(TJpxQuantization);
  ReadQuantization(Reader, Quantization);
  Quantization.FromComponentMarker := True;
  Parameters.Quantizations[Component] := Quantization;
end;

procedure ApplyRegionOfInterest(var Parameters: TJpxParameters; const Codestream: TJpxCodestream;
  var Reader: TJpxReader);
var
  Component, Style: LongInt;
begin
  Component := ReadComponentIndex(Reader, Codestream);
  Style := ReadByte(Reader);
  if Style <> 0 then
    Exit;
  Parameters.RegionShifts[Component] := ReadByte(Reader);
  if Parameters.RegionShifts[Component] > 37 then
    Parameters.RegionShifts[Component] := 37;
end;

procedure ApplyProgressionChange(var Parameters: TJpxParameters; const Codestream: TJpxCodestream;
  var Reader: TJpxReader; InTile: Boolean);
var
  Change: TJpxProgressionChange;
  Count: LongInt;
begin
  if InTile and not Parameters.ProgressionChangesFromTile then
  begin
    Parameters.ProgressionChanges := nil;
    Parameters.ProgressionChangesFromTile := True;
  end;
  while BytesLeft(Reader) > 0 do
  begin
    Change.ResolutionStart := ReadByte(Reader);
    if Codestream.ComponentCount < 257 then
      Change.ComponentStart := ReadByte(Reader)
    else
      Change.ComponentStart := ReadWord(Reader);
    Change.LayerEnd := ReadWord(Reader);
    Change.ResolutionEnd := ReadByte(Reader);
    if Codestream.ComponentCount < 257 then
      Change.ComponentEnd := ReadByte(Reader)
    else
      Change.ComponentEnd := ReadWord(Reader);
    { A component end of zero means 256 (one byte cannot say 256). }
    if Change.ComponentEnd = 0 then
      Change.ComponentEnd := 256;
    Change.Order := ReadByte(Reader);
    if Change.Order > 4 then
      JpxFail('JPEG 2000 progression order unknown');
    Count := Length(Parameters.ProgressionChanges);
    if Count >= JpxMaxProgressionChanges then
      Exit;
    SetLength(Parameters.ProgressionChanges, Count + 1);
    Parameters.ProgressionChanges[Count] := Change;
  end;
end;

procedure ApplyParameterMarker(var Parameters: TJpxParameters; const Codestream: TJpxCodestream;
  Marker: Word; Offset, Length: SizeInt; InTile: Boolean);
var
  Reader: TJpxReader;
begin
  StartReader(Reader, Codestream.Data, Offset, Offset + Length);
  if Reader.Finish > Codestream.DataLength then
    Reader.Finish := Codestream.DataLength;
  case Marker of
    MarkerCodingStyle: ApplyCodingStyle(Parameters, Reader);
    MarkerComponentCodingStyle: ApplyComponentCodingStyle(Parameters, Codestream, Reader);
    MarkerQuantization: ApplyQuantization(Parameters, Reader);
    MarkerComponentQuantization: ApplyComponentQuantization(Parameters, Codestream, Reader);
    MarkerRegionOfInterest: ApplyRegionOfInterest(Parameters, Codestream, Reader);
    MarkerProgressionChange: ApplyProgressionChange(Parameters, Codestream, Reader, InTile);
  end;
end;

end.
