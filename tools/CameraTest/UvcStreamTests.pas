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
  A video stream put back together: payload headers (FID, EOF, PTS,
  SCR, ERR) read and frames assembled from them (Drivers.UvcPayload),
  as a camera sends them over isochronous packets: empty packets
  between frames, an EOF lost, payloads of a frame already finished,
  no buffer free, a frame overflowing, a packet lost; and the xHCI
  side: which packets a transfer event finishes, missed ones included,
  and the burst fields of high speed and SuperSpeed transfer
  descriptors (Drivers.XhciIsochronousTracking).
}
unit UvcStreamTests;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestUvcStreams;

implementation

uses
  SysUtils,
  Drivers.UvcPayload,
  Drivers.UsbIsochronous,
  Drivers.XhciIsochronousTracking,
  CameraTestChecks;

type
  TFinishedFrame = record
    Data: TBytes;
    Flags: LongWord;
    PresentationTime: LongWord;
  end;

  { The sink: buffers of Capacity bytes, as many as BuffersFree. }
  TTestSink = class
    Capacity: LongWord;
    BuffersFree: Integer;
    Current: TBytes;
    Frames: array of TFinishedFrame;
  end;

function SinkBegin(Context: Pointer; out Capacity: LongWord): Boolean;
var
  Sink: TTestSink;
begin
  Sink := TTestSink(Context);
  Capacity := Sink.Capacity;
  Result := Sink.BuffersFree > 0;
  if not Result then
    Exit;
  Dec(Sink.BuffersFree);
  SetLength(Sink.Current, Sink.Capacity);
end;

procedure SinkAppend(Context: Pointer; Offset: LongWord; Data: PByte; Length: LongWord);
var
  Sink: TTestSink;
begin
  Sink := TTestSink(Context);
  Check(Offset + Length <= Sink.Capacity, 'data within the buffer');
  if Offset + Length <= Sink.Capacity then
    Move(Data^, Sink.Current[Offset], Length);
end;

procedure SinkEnd(Context: Pointer; BytesUsed, Flags, PresentationTime: LongWord);
var
  Sink: TTestSink;
  Index: Integer;
begin
  Sink := TTestSink(Context);
  Index := Length(Sink.Frames);
  SetLength(Sink.Frames, Index + 1);
  Sink.Frames[Index].Data := Copy(Sink.Current, 0, BytesUsed);
  Sink.Frames[Index].Flags := Flags;
  Sink.Frames[Index].PresentationTime := PresentationTime;
end;

procedure Feed(var Assembler: TUvcFrameAssembler; const Hex: string);
var
  Bytes: TBytes;
begin
  Bytes := HexBytes(Hex);
  if Length(Bytes) = 0 then
    UvcPayloadArrived(Assembler, nil, 0)
  else
    UvcPayloadArrived(Assembler, GuardedCopy(@Bytes[0], Length(Bytes)), Length(Bytes));
end;

function FrameText(const Frame: TFinishedFrame): string;
var
  Value: Byte;
begin
  Result := '';
  for Value in Frame.Data do
    Result := Result + IntToHex(Value, 2);
end;

procedure MakeAssembler(out Assembler: TUvcFrameAssembler; Sink: TTestSink; Capacity: LongWord;
  Buffers: Integer; Expected: LongWord);
var
  Routines: TUvcFrameSink;
begin
  Sink.Capacity := Capacity;
  Sink.BuffersFree := Buffers;
  Sink.Frames := nil;
  Routines.BeginFrame := @SinkBegin;
  Routines.AppendData := @SinkAppend;
  Routines.EndFrame := @SinkEnd;
  InitializeUvcFrameAssembler(Assembler, Routines, Sink, Expected);
end;

procedure TestHeaders;
var
  Header: TUvcPayloadHeader;
  Bytes: TBytes;
