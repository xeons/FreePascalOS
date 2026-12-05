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
  The threads of the process chosen on the Processes tab, under its
  list when "Show threads" is ticked: each thread's id and name, state,
  scheduling policy, quality of service, base and current priority (a
  boost or an inherited priority marked), the processor it runs on or
  last ran on and its kind of core, its processor time and its context
  switches (voluntary / involuntary), from CallListThreadScheduling and
  CallListThreads, brought up to date at every look.

  A right click on a thread offers its quality of service and a
  real-time policy for that thread alone (TaskManager.SchedulingActions).
}
unit TaskManager.ThreadsPane;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Controls.Base,
  Controls.Window,
  Controls.ListView,
  Controls.Menus,
  Sys.Processors,
  TaskManager.Targets;

type
  TThreadsPane = class(TListView)
  private
    FWindow: TControlWindow;
    FTarget: TProcessTarget;
    FMayActOn: Boolean;
    FThreadIds: array of QWord;
    FTopology: TProcessorTopologyArray;
    FMenu: TMenuItem;
    procedure ContextMenuWanted(Sender: TControl; X, Y: LongInt; FromKeyboard: Boolean);
    procedure MenuChosen(Item: TMenuItem);
    function ProcessorText(Processor: LongWord): string;
  public
    constructor CreatePane(AParent: TControl; Window: TControlWindow);
    destructor Destroy; override;
    { Shows the threads of Target (ProcessId 0: none). }
    procedure ShowProcess(const Target: TProcessTarget; MayActOn: Boolean; const Topology: TProcessorTopologyArray);
  end;

implementation

uses
  SysUtils,
  Sys.Threads,
  Windowing.Theme,
  Windowing.Windows,
  Windowing.Connection,
  SystemPanels.ProcessorLayout,
  SystemPanels.SchedulingText,
  TaskManager.Formatting,
  TaskManager.SchedulingActions,
  TaskManager.Output;

const
  ActionRealTime = 1;
  ActionQos = 10;

constructor TThreadsPane.CreatePane(AParent: TControl; Window: TControlWindow);
begin
  inherited Create(AParent);
  FWindow := Window;
  AddColumn('TID', 50);
  AddColumn('Name', 110);
  AddColumn('State', 70);
  AddColumn('Policy', 80);
  AddColumn('QoS', 80);
  AddColumn('Base', 40);
  AddColumn('Priority', 60);
  AddColumn('Processor', 70);
  AddColumn('CPU time', 70);
  AddColumn('Switches', 90);
  OnContextMenu := @ContextMenuWanted;
end;

destructor TThreadsPane.Destroy;
begin
  FMenu.Free;
  inherited Destroy;
end;

function StateText(State: LongWord): string;
begin
  case State of
    ThreadDetailsRunning: Result := 'running';
    ThreadDetailsReady: Result := 'ready';
    ThreadDetailsWaiting: Result := 'waiting';
    ThreadDetailsSuspended: Result := 'suspended';
  else
    Result := 'ending';
  end;
end;

procedure TThreadsPane.ShowProcess(const Target: TProcessTarget; MayActOn: Boolean;
  const Topology: TProcessorTopologyArray);
var
  Threads: TThreadSchedulingList;
  Names: TThreadDetailsList;
  Index, Other: LongInt;
  Thread: TAbiThreadSchedulingDetails;
  Name, Priority: string;
