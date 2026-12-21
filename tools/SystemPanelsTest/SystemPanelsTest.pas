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
  SystemPanelsTest: the plain logic behind the Control Panel's Power and
  Processors pages and the task manager's scheduling views, on the host.

    SystemPanelsTest

  The processors' layout built from made-up topology records - a hybrid
  laptop processor (6 performance cores with two threads each, 8
  efficient cores), two packages of two cores with SMT in two memory
  nodes, a machine that says nothing - with its counts, words and
  processors of each kind (SystemPanels.ProcessorLayout); where the
  diagram puts packages, cores and cells, wrapping in a narrow width
  without overlaps (SystemPanels.DiagramGeometry); the words and
  numbers of policies, caps, levels, clock rates and groups in tree
  order (SystemPanels.SchedulingText); the kernel options file edited
  in place (Util.KernelOptionText); the task manager's columns kept
  by name (TaskManager.ProcessColumns); and the batteries' figures in
  words for the Power page and the taskbar's battery icon and pop-up -
  levels taken together, the time left and until full (to the charge
  limit), health, capacities, rates, the icon's look - with figures not
  known (Sys.BatteryFigures).
  Every check prints a line; the exit code is 1 if any failed.

  This is a host tool, built with the normal Free Pascal runtime library.
}
program SystemPanelsTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Rectangles,
  Util.KernelOptionText,
  SystemPanels.ProcessorLayout,
  SystemPanels.DiagramGeometry,
  SystemPanels.SchedulingText,
  Sys.BatteryFigures,
  TaskManager.ProcessColumns;

var
  Checks: LongInt = 0;
  Failures: LongInt = 0;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    WriteLn('[system-panels] pass: ', Name)
  else
  begin
    WriteLn('[system-panels] FAIL: ', Name);
    Inc(Failures);
  end;
end;

