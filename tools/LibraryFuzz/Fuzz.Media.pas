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
  The target for libmedia, libvideo and libav1: the container opened
  (WAV, FLAC, Ogg, Matroska/WebM, MP4, IVF, OBU, MP3), its packets read
  and handed to the track's audio or video decoder, then a seek to the
  middle and more packets.
}
unit Fuzz.Media;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

procedure FuzzMedia(const Data: TBytes);

implementation

uses
  Classes, Media.Errors, Media.Packets, Media.Frames, Media.Demuxers, Media.Containers, Media.AudioDecoders,
  Media.AudioCodecs, Media.VideoDecoders, Video.MediaDecoders, Av1.MediaDecoder;

type
  TTrackDecoders = record
    Audio: array of TAudioDecoder;
    Video: array of TVideoDecoder;
  end;

procedure CreateDecoders(Demuxer: TMediaDemuxer; var Decoders: TTrackDecoders);
var
  Index: LongInt;
  Track: TMediaTrack;
begin
  SetLength(Decoders.Audio, Demuxer.TrackCount);
  SetLength(Decoders.Video, Demuxer.TrackCount);
  for Index := 0 to Demuxer.TrackCount - 1 do
  begin
    Track := Demuxer.Tracks[Index];
    try
      if Track.Kind = mkAudio then
        Decoders.Audio[Index] := CreateAudioDecoder(Track)
      else if (Track.Kind = mkVideo) and VideoDecoderRegistered(Track.Codec) then
      begin
        Decoders.Video[Index] := CreateVideoDecoder(Track.Codec);
        Decoders.Video[Index].Configure(Track);
      end;
    except
      on E: EMediaError do
      begin
        FreeAndNil(Decoders.Video[Index]);
      end;
    end;
  end;
end;

procedure FreeDecoders(var Decoders: TTrackDecoders);
var
  Index: LongInt;
begin
  for Index := 0 to High(Decoders.Audio) do
    Decoders.Audio[Index].Free;
  for Index := 0 to High(Decoders.Video) do
    Decoders.Video[Index].Free;
end;

procedure DecodePackets(Demuxer: TMediaDemuxer; var Decoders: TTrackDecoders; Limit: LongInt);
var
  Packet: TMediaPacket;
  Buffer: TAudioBuffer;
  Frame: TVideoFrame;
  Count: LongInt;
begin
  Count := 0;
  while (Count < Limit) and Demuxer.ReadPacket(Packet) do
  begin
    Inc(Count);
    if (Packet.TrackIndex < 0) or (Packet.TrackIndex >= Length(Decoders.Audio)) then
      Continue;
    try
      if Decoders.Audio[Packet.TrackIndex] <> nil then
      begin
        Buffer := Default(TAudioBuffer);
        Decoders.Audio[Packet.TrackIndex].Decode(Packet, Buffer);
      end
      else if Decoders.Video[Packet.TrackIndex] <> nil then
      begin
        Decoders.Video[Packet.TrackIndex].SendPacket(Packet);
        while Decoders.Video[Packet.TrackIndex].ReceiveFrame(Frame) do
          ;
      end;
    except
      on E: EMediaError do ;
    end;
  end;
end;

procedure FuzzMedia(const Data: TBytes);
var
  Demuxer: TMediaDemuxer;
  Decoders: TTrackDecoders;
begin
  try
    Demuxer := OpenMediaStream(TBytesStream.Create(Data), True);
  except
    on E: EMediaError do
      Exit;
  end;
  Decoders := Default(TTrackDecoders);
  try
    try
      CreateDecoders(Demuxer, Decoders);
      DecodePackets(Demuxer, Decoders, 200);
      if Demuxer.SeekTo(1000000) then
        DecodePackets(Demuxer, Decoders, 50);
    except
      on E: EMediaError do ;
    end;
  finally
    FreeDecoders(Decoders);
    Demuxer.Free;
  end;
end;

end.
