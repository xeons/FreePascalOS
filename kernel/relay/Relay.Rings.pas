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
  A class device's ring section in the kernel: a section object
  (DriverRingSectionBytes) the host maps whole, which the relay reaches
  page by page through the physical memory window (its pages need not
  be contiguous). The header page holds the indices, the next two the
  submission and completion entries, the rest the transfer pool, cut
  into RelayPoolSlotBytes slots, one per request.

  The two events: SubmitEvent, which the relay signals when the host
  sleeps on the submission ring, and CompleteEvent, which the host
  signals when the relay sleeps on the completion ring. Both are
  synchronization events, handed to the host with the section.
}
unit Relay.Rings;

{$mode objfpc}
{$pointermath on}

interface

uses
  Relay.Types;

{ Makes the section, its views and its events; False if memory ran out
  (nothing is left made). }
function CreateRingSection(Relay: PRelay): Boolean;
{ Lets go of the relay's references (the host's die with its handles). }
procedure ReleaseRingSection(Relay: PRelay);

{ A free pool slot, taken; -1 if none. Relay lock held. }
function TakePoolSlot(Relay: PRelay): LongInt;
procedure GivePoolSlot(Relay: PRelay; Slot: LongInt);
function PoolSlotOffset(Slot: LongInt): LongWord;

{ Copies between kernel memory and the pool, at Offset into it. }
procedure CopyToPool(Relay: PRelay; Offset: LongWord; Source: Pointer; Length: LongWord);
procedure CopyFromPool(Relay: PRelay; Offset: LongWord; Destination: Pointer; Length: LongWord);

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  DriverRings,
  Memory.Layout,
  Objects.Manager,
  Objects.Sections,
  Objects.Events;

function PageOf(Relay: PRelay; Index: QWord): PByte;
begin
  Result := PByte(PhysicalToVirtual(Relay^.RingSection^.Pages[Index]));
end;

procedure MakeView(out View: TDriverRingView; Producer, Consumer, Sleeping: PLongWord; Entries: Pointer);
begin
  View.Producer := Producer;
  View.Consumer := Consumer;
  View.ConsumerSleeping := Sleeping;
  View.Entries := PAbiDriverRingEntry(Entries);
  View.EntryCount := DriverRingEntries;
  View.Mask := DriverRingEntries - 1;
  View.Local := 0;
end;

function CreateRingSection(Relay: PRelay): Boolean;
var
  Index: LongWord;
  Header: PAbiDriverRingHeader;
begin
  Result := False;
  Relay^.RingSection := CreateSectionObject(DriverRingSectionBytes);
  if Relay^.RingSection = nil then
    Exit;
  Relay^.SubmitEvent := CreateEventObject(False, False);
  Relay^.CompleteEvent := CreateEventObject(False, False);
  if (Relay^.SubmitEvent = nil) or (Relay^.CompleteEvent = nil) then
  begin
    ReleaseRingSection(Relay);
    Exit;
  end;
  Header := PAbiDriverRingHeader(PageOf(Relay, 0));
  InitializeRingHeader(Header);
  Relay^.RingHeader := Header;
  MakeView(Relay^.Submission, @Header^.SubmissionProducer.Index, @Header^.SubmissionConsumer.Index,
    @Header^.SubmissionConsumer.Sleeping, PageOf(Relay, DriverRingSubmissionOffset div 4096));
  MakeView(Relay^.Completion, @Header^.CompletionProducer.Index, @Header^.CompletionConsumer.Index,
    @Header^.CompletionConsumer.Sleeping, PageOf(Relay, DriverRingCompletionOffset div 4096));
  for Index := 0 to RelayPoolPages - 1 do
    Relay^.PoolPages[Index] := PageOf(Relay, DriverRingPoolOffset div 4096 + Index);
  Relay^.PoolSlotsUsed := 0;
  Result := True;
end;

procedure ReleaseRingSection(Relay: PRelay);
var
  Index: LongWord;
begin
  if Relay^.SubmitEvent <> nil then
    DereferenceObject(Relay^.SubmitEvent);
  if Relay^.CompleteEvent <> nil then
  begin
    { The host may still hold it: no more taking in its calls. }
    Relay^.CompleteEvent^.SetRoutine := nil;
    DereferenceObject(Relay^.CompleteEvent);
  end;
  if Relay^.RingSection <> nil then
    DereferenceObject(Relay^.RingSection);
  Relay^.SubmitEvent := nil;
  Relay^.CompleteEvent := nil;
  Relay^.RingSection := nil;
  Relay^.RingHeader := nil;
  for Index := 0 to RelayPoolPages - 1 do
    Relay^.PoolPages[Index] := nil;
  Relay^.PoolSlotsUsed := 0;
end;

function TakePoolSlot(Relay: PRelay): LongInt;
var
  Slot: LongInt;
begin
  for Slot := 0 to RelayPoolSlots - 1 do
    if (Relay^.PoolSlotsUsed and (LongWord(1) shl Slot)) = 0 then
    begin
      Relay^.PoolSlotsUsed := Relay^.PoolSlotsUsed or (LongWord(1) shl Slot);
      Exit(Slot);
    end;
  Result := -1;
end;

procedure GivePoolSlot(Relay: PRelay; Slot: LongInt);
begin
  if (Slot >= 0) and (Slot < RelayPoolSlots) then
    Relay^.PoolSlotsUsed := Relay^.PoolSlotsUsed and not (LongWord(1) shl Slot);
end;

function PoolSlotOffset(Slot: LongInt): LongWord;
begin
  Result := LongWord(Slot) * RelayPoolSlotBytes;
end;

procedure CopyToPool(Relay: PRelay; Offset: LongWord; Source: Pointer; Length: LongWord);
var
  Chunk: LongWord;
begin
  while Length > 0 do
  begin
    Chunk := 4096 - (Offset mod 4096);
    if Chunk > Length then
      Chunk := Length;
    CopyMemory(Relay^.PoolPages[Offset div 4096] + Offset mod 4096, Source, Chunk);
    Inc(Offset, Chunk);
    Source := PByte(Source) + Chunk;
    Dec(Length, Chunk);
  end;
end;

procedure CopyFromPool(Relay: PRelay; Offset: LongWord; Destination: Pointer; Length: LongWord);
var
  Chunk: LongWord;
begin
  while Length > 0 do
  begin
    Chunk := 4096 - (Offset mod 4096);
    if Chunk > Length then
      Chunk := Length;
    CopyMemory(Destination, Relay^.PoolPages[Offset div 4096] + Offset mod 4096, Chunk);
    Inc(Offset, Chunk);
    Destination := PByte(Destination) + Chunk;
    Dec(Length, Chunk);
  end;
end;

end.
