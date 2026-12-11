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
  The content-stream interpreter's core (ISO 32000-1, 8.2 to 8.6): the
  graphics state stack, path construction and painting, clipping,
  colours and ExtGState parameter dictionaries.

  TPdfRenderer (Pdf.Renderer) builds on this with text, XObjects,
  images, shadings, patterns, transparency groups and soft masks: what
  it adds comes in through the virtual methods.

  Running is bounded: content nests at most MaximumContentDepth deep,
  q saves at most MaximumSavedStates states, a page runs at most
  MaximumOperations operators, and Cancel (set from another thread)
  stops it between two operators.
}
unit Pdf.Interpreter;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Drawing.Paths,
  Pdf.Objects,
  Pdf.Document,
  Pdf.Geometry,
  Pdf.Raster,
  Pdf.ColorSpaces,
  Pdf.Fonts,
  Pdf.GraphicsState,
  Pdf.PathPainting,
  Pdf.ContentParser;

const
  MaximumContentDepth = 28;
  MaximumSavedStates = 256;
  MaximumOperations = 20000000;

type
  TPendingClip = (ClipNone, ClipNonZero, ClipEvenOdd);

  TPdfInterpreter = class
  private
    FSpaceKeys: TList;
    FSpaceValues: TList;
    procedure SaveState;
    procedure RestoreState;
    procedure SetColorSpace(var Color: TPaintColor; Parser: TContentParser);
    procedure SetColorValues(var Color: TPaintColor; Parser: TContentParser);
    procedure SetDeviceColor(var Color: TPaintColor; Space: TPdfColorSpace; Parser: TContentParser);
    procedure SetDash(DashArray: TPdfObject; Phase: Double);
    procedure ApplyExtGState(Name: string);
    procedure FinishPath(Fill, Stroke, EvenOdd, Close: Boolean);
    procedure ApplyPendingClip;
  protected
    FDocument: TPdfDocument;
    FFonts: TPdfFontCache;
    FOwnsFonts: Boolean;
    FRaster: TPdfRaster;
    FState: TPdfGraphicsState;
    FStack: TList;
    FStackFloor: LongInt;
    FPath: TPath;
    FPendingClip: TPendingClip;
    FResources: TPdfObject;
    FPainting: Boolean;
    FDepth: LongInt;
    FOperations: Int64;
    { The matrix patterns of the content stream being run start from. }
    FBaseMatrix: TPdfMatrix;
    { Optional content: inside how many hidden marked sections. }
    FHiddenDepth: LongInt;
    FMarkedDepth: LongInt;
    FHiddenAt: array of LongInt;
    FCancel: PBoolean;
    FOwned: TList;
    function Cancelled: Boolean;
    function Resource(const Category, Name: string): TPdfObject;
    function LookupColorSpace(const Name: string): TPdfObject;
    function ColorSpaceFor(Value: TPdfObject): TPdfColorSpace;
    function FillTarget: TPaintTarget;
    function StrokeTarget: TPaintTarget;
    function TargetFor(Alpha: Double): TPaintTarget;
    function StrokeParameters: TStrokeParameters;
    function Visible: Boolean;
    { Paints coverage with a paint colour (a pattern when it has one). }
    procedure PaintColor(const Coverage: TCoverage; const Color: TPaintColor; Alpha: Double); virtual;
    procedure Clip(const Coverage: TCoverage);
    { Runs a content stream with Resources (falling back to the current
      ones); the state stack below this call is out of its reach. }
    procedure RunContent(const Data: TBytes; Resources: TPdfObject);
    procedure Execute(Parser: TContentParser); virtual;
    procedure ApplySoftMask(Value: TPdfObject); virtual;
    procedure MarkedContentBegin(Parser: TContentParser);
    procedure MarkedContentEnd;
    function IsHiddenContent(Properties: TPdfObject): Boolean; virtual;
  public
    constructor Create(Source: TPdfDocument; Fonts: TPdfFontCache);
    destructor Destroy; override;
    { Keeps Value until the interpreter is freed. }
    procedure Own(Value: TObject);
    property Document: TPdfDocument read FDocument;
    property Cancel: PBoolean read FCancel write FCancel;
  end;

