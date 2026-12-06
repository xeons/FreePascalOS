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
  Where the processor diagram (SystemPanels.ProcessorDiagram) draws
  each part of the layout: a box per package, one under the other, with
  its caption at the top; in it a box per core, placed left to right
  and wrapping onto further rows when the width runs out; in each core
  a cell per hardware thread, side by side.

  In pixels, from the sizes given (the control scales its logical
  sizes), so the same arithmetic serves every scale. Pure: checked on
  the host (SystemPanelsTest).
}
unit SystemPanels.DiagramGeometry;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  SystemPanels.ProcessorLayout;

type
  TDiagramSizes = record
    CellWidth: LongInt;
    CellHeight: LongInt;
    { Between cells and around them inside a core, between cores and
      inside a package's border. }
    Gap: LongInt;
    { The package's caption row. }
    CaptionHeight: LongInt;
    { Percent: how large the text is drawn (100: the theme's size); the
      layout leaves it alone. }
    TextPercent: LongInt;
  end;

  TDiagramPackageBox = record
    PackageIndex: Integer;
    Bounds: TRectangle;
    Caption: TRectangle;
  end;

  TDiagramCoreBox = record
    PackageIndex: Integer;
    CoreIndex: Integer;
    Bounds: TRectangle;
  end;

  TDiagramCell = record
    Processor: LongWord;
    PackageIndex: Integer;
    CoreIndex: Integer;
    Bounds: TRectangle;
  end;

  TDiagramGeometry = record
    Packages: array of TDiagramPackageBox;
    Cores: array of TDiagramCoreBox;
    Cells: array of TDiagramCell;
    { The height everything takes. }
    Height: LongInt;
  end;

function LayOutDiagram(const Layout: TProcessorLayout; Width: LongInt; const Sizes: TDiagramSizes): TDiagramGeometry;
{ Base grown to use Width x Height, so a diagram given room fills it:
  first everything (cells, gaps, captions and their text) by the
  largest share from 100% up to TextMaximumPercent, then the cells'
  height alone up to MaximumPercent, in steps of 10%, while the whole
  diagram still fits, its cores on no more rows than at Base and each
  within the width; Base itself (its text at 100%) when even 110% does
  not fit. }
function GrownDiagramSizes(const Layout: TProcessorLayout; Width, Height: LongInt; const Base: TDiagramSizes;
  TextMaximumPercent, MaximumPercent: LongInt): TDiagramSizes;
{ The cell of Processor (-1: none), and the cell at a point (-1: none). }
function DiagramCellOf(const Geometry: TDiagramGeometry; Processor: LongWord): Integer;
function DiagramCellAt(const Geometry: TDiagramGeometry; X, Y: LongInt): Integer;

implementation

function CoreWidth(Threads: Integer; const Sizes: TDiagramSizes): LongInt;
begin
  if Threads < 1 then
    Threads := 1;
  Result := Threads * Sizes.CellWidth + (Threads + 1) * Sizes.Gap;
end;

function CoreHeight(const Sizes: TDiagramSizes): LongInt;
begin
  Result := Sizes.CellHeight + 2 * Sizes.Gap;
end;

function LayOutDiagram(const Layout: TProcessorLayout; Width: LongInt; const Sizes: TDiagramSizes): TDiagramGeometry;
var
  PackageIndex, CoreIndex, Thread: Integer;
  Top, PackageTop, RowLeft, RowTop, Inner, ThisWidth: LongInt;
  Core: TLayoutCore;
  Box: TDiagramPackageBox;
  CoreBox: TDiagramCoreBox;
  Cell: TDiagramCell;
begin
  Result := Default(TDiagramGeometry);
  Top := 0;
  for PackageIndex := 0 to High(Layout.Packages) do
  begin
    PackageTop := Top;
    Inner := Sizes.Gap;
    RowLeft := Inner;
    RowTop := PackageTop + Sizes.CaptionHeight + Sizes.Gap;
    for CoreIndex := 0 to High(Layout.Packages[PackageIndex].Cores) do
    begin
      Core := Layout.Packages[PackageIndex].Cores[CoreIndex];
      ThisWidth := CoreWidth(Length(Core.Processors), Sizes);
      { Onto a new row when this core does not fit (never before the
        first core of a row). }
      if (RowLeft > Inner) and (RowLeft + ThisWidth > Width - Inner) then
      begin
        RowLeft := Inner;
        RowTop := RowTop + CoreHeight(Sizes) + Sizes.Gap;
      end;
      CoreBox.PackageIndex := PackageIndex;
      CoreBox.CoreIndex := CoreIndex;
      CoreBox.Bounds := MakeRectangle(RowLeft, RowTop, ThisWidth, CoreHeight(Sizes));
      SetLength(Result.Cores, Length(Result.Cores) + 1);
      Result.Cores[High(Result.Cores)] := CoreBox;
      for Thread := 0 to High(Core.Processors) do
      begin
        Cell.Processor := Core.Processors[Thread];
        Cell.PackageIndex := PackageIndex;
        Cell.CoreIndex := CoreIndex;
        Cell.Bounds := MakeRectangle(RowLeft + Sizes.Gap + Thread * (Sizes.CellWidth + Sizes.Gap),
          RowTop + Sizes.Gap, Sizes.CellWidth, Sizes.CellHeight);
        SetLength(Result.Cells, Length(Result.Cells) + 1);
        Result.Cells[High(Result.Cells)] := Cell;
      end;
      RowLeft := RowLeft + ThisWidth + Sizes.Gap;
    end;
    Top := RowTop + CoreHeight(Sizes) + Sizes.Gap;
    Box.PackageIndex := PackageIndex;
    Box.Bounds := MakeRectangle(0, PackageTop, Width, Top - PackageTop);
    Box.Caption := MakeRectangle(Sizes.Gap, PackageTop, Width - 2 * Sizes.Gap, Sizes.CaptionHeight);
    SetLength(Result.Packages, Length(Result.Packages) + 1);
    Result.Packages[High(Result.Packages)] := Box;
    Top := Top + Sizes.Gap;
  end;
  if Top > 0 then
    Top := Top - Sizes.Gap;
  Result.Height := Top;
end;

{ How many rows of cores the geometry has, all packages together. }
function CoreRowCount(const Geometry: TDiagramGeometry): LongInt;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Geometry.Cores) do
    if (Index = 0) or (Geometry.Cores[Index].Bounds.Top <> Geometry.Cores[Index - 1].Bounds.Top) then
      Inc(Result);
end;

{ Every core within Width. }
function CoresFitAcross(const Geometry: TDiagramGeometry; Width: LongInt): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Geometry.Cores) do
    if Geometry.Cores[Index].Bounds.Right > Width then
      Exit(False);
  Result := True;
end;

function GrownDiagramSizes(const Layout: TProcessorLayout; Width, Height: LongInt; const Base: TDiagramSizes;
  TextMaximumPercent, MaximumPercent: LongInt): TDiagramSizes;
var
  Percent: LongInt;
  Rows: LongInt;
  Tried: TDiagramSizes;

  function Fits(const Sizes: TDiagramSizes): Boolean;
  var
    Geometry: TDiagramGeometry;
  begin
    Geometry := LayOutDiagram(Layout, Width, Sizes);
    Result := (Geometry.Height <= Height) and (CoreRowCount(Geometry) <= Rows) and CoresFitAcross(Geometry, Width);
  end;

begin
  Result := Base;
  Result.TextPercent := 100;
  Rows := CoreRowCount(LayOutDiagram(Layout, Width, Base));
  { Everything together. }
  Percent := 110;
  while Percent <= TextMaximumPercent do
  begin
    Tried := Base;
    Tried.CellWidth := Base.CellWidth * Percent div 100;
    Tried.CellHeight := Base.CellHeight * Percent div 100;
    Tried.Gap := Base.Gap * Percent div 100;
    Tried.CaptionHeight := Base.CaptionHeight * Percent div 100;
    Tried.TextPercent := Percent;
    if not Fits(Tried) then
      Break;
    Result := Tried;
    Inc(Percent, 10);
  end;
  { Then the cells' height alone. }
  Percent := Result.CellHeight * 100 div Base.CellHeight + 10;
  while Percent <= MaximumPercent do
  begin
    Tried := Result;
    Tried.CellHeight := Base.CellHeight * Percent div 100;
    if not Fits(Tried) then
      Break;
    Result := Tried;
    Inc(Percent, 10);
  end;
end;

function DiagramCellOf(const Geometry: TDiagramGeometry; Processor: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Geometry.Cells) do
    if Geometry.Cells[Index].Processor = Processor then
      Exit(Index);
  Result := -1;
end;

function DiagramCellAt(const Geometry: TDiagramGeometry; X, Y: LongInt): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Geometry.Cells) do
    if RectangleContainsPoint(Geometry.Cells[Index].Bounds, X, Y) then
      Exit(Index);
  Result := -1;
end;

end.
