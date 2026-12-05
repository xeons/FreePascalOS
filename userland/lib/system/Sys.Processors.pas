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
  The processors: their layout (packages, cores, SMT siblings, caches,
  memory nodes, fast and efficient cores), every processor's times, and
  the processors a process may run on as a set as wide as the kernel's
  (CallGetAffinitySet; Sys.Kernel's KernelGetAffinity gives only the
  first 63).
}
unit Sys.Processors;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

type
  { Bit N of byte N div 8: processor N. }
  TProcessorMask = array[0..AbiMaximumProcessors div 8 - 1] of Byte;
  TProcessorTopologyArray = array of TAbiProcessorTopology;
  TNumaNodeArray = array of TAbiNumaNode;
  TProcessorUsageArray = array of TAbiProcessorUsage;

procedure ClearProcessorMask(out Mask: TProcessorMask);
procedure IncludeInMask(var Mask: TProcessorMask; Processor: LongWord);
function MaskHas(const Mask: TProcessorMask; Processor: LongWord): Boolean;
function MaskCount(const Mask: TProcessorMask): LongWord;
function MaskIsEmpty(const Mask: TProcessorMask): Boolean;

{ The processors ProcessId (0: this process) may run on; 0 or minus an
  Abi error. }
function GetProcessAffinity(ProcessId: QWord; out Mask: TProcessorMask): Int64;
function SetProcessAffinity(ProcessId: QWord; const Mask: TProcessorMask): Int64;

{ Every processor's place, the memory nodes, every processor's times
  (empty on failure). }
function GetProcessorTopology: TProcessorTopologyArray;
function GetNumaNodes: TNumaNodeArray;
function GetProcessorUsages: TProcessorUsageArray;
{ Takes processor Index out of scheduling, or puts it back (root). 0 or
  minus an Abi error. }
function SetProcessorOnline(Index: LongWord; Online: Boolean): Int64;

{ The power profile (PowerProfile*), or minus an Abi error; setting it
  is for root. Names: "performance", "balanced", "power-saver". }
function GetPowerProfile: Int64;
function SetPowerProfile(Profile: LongWord): Int64;
function PowerProfileName(Profile: LongWord): string;
function ParsePowerProfile(const Name: string; out Profile: LongWord): Boolean;

implementation

procedure ClearProcessorMask(out Mask: TProcessorMask);
begin
  FillChar(Mask, SizeOf(Mask), 0);
end;

procedure IncludeInMask(var Mask: TProcessorMask; Processor: LongWord);
begin
  if Processor < AbiMaximumProcessors then
    Mask[Processor shr 3] := Mask[Processor shr 3] or (1 shl (Processor and 7));
end;

function MaskHas(const Mask: TProcessorMask; Processor: LongWord): Boolean;
begin
  Result := (Processor < AbiMaximumProcessors) and ((Mask[Processor shr 3] and (1 shl (Processor and 7))) <> 0);
end;

function MaskCount(const Mask: TProcessorMask): LongWord;
var
  Processor: LongWord;
begin
  Result := 0;
  for Processor := 0 to AbiMaximumProcessors - 1 do
    if MaskHas(Mask, Processor) then
      Inc(Result);
end;

function MaskIsEmpty(const Mask: TProcessorMask): Boolean;
begin
  Result := MaskCount(Mask) = 0;
end;

function GetProcessAffinity(ProcessId: QWord; out Mask: TProcessorMask): Int64;
begin
  ClearProcessorMask(Mask);
  Result := SystemCall(CallGetAffinitySet, ProcessId, QWord(@Mask), SizeOf(Mask), 0, 0, 0);
  if Result > 0 then
    Result := 0;
end;

function SetProcessAffinity(ProcessId: QWord; const Mask: TProcessorMask): Int64;
begin
  Result := SystemCall(CallSetAffinitySet, ProcessId, QWord(@Mask), SizeOf(Mask), 0, 0, 0);
  if Result > 0 then
    Result := 0;
end;

function GetProcessorTopology: TProcessorTopologyArray;
var
  Count: Int64;
begin
  SetLength(Result, AbiMaximumProcessors);
  Count := SystemCall(CallGetProcessorTopology, QWord(@Result[0]), AbiMaximumProcessors, 0, 0, 0, 0);
  if Count < 0 then
    Count := 0;
  if Count > AbiMaximumProcessors then
    Count := AbiMaximumProcessors;
  SetLength(Result, Count);
end;

function GetNumaNodes: TNumaNodeArray;
var
  Count: Int64;
begin
  SetLength(Result, AbiMaximumNumaNodes);
  Count := SystemCall(CallGetNumaNodes, QWord(@Result[0]), AbiMaximumNumaNodes, 0, 0, 0, 0);
  if Count < 0 then
    Count := 0;
  if Count > AbiMaximumNumaNodes then
    Count := AbiMaximumNumaNodes;
  SetLength(Result, Count);
end;

function SetProcessorOnline(Index: LongWord; Online: Boolean): Int64;
begin
  Result := SystemCall(CallSetProcessorOnline, Index, Ord(Online), 0, 0, 0, 0);
end;

function GetPowerProfile: Int64;
begin
  Result := SystemCall(CallGetPowerProfile, 0, 0, 0, 0, 0, 0);
end;

function SetPowerProfile(Profile: LongWord): Int64;
begin
  Result := SystemCall(CallSetPowerProfile, Profile, 0, 0, 0, 0, 0);
end;

function PowerProfileName(Profile: LongWord): string;
begin
  case Profile of
    PowerProfilePerformance: Result := 'performance';
    PowerProfilePowerSaver: Result := 'power-saver';
  else
    Result := 'balanced';
  end;
end;

function ParsePowerProfile(const Name: string; out Profile: LongWord): Boolean;
begin
  Result := True;
  if Name = 'performance' then
    Profile := PowerProfilePerformance
  else if Name = 'balanced' then
    Profile := PowerProfileBalanced
  else if (Name = 'power-saver') or (Name = 'powersaver') then
    Profile := PowerProfilePowerSaver
  else
  begin
    Profile := PowerProfileBalanced;
    Result := False;
  end;
end;

function GetProcessorUsages: TProcessorUsageArray;
var
  Count: Int64;
begin
  SetLength(Result, AbiMaximumProcessors);
  Count := SystemCall(CallListProcessorUsage, QWord(@Result[0]), AbiMaximumProcessors, 0, 0, 0, 0);
  if Count < 0 then
    Count := 0;
  if Count > AbiMaximumProcessors then
    Count := AbiMaximumProcessors;
  SetLength(Result, Count);
end;

end.