implementation

uses
  Math;

constructor TPdfInterpreter.Create(Source: TPdfDocument; Fonts: TPdfFontCache);
begin
  inherited Create;
  FDocument := Source;
  FFonts := Fonts;
  if FFonts = nil then
  begin
    FFonts := TPdfFontCache.Create(Source);
    FOwnsFonts := True;
  end;
  FStack := TList.Create;
  FOwned := TList.Create;
  FSpaceKeys := TList.Create;
  FSpaceValues := TList.Create;
  FPainting := True;
  BeginPath(FPath);
end;

destructor TPdfInterpreter.Destroy;
var
  Index: LongInt;
  Space: TPdfColorSpace;
begin
  while FStack.Count > 0 do
  begin
    TPdfGraphicsState(FStack[FStack.Count - 1]).Free;
    FStack.Delete(FStack.Count - 1);
  end;
  FState.Free;
  for Index := FOwned.Count - 1 downto 0 do
    TObject(FOwned[Index]).Free;
  for Index := 0 to FSpaceValues.Count - 1 do
  begin
    Space := TPdfColorSpace(FSpaceValues[Index]);
    FreeColorSpace(Space);
  end;
  FSpaceKeys.Free;
  FSpaceValues.Free;
  FOwned.Free;
  FStack.Free;
  if FOwnsFonts then
    FFonts.Free;
  inherited Destroy;
end;

procedure TPdfInterpreter.Own(Value: TObject);
begin
  if Value <> nil then
    FOwned.Add(Value);
end;

function TPdfInterpreter.Cancelled: Boolean;
begin
  Result := ((FCancel <> nil) and FCancel^) or (FOperations > MaximumOperations);
end;

function TPdfInterpreter.Resource(const Category, Name: string): TPdfObject;
var
  Group: TPdfObject;
begin
  Result := nil;
  if FResources = nil then
    Exit;
  Group := FDocument.GetDictionary(FResources, Category);
  if Group <> nil then
    Result := FDocument.Get(Group, Name);
end;

function TPdfInterpreter.LookupColorSpace(const Name: string): TPdfObject;
begin
  Result := Resource('ColorSpace', Name);
end;

function TPdfInterpreter.ColorSpaceFor(Value: TPdfObject): TPdfColorSpace;
var
  Resolved: TPdfObject;
  Index: LongInt;
begin
  Resolved := FDocument.Resolve(Value);
  Result := nil;
  if Resolved = nil then
    Exit;
  if Resolved.Kind = PdfName then
  begin
    if (Resolved.Text = 'DeviceGray') or (Resolved.Text = 'G') then
      Exit(DeviceGraySpace);
    if (Resolved.Text = 'DeviceRGB') or (Resolved.Text = 'RGB') then
      Exit(DeviceRgbSpace);
    if (Resolved.Text = 'DeviceCMYK') or (Resolved.Text = 'CMYK') then
      Exit(DeviceCmykSpace);
    if Resolved.Text <> 'Pattern' then
    begin
      Value := LookupColorSpace(Resolved.Text);
      if Value = nil then
        Exit(nil);
      Resolved := FDocument.Resolve(Value);
      if Resolved = nil then
        Exit(nil);
    end;
  end;
  { Owned objects (not names in the document) are not cached by key. }
  Index := FSpaceKeys.IndexOf(Resolved);
  if Index >= 0 then
    Exit(TPdfColorSpace(FSpaceValues[Index]));
  Result := LoadColorSpace(FDocument, Resolved, @LookupColorSpace);
  if Result = nil then
    Exit;
  if FSpaceKeys.Count < 4096 then
  begin
    FSpaceKeys.Add(Resolved);
    FSpaceValues.Add(Result);
  end
  else
    Own(Result);
end;

function TPdfInterpreter.TargetFor(Alpha: Double): TPaintTarget;
begin
  Result := PaintTarget(FRaster, FState.Clip, FState.SoftMask, AlphaByte(Alpha), FState.BlendMode);
end;

function TPdfInterpreter.FillTarget: TPaintTarget;
begin
  Result := TargetFor(FState.FillAlpha);
end;

