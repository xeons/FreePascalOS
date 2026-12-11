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
  PDF functions (ISO 32000-1, 7.10): sampled (type 0, multilinear
  interpolation between samples; cubic order is drawn linear),
  exponential (type 2), stitching (type 3) and PostScript calculator
  (type 4) functions, and arrays of one-output functions taken as one.

  Inputs are clipped to the Domain and outputs to the Range. Every
  function is bounded: at most MaximumInputs inputs and MaximumOutputs
  outputs, sample tables of at most MaximumSamples values, stitching
  nested at most MaximumFunctionDepth deep, calculator programs of at
  most MaximumProgramLength operators on a stack of 100.
}
unit Pdf.Functions;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.Objects,
  Pdf.Document;

const
  MaximumInputs = 8;
  MaximumOutputs = 32;
  MaximumSamples = 16 * 1024 * 1024;
  MaximumFunctionDepth = 8;
  MaximumProgramLength = 65536;

type
  TFunctionValues = array[0..MaximumOutputs - 1] of Double;

  TPdfFunction = class
  protected
    FInputCount: LongInt;
    FOutputCount: LongInt;
    FDomain: array of Double;
    FRange: array of Double;
    procedure ClipInputs(var Inputs: TFunctionValues);
    procedure ClipOutputs(var Outputs: TFunctionValues);
    procedure Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues); virtual; abstract;
  public
    procedure Evaluate(const Inputs: TFunctionValues; var Outputs: TFunctionValues);
    { One input. }
    procedure EvaluateAt(Input: Double; var Outputs: TFunctionValues);
    property InputCount: LongInt read FInputCount;
    property OutputCount: LongInt read FOutputCount;
  end;

{ The function Value describes (a dictionary or stream, or an array of
  one-output functions); nil if it is broken. }
function LoadFunction(Document: TPdfDocument; Value: TPdfObject; Depth: LongInt = 0): TPdfFunction;

implementation

uses
  Math,
  Pdf.PostScriptCalculator;

type
  TSampledFunction = class(TPdfFunction)
  private
    FSizes: array of LongInt;
    FEncode: array of Double;
    FDecode: array of Double;
    FSamples: array of Double;
  protected
    procedure Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues); override;
  end;

  TExponentialFunction = class(TPdfFunction)
  private
    FC0, FC1: array of Double;
    FExponent: Double;
  protected
    procedure Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues); override;
  end;

  TStitchingFunction = class(TPdfFunction)
  private
    FFunctions: array of TPdfFunction;
    FBounds: array of Double;
    FEncode: array of Double;
  protected
    procedure Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues); override;
  public
    destructor Destroy; override;
  end;

  TCalculatorFunction = class(TPdfFunction)
  private
    FProgram: TCalculatorProgram;
  protected
    procedure Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues); override;
  end;

  TFunctionArray = class(TPdfFunction)
  private
    FFunctions: array of TPdfFunction;
  protected
    procedure Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues); override;
  public
    destructor Destroy; override;
  end;

type
  TNumbers = array of Double;

function ReadNumbers(Document: TPdfDocument; Value: TPdfObject; Limit: LongInt): TNumbers;
var
  ArrayObject: TPdfObject;
  Index: LongInt;
begin
  Result := nil;
  ArrayObject := Document.Resolve(Value);
  if (ArrayObject = nil) or (ArrayObject.Kind <> PdfArray) then
    Exit;
  if ArrayObject.Count < Limit then
    Limit := ArrayObject.Count;
  SetLength(Result, Limit);
  for Index := 0 to Limit - 1 do
    Result[Index] := Document.ArrayNumber(ArrayObject, Index, 0);
end;

procedure TPdfFunction.ClipInputs(var Inputs: TFunctionValues);
var
  Index: LongInt;
