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
  The page tree (ISO 32000-1, 7.7.3): the catalog's /Pages walked depth
  first into a flat list of pages, each with the attributes it inherits
  from the nodes above (Resources, MediaBox, CropBox, Rotate).

  A node is anything with /Kids; anything else in a /Kids array is a
  page. A node seen twice (a loop) is
  taken once, the tree is walked at most MaximumTreeDepth deep, and at
  most MaximumPages pages are taken. When the tree gives no pages at all,
  every object whose /Type is /Page is taken in object number order. A
  page listed twice is shown twice, as other readers do.

  A missing MediaBox is US Letter; the CropBox is cut to the MediaBox;
  Rotate is brought to 0, 90, 180 or 270.
}
unit Pdf.PageTree;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Pdf.Document;

const
  MaximumTreeDepth = 64;

procedure CollectPages(Document: TPdfDocument; Pages: TList);

implementation

uses
  SysUtils,
  Pdf.Objects,
  Pdf.Geometry,
  Pdf.CrossReference;

type
  TInherited = record
    Resources: TPdfObject;
    MediaBox: TPdfRectangle;
    HasMediaBox: Boolean;
    CropBox: TPdfRectangle;
    HasCropBox: Boolean;
    Rotation: LongInt;
  end;

  TPageCollector = class
  private
    FDocument: TPdfDocument;
    FPages: TList;
    FVisited: TList;
    procedure TakeAttributes(Node: TPdfObject; var Attributes: TInherited);
    procedure AddPage(Page: TPdfObject; const Attributes: TInherited; ObjectNumber: LongInt);
    procedure Walk(Node: TPdfObject; Attributes: TInherited; Depth: LongInt; ObjectNumber: LongInt);
  public
    constructor Create(Document: TPdfDocument; Pages: TList);
    destructor Destroy; override;
    procedure CollectTree;
    procedure CollectByScanning;
  end;

function NormalizedRotation(Value: Int64): LongInt;
begin
  Result := LongInt(((Value mod 360) + 360) mod 360);
  Result := (Result div 90) * 90;
end;

constructor TPageCollector.Create(Document: TPdfDocument; Pages: TList);
begin
  inherited Create;
  FDocument := Document;
  FPages := Pages;
  FVisited := TList.Create;
end;

destructor TPageCollector.Destroy;
begin
  FVisited.Free;
  inherited Destroy;
end;

procedure TPageCollector.TakeAttributes(Node: TPdfObject; var Attributes: TInherited);
var
  Value: TPdfObject;
  Box: TPdfRectangle;
begin
  Value := FDocument.GetDictionary(Node, 'Resources');
  if Value <> nil then
    Attributes.Resources := Value;
  if FDocument.GetRectangle(Node, 'MediaBox', Box) then
  begin
    Attributes.MediaBox := Box;
    Attributes.HasMediaBox := True;
  end;
  if FDocument.GetRectangle(Node, 'CropBox', Box) then
  begin
    Attributes.CropBox := Box;
    Attributes.HasCropBox := True;
  end;
  Value := FDocument.Get(Node, 'Rotate');
  if (Value <> nil) and (Value.Kind = PdfNumber) then
    Attributes.Rotation := NormalizedRotation(Value.IntegerValue);
end;

procedure TPageCollector.AddPage(Page: TPdfObject; const Attributes: TInherited; ObjectNumber: LongInt);
var
  Entry: TPdfPage;
  Inherits: TInherited;
begin
  if FPages.Count >= MaximumPages then
    Exit;
  Inherits := Attributes;
  TakeAttributes(Page, Inherits);
  Entry := TPdfPage.Create;
  Entry.Dictionary := Page;
  Entry.ObjectNumber := ObjectNumber;
  if Inherits.HasMediaBox and not IsEmptyRectangle(Inherits.MediaBox) then
    Entry.MediaBox := Inherits.MediaBox
  else
    Entry.MediaBox := PdfRectangle(0, 0, 612, 792);
  Entry.CropBox := Entry.MediaBox;
  if Inherits.HasCropBox then
  begin
    Entry.CropBox := IntersectRectangles(Inherits.CropBox, Entry.MediaBox);
    if IsEmptyRectangle(Entry.CropBox) then
      Entry.CropBox := Entry.MediaBox;
  end;
  Entry.Rotation := Inherits.Rotation;
  Entry.Resources := Inherits.Resources;
  Entry.UserUnit := FDocument.GetNumber(Page, 'UserUnit', 1);
  if (Entry.UserUnit <= 0) or (Entry.UserUnit > 1000) then
    Entry.UserUnit := 1;
  FPages.Add(Entry);
end;

procedure TPageCollector.Walk(Node: TPdfObject; Attributes: TInherited; Depth: LongInt; ObjectNumber: LongInt);
var
  Kids, Kid: TPdfObject;
  Index: LongInt;
  KidNumber: LongInt;
begin
  if (Node = nil) or not Node.IsDictionaryLike or (Depth > MaximumTreeDepth) then
    Exit;
  Kids := FDocument.GetArray(Node, 'Kids');
  if Kids = nil then
  begin
    if FDocument.GetName(Node, 'Type') <> 'Pages' then
      AddPage(Node, Attributes, ObjectNumber);
    Exit;
  end;
  { Only nodes can make a loop. }
  if FVisited.IndexOf(Node) >= 0 then
    Exit;
  FVisited.Add(Node);
  TakeAttributes(Node, Attributes);
  for Index := 0 to Kids.Count - 1 do
  begin
    if FPages.Count >= MaximumPages then
      Break;
    KidNumber := 0;
    if Kids[Index].Kind = PdfReference then
      KidNumber := Kids[Index].ReferenceNumber;
    Kid := FDocument.Resolve(Kids[Index]);
    Walk(Kid, Attributes, Depth + 1, KidNumber);
  end;
end;

procedure TPageCollector.CollectTree;
var
  Root: TPdfObject;
  Attributes: TInherited;
  RootNumber: LongInt;
begin
  FillChar(Attributes, SizeOf(Attributes), 0);
  Root := FDocument.Catalog.Find('Pages');
  RootNumber := 0;
  if (Root <> nil) and (Root.Kind = PdfReference) then
    RootNumber := Root.ReferenceNumber;
  Walk(FDocument.Resolve(Root), Attributes, 0, RootNumber);
end;

procedure TPageCollector.CollectByScanning;
var
  Number: LongInt;
  Candidate: TPdfObject;
  Attributes: TInherited;
begin
  FillChar(Attributes, SizeOf(Attributes), 0);
  for Number := 1 to FDocument.CrossReference.Count - 1 do
  begin
    if FPages.Count >= MaximumPages then
      Break;
    if FDocument.CrossReference.Entry(Number).Kind in [EntryUnset, EntryFree] then
      Continue;
    Candidate := FDocument.ResolveReference(Number, 0);
    if (Candidate <> nil) and Candidate.IsDictionaryLike and (FDocument.GetName(Candidate, 'Type') = 'Page') then
      AddPage(Candidate, Attributes, Number);
  end;
end;

procedure CollectPages(Document: TPdfDocument; Pages: TList);
var
  Collector: TPageCollector;
begin
  if Document.Catalog = nil then
    Exit;
  Collector := TPageCollector.Create(Document, Pages);
  try
    Collector.CollectTree;
    if Pages.Count = 0 then
      Collector.CollectByScanning;
  finally
    Collector.Free;
  end;
end;

end.
