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
  What a process and a thread keep for a debugger (Processes.DebugPorts,
  Processes.DebugEvents): the debug port the process is attached to,
  how many reasons hold its threads, who is reporting an event, and per
  thread where its user registers are while it is in the kernel. Types
  only, so Processes.Process and Processes.Thread can hold them.
}
unit Processes.DebugState;

{$mode objfpc}

interface

uses
  Runtime.LinkedList,
  Kernel.Events;

type
  TProcessDebugState = record
    { The debug port (a PDebugPort, referenced while set) and the link in
      its list of processes. Guarded by the debug lock
      (Processes.DebugPorts). }
    Port: Pointer;
    PortLink: TListEntry;
    { The reasons its threads are held: each pending event counts one.
      While above zero every user thread waits at its next safe point
      (Processes.DebugEvents.HoldThreadForDebugger). }
    HoldCount: LongInt;
    { Signaled while HoldCount is zero. }
    ReleasedEvent: TEvent;
    { A thread is reporting an event: the others wait to report theirs,
      so the process has one event of its threads pending at a time. }
    ReporterBusy: Boolean;
    { Signaled while no thread reports. }
    ReporterFreeEvent: TEvent;
    { CallBreakProcess: the first thread at a safe point reports
      DebugEventBreakRequested. }
    BreakRequested: Boolean;
    { The process's start was told to the port (by its first thread, or
      by the attach); threads that start after report their own. }
    StartReported: Boolean;
  end;

  TThreadDebugState = record
    { Its user registers while it is in the kernel on the way back from
      an interrupt or exception (a PTrapFrame), nil otherwise; system
      calls have TThread.SystemCallFrame. }
    UserFrame: Pointer;
    { It waits where its registers do not change: held for an event,
      suspended or stopped. A debugger may read and change them. }
    IsHeld: Boolean;
    { It told the port it started (or the attach did for it). }
    StartReported: Boolean;
    { It was alerted to come to a safe point and be held: the alert is
      given up there, together with this (both under the debug lock),
      and a system call it cut short runs again. }
    AlertedForHold: Boolean;
  end;

procedure InitializeProcessDebugState(out State: TProcessDebugState);

implementation

procedure InitializeProcessDebugState(out State: TProcessDebugState);
begin
  State.Port := nil;
  InitializeListHead(State.PortLink);
  State.HoldCount := 0;
  InitializeEvent(State.ReleasedEvent, EventKindNotification, True);
  State.ReporterBusy := False;
  InitializeEvent(State.ReporterFreeEvent, EventKindNotification, True);
  State.BreakRequested := False;
  State.StartReported := False;
end;

end.