begin
  FTarget := Target;
  FMayActOn := MayActOn;
  FTopology := Topology;
  Threads := nil;
  Names := nil;
  if (Target.ProcessId = 0) or (ListThreadScheduling(Target.ProcessId, Threads) < 0) then
    Threads := nil;
  if Target.ProcessId <> 0 then
    ListThreads(Target.ProcessId, Names);
  while RowCount > Length(Threads) do
    DeleteRow(RowCount - 1);
  while RowCount < Length(Threads) do
    AddRow(['']);
  SetLength(FThreadIds, Length(Threads));
  for Index := 0 to High(Threads) do
  begin
    Thread := Threads[Index];
    FThreadIds[Index] := Thread.ThreadId;
    Name := '';
    for Other := 0 to High(Names) do
      if Names[Other].ThreadId = Thread.ThreadId then
        Name := Names[Other].Name;
    Priority := IntToStr(Thread.CurrentPriority);
    if (Thread.Flags and ThreadSchedulingPriorityInherited) <> 0 then
      Priority := Priority + ' inh.'
    else if (Thread.Flags and ThreadSchedulingBoosted) <> 0 then
      Priority := Priority + ' +';
    Cells[Index, 0] := IntToStr(Thread.ThreadId);
    Cells[Index, 1] := Name;
    Cells[Index, 2] := StateText(Thread.State);
    Cells[Index, 3] := PolicyShortText(Thread.Policy, Thread.BasePriority, Thread.Deadline);
    Cells[Index, 4] := QosName(Thread.Qos);
    Cells[Index, 5] := IntToStr(Thread.BasePriority);
    Cells[Index, 6] := Priority;
    Cells[Index, 7] := ProcessorText(Thread.LastProcessor);
    Cells[Index, 8] := FormatProcessorTime(Thread.ProcessorNanoseconds);
    Cells[Index, 9] := IntToStr(Thread.VoluntarySwitches) + ' / ' + IntToStr(Thread.InvoluntarySwitches);
  end;
  if (ItemIndex >= RowCount) then
    ItemIndex := RowCount - 1;
end;

function TThreadsPane.ProcessorText(Processor: LongWord): string;
var
  Index: LongInt;
begin
  Result := 'CPU ' + IntToStr(Processor);
  for Index := 0 to High(FTopology) do
    if (FTopology[Index].ProcessorIndex = Processor) and (CoreTypeLetter(FTopology[Index].CoreType) <> '') then
      Result := Result + ' ' + CoreTypeLetter(FTopology[Index].CoreType);
end;

procedure TThreadsPane.ContextMenuWanted(Sender: TControl; X, Y: LongInt; FromKeyboard: Boolean);
var
  Qos: TMenuItem;
  Item: TMenuItem;
  Level: LongWord;
  Shown: TMenuList;
  MenuWindow: TWindow;
begin
  if (ItemIndex < 0) or (ItemIndex > High(FThreadIds)) then
    Exit;
  FMenu.Free;
  FMenu := TMenuItem.Create('');
  Qos := FMenu.Add('&Quality of service');
  Qos.Enabled := FMayActOn;
  for Level := ThreadQosInteractive to ThreadQosMaintenance do
  begin
    Item := Qos.Add(QosCaptions[Level], @MenuChosen);
    Item.Tag := ActionQos + LongInt(Level);
    Item.Checked := Cells[ItemIndex, 4] = QosName(Level);
  end;
  Item := FMenu.Add('&Real-time policy...', @MenuChosen);
  Item.Tag := ActionRealTime;
  Shown := ShowPopupMenu(FWindow, FMenu, FWindow.ScreenLeft + Unscaled(PixelBounds.Left + X),
    FWindow.ScreenTop + Unscaled(PixelBounds.Top + Y));
  MenuWindow := TWindow(Shown.Host.OwnerWindow);
  Say('thread-menu ' + IntToStr(FThreadIds[ItemIndex]));
  SayPlace('thread-menu-realtime', MenuWindow, Scaled(40), Scaled(PopupMenuItemTop(FMenu, 1) +
    Theme.MenuItemHeight div 2));
end;

procedure TThreadsPane.MenuChosen(Item: TMenuItem);
var
  Targets: TProcessTargets;
begin
  if (ItemIndex < 0) or (ItemIndex > High(FThreadIds)) then
    Exit;
  if Item.Tag = ActionRealTime then
    SetTargetRealTime(FWindow, FTarget, FThreadIds[ItemIndex])
  else if (Item.Tag >= ActionQos) and (Item.Tag <= ActionQos + ThreadQosMaintenance) then
  begin
    Targets := nil;
    AddTarget(Targets, FTarget);
    SetTargetsQos(FWindow, Targets, FThreadIds[ItemIndex], LongWord(Item.Tag - ActionQos));
  end;
end;

end.
