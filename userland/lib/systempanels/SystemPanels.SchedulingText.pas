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
  The words for the scheduler's settings, as the Control Panel and the
  task manager show them: policies, quality of service levels, priority
  classes, power profiles and their explanations, clock rates and
  levels, a group's cap and use, and the named groups in tree order
  (each after its parent, with its depth).

  Pure: checked on the host (SystemPanelsTest).
}
unit SystemPanels.SchedulingText;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

const
  NanosecondsPerMillisecond = 1000000;
  NanosecondsPerMicrosecond = 1000;
  DefaultGroupPeriodNanoseconds = 100 * NanosecondsPerMillisecond;

type
  TGroupTreeEntry = record
    { Its place in the array given, and how deep it is (0: at the top). }
    Index: Integer;
    Depth: Integer;
  end;
  TGroupTree = array of TGroupTreeEntry;

{ "Normal", "First in, first out", "Round robin", "Deadline". }
function PolicyName(Policy: LongWord): string;
{ "Normal", "FIFO 24", "RR 20", "Deadline 2/10 ms": a column's short form. }
function PolicyShortText(Policy, Priority: LongWord; const Deadline: TAbiDeadlineParameters): string;
{ "Interactive", "Responsive", "Default", "Utility", "Background",
  "Maintenance". }
function QosName(Qos: LongWord): string;
{ What a level is for, in a sentence. }
function QosExplanation(Qos: LongWord): string;
{ "Idle", "Background", "Normal", "Interactive", "System". }
function PriorityClassName(PriorityClass: LongWord): string;
{ "Performance", "Balanced", "Power saver", and what each does. }
function PowerProfileCaption(Profile: LongWord): string;
function PowerProfileExplanation(Profile: LongWord): string;
{ 2.40 GHz, 800 MHz; '' for 0. }
function MegahertzText(Megahertz: LongWord): string;
{ A level (0 .. PerformanceLevelScale) in percent of the range. }
function LevelPercent(Level: LongWord): LongWord;
function LevelForPercent(Percent: LongWord): LongWord;
{ "20 ms of 100 ms" ('none' without a cap). }
function CapText(QuotaNanoseconds, PeriodNanoseconds: QWord): string;
{ The cap as a share of one processor, in percent (0: none). }
function CapPercent(QuotaNanoseconds, PeriodNanoseconds: QWord): LongWord;
{ Quota for Percent of one processor per Period. }
function QuotaForPercent(Percent: LongWord; PeriodNanoseconds: QWord): QWord;
{ A group's use lately (thousandths of a processor) as "25%" of one
  processor ("250%" for two and a half). }
function GroupUsageText(UsedThousandths: QWord): string;
{ The groups each after its parent (children in the order given), the
  top ones first; a group whose parent is missing counts as at the top. }
function OrderGroupsAsTree(const Groups: array of TAbiSchedulingGroup): TGroupTree;
{ "process 12: not permitted" style: an error code in words for the
  scheduler's refusals (admission, permissions, limits). }
function SchedulingErrorText(Error: LongInt): string;

implementation

uses
  SysUtils;

function PolicyName(Policy: LongWord): string;
begin
  case Policy of
    SchedulingPolicyNormal: Result := 'Normal';
    SchedulingPolicyFirstInFirstOut: Result := 'First in, first out';
    SchedulingPolicyRoundRobin: Result := 'Round robin';
    SchedulingPolicyDeadline: Result := 'Deadline';
  else
    Result := 'Unknown';
  end;
end;

function PolicyShortText(Policy, Priority: LongWord; const Deadline: TAbiDeadlineParameters): string;
begin
  case Policy of
    SchedulingPolicyNormal: Result := 'Normal';
    SchedulingPolicyFirstInFirstOut: Result := 'FIFO ' + IntToStr(Priority);
    SchedulingPolicyRoundRobin: Result := 'RR ' + IntToStr(Priority);
    SchedulingPolicyDeadline:
      Result := Format('Deadline %s/%s ms', [FormatFloat('0.###', Deadline.RuntimeNanoseconds /
        NanosecondsPerMillisecond), FormatFloat('0.###', Deadline.PeriodNanoseconds / NanosecondsPerMillisecond)]);
  else
    Result := '?';
  end;
end;

function QosName(Qos: LongWord): string;
begin
  case Qos of
    ThreadQosInteractive: Result := 'Interactive';
    ThreadQosResponsive: Result := 'Responsive';
    ThreadQosDefault: Result := 'Default';
    ThreadQosUtility: Result := 'Utility';
    ThreadQosBackground: Result := 'Background';
    ThreadQosMaintenance: Result := 'Maintenance';
  else
    Result := 'Unknown';
  end;
end;

function QosExplanation(Qos: LongWord): string;
begin
  case Qos of
    ThreadQosInteractive: Result := 'Input, frames and sound: fast cores, the whole clock range, no timer slack.';
    ThreadQosResponsive: Result := 'Work someone waits for: a little ahead, fast cores.';
    ThreadQosDefault: Result := 'Ordinary work.';
    ThreadQosUtility: Result := 'Long work that is expected to take a while.';
    ThreadQosBackground: Result := 'Work nobody waits for: efficient cores, timers may wait 10 ms.';
    ThreadQosMaintenance: Result := 'Housekeeping: the least priority, timers may wait 50 ms.';
  else
    Result := '';
  end;
end;

function PriorityClassName(PriorityClass: LongWord): string;
begin
  case PriorityClass of
    PriorityClassIdle: Result := 'Idle';
    PriorityClassBackground: Result := 'Background';
    PriorityClassNormal: Result := 'Normal';
    PriorityClassInteractive: Result := 'Interactive';
    PriorityClassSystem: Result := 'System';
  else
    Result := 'Unknown';
  end;
end;

function PowerProfileCaption(Profile: LongWord): string;
begin
  case Profile of
    PowerProfilePerformance: Result := 'Performance';
    PowerProfilePowerSaver: Result := 'Power saver';
  else
    Result := 'Balanced';
  end;
end;

function PowerProfileExplanation(Profile: LongWord): string;
begin
  case Profile of
    PowerProfilePerformance: Result := 'Full speed at the first sign of work; uses more energy.';
    PowerProfilePowerSaver: Result := 'Slower and cooler; saves energy, work takes longer.';
  else
    Result := 'Speed when it is needed, energy saved when it is not.';
  end;
end;

function MegahertzText(Megahertz: LongWord): string;
begin
  if Megahertz = 0 then
    Exit('');
  if Megahertz < 1000 then
    Exit(IntToStr(Megahertz) + ' MHz');
  Result := FormatFloat('0.00', Megahertz / 1000) + ' GHz';
end;

function LevelPercent(Level: LongWord): LongWord;
begin
  if Level > PerformanceLevelScale then
    Level := PerformanceLevelScale;
  Result := (Level * 100 + PerformanceLevelScale div 2) div PerformanceLevelScale;
end;

function LevelForPercent(Percent: LongWord): LongWord;
begin
  if Percent > 100 then
    Percent := 100;
  Result := (Percent * PerformanceLevelScale + 50) div 100;
end;

function MillisecondsText(Nanoseconds: QWord): string;
begin
  Result := FormatFloat('0.###', Nanoseconds / NanosecondsPerMillisecond) + ' ms';
end;

function CapText(QuotaNanoseconds, PeriodNanoseconds: QWord): string;
begin
  if (QuotaNanoseconds = 0) or (PeriodNanoseconds = 0) then
    Exit('none');
  Result := MillisecondsText(QuotaNanoseconds) + ' of ' + MillisecondsText(PeriodNanoseconds);
end;

function CapPercent(QuotaNanoseconds, PeriodNanoseconds: QWord): LongWord;
begin
  if (QuotaNanoseconds = 0) or (PeriodNanoseconds = 0) then
    Exit(0);
  Result := LongWord((QuotaNanoseconds * 100 + PeriodNanoseconds div 2) div PeriodNanoseconds);
end;

function QuotaForPercent(Percent: LongWord; PeriodNanoseconds: QWord): QWord;
begin
  Result := QWord(Percent) * PeriodNanoseconds div 100;
end;

function GroupUsageText(UsedThousandths: QWord): string;
begin
  Result := IntToStr((UsedThousandths + 5) div 10) + '%';
end;

function OrderGroupsAsTree(const Groups: array of TAbiSchedulingGroup): TGroupTree;
var
  Placed: array of Boolean;
  Count: Integer;

  function Exists(Id: LongWord): Boolean;
  var
    Index: Integer;
  begin
    for Index := 0 to High(Groups) do
      if Groups[Index].Id = Id then
        Exit(True);
    Result := False;
  end;

  procedure PlaceChildren(ParentId: LongWord; Depth: Integer);
  var
    Index: Integer;
    IsChild: Boolean;
  begin
    { Eight deep at most in the kernel; the bound guards a cycle. }
    if Depth > 16 then
      Exit;
    for Index := 0 to High(Groups) do
    begin
      if Placed[Index] then
        Continue;
      if ParentId = 0 then
        IsChild := (Groups[Index].ParentId = 0) or not Exists(Groups[Index].ParentId)
      else
        IsChild := Groups[Index].ParentId = ParentId;
      if not IsChild then
        Continue;
      Placed[Index] := True;
      Result[Count].Index := Index;
      Result[Count].Depth := Depth;
      Inc(Count);
      PlaceChildren(Groups[Index].Id, Depth + 1);
    end;
  end;

var
  Index: Integer;
begin
  Result := nil;
  Placed := nil;
  SetLength(Result, Length(Groups));
  SetLength(Placed, Length(Groups));
  for Index := 0 to High(Placed) do
    Placed[Index] := False;
  Count := 0;
  PlaceChildren(0, 0);
  { Whatever a cycle left out, at the top. }
  for Index := 0 to High(Groups) do
    if not Placed[Index] then
    begin
      Result[Count].Index := Index;
      Result[Count].Depth := 0;
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

function SchedulingErrorText(Error: LongInt): string;
begin
  case Error of
    ErrorNone: Result := 'done';
    ErrorNotPermitted: Result := 'not permitted (only an administrator may)';
    ErrorAccessDenied: Result := 'the password is not right';
    ErrorBusy: Result := 'it does not fit in the real-time share (admission control), or is in use';
    ErrorInvalidArgument: Result := 'not a valid value';
    ErrorNotFound: Result := 'it does not exist any more';
    ErrorNoSuchProcess: Result := 'the process has ended';
    ErrorExists: Result := 'a group of that name exists already';
    ErrorTooManyHandles: Result := 'there are too many groups (64 at most)';
    ErrorInterrupted: Result := 'cancelled';
  else
    Result := 'error ' + IntToStr(Error);
  end;
end;

end.
