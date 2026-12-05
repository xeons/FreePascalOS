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
  The Processes tab: every process in a list - its name, id, user, its
  share of the processors since the last look, its own memory, threads,
  state and session, and whichever of the scheduling columns View >
  Select Columns adds (TaskManager.ProcessColumns: priority class,
  quality of service, policy, base and current priority, affinity,
  scheduling group, the processor it runs on and its kind of core,
  processor time, context switches) - sorted by any column (a click on
  its header, again to turn the order round), several selected at once.

  The list is brought up to date in place at each look: rows of
  processes that ended go, new ones are added, the others' cells
  change, and the order is kept by the chosen column, the selection and
  the focus staying with their processes. Only this user's processes
  are listed unless "Show processes from all users" is ticked; "Show
  threads" puts the chosen process's threads below the list
  (TaskManager.ThreadsPane).

  A right click (or Shift+F10) on the selection opens End, End now,
  Stop, Continue, Priority (nice), Priority class, Quality of service,
  Set affinity, Real-time policy, Move to group and Properties; the
  button below and the Delete key ask the selected processes to end.
  What this user may not do to another's processes is greyed out (only
  root acts on others'); what the kernel refuses anyway is told.
}
unit TaskManager.ProcessesPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Buttons,
  Controls.Toggles,
  Controls.ListItems,
  Controls.ListView,
  Controls.Menus,
  Sys.SchedulingGroups,
  TaskManager.Sampler,
  TaskManager.ProcessColumns,
  TaskManager.ProcessActions,
  TaskManager.ThreadsPane;