function TPdfInterpreter.StrokeTarget: TPaintTarget;
begin
  Result := TargetFor(FState.StrokeAlpha);
end;

function TPdfInterpreter.StrokeParameters: TStrokeParameters;
begin
  Result.Width := FState.LineWidth;
  Result.Cap := FState.LineCap;
  Result.Join := FState.LineJoin;
  Result.MiterLimit := FState.MiterLimit;
  Result.Dash := Copy(FState.Dash);
  Result.DashPhase := FState.DashPhase;
end;

function TPdfInterpreter.Visible: Boolean;
begin
  Result := FPainting and (FHiddenDepth = 0);
end;

procedure TPdfInterpreter.PaintColor(const Coverage: TCoverage; const Color: TPaintColor; Alpha: Double);
begin
  if (Color.Space <> nil) and Color.Space.IsInvisible then
    Exit;
  if (Color.Space <> nil) and (Color.Space.Family = FamilyPattern) then
    Exit;
  PaintCoverage(TargetFor(Alpha), Coverage, PaintColorValue(Color));
end;

procedure TPdfInterpreter.Clip(const Coverage: TCoverage);
begin
  FState.SetClip(IntersectClip(FState.Clip, FRaster.Width, FRaster.Height, Coverage));
end;

procedure TPdfInterpreter.SaveState;
begin
  if FStack.Count >= MaximumSavedStates then
    Exit;
  FStack.Add(FState);
  FState := FState.Copy;
end;

procedure TPdfInterpreter.RestoreState;
begin
  if FStack.Count <= FStackFloor then
    Exit;
  FState.Free;
  FState := TPdfGraphicsState(FStack[FStack.Count - 1]);
  FStack.Delete(FStack.Count - 1);
end;

procedure TPdfInterpreter.SetColorSpace(var Color: TPaintColor; Parser: TContentParser);
var
  Space: TPdfColorSpace;
begin
  Space := ColorSpaceFor(Parser.Operands[Parser.OperandCount - 1]);
  if Space = nil then
    Exit;
  Color.Space := Space;
  Color.Pattern := nil;
  Space.InitialColor(Color.Components);
end;

procedure TPdfInterpreter.SetColorValues(var Color: TPaintColor; Parser: TContentParser);
var
  Index, Count: LongInt;
  Last: TPdfObject;
begin
  Count := 0;
  for Index := 0 to Parser.OperandCount - 1 do
    if (Parser.Operands[Index].Kind = PdfNumber) and (Count < MaximumComponents) then
    begin
      Color.Components[Count] := Parser.Operands[Index].NumberValue;
      Inc(Count);
    end;
  if (Color.Space <> nil) and (Color.Space.Family = FamilyPattern) then
  begin
    Last := Parser.Operands[Parser.OperandCount - 1];
    if (Last <> nil) and (Last.Kind = PdfName) then
      Color.Pattern := Resource('Pattern', Last.Text)
    else
      Color.Pattern := nil;
  end;
end;

procedure TPdfInterpreter.SetDeviceColor(var Color: TPaintColor; Space: TPdfColorSpace; Parser: TContentParser);
var
  Index: LongInt;
begin
  Color.Space := Space;
  Color.Pattern := nil;
  Space.InitialColor(Color.Components);
  for Index := 0 to Space.ComponentCount - 1 do
    Color.Components[Index] := Parser.Number(Index, Color.Components[Index]);
end;

procedure TPdfInterpreter.SetDash(DashArray: TPdfObject; Phase: Double);
var
  Index: LongInt;
begin
  FState.Dash := nil;
  FState.DashPhase := Phase;
  DashArray := FDocument.Resolve(DashArray);
  if (DashArray = nil) or (DashArray.Kind <> PdfArray) or (DashArray.Count > 64) then
    Exit;
  SetLength(FState.Dash, DashArray.Count);
  for Index := 0 to DashArray.Count - 1 do
    FState.Dash[Index] := Abs(FDocument.ArrayNumber(DashArray, Index, 0));
  { A pattern of zeros means a solid line. }
  for Index := 0 to High(FState.Dash) do
    if FState.Dash[Index] > 0 then
      Exit;
  FState.Dash := nil;
