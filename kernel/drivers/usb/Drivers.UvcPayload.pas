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
  Video frames put together from a USB video stream's payloads (UVC 1.5
  section 2.4.3.3, and the behaviour of Linux's uvc_video.c).

  Every payload (an isochronous packet, which may be empty) starts with
  a header: its length, then flags: FID (frame id, toggled at each new
  frame), EOF (the frame's last payload), PTS and SCR (a presentation
  time stamp, 4 bytes, and a source clock reference, 6, follow), STI
  (still image), ERR (the device had an error) and EOH. The data after
  the header is the next piece of the frame.

  The assembler:
  - starts a frame at a payload whose FID is not that of the frame last
    finished (what follows a finished frame with the same FID is the
    rest of it: dropped, as Linux drops out of sync payloads), taking a
    buffer from the sink; with none free the frame is dropped whole;
  - finishes the frame at EOF (if it has data), or when the FID toggles
    without an EOF (the EOF payload was lost), the new payload then
    starting the next frame;
  - marks a frame bad (UvcFrameError) when a payload says ERR, a packet
    of it was lost (UvcPacketLost), it overflowed its buffer (the rest
    dropped, UvcFrameTruncated), or an uncompressed frame does not come
    out at its exact size;
  - keeps the first PTS of the frame and counts what it saw.

  Plain Pascal: the host test (tools/CameraTest) runs it.
}
unit Drivers.UvcPayload;

{$mode objfpc}
{$pointermath on}

interface

const
  UvcPayloadFrameId = $01;
  UvcPayloadEndOfFrame = $02;
  UvcPayloadPresentationTime = $04;
  UvcPayloadSourceClock = $08;
  UvcPayloadStillImage = $20;
  UvcPayloadError = $40;
  UvcPayloadEndOfHeader = $80;

  { What a finished frame says of itself. }
  UvcFrameError = $01;
  UvcFrameTruncated = $02;
  UvcFrameStillImage = $04;
  UvcFrameHasTimeStamp = $08;

