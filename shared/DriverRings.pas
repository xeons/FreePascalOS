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
  The request rings of user-mode drivers (Abi.Drivers.inc): single
  producer, single consumer rings of 64-byte entries in memory shared by
  the kernel's relay and a driver host, which trust nothing the other
  side writes.

  A ring is the producer's index, the consumer's index with its
  Sleeping word, and EntryCount entries (a power of two). Each side
  keeps its own index in its view (Local) and only publishes it; the
  other side's index is read once per call and checked: a consumer
  never takes more than EntryCount entries the producer claims, a
  producer never writes over entries the consumer has not taken. A
  taken entry is copied out of the shared page before it is looked at,
  so the other side cannot change it between a check and its use.
  Indices run freely and wrap (masked when used).

  Waking: a consumer about to wait calls PrepareToSleep (which sets its
  Sleeping word and looks at the ring again), and CancelSleep once
  awake; a producer calls ConsumerWantsSignal after publishing, which
  says whether to signal the other side's event. Every word is written
  by one side only.

  The same code runs in the kernel, in libdriver and on the build
  machine (tools/DriverRingTest), so it uses only the kernel's subset.
}
unit DriverRings;

{$mode objfpc}
{$pointermath on}

interface

uses
  Runtime.Memory,
  Abi.SystemCalls;

