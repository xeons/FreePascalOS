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
  SVG filter elements (Filter Effects 1, sections 9 to 15) turned into
  filter graphs (Svg.FilterGraphs) for an element's bounding box.

  The graph's coordinates are CSS (user space) pixels from the bounding
  box's origin. filterUnits (objectBoundingBox by default: -10%, -10%,
  120%, 120%) place the filter region, primitiveUnits (userSpaceOnUse by
  default) the primitives' subregions and lengths; user space
  percentages are of the viewport. A primitive's subregion defaults to
  the union of the subregions of the results it takes, else the filter
  region. Colours and color-interpolation-filters come from the
  elements' computed styles (presentation attributes included), or from
  their attributes when they have none.

  The elements are reached through a TFilterElementSource, so the same
  builder serves libsvg's nodes and libweb's DOM.
}
unit Svg.FilterBuilder;

{$mode objfpc}
{$H+}

interface

uses
  Css.ComputedStyle, Svg.FilterGraphs;

type
  { How the builder reads elements (whatever objects they are). }
  TFilterElementSource = class
  public
    function IsSvg(Element: TObject): Boolean; virtual; abstract;
    function LocalName(Element: TObject): string; virtual; abstract;
    function HasAttribute(Element: TObject; const Name: string): Boolean; virtual; abstract;
    function Attribute(Element: TObject; const Name: string): string; virtual; abstract;
    function Parent(Element: TObject): TObject; virtual; abstract;
    { Element children only. }
    function FirstChild(Element: TObject): TObject; virtual; abstract;
    function NextSibling(Element: TObject): TObject; virtual; abstract;
    { The computed style, nil when there is none. }
    function Style(Element: TObject): TCssComputedStyle; virtual; abstract;
    { An SVG element of that local name. }
    function Named(Element: TObject; const Name: string): Boolean;
  end;

{ The graph of the filter element Filter for a bounding box at BoxX,
  BoxY (user space) of BoxWidth by BoxHeight, in a viewport of
  ViewportWidth by ViewportHeight. }
procedure BuildFilterGraph(Source: TFilterElementSource; Filter: TObject; BoxX, BoxY, BoxWidth, BoxHeight,
  ViewportWidth, ViewportHeight: Single; out Graph: TFilterGraph);

implementation

uses
  Math, SysUtils, Css.ComputedValues, Css.Keywords, Css.PropertyIds, Css.Colors, Css.ColorParser, Css.Values;

