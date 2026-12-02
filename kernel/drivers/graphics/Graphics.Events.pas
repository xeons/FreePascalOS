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
  The events a graphics file reads (docs/Graphics.md, "Files"): page
  flip completions and vblank events, each a fixed record
  (TDrmEventVblank), queued on the file that asked for them.

  Room is promised when an event is asked for (ReserveEventSpace: at most
  MaximumEventBytes waiting or promised, as Linux's event_space), so a
  commit that asks for an event either gets one or is refused at once.
  Queueing happens at up to dispatch level (from vblank handling), under
  the file's spin lock; the file's Ready event is signalled while events
  wait, so poll on the handle works. Reading takes whole events, waiting
  alertably while there are none (unless the handle is non-blocking).
}
unit Graphics.Events;

{$mode objfpc}

interface

uses
  Graphics.Types;

{ Promises room for an event of Bytes; False if there is none. }
function ReserveEventSpace(File_: PGraphicsFile; Bytes: LongWord): Boolean;
{ Gives back a promise that will not be used. }
procedure ReleaseEventSpace(File_: PGraphicsFile; Bytes: LongWord);
{ Queues an event whose room was promised (Data is Length bytes, at most
  48). Up to dispatch level; the event record comes from Event (made by
  NewGraphicsEvent at passive level beforehand). }
procedure QueueGraphicsEvent(File_: PGraphicsFile; Event: PGraphicsEvent);
{ A record for an event (passive level); nil if memory is short. }
function NewGraphicsEvent: PGraphicsEvent;
procedure FreeGraphicsEvent(Event: PGraphicsEvent);
{ Fills a vblank or flip completion event. }
procedure FillVblankEvent(Event: PGraphicsEvent; EventType: LongWord; UserData: QWord; TimeNanoseconds: QWord;
  Sequence, CrtcId: LongWord);
{ Reads whole events into Buffer (Length bytes); the bytes read, or
  minus an Abi error (ErrorWouldBlock without events and NonBlocking,
  ErrorInterrupted if the wait was cut short, ErrorInvalidArgument if
  the first event does not fit). }
function ReadGraphicsEvents(File_: PGraphicsFile; Buffer: Pointer; Length: QWord; NonBlocking: Boolean): Int64;
{ Frees the events of a file that is closing. }
procedure DiscardGraphicsEvents(File_: PGraphicsFile);

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Scheduler,
  Memory.KernelHeap;

function ReserveEventSpace(File_: PGraphicsFile; Bytes: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(File_^.EventLock);
  Result := File_^.EventBytes + File_^.EventBytesReserved + Bytes <= MaximumEventBytes;
  if Result then
    Inc(File_^.EventBytesReserved, Bytes);
  ReleaseSpinLock(File_^.EventLock, PreviousLevel);
end;

procedure ReleaseEventSpace(File_: PGraphicsFile; Bytes: LongWord);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(File_^.EventLock);
  if File_^.EventBytesReserved >= Bytes then
    Dec(File_^.EventBytesReserved, Bytes)
  else
    File_^.EventBytesReserved := 0;
  ReleaseSpinLock(File_^.EventLock, PreviousLevel);
end;

function NewGraphicsEvent: PGraphicsEvent;
begin
  Result := PGraphicsEvent(AllocateZeroedKernelMemory(SizeOf(TGraphicsEvent)));
end;

procedure FreeGraphicsEvent(Event: PGraphicsEvent);
begin
  if Event <> nil then
    FreeKernelMemory(Event);
end;

procedure FillVblankEvent(Event: PGraphicsEvent; EventType: LongWord; UserData: QWord; TimeNanoseconds: QWord;
  Sequence, CrtcId: LongWord);
var
  Vblank: TDrmEventVblank;
begin
  ZeroMemory(@Vblank, SizeOf(Vblank));
  Vblank.Base.EventType := EventType;
  Vblank.Base.Length := SizeOf(Vblank);
  Vblank.UserData := UserData;
  Vblank.TvSec := LongWord(TimeNanoseconds div 1000000000);
  Vblank.TvUsec := LongWord((TimeNanoseconds mod 1000000000) div 1000);
  Vblank.Sequence := Sequence;
  Vblank.CrtcId := CrtcId;
  Event^.Length := SizeOf(Vblank);
  CopyMemory(@Event^.Data[0], @Vblank, SizeOf(Vblank));
end;

procedure QueueGraphicsEvent(File_: PGraphicsFile; Event: PGraphicsEvent);
var
  PreviousLevel: TPriorityLevel;
begin
  Event^.Next := nil;
  PreviousLevel := AcquireSpinLock(File_^.EventLock);
  if File_^.EventBytesReserved >= Event^.Length then
    Dec(File_^.EventBytesReserved, Event^.Length)
  else
    File_^.EventBytesReserved := 0;
  Inc(File_^.EventBytes, Event^.Length);
  if File_^.LastEvent = nil then
    File_^.FirstEvent := Event
  else
    File_^.LastEvent^.Next := Event;
  File_^.LastEvent := Event;
  ReleaseSpinLock(File_^.EventLock, PreviousLevel);
  SignalEvent(File_^.Ready);
end;

{ Takes the first event if it fits in Room bytes. }
function TakeEvent(File_: PGraphicsFile; Room: QWord; out TooLarge: Boolean): PGraphicsEvent;
var
  PreviousLevel: TPriorityLevel;
begin
  TooLarge := False;
  PreviousLevel := AcquireSpinLock(File_^.EventLock);
  Result := File_^.FirstEvent;
  if (Result <> nil) and (Result^.Length > Room) then
  begin
    TooLarge := True;
    Result := nil;
  end;
  if Result <> nil then
  begin
    File_^.FirstEvent := Result^.Next;
    if File_^.FirstEvent = nil then
      File_^.LastEvent := nil;
    Dec(File_^.EventBytes, Result^.Length);
  end;
  if File_^.FirstEvent = nil then
    ResetEvent(File_^.Ready);
  ReleaseSpinLock(File_^.EventLock, PreviousLevel);
end;

function ReadGraphicsEvents(File_: PGraphicsFile; Buffer: Pointer; Length: QWord; NonBlocking: Boolean): Int64;
var
  Event: PGraphicsEvent;
  TooLarge: Boolean;
begin
  Result := 0;
  while True do
  begin
    Event := TakeEvent(File_, Length - QWord(Result), TooLarge);
    if Event = nil then
    begin
      if Result > 0 then
        Exit;
      if TooLarge then
        Exit(-Int64(ErrorInvalidArgument));
      if NonBlocking then
        Exit(-Int64(ErrorWouldBlock));
      if WaitForEventWithOptions(File_^.Ready, InfiniteTimeout, True) = WaitAlerted then
        Exit(-Int64(ErrorInterrupted));
      Continue;
    end;
    CopyMemory(PByte(Buffer) + Result, @Event^.Data[0], Event^.Length);
    Inc(Result, Event^.Length);
    FreeGraphicsEvent(Event);
  end;
end;

procedure DiscardGraphicsEvents(File_: PGraphicsFile);
var
  Event: PGraphicsEvent;
  TooLarge: Boolean;
begin
  repeat
    Event := TakeEvent(File_, High(QWord), TooLarge);
    FreeGraphicsEvent(Event);
  until Event = nil;
end;

end.
