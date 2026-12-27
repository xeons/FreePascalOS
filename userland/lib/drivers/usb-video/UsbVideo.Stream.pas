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
  The usb-video package's stream (UsbVideo.Driver starts and stops it):
  a UVC camera's frames from the bus into the camera's frame pool, in
  user mode.

  - Isochronous streaming (the usual): TransfersInFlight transfers of
    PacketsPerTransfer packets each kept submitted on the alternate
    setting's endpoint, each packet a slot of the stream pool (a slot
    within one page, as the policy has IN packets); bulk streaming
    (Video.StreamsByBulk): BulkTransfersInFlight bulk IN transfers in
    the pool, a payload each.
  - Payloads go through Drivers.UvcPayload's assembler (the kernel
    build's own): a frame starts in the buffer of the oldest fill read
    the relay posted (none: the frame is dropped), its bytes go into the
    frame pool where that buffer is, and its end completes the fill with
    a TAbiDriverCameraFrame: the bytes, the flags, the PTS, when the bus
    completion that ended it came (the relay's latency stage) and the
    statistics so far.
  - Stop cancels the transfers and completes the fills held
    ErrorInterrupted; a fill of another pool (an old serial) is
    completed so at once.
}
unit UsbVideo.Stream;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.UsbBus,
  Drivers.UvcDescriptors,
  Drivers.UvcPayload,
  Drivers.UvcModes;

const
  TransfersInFlight = 6;
  PacketsPerTransfer = 32;
  BulkTransfersInFlight = 4;
  { The pool: room for the largest packets (a page each), then the
    metadata stream's (UsbVideo.Metadata: 4 transfers of 32 packets of
    1 KiB at most). }
  StreamMetadataOffset = TransfersInFlight * PacketsPerTransfer * 4096;
  StreamPoolBytes = StreamMetadataOffset + 4 * PacketsPerTransfer * 1024;
  { Tags of the stream's transfers: StreamTagBase + the transfer's
    index. }
  StreamTagBase = $10000;

