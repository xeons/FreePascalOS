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
  The control channel, from the relay's end: a channel end the kernel
  holds (Processes.Channels), the other end the driver host's.

  Sending builds a message the way a process's send does, with the
  handles' references taken (TakeHandleReference), and queues it; it
  never waits (a full queue is the host's problem: the message's
  deadline then passes). A message the relay expects an answer to sets
  the awaited kind, sequence and deadline. Receiving takes one message,
  copies at most Capacity bytes and gives back any handles in it (the
  host has no business sending the relay handles: a violation).

  HostIsConfined checks what the relay demands of a host before it
  gets a grant: not root, and every restriction a driver host runs
  under, RestrictAllFiles among them.
}
unit Relay.Control;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Processes.Handles,
  Processes.Channels,
  Relay.Types;

const
  { The restrictions a driver host must have before it gets a grant. }
  DriverHostRestrictions = RestrictionsKnown;

type
  TControlHandles = record
    Count: LongWord;
    Kinds: array[0..3] of THandleKind;
    Bodies: array[0..3] of Pointer;
  end;

procedure NoHandles(out Handles: TControlHandles);
procedure AddHandle(var Handles: TControlHandles; Kind: THandleKind; Body: Pointer);

{ Sends Kind with Body (its header is filled in: size, kind, the next
  sequence) on Channel; when AnswerWithin is not 0 the relay awaits the
  answer that long. ErrorNone, ErrorBrokenPipe, ErrorWouldBlock. }
function SendControlMessage(Relay: PRelay; Kind: LongWord; Body: Pointer; Bytes: LongWord;
  const Handles: TControlHandles; AnswerWithin: QWord): LongInt;
{ An answer to a host's message (ErrorUnsupported for kinds it does not
  know). }
function SendAnswer(Relay: PRelay; Kind, Sequence: LongWord; Status: LongInt): LongInt;
{ Takes the next message into Buffer: its length, or ErrorWouldBlock,
  ErrorBrokenPipe (the host is gone), ErrorMessageTooLong (dropped).
  HadHandles says it came with handles (they were given back). }
function ReceiveControlMessage(Relay: PRelay; Buffer: Pointer; Capacity: LongWord; out Length: LongWord;
  out HadHandles: Boolean): LongInt;

function HostIsConfined(ProcessId: QWord): Boolean;
{ Ends the host's process (the relay may: it is the kernel); waits up to
  2 s for it to go. }
procedure EndHostProcess(ProcessId: QWord);

implementation

uses
  Runtime.Memory,
  Kernel.Clock,
  Kernel.Scheduler,
  Processes.Process,
  Processes.Termination,
  Relay.Trace;

procedure NoHandles(out Handles: TControlHandles);
begin
  FillMemory(@Handles, SizeOf(Handles), 0);
end;

procedure AddHandle(var Handles: TControlHandles; Kind: THandleKind; Body: Pointer);
begin
  if Handles.Count > High(Handles.Kinds) then
    Exit;
  Handles.Kinds[Handles.Count] := Kind;
  Handles.Bodies[Handles.Count] := Body;
  Inc(Handles.Count);
end;

function SendControlMessage(Relay: PRelay; Kind: LongWord; Body: Pointer; Bytes: LongWord;
  const Handles: TControlHandles; AnswerWithin: QWord): LongInt;
var
  Message: PChannelMessage;
  Header: PAbiDriverMessageHeader;
  Index: LongWord;
begin
  if Relay^.KernelEnd = nil then
    Exit(ErrorBrokenPipe);
  Message := NewMessage(Bytes, Handles.Count);
  if Message = nil then
    Exit(ErrorOutOfMemory);
  CopyMemory(@Message^.Data[0], Body, Bytes);
  Header := PAbiDriverMessageHeader(@Message^.Data[0]);
  Inc(Relay^.NextSequence);
  Header^.Size := Bytes;
  Header^.Kind := Kind;
  Header^.Sequence := Relay^.NextSequence;
  Header^.Answers := 0;
  for Index := 1 to Handles.Count do
  begin
    TakeHandleReference(Handles.Kinds[Index - 1], Handles.Bodies[Index - 1]);
    Message^.Kinds[Index - 1] := Handles.Kinds[Index - 1];
    Message^.Bodies[Index - 1] := Handles.Bodies[Index - 1];
  end;
  Result := SendMessage(Relay^.KernelEnd, Message);
  if Result <> ErrorNone then
  begin
    for Index := 1 to Handles.Count do
      DropHandleReference(Handles.Kinds[Index - 1], Handles.Bodies[Index - 1]);
    FreeMessage(Message);
    Exit;
  end;
  AddTraceEntry(Relay^.Trace, RelayTraceControlSent, Kind, Relay^.NextSequence, 0, 0, Bytes);
  if AnswerWithin <> 0 then
  begin
    Relay^.AwaitedKind := Kind;
    Relay^.AwaitedSequence := Relay^.NextSequence;
    Relay^.PhaseDeadline := UptimeMilliseconds + ScaledDeadline(Relay, AnswerWithin);
  end;
