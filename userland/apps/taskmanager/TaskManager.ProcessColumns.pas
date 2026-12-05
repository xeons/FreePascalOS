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
  The columns the Processes tab can show: the ones it always offered
  (name, id, user, CPU, memory, threads, state, session) and, chosen in
  View > Select Columns, how each process is scheduled - its priority
  class, quality of service, scheduling policy, base and current
  priority, affinity, scheduling group, the processor it runs on and
  that processor's kind of core, its processor time (all, in the
  program, in the kernel) and its context switches.

  Each column has a short name for the settings (TaskManager/Columns,
  a list), a caption, a width, and says whether it needs each thread's
  scheduling (CallListThreadScheduling, read only while such a column
  is shown). The ids of the first eight are the column numbers the
  settings kept before (TaskManager/SortColumn).
}
unit TaskManager.ProcessColumns;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TProcessColumn = (ColumnName, ColumnProcessId, ColumnUser, ColumnProcessor, ColumnMemory, ColumnThreads,
    ColumnState, ColumnSession, ColumnPriorityClass, ColumnQos, ColumnPolicy, ColumnBasePriority,
    ColumnCurrentPriority, ColumnAffinity, ColumnGroup, ColumnRunningOn, ColumnCoreType, ColumnProcessorTime,
    ColumnUserTime, ColumnKernelTime, ColumnSwitches);
  TProcessColumns = array of TProcessColumn;

const
  ProcessColumnNames: array[TProcessColumn] of string = ('name', 'pid', 'user', 'cpu', 'memory', 'threads',
    'state', 'session', 'class', 'qos', 'policy', 'base-priority', 'priority', 'affinity', 'group', 'running-on',
    'core-type', 'cpu-time', 'user-time', 'kernel-time', 'switches');
  ProcessColumnCaptions: array[TProcessColumn] of string = ('Name', 'PID', 'User', 'CPU', 'Memory', 'Threads',
    'State', 'Session', 'Priority class', 'QoS', 'Policy', 'Base priority', 'Priority', 'Affinity', 'Group',
    'Processor', 'Core', 'CPU time', 'User time', 'Kernel time', 'Switches');
  ProcessColumnWidths: array[TProcessColumn] of LongInt = (120, 50, 70, 56, 80, 62, 100, 60, 90, 84, 90, 80, 62,
    70, 90, 70, 70, 76, 76, 76, 70);
  { Shown when nothing is remembered. }
  ProcessColumnsAtFirst: array[0..7] of TProcessColumn = (ColumnName, ColumnProcessId, ColumnUser,
    ColumnProcessor, ColumnMemory, ColumnThreads, ColumnState, ColumnSession);
  { Columns that need every thread's scheduling details. }
  ThreadColumns = [ColumnQos, ColumnPolicy, ColumnCurrentPriority, ColumnRunningOn, ColumnCoreType, ColumnSwitches];

function DefaultProcessColumns: TProcessColumns;
{ The columns named in Names (unknown names left out, Name always
  first); the default when none is known. }
function ProcessColumnsFromNames(const Names: TStringArray): TProcessColumns;
function ProcessColumnsToNames(const Columns: TProcessColumns): TStringArray;
function ProcessColumnByName(const Name: string; out Column: TProcessColumn): Boolean;
{ Where Column is among Columns (-1: not shown). }
function ProcessColumnPosition(const Columns: TProcessColumns; Column: TProcessColumn): LongInt;
function AnyThreadColumn(const Columns: TProcessColumns): Boolean;

implementation

function DefaultProcessColumns: TProcessColumns;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(ProcessColumnsAtFirst));
  for Index := 0 to High(ProcessColumnsAtFirst) do
    Result[Index] := ProcessColumnsAtFirst[Index];
end;

function ProcessColumnByName(const Name: string; out Column: TProcessColumn): Boolean;
var
  Candidate: TProcessColumn;
begin
  for Candidate := Low(TProcessColumn) to High(TProcessColumn) do
    if ProcessColumnNames[Candidate] = Name then
    begin
      Column := Candidate;
      Exit(True);
    end;
  Column := ColumnName;
  Result := False;
end;

function ProcessColumnPosition(const Columns: TProcessColumns; Column: TProcessColumn): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Columns) do
    if Columns[Index] = Column then
      Exit(Index);
  Result := -1;
end;

function ProcessColumnsFromNames(const Names: TStringArray): TProcessColumns;
var
  Index: LongInt;
  Column: TProcessColumn;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := ColumnName;
  for Index := 0 to High(Names) do
    if ProcessColumnByName(Trim(Names[Index]), Column) and (ProcessColumnPosition(Result, Column) < 0) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Column;
    end;
  if Length(Result) = 1 then
    Result := DefaultProcessColumns;
end;

function ProcessColumnsToNames(const Columns: TProcessColumns): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Columns));
  for Index := 0 to High(Columns) do
    Result[Index] := ProcessColumnNames[Columns[Index]];
end;

function AnyThreadColumn(const Columns: TProcessColumns): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Columns) do
    if Columns[Index] in ThreadColumns then
      Exit(True);
  Result := False;
end;

end.
