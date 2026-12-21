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
}

{
  The Performance tab: how busy the processors have been over the last
  minute and how much memory was in use, as graphs (charts that scroll:
  TaskManager.UsageGraph) that move on at every look, and the numbers.

  The processors: one graph of them all, or (View > CPU History) a graph
  per processor, grouped as they sit - a caption per package, the
  threads of each core side by side, a wider gap between cores - each
  titled with its number, its kind of core (P or E on hybrid
  processors), how busy it is and its clock (the rate where the top is
  known, else the level the scheduler asks for), or "offline" and
  "isolated". Beside them a summary: the model (the processor's brand
  string), the rated clock, the clock driver and power profile, the
  layout (packages, cores, threads, kinds), the caches, the memory
  nodes, the load averages, the up time, processes and threads, context
  switches. Below, the memory graph and what the memory is used for.

  Everything is placed by Layout in logical units from the page's size,
  so it fills a large window and stays readable in a small one.
}
unit TaskManager.PerformancePage;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  SystemPanels.ProcessorLayout,
  TaskManager.Sampler,
  TaskManager.UsageGraph;

type
  TNumberRow = record
    Caption: TLabel;
    Value: TLabel;
  end;

  TPerformancePage = class(TControl)
  private
    FWindow: TControlWindow;
    FSampler: TUsageSampler;
    FModel: TLabel;
    FAllProcessors: TUsageGraph;
    FProcessors: array of TUsageGraph;
    FPackageCaptions: array of TLabel;
    FLayout: TProcessorLayout;
    FLayoutKey: string;
    FShowEach: Boolean;
    FMemory: TUsageGraph;
    FSummary: array of TNumberRow;
    FNumbers: array of TNumberRow;
    function AddRow(var Rows: array of TNumberRow; Index: LongInt; const Caption: string): TNumberRow;
    procedure SetRow(const Row: TNumberRow; const Value: string);
    procedure MakeProcessorGraphs;
    procedure LayOutProcessors(Left, Top, Width, Height: LongInt);
    procedure LayOutRows(const Rows: array of TNumberRow; Left, Top, Width, PerColumn, Columns: LongInt;
      CaptionWidth: LongInt = 0);
    procedure SetShowEach(Value: Boolean);
    function ProcessorTitle(Processor: LongWord): string;
    procedure ShowSummary;
  protected
    procedure Layout; override;
  public
    constructor CreatePage(AParent: TControl; Window: TControlWindow; Sampler: TUsageSampler);
    procedure Update;
    procedure TellPlaces;
    { A graph per processor (True) or one of them all. }
    property ShowEachProcessor: Boolean read FShowEach write SetShowEach;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Sys.SystemUsage,
  Sys.Information,
  Sys.Processor,
  Sys.Processors,
  Windowing.Connection,
  SystemPanels.SchedulingText,
  TaskManager.History,
  TaskManager.Formatting,
  TaskManager.Output;