end;

procedure TPdfInterpreter.ApplyExtGState(Name: string);
var
  Parameters, Value, FontArray: TPdfObject;
  Index: LongInt;
begin
  Parameters := FDocument.Resolve(Resource('ExtGState', Name));
  if (Parameters = nil) or not Parameters.IsDictionaryLike then
    Exit;
  for Index := 0 to Parameters.Count - 1 do
  begin
    Name := Parameters.Keys[Index];
    Value := FDocument.Resolve(Parameters.Items[Index]);
    if Value = nil then
      Continue;
    if (Name = 'LW') and (Value.Kind = PdfNumber) then
      FState.LineWidth := Abs(Value.NumberValue)
    else if (Name = 'LC') and (Value.Kind = PdfNumber) then
      FState.LineCap := Value.IntegerValue
    else if (Name = 'LJ') and (Value.Kind = PdfNumber) then
      FState.LineJoin := Value.IntegerValue
    else if (Name = 'ML') and (Value.Kind = PdfNumber) then
      FState.MiterLimit := Value.NumberValue
    else if (Name = 'D') and (Value.Kind = PdfArray) and (Value.Count >= 2) then
      SetDash(Value[0], FDocument.ArrayNumber(Value, 1, 0))
    else if (Name = 'CA') and (Value.Kind = PdfNumber) then
      FState.StrokeAlpha := Max(0, Min(1, Value.NumberValue))
    else if (Name = 'ca') and (Value.Kind = PdfNumber) then
      FState.FillAlpha := Max(0, Min(1, Value.NumberValue))
    else if Name = 'BM' then
    begin
      if Value.Kind = PdfName then
        FState.BlendMode := BlendModeOfName(Value.Text)
      else if (Value.Kind = PdfArray) and (Value.Count > 0) and (FDocument.ArrayItem(Value, 0) <> nil) then
        FState.BlendMode := BlendModeOfName(FDocument.ArrayItem(Value, 0).Text);
    end
    else if Name = 'SMask' then
      ApplySoftMask(Value)
    else if (Name = 'Font') and (Value.Kind = PdfArray) and (Value.Count >= 2) then
    begin
      FontArray := FDocument.ArrayItem(Value, 0);
      FState.Font := FFonts.FontFor(FontArray);
      FState.FontSize := FDocument.ArrayNumber(Value, 1, 0);
    end;
  end;
end;

procedure TPdfInterpreter.ApplySoftMask(Value: TPdfObject);
begin
  FState.SetSoftMask(nil);
end;

procedure TPdfInterpreter.ApplyPendingClip;
var
  Coverage: TCoverage;
begin
  if FPendingClip = ClipNone then
    Exit;
  if FPainting then
  begin
    Coverage := FillCoverage(FPath, FState.Matrix, FPendingClip = ClipEvenOdd, FRaster.Bounds);
    Clip(Coverage);
  end;
  FPendingClip := ClipNone;
end;

procedure TPdfInterpreter.FinishPath(Fill, Stroke, EvenOdd, Close: Boolean);
var
  Coverage: TCoverage;
  Limit: TPixelBox;
begin
  if Close then
    PathClose(FPath);
  if Visible and (FPath.Count > 0) and IsFiniteMatrix(FState.Matrix) then
  begin
    Limit := FRaster.Bounds;
    if FState.Clip <> nil then
      Limit := IntersectBoxes(Limit, FState.Clip.Box);
    if Fill then
    begin
      Coverage := FillCoverage(FPath, FState.Matrix, EvenOdd, Limit);
      PaintColor(Coverage, FState.Fill, FState.FillAlpha);
    end;
    if Stroke then
    begin
      Coverage := StrokeCoverage(FPath, FState.Matrix, StrokeParameters, Limit);
      PaintColor(Coverage, FState.Stroke, FState.StrokeAlpha);
    end;
  end;
  ApplyPendingClip;
  BeginPath(FPath);
end;

function TPdfInterpreter.IsHiddenContent(Properties: TPdfObject): Boolean;
begin
  Result := False;
end;

procedure TPdfInterpreter.MarkedContentBegin(Parser: TContentParser);
var
  Properties: TPdfObject;
