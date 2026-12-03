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
  Process control for debuggers (calls 280-292): a debug port, the
  processes attached to it - started under it or attached later - and
  their events, memory and threads' registers. See "Process control"
  in docs/Architecture.md.

  A debugger's loop:

    Port := CreateDebugPort(DebugPortEndOnClose);
    Process := StartProgramUnderDebugger(Path, Arguments, Options, Port);
    while WaitForDebugEvent(Port, Event, InfiniteWait) = ErrorNone do
    begin
      ... read memory and registers, set breakpoints ...
      ContinueDebugEvent(Port, Event.ThreadId, DebugContinueHandled);
      if Event.Kind = DebugEventProcessExited then Break;
    end;

  Every thread of a process is held while one of its events is pending,
  so between WaitForDebugEvent and ContinueDebugEvent nothing in it
  moves.
}
unit Sys.Debugging;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  Sys.Processes;

type
  TDebugEvent = TAbiDebugEvent;
  TDebugContext = TAbiDebugContext;

{ A new debug port's handle (Flags: 0 or DebugPortEndOnClose), or a
  negative error. Waiting on it (Sys.Objects) waits for an event. }
function CreateDebugPort(Flags: QWord): Int64;
{ Starts a program attached to Port (as StartProgram does otherwise): its
  first thread reports DebugEventProcessStarted before it runs. Returns
  a process handle, or a negative error. }
function StartProgramUnderDebugger(Path: PChar; Arguments: PPChar; const Options: TProcessOptions;
  Port: Int64): Int64;
{ Attaches the running process ProcessId; 0 or an error. }
function AttachDebugPort(Port: Int64; ProcessId: QWord): LongInt;
function DetachDebugPort(Port: Int64; ProcessId: QWord): LongInt;

{ ErrorNone with Event, ErrorTimedOut, or another error. }
function WaitForDebugEvent(Port: Int64; out Event: TDebugEvent; Milliseconds: Int64): LongInt;
{ Disposition: DebugContinueHandled or DebugContinueNotHandled. }
function ContinueDebugEvent(Port: Int64; ThreadId: QWord; Disposition: LongWord): LongInt;

{ How many bytes were read or written (fewer at a page that cannot be),
  or a negative error. }
function ReadProcessMemory(Port: Int64; ProcessId, Address: QWord; Buffer: Pointer; Length: QWord): Int64;
function WriteProcessMemory(Port: Int64; ProcessId, Address: QWord; Buffer: Pointer; Length: QWord): Int64;

function GetThreadContext(Port: Int64; ThreadId: QWord; out Context: TDebugContext): LongInt;
{ Changes the parts Context.Parts names (DebugContext*). }
function SetThreadContext(Port: Int64; ThreadId: QWord; const Context: TDebugContext): LongInt;

{ An asynchronous break: a DebugEventBreakRequested comes. }
function BreakProcess(Port: Int64; ProcessId: QWord): LongInt;
{ The previous suspend count, or a negative error. }
function SuspendDebuggedThread(Port: Int64; ThreadId: QWord): Int64;
function ResumeDebuggedThread(Port: Int64; ThreadId: QWord): Int64;

{ Text for this program's debugger: ErrorNone, or ErrorNotFound when it
  has none. }
function WriteDebugOutput(const Text: string): LongInt;

implementation

uses
  Sys.Kernel,
  Sys.Errors,
  Sys.Environment;

function CreateDebugPort(Flags: QWord): Int64;
begin
  Result := SystemCall(CallCreateDebugPort, Flags, 0, 0, 0, 0, 0);
end;

function StartProgramUnderDebugger(Path: PChar; Arguments: PPChar; const Options: TProcessOptions;
  Port: Int64): Int64;
var
  Creation: TAbiProcessCreation;
begin
  FillChar(Creation, SizeOf(Creation), 0);
  Creation.Path := Path;
  Creation.Arguments := Arguments;
  if Options.Environment <> nil then
    Creation.Environment := Options.Environment
  else
    Creation.Environment := EnvironmentBlock;
  Creation.WorkingDirectory := Options.WorkingDirectory;
  Creation.InputHandle := Options.InputHandle;
  Creation.OutputHandle := Options.OutputHandle;
  Creation.ErrorHandle := Options.ErrorHandle;
  Creation.GroupId := Options.GroupId;
  Creation.Identity := Options.Identity;
  Creation.Flags := ProcessUnderDebugger;
  if Options.NewSession then
    Creation.Flags := Creation.Flags or ProcessNewSession;
  Creation.PassedHandles := Options.PassedHandles;
  Creation.PassedHandleCount := Options.PassedHandleCount;
  if Options.PassedHandleCount > 0 then
    Creation.Flags := Creation.Flags or ProcessPassHandles;
  Creation.DebugPort := Port;
  Result := KernelCreateProcess(Creation);
end;

function AttachDebugPort(Port: Int64; ProcessId: QWord): LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallAttachDebugPort, QWord(Port), ProcessId, 0, 0, 0, 0));
end;

function DetachDebugPort(Port: Int64; ProcessId: QWord): LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallDetachDebugPort, QWord(Port), ProcessId, 0, 0, 0, 0));
end;

function WaitForDebugEvent(Port: Int64; out Event: TDebugEvent; Milliseconds: Int64): LongInt;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := ErrorCodeOf(SystemCall(CallWaitForDebugEvent, QWord(Port), QWord(@Event), QWord(Milliseconds),
    0, 0, 0));
end;

function ContinueDebugEvent(Port: Int64; ThreadId: QWord; Disposition: LongWord): LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallContinueDebugEvent, QWord(Port), ThreadId, Disposition, 0, 0, 0));
end;

function ReadProcessMemory(Port: Int64; ProcessId, Address: QWord; Buffer: Pointer; Length: QWord): Int64;
begin
  Result := SystemCall(CallReadProcessMemory, QWord(Port), ProcessId, Address, QWord(Buffer), Length, 0);
end;

function WriteProcessMemory(Port: Int64; ProcessId, Address: QWord; Buffer: Pointer; Length: QWord): Int64;
begin
  Result := SystemCall(CallWriteProcessMemory, QWord(Port), ProcessId, Address, QWord(Buffer), Length, 0);
end;

function GetThreadContext(Port: Int64; ThreadId: QWord; out Context: TDebugContext): LongInt;
begin
  FillChar(Context, SizeOf(Context), 0);
  Result := ErrorCodeOf(SystemCall(CallGetThreadContext, QWord(Port), ThreadId, QWord(@Context), 0, 0, 0));
end;

function SetThreadContext(Port: Int64; ThreadId: QWord; const Context: TDebugContext): LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallSetThreadContext, QWord(Port), ThreadId, QWord(@Context), 0, 0, 0));
end;

function BreakProcess(Port: Int64; ProcessId: QWord): LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallBreakProcess, QWord(Port), ProcessId, 0, 0, 0, 0));
end;

function SuspendDebuggedThread(Port: Int64; ThreadId: QWord): Int64;
begin
  Result := SystemCall(CallSuspendDebuggedThread, QWord(Port), ThreadId, 0, 0, 0, 0);
end;

function ResumeDebuggedThread(Port: Int64; ThreadId: QWord): Int64;
begin
  Result := SystemCall(CallResumeDebuggedThread, QWord(Port), ThreadId, 0, 0, 0, 0);
end;

function WriteDebugOutput(const Text: string): LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallWriteDebugOutput, QWord(PChar(Text)), Length(Text), 0, 0, 0, 0));
end;

end.
