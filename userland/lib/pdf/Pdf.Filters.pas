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
  A stream's filter chain (ISO 32000-1, 7.4): /Filter, one name or an
  array, each with its /DecodeParms, applied in order. The abbreviated
  names of inline images (AHx, A85, LZW, Fl, RL, CCF, DCT) count too.

  The filters that make bytes are applied here: ASCIIHex, ASCII85, LZW
  and Flate (with predictors), RunLength, CCITTFax (libimage's T.4/T.6
  decoder) and JBIG2 (Pdf.Jbig2, with the JBIG2Globals stream). The two
  that make pictures, DCTDecode and JPXDecode, end the chain: what
  comes out is the data they take, and ImageFilter says which (the image
  code decodes it). Crypt with the Identity filter does nothing; other
  crypt filters were applied with decryption.

  At most MaximumFilters filters run; an unknown filter stops the chain
  with what came before it (Complete is then False).
}
unit Pdf.Filters;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.Objects;

const
  MaximumFilters = 8;

type
  TPdfResolveFunction = function(Value: TPdfObject): TPdfObject of object;
  { A stream's decoded data (for JBIG2Globals). }
  TPdfStreamDataFunction = function(Stream: TPdfObject): TBytes of object;

  TImageFilter = (ImageFilterNone, ImageFilterDct, ImageFilterJpx);

  TFilterContext = record
    Resolve: TPdfResolveFunction;
    StreamData: TPdfStreamDataFunction;
    { An image's height, for CCITT data that does not say its rows. }
    HeightHint: LongInt;
  end;

  TFilterResult = record
    Data: TBytes;
    ImageFilter: TImageFilter;
    { The image filter's /DecodeParms (resolved), or nil. }
    ImageParameters: TPdfObject;
    Complete: Boolean;
  end;

{ The filter names of a stream dictionary, in order. }
function StreamFilterNames(Dictionary: TPdfObject; const Context: TFilterContext): TStringArray;
function DecodeFilters(const Raw: TBytes; Dictionary: TPdfObject; const Context: TFilterContext): TFilterResult;

implementation

uses
  Pdf.CompressionFilters,
  Pdf.SimpleFilters,
  Pdf.Jbig2,
  Image.Tiff.Ccitt;

function ExpandedFilterName(const Name: string): string;
begin
  if Name = 'AHx' then
    Result := 'ASCIIHexDecode'
  else if Name = 'A85' then
    Result := 'ASCII85Decode'
  else if Name = 'LZW' then
    Result := 'LZWDecode'
  else if Name = 'Fl' then
    Result := 'FlateDecode'
  else if Name = 'RL' then
    Result := 'RunLengthDecode'
  else if Name = 'CCF' then
    Result := 'CCITTFaxDecode'
  else if Name = 'DCT' then
    Result := 'DCTDecode'
  else
    Result := Name;
end;

function Resolved(const Context: TFilterContext; Value: TPdfObject): TPdfObject;
begin
  if Assigned(Context.Resolve) then
    Result := Context.Resolve(Value)
  else
    Result := Value;
end;

function StreamFilterNames(Dictionary: TPdfObject; const Context: TFilterContext): TStringArray;
var
  Filter, Item: TPdfObject;
  Index: LongInt;
begin
  Result := nil;
  Filter := Resolved(Context, Dictionary.Find('Filter'));
  if Filter = nil then
    Filter := Resolved(Context, Dictionary.Find('F'));
  if Filter = nil then
    Exit;
  if Filter.Kind = PdfName then
  begin
    SetLength(Result, 1);
    Result[0] := ExpandedFilterName(Filter.Text);
  end
  else if Filter.Kind = PdfArray then
    for Index := 0 to Filter.Count - 1 do
    begin
      if Index >= MaximumFilters then
        Break;
      Item := Resolved(Context, Filter[Index]);
      if (Item <> nil) and (Item.Kind = PdfName) then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := ExpandedFilterName(Item.Text);
      end;
    end;
end;

function FilterParameters(Dictionary: TPdfObject; Index: LongInt; const Context: TFilterContext): TPdfObject;
var
  Parameters: TPdfObject;
begin
  Parameters := Resolved(Context, Dictionary.Find('DecodeParms'));
  if Parameters = nil then
    Parameters := Resolved(Context, Dictionary.Find('DP'));
  if (Parameters <> nil) and (Parameters.Kind = PdfArray) then
    Parameters := Resolved(Context, Parameters[Index]);
  if (Parameters <> nil) and not Parameters.IsDictionaryLike then
    Parameters := nil;
  Result := Parameters;
end;

function IntegerParameter(Parameters: TPdfObject; const Key: string; Default: LongInt;
  const Context: TFilterContext): LongInt;
var
  Value: TPdfObject;
begin
  Result := Default;
  if Parameters = nil then
    Exit;
  Value := Resolved(Context, Parameters.Find(Key));
  if (Value <> nil) and (Value.Kind = PdfNumber) and (Abs(Value.NumberValue) < 1e9) then
    Result := Value.IntegerValue;
end;

function BooleanParameter(Parameters: TPdfObject; const Key: string; Default: Boolean;
  const Context: TFilterContext): Boolean;
var
  Value: TPdfObject;
begin
  Result := Default;
  if Parameters = nil then
    Exit;
  Value := Resolved(Context, Parameters.Find(Key));
  if (Value <> nil) and (Value.Kind = PdfBoolean) then
    Result := Value.BooleanValue;
end;

function UndoPredictor(const Data: TBytes; Parameters: TPdfObject; const Context: TFilterContext): TBytes;
var
  Predictor: TPredictorParameters;
begin
  Predictor := DefaultPredictorParameters;
  Predictor.Predictor := IntegerParameter(Parameters, 'Predictor', 1, Context);
  Predictor.Colors := IntegerParameter(Parameters, 'Colors', 1, Context);
  Predictor.BitsPerComponent := IntegerParameter(Parameters, 'BitsPerComponent', 8, Context);
  Predictor.Columns := IntegerParameter(Parameters, 'Columns', 1, Context);
  Result := ApplyPredictor(Data, Predictor);
end;

function DecodeCcittFilter(const Data: TBytes; Parameters: TPdfObject; const Context: TFilterContext): TBytes;
var
  K, Columns, Rows, RowBytes: LongInt;
  BlackIsOne: Boolean;
  Scheme: TCcittScheme;
  Options: LongWord;
  Index: SizeInt;
begin
  Result := nil;
  K := IntegerParameter(Parameters, 'K', 0, Context);
  Columns := IntegerParameter(Parameters, 'Columns', 1728, Context);
  Rows := IntegerParameter(Parameters, 'Rows', 0, Context);
  BlackIsOne := BooleanParameter(Parameters, 'BlackIs1', False, Context);
  if Rows <= 0 then
    Rows := Context.HeightHint;
  if (Columns <= 0) or (Columns > 65536) or (Rows <= 0) or (Rows > 65536) or (Length(Data) = 0) then
    Exit;
  RowBytes := (Columns + 7) div 8;
  if Int64(RowBytes) * Rows > 256 * 1024 * 1024 then
    Exit;
  if K < 0 then
  begin
    Scheme := CcittGroup4;
    Options := 0;
  end
  else if K = 0 then
  begin
    Scheme := CcittGroup3;
    Options := 0;
  end
  else
  begin
    Scheme := CcittGroup3;
    Options := T4OptionTwoDimensional;
  end;
  SetLength(Result, RowBytes * Rows);
  FillChar(Result[0], Length(Result), 0);
  try
    DecodeCcitt(@Data[0], Length(Data), Scheme, Options, Columns, Rows, @Result[0], RowBytes);
  except
    on Exception do ;
  end;
  { libimage writes black as 1; PDF's default (BlackIs1 false) is 0. }
  if not BlackIsOne then
    for Index := 0 to High(Result) do
      Result[Index] := not Result[Index];
end;

function DecodeJbig2Filter(const Data: TBytes; Parameters: TPdfObject; const Context: TFilterContext): TBytes;
var
  GlobalsStream: TPdfObject;
  Globals: TBytes;
  Width, Height: LongInt;
  Index: SizeInt;
begin
  Result := nil;
  Globals := nil;
  if Parameters <> nil then
  begin
    GlobalsStream := Resolved(Context, Parameters.Find('JBIG2Globals'));
    if (GlobalsStream <> nil) and (GlobalsStream.Kind = PdfStream) and Assigned(Context.StreamData) then
      Globals := Context.StreamData(GlobalsStream);
  end;
  if not DecodeJbig2(Data, Globals, Width, Height, Result) then
    Exit(nil);
  { JBIG2's 1 is black; PDF's image samples have 0 for black. }
  for Index := 0 to High(Result) do
    Result[Index] := not Result[Index];
end;

function DecodeFilters(const Raw: TBytes; Dictionary: TPdfObject; const Context: TFilterContext): TFilterResult;
var
  Names: TStringArray;
  Index: LongInt;
  Parameters: TPdfObject;
  Data: TBytes;
  Name: string;
begin
  Result.ImageFilter := ImageFilterNone;
  Result.ImageParameters := nil;
  Result.Complete := True;
  Data := Raw;
  Names := StreamFilterNames(Dictionary, Context);
  for Index := 0 to High(Names) do
  begin
    Name := Names[Index];
    Parameters := FilterParameters(Dictionary, Index, Context);
    try
      if Name = 'FlateDecode' then
        Data := UndoPredictor(DecodeFlate(PByte(Data), Length(Data)), Parameters, Context)
      else if Name = 'LZWDecode' then
        Data := UndoPredictor(DecodeLzw(PByte(Data), Length(Data),
          IntegerParameter(Parameters, 'EarlyChange', 1, Context) <> 0), Parameters, Context)
      else if Name = 'ASCIIHexDecode' then
        Data := DecodeAsciiHex(PByte(Data), Length(Data))
      else if Name = 'ASCII85Decode' then
        Data := DecodeAscii85(PByte(Data), Length(Data))
      else if Name = 'RunLengthDecode' then
        Data := DecodeRunLength(PByte(Data), Length(Data))
      else if Name = 'CCITTFaxDecode' then
        Data := DecodeCcittFilter(Data, Parameters, Context)
      else if Name = 'JBIG2Decode' then
        Data := DecodeJbig2Filter(Data, Parameters, Context)
      else if Name = 'Crypt' then
        { Decryption already applied it. }
      else if (Name = 'DCTDecode') or (Name = 'JPXDecode') then
      begin
        if Name = 'DCTDecode' then
          Result.ImageFilter := ImageFilterDct
        else
          Result.ImageFilter := ImageFilterJpx;
        Result.ImageParameters := Parameters;
        Break;
      end
      else
      begin
        Result.Complete := False;
        Break;
      end;
    except
      on Exception do
      begin
        Result.Complete := False;
        Break;
      end;
    end;
  end;
  Result.Data := Data;
end;

end.