begin
  for Index := 0 to FInputCount - 1 do
  begin
    if IsNan(Inputs[Index]) then
      Inputs[Index] := 0;
    if 2 * Index + 1 < Length(FDomain) then
    begin
      if Inputs[Index] < FDomain[2 * Index] then
        Inputs[Index] := FDomain[2 * Index];
      if Inputs[Index] > FDomain[2 * Index + 1] then
        Inputs[Index] := FDomain[2 * Index + 1];
    end;
  end;
end;

procedure TPdfFunction.ClipOutputs(var Outputs: TFunctionValues);
var
  Index: LongInt;
begin
  for Index := 0 to FOutputCount - 1 do
  begin
    if IsNan(Outputs[Index]) or IsInfinite(Outputs[Index]) then
      Outputs[Index] := 0;
    if 2 * Index + 1 < Length(FRange) then
    begin
      if Outputs[Index] < FRange[2 * Index] then
        Outputs[Index] := FRange[2 * Index];
      if Outputs[Index] > FRange[2 * Index + 1] then
        Outputs[Index] := FRange[2 * Index + 1];
    end;
  end;
end;

procedure TPdfFunction.Evaluate(const Inputs: TFunctionValues; var Outputs: TFunctionValues);
var
  Clipped: TFunctionValues;
begin
  Clipped := Inputs;
  ClipInputs(Clipped);
  Calculate(Clipped, Outputs);
  ClipOutputs(Outputs);
end;

procedure TPdfFunction.EvaluateAt(Input: Double; var Outputs: TFunctionValues);
var
  Inputs: TFunctionValues;
begin
  FillChar(Inputs, SizeOf(Inputs), 0);
  Inputs[0] := Input;
  Evaluate(Inputs, Outputs);
end;

function Interpolate(X, XMin, XMax, YMin, YMax: Double): Double; inline;
begin
  if XMax = XMin then
    Result := YMin
  else
    Result := YMin + (X - XMin) * (YMax - YMin) / (XMax - XMin);
end;

procedure TSampledFunction.Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues);
var
  Positions: array[0..MaximumInputs - 1] of Double;
  Lower: array[0..MaximumInputs - 1] of LongInt;
  Fractions: array[0..MaximumInputs - 1] of Double;
  Strides: array[0..MaximumInputs - 1] of Int64;
  Input, Output, Corner, CornerCount: LongInt;
  Weight: Double;
  Offset: Int64;
begin
  Offset := FOutputCount;
  for Input := 0 to FInputCount - 1 do
  begin
    Strides[Input] := Offset;
    Offset := Offset * FSizes[Input];
    Positions[Input] := Interpolate(Inputs[Input], FDomain[2 * Input], FDomain[2 * Input + 1], FEncode[2 * Input],
      FEncode[2 * Input + 1]);
    if Positions[Input] < 0 then
      Positions[Input] := 0;
    if Positions[Input] > FSizes[Input] - 1 then
      Positions[Input] := FSizes[Input] - 1;
    Lower[Input] := Trunc(Positions[Input]);
    if (Lower[Input] >= FSizes[Input] - 1) and (FSizes[Input] > 1) then
      Lower[Input] := FSizes[Input] - 2;
    if FSizes[Input] = 1 then
      Lower[Input] := 0;
    Fractions[Input] := Positions[Input] - Lower[Input];
  end;
  for Output := 0 to FOutputCount - 1 do
    Outputs[Output] := 0;
  CornerCount := 1 shl FInputCount;
  for Corner := 0 to CornerCount - 1 do
  begin
    Weight := 1;
    Offset := 0;
    for Input := 0 to FInputCount - 1 do
      if (Corner and (1 shl Input)) <> 0 then
      begin
        if FSizes[Input] = 1 then
        begin
          Weight := 0;
          Break;
        end;
        Weight := Weight * Fractions[Input];
        Inc(Offset, (Lower[Input] + 1) * Strides[Input]);
      end
      else
      begin
        Weight := Weight * (1 - Fractions[Input]);
        Inc(Offset, Lower[Input] * Strides[Input]);
      end;
    if Weight = 0 then
      Continue;
    for Output := 0 to FOutputCount - 1 do
      if Offset + Output < Length(FSamples) then
        Outputs[Output] := Outputs[Output] + Weight * FSamples[Offset + Output];
  end;
  for Output := 0 to FOutputCount - 1 do
    Outputs[Output] := FDecode[2 * Output] + Outputs[Output] * (FDecode[2 * Output + 1] - FDecode[2 * Output]);
