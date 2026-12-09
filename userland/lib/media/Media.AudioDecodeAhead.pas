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
  Decoding audio ahead of playback, on a thread of its own: packets are
  taken from a queue (Media.PacketQueues, filled by the demuxing thread
  or the program), decoded, and the samples kept until about Ahead
  microseconds of them wait for the player, which takes them as the
  audio device needs them. Writing to the device then never waits for
  the decoder, and a moment of slow decoding is covered by what was
  decoded before.

  Each chunk carries its start time in microseconds: the packet's time,
  or (when it is within 50 ms of it, or unknown) where the previous
  chunk ended, so times run on sample by sample. A flush marker in the
  input resets the decoder and empties what was decoded; the player
  sees a flush chunk and starts afresh. An end marker becomes an end
  chunk. A damaged packet is skipped (Errors counts it).
}
unit Media.AudioDecodeAhead;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Media.Frames,
  Media.Packets,
  Media.AudioDecoders,
  Media.PacketQueues;

type
  TDecodedAudio = record
    Kind: TQueuedItemKind;
    { Interleaved floats at the decoder's rate and channels. }
    Buffer: TAudioBuffer;
    Frames: LongInt;
    { Microseconds; for a flush chunk, unknown (NoTimestamp). }
    StartTime: Int64;
  end;

  TAudioDecodeAhead = class(TThread)
  private
    FInput: TMediaPacketQueue;
    FTrack: TMediaTrack;
    FDecoder: TAudioDecoder;
    FAhead: Int64;
    FLock: TRTLCriticalSection;
    FChunkAdded: PRTLEvent;
    FChunkTaken: PRTLEvent;
    FChunks: array of TDecodedAudio;
    FQueued: Int64;
    FNextTime: Int64;
    FErrors: LongInt;
    procedure AddChunk(const Chunk: TDecodedAudio);
    procedure AddMarker(Kind: TQueuedItemKind);
    procedure Decode(const Packet: TMediaPacket);
    function ChunkDuration(const Chunk: TDecodedAudio): Int64;
    function WaitForRoom: Boolean;
  protected
    procedure Execute; override;
  public
    { A decoder for Track (raises EMediaUnsupported or EMediaError if it
      has none or its setup is broken); the thread starts at once. }
    constructor Create(Input: TMediaPacketQueue; Track: TMediaTrack; Ahead: Int64 = 1000000);
    destructor Destroy; override;
    { The oldest chunk, waiting up to Milliseconds; False if none came. }
    function Take(out Chunk: TDecodedAudio; Milliseconds: LongInt): Boolean;
    procedure Stop;
    { Drops what was decoded (a seek was asked for: the decoder is let on
      to the flush marker; the player drops chunks until the flush
      chunk). }
    procedure DiscardDecoded;
    { Microseconds decoded and not yet taken. }
    function QueuedMicroseconds: Int64;
    property Track: TMediaTrack read FTrack;
    property Errors: LongInt read FErrors;
  end;

implementation

uses
  Media.Errors,
  Media.AudioCodecs;

const
  { A packet's time this close to where the last chunk ended is taken
    to continue it. }
  ContinuityMicroseconds = 50000;

constructor TAudioDecodeAhead.Create(Input: TMediaPacketQueue; Track: TMediaTrack; Ahead: Int64);
begin
  FInput := Input;
  FTrack := Track;
  FAhead := Ahead;
  FNextTime := NoTimestamp;
  FDecoder := CreateAudioDecoder(Track);
  InitCriticalSection(FLock);
  FChunkAdded := RTLEventCreate;
  FChunkTaken := RTLEventCreate;
  inherited Create(False);
end;

destructor TAudioDecodeAhead.Destroy;
begin
  Stop;
  WaitFor;
  FDecoder.Free;
  RTLEventDestroy(FChunkAdded);
  RTLEventDestroy(FChunkTaken);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TAudioDecodeAhead.Stop;
begin
  Terminate;
  RTLEventSetEvent(FChunkTaken);
end;

function TAudioDecodeAhead.ChunkDuration(const Chunk: TDecodedAudio): Int64;
begin
  Result := 0;
  if (Chunk.Kind = QueuedPacket) and (Chunk.Buffer.SampleRate > 0) then
    Result := Int64(Chunk.Frames) * 1000000 div Chunk.Buffer.SampleRate;
end;

procedure TAudioDecodeAhead.AddChunk(const Chunk: TDecodedAudio);
begin
  EnterCriticalSection(FLock);
  SetLength(FChunks, Length(FChunks) + 1);
  FChunks[High(FChunks)] := Chunk;
  Inc(FQueued, ChunkDuration(Chunk));
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FChunkAdded);
end;

