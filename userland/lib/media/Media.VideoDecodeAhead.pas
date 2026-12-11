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
  Decoding video ahead of presentation, on a thread of its own: packets
  are taken from a queue (Media.PacketQueues), decoded with the
  registered decoder for the track's codec (Media.VideoDecoders), and up
  to QueueLength frames wait for the player, which presents them at
  their times (Media.FrameScheduling).

  Flush and end markers in the input come out as flush and end items
  (the decoder is reset on a flush, and asked for the frames it still
  holds at the end). DiscardDecoded empties the frames waiting, after a
  seek was asked for. A damaged packet is skipped (Errors counts it).

  A decoder slower than the video (high resolutions in software) would
  fall further behind the clock all the time: given the clock, packets
  more than SkipLateness behind it are not decoded, up to the next key
  frame that is no longer behind (Skipped counts them), so the picture
  jumps from key frame to key frame while the sound plays on.
}
unit Media.VideoDecodeAhead;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Media.Frames,
  Media.Packets,
  Media.VideoDecoders,
  Media.PacketQueues;

type
  { The playback clock's media time (microseconds); any thread. }
  TMediaClockFunction = function: Int64 of object;

  TDecodedVideo = record
    Kind: TQueuedItemKind;
    Frame: TVideoFrame;
    { Microseconds; NoTimestamp if not known. }
    Time: Int64;
  end;

  TVideoDecodeAhead = class(TThread)
  private
    FInput: TMediaPacketQueue;
    FTrack: TMediaTrack;
    FDecoder: TVideoDecoder;
    FQueueLength: LongInt;
    FLock: TRTLCriticalSection;
    FItemAdded: PRTLEvent;
    FItemTaken: PRTLEvent;
    FItems: array of TDecodedVideo;
    FErrors: LongInt;
    FDecoded: Int64;
    FDecodeMicroseconds: Int64;
    FClock: TMediaClockFunction;
    FSkipLateness: Int64;
    FSkipping: Boolean;
    FSkipped: Int64;
    { Packets decoded since the last flush: none are skipped until the
      clock has caught up with where the seek landed. }
    FSinceFlush: LongInt;
    FBusy: Boolean;
    function MustSkip(const Packet: TMediaPacket): Boolean;
    procedure AddItem(const Item: TDecodedVideo);
    procedure AddMarker(Kind: TQueuedItemKind);
    procedure CollectFrames;
    function WaitForRoom: Boolean;
  protected
    procedure Execute; override;
  public
    { A decoder for Track (EMediaUnsupported if none is registered); the
      thread starts at once. }
    constructor Create(Input: TMediaPacketQueue; Track: TMediaTrack; QueueLength: LongInt = 4);
    destructor Destroy; override;
    { The oldest item, waiting up to Milliseconds. }
    function Take(out Item: TDecodedVideo; Milliseconds: LongInt): Boolean;
    { The time of the oldest frame waiting (NoTimestamp: none, or not a
      frame). }
    function NextFrameTime: Int64;
    procedure DiscardDecoded;
    procedure Stop;
    function QueuedCount: LongInt;
    { Nothing waits in the input and no packet is being decoded (seen
      twice a few milliseconds apart, nothing more is coming without
      new input). }
    function Idle: Boolean;
    property Track: TMediaTrack read FTrack;
    property Errors: LongInt read FErrors;
    property Decoded: Int64 read FDecoded;
    { Time spent decoding (for the frame rate the machine manages). }
    property DecodeMicroseconds: Int64 read FDecodeMicroseconds;
    { Set before playing; nil: nothing is skipped. }
    property Clock: TMediaClockFunction read FClock write FClock;
    property SkipLateness: Int64 read FSkipLateness write FSkipLateness;
    property Skipped: Int64 read FSkipped;
  end;

implementation

uses
  Sys.Time,
  Media.Errors;

const
  { Packets decoded after a flush before any is skipped. }
  GracePackets = 12;

constructor TVideoDecodeAhead.Create(Input: TMediaPacketQueue; Track: TMediaTrack; QueueLength: LongInt);
begin
  FInput := Input;
  FTrack := Track;
  FQueueLength := QueueLength;
  FSkipLateness := 500000;
  if FQueueLength < 1 then
    FQueueLength := 1;
  FDecoder := CreateVideoDecoder(Track.Codec);
  if FDecoder = nil then
    MediaFailUnsupported('no decoder for ' + CodecIdName(Track.Codec) + ' video');
  try
    FDecoder.Configure(Track);
  except
    FDecoder.Free;
    raise;
  end;
  InitCriticalSection(FLock);
  FItemAdded := RTLEventCreate;
  FItemTaken := RTLEventCreate;
  inherited Create(False);
end;

destructor TVideoDecodeAhead.Destroy;
begin
  Stop;
  WaitFor;
  FDecoder.Free;
  RTLEventDestroy(FItemAdded);
  RTLEventDestroy(FItemTaken);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TVideoDecodeAhead.Stop;
begin
  Terminate;
  RTLEventSetEvent(FItemTaken);
end;

procedure TVideoDecodeAhead.AddItem(const Item: TDecodedVideo);
begin
  EnterCriticalSection(FLock);
  SetLength(FItems, Length(FItems) + 1);
  FItems[High(FItems)] := Item;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FItemAdded);