type
  TFrameDone = procedure(const Request: TDriverRequest; Status: LongInt; const Frame: TAbiDriverCameraFrame) of object;

  TFillRead = record
    Request: TDriverRequest;
    Buffer: LongWord;
    Serial: LongWord;
  end;

  TUvcStream = class
  private
    FBus: TUsbDeviceBus;
    FPool: TClassPool;
    FAssembler: TUvcFrameAssembler;
    FFills: array of TFillRead;
    FFilling: Boolean;
    FCurrent: TFillRead;
    FEndpoint: Byte;
    FByBulk: Boolean;
    FPacketBytes: LongWord;
    FStride: LongWord;
    FBulkBytes: LongWord;
    FStreaming: Boolean;
    FOutstanding: array[0..TransfersInFlight - 1] of Boolean;
    FTransferIds: array[0..TransfersInFlight - 1] of QWord;
    FLastReport: QWord;
    FPackets: QWord;
    FBytes: QWord;
    FOnFrame: TFrameDone;
    function TransferCount: LongInt;
    procedure SubmitTransfer(Index: LongInt);
    procedure CompleteFill(const Fill: TFillRead; Status: LongInt; BytesUsed, Flags, PresentationTime: LongWord);
    function BeginFrame(out Capacity: LongWord): Boolean;
    procedure AppendData(Offset: LongWord; Data: PByte; Length: LongWord);
    procedure EndFrame(BytesUsed, Flags, PresentationTime: LongWord);
  public
    constructor Create(Bus: TUsbDeviceBus; OnFrame: TFrameDone);
    destructor Destroy; override;
    { Streams on Endpoint (packets of PacketBytes; bulk payloads of up to
      PacketBytes) into the frame pool of Serial (mapped here once);
      ExpectedBytes: an uncompressed frame's size (0: any). ErrorNone,
      ErrorUnsupported (packets past a page), ErrorOutOfMemory (no
      stream pool), ErrorNotFound (no such pool). }
    function Start(Serial: LongWord; Endpoint: Byte; ByBulk: Boolean; PacketBytes, ExpectedBytes: LongWord): LongInt;
    { The stream pool, opened once (before an isochronous setting is
      selected: the relay opens its endpoints into it). }
    function OpenPool: LongInt;
    procedure Stop;
    { A fill read (DriverControlCameraFill). }
    procedure TakeFill(const Request: TDriverRequest);
    { A fill read cancelled: True if it was one held. }
    function CancelFill(RequestId: QWord): Boolean;
    { True if Completion was the stream's. }
    function TakeCompletion(const Completion: TUsbCompletion): Boolean;
    function Statistics: TAbiCameraStatistics;
    function OutstandingTransfers: LongInt;
    property Streaming: Boolean read FStreaming;
    property Pool: TClassPool read FPool;
  end;

implementation

function SinkBeginFrame(Context: Pointer; out Capacity: LongWord): Boolean;
begin
  Result := TUvcStream(Context).BeginFrame(Capacity);
end;

procedure SinkAppendData(Context: Pointer; Offset: LongWord; Data: PByte; Length: LongWord);
begin
  TUvcStream(Context).AppendData(Offset, Data, Length);
end;

procedure SinkEndFrame(Context: Pointer; BytesUsed, Flags, PresentationTime: LongWord);
begin
  TUvcStream(Context).EndFrame(BytesUsed, Flags, PresentationTime);
end;

constructor TUvcStream.Create(Bus: TUsbDeviceBus; OnFrame: TFrameDone);
begin
  inherited Create;
  FBus := Bus;
  FOnFrame := OnFrame;
  FPool.Handle := -1;
end;

destructor TUvcStream.Destroy;
begin
  if FBus <> nil then
    FBus.UnmapClassPool(FPool);
  inherited Destroy;
end;

function TUvcStream.TransferCount: LongInt;
begin
  if FByBulk then
    Result := BulkTransfersInFlight
  else
    Result := TransfersInFlight;
end;

function TUvcStream.Start(Serial: LongWord; Endpoint: Byte; ByBulk: Boolean; PacketBytes, ExpectedBytes: LongWord):
  LongInt;
var
  Sink: TUvcFrameSink;
  Index: LongInt;
begin
  if FStreaming then
    Stop;
  if ByBulk then
  begin
    if (PacketBytes = 0) or (PacketBytes > DriverUsbStreamTransferMaximum) then
      Exit(ErrorUnsupported);
    FBulkBytes := PacketBytes;
  end
  else
  begin
    if (PacketBytes = 0) or (PacketBytes > 4096) then
      Exit(ErrorUnsupported);
    if PacketBytes <= 1024 then
      FStride := 1024
    else if PacketBytes <= 2048 then
      FStride := 2048
    else
      FStride := 4096;
  end;
  Result := OpenPool;
  if Result <> ErrorNone then
    Exit;
  if (FPool.Base = nil) or (FPool.Serial <> Serial) then
  begin
    FBus.UnmapClassPool(FPool);
    Result := FBus.MapClassPool(Serial, FPool);
    if Result <> ErrorNone then
      Exit;
  end;
  FEndpoint := Endpoint;
  FByBulk := ByBulk;
  FPacketBytes := PacketBytes;
  Sink.BeginFrame := @SinkBeginFrame;
  Sink.AppendData := @SinkAppendData;
  Sink.EndFrame := @SinkEndFrame;
  InitializeUvcFrameAssembler(FAssembler, Sink, Self, ExpectedBytes);
  FFilling := False;
  FStreaming := True;
  for Index := 0 to TransferCount - 1 do
    SubmitTransfer(Index);
  Result := ErrorNone;
end;

function TUvcStream.OpenPool: LongInt;
begin
  if FBus.StreamPool = nil then
  begin
    Result := FBus.OpenStreamPool(StreamPoolBytes);
    if Result <> ErrorNone then
      Exit;
  end;
  if FBus.StreamPoolBytes < StreamPoolBytes then
    Exit(ErrorOutOfMemory);
  Result := ErrorNone;
end;

procedure TUvcStream.SubmitTransfer(Index: LongInt);
var
  Packets: array[0..PacketsPerTransfer - 1] of TAbiUsbIsochronousPacket;
  Packet: LongInt;
  Transfer: TUsbTransfer;
begin
  if FByBulk then
    Transfer := UsbPoolBulkTransfer(StreamTagBase + QWord(Index), DriverUsbBulkIn, FEndpoint,
      LongWord(Index) * DriverUsbStreamTransferMaximum, FBulkBytes)
  else
  begin
    for Packet := 0 to PacketsPerTransfer - 1 do
    begin
      Packets[Packet] := Default(TAbiUsbIsochronousPacket);
      Packets[Packet].Offset := LongWord(Index * PacketsPerTransfer + Packet) * FStride;
      Packets[Packet].Length := FPacketBytes;
    end;
    Transfer := UsbIsochronousTransfer(StreamTagBase + QWord(Index), DriverUsbIsochronousIn, FEndpoint, Packets);
  end;
  FOutstanding[Index] := FBus.Submit(Transfer, FTransferIds[Index]) = ErrorNone;
end;

procedure TUvcStream.Stop;
var
  Index: LongInt;
begin
  if FStreaming then
  begin
    FStreaming := False;
    for Index := 0 to TransferCount - 1 do
      if FOutstanding[Index] then
        FBus.CancelTransfer(FTransferIds[Index]);
    { A frame being filled ends bad (its fill completes with it). }
    StopUvcFrameAssembler(FAssembler);
  end;
  if FFilling then
  begin
    FFilling := False;
    CompleteFill(FCurrent, ErrorInterrupted, 0, 0, 0);
  end;
  for Index := 0 to High(FFills) do
    CompleteFill(FFills[Index], ErrorInterrupted, 0, 0, 0);
  FFills := nil;
end;

procedure TUvcStream.CompleteFill(const Fill: TFillRead; Status: LongInt; BytesUsed, Flags, PresentationTime: LongWord);
var
  Frame: TAbiDriverCameraFrame;
begin
  Frame := Default(TAbiDriverCameraFrame);
  Frame.Size := SizeOf(Frame);
  Frame.BytesUsed := BytesUsed;
  Frame.Flags := UvcCameraFrameFlags(Flags);
  Frame.PresentationTime := PresentationTime;
  Frame.ReportTime := FLastReport;
  Frame.Statistics := Statistics;
  if Assigned(FOnFrame) then
    FOnFrame(Fill.Request, Status, Frame);
end;

procedure TUvcStream.TakeFill(const Request: TDriverRequest);
var
  Fill: TFillRead;
begin
  Fill.Request := Request;
  Fill.Buffer := LongWord(QWord(Request.Entry.Value) and $FFFFFFFF);
  Fill.Serial := LongWord(QWord(Request.Entry.Value) shr 32);
  if (Request.Data = nil) or (Request.Entry.BufferLength < SizeOf(TAbiDriverCameraFrame)) or not FStreaming or
     (Fill.Serial <> FPool.Serial) or (Fill.Buffer >= FPool.BufferCount) then
  begin
    CompleteFill(Fill, ErrorInterrupted, 0, 0, 0);
    Exit;
  end;
  SetLength(FFills, Length(FFills) + 1);
  FFills[High(FFills)] := Fill;
end;

function TUvcStream.CancelFill(RequestId: QWord): Boolean;
var
  Index: LongInt;
  Fill: TFillRead;
begin
  for Index := 0 to High(FFills) do
    if FFills[Index].Request.Entry.RequestId = RequestId then
    begin
      Fill := FFills[Index];
      Delete(FFills, Index, 1);
      CompleteFill(Fill, ErrorInterrupted, 0, 0, 0);
      Exit(True);
    end;
  { The one being filled goes on: the frame completes it. }
  Result := FFilling and (FCurrent.Request.Entry.RequestId = RequestId);
end;

function TUvcStream.BeginFrame(out Capacity: LongWord): Boolean;
begin
  Capacity := 0;
  if FFilling or (Length(FFills) = 0) then
    Exit(False);
  FCurrent := FFills[0];
  Delete(FFills, 0, 1);
  FFilling := True;
  Capacity := FPool.BufferBytes;
  Result := True;
end;

procedure TUvcStream.AppendData(Offset: LongWord; Data: PByte; Length: LongWord);
begin
  if not FFilling or (QWord(Offset) + Length > FPool.BufferBytes) then
    Exit;
  Move(Data^, FPool.Base[QWord(FCurrent.Buffer) * FPool.BufferBytes + Offset], Length);
end;

procedure TUvcStream.EndFrame(BytesUsed, Flags, PresentationTime: LongWord);
begin
  if not FFilling then
    Exit;
  FFilling := False;
  CompleteFill(FCurrent, ErrorNone, BytesUsed, Flags, PresentationTime);
end;

function TUvcStream.TakeCompletion(const Completion: TUsbCompletion): Boolean;
var
  Index: LongInt;
  Packet: LongInt;
  Base: PByte;
begin
  if (Completion.Tag < StreamTagBase) or (Completion.Tag >= StreamTagBase + TransfersInFlight) then
    Exit(False);
  Result := True;
  Index := LongInt(Completion.Tag - StreamTagBase);
  if FTransferIds[Index] <> Completion.TransferId then
    Exit;
  FOutstanding[Index] := False;
  if not FStreaming then
    Exit;
  FLastReport := Completion.ReportTime;
  Base := FBus.StreamPool;
  if FByBulk then
  begin
    if Completion.Status = ErrorNone then
    begin
      Inc(FPackets);
      Inc(FBytes, Completion.Moved);
      UvcPayloadArrived(FAssembler, @Base[LongWord(Index) * DriverUsbStreamTransferMaximum], Completion.Moved);
    end
    else
      UvcPacketLost(FAssembler);
  end
  else
    for Packet := 0 to High(Completion.Packets) do
    begin
      Inc(FPackets);
      if Completion.Packets[Packet].Status = ErrorNone then
      begin
        Inc(FBytes, Completion.Packets[Packet].Actual);
        if Completion.Packets[Packet].Actual > 0 then
          UvcPayloadArrived(FAssembler, @Base[Completion.Packets[Packet].Offset], Completion.Packets[Packet].Actual);
      end
      else
        UvcPacketLost(FAssembler);
    end;
  if (Completion.Status = ErrorNone) or (Completion.Status = ErrorTimedOut) or (Completion.Status = ErrorIo) then
    SubmitTransfer(Index);
end;

function TUvcStream.Statistics: TAbiCameraStatistics;
begin
  Result := Default(TAbiCameraStatistics);
  Result.Frames := FAssembler.Statistics.Frames;
  Result.BadFrames := FAssembler.Statistics.BadFrames;
  Result.DroppedFrames := FAssembler.Statistics.DroppedFrames;
  Result.InvalidPayloads := FAssembler.Statistics.InvalidPayloads;
  Result.LostPackets := FAssembler.Statistics.LostPackets;
  Result.Packets := FPackets;
  Result.Bytes := FBytes;
end;

function TUvcStream.OutstandingTransfers: LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to TransfersInFlight - 1 do
    if FOutstanding[Index] then
      Inc(Result);
end;

end.