procedure TAudioDecodeAhead.AddMarker(Kind: TQueuedItemKind);
var
  Chunk: TDecodedAudio;
begin
  Chunk := Default(TDecodedAudio);
  Chunk.Kind := Kind;
  Chunk.StartTime := NoTimestamp;
  if Kind = QueuedFlush then
  begin
    { What was decoded before the seek is not wanted. }
    EnterCriticalSection(FLock);
    FChunks := nil;
    FQueued := 0;
    LeaveCriticalSection(FLock);
  end;
  AddChunk(Chunk);
end;

function TAudioDecodeAhead.WaitForRoom: Boolean;
begin
  while not Terminated and (QueuedMicroseconds >= FAhead) do
    RTLEventWaitFor(FChunkTaken, 20);
  Result := not Terminated;
end;

procedure TAudioDecodeAhead.Decode(const Packet: TMediaPacket);
var
  Buffer: TAudioBuffer;
  Chunk: TDecodedAudio;
  Time: Int64;
begin
  Buffer := Default(TAudioBuffer);
  try
    if not FDecoder.Decode(Packet, Buffer) then
      Exit;
  except
    on EMediaError do
    begin
      Inc(FErrors);
      Exit;
    end;
  end;
  if (Length(Buffer.Samples) = 0) or (Buffer.Channels <= 0) or (Buffer.SampleRate <= 0) then
    Exit;
  Chunk := Default(TDecodedAudio);
  Chunk.Kind := QueuedPacket;
  Chunk.Buffer := Buffer;
  Chunk.Frames := AudioFrameCount(Buffer);
  Time := FTrack.ToMicroseconds(Buffer.PresentationTime);
  if Time = NoTimestamp then
    Time := FNextTime
  else if (FNextTime <> NoTimestamp) and (Abs(Time - FNextTime) < ContinuityMicroseconds) then
    Time := FNextTime;
  if Time = NoTimestamp then
    Time := 0;
  Chunk.StartTime := Time;
  FNextTime := Time + Int64(Chunk.Frames) * 1000000 div Buffer.SampleRate;
  AddChunk(Chunk);
end;

procedure TAudioDecodeAhead.Execute;
var
  Item: TQueuedItem;
begin
  while not Terminated do
  begin
    if not WaitForRoom then
      Break;
    if not FInput.Take(Item, 50) then
    begin
      if FInput.Aborted then
        Break;
      Continue;
    end;
    case Item.Kind of
      QueuedPacket:
        Decode(Item.Packet);
      QueuedFlush:
        begin
          FDecoder.Reset;
          FNextTime := NoTimestamp;
          AddMarker(QueuedFlush);
        end;
      QueuedEnd:
        AddMarker(QueuedEnd);
    end;
  end;
end;

function TAudioDecodeAhead.Take(out Chunk: TDecodedAudio; Milliseconds: LongInt): Boolean;
var
  Waited: LongInt;
  Index: LongInt;
begin
  Chunk := Default(TDecodedAudio);
  Waited := 0;
  repeat
    EnterCriticalSection(FLock);
    Result := Length(FChunks) > 0;
    if Result then
    begin
      Chunk := FChunks[0];
      for Index := 0 to High(FChunks) - 1 do
        FChunks[Index] := FChunks[Index + 1];
      SetLength(FChunks, Length(FChunks) - 1);
      Dec(FQueued, ChunkDuration(Chunk));
    end;
    LeaveCriticalSection(FLock);
    if Result then
    begin
      RTLEventSetEvent(FChunkTaken);
      Exit;
    end;
    if Waited >= Milliseconds then
      Exit;
    RTLEventWaitFor(FChunkAdded, 10);
    Inc(Waited, 10);
  until Terminated;
end;

procedure TAudioDecodeAhead.DiscardDecoded;
begin
  EnterCriticalSection(FLock);
  FChunks := nil;
  FQueued := 0;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FChunkTaken);
end;

function TAudioDecodeAhead.QueuedMicroseconds: Int64;
begin
  EnterCriticalSection(FLock);
  Result := FQueued;
  LeaveCriticalSection(FLock);
end;

end.
