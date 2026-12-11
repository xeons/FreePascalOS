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
  The data of mesh shadings (ISO 32000-1, 8.7.4.5.5 to 8.7.4.5.8), read
  from the shading's stream into shading space: free-form (type 4) and
  lattice-form (type 5) Gouraud triangle meshes become vertices and
  triangles; Coons (type 6) and tensor-product (type 7) patch meshes
  become patches of 4 x 4 control points with the values of their four
  corners. A Coons patch gets the inner points that make it the same
  surface as a tensor-product patch (8.7.4.5.8).

  Values are packed big-endian bit fields scaled through Decode; each
  vertex of a triangle mesh and each patch starts on a byte. Reading
  stops at the first incomplete vertex or patch, or at a patch that
  continues an edge with none before it. Bounded: at most
  MaximumMeshVertices vertices (and points of patches) are read, and at
  most MaximumMeshValues values kept.
}
unit Pdf.Shadings.Meshes;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Objects,
  Pdf.Document,
  Pdf.Geometry;

const
  MaximumMeshVertices = 1000000;
  MaximumMeshValues = 4 * 1024 * 1024;

type
  { Points[I, J]: I goes along u, J along v. }
  TPatchPoints = array[0..3, 0..3] of TPdfPoint;

  TMeshPatch = record
    Points: TPatchPoints;
    { The value set of corner (0, 0); those of (0, 1), (1, 1) and (1, 0)
      follow. }
    FirstValueSet: LongInt;
  end;

  TShadingMesh = class
  public
    { Values in a set: the colour components, or 1 (the parameter t). }
    ValueCount: LongInt;
    VertexCount: LongInt;
    { Vertices of triangle meshes, each with the value set of its index. }
    Points: array of TPdfPoint;
    ValueSetCount: LongInt;
    Values: array of Double;
    TriangleCount: LongInt;
    { Three vertex indices a triangle. }
    Triangles: array of LongInt;
    PatchCount: LongInt;
    Patches: array of TMeshPatch;
    function ValueSet(Index: LongInt): PDouble; inline;
  end;

{ An integer entry kept within -1 .. MaximumMeshVertices + 1 (anything
  beyond is as unusable as those). }
function ReadBoundedInteger(Document: TPdfDocument; Dictionary: TPdfObject; const Key: string;
  Default: LongInt): LongInt;
{ The mesh of a type 4 to 7 shading's stream; nil if its parameters are
  unusable. ValueCount: values a vertex carries. }
function ReadShadingMesh(Document: TPdfDocument; Stream: TPdfObject; ShadingType, ValueCount: LongInt): TShadingMesh;

implementation

uses
  Math;

type
  TMeshReader = class
  private
    FData: TBytes;
    FBitPosition: Int64;
    FCoordinateBits: LongInt;
    FComponentBits: LongInt;
    FFlagBits: LongInt;
    FDecode: array of Double;
    FValueCount: LongInt;
    FMesh: TShadingMesh;
    FPointsRead: Int64;
    function ReadBits(Count: LongInt; out Value: QWord): Boolean;
    function ReadScaled(Count: LongInt; Low, High: Double; out Value: Double): Boolean;
  public
    procedure Align;
    function ReadFlag(out Flag: LongInt): Boolean;
    function ReadPoint(out Point: TPdfPoint): Boolean;
    { Reads one value set into Values. }
    function ReadValues(Values: PDouble): Boolean;
    function AddVertex(const Point: TPdfPoint; Values: PDouble): LongInt;
    function AddValueSet(Values: PDouble): LongInt;
    procedure AddTriangle(First, Second, Third: LongInt);
    procedure AddPatch(const Patch: TMeshPatch);
    function HasRoom: Boolean;
  end;

function TShadingMesh.ValueSet(Index: LongInt): PDouble;
begin
  Result := @Values[SizeInt(Index) * ValueCount];
end;

