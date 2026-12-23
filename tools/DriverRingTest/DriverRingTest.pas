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
  Host test of user-mode drivers' shared pieces (make driver-ring-test):

    - the request rings (DriverRings): entries through the ring across
      the 2^32 wrap of the indices, a full ring, the sleep handshake,
      and hostile peers (a producer claiming more entries than the ring
      holds, a consumer ahead of the producer) refused without reading
      past the ring;
    - the ring header check, protocol major negotiation and pool
      bounds (with offsets that would wrap);
    - libdriver's recording and replay bus: a recording read back, the
      relay test driver (RelayTest.Driver) run against a recorded test
      device, an interrupt completing its held read, and a driver that
      treats the device differently caught as a divergence;
    - the test driver's request logic: echo, deadlines kept, cancels,
      a stall that ignores its cancel, a replayed crash that does not
      crash again.

  Prints every failed check; exit status 1 if there was one.
}
program DriverRingTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  DriverRings,
  Driver.Bus,
  Driver.Objects,
  Driver.Recording,
  Driver.Replay,
  RelayTest.Driver,
  TestChecks;

type
  TCompletion = record
    RequestId: QWord;
    Status: LongInt;
    Value: Int64;
  end;

  TListCompleter = class(TRequestCompleter)
  public
    Items: array of TCompletion;
    procedure Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64); override;
    function Last: TCompletion;
  end;

var
  FakeNow: QWord = 100000;

function FakeClock: QWord;
begin
  Result := FakeNow;
end;

procedure TListCompleter.Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64);
var
  Item: TCompletion;
begin
  Item.RequestId := Request.Entry.RequestId;
  Item.Status := Status;
  Item.Value := Value;
  Insert(Item, Items, Length(Items));
end;

function TListCompleter.Last: TCompletion;
begin
  if Length(Items) = 0 then
  begin
    Result := Default(TCompletion);
    Result.Status := -1;
  end
  else
    Result := Items[High(Items)];
end;

function NewSection: PByte;
begin
  Result := AllocMem(DriverRingSectionBytes);
  InitializeRingHeader(Result);
end;

function EntryWith(Id: QWord): TAbiDriverRingEntry;
begin
  Result := Default(TAbiDriverRingEntry);
  Result.RequestId := Id;
  Result.Operation := DriverRequestControl;
  Result.Value := Int64(Id) * 3;
end;

procedure TestRingTraffic;
var
  Section: PByte;
  Producer, Consumer: TDriverRingView;
  Entry: TAbiDriverRingEntry;
  Index: LongInt;
  Wrong: LongInt;
  Start: LongWord;
begin
  Section := NewSection;
  Check(RingHeaderIsValid(Section, DriverRingSectionBytes), 'a fresh header is valid');
  ViewSubmissionRing(Section, Producer);
  ViewSubmissionRing(Section, Consumer);
  { Start just below the wrap of the 32-bit indices. }
  Start := $FFFFFFF0;
  Producer.Producer^ := Start;
  Producer.Consumer^ := Start;
  Producer.Local := Start;
  Consumer.Local := Start;
  Wrong := 0;
  for Index := 1 to 1000 do
  begin
    if PutEntry(Producer, EntryWith(Index)) <> RingPut then
      Inc(Wrong);
    if (TakeEntry(Consumer, Entry) <> RingTaken) or (Entry.RequestId <> QWord(Index)) or
       (Entry.Value <> Index * 3) then
      Inc(Wrong);
  end;
  Check(Wrong = 0, '1000 entries pass in order across the index wrap');
  Check(TakeEntry(Consumer, Entry) = RingEmpty, 'then the ring is empty');
  for Index := 1 to DriverRingEntries do
    PutEntry(Producer, EntryWith(Index));
  Check(PutEntry(Producer, EntryWith(999)) = RingFull, 'a ring of 64 takes 64 entries, then is full');
  Check(FreeEntries(Producer) = 0, 'no entries free when full');
  Check((TakeEntry(Consumer, Entry) = RingTaken) and (Entry.RequestId = 1), 'the oldest comes out first');
  Check(FreeEntries(Producer) = 1, 'taking one frees one');
  while TakeEntry(Consumer, Entry) = RingTaken do;
  Check(PrepareToSleep(Consumer), 'an empty ring lets the consumer sleep');
  PutEntry(Producer, EntryWith(5));
  Check(ConsumerWantsSignal(Producer), 'a put to a sleeping consumer asks for the signal');
  CancelSleep(Consumer);
  Check(not ConsumerWantsSignal(Producer), 'an awake consumer wants no signal');
  Check(not PrepareToSleep(Consumer), 'no sleep with an entry waiting');
  Check(not ConsumerWantsSignal(Producer), 'and the sleep word is cleared again');
  FreeMem(Section);
end;

procedure TestHostilePeers;
var
  Section: PByte;
  Producer, Consumer: TDriverRingView;
  Entry: TAbiDriverRingEntry;