type
  TUvcPayloadHeader = record
    Length: Byte;
    Flags: Byte;
    PresentationTime: LongWord;
    { The source clock: its system time clock value and the 1 kHz SOF
      counter. }
    SourceTime: LongWord;
    SourceFrame: Word;
  end;

  TUvcFrameSink = record
    { A buffer for a new frame; False if none is free (the frame is
      dropped). Capacity: what it holds. }
    BeginFrame: function(Context: Pointer; out Capacity: LongWord): Boolean;
    { Length bytes of the frame at Offset (within the capacity). }
    AppendData: procedure(Context: Pointer; Offset: LongWord; Data: PByte; Length: LongWord);
    { The frame is finished: BytesUsed of it, UvcFrame* flags, the PTS
      (if UvcFrameHasTimeStamp). }
    EndFrame: procedure(Context: Pointer; BytesUsed, Flags, PresentationTime: LongWord);
  end;

  TUvcAssemblyStatistics = record
    Frames: QWord;
    BadFrames: QWord;
    DroppedFrames: QWord;
    InvalidPayloads: QWord;
    LostPackets: QWord;
    OutOfSyncPayloads: QWord;
  end;

  TUvcFrameAssembler = record
    Sink: TUvcFrameSink;
    Context: Pointer;
    { An uncompressed format's exact frame size (0: any size). }
    ExpectedBytes: LongWord;
    InFrame: Boolean;
    FrameId: Byte;
    HaveLastFrameId: Boolean;
    LastFrameId: Byte;
    Capacity: LongWord;
    Used: LongWord;
    Flags: LongWord;
    PresentationTime: LongWord;
    Statistics: TUvcAssemblyStatistics;
  end;

{ False if Data (Length bytes) has no valid header: shorter than 2
  bytes, or a header length under 2 or past the payload. }
function ReadUvcPayloadHeader(Data: PByte; Length: LongWord; out Header: TUvcPayloadHeader): Boolean;
procedure InitializeUvcFrameAssembler(out Assembler: TUvcFrameAssembler; const Sink: TUvcFrameSink;
  Context: Pointer; ExpectedBytes: LongWord);
{ One payload, as it came (an empty one is passed by). }
procedure UvcPayloadArrived(var Assembler: TUvcFrameAssembler; Data: PByte; Length: LongWord);
{ A packet of the stream was lost (missed or failed): the frame being
  put together is bad. }
procedure UvcPacketLost(var Assembler: TUvcFrameAssembler);
{ The stream stopped: a frame being put together is finished as bad
  (its buffer goes back through the sink) and the FID forgotten. }
procedure StopUvcFrameAssembler(var Assembler: TUvcFrameAssembler);

implementation

uses
  Runtime.Memory;

function ReadLong(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

function ReadUvcPayloadHeader(Data: PByte; Length: LongWord; out Header: TUvcPayloadHeader): Boolean;
var
  Position: LongWord;
begin
  ZeroMemory(@Header, SizeOf(Header));
  if (Length < 2) or (Data[0] < 2) or (Data[0] > Length) then
    Exit(False);
  Header.Length := Data[0];
  Header.Flags := Data[1];
  Position := 2;
  if (Header.Flags and UvcPayloadPresentationTime) <> 0 then
  begin
    if Position + 4 <= Header.Length then
      Header.PresentationTime := ReadLong(Data + Position)
    else
      Header.Flags := Header.Flags and not UvcPayloadPresentationTime;
    Position := Position + 4;
  end;
  if (Header.Flags and UvcPayloadSourceClock) <> 0 then
  begin
    if Position + 6 <= Header.Length then
    begin
      Header.SourceTime := ReadLong(Data + Position);
      Header.SourceFrame := (Data[Position + 4] or (Word(Data[Position + 5]) shl 8)) and $7FF;
    end
    else
      Header.Flags := Header.Flags and not UvcPayloadSourceClock;
  end;
  Result := True;
end;

procedure InitializeUvcFrameAssembler(out Assembler: TUvcFrameAssembler; const Sink: TUvcFrameSink;
  Context: Pointer; ExpectedBytes: LongWord);
begin
  ZeroMemory(@Assembler, SizeOf(Assembler));
  Assembler.Sink := Sink;
  Assembler.Context := Context;
  Assembler.ExpectedBytes := ExpectedBytes;
end;

{ Hands the frame being put together to the sink. }
procedure FinishFrame(var Assembler: TUvcFrameAssembler);
begin
  if not Assembler.InFrame then
    Exit;
  if (Assembler.ExpectedBytes <> 0) and (Assembler.Used <> Assembler.ExpectedBytes) then
    Assembler.Flags := Assembler.Flags or UvcFrameError;
  Assembler.InFrame := False;
  Assembler.HaveLastFrameId := True;
  Assembler.LastFrameId := Assembler.FrameId;
  Inc(Assembler.Statistics.Frames);
  if (Assembler.Flags and UvcFrameError) <> 0 then
    Inc(Assembler.Statistics.BadFrames);
  Assembler.Sink.EndFrame(Assembler.Context, Assembler.Used, Assembler.Flags, Assembler.PresentationTime);
end;

{ Starts a frame with FID FrameId; False if it is dropped. }
function StartFrame(var Assembler: TUvcFrameAssembler; FrameId: Byte): Boolean;
begin
  Assembler.FrameId := FrameId;
  Assembler.Used := 0;
  Assembler.Flags := 0;
  Assembler.PresentationTime := 0;
  Result := Assembler.Sink.BeginFrame(Assembler.Context, Assembler.Capacity);
  if Result then
  begin
    Assembler.InFrame := True;
    Exit;
  end;
  { No buffer: the rest of this frame is passed by as out of sync. }
  Inc(Assembler.Statistics.DroppedFrames);
  Assembler.HaveLastFrameId := True;
  Assembler.LastFrameId := FrameId;
end;

procedure UvcPayloadArrived(var Assembler: TUvcFrameAssembler; Data: PByte; Length: LongWord);
var
  Header: TUvcPayloadHeader;
  FrameId: Byte;
  DataLength: LongWord;
  Room: LongWord;
begin
  if Length = 0 then
    Exit;
  if not ReadUvcPayloadHeader(Data, Length, Header) then
  begin
    Inc(Assembler.Statistics.InvalidPayloads);
    Exit;
  end;
  FrameId := Header.Flags and UvcPayloadFrameId;
  { The FID toggled before an EOF came: that frame is done. }
  if Assembler.InFrame and (FrameId <> Assembler.FrameId) then
    FinishFrame(Assembler);
  if not Assembler.InFrame then
  begin
    if Assembler.HaveLastFrameId and (FrameId = Assembler.LastFrameId) then
    begin
      Inc(Assembler.Statistics.OutOfSyncPayloads);
      Exit;
    end;
    if not StartFrame(Assembler, FrameId) then
      Exit;
  end;
  if (Header.Flags and UvcPayloadError) <> 0 then
    Assembler.Flags := Assembler.Flags or UvcFrameError;
  if (Header.Flags and UvcPayloadStillImage) <> 0 then
    Assembler.Flags := Assembler.Flags or UvcFrameStillImage;
  if ((Header.Flags and UvcPayloadPresentationTime) <> 0) and ((Assembler.Flags and UvcFrameHasTimeStamp) = 0) then
  begin
    Assembler.Flags := Assembler.Flags or UvcFrameHasTimeStamp;
    Assembler.PresentationTime := Header.PresentationTime;
  end;
  DataLength := Length - Header.Length;
  if DataLength > 0 then
  begin
    Room := Assembler.Capacity - Assembler.Used;
    if DataLength > Room then
    begin
      { Overflowed: what fits is kept and the frame finished at once. }
      if Room > 0 then
        Assembler.Sink.AppendData(Assembler.Context, Assembler.Used, Data + Header.Length, Room);
      Assembler.Used := Assembler.Capacity;
      Assembler.Flags := Assembler.Flags or UvcFrameError or UvcFrameTruncated;
      FinishFrame(Assembler);
      Exit;
    end;
    Assembler.Sink.AppendData(Assembler.Context, Assembler.Used, Data + Header.Length, DataLength);
    Assembler.Used := Assembler.Used + DataLength;
  end;
  if ((Header.Flags and UvcPayloadEndOfFrame) <> 0) and (Assembler.Used > 0) then
    FinishFrame(Assembler);
end;

procedure UvcPacketLost(var Assembler: TUvcFrameAssembler);
begin
  Inc(Assembler.Statistics.LostPackets);
  if Assembler.InFrame then
    Assembler.Flags := Assembler.Flags or UvcFrameError;
end;

procedure StopUvcFrameAssembler(var Assembler: TUvcFrameAssembler);
begin
  if Assembler.InFrame then
  begin
    Assembler.Flags := Assembler.Flags or UvcFrameError;
    FinishFrame(Assembler);
  end;
  Assembler.HaveLastFrameId := False;
end;

end.