function TMeshReader.ReadBits(Count: LongInt; out Value: QWord): Boolean;
var
  ByteIndex: Int64;
  Bit: LongInt;
begin
  Value := 0;
  if FBitPosition + Count > Int64(Length(FData)) * 8 then
    Exit(False);
  while Count > 0 do
  begin
    ByteIndex := FBitPosition shr 3;
    Bit := 7 - LongInt(FBitPosition and 7);
    Value := (Value shl 1) or ((FData[ByteIndex] shr Bit) and 1);
    Inc(FBitPosition);
    Dec(Count);
  end;
  Result := True;
end;

function TMeshReader.ReadScaled(Count: LongInt; Low, High: Double; out Value: Double): Boolean;
var
  Raw: QWord;
  Largest: Double;
begin
  Value := 0;
  if not ReadBits(Count, Raw) then
    Exit(False);
  Largest := (QWord(1) shl Count) - 1;
  Value := Low + Raw * (High - Low) / Largest;
  Result := True;
end;

procedure TMeshReader.Align;
begin
  FBitPosition := (FBitPosition + 7) and not Int64(7);
end;

function TMeshReader.ReadFlag(out Flag: LongInt): Boolean;
var
  Raw: QWord;
begin
  Result := ReadBits(FFlagBits, Raw);
  Flag := LongInt(Raw and $FF);
end;

function TMeshReader.ReadPoint(out Point: TPdfPoint): Boolean;
begin
  Inc(FPointsRead);
  Result := ReadScaled(FCoordinateBits, FDecode[0], FDecode[1], Point.X) and
    ReadScaled(FCoordinateBits, FDecode[2], FDecode[3], Point.Y);
end;

function TMeshReader.ReadValues(Values: PDouble): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to FValueCount - 1 do
    if not ReadScaled(FComponentBits, FDecode[4 + 2 * Index], FDecode[5 + 2 * Index], Values[Index]) then
      Exit(False);
  Result := True;
end;

function TMeshReader.HasRoom: Boolean;
begin
  Result := (FPointsRead < MaximumMeshVertices) and
    (Int64(FMesh.ValueSetCount + 8) * FValueCount <= MaximumMeshValues);
end;

function TMeshReader.AddValueSet(Values: PDouble): LongInt;
begin
  if Int64(FMesh.ValueSetCount + 1) * FValueCount > Length(FMesh.Values) then
    SetLength(FMesh.Values, Max(64 * FValueCount, 2 * Length(FMesh.Values)));
  Result := FMesh.ValueSetCount;
  Move(Values^, FMesh.Values[SizeInt(Result) * FValueCount], FValueCount * SizeOf(Double));
  Inc(FMesh.ValueSetCount);
end;

function TMeshReader.AddVertex(const Point: TPdfPoint; Values: PDouble): LongInt;
begin
  if FMesh.VertexCount >= Length(FMesh.Points) then
    SetLength(FMesh.Points, Max(64, 2 * Length(FMesh.Points)));
  Result := FMesh.VertexCount;
  FMesh.Points[Result] := Point;
  Inc(FMesh.VertexCount);
  AddValueSet(Values);
end;

procedure TMeshReader.AddTriangle(First, Second, Third: LongInt);
var
  Base: SizeInt;
begin
  if 3 * (FMesh.TriangleCount + 1) > Length(FMesh.Triangles) then
    SetLength(FMesh.Triangles, Max(192, 2 * Length(FMesh.Triangles)));
  Base := 3 * SizeInt(FMesh.TriangleCount);
  FMesh.Triangles[Base] := First;
  FMesh.Triangles[Base + 1] := Second;
  FMesh.Triangles[Base + 2] := Third;
  Inc(FMesh.TriangleCount);
end;

