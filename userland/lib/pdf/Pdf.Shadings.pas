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
  Shadings (ISO 32000-1, 8.7.4.5): smooth colour across an area, for
  the sh operator and shading patterns.

  Function-based (type 1), axial (type 2) and radial (type 3) shadings
  are painted pixel by pixel: each pixel centre is taken back into
  shading space and its colour found there. Axial and radial shadings
  look their parameter t up in a table of the function's colours; a
  function-based shading evaluates its function at every pixel, or at
  every few pixels of a row with colours between interpolated when the
  area is large (more than DirectSampleLimit pixels). The radial
  shading takes the circle of largest s that passes through the point
  with a radius not negative, extended or not as Extend says, which
  covers circles inside one another and shrinking circles alike.

  Mesh shadings (types 4 to 7) are read once (Pdf.Shadings.Meshes) and
  drawn into a canvas of colour and coverage (Pdf.Shadings.Triangles),
  in bands of at most BandPixelLimit pixels when the area is large.

  Every row then goes to the raster through PaintSpan with the shading's
  coverage times the caller's: only inside BBox (if the shading has
  one), with Background where the shading leaves pixels uncovered when
  the caller asks for it.
}
unit Pdf.Shadings;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Objects,
  Pdf.Document,
  Pdf.Geometry,
  Pdf.Functions,
  Pdf.ColorSpaces,
  Pdf.Raster,
  Pdf.Shadings.Colors,
  Pdf.Shadings.Meshes;

const
  DirectSampleLimit = 1000000;
  BandPixelLimit = 4 * 1024 * 1024;