const
  { Logical units. }
  Margin = 6;
  Gap = 6;
  CoreGap = 4;
  NumberRowHeight = 16;
  PackageCaptionHeight = 16;
  SummaryWidth = 290;
  SummaryCaptionWidth = 100;
  ModelHeight = 18;
  { The memory figures, in three columns of four. }
  NumbersPerColumn = 4;
  NumberColumns = 3;
  { At most this many processors' graphs in one row. }
  ProcessorsPerRow = 8;

  SummarySpeed = 0;
  SummaryDriver = 1;
  SummaryProfile = 2;
  SummaryLayout = 3;
  SummaryKinds = 4;
  SummaryCaches = 5;
  SummaryNodes = 6;
  SummaryLoad = 7;
  SummaryUptime = 8;
  SummaryProcesses = 9;
  SummarySwitches = 10;
  SummaryRows = 11;

  NumberTotal = 0;
  NumberInUse = 1;
  NumberFree = 2;
  NumberPrograms = 3;
  NumberProgramFiles = 4;
  NumberShared = 5;
  NumberDiskCache = 6;
  NumberKernelHeap = 7;
  NumberKernelStacks = 8;
  NumberPageTables = 9;
  NumberKernel = 10;
  NumberDrivers = 11;
  NumberRows = 12;

constructor TPerformancePage.CreatePage(AParent: TControl; Window: TControlWindow; Sampler: TUsageSampler);
const
  SummaryCaptions: array[0..SummaryRows - 1] of string = ('Speed:', 'Clock driver:', 'Power profile:', 'Layout:',
    'Kinds of core:', 'Caches:', 'Memory nodes:', 'Load averages:', 'Up time:', 'Processes:', 'Switches:');
  NumberCaptions: array[0..NumberRows - 1] of string = ('Memory:', 'In use:', 'Free:', 'Programs:', 'Program files:',
    'Shared:', 'Disk cache:', 'Kernel heap:', 'Kernel stacks:', 'Page tables:', 'Kernel:', 'Drivers:');
var
  Index: LongInt;
begin
  inherited Create(AParent);
  FWindow := Window;
  FSampler := Sampler;
  FShowEach := True;
  FModel := TLabel.Create(Self);
  FModel.ShowsMnemonic := False;
  FAllProcessors := TUsageGraph.Create(Self);
  FAllProcessors.History := Sampler.AllProcessorsHistory;
  FAllProcessors.Title := 'CPU usage';
  FAllProcessors.ShowScale := True;
  FMemory := TUsageGraph.Create(Self);
  FMemory.History := Sampler.MemoryHistory;
  FMemory.LineColor := MemoryLineColor;
  FMemory.Title := 'Memory';
  FMemory.ShowScale := True;
  SetLength(FSummary, SummaryRows);
  for Index := 0 to SummaryRows - 1 do
    FSummary[Index] := AddRow(FSummary, Index, SummaryCaptions[Index]);
  SetLength(FNumbers, NumberRows);
  for Index := 0 to NumberRows - 1 do
    FNumbers[Index] := AddRow(FNumbers, Index, NumberCaptions[Index]);
end;

function TPerformancePage.AddRow(var Rows: array of TNumberRow; Index: LongInt; const Caption: string): TNumberRow;
begin
  Result.Caption := TLabel.Create(Self);
  Result.Caption.ShowsMnemonic := False;
  Result.Caption.Text := Caption;
  Result.Value := TLabel.Create(Self);
  Result.Value.ShowsMnemonic := False;
end;

procedure TPerformancePage.SetRow(const Row: TNumberRow; const Value: string);
begin
  if Row.Value.Text <> Value then
    Row.Value.Text := Value;
end;

procedure TPerformancePage.SetShowEach(Value: Boolean);
begin
  if FShowEach = Value then
    Exit;
  FShowEach := Value;
  Layout;
  Invalidate;
end;

{ A key that changes when the layout or a processor's state does. }
function LayoutKeyOf(const Topology: TProcessorTopologyArray): string;
var
  Index: Integer;
begin
  Result := IntToStr(Length(Topology));
  for Index := 0 to High(Topology) do
    Result := Result + ',' + IntToStr(Topology[Index].PackageId) + '.' + IntToStr(Topology[Index].CoreId) + '.' +
      IntToStr(Topology[Index].Online) + IntToStr(Topology[Index].Isolated);
end;

{ A graph for each processor, made when their number is known (more if
  one is plugged in), and the layout read again when it changes. }
procedure TPerformancePage.MakeProcessorGraphs;
var
  Index: LongInt;
  Key: string;
  Topology: TProcessorTopologyArray;
begin
  Topology := FSampler.Topology;
  Key := LayoutKeyOf(Topology);
  if (Key = FLayoutKey) and (Length(FProcessors) >= FSampler.EachProcessorCount) then
    Exit;
  FLayoutKey := Key;
  FLayout := BuildProcessorLayout(Topology);
  Index := Length(FProcessors);
  SetLength(FProcessors, FSampler.EachProcessorCount);
  while Index < Length(FProcessors) do
  begin
    FProcessors[Index] := TUsageGraph.Create(Self);
    FProcessors[Index].History := FSampler.ProcessorHistory[Index];
    Inc(Index);
  end;
  for Index := 0 to High(FPackageCaptions) do
    FPackageCaptions[Index].Visible := False;
  Index := Length(FPackageCaptions);
  if Length(FLayout.Packages) > Index then
  begin
    SetLength(FPackageCaptions, Length(FLayout.Packages));
    while Index < Length(FPackageCaptions) do
    begin
      FPackageCaptions[Index] := TLabel.Create(Self);
      FPackageCaptions[Index].ShowsMnemonic := False;
      Inc(Index);
    end;
  end;
  Layout;
end;

{ The processors' graphs in Left..Width, Top..Height: per package a
  caption and rows of at most ProcessorsPerRow graphs, cores apart. }
procedure TPerformancePage.LayOutProcessors(Left, Top, Width, Height: LongInt);
var
  PackageIndex, CoreIndex, Thread: Integer;
  Rows, PackageRows, PerRow, Column, RowTop, X: LongInt;
  CellWidth, CellHeight, PackageCount: LongInt;
  Processor: LongWord;
  Package: TLayoutPackage;
  Placed: array of Boolean;
  Index: LongInt;
begin
  FAllProcessors.Visible := not FShowEach or (Length(FProcessors) = 0);
  SetLength(Placed, Length(FProcessors));
  for Index := 0 to High(Placed) do
    Placed[Index] := False;
  for Index := 0 to High(FPackageCaptions) do
    FPackageCaptions[Index].Visible := False;
  if FAllProcessors.Visible then
  begin
    FAllProcessors.AssignBounds(Left, Top, Width, Height);
    for Index := 0 to High(FProcessors) do
      FProcessors[Index].Visible := False;
    Exit;
  end;
  { How many rows of graphs, to share the height out. }
  Rows := 0;
  PackageCount := Length(FLayout.Packages);
  for PackageIndex := 0 to PackageCount - 1 do
  begin
    PerRow := 0;
    for CoreIndex := 0 to High(FLayout.Packages[PackageIndex].Cores) do
      PerRow := PerRow + Length(FLayout.Packages[PackageIndex].Cores[CoreIndex].Processors);
    Rows := Rows + (PerRow + ProcessorsPerRow - 1) div ProcessorsPerRow;
  end;
  if Rows < 1 then
    Rows := 1;
  CellHeight := (Height - PackageCount * PackageCaptionHeight) div Rows;
  if CellHeight < 24 then
    CellHeight := 24;
  RowTop := Top;
  for PackageIndex := 0 to PackageCount - 1 do
  begin
    Package := FLayout.Packages[PackageIndex];
    if PackageIndex <= High(FPackageCaptions) then
    begin
      FPackageCaptions[PackageIndex].Text := 'Package ' + IntToStr(Package.PackageId) + ' - ' +
        IntToStr(Length(Package.Cores)) + ' cores';
      FPackageCaptions[PackageIndex].AssignBounds(Left, RowTop, Width, PackageCaptionHeight);
      FPackageCaptions[PackageIndex].Visible := True;
    end;
    RowTop := RowTop + PackageCaptionHeight;
    PerRow := 0;
    for CoreIndex := 0 to High(Package.Cores) do
      PerRow := PerRow + Length(Package.Cores[CoreIndex].Processors);
    PackageRows := (PerRow + ProcessorsPerRow - 1) div ProcessorsPerRow;
    if PerRow > ProcessorsPerRow then
      PerRow := ProcessorsPerRow;
    if PerRow < 1 then
      PerRow := 1;
    CellWidth := (Width - (PerRow - 1) * Gap) div PerRow;
    Column := 0;
    X := Left;
    for CoreIndex := 0 to High(Package.Cores) do
    begin
      for Thread := 0 to High(Package.Cores[CoreIndex].Processors) do
      begin
        Processor := Package.Cores[CoreIndex].Processors[Thread];
        if Column = PerRow then
        begin
          Column := 0;
          X := Left;
          RowTop := RowTop + CellHeight;
        end;
        if Processor < LongWord(Length(FProcessors)) then
        begin
          FProcessors[Processor].AssignBounds(X, RowTop, CellWidth - CoreGap div 2, CellHeight - Gap div 2);
          FProcessors[Processor].Visible := True;
          Placed[Processor] := True;
        end;
        X := X + CellWidth + Gap;
        Inc(Column);
      end;
      { A little more room between cores than between a core's threads. }
      X := X + CoreGap;
    end;
    if PackageRows > 0 then
      RowTop := RowTop + CellHeight;
  end;
  for Index := 0 to High(FProcessors) do
    if not Placed[Index] then
      FProcessors[Index].Visible := False;
end;

procedure TPerformancePage.LayOutRows(const Rows: array of TNumberRow; Left, Top, Width, PerColumn, Columns: LongInt;
  CaptionWidth: LongInt);
var
  Index, ColumnWidth, X, Y: LongInt;
begin
  ColumnWidth := Width div Columns;
  if CaptionWidth = 0 then
    CaptionWidth := ColumnWidth * 9 div 20;
  for Index := 0 to High(Rows) do
  begin
    X := Left + (Index div PerColumn) * ColumnWidth;
    Y := Top + (Index mod PerColumn) * NumberRowHeight;
    Rows[Index].Caption.AssignBounds(X, Y, CaptionWidth, NumberRowHeight);
    Rows[Index].Value.AssignBounds(X + CaptionWidth, Y, ColumnWidth - CaptionWidth - Gap, NumberRowHeight);
  end;
end;

procedure TPerformancePage.Layout;
var
  Width, Height, NumbersTop, GraphsBottom, ProcessorHeight, ProcessorWidth, MemoryTop: LongInt;
begin
  Width := Unscaled(RectangleWidth(PixelBounds));
  Height := Unscaled(RectangleHeight(PixelBounds));
  NumbersTop := Height - Margin - NumbersPerColumn * NumberRowHeight;
  GraphsBottom := NumbersTop - Gap;
  ProcessorHeight := (GraphsBottom - Margin - ModelHeight) * 7 div 10;
  if ProcessorHeight < SummaryRows * NumberRowHeight then
    ProcessorHeight := SummaryRows * NumberRowHeight;
  ProcessorWidth := Width - 2 * Margin - SummaryWidth - Gap;
  FModel.AssignBounds(Margin, Margin, Width - 2 * Margin, ModelHeight);
  LayOutProcessors(Margin, Margin + ModelHeight, ProcessorWidth, ProcessorHeight);
  LayOutRows(FSummary, Margin + ProcessorWidth + Gap, Margin + ModelHeight, SummaryWidth, SummaryRows, 1,
    SummaryCaptionWidth);
  MemoryTop := Margin + ModelHeight + ProcessorHeight + Gap;
  FMemory.AssignBounds(Margin, MemoryTop, Width - 2 * Margin, GraphsBottom - MemoryTop);
  LayOutRows(FNumbers, Margin, NumbersTop, Width - 2 * Margin, NumbersPerColumn, NumberColumns);
  inherited Layout;
end;

function TPerformancePage.ProcessorTitle(Processor: LongWord): string;
var
  Index: Integer;
  Place: TAbiProcessorTopology;
  Found: Boolean;
  Performance: TAbiProcessorPerformance;
  Busy: LongWord;
begin
  Result := 'CPU ' + IntToStr(Processor);
  Found := False;
  Place := Default(TAbiProcessorTopology);
  for Index := 0 to High(FSampler.Topology) do
    if FSampler.Topology[Index].ProcessorIndex = Processor then
    begin
      Place := FSampler.Topology[Index];
      Found := True;
    end;
  if Found and (CoreTypeLetter(Place.CoreType) <> '') then
    Result := Result + ' ' + CoreTypeLetter(Place.CoreType);
  if Found and (Place.Online = 0) then
    Exit(Result + ' offline');
  Busy := 0;
  if FSampler.ProcessorHistory[Processor] <> nil then
    Busy := NewestSample(FSampler.ProcessorHistory[Processor]^);
  Result := Result + ' ' + FormatPercent(Busy);
  if Processor < LongWord(Length(FSampler.Performances)) then
  begin
    Performance := FSampler.Performances[Processor];
    { The clock: its rate where the top is known, else the share of the
      range the scheduler asks for (nothing while it idles). }
    if Performance.EstimatedMegahertz > 0 then
      Result := Result + ' ' + MegahertzText(Performance.EstimatedMegahertz)
    else if Performance.RequestedLevel > 0 then
      Result := Result + ' clock ' + IntToStr(LevelPercent(Performance.RequestedLevel)) + '%';
  end;
  if Found and (Place.Isolated <> 0) then
    Result := Result + ' isolated';
end;

function LoadText(Hundredths: LongWord): string;
begin
  Result := Format('%d.%.2d', [Hundredths div 100, Hundredths mod 100]);
end;

procedure TPerformancePage.ShowSummary;
var
  Control: TAbiPerformanceControl;
  Information: TSystemInformation;
  Usage: TAbiSystemUsage;
  Line: string;
  Caches: string;
begin
  Usage := FSampler.Usage;
  Line := ProcessorModel;
  if Line = '' then
    Line := ProcessorVendor;
  if Line = '' then
    Line := 'Processor';
  if FModel.Text <> 'CPU   ' + Line then
    FModel.Text := 'CPU   ' + Line;
  if GetPerformanceControl(Control) then
  begin
    if Control.BaseMegahertz > 0 then
      Line := 'base ' + MegahertzText(Control.BaseMegahertz) + ', up to ' + MegahertzText(Control.MaximumMegahertz)
    else if Control.ClockMaximumMegahertz > 0 then
      Line := MegahertzText(Control.ClockMinimumMegahertz) + ' - ' + MegahertzText(Control.ClockMaximumMegahertz)
    else
      Line := 'not known';
    SetRow(FSummary[SummarySpeed], Line);
    Line := StrPas(@Control.Driver[0]);
    if (Control.Flags and PerformanceControlThermalCeiling) <> 0 then
      Line := Line + ' (held at ' + IntToStr(LevelPercent(Control.CeilingLevel)) + '%)';
    SetRow(FSummary[SummaryDriver], Line);
    SetRow(FSummary[SummaryProfile], PowerProfileCaption(Control.Profile));
  end;
  SetRow(FSummary[SummaryLayout], LayoutCountsText(FLayout));
  Line := HybridSummaryText(FLayout);
  if Line = '' then
    Line := 'all alike';
  SetRow(FSummary[SummaryKinds], Line);
  Caches := CacheLevelText('L2', FLayout.Level2);
  if CacheLevelText('L3', FLayout.Level3) <> '' then
  begin
    if Caches <> '' then
      Caches := Caches + ', ';
    Caches := Caches + CacheLevelText('L3', FLayout.Level3);
  end;
  if Caches = '' then
    Caches := 'not known';
  SetRow(FSummary[SummaryCaches], Caches);
  SetRow(FSummary[SummaryNodes], IntToStr(FLayout.NodeCount));
  if GetSystemInformation(Information) = 0 then
    SetRow(FSummary[SummaryLoad], LoadText(Information.LoadAverages[0]) + ', ' +
      LoadText(Information.LoadAverages[1]) + ', ' + LoadText(Information.LoadAverages[2]));
  SetRow(FSummary[SummaryUptime], FormatDuration(Usage.UptimeNanoseconds div 1000000000));
  SetRow(FSummary[SummaryProcesses], IntToStr(Usage.ProcessCount) + ', threads ' + IntToStr(Usage.ThreadCount));
  SetRow(FSummary[SummarySwitches], IntToStr(Usage.ContextSwitches));
end;

procedure TPerformancePage.Update;
var
  Usage: TAbiSystemUsage;
  Index: LongInt;
  MemoryShare: LongWord;
  AllBusy: LongWord;
  Online: LongInt;
begin
  MakeProcessorGraphs;
  Usage := FSampler.Usage;
  AllBusy := FSampler.AllProcessorsBusy;
  MemoryShare := FSampler.MemoryInUseTenths;
  FAllProcessors.Title := 'CPU usage ' + FormatPercent(AllBusy) + '  (' + IntToStr(FLayout.OnlineCount) +
    ' processors)';
  FAllProcessors.Refresh;
  for Index := 0 to High(FProcessors) do
  begin
    FProcessors[Index].Title := ProcessorTitle(Index);
    FProcessors[Index].Refresh;
  end;
  FMemory.Title := 'Memory ' + FormatPercent(MemoryShare) + '  (' + FormatBytes(UsedMemory(Usage)) + ' of ' +
    FormatBytes(Usage.TotalMemory) + ')';
  FMemory.Refresh;
  ShowSummary;
  SetRow(FNumbers[NumberTotal], FormatBytes(Usage.TotalMemory));
  SetRow(FNumbers[NumberInUse], FormatBytes(UsedMemory(Usage)));
  SetRow(FNumbers[NumberFree], FormatBytes(Usage.FreeMemory));
  SetRow(FNumbers[NumberPrograms], FormatBytes(Usage.UserMemory));
  SetRow(FNumbers[NumberProgramFiles], FormatBytes(Usage.ProgramImageMemory));
  SetRow(FNumbers[NumberShared], FormatBytes(Usage.SectionMemory));
  SetRow(FNumbers[NumberDiskCache], FormatBytes(Usage.BlockCacheMemory));
  SetRow(FNumbers[NumberKernelHeap], FormatBytes(Usage.KernelHeapMemory));
  SetRow(FNumbers[NumberKernelStacks], FormatBytes(Usage.KernelStackMemory));
  SetRow(FNumbers[NumberPageTables], FormatBytes(Usage.PageTableMemory));
  SetRow(FNumbers[NumberKernel], FormatBytes(Usage.KernelImageMemory));
  SetRow(FNumbers[NumberDrivers], FormatBytes(Usage.DriverMemory));
  if Parent.Visible then
  begin
    Online := FLayout.OnlineCount;
    Say('performance cpu ' + IntToStr((AllBusy + 5) div 10) + ' memory ' + IntToStr((MemoryShare + 5) div 10) +
      ' processes ' + IntToStr(Usage.ProcessCount) + ' threads ' + IntToStr(Usage.ThreadCount) + ' processors ' +
      IntToStr(FLayout.ProcessorCount) + ' online ' + IntToStr(Online) + ' packages ' +
      IntToStr(Length(FLayout.Packages)));
  end;
end;

{ "graph NAME LEFT TOP WIDTH HEIGHT" in screen pixels, for a test that
  compares what the graphs show from one moment to the next. }
procedure TPerformancePage.TellPlaces;
var
  GraphBounds: TRectangle;
  Index: LongInt;
begin
  FWindow.PrepareToReceive;
  if FAllProcessors.Visible then
    GraphBounds := FAllProcessors.PixelBounds
  else if Length(FProcessors) > 0 then
  begin
    { The area all the processors' graphs take. }
    GraphBounds := FProcessors[0].PixelBounds;
    for Index := 1 to High(FProcessors) do
      if FProcessors[Index].Visible then
        GraphBounds := BoundingRectangle(GraphBounds, FProcessors[Index].PixelBounds);
  end
  else
    GraphBounds := FAllProcessors.PixelBounds;
  Say(Format('graph cpu %d %d %d %d', [Scaled(FWindow.ScreenLeft) + GraphBounds.Left, Scaled(FWindow.ScreenTop) +
    GraphBounds.Top, RectangleWidth(GraphBounds), RectangleHeight(GraphBounds)]));
  GraphBounds := FMemory.PixelBounds;
  Say(Format('graph memory %d %d %d %d', [Scaled(FWindow.ScreenLeft) + GraphBounds.Left, Scaled(FWindow.ScreenTop) +
    GraphBounds.Top, RectangleWidth(GraphBounds), RectangleHeight(GraphBounds)]));
  for Index := 0 to High(FProcessors) do
    if FProcessors[Index].Visible then
    begin
      GraphBounds := FProcessors[Index].PixelBounds;
      Say(Format('graph cpu%d %d %d %d %d', [Index, Scaled(FWindow.ScreenLeft) + GraphBounds.Left,
        Scaled(FWindow.ScreenTop) + GraphBounds.Top, RectangleWidth(GraphBounds), RectangleHeight(GraphBounds)]));
    end;
end;

end.