procedure TMeshReader.AddPatch(const Patch: TMeshPatch);
begin
  if FMesh.PatchCount >= Length(FMesh.Patches) then
    SetLength(FMesh.Patches, Max(16, 2 * Length(FMesh.Patches)));
  FMesh.Patches[FMesh.PatchCount] := Patch;
  Inc(FMesh.PatchCount);
end;

{ Type 4: a vertex with flag 0 starts a triangle of it and the next two;
  flag 1 makes one of the last triangle's second and third vertices and
  the new one, flag 2 of its first and third. }
procedure ReadFreeFormTriangles(Reader: TMeshReader);
var
  Values: array[0..31] of Double;
  Point: TPdfPoint;
  Flag, Vertex, Pending, First, Second, Third: LongInt;
  Started: array[0..2] of LongInt;
  HaveTriangle: Boolean;
begin
  Pending := 0;
  HaveTriangle := False;
  First := 0;
  Second := 0;
  Third := 0;
  while Reader.HasRoom do
  begin
    if not (Reader.ReadFlag(Flag) and Reader.ReadPoint(Point) and Reader.ReadValues(@Values[0])) then
      Break;
    Reader.Align;
    Vertex := Reader.AddVertex(Point, @Values[0]);
    if Pending > 0 then
    begin
      Started[Pending] := Vertex;
      Inc(Pending);
      if Pending = 3 then
      begin
        First := Started[0];
        Second := Started[1];
        Third := Started[2];
        Reader.AddTriangle(First, Second, Third);
        HaveTriangle := True;
        Pending := 0;
      end;
    end
    else if HaveTriangle and (Flag = 1) then
    begin
      Reader.AddTriangle(Second, Third, Vertex);
      First := Second;
      Second := Third;
      Third := Vertex;
    end
    else if HaveTriangle and (Flag = 2) then
    begin
      Reader.AddTriangle(First, Third, Vertex);
      Second := Third;
      Third := Vertex;
    end
    else
    begin
      Started[0] := Vertex;
      Pending := 1;
    end;
  end;
end;

{ Type 5: rows of VerticesPerRow vertices; each square of neighbours
  makes two triangles. }
procedure ReadLatticeTriangles(Reader: TMeshReader; VerticesPerRow: LongInt);
var
  Values: array[0..31] of Double;
  Point: TPdfPoint;
  Row, Column, RowCount, Corner: LongInt;
begin
  while Reader.HasRoom do
  begin
    if not (Reader.ReadPoint(Point) and Reader.ReadValues(@Values[0])) then
      Break;
    Reader.Align;
    Reader.AddVertex(Point, @Values[0]);
  end;
  RowCount := Reader.FMesh.VertexCount div VerticesPerRow;
  for Row := 0 to RowCount - 2 do
    for Column := 0 to VerticesPerRow - 2 do
    begin
      Corner := Row * VerticesPerRow + Column;
      Reader.AddTriangle(Corner, Corner + 1, Corner + VerticesPerRow);
      Reader.AddTriangle(Corner + 1, Corner + VerticesPerRow + 1, Corner + VerticesPerRow);
    end;
end;

const
  { The control points in the order the stream gives them. }
  StreamOrderU: array[0..15] of LongInt = (0, 0, 0, 0, 1, 2, 3, 3, 3, 3, 2, 1, 1, 1, 2, 2);
  StreamOrderV: array[0..15] of LongInt = (0, 1, 2, 3, 3, 3, 3, 2, 1, 0, 0, 0, 1, 2, 2, 1);

function StreamPoint(const Patch: TMeshPatch; Index: LongInt): TPdfPoint; inline;
begin
  Result := Patch.Points[StreamOrderU[Index], StreamOrderV[Index]];
end;

procedure SetStreamPoint(var Patch: TMeshPatch; Index: LongInt; const Point: TPdfPoint); inline;
begin
  Patch.Points[StreamOrderU[Index], StreamOrderV[Index]] := Point;
end;

function Combine(const Points: TPatchPoints; const Weights: array of Double; const U, V: array of LongInt):
  TPdfPoint;