end;

procedure TVideoDecodeAhead.AddMarker(Kind: TQueuedItemKind);
var
  Item: TDecodedVideo;
begin
  Item := Default(TDecodedVideo);
  Item.Kind := Kind;
  Item.Time := NoTimestamp;
  if Kind = QueuedFlush then
  begin
    EnterCriticalSection(FLock);
    FItems := nil;
    LeaveCriticalSection(FLock);
  end;
  AddItem(Item);
end;

function TVideoDecodeAhead.QueuedCount: LongInt;
begin
  EnterCriticalSection(FLock);
  Result := Length(FItems);
  LeaveCriticalSection(FLock);
end;

function TVideoDecodeAhead.Idle: Boolean;
begin
  Result := not FBusy and (FInput.Count = 0);
end;

function TVideoDecodeAhead.WaitForRoom: Boolean;
begin
  while not Terminated and (QueuedCount >= FQueueLength) do
    RTLEventWaitFor(FItemTaken, 20);
  Result := not Terminated;
end;

procedure TVideoDecodeAhead.CollectFrames;
var
  Item: TDecodedVideo;
begin
  Item := Default(TDecodedVideo);
  while FDecoder.ReceiveFrame(Item.Frame) do
  begin
    Item.Kind := QueuedPacket;
    Item.Time := FTrack.ToMicroseconds(Item.Frame.PresentationTime);
    Inc(FDecoded);
    AddItem(Item);
    Item := Default(TDecodedVideo);
  end;
end;

function TVideoDecodeAhead.MustSkip(const Packet: TMediaPacket): Boolean;
var
  Now, Time: Int64;
begin
  Result := False;
  if not Assigned(FClock) or (FSinceFlush < GracePackets) then
  begin
    Inc(FSinceFlush);
    Exit;
  end;
  Time := FTrack.ToMicroseconds(Packet.PresentationTime);
  if Time = NoTimestamp then
    Exit;
  Now := FClock();
  if not FSkipping and (Now - Time > FSkipLateness) then
    FSkipping := True;
  if FSkipping and Packet.KeyFrame and (Now - Time <= FSkipLateness div 2) then
    FSkipping := False;
  Result := FSkipping;
  if Result then
    Inc(FSkipped);
end;

procedure TVideoDecodeAhead.Execute;
var
  Input: TQueuedItem;
  Started: QWord;
begin
  while not Terminated do
  begin
    if not WaitForRoom then
      Break;
    if not FInput.Take(Input, 50) then
    begin
      if FInput.Aborted then
        Break;
      Continue;
    end;
    FBusy := True;
    case Input.Kind of
      QueuedPacket:
        if not MustSkip(Input.Packet) then
        begin
          Started := MonotonicNanoseconds;
          try
            FDecoder.SendPacket(Input.Packet);
            CollectFrames;
          except
            on EMediaError do
              Inc(FErrors);
          end;
          Inc(FDecodeMicroseconds, Int64(MonotonicNanoseconds - Started) div 1000);
        end;
      QueuedFlush:
        begin
          FDecoder.Reset;
          FSkipping := False;
          FSinceFlush := 0;
          AddMarker(QueuedFlush);
        end;
      QueuedEnd:
        begin
          try
            FDecoder.Flush;
            CollectFrames;
          except
            on EMediaError do
              Inc(FErrors);
          end;
          AddMarker(QueuedEnd);
        end;
    end;
    FBusy := False;
  end;
end;

function TVideoDecodeAhead.Take(out Item: TDecodedVideo; Milliseconds: LongInt): Boolean;
var
  Waited, Index: LongInt;
begin
  Item := Default(TDecodedVideo);
  Waited := 0;
  repeat
    EnterCriticalSection(FLock);
    Result := Length(FItems) > 0;
    if Result then
    begin
      Item := FItems[0];
      for Index := 0 to High(FItems) - 1 do
        FItems[Index] := FItems[Index + 1];
      SetLength(FItems, Length(FItems) - 1);
    end;
    LeaveCriticalSection(FLock);
    if Result then
    begin
      RTLEventSetEvent(FItemTaken);
      Exit;
    end;
    if Waited >= Milliseconds then
      Exit;
    RTLEventWaitFor(FItemAdded, 5);
    Inc(Waited, 5);
  until Terminated;
end;

function TVideoDecodeAhead.NextFrameTime: Int64;
begin
  Result := NoTimestamp;
  EnterCriticalSection(FLock);
  if (Length(FItems) > 0) and (FItems[0].Kind = QueuedPacket) then
    Result := FItems[0].Time;
  LeaveCriticalSection(FLock);
end;

procedure TVideoDecodeAhead.DiscardDecoded;
begin
  EnterCriticalSection(FLock);
  FItems := nil;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FItemTaken);
end;

end.
