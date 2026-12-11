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
  Colour spaces (ISO 32000-1, 8.6): every colour becomes sRGB for
  drawing.

  DeviceGray, DeviceRGB and DeviceCMYK (CMYK as printed inks look: the
  eight mixtures of cyan, magenta and yellow have the sRGB colours of
  typical process inks on paper, a colour in between is interpolated
  among them, and black ink darkens towards its own colour); CalGray and CalRGB
  through their gamma and matrix to XYZ, adapted to D65 sRGB; Lab
  through its white point; ICCBased as its alternate space (or the
  device space of its component count); Indexed through its lookup
  table; Separation and DeviceN through the tint transform to the
  alternate space (the colourant /All as black ink, /None as nothing,
  which IsInvisible tells); Pattern, with the base space of uncoloured
  patterns.

  Spaces are classes; the device spaces are shared instances never
  freed, the others belong to whoever loaded them. Loading is bounded:
  spaces nest at most MaximumSpaceDepth deep and a lookup table holds at
  most 256 entries.
}
unit Pdf.ColorSpaces;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.Objects,
  Pdf.Document,
  Pdf.Functions;

const
  MaximumComponents = 32;
  MaximumSpaceDepth = 8;

type
  TColorComponents = array[0..MaximumComponents - 1] of Double;

  TColorSpaceFamily = (FamilyGray, FamilyRgb, FamilyCmyk, FamilyCalGray, FamilyCalRgb, FamilyLab, FamilyIccBased,
    FamilyIndexed, FamilySeparation, FamilyDeviceN, FamilyPattern);

  TRgb = record
    Red: Double;
    Green: Double;
    Blue: Double;
  end;

  TPdfColorSpace = class
  protected
    FFamily: TColorSpaceFamily;
    FComponentCount: LongInt;
    FShared: Boolean;
  public
    function ToRgb(const Components: TColorComponents): TRgb; virtual; abstract;
    { The colour a space starts with (black, or tint 1, or index 0). }
    procedure InitialColor(out Components: TColorComponents); virtual;
    { An image's default Decode range for component Index. }
    procedure DefaultDecode(Index, BitsPerComponent: LongInt; out Low, High: Double); virtual;
    { Painting in it changes nothing (a Separation of /None). }
    function IsInvisible: Boolean; virtual;
    property Family: TColorSpaceFamily read FFamily;
    property ComponentCount: LongInt read FComponentCount;
    property Shared: Boolean read FShared;
  end;

  TPatternColorSpace = class(TPdfColorSpace)
  public
    { The space of an uncoloured pattern's colour, or nil. }
    Base: TPdfColorSpace;
    constructor Create(BaseSpace: TPdfColorSpace);
    destructor Destroy; override;
    function ToRgb(const Components: TColorComponents): TRgb; override;
  end;

  { Finds a named colour space in the current resources (nil if absent). }
  TColorSpaceLookup = function(const Name: string): TPdfObject of object;

function DeviceGraySpace: TPdfColorSpace;
function DeviceRgbSpace: TPdfColorSpace;
function DeviceCmykSpace: TPdfColorSpace;
{ The space Value names or describes; nil if it cannot be read. }
function LoadColorSpace(Document: TPdfDocument; Value: TPdfObject; Lookup: TColorSpaceLookup;
  Depth: LongInt = 0): TPdfColorSpace;
procedure FreeColorSpace(var Space: TPdfColorSpace);
function CmykToRgb(Cyan, Magenta, Yellow, Black: Double): TRgb;

implementation

uses
  Math;

type
  TDeviceGraySpace = class(TPdfColorSpace)
    function ToRgb(const Components: TColorComponents): TRgb; override;
  end;

  TDeviceRgbSpace = class(TPdfColorSpace)
    function ToRgb(const Components: TColorComponents): TRgb; override;
  end;

  TDeviceCmykSpace = class(TPdfColorSpace)
    function ToRgb(const Components: TColorComponents): TRgb; override;
    procedure InitialColor(out Components: TColorComponents); override;
  end;

  TCalibratedSpace = class(TPdfColorSpace)
  private
    WhitePoint: array[0..2] of Double;
    Gamma: array[0..2] of Double;
    Matrix: array[0..8] of Double;
  public
    function ToRgb(const Components: TColorComponents): TRgb; override;
  end;

  TLabSpace = class(TPdfColorSpace)
  private
    WhitePoint: array[0..2] of Double;
    Range: array[0..3] of Double;
  public
    function ToRgb(const Components: TColorComponents): TRgb; override;
    procedure InitialColor(out Components: TColorComponents); override;
    procedure DefaultDecode(Index, BitsPerComponent: LongInt; out Low, High: Double); override;
  end;

  TAlternateSpace = class(TPdfColorSpace)
  private
    Alternate: TPdfColorSpace;
  public
    destructor Destroy; override;
  end;

  TIccBasedSpace = class(TAlternateSpace)
  private
    Ranges: array[0..2 * MaximumComponents - 1] of Double;
  public
    function ToRgb(const Components: TColorComponents): TRgb; override;
    procedure DefaultDecode(Index, BitsPerComponent: LongInt; out Low, High: Double); override;
  end;

  TIndexedSpace = class(TAlternateSpace)
  private
    HighestIndex: LongInt;
    Table: array of TRgb;
  public
    function ToRgb(const Components: TColorComponents): TRgb; override;
    procedure InitialColor(out Components: TColorComponents); override;
    procedure DefaultDecode(Index, BitsPerComponent: LongInt; out Low, High: Double); override;
  end;

  TTintSpace = class(TAlternateSpace)
  private
    TintTransform: TPdfFunction;
    AllInk: Boolean;
    NoInk: Boolean;
    { One-component spaces: 256 tints worked out once. }
    Cache: array of TRgb;
  public
    destructor Destroy; override;
    function ToRgbUncached(const Components: TColorComponents): TRgb;
    function ToRgb(const Components: TColorComponents): TRgb; override;
    procedure InitialColor(out Components: TColorComponents); override;
    function IsInvisible: Boolean; override;
  end;

var
  SharedGray, SharedRgb, SharedCmyk: TPdfColorSpace;

function Clamp(Value: Double): Double; inline;
begin
  if IsNan(Value) or (Value < 0) then
    Result := 0
  else if Value > 1 then
    Result := 1
  else
    Result := Value;
end;

function MakeRgb(Red, Green, Blue: Double): TRgb; inline;
begin
  Result.Red := Clamp(Red);
  Result.Green := Clamp(Green);
  Result.Blue := Clamp(Blue);
end;

const
  { Paper, C, M, CM, Y, CY, MY, CMY (index: C + 2 M + 4 Y), as sRGB. }
  InkMixtures: array[0..7, 0..2] of Double = (
    (1, 1, 1), (0, 0.682, 0.937), (0.925, 0, 0.549), (0.180, 0.192, 0.573),
    (1, 0.949, 0), (0, 0.651, 0.314), (0.929, 0.110, 0.141), (0.137, 0.122, 0.125));
  { What full black ink leaves of the colour under it. }
  BlackInk: array[0..2] of Double = (0.137, 0.122, 0.125);

function CmykToRgb(Cyan, Magenta, Yellow, Black: Double): TRgb;
var
  Corner, Channel: LongInt;
  Weight: Double;
  Mixed: array[0..2] of Double;
  C, M, Y, K: Double;
begin
  C := Clamp(Cyan);
  M := Clamp(Magenta);
  Y := Clamp(Yellow);
  K := Clamp(Black);
  for Channel := 0 to 2 do
    Mixed[Channel] := 0;
  for Corner := 0 to 7 do
  begin
    if Corner and 1 <> 0 then Weight := C else Weight := 1 - C;
    if Corner and 2 <> 0 then Weight := Weight * M else Weight := Weight * (1 - M);
    if Corner and 4 <> 0 then Weight := Weight * Y else Weight := Weight * (1 - Y);
    if Weight = 0 then
      Continue;
    for Channel := 0 to 2 do
      Mixed[Channel] := Mixed[Channel] + Weight * InkMixtures[Corner, Channel];
  end;
  for Channel := 0 to 2 do
    Mixed[Channel] := Mixed[Channel] * (1 - K + K * BlackInk[Channel]);
  Result := MakeRgb(Mixed[0], Mixed[1], Mixed[2]);
end;

{ XYZ (any white) to sRGB, with a simple von Kries-like scaling to D65. }
function XyzToRgb(X, Y, Z: Double; const White: array of Double): TRgb;
var
  Red, Green, Blue: Double;

  function Encode(Linear: Double): Double;
  begin
    Linear := Clamp(Linear);
    if Linear <= 0.0031308 then
      Result := 12.92 * Linear
    else
      Result := 1.055 * Power(Linear, 1 / 2.4) - 0.055;
  end;

begin
  if (White[0] > 0) and (White[2] > 0) then
  begin
    X := X * 0.9505 / White[0];
    Z := Z * 1.089 / White[2];
  end;
  Red := 3.2406 * X - 1.5372 * Y - 0.4986 * Z;
  Green := -0.9689 * X + 1.8758 * Y + 0.0415 * Z;
  Blue := 0.0557 * X - 0.2040 * Y + 1.0570 * Z;
  Result := MakeRgb(Encode(Red), Encode(Green), Encode(Blue));
end;

procedure TPdfColorSpace.InitialColor(out Components: TColorComponents);
begin
  FillChar(Components, SizeOf(Components), 0);
end;

procedure TPdfColorSpace.DefaultDecode(Index, BitsPerComponent: LongInt; out Low, High: Double);
begin
  Low := 0;
  High := 1;
end;

function TPdfColorSpace.IsInvisible: Boolean;
begin
  Result := False;
end;

function TDeviceGraySpace.ToRgb(const Components: TColorComponents): TRgb;
begin
  Result := MakeRgb(Components[0], Components[0], Components[0]);
end;

function TDeviceRgbSpace.ToRgb(const Components: TColorComponents): TRgb;
begin
  Result := MakeRgb(Components[0], Components[1], Components[2]);
end;

function TDeviceCmykSpace.ToRgb(const Components: TColorComponents): TRgb;
begin
  Result := CmykToRgb(Components[0], Components[1], Components[2], Components[3]);
end;

procedure TDeviceCmykSpace.InitialColor(out Components: TColorComponents);
begin
  FillChar(Components, SizeOf(Components), 0);
  Components[3] := 1;
end;

function TCalibratedSpace.ToRgb(const Components: TColorComponents): TRgb;
var
  A, B, C, X, Y, Z: Double;
begin
  if FComponentCount = 1 then
  begin
    A := Power(Clamp(Components[0]), Gamma[0]);
    X := WhitePoint[0] * A;
    Y := WhitePoint[1] * A;
    Z := WhitePoint[2] * A;
  end
  else
  begin
    A := Power(Clamp(Components[0]), Gamma[0]);
    B := Power(Clamp(Components[1]), Gamma[1]);
    C := Power(Clamp(Components[2]), Gamma[2]);
    X := Matrix[0] * A + Matrix[3] * B + Matrix[6] * C;
    Y := Matrix[1] * A + Matrix[4] * B + Matrix[7] * C;
    Z := Matrix[2] * A + Matrix[5] * B + Matrix[8] * C;
  end;
  Result := XyzToRgb(X, Y, Z, WhitePoint);
end;

function TLabSpace.ToRgb(const Components: TColorComponents): TRgb;
var
  L, A, B, M, X, Y, Z: Double;

  function Inverse(Value: Double): Double;
  begin
    if Value >= 6 / 29 then
      Result := Value * Value * Value
    else
      Result := 108 / 841 * (Value - 4 / 29);
  end;

begin
  L := Components[0];
  A := Max(Range[0], Min(Range[1], Components[1]));
  B := Max(Range[2], Min(Range[3], Components[2]));
  M := (L + 16) / 116;
  X := WhitePoint[0] * Inverse(M + A / 500);
  Y := WhitePoint[1] * Inverse(M);
  Z := WhitePoint[2] * Inverse(M - B / 200);
  Result := XyzToRgb(X, Y, Z, WhitePoint);
end;

procedure TLabSpace.InitialColor(out Components: TColorComponents);
begin
  FillChar(Components, SizeOf(Components), 0);
  Components[1] := Max(Range[0], Min(Range[1], 0));
  Components[2] := Max(Range[2], Min(Range[3], 0));
end;

procedure TLabSpace.DefaultDecode(Index, BitsPerComponent: LongInt; out Low, High: Double);
begin
  case Index of
    0:
      begin
        Low := 0;
        High := 100;
      end;
    1:
      begin
        Low := Range[0];
        High := Range[1];
      end;
  else
    begin
      Low := Range[2];
      High := Range[3];
    end;
  end;
end;

destructor TAlternateSpace.Destroy;
begin
  FreeColorSpace(Alternate);
  inherited Destroy;
end;

function TIccBasedSpace.ToRgb(const Components: TColorComponents): TRgb;
begin
  Result := Alternate.ToRgb(Components);
end;

procedure TIccBasedSpace.DefaultDecode(Index, BitsPerComponent: LongInt; out Low, High: Double);
begin
  if Index < MaximumComponents then
  begin
    Low := Ranges[2 * Index];
    High := Ranges[2 * Index + 1];
  end
  else
    inherited DefaultDecode(Index, BitsPerComponent, Low, High);
end;

function TIndexedSpace.ToRgb(const Components: TColorComponents): TRgb;
var
  Index: LongInt;
begin
  if IsNan(Components[0]) then
    Index := 0
  else
    Index := Round(Max(0, Min(HighestIndex, Components[0])));
  if Index < Length(Table) then
    Result := Table[Index]
  else
    Result := MakeRgb(0, 0, 0);
end;

procedure TIndexedSpace.InitialColor(out Components: TColorComponents);
begin
  FillChar(Components, SizeOf(Components), 0);
end;

procedure TIndexedSpace.DefaultDecode(Index, BitsPerComponent: LongInt; out Low, High: Double);
begin
  Low := 0;
  High := (1 shl BitsPerComponent) - 1;
end;

destructor TTintSpace.Destroy;
begin
  TintTransform.Free;
  inherited Destroy;
end;

function TTintSpace.ToRgb(const Components: TColorComponents): TRgb;
begin
  if AllInk then
    Exit(MakeRgb(1 - Components[0], 1 - Components[0], 1 - Components[0]));
  if (FComponentCount = 1) and (Cache <> nil) then
    Exit(Cache[Round(Clamp(Components[0]) * 255)]);
  Result := ToRgbUncached(Components);
end;

function TTintSpace.ToRgbUncached(const Components: TColorComponents): TRgb;
var
  Inputs, Outputs: TFunctionValues;
  Index: LongInt;
  AlternateComponents: TColorComponents;
begin
  if TintTransform = nil then
    Exit(MakeRgb(1 - Clamp(Components[0]), 1 - Clamp(Components[0]), 1 - Clamp(Components[0])));
  FillChar(Inputs, SizeOf(Inputs), 0);
  FillChar(Outputs, SizeOf(Outputs), 0);
  for Index := 0 to FComponentCount - 1 do
    if Index < MaximumOutputs then
      Inputs[Index] := Components[Index];
  TintTransform.Evaluate(Inputs, Outputs);
  FillChar(AlternateComponents, SizeOf(AlternateComponents), 0);
  for Index := 0 to MaximumOutputs - 1 do
    AlternateComponents[Index] := Outputs[Index];
  Result := Alternate.ToRgb(AlternateComponents);
end;

procedure TTintSpace.InitialColor(out Components: TColorComponents);
var
  Index: LongInt;
begin
  FillChar(Components, SizeOf(Components), 0);
  for Index := 0 to FComponentCount - 1 do
    Components[Index] := 1;
end;

function TTintSpace.IsInvisible: Boolean;
begin
  Result := NoInk;
end;

constructor TPatternColorSpace.Create(BaseSpace: TPdfColorSpace);
begin
  inherited Create;
  FFamily := FamilyPattern;
  FComponentCount := 1;
  Base := BaseSpace;
  if Base <> nil then
    FComponentCount := Base.ComponentCount;
end;

destructor TPatternColorSpace.Destroy;
begin
  FreeColorSpace(Base);
  inherited Destroy;
end;

function TPatternColorSpace.ToRgb(const Components: TColorComponents): TRgb;
begin
  if Base <> nil then
    Result := Base.ToRgb(Components)
  else
    Result := MakeRgb(0, 0, 0);
end;

function MakeShared(Space: TPdfColorSpace; Family: TColorSpaceFamily; Count: LongInt): TPdfColorSpace;
begin
  Space.FFamily := Family;
  Space.FComponentCount := Count;
  Space.FShared := True;
  Result := Space;
end;

function DeviceGraySpace: TPdfColorSpace;
begin
  Result := SharedGray;
end;

function DeviceRgbSpace: TPdfColorSpace;
begin
  Result := SharedRgb;
end;

function DeviceCmykSpace: TPdfColorSpace;
begin
  Result := SharedCmyk;
end;

procedure FreeColorSpace(var Space: TPdfColorSpace);
begin
  if (Space <> nil) and not Space.Shared then
    Space.Free;
  Space := nil;
end;

function DeviceSpaceOfName(const Name: string): TPdfColorSpace;
begin
  if (Name = 'DeviceGray') or (Name = 'G') or (Name = 'CalGray') then
    Result := SharedGray
  else if (Name = 'DeviceRGB') or (Name = 'RGB') or (Name = 'CalRGB') then
    Result := SharedRgb
  else if (Name = 'DeviceCMYK') or (Name = 'CMYK') then
    Result := SharedCmyk
  else
    Result := nil;
end;

function DeviceSpaceOfCount(Count: LongInt): TPdfColorSpace;
begin
  case Count of
    1: Result := SharedGray;
    4: Result := SharedCmyk;
  else
    Result := SharedRgb;
  end;
end;

procedure ReadTriple(Document: TPdfDocument; Dictionary: TPdfObject; const Key: string; var Values: array of Double);
var
  Items: TPdfObject;
  Index: LongInt;
begin
  Items := Document.GetArray(Dictionary, Key);
  if Items = nil then
    Exit;
  for Index := 0 to High(Values) do
    if Index < Items.Count then
      Values[Index] := Document.ArrayNumber(Items, Index, Values[Index]);
end;

function LoadCalibrated(Document: TPdfDocument; Dictionary: TPdfObject; Count: LongInt): TPdfColorSpace;
var
  Space: TCalibratedSpace;
  GammaObject: TPdfObject;
  Index: LongInt;
begin
  Space := TCalibratedSpace.Create;
  if Count = 1 then
    Space.FFamily := FamilyCalGray
  else
    Space.FFamily := FamilyCalRgb;
  Space.FComponentCount := Count;
  Space.WhitePoint[0] := 0.9505;
  Space.WhitePoint[1] := 1;
  Space.WhitePoint[2] := 1.089;
  ReadTriple(Document, Dictionary, 'WhitePoint', Space.WhitePoint);
  for Index := 0 to 2 do
    Space.Gamma[Index] := 1;
  GammaObject := Document.Get(Dictionary, 'Gamma');
  if (GammaObject <> nil) and (GammaObject.Kind = PdfNumber) then
    for Index := 0 to 2 do
      Space.Gamma[Index] := GammaObject.NumberValue
  else
    ReadTriple(Document, Dictionary, 'Gamma', Space.Gamma);
  for Index := 0 to 8 do
    Space.Matrix[Index] := 0;
  Space.Matrix[0] := 1;
  Space.Matrix[4] := 1;
  Space.Matrix[8] := 1;
  ReadTriple(Document, Dictionary, 'Matrix', Space.Matrix);
  for Index := 0 to 2 do
    if (Space.Gamma[Index] <= 0) or (Space.Gamma[Index] > 10) then
      Space.Gamma[Index] := 1;
  Result := Space;
end;

function LoadLab(Document: TPdfDocument; Dictionary: TPdfObject): TPdfColorSpace;
var
  Space: TLabSpace;
begin
  Space := TLabSpace.Create;
  Space.FFamily := FamilyLab;
  Space.FComponentCount := 3;
  Space.WhitePoint[0] := 0.9505;
  Space.WhitePoint[1] := 1;
  Space.WhitePoint[2] := 1.089;
  ReadTriple(Document, Dictionary, 'WhitePoint', Space.WhitePoint);
  Space.Range[0] := -100;
  Space.Range[1] := 100;
  Space.Range[2] := -100;
  Space.Range[3] := 100;
  ReadTriple(Document, Dictionary, 'Range', Space.Range);
  Result := Space;
end;

function LoadIndexed(Document: TPdfDocument; Description: TPdfObject; Lookup: TColorSpaceLookup;
  Depth: LongInt): TPdfColorSpace;
var
  Space: TIndexedSpace;
  TableObject: TPdfObject;
  Bytes: TBytes;
  Index, Component, Count: LongInt;
  Components: TColorComponents;
begin
  Result := nil;
  if Description.Count < 4 then
    Exit;
  Space := TIndexedSpace.Create;
  Space.FFamily := FamilyIndexed;
  Space.FComponentCount := 1;
  Space.Alternate := LoadColorSpace(Document, Description[1], Lookup, Depth + 1);
  if (Space.Alternate = nil) or (Space.Alternate.Family in [FamilyIndexed, FamilyPattern]) then
  begin
    Space.Free;
    Exit;
  end;
  Space.HighestIndex := Trunc(Max(0, Min(255, Document.ArrayNumber(Description, 2, 0))));
  TableObject := Document.ArrayItem(Description, 3);
  Bytes := nil;
  if TableObject <> nil then
  begin
    if TableObject.Kind = PdfString then
    begin
      SetLength(Bytes, Length(TableObject.Text));
      if Length(Bytes) > 0 then
        Move(TableObject.Text[1], Bytes[0], Length(Bytes));
    end
    else if TableObject.Kind = PdfStream then
      Bytes := Document.StreamData(TableObject);
  end;
  Count := Space.Alternate.ComponentCount;
  SetLength(Space.Table, Space.HighestIndex + 1);
  for Index := 0 to Space.HighestIndex do
  begin
    FillChar(Components, SizeOf(Components), 0);
    for Component := 0 to Count - 1 do
      if Index * Count + Component < Length(Bytes) then
      begin
        if Space.Alternate.Family = FamilyLab then
        begin
          if Component = 0 then
            Components[0] := Bytes[Index * Count] / 255 * 100
          else
            Components[Component] := Bytes[Index * Count + Component] - 128.0;
        end
        else
          Components[Component] := Bytes[Index * Count + Component] / 255;
      end;
    Space.Table[Index] := Space.Alternate.ToRgb(Components);
  end;
  Result := Space;
end;

function LoadTint(Document: TPdfDocument; Description: TPdfObject; Lookup: TColorSpaceLookup;
  Depth: LongInt; IsDeviceN: Boolean): TPdfColorSpace;
var
  Space: TTintSpace;
  Names: TPdfObject;
  Index: LongInt;
  Components: TColorComponents;
  AllNone: Boolean;
begin
  Result := nil;
  if Description.Count < 4 then
    Exit;
  Space := TTintSpace.Create;
  Names := Document.ArrayItem(Description, 1);
  if IsDeviceN then
  begin
    Space.FFamily := FamilyDeviceN;
    if (Names = nil) or (Names.Kind <> PdfArray) or (Names.Count < 1) or (Names.Count > MaximumComponents) then
    begin
      Space.Free;
      Exit;
    end;
    Space.FComponentCount := Names.Count;
    AllNone := True;
    for Index := 0 to Names.Count - 1 do
      if not Document.ArrayItem(Names, Index).IsName('None') then
        AllNone := False;
    Space.NoInk := AllNone;
  end
  else
  begin
    Space.FFamily := FamilySeparation;
    Space.FComponentCount := 1;
    if Names <> nil then
    begin
      Space.AllInk := Names.IsName('All');
      Space.NoInk := Names.IsName('None');
    end;
  end;
  Space.Alternate := LoadColorSpace(Document, Description[2], Lookup, Depth + 1);
  if (Space.Alternate = nil) or (Space.Alternate.Family in [FamilyIndexed, FamilyPattern, FamilySeparation,
    FamilyDeviceN]) then
  begin
    FreeColorSpace(Space.Alternate);
    Space.Alternate := DeviceGraySpace;
  end;
  Space.TintTransform := LoadFunction(Document, Description[3]);
  if (Space.FComponentCount = 1) and (Space.TintTransform <> nil) and not Space.AllInk then
  begin
    SetLength(Space.Cache, 256);
    FillChar(Components, SizeOf(Components), 0);
    for Index := 0 to 255 do
    begin
      Components[0] := Index / 255;
      Space.Cache[Index] := Space.ToRgbUncached(Components);
    end;
  end;
  Result := Space;
end;

function LoadColorSpace(Document: TPdfDocument; Value: TPdfObject; Lookup: TColorSpaceLookup;
  Depth: LongInt): TPdfColorSpace;
var
  Description, Named, Dictionary, Ranges: TPdfObject;
  Family: string;
  Count, Index: LongInt;
  Space: TIccBasedSpace;
begin
  Result := nil;
  if Depth > MaximumSpaceDepth then
    Exit;
  Description := Document.Resolve(Value);
  if Description = nil then
    Exit;
  if Description.Kind = PdfName then
  begin
    Result := DeviceSpaceOfName(Description.Text);
    if Result <> nil then
      Exit;
    if Description.Text = 'Pattern' then
      Exit(TPatternColorSpace.Create(nil));
    if Assigned(Lookup) then
    begin
      Named := Lookup(Description.Text);
      if (Named <> nil) and (Document.Resolve(Named) <> Description) then
        Result := LoadColorSpace(Document, Named, Lookup, Depth + 1);
    end;
    Exit;
  end;
  if (Description.Kind <> PdfArray) or (Description.Count = 0) then
    Exit;
  Family := '';
  if Document.ArrayItem(Description, 0) <> nil then
    Family := Document.ArrayItem(Description, 0).Text;
  Dictionary := Document.ArrayItem(Description, 1);
  if (Family = 'CalGray') or (Family = 'CalRGB') then
  begin
    if Family = 'CalGray' then
      Count := 1
    else
      Count := 3;
    if (Dictionary <> nil) and Dictionary.IsDictionaryLike then
      Result := LoadCalibrated(Document, Dictionary, Count)
    else
      Result := DeviceSpaceOfCount(Count);
  end
  else if Family = 'Lab' then
    Result := LoadLab(Document, Dictionary)
  else if Family = 'ICCBased' then
  begin
    if (Dictionary = nil) or (Dictionary.Kind <> PdfStream) then
      Exit;
    Count := Document.GetInteger(Dictionary, 'N', 0);
    if not (Count in [1, 3, 4]) then
      Exit;
    Space := TIccBasedSpace.Create;
    Space.FFamily := FamilyIccBased;
    Space.FComponentCount := Count;
    Space.Alternate := LoadColorSpace(Document, Dictionary.Find('Alternate'), Lookup, Depth + 1);
    if (Space.Alternate = nil) or (Space.Alternate.ComponentCount <> Count) then
    begin
      FreeColorSpace(Space.Alternate);
      Space.Alternate := DeviceSpaceOfCount(Count);
    end;
    for Index := 0 to MaximumComponents - 1 do
    begin
      Space.Ranges[2 * Index] := 0;
      Space.Ranges[2 * Index + 1] := 1;
    end;
    Ranges := Document.GetArray(Dictionary, 'Range');
    if Ranges <> nil then
      for Index := 0 to Min(Ranges.Count, 2 * MaximumComponents) - 1 do
        Space.Ranges[Index] := Document.ArrayNumber(Ranges, Index, Space.Ranges[Index]);
    Result := Space;
  end
  else if (Family = 'Indexed') or (Family = 'I') then
    Result := LoadIndexed(Document, Description, Lookup, Depth)
  else if Family = 'Separation' then
    Result := LoadTint(Document, Description, Lookup, Depth, False)
  else if Family = 'DeviceN' then
    Result := LoadTint(Document, Description, Lookup, Depth, True)
  else if Family = 'Pattern' then
  begin
    if Description.Count > 1 then
      Result := TPatternColorSpace.Create(LoadColorSpace(Document, Description[1], Lookup, Depth + 1))
    else
      Result := TPatternColorSpace.Create(nil);
  end
  else
    Result := DeviceSpaceOfName(Family);
end;

initialization
  SharedGray := MakeShared(TDeviceGraySpace.Create, FamilyGray, 1);
  SharedRgb := MakeShared(TDeviceRgbSpace.Create, FamilyRgb, 3);
  SharedCmyk := MakeShared(TDeviceCmykSpace.Create, FamilyCmyk, 4);

finalization
  SharedGray.Free;
  SharedRgb.Free;
  SharedCmyk.Free;

end.