var
  Index: LongInt;
begin
  Result.X := 0;
  Result.Y := 0;
  for Index := 0 to High(Weights) do
  begin
    Result.X := Result.X + Weights[Index] * Points[U[Index], V[Index]].X;
    Result.Y := Result.Y + Weights[Index] * Points[U[Index], V[Index]].Y;
  end;
  Result.X := Result.X / 9;
  Result.Y := Result.Y / 9;
end;

{ The inner points of a tensor-product patch equal to the Coons patch of
  the boundary (8.7.4.5.8). }
procedure CompleteCoonsPatch(var Patch: TMeshPatch);
var
  P: TPatchPoints;
begin
  P := Patch.Points;
  Patch.Points[1, 1] := Combine(P, [-4, 6, 6, -2, -2, 3, 3, -1], [0, 0, 1, 0, 3, 3, 1, 3], [0, 1, 0, 3, 0, 1, 3, 3]);
  Patch.Points[1, 2] := Combine(P, [-4, 6, 6, -2, -2, 3, 3, -1], [0, 0, 1, 0, 3, 3, 1, 3], [3, 2, 3, 0, 3, 2, 0, 0]);
  Patch.Points[2, 1] := Combine(P, [-4, 6, 6, -2, -2, 3, 3, -1], [3, 3, 2, 3, 0, 0, 2, 0], [0, 1, 0, 3, 0, 1, 3, 3]);
  Patch.Points[2, 2] := Combine(P, [-4, 6, 6, -2, -2, 3, 3, -1], [3, 3, 2, 3, 0, 0, 2, 0], [3, 2, 3, 0, 3, 2, 0, 0]);
end;

