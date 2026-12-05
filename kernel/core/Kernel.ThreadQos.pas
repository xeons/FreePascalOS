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
  A thread's quality of service: what kind of work it does, which the
  scheduler maps onto its priority within its process's class, the kind
  of core it wants on hybrid processors, how fast its processor's clock
  should run and how much its timers may be delayed to run with others.
  Pure: checked on the host (tools/SchedulerPolicyTest).

    Interactive   what the user sees and touches now: input, drawing a
                  frame, playing sound. +2 levels, fast cores, the whole
                  clock range, no timer slack.
    Responsive    work the user asked for and waits on. +1, fast cores,
                  20 us of slack.
    Default       everything else. +0, any core, 50 us.
    Utility       long work whose end the user expects, not at once
                  (downloads, indexing a folder they opened). -1, any
                  core, 1 ms.
    Background    work nobody waits for (a hidden page, a sync). -2,
                  efficient cores, 10 ms.
    Maintenance   housekeeping that may wait for an idle machine. -3,
                  efficient cores, 50 ms.

  The raises (Interactive, Responsive) are given only to processes of
  the Interactive class and above, or root's: an ordinary program may
  mark its threads interactive for the core and clock it wants, but not
  climb over other programs. Never out of the variable class.
}
unit Kernel.ThreadQos;

{$mode objfpc}

interface

const
  QosInteractive = 0;
  QosResponsive = 1;
  QosDefault = 2;
  QosUtility = 3;
  QosBackground = 4;
  QosMaintenance = 5;
  HighestQos = QosMaintenance;

{ Levels added to the thread's base priority (MayRaise: its process may
  be raised, see above). }
function QosPriorityOffset(Qos: LongWord; MayRaise: Boolean): LongInt;
{ Kernel.PlacementPolicy's CorePreference* the level asks for. }
function QosCorePreference(Qos: LongWord): LongWord;
{ Whether the level asks for the whole clock range. }
function QosIsUrgent(Qos: LongWord): Boolean;
{ How long the thread's timers may be delayed to expire with others. }
function QosTimerSlackNanoseconds(Qos: LongWord): QWord;

implementation

uses
  Kernel.PlacementPolicy;

const
  Offsets: array[0..HighestQos] of LongInt = (2, 1, 0, -1, -2, -3);
  Slacks: array[0..HighestQos] of QWord = (0, 20000, 50000, 1000000, 10000000, 50000000);

function QosPriorityOffset(Qos: LongWord; MayRaise: Boolean): LongInt;
begin
  if Qos > HighestQos then
    Qos := QosDefault;
  Result := Offsets[Qos];
  if (Result > 0) and not MayRaise then
    Result := 0;
end;

function QosCorePreference(Qos: LongWord): LongWord;
begin
  case Qos of
    QosInteractive, QosResponsive: Result := CorePreferencePerformance;
    QosBackground, QosMaintenance: Result := CorePreferenceEfficient;
  else
    Result := CorePreferenceAny;
  end;
end;

function QosIsUrgent(Qos: LongWord): Boolean;
begin
  Result := Qos = QosInteractive;
end;

function QosTimerSlackNanoseconds(Qos: LongWord): QWord;
begin
  if Qos > HighestQos then
    Qos := QosDefault;
  Result := Slacks[Qos];
end;

end.
