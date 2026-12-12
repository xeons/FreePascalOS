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
  Painting and hit testing a document: what a web view calls.

  TDocumentPainter keeps the display list of a TDocumentLayout and
  builds it again only when the layout's paint version moved (a
  restyle, a relayout, an image, a scroll of an inner container).
  Paint draws a rectangle of the viewport onto a surface at the
  viewport's scroll offset; HitTest finds the node drawn topmost at a
  viewport point, walking the same list (clips and fixed boxes
  included).
}
unit Web.Paint.Painter;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Surfaces, Drawing.Rectangles, Web.Dom, Web.Layout.Boxes, Web.Layout.Document, Web.Paint.DisplayList,
  Web.Paint.ListSignatures, Web.Paint.Builder, Web.Paint.Raster;

type
  THitTestResult = record
    { The node drawn there (a text node for text), nil for the canvas. }
    Node: TNode;
    { The nearest element at or above Node. }
    Element: TElement;
    Box: TLayoutBox;
    { The point in the document (CSS px). }
    DocumentX, DocumentY: Single;
  end;

  TDocumentPainter = class
  private
    FLayout: TDocumentLayout;
    FList: TDisplayList;
    { The list before (what a build copies unchanged items from) and
      what the builds leave for the next. }
    FSpare: TDisplayList;
    FHistory: TBuildHistory;
    FReuseGeneration: LongWord;
    FBuiltVersion: LongWord;
    FBuiltGeneration: LongWord;
    FBuilt: Boolean;
    FSignature: TListSignature;
    procedure RasterizeShifted(const Surface: TSurface; const Damage: TRectangle; ShiftX, ShiftY: LongInt;
      const Areas: array of TRectangle; Layers: TRasterLayers = rlAll; const LeftOut: TItemIndexArray = nil);
  public
    constructor Create(Layout: TDocumentLayout);
    destructor Destroy; override;
    { Builds the display list if the layout changed (after Layout.Update):
      its display list version moved, or an update built or laid out
      the boxes again since (the list reads them: their texts, offsets
      into those texts and the boxes themselves may be new). }
    procedure Refresh;
    { Draws Damage (device pixels of Surface, which shows the viewport). }
    procedure Paint(const Surface: TSurface; const Damage: TRectangle);
    { The same for a surface whose device pixel (0, 0) shows the
      viewport's device pixel (ShiftX, ShiftY): a frame's document
      painted into the part of its box that is visible. }
    procedure PaintShifted(const Surface: TSurface; const Damage: TRectangle; ShiftX, ShiftY: LongInt);
    { Draws Damage from the list as it was last built, whatever the
      document did since: an owner painting between layouts (a scroll
      while a layout waits for the next frame) keeps to the list its
      other pixels show. Only while Paintable (else the list is built
      again first). }
    procedure PaintAsBuilt(const Surface: TSurface; const Damage: TRectangle);
    { The same for several areas in one pass over the list. }
    procedure PaintAreasAsBuilt(const Surface: TSurface; const Areas: array of TRectangle);
    { The same for a surface whose row 0 shows the viewport's device row
      ShiftY (a display port reaching above the viewport: negative), of
      the Layers given (Web.Paint.Raster). }
    procedure PaintLayerAreasAsBuilt(const Surface: TSurface; const Areas: array of TRectangle; ShiftY: LongInt;
      Layers: TRasterLayers; const LeftOut: TItemIndexArray = nil);
    { The sticky group opening at PushIndex alone, at offset 0, over
      transparent pixels: Surface's pixel (0, 0) shows the document
      point (OriginX, OriginY) (Web.Paint.StickyLayers). }
    procedure PaintStickyLayerAsBuilt(const Surface: TSurface; PushIndex: Integer; OriginX, OriginY: Single);
    { The node at a viewport point (CSS px). }
    function HitTest(X, Y: Single): THitTestResult;
    property DisplayList: TDisplayList read FList;
    { The layout's display list version the list was built at. }
    property BuiltVersion: LongWord read FBuiltVersion;
    { The layout's tree generation the list was built at. }
    property BuiltGeneration: LongWord read FBuiltGeneration;
    { Whether the list was built at all. }
    property Built: Boolean read FBuilt;
    { Whether the list as built may be painted: no update built or laid
      out the boxes since (it reads them). }
    function Paintable: Boolean;
    { The list's signature (Web.Paint.ListSignatures), made with it: an
      owner keeps the one of the list its pixels show, and after the
      next layout paints only where the new list differs. }
    property Signature: TListSignature read FSignature;
    { What the last build copied and made (Web.Paint.Builder). }
    property History: TBuildHistory read FHistory;
  end;

implementation

uses
  Web.Profiling,
  Math, Css.TransformMatrices, Web.Paint.Sticky;

constructor TDocumentPainter.Create(Layout: TDocumentLayout);
begin
  inherited Create;
  FLayout := Layout;
  FList := TDisplayList.Create;
  FSpare := TDisplayList.Create;
  FHistory := TBuildHistory.Create;
end;

destructor TDocumentPainter.Destroy;
begin
  FList.Free;
  FSpare.Free;
  FHistory.Free;
  inherited Destroy;
end;

procedure TDocumentPainter.Refresh;
var
  Swap: TDisplayList;
begin
  { Not only the version: an update may build or lay out boxes again
    without moving it (TDocumentLayout.AttributeChanged: an image's or
    a control's attribute marks its boxes, a text zoom), and a list kept
    then was painted over boxes laid out anew - its text runs' offsets
    into the boxes' old texts drew parts of a line twice. }
  if FBuilt and (FBuiltVersion = FLayout.DisplayListVersion) and (FBuiltGeneration = FLayout.TreeGeneration) then
    Exit;
  EnterPhase(PhasePaint);
  try
    { Built into the spare list, copying from the one built before. }
    Swap := FSpare;
    FSpare := FList;
    FList := Swap;
    FHistory.Previous := FSpare;
    if not FBuilt or (FReuseGeneration <> FLayout.PaintReuseGeneration) then
      FHistory.Valid := False;
    FReuseGeneration := FLayout.PaintReuseGeneration;
    BuildDisplayList(FLayout.Root, FLayout.Resources, FList, FHistory);
    FSignature := SignDisplayList(FList);
    FBuiltGeneration := FLayout.TreeGeneration;
  finally
    LeavePhase;
  end;
  FBuiltVersion := FLayout.DisplayListVersion;
  FBuilt := True;
end;

function TDocumentPainter.Paintable: Boolean;
begin
  Result := FBuilt and (FBuiltGeneration = FLayout.TreeGeneration);
end;

procedure TDocumentPainter.Paint(const Surface: TSurface; const Damage: TRectangle);
begin
  PaintShifted(Surface, Damage, 0, 0);
end;

procedure TDocumentPainter.PaintShifted(const Surface: TSurface; const Damage: TRectangle; ShiftX, ShiftY: LongInt);
begin
  Refresh;
  RasterizeShifted(Surface, Damage, ShiftX, ShiftY, []);
end;

procedure TDocumentPainter.PaintAsBuilt(const Surface: TSurface; const Damage: TRectangle);
begin
  if not Paintable then
    Refresh;
  RasterizeShifted(Surface, Damage, 0, 0, []);
end;

procedure TDocumentPainter.PaintAreasAsBuilt(const Surface: TSurface; const Areas: array of TRectangle);
begin
  PaintLayerAreasAsBuilt(Surface, Areas, 0, rlAll);
end;

procedure TDocumentPainter.PaintLayerAreasAsBuilt(const Surface: TSurface; const Areas: array of TRectangle;
  ShiftY: LongInt; Layers: TRasterLayers; const LeftOut: TItemIndexArray);
var
  Bounds: TRectangle;
  Index: Integer;
begin
  if Length(Areas) = 0 then
    Exit;
  if not Paintable then
    Refresh;
  Bounds := Areas[0];
  for Index := 1 to High(Areas) do
    Bounds := BoundingRectangle(Bounds, Areas[Index]);
  if Length(Areas) = 1 then
    RasterizeShifted(Surface, Bounds, 0, ShiftY, [], Layers, LeftOut)
  else
    RasterizeShifted(Surface, Bounds, 0, ShiftY, Areas, Layers, LeftOut);
end;

procedure TDocumentPainter.PaintStickyLayerAsBuilt(const Surface: TSurface; PushIndex: Integer; OriginX,
  OriginY: Single);
var
  View: TRasterView;
begin
  if not Paintable then
    Refresh;
  View := Default(TRasterView);
  View.ScrollX := OriginX;
  View.ScrollY := OriginY;
  View.Scale := FLayout.Scale;
  View.ViewportWidth := FLayout.ViewportWidth;
  View.ViewportHeight := FLayout.ViewportHeight;
  View.Damage := MakeRectangle(0, 0, Surface.Width, Surface.Height);
  View.Layers := rlSticky;
  View.StickyPush := PushIndex;
  EnterPhase(PhasePaint);
  try
    RasterizeDisplayList(FList, Surface, View);
  finally
    LeavePhase;
  end;
end;

procedure TDocumentPainter.RasterizeShifted(const Surface: TSurface; const Damage: TRectangle; ShiftX,
  ShiftY: LongInt; const Areas: array of TRectangle; Layers: TRasterLayers; const LeftOut: TItemIndexArray);
var
  View: TRasterView;
  ScrollX, ScrollY: Single;
  Index: Integer;
begin
  FLayout.GetScrollOffset(nil, ScrollX, ScrollY);
  View.ScrollX := ScrollX;
  View.ScrollY := ScrollY;
  View.ShiftX := ShiftX;
  View.ShiftY := ShiftY;
  View.Scale := FLayout.Scale;
  View.ViewportWidth := FLayout.ViewportWidth;
  View.ViewportHeight := FLayout.ViewportHeight;
  View.Damage := Damage;
  View.Layers := Layers;
  View.LeftOut := LeftOut;
  View.StickyPush := -1;
  SetLength(View.Areas, Length(Areas));
  for Index := 0 to High(Areas) do
    View.Areas[Index] := Areas[Index];
  EnterPhase(PhasePaint);
  try
    RasterizeDisplayList(FList, Surface, View);
  finally
    LeavePhase;
  end;
end;

function InvertMatrix(const Matrix: TCssMatrix2D; out Inverse: TCssMatrix2D): Boolean;
var
  Determinant: Double;
begin
  Inverse := IdentityMatrix;
  Determinant := Matrix.A * Matrix.D - Matrix.B * Matrix.C;
  Result := Abs(Determinant) > 1E-12;
  if not Result then
    Exit;
  Inverse.A := Matrix.D / Determinant;
  Inverse.B := -Matrix.B / Determinant;
  Inverse.C := -Matrix.C / Determinant;
  Inverse.D := Matrix.A / Determinant;
  Inverse.E := (Matrix.C * Matrix.F - Matrix.D * Matrix.E) / Determinant;
  Inverse.F := (Matrix.B * Matrix.E - Matrix.A * Matrix.F) / Determinant;
end;

function TDocumentPainter.HitTest(X, Y: Single): THitTestResult;
type
  TClip = record
    Left, Top, Right, Bottom: Single;
  end;
  TOriginPoint = record
    X, Y: Single;
  end;
  { A transform group entered: what to restore at its pop. The clips
    outside it are in other coordinates: whether the point passed them
    is decided at its push. }
  TTransformEntry = record
    Inverse: TCssMatrix2D;
    ClipBase: Integer;
    OuterInside: Boolean;
  end;
var
  Clips: array of TClip;
  ClipCount, Index: Integer;
  Transforms: array of TTransformEntry;
  TransformDepth, ClipBase: Integer;
  Inverse, Matrix: TCssMatrix2D;
  OuterInside: Boolean;
  LocalX, LocalY: Double;
  Origins: array of TOriginPoint;
  OriginDepth: Integer;
  Item: PDisplayItem;
  ScrollX, ScrollY, PointX, PointY, OriginX, OriginY, OffsetX, OffsetY: Single;
  Inside: Boolean;
  Box: TLayoutBox;
  Node: TNode;
begin
  Result := Default(THitTestResult);
  Refresh;
  FLayout.GetScrollOffset(nil, ScrollX, ScrollY);
  Result.DocumentX := X + ScrollX;
  Result.DocumentY := Y + ScrollY;
  Clips := nil;
  SetLength(Clips, 16);
  ClipCount := 0;
  Origins := nil;
  OriginDepth := 0;
  OriginX := ScrollX;
  OriginY := ScrollY;
  Box := nil;
  Transforms := nil;
  TransformDepth := 0;
  ClipBase := 0;
  OuterInside := True;
  Inverse := IdentityMatrix;
  for Index := 0 to FList.Count - 1 do
  begin
    Item := @FList.Items[Index];
    LocalX := X + OriginX;
    LocalY := Y + OriginY;
    PointX := Inverse.A * LocalX + Inverse.C * LocalY + Inverse.E;
    PointY := Inverse.B * LocalX + Inverse.D * LocalY + Inverse.F;
    case Item^.Kind of
      diPushTransform:
        begin
          if TransformDepth >= Length(Transforms) then
            SetLength(Transforms, TransformDepth * 2 + 4);
          Transforms[TransformDepth].Inverse := Inverse;
          Transforms[TransformDepth].ClipBase := ClipBase;
          Transforms[TransformDepth].OuterInside := OuterInside;
          Inc(TransformDepth);
          if (ClipCount > ClipBase) and not ((PointX >= Clips[ClipCount - 1].Left) and
            (PointX < Clips[ClipCount - 1].Right) and (PointY >= Clips[ClipCount - 1].Top) and
            (PointY < Clips[ClipCount - 1].Bottom)) then
            OuterInside := False;
          ClipBase := ClipCount;
          if not InvertMatrix(FList.Transforms[Item^.Index], Matrix) then
          begin
            { Flattened to nothing: nothing in it can be hit. }
            OuterInside := False;
            Matrix := IdentityMatrix;
          end;
          Inverse := MultiplyMatrices(Matrix, Inverse);
        end;
      diPopTransform:
        if TransformDepth > 0 then
        begin
          Dec(TransformDepth);
          Inverse := Transforms[TransformDepth].Inverse;
          ClipBase := Transforms[TransformDepth].ClipBase;
          OuterInside := Transforms[TransformDepth].OuterInside;
        end;
      diPushClip:
        begin
          if ClipCount >= Length(Clips) then
            SetLength(Clips, ClipCount * 2);
          Clips[ClipCount].Left := Item^.X;
          Clips[ClipCount].Top := Item^.Y;
          Clips[ClipCount].Right := Item^.X + Item^.Width;
          Clips[ClipCount].Bottom := Item^.Y + Item^.Height;
          if ClipCount > ClipBase then
          begin
            Clips[ClipCount].Left := Max(Clips[ClipCount].Left, Clips[ClipCount - 1].Left);
            Clips[ClipCount].Top := Max(Clips[ClipCount].Top, Clips[ClipCount - 1].Top);
            Clips[ClipCount].Right := Min(Clips[ClipCount].Right, Clips[ClipCount - 1].Right);
            Clips[ClipCount].Bottom := Min(Clips[ClipCount].Bottom, Clips[ClipCount - 1].Bottom);
          end;
          Inc(ClipCount);
        end;
      diPopClip:
        if ClipCount > 0 then
          Dec(ClipCount);
      diPushFixed, diPushSticky:
        begin
          if OriginDepth >= Length(Origins) then
            SetLength(Origins, OriginDepth * 2 + 4);
          Origins[OriginDepth].X := OriginX;
          Origins[OriginDepth].Y := OriginY;
          Inc(OriginDepth);
          if Item^.Kind = diPushFixed then
          begin
            OriginX := 0;
            OriginY := 0;
          end
          else
          begin
            StickyOffset(FList.Stickies[Item^.Index], Item^.X, Item^.Y, Item^.Width, Item^.Height, OriginX,
              OriginY, FLayout.ViewportWidth, FLayout.ViewportHeight, OffsetX, OffsetY);
            OriginX := OriginX - OffsetX;
            OriginY := OriginY - OffsetY;
          end;
        end;
      diPopFixed, diPopSticky:
        if OriginDepth > 0 then
        begin
          Dec(OriginDepth);
          OriginX := Origins[OriginDepth].X;
          OriginY := Origins[OriginDepth].Y;
        end;
      diPushOpacity, diPopOpacity:
        ;
    else
      begin
        Inside := OuterInside and (PointX >= Item^.X) and (PointX < Item^.X + Item^.Width) and (PointY >= Item^.Y) and
          (PointY < Item^.Y + Item^.Height);
        if Inside and (ClipCount > ClipBase) then
          Inside := (PointX >= Clips[ClipCount - 1].Left) and (PointX < Clips[ClipCount - 1].Right) and
            (PointY >= Clips[ClipCount - 1].Top) and (PointY < Clips[ClipCount - 1].Bottom);
        if Inside and (Item^.Box <> nil) then
          Box := Item^.Box;
      end;
    end;
  end;
  Result.Box := Box;
  while (Box <> nil) and (Box.Node = nil) do
    Box := Box.Parent;
  if Box = nil then
    Exit;
  Node := Box.Node;
  Result.Node := Node;
  while (Node <> nil) and not Node.IsElement do
    Node := Node.ParentNode;
  Result.Element := TElement(Node);
end;

end.