end;

function SendAnswer(Relay: PRelay; Kind, Sequence: LongWord; Status: LongInt): LongInt;
var
  Message: PChannelMessage;
  Header: PAbiDriverMessageHeader;
begin
  if Relay^.KernelEnd = nil then
    Exit(ErrorBrokenPipe);
  Message := NewMessage(SizeOf(TAbiDriverMessageHeader), 0);
  if Message = nil then
    Exit(ErrorOutOfMemory);
  Header := PAbiDriverMessageHeader(@Message^.Data[0]);
  Inc(Relay^.NextSequence);
  Header^.Size := SizeOf(TAbiDriverMessageHeader);
  Header^.Kind := Kind;
  Header^.Sequence := Relay^.NextSequence;
  Header^.Answers := Sequence;
  Header^.Status := Status;
  Result := SendMessage(Relay^.KernelEnd, Message);
  if Result <> ErrorNone then
    FreeMessage(Message);
end;

function ReceiveControlMessage(Relay: PRelay; Buffer: Pointer; Capacity: LongWord; out Length: LongWord;
  out HadHandles: Boolean): LongInt;
var
  Message: PChannelMessage;
  Needed: LongWord;
  NeededHandles: LongWord;
  Index: LongWord;
begin
  Length := 0;
  HadHandles := False;
  if Relay^.KernelEnd = nil then
    Exit(ErrorBrokenPipe);
  Result := ReceiveMessage(Relay^.KernelEnd, MaximumMessageBytes, MaximumMessageHandles, Message, Needed,
    NeededHandles);
  if Result <> ErrorNone then
    Exit;
  HadHandles := Message^.HandleCount > 0;
  for Index := 1 to Message^.HandleCount do
    DropHandleReference(Message^.Kinds[Index - 1], Message^.Bodies[Index - 1]);
  if Message^.Length > Capacity then
    Result := ErrorMessageTooLong
  else
  begin
    Length := Message^.Length;
    CopyMemory(Buffer, @Message^.Data[0], Length);
  end;
  FreeMessage(Message);
end;

function HostIsConfined(ProcessId: QWord): Boolean;
var
  Process: PProcess;
begin
  Result := False;
  if ProcessId = 0 then
    Exit;
  LockProcessRegistryShared;
  Process := FindRunningProcessLocked(ProcessId);
  if Process <> nil then
    Result := Process^.IsUserProcess and (Process^.Credentials.EffectiveUserId <> 0) and
      (Process^.Credentials.RealUserId <> 0) and
      ((Process^.Restrictions and DriverHostRestrictions) = DriverHostRestrictions);
  UnlockProcessRegistry;
end;

function ProcessIsRunning(ProcessId: QWord): Boolean;
begin
  LockProcessRegistryShared;
  Result := FindRunningProcessLocked(ProcessId) <> nil;
  UnlockProcessRegistry;
end;

procedure EndHostProcess(ProcessId: QWord);
var
  Process: PProcess;
  GiveUpAt: QWord;
begin
  if ProcessId = 0 then
    Exit;
  LockProcessRegistry;
  Process := FindRunningProcessLocked(ProcessId);
  if (Process <> nil) and Process^.IsUserProcess then
    RequestProcessTerminationLocked(Process, 137);
  UnlockProcessRegistry;
  GiveUpAt := UptimeMilliseconds + 2000;
  while ProcessIsRunning(ProcessId) and (UptimeMilliseconds < GiveUpAt) do
    SleepMilliseconds(10);
end;

end.