end;

procedure TExponentialFunction.Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues);
var
  Output: LongInt;
  Power: Double;
begin
  if (Inputs[0] < 0) and (Frac(FExponent) <> 0) then
    Power := 0
  else if (Inputs[0] = 0) and (FExponent < 0) then
    Power := 0
  else
    Power := Math.Power(Inputs[0], FExponent);
  for Output := 0 to FOutputCount - 1 do
    Outputs[Output] := FC0[Output] + Power * (FC1[Output] - FC0[Output]);
end;

destructor TStitchingFunction.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to High(FFunctions) do
    FFunctions[Index].Free;
  inherited Destroy;
end;

procedure TStitchingFunction.Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues);
var
  Piece: LongInt;
  LowBound, HighBound: Double;
  Inner: TFunctionValues;
begin
  Piece := 0;
  while (Piece < Length(FBounds)) and (Inputs[0] >= FBounds[Piece]) do
    Inc(Piece);
  if Piece > High(FFunctions) then
    Piece := High(FFunctions);
  if Piece = 0 then
    LowBound := FDomain[0]
  else
    LowBound := FBounds[Piece - 1];
  if Piece = Length(FBounds) then
    HighBound := FDomain[1]
  else
    HighBound := FBounds[Piece];
  FillChar(Inner, SizeOf(Inner), 0);
  Inner[0] := Interpolate(Inputs[0], LowBound, HighBound, FEncode[2 * Piece], FEncode[2 * Piece + 1]);
  FFunctions[Piece].Evaluate(Inner, Outputs);
end;

procedure TCalculatorFunction.Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues);
begin
  RunCalculator(FProgram, Inputs, FInputCount, Outputs, FOutputCount);
end;

destructor TFunctionArray.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to High(FFunctions) do
    FFunctions[Index].Free;
  inherited Destroy;
end;

procedure TFunctionArray.Calculate(const Inputs: TFunctionValues; var Outputs: TFunctionValues);
var
  Index: LongInt;
  Single: TFunctionValues;
begin
  for Index := 0 to High(FFunctions) do
  begin
    FillChar(Single, SizeOf(Single), 0);
    FFunctions[Index].Evaluate(Inputs, Single);
    Outputs[Index] := Single[0];
  end;
end;

function ReadSamples(Document: TPdfDocument; Stream: TPdfObject; Count: Int64; BitsPerSample: LongInt): TNumbers;
var
  Data: TBytes;
  Index: Int64;
  BitPosition: Int64;
  Value: QWord;
  Bit: LongInt;
  Maximum: Double;
begin
  Result := nil;
  Data := Document.StreamData(Stream);
  SetLength(Result, Count);
  Maximum := Power(2, BitsPerSample) - 1;
  BitPosition := 0;
  for Index := 0 to Count - 1 do
  begin
    Value := 0;
    if BitsPerSample mod 8 = 0 then
    begin
      for Bit := 1 to BitsPerSample div 8 do
      begin
        if BitPosition div 8 < Length(Data) then
          Value := (Value shl 8) or Data[BitPosition div 8]
        else
          Value := Value shl 8;
        Inc(BitPosition, 8);
      end;
    end
    else
      for Bit := 1 to BitsPerSample do
      begin
        Value := Value shl 1;
        if (BitPosition div 8 < Length(Data)) and ((Data[BitPosition div 8] shr (7 - BitPosition mod 8)) and 1 <> 0)
        then
          Value := Value or 1;
        Inc(BitPosition);
      end;
    Result[Index] := Value / Maximum;
  end;