type
  TRingTake = (
    RingEmpty,
    RingTaken,
    { The producer's index claims more entries than the ring holds. }
    RingViolation
  );

  TRingPut = (
    RingPut,
    RingFull,
    { The consumer's index is ahead of the producer's. }
    RingConsumerViolation
  );

  TDriverRingView = record
    { Shared: the producer's index, the consumer's index and its
      Sleeping word. }
    Producer: PLongWord;
    Consumer: PLongWord;
    ConsumerSleeping: PLongWord;
    Entries: PAbiDriverRingEntry;
    { Trusted copies, never read back from shared memory. }
    EntryCount: LongWord;
    Mask: LongWord;
    { This side's own index. }
    Local: LongWord;
  end;

{ A view of the submission or completion ring of the section at Base
  (DriverRingSectionBytes, laid out as Abi.Drivers.inc says). }
procedure ViewSubmissionRing(Base: Pointer; out View: TDriverRingView);
procedure ViewCompletionRing(Base: Pointer; out View: TDriverRingView);
{ The relay sets up a fresh section's header (indices zero). }
procedure InitializeRingHeader(Base: Pointer);
{ A host checks the header it was given against what it expects. }
function RingHeaderIsValid(Base: Pointer; SectionBytes: QWord): Boolean;

{ Producer side. A producer's Local starts as the published index (0). }
function PutEntry(var View: TDriverRingView; const Entry: TAbiDriverRingEntry): TRingPut;
{ After publishing: True if the consumer said it sleeps; then signal
  its event. The word is the consumer's: it clears it once awake
  (CancelSleep), so until then every put signals. }
function ConsumerWantsSignal(var View: TDriverRingView): Boolean;
{ Entries free for the producer now (0 when the consumer is hostile). }
function FreeEntries(var View: TDriverRingView): LongWord;

{ Consumer side. }
function TakeEntry(var View: TDriverRingView; out Entry: TAbiDriverRingEntry): TRingTake;
{ Sets the Sleeping word and looks once more: True if the ring is still
  empty (wait now), False if an entry came meanwhile (the word is
  cleared again; take it). }
function PrepareToSleep(var View: TDriverRingView): Boolean;
procedure CancelSleep(var View: TDriverRingView);

{ A full barrier: every earlier load and store before every later one. }
procedure RingMemoryBarrier;

{ Version negotiation of the control channel's hello: the highest major
  both ranges share, or 0 if none. }
function ChooseProtocolMajor(OurLowest, OurHighest, TheirLowest, TheirHighest: LongWord): LongWord;

{ Pool references: the buffer lies inside the pool (no wrap). }
function PoolRangeIsValid(Offset, Length, PoolBytes: LongWord): Boolean;

implementation

procedure RingMemoryBarrier;
begin
{$if defined(CPUX86_64)}
  asm
    mfence
  end;
{$elseif defined(CPUAARCH64)}
  { dmb ish: Free Pascal's AArch64 assembler reader takes the barrier
    option only as its number (ISH is 11). }
  asm
    dmb #11
  end;
{$else}
  {$error no memory barrier for this processor}
{$endif}
end;

function HeaderOf(Base: Pointer): PAbiDriverRingHeader; inline;
begin
  Result := PAbiDriverRingHeader(Base);
end;

procedure ViewSubmissionRing(Base: Pointer; out View: TDriverRingView);
begin
  View.Producer := @HeaderOf(Base)^.SubmissionProducer.Index;
  View.Consumer := @HeaderOf(Base)^.SubmissionConsumer.Index;
  View.ConsumerSleeping := @HeaderOf(Base)^.SubmissionConsumer.Sleeping;
  View.Entries := PAbiDriverRingEntry(PByte(Base) + DriverRingSubmissionOffset);
  View.EntryCount := DriverRingEntries;
  View.Mask := DriverRingEntries - 1;
  View.Local := 0;
end;

procedure ViewCompletionRing(Base: Pointer; out View: TDriverRingView);
begin
  View.Producer := @HeaderOf(Base)^.CompletionProducer.Index;
  View.Consumer := @HeaderOf(Base)^.CompletionConsumer.Index;
  View.ConsumerSleeping := @HeaderOf(Base)^.CompletionConsumer.Sleeping;
  View.Entries := PAbiDriverRingEntry(PByte(Base) + DriverRingCompletionOffset);
  View.EntryCount := DriverRingEntries;
  View.Mask := DriverRingEntries - 1;
  View.Local := 0;
end;

procedure InitializeRingHeader(Base: Pointer);
var
  Header: PAbiDriverRingHeader;
begin
  Header := HeaderOf(Base);
  FillMemory(Header, SizeOf(TAbiDriverRingHeader), 0);
  Header^.Magic := DriverRingMagic;
  Header^.MajorVersion := DriverProtocolMajor;
  Header^.EntryCount := DriverRingEntries;
  Header^.EntryBytes := DriverRingEntryBytes;
  Header^.SubmissionOffset := DriverRingSubmissionOffset;
  Header^.CompletionOffset := DriverRingCompletionOffset;
  Header^.PoolOffset := DriverRingPoolOffset;
  Header^.PoolBytes := DriverRingPoolBytes;
end;

function RingHeaderIsValid(Base: Pointer; SectionBytes: QWord): Boolean;
var
  Header: PAbiDriverRingHeader;
begin
  Header := HeaderOf(Base);
  Result := (SectionBytes >= DriverRingSectionBytes) and (Header^.Magic = DriverRingMagic) and
    (Header^.EntryCount = DriverRingEntries) and (Header^.EntryBytes = DriverRingEntryBytes) and
    (Header^.SubmissionOffset = DriverRingSubmissionOffset) and
    (Header^.CompletionOffset = DriverRingCompletionOffset) and (Header^.PoolOffset = DriverRingPoolOffset) and
    (Header^.PoolBytes = DriverRingPoolBytes);
end;

{ How far A is ahead of B, indices that run freely and wrap. }
function Distance(A, B: LongWord): LongWord; inline;
begin
  {$push}{$Q-}{$R-} { ring indices wrap at 2^32 by design }
  Result := A - B;
  {$pop}
end;

function NextIndex(Index: LongWord): LongWord; inline;
begin
  {$push}{$Q-}{$R-} { ring indices wrap at 2^32 by design }
  Result := Index + 1;
  {$pop}
end;

function FreeEntries(var View: TDriverRingView): LongWord;
var
  Consumer: LongWord;
  Used: LongWord;
begin
  Consumer := PLongWord(View.Consumer)^;
  Used := Distance(View.Local, Consumer);
  if Used > View.EntryCount then
    Exit(0);
  Result := View.EntryCount - Used;
end;

function PutEntry(var View: TDriverRingView; const Entry: TAbiDriverRingEntry): TRingPut;
var
  Consumer: LongWord;
  Used: LongWord;
begin
  { Read once: the other side may change it any time. }
  Consumer := PLongWord(View.Consumer)^;
  Used := Distance(View.Local, Consumer);
  if Used > View.EntryCount then
    Exit(RingConsumerViolation);
  if Used = View.EntryCount then
    Exit(RingFull);
  { The consumer has taken the entry in this slot: its loads of it are
    done before its index moved (its barrier); ours of the index before
    our stores. }
  RingMemoryBarrier;
  Move(Entry, View.Entries[View.Local and View.Mask], SizeOf(TAbiDriverRingEntry));
  { The entry is written before the index that makes it visible. }
  RingMemoryBarrier;
  View.Local := NextIndex(View.Local);
  PLongWord(View.Producer)^ := View.Local;
  Result := RingPut;
end;

function ConsumerWantsSignal(var View: TDriverRingView): Boolean;
begin
  { The index store is seen before the load of the word: a consumer
    that set it after our store sees the entry when it looks again. }
  RingMemoryBarrier;
  Result := PLongWord(View.ConsumerSleeping)^ <> 0;
end;

function TakeEntry(var View: TDriverRingView; out Entry: TAbiDriverRingEntry): TRingTake;
var
  Producer: LongWord;
  Available: LongWord;
begin
  FillMemory(@Entry, SizeOf(Entry), 0);
  Producer := PLongWord(View.Producer)^;
  Available := Distance(Producer, View.Local);
  if Available = 0 then
    Exit(RingEmpty);
  if Available > View.EntryCount then
    Exit(RingViolation);
  { The index is read before the entry it covers. }
  RingMemoryBarrier;
  Move(View.Entries[View.Local and View.Mask], Entry, SizeOf(TAbiDriverRingEntry));
  { Our copy is done before the slot is given back. }
  RingMemoryBarrier;
  View.Local := NextIndex(View.Local);
  PLongWord(View.Consumer)^ := View.Local;
  Result := RingTaken;
end;

function PrepareToSleep(var View: TDriverRingView): Boolean;
begin
  PLongWord(View.ConsumerSleeping)^ := 1;
  RingMemoryBarrier;
  Result := Distance(PLongWord(View.Producer)^, View.Local) = 0;
  if not Result then
    PLongWord(View.ConsumerSleeping)^ := 0;
end;

procedure CancelSleep(var View: TDriverRingView);
begin
  PLongWord(View.ConsumerSleeping)^ := 0;
end;

function ChooseProtocolMajor(OurLowest, OurHighest, TheirLowest, TheirHighest: LongWord): LongWord;
var
  Highest: LongWord;
  Lowest: LongWord;
begin
  Result := 0;
  if (OurLowest > OurHighest) or (TheirLowest > TheirHighest) then
    Exit;
  Highest := OurHighest;
  if TheirHighest < Highest then
    Highest := TheirHighest;
  Lowest := OurLowest;
  if TheirLowest > Lowest then
    Lowest := TheirLowest;
  if Highest >= Lowest then
    Result := Highest;
end;

function PoolRangeIsValid(Offset, Length, PoolBytes: LongWord): Boolean;
begin
  Result := (Offset <= PoolBytes) and (Length <= PoolBytes - Offset);
end;

end.
