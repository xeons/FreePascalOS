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
  The ISO BMFF byte stream format (W3C's "ISO BMFF Byte Stream Format",
  fragmented MP4): an init segment is a moov (after an optional ftyp), a
  media segment one or more moof and mdat pairs (after an optional styp,
  sidx, emsg or prft, which are skipped, as are free space and anything
  unknown).

  The moov is opened by libmedia's MP4 demuxer, whose track states keep
  the fragment defaults (trex) and the decode time a fragment without a
  tfdt goes on from. Each moof, once its mdat is wholly there, is read
  into those states (Media.Mp4.Fragments, with the moof at offset 0, so
  sample offsets count from it as default-base-is-moof says) and its
  samples become frames, their bytes taken from the mdat after it.
}
unit WebMedia.Mp4Segments;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Media.Mp4,
  WebMedia.SegmentParsers;

type
  TMp4SegmentParser = class(TSegmentParser)
  private
    FMovie: TMp4Demuxer;
    FFragment: TBytes;
    procedure TakeMovie(const Movie: TBytes);
    procedure TakeFragment(const Data: TBytes);
  protected
    function ParseStep: Boolean; override;
    procedure ResetState; override;
  public
    destructor Destroy; override;
  end;

implementation

uses
  Classes,
  Contnrs,
  Media.Errors,
  Media.Packets,
  Media.ByteReaders,
  Media.Mp4.Tracks,
  Media.Mp4.Fragments;

destructor TMp4SegmentParser.Destroy;
begin
  FMovie.Free;
  inherited Destroy;
end;

procedure TMp4SegmentParser.ResetState;
begin
  FFragment := nil;
end;

procedure TMp4SegmentParser.TakeMovie(const Movie: TBytes);
var
  Demuxer: TMp4Demuxer;
  Index: Integer;
begin
  Demuxer := TMp4Demuxer.Create(TBytesStream.Create(Movie), True);
  try
    Demuxer.Open;
  except
    Demuxer.Free;
    raise;
  end;
  FMovie.Free;
  FMovie := Demuxer;
  BeginInitTracks;
  for Index := 0 to Demuxer.TrackCount - 1 do
    TakeInitTrack(Demuxer.Tracks[Index]);
  EndInitTracks;
  InitDuration := Demuxer.Duration;
end;

{ A moof and its mdat (Data: the two boxes one after the other). }
procedure TMp4SegmentParser.TakeFragment(const Data: TBytes);
var
  States: TObjectList;
  State: TMp4TrackState;
  StateIndex, Sample: Integer;
  Packet: TMediaPacket;
  Entry: TMp4Sample;
  MoofSize: LongWord;
begin
  States := FMovie.TrackStates;
  MoofSize := BigEndian32(Data, 0);
  ReadMovieFragment(Copy(Data, 0, MoofSize), 0, States, Length(Data));
  for StateIndex := 0 to States.Count - 1 do
  begin
    State := TMp4TrackState(States[StateIndex]);
    for Sample := 0 to State.Count - 1 do
    begin
      Entry := State.Samples[Sample];
      if (Entry.Offset < 0) or (Entry.Offset + Entry.Size > Length(Data)) then
        MediaFail('an MP4 sample outside its mdat');
      Packet := State.MakePacket(Sample);
      Packet.Data := Copy(Data, Entry.Offset, Entry.Size);
      AddPacket(Tracks[State.Track.Index], Packet);
    end;
    { The samples are frames now; the decode time runs on. }
    State.Count := 0;
    State.Cursor := 0;
  end;
end;

function TMp4SegmentParser.ParseStep: Boolean;
var
  Data: PByte;
  Size: Int64;
  Kind: string;
  HeaderLength: Integer;
  Joined: TBytes;
begin
  Result := False;
  if PendingCount < 8 then
    Exit;
  Data := Pending;
  Size := (Int64(Data[0]) shl 24) or (Int64(Data[1]) shl 16) or (Int64(Data[2]) shl 8) or Data[3];
  SetString(Kind, PChar(@Data[4]), 4);
  HeaderLength := 8;
  if Size = 1 then
  begin
    if PendingCount < 16 then
      Exit;
    Size := (Int64(Data[8]) shl 56) or (Int64(Data[9]) shl 48) or (Int64(Data[10]) shl 40) or
      (Int64(Data[11]) shl 32) or (Int64(Data[12]) shl 24) or (Int64(Data[13]) shl 16) or
      (Int64(Data[14]) shl 8) or Data[15];
    HeaderLength := 16;
  end;
  if Size = 0 then
    MediaFail('an MP4 box running to the end of the stream');
  if Size < HeaderLength then
    MediaFail('an MP4 box too small');
  if (Kind <> 'moov') and (Kind <> 'moof') and (Kind <> 'mdat') then
  begin
    Consume(HeaderLength);
    SkipBytes(Size - HeaderLength);
    Exit(True);
  end;
  if (Kind = 'moof') and (HeaderLength <> 8) then
    MediaFail('a moof with a 64-bit size');
  if (Kind = 'moof') and (FMovie = nil) then
    MediaFail('a media segment before the init segment');
  if (Kind = 'mdat') and (FFragment = nil) then
  begin
    { Data without a moof: nothing refers to it. }
    Consume(HeaderLength);
    SkipBytes(Size - HeaderLength);
    Exit(True);
  end;
  if PendingCount < Size then
    Exit;
  if Kind = 'moov' then
    TakeMovie(PendingBytes(0, Size))
  else if Kind = 'moof' then
    FFragment := PendingBytes(0, Size)
  else
  begin
    Joined := nil;
    SetLength(Joined, Length(FFragment) + Size);
    Move(FFragment[0], Joined[0], Length(FFragment));
    Move(Pending^, Joined[Length(FFragment)], Size);
    TakeFragment(Joined);
    FFragment := nil;
  end;
  Consume(Size);
  Result := True;
end;

end.