end;

function LoadSampled(Document: TPdfDocument; Dictionary: TPdfObject; Target: TSampledFunction): Boolean;
var
  Index: LongInt;
  Total: Int64;
  BitsPerSample: LongInt;
  Size: Double;
begin
  Target.FSizes := nil;
  BitsPerSample := Max(0, Min(64, Document.GetInteger(Dictionary, 'BitsPerSample', 8)));
  if not (BitsPerSample in [1, 2, 4, 8, 12, 16, 24, 32]) or (Dictionary.Kind <> PdfStream) then
    Exit(False);
  Total := Target.FOutputCount;
  SetLength(Target.FSizes, Target.FInputCount);
  for Index := 0 to Target.FInputCount - 1 do
  begin
    Size := Document.ArrayNumber(Document.GetArray(Dictionary, 'Size'), Index, 0);
    Target.FSizes[Index] := Trunc(Max(0, Min(MaximumSamples + 1, Size)));
    if (Target.FSizes[Index] < 1) or (Target.FSizes[Index] > MaximumSamples) then
      Exit(False);
    Total := Total * Target.FSizes[Index];
    if Total > MaximumSamples then
      Exit(False);
  end;
  Target.FEncode := ReadNumbers(Document, Dictionary.Find('Encode'), 2 * Target.FInputCount);
  if Length(Target.FEncode) < 2 * Target.FInputCount then
  begin
    SetLength(Target.FEncode, 2 * Target.FInputCount);
    for Index := 0 to Target.FInputCount - 1 do
    begin
      Target.FEncode[2 * Index] := 0;
      Target.FEncode[2 * Index + 1] := Target.FSizes[Index] - 1;
    end;
  end;
  Target.FDecode := ReadNumbers(Document, Dictionary.Find('Decode'), 2 * Target.FOutputCount);
  if Length(Target.FDecode) < 2 * Target.FOutputCount then
    Target.FDecode := Copy(Target.FRange);
  Target.FSamples := ReadSamples(Document, Dictionary, Total, BitsPerSample);
  Result := True;
end;

function LoadFunction(Document: TPdfDocument; Value: TPdfObject; Depth: LongInt): TPdfFunction;
var
  Dictionary, Functions: TPdfObject;
  FunctionType: Int64;
  Index, OutputCount: LongInt;
  Sampled: TSampledFunction;
  Exponential: TExponentialFunction;
  Stitching: TStitchingFunction;
  Calculator: TCalculatorFunction;
  Combined: TFunctionArray;
  Piece: TPdfFunction;
  Program_: RawByteString;
  Data: TBytes;
