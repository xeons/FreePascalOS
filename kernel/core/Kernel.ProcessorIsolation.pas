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
  Processor isolation: processors kept for the threads that ask for
  them, as Linux's isolcpus and nohz_full.

  The kernel option isolcpus=LIST (such as "2-3") names them (never the
  boot processor). On an isolated processor:

    * only threads whose affinity names it run - a thread with the
      default affinity (every processor) never goes there
      (Kernel.ReadyQueues.ThreadMayRunOn), so a program pinned there
      with taskset has it to itself;
    * no device interrupt is sent there (Io.InterruptRouting);
    * a thread running alone keeps its tick deferred ten times as long
      as elsewhere (Kernel.Clock: a residual tick every 10 s instead of
      every second).
}
unit Kernel.ProcessorIsolation;

{$mode objfpc}

interface

uses
  Kernel.ProcessorSets;

{ Reads isolcpus=; before the other processors start. }
procedure InitializeProcessorIsolation;
function ProcessorIsIsolated(Index: LongWord): Boolean;
function IsolatedProcessorSet: TProcessorSet;
{ Whether a thread with Affinity may run on isolated processor Index:
  only if it names it and is not the default (every processor). }
function AffinityAllowsIsolated(const Affinity: TProcessorSet; Index: LongWord): Boolean;

implementation

uses
  Kernel.Options;

var
  Isolated: TProcessorSet;
  AnyIsolated: Boolean = False;

procedure InitializeProcessorIsolation;
var
  Value: array[0..127] of Char;
begin
  Isolated := EmptyProcessorSet;
  if not GetKernelOptionValue('isolcpus', @Value[0], SizeOf(Value)) then
    Exit;
  if not ParseProcessorList(@Value[0], Isolated) then
  begin
    Isolated := EmptyProcessorSet;
    Exit;
  end;
  { The boot processor stays everyone's. }
  ExcludeProcessor(Isolated, 0);
  AnyIsolated := not ProcessorSetIsEmpty(Isolated);
end;

function ProcessorIsIsolated(Index: LongWord): Boolean;
begin
  Result := AnyIsolated and ProcessorSetHas(Isolated, Index);
end;

function IsolatedProcessorSet: TProcessorSet;
begin
  Result := Isolated;
end;

function AffinityAllowsIsolated(const Affinity: TProcessorSet; Index: LongWord): Boolean;
begin
  Result := ProcessorSetHas(Affinity, Index) and not ProcessorSetIsFull(Affinity);
end;

end.
