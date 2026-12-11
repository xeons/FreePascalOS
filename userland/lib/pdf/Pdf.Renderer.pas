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
  Drawing a page (ISO 32000-1, 8 to 12): what the interpreter's core
  leaves out.

  Text (9.4): text objects, the text state, glyphs painted together per
  string as one anti-aliased shape (fill, stroke or both, or added to
  the clip), Type 3 glyphs run as content streams; every glyph is also
  reported through OnGlyph with its place on the device, which is how
  text is extracted (Painting off skips all pixel work).

  XObjects (8.8, 8.10): forms clipped to their BBox, images; inline
  images; shadings painted by sh; tiling patterns rendered once per
  page into a cell at device resolution and repeated, shading patterns;
  transparency groups (11.4) composited with the state's alpha, blend
  mode and soft mask when they need it; soft masks (11.6.5) from
  luminosity or alpha of their group; optional content (8.11) hidden by
  the default configuration's OFF list; annotation appearances (12.5.5)
  over the page.

  The page is mapped to the device by PageMatrix: crop box to pixels at
  a scale, turned by the page's /Rotate plus any extra quarter turns.
}
unit Pdf.Renderer;

{$mode objfpc}
{$H+}
{$pointermath on}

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
  Pdf.ContentParser,
  Pdf.Interpreter;

type
  { A glyph's place on the device: its box's corners (left bottom,
    right bottom, right top, left top of the glyph cell). }
  TGlyphQuad = array[0..3] of TPdfPoint;

  TPdfGlyphEvent = procedure(Sender: TObject; const Glyph: TPdfGlyph; const Quad: TGlyphQuad;
    FontSize: Double) of object;

  TPdfRenderer = class(TPdfInterpreter)
  private
    FTextMatrix: TPdfMatrix;
    FLineMatrix: TPdfMatrix;
    FInText: Boolean;
    FTextClip: TPolylines;
    FTextClipCount: LongInt;
    FHasTextClip: Boolean;
    FColorLocked: Boolean;
    FOnGlyph: TPdfGlyphEvent;
    FPaintAnnotations: Boolean;
    FImageKeys, FImageValues: TList;
    FShadingKeys, FShadingValues: TList;
    FCellKeys, FCellValues: TList;
    FFormStack: TList;
    FHiddenGroups: TList;
    FOptionalContentRead: Boolean;
    procedure ShowText(const Text: RawByteString);
    procedure ShowTextArray(Items: TPdfObject);
    procedure AdvanceText(Amount: Double);
    procedure NextLine(X, Y: Double);
    procedure PaintGlyphs(const Lines: TPolylines; const UserPath: TPath; HasUserPath: Boolean);
    procedure RunType3Glyph(Font: TPdfFont; const Glyph: TPdfGlyph; const TextToDevice: TPdfMatrix);
    procedure FinishTextObject;
    procedure DoXObject(const Name: string);
    procedure DrawForm(Form: TPdfObject; const ExtraMatrix: TPdfMatrix; IsAnnotation: Boolean);
    procedure DrawImageObject(Stream: TPdfObject);
    procedure DrawInlineImage(Parser: TContentParser);
    procedure PaintImage(Image: TObject);
    procedure PaintShadingOperator(const Name: string);
    function ShadingFor(Value: TPdfObject): TObject;
    procedure PaintTiling(const Coverage: TCoverage; Pattern: TPdfObject; const Color: TPaintColor; Alpha: Double);
    procedure PaintShadingPattern(const Coverage: TCoverage; Pattern: TPdfObject; Alpha: Double);
    function TilingCell(Pattern: TPdfObject; const Color: TPaintColor; const PatternToDevice: TPdfMatrix;
      out CellMatrix: TPdfMatrix): TPdfRaster;
    procedure RunInto(Raster: TPdfRaster; State: TPdfGraphicsState; const Data: TBytes; Resources: TPdfObject;
      const BaseMatrix: TPdfMatrix);
    function NeedsGroup: Boolean;
    procedure ReadOptionalContent;
    procedure DrawAnnotations(Page: TPdfPage);
  protected
    procedure Execute(Parser: TContentParser); override;
    procedure PaintColor(const Coverage: TCoverage; const Color: TPaintColor; Alpha: Double); override;
    procedure ApplySoftMask(Value: TPdfObject); override;
    function IsHiddenContent(Properties: TPdfObject): Boolean; override;
  public
    constructor Create(Source: TPdfDocument; Fonts: TPdfFontCache);
    destructor Destroy; override;
    { Draws Page onto Raster (which should start white, or transparent)
      with the page mapped by Matrix (PageMatrix). }
    procedure RenderPage(Page: TPdfPage; Raster: TPdfRaster; const Matrix: TPdfMatrix);
    { Runs Page without painting, reporting glyphs. }
    procedure ScanPage(Page: TPdfPage; const Matrix: TPdfMatrix);
    property OnGlyph: TPdfGlyphEvent read FOnGlyph write FOnGlyph;
    property PaintAnnotations: Boolean read FPaintAnnotations write FPaintAnnotations;
  end;

{ The page-to-device matrix at Scale pixels per point turned by Page's
  /Rotate plus Rotation (degrees, a multiple of 90), and the size of the
  device page. }