begin
  Result := nil;
  if Depth > MaximumFunctionDepth then
    Exit;
  Dictionary := Document.Resolve(Value);
  if Dictionary = nil then
    Exit;
  if Dictionary.Kind = PdfArray then
  begin
    if (Dictionary.Count = 0) or (Dictionary.Count > MaximumOutputs) then
      Exit;
    Combined := TFunctionArray.Create;
    SetLength(Combined.FFunctions, Dictionary.Count);
    for Index := 0 to Dictionary.Count - 1 do
    begin
      Combined.FFunctions[Index] := LoadFunction(Document, Dictionary[Index], Depth + 1);
      if Combined.FFunctions[Index] = nil then
      begin
        Combined.Free;
        Exit;
      end;
    end;
    Combined.FInputCount := Combined.FFunctions[0].InputCount;
    Combined.FOutputCount := Dictionary.Count;
    Exit(Combined);
  end;
  if not Dictionary.IsDictionaryLike then
    Exit;
  FunctionType := Document.GetInteger(Dictionary, 'FunctionType', -1);
  case FunctionType of
    0: Result := TSampledFunction.Create;
    2: Result := TExponentialFunction.Create;
    3: Result := TStitchingFunction.Create;
    4: Result := TCalculatorFunction.Create;
  else
    Exit;
  end;
  Result.FDomain := ReadNumbers(Document, Dictionary.Find('Domain'), 2 * MaximumInputs);
  Result.FRange := ReadNumbers(Document, Dictionary.Find('Range'), 2 * MaximumOutputs);
  Result.FInputCount := Length(Result.FDomain) div 2;
  Result.FOutputCount := Length(Result.FRange) div 2;
  if Result.FInputCount < 1 then
  begin
    Result.FInputCount := 1;
    Result.FDomain := TNumbers.Create(0, 1);
  end;
  try
    case FunctionType of
      0:
        begin
          Sampled := TSampledFunction(Result);
          if (Sampled.FOutputCount < 1) or not LoadSampled(Document, Dictionary, Sampled) then
            FreeAndNil(Result);
        end;
      2:
        begin
          Exponential := TExponentialFunction(Result);
          Exponential.FC0 := ReadNumbers(Document, Dictionary.Find('C0'), MaximumOutputs);
          Exponential.FC1 := ReadNumbers(Document, Dictionary.Find('C1'), MaximumOutputs);
          if Exponential.FC0 = nil then
            Exponential.FC0 := TNumbers.Create(0);
          if Exponential.FC1 = nil then
            Exponential.FC1 := TNumbers.Create(1);
          OutputCount := Length(Exponential.FC0);
          if Length(Exponential.FC1) < OutputCount then
            OutputCount := Length(Exponential.FC1);
          Exponential.FOutputCount := OutputCount;
          Exponential.FInputCount := 1;
          Exponential.FExponent := Document.GetNumber(Dictionary, 'N', 1);
        end;
      3:
        begin
          Stitching := TStitchingFunction(Result);
          Stitching.FInputCount := 1;
          Functions := Document.GetArray(Dictionary, 'Functions');
          if (Functions = nil) or (Functions.Count = 0) or (Functions.Count > 256) then
          begin
            FreeAndNil(Result);
            Exit;
          end;
          SetLength(Stitching.FFunctions, Functions.Count);
          for Index := 0 to Functions.Count - 1 do
          begin
            Piece := LoadFunction(Document, Functions[Index], Depth + 1);
            Stitching.FFunctions[Index] := Piece;
            if Piece = nil then
            begin
              FreeAndNil(Result);
              Exit;
            end;
            if Piece.OutputCount > Stitching.FOutputCount then
              Stitching.FOutputCount := Piece.OutputCount;
          end;
          Stitching.FBounds := ReadNumbers(Document, Dictionary.Find('Bounds'), Functions.Count - 1);
          Stitching.FEncode := ReadNumbers(Document, Dictionary.Find('Encode'), 2 * Functions.Count);
          if Length(Stitching.FBounds) < Functions.Count - 1 then
            SetLength(Stitching.FBounds, Functions.Count - 1);
          if Length(Stitching.FEncode) < 2 * Functions.Count then
          begin
            SetLength(Stitching.FEncode, 2 * Functions.Count);
            for Index := 0 to Functions.Count - 1 do
            begin
              Stitching.FEncode[2 * Index] := 0;
              Stitching.FEncode[2 * Index + 1] := 1;
            end;
          end;
        end;
      4:
        begin
          Calculator := TCalculatorFunction(Result);
          Data := Document.StreamData(Dictionary);
          SetString(Program_, PAnsiChar(PByte(Data)), Length(Data));
          if (Calculator.FOutputCount < 1) or not CompileCalculator(Program_, Calculator.FProgram) then
            FreeAndNil(Result);
        end;
    end;
  except
    on Exception do
      FreeAndNil(Result);
  end;
  if (Result <> nil) and ((Result.FOutputCount < 1) or (Result.FOutputCount > MaximumOutputs) or
    (Result.FInputCount > MaximumInputs)) then
    FreeAndNil(Result);
end;

end.