begin
  Section := NewSection;
  ViewCompletionRing(Section, Producer);
  ViewCompletionRing(Section, Consumer);
  { The producer claims 65 entries in a ring of 64. }
  Producer.Producer^ := DriverRingEntries + 1;
  Check(TakeEntry(Consumer, Entry) = RingViolation, 'a producer index past the ring is a violation');
  Check(Consumer.Local = 0, 'nothing is taken from it');
  Producer.Producer^ := LongWord(-5);
  Check(TakeEntry(Consumer, Entry) = RingViolation, 'a producer index behind the consumer is a violation');
  Producer.Producer^ := 0;
  { The consumer claims to have taken entries never put. }
  Consumer.Consumer^ := 10;
  Check(PutEntry(Producer, EntryWith(1)) = RingConsumerViolation, 'a consumer ahead of the producer is refused');
  Check(FreeEntries(Producer) = 0, 'and leaves no room');
  Consumer.Consumer^ := 0;
  Check(PutEntry(Producer, EntryWith(1)) = RingPut, 'once sane the ring works again');
  FreeMem(Section);
end;

procedure TestHeaderAndBounds;
var
  Section: PByte;
  Header: PAbiDriverRingHeader;
begin
  Section := NewSection;
  Header := PAbiDriverRingHeader(Section);
  Check(not RingHeaderIsValid(Section, DriverRingSectionBytes - 4096), 'a section too small is refused');
  Header^.Magic := 0;
  Check(not RingHeaderIsValid(Section, DriverRingSectionBytes), 'a wrong magic is refused');
  InitializeRingHeader(Section);
  Header^.EntryCount := 128;
  Check(not RingHeaderIsValid(Section, DriverRingSectionBytes), 'another entry count is refused');
  InitializeRingHeader(Section);
  Header^.PoolOffset := 0;
  Check(not RingHeaderIsValid(Section, DriverRingSectionBytes), 'a pool over the header is refused');
  FreeMem(Section);
  Check(ChooseProtocolMajor(1, 1, 1, 1) = 1, 'both at 1.x: 1');
  Check(ChooseProtocolMajor(1, 2, 2, 3) = 2, 'overlapping ranges: the highest shared');
  Check(ChooseProtocolMajor(1, 1, 2, 3) = 0, 'no shared major: none');
  Check(ChooseProtocolMajor(2, 3, 1, 5) = 3, 'a newer peer: our highest');
  Check(PoolRangeIsValid(0, 4096, DriverRingPoolBytes), 'a slot at the start of the pool');
  Check(PoolRangeIsValid(DriverRingPoolBytes - 4096, 4096, DriverRingPoolBytes), 'the last slot');
  Check(not PoolRangeIsValid(DriverRingPoolBytes - 4, 8, DriverRingPoolBytes), 'a buffer past the pool');
  Check(not PoolRangeIsValid($FFFFFFF0, 32, DriverRingPoolBytes), 'an offset that wraps');
  Check(not PoolRangeIsValid(0, DriverRingPoolBytes + 1, DriverRingPoolBytes), 'a buffer larger than the pool');
end;

const
  DeviceRecording =
    '# driver bus recording 1' + LineEnding +
    'describe relaytest 2' + LineEnding +
    'resource 0 memory 0 16' + LineEnding +
    'resource 1 interrupt 1 1' + LineEnding +
    'connect 1 0' + LineEnding +
    'interrupt 1 1' + LineEnding +
    'read 0 0 4 0x1 0' + LineEnding +
    'read 0 4 4 0xcafe 0' + LineEnding +
    'write 0 0 4 0x1 0' + LineEnding +
    'acknowledge 1 0' + LineEnding;

function RequestWith(Id: QWord; Operation: Word; Code: QWord; Value: Int64; Deadline: QWord;
  Data: PByte; Bytes: LongWord): TDriverRequest;
begin
  Result := Default(TDriverRequest);
  Result.Entry.RequestId := Id;
  Result.Entry.Operation := Operation;
  Result.Entry.Code := Code;
  Result.Entry.Value := Value;
  Result.Entry.Deadline := Deadline;
  Result.Entry.BufferLength := Bytes;
  Result.Data := Data;
end;

function NewDriver(Bus: TDeviceBus; Completer: TListCompleter): TRelayTestDriver;
var
  Classes: TClassDeviceList;
begin
  Result := TRelayTestDriver.Create;
  Result.Clock := @FakeClock;
  Result.Completer := Completer;
  Check(Result.AddDevice(Bus, 'relaytest', 1, nil) = ErrorNone, 'the driver takes the recorded device');
  Check((Result.StartDevice(Classes) = ErrorNone) and (Classes.Count = 1) and (Classes.Classes[0] = DriverClassTest),
    'it starts as one test class device');
end;

procedure TestReplay;
var
  Recording: TBusRecording;
  Bus: TReplayBus;
  Driver: TRelayTestDriver;
  Completer: TListCompleter;
  Buffer: array[0..15] of Byte;
  Value: LongWord;
  Again: TBusRecording;
  Failed: Boolean;