function PageMatrix(Page: TPdfPage; Scale: Double; Rotation: LongInt; out Width, Height: LongInt): TPdfMatrix;
{ The page's size in points as displayed (after /Rotate and Rotation). }
procedure PageDisplaySize(Page: TPdfPage; Rotation: LongInt; out Width, Height: Double);
{ Renders a page to a new white raster. }
function RenderPageToRaster(Document: TPdfDocument; Page: TPdfPage; Scale: Double; Rotation: LongInt;
  Fonts: TPdfFontCache = nil; Cancel: PBoolean = nil): TPdfRaster;

implementation

uses
  Math,
  Drawing.Transforms,
  Pdf.Images,
  Pdf.Shadings,
  Pdf.Functions;

type
  TTilingCell = class
  public
    Raster: TPdfRaster;
    Matrix: TPdfMatrix;
    destructor Destroy; override;
  end;

destructor TTilingCell.Destroy;
begin
  Raster.Free;
  inherited Destroy;
end;

const
  MaximumCachedImages = 64;
  MaximumCellPixels = 4 * 1024 * 1024;
  { Annotation flags (12.5.3). }
  AnnotationHidden = 2;
  AnnotationNoView = 32;

function NormalRotation(Page: TPdfPage; Rotation: LongInt): LongInt;
begin
  Result := (Page.Rotation + Rotation) mod 360;
  if Result < 0 then
    Inc(Result, 360);
  Result := (Result div 90) * 90;
end;

procedure PageDisplaySize(Page: TPdfPage; Rotation: LongInt; out Width, Height: Double);
var
  Unit_: Double;
begin
  Unit_ := Page.UserUnit;
  if not (Unit_ > 0) then
    Unit_ := 1;
  Width := RectangleWidth(Page.CropBox) * Unit_;
  Height := RectangleHeight(Page.CropBox) * Unit_;
  if NormalRotation(Page, Rotation) mod 180 <> 0 then
  begin
    Width := RectangleHeight(Page.CropBox) * Unit_;
    Height := RectangleWidth(Page.CropBox) * Unit_;
  end;
end;

function PageMatrix(Page: TPdfPage; Scale: Double; Rotation: LongInt; out Width, Height: LongInt): TPdfMatrix;
var
  Box: TPdfRectangle;
  S, DisplayWidth, DisplayHeight: Double;
begin
  Box := Page.CropBox;
  S := Scale;
  if Page.UserUnit > 0 then
    S := S * Page.UserUnit;
  PageDisplaySize(Page, Rotation, DisplayWidth, DisplayHeight);
  Width := Max(1, Ceil(DisplayWidth * Scale - 0.01));
  Height := Max(1, Ceil(DisplayHeight * Scale - 0.01));
  case NormalRotation(Page, Rotation) of
    90: Result := PdfMatrix(0, S, S, 0, -Box.Bottom * S, -Box.Left * S);
    180: Result := PdfMatrix(-S, 0, 0, S, Box.Right * S, -Box.Bottom * S);
    270: Result := PdfMatrix(0, -S, -S, 0, Box.Top * S, Box.Right * S);
  else
    Result := PdfMatrix(S, 0, 0, -S, -Box.Left * S, Box.Top * S);
  end;
end;

function RenderPageToRaster(Document: TPdfDocument; Page: TPdfPage; Scale: Double; Rotation: LongInt;
  Fonts: TPdfFontCache; Cancel: PBoolean): TPdfRaster;
var
  Width, Height: LongInt;
  Matrix: TPdfMatrix;
  Renderer: TPdfRenderer;
begin
  Matrix := PageMatrix(Page, Scale, Rotation, Width, Height);
  if Int64(Width) * Height > 100 * 1000 * 1000 then
    Exit(nil);
  Result := TPdfRaster.Create(Width, Height, $FFFFFFFF);
  Renderer := TPdfRenderer.Create(Document, Fonts);
  try
    Renderer.Cancel := Cancel;
    Renderer.PaintAnnotations := True;
    Renderer.RenderPage(Page, Result, Matrix);
  finally
    Renderer.Free;
  end;
end;

constructor TPdfRenderer.Create(Source: TPdfDocument; Fonts: TPdfFontCache);
begin
  inherited Create(Source, Fonts);
  FImageKeys := TList.Create;
  FImageValues := TList.Create;
  FShadingKeys := TList.Create;
  FShadingValues := TList.Create;
  FCellKeys := TList.Create;
  FCellValues := TList.Create;
  FFormStack := TList.Create;
  FHiddenGroups := TList.Create;
  FTextMatrix := IdentityMatrix;
  FLineMatrix := IdentityMatrix;
end;

destructor TPdfRenderer.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to FImageValues.Count - 1 do
    TObject(FImageValues[Index]).Free;
  for Index := 0 to FShadingValues.Count - 1 do
    TObject(FShadingValues[Index]).Free;
  for Index := 0 to FCellValues.Count - 1 do
    TObject(FCellValues[Index]).Free;
  FImageKeys.Free;
  FImageValues.Free;
  FShadingKeys.Free;
  FShadingValues.Free;
  FCellKeys.Free;
  FCellValues.Free;
  FFormStack.Free;
  FHiddenGroups.Free;
  inherited Destroy;
end;

{ Optional content: the groups the default configuration turns off. }
procedure TPdfRenderer.ReadOptionalContent;
var
  Properties, Defaults, Off, OnArray: TPdfObject;
  Index: LongInt;
  Item: TPdfObject;
begin
  if FOptionalContentRead then
    Exit;
  FOptionalContentRead := True;
  Properties := FDocument.GetDictionary(FDocument.Catalog, 'OCProperties');
  if Properties = nil then
    Exit;
  Defaults := FDocument.GetDictionary(Properties, 'D');
  if Defaults = nil then
    Exit;
  Off := FDocument.GetArray(Defaults, 'OFF');
  if FDocument.GetName(Defaults, 'BaseState') = 'OFF' then
  begin
    { Everything is off but what /ON lists. }
    OnArray := FDocument.GetArray(Properties, 'OCGs');
    if OnArray <> nil then
      for Index := 0 to Min(OnArray.Count, 10000) - 1 do
      begin
        Item := FDocument.ArrayItem(OnArray, Index);
        if Item <> nil then
          FHiddenGroups.Add(Item);
      end;
    OnArray := FDocument.GetArray(Defaults, 'ON');
    if OnArray <> nil then
      for Index := 0 to Min(OnArray.Count, 10000) - 1 do
        FHiddenGroups.Remove(FDocument.ArrayItem(OnArray, Index));
    Exit;
  end;
  if Off = nil then
    Exit;
  for Index := 0 to Min(Off.Count, 10000) - 1 do
  begin
    Item := FDocument.ArrayItem(Off, Index);
    if Item <> nil then
      FHiddenGroups.Add(Item);
  end;
end;

function TPdfRenderer.IsHiddenContent(Properties: TPdfObject): Boolean;
var
  Groups: TPdfObject;
  Policy: string;
  Index, HiddenCount, Count: LongInt;
  Item: TPdfObject;
begin
  Result := False;
  if (Properties = nil) or not Properties.IsDictionaryLike then
    Exit;
  ReadOptionalContent;
  if FHiddenGroups.Count = 0 then
    Exit;
  if FDocument.GetName(Properties, 'Type') <> 'OCMD' then
    Exit(FHiddenGroups.IndexOf(Properties) >= 0);
  { Membership dictionaries: /OCGs with the /P policy (AnyOn by default). }
  Groups := FDocument.Get(Properties, 'OCGs');
  if Groups = nil then
    Exit;
  if Groups.IsDictionaryLike then
    Exit(FHiddenGroups.IndexOf(Groups) >= 0);
  if Groups.Kind <> PdfArray then
    Exit;
  Policy := FDocument.GetName(Properties, 'P');
  HiddenCount := 0;
  Count := 0;
  for Index := 0 to Min(Groups.Count, 1000) - 1 do
  begin
    Item := FDocument.ArrayItem(Groups, Index);
    if Item = nil then
      Continue;
    Inc(Count);
    if FHiddenGroups.IndexOf(Item) >= 0 then
      Inc(HiddenCount);
  end;
  if Count = 0 then
    Exit;
  if Policy = 'AllOn' then
    Result := HiddenCount > 0
  else if Policy = 'AnyOff' then
    Result := HiddenCount = 0
  else if Policy = 'AllOff' then
    Result := HiddenCount < Count
  else
    Result := HiddenCount = Count;
end;

procedure TPdfRenderer.RenderPage(Page: TPdfPage; Raster: TPdfRaster; const Matrix: TPdfMatrix);
var
  Contents, Item: TPdfObject;
  Data, Part: TBytes;
  Index, Offset: LongInt;
  Coverage: TCoverage;
  Box: TPath;
begin
  if (Page = nil) or (Raster = nil) then
    Exit;
  FRaster := Raster;
  FreeAndNil(FState);
  FState := TPdfGraphicsState.Create(Matrix);
  FBaseMatrix := Matrix;
  FResources := Page.Resources;
  { Clip to the crop box. }
  if FPainting then
  begin
    BeginPath(Box);
    PathAddRectangle(Box, Page.CropBox.Left, Page.CropBox.Bottom, RectangleWidth(Page.CropBox),
      RectangleHeight(Page.CropBox));
    Coverage := FillCoverage(Box, Matrix, False, Raster.Bounds);
    Clip(Coverage);
  end;
  { The content: one stream or several joined by white space. }
  Contents := FDocument.Get(Page.Dictionary, 'Contents');
  Data := nil;
  if Contents <> nil then
  begin
    if Contents.Kind = PdfStream then
      Data := FDocument.StreamData(Contents)
    else if Contents.Kind = PdfArray then
      for Index := 0 to Min(Contents.Count, 10000) - 1 do
      begin
        Item := FDocument.ArrayItem(Contents, Index);
        if (Item = nil) or (Item.Kind <> PdfStream) then
          Continue;
        Part := FDocument.StreamData(Item);
        Offset := Length(Data);
        SetLength(Data, Offset + Length(Part) + 1);
        if Length(Part) > 0 then
          Move(Part[0], Data[Offset], Length(Part));
        Data[High(Data)] := 10;
      end;
  end;
  RunContent(Data, Page.Resources);
  if FPaintAnnotations and FPainting then
    DrawAnnotations(Page);
end;

procedure TPdfRenderer.ScanPage(Page: TPdfPage; const Matrix: TPdfMatrix);
var
  Dummy: TPdfRaster;
begin
  FPainting := False;
  Dummy := TPdfRaster.Create(1, 1, 0);
  try
    RenderPage(Page, Dummy, Matrix);
  finally
    Dummy.Free;
    FRaster := nil;
  end;
end;

procedure TPdfRenderer.DrawAnnotations(Page: TPdfPage);
var
  Annotations, Annotation, Appearance, Normal, Stream: TPdfObject;
  Index: LongInt;
  Flags: Int64;
  State, Subtype: string;
  Rectangle, Box, Bounds: TPdfRectangle;
  FormMatrix, Fit: TPdfMatrix;
begin
  Annotations := FDocument.GetArray(Page.Dictionary, 'Annots');
  if Annotations = nil then
    Exit;
  for Index := 0 to Min(Annotations.Count, 5000) - 1 do
  begin
    if Cancelled then
      Exit;
    Annotation := FDocument.ArrayItem(Annotations, Index);
    if (Annotation = nil) or not Annotation.IsDictionaryLike then
      Continue;
    Flags := FDocument.GetInteger(Annotation, 'F', 0);
    if (Flags and (AnnotationHidden or AnnotationNoView)) <> 0 then
      Continue;
    Subtype := FDocument.GetName(Annotation, 'Subtype');
    if Subtype = 'Popup' then
      Continue;
    if IsHiddenContent(FDocument.GetDictionary(Annotation, 'OC')) then
      Continue;
    Appearance := FDocument.GetDictionary(Annotation, 'AP');
    if Appearance = nil then
      Continue;
    Normal := FDocument.Get(Appearance, 'N');
    if Normal = nil then
      Continue;
    Stream := nil;
    if Normal.Kind = PdfStream then
      Stream := Normal
    else if Normal.IsDictionaryLike then
    begin
      State := FDocument.GetName(Annotation, 'AS');
      if State <> '' then
        Stream := FDocument.Get(Normal, State);
    end;
    if (Stream = nil) or (Stream.Kind <> PdfStream) then
      Continue;
    if not FDocument.GetRectangle(Annotation, 'Rect', Rectangle) then
      Continue;
    if not FDocument.GetRectangle(Stream, 'BBox', Box) then
      Continue;
    FormMatrix := FDocument.GetMatrix(Stream, 'Matrix');
    Bounds := TransformRectangle(FormMatrix, Box);
    if (RectangleWidth(Bounds) <= 0) or (RectangleHeight(Bounds) <= 0) then
      Continue;
    { 12.5.5: the transformed box is fitted to the annotation's rectangle. }
    Fit := PdfMatrix(RectangleWidth(Rectangle) / RectangleWidth(Bounds), 0, 0,
      RectangleHeight(Rectangle) / RectangleHeight(Bounds),
      Rectangle.Left - Bounds.Left * RectangleWidth(Rectangle) / RectangleWidth(Bounds),
      Rectangle.Bottom - Bounds.Bottom * RectangleHeight(Rectangle) / RectangleHeight(Bounds));
    FState.Free;
    FState := TPdfGraphicsState.Create(FBaseMatrix);
    DrawForm(Stream, Fit, True);
  end;
end;

{ ---- Text ---- }

procedure TPdfRenderer.NextLine(X, Y: Double);
begin
  FLineMatrix := MultiplyMatrices(PdfMatrix(1, 0, 0, 1, X, Y), FLineMatrix);
  FTextMatrix := FLineMatrix;
end;

procedure TPdfRenderer.AdvanceText(Amount: Double);
begin
  if (FState.Font <> nil) and FState.Font.Vertical then
    FTextMatrix := MultiplyMatrices(PdfMatrix(1, 0, 0, 1, 0, Amount), FTextMatrix)
  else
    FTextMatrix := MultiplyMatrices(PdfMatrix(1, 0, 0, 1, Amount, 0), FTextMatrix);
end;

procedure TPdfRenderer.PaintGlyphs(const Lines: TPolylines; const UserPath: TPath; HasUserPath: Boolean);
var
  Coverage: TCoverage;
  Limit: TPixelBox;
  Mode, Index: LongInt;
begin
  Mode := FState.RenderMode;
  if Mode in [4, 5, 6, 7] then
  begin
    { Kept for the clip at ET. }
    FHasTextClip := True;
    if Length(FTextClip) < FTextClipCount + Length(Lines) then
      SetLength(FTextClip, Max(FTextClipCount + Length(Lines), 2 * Length(FTextClip)));
    for Index := 0 to High(Lines) do
    begin
      FTextClip[FTextClipCount] := Lines[Index];
      Inc(FTextClipCount);
    end;
  end;
  if not Visible or (Mode in [3, 7]) then
    Exit;
  Limit := FRaster.Bounds;
  if FState.Clip <> nil then
    Limit := IntersectBoxes(Limit, FState.Clip.Box);
  if Mode in [0, 2, 4, 6] then
  begin
    Coverage := PolylineCoverage(Lines, False, Limit);
    PaintColor(Coverage, FState.Fill, FState.FillAlpha);
  end;
  if (Mode in [1, 2, 5, 6]) and HasUserPath then
  begin
    Coverage := StrokeCoverage(UserPath, FState.Matrix, StrokeParameters, Limit);
    PaintColor(Coverage, FState.Stroke, FState.StrokeAlpha);
  end;
end;

procedure TPdfRenderer.FinishTextObject;
var
  Coverage: TCoverage;
  Lines: TPolylines;
begin
  if FHasTextClip and FPainting then
  begin
    Lines := Copy(FTextClip, 0, FTextClipCount);
    Coverage := PolylineCoverage(Lines, False, FRaster.Bounds);
    Clip(Coverage);
  end;
  FTextClip := nil;
  FTextClipCount := 0;
  FHasTextClip := False;
  FInText := False;
end;

procedure TPdfRenderer.RunType3Glyph(Font: TPdfFont; const Glyph: TPdfGlyph; const TextToDevice: TPdfMatrix);
var
  Procedure_: TPdfObject;
  Saved: TPdfGraphicsState;
  SavedText, SavedLine, SavedBase: TPdfMatrix;
  SavedPath: TPath;
  SavedInText, SavedLocked: Boolean;
  SavedClip: TPolylines;
  SavedClipCount: LongInt;
  SavedHasClip: Boolean;
begin
  Procedure_ := Font.CharProc(Glyph.Code);
  if (Procedure_ = nil) or not Visible or (FState.RenderMode in [3, 7]) then
    Exit;
  if FFormStack.IndexOf(Procedure_) >= 0 then
    Exit;
  Saved := FState;
  FState := Saved.Copy;
  SavedText := FTextMatrix;
  SavedLine := FLineMatrix;
  SavedBase := FBaseMatrix;
  SavedPath := FPath;
  SavedInText := FInText;
  SavedLocked := FColorLocked;
  SavedClip := FTextClip;
  SavedClipCount := FTextClipCount;
  SavedHasClip := FHasTextClip;
  FTextClip := nil;
  FTextClipCount := 0;
  FHasTextClip := False;
  BeginPath(FPath);
  FFormStack.Add(Procedure_);
  try
    FState.Matrix := MultiplyMatrices(Font.FontMatrix, TextToDevice);
    FBaseMatrix := FState.Matrix;
    FInText := False;
    if Font.Resources <> nil then
      RunContent(FDocument.StreamData(Procedure_), Font.Resources)
    else
      RunContent(FDocument.StreamData(Procedure_), FResources);
  finally
    FFormStack.Remove(Procedure_);
    FState.Free;
    FState := Saved;
    FTextMatrix := SavedText;
    FLineMatrix := SavedLine;
    FBaseMatrix := SavedBase;
    FPath := SavedPath;
    FInText := SavedInText;
    FColorLocked := SavedLocked;
    FTextClip := SavedClip;
    FTextClipCount := SavedClipCount;
    FHasTextClip := SavedHasClip;
  end;
end;

procedure TPdfRenderer.ShowText(const Text: RawByteString);
var
  Font: TPdfFont;
  Position, Count: LongInt;
  Glyph: TPdfGlyph;
  Size, Scaling, Advance: Double;
  TextToUser, TextToDevice, GlyphToText, GlyphToDevice: TPdfMatrix;
  GlyphPath: PGlyphPath;
  HorizontalScale: Double;
  Lines, GlyphLines: TPolylines;
  LineCount, Index: LongInt;
  UserPath: TPath;
  NeedUserPath: Boolean;
  Quad: TGlyphQuad;
  Top, Bottom: Double;
begin
  Font := FState.Font;
  if Font = nil then
    Exit;
  Size := FState.FontSize;
  Scaling := FState.HorizontalScaling;
  Position := 0;
  Lines := nil;
  LineCount := 0;
  BeginPath(UserPath);
  NeedUserPath := FState.RenderMode in [1, 2, 5, 6];
  Count := 0;
  while Font.NextGlyph(Text, Position, Glyph) do
  begin
    Inc(Count);
    if Count > 100000 then
      Break;
    { Text space to user space: the text state then the text matrix. }
    TextToUser := MultiplyMatrices(PdfMatrix(Size * Scaling, 0, 0, Size, 0, FState.Rise), FTextMatrix);
    { The origin of a vertical glyph is its position vector away (9.7.4.3),
      in glyph units: the text state's matrix scales it to the font size. }
    if Font.Vertical then
      TextToUser := MultiplyMatrices(PdfMatrix(1, 0, 0, 1, -Glyph.OriginX, -Glyph.OriginY), TextToUser);
    TextToDevice := MultiplyMatrices(TextToUser, FState.Matrix);
    if Assigned(FOnGlyph) then
    begin
      if Font.Vertical then
      begin
        Bottom := 0;
        Top := 1;
      end
      else
      begin
        Bottom := -0.22;
        Top := 0.88;
      end;
      Quad[0] := ApplyMatrix(TextToDevice, 0, Bottom);
      Quad[1] := ApplyMatrix(TextToDevice, Glyph.Width, Bottom);
      Quad[2] := ApplyMatrix(TextToDevice, Glyph.Width, Top);
      Quad[3] := ApplyMatrix(TextToDevice, 0, Top);
      if FHiddenDepth = 0 then
        FOnGlyph(Self, Glyph, Quad, Size * MatrixScale(MultiplyMatrices(FTextMatrix, FState.Matrix)));
    end;
    if Font.Kind = FontKindType3 then
      RunType3Glyph(Font, Glyph, TextToDevice)
    else if FPainting and (FHiddenDepth = 0) and not (FState.RenderMode in [3]) and (Glyph.Glyph >= 0) then
    begin
      GlyphPath := Font.GlyphPath(Glyph.Glyph, HorizontalScale, Glyph.Width);
      if GlyphPath <> nil then
      begin
        GlyphToText := PdfMatrix(HorizontalScale, 0, 0, 1, 0, 0);
        GlyphToDevice := MultiplyMatrices(GlyphToText, TextToDevice);
        if IsFiniteMatrix(GlyphToDevice) and (MatrixScale(GlyphToDevice) < 100000) then
        begin
          GlyphLines := FlattenPath(GlyphPath^.Path, ToTransform(GlyphToDevice), 0.2);
          if LineCount + Length(GlyphLines) > Length(Lines) then
            SetLength(Lines, Max(LineCount + Length(GlyphLines), 2 * Length(Lines)));
          for Index := 0 to High(GlyphLines) do
          begin
            Lines[LineCount] := GlyphLines[Index];
            Inc(LineCount);
          end;
          if NeedUserPath then
            PathAppend(UserPath, GlyphPath^.Path, ToTransform(MultiplyMatrices(GlyphToText, TextToUser)));
        end;
      end;
    end;
    { Advance (9.4.4). }
    if Font.Vertical then
      Advance := -Glyph.Height * Size + FState.CharacterSpacing
    else
      Advance := (Glyph.Width * Size + FState.CharacterSpacing) * Scaling;
    if Glyph.IsSpace then
    begin
      if Font.Vertical then
        Advance := Advance + FState.WordSpacing
      else
        Advance := Advance + FState.WordSpacing * Scaling;
    end;
    if Font.Vertical then
      AdvanceText(-Advance)
    else
      AdvanceText(Advance);
  end;
  if LineCount > 0 then
  begin
    SetLength(Lines, LineCount);
    PaintGlyphs(Lines, UserPath, NeedUserPath);
  end;
end;

procedure TPdfRenderer.ShowTextArray(Items: TPdfObject);
var
  Index: LongInt;
  Item: TPdfObject;
  Size: Double;
begin
  if (Items = nil) or (Items.Kind <> PdfArray) then
    Exit;
  Size := FState.FontSize;
  for Index := 0 to Items.Count - 1 do
  begin
    Item := Items[Index];
    if Item.Kind = PdfString then
      ShowText(Item.Text)
    else if Item.Kind = PdfNumber then
    begin
      if (FState.Font <> nil) and FState.Font.Vertical then
        AdvanceText(Item.NumberValue / 1000 * Size)
      else
        AdvanceText(-Item.NumberValue / 1000 * Size * FState.HorizontalScaling);
    end;
  end;
end;

{ ---- XObjects, images and shadings ---- }

function TPdfRenderer.NeedsGroup: Boolean;
begin
  Result := (FState.FillAlpha < 1) or (FState.BlendMode <> BlendNormal) or (FState.SoftMask <> nil);
end;

procedure TPdfRenderer.RunInto(Raster: TPdfRaster; State: TPdfGraphicsState; const Data: TBytes;
  Resources: TPdfObject; const BaseMatrix: TPdfMatrix);
var
  SavedRaster: TPdfRaster;
  SavedState: TPdfGraphicsState;
  SavedBase, SavedText, SavedLine: TPdfMatrix;
  SavedPath: TPath;
  SavedInText, SavedLocked: Boolean;
  SavedClip: TPolylines;
  SavedClipCount: LongInt;
  SavedHasClip: Boolean;
begin
  SavedRaster := FRaster;
  SavedState := FState;
  SavedBase := FBaseMatrix;
  SavedText := FTextMatrix;
  SavedLine := FLineMatrix;
  SavedPath := FPath;
  SavedInText := FInText;
  SavedLocked := FColorLocked;
  SavedClip := FTextClip;
  SavedClipCount := FTextClipCount;
  SavedHasClip := FHasTextClip;
  FRaster := Raster;
  FState := State;
  FBaseMatrix := BaseMatrix;
  FTextClip := nil;
  FTextClipCount := 0;
  FHasTextClip := False;
  FInText := False;
  BeginPath(FPath);
  try
    RunContent(Data, Resources);
  finally
    FState := SavedState;
    FRaster := SavedRaster;
    FBaseMatrix := SavedBase;
    FTextMatrix := SavedText;
    FLineMatrix := SavedLine;
    FPath := SavedPath;
    FInText := SavedInText;
    FColorLocked := SavedLocked;
    FTextClip := SavedClip;
    FTextClipCount := SavedClipCount;
    FHasTextClip := SavedHasClip;
  end;
end;

procedure TPdfRenderer.DrawForm(Form: TPdfObject; const ExtraMatrix: TPdfMatrix; IsAnnotation: Boolean);
var
  Box: TPdfRectangle;
  BoxPath: TPath;
  Coverage: TCoverage;
  Matrix: TPdfMatrix;
  Resources, Group: TPdfObject;
  Data: TBytes;
  GroupRaster: TPdfRaster;
  GroupState, Saved: TPdfGraphicsState;
  Target: TPaintTarget;
  Area: TPixelBox;
  Y: LongInt;
begin
  if (Form = nil) or (Form.Kind <> PdfStream) or (FFormStack.IndexOf(Form) >= 0) or (FFormStack.Count > 24) then
    Exit;
  if IsHiddenContent(FDocument.GetDictionary(Form, 'OC')) then
    Exit;
  Matrix := FDocument.GetMatrix(Form, 'Matrix');
  if not IsFiniteMatrix(Matrix) then
    Exit;
  Data := FDocument.StreamData(Form);
  Resources := FDocument.GetDictionary(Form, 'Resources');
  if Resources = nil then
    Resources := FResources;
  FFormStack.Add(Form);
  Saved := FState;
  FState := Saved.Copy;
  try
    FState.Matrix := MultiplyMatrices(MultiplyMatrices(Matrix, ExtraMatrix), FState.Matrix);
    Coverage.Values := nil;
    if FDocument.GetRectangle(Form, 'BBox', Box) and FPainting then
    begin
      BeginPath(BoxPath);
      PathAddRectangle(BoxPath, Box.Left, Box.Bottom, RectangleWidth(Box), RectangleHeight(Box));
      Coverage := FillCoverage(BoxPath, FState.Matrix, False, FRaster.Bounds);
      Clip(Coverage);
    end;
    Group := FDocument.GetDictionary(Form, 'Group');
    if FPainting and (Group <> nil) and (FDocument.GetName(Group, 'S') = 'Transparency') and NeedsGroup then
    begin
      { Rendered apart, then composited with alpha, blend mode and mask. }
      GroupRaster := TPdfRaster.Create(FRaster.Width, FRaster.Height, 0);
      GroupState := FState.Copy;
      GroupState.FillAlpha := 1;
      GroupState.StrokeAlpha := 1;
      GroupState.BlendMode := BlendNormal;
      GroupState.SetSoftMask(nil);
      try
        RunInto(GroupRaster, GroupState, Data, Resources, FState.Matrix);
        Target := FillTarget;
        Area := Target.Box;
        if FState.Clip <> nil then
          Area := IntersectBoxes(Area, FState.Clip.Box);
        for Y := Area.Top to Area.Bottom - 1 do
          PaintSpan(Target, Y, Area.Left, Area.Right - Area.Left, nil, GroupRaster.Line(Y) + Area.Left, 0);
      finally
        GroupState.Free;
        GroupRaster.Free;
      end;
    end
    else
    begin
      FBaseMatrix := FState.Matrix;
      RunInto(FRaster, FState, Data, Resources, FState.Matrix);
    end;
  finally
    FState.Free;
    FState := Saved;
    FFormStack.Remove(Form);
  end;
end;

procedure TPdfRenderer.PaintImage(Image: TObject);
var
  Picture: TPdfImage;
  Mask: TPdfRaster;
  Coverage: TCoverage;
  Target: TPaintTarget;
  Box: TPixelBox;
  Y, X, Width: LongInt;
  Line: PLongWord;
begin
  Picture := TPdfImage(Image);
  if (Picture = nil) or not Visible then
    Exit;
  if Picture.IsStencil and (FState.Fill.Space <> nil) and (FState.Fill.Space.Family = FamilyPattern) then
  begin
    { A stencil painted with a pattern: its alpha is the coverage. }
    Mask := TPdfRaster.Create(FRaster.Width, FRaster.Height, 0);
    try
      Target := PaintTarget(Mask, FState.Clip, nil, 255, BlendNormal);
      DrawImage(Target, Picture, FState.Matrix, $FFFFFFFF);
      Box := Target.Box;
      Coverage.Box := Box;
      Width := Box.Right - Box.Left;
      if Width <= 0 then
        Exit;
      SetLength(Coverage.Values, Width * (Box.Bottom - Box.Top));
      for Y := Box.Top to Box.Bottom - 1 do
      begin
        Line := Mask.Line(Y);
        for X := Box.Left to Box.Right - 1 do
          Coverage.Values[(Y - Box.Top) * Width + X - Box.Left] := Line[X] shr 24;
      end;
      PaintColor(Coverage, FState.Fill, FState.FillAlpha);
    finally
      Mask.Free;
    end;
    Exit;
  end;
  DrawImage(FillTarget, Picture, FState.Matrix, PaintColorValue(FState.Fill));
end;

procedure TPdfRenderer.DrawImageObject(Stream: TPdfObject);
var
  Index: LongInt;
  Image: TPdfImage;
  Area, Limit: Double;
begin
  if not Visible then
    Exit;
  if IsHiddenContent(FDocument.GetDictionary(Stream, 'OC')) then
    Exit;
  Index := FImageKeys.IndexOf(Stream);
  if Index >= 0 then
    Image := TPdfImage(FImageValues[Index])
  else
  begin
    { Decode at no more than needed: four times the device area. }
    Area := Abs(FState.Matrix.A * FState.Matrix.D - FState.Matrix.B * FState.Matrix.C);
    Limit := Max(1024 * 1024, Min(16 * 1024 * 1024, 4 * Area));
    Image := LoadImage(FDocument, Stream, @LookupColorSpace, Trunc(Limit));
    if FImageKeys.Count >= MaximumCachedImages then
    begin
      TObject(FImageValues[0]).Free;
      FImageValues.Delete(0);
      FImageKeys.Delete(0);
    end;
    FImageKeys.Add(Stream);
    FImageValues.Add(Image);
  end;
  PaintImage(Image);
end;

procedure TPdfRenderer.DrawInlineImage(Parser: TContentParser);
var
  Image: TPdfImage;
begin
  if not Visible or (Parser.OperandCount < 1) then
    Exit;
  Image := LoadInlineImage(FDocument, Parser.Operands[0], Parser.InlineData, @LookupColorSpace);
  try
    PaintImage(Image);
  finally
    Image.Free;
  end;
end;

procedure TPdfRenderer.DoXObject(const Name: string);
var
  XObject: TPdfObject;
  Subtype: string;
begin
  XObject := FDocument.Resolve(Resource('XObject', Name));
  if (XObject = nil) or (XObject.Kind <> PdfStream) then
    Exit;
  Subtype := FDocument.GetName(XObject, 'Subtype');
  if Subtype = 'Image' then
    DrawImageObject(XObject)
  else if Subtype = 'Form' then
    DrawForm(XObject, IdentityMatrix, False);
end;

function TPdfRenderer.ShadingFor(Value: TPdfObject): TObject;
var
  Index: LongInt;
begin
  Value := FDocument.Resolve(Value);
  Result := nil;
  if Value = nil then
    Exit;
  Index := FShadingKeys.IndexOf(Value);
  if Index >= 0 then
    Exit(TObject(FShadingValues[Index]));
  Result := LoadShading(FDocument, Value, @LookupColorSpace);
  if FShadingKeys.Count < 1024 then
  begin
    FShadingKeys.Add(Value);
    FShadingValues.Add(Result);
  end
  else
    Own(Result);
end;

procedure TPdfRenderer.PaintShadingOperator(const Name: string);
var
  Shading: TPdfShading;
  Box: TPixelBox;
begin
  if not Visible then
    Exit;
  Shading := TPdfShading(ShadingFor(Resource('Shading', Name)));
  if Shading = nil then
    Exit;
  Box := FRaster.Bounds;
  if FState.Clip <> nil then
    Box := IntersectBoxes(Box, FState.Clip.Box);
  PaintShading(FillTarget, Shading, FState.Matrix, Box, nil, False);
end;

{ ---- Patterns ---- }

procedure TPdfRenderer.PaintShadingPattern(const Coverage: TCoverage; Pattern: TPdfObject; Alpha: Double);
var
  Shading: TPdfShading;
  Matrix: TPdfMatrix;
begin
  Shading := TPdfShading(ShadingFor(FDocument.Get(Pattern, 'Shading')));
  if (Shading = nil) or IsEmptyCoverage(Coverage) then
    Exit;
  Matrix := MultiplyMatrices(FDocument.GetMatrix(Pattern, 'Matrix'), FBaseMatrix);
  PaintShading(TargetFor(Alpha), Shading, Matrix, Coverage.Box, @Coverage.Values[0], True);
end;

function TPdfRenderer.TilingCell(Pattern: TPdfObject; const Color: TPaintColor; const PatternToDevice: TPdfMatrix;
  out CellMatrix: TPdfMatrix): TPdfRaster;
var
  StepX, StepY, ScaleX, ScaleY: Double;
  Box: TPdfRectangle;
  CellWidth, CellHeight, OffsetX, OffsetY: LongInt;
  State: TPdfGraphicsState;
  BoxPath: TPath;
  Coverage: TCoverage;
  Data: TBytes;
  Resources: TPdfObject;
  Uncolored: Boolean;
  Base: TPdfColorSpace;
begin
  Result := nil;
  CellMatrix := IdentityMatrix;
  StepX := Abs(FDocument.GetNumber(Pattern, 'XStep', 0));
  StepY := Abs(FDocument.GetNumber(Pattern, 'YStep', 0));
  if not FDocument.GetRectangle(Pattern, 'BBox', Box) then
    Exit;
  if StepX = 0 then
    StepX := RectangleWidth(Box);
  if StepY = 0 then
    StepY := RectangleHeight(Box);
  if (StepX <= 0) or (StepY <= 0) or IsNan(StepX) or IsNan(StepY) then
    Exit;
  { The cell at the device resolution of the pattern. }
  ScaleX := Hypot(PatternToDevice.A, PatternToDevice.B);
  ScaleY := Hypot(PatternToDevice.C, PatternToDevice.D);
  if (ScaleX * StepX < 1E-3) or (ScaleY * StepY < 1E-3) then
    Exit;
  CellWidth := Max(1, Ceil(StepX * ScaleX - 0.01));
  CellHeight := Max(1, Ceil(StepY * ScaleY - 0.01));
  while (Int64(CellWidth) * CellHeight > MaximumCellPixels) or (CellWidth > 8192) or (CellHeight > 8192) do
  begin
    CellWidth := Max(1, CellWidth div 2);
    CellHeight := Max(1, CellHeight div 2);
  end;
  { Pattern space to cell pixels: the cell starts at the box's corner. }
  CellMatrix := MultiplyMatrices(PdfMatrix(1, 0, 0, 1, -Box.Left, -Box.Bottom),
    PdfMatrix(CellWidth / StepX, 0, 0, -CellHeight / StepY, 0, CellHeight));
  Result := TPdfRaster.Create(CellWidth, CellHeight, 0);
  Data := FDocument.StreamData(Pattern);
  Resources := FDocument.GetDictionary(Pattern, 'Resources');
  if Resources = nil then
    Resources := FResources;
  Uncolored := FDocument.GetInteger(Pattern, 'PaintType', 1) = 2;
  { Content reaching past the cell wraps around: draw it at the
    neighbouring offsets too. }
  for OffsetY := -1 to 1 do
    for OffsetX := -1 to 1 do
    begin
      State := TPdfGraphicsState.Create(MultiplyMatrices(PdfMatrix(1, 0, 0, 1, OffsetX * StepX, OffsetY * StepY),
        CellMatrix));
      try
        BeginPath(BoxPath);
        PathAddRectangle(BoxPath, Box.Left, Box.Bottom, RectangleWidth(Box), RectangleHeight(Box));
        Coverage := FillCoverage(BoxPath, State.Matrix, False, Result.Bounds);
        if IsEmptyCoverage(Coverage) then
          Continue;
        State.SetClip(IntersectClip(nil, Result.Width, Result.Height, Coverage));
        if Uncolored and (Color.Space is TPatternColorSpace) then
        begin
          Base := TPatternColorSpace(Color.Space).Base;
          if Base <> nil then
          begin
            State.Fill.Space := Base;
            State.Fill.Components := Color.Components;
            State.Stroke := State.Fill;
          end;
        end;
        FColorLocked := Uncolored;
        RunInto(Result, State, Data, Resources, State.Matrix);
      finally
        FColorLocked := False;
        State.Free;
      end;
    end;
end;

procedure TPdfRenderer.PaintTiling(const Coverage: TCoverage; Pattern: TPdfObject; const Color: TPaintColor;
  Alpha: Double);
var
  PatternToDevice, DeviceToCell, CellMatrix: TPdfMatrix;
  Cell: TPdfRaster;
  Index: LongInt;
  Target: TPaintTarget;
  Box: TPixelBox;
  Row: array of LongWord;
  X, Y, CoverageWidth, CellX, CellY: LongInt;
  Point: TPdfPoint;
  Key: PtrUInt;
  Entry: TTilingCell;
begin
  if IsEmptyCoverage(Coverage) or (FFormStack.IndexOf(Pattern) >= 0) then
    Exit;
  PatternToDevice := MultiplyMatrices(FDocument.GetMatrix(Pattern, 'Matrix'), FBaseMatrix);
  if not IsFiniteMatrix(PatternToDevice) then
    Exit;
  { Cells are kept per pattern, base matrix and (uncoloured) colour. }
  Key := PtrUInt(Pattern) xor PtrUInt(Round(PatternToDevice.A * 1000) * 31 + Round(PatternToDevice.D * 1000) * 17 +
    Round(PatternToDevice.B * 1000) * 7 + Round(PatternToDevice.C * 1000) * 3) xor PtrUInt(PaintColorValue(Color));
  Index := FCellKeys.IndexOf(Pointer(Key));
  if Index >= 0 then
  begin
    Cell := TTilingCell(FCellValues[Index]).Raster;
    CellMatrix := TTilingCell(FCellValues[Index]).Matrix;
  end
  else
  begin
    FFormStack.Add(Pattern);
    try
      Cell := TilingCell(Pattern, Color, PatternToDevice, CellMatrix);
    finally
      FFormStack.Remove(Pattern);
    end;
    if Cell = nil then
      Exit;
    Entry := TTilingCell.Create;
    Entry.Raster := Cell;
    Entry.Matrix := CellMatrix;
    if FCellKeys.Count >= 32 then
    begin
      TObject(FCellValues[0]).Free;
      FCellValues.Delete(0);
      FCellKeys.Delete(0);
    end;
    FCellKeys.Add(Pointer(Key));
    FCellValues.Add(Entry);
  end;
  if not InvertMatrix(PatternToDevice, DeviceToCell) then
    Exit;
  DeviceToCell := MultiplyMatrices(DeviceToCell, CellMatrix);
  Target := TargetFor(Alpha);
  Box := IntersectBoxes(Coverage.Box, Target.Box);
  if IsEmptyBox(Box) then
    Exit;
  CoverageWidth := Coverage.Box.Right - Coverage.Box.Left;
  SetLength(Row, Box.Right - Box.Left);
  for Y := Box.Top to Box.Bottom - 1 do
  begin
    for X := Box.Left to Box.Right - 1 do
    begin
      Point := ApplyMatrix(DeviceToCell, X + 0.5, Y + 0.5);
      CellX := Floor(Point.X) mod Cell.Width;
      if CellX < 0 then
        Inc(CellX, Cell.Width);
      CellY := Floor(Point.Y) mod Cell.Height;
      if CellY < 0 then
        Inc(CellY, Cell.Height);
      Row[X - Box.Left] := Cell.Pixels[CellY * Cell.Width + CellX];
    end;
    PaintSpan(Target, Y, Box.Left, Box.Right - Box.Left,
      @Coverage.Values[(Y - Coverage.Box.Top) * CoverageWidth + Box.Left - Coverage.Box.Left], @Row[0], 0);
  end;
end;

procedure TPdfRenderer.PaintColor(const Coverage: TCoverage; const Color: TPaintColor; Alpha: Double);
var
  Pattern: TPdfObject;
begin
  if (Color.Space = nil) or (Color.Space.Family <> FamilyPattern) then
  begin
    inherited PaintColor(Coverage, Color, Alpha);
    Exit;
  end;
  Pattern := FDocument.Resolve(Color.Pattern);
  if (Pattern = nil) or not Pattern.IsDictionaryLike or IsEmptyCoverage(Coverage) then
    Exit;
  case FDocument.GetInteger(Pattern, 'PatternType', 0) of
    1: if Pattern.Kind = PdfStream then PaintTiling(Coverage, Pattern, Color, Alpha);
    2: PaintShadingPattern(Coverage, Pattern, Alpha);
  end;
end;

{ ---- Soft masks ---- }

procedure TPdfRenderer.ApplySoftMask(Value: TPdfObject);
var
  Form, Group, Backdrop, Transfer: TPdfObject;
  Luminosity: Boolean;
  Raster: TPdfRaster;
  State: TPdfGraphicsState;
  Mask: TPdfMask;
  Fill: LongWord;
  Space: TPdfColorSpace;
  Components: TColorComponents;
  Rgb: TRgb;
  Index, Count: LongInt;
  Table: array[0..255] of Byte;
  TransferFunction: TPdfFunction;
  Outputs: TFunctionValues;
  Pixel: LongWord;
  Value_: Byte;
  Box: TPixelBox;
  X, Y: LongInt;
  FormMatrix: TPdfMatrix;
begin
  if (Value = nil) or (Value.Kind = PdfName) or not Value.IsDictionaryLike or not FPainting then
  begin
    FState.SetSoftMask(nil);
    Exit;
  end;
  Form := FDocument.Get(Value, 'G');
  if (Form = nil) or (Form.Kind <> PdfStream) or (FFormStack.IndexOf(Form) >= 0) then
  begin
    FState.SetSoftMask(nil);
    Exit;
  end;
  Luminosity := FDocument.GetName(Value, 'S') <> 'Alpha';
  Fill := 0;
  if Luminosity then
  begin
    { The backdrop colour in the group's colour space (black if none). }
    Fill := $FF000000;
    Backdrop := FDocument.GetArray(Value, 'BC');
    Group := FDocument.GetDictionary(Form, 'Group');
    Space := nil;
    if Group <> nil then
      Space := ColorSpaceFor(FDocument.Get(Group, 'CS'));
    if (Backdrop <> nil) and (Space <> nil) then
    begin
      FillChar(Components, SizeOf(Components), 0);
      Count := Min(Backdrop.Count, MaximumComponents);
      for Index := 0 to Count - 1 do
        Components[Index] := FDocument.ArrayNumber(Backdrop, Index, 0);
      Rgb := Space.ToRgb(Components);
      Fill := $FF000000 or (LongWord(Round(Rgb.Red * 255)) shl 16) or (LongWord(Round(Rgb.Green * 255)) shl 8) or
        LongWord(Round(Rgb.Blue * 255));
    end;
  end;
  { The transfer function, as a table. }
  for Index := 0 to 255 do
    Table[Index] := Index;
  Transfer := FDocument.Get(Value, 'TR');
  if (Transfer <> nil) and not Transfer.IsName('Identity') then
  begin
    TransferFunction := LoadFunction(FDocument, Transfer);
    if TransferFunction <> nil then
      try
        for Index := 0 to 255 do
        begin
          FillChar(Outputs, SizeOf(Outputs), 0);
          TransferFunction.EvaluateAt(Index / 255, Outputs);
          Table[Index] := Round(Max(0, Min(1, Outputs[0])) * 255);
        end;
      finally
        TransferFunction.Free;
      end;
  end;
  Raster := TPdfRaster.Create(FRaster.Width, FRaster.Height, Fill);
  FormMatrix := FDocument.GetMatrix(Form, 'Matrix');
  State := TPdfGraphicsState.Create(MultiplyMatrices(FormMatrix, FState.Matrix));
  FFormStack.Add(Form);
  try
    RunInto(Raster, State, FDocument.StreamData(Form), FDocument.GetDictionary(Form, 'Resources'), State.Matrix);
    Mask := TPdfMask.Create(Raster.Width, Raster.Height);
    Box := PixelBox(Raster.Width, Raster.Height, 0, 0);
    for Y := 0 to Raster.Height - 1 do
      for X := 0 to Raster.Width - 1 do
      begin
        Pixel := Raster.Pixels[Y * Raster.Width + X];
        if Luminosity then
          Value_ := (((Pixel shr 16) and $FF) * 77 + ((Pixel shr 8) and $FF) * 151 + (Pixel and $FF) * 28) shr 8
        else
          Value_ := Pixel shr 24;
        Value_ := Table[Value_];
        Mask.Values[Y * Raster.Width + X] := Value_;
        if Value_ <> 0 then
        begin
          if X < Box.Left then
            Box.Left := X;
          if X + 1 > Box.Right then
            Box.Right := X + 1;
          if Y < Box.Top then
            Box.Top := Y;
          if Y + 1 > Box.Bottom then
            Box.Bottom := Y + 1;
        end;
      end;
    if IsEmptyBox(Box) then
      Box := PixelBox(0, 0, 0, 0);
    Mask.Box := Box;
    FState.SetSoftMask(Mask);
  finally
    FFormStack.Remove(Form);
    State.Free;
    Raster.Free;
  end;
end;

{ ---- Operators ---- }

procedure TPdfRenderer.Execute(Parser: TContentParser);
var
  Operation: string;
begin
  Operation := Parser.OperatorName;
  if Operation = '' then
    Exit;
  { Uncoloured Type 3 glyphs and uncoloured patterns ignore colours. }
  if FColorLocked then
    if (Operation = 'g') or (Operation = 'G') or (Operation = 'rg') or (Operation = 'RG') or (Operation = 'k') or
      (Operation = 'K') or (Operation = 'cs') or (Operation = 'CS') or (Operation = 'sc') or (Operation = 'SC') or
      (Operation = 'scn') or (Operation = 'SCN') then
      Exit;
  case Operation of
    'BT':
      begin
        FTextMatrix := IdentityMatrix;
        FLineMatrix := IdentityMatrix;
        FInText := True;
      end;
    'ET':
      FinishTextObject;
    'Tc': FState.CharacterSpacing := Parser.Number(0);
    'Tw': FState.WordSpacing := Parser.Number(0);
    'Tz': FState.HorizontalScaling := Parser.Number(0, 100) / 100;
    'TL': FState.Leading := Parser.Number(0);
    'Tf':
      begin
        FState.Font := FFonts.FontFor(FDocument.Resolve(Resource('Font', Parser.Name(0))));
        FState.FontSize := Parser.Number(1, 0);
      end;
    'Tr': FState.RenderMode := Trunc(Parser.Number(0));
    'Ts': FState.Rise := Parser.Number(0);
    'Td': NextLine(Parser.Number(0), Parser.Number(1));
    'TD':
      begin
        FState.Leading := -Parser.Number(1);
        NextLine(Parser.Number(0), Parser.Number(1));
      end;
    'Tm':
      begin
        FLineMatrix := PdfMatrix(Parser.Number(0, 1), Parser.Number(1), Parser.Number(2), Parser.Number(3, 1),
          Parser.Number(4), Parser.Number(5));
        if not IsFiniteMatrix(FLineMatrix) then
          FLineMatrix := IdentityMatrix;
        FTextMatrix := FLineMatrix;
      end;
    'T*': NextLine(0, -FState.Leading);
    'Tj':
      if (Parser.Operands[0] <> nil) and (Parser.Operands[0].Kind = PdfString) then
        ShowText(Parser.Operands[0].Text);
    'TJ': ShowTextArray(Parser.Operands[0]);
    '''':
      begin
        NextLine(0, -FState.Leading);
        if (Parser.Operands[0] <> nil) and (Parser.Operands[0].Kind = PdfString) then
          ShowText(Parser.Operands[0].Text);
      end;
    '"':
      begin
        FState.WordSpacing := Parser.Number(0);
        FState.CharacterSpacing := Parser.Number(1);
        NextLine(0, -FState.Leading);
        if (Parser.Operands[2] <> nil) and (Parser.Operands[2].Kind = PdfString) then
          ShowText(Parser.Operands[2].Text);
      end;
    'Do': DoXObject(Parser.Name(0));
    'BI': DrawInlineImage(Parser);
    'sh': PaintShadingOperator(Parser.Name(0));
    'd0': ;
    'd1': FColorLocked := True;
  else
    inherited Execute(Parser);
  end;
end;

end.