begin
  Inc(FMarkedDepth);
  if (Parser.OperatorName = 'BDC') and (Parser.Name(0) = 'OC') and (FMarkedDepth < 1024) then
  begin
    Properties := Parser.Operands[1];
    if (Properties <> nil) and (Properties.Kind = PdfName) then
      Properties := Resource('Properties', Properties.Text);
    if IsHiddenContent(FDocument.Resolve(Properties)) then
    begin
      SetLength(FHiddenAt, Length(FHiddenAt) + 1);
      FHiddenAt[High(FHiddenAt)] := FMarkedDepth;
      Inc(FHiddenDepth);
    end;
  end;
end;

procedure TPdfInterpreter.MarkedContentEnd;
begin
  if (Length(FHiddenAt) > 0) and (FHiddenAt[High(FHiddenAt)] = FMarkedDepth) then
  begin
    SetLength(FHiddenAt, Length(FHiddenAt) - 1);
    Dec(FHiddenDepth);
  end;
  if FMarkedDepth > 0 then
    Dec(FMarkedDepth);
end;

procedure TPdfInterpreter.Execute(Parser: TContentParser);
var
  Operation: string;
  X, Y, Width, Height: Double;
  Matrix: TPdfMatrix;
begin
  Operation := Parser.OperatorName;
  if Operation = '' then
    Exit;
  case Operation[1] of
    'q':
      if Operation = 'q' then
        SaveState;
    'Q':
      if Operation = 'Q' then
        RestoreState;
    'c':
      if Operation = 'cm' then
      begin
        Matrix := PdfMatrix(Parser.Number(0, 1), Parser.Number(1, 0), Parser.Number(2, 0), Parser.Number(3, 1),
          Parser.Number(4, 0), Parser.Number(5, 0));
        if IsFiniteMatrix(Matrix) then
          FState.Matrix := MultiplyMatrices(Matrix, FState.Matrix);
      end
      else if Operation = 'c' then
      begin
        if FPath.HasCurrentPoint then
          PathCubicTo(FPath, Parser.Number(0), Parser.Number(1), Parser.Number(2), Parser.Number(3),
            Parser.Number(4), Parser.Number(5));
      end
      else if Operation = 'cs' then
        SetColorSpace(FState.Fill, Parser);
    'w':
      if Operation = 'w' then
        FState.LineWidth := Abs(Parser.Number(0, 1));
    'J':
      if Operation = 'J' then
        FState.LineCap := Trunc(Parser.Number(0, 0));
    'j':
      if Operation = 'j' then
        FState.LineJoin := Trunc(Parser.Number(0, 0));
    'M':
      if Operation = 'M' then
        FState.MiterLimit := Parser.Number(0, 10)
      else if Operation = 'MP' then
        ;
    'd':
      if Operation = 'd' then
        SetDash(Parser.Operands[0], Parser.Number(1, 0));
    'g':
      if Operation = 'gs' then
        ApplyExtGState(Parser.Name(0))
      else if Operation = 'g' then
        SetDeviceColor(FState.Fill, DeviceGraySpace, Parser);
    'G':
      if Operation = 'G' then
        SetDeviceColor(FState.Stroke, DeviceGraySpace, Parser);
    'r':
      if Operation = 'rg' then
        SetDeviceColor(FState.Fill, DeviceRgbSpace, Parser)
      else if Operation = 're' then
      begin
        X := Parser.Number(0);
        Y := Parser.Number(1);
        Width := Parser.Number(2);
        Height := Parser.Number(3);
        PathMoveTo(FPath, X, Y);
        PathLineTo(FPath, X + Width, Y);
        PathLineTo(FPath, X + Width, Y + Height);
        PathLineTo(FPath, X, Y + Height);
        PathClose(FPath);
      end;
    'R':
      if Operation = 'RG' then
        SetDeviceColor(FState.Stroke, DeviceRgbSpace, Parser);
    'k':
      if Operation = 'k' then
        SetDeviceColor(FState.Fill, DeviceCmykSpace, Parser);
    'K':
      if Operation = 'K' then
        SetDeviceColor(FState.Stroke, DeviceCmykSpace, Parser);
    'C':
      if Operation = 'CS' then
        SetColorSpace(FState.Stroke, Parser);
    's':
      if (Operation = 'sc') or (Operation = 'scn') then
        SetColorValues(FState.Fill, Parser)
      else if Operation = 's' then
        FinishPath(False, True, False, True);
    'S':
      if (Operation = 'SC') or (Operation = 'SCN') then
        SetColorValues(FState.Stroke, Parser)
      else if Operation = 'S' then
        FinishPath(False, True, False, False);
    'm':
      if Operation = 'm' then
        PathMoveTo(FPath, Parser.Number(0), Parser.Number(1));
    'l':
      if Operation = 'l' then
      begin
        if FPath.HasCurrentPoint then
          PathLineTo(FPath, Parser.Number(0), Parser.Number(1))
        else
          PathMoveTo(FPath, Parser.Number(0), Parser.Number(1));
      end;
    'v':
      if (Operation = 'v') and FPath.HasCurrentPoint then
        PathCubicTo(FPath, FPath.CurrentPoint.X, FPath.CurrentPoint.Y, Parser.Number(0), Parser.Number(1),
          Parser.Number(2), Parser.Number(3));
    'y':
      if (Operation = 'y') and FPath.HasCurrentPoint then
        PathCubicTo(FPath, Parser.Number(0), Parser.Number(1), Parser.Number(2), Parser.Number(3),
          Parser.Number(2), Parser.Number(3));
    'h':
      if Operation = 'h' then
        PathClose(FPath);
    'f':
      if Operation = 'f' then
        FinishPath(True, False, False, False)
      else if Operation = 'f*' then
        FinishPath(True, False, True, False);
    'F':
      if Operation = 'F' then
        FinishPath(True, False, False, False);
    'B':
      if Operation = 'B' then
        FinishPath(True, True, False, False)
      else if Operation = 'B*' then
        FinishPath(True, True, True, False)
      else if (Operation = 'BMC') or (Operation = 'BDC') then
        MarkedContentBegin(Parser);
    'b':
      if Operation = 'b' then
        FinishPath(True, True, False, True)
      else if Operation = 'b*' then
        FinishPath(True, True, True, True);
    'n':
      if Operation = 'n' then
        FinishPath(False, False, False, False);
    'W':
      if Operation = 'W' then
        FPendingClip := ClipNonZero
      else if Operation = 'W*' then
        FPendingClip := ClipEvenOdd;
    'E':
      if Operation = 'EMC' then
        MarkedContentEnd;
  end;