type
  TUnitsContext = record
    BoundingBox: Boolean;
    { The bounding box's size, or the viewport's in user space. }
    Width, Height: Single;
    { The bounding box's origin in user space. }
    OriginX, OriginY: Single;
    ViewportWidth, ViewportHeight: Single;
  end;

  TNamedResult = record
    Name: string;
    Index: Integer;
  end;

function TFilterElementSource.Named(Element: TObject; const Name: string): Boolean;
begin
  Result := (Element <> nil) and IsSvg(Element) and (LocalName(Element) = Name);
end;

{ A number with an optional unit: px and unitless are CSS px, % a
  fraction of Reference; False when it is not one. }
function ParseLengthText(const Text: string; Reference: Single; BoundingBox: Boolean; out Value: Single): Boolean;
var
  Trimmed, Number, UnitText: string;
  Index: Integer;
  Parsed: Double;
begin
  Result := False;
  Trimmed := Trim(Text);
  if Trimmed = '' then
    Exit;
  Index := 1;
  while (Index <= Length(Trimmed)) and (Trimmed[Index] in ['0'..'9', '.', '-', '+', 'e', 'E']) do
  begin
    { An exponent's e only when digits follow (not "em"). }
    if (Trimmed[Index] in ['e', 'E']) and ((Index = Length(Trimmed)) or
      not (Trimmed[Index + 1] in ['0'..'9', '-', '+'])) then
      Break;
    Inc(Index);
  end;
  Number := Copy(Trimmed, 1, Index - 1);
  UnitText := LowerCase(Trim(Copy(Trimmed, Index, MaxInt)));
  if not TryStrToFloat(Number, Parsed, DefaultFormatSettings) then
    Exit;
  if UnitText = '%' then
    Value := Parsed / 100 * Reference
  else if (UnitText = '') or (UnitText = 'px') then
  begin
    if BoundingBox then
      Value := Parsed * Reference
    else
      Value := Parsed;
  end
  else if UnitText = 'em' then
    Value := Parsed * 16
  else if UnitText = 'pt' then
    Value := Parsed * 4 / 3
  else if UnitText = 'in' then
    Value := Parsed * 96
  else if UnitText = 'cm' then
    Value := Parsed * 96 / 2.54
  else if UnitText = 'mm' then
    Value := Parsed * 96 / 25.4
  else
    Exit;
  Result := True;
end;

{ A coordinate of the region or a subregion (x or y) from the box's
  origin: a fraction of the bounding box, or a user space length (a
  percentage of the viewport). }
function RegionLength(const Text: string; Horizontal: Boolean; const Units: TUnitsContext; out Value: Single): Boolean;
var
  Reference, Origin: Single;
begin
  if Units.BoundingBox then
  begin
    if Horizontal then
      Reference := Units.Width
    else
      Reference := Units.Height;
    Result := ParseLengthText(Text, Reference, True, Value);
    Exit;
  end;
  if Horizontal then
  begin
    Reference := Units.ViewportWidth;
    Origin := Units.OriginX;
  end
  else
  begin
    Reference := Units.ViewportHeight;
    Origin := Units.OriginY;
  end;
  Result := ParseLengthText(Text, Reference, False, Value);
  if Result then
    Value := Value - Origin;
end;

{ A width or height of the region or a subregion. }
function Extent(const Text: string; Horizontal: Boolean; const Units: TUnitsContext; out Value: Single): Boolean;
var
  Reference: Single;
begin
  if Units.BoundingBox then
  begin
    if Horizontal then
      Reference := Units.Width
    else
      Reference := Units.Height;
  end
  else if Horizontal then
    Reference := Units.ViewportWidth
  else
    Reference := Units.ViewportHeight;
  Result := ParseLengthText(Text, Reference, Units.BoundingBox, Value);
end;

{ Numbers separated by white space or commas. }
function ParseNumbers(const Text: string): TFilterNumbers;
var
  Index, Start, Count: Integer;
  Parsed: Double;
begin
  Result := nil;
  Count := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    while (Index <= Length(Text)) and (Text[Index] in [' ', #9, #10, #13, ',']) do
      Inc(Index);
    Start := Index;
    while (Index <= Length(Text)) and not (Text[Index] in [' ', #9, #10, #13, ',']) do
      Inc(Index);
    if Index > Start then
    begin
      if not TryStrToFloat(Copy(Text, Start, Index - Start), Parsed, DefaultFormatSettings) then
        Exit(nil);
      SetLength(Result, Count + 1);
      Result[Count] := Parsed;
      Inc(Count);
    end;
  end;
end;

function NumberAttribute(Source: TFilterElementSource; Element: TObject; const Name: string; Default: Single): Single;
var
  Numbers: TFilterNumbers;
begin
  Result := Default;
  if not Source.HasAttribute(Element, Name) then
    Exit;
  Numbers := ParseNumbers(Source.Attribute(Element, Name));
  if Length(Numbers) > 0 then
    Result := Numbers[0];
end;

{ A length of the primitive units along an axis (Reference the bounding
  box's side). }
function PrimitiveLength(Source: TFilterElementSource; Element: TObject; const Name: string; Default: Single;
  const Units: TUnitsContext; Reference: Single): Single;
begin
  Result := NumberAttribute(Source, Element, Name, Default);
  if Units.BoundingBox then
    Result := Result * Reference;
end;

{ An attribute, or the nearest ancestor's up to Top. }
function InheritedAttribute(Source: TFilterElementSource; Element, Top: TObject; const Name: string): string;
begin
  Result := '';
  while Element <> nil do
  begin
    if Source.HasAttribute(Element, Name) then
      Exit(Trim(Source.Attribute(Element, Name)));
    if Element = Top then
      Break;
    Element := Source.Parent(Element);
  end;
end;

function UsesLinearRgb(Source: TFilterElementSource; Element, Filter: TObject): Boolean;
var
  Style: TCssComputedStyle;
  Text: string;
begin
  Style := Source.Style(Element);
  if Style <> nil then
    Exit(Style.Keyword(cpColorInterpolationFilters) = kwLinearrgb);
  Text := LowerCase(InheritedAttribute(Source, Element, Filter, 'color-interpolation-filters'));
  Result := (Text = '') or (Text = 'linearrgb') or (Text = 'inherit');
end;

{ A colour property that depends on currentcolor (alone, mixed or as a
  relative colour's origin). }
function UsesCurrentColor(Source: TFilterElementSource; Element: TObject; Style: TCssComputedStyle;
  Id: TCssPropertyId; const Name: string): Boolean;
begin
  { A mix resolves when computed: its attribute (or the style
    attribute, coarsely) tells. }
  Result := (Pos('currentcolor', LowerCase(Source.Attribute(Element, Name))) > 0) or
    ((Pos(Name, LowerCase(Source.Attribute(Element, 'style'))) > 0) and
     (Pos('currentcolor', LowerCase(Source.Attribute(Element, 'style'))) > 0)) or
    (Style.Value(Id)^.Kind = cvCurrentColor) or
    ((Style.Value(Id)^.Kind = cvValue) and (Pos('currentcolor', LowerCase(SerializeComputed(Style.Value(Id)^))) > 0));
end;

procedure FloodColor(Source: TFilterElementSource; Element: TObject; var Primitive: TFilterPrimitive);
var
  Style: TCssComputedStyle;
  Color: TCssColor;
  Rgba: TCssRgba8;
  Value: TCssValue;
  Opacity: Single;
  Text: string;
begin
  Style := Source.Style(Element);
  if Style <> nil then
  begin
    Color := Style.ColorOf(cpFloodColor);
    Primitive.Tainted := UsesCurrentColor(Source, Element, Style, cpFloodColor, 'flood-color');
    Opacity := Style.Value(cpFloodOpacity)^.Number;
  end
  else
  begin
    Text := 'black';
    if Source.HasAttribute(Element, 'flood-color') then
      Text := Source.Attribute(Element, 'flood-color');
    Primitive.Tainted := Pos('currentcolor', LowerCase(Text)) > 0;
    Value := ParseColorText(Text);
    if (Value = nil) or not ResolveColor(Value, Default(TCssColor), False, Color) then
    begin
      ReleaseValue(Value);
      Value := ParseColorText('black');
      ResolveColor(Value, Default(TCssColor), False, Color);
    end;
    ReleaseValue(Value);
    Opacity := Max(0, Min(1, NumberAttribute(Source, Element, 'flood-opacity', 1)));
  end;
  Rgba := ColorToRgba8(Color);
  Primitive.Red := Rgba.Red / 255;
  Primitive.Green := Rgba.Green / 255;
  Primitive.Blue := Rgba.Blue / 255;
  Primitive.Alpha := Rgba.Alpha / 255 * Opacity;
end;

{ A lighting primitive's lighting-color is currentcolor (the primitive
  is not drawn, but it still taints what it makes). }
function LightingTainted(Source: TFilterElementSource; Element: TObject): Boolean;
var
  Style: TCssComputedStyle;
begin
  Style := Source.Style(Element);
  if Style <> nil then
    Result := UsesCurrentColor(Source, Element, Style, cpLightingColor, 'lighting-color')
  else
    Result := Pos('currentcolor', LowerCase(Source.Attribute(Element, 'lighting-color'))) > 0;
end;

function ChannelIndex(const Text: string): Integer;
begin
  case Trim(Text) of
    'R': Result := 0;
    'G': Result := 1;
    'B': Result := 2;
  else
    Result := 3;
  end;
end;

function KindOfName(const Name: string): TFilterPrimitiveKind;
begin
  case Name of
    'feFlood': Result := fpFlood;
    'feOffset': Result := fpOffset;
    'feGaussianBlur': Result := fpGaussianBlur;
    'feColorMatrix': Result := fpColorMatrix;
    'feComponentTransfer': Result := fpComponentTransfer;
    'feComposite': Result := fpComposite;
    'feBlend': Result := fpBlend;
    'feMerge': Result := fpMerge;
    'feMorphology': Result := fpMorphology;
    'feTile': Result := fpTile;
    'feDropShadow': Result := fpDropShadow;
    'feDisplacementMap': Result := fpDisplacementMap;
    'feConvolveMatrix': Result := fpConvolveMatrix;
  else
    Result := fpUnsupported;
  end;
end;

function IsPrimitiveName(const Name: string): Boolean;
begin
  Result := (Length(Name) > 2) and (Copy(Name, 1, 2) = 'fe') and (Name[3] in ['A'..'Z']);
end;

function TransferOf(Source: TFilterElementSource; Element: TObject): TTransferFunction;
var
  Kind: string;
begin
  Result := Default(TTransferFunction);
  Result.Slope := NumberAttribute(Source, Element, 'slope', 1);
  Result.Intercept := NumberAttribute(Source, Element, 'intercept', 0);
  Result.Amplitude := NumberAttribute(Source, Element, 'amplitude', 1);
  Result.Exponent := NumberAttribute(Source, Element, 'exponent', 1);
  Result.Offset := NumberAttribute(Source, Element, 'offset', 0);
  Result.Values := ParseNumbers(Source.Attribute(Element, 'tableValues'));
  Kind := Trim(Source.Attribute(Element, 'type'));
  if Kind = 'table' then
    Result.Kind := tkTable
  else if Kind = 'discrete' then
    Result.Kind := tkDiscrete
  else if Kind = 'linear' then
    Result.Kind := tkLinear
  else if Kind = 'gamma' then
    Result.Kind := tkGamma
  else
    Result.Kind := tkIdentity;
end;

{ feConvolveMatrix: Numbers are orderX, orderY, divisor, bias, targetX,
  targetY, then the kernel; Mode the edge mode (0 duplicate, 1 wrap, 2
  none), Mode2 1 to preserve alpha. Values in error leave the primitive
  unsupported (transparent black). }
procedure ReadConvolveMatrix(Source: TFilterElementSource; Element: TObject; var Primitive: TFilterPrimitive);
var
  Order, Kernel: TFilterNumbers;
  OrderX, OrderY, TargetX, TargetY, Index: Integer;
  Divisor, Sum: Single;
  EdgeMode: string;
begin
  Primitive.Kind := fpUnsupported;
  OrderX := 3;
  OrderY := 3;
  if Source.HasAttribute(Element, 'order') then
  begin
    Order := ParseNumbers(Source.Attribute(Element, 'order'));
    if (Length(Order) < 1) or (Length(Order) > 2) or (Order[0] < 1) or (Frac(Order[0]) <> 0) then
      Exit;
    OrderX := Round(Order[0]);
    OrderY := OrderX;
    if Length(Order) = 2 then
    begin
      if (Order[1] < 1) or (Frac(Order[1]) <> 0) then
        Exit;
      OrderY := Round(Order[1]);
    end;
  end;
  if OrderX * OrderY > 1024 then
    Exit;
  Kernel := ParseNumbers(Source.Attribute(Element, 'kernelMatrix'));
  if Length(Kernel) <> OrderX * OrderY then
    Exit;
  Sum := 0;
  for Index := 0 to High(Kernel) do
    Sum := Sum + Kernel[Index];
  Divisor := NumberAttribute(Source, Element, 'divisor', 0);
  if Divisor = 0 then
    Divisor := Sum;
  if Divisor = 0 then
    Divisor := 1;
  TargetX := OrderX div 2;
  TargetY := OrderY div 2;
  if Source.HasAttribute(Element, 'targetX') then
    TargetX := Round(NumberAttribute(Source, Element, 'targetX', -1));
  if Source.HasAttribute(Element, 'targetY') then
    TargetY := Round(NumberAttribute(Source, Element, 'targetY', -1));
  if (TargetX < 0) or (TargetX >= OrderX) or (TargetY < 0) or (TargetY >= OrderY) then
    Exit;
  EdgeMode := Trim(Source.Attribute(Element, 'edgeMode'));
  if EdgeMode = 'wrap' then
    Primitive.Mode := 1
  else if EdgeMode = 'none' then
    Primitive.Mode := 2
  else
    Primitive.Mode := 0;
  if Trim(Source.Attribute(Element, 'preserveAlpha')) = 'true' then
    Primitive.Mode2 := 1;
  SetLength(Primitive.Numbers, 6 + Length(Kernel));
  Primitive.Numbers[0] := OrderX;
  Primitive.Numbers[1] := OrderY;
  Primitive.Numbers[2] := Divisor;
  Primitive.Numbers[3] := NumberAttribute(Source, Element, 'bias', 0);
  Primitive.Numbers[4] := TargetX;
  Primitive.Numbers[5] := TargetY;
  for Index := 0 to High(Kernel) do
    Primitive.Numbers[6 + Index] := Kernel[Index];
  Primitive.Kind := fpConvolveMatrix;
end;

procedure ReadParameters(Source: TFilterElementSource; Element: TObject; var Primitive: TFilterPrimitive;
  const Units: TUnitsContext);
var
  Child: TObject;
  Numbers: TFilterNumbers;
  Text: string;
  Index: Integer;
begin
  case Primitive.Kind of
    fpFlood:
      FloodColor(Source, Element, Primitive);
    fpOffset:
      begin
        SetLength(Primitive.Numbers, 2);
        Primitive.Numbers[0] := PrimitiveLength(Source, Element, 'dx', 0, Units, Units.Width);
        Primitive.Numbers[1] := PrimitiveLength(Source, Element, 'dy', 0, Units, Units.Height);
      end;
    fpGaussianBlur, fpDropShadow:
      begin
        Numbers := ParseNumbers(Source.Attribute(Element, 'stdDeviation'));
        SetLength(Primitive.Numbers, 4);
        if Primitive.Kind = fpDropShadow then
        begin
          Primitive.Numbers[0] := 2;
          Primitive.Numbers[1] := 2;
        end;
        if Length(Numbers) >= 1 then
        begin
          Primitive.Numbers[0] := Numbers[0];
          Primitive.Numbers[1] := Numbers[0];
        end;
        if Length(Numbers) >= 2 then
          Primitive.Numbers[1] := Numbers[1];
        if Units.BoundingBox then
        begin
          Primitive.Numbers[0] := Primitive.Numbers[0] * Units.Width;
          Primitive.Numbers[1] := Primitive.Numbers[1] * Units.Height;
        end;
        if Primitive.Kind = fpDropShadow then
        begin
          Primitive.Numbers[2] := PrimitiveLength(Source, Element, 'dx', 2, Units, Units.Width);
          Primitive.Numbers[3] := PrimitiveLength(Source, Element, 'dy', 2, Units, Units.Height);
          FloodColor(Source, Element, Primitive);
        end;
      end;
    fpColorMatrix:
      begin
        Text := Trim(Source.Attribute(Element, 'type'));
        if Text = 'saturate' then
          Primitive.Mode := MatrixSaturate
        else if Text = 'hueRotate' then
          Primitive.Mode := MatrixHueRotate
        else if Text = 'luminanceToAlpha' then
          Primitive.Mode := MatrixLuminanceToAlpha
        else
          Primitive.Mode := MatrixValues;
        if Source.HasAttribute(Element, 'values') then
          Primitive.Numbers := ParseNumbers(Source.Attribute(Element, 'values'));
      end;
    fpComponentTransfer:
      begin
        for Index := 0 to 3 do
          Primitive.Transfer[Index].Kind := tkIdentity;
        Child := Source.FirstChild(Element);
        while Child <> nil do
        begin
          if Source.Named(Child, 'feFuncR') then
            Primitive.Transfer[0] := TransferOf(Source, Child)
          else if Source.Named(Child, 'feFuncG') then
            Primitive.Transfer[1] := TransferOf(Source, Child)
          else if Source.Named(Child, 'feFuncB') then
            Primitive.Transfer[2] := TransferOf(Source, Child)
          else if Source.Named(Child, 'feFuncA') then
            Primitive.Transfer[3] := TransferOf(Source, Child);
          Child := Source.NextSibling(Child);
        end;
      end;
    fpComposite:
      begin
        case Trim(Source.Attribute(Element, 'operator')) of
          'in': Primitive.Mode := CompositeIn;
          'out': Primitive.Mode := CompositeOut;
          'atop': Primitive.Mode := CompositeAtop;
          'xor': Primitive.Mode := CompositeXor;
          'arithmetic': Primitive.Mode := CompositeArithmetic;
          'lighter': Primitive.Mode := CompositeLighter;
        else
          Primitive.Mode := CompositeOver;
        end;
        SetLength(Primitive.Numbers, 4);
        Primitive.Numbers[0] := NumberAttribute(Source, Element, 'k1', 0);
        Primitive.Numbers[1] := NumberAttribute(Source, Element, 'k2', 0);
        Primitive.Numbers[2] := NumberAttribute(Source, Element, 'k3', 0);
        Primitive.Numbers[3] := NumberAttribute(Source, Element, 'k4', 0);
      end;
    fpBlend:
      case Trim(Source.Attribute(Element, 'mode')) of
        'multiply': Primitive.Mode := BlendMultiply;
        'screen': Primitive.Mode := BlendScreen;
        'darken': Primitive.Mode := BlendDarken;
        'lighten': Primitive.Mode := BlendLighten;
        'overlay': Primitive.Mode := BlendOverlay;
        'color-dodge': Primitive.Mode := BlendColorDodge;
        'color-burn': Primitive.Mode := BlendColorBurn;
        'hard-light': Primitive.Mode := BlendHardLight;
        'soft-light': Primitive.Mode := BlendSoftLight;
        'difference': Primitive.Mode := BlendDifference;
        'exclusion': Primitive.Mode := BlendExclusion;
      else
        Primitive.Mode := BlendNormal;
      end;
    fpMorphology:
      begin
        if Trim(Source.Attribute(Element, 'operator')) = 'dilate' then
          Primitive.Mode := 1;
        Numbers := ParseNumbers(Source.Attribute(Element, 'radius'));
        SetLength(Primitive.Numbers, 2);
        if Length(Numbers) >= 1 then
        begin
          Primitive.Numbers[0] := Numbers[0];
          Primitive.Numbers[1] := Numbers[0];
        end;
        if Length(Numbers) >= 2 then
          Primitive.Numbers[1] := Numbers[1];
        if Units.BoundingBox then
        begin
          Primitive.Numbers[0] := Primitive.Numbers[0] * Units.Width;
          Primitive.Numbers[1] := Primitive.Numbers[1] * Units.Height;
        end;
      end;
    fpDisplacementMap:
      begin
        SetLength(Primitive.Numbers, 1);
        Primitive.Numbers[0] := NumberAttribute(Source, Element, 'scale', 0);
        if Units.BoundingBox then
          Primitive.Numbers[0] := Primitive.Numbers[0] * Units.Width;
        Primitive.Mode := ChannelIndex(Source.Attribute(Element, 'xChannelSelector'));
        Primitive.Mode2 := ChannelIndex(Source.Attribute(Element, 'yChannelSelector'));
      end;
    fpConvolveMatrix:
      ReadConvolveMatrix(Source, Element, Primitive);
  end;
end;

function ResolveInput(const Text: string; const Names: array of TNamedResult; NameCount: Integer): Integer;
var
  Index: Integer;
  Name: string;
begin
  Name := Trim(Text);
  if Name = '' then
    Exit(FilterInputPrevious);
  if Name = 'SourceGraphic' then
    Exit(FilterInputSourceGraphic);
  if Name = 'SourceAlpha' then
    Exit(FilterInputSourceAlpha);
  if (Name = 'BackgroundImage') or (Name = 'BackgroundAlpha') or (Name = 'FillPaint') or (Name = 'StrokePaint') then
    Exit(FilterInputNone);
  for Index := NameCount - 1 downto 0 do
    if Names[Index].Name = Name then
      Exit(Names[Index].Index);
  { An unknown name is as if none were given. }
  Result := FilterInputPrevious;
end;

procedure BuildFilterGraph(Source: TFilterElementSource; Filter: TObject; BoxX, BoxY, BoxWidth, BoxHeight,
  ViewportWidth, ViewportHeight: Single; out Graph: TFilterGraph);
var
  Child: TObject;
  Units, RegionUnits: TUnitsContext;
  Names: array of TNamedResult;
  NameCount, Count: Integer;
  Primitive: TFilterPrimitive;
  Value, Left, Top, Right, Bottom: Single;
  HasInputRegion: Boolean;
  Merge: TObject;

  procedure TakeInputRegion(Reference: Integer);
  var
    Index: Integer;
  begin
    Index := Reference;
    if Index = FilterInputPrevious then
      Index := Count - 1;
    if (Index < 0) or (Index >= Count) then
    begin
      { A standard input stands for the whole region. }
      Left := Min(Left, Graph.X);
      Top := Min(Top, Graph.Y);
      Right := Max(Right, Graph.X + Graph.Width);
      Bottom := Max(Bottom, Graph.Y + Graph.Height);
    end
    else
    begin
      Left := Min(Left, Graph.Primitives[Index].X);
      Top := Min(Top, Graph.Primitives[Index].Y);
      Right := Max(Right, Graph.Primitives[Index].X + Graph.Primitives[Index].Width);
      Bottom := Max(Bottom, Graph.Primitives[Index].Y + Graph.Primitives[Index].Height);
    end;
    HasInputRegion := True;
  end;

begin
  Graph := Default(TFilterGraph);
  RegionUnits.Width := BoxWidth;
  RegionUnits.Height := BoxHeight;
  RegionUnits.BoundingBox := Trim(Source.Attribute(Filter, 'filterUnits')) <> 'userSpaceOnUse';
  RegionUnits.OriginX := BoxX;
  RegionUnits.OriginY := BoxY;
  RegionUnits.ViewportWidth := ViewportWidth;
  RegionUnits.ViewportHeight := ViewportHeight;
  Units := RegionUnits;
  Units.BoundingBox := Trim(Source.Attribute(Filter, 'primitiveUnits')) = 'objectBoundingBox';
  { The filter region: -10%, -10%, 120%, 120% of the bounding box (or of
    the viewport in user space). }
  if RegionUnits.BoundingBox then
  begin
    Graph.X := -0.1 * BoxWidth;
    Graph.Y := -0.1 * BoxHeight;
    Graph.Width := 1.2 * BoxWidth;
    Graph.Height := 1.2 * BoxHeight;
  end
  else
  begin
    Graph.X := -0.1 * ViewportWidth - BoxX;
    Graph.Y := -0.1 * ViewportHeight - BoxY;
    Graph.Width := 1.2 * ViewportWidth;
    Graph.Height := 1.2 * ViewportHeight;
  end;
  if RegionLength(Source.Attribute(Filter, 'x'), True, RegionUnits, Value) then
    Graph.X := Value;
  if RegionLength(Source.Attribute(Filter, 'y'), False, RegionUnits, Value) then
    Graph.Y := Value;
  if Extent(Source.Attribute(Filter, 'width'), True, RegionUnits, Value) then
    Graph.Width := Value;
  if Extent(Source.Attribute(Filter, 'height'), False, RegionUnits, Value) then
    Graph.Height := Value;
  if (Graph.Width <= 0) or (Graph.Height <= 0) then
  begin
    { Nothing is drawn: an empty region clears the group. }
    Graph.Width := 0;
    Graph.Height := 0;
    Exit;
  end;
  Names := nil;
  NameCount := 0;
  Count := 0;
  Child := Source.FirstChild(Filter);
  while Child <> nil do
  begin
    if not Source.IsSvg(Child) or not IsPrimitiveName(Source.LocalName(Child)) then
    begin
      Child := Source.NextSibling(Child);
      Continue;
    end;
    Primitive := Default(TFilterPrimitive);
    Primitive.Kind := KindOfName(Source.LocalName(Child));
    Primitive.Input := ResolveInput(Source.Attribute(Child, 'in'), Names, NameCount);
    Primitive.Input2 := ResolveInput(Source.Attribute(Child, 'in2'), Names, NameCount);
    Primitive.Linear := UsesLinearRgb(Source, Child, Filter);
    { The default subregion: the inputs' union, or the region. }
    Left := MaxSingle;
    Top := MaxSingle;
    Right := -MaxSingle;
    Bottom := -MaxSingle;
    HasInputRegion := False;
    case Primitive.Kind of
      fpFlood, fpUnsupported: ;
      fpMerge:
        begin
          Merge := Source.FirstChild(Child);
          while Merge <> nil do
          begin
            if Source.Named(Merge, 'feMergeNode') then
            begin
              SetLength(Primitive.Inputs, Length(Primitive.Inputs) + 1);
              Primitive.Inputs[High(Primitive.Inputs)] := ResolveInput(Source.Attribute(Merge, 'in'), Names,
                NameCount);
              TakeInputRegion(Primitive.Inputs[High(Primitive.Inputs)]);
            end;
            Merge := Source.NextSibling(Merge);
          end;
        end;
      fpComposite, fpBlend, fpDisplacementMap:
        begin
          TakeInputRegion(Primitive.Input);
          TakeInputRegion(Primitive.Input2);
        end;
      fpTile: ;
    else
      TakeInputRegion(Primitive.Input);
    end;
    if not HasInputRegion then
    begin
      Left := Graph.X;
      Top := Graph.Y;
      Right := Graph.X + Graph.Width;
      Bottom := Graph.Y + Graph.Height;
    end;
    Primitive.X := Left;
    Primitive.Y := Top;
    Primitive.Width := Right - Left;
    Primitive.Height := Bottom - Top;
    if RegionLength(Source.Attribute(Child, 'x'), True, Units, Value) then
      Primitive.X := Value;
    if RegionLength(Source.Attribute(Child, 'y'), False, Units, Value) then
      Primitive.Y := Value;
    if Extent(Source.Attribute(Child, 'width'), True, Units, Value) then
      Primitive.Width := Value;
    if Extent(Source.Attribute(Child, 'height'), False, Units, Value) then
      Primitive.Height := Value;
    ReadParameters(Source, Child, Primitive, Units);
    if (Source.LocalName(Child) = 'feDiffuseLighting') or (Source.LocalName(Child) = 'feSpecularLighting') then
      Primitive.Tainted := LightingTainted(Source, Child);
    SetLength(Graph.Primitives, Count + 1);
    Graph.Primitives[Count] := Primitive;
    if Trim(Source.Attribute(Child, 'result')) <> '' then
    begin
      SetLength(Names, NameCount + 1);
      Names[NameCount].Name := Trim(Source.Attribute(Child, 'result'));
      Names[NameCount].Index := Count;
      Inc(NameCount);
    end;
    Inc(Count);
    Child := Source.NextSibling(Child);
  end;
end;

end.
