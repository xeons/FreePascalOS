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
  The processors drawn as they sit: a box per package (its caption: the
  package and its memory node), the cores in it, and in each core a
  cell per hardware thread, "CPU N" with a line under it the program
  chooses (a clock rate, a share). Cells are coloured by the kind of
  core - the accent for performance cores, green for efficient ones,
  the field's colour where the processor does not say - a processor
  taken offline is greyed and marked "offline", an isolated one has an
  amber edge and "isolated". A bar along a cell's foot can show how
  busy it is.

  With Checkable, each cell has a check box and a click (or Space on
  the focused cell; the arrow keys move between cells) turns it on or
  off: an affinity dialog's choice of processors, the processors to
  isolate. Where things are is worked out by
  SystemPanels.DiagramGeometry; the control asks for the height it needs
  for its width (NeededHeight).
}
unit SystemPanels.ProcessorDiagram;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Drawing.Rectangles,
  Drawing.Canvas,
  Drawing.Colors,
  Font.Faces,
  Controls.Base,
  SystemPanels.ProcessorLayout,
  SystemPanels.DiagramGeometry;

type
  TProcessorDiagram = class(TControl)
  private
    FTopology: array of TAbiProcessorTopology;
    FLayout: TProcessorLayout;
    FGeometry: TDiagramGeometry;
    FGeometryWidth: LongInt;
    FNotes: array of string;
    FShares: array of LongInt;
    FChecked: array of Boolean;
    FCheckable: Boolean;
    FFocusCell: Integer;
    FOnToggled: TControlEvent;
    FSelectable: Boolean;
    FSelected: LongInt;
    FOnSelected: TControlEvent;
    FCompact: Boolean;
    FCompactWhenCramped: Boolean;
    FGrowToFit: Boolean;
    { Percent the text is drawn at (the geometry's). }
    FTextPercent: LongInt;
    { Pixels scrolled down (the wheel), when the layout is taller than
      the control. }
    FScrollTop: LongInt;
    function ShownGeometry: TDiagramGeometry;
    procedure KeepScrollInRange;
    procedure SetCompact(Value: Boolean);
    procedure SetCompactWhenCramped(Value: Boolean);
    procedure SetGrowToFit(Value: Boolean);
    function GrownFace(Bold: Boolean): PFontFace;
    function Grown(Value: LongInt): LongInt;
    function Sizes: TDiagramSizes;
    procedure EnsureGeometry;
    function TopologyOf(Processor: LongWord; out Place: TAbiProcessorTopology): Boolean;
    function CoreColor(CoreType: LongWord): TColor;
    procedure PaintPackage(var Canvas: TCanvas; const Box: TDiagramPackageBox);
    procedure PaintCell(var Canvas: TCanvas; CellIndex: Integer);
    procedure ToggleCell(CellIndex: Integer);
    function GetChecked(Processor: LongWord): Boolean;
    procedure SetChecked(Processor: LongWord; Value: Boolean);
    procedure SetCheckable(Value: Boolean);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure Layout; override;
    procedure Wheel(Steps: LongInt); override;
  public
    constructor Create(AParent: TControl); override;
    { Shows these processors (CallGetProcessorTopology's records). }
    procedure SetTopology(const Topology: array of TAbiProcessorTopology);
    { The line under "CPU N" in Processor's cell, and how busy it is (in
      tenths of a percent; negative: no bar). }
    procedure SetNote(Processor: LongWord; const Note: string);
    procedure SetShare(Processor: LongWord; Tenths: LongInt);
    { The height everything takes at Width (logical units). }
    function NeededHeight(Width: LongInt): LongInt;
    { Where Processor's cell is, in the control's pixels (empty if it has
      none). }
    function CellBounds(Processor: LongWord): TRectangle;
    procedure CheckAll(Value: Boolean);
    { Checks exactly Processors. }
    procedure CheckOnly(const Processors: TProcessorIndexArray);
    function CheckedCount: Integer;
    property ProcessorLayout: TProcessorLayout read FLayout;
    property Checkable: Boolean read FCheckable write SetCheckable;
    property Checked[Processor: LongWord]: Boolean read GetChecked write SetChecked;
    { A check box was turned on or off by the user. }
    property OnToggled: TControlEvent read FOnToggled write FOnToggled;
    { With Selectable, a click chooses a processor (SelectedProcessor,
      -1: none), outlined. }
    property Selectable: Boolean read FSelectable write FSelectable;
    property SelectedProcessor: LongInt read FSelected;
    property OnSelected: TControlEvent read FOnSelected write FOnSelected;
    { Smaller cells, for a page with little room. }
    property Compact: Boolean read FCompact write SetCompact;
    { Smaller cells only while the full ones would not fit in its height
      (a page that may be shown small or large). }
    property CompactWhenCramped: Boolean read FCompactWhenCramped write SetCompactWhenCramped;
    { Larger cells, captions and text (up to twice as large, the cells
      then up to four times as tall) while they fit, so a diagram given
      room fills it. }
    property GrowToFit: Boolean read FGrowToFit write SetGrowToFit;
  end;

{ The height (logical units) a diagram of Topology takes at Width, for
  a dialog sized before its controls are made. }
function ProcessorDiagramHeight(const Topology: array of TAbiProcessorTopology; Width: LongInt): LongInt;

const
  { The colour of efficient cores (performance cores take the accent). }
  EfficientCoreColor = $FF2E9E5B;
  IsolatedEdgeColor = $FFD08A00;

implementation

uses
  SysUtils,
  Drawing.SmoothRoundedRectangles,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.Keys,
  Windowing.Fonts,
  Controls.ControlLooks,
  Controls.CheckMarks;

const
  { Logical units. }
  CellWidth = 74;
  CellHeight = 40;
  CellGap = 5;
  CaptionHeight = 18;
  BarHeight = 4;
  CompactCellWidth = 60;
  { Percent: the most GrowToFit makes of everything (the text too), and
    then of the cells' height. }
  MaximumTextGrowth = 200;
  MaximumGrowth = 400;

function LogicalSizes: TDiagramSizes;
begin
  Result.CellWidth := CellWidth;
  Result.CellHeight := CellHeight;
  Result.Gap := CellGap;
  Result.CaptionHeight := CaptionHeight;
  Result.TextPercent := 100;
end;

function ProcessorDiagramHeight(const Topology: array of TAbiProcessorTopology; Width: LongInt): LongInt;
begin
  Result := LayOutDiagram(BuildProcessorLayout(Topology), Width, LogicalSizes).Height + 1;
end;

constructor TProcessorDiagram.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := False;
  FFocusCell := 0;
  FSelected := -1;
  FTextPercent := 100;
end;

procedure TProcessorDiagram.SetCompact(Value: Boolean);
begin
  FCompact := Value;
  FGeometryWidth := -1;
  Invalidate;
end;

procedure TProcessorDiagram.SetCompactWhenCramped(Value: Boolean);
begin
  FCompactWhenCramped := Value;
  FGeometryWidth := -1;
  Invalidate;
end;

{ The text's face as large as the cells were grown. }
function TProcessorDiagram.GrownFace(Bold: Boolean): PFontFace;
begin
  EnsureGeometry;
  if FTextPercent <= 100 then
  begin
    if Bold then
      Exit(ControlBoldFace);
    Exit(ControlFace);
  end;
  Result := ResolveFace(MakeControlFont(FontFamilyText, Theme.TextPoints * LongWord(FTextPercent) div 100, Bold));
  if Result = nil then
    if Bold then
      Result := ControlBoldFace
    else
      Result := ControlFace;
end;

function TProcessorDiagram.Grown(Value: LongInt): LongInt;
begin
  Result := Scaled(Value) * FTextPercent div 100;
end;

procedure TProcessorDiagram.SetGrowToFit(Value: Boolean);
begin
  FGrowToFit := Value;
  FGeometryWidth := -1;
  Invalidate;
end;

procedure TProcessorDiagram.KeepScrollInRange;
var
  Most: LongInt;
begin
  EnsureGeometry;
  Most := FGeometry.Height - RectangleHeight(PixelBounds);
  if Most < 0 then
    Most := 0;
  if FScrollTop > Most then
    FScrollTop := Most;
  if FScrollTop < 0 then
    FScrollTop := 0;
end;

procedure TProcessorDiagram.Wheel(Steps: LongInt);
begin
  FScrollTop := FScrollTop - Steps * Scaled(CellHeight);
  KeepScrollInRange;
  Invalidate;
end;

{ The geometry moved up by what is scrolled. }
function TProcessorDiagram.ShownGeometry: TDiagramGeometry;
var
  Index: Integer;
begin
  EnsureGeometry;
  KeepScrollInRange;
  Result := FGeometry;
  if FScrollTop = 0 then
    Exit;
  Result.Packages := Copy(FGeometry.Packages);
  Result.Cores := Copy(FGeometry.Cores);
  Result.Cells := Copy(FGeometry.Cells);
  for Index := 0 to High(Result.Packages) do
  begin
    Result.Packages[Index].Bounds := OffsetRectangle(Result.Packages[Index].Bounds, 0, -FScrollTop);
    Result.Packages[Index].Caption := OffsetRectangle(Result.Packages[Index].Caption, 0, -FScrollTop);
  end;
  for Index := 0 to High(Result.Cores) do
    Result.Cores[Index].Bounds := OffsetRectangle(Result.Cores[Index].Bounds, 0, -FScrollTop);
  for Index := 0 to High(Result.Cells) do
    Result.Cells[Index].Bounds := OffsetRectangle(Result.Cells[Index].Bounds, 0, -FScrollTop);
end;

function TProcessorDiagram.Sizes: TDiagramSizes;
begin
  Result.CellWidth := Scaled(CellWidth);
  Result.CellHeight := Scaled(CellHeight);
  Result.Gap := Scaled(CellGap);
  Result.CaptionHeight := Scaled(CaptionHeight);
  Result.TextPercent := 100;
  if FCompact or (FCompactWhenCramped and (LayOutDiagram(FLayout, RectangleWidth(PixelBounds), Result).Height >
    RectangleHeight(PixelBounds))) then
    Result.CellWidth := Scaled(CompactCellWidth)
  else if FGrowToFit then
    Result := GrownDiagramSizes(FLayout, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds), Result,
      MaximumTextGrowth, MaximumGrowth);
end;

procedure TProcessorDiagram.SetTopology(const Topology: array of TAbiProcessorTopology);
var
  Index: Integer;
  Highest: LongWord;
  OldChecked: array of Boolean;
begin
  SetLength(FTopology, Length(Topology));
  Highest := 0;
  for Index := 0 to High(Topology) do
  begin
    FTopology[Index] := Topology[Index];
    if Topology[Index].ProcessorIndex + 1 > Highest then
      Highest := Topology[Index].ProcessorIndex + 1;
  end;
  FLayout := BuildProcessorLayout(Topology);
  OldChecked := Copy(FChecked);
  SetLength(FNotes, Highest);
  SetLength(FShares, Highest);
  SetLength(FChecked, Highest);
  for Index := 0 to Highest - 1 do
  begin
    FShares[Index] := -1;
    FChecked[Index] := (Index <= High(OldChecked)) and OldChecked[Index];
  end;
  FGeometryWidth := -1;
  Invalidate;
end;

procedure TProcessorDiagram.SetNote(Processor: LongWord; const Note: string);
begin
  if (Processor < LongWord(Length(FNotes))) and (FNotes[Processor] <> Note) then
  begin
    FNotes[Processor] := Note;
    Invalidate;
  end;
end;

procedure TProcessorDiagram.SetShare(Processor: LongWord; Tenths: LongInt);
begin
  if (Processor < LongWord(Length(FShares))) and (FShares[Processor] <> Tenths) then
  begin
    FShares[Processor] := Tenths;
    Invalidate;
  end;
end;

procedure TProcessorDiagram.SetCheckable(Value: Boolean);
begin
  FCheckable := Value;
  CanFocus := Value;
  Invalidate;
end;

function TProcessorDiagram.GetChecked(Processor: LongWord): Boolean;
begin
  Result := (Processor < LongWord(Length(FChecked))) and FChecked[Processor];
end;

procedure TProcessorDiagram.SetChecked(Processor: LongWord; Value: Boolean);
begin
  if Processor < LongWord(Length(FChecked)) then
  begin
    FChecked[Processor] := Value;
    Invalidate;
  end;
end;

procedure TProcessorDiagram.CheckAll(Value: Boolean);
var
  Index: Integer;
begin
  for Index := 0 to High(FChecked) do
    FChecked[Index] := Value;
  Invalidate;
end;

procedure TProcessorDiagram.CheckOnly(const Processors: TProcessorIndexArray);
var
  Index: Integer;
begin
  CheckAll(False);
  for Index := 0 to High(Processors) do
    SetChecked(Processors[Index], True);
end;

function TProcessorDiagram.CheckedCount: Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(FChecked) do
    if FChecked[Index] then
      Inc(Result);
end;

procedure TProcessorDiagram.EnsureGeometry;
var
  Width: LongInt;
  Shown: TDiagramSizes;
begin
  Width := RectangleWidth(PixelBounds);
  if Width = FGeometryWidth then
    Exit;
  Shown := Sizes;
  FTextPercent := Shown.TextPercent;
  if FTextPercent < 100 then
    FTextPercent := 100;
  FGeometry := LayOutDiagram(FLayout, Width, Shown);
  FGeometryWidth := Width;
end;

procedure TProcessorDiagram.Layout;
begin
  FGeometryWidth := -1;
  inherited Layout;
end;

function TProcessorDiagram.NeededHeight(Width: LongInt): LongInt;
begin
  Result := Unscaled(LayOutDiagram(FLayout, Scaled(Width), Sizes).Height) + 1;
end;

function TProcessorDiagram.CellBounds(Processor: LongWord): TRectangle;
var
  Cell: Integer;
  Shown: TDiagramGeometry;
begin
  Shown := ShownGeometry;
  Cell := DiagramCellOf(Shown, Processor);
  if Cell < 0 then
    Result := MakeRectangle(0, 0, 0, 0)
  else
    Result := Shown.Cells[Cell].Bounds;
end;

function TProcessorDiagram.TopologyOf(Processor: LongWord; out Place: TAbiProcessorTopology): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FTopology) do
    if FTopology[Index].ProcessorIndex = Processor then
    begin
      Place := FTopology[Index];
      Exit(True);
    end;
  Place := Default(TAbiProcessorTopology);
  Result := False;
end;

function LineColor: TColor;
begin
  if Theme.OutlinedLook then
    Result := Theme.Outline
  else
    Result := Theme.Shadow;
end;

function TProcessorDiagram.CoreColor(CoreType: LongWord): TColor;
begin
  case CoreType of
    ProcessorCoreTypePerformance: Result := Theme.Accent;
    ProcessorCoreTypeEfficient: Result := EfficientCoreColor;
  else
    Result := LineColor;
  end;
end;

procedure TProcessorDiagram.PaintPackage(var Canvas: TCanvas; const Box: TDiagramPackageBox);
var
  Package: TLayoutPackage;
  Caption: string;
  CoreIndex: Integer;
  Core: TDiagramCoreBox;
  Radius: Double;
begin
  Package := FLayout.Packages[Box.PackageIndex];
  Radius := Scaled(6);
  FillSmoothRoundedRectangle(Canvas, Box.Bounds, Radius, MixColors(Theme.Face, Theme.FaceText, 12));
  DrawSmoothRoundedRectangleOutline(Canvas, Box.Bounds, Radius, 1, LineColor);
  Caption := 'Package ' + IntToStr(Package.PackageId);
  if (FLayout.NodeCount > 1) and (Package.NumaNode <> TopologyUnknown) then
    Caption := Caption + '  -  memory node ' + IntToStr(Package.NumaNode);
  Caption := Caption + '  -  ' + IntToStr(Length(Package.Cores)) + ' cores';
  DrawTextInBox(Canvas, GrownFace(True), Caption, Box.Caption, AlignTextLeft, Theme.FaceText);
  for CoreIndex := 0 to High(FGeometry.Cores) do
  begin
    Core := FGeometry.Cores[CoreIndex];
    if Core.PackageIndex <> Box.PackageIndex then
      Continue;
    FillSmoothRoundedRectangle(Canvas, Core.Bounds, Scaled(4), Theme.Face);
    DrawSmoothRoundedRectangleOutline(Canvas, Core.Bounds, Scaled(4), 1,
      MixColors(LineColor, CoreColor(FLayout.Packages[Core.PackageIndex].Cores[Core.CoreIndex].CoreType), 160));
  end;
end;

procedure TProcessorDiagram.PaintCell(var Canvas: TCanvas; CellIndex: Integer);
var
  Cell: TDiagramCell;
  Place: TAbiProcessorTopology;
  Edge, Fill, TextColor: TColor;
  CellBox, TextBox, Bar, Mark: TRectangle;
  Title, Note: string;
  Offline, Isolated: Boolean;
  Share: LongInt;
  Left: LongInt;
begin
  Cell := FGeometry.Cells[CellIndex];
  CellBox := Cell.Bounds;
  TopologyOf(Cell.Processor, Place);
  Offline := Place.Online = 0;
  Isolated := Place.Isolated <> 0;
  Edge := CoreColor(Place.CoreType);
  Fill := MixColors(Theme.Field, Edge, 46);
  TextColor := Theme.FieldText;
  if Offline then
  begin
    Fill := MixColors(Theme.Face, Theme.FaceText, 20);
    Edge := LineColor;
    TextColor := Theme.DisabledText;
  end;
  FillSmoothRoundedRectangle(Canvas, CellBox, Scaled(3), Fill);
  if Isolated and not Offline then
  begin
    DrawSmoothRoundedRectangleOutline(Canvas, CellBox, Scaled(3), Scaled(2), IsolatedEdgeColor);
  end
  else
    DrawSmoothRoundedRectangleOutline(Canvas, CellBox, Scaled(3), 1, Edge);
  Left := CellBox.Left + Grown(4);
  if FCheckable then
  begin
    Mark := MakeRectangle(Left, CellBox.Top + Scaled(4), CheckMarkSize, CheckMarkSize);
    if FChecked[Cell.Processor] then
      DrawCheckMark(Canvas, Mark, CheckChecked, Enabled)
    else
      DrawCheckMark(Canvas, Mark, CheckUnchecked, Enabled);
    Left := Mark.Right + Scaled(3);
  end;
  Title := 'CPU ' + IntToStr(Cell.Processor);
  if CoreTypeLetter(Place.CoreType) <> '' then
    Title := Title + ' ' + CoreTypeLetter(Place.CoreType);
  TextBox := MakeRectangle(Left, CellBox.Top + Grown(3), CellBox.Right - Left - Scaled(2), Grown(16));
  DrawTextInBox(Canvas, GrownFace(True), Title, TextBox, AlignTextLeft, TextColor);
  if Offline then
    Note := 'offline'
  else if Isolated then
    Note := 'isolated'
  else
    Note := '';
  if Cell.Processor < LongWord(Length(FNotes)) then
    if FNotes[Cell.Processor] <> '' then
    begin
      if Note <> '' then
        Note := Note + ', ';
      Note := Note + FNotes[Cell.Processor];
    end;
  TextBox := MakeRectangle(CellBox.Left + Grown(4), CellBox.Top + Grown(19), RectangleWidth(CellBox) - Grown(6),
    Grown(15));
  DrawTextInBox(Canvas, GrownFace(False), Note, TextBox, AlignTextLeft, TextColor);
  Share := -1;
  if Cell.Processor < LongWord(Length(FShares)) then
    Share := FShares[Cell.Processor];
  if (Share >= 0) and not Offline then
  begin
    if Share > 1000 then
      Share := 1000;
    Bar := MakeRectangle(CellBox.Left + Scaled(3), CellBox.Bottom - Scaled(BarHeight) - Scaled(2),
      RectangleWidth(CellBox) - Scaled(6), Scaled(BarHeight));
    FillRectangle(Canvas, Bar, MixColors(Fill, Theme.FaceText, 30));
    Bar.Right := Bar.Left + LongInt(Int64(RectangleWidth(Bar)) * Share div 1000);
    FillRectangle(Canvas, Bar, Edge);
  end;
end;

procedure TProcessorDiagram.Paint(var Canvas: TCanvas);
var
  Index: Integer;
  Focus: TRectangle;
  Whole: TDiagramGeometry;
  Most: LongInt;
  Track, Thumb: TRectangle;
begin
  EnsureGeometry;
  Whole := FGeometry;
  FGeometry := ShownGeometry;
  for Index := 0 to High(FGeometry.Packages) do
    PaintPackage(Canvas, FGeometry.Packages[Index]);
  for Index := 0 to High(FGeometry.Cells) do
    PaintCell(Canvas, Index);
  if FCheckable and Focused and (FFocusCell >= 0) and (FFocusCell <= High(FGeometry.Cells)) then
  begin
    Focus := InflateRectangle(FGeometry.Cells[FFocusCell].Bounds, Scaled(2));
    DrawSmoothRoundedRectangleOutline(Canvas, Focus, Scaled(4), 1, Theme.FaceText);
  end;
  if FSelectable and (FSelected >= 0) then
  begin
    Index := DiagramCellOf(FGeometry, FSelected);
    if Index >= 0 then
    begin
      Focus := InflateRectangle(FGeometry.Cells[Index].Bounds, Scaled(2));
      DrawSmoothRoundedRectangleOutline(Canvas, Focus, Scaled(4), Scaled(2), Theme.FaceText);
    end;
  end;
  FGeometry := Whole;
  { A thin track at the right says there is more to scroll to. }
  Most := FGeometry.Height - RectangleHeight(PixelBounds);
  if Most > 0 then
  begin
    Track := MakeRectangle(RectangleWidth(PixelBounds) - Scaled(4), 0, Scaled(3), RectangleHeight(PixelBounds));
    FillRectangle(Canvas, Track, MixColors(Theme.Face, Theme.FaceText, 25));
    Thumb := Track;
    Thumb.Top := LongInt(Int64(RectangleHeight(Track)) * FScrollTop div FGeometry.Height);
    Thumb.Bottom := Thumb.Top + LongInt(Int64(RectangleHeight(Track)) * RectangleHeight(PixelBounds) div
      FGeometry.Height);
    FillRectangle(Canvas, Thumb, MixColors(Theme.Face, Theme.FaceText, 110));
  end;
end;

procedure TProcessorDiagram.ToggleCell(CellIndex: Integer);
var
  Processor: LongWord;
begin
  if (CellIndex < 0) or (CellIndex > High(FGeometry.Cells)) then
    Exit;
  Processor := FGeometry.Cells[CellIndex].Processor;
  SetChecked(Processor, not GetChecked(Processor));
  FFocusCell := CellIndex;
  if Assigned(FOnToggled) then
    FOnToggled(Self);
  Changed;
end;

procedure TProcessorDiagram.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Shown: TDiagramGeometry;
  Cell: Integer;
begin
  inherited PointerDown(X, Y, Button);
  if not Enabled then
    Exit;
  Shown := ShownGeometry;
  Cell := DiagramCellAt(Shown, X, Y);
  if FSelectable and (Cell >= 0) then
  begin
    FSelected := Shown.Cells[Cell].Processor;
    Invalidate;
    if Assigned(FOnSelected) then
      FOnSelected(Self);
  end;
  if FCheckable then
    ToggleCell(Cell);
end;

function TProcessorDiagram.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
var
  Count: Integer;
begin
  Result := False;
  if not FCheckable then
    Exit;
  EnsureGeometry;
  Count := Length(FGeometry.Cells);
  if Count = 0 then
    Exit;
  case Code of
    KeySpace:
      begin
        ToggleCell(FFocusCell);
        Result := True;
      end;
    KeyArrowRight, KeyArrowDown:
      begin
        FFocusCell := (FFocusCell + 1) mod Count;
        Invalidate;
        Result := True;
      end;
    KeyArrowLeft, KeyArrowUp:
      begin
        FFocusCell := (FFocusCell + Count - 1) mod Count;
        Invalidate;
        Result := True;
      end;
  end;
end;

end.