type
  TPdfShading = class
  private
    FShadingType: LongInt;
    FColorSpace: TPdfColorSpace;
    FFunction: TPdfFunction;
    FColorMap: TShadingColorMap;
    FHasBackground: Boolean;
    FBackground: LongWord;
    FHasBoundingBox: Boolean;
    FBoundingBox: TPdfRectangle;
    { Types 2 and 3: t0 t1. Type 1: x0 x1 y0 y1. }
    FDomain: array[0..3] of Double;
    FCoordinates: array[0..5] of Double;
    FExtendStart: Boolean;
    FExtendEnd: Boolean;
    { Type 1: the function's domain to shading space. }
    FMatrix: TPdfMatrix;
    FMesh: TShadingMesh;
  public
    destructor Destroy; override;
    property ShadingType: LongInt read FShadingType;
    property ColorSpace: TPdfColorSpace read FColorSpace;
    property HasBackground: Boolean read FHasBackground;
    { Premultiplied $AARRGGBB, opaque. }
    property Background: LongWord read FBackground;
    property HasBoundingBox: Boolean read FHasBoundingBox;
    { In shading space. }
    property BoundingBox: TPdfRectangle read FBoundingBox;
  end;

{ The shading Value describes (a dictionary, a stream for types 4 to 7,
  or a reference to one); nil if it is broken. }
function LoadShading(Document: TPdfDocument; Value: TPdfObject; Lookup: TColorSpaceLookup): TPdfShading;

{ Paints the shading through Target. ShadingToDevice maps shading space
  to device pixels (y down, pixel centres at +0.5). Coverage: a shape
  mask of CoverageBox's size (row-major, a byte a pixel), or nil for full
  coverage inside CoverageBox. Only pixels inside CoverageBox and
  Target.Box are touched. UseBackground: paint Background where the
  shading does not reach (pattern fills; not the sh operator). }
procedure PaintShading(const Target: TPaintTarget; Shading: TPdfShading; const ShadingToDevice: TPdfMatrix;
  const CoverageBox: TPixelBox; Coverage: PByte; UseBackground: Boolean);

implementation

uses
  Math,
  Pdf.Shadings.Triangles;

destructor TPdfShading.Destroy;
begin
  FMesh.Free;
  FColorMap.Free;
  FFunction.Free;
  FreeColorSpace(FColorSpace);
  inherited Destroy;
end;

{ Loading }

function IsFiniteNumber(Value: Double): Boolean; inline;
begin
  Result := not (IsNan(Value) or IsInfinite(Value)) and (Abs(Value) < 1e15);
end;

function ReadNumbers(Document: TPdfDocument; Dictionary: TPdfObject; const Key: string; var Numbers: array of Double;
  Required: Boolean): Boolean;
var
  Values: TPdfObject;
  Index: LongInt;
begin
  Values := Document.GetArray(Dictionary, Key);
  if (Values = nil) or (Values.Count < Length(Numbers)) then
    Exit(not Required and (Values = nil));
  for Index := 0 to High(Numbers) do
  begin
    Numbers[Index] := Document.ArrayNumber(Values, Index, 0);
    if not IsFiniteNumber(Numbers[Index]) then
      Exit(False);
  end;
  Result := True;
end;

procedure ReadExtend(Document: TPdfDocument; Dictionary: TPdfObject; Shading: TPdfShading);
var
  Values, Item: TPdfObject;
begin
  Values := Document.GetArray(Dictionary, 'Extend');
  if (Values = nil) or (Values.Count < 2) then
    Exit;
  Item := Document.ArrayItem(Values, 0);
  Shading.FExtendStart := (Item <> nil) and (Item.Kind = PdfBoolean) and Item.BooleanValue;
  Item := Document.ArrayItem(Values, 1);
  Shading.FExtendEnd := (Item <> nil) and (Item.Kind = PdfBoolean) and Item.BooleanValue;
end;

procedure ReadBackground(Document: TPdfDocument; Dictionary: TPdfObject; Shading: TPdfShading);
var
  Values: TPdfObject;
  Components: TColorComponents;
  Index: LongInt;
begin
  Values := Document.GetArray(Dictionary, 'Background');
  if (Values = nil) or (Values.Count < Shading.FColorSpace.ComponentCount) then
    Exit;
  FillChar(Components, SizeOf(Components), 0);
  for Index := 0 to Min(Shading.FColorSpace.ComponentCount, MaximumComponents) - 1 do
  begin
    Components[Index] := Document.ArrayNumber(Values, Index, 0);
    if not IsFiniteNumber(Components[Index]) then
      Exit;
  end;
  Shading.FHasBackground := True;
  Shading.FBackground := OpaqueColor(Shading.FColorSpace.ToRgb(Components));
end;

function ReadFunctionShading(Document: TPdfDocument; Dictionary: TPdfObject; Shading: TPdfShading): Boolean;
begin
  Shading.FDomain[0] := 0;
  Shading.FDomain[1] := 1;
  Shading.FDomain[2] := 0;
  Shading.FDomain[3] := 1;
  Result := (Shading.FFunction <> nil) and ReadNumbers(Document, Dictionary, 'Domain', Shading.FDomain, False);
  Shading.FMatrix := Document.GetMatrix(Dictionary, 'Matrix');
end;

function ReadAxialOrRadial(Document: TPdfDocument; Dictionary: TPdfObject; Shading: TPdfShading): Boolean;
var
  Count: LongInt;
begin
  Result := False;
  if Shading.FFunction = nil then
    Exit;
  if Shading.FShadingType = 2 then
    Count := 4
  else
    Count := 6;
  if not ReadNumbers(Document, Dictionary, 'Coords', Shading.FCoordinates[0..Count - 1], True) then
    Exit;
  if (Shading.FShadingType = 3) and ((Shading.FCoordinates[2] < 0) or (Shading.FCoordinates[5] < 0)) then
    Exit;
  Shading.FDomain[0] := 0;
  Shading.FDomain[1] := 1;
  if not ReadNumbers(Document, Dictionary, 'Domain', Shading.FDomain[0..1], False) then
    Exit;
  ReadExtend(Document, Dictionary, Shading);
  Shading.FColorMap := TShadingColorMap.Create(Shading.FColorSpace, Shading.FFunction, Shading.FDomain[0],
    Shading.FDomain[1]);
  Result := True;
end;

{ The range of t in a mesh's Decode array, for the colour table. }
procedure MeshParameterRange(Document: TPdfDocument; Dictionary: TPdfObject; out Low, High: Double);
var
  Values: TPdfObject;
begin
  Low := 0;
  High := 1;
  Values := Document.GetArray(Dictionary, 'Decode');
  if (Values <> nil) and (Values.Count >= 6) then
  begin
    Low := Document.ArrayNumber(Values, 4, 0);
    High := Document.ArrayNumber(Values, 5, 1);
  end;
end;

function ReadMeshShading(Document: TPdfDocument; Dictionary: TPdfObject; Shading: TPdfShading): Boolean;
var
  Low, High: Double;
  ValueCount: LongInt;
begin
  Result := False;
  if Dictionary.Kind <> PdfStream then
    Exit;
  if Shading.FFunction <> nil then
  begin
    MeshParameterRange(Document, Dictionary, Low, High);
    ValueCount := 1;
  end
  else
  begin
    Low := 0;
    High := 1;
    ValueCount := Shading.FColorSpace.ComponentCount;
  end;
  if (ValueCount < 1) or (ValueCount > MaximumComponents) then
    Exit;
  Shading.FMesh := ReadShadingMesh(Document, Dictionary, Shading.FShadingType, ValueCount);
  if Shading.FMesh = nil then
    Exit;
  Shading.FColorMap := TShadingColorMap.Create(Shading.FColorSpace, Shading.FFunction, Low, High);
  Result := Shading.FColorMap.ValueCount = ValueCount;
end;

function LoadShading(Document: TPdfDocument; Value: TPdfObject; Lookup: TColorSpaceLookup): TPdfShading;
var
  Dictionary, FunctionObject: TPdfObject;
  Shading: TPdfShading;
  Loaded: Boolean;
begin
  Result := nil;
  if (Document = nil) or (Value = nil) then
    Exit;
  Dictionary := Document.Resolve(Value);
  if (Dictionary = nil) or not Dictionary.IsDictionaryLike then
    Exit;
  Shading := TPdfShading.Create;
  try
    Shading.FShadingType := ReadBoundedInteger(Document, Dictionary, 'ShadingType', 0);
    if (Shading.FShadingType < 1) or (Shading.FShadingType > 7) then
      Exit;
    Shading.FColorSpace := LoadColorSpace(Document, Document.Get(Dictionary, 'ColorSpace'), Lookup);
    if (Shading.FColorSpace = nil) or (Shading.FColorSpace.Family = FamilyPattern) or
      (Shading.FColorSpace.ComponentCount < 1) then
      Exit;
    FunctionObject := Document.Get(Dictionary, 'Function');
    if FunctionObject <> nil then
    begin
      Shading.FFunction := LoadFunction(Document, FunctionObject);
      if Shading.FFunction = nil then
        Exit;
    end;
    ReadBackground(Document, Dictionary, Shading);
    Shading.FHasBoundingBox := Document.GetRectangle(Dictionary, 'BBox', Shading.FBoundingBox);
    case Shading.FShadingType of
      1: Loaded := ReadFunctionShading(Document, Dictionary, Shading);
      2, 3: Loaded := ReadAxialOrRadial(Document, Dictionary, Shading);
    else
      Loaded := ReadMeshShading(Document, Dictionary, Shading);
    end;
    if Loaded then
    begin
      Result := Shading;
      Shading := nil;
    end;
  finally
    Shading.Free;
  end;
end;

{ Painting types 1 to 3: the colour of each pixel of a row. }

type
  TRowPainter = class
  public
    Shading: TPdfShading;
    { Device pixels to shading space. }
    DeviceToShading: TPdfMatrix;
    Colors: array of LongWord;
    Covered: array of Byte;
    { Fills Colors and Covered for Count pixels of row Y from X. }
    procedure PaintRow(Y, X, Count: LongInt); virtual; abstract;
  end;

  TFunctionRowPainter = class(TRowPainter)
  public
    { Device pixels to the function's domain. }
    DeviceToDomain: TPdfMatrix;
    Step: LongInt;
    function InsideDomain(const Point: TPdfPoint): Boolean;
    function ColorAt(const Point: TPdfPoint): LongWord;
    procedure PaintRow(Y, X, Count: LongInt); override;
  end;

  TAxialRowPainter = class(TRowPainter)
  public
    procedure PaintRow(Y, X, Count: LongInt); override;
  end;

  TRadialRowPainter = class(TRowPainter)
  public
    function ParameterAt(const Point: TPdfPoint; out Parameter: Double): Boolean;
    procedure PaintRow(Y, X, Count: LongInt); override;
  end;

function TFunctionRowPainter.InsideDomain(const Point: TPdfPoint): Boolean;
const
  Slack = 1e-9;
begin
  Result := (Point.X >= Min(Shading.FDomain[0], Shading.FDomain[1]) - Slack) and
    (Point.X <= Max(Shading.FDomain[0], Shading.FDomain[1]) + Slack) and
    (Point.Y >= Min(Shading.FDomain[2], Shading.FDomain[3]) - Slack) and
    (Point.Y <= Max(Shading.FDomain[2], Shading.FDomain[3]) + Slack);
end;

function TFunctionRowPainter.ColorAt(const Point: TPdfPoint): LongWord;
var
  Inputs: TFunctionValues;
begin
  FillChar(Inputs, SizeOf(Inputs), 0);
  Inputs[0] := Point.X;
  Inputs[1] := Point.Y;
  Result := ColorOfFunction(Shading.FColorSpace, Shading.FFunction, Inputs);
end;

function MixColors(First, Second: LongWord; Weight, Total: LongInt): LongWord;
var
  Channel, Shift: LongInt;
  FirstChannel, SecondChannel: LongInt;
begin
  Result := $FF000000;
  for Channel := 0 to 2 do
  begin
    Shift := 8 * Channel;
    FirstChannel := (First shr Shift) and $FF;
    SecondChannel := (Second shr Shift) and $FF;
    Result := Result or (LongWord(FirstChannel + (SecondChannel - FirstChannel) * Weight div Total) shl Shift);
  end;
end;

procedure TFunctionRowPainter.PaintRow(Y, X, Count: LongInt);
var
  Index, Start, Finish: LongInt;
  StartColor, FinishColor: LongWord;
begin
  for Index := 0 to Count - 1 do
    Covered[Index] := 255 * Ord(InsideDomain(ApplyMatrix(DeviceToDomain, X + Index + 0.5, Y + 0.5)));
  if Step <= 1 then
  begin
    for Index := 0 to Count - 1 do
      if Covered[Index] <> 0 then
        Colors[Index] := ColorAt(ApplyMatrix(DeviceToDomain, X + Index + 0.5, Y + 0.5));
    Exit;
  end;
  { Samples every Step pixels, colours between interpolated. }
  Start := 0;
  StartColor := ColorAt(ApplyMatrix(DeviceToDomain, X + 0.5, Y + 0.5));
  while Start < Count - 1 do
  begin
    Finish := Min(Start + Step, Count - 1);
    FinishColor := ColorAt(ApplyMatrix(DeviceToDomain, X + Finish + 0.5, Y + 0.5));
    for Index := Start to Finish - 1 do
      Colors[Index] := MixColors(StartColor, FinishColor, Index - Start, Finish - Start);
    Start := Finish;
    StartColor := FinishColor;
  end;
  Colors[Count - 1] := StartColor;
end;

procedure TAxialRowPainter.PaintRow(Y, X, Count: LongInt);
var
  Index: LongInt;
  StartX, StartY, DeltaX, DeltaY, LengthSquared, Position, Parameter: Double;
  Point: TPdfPoint;
begin
  StartX := Shading.FCoordinates[0];
  StartY := Shading.FCoordinates[1];
  DeltaX := Shading.FCoordinates[2] - StartX;
  DeltaY := Shading.FCoordinates[3] - StartY;
  LengthSquared := DeltaX * DeltaX + DeltaY * DeltaY;
  for Index := 0 to Count - 1 do
  begin
    Covered[Index] := 0;
    if LengthSquared <= 0 then
      Continue;
    Point := ApplyMatrix(DeviceToShading, X + Index + 0.5, Y + 0.5);
    Position := ((Point.X - StartX) * DeltaX + (Point.Y - StartY) * DeltaY) / LengthSquared;
    if IsNan(Position) then
      Continue;
    if Position < 0 then
    begin
      if not Shading.FExtendStart then
        Continue;
      Position := 0;
    end
    else if Position > 1 then
    begin
      if not Shading.FExtendEnd then
        Continue;
      Position := 1;
    end;
    Parameter := Shading.FDomain[0] + Position * (Shading.FDomain[1] - Shading.FDomain[0]);
    Colors[Index] := Shading.FColorMap.ColorOfParameter(Parameter);
    Covered[Index] := 255;
  end;
end;

{ The circle of parameter s has centre C0 + s (C1 - C0) and radius
  r0 + s (r1 - r0); a point lies on it where
  a s^2 - 2 b s + c = 0 with a = |C1 - C0|^2 - (r1 - r0)^2,
  b = (P - C0).(C1 - C0) + r0 (r1 - r0), c = |P - C0|^2 - r0^2. The
  larger s that is usable wins. }
function TRadialRowPainter.ParameterAt(const Point: TPdfPoint; out Parameter: Double): Boolean;
var
  CentreDeltaX, CentreDeltaY, RadiusDelta, OffsetX, OffsetY, A, B, C, Discriminant, Root: Double;
  Candidates: array[0..1] of Double;
  CandidateCount, Index: LongInt;
  S: Double;
begin
  Result := False;
  Parameter := 0;
  CentreDeltaX := Shading.FCoordinates[3] - Shading.FCoordinates[0];
  CentreDeltaY := Shading.FCoordinates[4] - Shading.FCoordinates[1];
  RadiusDelta := Shading.FCoordinates[5] - Shading.FCoordinates[2];
  OffsetX := Point.X - Shading.FCoordinates[0];
  OffsetY := Point.Y - Shading.FCoordinates[1];
  A := CentreDeltaX * CentreDeltaX + CentreDeltaY * CentreDeltaY - RadiusDelta * RadiusDelta;
  B := OffsetX * CentreDeltaX + OffsetY * CentreDeltaY + Shading.FCoordinates[2] * RadiusDelta;
  C := OffsetX * OffsetX + OffsetY * OffsetY - Shading.FCoordinates[2] * Shading.FCoordinates[2];
  CandidateCount := 0;
  if Abs(A) <= 1e-9 * (CentreDeltaX * CentreDeltaX + CentreDeltaY * CentreDeltaY + RadiusDelta * RadiusDelta) then
  begin
    if B = 0 then
      Exit;
    Candidates[0] := C / (2 * B);
    CandidateCount := 1;
  end
  else
  begin
    Discriminant := B * B - A * C;
    if Discriminant < 0 then
      Exit;
    Root := Sqrt(Discriminant);
    Candidates[0] := (B + Root) / A;
    Candidates[1] := (B - Root) / A;
    if Candidates[1] > Candidates[0] then
    begin
      S := Candidates[0];
      Candidates[0] := Candidates[1];
      Candidates[1] := S;
    end;
    CandidateCount := 2;
  end;
  for Index := 0 to CandidateCount - 1 do
  begin
    S := Candidates[Index];
    if IsNan(S) or (Shading.FCoordinates[2] + S * RadiusDelta < 0) then
      Continue;
    if S > 1 then
    begin
      if not Shading.FExtendEnd then
        Continue;
      S := 1;
    end
    else if S < 0 then
    begin
      if not Shading.FExtendStart then
        Continue;
      S := 0;
    end;
    Parameter := Shading.FDomain[0] + S * (Shading.FDomain[1] - Shading.FDomain[0]);
    Exit(True);
  end;
end;

procedure TRadialRowPainter.PaintRow(Y, X, Count: LongInt);
var
  Index: LongInt;
  Parameter: Double;
begin
  for Index := 0 to Count - 1 do
    if ParameterAt(ApplyMatrix(DeviceToShading, X + Index + 0.5, Y + 0.5), Parameter) then
    begin
      Colors[Index] := Shading.FColorMap.ColorOfParameter(Parameter);
      Covered[Index] := 255;
    end
    else
      Covered[Index] := 0;
end;

{ Emitting rows }

type
  TRowEmitter = record
    Target: TPaintTarget;
    Shading: TPdfShading;
    DeviceToShading: TPdfMatrix;
    CoverageBox: TPixelBox;
    Coverage: PByte;
    UseBackground: Boolean;
    Strength: array of Byte;
  end;

function MultiplyCoverage(First, Second: LongWord): Byte; inline;
var
  Product: LongWord;
begin
  Product := First * Second + 128;
  Result := (Product + (Product shr 8)) shr 8;
end;

{ Sends Count pixels of row Y from X to the raster: Colors and Covered as
  the shading left them, cut by BBox, filled with Background, times the
  caller's coverage. }
procedure EmitRow(var Emitter: TRowEmitter; Y, X, Count: LongInt; Colors: PLongWord; Covered: PByte);
var
  Index: LongInt;
  Point: TPdfPoint;
  Mask: PByte;
  AnyPainted: Boolean;
begin
  if Length(Emitter.Strength) < Count then
    SetLength(Emitter.Strength, Count);
  Mask := nil;
  if Emitter.Coverage <> nil then
    Mask := Emitter.Coverage + SizeInt(Y - Emitter.CoverageBox.Top) *
      (Emitter.CoverageBox.Right - Emitter.CoverageBox.Left) + (X - Emitter.CoverageBox.Left);
  AnyPainted := False;
  for Index := 0 to Count - 1 do
  begin
    if Emitter.Shading.FHasBoundingBox then
    begin
      Point := ApplyMatrix(Emitter.DeviceToShading, X + Index + 0.5, Y + 0.5);
      if not PointInRectangle(Emitter.Shading.FBoundingBox, Point.X, Point.Y) then
      begin
        Emitter.Strength[Index] := 0;
        Continue;
      end;
    end;
    if Covered[Index] = 0 then
    begin
      if not (Emitter.UseBackground and Emitter.Shading.FHasBackground) then
      begin
        Emitter.Strength[Index] := 0;
        Continue;
      end;
      Colors[Index] := Emitter.Shading.FBackground;
      Covered[Index] := 255;
    end;
    if Mask <> nil then
      Emitter.Strength[Index] := MultiplyCoverage(Covered[Index], Mask[Index])
    else
      Emitter.Strength[Index] := Covered[Index];
    if Emitter.Strength[Index] <> 0 then
      AnyPainted := True;
  end;
  if AnyPainted then
    PaintSpan(Emitter.Target, Y, X, Count, @Emitter.Strength[0], Colors, 0);
end;

function MakePainter(Shading: TPdfShading; const DeviceToShading: TPdfMatrix; Area: Int64): TRowPainter;
var
  DomainToShading, ShadingToDomain: TPdfMatrix;
  FunctionPainter: TFunctionRowPainter;
begin
  Result := nil;
  case Shading.FShadingType of
    1:
      begin
        DomainToShading := Shading.FMatrix;
        if not InvertMatrix(DomainToShading, ShadingToDomain) then
          Exit;
        FunctionPainter := TFunctionRowPainter.Create;
        FunctionPainter.DeviceToDomain := MultiplyMatrices(DeviceToShading, ShadingToDomain);
        FunctionPainter.Step := 1;
        if Area > DirectSampleLimit then
          FunctionPainter.Step := Min(8, Ceil(Area / DirectSampleLimit));
        Result := FunctionPainter;
      end;
    2: Result := TAxialRowPainter.Create;
    3: Result := TRadialRowPainter.Create;
  end;
  Result.Shading := Shading;
  Result.DeviceToShading := DeviceToShading;
end;

procedure PaintByRows(var Emitter: TRowEmitter; const Area: TPixelBox);
var
  Painter: TRowPainter;
  Width, Y: LongInt;
begin
  Width := Area.Right - Area.Left;
  Painter := MakePainter(Emitter.Shading, Emitter.DeviceToShading, Int64(Width) * (Area.Bottom - Area.Top));
  if Painter = nil then
    Exit;
  try
    SetLength(Painter.Colors, Width);
    SetLength(Painter.Covered, Width);
    for Y := Area.Top to Area.Bottom - 1 do
    begin
      Painter.PaintRow(Y, Area.Left, Width);
      EmitRow(Emitter, Y, Area.Left, Width, @Painter.Colors[0], @Painter.Covered[0]);
    end;
  finally
    Painter.Free;
  end;
end;

procedure PaintMesh(var Emitter: TRowEmitter; const Area: TPixelBox; const ShadingToDevice: TPdfMatrix);
var
  Canvas: TShadingCanvas;
  Width, BandHeight, BandTop, Y: LongInt;
  Band: TPixelBox;
  Offset: SizeInt;
begin
  Width := Area.Right - Area.Left;
  BandHeight := Max(1, Min(Area.Bottom - Area.Top, BandPixelLimit div Width));
  Canvas := TShadingCanvas.Create(Emitter.Shading.FColorMap);
  try
    BandTop := Area.Top;
    while BandTop < Area.Bottom do
    begin
      Band := PixelBox(Area.Left, BandTop, Area.Right, Min(Area.Bottom, BandTop + BandHeight));
      Canvas.Start(Band);
      Canvas.DrawMesh(Emitter.Shading.FMesh, ShadingToDevice);
      for Y := Band.Top to Band.Bottom - 1 do
      begin
        Offset := SizeInt(Y - Band.Top) * Width;
        EmitRow(Emitter, Y, Area.Left, Width, @Canvas.Colors[Offset], @Canvas.Covered[Offset]);
      end;
      BandTop := Band.Bottom;
    end;
  finally
    Canvas.Free;
  end;
end;

procedure PaintShading(const Target: TPaintTarget; Shading: TPdfShading; const ShadingToDevice: TPdfMatrix;
  const CoverageBox: TPixelBox; Coverage: PByte; UseBackground: Boolean);
var
  Emitter: TRowEmitter;
  Area: TPixelBox;
begin
  if (Shading = nil) or (Target.Raster = nil) or not IsFiniteMatrix(ShadingToDevice) then
    Exit;
  Area := IntersectBoxes(CoverageBox, Target.Box);
  Area := IntersectBoxes(Area, Target.Raster.Bounds);
  if IsEmptyBox(Area) then
    Exit;
  Emitter.Target := Target;
  Emitter.Shading := Shading;
  if not InvertMatrix(ShadingToDevice, Emitter.DeviceToShading) then
    Exit;
  Emitter.CoverageBox := CoverageBox;
  Emitter.Coverage := Coverage;
  Emitter.UseBackground := UseBackground;
  Emitter.Strength := nil;
  if Shading.FShadingType <= 3 then
    PaintByRows(Emitter, Area)
  else
    PaintMesh(Emitter, Area, ShadingToDevice);
end;

end.
