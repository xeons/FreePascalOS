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
  The usb-video package's second stream (Drivers.UvcMetadata: a
  stream-based format on a streaming interface of its own, the
  metadata a UVC 1.5 camera sends beside the video), streamed at the
  same time as the pictures on its own isochronous IN endpoint: the
  relay keeps a queue an endpoint, and the bus's bandwidth is checked
  for each (a setting that does not fit is refused ErrorNoSpace and the
  video goes on without it). MetadataTransfersInFlight transfers of
  PacketsPerTransfer packets are kept submitted, each packet a 1 KiB
  slot of the stream pool after the video's (StreamMetadataOffset).
  What comes is counted (blocks, bytes, blocks out of step); the
  camera ABI has no metadata for programs yet.
}
unit UsbVideo.Metadata;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.UsbBus,
  Drivers.UvcMetadata,
  UsbVideo.Stream;

const
  MetadataTransfersInFlight = 4;
  MetadataSlotBytes = 1024;
  MetadataTagBase = $20000;

type
  TUvcMetadataReader = class
  private
    FBus: TUsbDeviceBus;
    FStream: TUvcMetadataStream;
    FStreaming: Boolean;
    FCounts: TUvcMetadataCounts;
    FLost: QWord;
    FOutstanding: array[0..MetadataTransfersInFlight - 1] of Boolean;
    FTransferIds: array[0..MetadataTransfersInFlight - 1] of QWord;
    procedure SubmitTransfer(Index: LongInt);
  public
    constructor Create(Bus: TUsbDeviceBus);
    { Streams on Stream's endpoint (its setting selected already).
      ErrorUnsupported: packets over a slot. }
    function Start(const Stream: TUvcMetadataStream): LongInt;
    procedure Stop;
    function TakeCompletion(const Completion: TUsbCompletion): Boolean;
    function OutstandingTransfers: LongInt;
    { 'N blocks, B bytes, O out of step, L packets lost'. }
    function Summary: string;
    property Streaming: Boolean read FStreaming;
    property Counts: TUvcMetadataCounts read FCounts;
    property Lost: QWord read FLost;
  end;

implementation

constructor TUvcMetadataReader.Create(Bus: TUsbDeviceBus);
begin
  inherited Create;
  FBus := Bus;
  ResetUvcMetadataCounts(FCounts);
end;

function TUvcMetadataReader.Start(const Stream: TUvcMetadataStream): LongInt;
var
  Index: LongInt;
begin
  if FStreaming then
    Stop;
  if (Stream.PacketBytes = 0) or (Stream.PacketBytes > MetadataSlotBytes) then
    Exit(ErrorUnsupported);
  if (FBus.StreamPool = nil) or (FBus.StreamPoolBytes < StreamPoolBytes) then
    Exit(ErrorOutOfMemory);
  FStream := Stream;
  ResetUvcMetadataCounts(FCounts);
  FLost := 0;
  FStreaming := True;
  for Index := 0 to MetadataTransfersInFlight - 1 do
    SubmitTransfer(Index);
  Result := ErrorNone;
end;

procedure TUvcMetadataReader.SubmitTransfer(Index: LongInt);
var
  Packets: array[0..PacketsPerTransfer - 1] of TAbiUsbIsochronousPacket;
  Packet: LongInt;
begin
  for Packet := 0 to PacketsPerTransfer - 1 do
  begin
    Packets[Packet] := Default(TAbiUsbIsochronousPacket);
    Packets[Packet].Offset := StreamMetadataOffset + LongWord(Index * PacketsPerTransfer + Packet) * MetadataSlotBytes;
    Packets[Packet].Length := FStream.PacketBytes;
  end;
  FOutstanding[Index] := FBus.Submit(UsbIsochronousTransfer(MetadataTagBase + QWord(Index), DriverUsbIsochronousIn,
    FStream.Endpoint, Packets), FTransferIds[Index]) = ErrorNone;
end;

procedure TUvcMetadataReader.Stop;
var
  Index: LongInt;
begin
  if not FStreaming then
    Exit;
  FStreaming := False;
  for Index := 0 to MetadataTransfersInFlight - 1 do
    if FOutstanding[Index] then
      FBus.CancelTransfer(FTransferIds[Index]);
end;

function TUvcMetadataReader.TakeCompletion(const Completion: TUsbCompletion): Boolean;
var
  Index: LongInt;
  Packet: LongInt;
  Base: PByte;
begin
  if (Completion.Tag < MetadataTagBase) or (Completion.Tag >= MetadataTagBase + MetadataTransfersInFlight) then
    Exit(False);
  Result := True;
  Index := LongInt(Completion.Tag - MetadataTagBase);
  if FTransferIds[Index] <> Completion.TransferId then
    Exit;
  FOutstanding[Index] := False;
  if not FStreaming then
    Exit;
  Base := FBus.StreamPool;
  for Packet := 0 to High(Completion.Packets) do
    if Completion.Packets[Packet].Status = ErrorNone then
    begin
      if Completion.Packets[Packet].Actual > 0 then
        UvcMetadataPayloadArrived(FCounts, @Base[Completion.Packets[Packet].Offset], Completion.Packets[Packet].Actual);
    end
    else
      Inc(FLost);
  if (Completion.Status = ErrorNone) or (Completion.Status = ErrorTimedOut) or (Completion.Status = ErrorIo) then
    SubmitTransfer(Index);
end;

function TUvcMetadataReader.OutstandingTransfers: LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to MetadataTransfersInFlight - 1 do
    if FOutstanding[Index] then
      Inc(Result);
end;

function TUvcMetadataReader.Summary: string;
begin
  Result := Format('%d blocks, %d bytes, %d out of step, %d packets lost', [FCounts.Blocks, FCounts.Bytes,
    FCounts.OutOfStep, FLost]);
end;

end.
