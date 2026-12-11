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
  Where a player's packets come from: a container read by a libmedia
  demuxer (a file over HTTP or in memory), or Media Source Extensions'
  track buffers (WebMedia.SourceReader). A source may have no packet
  yet without being at its end (PacketWait: MSE before the next
  append); Open may wait on the network (it reads the headers).
}
unit WebMedia.PacketSources;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Media.Packets,
  Media.Demuxers,
  Web.Media.Backend;

type
  TPacketReadResult = (PacketRead, PacketWait, PacketEnd);

  TMediaPacketSource = class
  public
    { Reads what playing needs first (headers, tracks); raises
      EMediaError (EMediaUnsupported for an unknown format) or
      EInOutError (the input failed). }
    procedure Open; virtual; abstract;
    function TrackCount: Integer; virtual; abstract;
    function Track(Index: Integer): TMediaTrack; virtual; abstract;
    function ReadPacket(out Packet: TMediaPacket): TPacketReadResult; virtual; abstract;
    { Moves to Microseconds (the next packets start at or before it,
      video at a key frame); False if it cannot. }
    function SeekTo(Microseconds: Int64): Boolean; virtual; abstract;
    { Seconds: NaN while unknown, Infinity for a stream without end. }
    function Duration: Double; virtual; abstract;
    { What can be played without waiting, given that packets up to
      ReadEnd (microseconds, from ReadStart on) were read already. }
    function Buffered(ReadStart, ReadEnd: Int64): TMediaTimeRanges; virtual; abstract;
    function Seekable: TMediaTimeRanges; virtual; abstract;
    { Everything has arrived (no more fetching). }
    function Complete: Boolean; virtual; abstract;
    { Ends every wait (the player is going). }
    procedure Abort; virtual; abstract;
  end;

  TDemuxerPacketSource = class(TMediaPacketSource)
  private
    FInput: TMediaInputStream;
    FDemuxer: TMediaDemuxer;
  public
    { Input is owned. }
    constructor Create(Input: TMediaInputStream);
    destructor Destroy; override;
    procedure Open; override;
    function TrackCount: Integer; override;
    function Track(Index: Integer): TMediaTrack; override;
    function ReadPacket(out Packet: TMediaPacket): TPacketReadResult; override;
    function SeekTo(Microseconds: Int64): Boolean; override;
    function Duration: Double; override;
    function Buffered(ReadStart, ReadEnd: Int64): TMediaTimeRanges; override;
    function Seekable: TMediaTimeRanges; override;
    function Complete: Boolean; override;
    procedure Abort; override;
    property Input: TMediaInputStream read FInput;
    property Demuxer: TMediaDemuxer read FDemuxer;
  end;

implementation

uses
  Math,
  Media.Containers;

constructor TDemuxerPacketSource.Create(Input: TMediaInputStream);
begin
  inherited Create;
  FInput := Input;
end;

destructor TDemuxerPacketSource.Destroy;
begin
  FDemuxer.Free;
  FInput.Free;
  inherited Destroy;
end;

procedure TDemuxerPacketSource.Open;
begin
  FDemuxer := OpenMediaStream(FInput, False);
end;

function TDemuxerPacketSource.TrackCount: Integer;
begin
  if FDemuxer = nil then
    Exit(0);
  Result := FDemuxer.TrackCount;
end;

function TDemuxerPacketSource.Track(Index: Integer): TMediaTrack;
begin
  Result := FDemuxer.Tracks[Index];
end;

function TDemuxerPacketSource.ReadPacket(out Packet: TMediaPacket): TPacketReadResult;
begin
  if FDemuxer.ReadPacket(Packet) then
    Result := PacketRead
  else
    Result := PacketEnd;
end;

function TDemuxerPacketSource.SeekTo(Microseconds: Int64): Boolean;
begin
  Result := FDemuxer.SeekTo(Microseconds);
end;

function TDemuxerPacketSource.Duration: Double;
begin
  if (FDemuxer = nil) or (FDemuxer.Duration < 0) then
    Exit(NaN);
  Result := FDemuxer.Duration / 1000000;
end;

function TDemuxerPacketSource.Buffered(ReadStart, ReadEnd: Int64): TMediaTimeRanges;
var
  Total, Size, Contiguous: Double;
  Count: Integer;
begin
  Result := nil;
  Total := Duration;
  SetLength(Result, 2);
  Count := 0;
  if FInput.Complete and not IsNan(Total) then
  begin
    Result[0].StartTime := 0;
    Result[0].EndTime := Total;
    SetLength(Result, 1);
    Exit;
  end;
  Size := FInput.Size;
  Contiguous := FInput.ContiguousBytes;
  if not IsNan(Total) and not IsInfinite(Total) and (Size > 0) and (Size < High(Int64) div 4) and
     (Contiguous > 0) then
  begin
    Result[Count].StartTime := 0;
    Result[Count].EndTime := Total * Min(1.0, Contiguous / Size);
    Inc(Count);
  end;
  if ReadEnd > ReadStart then
  begin
    Result[Count].StartTime := ReadStart / 1000000;
    Result[Count].EndTime := ReadEnd / 1000000;
    Inc(Count);
  end;
  SetLength(Result, Count);
  Result := NormalizeTimeRanges(Result);
end;

function TDemuxerPacketSource.Seekable: TMediaTimeRanges;
var
  Total: Double;
begin
  Result := nil;
  Total := Duration;
  if IsNan(Total) or IsInfinite(Total) or (Total <= 0) then
    Exit;
  SetLength(Result, 1);
  Result[0].StartTime := 0;
  Result[0].EndTime := Total;
end;

function TDemuxerPacketSource.Complete: Boolean;
begin
  Result := FInput.Complete;
end;

procedure TDemuxerPacketSource.Abort;
begin
  FInput.Abort;
end;

end.
