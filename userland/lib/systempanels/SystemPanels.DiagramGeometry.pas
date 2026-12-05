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