end;

procedure TPdfInterpreter.RunContent(const Data: TBytes; Resources: TPdfObject);
var
  Parser: TContentParser;
  SavedResources: TPdfObject;
  SavedFloor, SavedMarked, SavedHidden, StackCount: LongInt;
  SavedHiddenAt: array of LongInt;
begin
  if (FDepth >= MaximumContentDepth) or Cancelled then
    Exit;
  Inc(FDepth);
  SavedResources := FResources;
  if (Resources <> nil) and Resources.IsDictionaryLike then
    FResources := Resources;
  SavedFloor := FStackFloor;
  StackCount := FStack.Count;
  FStackFloor := StackCount;
  SavedMarked := FMarkedDepth;
  SavedHidden := FHiddenDepth;
  SavedHiddenAt := Copy(FHiddenAt);
  FMarkedDepth := 0;
  FHiddenAt := nil;
  Parser := TContentParser.Create(Data);
  try
    while Parser.Next do
    begin
      Inc(FOperations);
      if (FOperations and 255 = 0) and Cancelled then
        Break;
      try
        Execute(Parser);
      except
        on E: EOutOfMemory do
          raise;
        on Exception do
          ;
      end;
    end;
  finally
    Parser.Free;
    { Unbalanced q: restore what this stream saved. }
    while FStack.Count > StackCount do
      RestoreState;
    FStackFloor := SavedFloor;
    FResources := SavedResources;
    FMarkedDepth := SavedMarked;
    FHiddenDepth := SavedHidden;
    FHiddenAt := SavedHiddenAt;
    Dec(FDepth);
  end;
end;

end.
