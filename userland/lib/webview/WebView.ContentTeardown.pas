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
  The end of a content process, off the IPC thread. Freeing its network
  service part waits for its fetch threads, and a fetch that is looking
  a name up, connecting or in a TLS handshake cannot be stopped before
  its timeout; reaping the process waits up to two seconds, twice. On
  the IPC thread either would hold up every other renderer's messages,
  so a thread of its own does both and then hands the end to the GUI
  thread as the IPC thread did.

  The browser may close while a teardown runs: Detach (from the IPC
  thread's destructor) cuts the teardowns loose; one that finishes
  afterwards delivers nothing, and the process manager leaves processes
  still TearingDown to the system (the browser is ending).
}
unit WebView.ContentTeardown;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  WebView.ContentProcess;

type
  TTeardownDelivery = procedure(Item: TContentDelivery) of object;

{ Ends Process on a thread of its own: frees Process.Network, reaps the
  process (ending it by force after two seconds) and then delivers its
  end through Deliver. Process.Ended is set at once. }
procedure StartProcessTeardown(Process: TContentProcess; Deliver: TTeardownDelivery);
{ Teardowns still running no longer deliver (the receiver is going);
  their processes stay TearingDown and are not freed. }
procedure DetachProcessTeardowns;
{ Teardowns started and not yet finished (for tests). }
function RunningProcessTeardowns: Integer;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Processes;

type
  TTeardownThread = class(TThread)
  private
    FProcess: TContentProcess;
    FDeliver: TTeardownDelivery;
  protected
    procedure Execute; override;
  public
    constructor Create(Process: TContentProcess; Deliver: TTeardownDelivery);
  end;

var
  TeardownLock: TRTLCriticalSection;
  Running: TList;

constructor TTeardownThread.Create(Process: TContentProcess; Deliver: TTeardownDelivery);
begin
  FProcess := Process;
  FDeliver := Deliver;
  FreeOnTerminate := True;
  inherited Create(True);
end;

procedure TTeardownThread.Execute;
var
  Code: LongInt;
  Item: TContentDelivery;
begin
  { Its exchanges stop before it goes (their threads send to it). }
  FreeAndNil(FProcess.Network);
  Code := 0;
  if WaitForProgramWithTimeout(FProcess.ProcessHandle, 2000, Code) <> ErrorNone then
  begin
    { It closed its channel but runs on: it is not ours to trust. }
    TerminateProgram(ProcessIdOf(FProcess.ProcessHandle), 137);
    if WaitForProgramWithTimeout(FProcess.ProcessHandle, 2000, Code) <> ErrorNone then
      Code := -1;
  end;
  FProcess.ExitCode := Code;
  EnterCriticalSection(TeardownLock);
  try
    Running.Remove(Self);
    { Detached: the browser is closing and leaves the process (marked
      TearingDown) to the system rather than race this thread for it. }
    if Assigned(FDeliver) then
    begin
      FProcess.TearingDown := False;
      Item := TContentDelivery.Create;
      Item.Process := FProcess;
      FDeliver(Item);
    end;
  finally
    LeaveCriticalSection(TeardownLock);
  end;
end;

procedure StartProcessTeardown(Process: TContentProcess; Deliver: TTeardownDelivery);
var
  Thread: TTeardownThread;
begin
  Process.Ended := True;
  Process.TearingDown := True;
  Thread := TTeardownThread.Create(Process, Deliver);
  EnterCriticalSection(TeardownLock);
  try
    Running.Add(Thread);
  finally
    LeaveCriticalSection(TeardownLock);
  end;
  Thread.Start;
end;

procedure DetachProcessTeardowns;
var
  Index: Integer;
begin
  EnterCriticalSection(TeardownLock);
  try
    for Index := 0 to Running.Count - 1 do
      TTeardownThread(Running[Index]).FDeliver := nil;
  finally
    LeaveCriticalSection(TeardownLock);
  end;
end;

function RunningProcessTeardowns: Integer;
begin
  EnterCriticalSection(TeardownLock);
  try
    Result := Running.Count;
  finally
    LeaveCriticalSection(TeardownLock);
  end;
end;

initialization
  InitCriticalSection(TeardownLock);
  Running := TList.Create;
finalization
  { Threads still running keep the lock and list: neither is freed. }
end.