{ Line breaks shown as \n, so each check stays on its line. }
function Visible(const Text: string): string;
begin
  Result := StringReplace(StringReplace(Text, #13, '\r', [rfReplaceAll]), #10, '\n', [rfReplaceAll]);
end;

procedure CheckText(const Name, Actual, Expected: string);
begin
  Check(Name + ' ("' + Visible(Actual) + '")', Actual = Expected);
end;

procedure CheckNumber(const Name: string; Actual, Expected: Int64);
begin
  Check(Name + ' (' + IntToStr(Actual) + ', expected ' + IntToStr(Expected) + ')', Actual = Expected);
end;

function Place(Processor, Package, Core, Thread, ThreadsInCore, Node, CoreType, Level2Group, Level3Group: LongWord;
  Level2KiB: LongWord = 1280; Level3KiB: LongWord = 24576): TAbiProcessorTopology;
begin
  Result := Default(TAbiProcessorTopology);
  Result.ProcessorIndex := Processor;
  Result.PackageId := Package;
  Result.CoreId := Core;
  Result.ThreadInCore := Thread;
  Result.ThreadsInCore := ThreadsInCore;
  Result.NumaNode := Node;
  Result.CoreType := CoreType;
  Result.Capacity := 1024;
  Result.Level2Group := Level2Group;
  Result.Level3Group := Level3Group;
  Result.Level2KiB := Level2KiB;
  Result.Level3KiB := Level3KiB;
  Result.Online := 1;
end;

type
  TTopologyList = array of TAbiProcessorTopology;

{ 6 performance cores with SMT (processors 0-11, a level 2 each), 8
  efficient cores in two clusters of four (12-19), one level 3. }
function HybridTopology: TTopologyList;
var
  Core, Thread: LongWord;
begin
  Result := nil;
  for Core := 0 to 5 do
    for Thread := 0 to 1 do
      Insert(Place(Core * 2 + Thread, 0, Core, Thread, 2, 0, ProcessorCoreTypePerformance, Core, 0),
        Result, Length(Result));
  for Core := 0 to 7 do
    Insert(Place(12 + Core, 0, 6 + Core, 0, 1, 0, ProcessorCoreTypeEfficient, 6 + Core div 4, 0, 2048),
      Result, Length(Result));
end;

{ What QEMU's -smp sockets=2,cores=2,threads=2 with two nodes gives: the
  records in processor order, packages 0 and 1, nodes 0 and 1. }
function TwoPackages: TTopologyList;
var
  Processor: LongWord;
begin
  Result := nil;
  for Processor := 0 to 7 do
    Insert(Place(Processor, Processor div 4, Processor div 2, Processor mod 2, 2, Processor div 4,
      ProcessorCoreTypeUnknown, Processor div 2, Processor div 4, 512, 16384), Result, Length(Result));
end;

procedure TestLayouts;
var
  Layout: TProcessorLayout;
  Topology: TTopologyList;
  Kind: TProcessorIndexArray;
  PackageIndex, CoreIndex: Integer;
  Reversed: TTopologyList;
  Index: Integer;
  Unknown: TTopologyList;
begin
  Topology := HybridTopology;
  Layout := BuildProcessorLayout(Topology);
  CheckNumber('hybrid: one package', Length(Layout.Packages), 1);
  CheckNumber('hybrid: 14 cores', Layout.CoreCount, 14);
  CheckNumber('hybrid: 20 threads', Layout.ProcessorCount, 20);
  CheckNumber('hybrid: 6 performance cores', Layout.PerformanceCores, 6);
  CheckNumber('hybrid: 8 efficient cores', Layout.EfficientCores, 8);
  Check('hybrid: is hybrid', LayoutIsHybrid(Layout));
  CheckText('hybrid: summary', LayoutSummaryText(Layout), '1 package, 14 cores, 20 threads');
  CheckText('hybrid: kinds', HybridSummaryText(Layout), '6 performance cores (12 threads), 8 efficient cores');
  Kind := ProcessorsOfCoreType(Layout, ProcessorCoreTypePerformance);
  CheckNumber('hybrid: performance processors', Length(Kind), 12);
  CheckNumber('hybrid: the first performance processor', Kind[0], 0);
  Kind := ProcessorsOfCoreType(Layout, ProcessorCoreTypeEfficient);
  CheckNumber('hybrid: efficient processors', Length(Kind), 8);
  CheckNumber('hybrid: the first efficient processor', Kind[0], 12);
  CheckNumber('hybrid: the last efficient processor', Kind[7], 19);
  CheckNumber('hybrid: level 2 groups', Layout.Level2.GroupCount, 8);
  CheckNumber('hybrid: the largest level 2', Layout.Level2.SizeKiB, 2048);
  CheckText('hybrid: level 3 words', CacheLevelText('L3', Layout.Level3), 'L3: 1 x 24 MiB');
  CheckNumber('hybrid: a core has its two threads', Length(Layout.Packages[0].Cores[0].Processors), 2);
  Check('hybrid: processor 13 found', FindProcessorInLayout(Layout, 13, PackageIndex, CoreIndex) and
    (PackageIndex = 0) and (Layout.Packages[0].Cores[CoreIndex].CoreType = ProcessorCoreTypeEfficient));
  Check('hybrid: processor 40 not there', not FindProcessorInLayout(Layout, 40, PackageIndex, CoreIndex));

  Topology := TwoPackages;
  Layout := BuildProcessorLayout(Topology);
  CheckNumber('two packages: packages', Length(Layout.Packages), 2);
  CheckNumber('two packages: cores', Layout.CoreCount, 4);
  CheckNumber('two packages: threads', Layout.ProcessorCount, 8);
  CheckNumber('two packages: nodes', Layout.NodeCount, 2);
  Check('two packages: not hybrid', not LayoutIsHybrid(Layout));
  CheckText('two packages: summary', LayoutSummaryText(Layout), '2 packages, 4 cores, 8 threads, 2 memory nodes');
  CheckText('two packages: no kinds', HybridSummaryText(Layout), '');
  CheckNumber('two packages: package 1 is node 1', Layout.Packages[1].NumaNode, 1);
  CheckNumber('two packages: package 1 core 0 thread 1', Layout.Packages[1].Cores[0].Processors[1], 5);
  { The records in any order give the same tree. }
  Reversed := nil;
  for Index := High(Topology) downto 0 do
    Insert(Topology[Index], Reversed, Length(Reversed));
  Layout := BuildProcessorLayout(Reversed);
  CheckNumber('reversed: package 0 first', Layout.Packages[0].PackageId, 0);
  CheckNumber('reversed: threads in order', Layout.Packages[0].Cores[0].Processors[0], 0);
  { A machine that says nothing: every processor a core of one package. }
  Unknown := nil;
  for Index := 0 to 3 do
  begin
    Insert(Place(Index, TopologyUnknown, TopologyUnknown, 0, 1, TopologyUnknown, ProcessorCoreTypeUnknown,
      TopologyUnknown, TopologyUnknown, 0, 0), Unknown, Length(Unknown));
  end;
  Layout := BuildProcessorLayout(Unknown);
  CheckText('unknown: summary', LayoutSummaryText(Layout), '1 package, 4 cores, 4 threads');
  CheckText('unknown: no caches', CacheLevelText('L2', Layout.Level2), '');
  Unknown[2].Online := 0;
  Unknown[3].Isolated := 1;
  Layout := BuildProcessorLayout(Unknown);
  CheckNumber('unknown: online', Layout.OnlineCount, 3);
  CheckNumber('unknown: isolated', Layout.IsolatedCount, 1);
  CheckText('cache: KiB', CacheSizeText(512), '512 KiB');
  CheckText('cache: MiB', CacheSizeText(36864), '36 MiB');
  CheckText('cache: a fraction', CacheSizeText(1280), '1.25 MiB');
  CheckText('core letter', CoreTypeLetter(ProcessorCoreTypeEfficient), 'E');
end;

function Overlap(const First, Second: TRectangle): Boolean;
var
  Common: TRectangle;
begin
  Result := IntersectRectangles(First, Second, Common) and not RectangleIsEmpty(Common);
end;

procedure TestDiagram;
var
  Sizes: TDiagramSizes;
  Geometry: TDiagramGeometry;
  Layout: TProcessorLayout;
  Index, Other: Integer;
  AllInside, NoOverlap, InTheirCores: Boolean;
  Core: TDiagramCoreBox;
  Grown: TDiagramSizes;
begin
  Sizes.CellWidth := 60;
  Sizes.CellHeight := 40;
  Sizes.Gap := 5;
  Sizes.CaptionHeight := 18;
  Layout := BuildProcessorLayout(TwoPackages);
  Geometry := LayOutDiagram(Layout, 420, Sizes);
  CheckNumber('diagram: a box per package', Length(Geometry.Packages), 2);
  CheckNumber('diagram: a box per core', Length(Geometry.Cores), 4);
  CheckNumber('diagram: a cell per processor', Length(Geometry.Cells), 8);
  { A core of two threads is 2 x 60 + 3 x 5 = 135 wide: three fit in 420. }
  CheckNumber('diagram: both cores of a package on one row', Geometry.Cores[1].Bounds.Top,
    Geometry.Cores[0].Bounds.Top);
  Check('diagram: the second package below the first',
    Geometry.Packages[1].Bounds.Top >= Geometry.Packages[0].Bounds.Bottom);
  CheckNumber('diagram: height', Geometry.Height, Geometry.Packages[1].Bounds.Bottom);
  AllInside := True;
  NoOverlap := True;
  InTheirCores := True;
  for Index := 0 to High(Geometry.Cells) do
  begin
    if Geometry.Cells[Index].Bounds.Right > 420 then
      AllInside := False;
    for Other := Index + 1 to High(Geometry.Cells) do
      if Overlap(Geometry.Cells[Index].Bounds, Geometry.Cells[Other].Bounds) then
        NoOverlap := False;
    for Other := 0 to High(Geometry.Cores) do
    begin
      Core := Geometry.Cores[Other];
      if (Core.PackageIndex = Geometry.Cells[Index].PackageIndex) and
         (Core.CoreIndex = Geometry.Cells[Index].CoreIndex) and
         not RectangleContains(Core.Bounds, Geometry.Cells[Index].Bounds) then
        InTheirCores := False;
    end;
  end;
  Check('diagram: cells inside the width', AllInside);
  Check('diagram: no cells overlap', NoOverlap);
  Check('diagram: each cell in its core', InTheirCores);
  CheckNumber('diagram: processor 5 found', DiagramCellOf(Geometry, 5), 5);
  CheckNumber('diagram: the cell under a point',
    DiagramCellAt(Geometry, Geometry.Cells[3].Bounds.Left + 2, Geometry.Cells[3].Bounds.Top + 2), 3);
  CheckNumber('diagram: nothing between packages', DiagramCellAt(Geometry, 1, Geometry.Packages[1].Bounds.Top - 2),
    -1);
  { Narrow: one core a row, and the hybrid's fourteen cores wrap. }
  Geometry := LayOutDiagram(Layout, 150, Sizes);
  Check('diagram narrow: cores on rows of their own', Geometry.Cores[1].Bounds.Top > Geometry.Cores[0].Bounds.Top);
  Layout := BuildProcessorLayout(HybridTopology);
  Geometry := LayOutDiagram(Layout, 420, Sizes);
  CheckNumber('diagram hybrid: cells', Length(Geometry.Cells), 20);
  NoOverlap := True;
  for Index := 0 to High(Geometry.Cores) do
    for Other := Index + 1 to High(Geometry.Cores) do
      if Overlap(Geometry.Cores[Index].Bounds, Geometry.Cores[Other].Bounds) then
        NoOverlap := False;
  Check('diagram hybrid: no cores overlap', NoOverlap);
  Check('diagram hybrid: wraps onto several rows', Geometry.Cores[13].Bounds.Top > Geometry.Cores[0].Bounds.Top);
  { Grown to fit: two packages of two 2-thread cores. }
  Sizes.TextPercent := 100;
  Layout := BuildProcessorLayout(TwoPackages);
  Grown := GrownDiagramSizes(Layout, 900, 400, Sizes, 200, 400);
  CheckNumber('diagram grown: everything twice as large at most', Grown.CellWidth, 120);
  CheckNumber('diagram grown: the text with it', Grown.TextPercent, 200);
  Check('diagram grown: then the cells taller', Grown.CellHeight > 80);
  Geometry := LayOutDiagram(Layout, 900, Grown);
  Check('diagram grown: still fits the height', Geometry.Height <= 400);
  Check('diagram grown: fills most of it', Geometry.Height > 300);
  Grown := GrownDiagramSizes(Layout, 900, 230, Sizes, 200, 400);
  Check('diagram grown: held by the height', (Grown.CellWidth > Sizes.CellWidth) and (Grown.CellWidth < 120) and
    (LayOutDiagram(Layout, 900, Grown).Height <= 230));
  Grown := GrownDiagramSizes(Layout, 300, 1000, Sizes, 200, 400);
  Check('diagram grown: no more rows than at its size', LayOutDiagram(Layout, 300, Grown).Cores[1].Bounds.Top =
    LayOutDiagram(Layout, 300, Grown).Cores[0].Bounds.Top);
  Grown := GrownDiagramSizes(Layout, 420, 50, Sizes, 200, 400);
  Check('diagram grown: as it was when even that does not fit', (Grown.CellWidth = Sizes.CellWidth) and
    (Grown.CellHeight = Sizes.CellHeight) and (Grown.TextPercent = 100));
end;

procedure TestSchedulingText;
var
  Deadline: TAbiDeadlineParameters;
  Groups: array of TAbiSchedulingGroup;
  Tree: TGroupTree;

  procedure AddGroup(Id, ParentId: LongWord);
  begin
    SetLength(Groups, Length(Groups) + 1);
    Groups[High(Groups)] := Default(TAbiSchedulingGroup);
    Groups[High(Groups)].Id := Id;
    Groups[High(Groups)].ParentId := ParentId;
  end;

begin
  CheckText('policy: round robin', PolicyName(SchedulingPolicyRoundRobin), 'Round robin');
  Deadline.RuntimeNanoseconds := 2000000;
  Deadline.DeadlineNanoseconds := 10000000;
  Deadline.PeriodNanoseconds := 10000000;
  CheckText('policy: deadline short', PolicyShortText(SchedulingPolicyDeadline, 31, Deadline), 'Deadline 2/10 ms');
  CheckText('policy: fifo short', PolicyShortText(SchedulingPolicyFirstInFirstOut, 24, Deadline), 'FIFO 24');
  CheckText('qos: background', QosName(ThreadQosBackground), 'Background');
  CheckText('class: interactive', PriorityClassName(PriorityClassInteractive), 'Interactive');
  CheckText('profile: power saver', PowerProfileCaption(PowerProfilePowerSaver), 'Power saver');
  CheckText('clock: GHz', MegahertzText(2400), '2.40 GHz');
  CheckText('clock: MHz', MegahertzText(800), '800 MHz');
  CheckText('clock: none', MegahertzText(0), '');
  CheckNumber('level: all of it', LevelPercent(PerformanceLevelScale), 100);
  CheckNumber('level: half', LevelPercent(512), 50);
  CheckNumber('level: from percent', LevelForPercent(75), 768);
  CheckNumber('level: round trip', LevelPercent(LevelForPercent(33)), 33);
  CheckText('cap: none', CapText(0, 100000000), 'none');
  CheckText('cap: 20 of 100', CapText(20000000, 100000000), '20 ms of 100 ms');
  CheckNumber('cap: percent', CapPercent(20000000, 100000000), 20);
  CheckNumber('cap: over one processor', CapPercent(150000000, 100000000), 150);
  CheckNumber('cap: quota for 50%', QuotaForPercent(50, 100000000), 50000000);
  CheckText('usage: a quarter', GroupUsageText(250), '25%');
  CheckText('usage: two and a half', GroupUsageText(2500), '250%');
  Groups := nil;
  AddGroup(5, 0);
  AddGroup(7, 9);
  AddGroup(9, 5);
  AddGroup(3, 0);
  AddGroup(11, 42);
  Tree := OrderGroupsAsTree(Groups);
  CheckNumber('tree: every group', Length(Tree), 5);
  CheckNumber('tree: first the first top group', Groups[Tree[0].Index].Id, 5);
  CheckNumber('tree: then its child', Groups[Tree[1].Index].Id, 9);
  CheckNumber('tree: one deep', Tree[1].Depth, 1);
  CheckNumber('tree: then its grandchild', Groups[Tree[2].Index].Id, 7);
  CheckNumber('tree: two deep', Tree[2].Depth, 2);
  CheckNumber('tree: the next top group', Groups[Tree[3].Index].Id, 3);
  CheckNumber('tree: a missing parent counts as the top', Tree[4].Depth, 0);
  { A cycle (not something the kernel allows) still lists both. }
  Groups := nil;
  AddGroup(1, 2);
  AddGroup(2, 1);
  Tree := OrderGroupsAsTree(Groups);
  CheckNumber('tree: a cycle listed', Length(Tree), 2);
end;

procedure TestOptionText;
var
  Value: string;
begin
  Check('option: found', OptionValueInText('autologin=user isolcpus=2-3'#10, 'isolcpus', Value) and (Value = '2-3'));
  Check('option: a flag', OptionValueInText('kshell isolcpus=1', 'kshell', Value) and (Value = ''));
  Check('option: a longer name is another', not OptionValueInText('isolcpusx=3', 'isolcpus', Value));
  Check('option: across lines', OptionValueInText('a=1'#10'realtimelimit=90'#10, 'realtimelimit', Value) and
    (Value = '90'));
  CheckText('set: added to the line', SetOptionInText('autologin=user'#10, 'isolcpus', '3'),
    'autologin=user isolcpus=3'#10);
  CheckText('set: into an empty file', SetOptionInText('', 'isolcpus', '3'), 'isolcpus=3'#10);
  CheckText('set: replaced in place', SetOptionInText('a=1 isolcpus=2 b=2'#10, 'isolcpus', '2-3'),
    'a=1 isolcpus=2-3 b=2'#10);
  CheckText('set: every other one removed', SetOptionInText('isolcpus=1 a isolcpus=2'#10, 'isolcpus', '5'),
    'isolcpus=5 a'#10);
  CheckText('remove: from the middle', SetOptionInText('a=1 isolcpus=2 b=2'#10, 'isolcpus', ''), 'a=1 b=2'#10);
  CheckText('remove: from the start', SetOptionInText('isolcpus=2 b=2'#10, 'isolcpus', ''), 'b=2'#10);
  CheckText('remove: the only one', SetOptionInText('isolcpus=2'#10, 'isolcpus', ''), #10);
  CheckText('remove: not there', SetOptionInText('a=1'#10, 'isolcpus', ''), 'a=1'#10);
  CheckText('set: the last line with words', SetOptionInText('a=1'#10'b=2'#10#10, 'c', '3'), 'a=1'#10'b=2 c=3'#10#10);
  CheckText('set: CRLF kept', SetOptionInText('a=1'#13#10, 'c', '3'), 'a=1 c=3'#13#10);
  Check('name: good', IsOptionName('realtimelimit'));
  Check('name: no spaces', not IsOptionName('real time'));
  Check('value: no line breaks', not IsOptionValue('2'#10'kshell'));
  Check('value: a list', IsOptionValue('2-3,6'));
end;

procedure TestColumns;
var
  Columns: TProcessColumns;
  Names: TStringArray;
begin
  Columns := DefaultProcessColumns;
  CheckNumber('columns: the eight at first', Length(Columns), 8);
  CheckNumber('columns: CPU keeps its old number', Ord(ColumnProcessor), 3);
  Names := nil;
  SetLength(Names, 3);
  Names[0] := 'cpu';
  Names[1] := 'affinity';
  Names[2] := 'nonsense';
  Columns := ProcessColumnsFromNames(Names);
  CheckNumber('columns: name first, unknown left out', Length(Columns), 3);
  Check('columns: name always first', Columns[0] = ColumnName);
  Check('columns: affinity kept', ProcessColumnPosition(Columns, ColumnAffinity) = 2);
  Check('columns: affinity needs no threads', not AnyThreadColumn(Columns));
  Names[1] := 'switches';
  Check('columns: switches need threads', AnyThreadColumn(ProcessColumnsFromNames(Names)));
  Names := nil;
  CheckNumber('columns: none known gives the default', Length(ProcessColumnsFromNames(Names)), 8);
  CheckText('columns: back to names', string.Join(',', ProcessColumnsToNames(ProcessColumnsFromNames(
    ProcessColumnsToNames(DefaultProcessColumns)))), 'name,pid,user,cpu,memory,threads,state,session');
end;

function MadeBattery(PowerUnit, State, Design, Full, Remaining, Rate: LongWord): TAbiBattery;
begin
  Result := Default(TAbiBattery);
  Result.Present := 1;
  Result.PowerUnit := PowerUnit;
  Result.State := State;
  Result.DesignCapacity := Design;
  Result.FullChargeCapacity := Full;
  Result.RemainingCapacity := Remaining;
  Result.PresentRate := Rate;
  Result.PresentVoltage := 11400;
  Result.DesignVoltage := 11100;
  Result.CycleCount := BatteryValueUnknown;
  Result.Percent := BatteryValueUnknown;
  if (Remaining <> BatteryValueUnknown) and (Full <> BatteryValueUnknown) and (Full > 0) then
    Result.Percent := Remaining * 100 div Full;
end;

procedure TestBatteryFigures;
var
  Battery, Second: TAbiBattery;
  Summary: TBatterySummary;
  Look: TBatteryLook;
begin
  { Discharging 2500 of 4000 mWh at 1500 mW: 62%, 1 h 40 min left. }
  Battery := MadeBattery(BatteryUnitPower, BatteryDischarging, 5000, 4000, 2500, 1500);
  Summary := SummarizeBatteries([Battery], 0);
  CheckNumber('battery: one counted', Summary.Count, 1);
  CheckNumber('battery: level', Summary.Percent, 62);
  CheckNumber('battery: minutes left', Summary.MinutesLeft, 100);
  CheckNumber('battery: no time to full on battery', Summary.MinutesToFull, -1);
  CheckText('battery: tooltip on battery', BatteryTooltipText(Summary), '62%, 1 h 40 min left');
  CheckNumber('battery: health', BatteryHealthOf(Battery), 80);
  CheckText('battery: health in words', BatteryHealthText(Battery), '80% (Good)');
  CheckText('battery: capacities in Wh', BatteryCapacitiesText(Battery), '2.5 of 4.0 Wh (design 5.0 Wh)');
  CheckText('battery: voltage', BatteryVoltageText(Battery.PresentVoltage), '11.4 V');
  CheckText('battery: rate in W', BatteryRateText(Battery), 'discharging at 1.5 W');
  CheckText('battery: cycles not known', BatteryCycleText(Battery.CycleCount), 'not known');
  CheckText('battery: title without a model', BatteryTitle(Battery, 1), 'Battery 2');
  Look := BatteryLookOf(Summary);
  Check('battery: icon at six tenths, on battery', (Look.Tenths = 6) and not Look.OnMains and not Look.Low);

  { Rate unknown or zero: no time. }
  Battery.PresentRate := BatteryValueUnknown;
  CheckText('battery: unknown rate, no time', BatteryTooltipText(SummarizeBatteries([Battery], 0)), '62%, on battery');
  CheckText('battery: unknown rate in words', BatteryRateText(Battery), 'not known');
  Battery.PresentRate := 0;
  CheckNumber('battery: zero rate, no time', SummarizeBatteries([Battery], 0).MinutesLeft, -1);

  { Low and critical. }
  Battery := MadeBattery(BatteryUnitPower, BatteryDischarging, 5000, 4000, 300, 6000);
  Look := BatteryLookOf(SummarizeBatteries([Battery], 0));
  Check('battery: 7% on battery looks low', Look.Low and (Look.Tenths = 1));
  Battery.State := BatteryDischarging or BatteryCritical;
  CheckText('battery: critical said', BatteryTooltipText(SummarizeBatteries([Battery], 0)),
    '7%, 3 min left, critically low');

  { Charging, mAh, with and without a charge limit. }
  Battery := MadeBattery(BatteryUnitCurrent, BatteryCharging, 3000, 2900, 1450, 1250);
  Battery.CycleCount := 17;
  Summary := SummarizeBatteries([Battery], 0);
  CheckNumber('battery: minutes to full', Summary.MinutesToFull, 70);
  CheckText('battery: tooltip charging', BatteryTooltipText(Summary), '50%, charging, 1 h 10 min until full');
  CheckNumber('battery: minutes to an 80% limit', SummarizeBatteries([Battery], 80).MinutesToFull, 42);
  CheckText('battery: capacities in mAh', BatteryCapacitiesText(Battery), '1450 of 2900 mAh (design 3000 mAh)');
  CheckText('battery: charge in mAh', BatteryChargeText(Battery), '1450 of 2900 mAh');
  CheckText('battery: rate in A', BatteryRateText(Battery), 'charging at 1.25 A');
  CheckText('battery: cycles', BatteryCycleText(Battery.CycleCount), '17');
  Look := BatteryLookOf(Summary);
  Check('battery: icon with the bolt at five tenths', Look.OnMains and (Look.Tenths = 5) and not Look.Low);
  Battery.PresentRate := 1999;
  CheckText('battery: amperes rounded', BatteryRateText(Battery), 'charging at 2.00 A');

  { Plugged in, not charging; full. }
  Battery := MadeBattery(BatteryUnitPower, 0, 5000, 4000, 3200, 0);
  CheckText('battery: plugged in, held', BatteryTooltipText(SummarizeBatteries([Battery], 80)),
    '80%, plugged in, not charging');
  Battery.RemainingCapacity := 4000;
  Battery.Percent := 100;
  CheckText('battery: full', BatteryTooltipText(SummarizeBatteries([Battery], 0)), '100%, fully charged');

  { Health in words; figures not known. }
  CheckText('battery: fair', BatteryHealthWord(65), 'Fair');
  CheckText('battery: poor', BatteryHealthWord(59), 'Poor');
  Battery := MadeBattery(BatteryUnitPower, BatteryDischarging, BatteryValueUnknown, BatteryValueUnknown,
    BatteryValueUnknown, BatteryValueUnknown);
  Battery.PresentVoltage := BatteryValueUnknown;
  CheckNumber('battery: health not known', BatteryHealthOf(Battery), -1);
  CheckText('battery: health not known in words', BatteryHealthText(Battery), 'not known');
  CheckText('battery: capacities not known', BatteryCapacitiesText(Battery), 'not known');
  CheckText('battery: charge not known', BatteryChargeText(Battery), 'not known');
  Battery.FullChargeCapacity := 4000;
  CheckText('battery: remaining not known', BatteryChargeText(Battery), '4.0 Wh when full');
  Battery.FullChargeCapacity := BatteryValueUnknown;
  CheckText('battery: voltage not known', BatteryVoltageText(Battery.PresentVoltage), 'not known');
  Summary := SummarizeBatteries([Battery], 0);
  CheckText('battery: level not known', BatteryTooltipText(Summary), 'level not known, on battery');
  CheckNumber('battery: icon of a level not known', BatteryLookOf(Summary).Tenths, -1);
  Battery.FullChargeCapacity := 5200;
  Battery.DesignCapacity := 5000;
  CheckNumber('battery: health above design is 100', BatteryHealthOf(Battery), 100);

  { Two batteries added up; an empty slot left out; none at all. }
  Battery := MadeBattery(BatteryUnitPower, BatteryDischarging, 50000, 40000, 30000, 10000);
  Second := MadeBattery(BatteryUnitPower, BatteryDischarging, 30000, 20000, 0, 5000);
  Summary := SummarizeBatteries([Battery, Second], 0);
  CheckNumber('batteries: two', Summary.Count, 2);
  CheckNumber('batteries: level of both', Summary.Percent, 50);
  CheckNumber('batteries: time on both', Summary.MinutesLeft, 120);
  Second.Present := 0;
  CheckNumber('batteries: an empty slot left out', SummarizeBatteries([Battery, Second], 0).Count, 1);
  Second := MadeBattery(BatteryUnitCurrent, BatteryDischarging, 3000, 2000, 1000, 500);
  Summary := SummarizeBatteries([Battery, Second], 0);
  CheckNumber('batteries: units differ, levels averaged', Summary.Percent, 62);
  CheckNumber('batteries: units differ, no time', Summary.MinutesLeft, -1);
  CheckNumber('batteries: none', SummarizeBatteries([], 0).Count, 0);
  CheckText('batteries: none in words', BatteryTooltipText(SummarizeBatteries([], 0)), 'No battery');
  CheckText('battery: duration under an hour', BatteryDurationText(12), '12 min');
  CheckText('battery: duration over an hour', BatteryDurationText(65), '1 h 05 min');
end;

begin
  TestLayouts;
  TestDiagram;
  TestSchedulingText;
  TestOptionText;
  TestColumns;
  TestBatteryFigures;
  WriteLn('[system-panels] ', Checks - Failures, ' passed, ', Failures, ' failed');
  if Failures > 0 then
    Halt(1);
end.