begin
  Bytes := HexBytes('0C 8D 78 56 34 12 11 22 33 44 05 01 AA');
  Check(ReadUvcPayloadHeader(@Bytes[0], Length(Bytes), Header), 'a header with PTS and SCR');
  CheckNumber(Header.Length, 12, 'its length');
  CheckNumber(Header.Flags and UvcPayloadFrameId, 1, 'FID');
  CheckNumber(Header.PresentationTime, $12345678, 'PTS');
  CheckNumber(Header.SourceTime, $44332211, 'SCR''s clock');
  CheckNumber(Header.SourceFrame, $105, 'SCR''s SOF counter (11 bits)');
  Bytes := HexBytes('02');
  Check(not ReadUvcPayloadHeader(@Bytes[0], 1, Header), 'a byte is no header');
  Bytes := HexBytes('01 80');
  Check(not ReadUvcPayloadHeader(@Bytes[0], 2, Header), 'a header length of 1');
  Bytes := HexBytes('06 80 00 00');
  Check(not ReadUvcPayloadHeader(@Bytes[0], 4, Header), 'a header longer than its payload');
  Bytes := HexBytes('04 84 11 22');
  Check(ReadUvcPayloadHeader(@Bytes[0], 4, Header), 'a PTS flag without room for it');
  CheckNumber(Header.Flags and UvcPayloadPresentationTime, 0, 'the PTS flag is dropped');
end;

procedure TestAssembly;
var
  Sink: TTestSink;
  Assembler: TUvcFrameAssembler;
begin
  Sink := TTestSink.Create;
  try
    { Two frames, empty packets between, EOF on the last payload; the
      first PTS of each kept. }
    MakeAssembler(Assembler, Sink, 64, 8, 0);
    Feed(Assembler, '');
    Feed(Assembler, '06 84 10 00 00 00 A1 A2');
    Feed(Assembler, '02 80');
    Feed(Assembler, '06 84 20 00 00 00 A3');
    Feed(Assembler, '02 82 A4');
    Feed(Assembler, '02 81 B1 B2 B3');
    Feed(Assembler, '02 83 B4');
    CheckNumber(Length(Sink.Frames), 2, 'two frames');
    Check(FrameText(Sink.Frames[0]) = 'A1A2A3A4', 'the first frame''s bytes');
    CheckNumber(Sink.Frames[0].PresentationTime, $10, 'its first PTS');
    Check((Sink.Frames[0].Flags and UvcFrameHasTimeStamp) <> 0, 'it has a time stamp');
    Check(FrameText(Sink.Frames[1]) = 'B1B2B3B4', 'the second frame''s bytes');
    Check((Sink.Frames[1].Flags and UvcFrameError) = 0, 'a good frame');

    { The EOF payload lost: the FID toggling finishes the frame and the
      payload starts the next. }
    MakeAssembler(Assembler, Sink, 64, 8, 0);
    Feed(Assembler, '02 80 01 02');
    Feed(Assembler, '02 81 03 04');
    Feed(Assembler, '02 83 05');
    CheckNumber(Length(Sink.Frames), 2, 'a frame without an EOF is finished by the next');
    Check(FrameText(Sink.Frames[0]) = '0102', 'its bytes');
    Check(FrameText(Sink.Frames[1]) = '030405', 'and the next frame''s');

    { After a frame finished, more payloads of its FID are its tail
      (out of sync): dropped. }
    MakeAssembler(Assembler, Sink, 64, 8, 0);
    Feed(Assembler, '02 82 01');
    Feed(Assembler, '02 80 EE');
    Feed(Assembler, '02 81 02');
    Feed(Assembler, '02 83 03');
    CheckNumber(Length(Sink.Frames), 2, 'two frames around the stray payload');
    Check(FrameText(Sink.Frames[1]) = '0203', 'the stray payload is not in the next frame');
    CheckNumber(Assembler.Statistics.OutOfSyncPayloads, 1, 'counted out of sync');

    { No buffer free: the whole frame dropped, the next taken. }
    MakeAssembler(Assembler, Sink, 64, 0, 0);
    Feed(Assembler, '02 80 01');
    Feed(Assembler, '02 82 02');
    CheckNumber(Length(Sink.Frames), 0, 'nothing without a buffer');
    CheckNumber(Assembler.Statistics.DroppedFrames, 1, 'one frame dropped');
    Sink.BuffersFree := 1;
    Feed(Assembler, '02 81 03');
    Feed(Assembler, '02 83 04');
    CheckNumber(Length(Sink.Frames), 1, 'the next frame comes');
    Check(FrameText(Sink.Frames[0]) = '0304', 'whole');

    { Too big for its buffer: what fits, marked truncated, the rest of
      it dropped. }
    MakeAssembler(Assembler, Sink, 4, 8, 0);
    Feed(Assembler, '02 80 01 02 03');
    Feed(Assembler, '02 80 04 05 06');
    Feed(Assembler, '02 82 07');
    Feed(Assembler, '02 81 08');
    Feed(Assembler, '02 83 09');
    CheckNumber(Length(Sink.Frames), 2, 'the overflowing frame and the next');
    Check(FrameText(Sink.Frames[0]) = '01020304', 'what fit');
    Check((Sink.Frames[0].Flags and UvcFrameTruncated) <> 0, 'truncated');
    Check(FrameText(Sink.Frames[1]) = '0809', 'the next frame intact');

    { ERR, a lost packet, an uncompressed frame of the wrong size. }
    MakeAssembler(Assembler, Sink, 64, 8, 4);
    Feed(Assembler, '02 C0 01 02');
    Feed(Assembler, '02 82 03 04');
    Feed(Assembler, '02 81 01 02');
    UvcPacketLost(Assembler);
    Feed(Assembler, '02 83 03 04');
    Feed(Assembler, '02 80 01 02 03');
    Feed(Assembler, '02 82 04');
    Feed(Assembler, '02 81 01');
    Feed(Assembler, '02 83 02');
    CheckNumber(Length(Sink.Frames), 4, 'four frames');
    Check((Sink.Frames[0].Flags and UvcFrameError) <> 0, 'ERR marks the frame bad');
    Check((Sink.Frames[1].Flags and UvcFrameError) <> 0, 'a lost packet marks it bad');
    Check((Sink.Frames[2].Flags and UvcFrameError) = 0, 'four bytes, as expected');
    Check((Sink.Frames[3].Flags and UvcFrameError) <> 0, 'two bytes of four is bad');
    CheckNumber(Assembler.Statistics.BadFrames, 3, 'three bad frames counted');

    { Invalid headers are passed by; an EOF with nothing yet does not
      finish a frame; stopping finishes the one in progress as bad. }
    MakeAssembler(Assembler, Sink, 64, 8, 0);
    Feed(Assembler, '09 80 01');
    Feed(Assembler, '01');
    Feed(Assembler, '02 82');
    Feed(Assembler, '02 80 01');
    Feed(Assembler, '02 82 02');
    Feed(Assembler, '02 81 03');
    StopUvcFrameAssembler(Assembler);
    CheckNumber(Assembler.Statistics.InvalidPayloads, 2, 'two invalid payloads');
    CheckNumber(Length(Sink.Frames), 2, 'a frame, and the one stopped');
    Check(FrameText(Sink.Frames[0]) = '0102', 'the empty EOF did not end it');
    Check((Sink.Frames[1].Flags and UvcFrameError) <> 0, 'the stopped frame is bad');
    Feed(Assembler, '02 81 04');
    Feed(Assembler, '02 83 05');
    CheckNumber(Length(Sink.Frames), 3, 'after a stop the FID is not held against the next frame');
  finally
    Sink.Free;
  end;