begin
  Recording := TBusRecording.Create;
  Recording.FromText(DeviceRecording);
  Check(Recording.Count = 6, 'the recording has its 6 events');
  Again := TBusRecording.Create;
  Again.FromText(Recording.ToText);
  Check(Again.ToText = Recording.ToText, 'a recording written and read back is the same');
  Again.Free;
  Bus := TReplayBus.Create(Recording);
  Completer := TListCompleter.Create;
  Driver := NewDriver(Bus, Completer);
  FillChar(Buffer, SizeOf(Buffer), 0);
  Driver.StartRequest(RequestWith(1, DriverRequestRead, 0, 0, FakeNow + 4000, @Buffer[0], SizeOf(Buffer)));
  Check(Length(Completer.Items) = 0, 'a read without data waits');
  Check(Bus.DeliverDue(Driver) = 1, 'the recorded interrupt is delivered');
  Move(Buffer[0], Value, 4);
  Check((Completer.Last.RequestId = 1) and (Completer.Last.Value = 4) and (Value = $CAFE),
    'the interrupt completes the held read with the device''s data');
  Check(Bus.Finished, 'the whole recording was played');
  Driver.Free;
  Bus.Free;
  Completer.Free;
  { The same driver against a device whose recording reads elsewhere. }
  Recording.FromText(StringReplace(DeviceRecording, 'read 0 4 4', 'read 0 8 4', []));
  Bus := TReplayBus.Create(Recording);
  Completer := TListCompleter.Create;
  Driver := NewDriver(Bus, Completer);
  Failed := False;
  try
    Bus.DeliverDue(Driver);
  except
    on EReplayDivergence do
      Failed := True;
  end;
  Check(Failed, 'treating the device differently is a divergence');
  Driver.Free;
  Bus.Free;
  Completer.Free;
  Failed := False;
  try
    Recording.FromText('read 0 0');
  except
    on EBusRecording do
      Failed := True;
  end;
  Check(Failed, 'a malformed recording line is refused');
  Recording.Free;
end;

procedure TestDriverLogic;
var
  Recording: TBusRecording;
  Bus: TReplayBus;
  Driver: TRelayTestDriver;
  Completer: TListCompleter;
  Request: TDriverRequest;
begin
  Recording := TBusRecording.Create;
  Recording.FromText(StringReplace(DeviceRecording, LineEnding + 'interrupt 1 1' + LineEnding, LineEnding, []));
  Bus := TReplayBus.Create(Recording);
  Completer := TListCompleter.Create;
  Driver := NewDriver(Bus, Completer);
  Driver.StartRequest(RequestWith(1, DriverRequestControl, ControlRelayTestEcho, 41, FakeNow + 4000, nil, 0));
  Check((Completer.Last.RequestId = 1) and (Completer.Last.Value = 42), 'echo answers 42 to 41');
  Driver.StartRequest(RequestWith(2, DriverRequestControl, ControlRelayTestDelay, 10000, FakeNow + 4000, nil, 0));
  Check(Driver.NextTimer = FakeNow + 4000 - DeadlineMarginMilliseconds, 'a long delay is due before its deadline');
  FakeNow := Driver.NextTimer;
  Driver.TimerDue(FakeNow);
  Check((Completer.Last.RequestId = 2) and (Completer.Last.Status = ErrorTimedOut),
    'and fails with ErrorTimedOut then');
  Driver.StartRequest(RequestWith(3, DriverRequestControl, ControlRelayTestDelay, 50, FakeNow + 4000, nil, 0));
  FakeNow := FakeNow + 50;
  Driver.TimerDue(FakeNow);
  Check((Completer.Last.RequestId = 3) and (Completer.Last.Status = ErrorNone), 'a short delay completes');
  Driver.StartRequest(RequestWith(4, DriverRequestControl, ControlRelayTestHold, 0, FakeNow + 4000, nil, 0));
  Driver.Cancel(4);
  Check((Completer.Last.RequestId = 4) and (Completer.Last.Status = ErrorInterrupted),
    'a cancelled hold completes with ErrorInterrupted');
  Driver.Cancel(4);
  Check(Length(Completer.Items) = 4, 'a second cancel of it does nothing');
  Driver.StartRequest(RequestWith(5, DriverRequestControl, ControlRelayTestStall, 8000, FakeNow + 4000, nil, 0));
  Driver.Cancel(5);
  Check(Length(Completer.Items) = 4, 'a stall ignores its cancel');
  FakeNow := FakeNow + 8000;
  Driver.TimerDue(FakeNow);
  Check(Completer.Last.RequestId = 5, 'and completes long after its deadline');
  Request := RequestWith(6, DriverRequestControl, ControlRelayTestCrash, 0, FakeNow + 4000, nil, 0);
  Request.Entry.Flags := DriverEntryReplayed;
  Driver.StartRequest(Request);
  Check((Completer.Last.RequestId = 6) and (Completer.Last.Status = ErrorNone),
    'a crash sent again after the restart it caused completes');
  Check(Driver.WaitingCount = 0, 'nothing is left waiting');
  Driver.Free;
  Bus.Free;
  Completer.Free;
  Recording.Free;
end;

begin
  TestRingTraffic;
  TestHostilePeers;
  TestHeaderAndBounds;
  TestReplay;
  TestDriverLogic;
  FinishChecks('driver-ring-test');
end.