{ Types 6 and 7: a patch with flag 0 gives all its points and corners;
  flags 1 to 3 take one edge of the patch before (and the values of its
  two corners) as the new patch's first edge. }
procedure ReadPatches(Reader: TMeshReader; Tensor: Boolean);
const
  SharedEdgeStart: array[1..3] of LongInt = (3, 6, 9);
var
  Values: array[0..3, 0..31] of Double;
  Previous, Patch: TMeshPatch;
  PreviousCorners: array[0..3] of LongInt;
  Corners: array[0..3] of LongInt;
  Flag, Index, FirstPoint, FirstCorner, PointCount, Shared: LongInt;
  Point: TPdfPoint;
  HavePrevious, Complete: Boolean;
begin
  HavePrevious := False;
  FillChar(Previous, SizeOf(Previous), 0);
  FillChar(PreviousCorners, SizeOf(PreviousCorners), 0);
  if Tensor then
    PointCount := 16
  else
    PointCount := 12;
  while Reader.HasRoom do
  begin
    if not Reader.ReadFlag(Flag) then
      Break;
    if (Flag < 0) or (Flag > 3) or ((Flag > 0) and not HavePrevious) then
      Break;
    FillChar(Patch, SizeOf(Patch), 0);
    FirstPoint := 0;
    FirstCorner := 0;
    if Flag > 0 then
    begin
      Shared := SharedEdgeStart[Flag];
      for Index := 0 to 3 do
        SetStreamPoint(Patch, Index, StreamPoint(Previous, (Shared + Index) mod 12));
      Corners[0] := PreviousCorners[Flag];
      Corners[1] := PreviousCorners[(Flag + 1) mod 4];
      FirstPoint := 4;
      FirstCorner := 2;
    end;
    Complete := True;
    for Index := FirstPoint to PointCount - 1 do
    begin
      if not Reader.ReadPoint(Point) then
      begin
        Complete := False;
        Break;
      end;
      SetStreamPoint(Patch, Index, Point);
    end;
    for Index := FirstCorner to 3 do
      if Complete and not Reader.ReadValues(@Values[Index, 0]) then
        Complete := False;
    if not Complete then
      Break;
    Reader.Align;
    for Index := FirstCorner to 3 do
      Corners[Index] := Reader.AddValueSet(@Values[Index, 0]);
    if not Tensor then
      CompleteCoonsPatch(Patch);
    { Each patch keeps its four corners' value sets in a row. }
    Patch.FirstValueSet := Reader.FMesh.ValueSetCount;
    for Index := 0 to 3 do
      Reader.AddValueSet(Reader.FMesh.ValueSet(Corners[Index]));
    Reader.AddPatch(Patch);
    Previous := Patch;
    for Index := 0 to 3 do
      PreviousCorners[Index] := Patch.FirstValueSet + Index;
    HavePrevious := True;
  end;
end;

function ReadDecode(Document: TPdfDocument; Stream: TPdfObject; Reader: TMeshReader): Boolean;
var
  DecodeArray: TPdfObject;
  Index, Count: LongInt;
begin
  DecodeArray := Document.GetArray(Stream, 'Decode');
  Count := 4 + 2 * Reader.FValueCount;
  if (DecodeArray = nil) or (DecodeArray.Count < Count) then
    Exit(False);
  SetLength(Reader.FDecode, Count);
  for Index := 0 to Count - 1 do
  begin
    Reader.FDecode[Index] := Document.ArrayNumber(DecodeArray, Index, 0);
    if IsNan(Reader.FDecode[Index]) or IsInfinite(Reader.FDecode[Index]) then
      Exit(False);
  end;
  Result := True;
end;

function ReadBoundedInteger(Document: TPdfDocument; Dictionary: TPdfObject; const Key: string;
  Default: LongInt): LongInt;
var
  Value: Int64;
begin
  Value := Document.GetInteger(Dictionary, Key, Default);
  if Value < -1 then
    Result := -1
  else if Value > MaximumMeshVertices + 1 then
    Result := MaximumMeshVertices + 1
  else
    Result := Value;
end;

function ReadShadingMesh(Document: TPdfDocument; Stream: TPdfObject; ShadingType, ValueCount: LongInt): TShadingMesh;
var
  Reader: TMeshReader;
  VerticesPerRow: LongInt;
begin
  Result := nil;
  if (Stream = nil) or (Stream.Kind <> PdfStream) or (ValueCount < 1) or (ValueCount > 32) or
    (ShadingType < 4) or (ShadingType > 7) then
    Exit;
  Reader := TMeshReader.Create;
  try
    Reader.FValueCount := ValueCount;
    Reader.FCoordinateBits := ReadBoundedInteger(Document, Stream, 'BitsPerCoordinate', 0);
    Reader.FComponentBits := ReadBoundedInteger(Document, Stream, 'BitsPerComponent', 0);
    Reader.FFlagBits := ReadBoundedInteger(Document, Stream, 'BitsPerFlag', 8);
    VerticesPerRow := ReadBoundedInteger(Document, Stream, 'VerticesPerRow', 0);
    if (Reader.FCoordinateBits < 1) or (Reader.FCoordinateBits > 32) or (Reader.FComponentBits < 1) or
      (Reader.FComponentBits > 32) or (Reader.FFlagBits < 1) or (Reader.FFlagBits > 8) then
      Exit;
    if (ShadingType = 5) and ((VerticesPerRow < 2) or (VerticesPerRow > MaximumMeshVertices)) then
      Exit;
    if not ReadDecode(Document, Stream, Reader) then
      Exit;
    Reader.FData := Document.StreamData(Stream);
    Reader.FMesh := TShadingMesh.Create;
    Reader.FMesh.ValueCount := ValueCount;
    case ShadingType of
      4: ReadFreeFormTriangles(Reader);
      5: ReadLatticeTriangles(Reader, VerticesPerRow);
      6: ReadPatches(Reader, False);
      7: ReadPatches(Reader, True);
    end;
    Result := Reader.FMesh;
  finally
    Reader.Free;
  end;
end;

end.