end;

type
  TRetired = record
    Tag: QWord;
    Status: TIsochronousPacketStatus;
    Length: LongWord;
  end;

var
  Retired: array of TRetired;

procedure NoteRetired(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
var
  Index: Integer;
begin
  Index := System.Length(Retired);
  SetLength(Retired, Index + 1);
  Retired[Index].Tag := Tag;
  Retired[Index].Status := Status;
  Retired[Index].Length := Length;
end;

procedure TestTracking;
var
  Tracking: TIsochronousTracking;
  Index: Integer;
  BurstCount, LastBurst: LongWord;
begin
  ResetIsochronousTracking(Tracking, 4);
  for Index := 1 to 5 do
    if IsochronousTrackingHasRoom(Tracking) then
      TrackIsochronousPacket(Tracking, $1000 + Index * 16, Index, 3072);
  CheckNumber(Tracking.InFlight, 4, 'the limit holds');
  Check(IsochronousPacketInFlight(Tracking, $1020), 'packet 2 is in flight');
  Check(not IsochronousPacketInFlight(Tracking, 0), 'a null pointer names none');
  Retired := nil;
  { Packet 1 short (a camera's packet): 3072 - 2000 bytes came. }
  CheckNumber(RetireIsochronousPackets(Tracking, $1010, IsochronousCodeShortPacket, 2000, @NoteRetired, nil), 1,
    'one packet finished');
  CheckNumber(Retired[0].Length, 1072, 'the bytes that came');
  Check(Retired[0].Status = IsochronousPacketDone, 'done');
  { An event naming packet 3: packet 2 was passed by. }
  Retired := nil;
  CheckNumber(RetireIsochronousPackets(Tracking, $1030, IsochronousCodeSuccess, 0, @NoteRetired, nil), 2,
    'packets 2 and 3 finished');
  Check((Retired[0].Tag = 2) and (Retired[0].Status = IsochronousPacketMissed) and (Retired[0].Length = 0),
    'packet 2 missed');
  Check((Retired[1].Tag = 3) and (Retired[1].Length = 3072), 'packet 3 whole');
  { An event naming nothing in flight (ring overrun) finishes nothing. }
  Retired := nil;
  CheckNumber(RetireIsochronousPackets(Tracking, 0, IsochronousCodeRingOverrun, 0, @NoteRetired, nil), 0,
    'a ring overrun finishes nothing');
  CheckNumber(RetireIsochronousPackets(Tracking, $9990, IsochronousCodeSuccess, 0, @NoteRetired, nil), 0,
    'an unknown TRB finishes nothing');
  { Missed service naming the packet; a transaction error; a residue
    past the length. }
  TrackIsochronousPacket(Tracking, $1050, 5, 1024);
  TrackIsochronousPacket(Tracking, $1060, 6, 1024);
  RetireIsochronousPackets(Tracking, $1040, IsochronousCodeMissedService, 0, @NoteRetired, nil);
  Check((Retired[0].Tag = 4) and (Retired[0].Status = IsochronousPacketMissed), 'missed service');
  RetireIsochronousPackets(Tracking, $1050, 4, 24, @NoteRetired, nil);
  Check((Retired[1].Status = IsochronousPacketFailed) and (Retired[1].Length = 1000), 'a transaction error');
  RetireIsochronousPackets(Tracking, $1060, IsochronousCodeSuccess, 5000, @NoteRetired, nil);
  CheckNumber(Retired[2].Length, 0, 'a residue past the length moves nothing');
  CheckNumber(Tracking.InFlight, 0, 'all finished');
  { Stopping finishes the rest as stopped. }
  Retired := nil;
  TrackIsochronousPacket(Tracking, $1070, 7, 1024);
  TrackIsochronousPacket(Tracking, $1080, 8, 1024);
  CheckNumber(StopIsochronousPackets(Tracking, @NoteRetired, nil), 2, 'two stopped');
  Check((Retired[0].Status = IsochronousPacketStopped) and (Retired[1].Tag = 8), 'stopped, in order');
  { Wrapping round the arrays. }
  ResetIsochronousTracking(Tracking, MaximumIsochronousPackets);
  Retired := nil;
  for Index := 1 to 3 * MaximumIsochronousPackets do
  begin
    TrackIsochronousPacket(Tracking, QWord(Index) * 16, Index, 100);
    RetireIsochronousPackets(Tracking, QWord(Index) * 16, IsochronousCodeSuccess, 0, @NoteRetired, nil);
  end;
  CheckNumber(System.Length(Retired), 3 * MaximumIsochronousPackets, 'every packet finished across wraps');
  CheckNumber(Retired[High(Retired)].Tag, 3 * MaximumIsochronousPackets, 'the last one last');

  { Burst fields. High speed, 3 x 1024 a microframe: three packets in
    the last (only) burst. }
  IsochronousBurstFields(False, True, 1024, 2, 3072, BurstCount, LastBurst);
  CheckNumber(BurstCount, 0, 'high speed: no burst count');
  CheckNumber(LastBurst, 2, 'high speed: three packets');
  IsochronousBurstFields(False, True, 1024, 2, 0, BurstCount, LastBurst);
  CheckNumber(LastBurst, 0, 'a zero-length packet is one');
  IsochronousBurstFields(False, True, 192, 0, 192, BurstCount, LastBurst);
  CheckNumber(LastBurst, 0, 'full speed audio: one packet');
  { SuperSpeed, bursts of 4: 10 packets are 3 bursts, the last of 2. }
  IsochronousBurstFields(True, True, 1024, 3, 10 * 1024, BurstCount, LastBurst);
  CheckNumber(BurstCount, 2, 'SuperSpeed: three bursts');
  CheckNumber(LastBurst, 1, 'SuperSpeed: two in the last');
  IsochronousBurstFields(True, True, 1024, 3, 8 * 1024, BurstCount, LastBurst);
  CheckNumber(LastBurst, 3, 'a full last burst');
  IsochronousBurstFields(False, False, 1024, 2, 3072, BurstCount, LastBurst);
  Check((BurstCount = 0) and (LastBurst = 0), 'before xHCI 1.0: neither');
end;

procedure TestUvcStreams;
begin
  TestHeaders;
  TestAssembly;
  TestTracking;
end;

end.