type
  { What a row shows, as numbers for sorting. }
  TProcessRow = record
    ProcessId: QWord;
    Name: string;
    UserName: string;
    ProcessorTenths: LongWord;
    PrivateBytes: QWord;
    ThreadCount: LongWord;
    State: LongWord;
    SessionId: QWord;
    Nice: LongInt;
    PriorityClass: LongWord;
    Qos: LongInt;
    MixedQos: Boolean;
    Policy: LongWord;
    PolicyText: string;
    BasePriority: LongWord;
    CurrentPriority: LongWord;
    AffinityCount: LongWord;
    AffinityText: string;
    GroupId: LongWord;
    GroupName: string;
    RunningOn: LongInt;
    CoreType: LongWord;
    ProcessorNanoseconds: QWord;
    UserNanoseconds: QWord;
    KernelNanoseconds: QWord;
    Switches: QWord;
    MayActOn: Boolean;
  end;
  PProcessRow = ^TProcessRow;

  TSortChangedEvent = procedure(Column: LongInt; Ascending: Boolean) of object;

  TProcessesPage = class(TControl)
  private
    FWindow: TControlWindow;
    FSampler: TUsageSampler;
    FList: TListView;
    FColumns: TProcessColumns;
    FShowAllUsers: TCheckBox;
    FShowThreads: TCheckBox;
    FThreads: TThreadsPane;
    FEndButton: TButton;
    FMenu: TMenuItem;
    FGroups: TSchedulingGroupArray;
    FOnSortChanged: TSortChangedEvent;
    FOnShowThreadsChanged: TControlEvent;
    function RowOf(Index: LongInt): PProcessRow;
    function RowIndexOf(ProcessId: QWord): LongInt;
    function IsListed(Index: LongInt): Boolean;
    procedure FillScheduling(Row: PProcessRow);
    procedure FillRow(Index: LongInt; SamplerIndex: LongInt);
    procedure ShowCells(Index: LongInt);
    procedure RemoveRow(Index: LongInt);
    procedure SortRows;
    procedure TellTopRows;
    procedure UpdateThreads;
    function GroupNameOf(Id: LongWord): string;
    function SelectedTargets(OnlyAllowed: Boolean): TProcessTargets;
    function FocusedRow: PProcessRow;
    function CompareRows(Sender: TListView; First, Second: TListItem; Column: LongInt): LongInt;
    procedure ColumnClicked(Sender: TListView; Column: LongInt);
    procedure ShowAllUsersChanged(Sender: TControl);
    procedure ShowThreadsChanged(Sender: TControl);
    procedure ListChanged(Sender: TControl);
    procedure EndClicked(Sender: TControl);
    procedure ListKey(Sender: TControl; Code, Character, Modifiers: LongWord; var Handled: Boolean);
    procedure ContextMenuWanted(Sender: TControl; X, Y: LongInt; FromKeyboard: Boolean);
    procedure BuildMenu;
    procedure MenuChosen(Item: TMenuItem);
    function GetShowThreads: Boolean;
    procedure SetShowThreads(Value: Boolean);
  protected
    procedure Layout; override;
  public
    constructor CreatePage(AParent: TControl; Window: TControlWindow; Sampler: TUsageSampler);
    destructor Destroy; override;
    { Brings the list up to date with the sampler's newest look. }
    procedure Update;
    { Sorts by Column (a TProcessColumn's number) if it is shown. }
    procedure SortBy(Column: LongInt; Ascending: Boolean);
    { Shows these columns (the name always first). }
    procedure SetColumns(const Columns: TProcessColumns);
    { Says where its parts are (when the tab is shown). }
    procedure TellPlaces;
    property List: TListView read FList;
    property Columns: TProcessColumns read FColumns;
    property ShowThreads: Boolean read GetShowThreads write SetShowThreads;
    property OnSortChanged: TSortChangedEvent read FOnSortChanged write FOnSortChanged;
    property OnShowThreadsChanged: TControlEvent read FOnShowThreadsChanged write FOnShowThreadsChanged;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Rectangles,
  Sys.ProcessList,
  Sys.Processors,
  Sys.Threads,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Windows,
  Controls.Keys,
  Util.Accounts,
  SystemPanels.ProcessorLayout,
  SystemPanels.SchedulingText,
  TaskManager.Targets,
  TaskManager.Formatting,
  TaskManager.PropertiesDialog,
  TaskManager.NotResponding,
  TaskManager.SchedulingActions,
  TaskManager.Output;

const
  { Logical units. }
  Margin = 6;
  ButtonWidth = 100;
  ButtonHeight = 24;
  CheckBoxWidth = 220;
  ThreadsCheckBoxWidth = 110;
  { How many of the first rows are told after each look. }
  ToldRows = 5;

  ActionEnd = 1;
  ActionEndNow = 2;
  ActionStop = 3;
  ActionContinue = 4;
  ActionProperties = 5;
  ActionAffinity = 6;
  ActionRealTime = 7;
  ActionMoveToGroup = 8;
  { Priorities: ActionPriority + the index in PriorityNiceValues. }
  ActionPriority = 10;
  ActionPriorityClass = 20;
  ActionQos = 30;

constructor TProcessesPage.CreatePage(AParent: TControl; Window: TControlWindow; Sampler: TUsageSampler);
begin
  inherited Create(AParent);
  FWindow := Window;
  FSampler := Sampler;
  FList := TListView.Create(Self);
  FList.MultiSelect := True;
  FList.SortOnHeaderClick := True;
  FList.OnCompare := @CompareRows;
  FList.OnColumnClick := @ColumnClicked;
  FList.OnContextMenu := @ContextMenuWanted;
  FList.OnKeyDown := @ListKey;
  FList.OnChange := @ListChanged;
  SetColumns(DefaultProcessColumns);
  FShowAllUsers := TCheckBox.Create(Self);
  FShowAllUsers.Text := '&Show processes from all users';
  FShowAllUsers.OnChange := @ShowAllUsersChanged;
  FShowThreads := TCheckBox.Create(Self);
  FShowThreads.Text := 'Show &threads';
  FShowThreads.OnChange := @ShowThreadsChanged;
  FThreads := TThreadsPane.CreatePane(Self, Window);
  FThreads.Visible := False;
  FEndButton := TButton.Create(Self);
  FEndButton.Text := '&End Process';
  FEndButton.OnClick := @EndClicked;
end;

destructor TProcessesPage.Destroy;
var
  Index: LongInt;
begin
  for Index := FList.RowCount - 1 downto 0 do
    RemoveRow(Index);
  FMenu.Free;
  inherited Destroy;
end;

procedure TProcessesPage.Layout;
var
  Width, Height, BarTop, ListHeight: LongInt;
begin
  Width := Unscaled(RectangleWidth(PixelBounds));
  Height := Unscaled(RectangleHeight(PixelBounds));
  BarTop := Height - Margin - ButtonHeight;
  ListHeight := BarTop - 2 * Margin;
  if FThreads.Visible then
  begin
    ListHeight := ListHeight * 3 div 5;
    FThreads.AssignBounds(Margin, Margin + ListHeight + Margin, Width - 2 * Margin, BarTop - 3 * Margin - ListHeight);
  end;
  FList.AssignBounds(Margin, Margin, Width - 2 * Margin, ListHeight);
  FShowAllUsers.AssignBounds(Margin, BarTop + 3, CheckBoxWidth, ButtonHeight - 6);
  FShowThreads.AssignBounds(Margin + CheckBoxWidth + 8, BarTop + 3, ThreadsCheckBoxWidth, ButtonHeight - 6);
  FEndButton.AssignBounds(Width - Margin - ButtonWidth, BarTop, ButtonWidth, ButtonHeight);
  inherited Layout;
end;

procedure TProcessesPage.SetColumns(const Columns: TProcessColumns);
var
  Index: LongInt;
  Sorted: LongInt;
  Ascending: Boolean;
begin
  Sorted := -1;
  Ascending := FList.SortAscending;
  if (FList.SortColumn >= 0) and (FList.SortColumn <= High(FColumns)) then
    Sorted := Ord(FColumns[FList.SortColumn]);
  while FList.ColumnCount > 0 do
    FList.DeleteColumn(FList.ColumnCount - 1);
  FColumns := ProcessColumnsFromNames(ProcessColumnsToNames(Columns));
  for Index := 0 to High(FColumns) do
    FList.AddColumn(ProcessColumnCaptions[FColumns[Index]], ProcessColumnWidths[FColumns[Index]]);
  for Index := 0 to FList.RowCount - 1 do
    ShowCells(Index);
  if Sorted >= 0 then
    SortBy(Sorted, Ascending);
end;

function TProcessesPage.RowOf(Index: LongInt): PProcessRow;
begin
  Result := PProcessRow(FList.Items[Index].Data);
end;

function TProcessesPage.RowIndexOf(ProcessId: QWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to FList.RowCount - 1 do
    if RowOf(Index)^.ProcessId = ProcessId then
      Exit(Index);
  Result := -1;
end;

{ Whether the sampler's process Index belongs in the list. }
function TProcessesPage.IsListed(Index: LongInt): Boolean;
var
  Details: PProcessDetails;
begin
  Details := FSampler.Processes[Index];
  Result := FShowAllUsers.Checked or (Details^.RealUserId = CurrentUserId) or
    (Details^.EffectiveUserId = CurrentUserId);
end;

function TProcessesPage.GroupNameOf(Id: LongWord): string;
var
  Index: LongInt;
begin
  if Id = 0 then
    Exit('-');
  for Index := 0 to High(FGroups) do
    if FGroups[Index].Id = Id then
      Exit(StrPas(@FGroups[Index].Name[0]));
  Result := IntToStr(Id);
end;

function CoreTypeOf(const Topology: TProcessorTopologyArray; Processor: LongInt): LongWord;
var
  Index: LongInt;
begin
  Result := ProcessorCoreTypeUnknown;
  for Index := 0 to High(Topology) do
    if LongInt(Topology[Index].ProcessorIndex) = Processor then
      Exit(Topology[Index].CoreType);
end;

{ The scheduling columns from each thread's details, read only when
  such a column is shown. }
procedure TProcessesPage.FillScheduling(Row: PProcessRow);
var
  Threads: TThreadSchedulingList;
  Mask: TProcessorMask;
  Index: LongInt;
  Thread: TAbiThreadSchedulingDetails;
begin
  Row^.Qos := -1;
  Row^.MixedQos := False;
  Row^.Policy := SchedulingPolicyNormal;
  Row^.PolicyText := 'Normal';
  Row^.CurrentPriority := Row^.BasePriority;
  Row^.RunningOn := -1;
  Row^.Switches := 0;
  if AnyThreadColumn(FColumns) and (ListThreadScheduling(Row^.ProcessId, Threads) = 0) then
  begin
    for Index := 0 to High(Threads) do
    begin
      Thread := Threads[Index];
      if Row^.Qos < 0 then
        Row^.Qos := Thread.Qos
      else if LongWord(Row^.Qos) <> Thread.Qos then
        Row^.MixedQos := True;
      if (Thread.Policy <> SchedulingPolicyNormal) and (Row^.Policy = SchedulingPolicyNormal) then
      begin
        Row^.Policy := Thread.Policy;
        Row^.PolicyText := PolicyShortText(Thread.Policy, Thread.BasePriority, Thread.Deadline);
      end;
      if Index = 0 then
        Row^.CurrentPriority := Thread.CurrentPriority
      else if Thread.CurrentPriority > Row^.CurrentPriority then
        Row^.CurrentPriority := Thread.CurrentPriority;
      if (Thread.State = ThreadDetailsRunning) or (Row^.RunningOn < 0) then
        Row^.RunningOn := Thread.LastProcessor;
      Row^.Switches := Row^.Switches + Thread.VoluntarySwitches + Thread.InvoluntarySwitches;
    end;
    Row^.CoreType := CoreTypeOf(FSampler.Topology, Row^.RunningOn);
  end;
  Row^.AffinityText := '';
  Row^.AffinityCount := 0;
  if (ProcessColumnPosition(FColumns, ColumnAffinity) >= 0) and (GetProcessAffinity(Row^.ProcessId, Mask) = 0) then
  begin
    Row^.AffinityCount := MaskCount(Mask);
    if Row^.AffinityCount >= LongWord(Length(FSampler.Topology)) then
      Row^.AffinityText := 'all'
    else
      Row^.AffinityText := ProcessorListText(Mask);
  end;
end;

procedure TProcessesPage.FillRow(Index: LongInt; SamplerIndex: LongInt);
var
  Details: PProcessDetails;
  Row: PProcessRow;
begin
  Details := FSampler.Processes[SamplerIndex];
  Row := RowOf(Index);
  Row^.ProcessId := Details^.ProcessId;
  Row^.Name := StrPas(@Details^.Name[0]);
  Row^.UserName := UserName(Details^.EffectiveUserId);
  Row^.ProcessorTenths := FSampler.ProcessorShare(SamplerIndex);
  Row^.PrivateBytes := Details^.PrivateBytes;
  Row^.ThreadCount := Details^.ThreadCount;
  Row^.State := Details^.State;
  Row^.SessionId := Details^.SessionId;
  Row^.Nice := Details^.Nice;
  Row^.PriorityClass := Details^.PriorityClass;
  Row^.BasePriority := Details^.Priority;
  Row^.GroupId := Details^.SchedulingGroupId;
  Row^.GroupName := GroupNameOf(Details^.SchedulingGroupId);
  Row^.ProcessorNanoseconds := Details^.ProcessorNanoseconds;
  Row^.UserNanoseconds := Details^.UserNanoseconds;
  Row^.KernelNanoseconds := Details^.KernelNanoseconds;
  Row^.MayActOn := MayActOn(Details^);
  FillScheduling(Row);
  ShowCells(Index);
end;

procedure TProcessesPage.ShowCells(Index: LongInt);
var
  Row: PProcessRow;
  Position: LongInt;
  Cell: string;
begin
  Row := RowOf(Index);
  for Position := 0 to High(FColumns) do
  begin
    case FColumns[Position] of
      ColumnName: Cell := Row^.Name;
      ColumnProcessId: Cell := IntToStr(Row^.ProcessId);
      ColumnUser: Cell := Row^.UserName;
      ColumnProcessor: Cell := FormatPercent(Row^.ProcessorTenths);
      ColumnMemory: Cell := FormatBytes(Row^.PrivateBytes);
      ColumnThreads: Cell := IntToStr(Row^.ThreadCount);
      ColumnState:
        if IsNotResponding(Row^.ProcessId) then
          Cell := 'not responding'
        else
          Cell := ProcessStateName(Row^.State);
      ColumnSession: Cell := IntToStr(Row^.SessionId);
      ColumnPriorityClass: Cell := PriorityClassName(Row^.PriorityClass);
      ColumnQos:
        if Row^.Qos < 0 then
          Cell := '-'
        else if Row^.MixedQos then
          Cell := QosName(Row^.Qos) + ', mixed'
        else
          Cell := QosName(Row^.Qos);
      ColumnPolicy: Cell := Row^.PolicyText;
      ColumnBasePriority: Cell := IntToStr(Row^.BasePriority);
      ColumnCurrentPriority: Cell := IntToStr(Row^.CurrentPriority);
      ColumnAffinity: Cell := Row^.AffinityText;
      ColumnGroup: Cell := Row^.GroupName;
      ColumnRunningOn:
        if Row^.RunningOn < 0 then
          Cell := '-'
        else
          Cell := 'CPU ' + IntToStr(Row^.RunningOn);
      ColumnCoreType:
        begin
          Cell := CoreTypeName(Row^.CoreType);
          if Cell = '' then
            Cell := '-';
        end;
      ColumnProcessorTime: Cell := FormatProcessorTime(Row^.ProcessorNanoseconds);
      ColumnUserTime: Cell := FormatProcessorTime(Row^.UserNanoseconds);
      ColumnKernelTime: Cell := FormatProcessorTime(Row^.KernelNanoseconds);
      ColumnSwitches: Cell := IntToStr(Row^.Switches);
    else
      Cell := '';
    end;
    FList.Cells[Index, Position] := Cell;
  end;
end;

procedure TProcessesPage.RemoveRow(Index: LongInt);
begin
  Dispose(RowOf(Index));
  FList.DeleteRow(Index);
end;

procedure TProcessesPage.Update;
var
  Index: LongInt;
  SamplerIndex: LongInt;
  RowIndex: LongInt;
  Found: Boolean;
  Row: PProcessRow;
begin
  if ProcessColumnPosition(FColumns, ColumnGroup) >= 0 then
    FGroups := ListSchedulingGroups;
  { The rows of processes that ended, or are no longer to be listed. }
  for Index := FList.RowCount - 1 downto 0 do
  begin
    Found := False;
    for SamplerIndex := 0 to FSampler.ProcessCount - 1 do
      if (FSampler.Processes[SamplerIndex]^.ProcessId = RowOf(Index)^.ProcessId) and IsListed(SamplerIndex) then
        Found := True;
    if not Found then
      RemoveRow(Index);
  end;
  for SamplerIndex := 0 to FSampler.ProcessCount - 1 do
  begin
    if not IsListed(SamplerIndex) then
      Continue;
    RowIndex := RowIndexOf(FSampler.Processes[SamplerIndex]^.ProcessId);
    if RowIndex < 0 then
    begin
      RowIndex := FList.AddRow(['']);
      New(Row);
      FList.Items[RowIndex].Data := Row;
    end;
    FillRow(RowIndex, SamplerIndex);
  end;
  SortRows;
  TellTopRows;
  UpdateThreads;
end;

procedure TProcessesPage.UpdateThreads;
var
  Row: PProcessRow;
begin
  if not FThreads.Visible then
    Exit;
  Row := FocusedRow;
  if Row = nil then
    FThreads.ShowProcess(MakeTarget(0, ''), False, FSampler.Topology)
  else
    FThreads.ShowProcess(MakeTarget(Row^.ProcessId, Row^.Name), Row^.MayActOn, FSampler.Topology);
end;

procedure TProcessesPage.SortRows;
begin
  if FList.SortColumn >= 0 then
    FList.SortByColumn(FList.SortColumn, FList.SortAscending);
end;

procedure TProcessesPage.SortBy(Column: LongInt; Ascending: Boolean);
var
  Position: LongInt;
begin
  if (Column < Ord(Low(TProcessColumn))) or (Column > Ord(High(TProcessColumn))) then
    Exit;
  Position := ProcessColumnPosition(FColumns, TProcessColumn(Column));
  if Position >= 0 then
    FList.SortByColumn(Position, Ascending);
end;

{ "process PID NAME CPU MEMORY" and where its row is, for the first
  rows: what a test looks for. }
procedure TProcessesPage.TellTopRows;
var
  Index: LongInt;
  Row: PProcessRow;
  Cell: TRectangle;
begin
  { The tab's page is what is shown or hidden. }
  if not Parent.Visible then
    Exit;
  for Index := 0 to FList.RowCount - 1 do
  begin
    if Index >= ToldRows then
      Break;
    Row := RowOf(Index);
    Say(Format('process %d %s %d %d', [Row^.ProcessId, Row^.Name, (Row^.ProcessorTenths + 5) div 10,
      Row^.PrivateBytes div 1024]));
    Cell := FList.ItemBounds(Index);
    SayPlace('row-' + IntToStr(Row^.ProcessId), FWindow, FList.PixelBounds.Left + Cell.Left + Scaled(30),
      FList.PixelBounds.Top + (Cell.Top + Cell.Bottom) div 2);
  end;
end;

function CompareNumbers(A, B: QWord): LongInt;
begin
  Result := Ord(A > B) - Ord(A < B);
end;

function TProcessesPage.CompareRows(Sender: TListView; First, Second: TListItem; Column: LongInt): LongInt;
var
  A: PProcessRow;
  B: PProcessRow;
begin
  A := PProcessRow(First.Data);
  B := PProcessRow(Second.Data);
  Result := 0;
  if (Column >= 0) and (Column <= High(FColumns)) then
    case FColumns[Column] of
      ColumnName: Result := CompareText(A^.Name, B^.Name);
      ColumnUser: Result := CompareText(A^.UserName, B^.UserName);
      ColumnProcessor: Result := LongInt(A^.ProcessorTenths) - LongInt(B^.ProcessorTenths);
      ColumnMemory: Result := CompareNumbers(A^.PrivateBytes, B^.PrivateBytes);
      ColumnThreads: Result := LongInt(A^.ThreadCount) - LongInt(B^.ThreadCount);
      ColumnState: Result := LongInt(A^.State) - LongInt(B^.State);
      ColumnSession: Result := CompareNumbers(A^.SessionId, B^.SessionId);
      ColumnPriorityClass: Result := LongInt(A^.PriorityClass) - LongInt(B^.PriorityClass);
      ColumnQos: Result := A^.Qos - B^.Qos;
      ColumnPolicy: Result := LongInt(A^.Policy) - LongInt(B^.Policy);
      ColumnBasePriority: Result := LongInt(A^.BasePriority) - LongInt(B^.BasePriority);
      ColumnCurrentPriority: Result := LongInt(A^.CurrentPriority) - LongInt(B^.CurrentPriority);
      ColumnAffinity: Result := LongInt(A^.AffinityCount) - LongInt(B^.AffinityCount);
      ColumnGroup: Result := CompareText(A^.GroupName, B^.GroupName);
      ColumnRunningOn: Result := A^.RunningOn - B^.RunningOn;
      ColumnCoreType: Result := LongInt(A^.CoreType) - LongInt(B^.CoreType);
      ColumnProcessorTime: Result := CompareNumbers(A^.ProcessorNanoseconds, B^.ProcessorNanoseconds);
      ColumnUserTime: Result := CompareNumbers(A^.UserNanoseconds, B^.UserNanoseconds);
      ColumnKernelTime: Result := CompareNumbers(A^.KernelNanoseconds, B^.KernelNanoseconds);
      ColumnSwitches: Result := CompareNumbers(A^.Switches, B^.Switches);
    end;
  { Equal rows keep an order (by id), so the list does not shuffle them
    at every look. }
  if Result = 0 then
    Result := CompareNumbers(A^.ProcessId, B^.ProcessId);
end;

procedure TProcessesPage.ColumnClicked(Sender: TListView; Column: LongInt);
const
  Directions: array[Boolean] of string = ('descending', 'ascending');
var
  Id: LongInt;
begin
  Id := FList.SortColumn;
  if (Id >= 0) and (Id <= High(FColumns)) then
    Id := Ord(FColumns[Id]);
  Say('sort ' + IntToStr(Id) + ' ' + Directions[FList.SortAscending]);
  if Assigned(FOnSortChanged) then
    FOnSortChanged(Id, FList.SortAscending);
end;

procedure TProcessesPage.ShowAllUsersChanged(Sender: TControl);
const
  OnOff: array[Boolean] of string = ('off', 'on');
begin
  Say('all-users ' + OnOff[FShowAllUsers.Checked]);
  Update;
end;

function TProcessesPage.GetShowThreads: Boolean;
begin
  Result := FShowThreads.Checked;
end;

procedure TProcessesPage.SetShowThreads(Value: Boolean);
begin
  FShowThreads.Checked := Value;
  FThreads.Visible := Value;
  Layout;
  UpdateThreads;
end;

procedure TProcessesPage.ShowThreadsChanged(Sender: TControl);
const
  OnOff: array[Boolean] of string = ('off', 'on');
begin
  FThreads.Visible := FShowThreads.Checked;
  Layout;
  Invalidate;
  UpdateThreads;
  Say('show-threads ' + OnOff[FShowThreads.Checked]);
  if Assigned(FOnShowThreadsChanged) then
    FOnShowThreadsChanged(Self);
end;

procedure TProcessesPage.ListChanged(Sender: TControl);
begin
  UpdateThreads;
end;

function TProcessesPage.FocusedRow: PProcessRow;
begin
  if (FList.ItemIndex >= 0) and (FList.ItemIndex < FList.RowCount) then
    Result := RowOf(FList.ItemIndex)
  else
    Result := nil;
end;

function TProcessesPage.SelectedTargets(OnlyAllowed: Boolean): TProcessTargets;
var
  Index: LongInt;
  Count: LongInt;
  Row: PProcessRow;
begin
  Result := nil;
  Count := 0;
  for Index := 0 to FList.RowCount - 1 do
  begin
    if not FList.Selected[Index] then
      Continue;
    Row := RowOf(Index);
    if OnlyAllowed and not Row^.MayActOn then
      Continue;
    SetLength(Result, Count + 1);
    Result[Count].ProcessId := Row^.ProcessId;
    Result[Count].Name := Row^.Name;
    Inc(Count);
  end;
end;

procedure TProcessesPage.EndClicked(Sender: TControl);
begin
  AskToEnd(FWindow, SelectedTargets(False));
end;

procedure TProcessesPage.ListKey(Sender: TControl; Code, Character, Modifiers: LongWord; var Handled: Boolean);
begin
  if Code = KeyDelete then
  begin
    AskToEnd(FWindow, SelectedTargets(False));
    Handled := True;
  end;
end;

procedure TProcessesPage.BuildMenu;
var
  Index: LongInt;
  AnySelected: Boolean;
  AnyAllowed: Boolean;
  AnyStopped: Boolean;
  AnyRunning: Boolean;
  Chosen: PProcessRow;
  Item: TMenuItem;
  Submenu: TMenuItem;
  Row: PProcessRow;
  Level: LongWord;
begin
  AnySelected := False;
  AnyAllowed := False;
  AnyStopped := False;
  AnyRunning := False;
  Chosen := FocusedRow;
  for Index := 0 to FList.RowCount - 1 do
    if FList.Selected[Index] then
    begin
      Row := RowOf(Index);
      AnySelected := True;
      AnyAllowed := AnyAllowed or Row^.MayActOn;
      AnyStopped := AnyStopped or (Row^.State = ProcessStateStopped);
      AnyRunning := AnyRunning or (Row^.State <> ProcessStateStopped);
    end;
  FMenu.Free;
  FMenu := TMenuItem.Create('');
  Item := FMenu.Add('&End', @MenuChosen, 'Del');
  Item.Tag := ActionEnd;
  Item.Enabled := AnyAllowed;
  Item := FMenu.Add('End &now...', @MenuChosen);
  Item.Tag := ActionEndNow;
  Item.Enabled := AnyAllowed;
  FMenu.AddSeparator;
  Item := FMenu.Add('&Stop', @MenuChosen);
  Item.Tag := ActionStop;
  Item.Enabled := AnyAllowed and AnyRunning;
  Item := FMenu.Add('&Continue', @MenuChosen);
  Item.Tag := ActionContinue;
  Item.Enabled := AnyAllowed and AnyStopped;
  FMenu.AddSeparator;
  Submenu := FMenu.Add('&Priority');
  Submenu.Enabled := AnyAllowed;
  for Index := 0 to High(PriorityNiceValues) do
  begin
    Item := Submenu.Add(PriorityCaptions[Index], @MenuChosen);
    Item.Tag := ActionPriority + Index;
    Item.Checked := (Chosen <> nil) and (PriorityNiceValues[Index] = Chosen^.Nice);
  end;
  Submenu := FMenu.Add('Priority c&lass');
  Submenu.Enabled := AnyAllowed;
  for Level := PriorityClassIdle to PriorityClassSystem do
  begin
    Item := Submenu.Add(PriorityClassCaptions[Level], @MenuChosen);
    Item.Tag := ActionPriorityClass + LongInt(Level);
    Item.Checked := (Chosen <> nil) and (Chosen^.PriorityClass = Level);
  end;
  Submenu := FMenu.Add('&Quality of service');
  Submenu.Enabled := AnyAllowed;
  for Level := ThreadQosInteractive to ThreadQosMaintenance do
  begin
    Item := Submenu.Add(QosCaptions[Level], @MenuChosen);
    Item.Tag := ActionQos + LongInt(Level);
    Item.Checked := (Chosen <> nil) and (Chosen^.Qos = LongInt(Level)) and not Chosen^.MixedQos;
  end;
  Item := FMenu.Add('Set &affinity...', @MenuChosen);
  Item.Tag := ActionAffinity;
  Item.Enabled := (Chosen <> nil) and Chosen^.MayActOn;
  Item := FMenu.Add('Real-&time policy...', @MenuChosen);
  Item.Tag := ActionRealTime;
  Item.Enabled := Chosen <> nil;
  Item := FMenu.Add('Move to &group...', @MenuChosen);
  Item.Tag := ActionMoveToGroup;
  Item.Enabled := Chosen <> nil;
  FMenu.AddSeparator;
  Item := FMenu.Add('P&roperties', @MenuChosen);
  Item.Tag := ActionProperties;
  Item.Enabled := Chosen <> nil;
  if not AnySelected then
    for Index := 0 to FMenu.Count - 1 do
      FMenu[Index].Enabled := False;
end;

procedure TProcessesPage.ContextMenuWanted(Sender: TControl; X, Y: LongInt; FromKeyboard: Boolean);
const
  PlaceNames: array[1..8] of string = ('menu-end', 'menu-end-now', 'menu-stop', 'menu-continue',
    'menu-properties', 'menu-affinity', 'menu-realtime', 'menu-group');
var
  Shown: TMenuList;
  MenuWindow: TWindow;
  Index: LongInt;
  Left: LongInt;
  Top: LongInt;
begin
  BuildMenu;
  Left := FWindow.ScreenLeft + Unscaled(FList.PixelBounds.Left + X);
  Top := FWindow.ScreenTop + Unscaled(FList.PixelBounds.Top + Y);
  Shown := ShowPopupMenu(FWindow, FMenu, Left, Top);
  Say('context-menu');
  MenuWindow := TWindow(Shown.Host.OwnerWindow);
  for Index := 0 to FMenu.Count - 1 do
    if (FMenu[Index].Tag >= Low(PlaceNames)) and (FMenu[Index].Tag <= High(PlaceNames)) then
      SayPlace(PlaceNames[FMenu[Index].Tag], MenuWindow, Scaled(40),
        Scaled(PopupMenuItemTop(FMenu, Index) + Theme.MenuItemHeight div 2));
end;

procedure TProcessesPage.MenuChosen(Item: TMenuItem);
var
  Details: TProcessDetails;
  Chosen: PProcessRow;
begin
  Chosen := FocusedRow;
  case Item.Tag of
    ActionEnd: AskToEnd(FWindow, SelectedTargets(False));
    ActionEndNow: EndNow(FWindow, SelectedTargets(False));
    ActionStop: StopTargets(FWindow, SelectedTargets(False));
    ActionContinue: ContinueTargets(FWindow, SelectedTargets(False));
    ActionProperties:
      if (Chosen <> nil) and GetProcessDetails(Chosen^.ProcessId, Details) then
        ShowProcessProperties(FWindow, Details);
    ActionAffinity:
      if Chosen <> nil then
        SetTargetAffinity(FWindow, MakeTarget(Chosen^.ProcessId, Chosen^.Name));
    ActionRealTime:
      if Chosen <> nil then
        SetTargetRealTime(FWindow, MakeTarget(Chosen^.ProcessId, Chosen^.Name), AllThreadsOfProcess);
    ActionMoveToGroup:
      if Chosen <> nil then
        MoveTargetToGroup(FWindow, MakeTarget(Chosen^.ProcessId, Chosen^.Name), Chosen^.GroupId);
  else
    if (Item.Tag >= ActionPriority) and (Item.Tag <= ActionPriority + High(PriorityNiceValues)) then
      SetTargetsPriority(FWindow, SelectedTargets(False), PriorityNiceValues[Item.Tag - ActionPriority])
    else if (Item.Tag >= ActionPriorityClass) and (Item.Tag <= ActionPriorityClass + PriorityClassSystem) then
      SetTargetsPriorityClass(FWindow, SelectedTargets(False), LongWord(Item.Tag - ActionPriorityClass))
    else if (Item.Tag >= ActionQos) and (Item.Tag <= ActionQos + ThreadQosMaintenance) then
      SetTargetsQos(FWindow, SelectedTargets(False), AllThreadsOfProcess, LongWord(Item.Tag - ActionQos));
  end;
end;

procedure TProcessesPage.TellPlaces;
var
  Position: LongInt;
  Left: LongInt;
  Column: TProcessColumn;
begin
  SayControlPlace('end-process', FWindow, FEndButton);
  SayControlPlace('all-users', FWindow, FShowAllUsers);
  SayControlPlace('show-threads', FWindow, FShowThreads);
  { The middle of each shown column's header ("cpu-header",
    "name-header", "affinity-header"...). }
  Left := 0;
  for Position := 0 to High(FColumns) do
  begin
    Column := FColumns[Position];
    SayPlace(ProcessColumnNames[Column] + '-header', FWindow, FList.PixelBounds.Left + 2 +
      Scaled(Left + FList.ColumnWidth(Position) div 2), FList.PixelBounds.Top + FList.HeaderMiddle);
    Left := Left + FList.ColumnWidth(Position);
  end;
  if FThreads.Visible then
    SayControlPlace('threads-pane', FWindow, FThreads);
end;

end.
